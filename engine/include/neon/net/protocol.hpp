#pragma once

// Versioned message framework for NeonEngine networking.
//
// Frames reuse the T1.2 core::Serializer framing, so the wire layout inherits
// its big-endian encoding, magic number and CRC32:
//
//   [ magic : u32 ]  core::kSerializedMagic ("NEON"), checked on decode
//   [ crc   : u32 ]  CRC32 over everything below (version + msgId + seq + payload)
//   [ version: u32 ]  protocol version (kProtocolVersion), checked on decode
//   [ msgId : u8  ]  message type id (MsgType)
//   [ seq   : u16 ]  transport sequence number (ordering / acks, T6.2)
//   [ payload...  ]  per-type body, written/read by each message's codec pair
//
// Decode validates magic, version and CRC and bounds-checks every field
// (truncated reads, oversized strings, oversized entity counts), so hostile or
// corrupt input yields a clean core::Result error rather than undefined
// behaviour.

#include <cstddef>
#include <cstdint>
#include <string>
#include <variant>
#include <vector>

#include "neon/core/result.hpp"
#include "neon/core/serialize.hpp"

namespace neon::net {

// Serializes a protocol message into the raw body bytes that
// ReliableChannel::Send expects (the transport adds its own frame header,
// protocol version and sequence number). Canonical shared implementation —
// the server, the client player and the tests all use this one encoder so the
// wire layout can never drift between peers.
template <typename T>
std::vector<uint8_t> EncodeBody(const T& msg) {
    core::Serializer s;
    msg.Write(s);
    const std::vector<uint8_t>& data = s.Data();
    return std::vector<uint8_t>(data.begin() + core::kHeaderBytes, data.end());
}

// Protocol version this codec speaks. Bump on any incompatible wire change.
// v1 -> v2: added the transport-level Ack message (T6.2 reliable layer).
// v2 -> v3: added the account/login + character-select messages
// (MsgLogin/MsgLoginOk/MsgCharList, T6.6 placeholder auth).
// v3 -> v4: added MsgRpc (P2-4 production RPC: named call + JSON args).
// v5 -> v6: MsgLogin auth fields + MsgAuthChallenge (D3 HMAC challenge-response).
// v6 -> v7: quantized variable-length snapshot entities (B13 bandwidth).
// v7 -> v8: MsgSnapshotDelta (changed/removed entities against a base tick).
inline constexpr uint8_t kProtocolVersion = 8; // v8: delta snapshots

// Hard caps applied on decode to hostile input. Strings longer than
// kMaxStringBytes and snapshots with more than kMaxSnapshotEntities entries
// are rejected as malformed. RPC arguments are JSON strings, so this must be
// large enough for a realistic gameplay state packet (the reliable frame cap
// still bounds the total datagram at ~1.2 KB).
inline constexpr size_t kMaxStringBytes = 1024;
inline constexpr uint32_t kMaxSnapshotEntities = 4096;
inline constexpr uint32_t kMaxCharacters = 256;

// Message set for v3. Join/Welcome/Input/Snapshot/Spawn/Despawn drive the
// lobby and replication flow; Ping/Pong carry RTT timestamps; Ack is emitted
// by the T6.2 reliable transport (it never reaches application logic);
// Login/LoginOk/CharList are the v0 anonymous account + character-select
// placeholder (T6.6).
enum class MsgType : uint8_t {
    Join = 1,
    Welcome = 2,
    Input = 3,
    Snapshot = 4,
    Spawn = 5,
    Despawn = 6,
    Ping = 7,
    Pong = 8,
    Ack = 9,
    Login = 10,
    LoginOk = 11,
    CharList = 12,
    Rpc = 13,
    AuthChallenge = 14,
    SnapshotDelta = 15,
};

// Logical header of a decoded frame. The magic + CRC halves of the wire header
// are validated by the core::Serializer framing and not stored here;
// version/msgId/seq are owned by the codec.
struct MessageHeader {
    uint8_t version = 0;
    uint8_t msgId = 0;
    uint16_t seq = 0;
};

// Client join request: requested display name + client engine version.
struct MsgJoin {
    std::string name;
    uint32_t version = 0;
    void Write(core::Serializer& s) const;
    static core::Result<MsgJoin> Read(core::Deserializer& d);
};

// Server acceptance: assigned client id + current simulation tick.
struct MsgWelcome {
    uint64_t clientId = 0;
    uint32_t tick = 0;
    void Write(core::Serializer& s) const;
    static core::Result<MsgWelcome> Read(core::Deserializer& d);
};

// Client input: input sequence number, button bitmask, move axes.
struct MsgInput {
    uint32_t seq = 0;
    uint8_t buttons = 0;
    float moveX = 0.0f;
    float moveY = 0.0f;
    void Write(core::Serializer& s) const;
    static core::Result<MsgInput> Read(core::Deserializer& d);
};

// One replicated entity state inside a snapshot.
struct SnapshotEntity {
    uint64_t id = 0;
    float x = 0.0f, y = 0.0f, z = 0.0f;
    float yaw = 0.0f;
};

// Server world snapshot: tick + replicated entity states.
struct MsgSnapshot {
    uint32_t tick = 0;
    uint32_t entityCount = 0; // entities.size(), carried on the wire verbatim
    // B13: fragmentation. A snapshot that exceeds the reliable channel's
    // maxFrameBytes is split into parts; the client reassembles by (tick).
    // Unfragmented messages carry partIndex=0, partCount=1.
    uint32_t partIndex = 0;
    uint32_t partCount = 1;
    std::vector<SnapshotEntity> entities;
    void Write(core::Serializer& s) const;
    static core::Result<MsgSnapshot> Read(core::Deserializer& d);
};

// B13 delta snapshot: only entities that changed since baseTick plus ids that
// left the interest set. Sent over the reliable channel so the client can rely
// on having the base snapshot; if a delta would exceed the frame cap the
// server falls back to a full (fragmented) MsgSnapshot.
struct MsgSnapshotDelta {
    uint32_t tick = 0;
    uint32_t baseTick = 0;
    std::vector<uint64_t> removedIds;
    std::vector<SnapshotEntity> entities; // changed or new entity states
    void Write(core::Serializer& s) const;
    static core::Result<MsgSnapshotDelta> Read(core::Deserializer& d);
};

// Spawn an entity of a given kind at a position.
struct MsgSpawn {
    uint64_t entityId = 0;
    std::string kind;
    float x = 0.0f, y = 0.0f, z = 0.0f;
    void Write(core::Serializer& s) const;
    static core::Result<MsgSpawn> Read(core::Deserializer& d);
};

// Despawn an entity.
struct MsgDespawn {
    uint64_t entityId = 0;
    void Write(core::Serializer& s) const;
    static core::Result<MsgDespawn> Read(core::Deserializer& d);
};

// Ping: sender timestamp, used for RTT.
struct MsgPing {
    uint64_t sendTime = 0;
    void Write(core::Serializer& s) const;
    static core::Result<MsgPing> Read(core::Deserializer& d);
};

// Pong: echo of the ping timestamp + when it was received.
struct MsgPong {
    uint64_t sendTime = 0;
    uint64_t receiveTime = 0;
    void Write(core::Serializer& s) const;
    static core::Result<MsgPong> Read(core::Deserializer& d);
};

// Transport acknowledgement (T6.2 reliable layer): sliding-window ack.
// ackSeq is the highest contiguously-delivered sequence number; ackBits is a
// bitmap for the following 32 seqs (bit i covers seq ackSeq+1+i), so
// out-of-order arrivals beyond the gap are acknowledged too and the sender
// stops retransmitting them. The ack frame's own header seq is unused by the
// reliable layer; acks are idempotent and may be dropped/reordered safely.
struct MsgAck {
    uint16_t ackSeq = 0;
    uint32_t ackBits = 0;
    void Write(core::Serializer& s) const;
    static core::Result<MsgAck> Read(core::Deserializer& d);
};

// v0 anonymous account login (T6.6): requested display name + client engine
// version. A real auth flow would replace the anonymous accept with a
// credential/token exchange; this is the semantic "account" step, kept
// separate from MsgJoin (the transport-level join/welcome).
struct MsgLogin {
    std::string name;
    uint32_t clientVersion = 0;
    // D3: HMAC-SHA256 hex tag over the server's AuthChallenge nonce. Empty for
    // an anonymous / initial login that a secret-protected server answers with
    // MsgAuthChallenge.
    std::string authTag;
    uint64_t authNonce = 0;
    void Write(core::Serializer& s) const;
    static core::Result<MsgLogin> Read(core::Deserializer& d);
};

// D3: server nonce challenge for HMAC login authentication. Single-use; the
// client echoes it back in MsgLogin.authNonce with the computed authTag.
struct MsgAuthChallenge {
    uint64_t nonce = 0;
    void Write(core::Serializer& s) const;
    static core::Result<MsgAuthChallenge> Read(core::Deserializer& d);
};

// Server acceptance of a login: assigned account id + current simulation tick.
struct MsgLoginOk {
    uint64_t accountId = 0;
    uint32_t tick = 0;
    void Write(core::Serializer& s) const;
    static core::Result<MsgLoginOk> Read(core::Deserializer& d);
};

// One selectable character in the placeholder character-select list.
struct MsgCharInfo {
    uint64_t id = 0;
    std::string name;
    void Write(core::Serializer& s) const;
    static core::Result<MsgCharInfo> Read(core::Deserializer& d);
};

// Fixed character list sent right after MsgLoginOk (T6.6 placeholder: v0 has a
// single "主角" character). A real character-select UI / multi-character save
// system can build on this list.
struct MsgCharList {
    uint32_t count = 0; // characters.size(), carried on the wire verbatim
    std::vector<MsgCharInfo> characters;
    void Write(core::Serializer& s) const;
    static core::Result<MsgCharList> Read(core::Deserializer& d);
};

// P2-4 production RPC: a named remote call with a JSON-encoded argument
// payload (any Lua table / engine value the caller serializes). Both peers
// dispatch it through an RpcDispatcher; handlers may return a reply that is
// sent back under the same name (the args of the reply are the handler's
// result). Built-in server room handlers ("room.create/join/leave/list/
// broadcast") build on this message.
struct MsgRpc {
    std::string name;
    std::string argsJson;  // "{}" when no arguments
    void Write(core::Serializer& s) const;
    static core::Result<MsgRpc> Read(core::Deserializer& d);
};

// Type-erased payload of any message; alternative order matches MsgType ids.
using Payload = std::variant<MsgJoin, MsgWelcome, MsgInput, MsgSnapshot, MsgSpawn,
                             MsgDespawn, MsgPing, MsgPong, MsgAck, MsgLogin,
                             MsgLoginOk, MsgCharList, MsgRpc, MsgAuthChallenge,
                             MsgSnapshotDelta>;

// A fully decoded and validated frame.
struct DecodedMessage {
    MessageHeader header;
    Payload payload;
};

// Encodes/decodes frames. The codec is stateless and thread-safe for use
// from any transport worker.
class MessageCodec {
public:
    MessageCodec() = default;

    // Serializes a typed message into a complete, CRC-valid frame.
    core::Result<std::vector<uint8_t>> Encode(MsgType type, uint16_t seq,
                                              const Payload& payload);

    // Low-level frame builder: wraps a raw payload under an arbitrary msgId
    // with a valid magic/version/CRC. Used by tests to craft hostile input and
    // by the transport layer when it needs a custom frame.
    core::Result<std::vector<uint8_t>> EncodeFrame(uint8_t msgId, uint16_t seq,
                                                   const std::vector<uint8_t>& payload);

    // Decodes and validates a frame. Returns Err on bad magic/version/CRC,
    // unknown msgId, trailing bytes, or any field violating bounds.
    core::Result<DecodedMessage> Decode(const uint8_t* data, size_t size);
    core::Result<DecodedMessage> Decode(const std::vector<uint8_t>& data);
};

} // namespace neon::net
