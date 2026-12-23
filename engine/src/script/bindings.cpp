#include "neon/script/bindings.hpp"
#include "neon/script/input_map.hpp" // C7: KeyFromName single source of truth

#include <cmath>
#include <cstdint>

#include "neon/core/json.hpp"
#include "neon/core/localization.hpp"
#include "neon/scene/scene_file.hpp"

namespace neon::script {
namespace {

constexpr float kRayMaxDist = 100000.0f;

// Defined below; forward-declared so EntityComponent can convert component
// JSON into a script Value.
Value JsonToValue(const core::Json& j);
core::Json ValueToJson(const Value& v);

// Lua numbers are doubles; casting one directly to uint32_t is UB for
// negative, NaN, or >= 2^32 values. Range-check first; anything out of range
// maps to 0 (an invalid entity id).
uint32_t SafeU32FromNumber(double n) {
    if (std::isfinite(n) && n >= 0.0 && n < 4294967296.0) {
        return static_cast<uint32_t>(n);
    }
    return 0;
}

float NumberArg(IScriptHost& host, int index, float def) {
    const Value v = host.GetArg(index);
    return v.type == Value::Type::Number ? static_cast<float>(v.number) : def;
}

bool BoolArg(IScriptHost& host, int index, bool def) {
    const Value v = host.GetArg(index);
    return v.type == Value::Type::Bool ? v.boolean : def;
}

// Entity handles are small Lua tables { id = <int>, gen = <int> }.
Value EntityToValue(const ecs::Entity& e) {
    Value t = Value::Tbl();
    t.table->fields.emplace_back("id", Value::Num(static_cast<double>(e.id)));
    t.table->fields.emplace_back("gen", Value::Num(static_cast<double>(e.generation)));
    return t;
}

// Rebuilds an entity from a Lua table; an invalid entity (missing id, wrong
// type, out-of-range id, or no table at all) comes back as an all-zero,
// invalid handle.
ecs::Entity EntityFromValue(const Value& v) {
    if (v.type != Value::Type::Table || !v.table) return {};
    ecs::Entity e;
    bool hasId = false;
    for (const auto& kv : v.table->fields) {
        if (kv.second.type != Value::Type::Number) continue;
        if (kv.first == "id") {
            e.id = SafeU32FromNumber(kv.second.number);
            hasId = true;
        } else if (kv.first == "gen") {
            e.generation = SafeU32FromNumber(kv.second.number);
        }
    }
    if (!hasId || e.id == 0) return {};
    return e;
}

Value Vec3ToValue(const math::Vec3& v) {
    Value t = Value::Tbl();
    t.table->fields.emplace_back("x", Value::Num(v.x));
    t.table->fields.emplace_back("y", Value::Num(v.y));
    t.table->fields.emplace_back("z", Value::Num(v.z));
    return t;
}

// Resolves the input state a script sees: the per-entity input registered for
// the entity currently being updated (multi-player), else the shared input.
platform::IInput* InputFor(ScriptContext& ctx) {
    if (ctx.inputForEntity && ctx.currentEntity.IsValid()) {
        if (platform::IInput* perEntity = ctx.inputForEntity(ctx.currentEntity))
            return perEntity;
    }
    return ctx.input;
}

// Reads {x=,y=,z=} from a table, falling back to `def` for missing/non-numeric
// fields. Positional tables are not supported; named fields only.
math::Vec3 Vec3FromValue(const Value& v, const math::Vec3& def) {
    if (v.type != Value::Type::Table || !v.table) return def;
    math::Vec3 out = def;
    for (const auto& kv : v.table->fields) {
        if (kv.second.type != Value::Type::Number) continue;
        if (kv.first == "x") out.x = static_cast<float>(kv.second.number);
        else if (kv.first == "y") out.y = static_cast<float>(kv.second.number);
        else if (kv.first == "z") out.z = static_cast<float>(kv.second.number);
    }
    return out;
}

std::string StringArg(IScriptHost& host, int index) {
    Value v = host.GetArg(index);
    if (v.type == Value::Type::String) return v.str;
    // The Lua host reports a numeric-looking string literal ("1") as a NUMBER
    // (lua_isnumber matches numeric strings), so stringify numbers back for
    // bindings that take key names / asset paths (e.g. InputKey("1")).
    if (v.type == Value::Type::Number) {
        char buf[32];
        std::snprintf(buf, sizeof(buf), "%g", v.number);
        return std::string(buf);
    }
    return std::string();
}

Value NativeSpawn(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->world) return Value::Nil();
    const std::string kind = StringArg(host, 0);
    math::Vec3 pos = Vec3FromValue(host.GetArg(1), math::Vec3{});
    ecs::Entity e = ctx->world->Create();
    ctx->world->Add<CTransformBind>(e, CTransformBind{pos});
    ctx->entityKinds[e] = kind;
    // Optional 3rd arg: attach a Lua script to the spawned entity so it runs
    // on_start/on_update (multi-player player controllers).
    if (host.ArgCount() >= 3 && ctx->spawnScript) {
        const std::string path = StringArg(host, 2);
        if (!path.empty()) ctx->spawnScript(e, path);
    }
    return EntityToValue(e);
}

Value NativeDespawn(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->world) return Value::Nil();
    ecs::Entity e = EntityFromValue(host.GetArg(0));
    if (!e.IsValid() || !ctx->world->Alive(e)) return Value::Nil();
    ctx->world->Destroy(e);
    ctx->entityKinds.erase(e);
    return Value::Nil();
}

Value NativeGetPosition(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->world) return Value::Nil();
    ecs::Entity e = EntityFromValue(host.GetArg(0));
    if (ctx->sceneGetPos) return Vec3ToValue(ctx->sceneGetPos(e));
    const CTransformBind* t = ctx->world->Get<CTransformBind>(e);
    if (!t) return Value::Nil();
    return Vec3ToValue(t->pos);
}

Value NativeSetPosition(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->world) return Value::Nil();
    ecs::Entity e = EntityFromValue(host.GetArg(0));
    if (ctx->sceneSetPos) {
        math::Vec3 p = Vec3FromValue(host.GetArg(1), math::Vec3{});
        ctx->sceneSetPos(e, p);
        return Value::Nil();
    }
    CTransformBind* t = ctx->world->Get<CTransformBind>(e);
    if (!t) return Value::Nil();
    t->pos = Vec3FromValue(host.GetArg(1), t->pos);
    return Value::Nil();
}

Value NativeSetRotationY(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->sceneSetYaw) return Value::Nil();
    ecs::Entity e = EntityFromValue(host.GetArg(0));
    Value v = host.GetArg(1);
    if (v.type != Value::Type::Number) return Value::Nil();
    ctx->sceneSetYaw(e, static_cast<float>(v.number));
    return Value::Nil();
}

// SetRotationEuler(entity, pitch, roll, yaw): full local rotation, radians.
// Pitch rotates around local X, roll around local Z, yaw around Y; used by the
// RV to tilt with terrain while keeping its heading.
Value NativeSetRotationEuler(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->sceneSetEuler) return Value::Nil();
    ecs::Entity e = EntityFromValue(host.GetArg(0));
    ctx->sceneSetEuler(e,
                       static_cast<float>(NumberArg(host, 1, 0.0)),
                       static_cast<float>(NumberArg(host, 2, 0.0)),
                       static_cast<float>(NumberArg(host, 3, 0.0)));
    return Value::Nil();
}

// SetLook(entity, dx, dy, dz): aim an entity's forward (local -Z) along a world
// direction with +Y up. Used to aim the camera while keeping its downward pitch
// (SetRotationY would replace the rotation with yaw-only). No-op without a hook.
Value NativeSetLook(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->sceneSetLook) return Value::Nil();
    const ecs::Entity e = EntityFromValue(host.GetArg(0));
    ctx->sceneSetLook(e, {static_cast<float>(NumberArg(host, 1, 0.0)),
                          static_cast<float>(NumberArg(host, 2, 0.0)),
                          static_cast<float>(NumberArg(host, 3, 0.0))});
    return Value::Nil();
}

// NetCommand(): authoritative-server scripts drain network commands queued by
// the host (a client's RPC). Returns {client=<num>, name=<str>, args=<json>}
// or nil when the queue is empty. Client hosts leave the hook null.
Value NativeNetCommand(IScriptHost& host, void* user) {
    (void)host;
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->netNextCommand) return Value::Nil();
    return ctx->netNextCommand();
}

Value NativeGetHealth(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->sceneGetHp) return Value::Num(-1);
    ecs::Entity e = EntityFromValue(host.GetArg(0));
    return Value::Num(ctx->sceneGetHp(e));
}

Value NativeGetMaxHealth(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->sceneGetMaxHp) return Value::Num(-1);
    ecs::Entity e = EntityFromValue(host.GetArg(0));
    return Value::Num(ctx->sceneGetMaxHp(e));
}

// SetScale(entity, x, y, z) or SetScale(entity, uniform): writes the entity's
// transform scale (death shrink, spawn pop-in...).
Value NativeSetScale(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->setScale) return Value::Nil();
    const ecs::Entity e = EntityFromValue(host.GetArg(0));
    const Value& a1 = host.GetArg(1);
    if (a1.type != Value::Type::Number) return Value::Nil();
    math::Vec3 s{static_cast<float>(a1.number), static_cast<float>(a1.number),
                 static_cast<float>(a1.number)};
    const Value& a2 = host.GetArg(2);
    const Value& a3 = host.GetArg(3);
    if (a2.type == Value::Type::Number && a3.type == Value::Type::Number) {
        s.y = static_cast<float>(a2.number);
        s.z = static_cast<float>(a3.number);
    }
    ctx->setScale(e, s);
    return Value::Nil();
}

Value NativeSetHealth(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->sceneSetHp) return Value::Nil();
    ecs::Entity e = EntityFromValue(host.GetArg(0));
    Value v = host.GetArg(1);
    if (v.type != Value::Type::Number) return Value::Nil();
    ctx->sceneSetHp(e, static_cast<float>(v.number));
    return Value::Nil();
}

Value NativeSpawnProjectile(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->spawnProjectile) return Value::Nil();
    const math::Vec3 pos = Vec3FromValue(host.GetArg(0), math::Vec3{});
    const math::Vec3 dir = Vec3FromValue(host.GetArg(1), math::Vec3{0, 0, 1});
    const float speed = host.GetArg(2).type == Value::Type::Number
                            ? static_cast<float>(host.GetArg(2).number)
                            : 12.0f;
    const float damage = host.GetArg(3).type == Value::Type::Number
                             ? static_cast<float>(host.GetArg(3).number)
                             : 10.0f;
    const float life = host.GetArg(4).type == Value::Type::Number
                           ? static_cast<float>(host.GetArg(4).number)
                           : 2.0f;
    // Optional 6th arg: the caster entity (never hit by its own projectile).
    const ecs::Entity caster =
        host.ArgCount() >= 6 ? EntityFromValue(host.GetArg(5)) : ecs::Entity{};
    // Optional 7th/8th args: max travel distance (0 = life-bounded) and the
    // hit radius; both default to data-driven-safe values.
    const float range = NumberArg(host, 6, 0.0f);
    const float hitRadius = NumberArg(host, 7, 0.8f);
    // Optional 9th arg: status effects applied to the hit target, as an array
    // of {id=..., duration=..., magnitude=..., tickInterval=...} tables
    // (tickInterval optional, defaults to 1.0).
    std::vector<SkillStatusData> statuses;
    if (host.ArgCount() >= 9) {
        const Value& sArg = host.GetArg(8);
        if (sArg.type == Value::Type::Table && sArg.table) {
            for (const Value& item : sArg.table->array) {
                if (item.type != Value::Type::Table || !item.table) continue;
                SkillStatusData st;
                for (const auto& f : item.table->fields) {
                    if (f.first == "id" && f.second.type == Value::Type::Number)
                        st.id = static_cast<uint32_t>(f.second.number);
                    else if (f.first == "duration" && f.second.type == Value::Type::Number)
                        st.duration = static_cast<float>(f.second.number);
                    else if (f.first == "magnitude" && f.second.type == Value::Type::Number)
                        st.magnitude = static_cast<float>(f.second.number);
                    else if (f.first == "tickInterval" && f.second.type == Value::Type::Number)
                        st.tickInterval = static_cast<float>(f.second.number);
                }
                if (st.id != 0) statuses.push_back(std::move(st));
            }
        }
    }
    // Optional 10th arg: the fireball tint as a {r,g,b,a} table (defaults to
    // white). Lets skills/attacks read as distinct projectiles.
    gfx::Color color{1.0f, 1.0f, 1.0f, 1.0f};
    if (host.ArgCount() >= 10) {
        const Value& cArg = host.GetArg(9);
        if (cArg.type == Value::Type::Table && cArg.table) {
            for (const auto& f : cArg.table->fields) {
                if (f.second.type != Value::Type::Number) continue;
                if (f.first == "r") color.r = static_cast<float>(f.second.number);
                else if (f.first == "g") color.g = static_cast<float>(f.second.number);
                else if (f.first == "b") color.b = static_cast<float>(f.second.number);
                else if (f.first == "a") color.a = static_cast<float>(f.second.number);
            }
        }
    }
    ctx->spawnProjectile(pos, dir, speed, damage, life, caster, range, hitRadius, statuses, color);
    return Value::Nil();
}

// Status effects (M2 combat core): ApplyStatus(ent, id, 3, 2[, interval])
// applies 3s of effect id dealing 2 damage/tick; HasStatus/StatusMagnitude/
// RemoveStatus query and remove by id. Name -> id resolution lives in the Lua
// Gameplay library, not here.
Value NativeApplyStatus(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->sceneApplyStatus) return Value::Nil();
    const ecs::Entity e = EntityFromValue(host.GetArg(0));
    const uint32_t id = static_cast<uint32_t>(host.GetArg(1).number);
    const float duration =
        host.GetArg(2).type == Value::Type::Number ? static_cast<float>(host.GetArg(2).number) : 0.0f;
    const float magnitude =
        host.GetArg(3).type == Value::Type::Number ? static_cast<float>(host.GetArg(3).number) : 0.0f;
    const float tickInterval = NumberArg(host, 4, 1.0f);
    if (id == 0 || duration <= 0.0f) return Value::Nil();
    ctx->sceneApplyStatus(e, id, duration, magnitude, tickInterval);
    return Value::Nil();
}

Value NativeHasStatus(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->sceneHasStatus) return Value::Num(0);
    const ecs::Entity e = EntityFromValue(host.GetArg(0));
    const uint32_t id = static_cast<uint32_t>(host.GetArg(1).number);
    return Value::Bool(id != 0 && ctx->sceneHasStatus(e, id));
}

Value NativeStatusMagnitude(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->sceneStatusMagnitude) return Value::Num(0);
    const ecs::Entity e = EntityFromValue(host.GetArg(0));
    const uint32_t id = static_cast<uint32_t>(host.GetArg(1).number);
    return Value::Num(id != 0 ? ctx->sceneStatusMagnitude(e, id) : 0.0);
}

Value NativeRemoveStatus(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->sceneRemoveStatus) return Value::Nil();
    const ecs::Entity e = EntityFromValue(host.GetArg(0));
    const uint32_t id = static_cast<uint32_t>(host.GetArg(1).number);
    if (id != 0) ctx->sceneRemoveStatus(e, id);
    return Value::Nil();
}

// OverlapSphere(center{x,y,z}, radius [, rewind]) -> array of {entity=, x=, y=,
// z=} for every live SceneHealth entity inside the sphere. rewind is the
// lag-comp rollback tick count (0 = current pose).
Value NativeOverlapSphere(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->overlapSphere) return Value::Nil();
    const math::Vec3 center = Vec3FromValue(host.GetArg(0), math::Vec3{});
    const float radius = host.GetArg(1).type == Value::Type::Number
                             ? static_cast<float>(host.GetArg(1).number) : 1.0f;
    const uint32_t rewind = host.ArgCount() >= 3 && host.GetArg(2).type == Value::Type::Number
                                ? SafeU32FromNumber(host.GetArg(2).number) : 0u;
    return ctx->overlapSphere(center, radius, rewind);
}

