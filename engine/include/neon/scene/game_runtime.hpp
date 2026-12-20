#pragma once

#include <cstdint>
#include <functional>
#include <map>
#include <memory>
#include <set>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <vector>

#include "neon/core/localization.hpp"
#include "neon/core/result.hpp"
#include "neon/ecs/system_scheduler.hpp"
#include "neon/ecs/world.hpp"
#include "neon/gfx/camera.hpp"
#include "neon/gfx/font.hpp"
#include "neon/gfx/material.hpp"
#include "neon/gfx/mesh.hpp"
#include "neon/gfx/terrain_streamer.hpp"
#include "neon/gfx/trail.hpp"
#include "neon/math/bvh.hpp"
#include "neon/nav/nav_grid.hpp"
#include "neon/plugin/runtime_plugin.hpp"
#include "neon/physics/physics.hpp"
#include "neon/platform/input.hpp"
#include "neon/scene/scene_file.hpp"
#include "neon/scene/skinned_model.hpp"
#include "neon/scene/status.hpp"
#include "neon/scene/systems/animation_system.hpp"
#include "neon/scene/systems/bt_runtime.hpp"
#include "neon/scene/systems/draw_system.hpp"
#include "neon/scene/systems/hud_system.hpp"
#include "neon/scene/fog_of_war.hpp"
#include "neon/scene/systems/lagcomp_system.hpp"
#include "neon/scene/systems/physics_bridge.hpp"
#include "neon/scene/systems/plugin_system.hpp"
#include "neon/scene/systems/prefab_system.hpp"
#include "neon/scene/systems/projectile_system.hpp"
#include "neon/scene/systems/scene_particle_system.hpp"
#include "neon/scene/systems/scene_tree_system.hpp"
#include "neon/scene/systems/script_canvas.hpp"
#include "neon/scene/systems/spatial_index.hpp"
#include "neon/scene/systems/script_runtime.hpp"
#include "neon/scene/systems/status_system.hpp"
#include "neon/scene/systems/tween_system.hpp"
#include "neon/scene/systems/ui_system.hpp"
#include "neon/script/bindings.hpp"
#include "neon/script/gamevars.hpp"
#include "neon/script/script.hpp"
#include "neon/ui/document.hpp"
#include "neon/ui/ui_system.hpp"

namespace neon::assets {
class AssetManager;
class AssetVariantTable;
}
namespace neon::gfx {
class Renderer;
}
namespace neon::io {
class IFileSystem;
}
namespace neon::kernel {
class ServiceRegistry;
}

