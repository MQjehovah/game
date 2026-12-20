#include "neon/script/lua_host.hpp"

#include <cstdlib>
#include <exception>
#include <map>
#include <set>
#include <sstream>
#include <unordered_map>
#include <unordered_set>
#include <utility>

#include "neon/core/log.hpp"
#include "neon/core/rng.hpp"

extern "C" {
#include "lua.h"
#include "lauxlib.h"
#include "lualib.h"
}

namespace neon::script {
namespace {

// Registry key under which the currently loaded chunk is stored.
const void* kChunkKey() {
    static char key = 0;
    return &key;
}

// Registry key under which captured chunk functions are stored:
// registry[capturedKey][handle] = function. A single lightuserdata key cannot
// collide with Lua's reserved integer registry indices (LUA_RIDX_MAINTHREAD =
// 1, LUA_RIDX_GLOBALS = 2), which a raw integer key would clobber and corrupt
// the whole state (the globals table reference lives at index 2).
const void* kCapturedKey() {
    static char key = 0;
    return &key;
}

// A registered native function plus its opaque user pointer.
struct NativeFn {
    NativeFunction fn = nullptr;
    void* user = nullptr;
};

// Fixed seed for every fresh host (never wall time). Matches core::Rng's own
// default so an unseeded host and an explicit SetRngSeed(kDefaultRngSeed)
// produce identical streams.
constexpr uint64_t kDefaultRngSeed = 0x9E3779B97F4A7C15ull;

// 53-bit double in [0, 1) from the top bits of a single xorshift64* draw.
// Bit-exact across hosts with the same seed.
double RngFloat01(uint64_t rv) {
    return static_cast<double>(rv >> 11) * (1.0 / 9007199254740992.0);
}

// Pushes a uniformly chosen integer in [low, up] (inclusive). Deliberate engine
// design decision: the one already-drawn value is projected onto the span with
// modulo, so every call consumes exactly one RNG draw. This is deterministic
// and identical across engine peers with the same seed, but it is NOT
// bit-reproducible with stock Lua's math.random(m,n), which uses rejection
// sampling and consumes a variable number of draws. The full 64-bit span
// (low=INT64_MIN, up=INT64_MAX) cannot be expressed as span+1, so it returns
// the raw draw.
int PushRandomInt(lua_State* L, uint64_t rv, lua_Integer low, lua_Integer up) {
    if (low > up) return luaL_error(L, "bad argument #1 to 'random' (interval is empty)");
    lua_Unsigned span = static_cast<lua_Unsigned>(up) - static_cast<lua_Unsigned>(low);
    lua_Unsigned r = (span == static_cast<lua_Unsigned>(~0ull)) ? rv : rv % (span + 1);
    lua_pushinteger(L, static_cast<lua_Integer>(static_cast<lua_Unsigned>(low) + r));
    return 1;
}

// Pushes a closure whose single upvalue is the LuaHost (lightuserdata), so the
// sandbox functions can reach the host's RNG / sim clock.
void PushHostClosure(lua_State* L, LuaHost* self, lua_CFunction fn) {
    lua_pushlightuserdata(L, self);
    lua_pushcclosure(L, fn, 1);
}

// core::Log can throw (log-buffer allocation in GetRecentLogs, user-supplied
// sinks). It is called from inside Lua closures, where an uncaught C++
// exception would unwind through Lua's setjmp frames and corrupt the state;
// swallow it so print degrades to a silent no-op. Mirrors the NativeCallClosure
// exception discipline.
void SafeLog(const char* msg) {
    try {
        core::Log(core::LogLevel::Info, core::LogCategory::Script, nullptr, 0, "%s", msg);
    } catch (...) {
    }
}

// Extracts the line number from a Lua error message of the form
// "[<source>]:<line>: <message>". Returns 0 when no line is present.
int ParseLineNumber(const std::string& message) {
    for (size_t i = 0; i + 2 < message.size(); ++i) {
        if (message[i] != ':') continue;
        size_t j = i + 1;
        if (j >= message.size() || message[j] < '0' || message[j] > '9') continue;
        int line = 0;
        while (j < message.size() && message[j] >= '0' && message[j] <= '9') {
            line = line * 10 + (message[j] - '0');
            ++j;
        }
        if (j < message.size() && message[j] == ':') return line;
    }
    return 0;
}

// Recursion budget for Lua table conversion. Deeper structures are truncated
// (their offending entry converts to nil) instead of overflowing the C++
// stack. Mirrors the depth used by test_json.cpp's JsonDeepNesting.
constexpr int kMaxConversionDepth = 1000;

// Runaway guards (A5), mirroring the QuickJS backend's kInterruptBudget /
// JS_SetMemoryLimit: a per-invocation VM instruction budget enforced by a
// count hook (fires every kLuaCountHookStep instructions -- cheap enough to
// keep installed permanently, unlike a line hook) plus a hard memory cap in
// the custom allocator.
constexpr uint64_t kLuaInstructionBudget = 1000000000ull; // per Run/Call entry
constexpr size_t kLuaMemoryLimit = 128ull * 1024 * 1024;
constexpr int kLuaCountHookStep = 4096;

// Strips a leading UTF-8 BOM (EF BB BF), which Windows editors and PowerShell
// often prepend to saved files. luaL_loadbuffer does NOT skip a BOM and would
// report "unexpected symbol near '<\239>'", so every load path (GameRuntime,
// the editor's script panel, pack readers) tolerates BOM'd sources here.
void StripUtf8Bom(std::string& s) {
    if (s.size() >= 3 && static_cast<unsigned char>(s[0]) == 0xEF &&
        static_cast<unsigned char>(s[1]) == 0xBB &&
        static_cast<unsigned char>(s[2]) == 0xBF) {
        s.erase(0, 3);
    }
}

void PushValueImpl(lua_State* L, const Value& v, int depth, std::unordered_set<const void*>& seen);
Value PopValueImpl(lua_State* L, int index, int depth, std::unordered_set<const void*>& seen);

void PushValueImpl(lua_State* L, const Value& v, int depth, std::unordered_set<const void*>& seen) {
    switch (v.type) {
        case Value::Type::Nil: lua_pushnil(L); break;
        case Value::Type::Number: lua_pushnumber(L, v.number); break;
        case Value::Type::String: lua_pushlstring(L, v.str.data(), v.str.size()); break;
        case Value::Type::Bool: lua_pushboolean(L, v.boolean ? 1 : 0); break;
        case Value::Type::Table: {
            if (!v.table) {
                lua_newtable(L);
                break;
            }
            // Cycle guard: reaching the same TableValue twice in one conversion
            // (a self-reference, or a shared subtree) truncates to nil. Depth
            // budget caps long chains. Both early-outs push nil so the caller's
            // rawseti/setfield still consumes exactly one value.
            const void* ptr = v.table.get();
            if (depth >= kMaxConversionDepth || !seen.insert(ptr).second) {
                lua_pushnil(L);
                break;
            }
            // lua_newtable/setfield/rawseti push without growing the Lua stack
            // (the release build compiles the overflow check out), so ensure
            // room for this level's table plus a transient key before pushing.
            if (!lua_checkstack(L, 2)) {
                lua_pushnil(L);
                break;
            }
            lua_newtable(L);
            for (size_t i = 0; i < v.table->array.size(); ++i) {
                PushValueImpl(L, v.table->array[i], depth + 1, seen);
                lua_rawseti(L, -2, static_cast<int>(i) + 1);
            }
            for (const auto& kv : v.table->fields) {
                PushValueImpl(L, kv.second, depth + 1, seen);
                lua_setfield(L, -2, kv.first.c_str());
            }
            break;
        }
    }
}

Value PopValueImpl(lua_State* L, int index, int depth, std::unordered_set<const void*>& seen) {
    if (lua_isnil(L, index)) return Value::Nil();
    if (lua_isboolean(L, index)) return Value::Bool(lua_toboolean(L, index) != 0);
    if (lua_isnumber(L, index)) return Value::Num(lua_tonumber(L, index));
    if (lua_isstring(L, index)) {
        size_t len = 0;
        const char* s = lua_tolstring(L, index, &len);
        return Value::Str(std::string(s ? s : "", len));
    }
    if (lua_istable(L, index)) {
        // Cycle guard via the table's stable Lua object pointer (lua_topointer)
        // plus the shared depth budget. Either condition yields nil and stops
        // recursing; no values are pushed on these paths, so the caller's
        // lua_pop keeps the stack balanced.
        const void* ptr = lua_topointer(L, index);
        if (depth >= kMaxConversionDepth || !seen.insert(ptr).second) return Value::Nil();
        // lua_next/pushnil push without growing the Lua stack (the release
        // build compiles the overflow check out); each recursion level holds a
        // key+value pair, so reserve two slots before iterating.
        if (!lua_checkstack(L, 2)) return Value::Nil();
        Value v = Value::Tbl();
        int absIndex = lua_absindex(L, index);
        // Sequence part: contiguous indices 1..rawlen (the # operator).
        lua_Unsigned seq = lua_rawlen(L, absIndex);
        for (lua_Unsigned i = 1; i <= seq; ++i) {
            lua_rawgeti(L, absIndex, static_cast<lua_Integer>(i));
            v.table->array.push_back(PopValueImpl(L, -1, depth + 1, seen));
            lua_pop(L, 1);
        }
        // Remaining string-keyed entries (hash part). Keys that Lua reports as
        // numbers are skipped: they are integer keys, not field names.
        lua_pushnil(L);
        while (lua_next(L, absIndex) != 0) {
            if (lua_isstring(L, -2) && !lua_isnumber(L, -2)) {
                size_t len = 0;
                const char* s = lua_tolstring(L, -2, &len);
                v.table->fields.emplace_back(std::string(s ? s : "", len),
                                             PopValueImpl(L, -1, depth + 1, seen));
            }
            lua_pop(L, 1); // value; the key stays for the next lua_next
        }
        return v;
    }
    return Value::Nil();
}

void PushValue(lua_State* L, const Value& v) {
    // Scalar fast path: most script arguments (numbers, bools, strings) never
    // need the cycle-detection set or the deep-stack reservation. This used to
    // allocate an unordered_set per argument per call.
    if (v.type == Value::Type::Nil) { lua_pushnil(L); return; }
    if (v.type == Value::Type::Number) { lua_pushnumber(L, v.number); return; }
    if (v.type == Value::Type::Bool) { lua_pushboolean(L, v.boolean ? 1 : 0); return; }
    if (v.type == Value::Type::String) {
        lua_pushlstring(L, v.str.data(), v.str.size());
        return;
    }
    // Flat table fast path (entity handles {id,gen}, var tables of scalars):
    // with only scalar children no cycle is possible, so skip the heap-allocated
    // seen set as well.
    if (v.type == Value::Type::Table && v.table) {
        bool flat = true;
        for (const Value& item : v.table->array)
            if (item.type == Value::Type::Table) { flat = false; break; }
        if (flat) {
            for (const auto& kv : v.table->fields)
                if (kv.second.type == Value::Type::Table) { flat = false; break; }
        }
        if (flat) {
            if (!lua_checkstack(L, 4)) {
                lua_pushnil(L);
                return;
            }
            lua_newtable(L);
            for (size_t i = 0; i < v.table->array.size(); ++i) {
                PushValue(L, v.table->array[i]);
                lua_rawseti(L, -2, static_cast<int>(i) + 1);
            }
            for (const auto& kv : v.table->fields) {
                PushValue(L, kv.second);
                lua_setfield(L, -2, kv.first.c_str());
            }
            return;
        }
    }
    // Reserve enough Lua stack for the whole recursion up front so the
    // per-level checks above are cheap no-ops instead of repeated reallocations.
    if (!lua_checkstack(L, kMaxConversionDepth * 2 + 32)) {
        lua_pushnil(L);
        return;
    }
    std::unordered_set<const void*> seen;
    PushValueImpl(L, v, 0, seen);
}

Value PopValue(lua_State* L, int index) {
    // Scalar fast path: the overwhelming majority of script arguments are
    // numbers/strings/bools. Handle them without reserving Lua stack or
    // constructing the cycle-detection set (a per-call heap allocation).
    if (lua_isnil(L, index)) return Value::Nil();
    if (lua_isboolean(L, index)) return Value::Bool(lua_toboolean(L, index) != 0);
    if (lua_isnumber(L, index)) return Value::Num(lua_tonumber(L, index));
    if (lua_isstring(L, index)) {
        size_t len = 0;
        const char* s = lua_tolstring(L, index, &len);
        return Value::Str(std::string(s ? s : "", len));
    }
    if (!lua_checkstack(L, kMaxConversionDepth * 2 + 32)) return Value::Nil();
    std::unordered_set<const void*> seen;
    return PopValueImpl(L, index, 0, seen);
}

} // namespace

struct LuaHost::Impl {
    lua_State* L = nullptr;
    bool hasChunk = false;
    ScriptError lastError;
    std::unordered_map<std::string, NativeFn> nativeFns;
    std::vector<int> frameArgCounts;
    bool nativeErrorPending = false;
    std::string nativeErrorMessage;
    uint64_t nextFunctionKey = 0; // registry keys for captured chunk functions
    core::Rng rng;          // sandbox RNG; reseeded by SetRngSeed / NMath.Seed
    double simClock = 0.0;  // engine-injected simulated time (NMath.Time)
    // Debugger state (P1-2): cooperative line breakpoints.
    bool debuggerEnabled = false;
    bool paused = false;
    bool stepInto = false;
    std::map<std::string, std::set<int>> breakpoints;  // script path -> lines
    IScriptHost::DebugFrame pausedFrame;
    std::string currentScript;  // chunk path set by the runtime before each call
    // Runaway guards (A5): instruction budget counter + memory accounting.
    uint64_t instrCount = 0;
    uint64_t instrBudget = kLuaInstructionBudget;
    size_t memBytes = 0;
    size_t memLimit = kLuaMemoryLimit;
    static void* AllocFn(void* ud, void* ptr, size_t osize, size_t nsize);
    void UpdateHookMask(); // count-only, or count+line when debugging
};

// Opens the restricted standard library, then applies the deterministic
// sandbox. io, os, and package are never opened (require stays nil). math.random
// /randomseed and the NMath.* API are backed by the host's core::Rng, NMath.Time
// returns the engine-injected sim clock, print routes to core::Log, and
// dofile/loadfile/collectgarbage are nilled.
void LuaHost::OpenSandboxedLibraries(lua_State* L, LuaHost* self) {
    static const struct {
        const char* name;
        lua_CFunction open;
    } kLibraries[] = {
        {LUA_GNAME, luaopen_base},
        {LUA_COLIBNAME, luaopen_coroutine},
        {LUA_TABLIBNAME, luaopen_table},
        {LUA_STRLIBNAME, luaopen_string},
        {LUA_MATHLIBNAME, luaopen_math},
        {LUA_UTF8LIBNAME, luaopen_utf8},
    };
    for (const auto& lib : kLibraries) {
        luaL_requiref(L, lib.name, lib.open, 1);
        lua_pop(L, 1);
    }

    // File load/execute and GC control are outside the deterministic core.
    lua_pushnil(L);
    lua_setglobal(L, "dofile");
    lua_pushnil(L);
    lua_setglobal(L, "loadfile");
    lua_pushnil(L);
    lua_setglobal(L, "collectgarbage");

    // print -> engine log (a contained side effect instead of raw stdout).
    PushHostClosure(L, self, &LuaHost::Print);
    lua_setglobal(L, "print");

    // math.random/randomseed -> host RNG (deterministic, host-seeded).
    lua_getglobal(L, LUA_MATHLIBNAME);
    PushHostClosure(L, self, &LuaHost::MathRandom);
    lua_setfield(L, -2, "random");
    PushHostClosure(L, self, &LuaHost::MathRandomSeed);
    lua_setfield(L, -2, "randomseed");
    lua_pop(L, 1);

    // NMath: the canonical deterministic API. Unlike the stdlib math.random
    // legacy surface, its contract is stable across Lua versions. Both math.*
    // and NMath.* share one host RNG and use the engine's fixed one-draw-per-call
    // modulo sampling (see PushRandomInt); streams are reproducible across engine
    // peers, not bit-identical to stock Lua.
    lua_newtable(L);
    PushHostClosure(L, self, &LuaHost::NMathRandom);
    lua_setfield(L, -2, "Random");
    PushHostClosure(L, self, &LuaHost::NMathRandomRange);
    lua_setfield(L, -2, "RandomRange");
    PushHostClosure(L, self, &LuaHost::NMathSeed);
    lua_setfield(L, -2, "Seed");
    PushHostClosure(L, self, &LuaHost::NMathTime);
    lua_setfield(L, -2, "Time");
    lua_setglobal(L, "NMath");
}

LuaHost::LuaHost() : impl_(std::make_unique<Impl>()) {}

LuaHost::~LuaHost() { Shutdown(); }

// Custom allocator with a hard memory cap: once Lua's footprint exceeds
// kLuaMemoryLimit the allocation fails and Lua raises a memory error, which
// CaptureError surfaces as a normal ScriptError (A5; JS backend parity).
void* LuaHost::Impl::AllocFn(void* ud, void* ptr, size_t osize, size_t nsize) {
    Impl* impl = static_cast<Impl*>(ud);
    if (nsize == 0) {
        if (ptr) {
            std::free(ptr);
            impl->memBytes -= osize;
        }
        return nullptr;
    }
    // For a fresh allocation Lua passes a type tag as osize; count it as 0.
    const size_t oldSize = ptr ? osize : 0;
    if (nsize > oldSize && impl->memBytes + (nsize - oldSize) > impl->memLimit) {
        return nullptr; // over budget: Lua turns this into a memory error
    }
    void* p = std::realloc(ptr, nsize);
    if (p) impl->memBytes += nsize - oldSize;
    return p;
}

// Installs the combined hook: the count mask (instruction budget) stays on
// for the lifetime of the state; line events ride along only while the
// debugger is active so plain script runs pay no per-line hook cost (B8).
void LuaHost::Impl::UpdateHookMask() {
    if (!L) return;
    const bool lineEvents = debuggerEnabled || stepInto;
    lua_sethook(L, &LuaHost::HookEntry,
                lineEvents ? (LUA_MASKCOUNT | LUA_MASKLINE) : LUA_MASKCOUNT,
                kLuaCountHookStep);
}

bool LuaHost::Init() {
    if (impl_->L) return true; // already initialized
    lua_State* L = lua_newstate(&Impl::AllocFn, impl_.get());
    if (!L) return false; // never leaks: nothing has been allocated yet
    impl_->L = L;
    // A fresh state starts with a fresh, fixed-seed RNG and a zero clock, so a
    // re-initialized host behaves like a newly created one.
    impl_->rng = core::Rng(kDefaultRngSeed);
    impl_->simClock = 0.0;
    impl_->instrCount = 0;
    impl_->memBytes = 0;
    lua_pushlightuserdata(L, this);
    lua_setfield(L, LUA_REGISTRYINDEX, "neon_lua_host");
    // Budget hook (count mask only; line events attach while debugging).
    impl_->UpdateHookMask();
    OpenSandboxedLibraries(L, this);
    return true;
}

void LuaHost::Shutdown() {
    if (impl_->L) {
        lua_close(impl_->L);
        impl_->L = nullptr;
    }
    impl_->hasChunk = false;
    impl_->lastError = {};
    impl_->instrCount = 0;
    impl_->memBytes = 0;
}

void LuaHost::CaptureError() {
    size_t len = 0;
    const char* msg = lua_tolstring(impl_->L, -1, &len);
    impl_->lastError.message.assign(msg ? msg : "unknown script error", len);
    impl_->lastError.line = ParseLineNumber(impl_->lastError.message);
    lua_pop(impl_->L, 1);
}

core::Result<Value> LuaHost::Fail(const std::string& message, int line) {
    impl_->lastError = {message, line};
    return core::Result<Value>::Err(message);
}

// Lua-side entry point for every registered native function. Upvalues: [1] is
// a lightuserdata pointing to the LuaHost, [2] is the registered name (string).
// While `fn` runs, the script arguments sit at stack indices 1..n, which is
// what ArgCount/GetArg read via the recorded frame count.
//
// Error discipline: this closure is a C++ function called from Lua's C code,
// and lua_error() longjmps back through Lua's setjmp frames, skipping C++
// destructors. lua_error() must therefore only be called when no nontrivial
// C++ local (a Value holding a string, a std::string) is alive. The fn call
// and its result therefore live in the inner scope below (the result is
// destroyed before any raise), and the error message is pushed straight from
// the Impl field, never copied into a local. C++ exceptions from `fn` are
// caught and funneled through the same path so they never cross Lua's setjmp
// frames (which would leave the state permanently corrupt).
int LuaHost::NativeCallClosure(lua_State* L) {
    LuaHost* self = static_cast<LuaHost*>(lua_touserdata(L, lua_upvalueindex(1)));
    const char* name = lua_tostring(L, lua_upvalueindex(2));
    if (!self || !name) return luaL_error(L, "invalid native function registration");

    // Copy the registration into a trivially destructible local so nothing
    // non-trivial stays alive across the lua_error below. Upvalue 3 caches a
    // pointer to the map entry (unordered_map nodes are address-stable and are
    // never erased while the host lives), so the hot path skips the by-name
    // hash lookup entirely.
    NativeFn nf;
    {
        auto* cached = static_cast<NativeFn*>(lua_touserdata(L, lua_upvalueindex(3)));
        if (cached != nullptr) {
            nf = *cached;
        } else {
            auto it = self->impl_->nativeFns.find(name);
            if (it == self->impl_->nativeFns.end())
                return luaL_error(L, "native function '%s' is not registered", name);
            nf = it->second;
        }
    }
    if (nf.fn == nullptr) return luaL_error(L, "native function '%s' has no implementation", name);

    self->impl_->frameArgCounts.push_back(lua_gettop(L));
    {
        Value result;
        try {
            result = nf.fn(*self, nf.user);
        } catch (const std::exception& e) {
            self->impl_->lastError = {e.what(), 0};
            self->impl_->nativeErrorMessage = e.what();
            self->impl_->nativeErrorPending = true;
        } catch (...) {
            const char* kMessage = "native function threw a non-std exception";
            self->impl_->lastError = {kMessage, 0};
            self->impl_->nativeErrorMessage = kMessage;
            self->impl_->nativeErrorPending = true;
        }
        if (!self->impl_->nativeErrorPending) {
            self->impl_->frameArgCounts.pop_back();
            PushValue(L, result); // no raise on this path; `result` is destroyed after return
            return 1;
        }
    } // `result` (and any string it held) is destroyed here, before the raise
    self->impl_->frameArgCounts.pop_back();
    self->impl_->nativeErrorPending = false;
    lua_pushlstring(L, self->impl_->nativeErrorMessage.data(),
                    self->impl_->nativeErrorMessage.size());
    return lua_error(L);
}

bool LuaHost::Load(const std::string& source) {
    if (!impl_->L) return false;
    std::string src = source;
    StripUtf8Bom(src);
    if (luaL_loadbuffer(impl_->L, src.data(), src.size(), "[neon]") != LUA_OK) {
        CaptureError();
        impl_->hasChunk = false;
        return false;
    }
    // Move the compiled chunk into the registry and pop it from the stack.
    lua_pushlightuserdata(impl_->L, const_cast<void*>(kChunkKey()));
    lua_pushvalue(impl_->L, -2);
    lua_rawset(impl_->L, LUA_REGISTRYINDEX);
    lua_pop(impl_->L, 1);
    impl_->hasChunk = true;
    impl_->lastError = {};
    return true;
}

bool LuaHost::CheckSyntax(const std::string& source) {
    if (!impl_->L) return false;
    std::string src = source;
    StripUtf8Bom(src);
    if (luaL_loadbuffer(impl_->L, src.data(), src.size(), "[neon]") != LUA_OK) {
        CaptureError();
        return false;
    }
    impl_->lastError = {};
    lua_pop(impl_->L, 1); // discard the compiled chunk: the loaded chunk is untouched
    return true;
}

core::Result<Value> LuaHost::Run() {
    if (!impl_->L) return Fail("script host is not initialized");
    if (!impl_->hasChunk) return Fail("no script chunk loaded");
    impl_->instrCount = 0; // fresh budget per invocation (A5)
    lua_pushlightuserdata(impl_->L, const_cast<void*>(kChunkKey()));
    lua_rawget(impl_->L, LUA_REGISTRYINDEX);
    if (lua_pcall(impl_->L, 0, 1, 0) != LUA_OK) {
        CaptureError();
        return Fail(impl_->lastError.message, impl_->lastError.line);
    }
    Value result = PopValue(impl_->L, -1);
    lua_pop(impl_->L, 1);
    impl_->lastError = {};
    return core::Result<Value>::Ok(result);
}

core::Result<Value> LuaHost::Call(const std::string& fn, const std::vector<Value>& args) {
    if (!impl_->L) return Fail("script host is not initialized");
    impl_->instrCount = 0; // fresh budget per invocation (A5)
    lua_getglobal(impl_->L, fn.c_str());
    if (!lua_isfunction(impl_->L, -1)) {
        lua_pop(impl_->L, 1);
        return Fail(fn + " is not a function");
    }
    for (const Value& v : args) PushValue(impl_->L, v);
    if (lua_pcall(impl_->L, static_cast<int>(args.size()), 1, 0) != LUA_OK) {
        CaptureError();
        return Fail(impl_->lastError.message, impl_->lastError.line);
    }
    Value result = PopValue(impl_->L, -1);
    lua_pop(impl_->L, 1);
    impl_->lastError = {};
    return core::Result<Value>::Ok(result);
}

core::Result<uint64_t> LuaHost::CaptureFunction(const std::string& name) {
    if (!impl_->L) return core::Result<uint64_t>::Err("script host is not initialized");
    lua_getglobal(impl_->L, name.c_str());
    if (!lua_isfunction(impl_->L, -1)) {
        lua_pop(impl_->L, 1);
        return core::Result<uint64_t>::Err(name + " is not a function");
    }
    // Park the function in the registry under registry[capturedKey][handle];
    // the handle stays valid even when a later chunk overwrites the global
    // name. Nested under one pointer key keeps integer handles far away from
    // Lua's reserved registry indices (1 = main thread, 2 = globals).
    const uint64_t key = ++impl_->nextFunctionKey;
    lua_pushlightuserdata(impl_->L, const_cast<void*>(kCapturedKey()));
    lua_rawget(impl_->L, LUA_REGISTRYINDEX);
    if (!lua_istable(impl_->L, -1)) {
        lua_pop(impl_->L, 1);
        lua_newtable(impl_->L);
        lua_pushlightuserdata(impl_->L, const_cast<void*>(kCapturedKey()));
        lua_pushvalue(impl_->L, -2);
        lua_rawset(impl_->L, LUA_REGISTRYINDEX);
    }
    lua_pushinteger(impl_->L, static_cast<lua_Integer>(key));
    lua_pushvalue(impl_->L, -3); // the function (below the table)
    // Stack here is [fn, table, key, fn2]: the captured table sits at -3.
    // lua_rawset pops key + value and stores into the table at the index.
    lua_rawset(impl_->L, -3);    // captured[key] = fn
    lua_pop(impl_->L, 1);        // the table
    lua_pop(impl_->L, 1);        // the global copy
    impl_->lastError = {};
    return core::Result<uint64_t>::Ok(key);
}

core::Result<Value> LuaHost::CallCaptured(uint64_t handle, const std::vector<Value>& args) {
    if (!impl_->L) return Fail("script host is not initialized");
    impl_->instrCount = 0; // fresh budget per invocation (A5)
    lua_pushlightuserdata(impl_->L, const_cast<void*>(kCapturedKey()));
    lua_rawget(impl_->L, LUA_REGISTRYINDEX);
    if (!lua_istable(impl_->L, -1)) {
        lua_pop(impl_->L, 1);
        return Fail("captured function registry is missing");
    }
    lua_pushinteger(impl_->L, static_cast<lua_Integer>(handle));
    lua_rawget(impl_->L, -2);
    lua_remove(impl_->L, -2); // drop the table, keep the function
    if (!lua_isfunction(impl_->L, -1)) {
        lua_pop(impl_->L, 1);
        return Fail("captured function handle is invalid");
    }
    for (const Value& v : args) PushValue(impl_->L, v);
    if (lua_pcall(impl_->L, static_cast<int>(args.size()), 1, 0) != LUA_OK) {
        CaptureError();
        return Fail(impl_->lastError.message, impl_->lastError.line);
    }
    Value result = PopValue(impl_->L, -1);
    lua_pop(impl_->L, 1);
    impl_->lastError = {};
    return core::Result<Value>::Ok(result);
}

core::Result<uint64_t> LuaHost::CaptureStackFunction(int index) {
    if (!impl_->L) return core::Result<uint64_t>::Err("script host is not initialized");
    const int stackIndex = index + 1; // binding arg index -> Lua stack index
    const int top = lua_gettop(impl_->L);
    if (stackIndex < 1 || stackIndex > top) return core::Result<uint64_t>::Err("bad stack index");
    if (!lua_isfunction(impl_->L, stackIndex)) {
        return core::Result<uint64_t>::Err("value at stack index is not a function");
    }
    const uint64_t key = ++impl_->nextFunctionKey;
    lua_pushlightuserdata(impl_->L, const_cast<void*>(kCapturedKey()));
    lua_rawget(impl_->L, LUA_REGISTRYINDEX);
    if (!lua_istable(impl_->L, -1)) {
        lua_pop(impl_->L, 1);
        lua_newtable(impl_->L);
        lua_pushlightuserdata(impl_->L, const_cast<void*>(kCapturedKey()));
        lua_pushvalue(impl_->L, -2);
        lua_rawset(impl_->L, LUA_REGISTRYINDEX);
    }
    lua_pushinteger(impl_->L, static_cast<lua_Integer>(key));
    lua_pushvalue(impl_->L, stackIndex);
    // Stack here is [fn, table, key, fn2]: the captured table sits at -3.
    lua_rawset(impl_->L, -3);
    lua_pop(impl_->L, 1); // the table
    impl_->lastError = {};
    return core::Result<uint64_t>::Ok(key);
}

void LuaHost::SetGlobal(const std::string& name, const Value& v) {
    if (!impl_->L) return;
    PushValue(impl_->L, v);
    lua_setglobal(impl_->L, name.c_str());
}

core::Result<Value> LuaHost::GetGlobal(const std::string& name) {
    if (!impl_->L) return Fail("script host is not initialized");
    lua_getglobal(impl_->L, name.c_str());
    Value v = PopValue(impl_->L, -1);
    lua_pop(impl_->L, 1);
    return core::Result<Value>::Ok(v);
}

void LuaHost::Register(const std::string& name, NativeFunction fn, void* user) {
    if (!impl_->L) return;
    impl_->nativeFns[name] = NativeFn{fn, user};
    lua_pushlightuserdata(impl_->L, this);
    lua_pushlstring(impl_->L, name.data(), name.size());
    lua_pushlightuserdata(impl_->L, &impl_->nativeFns[name]);
    lua_pushcclosure(impl_->L, &LuaHost::NativeCallClosure, 3);
    lua_setglobal(impl_->L, name.c_str());
}

void LuaHost::RegisterField(const std::string& tableName, const std::string& fieldName,
                            NativeFunction fn, void* user) {
    if (!impl_->L) return;
    // Look up the closure by its fully qualified name so fields of different
    // tables cannot collide (the closure's name upvalue is the dotted key).
    const std::string fullName = tableName + "." + fieldName;
    impl_->nativeFns[fullName] = NativeFn{fn, user};
    // Dotted paths ("A.B.C") walk/create nested tables so namespaced APIs
    // like NeonEditor.ui.Button register as real Lua tables. LUA_RIDX_GLOBALS
    // is a REGISTRY pseudo-index; rawgeti reads the actual globals table.
    // Absolute indices (counted from the stack bottom) keep every get/set
    // unambiguous regardless of how many tables were walked.
    lua_rawgeti(impl_->L, LUA_REGISTRYINDEX, LUA_RIDX_GLOBALS);
    int tableIdx = 1;
    size_t start = 0;
    for (size_t i = 0; i <= tableName.size(); ++i) {
        if (i < tableName.size() && tableName[i] != '.') continue;
        const std::string seg = tableName.substr(start, i - start);
        start = i + 1;
        if (seg.empty()) continue;
        lua_getfield(impl_->L, tableIdx, seg.c_str());
        if (!lua_istable(impl_->L, -1)) {
            lua_pop(impl_->L, 1);
            lua_newtable(impl_->L);
            lua_pushvalue(impl_->L, -1);
            lua_setfield(impl_->L, tableIdx, seg.c_str()); // parent[seg] = new table
        }
        tableIdx = lua_gettop(impl_->L); // the walked child is now current
    }
    lua_pushlightuserdata(impl_->L, this);
    lua_pushlstring(impl_->L, fullName.data(), fullName.size());
    lua_pushlightuserdata(impl_->L, &impl_->nativeFns[fullName]);
    lua_pushcclosure(impl_->L, &LuaHost::NativeCallClosure, 3);
    lua_setfield(impl_->L, tableIdx, fieldName.c_str());
    lua_pop(impl_->L, tableIdx); // current table + ancestors + globals
}

int LuaHost::ArgCount() const {
    if (impl_->frameArgCounts.empty()) return 0;
    return impl_->frameArgCounts.back();
}

Value LuaHost::GetArg(int index) const {
    if (impl_->frameArgCounts.empty()) return Value::Nil();
    int argCount = impl_->frameArgCounts.back();
    if (index < 0 || index >= argCount) return Value::Nil();
    return PopValue(impl_->L, index + 1); // Lua arguments start at stack index 1
}

void LuaHost::SetError(const std::string& message) {
    impl_->nativeErrorPending = true;
    impl_->nativeErrorMessage = message;
    impl_->lastError = {message, 0};
}

const ScriptError& LuaHost::LastError() const { return impl_->lastError; }

bool LuaHost::HasFunction(const std::string& fn) const {
    if (!impl_->L) return false;
    lua_getglobal(impl_->L, fn.c_str());
    bool isFunction = lua_isfunction(impl_->L, -1) != 0;
    lua_pop(impl_->L, 1);
    return isFunction;
}

void LuaHost::SetRngSeed(uint64_t seed) { impl_->rng = core::Rng(seed); }

void LuaHost::SetSimClock(double seconds) { impl_->simClock = seconds; }

// math.random(): [0,1); math.random(n): integer [1,n]; math.random(m,n):
// integer [m,n]; math.random(0): full random integer. Matches Lua 5.4's calling
// conventions (arity, ranges, "interval is empty" error) but the integer path
// uses the engine's fixed one-draw-per-call modulo sampling, so streams are
// deterministic across engine peers yet not bit-identical to stock Lua's
// math.random(m,n).
int LuaHost::MathRandom(lua_State* L) {
    LuaHost* self = static_cast<LuaHost*>(lua_touserdata(L, lua_upvalueindex(1)));
    if (!self) return luaL_error(L, "invalid sandbox closure");
    uint64_t rv = self->impl_->rng.Next(); // always one draw per call, like stock Lua
    switch (lua_gettop(L)) {
        case 0:
            lua_pushnumber(L, RngFloat01(rv));
            return 1;
        case 1: {
            lua_Integer up = luaL_checkinteger(L, 1);
            if (up == 0) {
                lua_pushinteger(L, static_cast<lua_Integer>(rv));
                return 1;
            }
            return PushRandomInt(L, rv, 1, up);
        }
        case 2: {
            lua_Integer low = luaL_checkinteger(L, 1);
            lua_Integer up = luaL_checkinteger(L, 2);
            return PushRandomInt(L, rv, low, up);
        }
        default:
            return luaL_error(L, "wrong number of arguments");
    }
}

// math.randomseed(x) reseeds the host RNG deterministically. With no argument,
// stock Lua 5.4 reseeds from wall time; the sandbox reseeds from the fixed
// default constant instead, keeping every stream reproducible. Documented
// deviations from stock Lua 5.4: only the first argument is used (a second
// seed argument is accepted and ignored) and one value is returned rather than
// two, because the host RNG has a single 64-bit state.
int LuaHost::MathRandomSeed(lua_State* L) {
    LuaHost* self = static_cast<LuaHost*>(lua_touserdata(L, lua_upvalueindex(1)));
    if (!self) return luaL_error(L, "invalid sandbox closure");
    lua_Integer seed = lua_gettop(L) >= 1
        ? luaL_checkinteger(L, 1)
        : static_cast<lua_Integer>(kDefaultRngSeed);
    self->impl_->rng = core::Rng(static_cast<uint64_t>(seed));
    lua_pushinteger(L, seed);
    return 1;
}

// NMath.Random shares the host RNG with math.random, so mixing both in one
// stream stays deterministic.
int LuaHost::NMathRandom(lua_State* L) { return MathRandom(L); }

int LuaHost::NMathRandomRange(lua_State* L) {
    LuaHost* self = static_cast<LuaHost*>(lua_touserdata(L, lua_upvalueindex(1)));
    if (!self) return luaL_error(L, "invalid sandbox closure");
    uint64_t rv = self->impl_->rng.Next();
    switch (lua_gettop(L)) {
        case 1: {
            lua_Integer up = luaL_checkinteger(L, 1);
            return PushRandomInt(L, rv, 1, up);
        }
        case 2: {
            lua_Integer low = luaL_checkinteger(L, 1);
            lua_Integer up = luaL_checkinteger(L, 2);
            return PushRandomInt(L, rv, low, up);
        }
        default:
            return luaL_error(L, "RandomRange expects 1 or 2 arguments");
    }
}

int LuaHost::NMathSeed(lua_State* L) {
    LuaHost* self = static_cast<LuaHost*>(lua_touserdata(L, lua_upvalueindex(1)));
    if (!self) return luaL_error(L, "invalid sandbox closure");
    lua_Integer seed = lua_gettop(L) >= 1
        ? luaL_checkinteger(L, 1)
        : static_cast<lua_Integer>(kDefaultRngSeed);
    self->impl_->rng = core::Rng(static_cast<uint64_t>(seed));
    // Returns the applied seed, mirroring math.randomseed, so scripts can
    // observe/replay the reseed value.
    lua_pushinteger(L, seed);
    return 1;
}

int LuaHost::NMathTime(lua_State* L) {
    LuaHost* self = static_cast<LuaHost*>(lua_touserdata(L, lua_upvalueindex(1)));
    if (!self) return luaL_error(L, "invalid sandbox closure");
    lua_pushnumber(L, self->impl_->simClock);
    return 1;
}

// print(...) -> core::Log(Info). Arguments are tostring'd and tab-joined on the
// Lua stack (lua_concat never raises for strings), so no nontrivial C++ local
// is alive across the raising luaL_tolstring conversions. The log write itself
// goes through SafeLog so an exception from core::Log (allocation, user sinks)
// is contained instead of unwinding through Lua's setjmp frames.
int LuaHost::Print(lua_State* L) {
    LuaHost* self = static_cast<LuaHost*>(lua_touserdata(L, lua_upvalueindex(1)));
    if (!self) return luaL_error(L, "invalid sandbox closure");
    int n = lua_gettop(L);
    if (n > 0) {
        int count = 0;
        for (int i = 1; i <= n; ++i) {
            luaL_tolstring(L, i, nullptr); // pushes tostring(value at i)
            if (i > 1) lua_pushliteral(L, "\t");
            count += (i > 1 ? 2 : 1);
        }
        lua_concat(L, count);
        const char* msg = lua_tostring(L, -1);
        SafeLog(msg ? msg : "");
        lua_pop(L, 1);
    } else {
        SafeLog("");
    }
    return 0;
}

// Combined hook entry (A5/B8): count events enforce the instruction budget;
// line events forward to the debugger hook. The line mask is only installed
// while the debugger is active (see Impl::UpdateHookMask), so regular script
// execution never pays the per-line hook cost anymore.
void LuaHost::HookEntry(lua_State* L, lua_Debug* ar) {
    if (!ar) return;
    if (ar->event == LUA_HOOKCOUNT) {
        lua_getfield(L, LUA_REGISTRYINDEX, "neon_lua_host");
        LuaHost* self = static_cast<LuaHost*>(lua_touserdata(L, -1));
        lua_pop(L, 1);
        if (self && self->impl_ && self->impl_->instrBudget != 0 &&
            ++self->impl_->instrCount > self->impl_->instrBudget) {
            luaL_error(L, "script instruction budget exceeded (runaway script aborted)");
        }
        return;
    }
    DebugHook(L, ar);
}

// Debugger line hook (P1-2): line events arrive only while the debugger is
// active (Impl::UpdateHookMask installs the line mask). On a breakpoint line
// (or the first line after a step-resume) it latches paused_ and snapshots
// locals + callstack.
void LuaHost::DebugHook(lua_State* L, lua_Debug* ar) {
    if (!ar || ar->event != LUA_HOOKLINE) return;
    lua_getfield(L, LUA_REGISTRYINDEX, "neon_lua_host");
    LuaHost* self = static_cast<LuaHost*>(lua_touserdata(L, -1));
    lua_pop(L, 1);
    if (!self || !self->impl_) return;
    Impl& impl = *self->impl_;
    if ((!impl.debuggerEnabled && !impl.stepInto) || impl.paused) return;

    lua_getinfo(L, "S", ar);
    const char* source = ar->source ? ar->source : "";
    const int line = ar->currentline;
    const std::string topName = ar->short_src ? ar->short_src : "?";
    lua_pop(L, 3);  // source, short_src, what

    bool hit = false;
    if (impl.stepInto) {
        hit = true;
        impl.stepInto = false;
    } else {
        auto it = impl.breakpoints.find(impl.currentScript);
        if (it != impl.breakpoints.end() && it->second.count(line) != 0) hit = true;
    }
    if (!hit) return;

    impl.paused = true;
    impl.pausedFrame.script = source;
    impl.pausedFrame.line = line;
    CaptureDebugFrame(L, ar, source, topName, line, impl.pausedFrame);
}

void LuaHost::CaptureDebugFrame(lua_State* L, lua_Debug* ar, const std::string& script,
                                const std::string& topName, int line,
                                IScriptHost::DebugFrame& out) {
    out.script = script;
    out.line = line;
    out.locals.clear();
    out.callstack.clear();
    out.callstack.push_back(topName);
    (void)ar;
    // Locals of the frame that triggered the hook. A FRESH getstack ar is
    // required: the hook's own lua_Debug only carries the info getinfo("S")
    // requested and cannot drive getlocal on this Lua 5.4 build. No getinfo
    // calls happen here (they raise inside this hook context).
    lua_Debug ar2;
    if (lua_getstack(L, 0, &ar2)) {
        int i = 1;
        const char* name = nullptr;
        while ((name = lua_getlocal(L, &ar2, i)) != nullptr) {
            std::string value;
            switch (lua_type(L, -1)) {
                case LUA_TNUMBER: {
                    char buf[64];
                    std::snprintf(buf, sizeof(buf), "%.7g", lua_tonumber(L, -1));
                    value = buf;
                    break;
                }
                case LUA_TBOOLEAN:
                    value = lua_toboolean(L, -1) ? "true" : "false";
                    break;
                case LUA_TSTRING:
                    value = lua_tostring(L, -1);
                    break;
                case LUA_TNIL:
                    value = "nil";
                    break;
                default:
                    value = lua_typename(L, lua_type(L, -1));
                    break;
            }
            out.locals.push_back({name, value});
            lua_pop(L, 1);
            ++i;
        }
    }
}

void LuaHost::SetScriptBreakpoints(const std::string& path, const std::vector<int>& lines) {
    if (!impl_) return;
    std::set<int> set(lines.begin(), lines.end());
    impl_->breakpoints[path] = std::move(set);
    impl_->debuggerEnabled = !impl_->breakpoints.empty();
    impl_->UpdateHookMask();
}

void LuaHost::SetCurrentScript(const std::string& path) {
    if (impl_) impl_->currentScript = path;
}

void LuaHost::SetDebuggerEnabled(bool enabled) {
    if (!impl_) return;
    impl_->debuggerEnabled = enabled;
    impl_->UpdateHookMask();
}

bool LuaHost::DebuggerPaused() const { return impl_ && impl_->paused; }

const IScriptHost::DebugFrame& LuaHost::PausedFrame() const {
    static const IScriptHost::DebugFrame kEmpty;
    return impl_ ? impl_->pausedFrame : kEmpty;
}

void LuaHost::DebuggerResume(bool stepInto) {
    if (!impl_) return;
    impl_->paused = false;
    impl_->stepInto = stepInto;
    impl_->UpdateHookMask();
}

void LuaHost::SetInstructionBudget(uint64_t budget) {
    if (impl_) impl_->instrBudget = budget;
}

void LuaHost::SetMemoryLimit(size_t bytes) {
    if (impl_) impl_->memLimit = bytes;
}

} // namespace neon::script