// OverlapBox(center{x,y,z}, half{x,y,z}, yawDeg [, rewind]) -> array of
// {entity=, x=, y=, z=}. yawDeg rotates the box around Y (converted to radians
// here); rewind is the lag-comp rollback tick count.
Value NativeOverlapBox(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->overlapBox) return Value::Nil();
    const math::Vec3 center = Vec3FromValue(host.GetArg(0), math::Vec3{});
    const math::Vec3 half = Vec3FromValue(host.GetArg(1), math::Vec3{1, 1, 1});
    const float yaw =
        host.GetArg(2).type == Value::Type::Number
            ? static_cast<float>(host.GetArg(2).number) * math::kDegToRad
            : 0.0f;
    const uint32_t rewind = host.ArgCount() >= 4 && host.GetArg(3).type == Value::Type::Number
                                ? SafeU32FromNumber(host.GetArg(3).number) : 0u;
    return ctx->overlapBox(center, half, yaw, rewind);
}

Value NativeInputMouseDown(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->input) return Value::Bool(false);
    platform::IInput* in = InputFor(*ctx);
    if (!in) return Value::Bool(false);
    const std::string b = StringArg(host, 0);
    const int idx = b == "right" ? 1 : b == "middle" ? 2 : 0;
    return Value::Bool(in->MouseDown(static_cast<platform::MouseButton>(idx)));
}

Value NativeInputMousePressed(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->input) return Value::Bool(false);
    platform::IInput* in = InputFor(*ctx);
    if (!in) return Value::Bool(false);
    const std::string b = StringArg(host, 0);
    const int idx = b == "right" ? 1 : b == "middle" ? 2 : 0;
    return Value::Bool(in->MousePressed(static_cast<platform::MouseButton>(idx)));
}

// BindPlayerToClient(entity, clientId): multi-player ownership �?the server
// routes that client's MsgInput to the bound entity's script. No-op when the
// host did not wire the hook (single-player runtimes).
Value NativeBindPlayerToClient(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->bindPlayerToClient) return Value::Nil();
    const ecs::Entity e = EntityFromValue(host.GetArg(0));
    const Value v = host.GetArg(1);
    if (v.type != Value::Type::Number) return Value::Nil();
    ctx->bindPlayerToClient(e, v.number);
    return Value::Nil();
}

// --- 2D immediate-mode canvas (data-driven 2D games) -----------------------
// Design units are 1280x720; DrawRect/DrawRectOutline/DrawText append to the
// runtime's 2D buffer and are flushed by GameRuntime::Draw every frame.

Value NativeDrawRect(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->draw2d) return Value::Nil();
    auto num = [&](int i, float def) {
        return host.GetArg(i).type == Value::Type::Number
                   ? static_cast<float>(host.GetArg(i).number)
                   : def;
    };
    Draw2DCmd c;
    c.kind = Draw2DCmd::Kind::Rect;
    c.x = num(0, 0.0f);
    c.y = num(1, 0.0f);
    c.w = num(2, 10.0f);
    c.h = num(3, 10.0f);
    c.r = num(4, 1.0f);
    c.g = num(5, 1.0f);
    c.b = num(6, 1.0f);
    c.a = num(7, 1.0f);
    ctx->draw2d->push_back(std::move(c));
    return Value::Nil();
}

// DrawRectGradient(x,y,w,h, r1,g1,b1,a1, r2,g2,b2,a2 [, horizontal]):
// two-stop gradient quad (top->bottom by default, left->right when the
// optional 13th argument is true). Used for glass HUD panels and progress bars.
Value NativeDrawRectGradient(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->draw2d) return Value::Nil();
    auto num = [&](int i, float def) {
        return host.GetArg(i).type == Value::Type::Number
                   ? static_cast<float>(host.GetArg(i).number)
                   : def;
    };
    Draw2DCmd c;
    c.kind = Draw2DCmd::Kind::RectGradient;
    c.x = num(0, 0.0f);
    c.y = num(1, 0.0f);
    c.w = num(2, 10.0f);
    c.h = num(3, 10.0f);
    c.r = num(4, 1.0f); c.g = num(5, 1.0f); c.b = num(6, 1.0f); c.a = num(7, 1.0f);
    c.r2 = num(8, 1.0f); c.g2 = num(9, 1.0f); c.b2 = num(10, 1.0f); c.a2 = num(11, 1.0f);
    c.horizontal = host.GetArg(12).type == Value::Type::Bool &&
                   host.GetArg(12).boolean;
    ctx->draw2d->push_back(std::move(c));
    return Value::Nil();
}

// DrawRoundedRect(x,y,w,h,radius, r,g,b,a): filled rounded rectangle.
Value NativeDrawRoundedRect(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->draw2d) return Value::Nil();
    auto num = [&](int i, float def) {
        return host.GetArg(i).type == Value::Type::Number
                   ? static_cast<float>(host.GetArg(i).number)
                   : def;
    };
    Draw2DCmd c;
    c.kind = Draw2DCmd::Kind::RoundedRect;
    c.x = num(0, 0.0f);
    c.y = num(1, 0.0f);
    c.w = num(2, 10.0f);
    c.h = num(3, 10.0f);
    c.radius = num(4, 0.0f);
    c.r = num(5, 1.0f); c.g = num(6, 1.0f); c.b = num(7, 1.0f); c.a = num(8, 1.0f);
    ctx->draw2d->push_back(std::move(c));
    return Value::Nil();
}

// DrawRoundedRectOutline(x,y,w,h,radius,thickness, r,g,b,a): rounded stroke.
Value NativeDrawRoundedRectOutline(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->draw2d) return Value::Nil();
    auto num = [&](int i, float def) {
        return host.GetArg(i).type == Value::Type::Number
                   ? static_cast<float>(host.GetArg(i).number)
                   : def;
    };
    Draw2DCmd c;
    c.kind = Draw2DCmd::Kind::RoundedRectOutline;
    c.x = num(0, 0.0f);
    c.y = num(1, 0.0f);
    c.w = num(2, 10.0f);
    c.h = num(3, 10.0f);
    c.radius = num(4, 0.0f);
    c.thickness = num(5, 1.0f);
    c.r = num(6, 1.0f); c.g = num(7, 1.0f); c.b = num(8, 1.0f); c.a = num(9, 1.0f);
    ctx->draw2d->push_back(std::move(c));
    return Value::Nil();
}

// DrawSprite(path, x, y, w, h): textured quad. The runtime resolves `path`
// against the project/pack asset root (assets/sprites/*.png). When the
// texture cannot be loaded the command still draws a plain quad with the
// caller's tint (default white).
Value NativeDrawSprite(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->draw2d) return Value::Nil();
    auto num = [&](int i, float def) {
        return host.GetArg(i).type == Value::Type::Number
                   ? static_cast<float>(host.GetArg(i).number)
                   : def;
    };
    Draw2DCmd c;
    c.kind = Draw2DCmd::Kind::Rect;
    const std::string path = StringArg(host, 0);
    if (ctx->loadTexture) c.texture = ctx->loadTexture(path);
    c.x = num(1, 0.0f);
    c.y = num(2, 0.0f);
    c.w = num(3, 64.0f);
    c.h = num(4, 64.0f);
    c.r = num(5, 1.0f);
    c.g = num(6, 1.0f);
    c.b = num(7, 1.0f);
    c.a = num(8, 1.0f);
    ctx->draw2d->push_back(std::move(c));
    return Value::Nil();
}

// DrawSpriteUV(path, x,y,w,h, u0,v0,u1,v1, r,g,b,a): cropped textured quad
// (UVs are normalized with v growing downward from the image's top row).
Value NativeDrawSpriteUV(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->draw2d) return Value::Nil();
    auto num = [&](int i, float def) {
        return host.GetArg(i).type == Value::Type::Number
                   ? static_cast<float>(host.GetArg(i).number)
                   : def;
    };
    Draw2DCmd c;
    c.kind = Draw2DCmd::Kind::SpriteUV;
    const std::string path = StringArg(host, 0);
    if (ctx->loadTexture) c.texture = ctx->loadTexture(path);
    c.x = num(1, 0.0f); c.y = num(2, 0.0f);
    c.w = num(3, 16.0f); c.h = num(4, 16.0f);
    c.u0 = num(5, 0.0f); c.v0 = num(6, 0.0f);
    c.u1 = num(7, 1.0f); c.v1 = num(8, 1.0f);
    c.r = num(9, 1.0f); c.g = num(10, 1.0f); c.b = num(11, 1.0f); c.a = num(12, 1.0f);
    ctx->draw2d->push_back(std::move(c));
    return Value::Nil();
}

// DrawSpriteRounded(path, x,y,w,h, radius, r,g,b,a): rounded-rect clipped sprite.
Value NativeDrawSpriteRounded(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->draw2d) return Value::Nil();
    auto num = [&](int i, float def) {
        return host.GetArg(i).type == Value::Type::Number
                   ? static_cast<float>(host.GetArg(i).number)
                   : def;
    };
    Draw2DCmd c;
    c.kind = Draw2DCmd::Kind::SpriteRounded;
    const std::string path = StringArg(host, 0);
    if (ctx->loadTexture) c.texture = ctx->loadTexture(path);
    c.x = num(1, 0.0f); c.y = num(2, 0.0f);
    c.w = num(3, 16.0f); c.h = num(4, 16.0f);
    c.radius = num(5, 4.0f);
    c.r = num(6, 1.0f); c.g = num(7, 1.0f); c.b = num(8, 1.0f); c.a = num(9, 1.0f);
    ctx->draw2d->push_back(std::move(c));
    return Value::Nil();
}

// DrawSpriteCircle(path, x,y,w,h, r,g,b,a): circular-clipped sprite (portrait).
Value NativeDrawSpriteCircle(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->draw2d) return Value::Nil();
    auto num = [&](int i, float def) {
        return host.GetArg(i).type == Value::Type::Number
                   ? static_cast<float>(host.GetArg(i).number)
                   : def;
    };
    Draw2DCmd c;
    c.kind = Draw2DCmd::Kind::SpriteCircle;
    const std::string path = StringArg(host, 0);
    if (ctx->loadTexture) c.texture = ctx->loadTexture(path);
    c.x = num(1, 0.0f); c.y = num(2, 0.0f);
    c.w = num(3, 16.0f); c.h = num(4, 16.0f);
    c.r = num(5, 1.0f); c.g = num(6, 1.0f); c.b = num(7, 1.0f); c.a = num(8, 1.0f);
    ctx->draw2d->push_back(std::move(c));
    return Value::Nil();
}

// DrawRingArc(cx,cy,radius,thickness,startDeg,endDeg, r,g,b,a): ring arc.
Value NativeDrawRingArc(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->draw2d) return Value::Nil();
    auto num = [&](int i, float def) {
        return host.GetArg(i).type == Value::Type::Number
                   ? static_cast<float>(host.GetArg(i).number)
                   : def;
    };
    Draw2DCmd c;
    c.kind = Draw2DCmd::Kind::RingArc;
    c.x = num(0, 0.0f); c.y = num(1, 0.0f);
    c.w = num(2, 10.0f);
    c.thickness = num(3, 2.0f);
    c.angle0 = num(4, 0.0f);
    c.angle1 = num(5, 360.0f);
    c.r = num(6, 1.0f); c.g = num(7, 1.0f); c.b = num(8, 1.0f); c.a = num(9, 1.0f);
    ctx->draw2d->push_back(std::move(c));
    return Value::Nil();
}

// DrawLine(x0,y0,x1,y1,thickness, r,g,b,a): crisp 2D line (design units).
Value NativeDrawLine(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->draw2d) return Value::Nil();
    auto num = [&](int i, float def) {
        return host.GetArg(i).type == Value::Type::Number
                   ? static_cast<float>(host.GetArg(i).number)
                   : def;
    };
    Draw2DCmd c;
    c.kind = Draw2DCmd::Kind::Line;
    c.x = num(0, 0.0f);  c.y = num(1, 0.0f);
    c.x2 = num(2, 0.0f); c.y2 = num(3, 0.0f);
    c.thickness = num(4, 2.0f);
    c.r = num(5, 1.0f); c.g = num(6, 1.0f); c.b = num(7, 1.0f); c.a = num(8, 1.0f);
    ctx->draw2d->push_back(std::move(c));
    return Value::Nil();
}

// DrawCircle(cx,cy,radius, thickness, r,g,b,a [, filled]): ring by default.
Value NativeDrawCircle(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->draw2d) return Value::Nil();
    auto num = [&](int i, float def) {
        return host.GetArg(i).type == Value::Type::Number
                   ? static_cast<float>(host.GetArg(i).number)
                   : def;
    };
    Draw2DCmd c;
    c.kind = Draw2DCmd::Kind::Circle;
    c.x = num(0, 0.0f); c.y = num(1, 0.0f); c.w = num(2, 0.0f);
    c.thickness = num(3, 2.0f);
    c.r = num(4, 1.0f); c.g = num(5, 1.0f); c.b = num(6, 1.0f); c.a = num(7, 1.0f);
    c.filled = host.GetArg(8).type == Value::Type::Bool ? host.GetArg(8).boolean : false;
    ctx->draw2d->push_back(std::move(c));
    return Value::Nil();
}

// DrawTri(ax,ay,bx,by,cx,cy, r,g,b,a): filled triangle (design units).
Value NativeDrawTri(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->draw2d) return Value::Nil();
    auto num = [&](int i, float def) {
        return host.GetArg(i).type == Value::Type::Number
                   ? static_cast<float>(host.GetArg(i).number)
                   : def;
    };
    Draw2DCmd c;
    c.kind = Draw2DCmd::Kind::Triangle;
    c.x = num(0, 0.0f);  c.y = num(1, 0.0f);
    c.x2 = num(2, 0.0f); c.y2 = num(3, 0.0f);
    c.w = num(4, 0.0f);  c.h = num(5, 0.0f);
    c.r = num(6, 1.0f); c.g = num(7, 1.0f); c.b = num(8, 1.0f); c.a = num(9, 1.0f);
    ctx->draw2d->push_back(std::move(c));
    return Value::Nil();
}

// DrawTriGradient(ax,ay,bx,by,cx,cy, r1,g1,b1,a1, r2,g2,b2,a2, r3,g3,b3,a3):
// filled triangle with one color per vertex (Gouraud). Soft gradient overlays.
Value NativeDrawTriGradient(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->draw2d) return Value::Nil();
    auto num = [&](int i, float def) {
        return host.GetArg(i).type == Value::Type::Number
                   ? static_cast<float>(host.GetArg(i).number)
                   : def;
    };
    Draw2DCmd c;
    c.kind = Draw2DCmd::Kind::TriangleGradient;
    c.x = num(0, 0.0f);  c.y = num(1, 0.0f);
    c.x2 = num(2, 0.0f); c.y2 = num(3, 0.0f);
    c.w = num(4, 0.0f);  c.h = num(5, 0.0f);
    c.r = num(6, 1.0f);  c.g = num(7, 1.0f);  c.b = num(8, 1.0f);  c.a = num(9, 1.0f);
    c.r2 = num(10, 1.0f); c.g2 = num(11, 1.0f); c.b2 = num(12, 1.0f); c.a2 = num(13, 1.0f);
    c.r3 = num(14, 1.0f); c.g3 = num(15, 1.0f); c.b3 = num(16, 1.0f); c.a3 = num(17, 1.0f);
    ctx->draw2d->push_back(std::move(c));
    return Value::Nil();
}

// SetSpriteFrames(entity, { "assets/.../0.png", "1.png", ... }, fps): switches
// the entity's sprite to a sequence-frame animation. Empty list restores the
// static texture. No-op without a setSpriteFrames hook (e.g. the demo host).
Value NativeSetSpriteFrames(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->setSpriteFrames) return Value::Nil();
    const ecs::Entity e = EntityFromValue(host.GetArg(0));
    if (!e.IsValid()) return Value::Nil();
    std::vector<std::string> frames;
    const Value& list = host.GetArg(1);
    if (list.type == Value::Type::Table && list.table) {
        frames.reserve(list.table->array.size());
        for (const Value& f : list.table->array)
            if (f.type == Value::Type::String && !f.str.empty()) frames.push_back(f.str);
    }
    const Value& fpsArg = host.GetArg(2);
    const float fps =
        fpsArg.type == Value::Type::Number ? static_cast<float>(fpsArg.number) : 0.0f;
    ctx->setSpriteFrames(e, std::move(frames), fps);
    return Value::Nil();
}

