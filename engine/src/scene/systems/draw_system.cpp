// C1: DrawSystem (Task 16): the draw subsystem of GameRuntime.
// BuildDrawList / SyncDrawKeys / ResolveOrSkip / ResolveDrawItem /
// ResolveMeshKey / VegetationMesh / DrawVegetation were migrated from
// game_runtime_draw.cpp; the whole Draw() body comes from game_runtime.cpp.
// Pure mechanical split: original bodies kept line by line, only GameRuntime
// state (world_/cfg_/FullAssetPath/animations_/hud_/sceneTree_/scriptCtx_/
// hosts_/hiddenEntities_/uiScale_/uiOffset_/postFx) became injected params.
#include "neon/scene/systems/draw_system.hpp"

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <unordered_map>

#include "neon/assets/asset_manager.hpp"
#include "neon/assets/mesh_format.hpp"
#include "neon/core/log.hpp"
#include "neon/core/profiler.hpp"
#include "neon/core/result.hpp"
#include "neon/core/rng.hpp"
#include "neon/gfx/renderer.hpp"
#include "neon/gfx/terrain_streamer.hpp"
#include "neon/gfx/trail.hpp"
#include "neon/gfx/scene_props.hpp"
#include "neon/gfx/terrain.hpp"
#include "neon/world/noise.hpp"
#include "neon/world/terrain_world.hpp"
#include "neon/scene/render_stack.hpp"
#include "neon/scene/scene_file.hpp"
#include "neon/scene/skinned_model.hpp"
#include "neon/scene/systems/animation_system.hpp"
#include "neon/scene/systems/hud_system.hpp"
#include "neon/scene/systems/projectile_system.hpp"
#include "neon/scene/systems/scene_particle_system.hpp"
#include "neon/scene/systems/scene_tree_system.hpp"
#include "neon/scene/systems/script_canvas.hpp"
#include "neon/script/bindings.hpp"
#include "../game_runtime_priv.hpp"

