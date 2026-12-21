#include "neon/net/auth.hpp"

#include <cstring>

namespace neon::net {
namespace {

inline uint32_t Rotr(uint32_t x, uint32_t n) { return (x >> n) | (x << (32 - n)); }

const uint32_t kSha256K[64] = {
    0x428a2f98u, 0x71374491u, 0xb5c0fbcfu, 0xe9b5dba5u, 0x3956c25bu, 0x59f111f1u,
    0x923f82a4u, 0xab1c5ed5u, 0xd807aa98u, 0x12835b01u, 0x243185beu, 0x550c7dc3u,
    0x72be5d74u, 0x80deb1feu, 0x9bdc06a7u, 0xc19bf174u, 0xe49b69c1u, 0xefbe4786u,
    0x0fc19dc6u, 0x240ca1ccu, 0x2de92c6fu, 0x4a7484aau, 0x5cb0a9dcu, 0x76f988dau,
    0x983e5152u, 0xa831c66du, 0xb00327c8u, 0xbf597fc7u, 0xc6e00bf3u, 0xd5a79147u,
    0x06ca6351u, 0x14292967u, 0x27b70a85u, 0x2e1b2138u, 0x4d2c6dfcu, 0x53380d13u,
    0x650a7354u, 0x766a0abbu, 0x81c2c92eu, 0x92722c85u, 0xa2bfe8a1u, 0xa81a664bu,
    0xc24b8b70u, 0xc76c51a3u, 0xd192e819u, 0xd6990624u, 0xf40e3585u, 0x106aa070u,
    0x19a4c116u, 0x1e376c08u, 0x2748774cu, 0x34b0bcb5u, 0x391c0cb3u, 0x4ed8aa4au,
    0x5b9cca4fu, 0x682e6ff3u, 0x748f82eeu, 0x78a5636fu, 0x84c87814u, 0x8cc70208u,
    0x90befffau, 0xa4506cebu, 0xbef9a3f7u, 0xc67178f2u};

struct Sha256 {
    uint32_t h[8];
    uint64_t totalBytes = 0;
    uint8_t buffer[64];
    size_t bufferLen = 0;

    Sha256() { Reset(); }

    void Reset() {
        h[0] = 0x6a09e667u;
        h[1] = 0xbb67ae85u;
        h[2] = 0x3c6ef372u;
        h[3] = 0xa54ff53au;
        h[4] = 0x510e527fu;
        h[5] = 0x9b05688cu;
        h[6] = 0x1f83d9abu;
        h[7] = 0x5be0cd19u;
        totalBytes = 0;
        bufferLen = 0;
    }

    void Transform(const uint8_t* block) {
        uint32_t w[64];
        for (int i = 0; i < 16; ++i) {
            w[i] = (static_cast<uint32_t>(block[i * 4]) << 24) |
                   (static_cast<uint32_t>(block[i * 4 + 1]) << 16) |
                   (static_cast<uint32_t>(block[i * 4 + 2]) << 8) |
                   static_cast<uint32_t>(block[i * 4 + 3]);
        }
        for (int i = 16; i < 64; ++i) {
            const uint32_t s0 = Rotr(w[i - 15], 7) ^ Rotr(w[i - 15], 18) ^ (w[i - 15] >> 3);
            const uint32_t s1 = Rotr(w[i - 2], 17) ^ Rotr(w[i - 2], 19) ^ (w[i - 2] >> 10);
            w[i] = w[i - 16] + s0 + w[i - 7] + s1;
        }
        uint32_t a = h[0], b = h[1], c = h[2], d = h[3];
        uint32_t e = h[4], f = h[5], g = h[6], hh = h[7];
        for (int i = 0; i < 64; ++i) {
            const uint32_t s1 = Rotr(e, 6) ^ Rotr(e, 11) ^ Rotr(e, 25);
            const uint32_t ch = (e & f) ^ (~e & g);
            const uint32_t t1 = hh + s1 + ch + kSha256K[i] + w[i];
            const uint32_t s0 = Rotr(a, 2) ^ Rotr(a, 13) ^ Rotr(a, 22);
            const uint32_t maj = (a & b) ^ (a & c) ^ (b & c);
            const uint32_t t2 = s0 + maj;
            hh = g;
            g = f;
            f = e;
            e = d + t1;
            d = c;
            c = b;
            b = a;
            a = t1 + t2;
        }
        h[0] += a;
        h[1] += b;
        h[2] += c;
        h[3] += d;
        h[4] += e;
        h[5] += f;
        h[6] += g;
        h[7] += hh;
    }

