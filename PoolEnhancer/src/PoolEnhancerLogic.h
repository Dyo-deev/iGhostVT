// PoolEnhancerLogic.h — pure C helpers shared by the dylib and host tests.
#ifndef POOL_ENHANCER_LOGIC_H
#define POOL_ENHANCER_LOGIC_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#define PE_MAX_COINS 1000000000000000ULL /* 1,000,000,000,000,000 */
#define PE_MAX_CUE_STAT 13u
#define PE_MAX_LEVEL 9999

/* Parse a decimal amount. Digits only; commas, spaces and underscores are
 * ignored. Returns false for empty input or non-digit characters. Values
 * above PE_MAX_COINS saturate to PE_MAX_COINS without overflowing. */
static inline bool pe_parse_amount(const char *s, size_t len, uint64_t *out) {
    if (!s || !out || len == 0) return false;
    uint64_t v = 0;
    bool any = false;
    for (size_t i = 0; i < len; i++) {
        char c = s[i];
        if (c == ',' || c == ' ' || c == '_') continue;
        if (c < '0' || c > '9') return false;
        unsigned d = (unsigned)(c - '0');
        any = true;
        if (v > (PE_MAX_COINS - d) / 10u) v = PE_MAX_COINS;
        else v = v * 10u + (uint64_t)d;
    }
    if (!any) return false;
    if (v > PE_MAX_COINS) v = PE_MAX_COINS;
    *out = v;
    return true;
}

/* Add without overflow, capped at PE_MAX_COINS. */
static inline uint64_t pe_saturating_add(uint64_t cur, uint64_t add) {
    if (cur >= PE_MAX_COINS) return PE_MAX_COINS;
    if (add >= PE_MAX_COINS - cur) return PE_MAX_COINS;
    return cur + add;
}

/* The game clamps cue stats to 13 with umin in getCueStatsWithBonus:. */
static inline uint32_t pe_clamp_cue_stat(uint32_t v) {
    return (v > PE_MAX_CUE_STAT) ? PE_MAX_CUE_STAT : v;
}

/* Only the real (server-synced) balance can pay a cost. Local menu coins
 * must never make a paid table, wager or purchase look affordable. */
static inline bool pe_has_enough_coins(uint64_t realCoins, uint64_t cost) {
    return realCoins >= cost;
}

/* Match queue result codes read from the server response event at +0x48. */
#define PE_QUEUE_RESULT_UNKNOWN 0xFFFFFFFFu
#define PE_QUEUE_RESULT_NOT_ENOUGH_COINS 2u

/* Coins popup source classification. */
#define PE_POPUP_SOURCE_NONE 0
#define PE_POPUP_SOURCE_CLIENT_BLOCK 1
#define PE_POPUP_SOURCE_SERVER_REJECT 2

/* Client-side entry check. Force entry ON applies only to the client's local
 * gate: it lets the matchmaking request reach the server. The server still
 * validates the real account balance. */
static inline bool pe_client_allows_entry(bool forceEntry, bool realEnough) {
    return forceEntry || realEnough;
}

/* Server refused paid entry with NOT_ENOUGH_COINS (2). When Force paid entry is
 * ON, the dylib routes the attempt to a local game instead of the store popup. */
static inline bool pe_use_offline_fallback(bool forceEntry, uint32_t resultCode) {
    return forceEntry && resultCode == PE_QUEUE_RESULT_NOT_ENOUGH_COINS;
}

/* A coins popup is a server rejection only when a NOT_ENOUGH_COINS queue
 * result arrived recently. Everything else is a client-side local block. */
static inline int pe_classify_coins_popup(uint32_t lastQueueResult, uint64_t ageMs) {
    if (lastQueueResult == PE_QUEUE_RESULT_NOT_ENOUGH_COINS && ageMs <= 5000u) {
        return PE_POPUP_SOURCE_SERVER_REJECT;
    }
    return PE_POPUP_SOURCE_CLIENT_BLOCK;
}

/* Warn in the panel when the shown/local balance is larger than the real
 * server balance. Below or equal is not a mismatch. */
static inline bool pe_should_warn_local_coins(uint64_t shown, uint64_t real) {
    return shown > real;
}

/* Should a new level value be replaced by PE_MAX_LEVEL? */
static inline bool pe_should_force_max_level(bool enabled, int newLevel) {
    return enabled && newLevel != PE_MAX_LEVEL;
}

/* Format v with comma grouping. Always NUL-terminates when outsz > 0.
 * Returns the number of characters written (excluding the NUL). */
static inline size_t pe_format_grouped(uint64_t v, char *out, size_t outsz) {
    char tmp[32];
    size_t n = 0;
    if (v == 0) tmp[n++] = '0';
    while (v > 0 && n < sizeof(tmp)) {
        tmp[n++] = (char)('0' + (int)(v % 10u));
        v /= 10u;
    }
    if (!out || outsz == 0) return 0;
    size_t pos = 0;
    for (size_t k = n; k > 0; k--) {
        if (k != n && (k % 3u) == 0) {
            if (pos + 1 < outsz) out[pos++] = ',';
        }
        if (pos + 1 < outsz) out[pos++] = tmp[k - 1];
    }
    out[pos] = '\0';
    return pos;
}

#endif /* POOL_ENHANCER_LOGIC_H */