namespace neon::scene {

// Runtime configuration for a headless playtest / game session. Everything is
// optional: a null AssetManager makes Draw a no-op (pure simulation, which is
// what headless servers and unit tests use). Scripts are read from disk under
// scriptBaseDir unless readScript overrides the source (pack readers, tests).
// assetBaseDir prefixes file-backed mesh/texture paths (obj:/gltf:/textures)
// so a packed game's unpacked directory works as the asset root; input wires
// the platform input state into the Lua InputAxis/InputKey/InputMouse bindings
// (null in headless hosts).
//
// Headless mode (servers, sim tests): set headless = true (and leave assets
// null) to skip building the draw list entirely — Start + Tick run the full
// data-driven scene (scripts + behavior trees + physics) with no renderer,
// window, or audio. Draw() stays a safe no-op whenever assets is null.
struct GameRuntimeConfig {
    assets::AssetManager* assets = nullptr; // mesh loading; null = sim-only
    // Microkernel seam (P-B): when set, the runtime fetches its replaceable
    // services (physics world / script host / UI system) from this registry
    // instead of creating its own. Null (default) keeps the self-contained
    // ad-hoc path, so existing hosts are unaffected.
    kernel::ServiceRegistry* services = nullptr;
    std::string scriptBaseDir;              // base dir for script paths ("" = cwd)
    std::string assetBaseDir;               // base dir for obj:/gltf:/texture paths ("" = cwd)
    std::string localesDir;                 // <dir>/assets/locales tables for Loc()
    std::function<std::string(const std::string& path)> readScript; // optional override
    std::function<void(const std::string&)> playSfx; // optional audio sink for PlaySfx
    // P2-2 audio hooks (host-owned backend; null -> script no-ops).
    std::function<void(const std::string&, float)> playMusic;
    std::function<void(const std::string&, const math::Vec3&)> playSfx3D;
    std::function<void(const math::Vec3&, const math::Vec3&)> setAudioListener;
    std::function<void(int, float)> setBusVolume;
    platform::IInput* input = nullptr;      // optional live input for scripts
    gfx::Font font2d;                       // 2D canvas font (on_render text); invalid = skip
    // Replaceable UI system (IUiSystem): the engine talks to game UI ONLY
    // through this seam. Null = the default document-backed system
    // (ui/*.ui.json + pluggable layout solver). Inject a custom implementation
    // to swap the whole UI stack without touching scripts or the editor.
    // shared_ptr keeps the config copyable (ChangeScene restarts reuse it).
    std::shared_ptr<ui::IUiSystem> uiSystem;
    uint64_t rngSeed = 20260821u;           // fixed: playtest RNG is reproducible
    // Network role exposed to scripts before on_start: "server" / "client" /
    // "spectate". Empty for a local single-player run. Hosts set this from
    // their connection mode so scene scripts can choose authoritative vs
    // client-side initialization without waiting for the first update.
    std::string netRole;
    bool headless = false;                  // skip draw-list build; pure simulation
    // Physics backend: "custom" (deterministic custom sphere/AABB solver) or
    // "jolt" (Jolt rigid bodies; compiled when NEON_ENABLE_JOLT). The packaged
    // player and the authoritative server default to "jolt" so client
    // prediction and server simulation run the same rigid-body code; "custom"
    // remains the cross-platform bit-exact fallback. Unknown values fall back
    // to "custom". A "plugin:<name>" value (G5-1) loads the physics backend
    // from a native plugin found under pluginBaseDir/plugins (see
    // plugin::LoadNativePhysicsBackend); the plugin ships the solver as
    // middleware DLL/SO, so the backend can be swapped without relinking.
    std::string physicsBackend = "custom";
    // Base directory scanned for native backend plugins (G5-1). Empty = no
    // plugin dir, so "plugin:*" backends simply fall back to custom.
    std::string pluginBaseDir;
    // G7-1: optional virtual file system (pack + Mod mount stack). When set,
    // script-family reads (assets/scripts + assets/behaviors + assets/prefabs +
    // assets/locales + input.json) resolve through it with virtual paths (the
    // scriptBaseDir prefix is stripped), so a packed game reads scripts
    // straight from the pack and Mod layers override them — no unpacked-dir
    // copy needed.
    neon::io::IFileSystem* fileSystem = nullptr;
    // G6-1: optional platform/LOD asset variant table. When set, every asset
    // path is resolved through it (logical -> concrete file) before loading,
    // so "mobile"/"pc" variants are pure data (see neon/assets/asset_variants.hpp).
    const assets::AssetVariantTable* variantTable = nullptr;
    // G6-2: async mesh streaming. When set, file-backed mesh entities (obj:/gltf:)
    // load off the main thread (LoadMeshOBJAsync/LoadGLTFAsync); the draw item
    // resolves from the cache the frame it becomes ready and is skipped until
    // then — no per-draw hitch. The host must pump the async loader each frame.
    bool asyncMeshLoad = false;
    // G5-4-4(项1): run the per-frame component sub-tasks (tweens/animations/
    // statuses/projectiles) through the ecs::SystemScheduler
    // in parallel mode. Default false = serial in registration order (the
    // deterministic reference path). True lets independent systems overlap on
    // the shared worker pool; conflict edges come from their declared component
    // reads/writes, so the parallel result is bit-identical to serial.
    bool parallelSystems = false;
};

// A self-contained, reusable game runtime. The editor embeds one instance for
// in-editor playtest (F5); the packaged neon_game player reuses the same class
// (T4.7). Lifecycle: Start(sceneJson, cfg) -> Tick/Draw... -> Stop(); Start
// again after Stop starts a fresh world.
//
// SCRIPTING MODEL — one Lua host serves the whole runtime. Every SceneScript
// with backend "lua" is loaded once per unique path, then on_start(ent) runs at
// Start and on_update(ent, dt) runs every Tick for each entity carrying the
// script. GameVars is shared by scripts and behavior trees (single global
// store).
//
// GLOBAL NAMESPACE SHARING (important): because there is exactly one host, all
// scripts share one global Lua namespace. Per-entity dispatch is now safe for
// the standard handlers: each instance CAPTURES its own chunk's on_start and
// on_update at attach time, so a later-loaded script cannot shadow an earlier
// one for other entities (the captured function handle is called, not the
// global name). Other globals still collide (a shared helper variable or a
// second `on_player_join` is last-write-wins), and per-entity `script.vars`
// are set as globals and therefore overwrite each other across entities. Keep
// non-handler globals distinct.
//
// PHYSICS: every entity with a `rigidbody` component is registered with the
// physics world at Start; Tick advances the world on a fixed 60 Hz step and
// writes the resulting positions back into the entities' transforms. Scripts
// can also spawn ad-hoc bodies (PhysicsAddSphere/PhysicsAddBox) and query
// collisions/raycasts through the bindings.
class GameRuntime {
public:
    core::Status Start(const std::string& sceneJson, GameRuntimeConfig cfg);
    void Tick(float dt);
    // `previewZoom` lets an editor host zoom the WHOLE runtime view (sprites +
    // UI) by dividing the scene camera's orthographic size, matching what the
    // host passes to its 2D overlay (default 1 = no zoom).
    void Draw(gfx::Renderer& renderer, const gfx::Camera& camera,
              float previewZoom = 1.0f);
    // Post-process FX overrides (SSAO / volumetric / SSR), applied at the start
    // of each Draw. The editor passes its toggles so play matches the editor.
    void SetPostFx(bool ssao, bool volumetric, bool ssr, float ssaoIntensity,
                   float volIntensity, float ssrIntensity);
    // Draws the data-driven UI document (UIShow / ui/*.ui.json) on top of the
    // composited frame. Call AFTER Renderer::EndScene so menus/HUD keep their
    // authored colors instead of being ACES tone-mapped with the 3D scene.
    // Forwards to uiSystem_ (UiSystem; Task 11).
    void DrawUI(gfx::Renderer& renderer);
    void Stop();