// SetSpriteSheet(entity, "assets/.../walk.sheet.png", frameCount, fps): switches
// the entity's sprite to a horizontal spritesheet atlas animation.
Value NativeSetSpriteSheet(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->setSpriteSheet) return Value::Nil();
    const ecs::Entity e = EntityFromValue(host.GetArg(0));
    if (!e.IsValid()) return Value::Nil();
    const std::string sheet = StringArg(host, 1);
    int count = 0;
    float fps = 8.0f;
    const Value& c = host.GetArg(2);
    if (c.type == Value::Type::Number) count = static_cast<int>(c.number);
    const Value& f = host.GetArg(3);
    if (f.type == Value::Type::Number) fps = static_cast<float>(f.number);
    if (sheet.empty() || count <= 0) return Value::Nil();
    ctx->setSpriteSheet(e, sheet, count, fps);
    return Value::Nil();
}

Value NativeDrawRectOutline(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->draw2d) return Value::Nil();
    auto num = [&](int i, float def) {
        return host.GetArg(i).type == Value::Type::Number
                   ? static_cast<float>(host.GetArg(i).number)
                   : def;
    };
    Draw2DCmd c;
    c.kind = Draw2DCmd::Kind::RectOutline;
    c.x = num(0, 0.0f);
    c.y = num(1, 0.0f);
    c.w = num(2, 10.0f);
    c.h = num(3, 10.0f);
    c.thickness = num(4, 1.0f);
    c.r = num(5, 1.0f);
    c.g = num(6, 1.0f);
    c.b = num(7, 1.0f);
    c.a = num(8, 1.0f);
    ctx->draw2d->push_back(std::move(c));
    return Value::Nil();
}

Value NativeDrawText(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->draw2d) return Value::Nil();
    auto num = [&](int i, float def) {
        return host.GetArg(i).type == Value::Type::Number
                   ? static_cast<float>(host.GetArg(i).number)
                   : def;
    };
    Draw2DCmd c;
    c.kind = Draw2DCmd::Kind::Text;
    c.text = StringArg(host, 0);
    c.x = num(1, 0.0f);
    c.y = num(2, 0.0f);
    c.size = num(3, 16.0f);
    c.r = num(4, 1.0f);
    c.g = num(5, 1.0f);
    c.b = num(6, 1.0f);
    c.a = num(7, 1.0f);
    c.centerX = host.GetArg(8).type == Value::Type::Bool && host.GetArg(8).boolean;
    c.centerY = host.GetArg(9).type == Value::Type::Bool && host.GetArg(9).boolean;
    ctx->draw2d->push_back(std::move(c));
    return Value::Nil();
}

// ReadText(path): loads a text file from the project/pack (levels/*.json etc.),
// returns "" when missing. Lets data-driven games ship level/config JSON next
// to their scripts.
Value NativeReadText(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->readData) return Value::Str("");
    return Value::Str(ctx->readData(StringArg(host, 0)));
}

// UIShow(path): loads and shows a UI document (.ui.json, project-relative).
// Returns 1 when the document loaded, 0 otherwise.
Value NativeUIShow(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->uiShow) return Value::Num(0);
    return Value::Bool(ctx->uiShow(StringArg(host, 0)));
}

// UIHide(): hides the currently shown UI document (if any).
Value NativeUIHide(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (ctx && ctx->uiHide) ctx->uiHide();
    return Value::Nil();
}

// UIClicked(name): 1 when the named button was clicked since the last frame.
Value NativeUIClicked(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->uiClicked) return Value::Num(0);
    return Value::Bool(ctx->uiClicked(StringArg(host, 0)));
}

// UISetText(name, text) / UISetFill(name, 0..1) / UISetVisible(name, bool):
// mutate a node by name (no-op when the node is missing).
Value NativeUISetText(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (ctx && ctx->uiSetText) ctx->uiSetText(StringArg(host, 0), StringArg(host, 1));
    return Value::Nil();
}

Value NativeUISetFill(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (ctx && ctx->uiSetFill) {
        const Value v = host.GetArg(1);
        ctx->uiSetFill(StringArg(host, 0), v.type == Value::Type::Number ? v.number : 0.0);
    }
    return Value::Nil();
}

Value NativeUISetVisible(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (ctx && ctx->uiSetVisible) {
        const Value v = host.GetArg(1);
        ctx->uiSetVisible(StringArg(host, 0),
                          v.type == Value::Type::Bool ? v.boolean : v.number != 0.0);
    }
    return Value::Nil();
}

// UISetColor(name, r, g, b[, a]): tint a node (label text / panel / bar fill).
Value NativeUISetColor(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (ctx && ctx->uiSetColor) {
        const float r = static_cast<float>(NumberArg(host, 1, 1.0));
        const float g = static_cast<float>(NumberArg(host, 2, 1.0));
        const float b = static_cast<float>(NumberArg(host, 3, 1.0));
        const float a = static_cast<float>(NumberArg(host, 4, 1.0));
        ctx->uiSetColor(StringArg(host, 0), r, g, b, a);
    }
    return Value::Nil();
}

// Loc(key): localized string for the active language (fallback chain active ->
// default -> key). Returns the key itself when no tables are loaded.
Value NativeLoc(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    const std::string key = StringArg(host, 0);
    if (!ctx || !ctx->loc) return Value::Str(key);
    return Value::Str(ctx->loc->Get(key));
}

// WriteText(path, content): saves a text file into the project/pack data root
// (saves, editor exports). Returns 1 on success / 0 on failure.
Value NativeWriteText(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->writeData) return Value::Num(0);
    const std::string path = StringArg(host, 0);
    const std::string content = StringArg(host, 1);
    return Value::Bool(ctx->writeData(path, content));
}

// FindNamedEntity(name) -> entity handle (invalid handle when not found).
Value NativeFindNamedEntity(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->findEntity) return Value::Nil();
    const ecs::Entity e = ctx->findEntity(StringArg(host, 0));
    return e.IsValid() ? EntityToValue(e) : Value::Nil();
}

// EntityKey(entity) -> stable numeric key (id<<32 | generation), the same key
// network snapshots use. Multi-player scenes use it to tell a connected client
// which replicated entity it owns (GameVar "netControlKey").
Value NativeEntityKey(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->world) return Value::Num(0);
    const ecs::Entity e = EntityFromValue(host.GetArg(0));
    if (!e.IsValid() || !ctx->world->Alive(e)) return Value::Num(0);
    const uint64_t key = (static_cast<uint64_t>(e.id) << 32) |
                         static_cast<uint64_t>(e.generation);
    return Value::Num(static_cast<double>(key));
}

// SpawnSprite(texture, x, y, width, height, flipX, flipY): creates a
// renderable sprite entity (2D games) and returns its handle. The runtime
// renders it through the normal scene pass, so editing and playtesting share
// one content pipeline. width/height are design units (1 world unit = 1 design
// pixel in the 2D view).
Value NativeSpawnSprite(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->spawnSprite) return Value::Nil();
    const std::string tex = StringArg(host, 0);
    const math::Vec3 pos = Vec3FromValue(host.GetArg(1), math::Vec3{});
    auto num = [&host](int idx, float def) {
        const Value v = host.GetArg(idx);
        return v.type == Value::Type::Number ? static_cast<float>(v.number) : def;
    };
    const float w = num(2, 1.0f);
    const float h = num(3, 1.0f);
    auto asBool = [&host](int idx) {
        const Value v = host.GetArg(idx);
        return v.type == Value::Type::Bool ? v.boolean : v.number != 0.0;
    };
    const bool flipX = asBool(4);
    const bool flipY = asBool(5);
    const std::string script = host.ArgCount() >= 8 ? StringArg(host, 7) : "";
    return EntityToValue(ctx->spawnSprite(tex, pos, w, h, flipX, flipY, script));
}

// SpawnPrefab(name, pos): instantiates assets/prefabs/<name>.json at runtime
// (the
// prefab's script components attach and on_start fires immediately). Returns
// the entity handle or nil.
// EmitParticles(table): one world-space particle burst from the engine's
// pooled billboard system (additive glow quads, size/color-over-life, the
// same path neon_rush effects use). Table keys, all optional:
//   pos {x,y,z}            burst origin (default 0,0,0)
//   count N                particle count (default 20)
//   vel {x,y,z}            base velocity added to every particle
//   speedMin/speedMax      random radial speed range (default 1..3)
//   lifeMin/lifeMax        seconds (default 0.4..0.9)
//   sizeStart/sizeEnd      world-space billboard size over life (0.5 -> 0.05)
//   color {r,g,b,a}        start color (default white)
//   colorEnd {r,g,b,a}     end color (default white -> alpha 0)
//   gravity                y acceleration (default 0)
//   additive               true = additive blend (default true)
//   shape                  "point"|"sphere"|"hemisphere"|"cone"|"ring"|"disc"
//   radius / thickness     spawn volume size (default 0.25 / 0.06)
//   coneAngle              cone half angle in degrees (default 40)
//   dir {x,y,z}            cone/ring/disc axis (default 0,1,0)
//   spread                 velocity cone half angle in degrees (0 = isotropic)
//   drag                   per-second velocity damping (default 0)
//   rot / rotSpeed         per-particle roll start + spin (radians, rad/s)
//   uvCols/uvRows/uvFps    flipbook atlas (uvFps 0 = static)
//   uvLoop / uvRandomStart / uvFlipY   atlas playback flags
//   sizeEase / alphaEase   lifetime curve exponents (1 = linear)
//   fadeIn                 0..1 fraction of life fading in
//   ground / collideGround / bounce / dieOnGround   ground interaction
//   emissive               HDR multiplier for the particle colour
Value NativeEmitParticles(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->emitParticles) return Value::Nil();
    const Value& a0 = host.GetArg(0);
    if (a0.type != Value::Type::Table || !a0.table) return Value::Nil();

    auto find = [&](const char* key) -> const Value* {
        for (const auto& f : a0.table->fields)
            if (f.first == key) return &f.second;
        return nullptr;
    };
    auto str = [&](const char* key, const char* def) -> std::string {
        const Value* v = find(key);
        return (v && v->type == Value::Type::String) ? v->str : std::string(def);
    };
    auto num = [&](const char* key, float def) {
        const Value* v = find(key);
        return (v && v->type == Value::Type::Number) ? static_cast<float>(v->number) : def;
    };
    auto vec3 = [&](const char* key, float dx, float dy, float dz) {
        math::Vec3 out{dx, dy, dz};
        const Value* v = find(key);
        if (v && v->type == Value::Type::Table && v->table) {
            for (const auto& f : v->table->fields) {
                if (f.second.type != Value::Type::Number) continue;
                const float n = static_cast<float>(f.second.number);
                if (f.first == "x") out.x = n;
                else if (f.first == "y") out.y = n;
                else if (f.first == "z") out.z = n;
            }
        }
        return out;
    };
    auto color = [&](const char* key, float dr, float dg, float db, float da) {
        gfx::Color c{dr, dg, db, da};
        const Value* v = find(key);
        if (v && v->type == Value::Type::Table && v->table) {
            for (const auto& f : v->table->fields) {
                if (f.second.type != Value::Type::Number) continue;
                const float n = static_cast<float>(f.second.number);
                if (f.first == "r") c.r = n;
                else if (f.first == "g") c.g = n;
                else if (f.first == "b") c.b = n;
                else if (f.first == "a") c.a = n;
            }
        }
        return c;
    };

    gfx::EmitterConfig cfg;
    cfg.count = static_cast<uint32_t>(std::max(0.0f, num("count", 20)));
    cfg.position = vec3("pos", 0.0f, 0.0f, 0.0f);
    cfg.baseVelocity = vec3("vel", 0.0f, 0.0f, 0.0f);
    cfg.speedMin = num("speedMin", 1.0f);
    cfg.speedMax = num("speedMax", 3.0f);
    cfg.lifeMin = num("lifeMin", 0.4f);
    cfg.lifeMax = num("lifeMax", 0.9f);
    cfg.sizeStart = num("sizeStart", 0.5f);
    cfg.sizeEnd = num("sizeEnd", 0.05f);
    cfg.colorStart = color("color", 1.0f, 1.0f, 1.0f, 1.0f);
    cfg.colorEnd = color("colorEnd", 1.0f, 1.0f, 1.0f, 0.0f);
    cfg.gravity = num("gravity", 0.0f);
    if (const Value* ad = find("additive"))
        cfg.additive = !(ad->type == Value::Type::Bool && !ad->boolean);
    // Spawn volume + motion (defaults reproduce the legacy sphere burst).
    if (const Value* s = find("shape"); s && s->type == Value::Type::String) {
        const std::string& n = s->str;
        if (n == "point") cfg.shape = gfx::EmitterShape::Point;
        else if (n == "hemisphere") cfg.shape = gfx::EmitterShape::Hemisphere;
        else if (n == "cone") cfg.shape = gfx::EmitterShape::Cone;
        else if (n == "ring") cfg.shape = gfx::EmitterShape::Ring;
        else if (n == "disc") cfg.shape = gfx::EmitterShape::Disc;
        else cfg.shape = gfx::EmitterShape::Sphere;
    }
    cfg.shapeRadius = num("radius", cfg.shapeRadius);
    cfg.ringThickness = num("thickness", cfg.ringThickness);
    cfg.coneAngleDeg = num("coneAngle", cfg.coneAngleDeg);
    cfg.direction = vec3("dir", cfg.direction.x, cfg.direction.y, cfg.direction.z);
    cfg.spreadDeg = num("spread", 0.0f);
    cfg.drag = num("drag", 0.0f);
    cfg.rotStartMin = num("rot", 0.0f);
    cfg.rotStartMax = num("rotMax", cfg.rotStartMin);
    cfg.rotSpeedMin = num("rotSpeed", 0.0f);
    cfg.rotSpeedMax = num("rotSpeedMax", cfg.rotSpeedMin);
    const float uvCols = num("uvCols", 1.0f);
    const float uvRows = num("uvRows", 1.0f);
    cfg.uvCols = static_cast<uint32_t>(std::max(1.0f, uvCols));
    cfg.uvRows = static_cast<uint32_t>(std::max(1.0f, uvRows));
    cfg.uvFps = num("uvFps", 0.0f);
    if (const Value* v = find("uvLoop"))
        cfg.uvLoop = !(v->type == Value::Type::Bool && !v->boolean);
    if (const Value* v = find("uvRandomStart"))
        cfg.uvRandomStart = !(v->type == Value::Type::Bool && !v->boolean);
    if (const Value* v = find("uvFlipY"))
        cfg.uvFlipY = (v->type == Value::Type::Bool && v->boolean);
    cfg.sizeEase = num("sizeEase", 1.0f);
    cfg.alphaEase = num("alphaEase", 1.0f);
    cfg.fadeIn = num("fadeIn", 0.0f);
    cfg.groundY = num("ground", 0.0f);
    if (const Value* v = find("collideGround"))
        cfg.collideGround = (v->type == Value::Type::Bool && v->boolean);
    cfg.bounce = num("bounce", 0.0f);
    if (const Value* v = find("dieOnGround"))
        cfg.dieOnGround = (v->type == Value::Type::Bool && v->boolean);
    cfg.emissive = num("emissive", 1.0f);
    // Per-emitter sprite (project-relative path); empty = scene default glow.
    cfg.texture = str("texture", "");
    ctx->emitParticles(cfg);
    return Value::Nil();
}

Value NativeSpawnPrefab(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->spawnPrefab) return Value::Nil();
    const std::string name = StringArg(host, 0);
    const math::Vec3 pos = Vec3FromValue(host.GetArg(1), math::Vec3{});
    if (name.empty()) return Value::Nil();
    return EntityToValue(ctx->spawnPrefab(name, pos));
}

// GetGroundHeight(x, z): samples the scene terrain's world Y at (x,z). Falls
// back to 0 when no terrain/heightmap exists so flat-ground scripts keep
// working unchanged.
Value NativeGetGroundHeight(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->groundHeight) return Value::Num(0.0);
    const float x = static_cast<float>(host.GetArg(0).number);
    const float z = static_cast<float>(host.GetArg(1).number);
    return Value::Num(ctx->groundHeight(x, z));
}

// --- M1 gameplay bindings ----------------------------------------------------

// PlayAnimation(entity, clip, loop=true, crossFade=0.2, speed=1): plays a
// named clip (substring match) on the entity's own animation instance.
Value NativePlayAnimation(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->playAnimation) return Value::Bool(false);
    const ecs::Entity e = EntityFromValue(host.GetArg(0));
    const std::string clip = StringArg(host, 1);
    auto asBool = [&host](int idx, bool def) {
        if (host.ArgCount() <= static_cast<size_t>(idx)) return def;
        const Value v = host.GetArg(idx);
        return v.type == Value::Type::Bool ? v.boolean : v.number != 0.0;
    };
    auto num = [&host](int idx, float def) {
        if (host.ArgCount() <= static_cast<size_t>(idx)) return def;
        const Value v = host.GetArg(idx);
        return v.type == Value::Type::Number ? static_cast<float>(v.number) : def;
    };
    return Value::Bool(ctx->playAnimation(e, clip, asBool(2, true), num(3, 0.2f),
                                          num(4, 1.0f)));
}

