//
//  PoolEnhancer.m
//  8 Ball Pool 56.26.1 — standalone unsigned iOS ARM64 dylib
//
//  Client-side mod menu for an already-modified 8 Ball Pool IPA.
//  It does not touch the existing libloader tweak, the app bundle, or any
//  server protocol. All toggles default to OFF.
//
//  Features (menu toggles):
//    - Coins: local/UI-only test values (add, set, optional local display
//      lock). These values are never sent to the server.
//    - Tables: remove client-side level/trophy locks on table (tier) nodes.
//    - Max player level: force level 9999 (restored when switched off).
//    - Own all cues: every cue reports owned/unlocked, charges full.
//    - Max cue stats: cue stats report the game's maximum (13).
//    - Free upgrades: cue upgrade costs report 0, piece/cost checks pass.
//    - Force paid entry + local fallback: the client sends the queue request.
//      If the server answers NOT_ENOUGH_COINS (2), the dylib closes the VS
//      state and starts a local hot-seat game on the selected table.
//
//  Every hook keeps the original IMP and calls it when its toggle is OFF.
//  Hooks never throw and never require any target class to exist: missing
//  classes/selectors are logged and skipped.
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#include <stdint.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#import "PoolEnhancerLogic.h"

#pragma clang diagnostic ignored "-Warc-performSelector-leaks"

#define PE_LOG(fmt, ...) NSLog(@"[PoolEnhancer] " fmt, ##__VA_ARGS__)

static NSString *const kPEVersion = @"1.3";
static NSString *const kPE_UnlockAllTables = @"PE_UnlockAllTables";
static NSString *const kPE_MaxPlayerLevel = @"PE_MaxPlayerLevel";
static NSString *const kPE_OwnAllCues = @"PE_OwnAllCues";
static NSString *const kPE_MaxCueStats = @"PE_MaxCueStats";
static NSString *const kPE_FreeUpgrades = @"PE_FreeUpgrades";
static NSString *const kPE_ForceEntry = @"PE_ForceEntry";
static NSString *const kPE_LockCoins = @"PE_LockCoins";
static NSString *const kPE_LockAmount = @"PE_LockAmount";
static NSString *const kPE_DebugLog = @"PE_DebugLog";
static NSString *const kPE_FloatX = @"PE_FloatX";
static NSString *const kPE_FloatY = @"PE_FloatY";

#pragma mark - Live state (all default OFF)

static volatile bool gUnlockAllTables = false;
static volatile bool gMaxPlayerLevel = false;
static volatile bool gOwnAllCues = false;
static volatile bool gMaxCueStats = false;
static volatile bool gFreeUpgrades = false;
static volatile bool gForceEntry = true; /* default ON: send request + local fallback on code 2 */
static volatile bool gLockCoins = false;
static volatile bool gDebugLog = false;
static volatile uint64_t gLockValue = 0;
static volatile int gSavedLevel = 0;

/* Last balance received from the game/server sync path. The dylib never sends
 * a balance to Miniclip; this value is only what the game itself received. */
static volatile uint64_t gServerCoins = 0;
static volatile bool gServerCoinsValid = false;

/* Matchmaking diagnostics: distinguishes client request vs server reply. */
static volatile bool gEntryRequestPending = false;
static volatile uint64_t gEntryRequestAtMs = 0;
static volatile uint32_t gLastQueueResult = PE_QUEUE_RESULT_UNKNOWN;
static volatile uint64_t gLastQueueResultAtMs = 0;

/* Local fallback state: server code 2 -> one local hot-seat game. */
static volatile bool gOfflineFallbackStarted = false;
static volatile bool gOfflineFallbackArmed = false;
static volatile int gOfflineFallbackRequested = 0;
static volatile uint64_t gOfflineFallbackAtMs = 0;

/* Captured selected tier. Stored as a libc++ std::string object (24 bytes). */
static volatile int gTierStateLock = 0;
static volatile int gHookLock = 0;
static unsigned char gSavedTierObj[24];
static char gSavedTierCStr[128];
static volatile bool gSavedTierValid = false;
static volatile int gSavedTierID = 0;

static inline bool PE_GetBool(volatile bool *p) {
    return __atomic_load_n(p, __ATOMIC_RELAXED);
}
static inline void PE_StoreBool(volatile bool *p, bool v) {
    __atomic_store_n(p, v, __ATOMIC_RELAXED);
}
static inline uint64_t PE_GetU64(volatile uint64_t *p) {
    return __atomic_load_n(p, __ATOMIC_RELAXED);
}
static inline void PE_StoreU64(volatile uint64_t *p, uint64_t v) {
    __atomic_store_n(p, v, __ATOMIC_RELAXED);
}
static inline bool PE_ServerCoinsValid(void) {
    return __atomic_load_n(&gServerCoinsValid, __ATOMIC_ACQUIRE);
}
static uint64_t PE_NowMs(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) return 0;
    return (uint64_t)ts.tv_sec * 1000u + (uint64_t)ts.tv_nsec / 1000000u;
}
static uint64_t PE_AgeMs(uint64_t thenMs) {
    uint64_t now = PE_NowMs();
    return (now >= thenMs) ? (now - thenMs) : UINT64_MAX;
}

static id PE_SharedUserInfo(void);
static uint64_t PE_CurrentCoins(void);
static uint64_t PE_RealCoins(void);
static void PE_PostUserInfoChanged(void);
static void PE_EnsureHooksInstalled(void);
static void PE_SpinLock(volatile int *lock);
static void PE_SpinUnlock(volatile int *lock);
static id PE_GameManagerInstance(void);
static id PE_MainManagerInstance(void);
static bool PE_CanUseOfflineFallback(void);

static void PE_SaveBool(NSString *key, bool value) {
    [[NSUserDefaults standardUserDefaults] setBool:(value ? YES : NO) forKey:key];
}
static void PE_SaveLockAmount(uint64_t value) {
    NSString *s = [NSString stringWithFormat:@"%llu", (unsigned long long)value];
    if (s) [[NSUserDefaults standardUserDefaults] setObject:s forKey:kPE_LockAmount];
}

static void PE_LoadSettings(void) {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    if (!d) return;
    PE_StoreBool(&gUnlockAllTables, [d boolForKey:kPE_UnlockAllTables]);
    PE_StoreBool(&gMaxPlayerLevel, [d boolForKey:kPE_MaxPlayerLevel]);
    PE_StoreBool(&gOwnAllCues, [d boolForKey:kPE_OwnAllCues]);
    PE_StoreBool(&gMaxCueStats, [d boolForKey:kPE_MaxCueStats]);
    PE_StoreBool(&gFreeUpgrades, [d boolForKey:kPE_FreeUpgrades]);
    id forceObj = [d objectForKey:kPE_ForceEntry];
    PE_StoreBool(&gForceEntry, forceObj ? [d boolForKey:kPE_ForceEntry] : true);
    PE_StoreBool(&gLockCoins, [d boolForKey:kPE_LockCoins]);
    PE_StoreBool(&gDebugLog, [d boolForKey:kPE_DebugLog]);
    uint64_t v = 0;
    id amt = [d objectForKey:kPE_LockAmount];
    if ([amt isKindOfClass:[NSString class]]) {
        const char *c = [(NSString *)amt UTF8String];
        if (c) {
            if (!pe_parse_amount(c, strlen(c), &v)) v = 0;
        }
    } else if ([amt isKindOfClass:[NSNumber class]]) {
        long long n = [(NSNumber *)amt longLongValue];
        if (n > 0) v = (uint64_t)n;
    }
    if (v > PE_MAX_COINS) v = PE_MAX_COINS;
    __atomic_store_n(&gLockValue, v, __ATOMIC_RELAXED);
}

#pragma mark - Original implementations and hooks

static SEL s_coins, s_setCoins, s_level, s_setLevel, s_getCueMaxCharges;

static uint64_t (*o_coins)(id, SEL);
static void (*o_setCoins)(id, SEL, uint64_t);
static BOOL (*o_hasEnoughCoins)(id, SEL, uint64_t);
static int (*o_level)(id, SEL);
static void (*o_setLevel)(id, SEL, int);

typedef struct {
    uint32_t _power;
    uint32_t _spin;
    uint32_t _aim;
    uint32_t _time;
} PECueStats;

static PECueStats (*o_getCueStats)(id, SEL, int);
static PECueStats (*o_getCueStatsWithBonus)(id, SEL, int);
static BOOL (*o_isCueOwned)(id, SEL, int);
static int (*o_getCueUnlockLevel)(id, SEL, int);
static int (*o_getCueChargesLeft)(id, SEL, int);
static int (*o_getCueMaxCharges)(id, SEL, int);
static void (*o_cleanOwnedCues)(id, SEL);

static void (*o_tryToLockTier)(id, SEL);
static BOOL (*o_tryCreateCustomLock)(id, SEL);
static void (*o_createTierTrophiesLock)(id, SEL);
static void (*o_createLockContentForTierCode)(id, SEL, void *);
static void (*o_createTrophiesLockContentForTierCode)(id, SEL, void *);

static int64_t (*o_upgCostButton)(id, SEL);
static BOOL (*o_upgEnoughButton)(id, SEL);
static int64_t (*o_upgCostPieces)(id, SEL);
static BOOL (*o_detailsEnoughPieces)(id, SEL);
static BOOL (*o_ownedEnoughPieces)(id, SEL);
static void (*o_notEnoughSetup)(id, SEL, uint64_t, void *);
static void (*o_enterMatchQueue)(id, SEL, const void *, id, BOOL, BOOL, BOOL, BOOL, int);
static void (*o_enterQueueResult)(id, SEL, const void *);
static void (*o_cleanGame)(id, SEL);

/* ---- coins ---- */

static uint64_t PE_HookCoins(id self, SEL _cmd) {
    if (PE_GetBool(&gLockCoins)) return PE_GetU64(&gLockValue);
    return o_coins ? o_coins(self, _cmd) : 0;
}

static void PE_HookSetCoins(id self, SEL _cmd, uint64_t value) {
    /* Always store the value the game/server sent. The lock only changes the
     * coins getter used by UI code. This keeps UserInfo's real value intact
     * so server syncs and coin lock switching never corrupt each other. */
    PE_StoreU64(&gServerCoins, value);
    __atomic_store_n(&gServerCoinsValid, true, __ATOMIC_RELEASE);
    if (PE_GetBool(&gLockCoins) && PE_GetBool(&gDebugLog)) {
        PE_LOG(@"server balance sync: %llu (local display %llu)",
               (unsigned long long)value,
               (unsigned long long)PE_GetU64(&gLockValue));
    }
    if (o_setCoins) o_setCoins(self, _cmd, value);
}