    // World ground height at a WORLD (x,z). Uses the procedural terrain world
    // when the scene's terrain component set `procedural: true`; otherwise
    // falls back to the legacy SceneTerrain heightfield (0 when neither
    // exists). This is the same value GetGroundHeight exposes to scripts.
    float GroundHeight(float x, float z);

    // --- M1: per-entity animation + world-screen HUD anchors ---------------
    // Plays a named clip (substring, case-insensitive) on a skinned entity's
    // OWN instance state (the shared SkinnedModel is untouched, so many
    // entities can run different clips from one file). Returns false when
    // the entity has no skinned model or no clip matches.
    bool PlayAnimation(ecs::Entity e, const std::string& clip, bool loop = true,
                       float crossFade = 0.2f, float speed = 1.0f);
    // Normalized [0,1] progress of the entity's override clip (0 when none,
    // 1 when a one-shot finished). Poll from on_update to chain attacks.
    float AnimationProgress(ecs::Entity e) const;
    // True while an override clip exists AND has finished (one-shots only).
    bool AnimationFinished(ecs::Entity e) const;
    // Projects a world position into the CURRENT 2D design space (the same
    // mapping on_render draws in). Returns false when the point is behind
    // the camera. Used by scripts for overhead HP bars / nameplates.
    bool WorldToScreen(const math::Vec3& world, float& outX, float& outY) const;
    // Inverse mapping for the axis-aligned ortho 2D camera (viewport pixels ->
    // world XY). Returns false for perspective cameras / before the first Draw.
    bool ScreenToWorld(const math::Vec2& screen, float& outX, float& outY) const;
    // Live viewport width in pixels (GetViewportSize; kept for convenience).
    float DesignWidth() const;
    // Spawns a floating combat-text particle anchored to a world position:
    // the runtime tracks it (rise + fade over `life` seconds) and exposes it
    // to on_render via FloatTexts(). crit scales the text and tints it.
    void SpawnFloatText(const math::Vec3& world, const std::string& text, bool crit = false,
                        float life = 1.2f, float r = 1.0f, float g = 1.0f, float b = 1.0f);
    const std::vector<HudSystem::FloatText>& FloatTexts() const { return hud_.FloatTexts(); }
    // Entity screen anchors cached during the LAST Draw: {entityKey, x, y,
    // onscreen} in design units. Scripts iterate it to draw overhead bars.
    const std::vector<HudSystem::ScreenAnchor>& ScreenAnchors() const { return hud_.ScreenAnchors(); }
    // Per-entity overhead metadata scripts can stamp when anchoring bars:
    // name + hp fraction (0..1). Set via SetEntityPlate(e, name, hpFrac).
    void SetEntityPlate(ecs::Entity e, const std::string& name, float hpFrac);
    const std::map<uint64_t, HudSystem::EntityPlate>& EntityPlates() const { return hud_.EntityPlates(); }

