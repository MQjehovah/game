#pragma once
#include <cstdint>
#include <vector>
#include "neon/gfx/backend.hpp"
#include "neon/gfx/camera.hpp"
#include "neon/gfx/material.hpp"
#include "neon/math/math.hpp"

namespace neon::gfx {

// Cascaded + point-light shadow subsystem (split out of Renderer). Owns the
// colour-encoded depth shaders, the 3 cascade + 2x6 point-light render targets,
// the recorded caster list and the per-frame passes. The Renderer facade:
//   - collects casters from the draw paths (RecordCaster, when Recording() &&
//     Enabled() && the material is opaque),
//   - triggers the pass with RunPass (from SetCamera / RefreshShadowPass),
//   - reads the resulting maps / splits back for the lit shader's per-frame
//     scene uniforms (LightViewProj/CascadeSplits/ShadowDepthTex/...).
//
// RunPass takes the current camera / aspect / sun direction plus the scene's
// point lights (positions + radii) as parameters - the shadow system owns no
// scene state. It also bumps the renderer's per-frame scene-uniform stamp
// (SetSceneUniformStamp) when a point-light pass actually ran, matching the
// old `++sceneUniformStamp_` in RunPointShadowPass.
class ShadowSystem {
public:
    static constexpr int kShadowCascades = 3;
    static constexpr int kShadowMapSize = 2048;
    // Point-light shadows: the first kShadowPointLights point lights each get 6
    // faces (2D maps; layered cubemap FBOs are unreliable on the tested Intel
    // driver). The lit shader computes the face + uv from the fragment->light
    // direction and samples the matching 2D map.
    static constexpr int kShadowPointLights = 2;
    static constexpr int kPointShadowSize = 512;
    static constexpr float kPointShadowNear = 0.1f;

    // One recorded shadow caster per 3D draw call. Exactly one of models/bones
    // is non-empty: plain meshes use neither, instanced use `models`, skinned
    // use `bones`. bounds is the mesh AABB in object space (used to
    // painter-sort casters since the colour-encoded shadow pass has no depth
    // buffer - the window/FBO depth path is broken on some Intel drivers).
    struct ShadowDraw {
        MeshHandle mesh;
        math::Mat4 model;
        std::vector<math::Mat4> models;
        std::vector<math::Mat4> bones;
        int boneCount = 0;
        math::AABB bounds;
        // Owning material (albedo/roughness/metallic/...) so the G-buffer pass
        // can redraw the caster through ApplyMaterial and emit the real indirect
        // radiance + roughness. Default-constructed for pure shadow casters.
        Material material;
    };
    // Painter's-order key used to sort shadow casters (the colour-encoded
    // shadow pass has no depth buffer). Stored in a member vector so the
    // per-frame shadow passes do not allocate.
    struct ShadowSortKey {
        const ShadowDraw* draw;
        float z;
        float extent;
    };
    // Cascade-INDEPENDENT per-caster data (world centre + extent bucket),
    // computed once per RunPass instead of once per cascade.
    struct CasterKey {
        const ShadowDraw* draw;
        math::Vec3 center;
        float extent; // already bucketed (log2 of world extent)
        math::AABB bounds; // world-space AABB, used for per-cascade frustum culling
    };

    ShadowSystem() = default;
    ~ShadowSystem() = default;

    void SetBackend(IRenderBackend* backend) { backend_ = backend; }
    void SetSceneUniformStamp(uint64_t* stamp) { sceneUniformStamp_ = stamp; }
    // Creates the depth/point-depth shaders + the shadow render targets and
    // runs the FBO capability self-tests. Gated on SetShadowsEnabled(false)
    // having been called (shadowsForcedOff_): the shaders are always created,
    // but the targets + capability test are skipped, leaving csmEnabled_/
    // pointShadowsEnabled_ false (CPU projected-shadow fallback). `probeQuad`
    // (NDC unit quad) and `unlitShader` (flat program) are owned by the
    // Renderer and only used by the self-test.
    void Init(IRenderBackend& backend, MeshHandle probeQuad, ShaderHandle unlitShader);
    void Shutdown(IRenderBackend& backend);
    // Frame reset (Renderer::BeginFrame): clears the "maps valid" latches.
    void BeginFrame();

