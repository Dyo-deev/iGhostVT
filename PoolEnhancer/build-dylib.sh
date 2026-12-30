#!/usr/bin/env bash
#
# build-dylib.sh — PoolEnhancer standalone unsigned iOS ARM64 dylib
#
#   * target    : arm64-apple-ios, -mios-version-min=13.0
#   * product   : dynamic library, install_name @executable_path/Frameworks/PoolEnhancer.dylib
#   * links     : Foundation, UIKit, CoreGraphics, QuartzCore (system only)
#   * no jailbreak dependencies, no substrate, no .deb, no MSHook*
#   * entry     : __attribute__((constructor)) in src/PoolEnhancer.m
#   * output    : build/PoolEnhancer.dylib (+ SHA-256, unsigned)
#
# Usage: ./build-dylib.sh [--verify]
#
set -euo pipefail
cd "$(dirname "$0")"

SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
CC="$(xcrun --sdk iphoneos --find clang)"
MIN_IOS="${MIN_IOS:-13.0}"
OUT_DIR="build"
DYLIB="$OUT_DIR/PoolEnhancer.dylib"

rm -rf "$OUT_DIR"
mkdir -p "$OUT_DIR/obj"

echo "== PoolEnhancer dylib build =="
date -u "+started_at=%Y-%m-%dT%H:%M:%SZ"
echo "host: $(uname -sm)"
echo "clang: $("$CC" --version | head -n 2 | tr '\n' ' ')"
echo "sdk: $SDK"
echo "sdk_version: $(xcrun --sdk iphoneos --show-sdk-version)"
echo "min_ios: $MIN_IOS"
echo "sources:"
ls -1 src/*.m src/*.h

echo "== Host logic tests (sanitized) =="
HOST_CC="$(xcrun --find clang)"
MACSDK="$(xcrun --sdk macosx --show-sdk-path)"
env -u SDKROOT "$HOST_CC" -isysroot "$MACSDK" -std=c11 -O1 -g -Wall -Wextra -Werror \
  -fsanitize=address,undefined -fno-omit-frame-pointer \
  tests/test_logic.c -o "$OUT_DIR/test_logic"
"$OUT_DIR/test_logic"

COMMON_FLAGS=(
  -arch arm64
  -mios-version-min="$MIN_IOS"
  -isysroot "$SDK"
  -fobjc-arc
  -O2
  -DNDEBUG
  -Wall
  -Wextra
  -Wno-unused-parameter
  -Wno-deprecated-declarations
)

echo "== Compile =="
OBJS=()
for src in src/*.m; do
  base="$(basename "${src%.*}")"
  obj="$OUT_DIR/obj/${base}.o"
  echo "cc $src"
  "$CC" "${COMMON_FLAGS[@]}" -c "$src" -o "$obj"
  OBJS+=("$obj")
done

echo "== Link =="
"$CC" "${COMMON_FLAGS[@]}" -dynamiclib \
  -install_name @executable_path/Frameworks/PoolEnhancer.dylib \
  -Wl,-dead_strip \
  -framework Foundation \
  -framework UIKit \
  -framework CoreGraphics \
  -framework QuartzCore \
  "${OBJS[@]}" \
  -o "$DYLIB"

echo "== Strip any linker ad-hoc signature (artifact must be unsigned) =="
codesign --remove-signature "$DYLIB" 2>/dev/null || true

echo "== Output =="
ls -l "$DYLIB"
file "$DYLIB"
lipo -info "$DYLIB"
sha256="$(shasum -a 256 "$DYLIB" | awk '{print $1}')"
printf '%s  PoolEnhancer.dylib\n' "$sha256" | tee "$OUT_DIR/PoolEnhancer.dylib.sha256"

if [[ "${1:-}" == "--verify" ]]; then
  echo "== Verify =="
  echo "-- Mach-O header --"
  otool -hv "$DYLIB"
  echo "-- LC_BUILD_VERSION --"
  otool -l "$DYLIB" | grep -A8 'LC_BUILD_VERSION' | head -n 10 || true
  echo "-- install name --"
  otool -D "$DYLIB"
  echo "-- linked libraries --"
  otool -L "$DYLIB"
  echo "-- constructor section (__mod_init_func) --"
  otool -l "$DYLIB" | grep -B2 -A6 '__mod_init_func' | head -n 12 || true

  echo "-- checks --"
  lipo -info "$DYLIB" | grep -q 'architecture: arm64' || { echo "FAIL: not arm64"; exit 1; }
  if lipo -info "$DYLIB" | grep -q 'x86_64'; then echo "FAIL: contains x86_64"; exit 1; fi
  otool -l "$DYLIB" | grep -A8 'LC_BUILD_VERSION' | grep -q "platform 2" || { echo "FAIL: platform is not iOS"; exit 1; }
  otool -l "$DYLIB" | grep -A8 'LC_BUILD_VERSION' | grep -q "minos ${MIN_IOS}" || { echo "FAIL: minos is not ${MIN_IOS}"; exit 1; }
  otool -D "$DYLIB" | grep -qx '@executable_path/Frameworks/PoolEnhancer.dylib' || { echo "FAIL: bad install_name"; exit 1; }
  otool -l "$DYLIB" | grep -q '__mod_init_func' || { echo "FAIL: no constructor"; exit 1; }

  if otool -L "$DYLIB" | grep -Ei 'substrate|ellekit|cydia|theos|rocketbootstrap|libhooker'; then
    echo "FAIL: jailbreak library dependency present"; exit 1
  fi
  if strings -a "$DYLIB" | grep -Eqis 'CydiaSubstrate|substrate\.h|ellekit|MSHookMessage|%hook'; then
    echo "FAIL: jailbreak symbol/string present"; exit 1
  fi
  if otool -l "$DYLIB" | grep -q 'LC_CODE_SIGNATURE'; then
    echo "FAIL: dylib is still signed; expected unsigned"; exit 1
  fi

  bad="$(otool -L "$DYLIB" | tail -n +2 | awk '{print $1}' | grep -Ev '^(/System/Library/|/usr/lib/|@executable_path/Frameworks/PoolEnhancer\.dylib$)' || true)"
  if [[ -n "$bad" ]]; then
    echo "FAIL: non-system dependency: $bad"; exit 1
  fi

  echo "-- hook selectors present in binary --"
  for s in "coins" "setCoins:" "hasEnoughCoins:" "setLevel:" "getCueStats:" "getCueStatsWithBonus:" \
           "isCueOwned:" "getCueUnlockLevel:" "getCueChargesLeft:" "getCueMaxCharges:" "cleanOwnedCues" \
           "tryToLockTier" "tryCreateCustomLock" "createTierTrophiesLock" \
           "createLockContentForTierCode:" "createTrophiesLockContentForTierCode:" \
           "upgradeCostForCueId" "hasEnoughCoinsToUpgrade" "hasEnoughPiecesToUpgrade" \
           "hasEnoughPiecestoUpgrade" "MenuTierSelectorNode" "MenuShopCuesNodeVictoryUpgradeButton" \
           "MenuCuePiecesClaimPopupController" "CueDetailsPopupController" "MenuShopCuesNodeVictoryOwned" \
           "MenuNotEnoughCoins" "setupWithStateId:parameters:" \
           "MenuPlayerMatch" "PE_ForceEntry" "MATCH ENTRY (CLIENT)" "Force paid entry" \
           "enterMatchQueueOnTier:opponentID:isChallenge:isRematch:convertCash:forceAllIn:relationship:" \
           "networkEventEnterGameQueueResult:" "cleanGame" "startHotSeatGame" \
           "setTierId:andTierCode:"; do
    strings -a "$DYLIB" | grep -qxF "$s" || { echo "FAIL: missing selector/class string: $s"; exit 1; }
  done
  strings -a "$DYLIB" | grep -qF 'PoolEnhancer' || { echo "FAIL: marker missing"; exit 1; }
  strings -a "$DYLIB" | grep -qF 'NotificationUserInfoChanged' || { echo "FAIL: notification name missing"; exit 1; }
  strings -a "$DYLIB" | grep -qF 'PE_DebugLog' || { echo "FAIL: debug key missing"; exit 1; }
  strings -a "$DYLIB" | grep -qF 'CLIENT-SENT Match queue request' || { echo "FAIL: client request log missing"; exit 1; }
  strings -a "$DYLIB" | grep -qF 'SERVER-REPLY Match queue result' || { echo "FAIL: server reply log missing"; exit 1; }
  strings -a "$DYLIB" | grep -qF 'ENTRY-FALLBACK scheduled' || { echo "FAIL: local fallback log missing"; exit 1; }
  strings -a "$DYLIB" | grep -qF 'ENTRY-FALLBACK table tier restored' || { echo "FAIL: tier restore log missing"; exit 1; }
  strings -a "$DYLIB" | grep -qF 'CLIENT-BYPASS hasEnoughCoins' || { echo "FAIL: bypass log missing"; exit 1; }
  strings -a "$DYLIB" | grep -qF 'LOCAL TEST COINS (UI ONLY)' || { echo "FAIL: local-only coin header missing"; exit 1; }
  strings -a "$DYLIB" | grep -qF 'Add test coins' || { echo "FAIL: Add test coins label missing"; exit 1; }
  strings -a "$DYLIB" | grep -qF 'Set test coins' || { echo "FAIL: Set test coins label missing"; exit 1; }
  strings -a "$DYLIB" | grep -qF 'Local test coins (UI only)' || { echo "FAIL: local-only status hint missing"; exit 1; }
  echo "VERIFY-OK"
fi

echo "DONE: $DYLIB ($(stat -f%z "$DYLIB") bytes)"