    bool Running() const { return running_; }
    ecs::World& World() { return world_; }
    script::GameVars& GameVars() { return scriptCtx_.gameVars; }
    // G1-3 scene-tree API: direct children / all descendants of an entity
    // (via the resolved SceneParentLink graph). O(n) per call; intended for
    // tooling, queries and tests, not per-frame hot paths. Forwarded to
    // sceneTree_ (SceneTreeSystem; Task 9).
    std::vector<ecs::Entity> GetChildren(ecs::Entity parent);
    std::vector<ecs::Entity> GetDescendants(ecs::Entity root);
    // G1-3 world-transform cache: rebuilds the parent-before-child pass from
    // the current tree (arbitrary depth, no 8-level cap). Call after any
    // transform-affecting mutation and before reads that need world matrices;
    // GameRuntime::Draw does this automatically every frame.
    void RebuildWorldTransforms();
    // World matrix from the cache (identity when unknown / no transform).
    // Prefer over LocalToWorld inside a frame after RebuildWorldTransforms().
    math::Mat4 CachedLocalToWorld(ecs::Entity e) const;
    // HUD helpers: finds a named scene entity (e.g. the hero) and reads its
    // health, plus a numeric GameVar read (0 when unset / non-numeric).
    ecs::Entity FindNamedEntity(const std::string& name);
    std::pair<float, float> EntityHealth(ecs::Entity ent) const;
    float GameVar(const std::string& name) const;
    // The bindings context scripts share (entityKinds, gameVars, input...).
    // Exposed for hosts that need to inspect script-spawned entity kinds (the
    // server's AOI replication, debug panels).
    script::ScriptContext& ScriptContext() { return scriptCtx_; }
    const script::ScriptContext& ScriptContext() const { return scriptCtx_; }
    // B1 NavGrid: wire a scene navigation grid (parsed from level.navgrid or
    // supplied by the host). Exposed both for the ScriptContext wiring (the
    // NavFindPath Lua binding) and for headless tests to inject a grid.
    void SetNavGrid(const nav::NavGrid& grid) {
        navGrid_ = grid;
        navGridValid_ = grid.Valid();
        scriptCtx_.navGrid = navGridValid_ ? &navGrid_ : nullptr;
        // NavBlock hook: scripts stamp/clear dynamic obstacle disks (towers).
        scriptCtx_.navBlock = nullptr;
        if (navGridValid_) {
            scriptCtx_.navBlock = [this](float x, float z, float r, bool walkable) {
                int cx = 0, cz = 0;
                if (!navGrid_.WorldToCell({x, z}, &cx, &cz)) return false;
                const int rc = static_cast<int>(std::ceil(r / navGrid_.CellSize()));
                for (int dz = -rc; dz <= rc; ++dz)
                    for (int dx = -rc; dx <= rc; ++dx)
                        if (dx * dx + dz * dz <= rc * rc)
                            navGrid_.SetWalkable(cx + dx, cz + dz, walkable);
                return true;
            };
        }
    }
    bool NavGridValid() const { return navGridValid_; }
    // Network commands (authoritative server): the host pushes received client
    // RPCs here; scripts drain them one by one with NetCommand().
    void PushNetCommand(uint64_t clientId, const std::string& name,
                        const std::string& argsJson) {
        netCommands_.push_back({clientId, name, argsJson});
    }
    // P1-2 debugger passthrough for the editor playtest.
    // The Lua host (the canonical debugger backend; the editor's breakpoint /
    // step UI talks to it). JS scripts route internally through the same
    // IScriptHost interface.
    script::IScriptHost* ScriptHost() { return hosts_.lua.get(); }
    script::IScriptHost* ScriptHost(const std::string& backend) {
        return hosts_.Get(backend);
    }
    // Runtime plugin manager (gameplay/system modules loaded from
    // <scriptBaseDir>/plugins). Null until Start() and after Stop().
    plugin::RuntimePluginManager* PluginManager() { return plugins_.Manager(); }
    const plugin::RuntimePluginManager* PluginManager() const { return plugins_.Manager(); }
    // Dispatches a named event to every subscribed runtime plugin (the server
    // uses this for player_join etc.). No-op when no plugins are loaded.
    bool DispatchPluginEvent(const std::string& name,
                             const std::vector<script::Value>& args = {});
    // Runs a command registered by a runtime plugin. Returns false when the
    // command is unknown or its handler raised.
    bool RunPluginCommand(const std::string& name,
                          const std::vector<script::Value>& args = {},
                          std::string* error = nullptr);
    // Instantiates a prefab (assets/prefabs/<name>.json) at `pos` into the live
    // world, attaching its script components and running on_start like a
    // scene-placed entity. Returns the new entity (invalid on failure). The
    // SpawnPrefab binding calls this; game scripts use it for dynamic content
    // (projectiles, spawned units, pickups).
    ecs::Entity SpawnPrefab(const std::string& name, const math::Vec3& pos);
    bool DebuggerPaused() const {
        return hosts_.lua && hosts_.lua->DebuggerPaused();
    }

