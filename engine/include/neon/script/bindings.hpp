#pragma once
#include <cstdint>
#include <functional>
#include <map>
#include <set>
#include <string>
#include <vector>

#include "neon/core/json.hpp"
#include "neon/ecs/world.hpp"
#include "neon/gfx/backend.hpp"
#include "neon/gfx/color.hpp"
#include "neon/gfx/particles.hpp"
#include "neon/script/input_map.hpp"
#include "neon/math/quat.hpp"
#include "neon/math/vec3.hpp"
#include "neon/nav/nav_grid.hpp"
#include "neon/physics/physics.hpp"
#include "neon/platform/input.hpp"
#include "neon/script/gamevars.hpp"
#include "neon/script/script.hpp"

namespace neon {
namespace core {
class Localization;
}
}

namespace neon::script {

// Scripting convenience transform component. The engine's ECS has no gameplay
// components; bindings use this so scripts can spawn and move entities. The
// data-driven scene system (T2.6) maps it onto real scene data later.
struct CTransformBind {
    math::Vec3 pos{};
    math::Quat rot{}; // heading/attitude (SetRotationY writes this)
};

// Per-entity edge-glow override (SetEntityHighlight): color + strength. The
// runtime keeps a map keyed by EntityKey; DrawSystem copies the entry into the
// entity's Material::highlightColor/highlightStrength each frame.
struct EntityHighlight {
    float r = 1.0f, g = 1.0f, b = 1.0f, strength = 0.0f;
};

// Strict ordering for std::map<ecs::Entity, ...> (entities are id+generation
// pairs and do not define operator<).
struct EntityLess {
    bool operator()(const ecs::Entity& a, const ecs::Entity& b) const {
        if (a.id != b.id) return a.id < b.id;
        return a.generation < b.generation;
    }
};

// One 2D immediate-mode drawing command issued by a script's on_render()
// handler (design units: 1280x720). The runtime owns the buffer: scripts
// append via the DrawRect/DrawRectOutline/DrawText bindings and the runtime
// flushes them into the renderer's 2D overlay every frame. This is how
// data-driven 2D games (e.g. the editor-authored PvZ project) draw without
// any C++ gameplay code.
struct Draw2DCmd {
    enum class Kind : uint8_t {
        Rect,
        RectOutline,
        Text,
        Line,
        Circle,
        Triangle,
        // Filled triangle with one color per vertex (Gouraud): vertex 1 =
        // (x,y)/(r,g,b,a), vertex 2 = (x2,y2)/(r2,g2,b2,a2), vertex 3 =
        // (w,h)/(r3,g3,b3,a3). Used for soft gradients (fog of war).
        TriangleGradient,
        // Two-stop gradient quad: color 1 = (r,g,b,a), color 2 =
        // (r2,g2,b2,a2). Vertical top->bottom by default, left->right when
        // `horizontal` is set.
        RectGradient,
        // Filled rounded rectangle (radius = corner radius) / stroked variant
        // (thickness + radius). Used by HUD panels for soft cards and badges.
        RoundedRect,
        RoundedRectOutline,
        // Cropped sprite (UV sub-rect of the texture), plus geometry-clipped
        // rounded/circular sprites for champion portraits and ability icons.
        SpriteUV,
        SpriteRounded,
        SpriteCircle,
        // Circular ring arc (degrees, 0 = +X, clockwise in screen space).
        RingArc
    };
    Kind kind = Kind::Rect;
    float x = 0.0f;
    float y = 0.0f;
    float w = 0.0f;
    float h = 0.0f;
    float x2 = 0.0f; // Line end point / Circle radius
    float y2 = 0.0f;
    float r = 1.0f, g = 1.0f, b = 1.0f, a = 1.0f;
    // Per-vertex colors for TriangleGradient (vertex 2 follows x2/y2, vertex 3
    // follows w/h). Ignored by every other kind.
    float r2 = 1.0f, g2 = 1.0f, b2 = 1.0f, a2 = 1.0f;
    float r3 = 1.0f, g3 = 1.0f, b3 = 1.0f, a3 = 1.0f;
    float thickness = 1.0f;
    float radius = 0.0f; // RoundedRect / RoundedRectOutline / SpriteRounded corner radius
    float u0 = 0.0f, v0 = 0.0f, u1 = 1.0f, v1 = 1.0f; // SpriteUV / SpriteRounded / SpriteCircle UV rect
    float angle0 = 0.0f, angle1 = 360.0f; // RingArc start/end degrees
    float size = 16.0f;
    bool centerX = false;
    bool centerY = false;
    bool filled = false; // Circle: filled vs ring
    bool horizontal = false; // RectGradient: left->right instead of top->bottom
    gfx::TextureHandle texture; // sprite (DrawSprite); invalid = plain quad
    std::string text;
};

// Status effect data (script <-> engine neutral type; GameRuntime wires it into
// scene::SkillStatus). Kept scene-free so the script layer never links against
// the scene module (breaks the scene <-> script dependency cycle).
struct SkillStatusData {
    uint32_t id = 0;
    float duration = 0.0f;
    float magnitude = 0.0f;
    float tickInterval = 1.0f;
};

// The state engine bindings operate on. Created by the game/demo and passed to
// RegisterEngineBindings; each native function reaches it through the Register
// user pointer. Any member may be null/empty for hosts that do not use it:
// bindings degrade to nil/no-ops instead of crashing.
struct ScriptContext {
    ecs::World* world = nullptr;
    physics::World* physics = nullptr;
    GameVars gameVars;
    std::function<void(const std::string&)> playSfx; // optional audio sink
    // P2-2 audio: music loop / 3D positional sfx / listener / bus volume.
    // Wired by hosts that own an audio backend; null -> no-ops.
    std::function<void(const std::string&, float)> playMusic;
    std::function<void(const std::string&, const math::Vec3&)> playSfx3D;
    // World-space particle burst (engine billboard particle system �?the
    // neon_rush-quality additive VFX path). Wired by GameRuntime; null -> no-op.
    std::function<void(const gfx::EmitterConfig&)> emitParticles;
    std::function<void(const math::Vec3&, const math::Vec3&)> setAudioListener;
    std::function<void(int, float)> setBusVolume;
    // P2-4 production RPC: sends a named remote call with a JSON args payload
    // through the network layer. Wired by networked hosts; null -> Rpc no-op.
    std::function<void(const std::string&, const std::string&)> rpcCall;
    std::map<ecs::Entity, std::string, EntityLess> entityKinds; // entity -> kind name
    // Optional live input state for the InputAxis/InputKey/InputMouse bindings.
    // Null in headless hosts and unit tests -> every input query returns 0.
    platform::IInput* input = nullptr;
    // Optional localization tables (Loc(key)); null = Loc returns the key.
    const ::neon::core::Localization* loc = nullptr;
    // The entity currently being updated (set by GameRuntime before each
    // on_start/on_update call). Lets the input bindings route per-entity:
    // when inputForEntity is set and returns non-null for the current entity,
    // that input wins over `input` (multi-player: each player's script reads
    // its OWN client's input).
    ecs::Entity currentEntity;
    std::function<platform::IInput*(ecs::Entity)> inputForEntity;

