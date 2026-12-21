#pragma once
#include <cstdint>
#include <unordered_map>

#include "neon/gfx/backend.hpp"

namespace neon::gfx {

// Descriptor of a renderer-owned render target. `samples` follows the backend
// convention (0 = single-sample, >1 = multisampled); `depth` requests a bare
// depth target (CreateDepthTarget) instead of a colour target.
struct RenderTargetDesc {
    int width = 0;
    int height = 0;
    bool floatColor = false;
    int samples = 0;
    bool depth = false;

    bool operator==(const RenderTargetDesc& o) const {
        return width == o.width && height == o.height && floatColor == o.floatColor &&
               samples == o.samples && depth == o.depth;
    }
    bool operator!=(const RenderTargetDesc& o) const { return !(*this == o); }
};

// Named transient/auxiliary render-target lifecycle manager for the Renderer.
// Each target is addressed by a stable integer key and declared with the
// descriptor it needs on the frame it is used:
//
//   RenderTargetHandle rt = cache.Acquire(backend, kReflection, desc, &recreated);
//
// Acquire creates the target on first use, returns the existing handle while
// the descriptor is unchanged, and transparently destroys + recreates when the
// descriptor changes (e.g. viewport resize or render-scale switch); `recreated`
// reports that transition so callers can reset history/ready state.
//
// Targets are swept automatically at BeginFrame: an entry that was not
// acquired during the previous frame is destroyed. One frame of grace is kept
// deliberately so a pass that samples the previous frame's output (planar
// reflection / refraction grab) can still read it before the producer decides
// whether to re-render. DestroyAll releases everything (Shutdown).
class RenderTargetCache {
public:
    RenderTargetCache() = default;
    RenderTargetCache(const RenderTargetCache&) = delete;
    RenderTargetCache& operator=(const RenderTargetCache&) = delete;

    // Starts a new frame and destroys targets unused since two frames ago.
    void BeginFrame(IRenderBackend& backend);

    // Returns the target for `key`, (re)creating it when absent or when the
    // descriptor changed. `recreated` is set true when a new GPU target was
    // created on this call. Returns an invalid handle when creation fails
    // (the entry is dropped so the next frame retries).
    RenderTargetHandle Acquire(IRenderBackend& backend, uint32_t key,
                               const RenderTargetDesc& desc, bool* recreated = nullptr);

    // Live handle of a previously acquired target (valid across the one-frame
    // grace window even if not yet re-acquired this frame).
    RenderTargetHandle Get(uint32_t key) const;
    // Colour texture of a colour target (invalid for depth targets / missing).
    TextureHandle ColorTexture(uint32_t key) const;
    bool Contains(uint32_t key) const;

    // Releases one target immediately (e.g. feature disabled).
    void Release(IRenderBackend& backend, uint32_t key);
    // Destroys every live target.
    void DestroyAll(IRenderBackend& backend);

    size_t LiveCount() const { return entries_.size(); }
    uint64_t FrameIndex() const { return frame_; }

private:
    struct Entry {
        RenderTargetDesc desc;
        RenderTargetHandle rt;
        TextureHandle colorTexture;
        uint64_t lastFrame = 0;
    };

    std::unordered_map<uint32_t, Entry> entries_;
    uint64_t frame_ = 0;
};

} // namespace neon::gfx