    // G5-4-4(项2) data-driven animation state machine (.asm.json). AttachStateMachine
    // loads the asset (VFS-aware), binds each state's clip name to the entity's
    // skinned model, and TickAnimations advances it — the current state's clip
    // plays through the existing override path. SetAnimParam drives transitions.
    bool AttachStateMachine(ecs::Entity e, const std::string& path);
    void SetAnimParam(ecs::Entity e, const std::string& name, float value);

    // G5-4-4: flushes the script 2D canvas (on_render) into the renderer's 2D
    // overlay. The host MUST call this AFTER EndScene (the scene composited) so
    // the HUD keeps its authored colors instead of being tone-mapped with the
    // 3D scene. No-op when on_render produced nothing. Forwards to
    // scriptCanvas_ (ScriptCanvas; Task 10).
    void FlushCanvas(gfx::Renderer& renderer);

    // Stats for the editor profiler / debug panels.
    size_t EntityCount() const { return world_.EntityCount(); }
    size_t ScriptCount() const { return scriptRuntime_.Count(); }
    // Per-instance script list + timings (editor profiler / diagnostics).
    const ScriptRuntime& Scripts() const { return scriptRuntime_; }
    ScriptRuntime& Scripts() { return scriptRuntime_; }
    size_t BehaviorTreeCount() const { return btRuntime_.Count(); }
    size_t DrawCount() const { return drawSystem_.DrawCount(); }
    size_t PhysicsBodyCount() const { return physics_.BodyCount(); }
    physics::World& PhysicsWorld() { return *physics_.World(); }
    const physics::World& PhysicsWorld() const { return *physics_.World(); }
    double SimTime() const { return simTime_; }
    // Monotonic per-tick cache stamp (microseconds of sim time). Used by the
    // combat broadphase to rebuild at most once per tick.
    uint64_t SimStamp() const { return static_cast<uint64_t>(simTime_ * 1000000.0); }

    // Observability for tests/debug: the per-entity blackboard value the
    // behavior tree of `ent` wrote under `key` (Nil when the entity has no
    // tree or the key is unset).
    script::Value EntityBlackboardValue(const ecs::Entity& ent, const std::string& key) const;

    // Debug observability: the node path id most recently ticked by the
    // behavior tree of `ent` (bt::Context::activePath after the last tick; ""
    // when the entity has no tree or none has ticked yet). Powers the editor's
    // playtest highlight.
    std::string ActiveTreePath(const ecs::Entity& ent) const;

    // Debug observability: the mesh GameRuntime::Draw would submit for `ent`
    // given `camera` — the LOD level selected by camera distance when the
    // entity's SceneMesh carries a chain, else the single resolved mesh.
    // Invalid when `ent` has no resolved draw item (call Draw once first).
    // Forwards to drawSystem_ (DrawSystem; Task 16).
    gfx::Mesh MeshForEntity(const ecs::Entity& ent, const gfx::Camera& camera) const {
        return drawSystem_.MeshForEntity(ent, camera, world_);
    }

    // Combat (script-facing gameplay hooks). SpawnProjectile queues a fireball
    // the runtime advances and renders (statuses are applied to the hit target).
    void SpawnProjectile(const math::Vec3& pos, const math::Vec3& dir, float speed, float damage,
                         float life, ecs::Entity caster = {}, float range = 0.0f,
                         float hitRadius = 0.8f,
                         const std::vector<SkillStatus>& statuses = {},
                         const gfx::Color& color = {1.0f, 1.0f, 1.0f, 1.0f});

    // Spatial overlap queries (script-facing). Return every SceneHealth entity
    // with hp > 0 whose position lies inside the sphere / yaw-oriented box,
    // together with the position used for the test (lag-compensated when
    // rewindTicks > 0). Building block for combat gameplay lowered into Lua.
    struct HealthHit {
        ecs::Entity entity;
        math::Vec3 pos;
    };
    std::vector<HealthHit> OverlapSphere(const math::Vec3& center, float radius,
                                         uint32_t rewindTicks = 0) const;
    std::vector<HealthHit> OverlapBox(const math::Vec3& center, const math::Vec3& half,
                                      float yaw, uint32_t rewindTicks = 0) const;