// AnimationProgress(entity) -> [0..1] of the override clip (-1 when none).
Value NativeAnimProgress(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->animProgress) return Value::Num(-1.0);
    return Value::Num(ctx->animProgress(EntityFromValue(host.GetArg(0))));
}

// AnimationFinished(entity) -> true when a one-shot override clip completed.
Value NativeAnimFinished(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->animFinished) return Value::Bool(false);
    return Value::Bool(ctx->animFinished(EntityFromValue(host.GetArg(0))));
}

// AttachStateMachine(entity, path) -> bool (loaded + bound to the skinned model).
Value NativeAttachStateMachine(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->attachStateMachine) return Value::Bool(false);
    const ecs::Entity e = EntityFromValue(host.GetArg(0));
    const std::string path = StringArg(host, 1);
    return Value::Bool(ctx->attachStateMachine(e, path));
}

// SetAnimParam(entity, name, value) �?drives the state machine's transitions.
Value NativeSetAnimParam(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->setAnimParam) return Value::Bool(false);
    const ecs::Entity e = EntityFromValue(host.GetArg(0));
    const std::string name = StringArg(host, 1);
    float value = 0.0f;
    if (host.ArgCount() > 2) {
        const Value v = host.GetArg(2);
        if (v.type == Value::Type::Number) value = static_cast<float>(v.number);
    }
    ctx->setAnimParam(e, name, value);
    return Value::Bool(true);
}

// WorldToScreen(x, y, z) -> {x=, y=} design coords or nil (behind camera).
Value NativeWorldToScreen(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->worldToScreen) return Value::Nil();
    // Accepts either a table {x=,y=,z=} or three numbers x, y, z.
    math::Vec3 w;
    const Value& a0 = host.GetArg(0);
    if (a0.type == Value::Type::Table) {
        w = Vec3FromValue(a0, math::Vec3{});
    } else if (host.ArgCount() >= 3) {
        w = {static_cast<float>(a0.number),
             static_cast<float>(host.GetArg(1).number),
             static_cast<float>(host.GetArg(2).number)};
    }
    float sx = 0.0f, sy = 0.0f;
    if (!ctx->worldToScreen(w, sx, sy)) return Value::Nil();
    Value t = Value::Tbl();
    t.table->fields.emplace_back("x", Value::Num(sx));
    t.table->fields.emplace_back("y", Value::Num(sy));
    return t;
}

// ScreenToWorld(x, y) or ScreenToWorld({x=,y=}) -> world {x=, y=} or nil
// (perspective camera / before the first render). Design coords in, world XY
// out - the inverse of WorldToScreen for the ortho 2D camera.
Value NativeScreenToWorld(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->worldFromScreen) return Value::Nil();
    math::Vec2 d{0.0f, 0.0f};
    const Value& a0 = host.GetArg(0);
    if (a0.type == Value::Type::Table && a0.table) {
        for (const auto& kv : a0.table->fields) {
            if (kv.second.type != Value::Type::Number) continue;
            if (kv.first == "x") d.x = static_cast<float>(kv.second.number);
            else if (kv.first == "y") d.y = static_cast<float>(kv.second.number);
        }
    } else if (host.ArgCount() >= 2) {
        d = {static_cast<float>(a0.number), static_cast<float>(host.GetArg(1).number)};
    }
    float wx = 0.0f, wy = 0.0f;
    if (!ctx->worldFromScreen(d, wx, wy)) return Value::Nil();
    Value t = Value::Tbl();
    t.table->fields.emplace_back("x", Value::Num(wx));
    t.table->fields.emplace_back("y", Value::Num(wy));
    return t;
}

// PickGround(x, y) -> {x=, y=, z=} | nil: casts the screen ray onto the ground
// plane (y = 0) using the live camera. The generic, camera-correct replacement
// for the hand-rolled analytic groundPick() in project MOBA/RTS scripts.
Value NativePickGround(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->groundPick) return Value::Nil();
    auto num = [&](int i, float def) {
        return host.GetArg(i).type == Value::Type::Number
                   ? static_cast<float>(host.GetArg(i).number)
                   : def;
    };
    math::Vec2 d{num(0, 0.0f), num(1, 0.0f)};
    const Value& a0 = host.GetArg(0);
    if (a0.type == Value::Type::Table && a0.table) {
        for (const auto& kv : a0.table->fields) {
            if (kv.second.type != Value::Type::Number) continue;
            if (kv.first == "x") d.x = static_cast<float>(kv.second.number);
            else if (kv.first == "y") d.y = static_cast<float>(kv.second.number);
        }
    }
    math::Vec3 w{};
    const Value& a2 = host.GetArg(2);
    if (a2.type == Value::Type::Number && ctx->groundPickPlane) {
        if (!ctx->groundPickPlane(d, w, static_cast<float>(a2.number))) return Value::Nil();
    } else if (ctx->groundPick) {
        if (!ctx->groundPick(d, w)) return Value::Nil();
    } else {
        return Value::Nil();
    }
    Value t = Value::Tbl();
    t.table->fields.emplace_back("x", Value::Num(w.x));
    t.table->fields.emplace_back("y", Value::Num(w.y));
    t.table->fields.emplace_back("z", Value::Num(w.z));
    return t;
}

// Projects a ground point (y slightly above 0 to sit on the floor) into design
// space. Shared by the ground-drawing bindings below.
bool ProjectGroundPoint(ScriptContext* ctx, float x, float z, float& sx, float& sy,
                        float y = 0.05f) {
    if (!ctx->worldToScreen) return false;
    return ctx->worldToScreen(math::Vec3{x, y, z}, sx, sy);
}

// DrawGroundDisc(cx, cz, radius, r,g,b,a [, segments=32]): filled, perspective-
// correct ground disc for AoE telegraphs / attack ranges.
Value NativeDrawGroundDisc(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->draw2d || !ctx->worldToScreen) return Value::Nil();
    auto num = [&](int i, float def) {
        return host.GetArg(i).type == Value::Type::Number
                   ? static_cast<float>(host.GetArg(i).number)
                   : def;
    };
    const float cx = num(0, 0.0f), cz = num(1, 0.0f), radius = num(2, 1.0f);
    const float r = num(3, 1.0f), g = num(4, 1.0f), b = num(5, 1.0f), a = num(6, 1.0f);
    int seg = static_cast<int>(num(7, 32.0f));
    if (seg < 3) seg = 3;
    if (seg > 128) seg = 128;
    const float planeY = num(8, 0.05f);
    float cxs = 0.0f, cys = 0.0f;
    if (!ProjectGroundPoint(ctx, cx, cz, cxs, cys, planeY)) return Value::Nil();
    float px = 0.0f, py = 0.0f;
    bool havePrev = ProjectGroundPoint(ctx, cx + radius, cz, px, py, planeY);
    for (int k = 1; k <= seg; ++k) {
        const float ang = static_cast<float>(k) / seg * 6.28318530718f;
        float qx = 0.0f, qy = 0.0f;
        const bool ok = ProjectGroundPoint(ctx, cx + std::cos(ang) * radius,
                                           cz + std::sin(ang) * radius, qx, qy, planeY);
        if (havePrev && ok) {
            Draw2DCmd c;
            c.kind = Draw2DCmd::Kind::Triangle;
            c.x = cxs;  c.y = cys;
            c.x2 = px;  c.y2 = py;
            c.w = qx;   c.h = qy;
            c.r = r; c.g = g; c.b = b; c.a = a;
            ctx->draw2d->push_back(std::move(c));
        }
        px = qx; py = qy;
        havePrev = ok;
    }
    return Value::Nil();
}

// DrawGroundRing(cx, cz, radius, thickness, r,g,b,a [, segments=48]): ground
// circle outline (perspective-correct).
Value NativeDrawGroundRing(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->draw2d || !ctx->worldToScreen) return Value::Nil();
    auto num = [&](int i, float def) {
        return host.GetArg(i).type == Value::Type::Number
                   ? static_cast<float>(host.GetArg(i).number)
                   : def;
    };
    const float cx = num(0, 0.0f), cz = num(1, 0.0f), radius = num(2, 1.0f);
    const float thickness = num(3, 2.0f);
    const float r = num(4, 1.0f), g = num(5, 1.0f), b = num(6, 1.0f), a = num(7, 1.0f);
    int seg = static_cast<int>(num(8, 48.0f));
    if (seg < 3) seg = 3;
    if (seg > 160) seg = 160;
    const float planeY = num(9, 0.05f);
    float px = 0.0f, py = 0.0f;
    bool havePrev = ProjectGroundPoint(ctx, cx + radius, cz, px, py, planeY);
    for (int k = 1; k <= seg; ++k) {
        const float ang = static_cast<float>(k) / seg * 6.28318530718f;
        float qx = 0.0f, qy = 0.0f;
        const bool ok = ProjectGroundPoint(ctx, cx + std::cos(ang) * radius,
                                           cz + std::sin(ang) * radius, qx, qy, planeY);
        if (havePrev && ok) {
            Draw2DCmd c;
            c.kind = Draw2DCmd::Kind::Line;
            c.x = px;  c.y = py;
            c.x2 = qx; c.y2 = qy;
            c.thickness = thickness;
            c.r = r; c.g = g; c.b = b; c.a = a;
            ctx->draw2d->push_back(std::move(c));
        }
        px = qx; py = qy;
        havePrev = ok;
    }
    return Value::Nil();
}

// DrawGroundLine(x0, z0, x1, z1, thickness, r,g,b,a [, segments=16]): ground
// line/path indicator (perspective-correct, follows the floor).
Value NativeDrawGroundLine(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->draw2d || !ctx->worldToScreen) return Value::Nil();
    auto num = [&](int i, float def) {
        return host.GetArg(i).type == Value::Type::Number
                   ? static_cast<float>(host.GetArg(i).number)
                   : def;
    };
    const float x0 = num(0, 0.0f), z0 = num(1, 0.0f), x1 = num(2, 0.0f), z1 = num(3, 0.0f);
    const float thickness = num(4, 2.0f);
    const float r = num(5, 1.0f), g = num(6, 1.0f), b = num(7, 1.0f), a = num(8, 1.0f);
    int seg = static_cast<int>(num(9, 16.0f));
    if (seg < 1) seg = 1;
    if (seg > 64) seg = 64;
    const float planeY = num(10, 0.05f);
    float px = 0.0f, py = 0.0f;
    bool havePrev = ProjectGroundPoint(ctx, x0, z0, px, py, planeY);
    for (int k = 1; k <= seg; ++k) {
        const float t = static_cast<float>(k) / seg;
        float qx = 0.0f, qy = 0.0f;
        const bool ok = ProjectGroundPoint(ctx, x0 + (x1 - x0) * t, z0 + (z1 - z0) * t,
                                           qx, qy, planeY);
        if (havePrev && ok) {
            Draw2DCmd c;
            c.kind = Draw2DCmd::Kind::Line;
            c.x = px;  c.y = py;
            c.x2 = qx; c.y2 = qy;
            c.thickness = thickness;
            c.r = r; c.g = g; c.b = b; c.a = a;
            ctx->draw2d->push_back(std::move(c));
        }
        px = qx; py = qy;
        havePrev = ok;
    }
    return Value::Nil();
}

// --- Fog of war bindings ---------------------------------------------------
Value NativeSpawnDecal(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->spawnDecal) return Value::Nil();
    const std::string texture = StringArg(host, 0);
    if (texture.empty()) return Value::Nil();
    auto num = [&](int i, float def) {
        return host.GetArg(i).type == Value::Type::Number
                   ? static_cast<float>(host.GetArg(i).number)
                   : def;
    };
    // SpawnDecal(texture, {x,y,z}, size, alpha) or (texture, x, y, z, size, alpha).
    math::Vec3 pos{};
    int sizeIdx = 2, alphaIdx = 3;
    const Value& a1 = host.GetArg(1);
    if (a1.type == Value::Type::Table) {
        pos = Vec3FromValue(a1, math::Vec3{});
    } else if (host.ArgCount() >= 6) {
        pos = {num(1, 0.0f), num(2, 0.0f), num(3, 0.0f)};
        sizeIdx = 4;
        alphaIdx = 5;
    }
    // Optional trailing tint/blend: ..., alpha [, r, g, b, additive]
    const float r = num(alphaIdx + 1, 1.0f);
    const float g = num(alphaIdx + 2, 1.0f);
    const float b = num(alphaIdx + 3, 1.0f);
    const Value& av = host.GetArg(alphaIdx + 4);
    const bool additive = av.type == Value::Type::Bool ? av.boolean : av.number != 0.0;
    // Optional trailing height: the depth-projection volume the decal conforms
    // to (0 -> a flat quad, engine default otherwise).
    const float height = num(alphaIdx + 5, 2.0f);
    const ecs::Entity e = ctx->spawnDecal(texture, pos, num(sizeIdx, 2.0f), num(alphaIdx, 1.0f),
                                          r, g, b, additive, height);
    return e.IsValid() ? EntityToValue(e) : Value::Nil();
}

Value NativeSetDecal(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->setDecal) return Value::Nil();
    const ecs::Entity e = EntityFromValue(host.GetArg(0));
    if (!e.IsValid()) return Value::Nil();
    // SetDecal(ent, size, alpha [, height]); height <= 0 keeps the current one.
    ctx->setDecal(e, NumberArg(host, 1, 0.0f), NumberArg(host, 2, 1.0f),
                  NumberArg(host, 3, 0.0f));
    return Value::Nil();
}

// SpawnTrail(width, hr,hg,hb,ha, tr,tg,tb,ta) -> id (>0). Ribbon trail VFX.
Value NativeSpawnTrail(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->spawnTrail) return Value::Num(0);
    auto num = [&](int i, float def) {
        return host.GetArg(i).type == Value::Type::Number
                   ? static_cast<float>(host.GetArg(i).number)
                   : def;
    };
    const uint32_t id = ctx->spawnTrail(num(0, 0.4f), num(1, 1), num(2, 1), num(3, 1), num(4, 1),
                                        num(5, 1), num(6, 1), num(7, 1), num(8, 0));
    return Value::Num(static_cast<double>(id));
}

// TrailPoint(id, x,y,z) or TrailPoint(id, {x,y,z}).
Value NativeTrailPoint(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->trailPoint) return Value::Nil();
    auto num = [&](int i, float def) {
        return host.GetArg(i).type == Value::Type::Number
                   ? static_cast<float>(host.GetArg(i).number)
                   : def;
    };
    const uint32_t id = static_cast<uint32_t>(NumberArg(host, 0, 0.0));
    math::Vec3 p;
    if (host.GetArg(1).type == Value::Type::Table) {
        p = Vec3FromValue(host.GetArg(1), math::Vec3{});
    } else {
        p = {num(1, 0), num(2, 0), num(3, 0)};
    }
    ctx->trailPoint(id, p);
    return Value::Nil();
}

// TrailEnd(id): stop emitting; existing points fade out.
Value NativeTrailEnd(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->trailEnd) return Value::Nil();
    ctx->trailEnd(static_cast<uint32_t>(NumberArg(host, 0, 0.0)));
    return Value::Nil();
}

Value NativeFogSetup(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->fogSetup) return Value::Nil();
    auto num = [&](int i, float def) {
        return host.GetArg(i).type == Value::Type::Number
                   ? static_cast<float>(host.GetArg(i).number)
                   : def;
    };
    ctx->fogSetup(static_cast<int>(num(3, 0.0f)), static_cast<int>(num(4, 0.0f)),
                  num(0, 8.0f), num(1, 0.0f), num(2, 0.0f), num(5, 0.5f), num(6, 0.95f),
                  num(7, 0.02f), num(8, 0.02f), num(9, 0.05f));
    return Value::Nil();
}

Value NativeFogBegin(IScriptHost& host, void* user) {
    (void)host;
    auto* ctx = static_cast<ScriptContext*>(user);
    if (ctx && ctx->fogBegin) ctx->fogBegin();
    return Value::Nil();
}

Value NativeFogAddSource(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->fogAddSource) return Value::Nil();
    auto num = [&](int i, float def) {
        return host.GetArg(i).type == Value::Type::Number
                   ? static_cast<float>(host.GetArg(i).number)
                   : def;
    };
    ctx->fogAddSource(num(0, 0.0f), num(1, 0.0f), num(2, 0.0f));
    return Value::Nil();
}

