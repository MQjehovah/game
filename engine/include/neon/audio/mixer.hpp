#pragma once
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <vector>

namespace neon::audio {

// A single active voice ready for mixing. `pos` is both input and output so
// the caller can persist playback position across buffers. The mixer does NOT
// own the sample memory; `samples` must outlive the call.
//
// `owned` gives a backend the option to take ownership of the sample data when
// the caller's SoundFx is a temporary (Play stores the pointer, so without a
// copy the voice would read a freed buffer on the audio thread). When `owned`
// is populated, `samples` must point into it.
struct MixVoice {
    const int16_t* samples = nullptr;
    size_t sampleCount = 0;
    std::vector<int16_t> owned; // optional: owned copy of the sample data
    float volume = 1.0f; // final per-voice gain (already includes fx.volume)
    bool loop = false;
    size_t pos = 0;
    // P2-2 3D spatial audio: pan in [-1,1] (left..right) and a per-bus gain
    // already folded into `volume` by the caller; kept here for stereo mixing.
    float pan = 0.0f;
    bool music = false;  // P2-2: music-bus voice (PlayMusic replaces these)
    // Optional 3D tracking / live-bus state (used by backends that update the
    // listener and bus gains): baseVolume is the pre-distance, pre-bus gain.
    bool spatial = false;
    float baseVolume = 1.0f;
    float spatialX = 0.0f, spatialY = 0.0f, spatialZ = 0.0f;
    uint8_t busIndex = 1; // AudioBus value (0 master, 1 sfx, 2 music)
};

// Pure software mixer shared by the miniaudio backend (and unit-tested
// headlessly). Zero-fills `out` then sums every active voice into it.
//
// Semantics match the WinMM mixer this replaced:
//   * 16-bit signed mono frames at the backend's sample rate.
//   * per-sample addition with hard clamping to the int16 range.
//   * a non-looping voice stops when its samples run out (pos == sampleCount);
//     looping voices wrap seamlessly at the end of their clip.
//
// Returns the number of voices that hit the end of their samples this pass
// (non-looping voices the caller should drop).
inline size_t MixVoices(MixVoice* voices, size_t count, int16_t* out,
                        size_t frameCount) {
    std::memset(out, 0, frameCount * sizeof(int16_t));
    size_t finished = 0;
    for (size_t v = 0; v < count; ++v) {
        MixVoice& voice = voices[v];
        if (voice.samples == nullptr || voice.sampleCount == 0) {
            voice.pos = 0;
            continue;
        }
        size_t pos = voice.pos;
        for (size_t f = 0; f < frameCount; ++f) {
            if (pos >= voice.sampleCount) {
                if (!voice.loop) break;
                pos = 0;
            }
            int mixed = static_cast<int>(out[f]) +
                        static_cast<int>(static_cast<float>(voice.samples[pos]) *
                                         voice.volume);
            out[f] = static_cast<int16_t>(std::max(-32768, std::min(32767, mixed)));
            ++pos;
        }
        if (!voice.loop && pos >= voice.sampleCount) ++finished;
        voice.pos = pos;
    }
    return finished;
}

// P2-2 stereo mixer: `out` holds interleaved L/R int16 frames. Each voice is
// split by its pan (equal-power): leftGain = cos((pan+1)*pi/4),
// rightGain = sin((pan+1)*pi/4). Returns finished non-looping voices like the
// mono MixVoices.
inline size_t MixVoicesStereo(MixVoice* voices, size_t count, int16_t* out,
                              size_t frameCount) {
    std::memset(out, 0, frameCount * 2 * sizeof(int16_t));
    size_t finished = 0;
    for (size_t v = 0; v < count; ++v) {
        MixVoice& voice = voices[v];
        if (voice.samples == nullptr || voice.sampleCount == 0) {
            voice.pos = 0;
            continue;
        }
        const float t = (voice.pan + 1.0f) * 0.7853981633974483f;  // (pan+1)*pi/4
        const float lg = std::cos(t) * voice.volume;
        const float rg = std::sin(t) * voice.volume;
        size_t pos = voice.pos;
        for (size_t f = 0; f < frameCount; ++f) {
            if (pos >= voice.sampleCount) {
                if (!voice.loop) break;
                pos = 0;
            }
            const float s = static_cast<float>(voice.samples[pos]);
            int l = static_cast<int>(out[f * 2]) + static_cast<int>(s * lg);
            int r = static_cast<int>(out[f * 2 + 1]) + static_cast<int>(s * rg);
            out[f * 2] = static_cast<int16_t>(std::max(-32768, std::min(32767, l)));
            out[f * 2 + 1] = static_cast<int16_t>(std::max(-32768, std::min(32767, r)));
            ++pos;
        }
        if (!voice.loop && pos >= voice.sampleCount) ++finished;
        voice.pos = pos;
    }
    return finished;
}

// Master-bus effects chain: optional one-pole low-pass filter followed by a
// feedback delay-line reverb. 0 disables either stage, so the default params
// are a bit-exact bypass. Applied to interleaved stereo S16 frames.
struct MixEffectParams {
    float lowPassHz = 0.0f;       // 0 = bypass; clamped to [20, 20000]
    float reverbMix = 0.0f;       // 0 = bypass, 1 = fully wet echo blend
    float reverbFeedback = 0.45f; // decay per repeat, clamped to [0, 0.95]
    float reverbDelayMs = 65.0f;  // delay time, clamped to [1, 500] ms
};

// Stateful processor for MixEffectParams (owned by an audio backend's mixer).
class MixEffectProcessor {
public:
    void SetSampleRate(float sampleRate) {
        if (sampleRate > 0.0f) sampleRate_ = sampleRate;
    }