    // Shadow enablement + caster recording.
    void SetShadowsEnabled(bool enabled);
    bool Enabled() const { return csmEnabled_; }
    // Runtime point-light shadow toggle (quality presets / scripts). Targets
    // stay allocated; this only gates whether RunPointShadowPass runs.
    void SetPointShadowsEnabled(bool enabled) {
        pointShadowsRequested_ = enabled;
        pointShadowsEnabled_ = pointShadowsTargetsValid_ && enabled;
    }
    void SetShadowRecording(bool enabled) { shadowRecording_ = enabled; }
    bool Recording() const { return shadowRecording_; }
    // True when a shadow pass already ran for this frame (SetCamera checks it
    // to avoid running the pass twice per frame).
    bool ShadowPassRanThisFrame() const { return shadowPassRanThisFrame_; }
    void RecordCaster(const ShadowDraw& draw) { shadowCasters_.push_back(draw); }
    // True while casters recorded last frame are still waiting to be consumed by
    // RunPass. A host re-running the pass (Renderer::RefreshShadowPass) must not
    // clear the cascades with an EMPTY list - that would leave the maps blank for
    // the main pass that is about to sample them.
    bool HasRecordedCasters() const { return !shadowCasters_.empty(); }
    // True once at least one pass has rendered (and thereby cleared) the cascade
    // maps, i.e. they hold defined values and can safely be sampled even if a
    // later frame has no casters to draw.
    bool MapsInitialized() const { return csmActive_; }

    // Re-runs the cascade + point-light shadow passes for `camera`. Called from
    // Renderer::SetCamera (once per frame) and Renderer::RefreshShadowPass
    // (always, for a changed render camera). Consumes and clears the recorded
    // casters.
    void RunPass(const Camera& camera, float aspect, const math::Vec3& sunDir,
                 const math::Vec3* pointPos, const float* pointRadius, int pointCount);

    // Public API forwards + per-frame scene-uniform reads.
    bool CsmActive() const { return csmActive_; }
    int ShadowSize() const { return shadowSize_; }
    // Cascade shadow-map resolution (per cascade). Recreates the cascade targets
    // when the system is already initialized, so quality presets can trade
    // shadow sharpness for fill rate at runtime. Clamped to [256, 4096].
    void SetShadowSize(int size);
    // Shadow coverage distance (world units along the camera forward axis). 0
    // means "use the camera far plane". Clamping the cascades to a short range
    // is the single biggest shadow-quality win in a MOBA-style overhead camera:
    // the same 1024-texel map then covers ~120 units instead of the whole 800
    // unit far plane, so texel density goes up by an order of magnitude.
    void SetShadowDistance(float distance) { shadowDistance_ = distance > 0.0f ? distance : 0.0f; }
    float ShadowDistance() const { return shadowDistance_; }
    // PSSM lambda (0 = uniform splits, 1 = fully logarithmic). See
    // ComputeCascadeSplitsPSSM.
    void SetCascadeLambda(float lambda) { cascadeLambda_ = lambda; }
    float CascadeLambda() const { return cascadeLambda_; }
    bool PointShadowsEnabled() const { return pointShadowsEnabled_; }
    bool PointShadowsActive() const { return pointShadowsActive_; }
    const math::Mat4* LightViewProj() const { return lightViewProj_; }
    const float* CascadeSplits() const { return cascadeSplits_; }
    // World size of one texel of each cascade's shadow map (normal-offset bias).
    const float* CascadeTexelWorld() const { return cascadeTexelWorld_; }
    const TextureHandle* ShadowDepthTex() const { return shadowDepthTex_; }
    const TextureHandle* PointShadowDepthTex() const { return &pointShadowDepthTex_[0][0]; }
    // The skinned depth program is shared with the SSAO depth pre-pass in the
    // Renderer (DrawSsaoDepthCasters), so it is exposed here.
    ShaderHandle SkinnedDepthShader() const { return depthSkinnedShader_; }

private:
    void DrawShadowCaster(const ShadowDraw& draw, const math::Mat4& lightVP);
    // Computes the per-caster world centre + extent bucket once and expands
    // `sceneBounds` (union of caster world AABBs) in the same pass.
    void BuildCasterKeys(math::AABB& sceneBounds);
    void DrawShadowCastersSorted(const math::Mat4& lightVP,
                                 const math::Frustum* lightFrustum = nullptr);
    void RunPointShadowPass(const math::Vec3* pointPos, const float* pointRadius, int pointCount);
    void DrawPointShadowCastersSorted(int lightIndex, const math::Vec3& lightPos, float range);
    void DrawPointShadowCaster(const ShadowDraw& draw, const math::Mat4& lightVP,
                               const math::Vec3& lightPos, float range);
    bool TestDepthTargetCapability();
    // (Re)creates the per-cascade color-encoded depth targets at shadowSize_.
    // Returns false when any target fails (CSM then stays disabled).
    bool CreateCascadeTargets();
    // Allocates the 6 per-face color-encoded depth targets of each point-light
    // cubemap shadow. Returns false when any target fails (point shadows off).
    bool CreatePointShadowTargets();

