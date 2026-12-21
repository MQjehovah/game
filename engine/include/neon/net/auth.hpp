#pragma once
#include <array>
#include <cstddef>
#include <cstdint>
#include <string>

namespace neon::net {

// D3 session authentication primitives.
//
// Login challenge/response:
//   1. Client sends MsgLogin with an empty authTag.
//   2. Server (when authSecret is configured) answers with MsgAuthChallenge
//      carrying a single-use nonce.
//   3. Client replies MsgLogin with authNonce + authTag =
//      hex(HMAC-SHA256(secret, BuildLoginAuthMessage(name, clientVersion, nonce))).
//   4. Server verifies the tag in constant time and consumes the nonce, so a
//      captured challenge response cannot be replayed.

using AuthTag = std::array<uint8_t, 32>;

AuthTag HmacSha256(const void* key, size_t keyLen, const void* data, size_t dataLen);
std::string HmacSha256Hex(const std::string& key, const std::string& data);

// Constant-time comparison of two equal-length byte ranges.
bool ConstantTimeEqual(const void* a, const void* b, size_t n);

// Canonical string signed by the login challenge response.
std::string BuildLoginAuthMessage(const std::string& name, uint32_t clientVersion,
                                  uint64_t nonce);

// Convenience: lowercase hex tag for the canonical login message.
std::string ComputeLoginTag(const std::string& secret, const std::string& name,
                            uint32_t clientVersion, uint64_t nonce);

// Constant-time verification of a lowercase hex tag against the expected MAC.
bool VerifyLoginTag(const std::string& secret, const std::string& name,
                    uint32_t clientVersion, uint64_t nonce, const std::string& tagHex);

} // namespace neon::net