static BOOL PE_HookHasEnoughCoins(id self, SEL _cmd, uint64_t amount) {
    /* Real balance is tracked separately from the local display value. */
    uint64_t real = PE_ServerCoinsValid() ? PE_GetU64(&gServerCoins)
                    : (o_coins && s_coins ? o_coins(self, s_coins) : 0);
    BOOL realEnough = pe_has_enough_coins(real, amount) ? YES : NO;
    uint64_t shown = PE_GetBool(&gLockCoins) ? PE_GetU64(&gLockValue)
                    : (PE_ServerCoinsValid() ? PE_GetU64(&gServerCoins) : real);
    BOOL force = PE_GetBool(&gForceEntry) ? YES : NO;

    /* Force paid entry is a client-side gate only. When ON, the client never
     * self-blocks a match request. The server still checks the real balance
     * and answers through networkEventEnterGameQueueResult:. */
    if (pe_client_allows_entry(force ? true : false, realEnough ? true : false)) {
        if (force && !realEnough && PE_GetBool(&gDebugLog)) {
            PE_LOG(@"CLIENT-BYPASS hasEnoughCoins: need=%llu real=%llu shown=%llu -> YES (force entry ON; request goes to server)",
                   (unsigned long long)amount, (unsigned long long)real,
                   (unsigned long long)shown);
        }
        return YES;
    }

    if (PE_GetBool(&gDebugLog) && ((shown >= amount) != (real >= amount))) {
        PE_LOG(@"hasEnoughCoins: need=%llu real=%llu shown=%llu -> %@ (force entry OFF)",
               (unsigned long long)amount, (unsigned long long)real,
               (unsigned long long)shown, realEnough ? @"YES" : @"NO");
    }
    return realEnough;
}

/* ---- player level ---- */

static int PE_HookLevel(id self, SEL _cmd) {
    if (PE_GetBool(&gMaxPlayerLevel)) return PE_MAX_LEVEL;
    return o_level ? o_level(self, _cmd) : 0;
}

static void PE_HookSetLevel(id self, SEL _cmd, int level) {
    if (pe_should_force_max_level(PE_GetBool(&gMaxPlayerLevel), level)) {
        if (level > 0) __atomic_store_n(&gSavedLevel, level, __ATOMIC_RELAXED);
        level = PE_MAX_LEVEL;
    }
    if (o_setLevel) o_setLevel(self, _cmd, level);
}

/* ---- cues ---- */

static PECueStats PE_FillMaxStats(PECueStats st) {
    if (PE_GetBool(&gMaxCueStats)) {
        uint32_t mx = pe_clamp_cue_stat(PE_MAX_CUE_STAT);
        st._power = mx;
        st._spin = mx;
        st._aim = mx;
        st._time = mx;
    }
    return st;
}

static PECueStats PE_HookGetCueStats(id self, SEL _cmd, int cueId) {
    PECueStats st = {0, 0, 0, 0};
    if (o_getCueStats) st = o_getCueStats(self, _cmd, cueId);
    return PE_FillMaxStats(st);
}

static PECueStats PE_HookGetCueStatsWithBonus(id self, SEL _cmd, int cueId) {
    PECueStats st = {0, 0, 0, 0};
    if (o_getCueStatsWithBonus) st = o_getCueStatsWithBonus(self, _cmd, cueId);
    return PE_FillMaxStats(st);
}

static BOOL PE_HookIsCueOwned(id self, SEL _cmd, int cueId) {
    if (PE_GetBool(&gOwnAllCues)) return YES;
    return o_isCueOwned ? o_isCueOwned(self, _cmd, cueId) : NO;
}

static int PE_HookGetCueUnlockLevel(id self, SEL _cmd, int cueId) {
    if (PE_GetBool(&gOwnAllCues)) return 0;
    return o_getCueUnlockLevel ? o_getCueUnlockLevel(self, _cmd, cueId) : 0;
}

static int PE_HookGetCueChargesLeft(id self, SEL _cmd, int cueId) {
    if (PE_GetBool(&gOwnAllCues)) {
        int mx = (o_getCueMaxCharges && s_getCueMaxCharges)
                 ? o_getCueMaxCharges(self, s_getCueMaxCharges, cueId) : 0;
        if (mx <= 0) mx = 1;
        return mx;
    }
    return o_getCueChargesLeft ? o_getCueChargesLeft(self, _cmd, cueId) : 0;
}

static int PE_HookGetCueMaxCharges(id self, SEL _cmd, int cueId) {
    return o_getCueMaxCharges ? o_getCueMaxCharges(self, _cmd, cueId) : 0;
}

static void PE_HookCleanOwnedCues(id self, SEL _cmd) {
    if (PE_GetBool(&gOwnAllCues)) return;
    if (o_cleanOwnedCues) o_cleanOwnedCues(self, _cmd);
}

/* ---- tables / tiers ---- */

static void PE_HookTryToLockTier(id self, SEL _cmd) {
    if (PE_GetBool(&gUnlockAllTables)) return;
    if (o_tryToLockTier) o_tryToLockTier(self, _cmd);
}

static BOOL PE_HookTryCreateCustomLock(id self, SEL _cmd) {
    if (PE_GetBool(&gUnlockAllTables)) return NO;
    return o_tryCreateCustomLock ? o_tryCreateCustomLock(self, _cmd) : NO;
}

static void PE_HookCreateTierTrophiesLock(id self, SEL _cmd) {
    if (PE_GetBool(&gUnlockAllTables)) return;
    if (o_createTierTrophiesLock) o_createTierTrophiesLock(self, _cmd);
}

static void PE_HookCreateLockContentForTierCode(id self, SEL _cmd, void *tierCode) {
    if (PE_GetBool(&gUnlockAllTables)) return;
    if (o_createLockContentForTierCode) o_createLockContentForTierCode(self, _cmd, tierCode);
}

static void PE_HookCreateTrophiesLockContentForTierCode(id self, SEL _cmd, void *tierCode) {
    if (PE_GetBool(&gUnlockAllTables)) return;
    if (o_createTrophiesLockContentForTierCode) o_createTrophiesLockContentForTierCode(self, _cmd, tierCode);
}

/* ---- free upgrades ---- */

static int64_t PE_HookUpgCostButton(id self, SEL _cmd) {
    if (PE_GetBool(&gFreeUpgrades)) return 0;
    return o_upgCostButton ? o_upgCostButton(self, _cmd) : 0;
}

static BOOL PE_HookUpgEnoughButton(id self, SEL _cmd) {
    if (PE_GetBool(&gFreeUpgrades)) return YES;
    return o_upgEnoughButton ? o_upgEnoughButton(self, _cmd) : NO;
}

static int64_t PE_HookUpgCostPieces(id self, SEL _cmd) {
    if (PE_GetBool(&gFreeUpgrades)) return 0;
    return o_upgCostPieces ? o_upgCostPieces(self, _cmd) : 0;
}

static BOOL PE_HookDetailsEnoughPieces(id self, SEL _cmd) {
    if (PE_GetBool(&gFreeUpgrades)) return YES;
    return o_detailsEnoughPieces ? o_detailsEnoughPieces(self, _cmd) : NO;
}

static BOOL PE_HookOwnedEnoughPieces(id self, SEL _cmd) {
    if (PE_GetBool(&gFreeUpgrades)) return YES;
    return o_ownedEnoughPieces ? o_ownedEnoughPieces(self, _cmd) : NO;
}

/* ---- selected tier capture + local-game fallback ---- */

static void PE_SpinLock(volatile int *lock) {
    while (__atomic_exchange_n(lock, 1, __ATOMIC_ACQUIRE) != 0) {
        while (__atomic_load_n(lock, __ATOMIC_RELAXED) != 0) { }
    }
}

static void PE_SpinUnlock(volatile int *lock) {
    __atomic_store_n(lock, 0, __ATOMIC_RELEASE);
}

/* libc++ std::string (24 bytes): short data is inline with size at byte 23;
 * long strings have data at +0, size at +8, and byte 23 high bit set. */
static size_t PE_StdStringData(const void *obj, char *out, size_t outsz) {
    if (!out || outsz == 0) return 0;
    out[0] = '\0';
    if (!obj || outsz < 2) return 0;
    const unsigned char *p = (const unsigned char *)obj;
    const char *data = NULL;
    size_t len = 0;
    bool isLong = ((signed char)p[23]) < 0;
    if (isLong) {
        memcpy(&data, p, sizeof(data));
        memcpy(&len, p + 8, sizeof(len));
    } else {
        data = (const char *)p;
        len = (size_t)p[23];
    }
    if (!data || len > 4096u) return 0;
    if (len >= outsz) len = outsz - 1u;
    if (len > 0) memcpy(out, data, len);
    out[len] = '\0';
    return len;
}

static id PE_GameManagerInstance(void) {
    Class cls = objc_getClass("GameManager");
    if (!cls) return nil;
    SEL sel = sel_registerName("sharedGameManager");
    if (!class_respondsToSelector(object_getClass((id)cls), sel)) return nil;
    id result = nil;
    @try {
        result = [(id)cls performSelector:sel];
    } @catch (NSException *ex) {
        (void)ex;
        result = nil;
    }
    return result;
}

static id PE_MainManagerInstance(void) {
    Class cls = objc_getClass("MainManager");
    if (!cls) return nil;
    SEL sel = sel_registerName("sharedMainManager");
    if (!class_respondsToSelector(object_getClass((id)cls), sel)) return nil;
    id result = nil;
    @try {
        result = [(id)cls performSelector:sel];
    } @catch (NSException *ex) {
        (void)ex;
        result = nil;
    }
    return result;
}

static const void *PE_GameManagerTierCode(id gm) {
    if (!gm) return NULL;
    SEL sel = sel_registerName("tierCode");
    Method m = class_getInstanceMethod(object_getClass(gm), sel);
    if (!m) return NULL;
    const void *(*fn)(id, SEL) = (const void *(*)(id, SEL))method_getImplementation(m);
    if (!fn) return NULL;
    return fn(gm, sel);
}

