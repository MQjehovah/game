#pragma once

#include <cstdint>
#include <map>
#include <set>
#include <string>
#include <unordered_map>
#include <vector>

#include "neon/core/result.hpp"
#include "neon/ecs/world.hpp"
#include "neon/io/vfs.hpp"
#include "neon/kernel/kernel.hpp"
#include "neon/modules/subsystem_modules.hpp"
#include "neon/net/protocol.hpp"
#include "neon/net/reliable.hpp"
#include "neon/net/rpc.hpp"
#include "neon/net/socket.hpp"
#include "neon/scene/game_runtime.hpp"
#include "neon/script/gamevars.hpp"
#include "aoi.hpp"
#include "net_input.hpp"
#include "scripted_input.hpp"

namespace neon::server {

// Thin alias onto the canonical shared encoder (neon::net::EncodeBody). Kept
// for call-site readability; the implementation lives in the engine so the
// client player and the tests can never drift from the server's wire layout.
template <typename T>
std::vector<uint8_t> EncodeBody(const T& msg) {
    return net::EncodeBody(msg);
}

// Strict key ordering for std::map<NetAddress, ...> (host, then port).
struct NetAddrLess {
    bool operator()(const net::NetAddress& a, const net::NetAddress& b) const {
        if (a.host != b.host) return a.host < b.host;
        return a.port < b.port;
    }
};

// Headless authoritative server (T6.3): owns a sim-only GameRuntime and
// replicates it over UDP to connected clients.
//
// Loop model: the host calls Step(nowMs) with a monotonic clock (wall time in
// neon_server, a deterministic fake clock in tests). Each Step pumps inbound
// datagrams, runs at most ONE 60Hz fixed simulation step (the accumulator
// residual carries over and drains on later calls), and broadcasts
// MsgSnapshot (entity positions) to every client. Callers that count ticks
// (e.g. neon_server's --ticks N) get an exact count: a Step never produces a
// second tick from the accumulator residual. No threads, no window, no
// GL/audio — pure simulation + UDP.
//
// SNAPSHOT SIZE CAP: the reliable transport caps every frame at
// Config().maxFrameBytes (~1200 bytes), so a full-list snapshot fits roughly
// 48 entities before ReliableChannel::Send refuses it. Such snapshots are
// dropped (counted in SnapshotTooBig(), logged at Warn, throttled) — a client
// simply stays on its last received state.
//
// AOI (T6.5): snapshots are per-client and contain only the entities inside
// the client's interest set — the (2r+1)^2 cells around its controlled entity.
// Entities entering the set are announced with MsgSpawn, entities leaving with
// MsgDespawn (diffed against the client's last interest set); the controlled
// entity is always included. This keeps per-client snapshots small even in
// worlds much larger than the ~48-entity frame cap.
//
// Client flow: the first MsgJoin from an unknown address creates a Client
// (ReliableChannel wired to that address) and answers MsgWelcome{clientId,
// tick}. Subsequent MsgInput/MsgPing from that address update the client's
// last input / get a pong. A client with no packets for clientTimeoutMs (or
// whose reliable channel times out) is disconnected.
//
// INPUT MODEL (v2, multi-player): every client owns a NetInput fed by ITS
// MsgInput. A scene opts in by defining on_player_join(clientId): the server
// calls it when a client is admitted, the script spawns that client's player
// and calls BindPlayerToClient(player, clientId), and the runtime then routes
// the client's input to that entity's script via per-entity input resolution.
// Scenes without on_player_join keep the v1 single-controller fallback: the
// first client's input drives the shared NetInput every script reads, and the
// next client is promoted if the controller disconnects.
//
// DETERMINISM: the runtime uses the deterministic Lua sandbox (T2.4) seeded by
// Config::rngSeed, the fixed tick drives all script/BT/physics updates, and
// the snapshot/entity iteration order is stable — identical inputs + identical
// Step(nowMs) sequences produce identical world state and snapshot streams.
class GameServer {
public:
    struct Config {
        uint16_t port = 26000;
        bool loopback = false;           // bind 127.0.0.1 instead of 0.0.0.0 (tests)
        std::string sceneJsonPath;       // scene JSON file to load (used when sceneJson is empty)
        std::string sceneJson;           // inline scene JSON (overrides sceneJsonPath)
        // game.pack to serve via VFS (client/server share one artifact). When
        // set, sceneJsonPath is treated as a VIRTUAL path inside the pack (or
        // empty -> game.json startScene).
        std::string packPath;
        std::string scriptBaseDir;       // base dir for assets/{scripts,behaviors,prefabs}
        std::string assetBaseDir;        // asset root (unused headless; parity with player)
        // Physics backend for the authoritative simulation. Defaults to "jolt"
        // when Jolt is compiled in so the server matches the client player's
        // rigid-body simulation (packaged neon_game runs Jolt); "custom" keeps
        // the deterministic sphere/AABB solver (e.g. for cross-platform
        // bit-exact determinism requirements). Unknown values fall back to
        // "custom" inside GameRuntime.
#ifdef NEON_ENABLE_JOLT
        std::string physicsBackend = "jolt";
#else
        std::string physicsBackend = "custom";
#endif
        uint64_t rngSeed = 20260821u;    // fixed: the sim is reproducible
        uint64_t clientTimeoutMs = 30000; // disconnect a client silent this long (tolerates asset-load stalls)
        uint32_t snapshotEveryTicks = 2; // broadcast a snapshot every N fixed ticks
        // Send snapshots UNRELIABLY (0xF5-marked raw datagrams) instead of over
        // the reliable channel. State snapshots don't need reliability (the next
        // supersedes a lost one) and keeping them off the reliable window avoids
        // the data/ack window deadlock that drops slow clients. Off by default
        // so unit tests keep the deterministic reliable stream.
        bool unreliableSnapshots = false;
        // B13: reliable delta snapshots (changed/removed entities against the
        // client's last acknowledged-in-order snapshot). Only effective when
        // unreliableSnapshots is false; oversized deltas fall back to full or
        // fragmented MsgSnapshot.
        bool deltaSnapshots = false;
        int maxClients = 64;
        // P2-4 anti-cheat: max inputs per second per client, and how many
        // violations before the client is kicked + banned.
        uint32_t maxInputsPerSecond = 120;
        uint32_t maxViolations = 3;
        // AOI (T6.5): each client's snapshot contains only the entities in the
        // (2*aoiRadiusCells+1)^2 cells centered on its controlled entity, in a
        // grid of aoiCellSize world units. Defaults replicate a 96x96-unit
        // area around the player (the demo scene); scenes with entities spread
        // wider only replicate the nearby ones.
        float aoiCellSize = AoiGrid::kDefaultCellSize;
        int aoiRadiusCells = 1;
        // D3 session auth: when non-empty, MsgLogin must answer a single-use
        // server nonce with HMAC-SHA256(secret, name|clientVersion|nonce).
        // Empty keeps the v0 anonymous login path (tests / trusted LAN).
        std::string authSecret;
        uint64_t authChallengeWindowMs = 30000;
    };