    void Update(const uint8_t* data, size_t len) {
        totalBytes += len;
        while (len > 0) {
            const size_t take = (bufferLen < 64) ? (64 - bufferLen < len ? 64 - bufferLen : len)
                                                 : 0;
            if (take > 0) {
                std::memcpy(buffer + bufferLen, data, take);
                bufferLen += take;
                data += take;
                len -= take;
            }
            if (bufferLen == 64) {
                Transform(buffer);
                bufferLen = 0;
            }
        }
    }

    void Final(uint8_t out[32]) {
        const uint64_t bitLen = totalBytes * 8u;
        const uint8_t pad = 0x80;
        Update(&pad, 1);
        const uint8_t zero = 0;
        while (bufferLen != 56) Update(&zero, 1);
        uint8_t lenBytes[8];
        for (int i = 0; i < 8; ++i)
            lenBytes[i] = static_cast<uint8_t>(bitLen >> (56 - i * 8));
        Update(lenBytes, 8);
        for (int i = 0; i < 8; ++i) {
            out[i * 4] = static_cast<uint8_t>(h[i] >> 24);
            out[i * 4 + 1] = static_cast<uint8_t>(h[i] >> 16);
            out[i * 4 + 2] = static_cast<uint8_t>(h[i] >> 8);
            out[i * 4 + 3] = static_cast<uint8_t>(h[i]);
        }
    }
};

std::string ToHex(const uint8_t* data, size_t len) {
    static const char* kDigits = "0123456789abcdef";
    std::string out;
    out.resize(len * 2);
    for (size_t i = 0; i < len; ++i) {
        out[i * 2] = kDigits[data[i] >> 4];
        out[i * 2 + 1] = kDigits[data[i] & 0x0f];
    }
    return out;
}

} // namespace

AuthTag HmacSha256(const void* keyPtr, size_t keyLen, const void* dataPtr, size_t dataLen) {
    const uint8_t* key = static_cast<const uint8_t*>(keyPtr);
    const uint8_t* data = static_cast<const uint8_t*>(dataPtr);
    uint8_t normalized[64];
    std::memset(normalized, 0, sizeof(normalized));
    if (keyLen > 64) {
        Sha256 hash;
        if (key && keyLen) hash.Update(key, keyLen);
        hash.Final(normalized);
    } else if (key && keyLen) {
        std::memcpy(normalized, key, keyLen);
    }

    uint8_t ipad[64], opad[64];
    for (int i = 0; i < 64; ++i) {
        ipad[i] = static_cast<uint8_t>(normalized[i] ^ 0x36);
        opad[i] = static_cast<uint8_t>(normalized[i] ^ 0x5c);
    }
    uint8_t inner[32];
    {
        Sha256 h;
        h.Update(ipad, sizeof(ipad));
        if (data && dataLen) h.Update(data, dataLen);
        h.Final(inner);
    }
    AuthTag out{};
    {
        Sha256 h;
        h.Update(opad, sizeof(opad));
        h.Update(inner, sizeof(inner));
        h.Final(out.data());
    }
    return out;
}

std::string HmacSha256Hex(const std::string& key, const std::string& data) {
    const AuthTag tag = HmacSha256(key.data(), key.size(), data.data(), data.size());
    return ToHex(tag.data(), tag.size());
}

bool ConstantTimeEqual(const void* a, const void* b, size_t n) {
    const uint8_t* pa = static_cast<const uint8_t*>(a);
    const uint8_t* pb = static_cast<const uint8_t*>(b);
    uint8_t diff = 0;
    for (size_t i = 0; i < n; ++i) diff |= static_cast<uint8_t>(pa[i] ^ pb[i]);
    return diff == 0;
}

std::string BuildLoginAuthMessage(const std::string& name, uint32_t clientVersion,
                                  uint64_t nonce) {
    return name + "\n" + std::to_string(clientVersion) + "\n" + std::to_string(nonce);
}

std::string ComputeLoginTag(const std::string& secret, const std::string& name,
                            uint32_t clientVersion, uint64_t nonce) {
    return HmacSha256Hex(secret, BuildLoginAuthMessage(name, clientVersion, nonce));
}

bool VerifyLoginTag(const std::string& secret, const std::string& name, uint32_t clientVersion,
                    uint64_t nonce, const std::string& tagHex) {
    const std::string expected = ComputeLoginTag(secret, name, clientVersion, nonce);
    if (tagHex.size() != expected.size()) return false;
    return ConstantTimeEqual(tagHex.data(), expected.data(), expected.size());
}

} // namespace neon::net
