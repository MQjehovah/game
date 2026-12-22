#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <string>

#include "neon/core/log.hpp"
#include "game_server.hpp"
#include "neon/core/crash.hpp"

#if defined(_WIN32)
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#else
#include <unistd.h>
#endif

namespace {

// Platform-native pause (the toolchain has no std::this_thread support).
void SleepMs(unsigned ms) {
#if defined(_WIN32)
    ::Sleep(ms);
#else
    usleep(ms * 1000u);
#endif
}

void PrintUsage(const char* prog) {
    std::printf(
        "Usage: %s [--port N] --scene FILE [options]\n"
        "  --port N      UDP port to bind (default 26000; 0 = OS ephemeral)\n"
        "  --scene FILE  scene JSON file to load (required)\n"
        "  --pack FILE   game.pack to serve via VFS (scene = game.json startScene;\n"
        "                clients and server then share one artifact)\n"
        "  --scripts DIR base dir for assets/{scripts,behaviors,prefabs} (default: scene's dir)\n"
        "  --assets DIR  asset base dir (unused headless; kept for parity)\n"
        "  --ticks N     run exactly N fixed 60Hz simulation steps then exit 0\n"
        "  --seed N      deterministic simulation seed (default: fixed constant)\n"
        "  --physics B   physics backend: 'jolt' (default when compiled) or\n"
        "                'custom' (deterministic sphere/AABB solver)\n"
        "  --loopback    bind 127.0.0.1 instead of 0.0.0.0\n"
        "  --auth-secret S  require HMAC login challenge-response with secret S\n"
        "  --delta-snapshots  send reliable delta snapshots (changed entities only)\n"
        "  --help        show this help\n",
        prog);
}

// Parent directory of a path ("a/b/c.json" -> "a/b", "scene.json" -> ".").
std::string DirName(const std::string& path) {
    const size_t slash = path.find_last_of("/\\");
    if (slash == std::string::npos) return ".";
    return path.substr(0, slash);
}

// Loose-scene script base. Scenes authored by the editor live under a
// project's assets/ content root (assets/scenes/x.json) while scripts resolve
// as "assets/..." from the PROJECT root, so walk up to the nearest ancestor
// containing game.json and use it as the base. A truly loose scene (no
// project) keeps the old behavior: scripts sit next to the scene file.
std::string ScriptBaseForLooseScene(const std::string& scenePath) {
    const std::string fallback = DirName(scenePath);
    std::string dir = fallback;
    for (int i = 0; i < 8; ++i) {
        if (std::ifstream(dir + "/game.json", std::ios::binary).is_open()) return dir;
        const size_t slash = dir.find_last_of("/\\");
        if (slash == std::string::npos || slash == 0) break;
        dir = dir.substr(0, slash);
    }
    return fallback;
}

} // namespace