    bool Start(const Config& cfg);
    void Step(uint64_t nowMs);
    void Shutdown();

    bool Running() const { return running_; }
    uint16_t Port() const; // bound local UDP port (0 until Start)
    uint32_t ClientCount() const { return static_cast<uint32_t>(clients_.size()); }
    uint32_t CurrentTick() const { return match_ ? match_->tick : 0; }
    // G3-4: the fixed-tick rewind currently applied to hit tests (derived
    // from the most latent live client's RTT). Observability for tests/admin.
    uint32_t AutoLagCompTicks() const {
        return match_ ? match_->runtime.AutoLagCompTicks() : 0;
    }
    uint64_t ControllerClientId() const;
    // Total anonymous accounts assigned so far (T6.6). A monotonically
    // increasing counter: every accepted MsgLogin bumps it, so it is also the
    // next account id (0 before any login).
    uint64_t AccountCount() const { return nextAccountId_; }
    // The stable entity key every client's AOI is centered on: the script
    // entity of kind "player" if the scene spawned one, else the first script
    // (CTransformBind) entity, else 0 (clients then focus on the world origin).
    uint64_t ControlledEntityKey();
    script::GameVars& GameVars() { return match_->runtime.GameVars(); }
    ecs::World& World() { return match_->runtime.World(); }