    void Reset() {
        lpL_ = 0.0f;
        lpR_ = 0.0f;
        delayL_.clear();
        delayR_.clear();
        delayIndex_ = 0;
    }

    void Process(int16_t* out, size_t frameCount, const MixEffectParams& params) {
        if (out == nullptr || frameCount == 0) return;
        const float mix = std::max(0.0f, std::min(params.reverbMix, 1.0f));
        const float lpHz = params.lowPassHz;
        if (lpHz <= 0.0f && mix <= 0.0f) return; // exact bypass

        float alpha = 0.0f;
        if (lpHz > 0.0f) {
            const float fc = std::max(20.0f, std::min(lpHz, 20000.0f));
            alpha = 1.0f - std::exp(-6.283185307179586f * fc / sampleRate_);
        } else {
            lpL_ = 0.0f;
            lpR_ = 0.0f;
        }

        size_t delayFrames = 0;
        if (mix > 0.0f) {
            const float delayMs = std::max(1.0f, std::min(params.reverbDelayMs, 500.0f));
            delayFrames = static_cast<size_t>(
                std::max(1.0f, delayMs * sampleRate_ / 1000.0f));
            if (delayL_.size() != delayFrames) {
                delayL_.assign(delayFrames, 0.0f);
                delayR_.assign(delayFrames, 0.0f);
                delayIndex_ = 0;
            }
            if (delayIndex_ >= delayFrames) delayIndex_ %= delayFrames;
        }
        const float feedback = std::max(0.0f, std::min(params.reverbFeedback, 0.95f));

        for (size_t f = 0; f < frameCount; ++f) {
            float l = static_cast<float>(out[f * 2]) * (1.0f / 32768.0f);
            float r = static_cast<float>(out[f * 2 + 1]) * (1.0f / 32768.0f);
            if (alpha > 0.0f) {
                lpL_ += alpha * (l - lpL_);
                lpR_ += alpha * (r - lpR_);
                l = lpL_;
                r = lpR_;
            }
            if (delayFrames > 0) {
                const float dl = delayL_[delayIndex_];
                const float dr = delayR_[delayIndex_];
                // Cross-coupled feedback keeps the echo stereo-wide.
                delayL_[delayIndex_] = l + dr * feedback;
                delayR_[delayIndex_] = r + dl * feedback;
                delayIndex_ = (delayIndex_ + 1) % delayFrames;
                l = l * (1.0f - mix * 0.5f) + dl * mix;
                r = r * (1.0f - mix * 0.5f) + dr * mix;
            }
            out[f * 2] = ToInt16(l);
            out[f * 2 + 1] = ToInt16(r);
        }
    }

private:
    static int16_t ToInt16(float sample) {
        const float scaled = sample * 32768.0f;
        if (scaled > 32767.0f) return 32767;
        if (scaled < -32768.0f) return -32768;
        return static_cast<int16_t>(scaled);
    }

    float sampleRate_ = 44100.0f;
    float lpL_ = 0.0f;
    float lpR_ = 0.0f;
    std::vector<float> delayL_;
    std::vector<float> delayR_;
    size_t delayIndex_ = 0;
};

} // namespace neon::audio