    // G3-4 lag compensation (authoritative server). The runtime records every
    // fixed tick's authoritative poses into a ring buffer
    // (kLagCompHistoryTicks deep) via the lagComp_ subsystem. Spatial overlap
    // queries and hit tests can rewind to the pose a target had `rewindTicks`
    // fixed ticks ago (while querying the CURRENT entity). SetAutoLagComp lets
    // the authoritative server set a per-tick rewind from the most latent
    // active client's measured RTT; LagCompPosition queries a single entity's
    // historical pose (false when no snapshot that old exists for it). These
    // methods forward to LagCompSystem.
    static constexpr uint32_t kLagCompHistoryTicks = LagCompSystem::kHistoryTicks;
    void SetAutoLagComp(uint32_t rewindTicks) { lagComp_.SetAutoRewind(rewindTicks); }
    uint32_t AutoLagCompTicks() const { return lagComp_.AutoRewindTicks(); }
    bool LagCompPosition(ecs::Entity e, uint32_t rewindTicks, math::Vec3& out) const {
        return lagComp_.Position(e, rewindTicks, out);
    }

    // World-space particle burst (SceneParticleSystem, camera-facing
    // billboards, additive/alpha batches) — the neon_rush-quality VFX path.
    // Exposed to scripts through the EmitParticles binding.
    void EmitParticles(const gfx::EmitterConfig& cfg);

    // Status-effect observability (tests / HUD). Forwarders to StatusSystem.
    bool HasStatus(ecs::Entity ent, uint32_t id) const;
    float StatusMagnitude(ecs::Entity ent, uint32_t id) const;

    // Script-function plumbing for hosts that drive the scene from outside
    // (the server's multi-player join flow): HasScriptFunction reports whether
    // the loaded scripts define `name`; CallScriptFunction invokes it with the
    // given args (true when the call ran and succeeded). Failures are logged
    // once per function per Start, never fatal.
    bool HasScriptFunction(const std::string& name) const;
    bool CallScriptFunction(const std::string& name,
                            const std::vector<script::Value>& args);

    // Spawns an entity with CTransformBind + kind (+ optional Lua script that
    // runs on_start/on_update for it). Used by the Spawn binding's 3rd arg
    // (multi-player player controllers) and by hosts that spawn programmatic
    // entities. Returns the new entity (invalid when the world refused).
    ecs::Entity SpawnEntity(const std::string& kind, const math::Vec3& pos,
                            const std::string& scriptPath = {});

private:
    // Snapshot of the active 2D design-space mapping (captured during Draw,
    // when the host's 2D viewport is live). InputMousePos()/UI hit-tests use
    // this between renders so coordinates stay in design units even after the
    // renderer resets its 2D mapping at the end of the frame.
    float uiScale_ = 1.0f;
    math::Vec2 uiOffset_{0.0f, 0.0f};

    void AttachScripts();
    // Advances every registered animation state (override clips + state
    // machines) and the default clips of skinned entities without an override
    // (fixed-step animation; deterministic like the rest of the simulation).
    // Thin wrapper over animations_.Tick + hud_.Tick so the SystemScheduler
    // keeps a single per-frame hook (registered in InitSystemGraph).
    void TickAnimations(float dt);
    // Loads every assets/prefabs/*.json under cfg_.scriptBaseDir into the
    // PrefabSystem (no-op when the base dir is empty or the prefabs dir is
    // absent). Scene entities can then reference prefabs by name, matching how
    // packed games ship them.
void LoadPrefabs();
void LoadLocales(); // <localesDir>/*.json string tables for Loc()
// Resolves SceneEnvironment components that reference a reusable environment
// resource (`environments/*.env.json`): loads each file and folds its values
// over the component's inline fields (the resource wins). Runs once per scene
// load; missing files fall back to the inline values.
void ResolveEnvironmentResources();
    void RegisterAudioSources(); // G8-3: play SceneAudioSource components once
    std::string ReadScript(const std::string& path) const;
    std::string FullScriptPath(const std::string& path) const;
    // Resolves an asset reference (obj:/gltf:/texture path) against
    // cfg_.assetBaseDir; absolute paths and empty base pass through unchanged.
    std::string FullAssetPath(const std::string& path) const;

