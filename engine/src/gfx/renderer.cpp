#include "neon/gfx/renderer.hpp"

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdlib>
#include <cstring>

#include "neon/core/log.hpp"
#include "neon/core/profiler.hpp"
#include "neon/gfx/bloom.hpp"
#include "neon/gfx/builtin_shaders.hpp"
#include "gl_shaders.hpp" // GL transform of the single-source shaders
#include "neon/gfx/fog.hpp"
#include "neon/gfx/ssao.hpp"
#include "neon/gfx/ssr.hpp"
#include "neon/gfx/volumetric.hpp"
#include "neon/gfx/skybox.hpp"

// Step E: Halton(2,3) sub-pixel jitter helper (defined below with the TAA code).
namespace neon::gfx { static math::Vec2 TaaJitterOffset(int index); }

namespace neon::gfx {
namespace {

// Inverse-transpose of the upper 3x3 of a model matrix (normal matrix).
math::Mat4 NormalMatrix(const math::Mat4& m) {
    float a00 = m.m[0], a01 = m.m[1], a02 = m.m[2];
    float a10 = m.m[4], a11 = m.m[5], a12 = m.m[6];
    float a20 = m.m[8], a21 = m.m[9], a22 = m.m[10];
    float det = a00 * (a11 * a22 - a12 * a21) - a01 * (a10 * a22 - a12 * a20) +
                a02 * (a10 * a21 - a11 * a20);
    math::Mat4 r;
    if (std::fabs(det) < 1e-8f) return r;
    float invDet = 1.0f / det;
    r.m[0] = (a11 * a22 - a12 * a21) * invDet;
    r.m[1] = (a02 * a21 - a01 * a22) * invDet;
    r.m[2] = (a01 * a12 - a02 * a11) * invDet;
    r.m[4] = (a12 * a20 - a10 * a22) * invDet;
    r.m[5] = (a00 * a22 - a02 * a20) * invDet;
    r.m[6] = (a02 * a10 - a00 * a12) * invDet;
    r.m[8] = (a10 * a21 - a11 * a20) * invDet;
    r.m[9] = (a01 * a20 - a00 * a21) * invDet;
    r.m[10] = (a00 * a11 - a01 * a10) * invDet;
    return r;
}

} // namespace

Renderer::~Renderer() { Shutdown(); }

bool Renderer::Init(platform::IWindow* window) {
    window_ = window;
    backend_ = CreateOpenGLBackend();
#if defined(NEON_ENABLE_VULKAN)
    if (backendName_ == "vulkan") {
        backend_ = CreateVulkanBackend();
    }
#endif
    if (!backend_) {
        backend_ = CreateOpenGLBackend();
    }
    // Render thread: wrap the real (GL) backend so every call is marshaled to
    // a dedicated thread that owns the window's GL context. Disabled for
    // Vulkan (the shared-context migration is GL-specific).
    if (renderThreadEnabled_ && backend_->Name()[0] == 'O') {  // "OpenGL 3.3"
        backend_ = std::make_unique<ThreadedBackend>(std::move(backend_));
    }
    if (!backend_ || !backend_->Init(window)) {
        NEON_LOG_CAT(neon::core::LogCategory::Gfx, neon::core::LogLevel::Error,
                     "Renderer: %s backend initialization failed",
                     backendName_ == "vulkan" ? "Vulkan" : "OpenGL");
        return false;
    }
    ConnectSubsystems();
    InitBuiltinResources();

    screenW_ = window_->Width();
    screenH_ = window_->Height();
    draw2d_.Resize(screenW_, screenH_);
    // Background GPU-upload worker on a shared GL context (resource context).
    // OpenGL-only (the shared-context abstraction is GL-specific); optional �?
    // on platforms without shared-context support Start() fails and uploads
    // stay on the main thread.
    const char* bn = backend_->Name();
    if (bn && std::strncmp(bn, "OpenGL", 6) == 0) {
        uploadThread_ = std::make_unique<UploadThread>();
        if (!uploadThread_->Start(window_)) uploadThread_.reset();
    }
    return true;
}

void Renderer::AttachBackendForTesting(std::unique_ptr<IRenderBackend> backend) {
    backend_ = std::move(backend);
    ConnectSubsystems();
}

void Renderer::ConnectSubsystems() {
    shadowSystem_.SetBackend(backend_.get());
    shadowSystem_.SetSceneUniformStamp(&sceneUniformStamp_);
    sceneState_.SetBackend(backend_.get());
    sceneState_.SetSceneUniformStamp(&sceneUniformStamp_);
    draw2d_.SetBackend(backend_.get());
}

void Renderer::Shutdown() {
    if (!backend_) return;
    taa_.Shutdown(*backend_, /*keepShader=*/false);
    // Stop the background upload worker before destroying any shared GL
    // resources or the window's context (the worker holds the shared context).
    if (uploadThread_) {
        uploadThread_->Shutdown();
        uploadThread_.reset();
    }
    if (Program("lit").Valid()) backend_->DestroyShader(Program("lit"));
    if (Program("lit_skinned").Valid()) backend_->DestroyShader(Program("lit_skinned"));
    if (Program("gbuffer").Valid()) backend_->DestroyShader(Program("gbuffer"));
    if (Program("gbuffer_skinned").Valid()) backend_->DestroyShader(Program("gbuffer_skinned"));
    if (Program("gbuffer_instanced").Valid()) backend_->DestroyShader(Program("gbuffer_instanced"));
    if (Program("unlit").Valid()) backend_->DestroyShader(Program("unlit"));
    if (Program("decal").Valid()) backend_->DestroyShader(Program("decal"));
    if (Program("velocity").Valid()) backend_->DestroyShader(Program("velocity"));
    if (Program("lines").Valid()) backend_->DestroyShader(Program("lines"));
    if (Program("lit_instanced").Valid()) backend_->DestroyShader(Program("lit_instanced"));
    if (Program("unlit_instanced").Valid()) backend_->DestroyShader(Program("unlit_instanced"));
    if (brightPassShader_.Valid()) backend_->DestroyShader(brightPassShader_);
    if (blurShader_.Valid()) backend_->DestroyShader(blurShader_);
    if (ssrBlurShader_.Valid()) backend_->DestroyShader(ssrBlurShader_);
    if (downsampleShader_.Valid()) backend_->DestroyShader(downsampleShader_);
    if (upsampleAddShader_.Valid()) backend_->DestroyShader(upsampleAddShader_);
    if (compositeShader_.Valid()) backend_->DestroyShader(compositeShader_);
    transientTargets_.DestroyAll(*backend_);
    if (probeQuadMesh_.Valid()) backend_->DestroyMesh(probeQuadMesh_);
    if (postQuadMesh_.Valid()) backend_->DestroyMesh(postQuadMesh_);
    shadowSystem_.Shutdown(*backend_);
    sceneState_.Shutdown(*backend_);
    draw2d_.Shutdown(*backend_);
    DestroyHdrTargets();
    if (white_.Valid()) backend_->DestroyTexture(white_);
    backend_->Shutdown();
    backend_.reset();
}

void Renderer::InitBuiltinResources() {
    unsigned char whitePx[4] = {255, 255, 255, 255};
    TextureDesc whiteDesc;
    whiteDesc.width = 1;
    whiteDesc.height = 1;
    whiteDesc.rgba = whitePx;
    white_ = backend_->CreateTexture(whiteDesc);

    shaders_["lit"] = backend_->CreateShader(kLitVertexShader, kLitFragmentShader, "lit");
    // Water: a dedicated program (single-source water.frag; the GL backend uses
    // the generated GL transform, the VK backend the precompiled SPIR-V).
    shaders_["water"] = backend_->CreateShader(kLitVertexShader, gl::kWaterFrag, "water");
    NEON_LOG_CAT(neon::core::LogCategory::Gfx, neon::core::LogLevel::Info,
                 "Renderer: water shader %s", Program("water").Valid() ? "ok" : "FAILED");
    // Helper: create a program with an optional preprocessor define injected
    // right after #version (GLSL requires #version first). The VK backend
    // ignores the sources and resolves the name from its SPIR-V table, so the
    // same call registers "lit_skinned"/"gbuffer*"/... there too.
    auto createShader = [this](const char* name, const char* vert, const char* frag,
                               const char* define = nullptr) {
        std::string v = vert ? vert : "";
        std::string f = frag ? frag : "";
        if (define) {
            const size_t vp = v.find("#version");
            if (vp != std::string::npos) v.insert(v.find('\n', vp) + 1, define);
            const size_t fp = f.find("#version");
            if (fp != std::string::npos) f.insert(f.find('\n', fp) + 1, define);
        }
        shaders_[name] = backend_->CreateShader(v.c_str(), f.c_str(), name);
    };
    createShader("lit_skinned", kLitVertexShader, kLitFragmentShader, "#define SKINNED 1\n");
    shaders_["unlit"] = backend_->CreateShader(kUnlitVertexShader, kUnlitFragmentShader, "unlit");
    createShader("lit_terrain", kLitVertexShader, kLitFragmentShader, "#define TERRAIN_SPLAT 1\n");
    createShader("lit_terrain_layers", kLitVertexShader, kLitFragmentShader, "#define TERRAIN_LAYERS 1\n");
    shaders_["lines"] = backend_->CreateShader(kLineVertexShader, kLineFragmentShader, "lines");
    createShader("gbuffer", kLitVertexShader, kLitFragmentShader, "#define GBUFFER 1\n");
    createShader("gbuffer_skinned", kLitVertexShader, kLitFragmentShader,
                 "#define SKINNED 1\n#define GBUFFER 1\n");
    createShader("gbuffer_instanced", kLitInstancedVertexShader, kLitFragmentShader,
                 "#define GBUFFER 1\n");
    shaders_["lit_instanced"] =
        backend_->CreateShader(kLitInstancedVertexShader, kLitFragmentShader, "lit_instanced");
    shaders_["unlit_instanced"] =
        backend_->CreateShader(kUnlitInstancedVertexShader, kUnlitFragmentShader, "unlit_instanced");
    shaders_["unlit_instanced_colored"] =
        backend_->CreateShader(kUnlitInstancedColoredVertexShader,
                               kUnlitInstancedColoredFragmentShader, "unlit_instanced_colored");
    shaders_["particle_soft"] = backend_->CreateShader(kParticleSoftVertexShader,
                                                       kParticleSoftFragmentShader,
                                                       "particle_soft");
    // Atlas/flipbook billboard variant (per-instance UV rectangle). Invalid on
    // backends that resolve shaders by name without this program registered (the
    // Vulkan table), in which case DrawBillboards falls back to the plain
    // instanced-coloured program (no flipbook, everything else identical).
    shaders_["particle"] = backend_->CreateShader(kParticleVertexShader,
                                                  kUnlitInstancedColoredFragmentShader, "particle");
    // Depth-projected ground decal (Material::decal). Registered as "decal";
    // backends that resolve programs by name without this entry leave it invalid
    // and DrawDecal degrades to the plain unlit quad.
    shaders_["decal"] = backend_->CreateShader(kDecalVertexShader, kDecalFragmentShader, "decal");
    // Step E2 motion vectors for TAA (see DrawMesh's prevModel overload). A
    // backend without this program simply leaves it invalid and the velocity
    // target is never allocated -> the resolve keeps using depth reprojection.
    shaders_["velocity"] =
        backend_->CreateShader(kVelocityVertexShader, kVelocityFragmentShader, "velocity");
    billboardQuad_ = Mesh::CreateQuad(*this, 1.0f, 1.0f, "billboard");

    // Post-processing shaders (HDR + bloom). Sources live in bloom.hpp so the
    // pure math and the shader tokens are unit-testable headlessly.
    brightPassShader_ =
        backend_->CreateShader(kPostVertexShader, kBrightPassFragmentShader, "bloom_bright");
    blurShader_ = backend_->CreateShader(kPostVertexShader, kBlurFragmentShader, "bloom_blur");
    downsampleShader_ =
        backend_->CreateShader(kPostVertexShader, kDownsampleFragmentShader, "bloom_downsample");
    upsampleAddShader_ =
        backend_->CreateShader(kPostVertexShader, kUpsampleAddFragmentShader, "bloom_upsample_add");
    luminanceShader_ =
        backend_->CreateShader(kPostVertexShader, kLuminanceShader, "autoexposure_lum");
    luminanceReduceShader_ =
        backend_->CreateShader(kPostVertexShader, kLuminanceReduceShader, "autoexposure_avg");
    exposureAdaptShader_ =
        backend_->CreateShader(kPostVertexShader, kExposureAdaptShader, "autoexposure_adapt");
    compositeShader_ =
        backend_->CreateShader(kPostVertexShader, kCompositeFragmentShader, "bloom_composite");
    fxaaShader_ = backend_->CreateShader(kPostVertexShader, kFxaaFragmentShader, "fxaa");
    NEON_LOG_CAT(neon::core::LogCategory::Gfx, neon::core::LogLevel::Info,
                 "Renderer: bloom shaders %s",
                 (brightPassShader_.Valid() && blurShader_.Valid() && downsampleShader_.Valid() &&
                  upsampleAddShader_.Valid() && compositeShader_.Valid())
                     ? "ok"
                     : "FAILED");
    // G1-5 SSAO: the AO + blur programs. The depth pass reuses the shadow
    // depth shaders with the main-camera VP (colour-encoded gl_FragCoord.z).
    ssaoDepthShader_ = backend_->CreateShader(kSsaoDepthVertexShader, kSsaoDepthFragmentShader,
                                              "ssao_depth");
    ssaoDepthSkinnedShader_ = backend_->CreateShader(
        kSsaoDepthSkinnedVertexShader, kSsaoDepthFragmentShader, "ssao_depth_skinned");
    ssaoDepthMeshShader_ = backend_->CreateShader(kSsaoDepthMeshVertexShader,
                                                  kSsaoDepthFragmentShader, "ssao_depth_mesh");
    ssaoShader_ = backend_->CreateShader(kPostVertexShader, kSsaoFragmentShader, "ssao");
    depthEncodeShader_ =
        backend_->CreateShader(kPostVertexShader, kDepthEncodeFragmentShader, "depth_encode");
    ssaoBlurShader_ =
        backend_->CreateShader(kPostVertexShader, kSsaoBlurFragmentShader, "ssao_blur");
    volumetricShader_ =
        backend_->CreateShader(kPostVertexShader, kVolumetricFragmentShader, "volumetric");
    ssrShader_ = backend_->CreateShader(kPostVertexShader, kSsrFragmentShader, "ssr");
    ssrBlurShader_ =
        backend_->CreateShader(kPostVertexShader, kSsrBlurFragmentShader, "ssr_blur");
    shaders_["skybox"] = backend_->CreateShader(kSkyboxVertexShader, kSkyboxFragmentShader, "skybox");
    NEON_LOG_CAT(neon::core::LogCategory::Gfx, neon::core::LogLevel::Info,
                 "Renderer: SSAO/SSR/volumetric shaders %s",
                 (ssaoShader_.Valid() && ssaoBlurShader_.Valid() && volumetricShader_.Valid() &&
                  ssrShader_.Valid())
                     ? "ok"
                     : "FAILED");
    if (std::getenv("NEON_NO_BLOOM")) {
        NEON_LOG_CAT(neon::core::LogCategory::Gfx, neon::core::LogLevel::Warn,
                     "Renderer: bloom disabled by NEON_NO_BLOOM");
        bloomEnabled_ = false;
    }
    // Diagnostic override for A/B screenshot diffs (same role as NEON_NO_BLOOM):
    // disables CSM so a render can be diffed against the same frame with shadows
    // on, which isolates the shadow contribution without touching scene data.
    if (std::getenv("NEON_NO_SHADOWS")) {
        NEON_LOG_CAT(neon::core::LogCategory::Gfx, neon::core::LogLevel::Warn,
                     "Renderer: shadows disabled by NEON_NO_SHADOWS");
        shadowSystem_.SetShadowsEnabled(false);
    }

    // NDC unit quad used by the FBO capability self-test.
    const Vertex3D quadVerts[4] = {
        {{-1, -1, 0}, {}, {}, {1, 1, 1, 1}, {0, 0, 0, 0}, {0, 0, 0, 0}},
        {{1, -1, 0}, {}, {}, {1, 1, 1, 1}, {0, 0, 0, 0}, {0, 0, 0, 0}},
        {{1, 1, 0}, {}, {}, {1, 1, 1, 1}, {0, 0, 0, 0}, {0, 0, 0, 0}},
        {{-1, 1, 0}, {}, {}, {1, 1, 1, 1}, {0, 0, 0, 0}, {0, 0, 0, 0}},
    };
    const uint16_t quadIndices[6] = {0, 1, 2, 0, 2, 3};
    probeQuadMesh_ = backend_->CreateMesh(quadVerts, 4, quadIndices, 6);

    // Fullscreen NDC quad with texture coordinates for the post passes.
    const Vertex3D postVerts[4] = {
        {{-1, -1, 0}, {}, {0, 0}, {1, 1, 1, 1}, {0, 0, 0, 0}, {0, 0, 0, 0}},
        {{1, -1, 0}, {}, {1, 0}, {1, 1, 1, 1}, {0, 0, 0, 0}, {0, 0, 0, 0}},
        {{1, 1, 0}, {}, {1, 1}, {1, 1, 1, 1}, {0, 0, 0, 0}, {0, 0, 0, 0}},
        {{-1, 1, 0}, {}, {0, 1}, {1, 1, 1, 1}, {0, 0, 0, 0}, {0, 0, 0, 0}},
    };
    postQuadMesh_ = backend_->CreateMesh(postVerts, 4, quadIndices, 6);

    // 2D overlay: UI program + batch buffers (DrawBatch2D).
    draw2d_.Init(*backend_, white_);

    // HDR float-target capability (independent of the shadow path, so
    // --no-shadows still gets HDR + bloom). If the driver cannot render into a
    // half-float FBO, the renderer falls back to the legacy direct-to-backbuffer
    // flow and bloom is skipped.
    hdrEnabled_ = TestFloatTargetCapability();
    NEON_LOG_CAT(neon::core::LogCategory::Gfx,
                 hdrEnabled_ ? neon::core::LogLevel::Info : neon::core::LogLevel::Warn,
                 "Renderer: HDR float-target pipeline %s (bloom %s)",
                 hdrEnabled_ ? "ACTIVE" : "UNAVAILABLE (legacy backbuffer path)",
                 hdrEnabled_ && bloomEnabled_ ? "on" : "off");

    // MSAA on the HDR scene target (Task 3.7): gated on the float path AND the
    // multisample FBO + blit-resolve self-test. A failure (or --no-msaa) keeps
    // the single-sample HDR target, so every fallback still composites.
    if (hdrEnabled_ && msaaRequested_) {
        msaaEnabled_ = TestMsaaCapability();
        if (!msaaEnabled_) {
            NEON_LOG_CAT(neon::core::LogCategory::Gfx, neon::core::LogLevel::Warn,
                         "Renderer: MSAA unavailable -> single-sample HDR path");
        }
    } else if (hdrEnabled_ && !msaaRequested_) {
        NEON_LOG_CAT(neon::core::LogCategory::Gfx, neon::core::LogLevel::Info,
                     "Renderer: MSAA disabled by flag -> single-sample HDR path");
    }

    // Shadow subsystem: depth/point-depth shaders + cascade/point render
    // targets + the FBO capability self-tests (ShadowSystem).
    shadowSystem_.Init(*backend_, probeQuadMesh_, Program("unlit"));
}

void Renderer::BeginFrame(const Color& clearColor, float clearDepth) {
    if (backend_) backend_->BeginFrame();
    ++sceneUniformStamp_; // B1: a new frame invalidates the scene uniform cache
    skyTime_ += 1.0f / 60.0f; // cloud drift clock (close enough for a sky)
    stats_ = RenderStats{};
    shadowSystem_.BeginFrame();
    // Previous frame's post graph is fully consumed (the composite pass sampled
    // its finals); return its exported/pooled targets and clear the "already
    // composited this frame" latch.
    postGraph_.ResetFrame();
    if (backend_) transientTargets_.BeginFrame(*backend_);
    ssaoCasters_.clear();
    softDepthReady_ = false;
    waterPresent_ = false;
    transparentGrabbed_ = false;
    // Motion vectors recorded by a frame that never reached its composite (an
    // early-out capture path) must not leak into this frame's velocity pass.
    velocityBatch_.clear();
    screenW_ = window_ ? window_->Width() : screenW_;
    screenH_ = window_ ? window_->Height() : screenH_;
    draw2d_.Resize(screenW_, screenH_);
    UpdateDynamicResolution(); // Step D: may change the render scale this frame
    // Step E: advance the sub-pixel jitter once per frame (idempotent across
    // multiple SetCamera calls in the same frame).
    if (taaEnabled_) jitterPixels_ = TaaJitterOffset(taaFrame_++);
    else jitterPixels_ = {0.0f, 0.0f};
    RebuildHdrTargets();
    if (hdrEnabled_ && HdrTarget().Valid()) {
        // Scene + sky draw into the (multisample when MSAA is active) HDR
        // target; the final composite (bloom -> backbuffer) happens in
        // EndFrame / CaptureFrame after resolving the MSAA samples.
        RebindMainTarget();
        // The HDR target may be smaller than the window (render scale < 1):
        // render into it at ITS size, the composite upscales to the window.
        backend_->SetViewport(0, 0, hdrW_, hdrH_);
        backend_->Clear(clearColor, clearDepth);
        if (velocityEnabled_ && VelocityTarget().Valid()) {
            // Zero-filled: alpha 0 means "no moving object covers this pixel",
            // so the resolve falls back to depth reprojection there.
            backend_->BindRenderTarget(VelocityTarget());
            backend_->SetViewport(0, 0, hdrW_, hdrH_);
            backend_->Clear({0.0f, 0.0f, 0.0f, 0.0f}, 1.0f);
            RebindMainTarget();
            backend_->SetViewport(0, 0, hdrW_, hdrH_);
        }
    } else {
        backend_->BindDefaultTarget();
        backend_->SetViewport(0, 0, screenW_, screenH_);
        backend_->Clear(clearColor, clearDepth);
    }
}

void Renderer::EndFrame() {
    CompositeFrame();
    backend_->EndFrame();
}

void Renderer::SetCamera(const Camera& camera, float aspect) {
    ++sceneUniformStamp_; // B1: scene uniforms (view/proj/camPos) changed
    sceneState_.SetCamera(camera, aspect);
    // Step E: bake the frame's sub-pixel jitter into the projection so the
    // whole frame (scene, shadow cascades, depth pre-pass) shares one offset.
    if (taaEnabled_) sceneState_.SetProjectionJitter(jitterPixels_.x, jitterPixels_.y, hdrW_, hdrH_);
    // Render the cascade shadow maps now: they are sampled by the main-pass
    // draws that follow this SetCamera. Uses the previous frame's recorded
    // casters (one frame of staleness, imperceptible) and the current camera.
    // Guard mirrors RefreshShadowPass: an offscreen tool render (thumbnail,
    // model preview) that calls SetCamera must not consume-and-clear the
    // pending scene casters and re-render the cascades empty - that wiped the
    // shadows for the following main frame (surfaces popping lit/dark).
    // Recording()==false marks exactly those tool renders (they disable
    // caster recording), so a suppressed shadow pass here also stops the
    // model preview from overwriting the scene's cascades with ITS tiny
    // close-up camera every frame.
    if (shadowSystem_.Enabled() && shadowSystem_.Recording() &&
        !shadowSystem_.ShadowPassRanThisFrame() &&
        (shadowSystem_.HasRecordedCasters() || !shadowSystem_.MapsInitialized())) {
        shadowSystem_.RunPass(sceneState_.ActiveCamera(), sceneState_.ViewAspect(),
                              sceneState_.SunDir(), sceneState_.PointPos(),
                              sceneState_.PointRadius(), sceneState_.PointCount());
        // RunPass ends with BindDefaultTarget (shadow FBOs unbound); route the
        // main pass back into the HDR target when active.
        RebindMainTarget();
        // Both rebinds reset the backend viewport to the target's full size.
        // Restore the active scene viewport (a dock sub-rect in the editor)
        // so the main pass still rasterizes into the intended rect - hosts
        // that render into a sub-viewport (e.g. the 2D playtest) would
        // otherwise see the scene stretched/offset to the full window.
        // When render scaling is active the target is smaller than the window
        // and RebindMainTarget's full-target viewport is already the right one
        // (a full-window scene viewport scales to exactly that rect).
        RestoreSceneViewport();
    }
}

void Renderer::RefreshShadowPass() {
    // Re-run the cascade shadow pass for the current camera even when a shadow
    // pass already ran this frame (e.g. the editor pre-ran one with its free
    // orbit camera before play resolved the game camera). This keeps the light
    // frusta locked to the ACTUAL render view so orbiting the editor camera
    // slides the shadows incorrectly.
    if (!shadowSystem_.Enabled()) return;
    // The caster list is recorded by the MAIN pass (one frame of staleness) and
    // consumed by the first RunPass of a frame. A host calling this a second
    // time - or before any caster has ever been recorded - would otherwise clear
    // every cascade to 'far' with nothing drawn and wipe out the dynamic shadows
    // for the whole frame.
    if (!shadowSystem_.HasRecordedCasters() && shadowSystem_.MapsInitialized()) return;
    shadowSystem_.RunPass(sceneState_.ActiveCamera(), sceneState_.ViewAspect(),
                          sceneState_.SunDir(), sceneState_.PointPos(),
                          sceneState_.PointRadius(), sceneState_.PointCount());
    RebindMainTarget();
    if (draw2d_.SceneViewportActive() && EffectiveRenderScale() == 1.0f) {
        const math::Rect2& vp = draw2d_.SceneViewport();
        backend_->SetViewport(static_cast<int>(vp.x), static_cast<int>(vp.y),
                              static_cast<int>(vp.w), static_cast<int>(vp.h));
    }
}

void Renderer::SetSky(const Color& top, const Color& horizon) {
    sceneState_.SetSky(top, horizon);
}

void Renderer::SetIblStrength(float strength) {
    sceneState_.SetIblStrength(strength);
}

void Renderer::SetFog(const Color& color, float start, float end) {
    sceneState_.SetFog(color, start, end);
}

void Renderer::SetDirectionalLight(const math::Vec3& direction, const Color& color,
                                   float ambientStrength) {
    sceneState_.SetDirectionalLight(direction, color, ambientStrength);
}

void Renderer::SetAmbientLight(const Color& color, float strength) {
    sceneState_.SetAmbientLight(color, strength);
}

void Renderer::SetShadowsEnabled(bool enabled) {
    shadowSystem_.SetShadowsEnabled(enabled);
}

void Renderer::SetBloomEnabled(bool enabled) {
    bloomEnabled_ = enabled;
}

void Renderer::SetBloomParams(float threshold, float strength) {
    bloomThreshold_ = threshold;
    bloomStrength_ = strength;
}

void Renderer::SetBloomWidth(float width) { bloomWidth_ = width > 0.0f ? width : 1.0f; }

void Renderer::SetLightProbes(TextureHandle atlas, const math::AABB& bounds, int res,
                              float maxIrradiance) {
    lightProbeAtlas_ = atlas;
    lightProbeBounds_ = bounds;
    lightProbeRes_ = res;
    lightProbeMaxIrr_ = maxIrradiance > 0.0f ? maxIrradiance : 1.0f;
    if (atlas.Valid()) NEON_LOG_CAT(neon::core::LogCategory::Gfx, neon::core::LogLevel::Info,
                                    "Renderer: light-probe GI atlas bound (%dx%d grid, res=%d)",
                                    bounds.max.x - bounds.min.x, bounds.max.z - bounds.min.z, res);
}

bool Renderer::BakeLightProbes(const math::AABB& bounds, int res, const ProbeLightInput& input) {
    std::vector<IrradianceProbe> probes;
    if (BuildProbeField(bounds, res, input, probes) == 0) return false;
    // Scale the LDR atlas by the largest probe irradiance so the brightest probe
    // maps to 1.0; the shader multiplies back by the same factor.
    float maxIrr = 1e-4f;
    for (const IrradianceProbe& p : probes)
        maxIrr = std::max({maxIrr, std::fabs(p.irradiance.x), std::fabs(p.irradiance.y),
                           std::fabs(p.irradiance.z)});
    std::vector<uint8_t> atlas;
    if (BakeProbeAtlas(probes, res, bounds, maxIrr, atlas) == 0) return false;
    if (auto* backend = Backend()) {
        TextureDesc desc;
        desc.width = res;
        desc.height = res * res;
        desc.rgba = atlas.data();
        desc.filter = Filter::Linear;
        desc.wrap = Wrap::Clamp;
        const TextureHandle tex = backend->CreateTexture(desc);
        if (tex.Valid()) {
            SetLightProbes(tex, bounds, res, maxIrr);
            return true;
        }
    }
    return false;
}

void Renderer::SetExposure(float exposure) {
    if (exposure_ == exposure) return; // called every frame; log only on change
    exposure_ = exposure;
    NEON_LOG_CAT(neon::core::LogCategory::Gfx, neon::core::LogLevel::Info,
                 "Renderer: composite exposure = %.3f", exposure_);
}

void Renderer::SetTonemapEnabled(bool enabled) {
    if (tonemapEnabled_ == enabled) return; // called every frame; log only on change
    tonemapEnabled_ = enabled;
    NEON_LOG_CAT(neon::core::LogCategory::Gfx, neon::core::LogLevel::Info,
                 "Renderer: tonemap %s", enabled ? "enabled" : "disabled (legacy clamp)");
}

void Renderer::ResetAutoExposure() {
    if (!backend_) return;
    postGraph_.ResetAutoExposure(*backend_);
}

void Renderer::SetMsaaEnabled(bool enabled) {
    if (msaaRequested_ == enabled) return; // called every frame; log only on change
    msaaRequested_ = enabled;
    hdrW_ = -1; // force RebuildHdrTargets to apply the change this frame
    NEON_LOG_CAT(neon::core::LogCategory::Gfx, neon::core::LogLevel::Info,
                 "Renderer: MSAA %s", enabled ? "requested" : "disabled by flag");
}

void Renderer::SetMsaaSamples(int samples) {
    if (samples != 0 && samples != 2 && samples != 4 && samples != 8) samples = 4;
    if (samples == msaaSampleRequest_) return;
    msaaSampleRequest_ = samples;
    msaaSamples_ = 0; // force a fresh capability probe for the new count
    hdrW_ = -1;
}

// --- Step D: quality presets + render-scale / dynamic resolution ------------

const char* Renderer::QualityName() const {
    switch (quality_) {
        case Quality::Low: return "low";
        case Quality::Medium: return "medium";
        case Quality::Ultra: return "ultra";
        case Quality::High:
        default: return "high";
    }
}

void Renderer::SetQuality(Quality quality) {
    quality_ = quality;
    // Every knob set here is re-applied explicitly (not "only when it changes")
    // so switching presets is idempotent even after a script overrode one of
    // them. Individual setters remain usable afterwards.
    switch (quality) {
        case Quality::Low:
            SetMsaaEnabled(false);
            shadowSystem_.SetShadowSize(512);
            SetShadowDistance(60.0f);
            SetShadowSoftness(0.6f);
            SetPointShadowsEnabled(false);
            SetSsaoEnabled(false);
            SetVolumetricEnabled(false);
            SetSsrEnabled(false);
            SetBloomEnabled(true);
            SetBloomParams(0.62f, 0.30f);
            SetBloomWidth(1.2f);
            SetRenderScale(0.75f);
            particleBudget_ = 8192;
            break;
        case Quality::Medium:
            SetMsaaEnabled(false);
            shadowSystem_.SetShadowSize(1024);
            SetShadowDistance(90.0f);
            SetShadowSoftness(1.0f);
            SetPointShadowsEnabled(false);
            SetSsaoEnabled(true);
            SetSsaoIntensity(0.8f);
            SetVolumetricEnabled(false);
            SetSsrEnabled(false);
            SetBloomEnabled(true);
            SetBloomParams(0.58f, 0.30f);
            SetBloomWidth(1.4f);
            SetRenderScale(0.9f);
            particleBudget_ = 16384;
            break;
        case Quality::Ultra:
            SetMsaaEnabled(true);
            SetMsaaSamples(8);
            shadowSystem_.SetShadowSize(2048);
            SetShadowDistance(220.0f);
            SetShadowSoftness(1.4f);
            SetPointShadowsEnabled(true);
            SetSsaoEnabled(true);
            SetSsaoIntensity(1.0f);
            SetVolumetricEnabled(true);
            SetVolumetricIntensity(1.0f);
            SetSsrEnabled(true);
            SetSsrIntensity(1.0f);
            SetBloomEnabled(true);
            SetBloomParams(0.55f, 0.34f);
            SetBloomWidth(2.0f);
            SetRenderScale(1.0f);
            SetTaaEnabled(true);
            SetTaaBlend(0.10f);
            SetTaaSharpen(0.55f);
            particleBudget_ = 65536;
            break;
        case Quality::High:
        default:
            SetMsaaEnabled(true);
            SetMsaaSamples(4);
            shadowSystem_.SetShadowSize(2048);
            SetShadowDistance(150.0f);
            SetShadowSoftness(1.0f);
            SetPointShadowsEnabled(true);
            SetSsaoEnabled(true);
            SetSsaoIntensity(1.0f);
            SetVolumetricEnabled(true);
            SetVolumetricIntensity(1.0f);
            SetSsrEnabled(false);
            SetBloomEnabled(true);
            SetBloomParams(0.55f, 0.32f);
            SetBloomWidth(1.6f);
            SetRenderScale(1.0f);
            SetTaaEnabled(true);
            SetTaaBlend(0.12f);
            SetTaaSharpen(0.50f);
            particleBudget_ = 32768;
            break;
    }
    NEON_LOG_CAT(neon::core::LogCategory::Gfx, neon::core::LogLevel::Info,
                 "Renderer: quality preset '%s' (scale %.2f, msaa %s, shadow %d, particles %zu)",
                 QualityName(), renderScale_, msaaRequested_ ? "on" : "off", ShadowMapSize(),
                 particleBudget_);
}

void Renderer::SetRenderScale(float scale) {
    if (scale < 0.4f) scale = 0.4f;
    if (scale > 2.0f) scale = 2.0f;
    if (std::fabs(scale - renderScale_) < 1e-4f) return;
    renderScale_ = scale;
    if (dynScale_ > renderScale_) dynScale_ = renderScale_;
    hdrW_ = -1; // resize the HDR/post targets on the next BeginFrame
}

void Renderer::SetDynamicResolution(bool enabled, float targetFps, float minScale) {
    dynResEnabled_ = enabled;
    dynTargetFps_ = targetFps > 1.0f ? targetFps : 60.0f;
    dynMinScale_ = std::min(std::max(minScale, 0.4f), 1.0f);
    if (enabled && dynScale_ > renderScale_) dynScale_ = renderScale_;
}

void Renderer::SetTaaEnabled(bool enabled) {
    if (taaEnabled_ == enabled) return;
    taaEnabled_ = enabled;
    // Motion vectors only exist to feed the temporal resolve; toggling in
    // RebuildHdrTargets' early-out re-allocates/releases the target for us.
    // NEON_NO_VELOCITY forces the pass off for A/B screenshots (same role as
    // NEON_NO_DECAL_PROJECT / NEON_NO_BLOOM).
    static const bool velocityOff = std::getenv("NEON_NO_VELOCITY") != nullptr;
    velocityEnabled_ = (enabled || motionBlurEnabled_) && !velocityOff;
    taaHistoryValid_ = false;   // never blend across the toggle
    taaFrame_ = 0;
    NEON_LOG_CAT(neon::core::LogCategory::Gfx, neon::core::LogLevel::Info,
                 "Renderer: temporal AA %s (motion vectors %s)", enabled ? "enabled" : "disabled",
                 velocityEnabled_ ? "on" : "off");
}

void Renderer::SetMotionBlurEnabled(bool enabled) {
    motionBlurEnabled_ = enabled;
    // Motion blur consumes the same velocity buffer as TAA; keep it allocated
    // while either is on.
    static const bool velocityOff = std::getenv("NEON_NO_VELOCITY") != nullptr;
    velocityEnabled_ = (taaEnabled_ || motionBlurEnabled_) && !velocityOff;
}

void Renderer::SetTaaBlend(float blend) {
    taaBlend_ = std::min(std::max(blend, 0.02f), 0.6f);
}

void Renderer::SetTaaSharpen(float amount) {
    taaSharpen_ = std::min(std::max(amount, 0.0f), 1.5f);
    taa_.SetSharpen(taaSharpen_);
}

// Halton(2,3) low-discrepancy sub-pixel offsets: the same sequence a TAA
// implementation uses to turn N frames into Nx supersampling.
static math::Vec2 TaaJitterOffset(int index) {
    auto halton = [](int i, int base) {
        float f = 1.0f, r = 0.0f;
        while (i > 0) {
            f /= static_cast<float>(base);
            r += f * static_cast<float>(i % base);
            i /= base;
        }
        return r;
    };
    const int i = index % 8 + 1;
    return {halton(i, 2) - 0.5f, halton(i, 3) - 0.5f};
}

void Renderer::ApplyTaa() {
    taaOutput_ = {};
    if (!taaEnabled_ || !backend_ || !HdrTarget().Valid()) return;
    if (!taa_.Ready() && !taa_.Init(*backend_, hdrW_, hdrH_)) return;
    // Camera-only reprojection needs the resolved main-pass depth, which only
    // exists on the MSAA HDR path; without it temporal AA stays off (logged once
    // by SetTaaEnabled's caller-side state).
    if (!EnsureSoftDepth()) return;
    taa_.SetSharpen(taaSharpen_);
    const TextureHandle depth = backend_->RenderTargetDepthTexture(HdrDepthTarget());
    if (!depth.Valid()) return;
    const bool valid = taaHistoryValid_ && prevViewProjValid_ &&
                       taa_.Width() == hdrW_ && taa_.Height() == hdrH_;
    taaOutput_ = taa_.Resolve(*backend_, HdrTarget(), depth, sceneState_.ViewProjection().Inverse(),
                              prevViewProj_, postQuadMesh_, taaBlend_, valid,
                              VelocityTexture());
    prevViewProj_ = sceneState_.ViewProjection();
    prevViewProjValid_ = true;
    taaHistoryValid_ = taaOutput_.Valid();
    // Resolve left the history FBO bound; put the main target back for the post
    // graph (the composite binds the backbuffer itself).
    RebindMainTarget();
}

float Renderer::EffectiveRenderScale() const {
    // A scene viewport that is SMALLER than the window (the editor's docked
    // sub-rect) maps its pixels 1:1; scaling the HDR target would break that
    // mapping, so pin the scale. A full-window scene viewport (the player, which
    // sets the design-space rect every frame) scales cleanly.
    if (draw2d_.SceneViewportActive()) {
        const math::Rect2& vp = draw2d_.SceneViewport();
        if (vp.w < static_cast<float>(screenW_) - 0.5f ||
            vp.h < static_cast<float>(screenH_) - 0.5f)
            return 1.0f;
    }
    const float s = dynResEnabled_ ? std::min(dynScale_, renderScale_) : renderScale_;
    return std::min(std::max(s, 0.4f), 2.0f);
}

void Renderer::UpdateDynamicResolution() {
    // Frame-to-frame wall time is the only timing signal the backend exposes
    // (there is no GPU timer query). With vsync on, a GPU-bound frame still
    // stretches the swap interval, so this tracks missed budgets well enough to
    // steer the scale.
    const long long ns = std::chrono::duration_cast<std::chrono::nanoseconds>(
                             std::chrono::steady_clock::now().time_since_epoch())
                             .count();
    if (lastFrameClock_ != 0) {
        const double ms = static_cast<double>(ns - lastFrameClock_) / 1.0e6;
        if (ms > 0.05 && ms < 500.0) {
            frameTimeEmaMs_ = frameTimeEmaMs_ <= 0.0 ? ms : frameTimeEmaMs_ * 0.9 + ms * 0.1;
            // Raw (unsmoothed) wall-clock dt for frame-rate independent
            // adaptation curves (auto exposure).
            lastFrameDtSec_ = static_cast<float>(std::min(std::max(ms * 0.001, 0.0005), 0.1));
        }
    }
    lastFrameClock_ = ns;
    if (!dynResEnabled_ || frameTimeEmaMs_ <= 0.0) return;
    const double targetMs = 1000.0 / static_cast<double>(dynTargetFps_);
    float next = dynScale_;
    if (frameTimeEmaMs_ > targetMs * 1.08) next = dynScale_ * 0.94f;      // over budget
    else if (frameTimeEmaMs_ < targetMs * 0.90) next = dynScale_ * 1.02f; // headroom
    const float lo = std::min(dynMinScale_, renderScale_);
    const float hi = std::max(renderScale_, 0.4f);
    dynScale_ = std::min(std::max(next, lo), hi);
}

void Renderer::SetPointLight(int index, const math::Vec3& position, const Color& color,
                             float radius) {
    sceneState_.SetPointLight(index, position, color, radius);
}

void Renderer::SetPlayerLight(const math::Vec3& position, const Color& color, float radius) {
    sceneState_.SetPlayerLight(position, color, radius);
}

void Renderer::DrawSky(const math::Mat4* vpOverride, const math::Vec3* camOverride) {
    // A4 procedural skybox: a view-ray fullscreen background pass with a sun
    // disc + halo, a locked moon and procedural clouds. Drawn into the CURRENT
    // scene target (HDR or backbuffer); the sky quad has depth test OFF and the
    // target was cleared to depth=1, so the sky at depth=1 never blocks the
    // geometry drawn on top. Replaces the old screen-space vertical gradient,
    // which did not follow the camera. When disabled (default) the legacy
    // gradient/HDRI path runs.
    draw2d_.Flush2D();
    const math::Mat4 vp = vpOverride ? *vpOverride : sceneState_.ViewProjection();
    const math::Vec3 camPos = camOverride ? *camOverride : sceneState_.CamPos();
    if (DrawSkyQuad(vp, camPos)) return;
    sceneState_.DrawSky(draw2d_);
}

bool Renderer::DrawSkyQuad(const math::Mat4& vp, const math::Vec3& camPos) {
    if (!skyBox_.enabled || !Program("skybox").Valid() || !postQuadMesh_.Valid()) return false;
    {
        backend_->UseShader(Program("skybox"));
        backend_->SetBlendMode(BlendMode::Opaque);
        backend_->SetDepthTest(false, false);
        backend_->SetCullMode(CullMode::None);
        backend_->SetUniformMat4("uMVP", math::Mat4::Identity());
        // Reconstruct world rays with the inverse(view*proj) of the rendered
        // camera; the sky texture (optional HDRI) is sampled when valid.
        const math::Mat4 invVP = vp.Inverse();
        backend_->SetUniformMat4("uInvViewProj", invVP);
        const math::Vec3 rbl = gfx::InverseViewProjRay(invVP, -1.0f, -1.0f);
        const math::Vec3 rbr = gfx::InverseViewProjRay(invVP, 1.0f, -1.0f);
        const math::Vec3 rtr = gfx::InverseViewProjRay(invVP, 1.0f, 1.0f);
        const math::Vec3 rtl = gfx::InverseViewProjRay(invVP, -1.0f, 1.0f);
        backend_->SetUniformVec3("uRayBL", rbl);
        backend_->SetUniformVec3("uRayBR", rbr);
        backend_->SetUniformVec3("uRayTR", rtr);
        backend_->SetUniformVec3("uRayTL", rtl);
        backend_->SetUniformVec3("uCamPos", camPos);
        const gfx::TextureHandle skyTex = sceneState_.SkyTexture();
        backend_->BindTexture(0, skyTex.Valid() ? skyTex : white_);
        backend_->SetUniformInt("uSkyTexture", 0);
        backend_->SetUniformInt("uSkyTextureValid", skyTex.Valid() ? 1 : 0);
        const Color& top = sceneState_.SkyTop();
        const Color& hor = sceneState_.SkyHorizon();
        backend_->SetUniformVec3("uSkyTop", {top.r, top.g, top.b});
        backend_->SetUniformVec3("uSkyHorizon", {hor.r, hor.g, hor.b});
        backend_->SetUniformFloat("uSunYaw", skyBox_.sunYaw);
        backend_->SetUniformFloat("uSunPitch", skyBox_.sunPitch);
        backend_->SetUniformInt("uSunVisible", skyBox_.sunVisible ? 1 : 0);
        backend_->SetUniformInt("uMoonVisible", skyBox_.moonVisible ? 1 : 0);
        backend_->SetUniformInt("uCloudsEnabled", skyBox_.cloudsEnabled ? 1 : 0);
        backend_->SetUniformFloat("uCloudCoverage", skyBox_.cloudCoverage);
        backend_->SetUniformFloat("uCloudScale", skyBox_.cloudScale);
        backend_->SetUniformFloat("uTime", skyTime_);
        backend_->DrawMesh(postQuadMesh_);
        return true;
    }
}

void Renderer::EnableSkyBox(const math::Vec3& sunDir, bool clouds) {
    skyBox_.enabled = true;
    skyBox_.cloudsEnabled = clouds;
    // Derive yaw/pitch (radians) from a world sun direction so the disc matches
    // the directional light. sunDir points AWAY from the sun (light travels its
    // negative), so negate to get "toward the sun".
    const math::Vec3 s = (-sunDir).Normalized();
    skyBox_.sunPitch = std::asin(std::max(-1.0f, std::min(1.0f, s.y)));
    skyBox_.sunYaw = std::atan2(s.z, s.x);
}

void Renderer::RecordShadowCaster(const Mesh& mesh, const math::Mat4& model,
                                  const Material& material) {
    if (!mesh.Valid() || !shadowSystem_.Enabled() || !shadowSystem_.Recording() ||
        material.transparent || !material.castShadow)
        return;
    shadowSystem_.RecordCaster({mesh.Handle(), model, {}, {}, 0, mesh.Bounds()});
}

void Renderer::DrawMesh(const Mesh& mesh, const Material& material, const math::Mat4& model) {
    DrawMesh(mesh, material, model, nullptr);
}

void Renderer::RecordShadowCasters(const ShadowSystem::ShadowDraw& caster,
                                   const Material& material) {
    if (!shadowSystem_.Recording() || material.transparent) return;
    if (shadowSystem_.Enabled() && material.castShadow)
        shadowSystem_.RecordCaster(caster);
    if (ssaoEnabled_ || ssrEnabled_ || planarReflectionEnabled_) {
        ShadowSystem::ShadowDraw depthCaster = caster;
        depthCaster.material = material;
        ssaoCasters_.push_back(std::move(depthCaster));
    }
}

void Renderer::DrawMesh(const Mesh& mesh, const Material& material, const math::Mat4& model,
                        const math::Mat4* prevModel) {
    if (!mesh.Valid()) return;
    Flush2D();

    // Record shadow/SSAO casters BEFORE the camera frustum cull. A caster that
    // is off-screen (behind or beside the view, but lying along the light
    // direction) still casts into the visible region; culling it here made the
    // shadows depend on the view direction - "shadows only on one side",
    // "turning toward the light there is no shadow". The shadow pass consumes
    // this list, so it must not be limited to the main camera's view.
    {
        ShadowSystem::ShadowDraw caster;
        caster.mesh = mesh.Handle();
        caster.model = model;
        caster.bounds = mesh.Bounds();
        RecordShadowCasters(caster, material);
    }

    if (sceneState_.FrustumValid() &&
        !sceneState_.Frustum().Intersects(math::TransformAABB(mesh.Bounds(), model)))
        return;

    // Step E2: a moving object also rasterizes a motion vector for the TAA
    // resolve. Submitted before the material path so the colour draw afterwards
    // re-establishes every piece of state the velocity pass touched.
    // Transparent materials are excluded: the velocity pass rasterises opaque
    // with depth-write, so a moving translucent card would claim the velocity
    // of the pixels it covers (its own alpha-blended colour) and ghost the
    // moving object behind it; those surfaces fall back to depth reprojection.
    if (prevModel && velocityEnabled_ && VelocityTarget().Valid() && Program("velocity").Valid() &&
        !material.transparent)
        SubmitVelocity(mesh, model, *prevModel);

    // Depth-projected decal: bypass the material path (no shadow/SSAO caster
    // recording, custom state). Falls through to the plain unlit quad when the
    // frame has no sampleable scene depth. NEON_NO_DECAL_PROJECT forces the flat
    // quad for A/B screenshots (same role as NEON_NO_BLOOM / NEON_NO_SHADOWS).
    static const bool decalProjectOff = std::getenv("NEON_NO_DECAL_PROJECT") != nullptr;
    if (material.decal && !decalProjectOff && Program("decal").Valid() && EnsureSoftDepth()) {
        DrawDecal(mesh, material, model);
        return;
    }

    ShaderHandle shader =
        material.shader.Valid()
            ? material.shader
            : (material.water && Program("water").Valid()
                   ? Program("water")
                   : (material.lit ? Program("lit") : Program("unlit")));
    ApplyMaterial(material, sceneState_.ViewProjection() * model, model, NormalMatrix(model),
                  shader);
    if (material.water) {
        // Planar reflection (rendered at the END of last frame for this frame to
        // sample). Unit 9; disabled until at least one reflection frame exists.
        waterPresent_ = true;
        const TextureHandle reflectionTex =
            reflectionReady_ ? transientTargets_.ColorTexture(kTargetReflection) : TextureHandle{};
        const bool reflectionValid = reflectionTex.Valid();
        backend_->BindTexture(9, reflectionValid ? reflectionTex : white_);
        backend_->SetUniformInt("uReflectionTex", 9);
        backend_->SetUniformMat4("uReflectionVP", reflectionVP_);
        backend_->SetUniformFloat("uReflectionStrength", material.waterReflection);
        backend_->SetUniformFloat("uWaterFoam", material.waterFoam);
        backend_->SetUniformInt("uReflectionEnabled", reflectionValid ? 1 : 0);
        // Screen-space refraction: opaque scene colour (unit 4) + resolved depth
        // (unit 3), grabbed by the draw system at the opaque->transparent
        // boundary. Packed into uWaterParams2 (specPower, refraction, absorb,
        // enabled) so no new UBO slots are needed.
        static const bool refrOff = std::getenv("NEON_NO_WATER_REFRACTION") != nullptr;
        float refraction = 0.0f, absorb = 0.0f, refrEnabled = 0.0f;
        if (!refrOff && transparentGrabbed_ && HdrDepthTarget().Valid()) {
            const TextureHandle depthTex = backend_->RenderTargetDepthTexture(HdrDepthTarget());
            const TextureHandle sceneColor = transientTargets_.ColorTexture(kTargetSceneColor);
            if (depthTex.Valid() && sceneColor.Valid()) {
                backend_->BindTexture(3, depthTex);
                backend_->SetUniformInt("uSceneDepth", 3);
                backend_->BindTexture(4, sceneColor);
                backend_->SetUniformInt("uSceneColor", 4);
                backend_->SetUniformVec2(
                    "uScreenSize", {static_cast<float>(hdrW_), static_cast<float>(hdrH_)});
                // ApplySceneUniforms does not carry the clip planes (only the
                // particle/water paths need them), so set them here for the
                // depth linearisation.
                const Camera& wcam = sceneState_.ActiveCamera();
                backend_->SetUniformFloat("uNear", wcam.nearPlane);
                backend_->SetUniformFloat("uFar", wcam.farPlane);
                refraction = material.waterRefraction;
                absorb = material.waterAbsorb;
                refrEnabled = 1.0f;
            }
        }
        backend_->SetUniformVec4(
            "uWaterParams2", {material.waterSpecPower, refraction, absorb, refrEnabled});
    }
    backend_->DrawMesh(mesh.Handle());
    ++stats_.drawCalls;
    stats_.triangles += mesh.TriangleCount();
}

TextureHandle Renderer::VelocityTexture() const {
    if (!backend_ || !VelocityTarget().Valid()) return {};
    return backend_->RenderTargetColorTexture(VelocityTarget());
}

void Renderer::SubmitVelocity(const Mesh& mesh, const math::Mat4& model,
                              const math::Mat4& prevModel) {
    // Motion vectors are only RECORDED here; the whole batch is rasterized by
    // one pass per frame (FlushVelocityPass). Binding VelocityTarget() per object
    // used to switch targets twice per moving object, and every switch flushes
    // and submits the command buffer in the Vulkan backend - two GPU stalls
    // and one dropped pending clear per object, per frame.
    if (!velocityEnabled_ || !VelocityTarget().Valid() || !Program("velocity").Valid()) return;
    velocityBatch_.push_back({mesh.Handle(), model, prevModel});
}

void Renderer::FlushVelocityPass() {
    if (velocityBatch_.empty()) return;
    // Swap the batch out first so a draw inside the pass can never re-enter it.
    std::vector<VelocityDraw> batch;
    batch.swap(velocityBatch_);
    if (!hdrEnabled_ || hdrW_ <= 0 || hdrH_ <= 0) return;
    if (!velocityEnabled_ || !VelocityTarget().Valid() || !Program("velocity").Valid()) return;
    backend_->BindRenderTarget(VelocityTarget());
    backend_->SetViewport(0, 0, hdrW_, hdrH_);
    // The pass owns this target: clear colour (alpha 0 = 'no moving object
    // covers this pixel', so the TAA resolve falls back to depth
    // reprojection) and depth (a stale depth rejects the whole batch).
    backend_->Clear({0.0f, 0.0f, 0.0f, 0.0f}, 1.0f);
    backend_->SetBlendMode(BlendMode::Opaque);
    // Depth test/write on so the nearest object owns the pixel regardless of the
    // draw order (the colour pass sorts opaques front-to-back, but transparency
    // and per-entity paths do not).
    backend_->SetDepthTest(true, true);
    backend_->SetCullMode(CullMode::Back);
    backend_->UseShader(Program("velocity"));
    // Same view-projection pair the TAA resolve uses: both are the frame's
    // JITTERED matrices, so the offset lands on the right texel of the jittered
    // history buffer.
    const math::Mat4 viewProj = sceneState_.ViewProjection();
    for (const VelocityDraw& d : batch) {
        backend_->SetUniformMat4("uViewProj", viewProj);
        backend_->SetUniformMat4("uPrevViewProj", prevViewProj_);
        backend_->SetUniformMat4("uModel", d.model);
        backend_->SetUniformMat4("uPrevModel", d.prevModel);
        backend_->DrawMesh(d.mesh);
        ++stats_.velocityDraws;
    }
    // Route the main pass back into the HDR target: everything drawn after this
    // point (including this frame's post chain) must not land in the velocity
    // buffer. Also restores a docked sub-viewport, since binding a target resets
    // the viewport to its full size.
    RebindMainTarget();
    RestoreSceneViewport();
}

void Renderer::RestoreSceneViewport() {
    if (draw2d_.SceneViewportActive() && EffectiveRenderScale() == 1.0f) {
        const math::Rect2& vp = draw2d_.SceneViewport();
        backend_->SetViewport(static_cast<int>(vp.x), static_cast<int>(vp.y),
                              static_cast<int>(vp.w), static_cast<int>(vp.h));
    }
}

void Renderer::DrawDecal(const Mesh& mesh, const Material& material, const math::Mat4& model) {
    const math::Mat4 viewProj = sceneState_.ViewProjection();
    ApplyMaterial(material, viewProj * model, model, NormalMatrix(model), Program("decal"));
    // ApplyMaterial only uploads uModel for lit materials; the decal VS needs it
    // (and the inverse maps the depth-rebuilt world point into decal-local space).
    backend_->SetUniformMat4("uModel", model);
    backend_->SetUniformMat4("uDecalInvModel", model.Inverted());
    backend_->SetUniformMat4("uInvViewProj", viewProj.Inverse());
    backend_->SetUniformInt("uDecalProject", 1);
    backend_->SetUniformInt("uDecalAdditive", material.additive ? 1 : 0);
    // World-unit depth bias (linearised against the camera near/far inside the
    // shader): large enough to beat resolved-depth vs per-sample MSAA
    // differences at silhouette edges, small enough that the decal never pokes
    // through geometry in front of it. The old fixed window-depth bias grew
    // with camera distance squared (~1 world unit at gameplay range) and
    // painted decals over the legs of units standing in them.
    backend_->SetUniformFloat("uDecalBias", 0.05f);
    const Camera& cam = sceneState_.ActiveCamera();
    backend_->SetUniformFloat("uNear", cam.nearPlane);
    backend_->SetUniformFloat("uFar", cam.farPlane);
    const TextureHandle sceneDepth = backend_->RenderTargetDepthTexture(HdrDepthTarget());
    // Unit 24 (0..4 material maps, 5..19 shadows, 20..22 IBL, 23 normal map):
    // reusing the IBL unit would leave a stale depth binding behind when the
    // cached scene-uniform upload is skipped for the next lit draw.
    backend_->BindTexture(24, sceneDepth);
    backend_->SetUniformInt("uSceneDepth", 24);
    backend_->SetUniformVec2(
        "uScreenSize", {static_cast<float>(hdrW_), static_cast<float>(hdrH_)});
    // One quad lies inside the projection volume, so exactly one fragment per
    // pixel is shaded (no double blending). Depth test on so a unit standing in
    // front still occludes the decal; no depth write so it never hides what is
    // behind it.
    backend_->SetCullMode(CullMode::None);
    backend_->SetDepthTest(sceneState_.DepthAvailable(), false);
    backend_->SetBlendMode(material.additive ? BlendMode::Additive : BlendMode::Alpha);
    backend_->DrawMesh(mesh.Handle());
    ++stats_.drawCalls;
    stats_.triangles += mesh.TriangleCount();
}

void Renderer::DrawSkinnedMesh(const Mesh& mesh, const Material& material,
                               const math::Mat4& model,
                               const std::vector<math::Mat4>& boneMatrices, int boneCount) {
    DrawSkinnedMesh(mesh, material, model, boneMatrices, boneCount, nullptr);
}

void Renderer::DrawSkinnedMesh(const Mesh& mesh, const Material& material,
                               const math::Mat4& model,
                               const std::vector<math::Mat4>& boneMatrices, int boneCount,
                               const math::Mat4* prevModel) {
    if (!mesh.Valid()) return;
    Flush2D();

    // Record the caster BEFORE the frustum cull and honour material.castShadow,
    // mirroring DrawMesh: an off-screen character (behind/beside the view but
    // along the light direction) still casts into the visible region, and a
    // material authored castShadow=false must not write shadow depth.
    int count = boneCount >= 0 ? std::min(boneCount, static_cast<int>(boneMatrices.size()))
                               : static_cast<int>(boneMatrices.size());
    count = std::min(count, 128);
    {
        ShadowSystem::ShadowDraw caster;
        caster.mesh = mesh.Handle();
        caster.model = model;
        caster.bones = boneMatrices;
        caster.boneCount = count;
        caster.bounds = mesh.Bounds();
        RecordShadowCasters(caster, material);
    }

    if (sceneState_.FrustumValid() &&
        !sceneState_.Frustum().Intersects(math::TransformAABB(mesh.Bounds(), model)))
        return;

    // Step E2: entity-level motion vector (rest-pose geometry through the current
    // and previous entity transform). Per-bone deformation is not captured yet,
    // so a limb swinging in place still relies on the neighbourhood clamp.
    if (prevModel && velocityEnabled_ && VelocityTarget().Valid() && Program("velocity").Valid())
        SubmitVelocity(mesh, model, *prevModel);

    ShaderHandle shader = material.shader.Valid() ? material.shader : Program("lit_skinned");
    ApplyMaterial(material, sceneState_.ViewProjection() * model, model, NormalMatrix(model),
                  shader);

    if (count > 0) {
        boneUniformFlat_.resize(static_cast<size_t>(count) * 16);
        for (int i = 0; i < count; ++i)
            std::memcpy(boneUniformFlat_.data() + static_cast<size_t>(i) * 16,
                        boneMatrices[static_cast<size_t>(i)].Data(), 16 * sizeof(float));
        backend_->SetUniformMat4Array("uBoneMatrices", boneUniformFlat_.data(), count);
    }
    backend_->DrawMesh(mesh.Handle());
    ++stats_.drawCalls;
    stats_.triangles += mesh.TriangleCount();
}

void Renderer::DrawMeshInstanced(const Mesh& mesh, const Material& material,
                                 const math::Mat4* models, uint32_t count, bool frustumCull) {
    if (!mesh.Valid() || !models || count == 0) return;
    Flush2D();

    instancedVisible_.clear();
    instancedVisible_.reserve(count);
    const math::AABB& bounds = mesh.Bounds();
    for (uint32_t i = 0; i < count; ++i) {
        if (frustumCull && sceneState_.FrustumValid() &&
            !sceneState_.Frustum().Intersects(math::TransformAABB(bounds, models[i]))) {
            continue;
        }
        instancedVisible_.push_back(models[i]);
    }
    if (instancedVisible_.empty()) return;

    // Opaque, depth-tested instances of one mesh+material: submit them
    // front-to-back so the nearest fragments fill the depth buffer first and the
    // remaining ones are rejected before shading. The rendered result is
    // identical (depth test), only the overdraw drops -- the Rift's terrain
    // chunks and the instanced vegetation fields are the big winners.
    if (!material.transparent && instancedVisible_.size() > 1) {
        const math::Vec3 camPos = sceneState_.CamPos();
        // Equal-distance instances are interchangeable (opaque, depth-tested),
        // so an unstable sort avoids stable_sort's per-call merge buffer.
        std::sort(instancedVisible_.begin(), instancedVisible_.end(),
                  [&camPos](const math::Mat4& a, const math::Mat4& b) {
                      const float da = math::Distance(
                          math::Vec3{a.m[3], a.m[7], a.m[11]}, camPos);
                      const float db = math::Distance(
                          math::Vec3{b.m[3], b.m[7], b.m[11]}, camPos);
                      return da < db;
                  });
    }

    // Instances are still recorded from the frustum-visible subset only: veg
    // fields batch thousands of instances and the off-screen ones are the
    // cheap-to-skip half. material.castShadow IS honoured, as in DrawMesh.
    {
        ShadowSystem::ShadowDraw caster;
        caster.mesh = mesh.Handle();
        caster.model = math::Mat4::Identity();
        caster.models = instancedVisible_;
        caster.bounds = mesh.Bounds();
        RecordShadowCasters(caster, material);
    }

    ShaderHandle shader = material.shader.Valid()
                              ? material.shader
                              : (material.lit ? Program("lit_instanced") : Program("unlit_instanced"));
    ApplyMaterial(material, sceneState_.ViewProjection(), math::Mat4::Identity(),
                  math::Mat4::Identity(), shader);
    backend_->DrawMeshInstanced(mesh.Handle(), instancedVisible_.data(),
                                static_cast<uint32_t>(instancedVisible_.size()));
    ++stats_.drawCalls;
    stats_.instances += static_cast<uint32_t>(instancedVisible_.size());
    stats_.triangles += mesh.TriangleCount() * static_cast<uint32_t>(instancedVisible_.size());
}

void Renderer::DrawMeshInstancedColored(const Mesh& mesh, const Material& material,
                                        const math::Mat4* models, const math::Vec4* colors,
                                        uint32_t count, bool frustumCull) {
    if (!mesh.Valid() || !models || !colors || count == 0) return;
    Flush2D();
    instancedVisible_.clear();
    instancedVisibleColored_.clear();
    instancedVisible_.reserve(count);
    instancedVisibleColored_.reserve(count);
    const math::AABB& bounds = mesh.Bounds();
    for (uint32_t i = 0; i < count; ++i) {
        if (frustumCull && sceneState_.FrustumValid() &&
            !sceneState_.Frustum().Intersects(math::TransformAABB(bounds, models[i]))) {
            continue;
        }
        instancedVisible_.push_back(models[i]);
        instancedVisibleColored_.push_back(colors[i]);
    }
    if (instancedVisible_.empty()) return;

    ShaderHandle shader =
        material.shader.Valid() ? material.shader : Program("unlit_instanced_colored");
    ApplyMaterial(material, sceneState_.ViewProjection(), math::Mat4::Identity(),
                  math::Mat4::Identity(), shader);
    backend_->DrawMeshInstancedColored(mesh.Handle(), instancedVisible_.data(),
                                       instancedVisibleColored_.data(),
                                       static_cast<uint32_t>(instancedVisible_.size()));
    ++stats_.drawCalls;
    stats_.instances += static_cast<uint32_t>(instancedVisible_.size());
    stats_.triangles +=
        mesh.TriangleCount() * static_cast<uint32_t>(instancedVisible_.size());
}

void Renderer::DrawBillboards(const math::Vec3* positions, const float* sizes,
                              const Color* colors, TextureHandle texture, uint32_t count,
                              BlendMode blend, float intensity, const float* rotations,
                              const math::Vec4* uvRects) {
    if (!backend_ || !billboardQuad_.Valid() || !positions || !sizes || !colors || count == 0)
        return;
    Flush2D();

    // Camera-facing billboard basis (right/up from the camera frame).
    const Camera& cam = sceneState_.ActiveCamera();
    math::Vec3 fwd = cam.target - cam.position;
    if (fwd.LengthSq() < 1e-6f) fwd = {0.0f, 0.0f, -1.0f};
    fwd = fwd.Normalized();
    math::Vec3 up0 = cam.up;
    if (up0.LengthSq() < 1e-6f) up0 = {0.0f, 1.0f, 0.0f};
    math::Vec3 right = math::Cross(fwd, up0);
    if (right.LengthSq() < 1e-6f) right = {1.0f, 0.0f, 0.0f};
    right = right.Normalized();
    const math::Vec3 up = math::Cross(right, fwd).Normalized();

    // Per-frame scratch (reused across calls): particles rebuild these streams
    // every frame, so a fresh allocation per burst was pure heap churn.
    billboardModels_.resize(static_cast<size_t>(count));
    billboardColors_.resize(static_cast<size_t>(count));
    billboardUvRects_.resize(static_cast<size_t>(count));
    math::Mat4* models = billboardModels_.data();
    math::Vec4* colc = billboardColors_.data();
    math::Vec4* uvs = billboardUvRects_.data();
    for (uint32_t i = 0; i < count; ++i) {
        const float s = sizes[i];
        // Per-particle roll: rotate the camera-facing basis in the quad's own
        // plane. Baking it into the instance matrix keeps the shader (and both
        // backends) untouched.
        math::Vec3 r = right;
        math::Vec3 u = up;
        if (rotations && rotations[i] != 0.0f) {
            const float ca = std::cos(rotations[i]);
            const float sa = std::sin(rotations[i]);
            r = right * ca + up * sa;
            u = up * ca - right * sa;
        }
        math::Mat4 m; // identity; fill the basis columns below
        // Local +X -> camera right, +Y -> camera up, +Z -> toward camera.
        m.m[0] = r.x * s;  m.m[4] = r.y * s;  m.m[8] = r.z * s;
        m.m[1] = u.x * s;  m.m[5] = u.y * s;  m.m[9] = u.z * s;
        m.m[2] = -fwd.x * s;   m.m[6] = -fwd.y * s;   m.m[10] = -fwd.z * s;
        m.m[3] = positions[i].x;
        m.m[7] = positions[i].y;
        m.m[11] = positions[i].z;
        models[i] = m;
        uvs[i] = uvRects ? uvRects[i] : math::Vec4{0.0f, 0.0f, 1.0f, 1.0f};
        // Multiply RGB by `intensity` so additive glow particles emit HDR
        // values > 1.0 and the bloom pass picks them up (the "big game" glow).
        colc[i] = {colors[i].r * intensity, colors[i].g * intensity,
                   colors[i].b * intensity, colors[i].a};
    }

    Material mat = Material::Unlit(texture, Color::White);
    mat.transparent = true; // pick any; blend mode is overridden below
    mat.doubleSided = true;
    // Soft particles: when a sampleable scene depth is available this frame,
    // use the depth-faded billboard shader so glow quads fade where they cross
    // geometry (no hard intersection line). Falls back cleanly otherwise.
    const bool soft = Program("particle_soft").Valid() && EnsureSoftDepth();
    // Both billboard programs take the per-instance UV rectangle; the plain
    // instanced-coloured program (the fallback when a backend could not build
    // the atlas variant) does not, so it draws without the UV remap.
    const bool atlas = soft || Program("particle").Valid();
    const ShaderHandle shader = soft ? Program("particle_soft")
                                     : (atlas ? Program("particle") : Program("unlit_instanced_colored"));
    ApplyMaterial(mat, sceneState_.ViewProjection(), math::Mat4::Identity(),
                  math::Mat4::Identity(), shader);
    // Particles blend appropriately and respect the scene depth (unlike the
    // screen-space DrawBillboard helper which is depth-unaware).
    backend_->SetBlendMode(blend);
    backend_->SetDepthTest(sceneState_.DepthAvailable(), false);
    backend_->SetCullMode(CullMode::None);
    if (soft) {
        backend_->BindTexture(22, backend_->RenderTargetDepthTexture(HdrDepthTarget()));
        backend_->SetUniformInt("uSceneDepth", 22);
        backend_->SetUniformVec2("uScreenSize",
                                 {static_cast<float>(hdrW_), static_cast<float>(hdrH_)});
        // uSoftFade is in world units: the shader linearises the raw scene
        // depth (uNear/uFar) and compares against the particle's view-axis
        // distance, so the fade band no longer grows with camera distance^2.
        backend_->SetUniformFloat("uNear", cam.nearPlane);
        backend_->SetUniformFloat("uFar", cam.farPlane);
        backend_->SetUniformFloat("uSoftFade", softFadeRange_);
    }
    if (atlas)
        backend_->DrawMeshInstancedColoredUv(billboardQuad_.Handle(), models, colc, uvs, count);
    else
        backend_->DrawMeshInstancedColored(billboardQuad_.Handle(), models, colc, count);
    ++stats_.drawCalls;
    stats_.instances += count;
    stats_.triangles += billboardQuad_.TriangleCount() * count;
}

void Renderer::DrawProjectedShadowVerts(const std::vector<Vertex3D>& verts,
                                        const std::vector<uint16_t>& indices,
                                        const math::Mat4& model, const math::Vec3& lightDir,
                                        const Color& color) {
    if (verts.empty() || indices.size() < 3 || std::fabs(lightDir.y) < 1e-4f) return;

    projectedShadowVerts_.clear();
    projectedShadowVerts_.reserve(indices.size());
    for (size_t i = 0; i + 2 < indices.size(); i += 3) {
        math::Vec3 w0 = model.TransformPoint(verts[indices[i]].pos);
        math::Vec3 w1 = model.TransformPoint(verts[indices[i + 1]].pos);
        math::Vec3 w2 = model.TransformPoint(verts[indices[i + 2]].pos);
        if (w0.y < 0.02f && w1.y < 0.02f && w2.y < 0.02f) continue; // below ground
        auto projectToGround = [&](const math::Vec3& p) {
            float t = -p.y / lightDir.y;
            return p + lightDir * t;
        };
        math::Vec3 p0 = projectToGround(w0);
        math::Vec3 p1 = projectToGround(w1);
        math::Vec3 p2 = projectToGround(w2);
        projectedShadowVerts_.push_back({p0, color});
        projectedShadowVerts_.push_back({p1, color});
        projectedShadowVerts_.push_back({p2, color});
    }
    if (projectedShadowVerts_.empty()) return;

    Flush2D();
    backend_->SetBlendMode(BlendMode::Alpha);
    backend_->SetDepthTest(false, false);
    backend_->SetCullMode(CullMode::None);
    backend_->UseShader(Program("lines"));
    backend_->SetUniformMat4("uMVP", sceneState_.ViewProjection());
    backend_->DrawPrimitives(projectedShadowVerts_.data(),
                             static_cast<uint32_t>(projectedShadowVerts_.size()), 28, nullptr, 0,
                             PrimitiveTopology::Triangles);
}

void Renderer::DrawProjectedShadow(const Mesh& mesh, const math::Mat4& model,
                                   const math::Vec3& lightDir, const Color& color) {
    if (!mesh.Valid()) return;
    DrawProjectedShadowVerts(mesh.CpuVerts(), mesh.CpuIndices(), model, lightDir, color);
}

void Renderer::DrawProjectedShadowSkinned(const Mesh& mesh, const math::Mat4& model,
                                          const std::vector<math::Mat4>& bones, int boneCount,
                                          const math::Vec3& lightDir, const Color& color) {
    if (!mesh.Valid()) return;
    const std::vector<Vertex3D>& src = mesh.CpuVerts();
    const std::vector<uint16_t>& indices = mesh.CpuIndices();
    if (!mesh.Skinned() || src.empty() || boneCount <= 0) {
        DrawProjectedShadow(mesh, model, lightDir, color);
        return;
    }

    std::vector<Vertex3D> skinned = src;
    for (size_t i = 0; i < src.size(); ++i) {
        const Vertex3D& v = src[i];
        math::Vec3 p{0, 0, 0};
        math::Vec3 n{0, 0, 0};
        for (int k = 0; k < 4; ++k) {
            float w = v.w[k];
            if (w == 0.0f) continue;
            int j = static_cast<int>(v.j[k]);
            if (j < 0 || j >= boneCount) continue;
            const math::Mat4& bm = bones[static_cast<size_t>(j)];
            p += bm.TransformPoint(v.pos) * w;
            n += bm.TransformDir(v.normal) * w;
        }
        skinned[i].pos = p;
        skinned[i].normal = n.LengthSq() > 1e-8f ? n.Normalized() : v.normal;
    }
    DrawProjectedShadowVerts(skinned, indices, model, lightDir, color);
}

void Renderer::DestroyMesh(const MeshHandle& handle) {
    if (backend_ && handle.Valid()) backend_->DestroyMesh(handle);
}

Texture Renderer::CreateTexture(const TextureDesc& desc) {
    TextureHandle handle = backend_->CreateTexture(desc);
    return Texture(handle, desc.width, desc.height);
}

void Renderer::UpdateTexture(const Texture& tex, int x, int y, int w, int h, const void* rgba) {
    if (!tex.Valid() || rgba == nullptr || w <= 0 || h <= 0) return;
    backend_->UpdateTextureRegion(tex.Handle(), x, y, w, h, rgba);
}

void Renderer::DestroyTexture(Texture& tex) {
    if (!tex.Valid()) return;
    backend_->DestroyTexture(tex.Handle());
    tex = Texture{};
}

Texture Renderer::CreateTextureCompressed(int width, int height, uint32_t format,
                                          const void* data, size_t size) {
    TextureHandle handle = backend_->CreateTextureCompressed(width, height, format, data, size);
    return Texture(handle, width, height);
}

Shader Renderer::CreateShader(const char* vertexSource, const char* fragmentSource, const char* name) {
    return Shader(backend_->CreateShader(vertexSource, fragmentSource, name), name);
}

Shader Renderer::CreateUnlitFragmentShader(const std::string& fragmentSource,
                                           const std::string& name) {
    if (fragmentSource.empty() || !backend_) return {};
    return CreateShader(kUnlitVertexShader, fragmentSource.c_str(), name.c_str());
}

bool Renderer::CaptureFrame(std::vector<uint8_t>& out) {
    if (!backend_) return false;
    // The scene lives in the HDR target at this point; composite it (bloom +
    // clamp) to the backbuffer first so the captured pixels are the FINAL
    // rendered image, then flush any pending 2D on top. EndFrame will see the
    // post graph already ran (CompositeRan) and just swap.
    CompositeFrame();
    out.resize(static_cast<size_t>(screenW_) * screenH_ * 4);
    backend_->CaptureFrame(screenW_, screenH_, out.data());
    return true;
}

void Renderer::SetSceneViewport(float x, float y, float w, float h) {
    draw2d_.SetSceneViewport(x, y, w, h);
    sceneVpLast_ = {x, y, w, h};
    // The scene rasters into the HDR target, which render scaling may have made
    // smaller than the window; re-apply the rect in render-target pixels. The 2D
    // mapping above stays in window pixels (HUD/text layout is unaffected).
    const float s = EffectiveRenderScale();
    if (s != 1.0f && hdrEnabled_ && HdrTarget().Valid()) {
        backend_->SetViewport(static_cast<int>(x * s), static_cast<int>(y * s),
                              std::max(static_cast<int>(w * s), 1),
                              std::max(static_cast<int>(h * s), 1));
    }
}

void Renderer::ResetSceneViewport() {
    draw2d_.ResetSceneViewport();
    if (hdrEnabled_ && HdrTarget().Valid()) backend_->SetViewport(0, 0, hdrW_, hdrH_);
}

float Renderer::SceneAspect() const {
    return draw2d_.SceneAspect();
}

void Renderer::Flush2D() {
    draw2d_.Flush2D();
}

void Renderer::RebuildHdrTargets() {
    if (!hdrEnabled_) return;
    if (screenW_ <= 0 || screenH_ <= 0) return;
    // Step D render scaling: the scene + post chain run at (window * scale) and
    // the terminal composite (which binds the default target, viewport = window)
    // upscales with the HDR target's bilinear filter.
    const float scale = EffectiveRenderScale();
    const int sw = std::max(
        static_cast<int>(std::lround(static_cast<double>(screenW_) * scale)), 1);
    const int sh = std::max(
        static_cast<int>(std::lround(static_cast<double>(screenH_) * scale)), 1);
    const bool wantVelocity = velocityEnabled_ && Program("velocity").Valid();
    bool needRebuild = !(HdrTarget().Valid() && hdrW_ == sw && hdrH_ == sh &&
                         VelocityTarget().Valid() == wantVelocity);
    const int hw = std::max(sw / 2, 1);
    const int hh = std::max(sh / 2, 1);
    const int qw = std::max(sw / 4, 1);
    const int qh = std::max(sh / 4, 1);
    // The cache owns create / recreate-on-descriptor-change / release. Acquire
    // also marks the targets used this frame: editor hosts can call BeginFrame
    // more than once per displayed frame, and skipping Acquire entirely would
    // let the cache's unused-target sweep release the live HDR targets.
    RenderTargetDesc hdrDesc;
    hdrDesc.width = sw;
    hdrDesc.height = sh;
    hdrDesc.floatColor = true;
    bool hdrRecreated = false;
    const RenderTargetHandle hdr =
        transientTargets_.Acquire(*backend_, kTargetHdr, hdrDesc, &hdrRecreated);
    if (!hdr.Valid()) {
        NEON_LOG_CAT(neon::core::LogCategory::Gfx, neon::core::LogLevel::Error,
                     "Renderer: HDR target %dx%d creation failed -> HDR/bloom disabled", sw, sh);
        transientTargets_.Release(*backend_, kTargetHdr);
        transientTargets_.Release(*backend_, kTargetHdrMsaa);
        transientTargets_.Release(*backend_, kTargetHdrDepth);
        transientTargets_.Release(*backend_, kTargetVelocity);
        hdrEnabled_ = false;
        return;
    }
    if (!needRebuild && hdrRecreated) needRebuild = true;
    if (!needRebuild) {
        bool changed = false;
        if (msaaEnabled_ && msaaSamples_ > 0) {
            RenderTargetDesc msDesc;
            msDesc.width = sw;
            msDesc.height = sh;
            msDesc.floatColor = true;
            msDesc.samples = msaaSamples_;
            bool msRecreated = false;
            transientTargets_.Acquire(*backend_, kTargetHdrMsaa, msDesc, &msRecreated);
            changed |= msRecreated;
            RenderTargetDesc depthDesc;
            depthDesc.width = sw;
            depthDesc.height = sh;
            depthDesc.depth = true;
            bool depthRecreated = false;
            transientTargets_.Acquire(*backend_, kTargetHdrDepth, depthDesc, &depthRecreated);
            changed |= depthRecreated;
        }
        if (wantVelocity) {
            RenderTargetDesc vDesc;
            vDesc.width = sw;
            vDesc.height = sh;
            vDesc.floatColor = true;
            bool velRecreated = false;
            transientTargets_.Acquire(*backend_, kTargetVelocity, vDesc, &velRecreated);
            changed |= velRecreated;
        }
        if (!changed) return;
    }
    // MSAA request is re-evaluated here (not only in Init) so SetMsaaEnabled /
    // SetQuality take effect at runtime. A freshly requested sample count resets
    // msaaSamples_ to 0, which re-runs the capability probe.
    if (!msaaRequested_) {
        msaaEnabled_ = false;
    } else if (!msaaEnabled_ || msaaSamples_ == 0) {
        msaaEnabled_ = TestMsaaCapability();
    }
    if (msaaEnabled_) {
        // MSAA scene target: resolves into the HDR target (the post-chain
        // source) before the graph executes. Only the HDR main target is
        // multisampled.
        RenderTargetDesc msDesc;
        msDesc.width = sw;
        msDesc.height = sh;
        msDesc.floatColor = true;
        msDesc.samples = msaaSamples_;
        const RenderTargetHandle ms =
            transientTargets_.Acquire(*backend_, kTargetHdrMsaa, msDesc);
        if (!ms.Valid()) {
            NEON_LOG_CAT(neon::core::LogCategory::Gfx, neon::core::LogLevel::Warn,
                         "Renderer: MSAA target %dx%d (samples=%d) failed -> single-sample HDR",
                         sw, sh, msaaSamples_);
            msaaEnabled_ = false;
            transientTargets_.Release(*backend_, kTargetHdrMsaa);
        } else {
            // B4: resolve the MSAA depth into a sampleable depth target so the
            // post chain can reuse the main pass depth (no caster redraw).
            RenderTargetDesc depthDesc;
            depthDesc.width = sw;
            depthDesc.height = sh;
            depthDesc.depth = true;
            transientTargets_.Acquire(*backend_, kTargetHdrDepth, depthDesc);
        }
    }
    if (!msaaEnabled_) {
        transientTargets_.Release(*backend_, kTargetHdrMsaa);
        transientTargets_.Release(*backend_, kTargetHdrDepth);
    }
    hdrW_ = sw;
    hdrH_ = sh;
    // Step E: the TAA history lives at the render resolution; a resize (or a
    // render-scale change) invalidates it so the first frame seeds cleanly.
    taaHistoryValid_ = false;
    prevViewProjValid_ = false;
    taaOutput_ = {};
    if (taaEnabled_) taa_.Init(*backend_, hdrW_, hdrH_);
    // Step E2: motion-vector target, same size as the render resolution. Only
    // allocated while temporal AA is on (it is the only consumer).
    if (wantVelocity) {
        RenderTargetDesc vDesc;
        vDesc.width = sw;
        vDesc.height = sh;
        vDesc.floatColor = true;
        transientTargets_.Acquire(*backend_, kTargetVelocity, vDesc);
    } else {
        transientTargets_.Release(*backend_, kTargetVelocity);
    }
    // Every post target (bloom pyramid + depth/AO/blur/vol/SSR) lives in the
    // unified post graph's transient pool: rebuild the graph at the new
    // resolution (Destroy first releases the old graph's GPU allocations).
    // Shaders/mesh were created in InitBuiltinResources. The depth pass draws
    // the scene's casters directly through DrawSsaoDepthCasters (its execute
    // lambda is the renderer's viewProj at draw time, so per-frame camera
    // changes are picked up without rebuilding).
    postGraph_.Destroy(*backend_);
    PostGraph::Shaders shaders;
    shaders.ssaoShader = ssaoShader_;
    shaders.depthEncodeShader = depthEncodeShader_;
    shaders.ssaoBlur = ssaoBlurShader_;
    shaders.volumetricShader = volumetricShader_;
    shaders.ssrShader = ssrShader_;
    shaders.ssrBlur = ssrBlurShader_;
    shaders.brightPass = brightPassShader_;
    shaders.blur = blurShader_;
    shaders.downsample = downsampleShader_;
    shaders.upsampleAdd = upsampleAddShader_;
    shaders.luminanceShader = luminanceShader_;
    shaders.luminanceReduceShader = luminanceReduceShader_;
    shaders.exposureAdaptShader = exposureAdaptShader_;
    shaders.compositeShader = compositeShader_;
    shaders.fxaaShader = fxaaShader_;
    shaders.white = white_;
    postGraph_.Build(shaders, postQuadMesh_, sw, sh,
                     [this] { DrawSsaoDepthCasters(sceneState_.ViewProjection()); },
                     [this] { DrawGBufferCasters(sceneState_.ViewProjection()); });
    NEON_LOG_CAT(neon::core::LogCategory::Gfx, neon::core::LogLevel::Info,
                 "Renderer: HDR target %dx%d (RGBA16F%s, scale %.2f) + bloom %dx%d / %dx%d",
                 sw, sh, msaaEnabled_ ? ", MSAA" : "", scale, hw, hh, qw, qh);
}

void Renderer::DestroyHdrTargets() {
    if (backend_) {
        transientTargets_.Release(*backend_, kTargetVelocity);
        transientTargets_.Release(*backend_, kTargetHdrMsaa);
        transientTargets_.Release(*backend_, kTargetHdrDepth);
        transientTargets_.Release(*backend_, kTargetHdr);
        // The post pyramid targets are owned by the FrameGraph pool; release
        // every allocation it still holds (also covers a pending result).
        postGraph_.Destroy(*backend_);
    }
    hdrW_ = 0;
    hdrH_ = 0;
}

bool Renderer::TestFloatTargetCapability() {
    if (!backend_ || !Program("unlit").Valid() || !probeQuadMesh_.Valid()) return false;
    constexpr int kSize = 32;
    RenderTargetHandle rt = backend_->CreateRenderTarget(kSize, kSize, true);
    if (!rt.Valid()) {
        NEON_LOG_CAT(neon::core::LogCategory::Gfx, neon::core::LogLevel::Warn,
                     "Renderer: HDR FBO self-test: float target failed -> HDR/bloom disabled");
        return false;
    }
    backend_->BindRenderTarget(rt);
    backend_->Clear({0.0f, 0.0f, 0.0f, 1.0f}, 1.0f);
    backend_->UseShader(Program("unlit"));
    backend_->SetUniformMat4("uMVP", math::Mat4::Identity());
    backend_->SetUniformInt("uHasTexture", 0);
    backend_->SetUniformVec4("uTint", {0.5f, 0.25f, 0.125f, 1.0f});
    backend_->SetCullMode(CullMode::None);
    backend_->SetDepthTest(false, false);
    backend_->SetBlendMode(BlendMode::Opaque);
    backend_->DrawMesh(probeQuadMesh_);
    unsigned char px[4] = {0, 0, 0, 0};
    backend_->ReadCurrentTargetPixel(kSize / 2, kSize / 2, px);
    backend_->DestroyRenderTarget(rt);
    backend_->BindDefaultTarget();
    // Drawn {0.5, 0.25, 0.125} must come back as ~{128, 64, 32} after the
    // float->byte readback; wide-but-specific ranges catch both a non-writing
    // FBO (zeros) and a clamped-to-1 target (255).
    const bool ok = px[0] >= 110 && px[0] <= 150 && px[1] >= 48 && px[1] <= 80 && px[2] >= 16 &&
                    px[2] <= 48;
    NEON_LOG_CAT(neon::core::LogCategory::Gfx, neon::core::LogLevel::Info,
                 "Renderer: HDR FBO self-test: px=%u,%u,%u,%u -> %s", px[0], px[1], px[2], px[3],
                 ok ? "PASS" : "FAIL");
    if (!ok) {
        NEON_LOG_CAT(neon::core::LogCategory::Gfx, neon::core::LogLevel::Warn,
                     "Renderer: HDR float render target unusable -> HDR/bloom disabled");
        return false;
    }
    return true;
}

bool Renderer::TestMsaaCapability() {
    if (!backend_ || !Program("unlit").Valid() || !probeQuadMesh_.Valid()) return false;
    constexpr int kSize = 32;
    // Try the requested sample count first (when a quality preset asked for a
    // specific one), then 4x/2x for drivers that only handle lower counts;
    // either way the resolved image must round-trip the drawn colour through the
    // same FBO + blit path the frame uses.
    int attempts[3] = {4, 2, 0};
    int attemptCount = 2;
    if (msaaSampleRequest_ > 0) {
        attempts[0] = msaaSampleRequest_;
        attempts[1] = 4;
        attempts[2] = 2;
        attemptCount = 3;
    }
    for (int ai = 0; ai < attemptCount; ++ai) {
        const int samples = attempts[ai];
        if (samples <= 0) break;
        RenderTargetHandle ms = backend_->CreateRenderTarget(kSize, kSize, true, samples);
        RenderTargetHandle ss = backend_->CreateRenderTarget(kSize, kSize, true);
        bool keep = false;
        if (ms.Valid() && ss.Valid()) {
            backend_->BindRenderTarget(ms);
            backend_->Clear({0.0f, 0.0f, 0.0f, 1.0f}, 1.0f);
            backend_->UseShader(Program("unlit"));
            backend_->SetUniformMat4("uMVP", math::Mat4::Identity());
            backend_->SetUniformInt("uHasTexture", 0);
            backend_->SetUniformVec4("uTint", {0.5f, 0.25f, 0.125f, 1.0f});
            backend_->SetCullMode(CullMode::None);
            backend_->SetDepthTest(false, false);
            backend_->SetBlendMode(BlendMode::Opaque);
            backend_->DrawMesh(probeQuadMesh_);
            backend_->ResolveRenderTarget(ms, ss);
            unsigned char px[4] = {0, 0, 0, 0};
            backend_->BindRenderTarget(ss);
            backend_->ReadCurrentTargetPixel(kSize / 2, kSize / 2, px);
            // {0.5, 0.25, 0.125} must survive draw -> multisample -> blit ->
            // byte readback as ~{128, 64, 32}; wide-but-specific ranges catch a
            // dead FBO (zeros) and a clamped-to-1 target (255).
            const bool ok = px[0] >= 110 && px[0] <= 150 && px[1] >= 48 && px[1] <= 80 &&
                            px[2] >= 16 && px[2] <= 48;
            NEON_LOG_CAT(neon::core::LogCategory::Gfx, neon::core::LogLevel::Info,
                         "Renderer: MSAA %dx self-test: px=%u,%u,%u,%u -> %s", samples, px[0],
                         px[1], px[2], px[3], ok ? "PASS" : "FAIL");
            keep = ok;
        }
        backend_->DestroyRenderTarget(ss);
        backend_->DestroyRenderTarget(ms);
        backend_->BindDefaultTarget();
        if (keep) {
            msaaSamples_ = samples;
            NEON_LOG_CAT(neon::core::LogCategory::Gfx, neon::core::LogLevel::Info,
                         "Renderer: MSAA %dx HDR target self-test PASS", samples);
            return true;
        }
        NEON_LOG_CAT(neon::core::LogCategory::Gfx, neon::core::LogLevel::Warn,
                     "Renderer: MSAA %dx HDR target self-test FAIL", samples);
    }
    return false;
}

void Renderer::ResolveMainTarget() {
    depthResolved_ = false;
    if (msaaEnabled_ && HdrMsaaTarget().Valid() && HdrTarget().Valid()) {
        backend_->ResolveRenderTarget(HdrMsaaTarget(), HdrTarget());
        // B4: also resolve the depth so the post chain reuses the main pass depth
        // (returns false on backends/drivers that cannot resolve depth, in which
        // case the depth pass falls back to redrawing the casters).
        if (HdrDepthTarget().Valid()) {
            depthResolved_ = backend_->ResolveDepth(HdrMsaaTarget(), HdrDepthTarget());
            // A failing resolve flips the frame back to the caster fallback
            // (PostDepthReuseOk) instead of silently losing the AO chain.
            if (!depthResolved_) depthResolveSupported_ = false;
        }
    }
}

bool Renderer::EnsureSoftDepth() {
    if (softDepthReady_) return true;
    softDepthReady_ = true; // try once per frame regardless of outcome
    // Soft particles need a sampleable depth texture. Only the MSAA HDR path
    // keeps a depth target (HdrDepthTarget()); the single-sample path has a bare
    // depth RBO, so soft particles are simply disabled there.
    if (!hdrEnabled_ || !HdrMsaaTarget().Valid() || !HdrDepthTarget().Valid()) return false;
    if (!backend_->ResolveDepth(HdrMsaaTarget(), HdrDepthTarget())) return false; // restores currentFBO_
    if (!backend_->RenderTargetDepthTexture(HdrDepthTarget()).Valid()) return false;
    return true;
}

void Renderer::RebindMainTarget() {
    if (hdrEnabled_ && HdrTarget().Valid()) {
        backend_->BindRenderTarget(msaaEnabled_ && HdrMsaaTarget().Valid() ? HdrMsaaTarget() : HdrTarget());
    } else {
        backend_->BindDefaultTarget();
    }
}

PostGraph::FrameParams Renderer::MakePostParams(bool chains) const {
    PostGraph::FrameParams p;
    // Step E: the post chain reads the temporally accumulated image when the
    // resolve produced one (the diagnostic comparisons force chains=false and
    // always see the raw scene colour).
    p.hdrScene = (chains && taaEnabled_ && taaOutput_.Valid()) ? taaOutput_ : HdrTarget();
    p.hdrW = hdrW_;
    p.hdrH = hdrH_;
    // Depth pre-pass is needed by SSAO/SSR and by the composite's volumetric
    // fog; the SSAO chain additionally requires scene casters (an empty scene
    // would produce an all-far depth whose AO is a no-op white). chains=false
    // forces every chain off (the old CaptureBloom/TonemapComparison path never
    // ran the post graph, so its composites had no AO/vol/SSR/fog terms).
    p.depthPass = chains && (ssaoEnabled_ || ssrEnabled_ || volumetricEnabled_ ||
                             sceneState_.VolumetricFogEnabled());
    // B4: when the main pass depth was resolved, feed it to the depth pass (which
    // then encodes it fullscreen instead of redrawing the casters).
    if (depthResolved_ && HdrDepthTarget().Valid())
        p.depthTexture = backend_->RenderTargetDepthTexture(HdrDepthTarget());
    p.ssaoPass = chains && ssaoEnabled_ &&
                 (p.depthTexture.Valid() || !ssaoCasters_.empty());
    p.volumetricPass = chains && volumetricEnabled_;
    p.ssrPass = chains && ssrEnabled_;
    // G-buffer pass: redraws the opaque casters into indirect radiance + roughness.
    // Needed by the composite's indirect-only SSAO and the SSR roughness read.
    p.gbufferPass = chains && (ssaoEnabled_ || ssrEnabled_) && !ssaoCasters_.empty();
    p.bloomPass = bloomEnabled_;
    p.fxaaPass = fxaaEnabled_;
    p.fxaaStrength = fxaaStrength_;
    p.camPos = sceneState_.CamPos();
    p.sunDir = sceneState_.SunDir();
    const Color& sunC = sceneState_.SunColor();
    p.sunColor = {sunC.r, sunC.g, sunC.b};
    p.viewProj = sceneState_.ViewProjection();
    const math::Rect2& svp = SceneVpLastRect();
    if (svp.w > 0.0f && svp.h > 0.0f) {
        p.sceneVpRect = {svp.x, svp.y, svp.w, svp.h};
    } else {
        // Render-target pixels (not window pixels): the post graph normalises
        // this rect by the HDR target size, which render scaling shrinks.
        p.sceneVpRect = {0.0f, 0.0f, static_cast<float>(hdrW_ > 0 ? hdrW_ : screenW_),
                         static_cast<float>(hdrH_ > 0 ? hdrH_ : screenH_)};
    }
    p.camera = sceneState_.ActiveCamera();
    // Wall-clock dt for the auto-exposure adaptation rate.
    p.frameDt = lastFrameDtSec_;
    p.composite.ssaoIntensity = ssaoIntensity_;
    p.composite.volStrength = volumetricIntensity_;
    p.composite.ssrStrength = ssrIntensity_;
    p.composite.volumetricFog = chains && sceneState_.VolumetricFogEnabled();
    const Color& fogColor = sceneState_.FogColor();
    p.composite.fogColor = {fogColor.r, fogColor.g, fogColor.b};
    p.composite.fogDensity = sceneState_.VolumetricFogDensity();
    p.composite.exposure = exposure_;
    p.composite.tonemapEnabled = tonemapEnabled_;
    p.composite.tonemapMode = static_cast<int>(tonemapMode_);
    p.composite.gammaCorrect = gammaCorrect_;
    p.composite.dofEnabled = dofEnabled_;
    p.composite.focusDistance = dofFocusDistance_;
    p.composite.focusRange = dofFocusRange_;
    p.composite.dofStrength = dofStrength_;
    p.composite.motionBlurEnabled = motionBlurEnabled_ && velocityEnabled_;
    p.composite.motionBlurStrength = motionBlurStrength_;
    p.velocityTexture = VelocityTexture();
    p.composite.bloomThreshold = bloomThreshold_;
    p.composite.bloomStrength = bloomStrength_;
    p.composite.bloomWidth = bloomWidth_;
    p.composite.colorGrade = colorGrade_;
    p.composite.autoExposure = autoExposure_;
    // Diagnostic captures (chains=false) re-run the composite with tweaked
    // switches; keep the exposure-measure chain out of them entirely so the
    // capture passes don't advance the adaptation state.
    p.composite.autoExposure.enabled = chains && autoExposure_.enabled;
    p.composite.vignette = vignette_;
    p.composite.white = white_;
    return p;
}

void Renderer::CompositeSceneToBackbuffer() {
    core::ScopedTimer compositeTimer("post.composite");
    if (!hdrEnabled_ || !HdrTarget().Valid()) {
        Flush2D();
        return;
    }
    GpuTimerScope gpuPost(backend_.get(), "gpu.post");
    // The scene rendered into the (possibly multisample) HDR target; resolve
    // into the single-sample source before any pass samples it.
    // Every recorded motion vector is rasterized in ONE pass before anything
    // samples VelocityTarget() (the TAA resolve below).
    FlushVelocityPass();
    ResolveMainTarget();
    // Step E: temporal resolve before the post chain (bloom/composite read the
    // accumulated image instead of the raw jittered one when this succeeds).
    ApplyTaa();
    // The SSAO/volumetric/SSR/depth/bloom chain + the terminal composite run as
    // one FrameGraph (postGraph_): each chain executes only when its enabled
    // flag is on, and the composite pass samples the finals in-graph and draws
    // the result to the backbuffer.
    {
        core::ScopedTimer graphTimer("post.graph");
        postGraph_.Execute(*backend_, MakePostParams(true));
    }
    Flush2D();
}

void Renderer::EndScene() {
    if (!hdrEnabled_ || !HdrTarget().Valid()) return; // legacy: 2D already to backbuffer
    // Render this frame's planar water reflection for the NEXT frame to sample
    // (before the composite; restores the main HDR target when done).
    RenderPlanarReflection();
    if (!postGraph_.CompositeRan()) {
        // Any 2D still queued at this point is scene content (billboards,
        // particles, ground marker): flush it into the HDR target so it is
        // bloomed with the scene, then run the post chain (whose composite
        // draws to the backbuffer).
        Flush2D();
        CompositeSceneToBackbuffer();
    }
    // From here on every 2D flush goes straight to the backbuffer (unbloomed,
    // on top of the composite): HUD/nameplates/minimap/editor UI.
    backend_->BindDefaultTarget();
}

void Renderer::CompositeFrame() {
    if (!postGraph_.CompositeRan()) {
        CompositeSceneToBackbuffer();
    } else {
        // EndScene already composited this frame; just draw any 2D the app
        // pushed after EndScene (the HUD) onto the backbuffer.
        Flush2D();
    }
}

bool Renderer::CaptureBloomComparison(std::vector<uint8_t>& bloomOff,
                                      std::vector<uint8_t>& bloomOn) {
    if (!backend_ || !hdrEnabled_ || !HdrTarget().Valid()) return false;
    const bool savedBloom = bloomEnabled_;
    // Both captures composite the same (resolved) HDR target WITHOUT the 2D
    // overlay, so the two buffers differ only by the bloom term; the HUD is
    // flushed once at the end (it is drawn on top of the composite and is not
    // bloomed). The post chains are forced off (chains=false) exactly like the
    // old path, which never ran the post graph during the comparison.
    ResolveMainTarget();
    bloomEnabled_ = false;
    postGraph_.Execute(*backend_, MakePostParams(false));
    bloomOff.resize(static_cast<size_t>(screenW_) * screenH_ * 4);
    backend_->CaptureFrame(screenW_, screenH_, bloomOff.data());
    bloomEnabled_ = savedBloom;
    postGraph_.Execute(*backend_, MakePostParams(false));
    bloomOn.resize(static_cast<size_t>(screenW_) * screenH_ * 4);
    backend_->CaptureFrame(screenW_, screenH_, bloomOn.data());
    Flush2D();
    return true;
}

bool Renderer::CaptureTonemapComparison(std::vector<uint8_t>& clamped,
                                        std::vector<uint8_t>& tonemapped) {
    if (!backend_ || !hdrEnabled_ || !HdrTarget().Valid()) return false;
    const bool savedTonemap = tonemapEnabled_;
    // Same-frame diff of the tone-mapping operator: composite the SAME
    // resolved HDR target twice, once with ACES+exposure and once with the
    // T3.6 clamp reference. Bloom runs in both Executes on the same HDR input,
    // so its contribution is identical; the post chains are off (chains=false)
    // as in the old comparison path.
    ResolveMainTarget();
    tonemapEnabled_ = false;
    postGraph_.Execute(*backend_, MakePostParams(false));
    clamped.resize(static_cast<size_t>(screenW_) * screenH_ * 4);
    backend_->CaptureFrame(screenW_, screenH_, clamped.data());
    tonemapEnabled_ = savedTonemap;
    postGraph_.Execute(*backend_, MakePostParams(false));
    tonemapped.resize(static_cast<size_t>(screenW_) * screenH_ * 4);
    backend_->CaptureFrame(screenW_, screenH_, tonemapped.data());
    Flush2D();
    return true;
}

void Renderer::DrawSsaoDepthCasters(const math::Mat4& viewProj) {
    if (ssaoCasters_.empty()) return;
    // Painter's order far->near (the colour-encoded depth target has no depth
    // buffer), mirroring the shadow encoder.
    shadowSortKeys_.clear();
    shadowSortKeys_.reserve(ssaoCasters_.size());
    for (const ShadowSystem::ShadowDraw& draw : ssaoCasters_) {
        math::Vec3 center;
        if (!draw.models.empty()) {
            for (const math::Mat4& m : draw.models) center += m.TransformPoint(draw.bounds.Center());
            center = center * (1.0f / static_cast<float>(draw.models.size()));
        } else {
            center = draw.model.TransformPoint(draw.bounds.Center());
        }
        shadowSortKeys_.push_back({&draw, viewProj.TransformPoint(center).z});
    }
    std::sort(shadowSortKeys_.begin(), shadowSortKeys_.end(),
              [](const ShadowSystem::ShadowSortKey& a, const ShadowSystem::ShadowSortKey& b) {
                  return a.z > b.z;
              });
    for (const ShadowSystem::ShadowSortKey& k : shadowSortKeys_) {
        const ShadowSystem::ShadowDraw& draw = *k.draw;
        if (!draw.mesh.Valid()) continue;
        if (!draw.models.empty()) {
            backend_->UseShader(ssaoDepthShader_);
            backend_->SetUniformMat4("uMVP", viewProj);
            backend_->SetUniformFloat("uFar", sceneState_.ActiveCamera().farPlane);
            backend_->DrawMeshInstanced(draw.mesh, draw.models.data(),
                                        static_cast<uint32_t>(draw.models.size()));
        } else if (!draw.bones.empty() && ssaoDepthSkinnedShader_.Valid()) {
            // Linear-depth SKINNED variant (see kSsaoDepthSkinnedVertexShader):
            // the shadow skinned program writes window depth, which the post
            // chain would decode as ~990m at 10m distance.
            backend_->UseShader(ssaoDepthSkinnedShader_);
            boneUniformFlat_.resize(static_cast<size_t>(draw.boneCount) * 16);
            for (int i = 0; i < draw.boneCount; ++i)
                std::memcpy(boneUniformFlat_.data() + static_cast<size_t>(i) * 16,
                            draw.bones[static_cast<size_t>(i)].Data(), 16 * sizeof(float));
            backend_->SetUniformMat4Array("uBoneMatrices", boneUniformFlat_.data(), draw.boneCount);
            backend_->SetUniformMat4("uMVP", viewProj * draw.model);
            backend_->SetUniformFloat("uFar", sceneState_.ActiveCamera().farPlane);
            backend_->DrawMesh(draw.mesh);
        } else if (!draw.bones.empty()) {
            // No skinned linear-depth variant (shader build failed): fall back
            // to the static path so at least the model transform is right.
            backend_->UseShader(ssaoDepthMeshShader_);
            backend_->SetUniformMat4("uMVP", viewProj * draw.model);
            backend_->SetUniformFloat("uFar", sceneState_.ActiveCamera().farPlane);
            backend_->DrawMesh(draw.mesh);
        } else {
            backend_->UseShader(ssaoDepthMeshShader_);
            backend_->SetUniformMat4("uMVP", viewProj * draw.model);
            backend_->SetUniformFloat("uFar", sceneState_.ActiveCamera().farPlane);
            backend_->DrawMesh(draw.mesh);
        }
    }
}

void Renderer::DrawGBufferCasters(const math::Mat4& viewProj) {
    if (ssaoCasters_.empty() || !Program("gbuffer").Valid()) return;
    for (const ShadowSystem::ShadowDraw& draw : ssaoCasters_) {
        if (!draw.mesh.Valid()) continue;
        const bool instanced = !draw.models.empty();
        const bool skinned = !draw.bones.empty() && Program("gbuffer_skinned").Valid();
        const ShaderHandle sh = instanced ? Program("gbuffer_instanced")
                               : skinned ? Program("gbuffer_skinned")
                                         : Program("gbuffer");
        if (!sh.Valid()) continue;
        // ApplyMaterial binds the albedo/MR/occlusion textures + sets roughness,
        // metallic, tint (so the GBUFFER branch's indirect radiance uses the
        // REAL material), uploads the scene uniforms (per program), and sets the
        // opaque/depth state. mvp is the final model->clip transform.
        const math::Mat4 mvp = instanced ? viewProj : viewProj * draw.model;
        ApplyMaterial(draw.material, mvp, draw.model, NormalMatrix(draw.model), sh);
        if (!draw.models.empty()) {
            backend_->DrawMeshInstanced(draw.mesh, draw.models.data(),
                                        static_cast<uint32_t>(draw.models.size()));
        } else if (skinned) {
            boneUniformFlat_.resize(static_cast<size_t>(draw.boneCount) * 16);
            for (int i = 0; i < draw.boneCount; ++i)
                std::memcpy(boneUniformFlat_.data() + static_cast<size_t>(i) * 16,
                            draw.bones[static_cast<size_t>(i)].Data(), 16 * sizeof(float));
            backend_->SetUniformMat4Array("uBoneMatrices", boneUniformFlat_.data(), draw.boneCount);
            backend_->DrawMesh(draw.mesh);
        } else {
            backend_->DrawMesh(draw.mesh);
        }
    }
}

void Renderer::BeginTransparentPass() {
    if (!hdrEnabled_ || !HdrTarget().Valid()) return;
    // Make the opaque image single-sample + current (ResolveMainTarget is a
    // no-op without MSAA), then copy the colour and resolve the depth so the
    // water program can sample what is behind the surface.
    ResolveMainTarget();
    RenderTargetDesc desc;
    desc.width = hdrW_;
    desc.height = hdrH_;
    desc.floatColor = true;
    const RenderTargetHandle copy =
        transientTargets_.Acquire(*backend_, kTargetSceneColor, desc);
    const TextureHandle colorTex = transientTargets_.ColorTexture(kTargetSceneColor);
    if (copy.Valid() && colorTex.Valid()) backend_->ResolveRenderTarget(HdrTarget(), copy);
    EnsureSoftDepth(); // resolves the main depth to HdrDepthTarget() (no-op if MSAA off)
    transparentGrabbed_ = colorTex.Valid();
}

void Renderer::RenderPlanarReflection() {
    if (!backend_ || !planarReflectionEnabled_) return;
    // Nothing to reflect if no water was drawn (or no opaque casters recorded).
    if (!waterPresent_ || ssaoCasters_.empty()) return;
    const int rw = std::max(hdrW_ / 2, 1);
    const int rh = std::max(hdrH_ / 2, 1);
    RenderTargetDesc desc;
    desc.width = rw;
    desc.height = rh;
    desc.floatColor = true;
    bool recreated = false;
    const RenderTargetHandle reflectionRT =
        transientTargets_.Acquire(*backend_, kTargetReflection, desc, &recreated);
    if (recreated) reflectionReady_ = false;
    const TextureHandle reflectionTex = transientTargets_.ColorTexture(kTargetReflection);
    if (!reflectionRT.Valid() || !reflectionTex.Valid()) return;
    // Mirror the camera across the water plane (y = 0): reflectionVP = VP * M,
    // M = diag(1, -1, 1, 1). The reflected image aligns with the main camera's
    // screen, so the water shader projects its own surface point through this VP.
    math::Mat4 mirror = math::Mat4::Identity();
    mirror.m[5] = -1.0f;
    reflectionVP_ = sceneState_.ViewProjection() * mirror;
    backend_->BindRenderTarget(reflectionRT);
    backend_->SetViewport(0, 0, rw, rh);
    backend_->SetScissor(0, 0, 0, 0, false);
    const Color& top = sceneState_.SkyTop();
    backend_->Clear({top.r, top.g, top.b, 1.0f}, 1.0f);
    // Render the actual sky (gradient + sun + clouds) through the mirrored
    // camera so the reflected sky is the real one, not a flat clear colour.
    const math::Vec3 cam = sceneState_.CamPos();
    DrawSkyQuad(reflectionVP_, math::Vec3{cam.x, -cam.y, cam.z});
    // A mirror reverses triangle winding: rasterize both faces.
    backend_->SetCullMode(CullMode::None);
    DrawReflectionCasters(reflectionVP_);
    // Restore the main scene target (its full viewport) for the composite.
    RebindMainTarget();
    reflectionReady_ = true;
}

void Renderer::DrawReflectionCasters(const math::Mat4& viewProj) {
    if (ssaoCasters_.empty()) return;
    const ShaderHandle litMesh = Program("lit");
    const ShaderHandle litInst = Program("lit_instanced");
    const ShaderHandle litSkin = Program("lit_skinned");
    for (const ShadowSystem::ShadowDraw& draw : ssaoCasters_) {
        if (!draw.mesh.Valid() || draw.material.water) continue; // no self-reflection
        const bool instanced = !draw.models.empty();
        // Water sits at y = 0 (the mirror plane). Only geometry that stands
        // appreciably ABOVE the surface should be mirrored - a beach / ground
        // plane / sea-floor shelf hugs the waterline, so its mirror image just
        // smears a flat, hard-edged slab across the water. Drop casters whose
        // world bounds never rise above kMinReflectHeight (per instance).
        constexpr float kMinReflectHeight = 1.5f;
        auto tooLowToReflect = [&](const math::Mat4& m) {
            const math::AABB& b = draw.bounds;
            const bool hasBounds =
                b.min.x < b.max.x || b.min.y < b.max.y || b.min.z < b.max.z;
            if (!hasBounds) return false; // unknown bounds: keep it
            float maxY = -1e30f;
            for (int ci = 0; ci < 8; ++ci) {
                const math::Vec3 corner{(ci & 1) ? b.max.x : b.min.x,
                                        (ci & 2) ? b.max.y : b.min.y,
                                        (ci & 4) ? b.max.z : b.min.z};
                maxY = std::fmax(maxY, m.TransformPoint(corner).y);
            }
            return maxY < kMinReflectHeight;
        };
        bool allTooLow = true;
        if (instanced) {
            for (const math::Mat4& m : draw.models) {
                if (!tooLowToReflect(m)) { allTooLow = false; break; }
            }
        } else {
            allTooLow = tooLowToReflect(draw.model);
        }
        if (allTooLow) continue;
        const bool skinned = !draw.bones.empty() && litSkin.Valid();
        const ShaderHandle sh = instanced ? litInst : (skinned ? litSkin : litMesh);
        if (!sh.Valid()) continue;
        const math::Mat4 mvp = instanced ? viewProj : viewProj * draw.model;
        ApplyMaterial(draw.material, mvp, draw.model, NormalMatrix(draw.model), sh);
        if (instanced) {
            backend_->DrawMeshInstanced(draw.mesh, draw.models.data(),
                                        static_cast<uint32_t>(draw.models.size()));
        } else if (skinned) {
            boneUniformFlat_.resize(static_cast<size_t>(draw.boneCount) * 16);
            for (int i = 0; i < draw.boneCount; ++i)
                std::memcpy(boneUniformFlat_.data() + static_cast<size_t>(i) * 16,
                            draw.bones[static_cast<size_t>(i)].Data(), 16 * sizeof(float));
            backend_->SetUniformMat4Array("uBoneMatrices", boneUniformFlat_.data(), draw.boneCount);
            backend_->DrawMesh(draw.mesh);
        } else {
            backend_->DrawMesh(draw.mesh);
        }
    }
}

} // namespace neon::gfx