static bool PE_CanUseOfflineFallback(void) {
    Class gm = objc_getClass("GameManager");
    Class mm = objc_getClass("MainManager");
    if (!gm || !mm) return false;
    Class gmMeta = object_getClass((id)gm);
    Class mmMeta = object_getClass((id)mm);
    return class_respondsToSelector(gmMeta, sel_registerName("sharedGameManager")) &&
           class_respondsToSelector(mmMeta, sel_registerName("sharedMainManager")) &&
           class_respondsToSelector(gm, sel_registerName("startHotSeatGame")) &&
           class_respondsToSelector(mm, sel_registerName("startHotSeatGame")) &&
           class_respondsToSelector(gm, sel_registerName("cleanGame")) &&
           class_respondsToSelector(gm, sel_registerName("setTierId:andTierCode:"));
}

/* Save the tier code from enterMatchQueueOnTier: so Table setup can use the
 * same table config during the local game. */
static void PE_CaptureSelectedTier(const void *tier) {
    char cbuf[128];
    cbuf[0] = '\0';
    size_t len = 0;
    if (tier) len = PE_StdStringData(tier, cbuf, sizeof(cbuf));

    id gm = PE_GameManagerInstance();
    int tierId = 0;
    if (gm) {
        @try {
            id tid = [gm performSelector:@selector(tierID)];
            if ([tid isKindOfClass:[NSNumber class]]) tierId = [tid intValue];
        } @catch (NSException *ex) {
            (void)ex;
        }
        if (len == 0) {
            const void *gmTier = PE_GameManagerTierCode(gm);
            if (gmTier) len = PE_StdStringData(gmTier, cbuf, sizeof(cbuf));
        }
    }
    if (len == 0) {
        PE_LOG(@"CLIENT-SENT selected tier: empty or unavailable");
        return;
    }

    PE_SpinLock(&gTierStateLock);
    memset(gSavedTierObj, 0, sizeof(gSavedTierObj));
    if (len <= 22u) {
        memcpy(gSavedTierObj, cbuf, len);
        gSavedTierObj[23] = (unsigned char)len;
    } else {
        char *heap = (char *)malloc(len + 1u);
        if (heap) {
            memcpy(heap, cbuf, len + 1u);
            memcpy(gSavedTierObj + 0, &heap, sizeof(heap));
            memcpy(gSavedTierObj + 8, &len, sizeof(len));
            uint64_t cap = (uint64_t)len | 0x8000000000000000ULL;
            memcpy(gSavedTierObj + 16, &cap, sizeof(cap));
        }
    }
    memcpy(gSavedTierCStr, cbuf, len + 1u);
    gSavedTierValid = true;
    gSavedTierID = tierId;
    PE_SpinUnlock(&gTierStateLock);
    PE_LOG(@"CLIENT-SENT selected tier captured: tierCode=%s tierId=%d", cbuf, tierId);
}

static void PE_RestoreSelectedTierInGameManager(id gm) {
    if (!gm) return;
    unsigned char saved[24];
    int savedTierId = 0;
    bool valid = false;
    PE_SpinLock(&gTierStateLock);
    valid = gSavedTierValid;
    if (valid) {
        memcpy(saved, gSavedTierObj, sizeof(saved));
        savedTierId = __atomic_load_n(&gSavedTierID, __ATOMIC_ACQUIRE);
    }
    PE_SpinUnlock(&gTierStateLock);
    if (!valid) {
        PE_LOG(@"ENTRY-FALLBACK no captured tier code; local game uses default table");
        return;
    }

    SEL setSel = sel_registerName("setTierId:andTierCode:");
    if (!class_respondsToSelector(object_getClass(gm), setSel)) {
        PE_LOG(@"ENTRY-FALLBACK setTierId:andTierCode: missing on GameManager");
        return;
    }
    @try {
        NSMethodSignature *sig = [gm methodSignatureForSelector:setSel];
        NSInvocation *inv = sig ? [NSInvocation invocationWithMethodSignature:sig] : nil;
        if (!inv) {
            PE_LOG(@"ENTRY-FALLBACK no method signature for setTierId:andTierCode:");
            return;
        }
        NSNumber *tid = [NSNumber numberWithInt:savedTierId];
        __unsafe_unretained id tidArg = tid;
        const void *codeArg = (const void *)saved;
        [inv setTarget:gm];
        [inv setSelector:setSel];
        [inv setArgument:(void *)&tidArg atIndex:2];
        [inv setArgument:(void *)&codeArg atIndex:3];
        [inv invoke];
    } @catch (NSException *ex) {
        PE_LOG(@"ENTRY-FALLBACK setTierId:andTierCode: threw %@", ex);
        return;
    }

    char after[128];
    after[0] = '\0';
    const void *tc = PE_GameManagerTierCode(gm);
    if (tc) PE_StdStringData(tc, after, sizeof(after));
    int backId = -1;
    @try {
        id back = [gm performSelector:@selector(tierID)];
        if ([back isKindOfClass:[NSNumber class]]) backId = [back intValue];
    } @catch (NSException *ex) {
        (void)ex;
    }
    PE_LOG(@"ENTRY-FALLBACK table tier restored: tierId=%d tierCode=%s", backId, after);
}

static void PE_RunOfflineFallback(void) {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            PE_RunOfflineFallback();
        });
        return;
    }
    if (!PE_GetBool(&gForceEntry)) {
        PE_LOG(@"ENTRY-FALLBACK canceled: Force paid entry is OFF");
        return;
    }
    if (!PE_CanUseOfflineFallback()) {
        PE_LOG(@"ENTRY-FALLBACK failed: GameManager/MainManager fallback methods missing");
        return;
    }
    bool arm = __atomic_load_n(&gSavedTierValid, __ATOMIC_ACQUIRE);
    if (arm) __atomic_store_n(&gOfflineFallbackArmed, true, __ATOMIC_RELEASE);
    @try {
        id mm = PE_MainManagerInstance();
        if (mm) {
            PE_LOG(@"ENTRY-FALLBACK start: calling MainManager startHotSeatGame (capturedTier=%s tierId=%d)",
                   gSavedTierCStr, (int)__atomic_load_n(&gSavedTierID, __ATOMIC_ACQUIRE));
            [mm performSelector:@selector(startHotSeatGame)];
        } else {
            id gm = PE_GameManagerInstance();
            PE_LOG(@"ENTRY-FALLBACK start: calling GameManager startHotSeatGame");
            [gm performSelector:@selector(startHotSeatGame)];
        }
    } @catch (NSException *ex) {
        PE_LOG(@"ENTRY-FALLBACK exception: %@", ex);
    }
    bool stillArmed = __atomic_exchange_n(&gOfflineFallbackArmed, false, __ATOMIC_ACQ_REL);
    if (arm && stillArmed) {
        PE_LOG(@"ENTRY-FALLBACK warning: cleanGame was not seen; tier was not restored");
    }
    __atomic_store_n(&gOfflineFallbackAtMs, PE_NowMs(), __ATOMIC_RELEASE);
    PE_LOG(@"ENTRY-FALLBACK return: startHotSeatGame returned");
    PE_PostUserInfoChanged();
}

static bool PE_ScheduleOfflineFallback(uint32_t code, uint32_t aux) {
    if (__atomic_exchange_n(&gOfflineFallbackStarted, true, __ATOMIC_ACQ_REL)) return false;
    __atomic_store_n(&gOfflineFallbackRequested, 1, __ATOMIC_RELEASE);
    __atomic_store_n(&gOfflineFallbackAtMs, PE_NowMs(), __ATOMIC_RELEASE);
    PE_LOG(@"ENTRY-FALLBACK scheduled: server resultCode=%u aux=0x%08x; popup skipped; local game starts in 600 ms",
           code, aux);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        PE_RunOfflineFallback();
    });
    return true;
}

/* startOfflineGame:restart: calls cleanGame after it clears tier data and
 * before setUpGame loads table sprites from GameManager tierCode. */
static void PE_HookCleanGame(id self, SEL _cmd) {
    if (o_cleanGame) o_cleanGame(self, _cmd);
    if (__atomic_exchange_n(&gOfflineFallbackArmed, false, __ATOMIC_ACQ_REL)) {
        PE_RestoreSelectedTierInGameManager(self);
    }
}

/* ---- insufficient-funds diagnostic and matchmaking proof ---- */

static void PE_HookNotEnoughSetup(id self, SEL _cmd, uint64_t stateId, void *params) {
    uint32_t last = __atomic_load_n(&gLastQueueResult, __ATOMIC_ACQUIRE);
    uint64_t age = PE_AgeMs(PE_GetU64(&gLastQueueResultAtMs));
    int source = pe_classify_coins_popup(last, age);
    bool pending = __atomic_load_n(&gEntryRequestPending, __ATOMIC_ACQUIRE);
    const char *src = (source == PE_POPUP_SOURCE_SERVER_REJECT) ? "SERVER_REJECT" : "CLIENT_SELF_BLOCK";
    PE_LOG(@"Not Enough Coins popup: source=%s lastQueueResult=%d ageMs=%llu clientRequestPending=%d forceEntry=%d stateId=%llu server=%llu shown=%llu (serverValid=%d lock=%d)",
           src, (last == PE_QUEUE_RESULT_UNKNOWN) ? -1 : (int)last,
           (unsigned long long)(age == UINT64_MAX ? 999999u : age), pending ? 1 : 0,
           PE_GetBool(&gForceEntry) ? 1 : 0, (unsigned long long)stateId,
           (unsigned long long)PE_RealCoins(), (unsigned long long)PE_CurrentCoins(),
           PE_ServerCoinsValid() ? 1 : 0, PE_GetBool(&gLockCoins) ? 1 : 0);
    if (PE_GetBool(&gForceEntry) && source == PE_POPUP_SOURCE_SERVER_REJECT &&
        __atomic_load_n(&gOfflineFallbackRequested, __ATOMIC_ACQUIRE) > 0) {
        PE_LOG(@"Not Enough Coins popup suppressed: server reject was routed to the local game");
        return;
    }
    if (o_notEnoughSetup) o_notEnoughSetup(self, _cmd, stateId, params);
}

/* Called by MenuManager -startSingleMatch:... and MenuPlayerMatch -finishEnter
 * just before the game sends the match queue request. */