    // Optional gameplay hooks registered by the scene runtime (GameRuntime).
    // When null the corresponding bindings degrade to nil/no-ops, so other
    // hosts (demo, tests) keep working without them. Entity args are the scene
    // entity handles passed into on_start/on_update.
    std::function<math::Vec3(ecs::Entity)> sceneGetPos;   // null -> CTransformBind
    std::function<void(ecs::Entity, const math::Vec3&)> sceneSetPos;
    std::function<void(ecs::Entity, float)> sceneSetYaw;  // radians, Y-up
    // Full local rotation from Euler angles (pitch around X, roll around Z,
    // yaw around Y) for slopes/tilted vehicles. Null -> no-op.
    std::function<void(ecs::Entity, float, float, float)> sceneSetEuler;
    // Points an entity's forward (local -Z, Gfx convention) along a world
    // direction with +Y up. Used to aim the camera (SetRotationY would drop the
    // downward pitch). Null -> SetLook is a no-op.
    std::function<void(ecs::Entity, const math::Vec3& dir)> sceneSetLook;
    std::function<float(ecs::Entity)> sceneGetHp;         // -1 when no health
    std::function<float(ecs::Entity)> sceneGetMaxHp;      // -1 when no health
    std::function<void(ecs::Entity, float)> sceneSetHp;
    std::function<void(const math::Vec3& pos, const math::Vec3& dir, float speed, float damage,
                       float life, ecs::Entity caster, float range, float hitRadius,
                       const std::vector<SkillStatusData>& statuses, const gfx::Color& color)>
        spawnProjectile;
    // Status-effect hooks (M2 combat core): the bindings pass numeric ids
    // directly (name -> id resolution lives in the Lua Gameplay library).
    std::function<void(ecs::Entity, uint32_t id, float duration, float magnitude, float tickInterval)>
        sceneApplyStatus;
    std::function<bool(ecs::Entity, uint32_t id)> sceneHasStatus;
    std::function<float(ecs::Entity, uint32_t id)> sceneStatusMagnitude;
    std::function<void(ecs::Entity, uint32_t id)> sceneRemoveStatus;
    // Reads an arbitrary data component (the scene's SceneData) by name into
    // `out` (JSON). Returns false when the entity lacks it. Wired by GameRuntime
    // so the script layer stays scene-free.
    std::function<bool(ecs::Entity, const std::string&, core::Json*)> entityComponent;
    // Writes/replaces an arbitrary data component (SceneData). Wired by
    // GameRuntime; null -> SetEntityComponent is a no-op.
    std::function<void(ecs::Entity, const std::string&, const core::Json&)> setEntityComponent;
    // Spatial overlap queries (script-facing): return {entity=, x=, y=, z=}
    // arrays. rewind is the lag-comp rollback tick count (0 = current pose).
    std::function<script::Value(const math::Vec3&, float, uint32_t)> overlapSphere;
    // The box is oriented by `yaw` radians around Y (bindings convert yawDeg
    // degrees -> radians).
    std::function<script::Value(const math::Vec3&, const math::Vec3&, float yaw, uint32_t)>
        overlapBox;
    // Sequence-frame sprite animation: switches an entity's sprite to play the
    // given frame list at `fps` (loop). The script host keeps the frame paths
    // as strings; GameRuntime resolves them to asset paths.
    std::function<void(ecs::Entity, const std::vector<std::string>&, float)> setSpriteFrames;
    // Spritesheet variant: switches to a horizontal atlas of `frameCount`
    // equal sub-rects played at `fps`.
    std::function<void(ecs::Entity, const std::string&, int, float)> setSpriteSheet;
    // Multi-player: a scene script calls BindPlayerToClient(player, clientId)
    // inside on_player_join(clientId) to own that entity; the server then
    // routes the client's input to it. The runtime itself leaves this null.
    std::function<void(ecs::Entity, double)> bindPlayerToClient;
    // 2D immediate-mode canvas (runtime-owned; set only while on_render runs).
    // Null in headless hosts -> draw bindings are no-ops.
    std::vector<Draw2DCmd>* draw2d = nullptr;
    // Screen pixels -> 2D design units (wired by the runtime when a renderer
    // exists; null -> raw pixel coordinates).
    std::function<math::Vec2(const math::Vec2&)> screenToUi;
    // Reads a text data file (levels/*.json etc.) from the project/pack.
    // Wired by GameRuntime; null -> ReadText returns "".
    std::function<std::string(const std::string&)> readData;
    // UI document hooks (wired by GameRuntime): a script shows a .ui.json
    // document, queries button clicks and mutates node properties. Null in
    // headless hosts -> UI bindings are no-ops.
    std::function<bool(const std::string&)> uiShow;   // path -> loaded?
    std::function<void()> uiHide;
    std::function<bool(const std::string&)> uiClicked; // button name -> clicked this frame
    std::function<void(const std::string&, const std::string&)> uiSetText;
    std::function<void(const std::string&, float)> uiSetFill;
    std::function<void(const std::string&, bool)> uiSetVisible;
    std::function<void(const std::string&, float, float, float, float)> uiSetColor;
    // Resolves a sprite path (assets/sprites/*.png) to a texture handle.
    // Wired by GameRuntime; null -> DrawSprite draws a plain quad.
    std::function<gfx::TextureHandle(const std::string&)> loadTexture;
    // B1 NavGrid pathfinding: the scene's loaded navigation grid (may be null
    // when the scene has no .navgrid.json). The NavFindPath binding reads it
    // (null -> empty path); GameRuntime loads the asset and wires it here.
    const nav::NavGrid* navGrid = nullptr;
    // Network commands delivered to scripts (authoritative server). NetCommand()
    // returns the next queued command as {client=<num>, name=<str>, args=<json>}
    // or nil. Wired by the host (server) which pushes received RPCs here.
    std::function<Value()> netNextCommand;
    // B1 NavGrid mutation: block/unblock a world-space XZ disk (dynamic
    // obstacles such as towers). GameRuntime wires it to the live grid;
    // null -> NavBlock is a no-op returning false.
    std::function<bool(float, float, float, bool)> navBlock;
    // B2 data tables: loads + validates a JSON row array against a registered
    // reflected type, returning the rows as JSON array elements. GameRuntime
    // wires this to scene::LoadDataTable; null -> LoadDataTable returns empty.
    // Kept off the script module's own #include graph so the script layer stays
    // scene-free (C13).
    std::function<std::vector<core::Json>(const std::string&, const std::string&)> loadDataTable;
    // B3 animation events: returns (and clears) the entity's animation events
    // fired since the last poll (names). GameRuntime wires it to the
    // AnimationSystem; null -> PollAnimEvents returns an empty array.
    std::function<std::vector<std::string>(ecs::Entity)> pollAnimEvents;
    // B3 BlendSpace1D: plays two clips blended by t [0,1] (locomotion) on an
    // entity's pose; returns whether both clips resolved. GameRuntime wires it
    // to the AnimationSystem; null -> AnimBlend returns false.
    std::function<bool(ecs::Entity, const std::string&, const std::string&, float)> playAnimBlend;
    // Updates the blend parameter on an entity's active blend.
    std::function<void(ecs::Entity, float)> setAnimBlendParam;
    // Tween hook (P1-3): starts a property tween on a scene entity.
    // prop: 0=pos 1=rot(euler degrees) 2=scale; easing: 0=linear 1=in 2=out
    // 3=inout. Wired by GameRuntime; null -> Tween is a no-op.
    std::function<void(ecs::Entity, int, const math::Vec3&, const math::Vec3&, float, int)>
        tweenStart;
    // Writes a text data file (saves etc.) into the project/pack data root.
    // Wired by GameRuntime; null -> WriteText is a no-op.
    std::function<bool(const std::string&, const std::string&)> writeData;
    // Finds a scene entity by name (wired by GameRuntime).
    std::function<ecs::Entity(const std::string&)> findEntity;
    // Spawns a renderable sprite entity (2D games): texture path (project-
    // relative), design-space position, display width/height (design units),
    // flips and an optional script path ("" = none) to attach as its behavior.
    // Returns the entity handle for SetPosition/SetVisible/Despawn. Wired by
    // GameRuntime; null -> SpawnSprite is a no-op returning an invalid handle.
    std::function<ecs::Entity(const std::string&, const math::Vec3&, float, float, bool, bool,
                              const std::string&)>
        spawnSprite;
    // Runtime prefab instantiation (SpawnPrefab binding): creates a prefab
    // entity (assets/prefabs/<name>.json) at `pos`, attaching its script
    // components
    // and running on_start like a scene-placed entity. Wired by GameRuntime;
    // null -> SpawnPrefab is a no-op returning an invalid handle.
    std::function<ecs::Entity(const std::string&, const math::Vec3&)> spawnPrefab;
    // Samples the scene terrain height at a WORLD (x,z). Returns the terrain's
    // world Y (heights[;] * heightScale + terrain entity pos.y), or 0 when there
    // is no terrain/heightmap. Wired by GameRuntime; null -> GetGroundHeight is
    // a no-op returning 0 (script authors fall back to a flat-ground assumption).
    std::function<float(float, float)> groundHeight;
    // Reads an entity's data-driven "zombie" component (row/delay/type) as a
    // Lua table, or nil. Wired by GameRuntime; null -> ZombieInfo returns nil.
    std::function<script::Value(ecs::Entity)> zombieInfo;
    // Entities hidden from rendering by SetVisible (runtime-owned set).
    std::set<uint64_t>* hiddenEntities = nullptr;
    // Per-entity edge-glow override (SetEntityHighlight): EntityKey -> color +
    // strength. Runtime-owned; DrawSystem reads it each frame and copies it into
    // the draw item's Material. strength <= 0 clears the highlight.
    std::map<uint64_t, EntityHighlight>* entityHighlights = nullptr;
    // Godot-style action map (runtime-owned). Null -> Action* bindings fall
    // back to legacy KeyFromName behavior; InputAxis/InputKey prefer the map.
    InputMap* inputMap = nullptr;
    // Multi-scene: ChangeScene(path) defers a runtime restart to the next Tick
    // (a script call must not destroy the Lua host mid-call). Runtime-owned.
    std::function<bool(const std::string&)> changeScene;
    // Godot-style signals: SignalConnect(name, fn) stores the captured Lua
    // function; SignalEmit(name, arg) calls every handler. Runtime-owned
    // vector of (signal name -> captured function handle).
    std::vector<std::pair<std::string, uint64_t>>* signalHandlers = nullptr;
    // Optional: attaches a Lua script to a spawned entity (Spawn's 3rd arg) so
    // dynamically created entities (multi-player player controllers) run
    // on_start/on_update like scene-placed ones. Wired by GameRuntime.
    std::function<void(ecs::Entity, const std::string&)> spawnScript;
    // Group queries (P1-1): returns the scene entities carrying the named
    // group. Wired by GameRuntime; null -> GetEntitiesInGroup returns {}.
    std::function<std::vector<ecs::Entity>(const std::string&)> entitiesInGroup;
    // --- M1 gameplay bindings (wired by GameRuntime; null = no-ops) -------
    // Plays a named clip on the entity's OWN animation instance (skinned
    // models). loop=false for one-shots (attack/death); crossFade in seconds.
    std::function<bool(ecs::Entity, const std::string&, bool, float, float)> playAnimation;
    // Progress [0,1] of the entity's override clip (-1 when none playing).
    std::function<float(ecs::Entity)> animProgress;
    // True when a one-shot override finished.
    std::function<bool(ecs::Entity)> animFinished;
    // G5-4-4(�?): data-driven animation state machine (.asm.json). attachStateMachine
    // loads + binds the asset to the entity's skinned model; setAnimParam drives
    // the transitions.
    std::function<bool(ecs::Entity, const std::string&)> attachStateMachine;
    std::function<void(ecs::Entity, const std::string&, float)> setAnimParam;
    // Projects a world position into the 2D design space (1280x720) the
    // on_render canvas draws in. Returns nil behind the camera.
    std::function<bool(const math::Vec3&, float&, float&)> worldToScreen;
    // Inverse (design point -> world XY) for the ortho 2D camera; null /
    // false -> ScreenToWorld returns nil (perspective camera, first frame).
    std::function<bool(const math::Vec2&, float&, float&)> worldFromScreen;
    // Ground-plane pick: design point -> world point on y = 0 (out.z = 0 for a
    // perspective camera; out.y = 0 for an ortho camera). Used by RTS/MOBA
    // scripts for click-to-move and skill aiming. Null -> PickGround is nil.
    std::function<bool(const math::Vec2&, math::Vec3&)> groundPick;
    // Optional plane-height variant: design point -> world point on y = planeY.
    // Null -> PickGround(x, y, planeY) falls back to groundPick (y = 0).
    std::function<bool(const math::Vec2&, math::Vec3&, float)> groundPickPlane;
    // Live UI viewport size in design units (constant-height mapping:
    // height 720, width follows the viewport aspect).
    std::function<math::Vec2()> uiViewportSize;
    // Spawns a floating combat text anchored to a world position (the runtime
    // ages it; on_render reads it via FloatTexts()).
    std::function<void(const math::Vec3&, const std::string&, bool, float, float, float, float)>
        spawnFloatText;
    // Overhead plate stamp for HUD scripts: name + hp fraction (0..1, <0
    // hides). Drawn by the game's on_render via ScreenAnchors()/EntityPlates().
    std::function<void(ecs::Entity, const std::string&, float)> setEntityPlate;
    // Uniform or per-axis scale write (death shrink, pop-in...). Wired by
    // GameRuntime; null -> SetScale is a no-op.
    std::function<void(ecs::Entity, const math::Vec3&)> setScale;
    // Screen anchors of drawn entities (design units), refreshed every Draw.
    std::function<script::Value()> screenAnchors;
    // Entity plates map {entityKey -> {name, hpFrac}} for on_render.
    std::function<script::Value()> entityPlates;
    // Active floating texts: {world={x,y,z}, text, crit, age, life}.
    std::function<script::Value()> floatTexts;