Value NativeFogVisibleAt(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->fogVisibleAt) return Value::Bool(false);
    auto num = [&](int i, float def) {
        return host.GetArg(i).type == Value::Type::Number
                   ? static_cast<float>(host.GetArg(i).number)
                   : def;
    };
    return Value::Bool(ctx->fogVisibleAt(num(0, 0.0f), num(1, 0.0f)));
}

Value NativeFogDraw(IScriptHost& host, void* user) {
    (void)host;
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->fogDraw) return Value::Num(0.0);
    return Value::Num(static_cast<double>(ctx->fogDraw()));
}

// GetViewportSize() -> {w=, h=} in design units. Constant-height mapping:
// h is always 720; w follows the live viewport aspect (adaptive UI).
Value NativeGetViewportSize(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    Value t = Value::Tbl();
    if (ctx && ctx->uiViewportSize) {
        const math::Vec2 v = ctx->uiViewportSize();
        t.table->fields.emplace_back("w", Value::Num(v.x));
        t.table->fields.emplace_back("h", Value::Num(v.y));
    } else {
        t.table->fields.emplace_back("w", Value::Num(1280.0));
        t.table->fields.emplace_back("h", Value::Num(720.0));
    }
    return t;
}

// SpawnFloatText(x, y, z, text, crit=false, life=1.2) or
// SpawnFloatText({x=,y=,z=}, text, ...): floating combat text.
Value NativeSpawnFloatText(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->spawnFloatText) return Value::Nil();
    const Value& a0 = host.GetArg(0);
    math::Vec3 w;
    int textIdx = 1;
    if (a0.type == Value::Type::Table) {
        w = Vec3FromValue(a0, math::Vec3{});
    } else if (host.ArgCount() >= 4) {
        w = {static_cast<float>(a0.number),
             static_cast<float>(host.GetArg(1).number),
             static_cast<float>(host.GetArg(2).number)};
        textIdx = 3;
    } else {
        return Value::Nil();
    }
    const std::string text = StringArg(host, textIdx);
    auto asBool = [&host](int idx, bool def) {
        if (host.ArgCount() <= static_cast<size_t>(idx)) return def;
        const Value v = host.GetArg(idx);
        return v.type == Value::Type::Bool ? v.boolean : v.number != 0.0;
    };
    auto num = [&host](int idx, float def) {
        if (host.ArgCount() <= static_cast<size_t>(idx)) return def;
        const Value v = host.GetArg(idx);
        return v.type == Value::Type::Number ? static_cast<float>(v.number) : def;
    };
    ctx->spawnFloatText(w, text, asBool(textIdx + 1, false), num(textIdx + 2, 1.2f),
                        num(textIdx + 3, 1.0f), num(textIdx + 4, 1.0f), num(textIdx + 5, 1.0f));
    return Value::Nil();
}

// SetEntityPlate(entity, name, hpFrac): stamps overhead-bar metadata.
Value NativeSetEntityPlate(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->setEntityPlate) return Value::Nil();
    const ecs::Entity e = EntityFromValue(host.GetArg(0));
    ctx->setEntityPlate(e, StringArg(host, 1),
                        host.GetArg(2).type == Value::Type::Number
                            ? static_cast<float>(host.GetArg(2).number)
                            : -1.0f);
    return Value::Nil();
}

// ScreenAnchors() -> array of {entity={id=,gen=}, x=, y=, onscreen=, world=}.
Value NativeScreenAnchors(IScriptHost& host, void* user) {
    (void)host;
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->screenAnchors) return Value::Tbl(); // empty array
    return ctx->screenAnchors();
}

// EntityPlates() -> map entityKey -> {name=, hp=}.
Value NativeEntityPlates(IScriptHost& host, void* user) {
    (void)host;
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->entityPlates) return Value::Tbl();
    return ctx->entityPlates();
}

// FloatTexts() -> array of {world=, text=, crit=, age=, life=}.
Value NativeFloatTexts(IScriptHost& host, void* user) {
    (void)host;
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->floatTexts) return Value::Tbl();
    return ctx->floatTexts();
}

// ZombieInfo(entity) -> {row=, delay=, type=, ...} or nil. The zombie
// component is now a generic data component stored in SceneData (readable via
// EntityComponent); this legacy binding reads the same data for older scripts.
Value NativeZombieInfo(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->world) return Value::Nil();
    const ecs::Entity e = EntityFromValue(host.GetArg(0));
    if (!e.IsValid() || !ctx->world->Alive(e)) return Value::Nil();
    // Legacy hook first (hosts that still wire SceneZombie), then the generic
    // SceneData path so data-only zombie components work everywhere.
    if (ctx->zombieInfo) {
        const Value v = ctx->zombieInfo(e);
        if (v.type != Value::Type::Nil) return v;
    }
    if (ctx->entityComponent) {
        core::Json data;
        if (ctx->entityComponent(e, "zombie", &data)) return JsonToValue(data);
    }
    return Value::Nil();
}

// EntityComponent(entity, name) -> component JSON as a table, or nil. Reads a
// scene component that has no registered factory (plugin/game-data components
// like "inventory" or "plant") from the entity's generic SceneData.
Value NativeEntityComponent(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->world) return Value::Nil();
    const ecs::Entity e = EntityFromValue(host.GetArg(0));
    const std::string name = StringArg(host, 1);
    if (!e.IsValid() || !ctx->world->Alive(e) || name.empty()) return Value::Nil();
    if (ctx->entityComponent) {
        core::Json data;
        if (ctx->entityComponent(e, name, &data)) return JsonToValue(data);
    }
    return Value::Nil();
}

// SetEntityComponent(entity, name, value): writes/replaces a custom component
// on a runtime entity (spawned via Spawn/SpawnSprite) so its script can read
// it with EntityComponent - the same data contract scene-placed entities get
// from their JSON components.
Value NativeSetEntityComponent(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->world) return Value::Nil();
    const ecs::Entity e = EntityFromValue(host.GetArg(0));
    const std::string name = StringArg(host, 1);
    if (!e.IsValid() || !ctx->world->Alive(e) || name.empty()) return Value::Nil();
    if (!ctx->setEntityComponent) return Value::Nil();
    const core::Json data = ValueToJson(host.GetArg(2));
    ctx->setEntityComponent(e, name, data);
    return Value::Nil();
}

// EntityComponentField(entity, name, field) -> field value, or nil. The
// reflection-driven (C7) counterpart of EntityComponent: reads a SINGLE field
// of an arbitrary data component instead of the whole JSON, so scripts touch
// one property without re-serializing the rest in Lua. Field names come from
// the component's reflection schema (ComponentSchema / kFields).
Value NativeEntityComponentField(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->world) return Value::Nil();
    const ecs::Entity e = EntityFromValue(host.GetArg(0));
    const std::string comp = StringArg(host, 1);
    const std::string field = StringArg(host, 2);
    if (!e.IsValid() || !ctx->world->Alive(e) || comp.empty() || field.empty())
        return Value::Nil();
    if (!ctx->entityComponent) return Value::Nil();
    core::Json data;
    if (!ctx->entityComponent(e, comp, &data)) return Value::Nil();
    const core::Json* v = data.Get(field);
    return v ? JsonToValue(*v) : Value::Nil();
}

// SetEntityComponentField(entity, name, field, value): writes ONE field of an
// arbitrary data component, preserving the component's other fields. Reads the
// current component JSON first (so unrelated fields survive), replaces `field`,
// then writes it back through the same hook as SetEntityComponent.
Value NativeSetEntityComponentField(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->world) return Value::Nil();
    const ecs::Entity e = EntityFromValue(host.GetArg(0));
    const std::string comp = StringArg(host, 1);
    const std::string field = StringArg(host, 2);
    if (!e.IsValid() || !ctx->world->Alive(e) || comp.empty() || field.empty())
        return Value::Nil();
    if (!ctx->setEntityComponent) return Value::Nil();
    core::Json data;
    if (!ctx->entityComponent || !ctx->entityComponent(e, comp, &data))
        data.type_ = core::Json::Type::Object; // start from just this field
    data.object_[field] = ValueToJson(host.GetArg(3));
    ctx->setEntityComponent(e, comp, data);
    return Value::Nil();
}

// SetEnvironmentField(field, value): writes one field of the scene's
// SceneEnvironment component (sky gradient / fog / ambient). Scripts drive the
// day-night sky through this without having to know which entity owns the
// component (the runtime creates it from the scene's top-level `environment`).
Value NativeSetEnvironmentField(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->world) return Value::Nil();
    const std::string field = StringArg(host, 0);
    const Value v = host.GetArg(1);
    auto readColor = [](const Value& val, gfx::Color& out) {
        if (val.type != Value::Type::Table) return false;
        for (const auto& kv : val.table->fields) {
            if (kv.second.type != Value::Type::Number) continue;
            const float n = static_cast<float>(kv.second.number);
            if (kv.first == "r") out.r = n;
            else if (kv.first == "g") out.g = n;
            else if (kv.first == "b") out.b = n;
            else if (kv.first == "a") out.a = n;
        }
        return true;
    };
    const bool isNumber = (v.type == Value::Type::Number);
    const float num = isNumber ? static_cast<float>(v.number) : 0.0f;
    bool found = false;
    ctx->world->ViewAll<scene::SceneEnvironment>().ForEach(
        [&](ecs::Entity, scene::SceneEnvironment& env) {
            found = true;
            if (field == "skyTop") readColor(v, env.skyTop);
            else if (field == "skyHorizon") readColor(v, env.skyHorizon);
            else if (field == "fogColor") readColor(v, env.fogColor);
            else if (field == "ambientColor") readColor(v, env.ambientColor);
            else if (field == "ambientStrength" && isNumber) env.ambientStrength = num;
            else if (field == "fogNear" && isNumber) env.fogNear = num;
            else if (field == "fogFar" && isNumber) env.fogFar = num;
            else if (field == "exposure" && isNumber) env.exposure = num;
        });
    return Value::Bool(found);
}

// SetVisible(entity, true|false): hides/shows an entity in the runtime's
// render pass (dead mobs, spawn markers, toggled props). Works on any entity
// with a mesh; the world state itself is untouched.
Value NativeSetVisible(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->hiddenEntities) return Value::Nil();
    const ecs::Entity e = EntityFromValue(host.GetArg(0));
    if (!e.IsValid()) return Value::Nil();
    const uint64_t key =
        (static_cast<uint64_t>(e.id) << 32) | static_cast<uint64_t>(e.generation);
    const Value v = host.GetArg(1);
    const bool visible = v.type == Value::Type::Bool ? v.boolean : v.number != 0.0;
    if (visible)
        ctx->hiddenEntities->erase(key);
    else
        ctx->hiddenEntities->insert(key);
    return Value::Nil();
}

// SetEntityHighlight(entity, r, g, b, strength): per-entity mesh edge glow.
// Adds a Fresnel rim in the lit shader (strength > 1 blooms) so a selected /
// targeted unit reads as an outlined silhouette. strength <= 0 clears it.
Value NativeSetEntityHighlight(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->entityHighlights) return Value::Nil();
    const ecs::Entity e = EntityFromValue(host.GetArg(0));
    if (!e.IsValid()) return Value::Nil();
    const uint64_t key =
        (static_cast<uint64_t>(e.id) << 32) | static_cast<uint64_t>(e.generation);
    auto num = [&](int i, float def) {
        return host.GetArg(i).type == Value::Type::Number
                   ? static_cast<float>(host.GetArg(i).number)
                   : def;
    };
    EntityHighlight hl;
    hl.r = num(1, 1.0f);
    hl.g = num(2, 1.0f);
    hl.b = num(3, 1.0f);
    hl.strength = num(4, 0.0f);
    if (hl.strength <= 0.0f)
        ctx->entityHighlights->erase(key);
    else
        (*ctx->entityHighlights)[key] = hl;
    return Value::Nil();
}

// ChangeScene(path): swaps to another scene file (relative to the project's
// scenes/ root) at the next fixed tick. The current runtime is restarted with
// the same config, so per-scene state resets (title -> level -> results).
Value NativeChangeScene(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->changeScene) return Value::Num(0);
    const std::string path = StringArg(host, 0);
    return Value::Bool(ctx->changeScene(path));
}

// SignalConnect(name, fn): registers a Lua function (captured by value, so
// local/anonymous functions work) for the signal. SignalEmit(name, arg) calls
// every handler in registration order with the argument.
Value NativeSignalConnect(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->signalHandlers) return Value::Nil();
    const std::string name = StringArg(host, 0);
    const core::Result<uint64_t> h = host.CaptureStackFunction(1);
    if (!h.Ok()) return Value::Nil();
    ctx->signalHandlers->emplace_back(name, h.Value());
    return Value::Nil();
}

Value NativeSignalEmit(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->signalHandlers) return Value::Nil();
    const std::string name = StringArg(host, 0);
    // Snapshot the handler list: a handler may connect/disconnect on emit.
    std::vector<uint64_t> calls;
    for (const auto& kv : *ctx->signalHandlers)
        if (kv.first == name) calls.push_back(kv.second);
    const Value arg = host.GetArg(1);
    for (uint64_t handle : calls) host.CallCaptured(handle, {arg});
    return Value::Nil();
}

// InputMousePos() -> {x=, y=} in 2D design units (1280x720). Falls back to
// raw screen pixels when no renderer conversion is wired.
Value NativeInputMousePos(IScriptHost& host, void* user) {
    (void)host;
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->input) return Value::Nil();
    math::Vec2 p = ctx->input->MousePos();
    if (ctx->screenToUi) p = ctx->screenToUi(p);
    Value t = Value::Tbl();
    t.table->fields.emplace_back("x", Value::Num(p.x));
    t.table->fields.emplace_back("y", Value::Num(p.y));
    return t;
}

// MouseWheel() -> accumulated wheel delta this frame (+1 per notch, may be
// fractional on high-resolution wheels). Requires the input interface.
Value NativeMouseWheel(IScriptHost& host, void* user) {
    (void)host;
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->input) return Value::Num(0.0);
    return Value::Num(static_cast<double>(ctx->input->WheelDelta()));
}

// InputMouseReleased(btn) -> true the frame the mouse button was released
// (btn: 0 = left, 1 = right, 2 = middle; mirrors InputMousePressed).
Value NativeInputMouseReleased(IScriptHost& host, void* user) {
    (void)host;
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->input) return Value::Bool(false);
    if (host.ArgCount() < 1) return Value::Bool(false);
    const int btn = host.GetArg(0).type == Value::Type::Number
                        ? static_cast<int>(host.GetArg(0).number)
                        : 0;
    using MB = platform::MouseButton;
    return Value::Bool(ctx->input->MouseReleased(
        btn == 1 ? MB::Right : btn == 2 ? MB::Middle : MB::Left));
}

Value NativeGetVar(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx) return Value::Nil();
    return ctx->gameVars.Get(StringArg(host, 0));
}

Value NativeSetVar(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx) return Value::Nil();
    ctx->gameVars.Set(StringArg(host, 0), host.GetArg(1));
    return Value::Nil();
}

// Raycast(origin, dir [, maxDist]) -> nil on miss; on hit a truthy table
// { hit=true, dist=<t>, point={x,y,z}, entity={id,gen} } (A8: the distance and
// the hit entity used to be discarded, leaving scripts unable to aim/select).
// Legacy truthiness is preserved: miss returns nil (falsy), hit returns a
// non-nil table (truthy), so `if Raycast(...)` keeps working.
Value NativeRaycast(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->physics) return Value::Nil();
    math::Vec3 origin = Vec3FromValue(host.GetArg(0), math::Vec3{});
    math::Vec3 dir = Vec3FromValue(host.GetArg(1), math::Vec3{0, -1, 0});
    const Value& distArg = host.GetArg(2);
    const float maxDist = distArg.type == Value::Type::Number
                              ? static_cast<float>(distArg.number)
                              : kRayMaxDist;
    math::Ray ray{origin, dir};
    float t = 0.0f;
    uint64_t hitOwner = 0;
    if (!ctx->physics->Raycast(ray, maxDist, t, &hitOwner)) return Value::Nil();
    Value out = Value::Tbl();
    out.table->fields.emplace_back("hit", Value::Bool(true));
    out.table->fields.emplace_back("dist", Value::Num(t));
    out.table->fields.emplace_back("point", Vec3ToValue(origin + dir * t));
    ecs::Entity e;
    e.id = static_cast<uint32_t>(hitOwner >> 32);
    e.generation = static_cast<uint32_t>(hitOwner & 0xFFFFFFFFu);
    out.table->fields.emplace_back("entity", EntityToValue(e));
    return out;
}