namespace neon::scene {
using namespace detail; // SameMaterial / SelectLodMesh / EntityKey

namespace {

// glTF material-layer selection (SceneMesh::materialInclude / materialExclude).
// A multi-state kit-piece map - Summoner's Rift ships Base / Walled / Upgraded /
// Tunnel / Chemtech / Hextech / Cloud / Ocean / Infernal / Mountain variants of
// every terrain cell and prop - stacks all states at identical coordinates, so
// drawing them together z-fights into a patchwork of mismatched ground and
// doubled-up props. The scene picks one state by substring-matching the glTF
// material name (include = whitelist when non-empty, then exclude = blacklist).
bool MaterialLayerSelected(const std::vector<std::string>& include,
                           const std::vector<std::string>& exclude,
                           const std::string& name) {
    if (!include.empty()) {
        bool hit = false;
        for (const std::string& p : include) {
            if (name.find(p) != std::string::npos) { hit = true; break; }
        }
        if (!hit) return false;
    }
    for (const std::string& p : exclude) {
        if (name.find(p) != std::string::npos) return false;
    }
    return true;
}

// A script error inside on_render() (a HUD/VFX draw callback that runs every
// frame) used to log one line per frame forever: a single nil field produced
// 25k+ identical "[script] on_render() failed" lines in one session, drowning
// the log file and the editor log panel. The first few occurrences still log
// verbatim (so the error is visible and reportable); after that only a periodic
// summary with the suppressed count is emitted.
core::LogThrottle& RenderErrorThrottle() {
    static core::LogThrottle throttle(4, 600);
    return throttle;
}

// Step E2 (TAA motion vectors): does this transform differ from the previous
// frame's? A pure translation/rotation/scale change of any object is what makes
// it a velocity caster; an epsilon keeps float noise in the scene tree from
// classifying every static prop as moving.
bool SameTransform(const math::Mat4& a, const math::Mat4& b) {
    for (int i = 0; i < 16; ++i) {
        if (std::fabs(a.m[i] - b.m[i]) > 1e-5f) return false;
    }
    return true;
}

// Spatial mesh chunking for oversized static glTF nodes. The Summoner's Rift
// map is a 181-node glTF whose triangle mass sits in a handful of huge nodes
// (one node = 455k triangles), so the whole terrain is submitted every frame
// (and for every shadow cascade) even though only a slice is on screen. Split
// each such node's triangles into a `gridN x gridN` grid over its local XZ
// bounds and return one sub-mesh per occupied cell (vertices remapped per cell,
// positions unchanged so the node transform still applies). The draw loop's
// per-sub-node frustum cull then drops the off-screen cells.
std::vector<gfx::Mesh> ChunkMesh(gfx::Renderer& renderer, const gfx::Mesh& src, int gridN) {
    std::vector<gfx::Mesh> out;
    const std::vector<gfx::Vertex3D>& verts = src.CpuVerts();
    const std::vector<uint16_t>& idx16 = src.CpuIndices();
    const std::vector<uint32_t>& idx32 = src.CpuIndicesU32();
    if (verts.empty()) return out;
    const bool use32 = !idx32.empty();
    const size_t triCount = use32 ? idx32.size() / 3 : idx16.size() / 3;
    if (triCount == 0) return out;
    if (gridN < 2) gridN = 2;
    const math::AABB& b = src.Bounds();
    const float ex = std::fmax(1e-4f, b.max.x - b.min.x);
    const float ez = std::fmax(1e-4f, b.max.z - b.min.z);

    struct Bucket {
        std::unordered_map<uint32_t, uint32_t> remap;
        std::vector<gfx::Vertex3D> v;
        std::vector<uint32_t> i;
    };
    std::vector<Bucket> buckets(static_cast<size_t>(gridN) * gridN);
    auto cellOf = [&](const math::Vec3& p, int& cx, int& cz) {
        cx = static_cast<int>(std::floor((p.x - b.min.x) / ex * gridN));
        cz = static_cast<int>(std::floor((p.z - b.min.z) / ez * gridN));
        cx = std::clamp(cx, 0, gridN - 1);
        cz = std::clamp(cz, 0, gridN - 1);
    };
    for (size_t t = 0; t < triCount; ++t) {
        const uint32_t i0 = use32 ? idx32[t * 3] : idx16[t * 3];
        const uint32_t i1 = use32 ? idx32[t * 3 + 1] : idx16[t * 3 + 1];
        const uint32_t i2 = use32 ? idx32[t * 3 + 2] : idx16[t * 3 + 2];
        const uint32_t nv = static_cast<uint32_t>(verts.size());
        if (i0 >= nv || i1 >= nv || i2 >= nv) continue;
        const math::Vec3 c = (verts[i0].pos + verts[i1].pos + verts[i2].pos) * (1.0f / 3.0f);
        int cx = 0, cz = 0;
        cellOf(c, cx, cz);
        Bucket& bk = buckets[static_cast<size_t>(cz) * gridN + cx];
        for (uint32_t vi : {i0, i1, i2}) {
            auto it = bk.remap.find(vi);
            if (it == bk.remap.end()) {
                const uint32_t ni = static_cast<uint32_t>(bk.v.size());
                bk.v.push_back(verts[vi]);
                bk.i.push_back(ni);
                bk.remap.emplace(vi, ni);
            } else {
                bk.i.push_back(it->second);
            }
        }
    }
    out.reserve(buckets.size());
    for (Bucket& bk : buckets) {
        if (bk.i.empty()) continue;
        out.push_back(gfx::Mesh::CreateFromDataU32(renderer, bk.v.data(),
                                                   static_cast<uint32_t>(bk.v.size()),
                                                   bk.i.data(),
                                                   static_cast<uint32_t>(bk.i.size()),
                                                   "gltf_chunk"));
    }
    return out;
}

// Nodes at or above this triangle count get spatially chunked.
constexpr size_t kChunkTriangleThreshold = 20000;
constexpr int kChunkGrid = 8;

} // namespace

void DrawSystem::Configure(Content content) { content_ = std::move(content); }

DrawSystem::~DrawSystem() = default;

void DrawSystem::Build(ecs::World& world, AnimationSystem& anims) {
    // Synchronize with the live entity set: scripts can Spawn/Despawn entities
    // (SpawnSprite, Despawn) while running, so drop dead draws and append new
    // mesh/sprite entities each call while keeping resolved items cached.
    // Rebuild the hash index only when something actually died; in steady
    // state this used to clear + re-insert ~1400 keys (and allocate nodes)
    // every single frame. New items insert their key at the append site below.
    const size_t drawCountBefore = draws_.size();
    draws_.erase(std::remove_if(draws_.begin(), draws_.end(),
                                [&](const DrawItem& d) { return !world.Alive(d.ent); }),
                 draws_.end());
    if (draws_.size() != drawCountBefore) {
        drawKeys_.clear();
        drawKeys_.reserve(draws_.size() * 2 + 16);
        for (const DrawItem& d : draws_) drawKeys_.insert(EntityKey(d.ent));
    }
    // Task 12: per-entity animation state lives in AnimationSystem (not the
    // draw items). Drop the state+binding of every entity whose draw item is
    // gone - the binding points at the item's SkinnedModel, which is freed
    // with the item above (a stale binding would dangle on the next Tick).
    anims.Prune([this](uint64_t key) { return drawKeys_.count(key) != 0; });
    // M1: mirror each entity's SceneAnimOverride component into its animation
    // state (clip-name changes re-resolve; a deactivated override is dropped).
    // Entities without a registered state (unresolved skinned items) no-op;
    // ResolveDrawItem seeds their state from the component when it resolves.
    // With zero animation states (most non-skinned scenes) every SyncOverride
    // would just miss the map lookup, so skip the whole pass.
    if (anims.Count() > 0) {
        for (const DrawItem& d : draws_) {
            const SceneAnimOverride* ov = world.Get<SceneAnimOverride>(d.ent);
            if (!ov || !ov->active) {
                anims.SyncOverride(EntityKey(d.ent), {});
                continue;
            }
            anims.SyncOverride(EntityKey(d.ent),
                               {ov->clip, ov->loop, ov->speed, ov->crossFade, true});
        }
    }
    auto contains = [this](ecs::Entity e) { return drawKeys_.count(EntityKey(e)) != 0; };
    auto view = world.ViewAll<SceneMesh>();
    for (size_t i = 0; i < view.Size(); ++i) {
        ecs::Entity ent = world.EntityAt<SceneMesh>(i);
        if (contains(ent)) continue; // already tracked (resolved state kept)
        const SceneMesh* m = world.Get<SceneMesh>(ent);
        const SceneTransform* t = world.Get<SceneTransform>(ent);
        if (!m || !t) continue; // a mesh without a transform draws nothing
        // G2-3 chunked-LOD terrain: a terrain entity with chunkGridDiv > 0
        // becomes gridDiv x gridDiv patch draw items (each with its own LodChain
        // + per-patch distance LOD), instead of one monolithic terrain mesh.
        const SceneTerrain* terr = world.Get<SceneTerrain>(ent);
        if (m->meshKey == "terrain" && terr && terr->chunkGridDiv > 0 &&
            !terr->heights.empty()) {
            const int gd = math::IClamp(terr->chunkGridDiv, 1, 16);
            const float half = terr->size * 0.5f;
            const float chunkSize = terr->size / static_cast<float>(gd);
            for (int gz = 0; gz < gd; ++gz) {
                for (int gx = 0; gx < gd; ++gx) {
                    DrawItem c;
                    c.ent = ent;
                    c.meshKey = "terrain";
                    c.isTerrainChunk = true;
                    c.chunkGridX = gx;
                    c.chunkGridZ = gz;
                    c.chunkGridDiv = gd;
                    c.chunkCenterLocal = {-half + (gx + 0.5f) * chunkSize, 0.0f,
                                          -half + (gz + 0.5f) * chunkSize};
                    c.mat = gfx::Material::Lit({}, gfx::Color::White, 24.0f);
                    c.mat.doubleSided = true; // hide the LOD-crack skirt
                    // G4: overlay a material's albedo texture on the terrain.
                    // The terrain mesh carves its UV in world units and bakes
                    // grass/dirt/rock vertex colors; sampling the scene's albedoTex
                    // and multiplying (albedo *= uTint * vColor) layers the
                    // realistic texture on top of the layer-blended tint.
                    if (!m->albedoTex.empty()) {
                        assets::TextureLoadOptions opts;
                        opts.wrap = gfx::Wrap::Repeat; // terrain UV spans > [0,1]
                        c.mat.albedo =
                            content_.assets
                                ->LoadTexture(content_.fullAssetPath(m->albedoTex), opts)
                                .Handle();
                        c.mat.uvRepeat = std::max(m->uvRepeat, 1.0f);
                    }
                    draws_.push_back(std::move(c));
                }
            }
            drawKeys_.insert(EntityKey(ent));
            continue;
        }
        DrawItem item;
        item.ent = ent;
        item.meshKey = m->meshKey;
        item.lod = m->lod; // data-driven LOD chain spec; resolved at Draw time
        // Base material. A "gltf:" entity inherits the glTF node's baked PBR
        // material (albedo/metal-roughness/AO/emissive textures) so playtest
        // matches what the editor shows; otherwise start from a plain Lit
        // material. The entity's own color/metallic/roughness/texture fields
        // are then applied on top (mirroring EditorApp::ApplyMaterialParams),
        // so explicit material edits still win over the file's defaults.
        const bool gltfBase = m->meshKey.compare(0, 5, "gltf:") == 0 && content_.assets;
        if (gltfBase) {
            assets::GltfAsset gltf =
                content_.assets->LoadGLTF(content_.fullAssetPath(m->meshKey.substr(5)));
            if (!gltf.nodes.empty())
                item.mat = gltf.nodes[0].material;
            else
                item.mat = gfx::Material::Lit({}, ParseColorHex(m->colorHex), 24.0f);
            // nodes[0] is the file's first primitive; drop it when the entity's
            // material-layer filter rejects that primitive's name.
            if (!gltf.nodes.empty() &&
                !MaterialLayerSelected(m->materialInclude, m->materialExclude,
                                       gltf.nodes[0].materialName))
                item.suppressMesh = true;
        } else {
            item.mat = gfx::Material::Lit({}, ParseColorHex(m->colorHex), 24.0f);
        }
        // Props that bake colors into vertex data keep a white material tint so
        // the baked colors show through (mirrors EditorApp::ApplyMaterialParams).
        const bool bakedColor = m->meshKey == "terrain" || m->meshKey == "tree" ||
                                m->meshKey == "house" || m->meshKey == "house_roof" ||
                                m->meshKey == "bush" || m->meshKey == "water" ||
                                m->meshKey == "hero" || m->meshKey == "wolf" ||
                                m->meshKey == "npc" || m->meshKey.compare(0, 4, "npc:") == 0;
        // HDR tint override wins over colorHex; components above 1.0 emit
        // through the lit shader's tint self-glow (beacons, pickups, eyes).
        if (!m->tintRgb.empty()) {
            item.mat.tint = {m->tintRgb[0], m->tintRgb[1], m->tintRgb[2], 1.0f};
        } else if (bakedColor) {
            item.mat.tint = gfx::Color::White;
        } else if (!m->colorHex.empty() || !gltfBase) {
            // Empty colorHex means "no explicit tint"; keep the glTF material's
            // baked base colour instead of overwriting primitive 0 with white.
            item.mat.tint = ParseColorHex(m->colorHex);
        }
        item.mat.metallic = m->metallic;
        item.mat.roughness = m->roughness;
        item.mat.uvRepeat = m->uvRepeat;
        item.mat.windSway = m->windSway;
        item.mat.polygonOffset = m->polygonOffset;
        item.mat.aoStrength = m->ao;
        item.mat.emissiveIntensity = m->emissiveIntensity;
        item.mat.clearcoat = m->clearcoat;
        item.mat.clearcoatRoughness = m->clearcoatRoughness;
        // The procedural "water" mesh gets the dedicated water shader (animated
        // waves + Fresnel IBL reflection) instead of the plain lit surface. The
        // scene can also opt any surface in via `"water": true` and tune it.
        item.mat.water = (m->meshKey == "water") || m->water;
        // Water draws in the transparent pass (after all opaque geometry) so it
        // can sample the opaque scene colour + depth for screen-space
        // refraction; depth write is off, depth test on (occluded by opaque).
        if (item.mat.water) item.mat.transparent = true;
        item.mat.waterWaveScale = m->waterWaveScale;
        item.mat.waterWaveSpeed = m->waterWaveSpeed;
        item.mat.waterWaveStrength = m->waterWaveStrength;
        item.mat.waterSpecular = m->waterSpecular;
        item.mat.waterSpecPower = m->waterSpecPower;
        if (!m->waterDeepColorHex.empty())
            item.mat.waterDeep = ParseColorHex(m->waterDeepColorHex);
        if (!m->waterShallowColorHex.empty())
            item.mat.waterShallow = ParseColorHex(m->waterShallowColorHex);
        item.mat.waterRefraction = m->waterRefraction;
        item.mat.waterAbsorb = m->waterAbsorb;
        item.mat.waterReflection = m->waterReflection;
        item.mat.waterFoam = m->waterFoam;
        item.mat.castShadow = m->castShadow;
        item.mat.receiveShadow = m->receiveShadow;
        if (content_.assets) {
            // 3D mesh material textures always load with REPEAT wrap: models
            // can carry authored tiling UVs (beyond [0,1]) with uvRepeat=1,
            // and ClampToEdge smears edge pixels across the surface (the
            // "UV repeat is wrong" streaks). Clamp stays for sprites/UI which
            // resolve through different paths.
            assets::TextureLoadOptions opts;
            opts.wrap = gfx::Wrap::Repeat;
            if (!m->albedoTex.empty())
                item.mat.albedo =
                    content_.assets->LoadTexture(content_.fullAssetPath(m->albedoTex), opts)
                        .Handle();
            if (!m->mrTex.empty())
                item.mat.metallicRoughness =
                    content_.assets->LoadTexture(content_.fullAssetPath(m->mrTex), opts)
                        .Handle();
            if (!m->aoTex.empty())
                item.mat.occlusion =
                    content_.assets->LoadTexture(content_.fullAssetPath(m->aoTex), opts)
                        .Handle();
            if (!m->emissiveTex.empty())
                item.mat.emissive =
                    content_.assets->LoadTexture(content_.fullAssetPath(m->emissiveTex), opts)
                        .Handle();
            // A2 normal map: uses the DEFAULT clamp wrap (no tiling) since a
            // normal map shouldn't repeat like the base texture. The lit shader
            // perturbs N in tangent space; normalScale is authored per material.
            if (!m->normalTex.empty())
                item.mat.normalMap =
                    content_.assets
                        ->LoadTexture(content_.fullAssetPath(m->normalTex),
                                      assets::TextureLoadOptions{})
                        .Handle();
            item.mat.normalScale = m->normalScale;
        }
        // M1: the animation override lives on the SceneAnimOverride component;
        // ResolveDrawItem seeds the entity's AnimationSystem state from it, so
        // a newly-tracked item needs no animation fields on the draw item.
        draws_.push_back(std::move(item));
        drawKeys_.insert(EntityKey(ent));
    }
    auto spriteView = world.ViewAll<SceneSprite>();
    for (size_t i = 0; i < spriteView.Size(); ++i) {
        ecs::Entity ent = world.EntityAt<SceneSprite>(i);
        if (contains(ent)) continue;
        const SceneSprite* s = world.Get<SceneSprite>(ent);
        const SceneTransform* t = world.Get<SceneTransform>(ent);
        if (!s || !t) continue; // a sprite without a transform draws nothing
        DrawItem item;
        item.ent = ent;
        item.isSprite = true;
        item.billboard = s->billboard;
        item.spriteTex = s->texture;
        item.flipX = s->flipX;
        item.flipY = s->flipY;
        // Sequence-frame animation: keep the frame list on the draw item so
        // Draw can advance the clock and swap the texture each frame.
        item.spriteFrames = s->frames;
        item.spriteFps = s->fps;
        item.spriteLoop = s->loop;
        if (!s->frames.empty() && !s->frames[0].empty()) item.spriteTex = s->frames[0];
        // Spritesheet atlas wins over per-file frames (single texture).
        if (!s->sheet.empty()) {
            item.sheetTex = s->sheet;
            item.sheetFrames = s->sheetFrames;
            item.spriteTex = s->sheet;
            item.spriteFps = s->fps;
            item.spriteLoop = s->loop;
            item.spriteFrames.clear();
        }
        item.spriteFrame = -1;
        // 2D sprites are lit so the scene's ambient/sun/lights affect them.
        item.mat = gfx::Material::Lit({}, ParseColorHex(s->colorHex), 8.0f);
        draws_.push_back(std::move(item));
        drawKeys_.insert(EntityKey(ent));
    }
    // P1-1 tilemap: every non-empty cell becomes a sprite draw item offset by
    // its cell position (the entity scale sets the cell size).
    auto tileView = world.ViewAll<SceneTilemap>();
    for (size_t i = 0; i < tileView.Size(); ++i) {
        ecs::Entity ent = world.EntityAt<SceneTilemap>(i);
        if (contains(ent)) continue;
        const SceneTilemap* tm = world.Get<SceneTilemap>(ent);
        if (!tm) continue;
        for (int r = 0; r < tm->rows; ++r) {
            for (int c = 0; c < tm->cols; ++c) {
                const std::string& tex = tm->tiles[static_cast<size_t>(r) * tm->cols + c];
                if (tex.empty()) continue;
                DrawItem item;
                item.ent = ent;
                item.isSprite = true;
                item.spriteTex = tex;
                item.mat = gfx::Material::Unlit({});
                item.tileOffset = {static_cast<float>(c) + 0.5f,
                                   static_cast<float>(r) + 0.5f, 0.0f};
                draws_.push_back(std::move(item));
            }
        }
        drawKeys_.insert(EntityKey(ent));
    }
    // P2-1 ground decals: a flat textured quad on the XZ plane.
    auto decalView = world.ViewAll<SceneDecal>();
    for (size_t i = 0; i < decalView.Size(); ++i) {
        ecs::Entity ent = world.EntityAt<SceneDecal>(i);
        if (contains(ent)) continue;
        const SceneDecal* d = world.Get<SceneDecal>(ent);
        if (!d || d->texture.empty()) continue;
        DrawItem item;
        item.ent = ent;
        item.isDecal = true;
        item.spriteTex = d->texture;
        item.decalSize = d->size;
        item.decalHeight = d->height;
        item.mat = gfx::Material::Unlit({});
        item.mat.transparent = true;
        item.mat.additive = d->additive;
        item.mat.tint = {d->r, d->g, d->b, d->alpha};
        // Depth-projected decal: the renderer rebuilds the receiving surface
        // from the scene depth and conforms the decal to it.
        item.mat.decal = true;
        draws_.push_back(std::move(item));
        drawKeys_.insert(EntityKey(ent));
    }
}

// B6: re-sync the alive-entity index after every append site in BuildDrawList
// (keys repeat across terrain chunks/tiles; the set dedupes by construction).
void DrawSystem::SyncDrawKeys() {
    drawKeys_.clear();
    for (const DrawItem& d : draws_) drawKeys_.insert(EntityKey(d.ent));
}

void DrawSystem::Resolve(ecs::World& world, gfx::Renderer& renderer, AnimationSystem& anims) {
    for (DrawItem& item : draws_) ResolveOrSkip(item, renderer, world, anims);
}

void DrawSystem::ResolveOrSkip(DrawItem& item, gfx::Renderer& renderer, ecs::World& world,
                               AnimationSystem& anims) {
    if (item.resolved) return;
    if (item.asyncPending) {
        // Async mesh load still in flight: probe the cache and resolve from it
        // the frame it becomes ready; otherwise leave unresolved (skipped).
        if (content_.assets) {
            const std::string& key = item.meshKey;
            bool ready = true;
            if (key.compare(0, 4, "obj:") == 0)
                ready = content_.assets->HasMesh(content_.fullAssetPath(key.substr(4)));
            else if (key.compare(0, 5, "gltf:") == 0)
                ready = content_.assets->HasGLTF(content_.fullAssetPath(key.substr(5)));
            if (ready) {
                item.asyncPending = false;
                ResolveDrawItem(item, renderer, world, anims);
            }
        }
        return; // still loading -> skip this frame
    }
    ResolveDrawItem(item, renderer, world, anims);
}

void DrawSystem::ResolveDrawItem(DrawItem& item, gfx::Renderer& renderer, ecs::World& world,
                                 AnimationSystem& anims) {
    if (item.resolved || item.failed || !content_.assets) return;

    if (item.isSprite) {
        gfx::Texture tex = content_.assets->LoadTexture(content_.fullAssetPath(item.spriteTex));
        if (!tex.Valid()) {
            NEON_LOG_CAT(core::LogCategory::Scene, core::LogLevel::Warn,
                         "runtime: sprite texture '%s' failed to load (skipped)",
                         item.spriteTex.c_str());
            item.failed = true;
            return;
        }
        // Spritesheet atlas: the quad samples the current frame's sub-rect.
        if (!item.sheetTex.empty() && item.sheetFrames > 0) {
            const float fw = 1.0f / static_cast<float>(item.sheetFrames);
            const int f = item.spriteFrame >= 0 ? item.spriteFrame : 0;
            const float u0 = fw * static_cast<float>(f);
            item.mesh = gfx::Mesh::CreateQuadUv(renderer, 1.0f, 1.0f, u0, 0.0f,
                                                u0 + fw, 1.0f, "sprite_sheet");
        } else {
            item.mesh = gfx::Mesh::CreateQuad(renderer, 1.0f, 1.0f, "sprite");
        }
        item.mat.albedo = tex.Handle();
        item.mat.transparent = true; // PNG sprites keep their alpha
        // flipX/flipY mirror the quad via a NEGATIVE local scale, which flips
        // the triangle winding; with back-face culling on, a flipped sprite
        // would be invisible. Sprite quads are flat billboards -- render both
        // sides so a flipped sprite stays visible.
        item.mat.doubleSided = true;
        item.resolved = true;
        return;
    }
    if (item.isDecal) {
        gfx::Texture tex = content_.assets->LoadTexture(content_.fullAssetPath(item.spriteTex));
        if (!tex.Valid()) {
            NEON_LOG_CAT(core::LogCategory::Scene, core::LogLevel::Warn,
                         "runtime: decal texture '%s' failed to load (skipped)",
                         item.spriteTex.c_str());
            item.failed = true;
            return;
        }
        // Unit quad: Draw() scales it by the component's live size/height.
        item.mesh = gfx::Mesh::CreatePlane(renderer, 1.0f, 1.0f, 1, 1, "decal");
        item.mat.albedo = tex.Handle();
        item.resolved = true;
        return;
    }

    // G2-3 chunked-LOD terrain patch: build that chunk's LodChain and remember
    // its local centre for per-patch distance LOD selection in Draw().
    if (item.isTerrainChunk) {
        const SceneTerrain* terr = world.Get<SceneTerrain>(item.ent);
        if (!terr || terr->heights.empty()) {
            item.failed = true;
            return;
        }
        gfx::TerrainChunkMesh chunk = gfx::BuildTerrainChunk(
            renderer, terr->heights, terr->segments, terr->size, terr->heightScale,
            item.chunkGridDiv, item.chunkGridX, item.chunkGridZ, terr->chunkLodLevels,
            terr->chunkBaseSubdiv);
        if (chunk.chain.levels.empty()) {
            item.failed = true;
            return;
        }
        item.mesh = chunk.chain.levels[0];
        item.chain = chunk.chain;
        item.mat = gfx::Material::Lit({}, gfx::Color::White, 24.0f);
        item.mat.doubleSided = true; // hide the LOD-crack skirt
        // G4 splatmap terrain: select the terrain shader and seed the grass
        // texture (realistic) + dirt/rock colors (procedural). The vertex splat
        // weights (r=grass, g=dirt, b=rock) blend them in the fragment shader.
        item.mat.shader = renderer.TerrainShader();
        if (const SceneMesh* sm = world.Get<SceneMesh>(item.ent); sm) {
            if (!sm->albedoTex.empty()) {
                assets::TextureLoadOptions opts;
                opts.wrap = gfx::Wrap::Repeat; // terrain UV spans > [0,1]
                item.mat.grassTex =
                    content_.assets->LoadTexture(content_.fullAssetPath(sm->albedoTex), opts)
                        .Handle();
                item.mat.uvRepeat = std::max(sm->uvRepeat, 1.0f);
            }
            if (!sm->normalTex.empty()) {
                assets::TextureLoadOptions opts;
                opts.wrap = gfx::Wrap::Repeat;
                item.mat.normalMap =
                    content_.assets
                        ->LoadTexture(content_.fullAssetPath(sm->normalTex), opts)
                        .Handle();
                item.mat.normalScale = sm->normalScale;
            }
            if (!sm->dirtColorHex.empty())
                item.mat.dirtColor = ParseColorHex(sm->dirtColorHex);
            if (!sm->rockColorHex.empty())
                item.mat.rockColor = ParseColorHex(sm->rockColorHex);
        }
        item.resolved = true;
        return;
    }

    const std::string& key = item.meshKey;
    // G6-2: async mesh streaming. When enabled, file-backed meshes (obj:/gltf:)
    // are loaded off the main thread and the item resolves from the cache the
    // frame it is ready (Draw retries via asyncPending). Until then the item is
    // skipped ??no per-draw hitch.
    if (content_.asyncMeshLoad && content_.assets &&
        (key.compare(0, 4, "obj:") == 0 || key.compare(0, 5, "gltf:") == 0)) {
        const bool isObj = key.compare(0, 4, "obj:") == 0;
        // Use the project-relative virtual path (assets/...), NOT a project-dir-
        // absolute one: glTF's external buffers/images resolve relative to the
        // .gltf via the VFS, and an absolute path is rejected by it.
        const std::string full = content_.fullAssetPath(isObj ? key.substr(4) : key.substr(5));
        const bool cached = isObj ? content_.assets->HasMesh(full) : content_.assets->HasGLTF(full);
        if (!cached) {
            auto noop = [](bool) {};
            if (isObj) content_.assets->LoadMeshOBJAsync(full, noop);
            else content_.assets->LoadGLTFAsync(full, noop);
            item.asyncPending = true;
            return;
        }
    }
    const SceneTerrain* terr = key == "terrain" ? world.Get<SceneTerrain>(item.ent) : nullptr;
    gfx::Mesh mesh = ResolveMeshKey(renderer, key, terr);
    if (!mesh.Valid()) {
        const bool knownPrefix =
            assets::MeshFormatRegistry::Instance().HasPrefix(key) || key == "cube" ||
            key == "sphere" || key == "plane" ||
                                 key == "terrain";
        NEON_LOG_CAT(neon::core::LogCategory::Scene, neon::core::LogLevel::Warn,
                     knownPrefix ? "runtime: mesh '%s' failed to load (skipped)"
                                 : "runtime: meshKey '%s' has no known loader/procedural "
                                   "prefix (skipped)",
                     key.c_str());
        item.failed = true;
        return;
    }
    item.mesh = mesh;
    if (key == "broadleaf" || key == "blossom") item.mat.doubleSided = true;
    if ((key == "pine" || key == "broadleaf" || key == "blossom") && content_.assets) {
        const char* tex = key == "pine"      ? "assets/textures/pine_card.png"
                          : key == "blossom" ? "assets/textures/blossom_card.png"
                                             : "assets/textures/broadleaf_card.png";
        assets::TextureLoadOptions opts;
        opts.mipmaps = false;
        item.mat.albedo =
            content_.assets->LoadTexture(content_.fullAssetPath(tex), opts).Handle();
        item.mat.alphaTest = true;
        item.mat.alphaCutoff = 0.50f;
        item.mat.doubleSided = true;
        item.mat.castShadow = false;
        item.mat.tint = gfx::Color{1.25f, 1.25f, 1.25f, 1.0f};
    }
    if ((key == "leaf_canopy" || key == "blossom_canopy") && content_.assets) {
        const bool pink = key == "blossom_canopy";
        assets::TextureLoadOptions opts;
        opts.mipmaps = false;
        item.mat.albedo = content_.assets
                              ->LoadTexture(content_.fullAssetPath(
                                  pink ? "assets/textures/leaf_cluster_pink.png"
                                       : "assets/textures/leaf_cluster.png"), opts)
                              .Handle();
        item.mat.alphaTest = true;
        item.mat.alphaCutoff = 0.30f;
        item.mat.doubleSided = true;
        item.mat.castShadow = false;
        item.mat.tint = pink ? gfx::Color{1.18f, 1.05f, 1.08f, 1.0f}
                             : gfx::Color{1.25f, 1.32f, 1.02f, 1.0f};
    }
    if (key == "cliff_face" && content_.assets) {
        assets::TextureLoadOptions opts;
        opts.wrap = gfx::Wrap::Repeat;
        item.mat.albedo =
            content_.assets
                ->LoadTexture(content_.fullAssetPath("assets/textures/rock_face/rock_face.jpg"), opts)
                .Handle();
        item.mat.normalMap =
            content_.assets
                ->LoadTexture(content_.fullAssetPath("assets/textures/rock_face/rock_face_nor.jpg"), opts)
                .Handle();
        item.mat.normalScale = 0.9f;
        item.mat.roughness = 0.95f;
        item.mat.doubleSided = true;
        item.mat.tint = gfx::Color{0.84f, 0.85f, 0.82f, 1.0f};
    }
    if ((key == "cloud_sea" || key == "cloud_wall") && content_.assets) {
        assets::TextureLoadOptions opts;
        opts.wrap = gfx::Wrap::Repeat;
        item.mat.albedo =
            content_.assets
                ->LoadTexture(content_.fullAssetPath("assets/textures/cloud_sea_rl.png"), opts)
                .Handle();
        item.mat.lit = false;
        item.mat.transparent = true;
        item.mat.doubleSided = true;
        item.mat.castShadow = false;
        item.mat.uvRepeat = key == "cloud_wall" ? 3.0f : 6.0f;
        item.mat.tint = key == "cloud_wall"
                            ? gfx::Color{0.70f, 0.79f, 0.90f, 1.0f}
                            : gfx::Color{0.90f, 0.95f, 1.0f, 1.0f};
    }
    if ((key == "cloud_bank" || key == "cloud_far") && content_.assets) {
        item.mat.albedo = content_.assets
                              ->LoadTexture(content_.fullAssetPath("assets/textures/cloud_puff.png"))
                              .Handle();
        item.mat.lit = false;
        item.mat.transparent = true;
        item.mat.doubleSided = true;
        item.mat.castShadow = false;
        item.mat.tint = key == "cloud_far"
                            ? gfx::Color{0.58f, 0.70f, 0.87f, 1.0f}
                            : gfx::Color{0.86f, 0.91f, 0.99f, 1.0f};
    }

    // ??mesh glTF ?????15 ??????`gltf:` ?????? 2+ ??mesh ????????
    // ?????? + ???????????????Draw ?????????Sponza ???????????
    if (!mesh.Skinned() && key.compare(0, 5, "gltf:") == 0 && content_.assets) {
        assets::GltfAsset g = content_.assets->LoadGLTF(content_.fullAssetPath(key.substr(5)));
        const SceneMesh* layerCfg = world.Get<SceneMesh>(item.ent);
        if (g.nodes.size() > 1) {
            // Oversized nodes are split into spatial chunks so per-node frustum
            // culling (in Draw) can drop the off-screen ones; the rest are used
            // as-is.
            item.gltfSubNodes.clear();
            item.gltfSubNodes.reserve(g.nodes.size());
            size_t chunked = 0;
            for (size_t ni = 1; ni < g.nodes.size(); ++ni) {
                const assets::GltfMeshNode& sub = g.nodes[ni];
                if (!sub.mesh.Valid()) continue;
                if (layerCfg &&
                    !MaterialLayerSelected(layerCfg->materialInclude,
                                           layerCfg->materialExclude, sub.materialName))
                    continue;
                const size_t tris =
                    sub.mesh.CpuIndicesU32().size() / 3 + sub.mesh.CpuIndices().size() / 3;
                if (tris >= kChunkTriangleThreshold) {
                    std::vector<gfx::Mesh> chunks = ChunkMesh(renderer, sub.mesh, kChunkGrid);
                    chunked += chunks.size();
                    for (gfx::Mesh& cm : chunks)
                        item.gltfSubNodes.push_back(
                            {sub.transform, std::move(cm), sub.material, sub.materialName});
                } else {
                    item.gltfSubNodes.push_back(sub);
                }
            }
            if (chunked > 0)
                NEON_LOG_CAT(core::LogCategory::Scene, core::LogLevel::Info,
                             "runtime: chunked glTF '%s': %zu nodes -> %zu sub-nodes "
                             "(%zu chunks)",
                             key.c_str(), g.nodes.size() - 1, item.gltfSubNodes.size(),
                             chunked);
        }
        // ??mesh ?????? AABB??? mesh + ????????????????????????
        // ???????????nodes[0] ??bounds ?????????????????????
        // ?????????????????????Sponza draws=1 ????????
        item.hasGltfBounds = false;
        if (mesh.Valid()) {
            item.gltfBounds = mesh.Bounds();
            item.hasGltfBounds = true;
        }
        for (const assets::GltfMeshNode& sub : item.gltfSubNodes) {
            if (!sub.mesh.Valid()) continue;
            const math::AABB sb = TransformAABB(sub.mesh.Bounds(), sub.transform);
            if (!item.hasGltfBounds) {
                item.gltfBounds = sb;
                item.hasGltfBounds = true;
            } else {
                item.gltfBounds.Expand(sb.min);
                item.gltfBounds.Expand(sb.max);
            }
        }
    }

    // Animated skinned glTF: resolve the full model (all skinned mesh parts +
    // skeleton + clips) so Draw() can use bone matrices. LOD chains are not
    // supported for skinned models (the file's parts are the model).
    if (mesh.Skinned()) {
        core::Result<SkinnedModel> sm =
            LoadSkinnedModel(*content_.assets, content_.fullAssetPath(key.substr(5)));
        if (!sm.Ok()) {
            NEON_LOG_CAT(core::LogCategory::Scene, core::LogLevel::Warn,
                         "runtime: skinned model '%s' failed to resolve: %s", key.c_str(),
                         sm.Error().c_str());
            item.failed = true;
            return;
        }
        item.skinned = std::make_shared<SkinnedModel>(std::move(sm.Value()));
        // Task 12: register the entity's animation state in AnimationSystem
        // (entityKey -> AnimState). Seeded from the SceneAnimOverride component
        // so a freshly-resolved item plays its override from the first Tick.
        // The state lives OUTSIDE the draw item, so Draw and Tick share it via
        // the entity key while DrawItem stays a pure render reference (C2).
        {
            const SceneAnimOverride* ov = world.Get<SceneAnimOverride>(item.ent);
            AnimationSystem::OverrideSpec spec;
            if (ov && ov->active) {
                spec.clip = ov->clip;
                spec.loop = ov->loop;
                spec.speed = ov->speed;
                spec.crossFade = ov->crossFade;
                spec.active = true;
            }
            anims.InitState(EntityKey(item.ent),
                            AnimationSystem::ModelBinding{item.skinned.get()}, spec);
        }
        item.resolved = true;
        return;
    }

    // LOD chain: level 0 is the base mesh; each entry resolves into a lower-
    // detail level at its distance. A level that fails to load is logged and
    // dropped ??the chain degrades to the levels that resolved.
    if (!item.lod.empty()) {
        item.chain.levels.push_back(item.mesh);
        for (const LodEntry& e : item.lod) {
            gfx::Mesh levelMesh = ResolveMeshKey(renderer, e.meshKey);
            if (!levelMesh.Valid()) {
                NEON_LOG_CAT(neon::core::LogCategory::Scene, neon::core::LogLevel::Warn,
                             "runtime: LOD mesh '%s' failed to load (skipped; level dropped)",
                             e.meshKey.c_str());
                continue;
            }
            item.chain.levels.push_back(levelMesh);
            item.chain.thresholds.push_back(e.distance);
        }
    }
    item.resolved = true;
}

gfx::Mesh DrawSystem::ResolveMeshKey(gfx::Renderer& renderer, const std::string& key,
                                     const SceneTerrain* terrain) {
    gfx::Mesh mesh;
    // File-backed formats (obj/gltf/fbx/...) resolve through the mesh-format
    // registry, so adding a format only needs a Register() call. `renderer` is
    // passed to procedural primitives below.
    if (assets::MeshFormatRegistry::Instance().HasPrefix(key)) {
        // Apply the same path normalization + variant resolution the async
        // loader path uses, so "assets:/x" and variant-mapped mesh keys resolve
        // identically on the sync path.
        std::string path;
        const std::string prefix = assets::MeshFormatRegistry::Instance().MatchPrefix(key, &path);
        const std::string resolved = content_.fullAssetPath(path);
        assets::MeshLoadResult res =
            assets::MeshFormatRegistry::Instance().Load(*content_.assets, prefix + ":" + resolved);
        return res.mesh;
    }
    // Share one GPU mesh for every entity that uses the same built-in
    // primitive. Terrain is excluded: its geometry comes from the entity's
    // own heightmap, so two terrain entities are not interchangeable.
    if (key != "terrain") {
        if (auto it = proceduralMeshes_.find(key); it != proceduralMeshes_.end())
            return it->second;
    }
    if (key == "cube") {
        mesh = gfx::Mesh::CreateCube(renderer, 1.0f, 1.0f, 1.0f, "cube");
    } else if (key == "sphere") {
        mesh = gfx::Mesh::CreateSphere(renderer, 1.0f, 16, 10, "sphere");
    } else if (key == "plane") {
        mesh = gfx::Mesh::CreatePlane(renderer, 10.0f, 10.0f, 4, 4, "plane");
    } else if (key == "terrain") {
        if (terrain && terrain->heights.size() ==
                           static_cast<size_t>(terrain->segments + 1) *
                               (terrain->segments + 1)) {
            mesh = gfx::Mesh::CreateTerrain(renderer, terrain->segments, terrain->size,
                                            terrain->heights, terrain->heightScale, "terrain");
        } else {
            mesh = gfx::MakeTerrainMesh(renderer);
        }
    } else if (key == "tree") {
        mesh = gfx::MakeTreeMesh(renderer);
    } else if (key == "house") {
        mesh = gfx::MakeHouseMesh(renderer);
    } else if (key == "house_roof") {
        mesh = gfx::MakeRoofMesh(renderer);
    } else if (key == "bush") {
        mesh = gfx::MakeBushMesh(renderer);
    } else if (key == "grass") {
        mesh = gfx::MakeGrassMesh(renderer);
    } else if (key == "hero") {
        mesh = gfx::MakeHeroMesh(renderer);
    } else if (key == "cultivator") {
        mesh = gfx::MakeCultivatorMesh(renderer);
    } else if (key == "pine") {
        mesh = gfx::MakePineMesh(renderer);
    } else if (key == "broadleaf") {
        mesh = gfx::MakeBroadleafMesh(renderer);
    } else if (key == "blossom") {
        mesh = gfx::MakeBlossomMesh(renderer);
    } else if (key == "cliff_face") {
        mesh = gfx::MakeCliffFaceMesh(renderer);
    } else if (key == "blossom_tree") {
        mesh = gfx::MakeStylizedTreeMesh(renderer, "blossom_tree", true);
    } else if (key == "pine_tree") {
        mesh = gfx::MakeStylizedTreeMesh(renderer, "pine_tree", false);
    } else if (key == "leaf_canopy" || key == "blossom_canopy") {
        mesh = gfx::MakeLeafCanopyMesh(renderer);
    } else if (key == "cloud_sea") {
        mesh = gfx::MakeCloudPlaneMesh(renderer);
    } else if (key == "cloud_bank" || key == "cloud_far") {
        mesh = gfx::Mesh::CreateQuad(renderer, 1.0f, 1.0f, key);
    } else if (key == "mountain_ridge") {
        mesh = gfx::MakeMountainRidgeMesh(renderer);
    } else if (key == "rock_pillar") {
        mesh = gfx::MakeRockPillarMesh(renderer);
    } else if (key == "stone_lantern") {
        mesh = gfx::MakeStoneLanternMesh(renderer);
    } else if (key == "fern") {
        mesh = gfx::MakeFernMesh(renderer);
    } else if (key == "red_shrub") {
        mesh = gfx::MakeRedShrubMesh(renderer);
    } else if (key == "stone_path") {
        mesh = gfx::MakeStonePathMesh(renderer);
    } else if (key == "wolf") {
        mesh = gfx::MakeWolfMesh(renderer);
    } else if (key.compare(0, 4, "npc:") == 0) {
        // "npc:r,g,b" encodes the villager's tunic tint (0-255 channels).
        int r = 128, g = 128, b = 128;
        std::sscanf(key.c_str() + 4, "%d,%d,%d", &r, &g, &b);
        mesh = gfx::MakeNPCMesh(renderer, {r / 255.0f, g / 255.0f, b / 255.0f, 1.0f});
    } else if (key == "npc") {
        mesh = gfx::MakeNPCMesh(renderer, {0.5f, 0.5f, 0.6f, 1.0f});
    } else if (key == "rock") {
        mesh = gfx::MakeBoulderMesh(renderer);
    } else if (key == "water") {
        mesh = gfx::Mesh::CreatePlane(renderer, 20.0f, 20.0f, 8, 8, "water");
    } else if (key == "road") {
        mesh = gfx::Mesh::CreatePlane(renderer, 1.0f, 1.0f, 1, 1, "road");
    }
    if (key != "terrain" && mesh.Valid()) proceduralMeshes_.emplace(key, mesh);
    return mesh;
}

gfx::Mesh DrawSystem::VegetationMesh(gfx::Renderer& renderer, const std::string& meshKey) {
    return ResolveMeshKey(renderer, meshKey);
}

void DrawSystem::DrawVegetation(gfx::Renderer& renderer, const gfx::Camera& camera,
                                ecs::World& world, SceneTreeSystem& sceneTree) {
    if (!content_.assets) return;
    // Prune cache entries whose terrain entity has despawned since the last
    // frame (script Spawn/Despawn).
    for (auto it = vegCache_.begin(); it != vegCache_.end();) {
        if (!world.Alive(it->second.ent)) {
            it = vegCache_.erase(it);
        } else {
            ++it;
        }
    }

    auto view = world.ViewAll<SceneTerrain>();
    for (size_t i = 0; i < view.Size(); ++i) {
        ecs::Entity ent = world.EntityAt<SceneTerrain>(i);
        const SceneTerrain* terr = world.Get<SceneTerrain>(ent);
        if (!terr || terr->vegMeshKey.empty() || terr->vegCount == 0 || terr->heights.empty())
            continue;

        const uint64_t key = EntityKey(ent);
        auto it = vegCache_.find(key);
        VegField* f = nullptr;
        if (it != vegCache_.end()) {
            f = &it->second;
        } else {
            f = &(vegCache_[key] = VegField{});
            f->ent = ent;
        }

        if (!f->built) {
            f->mesh = ResolveMeshKey(renderer, terr->vegMeshKey);
            f->size = std::max(terr->vegSize, 0.05f);
            f->impostorDistance = std::max(terr->vegImpostorDistance, 1.0f);
            f->mat = gfx::Material::Lit({}, gfx::Color::White, 8.0f);
            f->mat.doubleSided = true;
            // Terrain-scattered plants sway per vertex (the lit instanced
            // shader bends each blade by local height + instance phase).
            f->mat.windSway = 1.0f;
            f->impostorMat = gfx::Material::Lit({}, gfx::Color::White, 8.0f);
            f->impostorMat.doubleSided = true;
            // Grass alpha cards: bind the tuft texture and enable the lit
            // shader's alpha cutout so the transparent parts of grass.png are
            // discarded (crisp blade silhouette instead of a translucent quad).
            if (terr->vegMeshKey == "grass") {
                f->mat.alphaTest = true;
                f->mat.alphaCutoff = 0.45f;
                f->mat.albedo =
                    content_.assets
                        ->LoadTexture(content_.fullAssetPath("assets/textures/grass.png"))
                        .Handle();
                f->impostorMat.albedo = f->mat.albedo;
                f->impostorMat.alphaTest = true;
            }
            if (f->mesh.Valid()) {
                // Size the billboard card from the plant mesh's bounds.
                const math::AABB& b = f->mesh.Bounds();
                float bw = std::max(b.max.x - b.min.x, b.max.z - b.min.z) * f->size;
                float bh = (b.max.y - b.min.y) * f->size;
                if (bw < 0.1f) bw = f->size;
                if (bh < 0.1f) bh = f->size * 2.0f;
                f->impostor = gfx::MakeImpostorQuad(renderer, bw, bh, {0.16f, 0.48f, 0.16f, 1.0f});
            }
            core::Rng rng(terr->vegSeed ? terr->vegSeed : 1u);
            gfx::VegetationConfig vcfg;
            vcfg.count = terr->vegCount;
            vcfg.minHeight = terr->vegMinHeight;
            vcfg.maxHeight = terr->vegMaxHeight;
            vcfg.maxSlope = terr->vegMaxSlope;
            vcfg.size = f->size;
            vcfg.excludeCenter = {terr->vegExcludeCenter.x, terr->vegExcludeCenter.z};
            vcfg.excludeRadius = terr->vegExcludeRadius;
            f->positions = gfx::ScatterVegetation(terr->heights, terr->segments, terr->size,
                                                  terr->heightScale, vcfg, rng);
            f->built = true;
        }
        if (f->failed || !f->mesh.Valid() || f->positions.empty()) continue;

        const math::Mat4 terrainModel = sceneTree.CachedLocalToWorld(ent);
        std::vector<math::Mat4> plantModels;
        std::vector<math::Mat4> impostorModels;
        plantModels.reserve(f->positions.size());
        impostorModels.reserve(f->positions.size() / 4 + 1);
        for (const math::Vec3& local : f->positions) {
            const math::Vec3 p = terrainModel.TransformPoint(local);
            const float dist = math::Distance(p, camera.position);
            if (dist > f->impostorDistance) {
                // Y-yaw billboard so the card faces the camera on the XZ plane.
                const float yaw = std::atan2(camera.position.x - p.x, camera.position.z - p.z);
                impostorModels.push_back(math::Mat4::Translation(p) *
                                         math::Quat::FromEuler(0.0f, yaw, 0.0f).ToMat4());
            } else {
                plantModels.push_back(math::Mat4::Translation(p) *
                                      math::Mat4::Scale({f->size, f->size, f->size}));
            }
        }
        if (!plantModels.empty())
            renderer.DrawMeshInstanced(f->mesh, f->mat, plantModels.data(),
                                       static_cast<uint32_t>(plantModels.size()));
        if (!impostorModels.empty())
            renderer.DrawMeshInstanced(f->impostor, f->impostorMat, impostorModels.data(),
                                       static_cast<uint32_t>(impostorModels.size()));
    }
}

void DrawSystem::DrawProceduralScatter(gfx::Renderer& renderer,
                                       const gfx::Camera& camera,
                                       const world::TerrainWorld* terrain,
                                       ecs::World& world) {
    if (terrain == nullptr) return;
    if (!scatterReady_) {
        // Procedural low-poly meshes keep the scatter layer asset-free and
        // deterministic; the same meshes are reused by every instance.
        scatterGrassMesh_ = ResolveMeshKey(renderer, "grass");
        scatterRockMesh_ = ResolveMeshKey(renderer, "rock");
        scatterGrassMat_ = gfx::Material::Lit({}, gfx::Color::White, 8.0f);
        scatterGrassMat_.doubleSided = true;
        scatterGrassMat_.windSway = 1.0f;
        scatterGrassMat_.roughness = 0.92f;
        scatterGrassMat_.receiveShadow = false;
        // The scatter field is a whole-field instanced draw with hundreds of
        // blades; caster-recording every instance made the shadow pass pay for
        // grass that cannot show a readable shadow at this scale, and the
        // field's bounds shifted every 12 m rebuild, which rescaled the CSM
        // depth range. Ground clutter stays out of the shadow maps.
        scatterGrassMat_.castShadow = false;
        if (content_.assets && content_.fullAssetPath) {
            scatterGrassMat_.albedo =
                content_.assets
                    ->LoadTexture(content_.fullAssetPath(
                        "assets/textures/grass_blade.png"))
                    .Handle();
            scatterGrassMat_.alphaTest = true;
            scatterGrassMat_.alphaCutoff = 0.35f;
        }
        scatterRockMat_ = gfx::Material::Lit({}, gfx::Color::White, 8.0f);
        scatterRockMat_.roughness = 0.96f;
        scatterRockMat_.receiveShadow = false;
        scatterRockMat_.castShadow = false;
        scatterReady_ = true;
    }
    if (!scatterGrassMesh_.Valid() && !scatterRockMesh_.Valid()) return;

    const math::Vec3& c = camera.position;
    // Pull the finished background build first; while it runs, keep drawing the
    // previous field (radius 80m, rebuild threshold 12m) so there is no pop or
    // main-thread hitch.
    if (scatterBuilding_ && scatterFuture_.valid() &&
        scatterFuture_.wait_for(std::chrono::milliseconds(0)) ==
            std::future_status::ready) {
        ScatterBuildResult result = scatterFuture_.get();
        terrainScatter_.center = result.center;
        terrainScatter_.grass = std::move(result.grass);
        terrainScatter_.rocks = std::move(result.rocks);
        terrainScatter_.built = true;
        scatterBuilding_ = false;
    }

    const float mdx = c.x - terrainScatter_.center.x;
    const float mdz = c.z - terrainScatter_.center.z;
    if (!scatterBuilding_ &&
        (!terrainScatter_.built || mdx * mdx + mdz * mdz > 12.0f * 12.0f)) {
        // Pond/water rectangles: the terrain scatter must not grow grass or
        // boulders out of a water plane.
        struct WaterRect {
            float x, z, hx, hz;
        };
        std::vector<WaterRect> water;
        world.ViewAll<SceneMesh>().ForEach(
            [&](ecs::Entity ent, const SceneMesh& mesh) {
                if (!mesh.water) return;
                const SceneTransform* t = world.Get<SceneTransform>(ent);
                if (t == nullptr) return;
                water.push_back({t->pos.x, t->pos.z,
                                 std::fabs(t->scale.x) * 0.5f + 2.0f,
                                 std::fabs(t->scale.z) * 0.5f + 2.0f});
            });
        // Build on a worker: Height/Normal/FlattenWeight sampling costs ~25 ms
        // for the full field, which would otherwise hitch every 12 m of driving.
        // TerrainWorld is immutable after Configure(), so these const samples
        // are thread-safe.
        scatterBuilding_ = true;
        scatterFuture_ = std::async(
            std::launch::async, [terrain, c, water]() -> ScatterBuildResult {
                ScatterBuildResult result;
                result.center = c;

                auto hash01 = [](uint32_t h) {
                    return static_cast<float>(h & 0x00FFFFFFu) *
                           (1.0f / 16777216.0f);
                };
                // Keep the scatter out of roads and building footprints, but
                // allow grass on the outer pad/falloff (the old all-pad skip
                // left the camp looking like a bare yellow sheet).
                auto blockedByFeature = [terrain](float x, float z) {
                    const auto& features = terrain->Config().features;
                    for (const auto& road : features.roads) {
                        if (road.points.size() < 2) continue;
                        const float d = world::DistanceToPolyline(
                            road.points, {x, z}, nullptr);
                        if (d < road.halfWidth + 1.0f)
                            return true;
                    }
                    for (const auto& pad : features.pads) {
                        const float dx = x - pad.center.x;
                        const float dz = z - pad.center.y;
                        const float r = pad.radius * 0.55f;
                        if (dx * dx + dz * dz < r * r) return true;
                    }
                    // Keep the RV spawn/footprint clear.
                    if (x * x + z * z < 9.0f * 9.0f) return true;
                    return false;
                };

                // Grass: one deterministic candidate per 4.5 m world cell.
                {
                    constexpr float cell = 4.5f;
                    constexpr float radius = 80.0f;
                    const int x0 = static_cast<int>(
                        std::floor((c.x - radius) / cell));
                    const int x1 = static_cast<int>(
                        std::floor((c.x + radius) / cell));
                    const int z0 = static_cast<int>(
                        std::floor((c.z - radius) / cell));
                    const int z1 = static_cast<int>(
                        std::floor((c.z + radius) / cell));
                    for (int gz = z0; gz <= z1; ++gz) {
                        for (int gx = x0; gx <= x1; ++gx) {
                            const uint32_t h = world::Hash2D(gx, gz, 0x51A7u);
                            const float wx = (static_cast<float>(gx) + 0.15f +
                                              0.70f * hash01(h)) * cell;
                            const float wz = (static_cast<float>(gz) + 0.15f +
                                              0.70f * hash01(
                                                  h ^ 0x9E3779B9u)) * cell;
                            const float dx = wx - c.x;
                            const float dz = wz - c.z;
                            if (dx * dx + dz * dz > radius * radius) continue;
                            bool inWater = false;
                            for (const WaterRect& w : water) {
                                if (std::fabs(wx - w.x) < w.hx &&
                                    std::fabs(wz - w.z) < w.hz) {
                                    inWater = true;
                                    break;
                                }
                            }
                            if (inWater) continue;
                            if (blockedByFeature(wx, wz)) continue;
                            const math::Vec3 n = terrain->Normal(wx, wz);
                            if (1.0f - n.y > 0.38f) continue;
                            const float wy = terrain->SurfaceHeight(wx, wz);
                            if (wy > 92.0f) continue;
                            const float s = 0.45f + 0.45f *
                                hash01(h * 1664525u + 1013904223u);
                            const float yaw = 6.2831853f *
                                hash01(h * 1103515245u + 12345u);
                            result.grass.push_back(
                                math::Mat4::Translation({wx, wy, wz}) *
                                math::Quat::FromEuler(0.0f, yaw, 0.0f).ToMat4() *
                                math::Mat4::Scale({s, s, s}));
                        }
                    }
                }

                // Boulders: sparser grid, partly buried.
                {
                    constexpr float cell = 18.0f;
                    constexpr float radius = 120.0f;
                    const int x0 = static_cast<int>(
                        std::floor((c.x - radius) / cell));
                    const int x1 = static_cast<int>(
                        std::floor((c.x + radius) / cell));
                    const int z0 = static_cast<int>(
                        std::floor((c.z - radius) / cell));
                    const int z1 = static_cast<int>(
                        std::floor((c.z + radius) / cell));
                    for (int gz = z0; gz <= z1; ++gz) {
                        for (int gx = x0; gx <= x1; ++gx) {
                            const uint32_t h = world::Hash2D(gx, gz, 0xB0DEu);
                            if (hash01(h) > 0.55f) continue;
                            const float wx = (static_cast<float>(gx) + 0.20f +
                                              0.60f * hash01(
                                                  h ^ 0x85EBCA6Bu)) * cell;
                            const float wz = (static_cast<float>(gz) + 0.20f +
                                              0.60f * hash01(
                                                  h ^ 0xC2B2AE35u)) * cell;
                            const float dx = wx - c.x;
                            const float dz = wz - c.z;
                            if (dx * dx + dz * dz > radius * radius) continue;
                            bool inWater = false;
                            for (const WaterRect& w : water) {
                                if (std::fabs(wx - w.x) < w.hx &&
                                    std::fabs(wz - w.z) < w.hz) {
                                    inWater = true;
                                    break;
                                }
                            }
                            if (inWater) continue;
                            if (blockedByFeature(wx, wz)) continue;
                            const math::Vec3 n = terrain->Normal(wx, wz);
                            if (1.0f - n.y > 0.55f) continue;
                            const float wy = terrain->SurfaceHeight(wx, wz);
                            if (wy > 95.0f) continue;
                            const float s = 0.35f + 0.55f *
                                hash01(h * 22695477u + 1u);
                            const float yaw = 6.2831853f *
                                hash01(h * 1103515245u + 12345u);
                            result.rocks.push_back(
                                math::Mat4::Translation(
                                    {wx, wy - 0.10f * s, wz}) *
                                math::Quat::FromEuler(0.0f, yaw, 0.0f).ToMat4() *
                                math::Mat4::Scale({s, s * 0.85f, s}));
                        }
                    }
                }
                return result;
            });
    }

    if (!terrainScatter_.grass.empty()) {
        renderer.DrawMeshInstanced(
            scatterGrassMesh_, scatterGrassMat_, terrainScatter_.grass.data(),
            static_cast<uint32_t>(terrainScatter_.grass.size()), false);
    }
    if (!terrainScatter_.rocks.empty()) {
        renderer.DrawMeshInstanced(
            scatterRockMesh_, scatterRockMat_, terrainScatter_.rocks.data(),
            static_cast<uint32_t>(terrainScatter_.rocks.size()), false);
    }
}

void DrawSystem::Draw(gfx::Renderer& renderer, const gfx::Camera& camera, const DrawParams& params,
                      ecs::World& world, script::ScriptContext& scriptCtx,
                      script::IScriptHost* luaHost, script::IScriptHost* jsHost,
                      const std::set<uint64_t>& hiddenEntities,
                      const std::map<uint64_t, script::EntityHighlight>& entityHighlights,
                      HudSystem& hud, SceneTreeSystem& sceneTree, AnimationSystem& anims,
                      ProjectileSystem& projectiles, SceneParticleSystem& particles,
                      gfx::TrailSystem& trails, ScriptCanvas& canvas, float& uiScale,
                      math::Vec2& uiOffset) {
    if (!content_.assets) return; // sim-only runtime draws nothing (running_ checked by caller)
    core::ScopedTimer drawTimer("runtime.draw");
    // Per-stage breakdown for the --bench profiler report. Cheap (clock reads
    // only) and lets a regression be attributed to setup/terrain/sort/shadow/
    // batching/main/vegetation without a sampling profiler attached.
    auto& drawProfiler = core::Profiler::Get();
    double drawLapMs = drawProfiler.NowMs();
    auto drawLap = [&](const char* name) {
        const double now = drawProfiler.NowMs();
        drawProfiler.AddTiming(name, now - drawLapMs);
        drawLapMs = now;
    };
    // Post-process FX overrides (mirrors the editor toggles so play matches).
    renderer.SetSsaoEnabled(params.ssao);
    renderer.SetSsaoIntensity(params.ssaoIntensity);
    renderer.SetVolumetricEnabled(params.volumetric);
    renderer.SetVolumetricIntensity(params.volumetricIntensity);
    renderer.SetSsrEnabled(params.ssr);
    renderer.SetSsrIntensity(params.ssrIntensity);
    // A/RenderStack: a scene can carry one scene-level RenderStack component that
    // overrides the FX toggles + bloom/tonemap/exposure/color-grade. This is the
    // runtime application point that was missing (SetBloomParams etc. existed but
    // nothing fed them) ??now the data-driven stack actually drives the renderer.
    const RenderStack* sceneStack = nullptr;
    {
        const RenderStack* stack = nullptr;
        world.ViewAll<RenderStack>().ForEach(
            [&](ecs::Entity, const RenderStack& s) { if (!stack) stack = &s; });
        sceneStack = stack;
        if (stack) {
            renderer.SetSsaoEnabled(stack->ssao);
            renderer.SetSsaoIntensity(stack->ssaoIntensity);
            renderer.SetVolumetricEnabled(stack->volumetric);
            renderer.SetVolumetricIntensity(stack->volumetricStrength);
            renderer.SetSsrEnabled(stack->ssr);
            renderer.SetSsrIntensity(stack->ssrStrength);
            renderer.SetBloomEnabled(stack->bloom);
            renderer.SetBloomParams(stack->bloomThreshold, stack->bloomStrength);
            renderer.SetBloomWidth(stack->bloomWidth);
            renderer.SetShadowDistance(stack->shadowDistance);
            renderer.SetShadowSoftness(stack->shadowSoftness);
            renderer.SetShadowNormalOffset(stack->shadowNormalOffset);
            renderer.SetTonemapEnabled(stack->tonemap);
            renderer.SetExposure(stack->exposure);
            // RenderStack fog is the density-based volumetric fog (composite
            // pass), not the lit shader's linear near/far fog (SceneLight owns
            // that). Never push a degenerate 0/0 range into the lit shader:
            // smoothstep(0,0,d) is undefined and washed frames white.
            if (stack->fog) {
                renderer.SetFog(stack->fogColor, 0.0f, 1e9f);
                renderer.SetVolumetricFogEnabled(true);
                renderer.SetVolumetricFogDensity(stack->fogDensity);
            } else {
                renderer.SetVolumetricFogEnabled(false);
            }
            renderer.SetColorGrade({stack->grade, stack->gradeSaturation, stack->gradeContrast,
                                    stack->gradeGain, stack->gradeGamma, stack->gradeLift,
                                    {stack->gradeTint.r, stack->gradeTint.g, stack->gradeTint.b}});
            renderer.SetAutoExposure({stack->autoExposure, stack->autoExposureKey, 0.05f, 20.0f,
                                      0.02f});
            renderer.SetVignette({stack->vignette, stack->vignetteRadius, 0.5f,
                                  stack->vignetteIntensity});
        }
    }
    // P2-3 scene camera: when the world contains a camera entity, its transform
    // + camera component become the active view (Godot Camera3D-style).
    gfx::Camera cam = camera;
    bool usedCameraEntity = false;
    // Script-driven FPS game camera: while the "cameraMouseLock" GameVar is
    // truthy, the script owns the rendered view through cameraFocus (placed at
    // eye + viewDir * cameraDist by the controller) plus cameraYaw/cameraPitch/
    // cameraDist ??the same GameVars the host orbit cameras publish. This
    // overrides any scene Camera3D entity, so the runtime renders through the
    // player's eye in both the standalone player and the editor playtest.
    const script::Value fpsLock = scriptCtx.gameVars.Get("cameraMouseLock");
    const bool fpsCam = params.useSceneCamera &&
                        ((fpsLock.type == script::Value::Type::Number &&
                          fpsLock.number != 0.0) ||
                         (fpsLock.type == script::Value::Type::Bool && fpsLock.boolean));
    if (fpsCam) {
        math::Vec3 focus;
        const script::Value focusVar = scriptCtx.gameVars.Get("cameraFocus");
        if (focusVar.type == script::Value::Type::Table && focusVar.table) {
            for (const auto& kv : focusVar.table->fields) {
                if (kv.second.type != script::Value::Type::Number) continue;
                if (kv.first == "x") focus.x = static_cast<float>(kv.second.number);
                else if (kv.first == "y") focus.y = static_cast<float>(kv.second.number);
                else if (kv.first == "z") focus.z = static_cast<float>(kv.second.number);
            }
        }
        float yaw = 0.0f, pitch = 0.0f, dist = 2.0f;
        const script::Value yawVar = scriptCtx.gameVars.Get("cameraYaw");
        if (yawVar.type == script::Value::Type::Number) yaw = static_cast<float>(yawVar.number);
        const script::Value pitchVar = scriptCtx.gameVars.Get("cameraPitch");
        if (pitchVar.type == script::Value::Type::Number)
            pitch = math::Clamp(static_cast<float>(pitchVar.number), -1.3f, 1.3f);
        const script::Value distVar = scriptCtx.gameVars.Get("cameraDist");
        if (distVar.type == script::Value::Type::Number && distVar.number > 0.0)
            dist = math::Clamp(static_cast<float>(distVar.number), 2.0f, 80.0f);
        // Scripts may drive FOV for ADS / sprint kick (degrees, vertical FOV).
        const script::Value fovVar = scriptCtx.gameVars.Get("cameraFov");
        if (fovVar.type == script::Value::Type::Number && fovVar.number > 0.0)
            cam.fovY = math::Clamp(static_cast<float>(fovVar.number), 25.0f, 110.0f) *
                       math::kDegToRad;
        math::Vec3 offset{std::sin(yaw) * std::cos(pitch), std::sin(pitch),
                          std::cos(yaw) * std::cos(pitch)};
        cam.position = focus + offset * dist;
        cam.target = focus;
        cam.up = {0, 1, 0};
        // Optional camera roll (degrees) for strafe lean / hit reactions.
        const script::Value rollVar = scriptCtx.gameVars.Get("cameraRoll");
        if (rollVar.type == script::Value::Type::Number && rollVar.number != 0.0) {
            const float roll =
                math::Clamp(static_cast<float>(rollVar.number), -20.0f, 20.0f) * math::kDegToRad;
            const math::Vec3 fwd = -offset;
            const math::Vec3 right = math::Cross(fwd, cam.up).Normalized();
            cam.up = cam.up * std::cos(roll) + right * std::sin(roll);
        }
        cam.ortho = false;
        usedCameraEntity = true;
    }
    // P2-3 scene camera: when the world contains a camera entity, its transform
    // + camera component become the active view (Godot Camera3D-style). Skipped
    // when the host wants its own camera (editor edit viewport).
    if (params.useSceneCamera)
    world.ViewAll<SceneCamera, SceneTransform>().ForEach(
        [&](ecs::Entity, const SceneCamera& c, const SceneTransform& t) {
            if (usedCameraEntity) return;
            usedCameraEntity = true;
            cam.position = t.pos;
            cam.target = t.pos + t.rot.Rotate({0, 0, -1});
            cam.up = {0, 1, 0};
            cam.ortho = c.ortho;
            cam.fovY = c.fov * math::kDegToRad;
            cam.orthoSize = c.orthoSize > 0.0f ? c.orthoSize : 10.0f;
            // Editor whole-view zoom: shrink the ortho size so sprites grow
            // with the same factor the host applies to the 2D UI overlay.
            if (cam.ortho && params.previewZoom > 0.0f)
                cam.orthoSize /= params.previewZoom;
        });
    // The camera is FAITHFUL: the scene camera's orthoSize/fov is exactly
    // what the scene authored (no fit-outside overrides); the aspect follows
    // the active scene viewport, so the world fills the dock.
    const float drawAspect = renderer.SceneAspect();
    // Snapshot the resolved camera + viewport pixels: WorldToScreen/
    // ScreenToWorld and GetViewportSize answer script queries between renders
    // from this state. UI/world space is plain viewport PIXELS (no design
    // resolution - relative layout adapts, px stays px).
    const math::Rect2& sceneVp = renderer.SceneViewport();
    hud.CaptureView(cam, drawAspect,
                    sceneVp.w > 0.0f ? renderer.UIDesignSize().x : 1280.0f,
                    sceneVp.h > 0.0f ? renderer.UIDesignSize().y : 720.0f);
    // Project at the ACTIVE scene viewport's aspect (a dock sub-rect in the
    // editor, the full target in the standalone player) so the runtime render
    // matches whatever rasterization rect the host set up - otherwise the
    // playtest FOV would differ from the edit-mode viewport.
    // SetCamera is deferred until AFTER the light state below: it also runs the
    // cascade pass, and running it here (the old order) used whatever scene
    // camera/sun the host had left behind - e.g. the editor's model-preview
    // camera or the previous frame's light - so every cascade was projected for
    // the wrong view and the shadows visibly jumped. The pass now sees both the
    // resolved camera and this frame's directional/ambient/point lights.
    // Data-driven scene environment: apply the scene's DirectionalLight +
    // AmbientLight objects (Unity-style) so every host renders the same scene
    // the same way (the editor's playtest and the standalone player both go
    // through Draw). Fog is pushed far for ortho/2D cameras so the flat sprites
    // are never tinted by a depth gradient.
    {
        const scene::SceneLight* directional = nullptr;
        const scene::SceneLight* ambient = nullptr;
        const scene::SceneEnvironment* environment = nullptr;
        world.ViewAll<scene::SceneLight>().ForEach(
            [&](ecs::Entity, const scene::SceneLight& l) {
                if (l.type == "directional" && !directional) directional = &l;
                else if (l.type == "ambient" && !ambient) ambient = &l;
            });
        world.ViewAll<scene::SceneEnvironment>().ForEach(
            [&](ecs::Entity, const scene::SceneEnvironment& e) {
                if (!environment) environment = &e;
            });
        // ?????????useAtmosphere???showcase ?????scene JSON ???
        // skyTop/skyHorizon ??? + fogColor/fogNear/fogFar ?????????
        // ????????/???/?????????????????????????+ ???????
        // ???????????ceneLight.skyTexture????????DrawSky ??HDRI
        // ???????????IBL ????????CPU ?????????/?????? SetSky
        // ????????????????????????????????????DRI ???????????
        //  ?????????????????????????????? skyTexture ?????
        // useAtmosphere ????????
        if (content_.assets) {
            const std::string skyPath =
                environment && !environment->skyTexture.empty()
                    ? environment->skyTexture
                    : (directional && !directional->skyTexture.empty()
                           ? directional->skyTexture
                           : std::string());
            if (!skyPath.empty() && skyPath != skyTexPath_) {
                skyTex_ = content_.assets->LoadTexture(content_.fullAssetPath(skyPath));
                skyTexPath_ = skyPath;
                skyIblFromTex_ = false;  // re-extract on texture change
            }
            if (skyTex_.Valid()) renderer.SetSkyTexture(skyTex_.Handle());
            if (!skyTexPath_.empty() && !skyIblFromTex_) {
                const assets::DecodedImage img = assets::DecodeImageFile(
                    content_.fullAssetPath(skyTexPath_), /*compressBc1=*/false);
                if (img.channels > 0 && img.width > 0 && img.height > 0) {
                    gfx::Color z, h;
                    gfx::ibl::SkyDominantColors(img.rgba.data(), img.width, img.height, z, h);
                    // Hand the decoded equirect to the IBL bake so reflections
                    // follow the photographed sky (not just its top/horizon
                    // colours) before SetSky triggers the lazy rebuild.
                    renderer.SetSkySource(img.rgba.data(), img.width, img.height);
                    renderer.SetSky(z, h);
                    skyIblFromTex_ = true;
                }
            }
        }
        if (!skyIblFromTex_) {
            if (environment && environment->useAtmosphere) {
                renderer.SetSky(environment->skyTop, environment->skyHorizon);
            } else if (directional && directional->useAtmosphere) {
                renderer.SetSky(directional->skyTop, directional->skyHorizon);
            } else {
                renderer.SetSky({0.28f, 0.38f, 0.58f, 1.0f}, {0.55f, 0.65f, 0.8f, 1.0f});
            }
        }
        // ?????cene ????????????????????? >1 ??????????????
        // Precedence mirrors the editor (ApplySceneEnvironment runs BEFORE the
        // RenderStack block there, so the stack wins): a scene carrying a
        // RenderStack is authoritative for exposure and the atmosphere's value
        // only applies to stack-less scenes. The old order let the atmosphere
        // exposure overwrite the stack's in play while edit showed the stack's.
        if (!sceneStack) {
            if (environment && environment->useAtmosphere && environment->exposure >= 0.0f)
                renderer.SetExposure(environment->exposure);
            else if (directional && directional->useAtmosphere && directional->exposure >= 0.0f)
                renderer.SetExposure(directional->exposure);
        }
        if (cam.ortho) {
            renderer.SetFog({0.45f, 0.55f, 0.7f, 1.0f}, 1e9f, 1e10f);
        } else if (sceneStack && sceneStack->fog) {
            // A scene-level RenderStack already claimed fog as the density-based
            // composite volumetric (and set the lit shader's linear fog off with
            // 0/1e9) in the stack block above. Overwriting it here with the
            // atmosphere defaults re-enabled the LINEAR fog on top of the
            // volumetric one - double fog, distant terrain washed out ("the
            // ambient/shadows feel wrong"). The editor applies the stack AFTER
            // the atmosphere block, so edit mode never showed it; keep the same
            // order semantics here by letting the stack's fog win.
        } else if (environment && environment->useAtmosphere) {
            renderer.SetFog(environment->fogColor, environment->fogNear, environment->fogFar);
        } else if (directional && directional->useAtmosphere) {
            renderer.SetFog(directional->fogColor, directional->fogNear, directional->fogFar);
        } else {
            renderer.SetFog({0.45f, 0.55f, 0.7f, 1.0f}, 60.0f, 220.0f);
        }
        if (directional) {
            const gfx::Color sun{directional->color.r * directional->intensity,
                                 directional->color.g * directional->intensity,
                                 directional->color.b * directional->intensity,
                                 directional->color.a};
            renderer.SetDirectionalLight(directional->sunDir, sun,
                                         environment ? environment->ambientStrength
                                                     : directional->ambientStrength);
            // A4: draw EVERY sky through the procedural view-ray quad (gradient
            // or equirect HDRI). The quad reconstructs world rays and rasterises
            // into the ACTIVE scene viewport, so the sky fills the editor dock and
            // the full-window player identically; the legacy 2D-overlay sky path
            // drew at full-window pixels only (fine for the player, but it landed
            // at the window origin / wrong rect inside the editor dock). The
            // sun/moon discs + clouds stay opt-in via the scene's skybox flag, so
            // an atmosphere-only or bare-HDRI scene shows just its sky.
            const bool sceneSkybox =
                (environment && environment->useAtmosphere && environment->skybox) ||
                (directional && directional->useAtmosphere && directional->skybox);
            renderer.EnableSkyBox(directional->sunDir, sceneSkybox);
            gfx::Renderer::SkyBoxParams sky = renderer.SkyBox();
            sky.sunVisible = sceneSkybox;
            sky.moonVisible = sceneSkybox;
            renderer.SetSkyBox(sky);
        } else {
            renderer.SetDirectionalLight({-0.4f, -1.0f, -0.3f}, {0.8f, 0.8f, 0.8f}, 0.0f);
        }
        // Ambient: mirror the editor's ApplySceneEnvironment rule so edit and
        // play shade identically. An authored ambient source (environment or an
        // explicit ambient-light entity) is authoritative for the flat term and
        // turns the sky-IBL fill OFF - the lit shader multiplies the flat
        // ambient by (1 - uIblStrength), so leaving IBL at its default 1.0 (the
        // old behaviour here) silently zeroed the authored
        // ambientColor/ambientStrength in play while edit mode showed them.
        if (environment) {
            renderer.SetAmbientLight(environment->ambientColor, environment->ambientStrength);
            renderer.SetIblStrength(0.0f);
        } else if (ambient) {
            renderer.SetAmbientLight(ambient->color, ambient->ambientStrength);
            renderer.SetIblStrength(0.0f);
        } else {
            renderer.SetAmbientLight({1.0f, 1.0f, 1.0f, 1.0f}, 0.1f);
            renderer.SetIblStrength(1.0f);
        }
        // PointLight objects (Unity-style) drive the renderer's point lights, so
        // campfire/firefly glows authored in a scene show up in the standalone
        // player too (the editor viewport already fed them). Up to
        // kMaxPointLights, position from the entity's transform.
        int plIndex = 0;
        world.ViewAll<scene::SceneLight, SceneTransform>().ForEach(
            [&](ecs::Entity, const scene::SceneLight& pl, const SceneTransform& pt) {
                if (pl.type != "point") return;
                if (plIndex >= gfx::Renderer::kMaxPointLights) return;
                const gfx::Color pc{pl.color.r * pl.intensity, pl.color.g * pl.intensity,
                                    pl.color.b * pl.intensity, pl.color.a};
                renderer.SetPointLight(plIndex++, pt.pos, pc, pl.radius);
            });
        for (; plIndex < gfx::Renderer::kMaxPointLights; ++plIndex)
            renderer.SetPointLight(plIndex, {0.0f, 0.0f, 0.0f}, {0.0f, 0.0f, 0.0f, 1.0f}, 0.0f);
        // SpotLight objects: cone lights, position from the transform, cone axis
        // from `spotDir`. Up to kMaxSpotLights; unused slots are set inert
        // (radius 0) so the shader skips them.
        int slIndex = 0;
        world.ViewAll<scene::SceneLight, SceneTransform>().ForEach(
            [&](ecs::Entity, const scene::SceneLight& sl, const SceneTransform& st) {
                if (sl.type != "spot") return;
                if (slIndex >= gfx::Renderer::kMaxSpotLights) return;
                const float outer = std::cos(sl.spotAngle * math::kDegToRad);
                const float inner =
                    std::cos(sl.spotAngle * (1.0f - sl.spotSoftness) * math::kDegToRad);
                const gfx::Color sc{sl.color.r * sl.intensity, sl.color.g * sl.intensity,
                                    sl.color.b * sl.intensity, sl.color.a};
                // The authored cone axis is local to the entity: rotate it into
                // world space so a headlight prefab bolted to a vehicle follows
                // its yaw/pitch/roll instead of always pointing at world -Z.
                const math::Vec3 dir = st.rot.Rotate(sl.spotDir);
                renderer.SetSpotLight(slIndex++, st.pos, dir, sc, sl.radius, inner, outer);
            });
        const int activeSpots = slIndex;
        for (; slIndex < gfx::Renderer::kMaxSpotLights; ++slIndex)
            renderer.SetSpotLight(slIndex, {0.0f, 0.0f, 0.0f}, {0.0f, -1.0f, 0.0f},
                                  {0.0f, 0.0f, 0.0f, 1.0f}, 0.0f, 1.0f, 0.0f);
        {
            static int lastSpotCount = -1;
            if (activeSpots != lastSpotCount) {
                lastSpotCount = activeSpots;
                NEON_LOG_CAT(neon::core::LogCategory::Gfx, neon::core::LogLevel::Info,
                             "Renderer: active spot lights = %d", activeSpots);
            }
        }
        // Camera + environment are now both current: run the cascade pass for
        // the resolved game camera with this frame's sun / point lights. The
        // host must not pre-run SetCamera for a play frame (the editor no longer
        // does); a pre-run would consume the caster list before this point.
        renderer.SetCamera(cam, drawAspect);
        renderer.RefreshShadowPass();
        renderer.DrawSky();
    }
    drawLap("draw.setup");
    // Procedural terrain: after the resolved camera, shadow cascades and sky /
    // light uniforms are live, and before the opaque entity draw list so
    // normal depth ordering applies.
    if (params.terrainStreamer != nullptr && params.terrainMaterial != nullptr) {
        params.terrainStreamer->Update(renderer, cam.position, 1.0f / 60.0f);
        drawLap("draw.terrainUpd");
        params.terrainStreamer->Draw(renderer, cam.ViewProjection(drawAspect),
                                     *params.terrainMaterial);
    }
    drawLap("draw.terrain");
    // Scripts may have spawned/despawned sprite entities since the last frame.
    Build(world, anims);
    // G1-3: refresh the world-transform cache (parent-before-child, arbitrary
    // depth) once per frame; the BVH pass and the draw loop read it instead of
    // re-walking parent chains per entity.
    sceneTree.Rebuild(world);
    drawLap("draw.build");
    // B7: compute each skinned entity's pose ONCE per frame and reuse it in the
    // HUD anchor pass and the main draw loop (each used to call PoseFor, which
    // samples every animation curve + builds every bone matrix). Scratch is a
    // member so its buckets/entries are not re-allocated from scratch each frame.
    poseCache_.clear();
    auto poseFor = [&](const DrawItem& item) -> const std::vector<math::Mat4>& {
        const uint64_t key = EntityKey(item.ent);
        auto it = poseCache_.find(key);
        if (it != poseCache_.end()) return it->second;
        std::vector<math::Mat4> bones;
        if (!anims.PoseFor(key, item.skinned->skeleton, bones))
            bones = item.skinned->BoneMatrices();
        return poseCache_.emplace(key, std::move(bones)).first->second;
    };
    // M1 HUD anchors: project every drawn entity's world position (plus a
    // per-plate head offset) into design units for on_render scripts. Cached
    // once per frame; WorldToScreen() below uses the same matrices. The
    // world-position pass (plate AABB head offsets) stays here; HudSystem
    // projects the resulting entity+world pairs into screen anchors.
    {
        anchorEnts_.clear();
        if (anchorEnts_.capacity() < draws_.size()) anchorEnts_.reserve(draws_.size());
        for (const DrawItem& d : draws_) {
            const math::Mat4 model = sceneTree.CachedLocalToWorld(d.ent);
            math::Vec3 wp{model.m[3], model.m[7], model.m[11]};
            // Head offset: lift the anchor above the model bounds when the
            // entity carries a plate (the script stamps names via
            // SetEntityPlate; default 0 keeps the raw position).
            auto pit = hud.EntityPlates().find(EntityKey(d.ent));
            if (pit != hud.EntityPlates().end() && pit->second.hpFrac >= 0.0f) {
                const SceneTransform* tr = world.Get<SceneTransform>(d.ent);
                if (tr) {
                    // Plate tracks the RENDERED mesh, which for a skinned rig
                    // can sit off the entity pivot (the wolf's bones place the
                    // body away from its origin). Compute the world AABB with
                    // the same transform chain Draw() uses ??model *
                    // part.localTransform * bone matrix ??and center the bar on
                    // it, just above the top.
                    math::AABB wb;
                    bool have = false;
                    auto expand = [&](const math::Vec3& p) {
                        if (!have) {
                            wb.min = wb.max = p;
                            have = true;
                        } else {
                            wb.min.x = std::fmin(wb.min.x, p.x);
                            wb.min.y = std::fmin(wb.min.y, p.y);
                            wb.min.z = std::fmin(wb.min.z, p.z);
                            wb.max.x = std::fmax(wb.max.x, p.x);
                            wb.max.y = std::fmax(wb.max.y, p.y);
                            wb.max.z = std::fmax(wb.max.z, p.z);
                        }
                    };
                    auto expandBox = [&](const math::AABB& lb, const math::Mat4& m) {
                        const math::Vec3 corners[8] = {
                            {lb.min.x, lb.min.y, lb.min.z}, {lb.max.x, lb.min.y, lb.min.z},
                            {lb.min.x, lb.max.y, lb.min.z}, {lb.max.x, lb.max.y, lb.min.z},
                            {lb.min.x, lb.min.y, lb.max.z}, {lb.max.x, lb.min.y, lb.max.z},
                            {lb.min.x, lb.max.y, lb.max.z}, {lb.max.x, lb.max.y, lb.max.z}};
                        for (const math::Vec3& c : corners) {
                            const math::Vec4 q = m.TransformVec4({c.x, c.y, c.z, 1.0f});
                            if (q.w != 0.0f) expand({q.x / q.w, q.y / q.w, q.z / q.w});
                        }
                    };
                    if (d.skinned && d.skinned->Valid()) {
                        // Task 12: the pose comes from the AnimationSystem state
                        // table (PoseFor) via the per-frame cache; shared with
                        // the main draw loop so it is computed only once.
                        const std::vector<math::Mat4>& bones = poseFor(d);
                        if (!bones.empty()) {
                            // CPU-skin the actual vertices so the plate hugs the
                            // RENDERED mesh (a rig can place the body off the
                            // entity pivot; box-corner transforms over all bones
                            // inflate the bounds, so exact per-vertex is safest).
                            for (const auto& part : d.skinned->parts) {
                                const std::vector<gfx::Vertex3D>& verts = part.mesh.CpuVerts();
                                if (verts.empty()) continue;
                                const math::Mat4 m = model * part.localTransform;
                                for (const gfx::Vertex3D& v : verts) {
                                    math::Vec4 sk{0.0f, 0.0f, 0.0f, 0.0f};
                                    for (int k = 0; k < 4; ++k) {
                                        if (v.w[k] <= 0.0f) continue;
                                        const int ji = static_cast<int>(v.j[k]);
                                        if (ji < 0 ||
                                            ji >= static_cast<int>(bones.size()))
                                            continue;
                                        const math::Vec4 q =
                                            bones[static_cast<size_t>(ji)].TransformVec4(
                                                {v.pos.x, v.pos.y, v.pos.z, 1.0f});
                                        sk.x += v.w[k] * q.x;
                                        sk.y += v.w[k] * q.y;
                                        sk.z += v.w[k] * q.z;
                                        sk.w += v.w[k] * q.w;
                                    }
                                    if (sk.w == 0.0f) continue;
                                    const math::Vec4 worldPt = m.TransformVec4(
                                        {sk.x / sk.w, sk.y / sk.w, sk.z / sk.w, 1.0f});
                                    if (worldPt.w != 0.0f)
                                        expand({worldPt.x / worldPt.w, worldPt.y / worldPt.w,
                                                worldPt.z / worldPt.w});
                                }
                            }
                        } else {
                            for (const auto& part : d.skinned->parts) {
                                const math::AABB lb = part.mesh.Bounds();
                                if (lb.max.y <= lb.min.y) continue;
                                expandBox(lb, model * part.localTransform);
                            }
                        }
                    } else if (d.mesh.Valid()) {
                        const math::AABB lb = d.mesh.Bounds();
                        if (lb.max.y > lb.min.y) expandBox(lb, model);
                    }
                    if (have) {
                        wp.x = (wb.min.x + wb.max.x) * 0.5f;
                        wp.z = (wb.min.z + wb.max.z) * 0.5f;
                        wp.y = wb.max.y + 0.2f * tr->scale.y;
                    } else {
                        wp.y = wp.y + 1.9f * tr->scale.y;
                    }
                }
            }
            anchorEnts_.emplace_back(d.ent, wp);
        }
        hud.UpdateAnchors(anchorEnts_);
    }
    // P2-3: sprites render back-to-front by their sortOrder component (2D
    // games). On the depth-buffer path the items are additionally bucketed so
    // the depth-order-sensitive ones are submitted in the right order:
    //   * batchable opaque stays in creation order -- the instanced batching run
    //     must stay contiguous or every interleaved item flushes the batch and
    //     the draw-call count explodes;
    //   * other opaque 3D goes front-to-back (early-Z) and transparent 3D
    //     back-to-front (overlapping skill effects composite correctly);
    //   * 2D painter's-order items keep their SceneSortOrder.z and draw last.
    // The no-depth fallback keeps the legacy z-only order, so its painter's
    // algorithm is untouched.
    drawOrder_.resize(draws_.size());
    for (size_t i = 0; i < drawOrder_.size(); ++i) drawOrder_[i] = i;
    const bool depthOrdered = renderer.DepthTestAvailable();
    const bool hasHiddenEntities = !hiddenEntities.empty();
    const bool hasEntityHighlights = !entityHighlights.empty();
    if (depthOrdered) {
        drawSortKeys_.resize(draws_.size());
        for (size_t i = 0; i < draws_.size(); ++i) {
            const DrawItem& d = draws_[i];
            const bool alive = world.Alive(d.ent);
            const SceneSortOrder* so = alive ? world.Get<SceneSortOrder>(d.ent) : nullptr;
            const bool highlighted =
                hasEntityHighlights &&
                entityHighlights.find(EntityKey(d.ent)) != entityHighlights.end();
            DrawSortKey k;
            k.z = so ? so->z : 0.0f;
            const bool is2D = so != nullptr || d.isSprite || d.isDecal;
            const bool batchable = !is2D && !highlighted && !d.skinned && !d.mat.transparent &&
                                   !d.mat.shader.Valid() && d.mesh.Valid() &&
                                   d.gltfSubNodes.empty();
            k.group = is2D ? 3 : (d.mat.transparent ? 2 : (batchable ? 0 : 1));
            if (!is2D && alive && world.Get<SceneTransform>(d.ent) != nullptr) {
                const math::Mat4 m = sceneTree.CachedLocalToWorld(d.ent);
                k.dist = math::Distance(math::Vec3{m.m[3], m.m[7], m.m[11]}, camera.position);
            }
            drawSortKeys_[i] = k;
        }
        // std::sort + explicit index tie-break reproduces stable_sort's order
        // without allocating a temporary merge buffer every frame.
        std::sort(drawOrder_.begin(), drawOrder_.end(), [&](size_t a, size_t b) {
            const DrawSortKey& ka = drawSortKeys_[a];
            const DrawSortKey& kb = drawSortKeys_[b];
            if (ka.group != kb.group) return ka.group < kb.group;
            if (ka.group == 0) return a < b;                  // keep creation order
            if (ka.group == 1) {                              // opaque front-to-back
                if (ka.dist != kb.dist) return ka.dist < kb.dist;
                return a < b;
            }
            if (ka.group == 2) {                              // transparent back-to-front
                if (ka.dist != kb.dist) return ka.dist > kb.dist;
                return a < b;
            }
            if (ka.z != kb.z) return ka.z < kb.z;             // 2D painter's order
            return a < b;
        });
    } else {
        std::sort(drawOrder_.begin(), drawOrder_.end(), [&](size_t a, size_t b) {
            const SceneSortOrder* sa = world.Get<SceneSortOrder>(draws_[a].ent);
            const SceneSortOrder* sb = world.Get<SceneSortOrder>(draws_[b].ent);
            const float za = sa ? sa->z : 0.0f;
            const float zb = sb ? sb->z : 0.0f;
            if (za != zb) return za < zb;
            return a < b;
        });
    }
    drawLap("draw.sort");
    // Re-run the cascade shadow pass NOW: the earlier SetCamera/RefreshShadowPass
    // ran BEFORE Build recorded this frame's casters, so the shadow maps were
    // rendered empty and every receiver sampled factor=1 (no tree shadows on
    // the ground in play). After Build the casters exist; re-render the maps so
    // the main draw loop below samples this frame's real occluders.
    renderer.RefreshShadowPass();

    // Instanced batching: opaque static meshes with the same mesh + material
    // group into one instanced draw call. Only when the depth buffer works -
    // the no-depth fallback relies on painter's order, which batching would
    // change. Flush whenever a non-batchable item interrupts the run so the
    // relative order of opaque vs transparent/skinned draws never changes.
    const bool canBatch = renderer.DepthTestAvailable();
    // Step E2: while temporal AA is writing motion vectors, track per-entity
    // transforms so moving objects can be reprojected with a real velocity.
    const bool velocityActive = renderer.VelocityEnabled();
    if (velocityActive) ++drawFrame_;
    // G1-2: build a per-frame BVH of batchable items and pre-cull the camera
    // frustum, so instanced draws only receive visible instances (the
    // renderer then skips its own per-instance test). Uses the renderer's own
    // Frustum::Intersects test, so the visible set is identical to before.
    // Per-frame BVH pre-cull was removed here: building the AABB tree cost
    // ~4 ms/frame on the road/POI scene and every batchable item was then
    // resolved + LOD-selected a second time in the main loop below. The
    // main loop now does the same single AABB-vs-frustum test inline (the
    // identical test Renderer::DrawMesh already uses for non-batched items).
    // Batch lookup key: mesh + the material fields SameMaterial compares. The
    // hash only narrows the candidates; SameMaterial still decides, so hash
    // collisions are harmless. The material half is cached on the DrawItem
    // (materials are fixed after resolve), so per frame only the mesh handle
    // is mixed in.
    auto hashMaterial = [](const gfx::Material& m, uint64_t h) {
        auto mix = [&h](uint64_t v) { h = (h ^ v) * 1099511628211ull; };
        auto mixF = [&mix](float f) {
            uint32_t bits = 0;
            std::memcpy(&bits, &f, sizeof(bits));
            mix(bits);
        };
        mix(m.shader.id);
        mix(m.albedo.id);
        mix(m.metallicRoughness.id);
        mix(m.occlusion.id);
        mix(m.emissive.id);
        mixF(m.tint.r);
        mixF(m.tint.g);
        mixF(m.tint.b);
        mixF(m.tint.a);
        mixF(m.shininess);
        mixF(m.metallic);
        mixF(m.roughness);
        mixF(m.aoStrength);
        mixF(m.emissiveIntensity);
        mixF(m.alphaCutoff);
        mix((m.lit ? 1ull : 0ull) | (m.transparent ? 2ull : 0ull) |
            (m.doubleSided ? 4ull : 0ull) | (m.alphaTest ? 8ull : 0ull));
        return h;
    };
    constexpr uint64_t kBatchHashSeed = 1469598103934665603ull;
    auto batchKey = [&](uint64_t materialHash, const gfx::Mesh& mesh) {
        return (materialHash ^ mesh.Handle().vao) * 1099511628211ull;
    };
    drawBatches_.clear();
    batchModels_.clear();
    batchLookup_.clear();
    auto flushBatches = [&]() {
        if (drawBatches_.empty()) return;
        for (const DrawBatch& b : drawBatches_) {
            if (b.count == 0) continue;
            renderer.DrawMeshInstanced(b.mesh, b.mat, batchModels_.data() + b.start, b.count,
                                       /*frustumCull=*/false);
        }
        drawBatches_.clear();
        batchModels_.clear();
        batchLookup_.clear();
    };
    size_t dead = 0;
    // Camera frustum for per-sub-node culling below (same one the item BVH uses).
    const math::Frustum& viewFrustum = renderer.ViewFrustum();
    // The transparent group is sorted after the opaque group; the first 3D
    // transparent item is the boundary where the opaque scene colour + depth
    // are grabbed for water refraction.
    bool transparentGrabStarted = false;
    for (size_t idx : drawOrder_) {
        DrawItem& item = draws_[idx];
        if (!world.Alive(item.ent)) {
            ++dead; // scripts can Despawn entities mid-playtest
            continue;
        }
        if (hasHiddenEntities && hiddenEntities.count(EntityKey(item.ent)) != 0)
            continue; // SetVisible(false)
        // SetEntityHighlight: fresnel edge glow on the selected / targeted unit.
        script::EntityHighlight hl;
        bool highlighted = false;
        if (hasEntityHighlights) {
            if (auto it = entityHighlights.find(EntityKey(item.ent));
                it != entityHighlights.end() && it->second.strength > 0.0f) {
                hl = it->second;
                highlighted = true;
            }
        }
        ResolveOrSkip(item, renderer, world, anims);
        if (!item.resolved || item.failed) continue;
        if (!world.Get<SceneTransform>(item.ent)) continue;
        if (!transparentGrabStarted && item.mat.transparent && !item.isSprite &&
            item.mesh.Valid()) {
            // Opaque instanced batches are still pending here (they accumulate
            // until a non-batchable draw or the end of the loop). Flush them
            // BEFORE grabbing the opaque scene for water refraction, otherwise
            // every batched prop (rocks, etc.) is missing from the grab and its
            // submerged part refracts as the background (see-through rocks).
            flushBatches();
            renderer.BeginTransparentPass();
            transparentGrabStarted = true;
        }
        // Persisted DrawItem material: rewrite the highlight every frame so a
        // stale glow clears when the entity stops being selected.
        item.mat.highlightStrength = highlighted ? hl.strength : 0.0f;
        item.mat.highlightColor = highlighted ? gfx::Color{hl.r, hl.g, hl.b, 1.0f}
                                              : gfx::Color::White;
        // Runtime decals change tint/alpha/blend every frame (skill VFX fades);
        // DrawItem.mat is cached, so re-read the component here.
        if (item.isDecal) {
            if (const SceneDecal* d = world.Get<SceneDecal>(item.ent)) {
                item.mat.tint = {d->r, d->g, d->b, d->alpha};
                item.mat.additive = d->additive;
            }
        }
        math::Mat4 model = sceneTree.CachedLocalToWorld(item.ent);
        if (item.tileOffset.LengthSq() > 0.0f)
            model = model * math::Mat4::Translation(item.tileOffset);
        if (item.isDecal) {
            // Unit quad -> live size/height. Read the component directly because
            // SetDecal resizes the decal in place after the mesh was resolved.
            float dsize = item.decalSize;
            float dheight = item.decalHeight;
            if (const SceneDecal* live = world.Get<SceneDecal>(item.ent)) {
                dsize = live->size;
                dheight = live->height;
            }
            // Lift a hair above the surface so the non-projected fallback path
            // (no sampleable depth this frame) still wins the depth test.
            model = model * math::Mat4::Translation({0.0f, 0.02f, 0.0f}) *
                    math::Mat4::Scale({dsize, dheight, dsize});
        }
        // Step E2: this entity's previous transform, for the TAA motion-vector
        // pass. Copied into a local so the pointer stays valid for every
        // sub-draw the item issues below.
        math::Mat4 prevModel;
        const math::Mat4* prevModelPtr = nullptr;
        bool moved = false;
        if (velocityActive) {
            const uint64_t velKey = EntityKey(item.ent);
            auto found = prevXforms_.find(velKey);
            if (found != prevXforms_.end()) {
                prevModel = found->second.model;
                prevModelPtr = &prevModel;
                moved = !SameTransform(prevModel, model);
            }
            prevXforms_[velKey] = PrevXform{model, drawFrame_};
        }
        // Column-vector convention: translation lives in the last column
        // (m[3], m[7], m[11]); reading m[12..14] returned ~0 and broke LOD
        // distance selection + decal placement.
        // G2-3: a terrain chunk uses its patch centre (not the terrain origin)
        // so distance LOD is chosen per patch.
        const math::Vec3 worldPos = item.isTerrainChunk
                                        ? model.TransformPoint(item.chunkCenterLocal)
                                        : math::Vec3{model.m[3], model.m[7], model.m[11]};
        // Batchable: opaque static mesh with the built-in shader. Skinned
        // (per-entity bone matrices), sprites, decals, transparent materials
        // and custom shaders keep the per-entity path.
        const bool batchable = canBatch && !highlighted && !item.skinned && !item.isSprite &&
                               !item.isDecal && !item.mat.transparent && !item.mat.water &&
                               !item.mat.shader.Valid() &&
                               item.mesh.Valid() && !item.suppressMesh &&
                               item.gltfSubNodes.empty() &&
                               // A moving object must keep its own draw call so
                               // it can also emit a motion vector.
                               !(velocityActive && moved);
        if (batchable) {
            gfx::Mesh drawMesh = SelectLodMesh(item.mesh, item.chain, worldPos, cam.position);
            if (!drawMesh.Valid()) continue;
            const math::AABB batchBounds = math::TransformAABB(
                item.hasGltfBounds ? item.gltfBounds : drawMesh.Bounds(), model);
            if (!viewFrustum.Intersects(batchBounds)) {
                // Off-screen batchable item: keep it in the CSM caster set so
                // shadows near the view edge don't pop with camera rotation.
                renderer.RecordShadowCaster(drawMesh, model, item.mat);
                continue;
            }
            // O(1) lookup instead of a linear scan over every open batch (the
            // Rift map alone opens hundreds of distinct materials per frame).
            if (!item.batchMaterialHashValid) {
                item.batchMaterialHash = hashMaterial(item.mat, kBatchHashSeed);
                item.batchMaterialHashValid = true;
            }
            const uint64_t key = batchKey(item.batchMaterialHash, drawMesh);
            int batchIndex = -1;
            if (auto found = batchLookup_.find(key); found != batchLookup_.end()) {
                for (uint32_t bi : found->second) {
                    if (drawBatches_[bi].mesh.Handle().vao == drawMesh.Handle().vao &&
                        SameMaterial(drawBatches_[bi].mat, item.mat)) {
                        batchIndex = static_cast<int>(bi);
                        break;
                    }
                }
            }
            if (batchIndex < 0) {
                DrawBatch b;
                b.mesh = drawMesh;
                b.mat = item.mat;
                b.start = static_cast<uint32_t>(batchModels_.size());
                batchIndex = static_cast<int>(drawBatches_.size());
                drawBatches_.push_back(b);
                batchLookup_[key].push_back(static_cast<uint32_t>(batchIndex));
            }
            batchModels_.push_back(model);
            drawBatches_[static_cast<size_t>(batchIndex)].count++;
            continue;
        }
        flushBatches(); // keep relative order with non-batched draws
        if (item.skinned && item.skinned->Valid()) {
            // Task 12: pose from AnimationSystem (PoseFor), shared per-frame
            // with the HUD anchor pass above (see poseFor).
            const std::vector<math::Mat4>& bones = poseFor(item);
            for (const auto& part : item.skinned->parts) {
                // Copy (parts are shared across entities): only this draw gets
                // the highlight, and it clears when the unit is deselected.
                gfx::Material pm = part.material;
                pm.highlightStrength = highlighted ? hl.strength : 0.0f;
                pm.highlightColor = highlighted ? gfx::Color{hl.r, hl.g, hl.b, 1.0f}
                                                : gfx::Color::White;
                renderer.DrawSkinnedMesh(part.mesh, pm, model, bones,
                                         static_cast<int>(bones.size()), prevModelPtr);
            }
        } else if (item.isSprite) {
            if (item.billboard) {
                // Camera-facing quad (world-space VFX): rebuild the model
                // basis from the view vector each frame. A 2D front-ortho
                // camera degenerates to the identity basis, so 2D sprites are
                // unaffected.
                math::Vec3 fwd = cam.position - worldPos;
                const float fl = std::sqrt(fwd.x * fwd.x + fwd.y * fwd.y + fwd.z * fwd.z);
                if (fl > 0.0001f) fwd = fwd * (1.0f / fl);
                math::Vec3 right = math::Cross(math::Vec3{0.0f, 1.0f, 0.0f}, fwd);
                const float rl = std::sqrt(right.x * right.x + right.y * right.y +
                                           right.z * right.z);
                if (rl > 0.0001f) right = right * (1.0f / rl);
                math::Vec3 up = math::Cross(fwd, right);
                // Scale magnitude recovered from the composed model matrix.
                const float sx = std::sqrt(model.m[0] * model.m[0] + model.m[4] * model.m[4] +
                                           model.m[8] * model.m[8]);
                const float sy = std::sqrt(model.m[1] * model.m[1] + model.m[5] * model.m[5] +
                                           model.m[9] * model.m[9]);
                math::Mat4 bb;
                bb.m[0] = right.x * sx; bb.m[4] = right.y * sx; bb.m[8] = right.z * sx;
                bb.m[1] = up.x * sy;    bb.m[5] = up.y * sy;    bb.m[9] = up.z * sy;
                bb.m[2] = fwd.x;        bb.m[6] = fwd.y;        bb.m[10] = fwd.z;
                bb.m[12] = worldPos.x;  bb.m[13] = worldPos.y;  bb.m[14] = worldPos.z;
                renderer.DrawMesh(item.mesh, item.mat, bb);
            } else {
                // Flip mirrors the quad around its center: a negative local scale
                // keeps the texture upright and needs no UV/shader changes.
                if (item.flipX || item.flipY)
                    model = model * math::Mat4::Scale({item.flipX ? -1.0f : 1.0f,
                                                       item.flipY ? -1.0f : 1.0f, 1.0f});
                renderer.DrawMesh(item.mesh, item.mat, model, prevModelPtr);
            }
        } else if (!item.suppressMesh) {
            renderer.DrawMesh(SelectLodMesh(item.mesh, item.chain, worldPos, cam.position),
                              item.mat, model, prevModelPtr);
        }
        // ??mesh glTF ???????????? 2+ mesh???????????+ ???????
        // ???????????????????? glTF??? 181 ??????????????????
        // ??? DrawItem????????AABB ??????????????????????????
        // ?????????????????????????? AABB ???????????????????
        for (const assets::GltfMeshNode& sub : item.gltfSubNodes) {
            if (!sub.mesh.Valid()) continue;
            const math::Mat4 subModel = model * sub.transform;
            if (!viewFrustum.Intersects(math::TransformAABB(sub.mesh.Bounds(), subModel))) {
                // Same rule as the item pre-cull: an off-screen sub-node can
                // still cast into view, so keep it in the shadow caster list.
                if (item.mat.castShadow) renderer.RecordShadowCaster(sub.mesh, subModel, sub.material);
                continue;
            }
            // Sub-nodes inherit the node transform: reuse the same previous
            // transform so a moving multi-node glTF gets motion vectors too.
            const math::Mat4 prevSubModel =
                prevModelPtr ? (*prevModelPtr * sub.transform) : math::Mat4::Identity();
            // glTF sub-nodes carry the asset's own material; propagate the
            // scene-side wind flag so multi-primitive vegetation (grass tufts,
            // meadow patches) bends per vertex like single-primitive meshes.
            if (item.mat.windSway > 0.0f) {
                gfx::Material subMat = sub.material;
                subMat.windSway = item.mat.windSway;
                renderer.DrawMesh(sub.mesh, subMat, subModel,
                                  prevModelPtr ? &prevSubModel : nullptr);
            } else {
                renderer.DrawMesh(sub.mesh, sub.material, subModel,
                                  prevModelPtr ? &prevSubModel : nullptr);
            }
        }
    }
    flushBatches();
    drawLap("draw.main");
    // Skill projectiles (fireballs): bright glowing orbs (ProjectileSystem
    // lazily builds the shared fireball mesh on first use).
    projectiles.Draw(renderer);
    trails.Draw(renderer); // script ribbon trails (skill/projectile VFX)
    // G2-3 vegetation: instanced plant meshes + far yaw-billboard impostors.
    // Use the RESOLVED scene camera (`cam`, which may have been overridden by a
    // scene Camera3D entity driven by the game script) rather than the raw
    // fallback `camera` param. Otherwise the far-tree impostor cards (which
    // yaw to face the camera) would follow the host's free/orbit camera, so
    // right-drag orbits the foliage billboards while the world stays put.
    DrawVegetation(renderer, cam, world, sceneTree);
    DrawProceduralScatter(renderer, cam, params.terrainWorld, world);
    drawLap("draw.veg");
    // Script VFX particles: world-space camera-facing billboards (additive +
    // alpha batches), drawn INSIDE the HDR target so bright particles bloom.
    particles.Draw(renderer);
    // Step E2: drop motion-vector history for entities that stopped drawing this
    // frame (hidden/destroyed/resolve-failed), so a reappearing object never
    // reprojects from a long-stale transform.
    if (velocityActive) {
        for (auto it = prevXforms_.begin(); it != prevXforms_.end();) {
            if (it->second.frame != drawFrame_) it = prevXforms_.erase(it);
            else ++it;
        }
    }
    // Compact when a fifth of the draw list belongs to dead entities.
    if (dead && dead * 5 > draws_.size()) {
        draws_.erase(std::remove_if(draws_.begin(), draws_.end(),
                                    [&](const DrawItem& i) { return !world.Alive(i.ent); }),
                     draws_.end());
    }

    // 2D script canvas: a global on_render() handler draws the game with the
    // DrawRect/DrawRectOutline/DrawText bindings (design units 1280x720). The
    // runtime flushes the buffer into the renderer's 2D overlay so 2D games
    // (e.g. the PvZ project) need zero C++ gameplay code.
    if (luaHost || jsHost) {
        scriptCtx.draw2d = canvas.Commands();
        // Snapshot the host's live 2D mapping (Set2DViewport) so on_update's
        // InputMousePos() and UI hit-tests keep design coordinates between
        // renders (the renderer resets its 2D viewport after the frame).
        uiScale = renderer.UIScale();
        uiOffset = renderer.UI2DOffset();
        scriptCtx.screenToUi = [&](const math::Vec2& p) {
            return (p - uiOffset) / uiScale;
        };
        canvas.Begin();
        scriptCtx.currentEntity = {};
        // Global handlers can be defined by either backend; Lua wins ties
        // (deterministic order).
        for (script::IScriptHost* h : {luaHost, jsHost}) {
            if (!h || !h->HasFunction("on_render")) continue;
            const core::Result<script::Value> res = h->Call("on_render", {});
            if (!res.Ok()) {
                core::LogThrottle& throttle = RenderErrorThrottle();
                if (throttle.Allow()) {
                    const uint32_t suppressed = throttle.TakeSuppressed();
                    if (suppressed > 0) {
                        NEON_LOG_CAT(core::LogCategory::Script, core::LogLevel::Error,
                                     "runtime: on_render() failed (%u identical errors "
                                     "suppressed, %llu total): %s",
                                     suppressed,
                                     static_cast<unsigned long long>(throttle.Calls()),
                                     h->LastError().message.c_str());
                    } else {
                        NEON_LOG_CAT(core::LogCategory::Script, core::LogLevel::Error,
                                     "runtime: on_render() failed: %s",
                                     h->LastError().message.c_str());
                    }
                }
            }
        }
        scriptCtx.draw2d = nullptr;
        // G5-4-4: the on_render canvas is HUD ??the host flushes it AFTER the
        // scene is composited (FlushCanvas), so its colors stay exactly as
        // authored instead of being tone-mapped/bloomed with the 3D scene.
        // ScriptCanvas::Flush is called from FlushCanvas (post-EndScene).
    }
    drawLap("draw.2d");
}

gfx::Mesh DrawSystem::MeshForEntity(const ecs::Entity& ent, const gfx::Camera& camera,
                                    const ecs::World& world) const {
    for (const DrawItem& item : draws_) {
        if (item.ent != ent || !item.resolved || item.failed) continue;
        const SceneTransform* t = world.Get<SceneTransform>(ent);
        if (!t) return gfx::Mesh{};
        return SelectLodMesh(item.mesh, item.chain, t->pos, camera.position);
    }
    return gfx::Mesh{};
}

void DrawSystem::SetSpriteFrames(ecs::Entity e, const std::vector<std::string>& frames,
                                 float fps) {
    for (DrawItem& d : draws_) {
        if (d.ent != e) continue;
        d.spriteFrames = frames;
        d.spriteFps = fps;
        d.spriteLoop = true;
        d.spriteAnimTime = 0.0f;
        d.spriteFrame = -1;
        d.spriteTex = frames.empty() || frames[0].empty() ? std::string() : frames[0];
        d.sheetTex.clear();
        d.sheetFrames = 0;
        d.resolved = false;
        break;
    }
}

void DrawSystem::SetSpriteSheet(ecs::Entity e, const std::string& sheet, int count, float fps) {
    for (DrawItem& d : draws_) {
        if (d.ent != e) continue;
        d.sheetTex = sheet;
        d.sheetFrames = count;
        d.spriteFps = fps;
        d.spriteLoop = true;
        d.spriteAnimTime = 0.0f;
        d.spriteFrame = -1;
        d.spriteTex = sheet;
        d.spriteFrames.clear();
        d.resolved = false;
        break;
    }
}

void DrawSystem::AdvanceSprites(float dt) {
    if (draws_.empty()) return;
    for (DrawItem& d : draws_) {
        if (!d.isSprite) continue;
        const bool sheet = !d.sheetTex.empty() && d.sheetFrames > 0;
        if (d.spriteFps <= 0.0f) continue;
        if (!sheet && d.spriteFrames.empty()) continue;
        d.spriteAnimTime += dt;
        int frame = static_cast<int>(d.spriteAnimTime * d.spriteFps);
        const int n = sheet ? d.sheetFrames : static_cast<int>(d.spriteFrames.size());
        if (d.spriteLoop) {
            frame = frame % n;
        } else {
            frame = frame < n ? frame : n - 1;
        }
        if (frame != d.spriteFrame) {
            d.spriteFrame = frame;
            if (sheet) {
                d.spriteTex = d.sheetTex; // texture unchanged; UV window changes
            } else {
                d.spriteTex = d.spriteFrames[static_cast<size_t>(frame)];
            }
            d.resolved = false; // re-resolve (new frame texture / UV quad)
        }
    }
}

bool DrawSystem::HasSkinned(ecs::Entity e) const {
    for (const DrawItem& d : draws_)
        if (d.ent == e && d.skinned && d.skinned->Valid()) return true;
    return false;
}

void DrawSystem::Clear() {
    draws_.clear();
    drawKeys_.clear();
    drawBatches_.clear();
    batchModels_.clear();
    batchLookup_.clear();
    drawOrder_.clear();
    if (scatterFuture_.valid()) scatterFuture_.wait();
    scatterBuilding_ = false;
    terrainScatter_.built = false;
    terrainScatter_.grass.clear();
    terrainScatter_.rocks.clear();
    // vegCache_ intentionally NOT cleared here: the pre-split Stop() only
    // cleared draws_, and stale entries are pruned by DrawVegetation's
    // per-frame alive check (same Start/Stop semantics preserved).
}

void DrawSystem::Reset() {
    Clear();
    // A reused DrawSystem across scene loads must not keep per-entity caches
    // keyed by handles the new world reuses (see Reset() in the header).
    vegCache_.clear();
    proceduralMeshes_.clear();
    prevXforms_.clear();
    skyTex_ = {};
    skyTexPath_.clear();
    skyIblFromTex_ = false;
    terrainScatter_ = {};
    scatterFuture_ = {};
    scatterBuilding_ = false;
    scatterGrassMesh_ = {};
    scatterRockMesh_ = {};
    scatterReady_ = false;
}

} // namespace neon::scene