    // --- Fog of war (engine-owned visibility mask) -------------------------
    // The grid, line-of-sight test and soft mask rendering live in the engine
    // (scene::FogOfWar); scripts only supply the observer sources each frame.
    // Null hooks make every Fog* binding a safe no-op.
    std::function<void(int cols, int rows, float cell, float minX, float minZ, float seenAlpha,
                       float unseenAlpha, float r, float g, float b)>
        fogSetup;
    // Clears this frame's "currently visible" set (call once per tick).
    std::function<void()> fogBegin;
    // Marks every cell within `radius` of (x, z) visible + explored, occluded
    // by the scene nav grid's line of sight.
    std::function<void(float x, float z, float radius)> fogAddSource;
    // True when (x, z) is in a currently-visible cell.
    std::function<bool(float x, float z)> fogVisibleAt;
    // Emits the soft fog mask into the on_render 2D canvas; returns triangles.
    std::function<int()> fogDraw;

    // --- Ground decals -----------------------------------------------------
    // Spawns a flat textured quad on the ground (XZ plane) at (x, y, z) and
    // returns its entity handle, or an invalid handle when unsupported. The
    // engine's DrawSystem renders SceneDecal entities in the 3D scene (depth-
    // tested, perspective-correct), so scripts get GPU ground effects instead
    // of projecting their own polygons. setDecal updates size/alpha in place.
    // ..., size, alpha [, r, g, b, additive [, height]]: tint + additive blend
    // let scripts draw team/skill-coloured glow decals from one white texture.
    // height is the depth-projection volume (world units) the decal conforms to;
    // the renderer falls back to a flat quad when no scene depth is available.
    std::function<ecs::Entity(const std::string& texture, const math::Vec3& pos, float size,
                              float alpha, float r, float g, float b, bool additive, float height)>
        spawnDecal;
    std::function<void(ecs::Entity, float size, float alpha, float height)> setDecal;

    // --- Ribbon trails (skill/projectile VFX) ------------------------------
    // SpawnTrail(width, hr,hg,hb,ha, tr,tg,tb,ta) -> id; TrailPoint(id, x,y,z);
    // TrailEnd(id) stops emitting (existing points fade). Null hooks -> no-ops.
    std::function<uint32_t(float, float, float, float, float, float, float, float, float)>
        spawnTrail;
    std::function<void(uint32_t, const math::Vec3&)> trailPoint;
    std::function<void(uint32_t)> trailEnd;
};

// Registers Spawn/Despawn/GetPosition/SetPosition/GetVar/SetVar/Raycast/
// PlaySfx, the namespaced Json.Parse, and the input query API (InputAxis/
// InputKey/InputMouseX/InputMouseY) on `host`. Safe to call on an initialized
// host only; missing dependencies (null world/physics/audio sink/input) yield
// nil/no-ops rather than script errors.
void RegisterEngineBindings(IScriptHost& host, ScriptContext& ctx);

} // namespace neon::script