static void PE_HookEnterMatchQueue(id self, SEL _cmd, const void *tier, id opponentID,
                                   BOOL isChallenge, BOOL isRematch,
                                   BOOL convertCash, BOOL forceAllIn, int relationship) {
    PE_EnsureHooksInstalled();
    __atomic_store_n(&gOfflineFallbackStarted, false, __ATOMIC_RELEASE);
    __atomic_store_n(&gOfflineFallbackRequested, 0, __ATOMIC_RELEASE);
    PE_CaptureSelectedTier(tier);
    __atomic_store_n(&gEntryRequestPending, true, __ATOMIC_RELEASE);
    PE_StoreU64(&gEntryRequestAtMs, PE_NowMs());
    __atomic_store_n(&gLastQueueResult, PE_QUEUE_RESULT_UNKNOWN, __ATOMIC_RELEASE);
    PE_StoreU64(&gLastQueueResultAtMs, 0);
    PE_LOG(@"CLIENT-SENT Match queue request: source=client tier=%s convertCash=%d forceAllIn=%d isChallenge=%d isRematch=%d relationship=%d forceEntry=%d server=%llu shown=%llu",
           gSavedTierValid ? gSavedTierCStr : "(none)",
           convertCash ? 1 : 0, forceAllIn ? 1 : 0, isChallenge ? 1 : 0, isRematch ? 1 : 0,
           relationship, PE_GetBool(&gForceEntry) ? 1 : 0,
           (unsigned long long)PE_RealCoins(), (unsigned long long)PE_CurrentCoins());
    PE_PostUserInfoChanged();
    if (o_enterMatchQueue) {
        o_enterMatchQueue(self, _cmd, tier, opponentID, isChallenge, isRematch,
                          convertCash, forceAllIn, relationship);
    }
}

/* Server response for the match queue request. The result code is the uint32
 * at event +0x48 (binary 0x1003e8824). Code 2 takes the NOT_ENOUGH_COINS path.
 * With Force paid entry ON, code 2 now closes the VS state and starts the
 * local hot-seat game instead of calling MenuNotEnoughCoins. */
static void PE_HookEnterQueueResult(id self, SEL _cmd, const void *event) {
    uint32_t code = PE_QUEUE_RESULT_UNKNOWN;
    uint32_t aux = 0;
    uint32_t queueId = 0;
    if (event) {
        code = *(const uint32_t *)((const uint8_t *)event + 0x48);
        aux = *(const uint32_t *)((const uint8_t *)event + 0x44);
        queueId = *(const uint32_t *)((const uint8_t *)event + 0x40);
    }
    bool wasPending = __atomic_exchange_n(&gEntryRequestPending, false, __ATOMIC_ACQ_REL);
    __atomic_store_n(&gLastQueueResult, code, __ATOMIC_RELEASE);
    PE_StoreU64(&gLastQueueResultAtMs, PE_NowMs());
    const char *meaning = "OTHER";
    if (code == PE_QUEUE_RESULT_NOT_ENOUGH_COINS) meaning = "NOT_ENOUGH_COINS";
    else if (code == 4) meaning = "BACK";
    else if (code == 5) meaning = "REMATCH";
    PE_LOG(@"SERVER-REPLY Match queue result: source=server resultCode=%u (%s) eventAux=0x%08x queueId=%u clientRequestPending=%d forceEntry=%d server=%llu shown=%llu",
           code, meaning, aux, queueId, wasPending ? 1 : 0, PE_GetBool(&gForceEntry) ? 1 : 0,
           (unsigned long long)PE_RealCoins(), (unsigned long long)PE_CurrentCoins());
    PE_PostUserInfoChanged();

    if (pe_use_offline_fallback(PE_GetBool(&gForceEntry) ? true : false, code)) {
        if (PE_CanUseOfflineFallback()) {
            PE_LOG(@"SERVER-REJECT -> LOCAL-GAME: NOT_ENOUGH_COINS (2) intercepted; Not Enough Coins popup is not shown");
            if ([NSThread isMainThread]) {
                if ([self respondsToSelector:@selector(backButtonCallback)]) {
                    [self performSelector:@selector(backButtonCallback)];
                }
            } else {
                dispatch_async(dispatch_get_main_queue(), ^{
                    if ([self respondsToSelector:@selector(backButtonCallback)]) {
                        [self performSelector:@selector(backButtonCallback)];
                    }
                });
            }
            PE_ScheduleOfflineFallback(code, aux);
            return;
        }
        PE_LOG(@"ENTRY-FALLBACK unavailable: GameManager/MainManager methods missing; original handler runs");
    }
    if (o_enterQueueResult) o_enterQueueResult(self, _cmd, event);
}

/* ---- hook installer (validated, restorable, non-stop) ---- */

typedef struct {
    Class cls;
    SEL sel;
    IMP replacement;
    const char *className;
    const char *selName;
} PEHookRecord;

#define PE_MAX_HOOKS 40
static PEHookRecord gHookRecords[PE_MAX_HOOKS];
static volatile int gHookRecordCount = 0;
static bool gHooksInstalledOnce = false;

static BOOL PE_ClassOwnsInstanceMethod(Class cls, SEL sel) {
    unsigned int count = 0;
    Method *list = class_copyMethodList(cls, &count);
    if (!list) return NO;
    BOOL owns = NO;
    for (unsigned int i = 0; i < count; i++) {
        if (list[i] && method_getName(list[i]) == sel) { owns = YES; break; }
    }
    free(list);
    return owns;
}

static BOOL PE_HookMethod(const char *className, const char *selName,
                          IMP replacement, IMP *outOriginal,
                          const char *expectedEncoding) {
    if (!className || !selName || !replacement) return NO;
    Class cls = objc_getClass(className);
    if (!cls) {
        PE_LOG(@"skip %s: class %s not found", selName, className);
        return NO;
    }
    SEL sel = sel_registerName(selName);
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) {
        PE_LOG(@"skip %s: method not found on %s", selName, className);
        return NO;
    }
    const char *enc = method_getTypeEncoding(m);
    if (expectedEncoding && (!enc || strcmp(enc, expectedEncoding) != 0)) {
        PE_LOG(@"skip %s: unexpected encoding %s (want %s)", selName,
               enc ? enc : "(null)", expectedEncoding);
        return NO;
    }
    if (!PE_ClassOwnsInstanceMethod(cls, sel)) {
        PE_LOG(@"note: %s -%s is inherited; hooking shared method", className, selName);
    }
    IMP orig = method_getImplementation(m);
    if (!orig) {
        PE_LOG(@"skip %s: no IMP on %s", selName, className);
        return NO;
    }
    if (orig == replacement) return NO;
    if (outOriginal) *outOriginal = orig;
    method_setImplementation(m, replacement);
    return YES;
}

static void PE_RegisterHook(const char *className, const char *selName, IMP replacement) {
    Class cls = objc_getClass(className);
    SEL sel = sel_registerName(selName);
    PE_SpinLock(&gHookLock);
    if (gHookRecordCount >= PE_MAX_HOOKS) {
        PE_SpinUnlock(&gHookLock);
        PE_LOG(@"hook record table full: %s -%s", className, selName);
        return;
    }
    if (!cls || !sel) {
        PE_SpinUnlock(&gHookLock);
        PE_LOG(@"hook record missing class/sel: %s -%s", className, selName);
        return;
    }
    PEHookRecord *r = &gHookRecords[gHookRecordCount];
    r->cls = cls;
    r->sel = sel;
    r->replacement = replacement;
    r->className = className;
    r->selName = selName;
    __atomic_store_n(&gHookRecordCount, gHookRecordCount + 1, __ATOMIC_RELEASE);
    PE_SpinUnlock(&gHookLock);
}

#define PE_HOOK(cls, selname, fn, origfn, enc) do { \
    IMP _orig = NULL; \
    if (PE_HookMethod((cls), (selname), (IMP)(fn), &_orig, (enc))) { \
        (origfn) = (__typeof__(origfn))_orig; \
        PE_RegisterHook((cls), (selname), (IMP)(fn)); \
        installed++; \
    } \
} while (0)

/* Re-apply our IMP if the game or another tweak replaces it. Called on a
 * 0.5-second main-queue timer, on app activation, on user-info updates, and
 * from the matchmaking hooks. */
static void PE_EnsureHooksInstalled(void) {
    PE_SpinLock(&gHookLock);
    int n = __atomic_load_n(&gHookRecordCount, __ATOMIC_ACQUIRE);
    for (int i = 0; i < n; i++) {
        PEHookRecord *r = &gHookRecords[i];
        if (!r->cls || !r->sel || !r->replacement) continue;
        Method m = class_getInstanceMethod(r->cls, r->sel);
        if (!m) continue;
        if (method_getImplementation(m) == r->replacement) continue;
        method_setImplementation(m, r->replacement);
        PE_LOG(@"hook restored: %s -%s", r->className, r->selName);
    }
    PE_SpinUnlock(&gHookLock);
}

static dispatch_source_t gHookKeeperTimer = NULL;

static void PE_StartHookKeeper(void) {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            PE_StartHookKeeper();
        });
        return;
    }
    if (gHookKeeperTimer) {
        PE_EnsureHooksInstalled();
        return;
    }
    dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0,
                                                     dispatch_get_main_queue());
    if (!timer) {
        PE_LOG(@"hook keeper timer unavailable");
        return;
    }
    uint64_t interval = (uint64_t)(0.5 * NSEC_PER_SEC);
    dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, (int64_t)interval),
                              interval, (uint64_t)(50 * NSEC_PER_MSEC));
    dispatch_source_set_event_handler(timer, ^{
        PE_EnsureHooksInstalled();
    });
    dispatch_resume(timer);
    gHookKeeperTimer = timer;
    PE_LOG(@"hook keeper active: %d hooks, check every 0.5s",
           __atomic_load_n(&gHookRecordCount, __ATOMIC_ACQUIRE));
    PE_EnsureHooksInstalled();
}

