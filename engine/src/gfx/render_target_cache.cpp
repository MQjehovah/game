#include "neon/gfx/render_target_cache.hpp"

namespace neon::gfx {

void RenderTargetCache::BeginFrame(IRenderBackend& backend) {
    ++frame_;
    if (frame_ <= 1) return;
    // Entries last acquired two or more frames ago were unused for a full
    // frame; release their GPU allocation now. (See header for the grace
    // window rationale.)
    for (auto it = entries_.begin(); it != entries_.end();) {
        if (it->second.lastFrame + 1 < frame_) {
            if (it->second.rt.Valid()) backend.DestroyRenderTarget(it->second.rt);
            it = entries_.erase(it);
        } else {
            ++it;
        }
    }
}

RenderTargetHandle RenderTargetCache::Acquire(IRenderBackend& backend, uint32_t key,
                                              const RenderTargetDesc& desc, bool* recreated) {
    if (recreated) *recreated = false;
    if (desc.width <= 0 || desc.height <= 0) {
        Release(backend, key);
        return {};
    }
    auto it = entries_.find(key);
    if (it != entries_.end() && it->second.desc == desc) {
        it->second.lastFrame = frame_;
        return it->second.rt;
    }

    RenderTargetHandle old{};
    if (it != entries_.end()) {
        old = it->second.rt;
        entries_.erase(it);
    }
    if (old.Valid()) backend.DestroyRenderTarget(old);

    Entry entry;
    entry.desc = desc;
    entry.lastFrame = frame_;
    if (desc.depth) {
        entry.rt = backend.CreateDepthTarget(desc.width, desc.height);
    } else {
        entry.rt = backend.CreateRenderTarget(desc.width, desc.height, desc.floatColor,
                                              desc.samples);
        if (entry.rt.Valid()) entry.colorTexture = backend.RenderTargetColorTexture(entry.rt);
    }
    if (recreated) *recreated = true;
    if (!entry.rt.Valid()) return {};
    const RenderTargetHandle handle = entry.rt;
    entries_[key] = entry;
    return handle;
}

RenderTargetHandle RenderTargetCache::Get(uint32_t key) const {
    const auto it = entries_.find(key);
    return it == entries_.end() ? RenderTargetHandle{} : it->second.rt;
}

TextureHandle RenderTargetCache::ColorTexture(uint32_t key) const {
    const auto it = entries_.find(key);
    return it == entries_.end() ? TextureHandle{} : it->second.colorTexture;
}

bool RenderTargetCache::Contains(uint32_t key) const {
    return entries_.find(key) != entries_.end();
}

void RenderTargetCache::Release(IRenderBackend& backend, uint32_t key) {
    const auto it = entries_.find(key);
    if (it == entries_.end()) return;
    if (it->second.rt.Valid()) backend.DestroyRenderTarget(it->second.rt);
    entries_.erase(it);
}

void RenderTargetCache::DestroyAll(IRenderBackend& backend) {
    for (auto& kv : entries_)
        if (kv.second.rt.Valid()) backend.DestroyRenderTarget(kv.second.rt);
    entries_.clear();
}

} // namespace neon::gfx
