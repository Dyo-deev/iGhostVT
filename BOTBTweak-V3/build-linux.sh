#!/usr/bin/env bash
#
# build-linux.sh — BOTBTweak V3 (Linux cross-compile path)
#
# Cross-compiles the same Objective-C + C sources to an arm64 iOS Mach-O
# using a portable clang/LLVM toolchain + an iPhoneOS SDK (Theos-style).
# Produces BOTBTweak.ipa (ad-hoc unsigned; KSign does the real signing).
#
# Requirements (auto-bootstrapped by toolchain/fetch-toolchain.sh):
#   CLANG   — clang binary (>= 14) with arm64-apple-ios target support
#   SDKROOT — path to an iPhoneOS*.sdk
#
set -euo pipefail
cd "$(dirname "$0")"

CLANG="${CLANG:-}" 
if [[ -z "$CLANG" ]]; then
  for cand in toolchain/clang-root/usr/bin/clang-19 toolchain/bin/clang; do
    [[ -x "$cand" ]] && CLANG="$cand" && break
  done
fi
if [[ -z "$CLANG" ]]; then
  CLANG="$(command -v clang || true)"
fi

SDKROOT="${SDKROOT:-}"
if [[ -z "$SDKROOT" ]]; then
  for cand in toolchain/iPhoneOS14.5.sdk toolchain/sdk/iPhoneOS14.5.sdk; do
    [[ -d "$cand" ]] && SDKROOT="$cand" && break
  done
fi
if [[ -z "${CLANG:-}" || ! -x "$CLANG" ]]; then
  echo "ERROR: clang not found. Set CLANG=/path/to/clang" >&2
  exit 1
fi
# let clang discover ld64.lld next to it
export PATH="$(dirname "$CLANG"):${PATH:-}"
if [[ ! -d "$SDKROOT" ]]; then
  echo "ERROR: iOS SDK not found. Set SDKROOT=/path/to/iPhoneOS.sdk" >&2
  exit 1
fi
echo "==> clang : $CLANG"
echo "==> SDK   : $SDKROOT"

APP_DIR="Payload/BOTBTweak.app"
rm -rf Payload build BOTBTweak.ipa
mkdir -p build "$APP_DIR"

echo "==> Compiling arm64 iOS objects..."
mkdir -p build/obj
# clang's builtin headers (stdarg.h etc.) — portable layout:
RESDIR="$(dirname "$CLANG")/../lib/clang/19"
if [[ ! -d "$RESDIR" ]]; then RESDIR="$(dirname "$CLANG")/../lib/llvm-19/lib/clang/19"; fi
RESDIR="$(cd "$RESDIR" 2>/dev/null && pwd || echo "")"
RESFLAG=()
[[ -n "$RESDIR" && -d "$RESDIR" ]] && RESFLAG=(-resource-dir "$RESDIR")

for src in src-objc/*.m src-objc/vision/botb_vision.c; do
  obj="build/obj/$(basename "${src%.*}").o"
  "$CLANG" \
    -target arm64-apple-ios14.0.0 \
    -isysroot "$SDKROOT" \
    "${RESFLAG[@]}" \
    -fobjc-arc \
    -fno-modules \
    -O2 -DNDEBUG \
    -Wall -Wno-unused-parameter -Wno-deprecated-declarations \
    -c "$src" -o "$obj"
done

echo "==> Linking..."
"$CLANG" \
  -target arm64-apple-ios14.0.0 \
  -isysroot "$SDKROOT" \
  -fobjc-arc \
  -fuse-ld=lld \
  -Wl,-dead_strip \
  -framework UIKit -framework Foundation -framework WebKit -framework QuartzCore \
  -framework Vision -framework CoreGraphics -framework CoreVideo \
  -lobjc \
  -lSystem \
  build/obj/*.o \
  -o build/BOTBTweak

echo "==> Validating Mach-O..."
file build/BOTBTweak
python3 - <<'PY'
import struct, sys
data = open('build/BOTBTweak','rb').read()
magic = data[:4]
if magic == b'\xcf\xfa\xed\xfe':
    ncmds = struct.unpack_from('<I', data, 16)[0]
    print(f'Mach-O 64-bit OK, {ncmds} load commands')
else:
    print('UNEXPECTED MAGIC:', magic.hex()); sys.exit(1)
PY

echo "==> Assembling .app bundle..."
cp build/BOTBTweak "$APP_DIR/BOTBTweak"
chmod +x "$APP_DIR/BOTBTweak"
cp Info.plist "$APP_DIR/Info.plist"
cp src-objc/BotbBridge.js "$APP_DIR/BotbBridge.js"
cp PkgInfo  "$APP_DIR/PkgInfo"
python3 -c "import plistlib; plistlib.load(open('$APP_DIR/Info.plist','rb')); print('Info.plist valid')"

echo "==> Packing BOTBTweak.ipa..."
rm -f BOTBTweak.ipa
zip -qry BOTBTweak.ipa Payload

echo "✅ Done: $(pwd)/BOTBTweak.ipa  (ad-hoc/unsigned — sign with KSign)"