static void PE_InstallHooks(void) {
    if (gHooksInstalledOnce) {
        PE_EnsureHooksInstalled();
        return;
    }
    gHooksInstalledOnce = true;
    int installed = 0;
    s_coins = sel_registerName("coins");
    s_setCoins = sel_registerName("setCoins:");
    s_level = sel_registerName("level");
    s_setLevel = sel_registerName("setLevel:");
    s_getCueMaxCharges = sel_registerName("getCueMaxCharges:");

    /* UserInfo: coins, level, cues */
    PE_HOOK("UserInfo", "coins", PE_HookCoins, o_coins, "Q16@0:8");
    PE_HOOK("UserInfo", "setCoins:", PE_HookSetCoins, o_setCoins, "v24@0:8Q16");
    PE_HOOK("UserInfo", "hasEnoughCoins:", PE_HookHasEnoughCoins, o_hasEnoughCoins, "B24@0:8Q16");
    PE_HOOK("UserInfo", "level", PE_HookLevel, o_level, "i16@0:8");
    PE_HOOK("UserInfo", "setLevel:", PE_HookSetLevel, o_setLevel, "v20@0:8i16");
    PE_HOOK("UserInfo", "getCueStats:", PE_HookGetCueStats, o_getCueStats, "{CueStats=IIII}20@0:8i16");
    PE_HOOK("UserInfo", "getCueStatsWithBonus:", PE_HookGetCueStatsWithBonus, o_getCueStatsWithBonus, "{CueStatsWithBonus=IIII}20@0:8i16");
    PE_HOOK("UserInfo", "isCueOwned:", PE_HookIsCueOwned, o_isCueOwned, "B20@0:8i16");
    PE_HOOK("UserInfo", "getCueUnlockLevel:", PE_HookGetCueUnlockLevel, o_getCueUnlockLevel, "i20@0:8i16");
    PE_HOOK("UserInfo", "getCueChargesLeft:", PE_HookGetCueChargesLeft, o_getCueChargesLeft, "i20@0:8i16");
    PE_HOOK("UserInfo", "getCueMaxCharges:", PE_HookGetCueMaxCharges, o_getCueMaxCharges, "i20@0:8i16");
    PE_HOOK("UserInfo", "cleanOwnedCues", PE_HookCleanOwnedCues, o_cleanOwnedCues, "v16@0:8");

    /* MenuTierSelectorNode: table (tier) locks */
    PE_HOOK("MenuTierSelectorNode", "tryToLockTier", PE_HookTryToLockTier, o_tryToLockTier, "v16@0:8");
    PE_HOOK("MenuTierSelectorNode", "tryCreateCustomLock", PE_HookTryCreateCustomLock, o_tryCreateCustomLock, "B16@0:8");
    PE_HOOK("MenuTierSelectorNode", "createTierTrophiesLock", PE_HookCreateTierTrophiesLock, o_createTierTrophiesLock, "v16@0:8");
    PE_HOOK("MenuTierSelectorNode", "createLockContentForTierCode:", PE_HookCreateLockContentForTierCode, o_createLockContentForTierCode, "v24@0:8r^v16");
    PE_HOOK("MenuTierSelectorNode", "createTrophiesLockContentForTierCode:", PE_HookCreateTrophiesLockContentForTierCode, o_createTrophiesLockContentForTierCode, "v24@0:8r^v16");

    /* Cue upgrade cost / requirement checks */
    PE_HOOK("MenuShopCuesNodeVictoryUpgradeButton", "upgradeCostForCueId", PE_HookUpgCostButton, o_upgCostButton, "q16@0:8");
    PE_HOOK("MenuShopCuesNodeVictoryUpgradeButton", "hasEnoughCoinsToUpgrade", PE_HookUpgEnoughButton, o_upgEnoughButton, "B16@0:8");
    PE_HOOK("MenuCuePiecesClaimPopupController", "upgradeCostForCueId", PE_HookUpgCostPieces, o_upgCostPieces, "q16@0:8");
    PE_HOOK("CueDetailsPopupController", "hasEnoughPiecesToUpgrade", PE_HookDetailsEnoughPieces, o_detailsEnoughPieces, "B16@0:8");
    PE_HOOK("MenuShopCuesNodeVictoryOwned", "hasEnoughPiecestoUpgrade", PE_HookOwnedEnoughPieces, o_ownedEnoughPieces, "B16@0:8");

    /* Matchmaking proof: client request + exact server response code. */
    PE_HOOK("MenuPlayerMatch", "enterMatchQueueOnTier:opponentID:isChallenge:isRematch:convertCash:forceAllIn:relationship:", PE_HookEnterMatchQueue, o_enterMatchQueue, "v52@0:8r^v16@24B32B36B40B44i48");
    PE_HOOK("MenuPlayerMatch", "networkEventEnterGameQueueResult:", PE_HookEnterQueueResult, o_enterQueueResult, "v24@0:8r^v16");

    /* Local fallback: restore the selected tier before setUpGame loads sprites. */
    PE_HOOK("GameManager", "cleanGame", PE_HookCleanGame, o_cleanGame, "v16@0:8");

    /* Diagnostic: logs the exact source that opens the Not Enough Coins popup. */
    PE_HOOK("MenuNotEnoughCoins", "setupWithStateId:parameters:", PE_HookNotEnoughSetup, o_notEnoughSetup, "v32@0:8Q16@24");

    PE_LOG(@"hooks installed: %d (records: %d)", installed,
           __atomic_load_n(&gHookRecordCount, __ATOMIC_ACQUIRE));
}

#pragma mark - UserInfo helpers (main thread only for menu actions)

@interface PEUserInfoShim : NSObject
+ (id)sharedUserInfo;
@end

static id PE_SharedUserInfo(void) {
    Class cls = objc_getClass("UserInfo");
    if (!cls) return nil;
    SEL sel = sel_registerName("sharedUserInfo");
    Class meta = object_getClass((id)cls);
    if (!meta || !class_respondsToSelector(meta, sel)) return nil;
    id result = nil;
    @try {
        result = [(id)cls sharedUserInfo];
    } @catch (NSException *ex) {
        (void)ex;
        result = nil;
    }
    return result;
}

static void PE_PostUserInfoChanged(void) {
    void (^post)(void) = ^{
        @try {
            [[NSNotificationCenter defaultCenter] postNotificationName:@"NotificationUserInfoChanged" object:nil];
        } @catch (NSException *ex) {
            (void)ex;
        }
    };
    if ([NSThread isMainThread]) post();
    else dispatch_async(dispatch_get_main_queue(), post);
}

static uint64_t PE_RealCoins(void) {
    if (PE_ServerCoinsValid()) return PE_GetU64(&gServerCoins);
    id ui = PE_SharedUserInfo();
    if (!ui || !o_coins || !s_coins) return 0;
    uint64_t v = 0;
    @try {
        v = o_coins(ui, s_coins);
    } @catch (NSException *ex) {
        (void)ex;
        v = 0;
    }
    return v;
}

static uint64_t PE_CurrentCoins(void) {
    if (PE_GetBool(&gLockCoins)) return PE_GetU64(&gLockValue);
    id ui = PE_SharedUserInfo();
    if (!ui || !o_coins || !s_coins) return 0;
    uint64_t v = 0;
    @try {
        v = o_coins(ui, s_coins);
    } @catch (NSException *ex) {
        (void)ex;
        v = 0;
    }
    return v;
}

static void PE_ApplyCoins(uint64_t value) {
    if (value > PE_MAX_COINS) value = PE_MAX_COINS;
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            PE_ApplyCoins(value);
        });
        return;
    }
    if (PE_GetBool(&gDebugLog)) {
        PE_LOG(@"local UI test coins changed (not sent to server): requested=%llu server=%llu",
               (unsigned long long)value, (unsigned long long)PE_RealCoins());
    }
    if (PE_GetBool(&gLockCoins)) {
        /* Keep UserInfo's real ivar untouched; only move the local display. */
        PE_StoreU64(&gLockValue, value);
        PE_SaveLockAmount(value);
        PE_PostUserInfoChanged();
        return;
    }
    id ui = PE_SharedUserInfo();
    if (!ui || !o_setCoins || !s_setCoins) return;
    @try {
        o_setCoins(ui, s_setCoins, value);
    } @catch (NSException *ex) {
        (void)ex;
    }
    PE_PostUserInfoChanged();
}

static void PE_SetUnlockAllTables(bool on) {
    PE_StoreBool(&gUnlockAllTables, on);
    PE_SaveBool(kPE_UnlockAllTables, on);
}

static void PE_SetForceEntry(bool on) {
    PE_StoreBool(&gForceEntry, on);
    PE_SaveBool(kPE_ForceEntry, on);
    if (on) {
        __atomic_store_n(&gOfflineFallbackStarted, false, __ATOMIC_RELEASE);
        __atomic_store_n(&gOfflineFallbackRequested, 0, __ATOMIC_RELEASE);
    }
    PE_LOG(@"mode: Force paid entry = %@ (send request; server code 2 starts local game on selected table)",
           on ? @"ON" : @"OFF");
    PE_PostUserInfoChanged();
}

static void PE_SetOwnAllCues(bool on) {
    PE_StoreBool(&gOwnAllCues, on);
    PE_SaveBool(kPE_OwnAllCues, on);
}

static void PE_SetMaxCueStats(bool on) {
    PE_StoreBool(&gMaxCueStats, on);
    PE_SaveBool(kPE_MaxCueStats, on);
}

static void PE_SetFreeUpgrades(bool on) {
    PE_StoreBool(&gFreeUpgrades, on);
    PE_SaveBool(kPE_FreeUpgrades, on);
}

static void PE_SetMaxPlayerLevel(bool on) {
    PE_StoreBool(&gMaxPlayerLevel, on);
    PE_SaveBool(kPE_MaxPlayerLevel, on);
    id ui = PE_SharedUserInfo();
    if (!ui || !o_setLevel || !o_level) return;
    if (on) {
        int real = o_level(ui, s_level);
        if (real > 0 && real != PE_MAX_LEVEL) {
            __atomic_store_n(&gSavedLevel, real, __ATOMIC_RELAXED);
        }
        o_setLevel(ui, s_setLevel, PE_MAX_LEVEL);
    } else {
        int restore = __atomic_load_n(&gSavedLevel, __ATOMIC_RELAXED);
        if (restore <= 0 || restore == PE_MAX_LEVEL) restore = 1;
        o_setLevel(ui, s_setLevel, restore);
    }
    PE_PostUserInfoChanged();
}

static void PE_SetLockCoins(bool on, uint64_t typedAmount) {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            PE_SetLockCoins(on, typedAmount);
        });
        return;
    }
    if (on) {
        uint64_t v = typedAmount;
        if (v == 0) v = PE_CurrentCoins();
        if (v > PE_MAX_COINS) v = PE_MAX_COINS;
        PE_StoreU64(&gLockValue, v);
        PE_SaveLockAmount(v);
        PE_StoreBool(&gLockCoins, true);
        PE_SaveBool(kPE_LockCoins, true);
    } else {
        PE_StoreBool(&gLockCoins, false);
        PE_SaveBool(kPE_LockCoins, false);
    }
    PE_PostUserInfoChanged();
}