    ecs::World world_;
    // Physics bridge subsystem (Task 15): owns the physics::World + fixed-step
    // accumulator + G5-1 native backend, and bridges ECS rigidbody/character
    // components to/from the simulation. GameRuntime forwards
    // RegisterBodies/RegisterCharacters/SyncBodies/PhysicsWorld/BodyCount and
    // the fixed-step physics block in Tick to it.
    PhysicsBridge physics_;
    script::ScriptContext scriptCtx_; // owns the GameVars scripts + BT share
    // B1 NavGrid: the scene's data-driven navigation grid, parsed from the
    // scene's level.navgrid asset path (or set via SetNavGrid). Wired as
    // scriptCtx_.navGrid so the NavFindPath Lua binding can path-find around
    // obstacles; null when the scene has no associated grid.
    nav::NavGrid navGrid_;
    bool navGridValid_ = false;
    // Queued network commands (authoritative server); drained by NetCommand().
    struct NetCommand {
        uint64_t clientId = 0;
        std::string name;
        std::string args;
    };
    std::vector<NetCommand> netCommands_;
    // Post-process FX overrides (applied at Draw); see SetPostFx.
    bool postSsao_ = false;
    bool postVolumetric_ = false;
    bool postSsr_ = false;
    float postSsaoIntensity_ = 1.0f;
    float postVolumetricIntensity_ = 1.0f;
    float postSsrIntensity_ = 0.8f;
    // Set by Start(), consumed by the first Draw(): the renderer's auto-exposure
    // adaptation history belongs to the previous scene and must not bleed into
    // the new one (it would otherwise drift toward the new scene for seconds).
    bool resetExposureOnDraw_ = false;
    PrefabSystem prefabs_;            // prefab library loaded from <scriptBaseDir>/assets/prefabs/
    core::Localization loc_;          // string tables loaded from cfg_.localesDir
    // Dual script backends: Lua + QuickJS (ES2020). Scene scripts pick a
    // backend via the script component's `backend` field; both hosts share the
    // same bindings, RNG seed and sim clock, so one scene can mix languages.
    struct ScriptHosts {
        using HostPtr = std::unique_ptr<script::IScriptHost,
                                        std::function<void(script::IScriptHost*)>>;
        HostPtr lua;
        HostPtr js;
        // Non-owning wrapper for a registry-injected host (the module owns it).
        static HostPtr NonOwning(script::IScriptHost* h) {
            return HostPtr(h, [](script::IScriptHost*) {});
        }
        script::IScriptHost* Get(const std::string& backend) {
            return backend == "js" ? js.get() : lua.get();
        }
        const script::IScriptHost* Get(const std::string& backend) const {
            return backend == "js" ? js.get() : lua.get();
        }
        script::IScriptHost* First() { return lua.get(); }
    } hosts_;
    // True when hosts_.lua was injected from the service registry (non-owning);
    // Stop() must then skip its Shutdown — the owning module tears it down.
    bool injectedScriptHost_ = false;
    // Script subsystem (Task 13): drives scene-script loading + per-entity
    // on_start/on_update dispatch. GameRuntime forwards the public script API
    // (ScriptHost/ScriptContext/SpawnEntity/HasScriptFunction/CallScriptFunction)
    // and wires the shared scriptCtx_/hosts_ in as call parameters; it keeps
    // the script instances, load-dedup state and the input action map.
    ScriptRuntime scriptRuntime_;
    // Behavior-tree subsystem (Task 14): owns trees_ (attached BT instances).
    // GameRuntime forwards AttachAll/Tick and the public blackboard/active-path
    // observability, and wires the shared scriptCtx_/hosts_ in as call params.
    BtRuntime btRuntime_;
    // M1 HUD subsystem (world<->screen projection + floating combat texts +
    // entity screen anchors + overhead plates): owns floatTexts_/screenAnchors_/
    // plates_ and the last camera/view-projection snapshot. GameRuntime forwards
    // SpawnFloatText/SetEntityPlate/WorldToScreen etc. and refreshes it from
    // Draw each frame.
    HudSystem hud_;
    // Engine-owned fog-of-war mask: the script feeds observer sources each tick,
    // this runs the nav-grid line-of-sight test and renders the soft mask into
    // the on_render canvas (see script FogSetup/FogAddSource/FogDraw).
    FogOfWar fog_;
    // G1-3 world-transform cache (EntityKey -> world matrix), rebuilt by
    // RebuildWorldTransforms() and consumed by CachedLocalToWorld / Draw.
    // Scene-tree subsystem (SceneParentLink hierarchy + world-transform cache;
    // Task 9): GameRuntime forwards the G1-3 scene-tree API to it.
    SceneTreeSystem sceneTree_;
    // Skill-projectile subsystem (spawn/tick/draw/VFX): owns the in-flight
    // projectiles + fireball mesh; GameRuntime forwards SpawnProjectile and
    // ticks/draws it every frame.
    ProjectileSystem projectiles_;
    gfx::TrailSystem trails_; // scriptable ribbon trails (skill/projectile VFX)
    // Draw subsystem (Task 16): the render orchestration split out of
    // GameRuntime. Owns the draw list (draws_/drawKeys_/drawBatches_/batchModels_/
    // drawOrder_/drawSortKeys_) + the vegetation cache (vegCache_) and the
    // whole Draw body. GameRuntime forwards Draw/DrawCount/MeshForEntity to it and
    // wires the shared world_/cfg_/scriptCtx_/hosts_/hud_/sceneTree_/animations_/
    // projectiles_/sceneParticles_/scriptCanvas_/hiddenEntities_/uiScale_/uiOffset_
    // in as call parameters; the sprite hook + PlayAnimation skinned check forward
    // to SetSpriteFrames/SetSpriteSheet/AdvanceSprites/HasSkinned.
    // Procedural terrain world (SceneTerrain.procedural). Null for scenes that
    // use the legacy heightfield; the streamer keeps a quadtree LOD window
    // around the draw camera and owns the chunk meshes.
    std::unique_ptr<world::TerrainWorld> terrainWorld_;
    gfx::TerrainStreamer terrainStreamer_;
    gfx::Material terrainMaterial_;
    bool terrainLayersTried_ = false;
    gfx::Renderer* lastRenderer_ = nullptr;