// Reads an optional RigidBodyDesc table ({mass=, restitution=, friction=,
// damping=, gravityScale=}) from `argIndex`; missing entries keep defaults.
physics::RigidBodyDesc RigidBodyDescFromValue(IScriptHost& host, int argIndex) {
    physics::RigidBodyDesc desc;
    const Value v = host.GetArg(argIndex);
    if (v.type != Value::Type::Table || !v.table) return desc;
    for (const auto& kv : v.table->fields) {
        if (kv.second.type != Value::Type::Number) continue;
        const float f = static_cast<float>(kv.second.number);
        if (kv.first == "mass") desc.mass = f;
        else if (kv.first == "restitution") desc.restitution = f;
        else if (kv.first == "friction") desc.friction = f;
        else if (kv.first == "damping") desc.linearDamping = f;
        else if (kv.first == "gravityScale") desc.gravityScale = f;
        else if (kv.first == "layer") desc.layer = static_cast<uint32_t>(f);
        else if (kv.first == "mask") desc.mask = static_cast<uint32_t>(f);
    }
    return desc;
}

// Reads the optional `owner` (gameplay id) from the RigidBodyDesc table at
// `argIndex` (default 0). Collision/trigger pairs report owners, so scripts use
// this to identify their own bodies (otherwise every script body would be 0).
uint64_t OwnerFromDesc(IScriptHost& host, int argIndex) {
    const Value v = host.GetArg(argIndex);
    if (v.type != Value::Type::Table || !v.table) return 0;
    for (const auto& kv : v.table->fields) {
        if (kv.first == "owner" && kv.second.type == Value::Type::Number)
            return static_cast<uint64_t>(kv.second.number);
    }
    return 0;
}

Value NativePhysicsAddSphere(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->physics) return Value::Nil();
    const math::Vec3 pos = Vec3FromValue(host.GetArg(0), math::Vec3{});
    const float radius = NumberArg(host, 1, 0.5f);
    const bool dynamic = BoolArg(host, 2, true);
    const physics::RigidBodyDesc desc = RigidBodyDescFromValue(host, 3);
    const physics::World::BodyId id =
        ctx->physics->AddSphere(OwnerFromDesc(host, 3), pos, radius, dynamic, desc);
    return Value::Num(static_cast<double>(id.id));
}

Value NativePhysicsAddBox(IScriptHost& host, void* user) {    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->physics) return Value::Nil();
    const math::Vec3 center = Vec3FromValue(host.GetArg(0), math::Vec3{});
    const math::Vec3 half = Vec3FromValue(host.GetArg(1), math::Vec3{0.5f, 0.5f, 0.5f});
    const bool dynamic = BoolArg(host, 2, true);
    const physics::RigidBodyDesc desc = RigidBodyDescFromValue(host, 3);
    const physics::World::BodyId id =
        ctx->physics->AddBox(OwnerFromDesc(host, 3), center, half, dynamic, desc);
    return Value::Num(static_cast<double>(id.id));
}

Value NativePhysicsAddCylinder(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->physics) return Value::Nil();
    const math::Vec3 center = Vec3FromValue(host.GetArg(0), math::Vec3{});
    const float halfHeight = NumberArg(host, 1, 0.12f);
    const float radius = NumberArg(host, 2, 0.4f);
    const bool dynamic = BoolArg(host, 3, true);
    const physics::RigidBodyDesc desc = RigidBodyDescFromValue(host, 4);
    const physics::World::BodyId id = ctx->physics->AddCylinder(
        OwnerFromDesc(host, 4), center, halfHeight, radius, dynamic, desc);
    return Value::Num(static_cast<double>(id.id));
}

Value NativePhysicsSetAngularVelocity(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->physics) return Value::Nil();
    const uint32_t id = SafeU32FromNumber(NumberArg(host, 0, 0.0));
    if (id != 0) {
        ctx->physics->SetAngularVelocity({id},
            Vec3FromValue(host.GetArg(1), math::Vec3{}));
    }
    return Value::Nil();
}

Value NativePhysicsSetRotationEuler(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->physics) return Value::Nil();
    const uint32_t id = SafeU32FromNumber(NumberArg(host, 0, 0.0));
    if (id != 0) {
        ctx->physics->SetBodyEuler({id},
            static_cast<float>(NumberArg(host, 1, 0.0)),
            static_cast<float>(NumberArg(host, 2, 0.0)),
            static_cast<float>(NumberArg(host, 3, 0.0)));
    }
    return Value::Nil();
}

Value NativePhysicsAddWheelJoint(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->physics) return Value::Nil();
    const uint32_t a = SafeU32FromNumber(NumberArg(host, 0, 0.0));
    const uint32_t b = SafeU32FromNumber(NumberArg(host, 1, 0.0));
    const math::Vec3 anchor = Vec3FromValue(host.GetArg(2), math::Vec3{});
    const math::Vec3 axle = Vec3FromValue(host.GetArg(3), math::Vec3{1, 0, 0});
    const math::Vec3 up = Vec3FromValue(host.GetArg(4), math::Vec3{0, 1, 0});
    const float hz = NumberArg(host, 5, 8.0f);
    const float damping = NumberArg(host, 6, 1.0f);
    return Value::Num(static_cast<double>(
        ctx->physics->AddWheelJoint({a}, {b}, anchor, axle, up, hz, damping).id));
}

Value NativePhysicsAddTriggerSphere(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->physics) return Value::Nil();
    const math::Vec3 pos = Vec3FromValue(host.GetArg(0), math::Vec3{});
    const float radius = NumberArg(host, 1, 1.0f);
    const physics::RigidBodyDesc desc = RigidBodyDescFromValue(host, 2);
    const physics::World::BodyId id =
        ctx->physics->AddTriggerSphere(OwnerFromDesc(host, 2), pos, radius, desc);
    return Value::Num(static_cast<double>(id.id));
}

Value NativePhysicsAddTriggerBox(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->physics) return Value::Nil();
    const math::Vec3 center = Vec3FromValue(host.GetArg(0), math::Vec3{});
    const math::Vec3 half = Vec3FromValue(host.GetArg(1), math::Vec3{1, 1, 1});
    const physics::RigidBodyDesc desc = RigidBodyDescFromValue(host, 2);
    const physics::World::BodyId id =
        ctx->physics->AddTriggerBox(OwnerFromDesc(host, 2), center, half, desc);
    return Value::Num(static_cast<double>(id.id));
}

Value NativePhysicsTriggers(IScriptHost& host, void* user) {
    (void)host;
    auto* ctx = static_cast<ScriptContext*>(user);
    Value out = Value::Tbl();
    if (!ctx || !ctx->physics) return out;
    for (const auto& t : ctx->physics->Triggers()) {
        Value pair = Value::Tbl();
        pair.table->fields.emplace_back("trigger", Value::Num(static_cast<double>(t.first)));
        pair.table->fields.emplace_back("other", Value::Num(static_cast<double>(t.second)));
        out.table->array.push_back(std::move(pair));
    }
    return out;
}

Value NativePhysicsOverlapSphere(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    Value out = Value::Tbl();
    if (!ctx || !ctx->physics) return out;
    const math::Vec3 c = Vec3FromValue(host.GetArg(0), math::Vec3{});
    const float r = NumberArg(host, 1, 1.0f);
    for (uint64_t o : ctx->physics->OverlapSphere(c, r))
        out.table->array.push_back(Value::Num(static_cast<double>(o)));
    return out;
}

Value NativePhysicsOverlapBox(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    Value out = Value::Tbl();
    if (!ctx || !ctx->physics) return out;
    const math::Vec3 c = Vec3FromValue(host.GetArg(0), math::Vec3{});
    const math::Vec3 half = Vec3FromValue(host.GetArg(1), math::Vec3{1, 1, 1});
    for (uint64_t o : ctx->physics->OverlapBox(c, half))
        out.table->array.push_back(Value::Num(static_cast<double>(o)));
    return out;
}

Value NativePhysicsAddFixedJoint(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->physics) return Value::Nil();
    const uint32_t a = SafeU32FromNumber(NumberArg(host, 0, 0.0));
    const uint32_t b = SafeU32FromNumber(NumberArg(host, 1, 0.0));
    const math::Vec3 anchor = Vec3FromValue(host.GetArg(2), math::Vec3{});
    return Value::Num(static_cast<double>(ctx->physics->AddFixedJoint({a}, {b}, anchor).id));
}

Value NativePhysicsAddHingeJoint(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->physics) return Value::Nil();
    const uint32_t a = SafeU32FromNumber(NumberArg(host, 0, 0.0));
    const uint32_t b = SafeU32FromNumber(NumberArg(host, 1, 0.0));
    const math::Vec3 anchor = Vec3FromValue(host.GetArg(2), math::Vec3{});
    const math::Vec3 axis = Vec3FromValue(host.GetArg(3), math::Vec3{0, 1, 0});
    return Value::Num(
        static_cast<double>(ctx->physics->AddHingeJoint({a}, {b}, anchor, axis).id));
}

Value NativePhysicsAddDistanceJoint(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->physics) return Value::Nil();
    const uint32_t a = SafeU32FromNumber(NumberArg(host, 0, 0.0));
    const uint32_t b = SafeU32FromNumber(NumberArg(host, 1, 0.0));
    const math::Vec3 anchorA = Vec3FromValue(host.GetArg(2), math::Vec3{});
    const math::Vec3 anchorB = Vec3FromValue(host.GetArg(3), math::Vec3{});
    const float minD = NumberArg(host, 4, -1.0f);
    const float maxD = NumberArg(host, 5, -1.0f);
    return Value::Num(static_cast<double>(
        ctx->physics->AddDistanceJoint({a}, {b}, anchorA, anchorB, minD, maxD).id));
}

// PhysicsAddSliderJoint(a, b, anchor, axis, min, max, springHz, damping):
// prismatic joint; springHz > 0 makes it a soft spring mount (RV suspension).
Value NativePhysicsAddSliderJoint(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->physics) return Value::Nil();
    const uint32_t a = SafeU32FromNumber(NumberArg(host, 0, 0.0));
    const uint32_t b = SafeU32FromNumber(NumberArg(host, 1, 0.0));
    const math::Vec3 anchor = Vec3FromValue(host.GetArg(2), math::Vec3{});
    const math::Vec3 axis = Vec3FromValue(host.GetArg(3), math::Vec3{0, 1, 0});
    const float minL = NumberArg(host, 4, -0.2f);
    const float maxL = NumberArg(host, 5, 0.2f);
    const float hz = NumberArg(host, 6, 0.0f);
    const float damping = NumberArg(host, 7, 0.7f);
    return Value::Num(static_cast<double>(
        ctx->physics->AddSliderJoint({a}, {b}, anchor, axis, minL, maxL, hz, damping).id));
}

// PhysicsActivate(body): wake a sleeping rigid body.
Value NativePhysicsActivate(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->physics) return Value::Nil();
    const uint32_t id = SafeU32FromNumber(NumberArg(host, 0, 0.0));
    if (id != 0) ctx->physics->Activate({id});
    return Value::Nil();
}

Value NativePhysicsRemoveJoint(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->physics) return Value::Nil();
    const uint32_t id = SafeU32FromNumber(NumberArg(host, 0, 0.0));
    if (id != 0) ctx->physics->RemoveJoint({id});
    return Value::Nil();
}

Value NativePhysicsSphereCast(IScriptHost& host, void* user) {    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->physics) return Value::Nil();
    const math::Vec3 start = Vec3FromValue(host.GetArg(0), math::Vec3{});
    const float radius = NumberArg(host, 1, 0.5f);
    const math::Vec3 dir = Vec3FromValue(host.GetArg(2), math::Vec3{0, -1, 0});
    const float maxDist = NumberArg(host, 3, 100.0f);
    physics::World::ShapeCastHit hit;
    if (!ctx->physics->SphereCast(start, radius, dir, maxDist, hit)) return Value::Nil();
    Value out = Value::Tbl();
    out.table->fields.emplace_back("owner", Value::Num(static_cast<double>(hit.owner)));
    out.table->fields.emplace_back("distance", Value::Num(hit.distance));
    out.table->fields.emplace_back("point", Vec3ToValue(hit.point));
    out.table->fields.emplace_back("normal", Vec3ToValue(hit.normal));
    return out;
}

Value NativePhysicsRemove(IScriptHost& host, void* user) {    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->physics) return Value::Nil();
    const uint32_t id = SafeU32FromNumber(NumberArg(host, 0, 0.0));
    if (id != 0) ctx->physics->Remove({id});
    return Value::Nil();
}

Value NativePhysicsSetVelocity(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->physics) return Value::Nil();
    const uint32_t id = SafeU32FromNumber(NumberArg(host, 0, 0.0));
    if (id != 0) ctx->physics->SetVelocity({id}, Vec3FromValue(host.GetArg(1), math::Vec3{}));
    return Value::Nil();
}

Value NativePhysicsGetVelocity(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->physics) return Value::Nil();
    const uint32_t id = SafeU32FromNumber(NumberArg(host, 0, 0.0));
    return id == 0 ? Value::Nil() : Vec3ToValue(ctx->physics->GetVelocity({id}));
}

// PhysicsGetPointVelocity(body, point): velocity of a world-space point on a
// rotating rigid body (used to damp each wheel contact).
Value NativePhysicsGetPointVelocity(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->physics) return Value::Nil();
    const uint32_t id = SafeU32FromNumber(NumberArg(host, 0, 0.0));
    if (id == 0) return Value::Nil();
    const math::Vec3 point = Vec3FromValue(host.GetArg(1), math::Vec3{});
    return Vec3ToValue(ctx->physics->GetPointVelocity({id}, point));
}

// PhysicsGetAngularVelocity(body): angular velocity vector (rad/s).
Value NativePhysicsGetAngularVelocity(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->physics) return Value::Nil();
    const uint32_t id = SafeU32FromNumber(NumberArg(host, 0, 0.0));
    return id == 0 ? Value::Nil() : Vec3ToValue(ctx->physics->GetAngularVelocity({id}));
}

// PhysicsAddAngularImpulse(body, impulse): pure angular impulse.
Value NativePhysicsAddAngularImpulse(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->physics) return Value::Nil();
    const uint32_t id = SafeU32FromNumber(NumberArg(host, 0, 0.0));
    if (id == 0) return Value::Nil();
    ctx->physics->AddAngularImpulse({id}, Vec3FromValue(host.GetArg(1), math::Vec3{}));
    return Value::Nil();
}

// PhysicsApplyImpulse(body, impulse, point): world impulse at a world point.
// The RV suspension applies one per wheel so the solver produces the ride
// height, pitch and roll.
Value NativePhysicsApplyImpulse(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->physics) return Value::Nil();
    const uint32_t id = SafeU32FromNumber(NumberArg(host, 0, 0.0));
    if (id == 0) return Value::Nil();
    const math::Vec3 impulse = Vec3FromValue(host.GetArg(1), math::Vec3{});
    const math::Vec3 point = Vec3FromValue(host.GetArg(2), math::Vec3{});
    ctx->physics->ApplyImpulse({id}, impulse, point);
    return Value::Nil();
}

Value NativePhysicsSetPosition(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->physics) return Value::Nil();
    const uint32_t id = SafeU32FromNumber(NumberArg(host, 0, 0.0));
    if (id != 0) ctx->physics->SetPosition({id}, Vec3FromValue(host.GetArg(1), math::Vec3{}));
    return Value::Nil();
}

Value NativePhysicsGetPosition(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->physics) return Value::Nil();
    const uint32_t id = SafeU32FromNumber(NumberArg(host, 0, 0.0));
    return id == 0 ? Value::Nil() : Vec3ToValue(ctx->physics->GetPosition({id}));
}

// {x=,y=,z=,w=} quaternion; missing components keep the identity defaults.
math::Quat QuatFromValue(const Value& v) {
    math::Quat q;
    if (v.type != Value::Type::Table || !v.table) return q;
    for (const auto& kv : v.table->fields) {
        if (kv.second.type != Value::Type::Number) continue;
        const float f = static_cast<float>(kv.second.number);
        if (kv.first == "x") q.x = f;
        else if (kv.first == "y") q.y = f;
        else if (kv.first == "z") q.z = f;
        else if (kv.first == "w") q.w = f;
    }
    return q;
}