#pragma mark - UI colors

static UIColor *PE_AccentColor(void) {
    return [UIColor colorWithRed:0.24 green:0.86 blue:0.46 alpha:1.0];
}
static UIColor *PE_PanelColor(void) {
    return [UIColor colorWithRed:0.055 green:0.078 blue:0.11 alpha:0.97];
}
static UIColor *PE_ButtonColor(void) {
    return [UIColor colorWithRed:0.13 green:0.18 blue:0.24 alpha:1.0];
}
static UIColor *PE_DimTextColor(void) {
    return [UIColor colorWithRed:0.62 green:0.68 blue:0.74 alpha:1.0];
}

static NSString *PE_FormatCoins(uint64_t v) {
    char buf[40];
    pe_format_grouped(v, buf, sizeof(buf));
    NSString *s = [NSString stringWithUTF8String:buf];
    return s ? s : @"0";
}

/* One-line status in the panel. Shows the entry mode and the last proven
 * client request / server reply so the user can see who blocked entry. */
static NSString *PE_EntryStatusText(BOOL mismatch) {
    BOOL force = PE_GetBool(&gForceEntry) ? YES : NO;
    uint32_t last = __atomic_load_n(&gLastQueueResult, __ATOMIC_ACQUIRE);
    uint64_t age = PE_AgeMs(PE_GetU64(&gLastQueueResultAtMs));
    if (last != PE_QUEUE_RESULT_UNKNOWN && age <= 15000u) {
        if (last == PE_QUEUE_RESULT_NOT_ENOUGH_COINS) {
            if (force) {
                uint32_t fb = __atomic_load_n(&gOfflineFallbackRequested, __ATOMIC_ACQUIRE);
                return fb
                    ? @"Server: NOT_ENOUGH_COINS (2). Local game fallback triggered."
                    : @"Force entry ON. Server: NOT_ENOUGH_COINS (2).";
            }
            return @"Force entry OFF. Server reply: NOT_ENOUGH_COINS (2).";
        }
        return [NSString stringWithFormat:@"%@ Last server reply: code %u.",
                force ? @"Force entry ON." : @"Force entry OFF.", last];
    }
    uint64_t reqAge = PE_AgeMs(PE_GetU64(&gEntryRequestAtMs));
    if (__atomic_load_n(&gEntryRequestPending, __ATOMIC_ACQUIRE) && reqAge <= 15000u) {
        return @"Client sent the match request. Waiting for the server reply...";
    }
    if (force) {
        return mismatch
            ? @"Local test coins (UI only). Force entry ON: code 2 starts a local game on the selected table."
            : @"Force entry ON: code 2 starts a local game on the selected table.";
    }
    return mismatch
        ? @"Local test coins (UI only). Server balance is lower. Paid tables need server coins."
        : @"Force entry OFF: client uses the real balance for local checks.";
}

#pragma mark - Pass-through views

/* Root view: touches that hit only the root view pass through to the game
 * window below. Controls (panel, buttons) still receive their touches. */
@interface PEPassThroughView : UIView
@end
@implementation PEPassThroughView
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *v = [super hitTest:point withEvent:event];
    return (v == self) ? nil : v;
}
@end

/* Overlay window: if nothing in our hierarchy was hit, return nil so UIKit
 * routes the touch to the next window (the game). The window is never made
 * key, so the game keeps keyboard focus and normal input behaviour. */
@interface PEOverlayWindow : UIWindow
@end
@implementation PEOverlayWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *v = [super hitTest:point withEvent:event];
    return (v == self) ? nil : v;
}
@end

#pragma mark - Floating button

@interface PEFloatButton : UIControl
@property (nonatomic, copy) void (^onTap)(void);
@property (nonatomic, weak) UIView *clampView;
@end
@implementation PEFloatButton {
    UILabel *_label;
    CGPoint _startPoint;
    CGPoint _startCenter;
    BOOL _dragging;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor colorWithRed:0.06 green:0.09 blue:0.13 alpha:0.92];
        self.layer.cornerRadius = frame.size.width / 2.0;
        self.layer.borderWidth = 1.5;
        self.layer.borderColor = PE_AccentColor().CGColor;
        _label = [[UILabel alloc] initWithFrame:self.bounds];
        _label.text = @"8BP";
        _label.textColor = [UIColor whiteColor];
        _label.font = [UIFont boldSystemFontOfSize:12.0];
        _label.textAlignment = NSTextAlignmentCenter;
        _label.userInteractionEnabled = NO;
        [self addSubview:_label];
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    _label.frame = self.bounds;
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    UITouch *t = touches.anyObject;
    _startPoint = [t locationInView:self.superview];
    _startCenter = self.center;
    _dragging = NO;
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    UITouch *t = touches.anyObject;
    CGPoint p = [t locationInView:self.superview];
    CGFloat dx = p.x - _startPoint.x;
    CGFloat dy = p.y - _startPoint.y;
    if (!_dragging && (dx * dx + dy * dy) > 81.0) _dragging = YES;
    if (!_dragging) return;
    CGPoint c = CGPointMake(_startCenter.x + dx, _startCenter.y + dy);
    UIView *cv = self.clampView;
    if (cv) {
        CGFloat r = self.bounds.size.width / 2.0;
        CGFloat minX = r + 4.0, maxX = cv.bounds.size.width - r - 4.0;
        CGFloat minY = r + 4.0, maxY = cv.bounds.size.height - r - 4.0;
        if (maxX < minX) { minX = maxX = cv.bounds.size.width / 2.0; }
        if (maxY < minY) { minY = maxY = cv.bounds.size.height / 2.0; }
        c.x = MAX(minX, MIN(maxX, c.x));
        c.y = MAX(minY, MIN(maxY, c.y));
    }
    self.center = c;
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (!_dragging) {
        if (self.onTap) self.onTap();
        return;
    }
    UIView *cv = self.clampView;
    if (cv && cv.bounds.size.width > 1.0 && cv.bounds.size.height > 1.0) {
        double nx = (double)(self.center.x / cv.bounds.size.width);
        double ny = (double)(self.center.y / cv.bounds.size.height);
        NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
        [d setDouble:nx forKey:kPE_FloatX];
        [d setDouble:ny forKey:kPE_FloatY];
    }
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    _dragging = NO;
}
@end

#pragma mark - Menu panel

@interface PEPanelView : UIView
@property (nonatomic, copy) void (^onClose)(void);
- (void)refreshCoins;
@end

@implementation PEPanelView {
    UILabel *_titleLabel;
    UIButton *_closeButton;
    UILabel *_hintLabel;

    UILabel *_coinsHeaderLabel;
    UILabel *_coinsLabel;
    UIView *_amountBox;
    UILabel *_amountTitle;
    UILabel *_amountLabel;
    UISwitch *_lockSwitch;
    NSMutableArray<UIButton *> *_keyButtons;
    UIButton *_addButton;
    UIButton *_setButton;

    UILabel *_tablesHeaderLabel;
    UILabel *_entryHeaderLabel;
    UILabel *_cuesHeaderLabel;
    NSMutableArray<UILabel *> *_rowLabels;
    NSMutableArray<UISwitch *> *_rowSwitches;

    NSString *_digits;
}

- (UILabel *)pe_label:(NSString *)text size:(CGFloat)size weight:(UIFontWeight)weight color:(UIColor *)color {
    UILabel *l = [[UILabel alloc] initWithFrame:CGRectZero];
    l.text = text;
    l.font = [UIFont systemFontOfSize:size weight:weight];
    l.textColor = color;
    l.backgroundColor = [UIColor clearColor];
    l.adjustsFontSizeToFitWidth = YES;
    l.minimumScaleFactor = 0.65;
    l.numberOfLines = 1;
    return l;
}