    DrawSystem drawSystem_;
    // P1-3 tweens: Lua `Tween(ent, prop, from, to, time, easing)` calls append
    // here; TweenSystem advances them every frame and writes into the entity's
    // SceneTransform. prop: 0=pos 1=rot(euler degrees) 2=scale.
    TweenSystem tweens_;
    // Status-effect subsystem (drives every StatusComponent tick + forwards
    // per-interval ticks to Lua OnStatusTick). GameRuntime ticks it through
    // the SystemScheduler and forwards HasStatus/StatusMagnitude to it.
    StatusSystem status_;
    // Per-entity animation subsystem (M1 override clips + G5-4-4 state
    // machines; Task 12): owns the animation state that used to live on
    // DrawItem in an entityKey -> State table. GameRuntime registers states at
    // ResolveDrawItem (render path only), mirrors SceneAnimOverride into them
    // per frame, ticks them through the SystemScheduler and forwards
    // PlayAnimation/AnimationProgress/AnimationFinished/AttachStateMachine/
    // SetAnimParam to it. Draw reads poses via PoseFor.
    AnimationSystem animations_;
    PluginSystem plugins_; // runtime plugins (load/tick/stop lifecycle; Task 8)
    scene::ComponentRegistry compReg_; // built-in + data component factories
    // Script 2D canvas (on_render immediate-mode draw commands; Task 10):
    // GameRuntime wires scriptCtx_.draw2d to its Commands() during on_render
    // and forwards FlushCanvas to it after the scene is composited.
    ScriptCanvas scriptCanvas_;
    // Game UI subsystem (data-driven ui/*.ui.json documents behind the
    // replaceable IUiSystem seam; Task 11): GameRuntime wires the UI script
    // bindings (scriptCtx_.ui*) to it and forwards DrawUI + Tick input/click
    // handling. ShowUI/HideUI/UIClicked/UISet* 从运行时公共接口移除（无外部
    // 调用方），脚本直接走 scriptCtx_ 接线。
    UiSystem uiSystem_;
    std::set<uint64_t> hiddenEntities_;     // SetVisible hide list (EntityKey)
    // SetEntityHighlight glow list (EntityKey -> color + strength); rewritten
    // by scripts each frame and read by DrawSystem.
    std::map<uint64_t, script::EntityHighlight> entityHighlights_;
    std::string pendingScene_;              // ChangeScene deferred to next Tick
    std::vector<std::pair<std::string, uint64_t>> signalHandlers_; // Lua signals
    // G3-4 pose history for lag compensation: LagCompSystem owns the per-tick
    // authoritative pose ring (EntityKey -> position) + the auto-rewind state.
    // Tick records into it (lagComp_.Record) and OverlapSphere/OverlapBox
    // rewind through it (lagComp_.Position).
    LagCompSystem lagComp_;
    // Broadphase for OverlapSphere/OverlapBox: a dynamic BVH over live
    // SceneHealth entities, rebuilt once per tick (cached) and invalidated by
    // script transform/health writes. Turns the O(n) scan per query into a
    // local traversal.
    mutable CombatSpatialIndex spatial_;
    // Scene-level particle subsystem (world-space billboards + soft glow
    // sprite): GameRuntime forwards EmitParticles and ticks/draws it per frame.
    SceneParticleSystem sceneParticles_;
    GameRuntimeConfig cfg_;
    bool running_ = false;
    double simTime_ = 0.0;
    // G5-4-4(项1): dependency-graph scheduler for the per-frame component
    // sub-tasks. Registered once in InitSystemGraph() (lazily on first Start).
    ecs::SystemScheduler systems_;
    bool systemsReady_ = false;
    void InitSystemGraph();
};

} // namespace neon::scene