// Headless authoritative server (T6.3). No window, no GL, no audio: it binds a
// UDP socket, runs the data-driven scene (scripts + BT + physics) at a fixed
// 60Hz step, and broadcasts MsgSnapshot to every connected client. With
// --ticks N it runs exactly N simulation steps and exits 0 (smoke test).
int main(int argc, char** argv) {
    neon::core::InstallCrashHandler();
    neon::server::GameServer::Config cfg;
    std::string scenePath;
    std::string scriptsDir;
    int ticksLimit = 0;
    bool deltaSnapshots = false;

    for (int i = 1; i < argc; ++i) {
        const std::string arg = argv[i];
        auto value = [&](const char* name) -> const char* {
            if (i + 1 < argc) return argv[++i];
            std::printf("error: missing value for %s\n", name);
            return nullptr;
        };
        if (arg == "--help") {
            PrintUsage(argv[0]);
            return 0;
        } else if (arg == "--port") {
            const char* v = value("--port");
            if (v) cfg.port = static_cast<uint16_t>(std::atoi(v));
        } else if (arg == "--scene") {
            const char* v = value("--scene");
            if (v) scenePath = v;
        } else if (arg == "--pack") {
            const char* v = value("--pack");
            if (v) cfg.packPath = v;
        } else if (arg == "--scripts") {
            const char* v = value("--scripts");
            if (v) scriptsDir = v;
        } else if (arg == "--assets") {
            const char* v = value("--assets");
            if (v) cfg.assetBaseDir = v;
        } else if (arg == "--ticks") {
            const char* v = value("--ticks");
            if (v) ticksLimit = std::atoi(v);
        } else if (arg == "--seed") {
            const char* v = value("--seed");
            if (v) cfg.rngSeed = std::strtoull(v, nullptr, 10);
        } else if (arg == "--physics") {
            const char* v = value("--physics");
            if (v) cfg.physicsBackend = v;
        } else if (arg == "--loopback") {
            cfg.loopback = true;
        } else if (arg == "--auth-secret") {
            const char* v = value("--auth-secret");
            if (v) cfg.authSecret = v;
        } else if (arg == "--delta-snapshots") {
            deltaSnapshots = true;
        } else {
            std::printf("error: unknown option '%s'\n", arg.c_str());
            PrintUsage(argv[0]);
            return 2;
        }
    }

    if (scenePath.empty() && cfg.packPath.empty()) {
        std::printf("error: --scene <file> (or --pack <file>) is required\n");
        PrintUsage(argv[0]);
        return 2;
    }
    cfg.sceneJsonPath = scenePath; // loose: file path; pack: virtual path ("" ok)
    // MOBA default: snapshots off the reliable window. --delta-snapshots opts
    // into reliable deltas instead (requires in-order delivery for baselines).
    cfg.deltaSnapshots = deltaSnapshots;
    cfg.unreliableSnapshots = !deltaSnapshots;
    if (cfg.packPath.empty() && scriptsDir.empty()) scriptsDir = ScriptBaseForLooseScene(scenePath);
    cfg.scriptBaseDir = scriptsDir;

    neon::server::GameServer server;
    if (!server.Start(cfg)) {
        NEON_LOG_ERROR("server: failed to start; exiting");
        return 1;
    }
    // Authoritative MOBA mode: scripts read this to consume client commands
    // (NetCommand) instead of local input.
    server.GameVars().Set("netRole", neon::script::Value::Str("server"));
    NEON_LOG_INFO("server: port=%u scene='%s' scripts='%s' ticks=%d%s", server.Port(),
                  scenePath.c_str(), scriptsDir.c_str(), ticksLimit,
                  cfg.loopback ? " loopback" : "");

    // Real-time clock (D7): Step runs AT MOST ONE fixed tick per call and the
    // accumulator residual drains on later calls, so pacing `now` by the real
    // steady clock yields exactly 60 ticks/second. The previous virtual clock
    // (+17ms per iteration against a 16ms sleep) drifted at ~63.75Hz, a ~6%
    // mismatch with the clients' fixed step. `--ticks N` still stops at
    // exactly N ticks, now paced by wall time (N/60 seconds).
    const auto t0 = std::chrono::steady_clock::now();
    while (ticksLimit <= 0 || server.CurrentTick() < static_cast<uint32_t>(ticksLimit)) {
        const uint64_t now = static_cast<uint64_t>(
            std::chrono::duration_cast<std::chrono::milliseconds>(
                std::chrono::steady_clock::now() - t0)
                .count());
        server.Step(now);
        if (ticksLimit > 0 && server.CurrentTick() >= static_cast<uint32_t>(ticksLimit)) break;
        SleepMs(1); // fine-grained so the accumulator can drain precisely
    }

    NEON_LOG_CAT(neon::core::LogCategory::Net, neon::core::LogLevel::Info,
                 "server: reached tick %u (%u clients) and stopped", server.CurrentTick(),
                 server.ClientCount());
    server.Shutdown();
    return 0;
}