- (UIButton *)pe_button:(NSString *)title action:(SEL)action size:(CGFloat)size {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.backgroundColor = PE_ButtonColor();
    b.layer.cornerRadius = 6.0;
    b.titleLabel.font = [UIFont systemFontOfSize:size weight:UIFontWeightSemibold];
    [b setTitle:title forState:UIControlStateNormal];
    [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    b.showsTouchWhenHighlighted = YES;
    return b;
}

- (UISwitch *)pe_switch:(NSInteger)tag on:(BOOL)on {
    UISwitch *sw = [[UISwitch alloc] initWithFrame:CGRectMake(0, 0, 51, 31)];
    sw.onTintColor = PE_AccentColor();
    sw.transform = CGAffineTransformMakeScale(0.76, 0.76);
    sw.on = on;
    sw.tag = tag;
    [sw addTarget:self action:@selector(switchChanged:) forControlEvents:UIControlEventValueChanged];
    [self addSubview:sw];
    return sw;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;

    self.backgroundColor = PE_PanelColor();
    self.layer.cornerRadius = 14.0;
    self.layer.borderWidth = 1.0;
    self.layer.borderColor = [UIColor colorWithRed:0.24 green:0.86 blue:0.46 alpha:0.55].CGColor;
    self.clipsToBounds = YES;
    _digits = @"";

    UIColor *white = [UIColor whiteColor];
    UIColor *dim = PE_DimTextColor();
    UIColor *accent = PE_AccentColor();

    _titleLabel = [self pe_label:@"8 BALL POOL ENHANCER  v1.3" size:13.0 weight:UIFontWeightBold color:accent];
    [self addSubview:_titleLabel];

    _closeButton = [self pe_button:@"X" action:@selector(closeTapped) size:12.0];
    _closeButton.layer.cornerRadius = 13.0;
    [self addSubview:_closeButton];

    _hintLabel = [self pe_label:@"Force entry ON: code 2 starts a local game on the selected table."
                           size:9.5 weight:UIFontWeightRegular color:dim];
    _hintLabel.textAlignment = NSTextAlignmentCenter;
    _hintLabel.adjustsFontSizeToFitWidth = YES;
    [self addSubview:_hintLabel];

    /* ---- left column: coins ---- */
    _coinsHeaderLabel = [self pe_label:@"LOCAL TEST COINS (UI ONLY)" size:10.0 weight:UIFontWeightBold color:dim];
    [self addSubview:_coinsHeaderLabel];

    _coinsLabel = [self pe_label:@"Local UI: 0\nServer: 0" size:10.5 weight:UIFontWeightSemibold color:white];
    _coinsLabel.numberOfLines = 2;
    _coinsLabel.minimumScaleFactor = 0.55;
    [self addSubview:_coinsLabel];

    _amountBox = [[UIView alloc] initWithFrame:CGRectZero];
    _amountBox.backgroundColor = [UIColor colorWithRed:0.025 green:0.035 blue:0.05 alpha:1.0];
    _amountBox.layer.cornerRadius = 6.0;
    _amountBox.layer.borderWidth = 1.0;
    _amountBox.layer.borderColor = [UIColor colorWithRed:0.24 green:0.86 blue:0.46 alpha:0.35].CGColor;
    _amountBox.clipsToBounds = YES;
    [self addSubview:_amountBox];

    _amountTitle = [self pe_label:@"AMOUNT" size:9.5 weight:UIFontWeightBold color:dim];
    [_amountBox addSubview:_amountTitle];

    _amountLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    _amountLabel.text = @"0";
    _amountLabel.font = [UIFont monospacedDigitSystemFontOfSize:15.0 weight:UIFontWeightBold];
    _amountLabel.textColor = accent;
    _amountLabel.textAlignment = NSTextAlignmentRight;
    _amountLabel.adjustsFontSizeToFitWidth = YES;
    _amountLabel.minimumScaleFactor = 0.5;
    _amountLabel.numberOfLines = 1;
    [_amountBox addSubview:_amountLabel];

    _keyButtons = [NSMutableArray array];
    NSArray<NSString *> *keyTitles = @[@"1", @"2", @"3", @"4", @"5", @"6", @"7", @"8", @"9", @"C", @"0", @"⌫"];
    for (NSString *title in keyTitles) {
        CGFloat fs = (title.length == 1 && [title characterAtIndex:0] >= '0' && [title characterAtIndex:0] <= '9') ? 15.0 : 11.5;
        UIButton *b = [self pe_button:title action:@selector(keyTapped:) size:fs];
        [_keyButtons addObject:b];
        [self addSubview:b];
    }

    _addButton = [self pe_button:@"Add test coins" action:@selector(addTapped) size:12.0];
    _addButton.titleLabel.adjustsFontSizeToFitWidth = YES;
    _addButton.titleLabel.minimumScaleFactor = 0.75;
    _addButton.accessibilityLabel = @"Add local test coins (UI only, not server balance)";
    _addButton.accessibilityHint = @"Changes the local display only. The Miniclip server balance does not change.";
    _addButton.backgroundColor = [UIColor colorWithRed:0.10 green:0.45 blue:0.25 alpha:1.0];
    [self addSubview:_addButton];

    _setButton = [self pe_button:@"Set test coins" action:@selector(setTapped) size:12.0];
    _setButton.titleLabel.adjustsFontSizeToFitWidth = YES;
    _setButton.titleLabel.minimumScaleFactor = 0.75;
    _setButton.accessibilityLabel = @"Set local test coins (UI only, not server balance)";
    _setButton.accessibilityHint = @"Changes the local display only. The Miniclip server balance does not change.";
    [self addSubview:_setButton];

    /* lock switch in the coins header row (tag 6; tag 5 is Force paid entry) */
    _lockSwitch = [self pe_switch:6 on:(PE_GetBool(&gLockCoins) ? YES : NO)];
    _lockSwitch.accessibilityLabel = @"Lock local test coins (UI only)";
    _lockSwitch.accessibilityHint = @"Keeps the local test display value. The Miniclip server balance is unchanged.";

    /* ---- right column: toggles ---- */
    _tablesHeaderLabel = [self pe_label:@"TABLES" size:10.0 weight:UIFontWeightBold color:dim];
    [self addSubview:_tablesHeaderLabel];

    _entryHeaderLabel = [self pe_label:@"MATCH ENTRY (CLIENT)" size:10.0 weight:UIFontWeightBold color:dim];
    [self addSubview:_entryHeaderLabel];

    _cuesHeaderLabel = [self pe_label:@"CUES & UPGRADES" size:10.0 weight:UIFontWeightBold color:dim];
    [self addSubview:_cuesHeaderLabel];

    NSArray<NSString *> *rowTitles = @[@"Unlock all tables", @"Max player level", @"Own all cues", @"Max cue stats", @"Free upgrades", @"Force paid entry"];
    BOOL rowState[6] = {
        PE_GetBool(&gUnlockAllTables) ? YES : NO,
        PE_GetBool(&gMaxPlayerLevel) ? YES : NO,
        PE_GetBool(&gOwnAllCues) ? YES : NO,
        PE_GetBool(&gMaxCueStats) ? YES : NO,
        PE_GetBool(&gFreeUpgrades) ? YES : NO,
        PE_GetBool(&gForceEntry) ? YES : NO
    };
    _rowLabels = [NSMutableArray array];
    _rowSwitches = [NSMutableArray array];
    for (NSUInteger i = 0; i < rowTitles.count; i++) {
        UILabel *l = [self pe_label:rowTitles[i] size:12.5 weight:UIFontWeightMedium color:white];
        [self addSubview:l];
        [_rowLabels addObject:l];
        UISwitch *sw = [self pe_switch:(NSInteger)i on:rowState[i]];
        [_rowSwitches addObject:sw];
    }

    [self refreshCoins];
    return self;
}

- (void)refreshCoins {
    if (!_coinsLabel) return;
    uint64_t shown = PE_CurrentCoins();
    uint64_t real = PE_RealCoins();
    BOOL mismatch = (PE_ServerCoinsValid() && pe_should_warn_local_coins(shown, real)) ? YES : NO;
    _coinsLabel.text = [NSString stringWithFormat:@"Local UI: %@\nServer: %@",
                        PE_FormatCoins(shown), PE_FormatCoins(real)];
    _coinsLabel.textColor = mismatch
        ? [UIColor colorWithRed:1.0 green:0.70 blue:0.22 alpha:1.0]
        : [UIColor whiteColor];
    if (_hintLabel) {
        _hintLabel.text = PE_EntryStatusText(mismatch);
    }
}

- (void)updateAmountLabel {
    if (_digits.length == 0) {
        _amountLabel.text = @"0";
        return;
    }
    const char *c = _digits.UTF8String;
    uint64_t v = 0;
    if (c && pe_parse_amount(c, strlen(c), &v)) {
        _amountLabel.text = PE_FormatCoins(v);
    } else {
        _amountLabel.text = @"0";
    }
}

- (void)keyTapped:(UIButton *)sender {
    NSString *t = [sender titleForState:UIControlStateNormal];
    if (!t) return;
    if ([t isEqualToString:@"C"]) {
        _digits = @"";
    } else if ([t isEqualToString:@"⌫"]) {
        if (_digits.length > 0) _digits = [_digits substringToIndex:_digits.length - 1];
    } else if (t.length == 1 && [t characterAtIndex:0] >= '0' && [t characterAtIndex:0] <= '9') {
        if (_digits.length >= 18) return;
        if ([_digits isEqualToString:@"0"]) _digits = @"";
        _digits = [_digits stringByAppendingString:t];
    } else {
        return;
    }
    [self updateAmountLabel];
}

- (uint64_t)typedAmountValid:(BOOL *)valid {
    const char *c = _digits.UTF8String;
    uint64_t v = 0;
    BOOL ok = (c && _digits.length > 0 && pe_parse_amount(c, strlen(c), &v)) ? YES : NO;
    if (valid) *valid = ok;
    return ok ? v : 0;
}

- (void)addTapped {
    BOOL ok = NO;
    uint64_t amount = [self typedAmountValid:&ok];
    if (!ok || amount == 0) return;
    uint64_t cur = PE_CurrentCoins();
    uint64_t nv = pe_saturating_add(cur, amount);
    PE_ApplyCoins(nv);
    [self refreshCoins];
}

- (void)setTapped {
    BOOL ok = NO;
    uint64_t amount = [self typedAmountValid:&ok];
    if (!ok) return;
    PE_ApplyCoins(amount);
    [self refreshCoins];
}

- (void)closeTapped {
    if (self.onClose) self.onClose();
}

- (void)switchChanged:(UISwitch *)sw {
    BOOL on = sw.isOn;
    switch (sw.tag) {
        case 0:
            PE_SetUnlockAllTables(on ? true : false);
            break;
        case 1:
            PE_SetMaxPlayerLevel(on ? true : false);
            break;
        case 2:
            PE_SetOwnAllCues(on ? true : false);
            break;
        case 3:
            PE_SetMaxCueStats(on ? true : false);
            break;
        case 4:
            PE_SetFreeUpgrades(on ? true : false);
            break;
        case 5:
            PE_SetForceEntry(on ? true : false);
            [self refreshCoins];
            break;
        case 6: {
            BOOL ok = NO;
            uint64_t amt = [self typedAmountValid:&ok];
            if (!ok) amt = 0;
            PE_SetLockCoins(on ? true : false, amt);
            [self refreshCoins];
            break;
        }
        default:
            break;
    }
}

- (void)layoutRow:(NSUInteger)i x:(CGFloat)x width:(CGFloat)w y:(CGFloat)y height:(CGFloat)h {
    if (i >= _rowLabels.count || i >= _rowSwitches.count) return;
    UILabel *lab = _rowLabels[i];
    UISwitch *sw = _rowSwitches[i];
    lab.frame = CGRectMake(x, y, w - 46.0, h);
    sw.center = CGPointMake(x + w - 20.0, y + h / 2.0);
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat W = self.bounds.size.width;
    CGFloat H = self.bounds.size.height;
    if (W < 100.0 || H < 100.0) return;

    CGFloat p = (W < 380.0) ? 8.0 : 12.0;
    _titleLabel.frame = CGRectMake(p + 2.0, 7.0, W - 2.0 * p - 36.0, 18.0);
    _closeButton.frame = CGRectMake(W - p - 26.0, 5.0, 26.0, 26.0);
    _hintLabel.frame = CGRectMake(p, H - 18.0, W - 2.0 * p, 12.0);

    CGFloat contentTop = 30.0;
    CGFloat contentBottom = H - 23.0;
    CGFloat lw = MIN(220.0, (W - 3.0 * p) * 0.44);
    CGFloat rx = p + lw + p;
    CGFloat rw = W - p - rx;

    /* left column */
    _coinsHeaderLabel.frame = CGRectMake(p, contentTop, lw - 44.0, 14.0);
    _lockSwitch.center = CGPointMake(p + lw - 19.0, contentTop + 7.0);
    CGFloat y = contentTop + 18.0;
    _coinsLabel.frame = CGRectMake(p, y, lw, 28.0);
    y += 32.0;
    _amountBox.frame = CGRectMake(p, y, lw, 24.0);
    _amountTitle.frame = CGRectMake(7.0, 0.0, 62.0, 24.0);
    _amountLabel.frame = CGRectMake(72.0, 0.0, lw - 80.0, 24.0);
    y += 28.0;

    CGFloat gap = 4.0;
    CGFloat actionH = 27.0;
    CGFloat actionY = contentBottom - actionH;
    CGFloat half = (lw - gap) / 2.0;
    _addButton.frame = CGRectMake(p, actionY, half, actionH);
    _setButton.frame = CGRectMake(p + half + gap, actionY, lw - half - gap, actionH);

    CGFloat keysBottom = actionY - gap;
    CGFloat keyH = floor((keysBottom - y - 3.0 * gap) / 4.0);
    if (keyH > 28.0) keyH = 28.0;
    if (keyH < 18.0) keyH = 18.0;
    CGFloat keysTop = y + (keysBottom - y - (4.0 * keyH + 3.0 * gap)) / 2.0;
    if (keysTop < y) keysTop = y;
    CGFloat keyW = (lw - 2.0 * gap) / 3.0;
    for (NSUInteger i = 0; i < _keyButtons.count; i++) {
        NSUInteger row = i / 3;
        NSUInteger col = i % 3;
        _keyButtons[i].frame = CGRectMake(p + (CGFloat)col * (keyW + gap),
                                          keysTop + (CGFloat)row * (keyH + gap),
                                          keyW, keyH);
    }

    /* right column: 3 headers, 6 rows (tags 0,1 | 5 | 2,3,4) */
    CGFloat headerH = 14.0;
    CGFloat secGap = 4.0;
    CGFloat avail = contentBottom - contentTop;
    CGFloat totalBase = 3.0 * headerH + 2.0 * secGap;
    CGFloat rowH = 32.0;
    if (totalBase + 6.0 * rowH > avail) {
        rowH = floor((avail - totalBase) / 6.0);
        if (rowH < 22.0) rowH = 22.0;
    }
    CGFloat total = totalBase + 6.0 * rowH;
    CGFloat ry = contentTop + ((avail > total) ? (avail - total) / 2.0 : 0.0);
    _tablesHeaderLabel.frame = CGRectMake(rx, ry, rw, headerH);
    ry += headerH;
    [self layoutRow:0 x:rx width:rw y:ry height:rowH];
    ry += rowH;
    [self layoutRow:1 x:rx width:rw y:ry height:rowH];
    ry += rowH;
    ry += secGap;
    _entryHeaderLabel.frame = CGRectMake(rx, ry, rw, headerH);
    ry += headerH;
    [self layoutRow:5 x:rx width:rw y:ry height:rowH];
    ry += rowH;
    ry += secGap;
    _cuesHeaderLabel.frame = CGRectMake(rx, ry, rw, headerH);
    ry += headerH;
    [self layoutRow:2 x:rx width:rw y:ry height:rowH];
    ry += rowH;
    [self layoutRow:3 x:rx width:rw y:ry height:rowH];
    ry += rowH;
    [self layoutRow:4 x:rx width:rw y:ry height:rowH];
}
@end

#pragma mark - Overlay view controller

@interface PEMenuController : UIViewController
@end

@implementation PEMenuController {
    PEFloatButton *_floatButton;
    PEPanelView *_panel;
    id _userInfoObserver;
}

- (void)loadView {
    PEPassThroughView *v = [[PEPassThroughView alloc] initWithFrame:[[UIScreen mainScreen] bounds]];
    v.backgroundColor = [UIColor clearColor];
    v.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.view = v;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    if (!self.view) return;
    __weak PEMenuController *weakSelf = self;

    _panel = [[PEPanelView alloc] initWithFrame:CGRectMake(0, 0, 520, 300)];
    _panel.hidden = YES;
    _panel.onClose = ^{
        PEMenuController *s = weakSelf;
        if (s) s->_panel.hidden = YES;
    };
    [self.view addSubview:_panel];

    _floatButton = [[PEFloatButton alloc] initWithFrame:CGRectMake(0, 0, 44, 44)];
    _floatButton.clampView = self.view;
    _floatButton.onTap = ^{
        PEMenuController *s = weakSelf;
        if (s) [s togglePanel];
    };
    [self.view addSubview:_floatButton];

    /* Delivered on the main queue, even when the game posts the
     * notification from a network or worker thread. */
    _userInfoObserver = [[NSNotificationCenter defaultCenter]
        addObserverForName:@"NotificationUserInfoChanged"
                    object:nil
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification *note) {
        (void)note;
        PEMenuController *s = weakSelf;
        if (s) [s userInfoChanged];
    }];
}

