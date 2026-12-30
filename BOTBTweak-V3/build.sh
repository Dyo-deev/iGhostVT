#!/usr/bin/env bash
#
# build.sh — BOTBTweak V3 (macOS / Xcode path — authoritative)
#
# Compiles the full v3 app (Objective-C + portable C vision core) for
# arm64 iOS, assembles the .app bundle, ad-hoc signs it and packs the IPA.
# KSign/ESign replaces the ad-hoc signature with your real profile later.
#
# Usage:  ./build.sh           → BOTBTweak.ipa
#         ./build.sh --verify  → also dump binary checks
#
set -euo pipefail
cd "$(dirname "$0")"

SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
echo "==> Using iOS SDK: $SDK"

APP_DIR="Payload/BOTBTweak.app"
rm -rf Payload build BOTBTweak.ipa
mkdir -p build "$APP_DIR"

SOURCES=$(ls src-objc/*.m src-objc/vision/botb_vision.c)

echo "==> Compiling ${SOURCES} (arm64, iOS 14+)..."
xcrun clang \
  -sdk "$SDK" \
  -target arm64-apple-ios14.0 \
  -fobjc-arc \
  -fmodules -fcxx-modules \
  -O2 -DNDEBUG \
  -Wall -Wno-unused-parameter \
  -module-name BOTBTweak \
  $SOURCES \
  -framework UIKit -framework Foundation -framework WebKit -framework QuartzCore \
  -framework Vision -framework CoreGraphics -framework CoreVideo \
  -lobjc \
  -o build/BOTBTweak

echo "==> Validating Mach-O..."
file build/BOTBTweak
otool -l build/BOTBTweak | grep -E "LC_BUILD_VERSION|platform ios" | head -3 || true
(lipo -info build/BOTBTweak || true)

echo "==> Assembling .app bundle..."
cp build/BOTBTweak "$APP_DIR/BOTBTweak"
chmod +x "$APP_DIR/BOTBTweak"
cp Info.plist "$APP_DIR/Info.plist"
cp src-objc/BotbBridge.js "$APP_DIR/BotbBridge.js"
cp PkgInfo  "$APP_DIR/PkgInfo"
plutil -lint "$APP_DIR/Info.plist"

echo "==> Ad-hoc signature (KSign replaces it)..."
if command -v codesign >/dev/null 2>&1; then
  codesign --force --sign - "$APP_DIR/BOTBTweak" || true
fi

echo "==> Packing BOTBTweak.ipa..."
rm -f BOTBTweak.ipa
ditto -c -k --keepParent "$APP_DIR" BOTBTweak.ipa 2>/dev/null || zip -qry BOTBTweak.ipa Payload

if [[ "${1:-}" == "--verify" ]]; then
  echo "==> Bundle verification:"
  ls -la "$APP_DIR"
  codesign -dv "$APP_DIR/BOTBTweak" 2>&1 | head -5 || true
fi

echo "✅ Done: $(pwd)/BOTBTweak.ipa"