    // Snapshot replication stats (admin/tests). SnapshotTooBig counts
    // snapshots dropped because they exceeded the ~1200-byte frame cap (see
    // the loop-model comment); SnapshotDrops counts snapshots the reliable
    // channel refused for other reasons (e.g. a client's send window full).
    uint64_t SnapshotTooBig() const { return match_ ? match_->snapshotTooBig : 0; }
    uint64_t SnapshotDrops() const { return match_ ? match_->snapshotDrops : 0; }

    // T6.7 test/demo injection: when non-empty, the controller input comes from
    // this fixed scripted sequence instead of a socket client (the
    // deterministic-acceptance path; no clients are needed). The input whose
    // tick equals the current fixed step drives that step. Ignored once empty
    // (default: the normal v1 client-controller path).
    void SetScriptedInputs(std::vector<ScriptedInput> inputs) {
        match_->scriptedInputs = std::move(inputs);
    }

private:
    struct Match;
    struct Client {
        net::NetAddress addr;
        net::ReliableChannel chan;
        uint64_t clientId = 0;
        uint64_t accountId = 0; // v0 anonymous account (T6.6); 0 = not logged in
        std::string name;  // P2-4: display name (used for name-based bans)
        uint64_t lastSeenMs = 0;
        uint64_t lastSnapshotTick = 0; // B13: last snapshot tick actually sent
        // B13 delta baseline: entity states the client is known to hold.
        std::unordered_map<uint64_t, net::SnapshotEntity> lastSentState;
        uint32_t lastSentSnapshotTick = 0;
        uint64_t rttMs = 0; // G3-4: last measured round-trip (ping), for lag comp
        net::MsgInput lastInput;
        NetInput input; // per-client input state fed by THIS client's MsgInput
        bool hasInput = false;
        bool joinedGame = false; // on_player_join fired once (after Welcome)
        // AOI: the entity ids replicated to this client's last snapshot.
        // Spawn/despawn diffs are computed against this set, so each client
        // gets exactly the entities it has not seen yet / has lost.
        std::set<uint64_t> lastInterest;
        std::string room;  // P2-4: room membership ("" = lobby)
        uint32_t dropLogCount = 0; // throttles the deferred-snapshot log
        // P2-4 anti-cheat: input-rate limiting counters.
        uint32_t inputsThisWindow = 0;
        uint64_t inputWindowStartMs = 0;
        uint32_t violations = 0;
        // D3 login auth challenge state (single-use nonce).
        uint64_t authNonce = 0;
        uint64_t authChallengeAtMs = 0;
    };

