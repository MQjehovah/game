#include "neon/core/profiler.hpp"

#include <chrono>
#include <cstring>
#include <deque>
#include <string>
#include <string_view>
#include <unordered_map>

namespace neon::core {

namespace {

double SteadyNowMs() {
    using namespace std::chrono;
    return duration<double, std::milli>(steady_clock::now().time_since_epoch()).count();
}

} // namespace

Profiler& Profiler::Get() {
    static Profiler instance;
    return instance;
}

void Profiler::BeginFrame(uint64_t frame) {
    current_ = Sample{};
    current_.frame = frame;
    frameStartMs_ = NowMs();
    inFrame_ = true;
}

void Profiler::EndFrame() {
    if (!inFrame_) return;
    current_.totalMs = NowMs() - frameStartMs_;
    PushSample(current_);
    inFrame_ = false;
}

// B10: profile names are interned once (deque: existing element references
// survive push_back), so AddTiming compares pointers instead of strcmp-ing
// every slot every frame. The index uses string_view keys pointing into the
// deque strings, so the per-call lookup no longer constructs a temporary
// std::string (most scope names exceed the SSO buffer and used to allocate).
const char* InternProfileName(const char* name) {
    static std::deque<std::string> pool;
    static std::unordered_map<std::string_view, size_t> index;
    if (!name) return nullptr;
    auto it = index.find(std::string_view(name));
    if (it != index.end()) return pool[it->second].c_str();
    const size_t at = pool.size();
    pool.emplace_back(name);
    index.emplace(std::string_view(pool[at]), at);
    return pool[at].c_str();
}

void Profiler::AddTiming(const char* name, double ms) {
    if (!inFrame_ || name == nullptr) return;
    const char* key = InternProfileName(name);
    for (int i = 0; i < current_.slotCount; ++i) {
        if (current_.slots[i].name == key) {
            current_.slots[i].ms += ms;
            return;
        }
    }
    if (current_.slotCount < kMaxSlots) {
        current_.slots[current_.slotCount].name = key;
        current_.slots[current_.slotCount].ms = ms;
        ++current_.slotCount;
    }
}

double Profiler::NowMs() const {
    return clock_ ? clock_() : SteadyNowMs();
}

uint64_t Profiler::LastFrame() const {
    if (count_ == 0) return 0;
    const size_t cap = ring_.size();
    const size_t idx = (head_ + count_ - 1) % cap;
    return ring_[idx].frame;
}

void Profiler::Reset() {
    ring_.clear();
    head_ = 0;
    count_ = 0;
    current_ = Sample{};
    inFrame_ = false;
    frameStartMs_ = 0.0;
}

void Profiler::PushSample(const Sample& s) {
    if (ring_.size() < kRingCapacity) {
        ring_.push_back(s);
    } else {
        // O(1): overwrite the oldest sample and advance the head.
        ring_[head_] = s;
        head_ = (head_ + 1) % kRingCapacity;
    }
    count_ = ring_.size();
}

std::vector<Profiler::Sample> Profiler::Ring() const {
    std::vector<Sample> out;
    out.reserve(count_);
    const size_t cap = ring_.size();
    for (size_t i = 0; i < count_; ++i) out.push_back(ring_[(head_ + i) % cap]);
    return out;
}

std::vector<Profiler::Sample> Profiler::Recent(size_t frames) const {
    const size_t n = frames == 0 || frames >= count_ ? count_ : frames;
    const size_t start = count_ - n;
    std::vector<Sample> out;
    out.reserve(n);
    const size_t cap = ring_.size();
    for (size_t i = start; i < count_; ++i) out.push_back(ring_[(head_ + i) % cap]);
    return out;
}

std::string Profiler::Report(size_t frames) const {
    std::string out;
    const size_t n = frames == 0 || frames >= count_ ? count_ : frames;
    const size_t start = count_ - n;
    const size_t cap = ring_.size();
    for (size_t i = count_; i > start; --i) {
        const Sample& s = ring_[(head_ + i - 1) % cap];
        char buf[64];
        std::snprintf(buf, sizeof(buf), "frame %llu total=%.3fms", 
                      static_cast<unsigned long long>(s.frame), s.totalMs);
        out += buf;
        for (int k = 0; k < s.slotCount; ++k) {
            std::snprintf(buf, sizeof(buf), " %s=%.3fms",
                          s.slots[k].name ? s.slots[k].name : "?", s.slots[k].ms);
            out += buf;
        }
        out += "\n";
    }
    return out;
}

ScopedTimer::ScopedTimer(const char* name) : name_(name), startMs_(Profiler::Get().NowMs()) {}

ScopedTimer::~ScopedTimer() {
    Profiler::Get().AddTiming(name_, Profiler::Get().NowMs() - startMs_);
}

} // namespace neon::core