Value NativePhysicsSetRotation(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->physics) return Value::Nil();
    const uint32_t id = SafeU32FromNumber(NumberArg(host, 0, 0.0));
    if (id != 0) ctx->physics->SetRotation({id}, QuatFromValue(host.GetArg(1)));
    return Value::Nil();
}

Value NativePhysicsGetRotation(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->physics) return Value::Nil();
    const uint32_t id = SafeU32FromNumber(NumberArg(host, 0, 0.0));
    if (id == 0) return Value::Nil();
    const math::Quat q = ctx->physics->GetRotation({id});
    Value out = Value::Tbl();
    out.table->fields.emplace_back("x", Value::Num(q.x));
    out.table->fields.emplace_back("y", Value::Num(q.y));
    out.table->fields.emplace_back("z", Value::Num(q.z));
    out.table->fields.emplace_back("w", Value::Num(q.w));
    return out;
}

Value NativePhysicsSetMass(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->physics) return Value::Nil();
    const uint32_t id = SafeU32FromNumber(NumberArg(host, 0, 0.0));
    if (id != 0) ctx->physics->SetMass({id}, NumberArg(host, 1, 1.0f));
    return Value::Nil();
}

Value NativePhysicsSetRestitution(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->physics) return Value::Nil();
    const uint32_t id = SafeU32FromNumber(NumberArg(host, 0, 0.0));
    if (id != 0) ctx->physics->SetRestitution({id}, NumberArg(host, 1, 0.0f));
    return Value::Nil();
}

Value NativePhysicsSetFriction(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->physics) return Value::Nil();
    const uint32_t id = SafeU32FromNumber(NumberArg(host, 0, 0.0));
    if (id != 0) ctx->physics->SetFriction({id}, NumberArg(host, 1, 0.4f));
    return Value::Nil();
}

Value NativePhysicsIsOnGround(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->physics) return Value::Nil();
    const uint32_t id = SafeU32FromNumber(NumberArg(host, 0, 0.0));
    return id == 0 ? Value::Bool(false) : Value::Bool(ctx->physics->IsOnGround({id}));
}

Value NativePhysicsCollisions(IScriptHost& host, void* user) {
    (void)host;
    auto* ctx = static_cast<ScriptContext*>(user);
    Value t = Value::Tbl();
    if (!ctx || !ctx->physics) return t;
    for (const auto& c : ctx->physics->Collisions()) {
        Value pair = Value::Tbl();
        pair.table->fields.emplace_back("a", Value::Num(static_cast<double>(c.first)));
        pair.table->fields.emplace_back("b", Value::Num(static_cast<double>(c.second)));
        t.table->array.push_back(std::move(pair));
    }
    return t;
}

Value NativePhysicsAddCharacter(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->physics) return Value::Nil();
    const math::Vec3 pos = Vec3FromValue(host.GetArg(0), math::Vec3{});
    const float radius = NumberArg(host, 1, 0.4f);
    const float halfHeight = NumberArg(host, 2, 0.9f);
    const physics::RigidBodyDesc desc = RigidBodyDescFromValue(host, 3);
    const physics::World::BodyId id =
        ctx->physics->AddCharacter(OwnerFromDesc(host, 3), pos, radius, halfHeight, desc);
    return Value::Num(static_cast<double>(id.id));
}

Value NativePhysicsSetCharacterMove(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->physics) return Value::Nil();
    const uint32_t id = SafeU32FromNumber(NumberArg(host, 0, 0.0));
    if (id != 0)
        ctx->physics->SetCharacterMove({id}, Vec3FromValue(host.GetArg(1), math::Vec3{}));
    return Value::Nil();
}

Value NativePhysicsGetCharacterMove(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->physics) return Value::Nil();
    const uint32_t id = SafeU32FromNumber(NumberArg(host, 0, 0.0));
    return id == 0 ? Value::Nil()
                   : Vec3ToValue(ctx->physics->GetCharacterMove({id}));
}

Value NativeTween(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->tweenStart) return Value::Nil();
    const ecs::Entity e = EntityFromValue(host.GetArg(0));
    const int prop = static_cast<int>(NumberArg(host, 1, 0.0));
    const math::Vec3 from = Vec3FromValue(host.GetArg(2), math::Vec3{});
    const math::Vec3 to = Vec3FromValue(host.GetArg(3), math::Vec3{});
    const float time = static_cast<float>(NumberArg(host, 4, 1.0));
    const int easing = static_cast<int>(NumberArg(host, 5, 0.0));
    ctx->tweenStart(e, prop, from, to, time, easing);
    return Value::Nil();
}

Value NativeGetEntitiesInGroup(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    Value t = Value::Tbl();
    if (!ctx || !ctx->entitiesInGroup) return t;
    const std::string group = StringArg(host, 0);
    if (group.empty()) return t;
    for (const ecs::Entity& e : ctx->entitiesInGroup(group)) {
        t.table->array.push_back(Value::Num(static_cast<double>(e.id)));
    }
    return t;
}

Value NativePlayMusic(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->playMusic) return Value::Nil();
    ctx->playMusic(StringArg(host, 0), static_cast<float>(NumberArg(host, 1, 1.0)));
    return Value::Nil();
}

Value NativePlaySfx3D(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->playSfx3D) return Value::Nil();
    ctx->playSfx3D(StringArg(host, 0), Vec3FromValue(host.GetArg(1), math::Vec3{}));
    return Value::Nil();
}

Value NativeSetListener(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->setAudioListener) return Value::Nil();
    ctx->setAudioListener(Vec3FromValue(host.GetArg(0), math::Vec3{}),
                          Vec3FromValue(host.GetArg(1), math::Vec3{0, 0, -1}));
    return Value::Nil();
}

Value NativeSetBusVolume(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->setBusVolume) return Value::Nil();
    const int bus = static_cast<int>(NumberArg(host, 0, 0.0));
    ctx->setBusVolume(bus, static_cast<float>(NumberArg(host, 1, 1.0)));
    return Value::Nil();
}

// P2-4: Rpc(name, argsTable) -> sends a named call with JSON-serialized args
// through the host's network layer (no-op when not wired).
core::Json ValueToJson(const Value& v);  // defined below (with JsonToValue)
Value NativeRpc(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->rpcCall) return Value::Nil();
    const std::string name = StringArg(host, 0);
    if (name.empty()) return Value::Nil();
    const std::string json = core::JsonWriter::Write(ValueToJson(host.GetArg(1)));
    ctx->rpcCall(name, json);
    return Value::Nil();
}

Value NativePlaySfx(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->playSfx) return Value::Nil();
    std::string name = StringArg(host, 0);
    if (!name.empty()) ctx->playSfx(name);
    return Value::Nil();
}

// Recursively converts a core::Json DOM into Lua-shaped Values. JSON null
// becomes Value::Nil; null entries inside arrays are kept in the array so the
// index layout matches the source, and pushing them later drops the key (so a
// null array element reads back as nil, matching Lua semantics).
Value JsonToValue(const core::Json& j) {
    switch (j.type()) {
        case core::Json::Type::Null: return Value::Nil();
        case core::Json::Type::Bool: return Value::Bool(j.GetBool());
        case core::Json::Type::Number: return Value::Num(j.GetNumber());
        case core::Json::Type::String: return Value::Str(j.GetString());
        case core::Json::Type::Array: {
            Value t = Value::Tbl();
            for (size_t i = 0; i < j.Size(); ++i) {
                const core::Json* item = j.At(i);
                t.table->array.push_back(item ? JsonToValue(*item) : Value::Nil());
            }
            return t;
        }
        case core::Json::Type::Object: {
            Value t = Value::Tbl();
            for (const auto& kv : j.Members()) {
                t.table->fields.emplace_back(kv.first, JsonToValue(kv.second));
            }
            return t;
        }
    }
    return Value::Nil();
}

// P2-4: converts a Lua-shaped Value back into a core::Json DOM for RPC args.
// Tables serialize as objects (fields) plus array entries under "1".."N"
// keys when both are present; a pure array serializes as a JSON array.
core::Json ValueToJson(const Value& v) {
    core::Json j;
    switch (v.type) {
        case Value::Type::Nil:
            j.type_ = core::Json::Type::Null;
            break;
        case Value::Type::Bool:
            j.type_ = core::Json::Type::Bool;
            j.bool_ = v.boolean;
            break;
        case Value::Type::Number:
            j.type_ = core::Json::Type::Number;
            j.number_ = v.number;
            break;
        case Value::Type::String:
            j.type_ = core::Json::Type::String;
            j.string_ = v.str;
            break;
        case Value::Type::Table: {
            const bool hasFields = !v.table->fields.empty();
            const bool hasArray = !v.table->array.empty();
            if (hasFields || !hasArray) {
                j.type_ = core::Json::Type::Object;
                for (const auto& f : v.table->fields)
                    j.object_[f.first] = ValueToJson(f.second);
                if (hasArray) {
                    for (size_t i = 0; i < v.table->array.size(); ++i)
                        j.object_[std::to_string(i + 1)] = ValueToJson(v.table->array[i]);
                }
            } else {
                j.type_ = core::Json::Type::Array;
                for (const Value& item : v.table->array)
                    j.array_.push_back(ValueToJson(item));
            }
            break;
        }
        default:
            j.type_ = core::Json::Type::Null;
            break;
    }
    return j;
}

Value NativeJsonParse(IScriptHost& host, void* user) {
    (void)user;
    Value textArg = host.GetArg(0);
    if (textArg.type != Value::Type::String) return Value::Nil();
    std::string error;
    core::Json dom = core::Json::Parse(textArg.str, &error);
    if (!error.empty()) return Value::Nil();
    return JsonToValue(dom);
}

// ---------------------------------------------------------------------------
// Input queries (data-driven gameplay). Every query is guarded on a null input
// (headless hosts / unit tests) and returns 0 so scripts never fault.
// ---------------------------------------------------------------------------

// C7: single source of truth -- the full InputMap::KeyFromName (which also
// handles tab/backspace/F1-F12 and lowercases) replaces the old partial table
// that silently dropped those keys for script bindings.
platform::Key KeyFromName(const std::string& name) {
    return InputMap::KeyFromName(name);
}

// InputAxis(name): normalized analog-ish axis in [-1, 1]. "forward" is
// W-S, "strafe" is D-A, "vertical" is E-Q. World-space, not camera-relative:
// data-driven gameplay picks its own camera frame if it needs one.
Value NativeInputAxis(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->input) return Value::Num(0);
    platform::IInput* in = InputFor(*ctx);
    if (!in) return Value::Num(0);
    const std::string name = StringArg(host, 0);
    // Godot-style: a project input.json action overrides the legacy mapping.
    if (ctx->inputMap && ctx->inputMap->Has(name))
        return Value::Num(ctx->inputMap->Axis(name, *in));
    auto axis = [&](platform::Key pos, platform::Key neg) {
        return (in->IsDown(pos) ? 1.0 : 0.0) - (in->IsDown(neg) ? 1.0 : 0.0);
    };
    if (name == "forward") return Value::Num(axis(platform::Key::W, platform::Key::S));
    if (name == "strafe") return Value::Num(axis(platform::Key::D, platform::Key::A));
    if (name == "vertical") return Value::Num(axis(platform::Key::E, platform::Key::Q));
    return Value::Num(0);
}

// InputKey(name): 1 while the named key is held, 0 otherwise.
Value NativeInputKey(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->input) return Value::Num(0);
    platform::IInput* in = InputFor(*ctx);
    if (!in) return Value::Num(0);
    const std::string name = StringArg(host, 0);
    if (ctx->inputMap && ctx->inputMap->Has(name))
        return Value::Num(ctx->inputMap->IsDown(name, *in) ? 1.0 : 0.0);
    const platform::Key key = KeyFromName(name);
    if (key == platform::Key::Unknown) return Value::Num(0);
    return Value::Num(in->IsDown(key) ? 1.0 : 0.0);
}

// Godot-style action queries: ActionDown/ActionPressed/ActionReleased/
// ActionAxis(name). An action not present in the input map falls back to the
// legacy single-key table (KeyFromName), so scripts migrate gradually.

Value NativeActionDown(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->input) return Value::Bool(false);
    platform::IInput* in = InputFor(*ctx);
    if (!in) return Value::Bool(false);
    const std::string name = StringArg(host, 0);
    if (ctx->inputMap && ctx->inputMap->Has(name))
        return Value::Bool(ctx->inputMap->IsDown(name, *in));
    const platform::Key key = KeyFromName(name);
    return Value::Bool(key != platform::Key::Unknown && in->IsDown(key));
}

Value NativeActionPressed(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->input) return Value::Bool(false);
    platform::IInput* in = InputFor(*ctx);
    if (!in) return Value::Bool(false);
    const std::string name = StringArg(host, 0);
    if (ctx->inputMap && ctx->inputMap->Has(name))
        return Value::Bool(ctx->inputMap->Pressed(name, *in));
    const platform::Key key = KeyFromName(name);
    return Value::Bool(key != platform::Key::Unknown && in->Pressed(key));
}

Value NativeActionReleased(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->input) return Value::Bool(false);
    platform::IInput* in = InputFor(*ctx);
    if (!in) return Value::Bool(false);
    const std::string name = StringArg(host, 0);
    if (ctx->inputMap && ctx->inputMap->Has(name))
        return Value::Bool(ctx->inputMap->Released(name, *in));
    const platform::Key key = KeyFromName(name);
    return Value::Bool(key != platform::Key::Unknown && in->Released(key));
}

Value NativeActionAxis(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->input) return Value::Num(0);
    platform::IInput* in = InputFor(*ctx);
    if (!in) return Value::Num(0);
    const std::string name = StringArg(host, 0);
    if (ctx->inputMap && ctx->inputMap->Has(name))
        return Value::Num(ctx->inputMap->Axis(name, *in));
    return Value::Num(0);
}

// InputMouseX()/InputMouseY(): accumulated mouse delta since the last frame
// (pixels, screen space). Used for look / aim from data-driven scripts.
Value NativeInputMouseX(IScriptHost& host, void* user) {
    (void)host;
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->input) return Value::Num(0);
    platform::IInput* in = InputFor(*ctx);
    return Value::Num(in ? in->MouseDelta().x : 0.0);
}

Value NativeInputMouseY(IScriptHost& host, void* user) {
    (void)host;
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->input) return Value::Num(0);
    platform::IInput* in = InputFor(*ctx);
    return Value::Num(in ? in->MouseDelta().y : 0.0);
}

// B1 NavGrid -> gameplay: NavFindPath(from, to) -> array of {x,y,z} waypoints
// (cell centers, XZ plane; y = 0). Returns an empty array when no navgrid is
// wired, either endpoint is unwalkable, or no path exists. Scripts drive the
// entity toward consecutive waypoints and re-query on arrival, so AI moves
// around obstacles instead of beelining through them.
Value NativeNavFindPath(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    Value t = Value::Tbl();
    if (!ctx || !ctx->navGrid || !ctx->navGrid->Valid()) return t;
    const math::Vec3 from = Vec3FromValue(host.GetArg(0), math::Vec3{});
    const math::Vec3 to = Vec3FromValue(host.GetArg(1), math::Vec3{});
    // Sample the path at the grid's last cell (returns when 1-waypoint already).
    for (const math::Vec2& wp : ctx->navGrid->FindPath({from.x, from.z}, {to.x, to.z})) {
        Value p = Value::Tbl();
        p.table->fields.emplace_back("x", Value::Num(wp.x));
        p.table->fields.emplace_back("y", Value::Num(0.0));
        p.table->fields.emplace_back("z", Value::Num(wp.y));
        t.table->array.push_back(std::move(p));
    }
    return t;
}

// B1 NavGrid -> gameplay: NavBlock(x, z, radius, walkable) stamps a world-space
// XZ disk in the scene's nav grid. Scripts mark dynamic obstacles (towers,
// debris) and clear them again. Returns false when no grid / hook is wired.
Value NativeNavBlock(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->navBlock) return Value::Bool(false);
    const float x = static_cast<float>(NumberArg(host, 0, 0.0));
    const float z = static_cast<float>(NumberArg(host, 1, 0.0));
    const float r = static_cast<float>(NumberArg(host, 2, 0.0));
    const bool walkable =
        host.GetArg(3).type == Value::Type::Bool ? host.GetArg(3).boolean : false;
    return Value::Bool(ctx->navBlock(x, z, r, walkable));
}