    void PumpNetwork(uint64_t nowMs);
    void OnClientMessage(const net::NetAddress& addr, const net::DecodedMessage& msg);
    void HandleJoin(const net::NetAddress& addr, const net::MsgJoin& join);
    void AdmitClient(const net::NetAddress& addr, const std::string& name,
                     uint32_t version);
    void HandleLogin(const net::NetAddress& addr, const net::MsgLogin& login);
    void HandleInput(const net::NetAddress& addr, const net::MsgInput& input);
    void HandlePing(const net::NetAddress& addr, const net::MsgPing& ping);
    // P2-4 production RPC: dispatch + room management over MsgRpc.
    void SetupRpc();
    void HandleRpc(const net::NetAddress& addr, const net::MsgRpc& rpc);
    void SendRpc(Client& c, const std::string& name, const std::string& argsJson);
    void BroadcastRoom(const std::string& room, const std::string& name,
                       const std::string& argsJson);
    // Lobby: start the (single) match for `room` — 2 players => 1v1, 1 player
    // => vs AI. Calls the script's on_match_start(blueClientId, redClientId|0)
    // and notifies each member of their side.
    void StartRoomMatch(const std::string& room);
    std::vector<Client*> ClientsInRoom(const std::string& room);
    Client* ClientById(uint64_t id);
    void SendWelcome(Client& c);
    void SendLoginOk(Client& c);
    void SendAuthChallenge(Client& c);
    uint64_t NextAuthNonce();
    void SendCharList(Client& c);
    void SendPong(Client& c, uint64_t sendTime);
    void SendDespawn(Client& c, uint64_t entityId);
    void ApplyControllerInput(Match& m);
    void BroadcastSnapshot(Match& m);
    // Per-match setup (kernel + runtime + script hooks). Used for the default
    // match at Start and for each room match in StartRoomMatch.
    bool InitMatch(Match& m, const std::string& sceneJson, bool packMode);
    // The match that serves `c`: its room's match when started, else the
    // default match.
    Match* MatchForClient(const Client& c);
    uint64_t ControlledEntityKey(Match& m);
    void TickChannels(uint64_t nowMs);
    void DropTimedOutClients(uint64_t nowMs);
    void RemoveClient(const net::NetAddress& addr);
    uint64_t EntityKey(ecs::Entity e) const;
    // The NetInput of the client with `clientId` (nullptr when disconnected).
    NetInput* ClientInputById(uint64_t clientId);
    // G3-4: converts a measured RTT to the fixed-tick rewind used by hit
    // tests (half-RTT = one-way latency, clamped to the pose-history depth).
    uint32_t LagTicksForRtt(uint64_t rttMs) const;

    Config cfg_;
    net::UdpSocket sock_;
    net::MessageCodec codec_; // decodes datagrams from unknown senders (join path)
    // Per-match state (S1: one default match; S2: one Match per room). All the
    // per-simulation state lives here so several matches can coexist.
    struct Match {
        std::unique_ptr<kernel::Kernel> kernel; // physics + script services
        scene::GameRuntime runtime;
        std::shared_ptr<io::MountStack> packVfs; // pack VFS (outlives runtime)
        NetInput controllerInput;                // fed by the controller client
        std::vector<ScriptedInput> scriptedInputs; // T6.7 scripted-controller path
        std::unordered_map<uint64_t, uint64_t> entityClientIds; // entity key -> client
        AoiGrid grid;                            // AOI cell index per broadcast
        uint32_t tick = 0;
        double accumulator = 0.0;
        uint64_t snapshotTooBig = 0; // snapshots dropped for exceeding the cap
        uint64_t snapshotDrops = 0;  // snapshots dropped for send failures
        std::string room;            // "" = default match
    };
    std::unique_ptr<Match> match_; // default match (client with no started room)
    // Per-room matches (multi-match). Each owns its own runtime + clients.
    std::map<std::string, std::unique_ptr<Match>> roomMatches_;
    std::string sceneJson_; // cached scene JSON, reused for new room matches
    bool packMode_ = false; // scene came from a pack (VFS)
    std::map<net::NetAddress, Client, NetAddrLess> clients_;
    std::set<std::string> startedRooms_; // rooms whose match already began
    bool matchActive_ = false;
    std::string activeRoom_;
    net::RpcDispatcher rpc_;
    // P2-4 anti-cheat: banned accounts / client ids (persisted in-memory).
    std::set<uint64_t> bannedClientIds_;
    std::set<std::string> bannedNames_;
    std::vector<net::NetAddress> pendingRemovals_; // channel-timeout disconnects
    net::NetAddress controllerAddr_;
    uint64_t nextClientId_ = 0;
    uint64_t nextAccountId_ = 0;
    uint64_t authNonceCounter_ = 0;
    // v0 anonymous account registry (T6.6): accountId -> the client address it
    // is bound to. A future real auth flow can replace the accept-with-counter
    // with a credential lookup while keeping this map as the session table.
    std::map<uint64_t, net::NetAddress> accountToClient_;
    uint64_t lastStepMs_ = 0;
    uint64_t nowMs_ = 0;
    bool running_ = false;
};

} // namespace neon::server
