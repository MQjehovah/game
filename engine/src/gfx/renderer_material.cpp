#include "neon/gfx/renderer.hpp"

#include <algorithm>
#include <cmath>

// Material + scene-uniform submission split out of renderer.cpp so the
// per-draw uniform binding code can be read and changed independently of
// pass orchestration. Definitions remain Renderer members.
namespace neon::gfx {

void Renderer::ApplyMaterial(const Material& material, const math::Mat4& mvp,
                             const math::Mat4& model, const math::Mat4& normalMat,
                             ShaderHandle shader) {
    backend_->UseShader(shader);
    backend_->SetCullMode(material.doubleSided ? CullMode::None : CullMode::Back);
    // Alpha-blended geometry keeps the DEPTH TEST (fragments behind opaque
    // geometry are still rejected - without it every fur shell / particle
    // layer stacks from every angle into a dark smear) and only disables the
    // depth WRITE so blended pixels do not occlude later draws.
    backend_->SetDepthTest(sceneState_.DepthAvailable() && material.depthTest,
                           !material.transparent);
    backend_->SetBlendMode(material.transparent
                               ? (material.additive ? BlendMode::Additive : BlendMode::Alpha)
                               : BlendMode::Opaque);

    backend_->SetUniformMat4("uMVP", mvp);
    backend_->SetUniformVec2("uTiling", {material.uvRepeat, material.uvRepeat});
    // Per-vertex vegetation wind (lit shader bends the mesh; 0 = static).
    backend_->SetUniformFloat("uWindSway", material.windSway);
    backend_->BindTexture(0, material.albedo.Valid() ? material.albedo : white_);
    backend_->SetUniformInt("uAlbedo", 0);
    // G4 terrain splatmap: bind the grass texture + dirt/rock colors when the
    // terrain shader variant is active (other shaders ignore these uniforms).
    // Layered terrain reuses units 1/2/3 for its three texture arrays: the
    // legacy splat path only needs unit 1 (grass albedo), and a terrain
    // material does not sample metallic-roughness/occlusion, so no extra
    // sampler slots are needed (the backend only exposes 25).
    const bool terrainLayers = material.terrainAlbedoArray.Valid();
    backend_->BindTexture(1, terrainLayers
                                 ? material.terrainAlbedoArray
                                 : (material.grassTex.Valid() ? material.grassTex : white_));
    if (terrainLayers) {
        backend_->SetUniformInt("uTerrainAlbedo", 1);
        backend_->BindTexture(2, material.terrainNormalArray.Valid()
                                     ? material.terrainNormalArray
                                     : white_);
        backend_->SetUniformInt("uTerrainNormal", 2);
        backend_->BindTexture(3, material.terrainOrmArray.Valid()
                                     ? material.terrainOrmArray
                                     : white_);
        backend_->SetUniformInt("uTerrainOrm", 3);
        backend_->SetUniformInt("uHasTerrainLayers", 1);
        for (int i = 0; i < 4; ++i) {
            const char* layerNames[4] = {"uTerrainLayer0", "uTerrainLayer1",
                                         "uTerrainLayer2", "uTerrainLayer3"};
            const char* uvNames[4] = {"uTerrainUvScale0", "uTerrainUvScale1",
                                      "uTerrainUvScale2", "uTerrainUvScale3"};
            backend_->SetUniformInt(layerNames[i], material.terrainLayers[i]);
            backend_->SetUniformFloat(uvNames[i], material.terrainUvScale[i]);
        }
        backend_->SetUniformFloat("uTerrainSnowLine", material.terrainSnowLine);
    } else {
        backend_->SetUniformInt("uGrassTex", 1);
        backend_->SetUniformInt("uHasGrassTex", material.grassTex.Valid() ? 1 : 0);
        backend_->SetUniformInt("uHasTerrainLayers", 0);
    }
    backend_->SetUniformVec4("uDirtColor",
                             {material.dirtColor.r, material.dirtColor.g,
                              material.dirtColor.b, material.dirtColor.a});
    backend_->SetUniformVec4("uRockColor",
                             {material.rockColor.r, material.rockColor.g,
                              material.rockColor.b, material.rockColor.a});
    backend_->SetUniformInt("uHasTexture", material.albedo.Valid() ? 1 : 0);
    // Alpha cutout: the lit shader discards albedo.a < uAlphaTest when > 0.
    // alphaTest survives only when there is an albedo to cut against and the
    // material requests it (glTF MASK foliage cards + procedurally-tufted grass).
    backend_->SetUniformFloat("uAlphaTest", material.alphaTest ? material.alphaCutoff : 0.0f);
    // Coplanar layered content (decals, water sheets) gets a slope-scaled
    // depth bias so the overlay wins/loses depth deterministically instead of
    // z-fighting (see the Rift water-vs-riverbed investigation).
    backend_->SetPolygonOffset(material.polygonOffset, material.polygonOffset);
    backend_->SetUniformInt("uHasMR", material.metallicRoughness.Valid() ? 1 : 0);
    backend_->SetUniformInt("uHasAO", material.occlusion.Valid() ? 1 : 0);
    backend_->SetUniformInt("uHasEmissive", material.emissive.Valid() ? 1 : 0);
    backend_->SetUniformFloat("uAOStrength", material.aoStrength);
    backend_->SetUniformFloat("uEmissiveIntensity", material.emissiveIntensity);
    backend_->SetUniformVec4("uTint", {material.tint.r, material.tint.g, material.tint.b, material.tint.a});
    backend_->SetUniformFloat("uMetallic", material.metallic);
    backend_->SetUniformFloat("uRoughness", material.roughness);
    backend_->SetUniformFloat("uClearcoat", material.clearcoat);
    backend_->SetUniformFloat("uClearcoatRoughness", material.clearcoatRoughness);
    // Water params (only read by the dedicated water program).
    backend_->SetUniformVec4("uWaterParams",
                             {material.waterWaveScale, material.waterWaveSpeed,
                              material.waterWaveStrength, material.waterSpecular});
    backend_->SetUniformVec4("uWaterParams2", {material.waterSpecPower, 0.0f, 0.0f, 0.0f});
    backend_->SetUniformVec4("uWaterDeep", {material.waterDeep.r, material.waterDeep.g,
                                            material.waterDeep.b, 1.0f});
    backend_->SetUniformVec4("uWaterShallow", {material.waterShallow.r, material.waterShallow.g,
                                               material.waterShallow.b, 1.0f});
    if (!terrainLayers) {
        backend_->BindTexture(2, material.metallicRoughness);
        backend_->BindTexture(3, material.occlusion);
    }
    backend_->SetUniformInt("uMR", 2);
    backend_->SetUniformInt("uOcclusion", 3);
    backend_->BindTexture(4, material.emissive);
    backend_->SetUniformInt("uEmissive", 4);
    // A2 normal map: bound on texture unit 23 (20..22 are the IBL irradiance/
    // prefiltered/BRDF-LUT maps, 5..7 CSM shadows, 8..19 point shadows) and
    // disabled by default so the Lit shader samples it only when the material
    // carries one. Perturbation strength is authored per material.
    backend_->BindTexture(23, material.normalMap.Valid() ? material.normalMap : white_);
    backend_->SetUniformInt("uNormalMap", 23);
    backend_->SetUniformInt("uHasNormalMap", material.normalMap.Valid() ? 1 : 0);
    backend_->SetUniformFloat("uNormalScale", material.normalScale);
    backend_->SetUniformInt("uReceiveShadow", material.receiveShadow ? 1 : 0);
    // Diagnostic view (NEON_SHADOW_DEBUG=1: raw cascade shadow factor, 2:
    // cascade index colours) replaces the shaded colour. Resolved once per
    // frame: getenv in a per-draw path would show up in a profile.
    if (shadowDebug_ < 0) {
        const char* dbg = std::getenv("NEON_SHADOW_DEBUG");
        shadowDebug_ = dbg ? atoi(dbg) : 0;
    }
    backend_->SetUniformInt("uShadowDebug", shadowDebug_);

    if (material.lit) {
        backend_->SetUniformMat4("uModel", model);
        backend_->SetUniformMat4("uNormalMat", normalMat);
        backend_->SetUniformFloat("uShininess", material.shininess);
        // Selection / edge glow (no-op in shaders compiled without the uniforms,
        // e.g. the unlit variant; the lit + skinned-lit programs carry them).
        backend_->SetUniformVec3("uHighlightColor",
                                 {material.highlightColor.r, material.highlightColor.g,
                                  material.highlightColor.b});
        backend_->SetUniformFloat("uHighlightStrength", material.highlightStrength);
        // B1: the per-frame scene uniform block (sun/lights/fog/view/shadow/IBL)
        // is identical across every draw in a frame -- upload it once per
        // PROGRAM (uniform locations are per-program), so alternating shaders
        // in the draw stream no longer re-upload the whole block per draw.
        // Dense per-shader stamp table: one vector index per draw instead of an
        // unordered_map lookup in the hot material path.
        if (shader.id >= sceneUniformProgramStamps_.size())
            sceneUniformProgramStamps_.resize(static_cast<size_t>(shader.id) + 1, 0);
        uint64_t& appliedStamp = sceneUniformProgramStamps_[shader.id];
        if (appliedStamp != sceneUniformStamp_) {
            appliedStamp = sceneUniformStamp_;
            ApplySceneUniforms(shader);
        }
    }
}

namespace {
// Static uniform-name tables: constructing "uPointPos[" + i + "]" / shadow
// names with std::string on every program's first draw allocated dozens of
// small strings per frame. The arrays mirror the UBO layout exactly.
constexpr const char* kPointPosNames[SceneState::kMaxPointLights] = {
    "uPointPos[0]", "uPointPos[1]", "uPointPos[2]", "uPointPos[3]",
    "uPointPos[4]", "uPointPos[5]", "uPointPos[6]", "uPointPos[7]"};
constexpr const char* kPointColorNames[SceneState::kMaxPointLights] = {
    "uPointColor[0]", "uPointColor[1]", "uPointColor[2]", "uPointColor[3]",
    "uPointColor[4]", "uPointColor[5]", "uPointColor[6]", "uPointColor[7]"};
constexpr const char* kPointRadiusNames[SceneState::kMaxPointLights] = {
    "uPointRadius[0]", "uPointRadius[1]", "uPointRadius[2]", "uPointRadius[3]",
    "uPointRadius[4]", "uPointRadius[5]", "uPointRadius[6]", "uPointRadius[7]"};
constexpr const char* kSpotPosNames[SceneState::kMaxSpotLights] = {
    "uSpotPos[0]", "uSpotPos[1]", "uSpotPos[2]", "uSpotPos[3]"};
constexpr const char* kSpotDirNames[SceneState::kMaxSpotLights] = {
    "uSpotDir[0]", "uSpotDir[1]", "uSpotDir[2]", "uSpotDir[3]"};
constexpr const char* kSpotColorNames[SceneState::kMaxSpotLights] = {
    "uSpotColor[0]", "uSpotColor[1]", "uSpotColor[2]", "uSpotColor[3]"};
constexpr const char* kSpotRadiusNames[SceneState::kMaxSpotLights] = {
    "uSpotRadius[0]", "uSpotRadius[1]", "uSpotRadius[2]", "uSpotRadius[3]"};
constexpr const char* kSpotCosInnerNames[SceneState::kMaxSpotLights] = {
    "uSpotCosInner[0]", "uSpotCosInner[1]", "uSpotCosInner[2]", "uSpotCosInner[3]"};
constexpr const char* kSpotCosOuterNames[SceneState::kMaxSpotLights] = {
    "uSpotCosOuter[0]", "uSpotCosOuter[1]", "uSpotCosOuter[2]", "uSpotCosOuter[3]"};
constexpr const char* kPointShadowNames[ShadowSystem::kShadowPointLights * 6] = {
    "uPointShadowMap0", "uPointShadowMap1", "uPointShadowMap2", "uPointShadowMap3",
    "uPointShadowMap4", "uPointShadowMap5", "uPointShadowMap6", "uPointShadowMap7",
    "uPointShadowMap8", "uPointShadowMap9", "uPointShadowMap10", "uPointShadowMap11"};
} // namespace

void Renderer::ApplySceneUniforms(ShaderHandle shader) {
    (void)shader;
    backend_->SetUniformVec3("uCamPos", sceneState_.CamPos());
    // Monotonic clock for animated materials (water waves). Per-program upload
    // (uniform locations are per-program); VK writes the shared UBO.
    backend_->SetUniformFloat("uTime", skyTime_);
    backend_->SetUniformVec3("uSunDir", sceneState_.SunDir());
    const Color& sunColor = sceneState_.SunColor();
    backend_->SetUniformVec3("uSunColor", {sunColor.r, sunColor.g, sunColor.b});
    backend_->SetUniformFloat("uAmbient", sceneState_.Ambient());
    const Color& ambientColor = sceneState_.AmbientColor();
    backend_->SetUniformVec3("uAmbientColor",
                             {ambientColor.r, ambientColor.g, ambientColor.b});
    const Color& groundColor = sceneState_.AmbientGroundColor();
    backend_->SetUniformVec3("uAmbientGroundColor",
                             {groundColor.r, groundColor.g, groundColor.b});
    backend_->SetUniformInt("uGammaCorrect", gammaCorrect_ ? 1 : 0);
    const int pointCount =
        std::min(sceneState_.PointCount(), static_cast<int>(SceneState::kMaxPointLights));
    backend_->SetUniformInt("uPointCount", pointCount);
    for (int i = 0; i < pointCount; ++i) {
        backend_->SetUniformVec3(kPointPosNames[i], sceneState_.PointPos()[i]);
        const Color& pc = sceneState_.PointColor()[i];
        backend_->SetUniformVec3(kPointColorNames[i], {pc.r, pc.g, pc.b});
        backend_->SetUniformFloat(kPointRadiusNames[i], sceneState_.PointRadius()[i]);
    }
    const int spotCount =
        std::min(sceneState_.SpotCount(), static_cast<int>(SceneState::kMaxSpotLights));
    backend_->SetUniformInt("uSpotCount", spotCount);
    for (int i = 0; i < spotCount; ++i) {
        backend_->SetUniformVec3(kSpotPosNames[i], sceneState_.SpotPos()[i]);
        backend_->SetUniformVec3(kSpotDirNames[i], sceneState_.SpotDir()[i]);
        const Color& sc = sceneState_.SpotColor()[i];
        backend_->SetUniformVec3(kSpotColorNames[i], {sc.r, sc.g, sc.b});
        backend_->SetUniformFloat(kSpotRadiusNames[i], sceneState_.SpotRadius()[i]);
        backend_->SetUniformFloat(kSpotCosInnerNames[i], sceneState_.SpotCosInner()[i]);
        backend_->SetUniformFloat(kSpotCosOuterNames[i], sceneState_.SpotCosOuter()[i]);
    }
    backend_->SetUniformVec3("uPlayerLightPos", sceneState_.PlayerLightPos());
    const Color& plc = sceneState_.PlayerLightColor();
    backend_->SetUniformVec3("uPlayerLightColor",
                             {plc.r, plc.g, plc.b});
    backend_->SetUniformFloat("uPlayerLightRadius", sceneState_.PlayerLightRadius());
    backend_->SetUniformInt("uPlayerLightEnabled", sceneState_.PlayerLightEnabled() ? 1 : 0);
    const Color& fogColor = sceneState_.FogColor();
    backend_->SetUniformVec3("uFogColor", {fogColor.r, fogColor.g, fogColor.b});
    backend_->SetUniformFloat("uFogStart", sceneState_.FogStart());
    backend_->SetUniformFloat("uFogEnd", sceneState_.FogEnd());
    backend_->SetUniformMat4("uViewMatrix", sceneState_.View());
    {
        float flatVP[3 * 16];
        for (int i = 0; i < ShadowSystem::kShadowCascades; ++i)
            std::memcpy(flatVP + i * 16, shadowSystem_.LightViewProj()[i].Data(),
                        16 * sizeof(float));
        backend_->SetUniformMat4Array("uLightVP", flatVP, ShadowSystem::kShadowCascades);
    }
    const float* splits = shadowSystem_.CascadeSplits();
    backend_->SetUniformVec4("uCascadeSplits",
                             {splits[1], splits[2], splits[3], splits[0]});
    backend_->SetUniformVec2("uShadowTexel",
                             {1.0f / static_cast<float>(shadowSystem_.ShadowSize()),
                              1.0f / static_cast<float>(shadowSystem_.ShadowSize())});
    {
        const float* texelWorld = shadowSystem_.CascadeTexelWorld();
        backend_->SetUniformVec3("uShadowTexelWorld",
                                 {texelWorld[0], texelWorld[1], texelWorld[2]});
    }
    backend_->SetUniformFloat("uShadowSoftness", shadowSoftness_);
    backend_->SetUniformFloat("uShadowNormalOffset", shadowNormalOffset_);
    backend_->SetUniformInt("uShadowEnabled", shadowSystem_.CsmActive() ? 1 : 0);
    const TextureHandle* shadowTex = shadowSystem_.ShadowDepthTex();
    backend_->BindTexture(5, shadowTex[0]);
    backend_->SetUniformInt("uShadowMap0", 5);
    backend_->BindTexture(6, shadowTex[1]);
    backend_->SetUniformInt("uShadowMap1", 6);
    backend_->BindTexture(7, shadowTex[2]);
    backend_->SetUniformInt("uShadowMap2", 7);

    // Point-light cubemap shadows: 2 lights x 6 faces on texture units
    // 8..19. When the pass is inactive the uniforms are set to valid units
    // anyway (harmless: the shader never samples them), so inactive lights
    // only leave their units unbound.
    const int psLightCount =
        shadowSystem_.PointShadowsActive()
            ? std::min(sceneState_.PointCount(), ShadowSystem::kShadowPointLights)
            : 0;
    backend_->SetUniformInt("uPointShadowEnabled", shadowSystem_.PointShadowsActive() ? 1 : 0);
    backend_->SetUniformInt("uPointShadowLightCount", psLightCount);
    backend_->SetUniformVec2("uPointShadowTexel",
                             {1.0f / static_cast<float>(ShadowSystem::kPointShadowSize),
                              1.0f / static_cast<float>(ShadowSystem::kPointShadowSize)});
    const TextureHandle* pointShadowTex = shadowSystem_.PointShadowDepthTex();
    constexpr int kPointShadowCubemaps = ShadowSystem::kShadowPointLights * 6;
    for (int i = 0; i < kPointShadowCubemaps; ++i) {
        const int slot = 8 + i;
        const int light = i / 6;
        if (light < psLightCount) backend_->BindTexture(slot, pointShadowTex[i]);
        backend_->SetUniformInt(kPointShadowNames[i], slot);
    }

    // IBL environment maps (texture units 20..22): irradiance, prefiltered
    // specular, BRDF LUT. When no environment exists yet (IBL off, or
    // recompute pending) the uniforms stay at their GLSL defaults
    // (uIblStrength = 0) so the shader contributes no IBL term.
    if (sceneState_.IblValid()) {
        iblWasValid_ = true;
        backend_->SetUniformFloat("uIblStrength", sceneState_.IblStrength());
        backend_->SetUniformFloat("uRoughnessMin", ibl::kRoughnessMin);
        backend_->BindTexture(20, sceneState_.IblIrradianceTex());
        backend_->SetUniformInt("uIrradianceMap", 20);
        backend_->BindTexture(21, sceneState_.IblPrefilteredTex());
        backend_->SetUniformInt("uPrefilteredMap", 21);
        backend_->BindTexture(22, sceneState_.IblBrdfLutTex());
        backend_->SetUniformInt("uBrdfLUT", 22);
    } else if (iblWasValid_) {
        // The IBL set went invalid after having been uploaded (recompute
        // failure / SceneState::Shutdown): zero the strength so the shader
        // contributes no IBL term instead of sampling stale/destroyed handles.
        backend_->SetUniformFloat("uIblStrength", 0.0f);
        iblWasValid_ = false;
    }
    // A3 probe-field GI atlas (texture unit 24, after normalMap on 23 and IBL on
    // 20..22): sampled by world position for indirect diffuse, blended into the
    // IBL ambient. Disabled when no atlas is bound (invalid handle): the GLSL
    // defaults (uLightProbeEnabled = 0, empty texture) make the term a no-op.
    if (lightProbeAtlas_.Valid()) {
        backend_->BindTexture(24, lightProbeAtlas_);
        backend_->SetUniformInt("uLightProbeAtlas", 24);
        backend_->SetUniformInt("uLightProbeEnabled", 1);
        const math::Vec3 mn = lightProbeBounds_.min;
        const math::Vec3 ex = lightProbeBounds_.max - lightProbeBounds_.min;
        backend_->SetUniformVec3("uLightProbeMin", mn);
        backend_->SetUniformVec3("uLightProbeExtent", ex);
        backend_->SetUniformFloat("uLightProbeRes", static_cast<float>(lightProbeRes_));
        backend_->SetUniformFloat("uLightProbeInvMax",
                                  1.0f / (lightProbeMaxIrr_ > 0.0f ? lightProbeMaxIrr_ : 1.0f));
    } else {
        backend_->SetUniformInt("uLightProbeEnabled", 0);
        backend_->BindTexture(24, white_);
        backend_->SetUniformInt("uLightProbeAtlas", 24);
    }
}


} // namespace neon::gfx