// NavWalkable(x, z) -> true when the nav-grid cell at (x,z) is walkable.
// Scripts sample it along a ray for line-of-sight: any blocked cell blocks
// vision (fog of war) and shots.
Value NativeNavWalkable(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->navGrid || !ctx->navGrid->Valid()) return Value::Bool(false);
    const float x = static_cast<float>(NumberArg(host, 0, 0.0));
    const float z = static_cast<float>(NumberArg(host, 1, 0.0));
    int cx = 0, cz = 0;
    if (!ctx->navGrid->WorldToCell({x, z}, &cx, &cz)) return Value::Bool(false);
    return Value::Bool(ctx->navGrid->Walkable(cx, cz));
}

// B2: LoadDataTable(typeName, jsonText) -> array of typed row tables. `jsonText`
// is a JSON array of row objects; each row is validated + normalized against the
// registered reflected `typeName` via the wired loadDataTable hook (GameRuntime
// -> scene::LoadDataTable). Returns the rows as Lua tables (or nil when the type
// is unknown / JSON bad / no hook).
Value NativeLoadDataTable(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    Value t = Value::Tbl();
    if (!ctx || !ctx->loadDataTable) return t;
    const std::string typeName = StringArg(host, 0);
    const std::string jsonText = StringArg(host, 1);
    if (typeName.empty() || jsonText.empty()) return t;
    for (const core::Json& row : ctx->loadDataTable(typeName, jsonText))
        t.table->array.push_back(JsonToValue(row));
    return t;
}

// B3: PollAnimEvents(entity) -> array of animation event names fired since the
// last poll (footstep/hit/VFX cues on the exact anim frame). Wired by
// GameRuntime to the AnimationSystem; empty when no hook / no event.
Value NativePollAnimEvents(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    Value t = Value::Tbl();
    if (!ctx || !ctx->pollAnimEvents) return t;
    const ecs::Entity e = EntityFromValue(host.GetArg(0));
    if (!e.IsValid()) return t;
    for (const std::string& name : ctx->pollAnimEvents(e))
        t.table->array.push_back(Value::Str(name));
    return t;
}

// B3 BlendSpace1D: AnimBlend(entity, a, b, t) -> true when both clips resolved;
// AnimBlendParam(entity, t) sets the blend on an active blend.
Value NativeAnimBlend(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->playAnimBlend) return Value::Bool(false);
    const ecs::Entity e = EntityFromValue(host.GetArg(0));
    if (!e.IsValid()) return Value::Bool(false);
    const std::string a = StringArg(host, 1);
    const std::string b = StringArg(host, 2);
    const float t = static_cast<float>(NumberArg(host, 3, 0.0));
    return Value::Bool(ctx->playAnimBlend(e, a, b, t));
}

Value NativeAnimBlendParam(IScriptHost& host, void* user) {
    auto* ctx = static_cast<ScriptContext*>(user);
    if (!ctx || !ctx->setAnimBlendParam) return Value::Nil();
    const ecs::Entity e = EntityFromValue(host.GetArg(0));
    if (!e.IsValid()) return Value::Nil();
    ctx->setAnimBlendParam(e, static_cast<float>(NumberArg(host, 1, 0.0)));
    return Value::Nil();
}

} // namespace

void RegisterEngineBindings(IScriptHost& host, ScriptContext& ctx) {
    host.Register("Spawn", &NativeSpawn, &ctx);
    host.Register("Despawn", &NativeDespawn, &ctx);
    host.Register("GetPosition", &NativeGetPosition, &ctx);
    host.Register("SetPosition", &NativeSetPosition, &ctx);
    host.Register("GetVar", &NativeGetVar, &ctx);
    host.Register("SetVar", &NativeSetVar, &ctx);
    host.Register("Raycast", &NativeRaycast, &ctx);
    host.Register("PhysicsAddSphere", &NativePhysicsAddSphere, &ctx);
    host.Register("PhysicsAddBox", &NativePhysicsAddBox, &ctx);
    host.Register("PhysicsAddCylinder", &NativePhysicsAddCylinder, &ctx);
    host.Register("PhysicsSetAngularVelocity", &NativePhysicsSetAngularVelocity, &ctx);
    host.Register("PhysicsSetRotationEuler", &NativePhysicsSetRotationEuler, &ctx);
    host.Register("PhysicsAddWheelJoint", &NativePhysicsAddWheelJoint, &ctx);
    host.Register("PhysicsAddTriggerSphere", &NativePhysicsAddTriggerSphere, &ctx);
    host.Register("PhysicsAddTriggerBox", &NativePhysicsAddTriggerBox, &ctx);
    host.Register("PhysicsTriggers", &NativePhysicsTriggers, &ctx);
    host.Register("PhysicsOverlapSphere", &NativePhysicsOverlapSphere, &ctx);
    host.Register("PhysicsOverlapBox", &NativePhysicsOverlapBox, &ctx);
    host.Register("PhysicsSphereCast", &NativePhysicsSphereCast, &ctx);
    host.Register("PhysicsAddFixedJoint", &NativePhysicsAddFixedJoint, &ctx);
    host.Register("PhysicsAddHingeJoint", &NativePhysicsAddHingeJoint, &ctx);
    host.Register("PhysicsAddDistanceJoint", &NativePhysicsAddDistanceJoint, &ctx);
    host.Register("PhysicsAddSliderJoint", &NativePhysicsAddSliderJoint, &ctx);
    host.Register("PhysicsActivate", &NativePhysicsActivate, &ctx);
    host.Register("PhysicsRemoveJoint", &NativePhysicsRemoveJoint, &ctx);
    host.Register("PhysicsJointCount", [](IScriptHost&, void* user) -> Value {
        auto* ctx = static_cast<ScriptContext*>(user);
        return ctx && ctx->physics
                   ? Value::Num(static_cast<double>(ctx->physics->JointCount()))
                   : Value::Num(0.0);
    }, &ctx);
    host.Register("PhysicsRemove", &NativePhysicsRemove, &ctx);
    host.Register("PhysicsSetVelocity", &NativePhysicsSetVelocity, &ctx);
    host.Register("PhysicsGetVelocity", &NativePhysicsGetVelocity, &ctx);
    host.Register("PhysicsGetPointVelocity", &NativePhysicsGetPointVelocity, &ctx);
    host.Register("PhysicsGetAngularVelocity", &NativePhysicsGetAngularVelocity, &ctx);
    host.Register("PhysicsAddAngularImpulse", &NativePhysicsAddAngularImpulse, &ctx);
    host.Register("PhysicsApplyImpulse", &NativePhysicsApplyImpulse, &ctx);
    host.Register("PhysicsSetPosition", &NativePhysicsSetPosition, &ctx);
    host.Register("PhysicsGetPosition", &NativePhysicsGetPosition, &ctx);
    host.Register("PhysicsSetRotation", &NativePhysicsSetRotation, &ctx);
    host.Register("PhysicsGetRotation", &NativePhysicsGetRotation, &ctx);
    host.Register("PhysicsSetMass", &NativePhysicsSetMass, &ctx);
    host.Register("PhysicsSetRestitution", &NativePhysicsSetRestitution, &ctx);
    host.Register("PhysicsSetFriction", &NativePhysicsSetFriction, &ctx);
    host.Register("PhysicsIsOnGround", &NativePhysicsIsOnGround, &ctx);
    host.Register("PhysicsCollisions", &NativePhysicsCollisions, &ctx);
    host.Register("PhysicsAddCharacter", &NativePhysicsAddCharacter, &ctx);
    host.Register("PhysicsSetCharacterMove", &NativePhysicsSetCharacterMove, &ctx);
    host.Register("PhysicsGetCharacterMove", &NativePhysicsGetCharacterMove, &ctx);
    host.Register("Tween", &NativeTween, &ctx);
    host.Register("GetEntitiesInGroup", &NativeGetEntitiesInGroup, &ctx);
    host.Register("NavFindPath", &NativeNavFindPath, &ctx);
    host.Register("NavBlock", &NativeNavBlock, &ctx);
    host.Register("NavWalkable", &NativeNavWalkable, &ctx);
    host.Register("NetCommand", &NativeNetCommand, &ctx);
    host.Register("LoadDataTable", &NativeLoadDataTable, &ctx);
    host.Register("PollAnimEvents", &NativePollAnimEvents, &ctx);
    host.Register("AnimBlend", &NativeAnimBlend, &ctx);
    host.Register("AnimBlendParam", &NativeAnimBlendParam, &ctx);
    host.Register("PlayMusic", &NativePlayMusic, &ctx);
    host.Register("PlaySfx3D", &NativePlaySfx3D, &ctx);
    host.Register("SetAudioListener", &NativeSetListener, &ctx);
    host.Register("SetBusVolume", &NativeSetBusVolume, &ctx);
    host.Register("Rpc", &NativeRpc, &ctx);
    host.Register("PlaySfx", &NativePlaySfx, &ctx);
    host.Register("InputAxis", &NativeInputAxis, &ctx);
    host.Register("InputKey", &NativeInputKey, &ctx);
    host.Register("InputMouseX", &NativeInputMouseX, &ctx);
    host.Register("InputMouseY", &NativeInputMouseY, &ctx);
    host.Register("ActionDown", &NativeActionDown, &ctx);
    host.Register("ActionPressed", &NativeActionPressed, &ctx);
    host.Register("ActionReleased", &NativeActionReleased, &ctx);
    host.Register("ActionAxis", &NativeActionAxis, &ctx);
    host.Register("InputMouseDown", &NativeInputMouseDown, &ctx);
    host.Register("InputMousePressed", &NativeInputMousePressed, &ctx);
    host.Register("SetRotationY", &NativeSetRotationY, &ctx);
    host.Register("SetRotationEuler", &NativeSetRotationEuler, &ctx);
    host.Register("SetLook", &NativeSetLook, &ctx);
    host.Register("GetHealth", &NativeGetHealth, &ctx);
    host.Register("GetMaxHealth", &NativeGetMaxHealth, &ctx);
    host.Register("SetHealth", &NativeSetHealth, &ctx);
    host.Register("SpawnProjectile", &NativeSpawnProjectile, &ctx);
    host.Register("ApplyStatus", &NativeApplyStatus, &ctx);
    host.Register("HasStatus", &NativeHasStatus, &ctx);
    host.Register("StatusMagnitude", &NativeStatusMagnitude, &ctx);
    host.Register("RemoveStatus", &NativeRemoveStatus, &ctx);
    host.Register("OverlapSphere", &NativeOverlapSphere, &ctx);
    host.Register("OverlapBox", &NativeOverlapBox, &ctx);
    host.Register("BindPlayerToClient", &NativeBindPlayerToClient, &ctx);
    host.Register("DrawRect", &NativeDrawRect, &ctx);
    host.Register("DrawRectGradient", &NativeDrawRectGradient, &ctx);
    host.Register("DrawRoundedRect", &NativeDrawRoundedRect, &ctx);
    host.Register("DrawRoundedRectOutline", &NativeDrawRoundedRectOutline, &ctx);
    host.Register("DrawSprite", &NativeDrawSprite, &ctx);
    host.Register("DrawSpriteUV", &NativeDrawSpriteUV, &ctx);
    host.Register("DrawSpriteRounded", &NativeDrawSpriteRounded, &ctx);
    host.Register("DrawSpriteCircle", &NativeDrawSpriteCircle, &ctx);
    host.Register("DrawRingArc", &NativeDrawRingArc, &ctx);
    host.Register("DrawLine", &NativeDrawLine, &ctx);
    host.Register("DrawCircle", &NativeDrawCircle, &ctx);
    host.Register("DrawTri", &NativeDrawTri, &ctx);
    host.Register("DrawTriGradient", &NativeDrawTriGradient, &ctx);
    host.Register("PickGround", &NativePickGround, &ctx);
    host.Register("DrawGroundDisc", &NativeDrawGroundDisc, &ctx);
    host.Register("DrawGroundRing", &NativeDrawGroundRing, &ctx);
    host.Register("DrawGroundLine", &NativeDrawGroundLine, &ctx);
    host.Register("FogSetup", &NativeFogSetup, &ctx);
    host.Register("FogBegin", &NativeFogBegin, &ctx);
    host.Register("FogAddSource", &NativeFogAddSource, &ctx);
    host.Register("FogVisibleAt", &NativeFogVisibleAt, &ctx);
    host.Register("FogDraw", &NativeFogDraw, &ctx);
    host.Register("SpawnDecal", &NativeSpawnDecal, &ctx);
    host.Register("SetDecal", &NativeSetDecal, &ctx);
    host.Register("SpawnTrail", &NativeSpawnTrail, &ctx);
    host.Register("TrailPoint", &NativeTrailPoint, &ctx);
    host.Register("TrailEnd", &NativeTrailEnd, &ctx);
    host.Register("EmitParticles", &NativeEmitParticles, &ctx);
    host.Register("SetSpriteFrames", &NativeSetSpriteFrames, &ctx);
    host.Register("SetSpriteSheet", &NativeSetSpriteSheet, &ctx);
    host.Register("DrawRectOutline", &NativeDrawRectOutline, &ctx);
    host.Register("DrawText", &NativeDrawText, &ctx);
    host.Register("ReadText", &NativeReadText, &ctx);
    host.Register("UIShow", &NativeUIShow, &ctx);
    host.Register("UIHide", &NativeUIHide, &ctx);
    host.Register("UIClicked", &NativeUIClicked, &ctx);
    host.Register("UISetText", &NativeUISetText, &ctx);
    host.Register("UISetFill", &NativeUISetFill, &ctx);
    host.Register("UISetVisible", &NativeUISetVisible, &ctx);
    host.Register("UISetColor", &NativeUISetColor, &ctx);
    host.Register("Loc", &NativeLoc, &ctx);
    host.Register("WriteText", &NativeWriteText, &ctx);
    host.Register("FindNamedEntity", &NativeFindNamedEntity, &ctx);
    host.Register("EntityKey", &NativeEntityKey, &ctx);
    host.Register("SpawnSprite", &NativeSpawnSprite, &ctx);
    host.Register("SpawnPrefab", &NativeSpawnPrefab, &ctx);
    host.Register("GetGroundHeight", &NativeGetGroundHeight, &ctx);
    // M1 gameplay: per-entity animation + world-anchored HUD helpers.
    host.Register("PlayAnimation", &NativePlayAnimation, &ctx);
    host.Register("AnimationProgress", &NativeAnimProgress, &ctx);
    host.Register("AnimationFinished", &NativeAnimFinished, &ctx);
    // G5-4-4(�?): data-driven animation state machine.
    host.Register("AttachStateMachine", &NativeAttachStateMachine, &ctx);
    host.Register("SetAnimParam", &NativeSetAnimParam, &ctx);
    host.Register("WorldToScreen", &NativeWorldToScreen, &ctx);
    host.Register("ScreenToWorld", &NativeScreenToWorld, &ctx);
    host.Register("GetViewportSize", &NativeGetViewportSize, &ctx);
    host.Register("SpawnFloatText", &NativeSpawnFloatText, &ctx);
    host.Register("SetEntityPlate", &NativeSetEntityPlate, &ctx);
    host.Register("SetScale", &NativeSetScale, &ctx);
    host.Register("ScreenAnchors", &NativeScreenAnchors, &ctx);
    host.Register("EntityPlates", &NativeEntityPlates, &ctx);
    host.Register("FloatTexts", &NativeFloatTexts, &ctx);
    host.Register("ZombieInfo", &NativeZombieInfo, &ctx);
    host.Register("EntityComponent", &NativeEntityComponent, &ctx);
    host.Register("SetEntityComponent", &NativeSetEntityComponent, &ctx);
    host.Register("EntityComponentField", &NativeEntityComponentField, &ctx);
    host.Register("SetEntityComponentField", &NativeSetEntityComponentField, &ctx);
    host.Register("SetEnvironmentField", &NativeSetEnvironmentField, &ctx);
    host.Register("SetVisible", &NativeSetVisible, &ctx);
    host.Register("SetEntityHighlight", &NativeSetEntityHighlight, &ctx);
    host.Register("ChangeScene", &NativeChangeScene, &ctx);
    host.Register("SignalConnect", &NativeSignalConnect, &ctx);
    host.Register("SignalEmit", &NativeSignalEmit, &ctx);
    host.Register("InputMousePos", &NativeInputMousePos, &ctx);
    host.Register("MouseWheel", &NativeMouseWheel, &ctx);
    host.Register("InputMouseReleased", &NativeInputMouseReleased, &ctx);
    host.RegisterField("Json", "Parse", &NativeJsonParse, &ctx);
}

} // namespace neon::script