- (void)dealloc {
    if (_userInfoObserver) {
        [[NSNotificationCenter defaultCenter] removeObserver:_userInfoObserver];
    }
}

- (void)userInfoChanged {
    PE_EnsureHooksInstalled();
    if (_panel && !_panel.hidden) [_panel refreshCoins];
}

- (void)togglePanel {
    if (!_panel) return;
    PE_EnsureHooksInstalled();
    _panel.hidden = !_panel.hidden;
    if (!_panel.hidden) {
        [_panel refreshCoins];
        [_panel setNeedsLayout];
    }
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGRect b = self.view.bounds;
    if (b.size.width < 10.0 || b.size.height < 10.0) return;

    CGFloat w = MIN(560.0, b.size.width - 20.0);
    CGFloat h = MIN(306.0, b.size.height - 12.0);
    if (w < 200.0) w = b.size.width;
    if (h < 150.0) h = b.size.height;
    _panel.bounds = CGRectMake(0, 0, w, h);
    _panel.center = CGPointMake(CGRectGetMidX(b), CGRectGetMidY(b));
    [_panel setNeedsLayout];

    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    double nx = [d doubleForKey:kPE_FloatX];
    double ny = [d doubleForKey:kPE_FloatY];
    if (!(nx > 0.0 && nx < 1.0 && ny > 0.0 && ny < 1.0)) {
        nx = 0.94;
        ny = 0.42;
    }
    CGFloat r = 22.0 + 4.0;
    CGFloat cx = MIN(MAX((CGFloat)(nx * b.size.width), r), b.size.width - r);
    CGFloat cy = MIN(MAX((CGFloat)(ny * b.size.height), r), b.size.height - r);
    _floatButton.center = CGPointMake(cx, cy);
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return UIInterfaceOrientationMaskAll;
}

- (BOOL)shouldAutorotate {
    return YES;
}
@end

#pragma mark - Overlay installation (scene aware, retries)

static PEOverlayWindow *gOverlayWindow = nil;
static PEMenuController *gMenuController = nil;
static BOOL gOverlayInstalled = NO;
static NSInteger gAttachAttempt = 0;
static id gActivateObserver = nil;

static BOOL PE_AppUsesScenes(void) {
    static int cached = -1;
    if (cached < 0) {
        id manifest = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"UIApplicationSceneManifest"];
        cached = (manifest != nil) ? 1 : 0;
    }
    return cached == 1;
}

static UIWindowScene *PE_PickWindowScene(UIApplication *app) {
    if (@available(iOS 13.0, *)) {
        if (!app) return nil;
        UIWindowScene *fallback = nil;
        for (UIScene *scene in app.connectedScenes) {
            if (![scene isKindOfClass:[UIWindowScene class]]) continue;
            UIWindowScene *ws = (UIWindowScene *)scene;
            if (ws.activationState == UISceneActivationStateForegroundActive) return ws;
            if (!fallback) fallback = ws;
        }
        return fallback;
    }
    return nil;
}

static void PE_InstallOverlay(void) {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            PE_InstallOverlay();
        });
        return;
    }
    if (gOverlayInstalled) return;
    if (NSClassFromString(@"UIApplication") == nil) return;

    UIApplication *app = nil;
    @try {
        app = [UIApplication sharedApplication];
    } @catch (NSException *ex) {
        (void)ex;
        app = nil;
    }
    if (!app) return;

    PEOverlayWindow *win = nil;
    if (@available(iOS 13.0, *)) {
        UIWindowScene *scene = PE_PickWindowScene(app);
        if (scene) {
            win = [[PEOverlayWindow alloc] initWithWindowScene:scene];
            if (win) win.frame = scene.coordinateSpace.bounds;
        }
        if (!win) {
            /* Scene-based app whose scene is not ready yet: retry shortly. */
            if (PE_AppUsesScenes() || app.connectedScenes.count > 0) return;
        }
    }
    if (!win) {
        UIScreen *screen = [UIScreen mainScreen];
        if (!screen) return;
        win = [[PEOverlayWindow alloc] initWithFrame:screen.bounds];
    }
    if (!win) return;

    PEMenuController *vc = [[PEMenuController alloc] init];
    if (!vc) return;

    win.rootViewController = vc;
    win.windowLevel = UIWindowLevelNormal + 10.0;
    win.backgroundColor = [UIColor clearColor];
    win.opaque = NO;
    win.hidden = NO;

    gOverlayWindow = win;
    gMenuController = vc;
    gOverlayInstalled = YES;
    PE_LOG(@"overlay installed (v%@)", kPEVersion);
}

static void PE_ScheduleAttach(void) {
    if (gOverlayInstalled) return;
    if (gAttachAttempt >= 60) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        PE_InstallOverlay();
        if (!gOverlayInstalled) {
            gAttachAttempt += 1;
            PE_ScheduleAttach();
        }
    });
}

#pragma mark - Constructor

__attribute__((constructor))
static void PoolEnhancerInit(void) {
    @autoreleasepool {
        PE_LoadSettings();
        PE_InstallHooks();
        dispatch_async(dispatch_get_main_queue(), ^{
            NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
            if (!gActivateObserver) {
                gActivateObserver = [nc addObserverForName:UIApplicationDidBecomeActiveNotification
                                                    object:nil
                                                     queue:[NSOperationQueue mainQueue]
                                                usingBlock:^(NSNotification *note) {
                    (void)note;
                    PE_EnsureHooksInstalled();
                    PE_InstallOverlay();
                }];
            }
            PE_InstallOverlay();
            PE_ScheduleAttach();
            PE_StartHookKeeper();
        });
    }
}
