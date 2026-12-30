#!/usr/bin/env bash
#
# build-dylib.sh — BOTBTweak V3 standalone unsigned iOS ARM64 dylib
#
# Builds BotbTweak.dylib from src-objc/ (Objective-C) and
# src-objc/vision/botb_vision.c (portable C vision core).
#
#   * target    : arm64-apple-ios, -mios-version-min=13.0
#   * product   : dynamic library, install_name @executable_path/BotbTweak.dylib
#   * links     : Foundation, UIKit, CoreGraphics, QuartzCore, CoreImage
#                 (weak: WebKit, Vision — standard Apple frameworks used
#                  optionally at runtime with NSClassFromString guards)
#   * no jailbreak dependencies: no substrate.h / CydiaSubstrate / ellekit /
#     Theos headers, no .deb packaging, no MSHook*.
#   * entry     : __attribute__((constructor)) in BotbTweakDylib.m
#   * output    : build/BotbTweak.dylib (+ SHA-256, unsigned)
#
# Usage: ./build-dylib.sh [--verify]
#
set -euo pipefail
cd "$(dirname "$0")"

SDK="${SDKROOT:-$(xcrun --sdk iphoneos --show-sdk-path)}"
CC="$(xcrun --sdk iphoneos --find clang)"
MIN_IOS="${MIN_IOS:-13.0}"
OUT_DIR="build"
DYLIB="$OUT_DIR/BotbTweak.dylib"

rm -rf "$OUT_DIR"
mkdir -p "$OUT_DIR/obj"

echo "== BOTBTweak V3 dylib build =="
date -u "+started_at=%Y-%m-%dT%H:%M:%SZ"
echo "host: $(uname -sm)"
echo "clang: $("$CC" --version | head -n 2 | tr '\n' ' ')"
echo "sdk: $SDK"
echo "sdk_version: $(xcrun --sdk iphoneos --show-sdk-version)"
echo "min_ios: $MIN_IOS"
echo "sources:"
ls -1 src-objc/*.m src-objc/vision/botb_vision.c

echo "== Embed BotbBridge.js =="
python3 tools/embed_js.py

COMMON_FLAGS=(
  -arch arm64
  -mios-version-min="$MIN_IOS"
  -isysroot "$SDK"
  -fobjc-arc
  -O2
  -DNDEBUG
  -Wall
  -Wno-unused-parameter
  -Wno-deprecated-declarations
)

echo "== Compile =="
OBJS=()
for src in src-objc/*.m src-objc/vision/botb_vision.c; do
  base="$(basename "${src%.*}")"
  obj="$OUT_DIR/obj/${base}.o"
  echo "cc $src"
  "$CC" "${COMMON_FLAGS[@]}" -c "$src" -o "$obj"
  OBJS+=("$obj")
done

echo "== Link =="
"$CC" "${COMMON_FLAGS[@]}" -dynamiclib \
  -install_name @executable_path/BotbTweak.dylib \
  -Wl,-dead_strip \
  -framework Foundation \
  -framework UIKit \
  -framework CoreGraphics \
  -framework QuartzCore \
  -framework CoreImage \
  -weak_framework WebKit \
  -weak_framework Vision \
  "${OBJS[@]}" \
  -o "$DYLIB"

echo "== Strip any linker ad-hoc signature (artifact must be unsigned) =="
codesign --remove-signature "$DYLIB" 2>/dev/null || true

echo "== Output =="
ls -l "$DYLIB"
file "$DYLIB"
lipo -info "$DYLIB"
sha256="$(shasum -a 256 "$DYLIB" | awk '{print $1}')"
printf '%s  BotbTweak.dylib\n' "$sha256" | tee "$OUT_DIR/BotbTweak.dylib.sha256"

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
  lipo -info "$DYLIB" | grep -q 'architecture: arm64' || { echo "FAIL: not arm64-only"; exit 1; }
  otool -l "$DYLIB" | grep -A8 'LC_BUILD_VERSION' | grep -q "minos ${MIN_IOS}" || { echo "FAIL: minos is not ${MIN_IOS}"; exit 1; }
  otool -D "$DYLIB" | grep -q '@executable_path/BotbTweak.dylib' || { echo "FAIL: bad install_name"; exit 1; }

  if otool -L "$DYLIB" | grep -Ei 'substrate|ellekit|cydia|theos|rocketbootstrap|libhooker'; then
    echo "FAIL: jailbreak library dependency present"; exit 1
  fi
  if strings -a "$DYLIB" | grep -Eqis 'CydiaSubstrate|substrate\.h|ellekit|MSHookMessage|%hook|\.deb'; then
    echo "FAIL: jailbreak symbol/string present"; exit 1
  fi
  if otool -l "$DYLIB" | grep -q 'LC_CODE_SIGNATURE'; then
    echo "FAIL: dylib is still signed; expected unsigned"; exit 1
  fi

  # Only Apple system libraries are allowed.
  bad="$(otool -L "$DYLIB" | tail -n +2 | awk '{print $1}' | grep -Ev '^(/System/Library/|/usr/lib/|@executable_path/BotbTweak\.dylib$)' || true)"
  if [[ -n "$bad" ]]; then
    echo "FAIL: non-system dependency: $bad"; exit 1
  fi

  strings -a "$DYLIB" | grep -qF 'BOTB Vision Core v3.0' || { echo "FAIL: vision core missing"; exit 1; }
  strings -a "$DYLIB" | grep -qF 'botbSpotImage' || { echo "FAIL: bridge JS missing"; exit 1; }
  echo "VERIFY-OK"
fi

echo "DONE: $DYLIB ($(stat -f%z "$DYLIB") bytes)"