    IRenderBackend* backend_ = nullptr;
    uint64_t* sceneUniformStamp_ = nullptr;
    ShaderHandle depthShader_;
    ShaderHandle depthInstancedShader_;
    ShaderHandle depthSkinnedShader_;
    ShaderHandle pointDepthShader_;
    ShaderHandle pointDepthInstancedShader_;
    ShaderHandle pointDepthSkinnedShader_;
    MeshHandle probeQuad_;
    ShaderHandle unlitShader_;

    RenderTargetHandle shadowRT_[kShadowCascades];
    TextureHandle shadowDepthTex_[kShadowCascades];
    int shadowSize_ = kShadowMapSize;
    math::Mat4 lightViewProj_[kShadowCascades];
    float cascadeTexelWorld_[kShadowCascades] = {0.0f, 0.0f, 0.0f};
    float cascadeSplits_[kShadowCascades + 1] = {0.1f, 20.0f, 60.0f, 100.0f};
    // 150 world units by default: with the old uniform splits the first cascade
    // spanned 160 of an 800 unit far plane, so a 1024 map gave ~0.3 world units
    // per texel and unit shadows were a blocky slab. Capping the range costs
    // nothing visible (shadows that far out are sub-pixel) and buys roughly an
    // order of magnitude of texel density where the player actually looks.
    float shadowDistance_ = 150.0f;
    float cascadeLambda_ = 0.75f;
    bool csmEnabled_ = false;
    bool csmActive_ = false;
    bool shadowsForcedOff_ = false;
    bool shadowPassRanThisFrame_ = false;
    bool shadowRecording_ = true;
    // True when the cascade FBOs carry a depth attachment AND the backend's
    // depth buffer works, so SetDepthTest(true, true) resolves occlusion per
    // texel. False keeps the painter's-order fallback (no depth buffer).
    bool depthTestedCascades_ = false;
    std::vector<ShadowDraw> shadowCasters_;

    RenderTargetHandle pointShadowRT_[kShadowPointLights][6];
    TextureHandle pointShadowDepthTex_[kShadowPointLights][6];
    math::Mat4 pointLightViewProj_[kShadowPointLights][6];
    bool pointShadowsEnabled_ = false;
    bool pointShadowsActive_ = false;
    // Points shadows are on unless a quality preset / script opts out; the
    // actual enabled flag also requires the targets to have been created.
    bool pointShadowsRequested_ = true;
    bool pointShadowsTargetsValid_ = false;
    // True when the point-light face maps carry a depth attachment AND the
    // backend's depth buffer works, so the pass can depth-TEST (nearest surface
    // per texel) instead of painter-sorting far->near.
    bool depthTestedPointShadows_ = false;

    // Reusable per-frame scratch buffers (kept out of the hot path's per-call
    // allocations): painter's-order sort keys + caster centres + flattened
    // bone matrices.
    std::vector<ShadowSortKey> shadowSortKeys_;
    std::vector<CasterKey> casterKeys_;
    std::vector<float> boneUniformFlat_;
};

} // namespace neon::gfx
