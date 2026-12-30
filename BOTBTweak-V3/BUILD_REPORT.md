# BUILD_REPORT — BOTBTweak V3

## 1. What was actually built (evidence, not claims)

`BOTBTweak-V3.ipa` was **compiled in this environment** by cross-compiling
the Objective-C/C sources to an arm64 iOS Mach-O with clang 19.1.7 + lld
against the iPhoneOS14.5 SDK (Theos-style Linux→iOS toolchain). This is a
genuine compiled binary, verified byte-level:

```
$ file build/BOTBTweak
Mach-O 64-bit arm64 executable, flags:<NOUNDEFS|DYLDLINK|TWOLEVEL|PIE>

LC_BUILD_VERSION: platform=2 (iOS)  minOS=14.0.0  sdk=14.5.0
LC_MAIN entryoff: 131072            (executable entry point present)
cputype: 0x0100000c (arm64)         filetype: 2 (MH_EXECUTE)
ncmds: 26 — SEGMENT_64×5, MAIN, DYLD_EXPORTS_TRIE, SYMTAB, DYSYMTAB,
         LOAD_DYLINKER, UUID, BUILD_VERSION, DATA_IN_CODE, DYLD_INFO,
         10× LOAD_DYLIB
```

Linked (verified by load-command parse — none missing):

```
UIKit, Foundation, CoreFoundation, libobjc.A, WebKit, QuartzCore,
Vision, CoreGraphics, CoreVideo, libSystem.B
```

Bundle (`Payload/BOTBTweak.app`): executable + `Info.plist` (valid plist,
version 3.0, MinimumOSVersion 14.0, file sharing enabled) + `PkgInfo` +
`BotbBridge.js` resource. Packed as `BOTBTweak.ipa` (50.7 KB).

**Honest caveat:** the binary is *unsigned / ad-hoc-less* (no codesign
tooling on Linux). iOS requires a valid signature at launch — KSign applies
it during your signing flow (KSIGN_GUIDE.md). If KSign refuses an unsigned
binary for any reason, use the macOS build (below) or the included GitHub
Actions workflow, which produce codesigned output.

## 2. Source tree (v3)

```
BOTBTweak-V3/
├── build.sh                      macOS/Xcode build (authoritative)
├── build-linux.sh                Linux cross-compile build (used here)
├── Info.plist  PkgInfo
├── src-objc/
│   ├── main.m  AppDelegate.h/.m
│   ├── ViewController.h/.m       automatic orchestrator
│   ├── BotbBridge.h/.m  BotbBridge.js
│   ├── ImageAcquisition.h/.m
│   ├── BotbPoseProvider.h/.m     Vision framework cues
│   ├── PredictionMarkerView.h/.m
│   ├── ResultHudView.h/.m
│   ├── CSVLogger.h/.m            repaired + extended
│   └── vision/botb_vision.h/.c   portable CV core
├── benchmarks/
│   ├── generate_scenes.py  run_benchmark.py  botb_vision_cli.c
│   └── scenes/  benchmark_results.json
├── toolchain/fetch-toolchain.sh  bootstraps the Linux toolchain
├── .github/workflows/build-ipa.yml  CI build on macOS runners
└── (this report + 4 other .md deliverables)
```

Deleted from v2 (manual system): `CrosshairOverlay`, `LoupeView`,
`PrecisionHUD`, tracker/sync/send JS. Inventory in ENGINEERING_AUDIT.md §3.

## 3. Build paths

### 3.1 macOS / Xcode (authoritative — produces a codesigned ad-hoc IPA)
```bash
./build.sh            # needs Xcode + iphoneos SDK; → BOTBTweak.ipa
./build.sh --verify   # + bundle verification output
```

### 3.2 Linux cross-compile (what was used here)
```bash
toolchain/fetch-toolchain.sh     # clang+lld debs (local extract) + theos iPhoneOS14.5.sdk
./build-linux.sh                 # → BOTBTweak.ipa (unsigned)
```
Equivalent to the Theos toolchain flow; no sudo required.

### 3.3 GitHub Actions (zero-setup, genuine macOS compile)
`.github/workflows/build-ipa.yml` runs `build.sh --verify` on `macos-14`,
smoke-tests the bundle and uploads `BOTBTweak-V3-ipa` as an artifact.
Push the repo (or run manually via *workflow_dispatch*) and download the
artifact — that IPA is compiled AND ad-hoc signed.

## 4. Verification performed here

| check | result |
|---|---|
| all sources compile (-Wall) | clean (0 warnings in final build) |
| arm64 Mach-O structure | PASS (magic, cputype, filetype, PIE) |
| LC_BUILD_VERSION platform/minOS | PASS (iOS 14.0.0) |
| LC_MAIN entry point | PASS |
| all 10 required frameworks linked | PASS (load-command parse) |
| Info.plist lint | PASS (plistlib parse) |
| vision-core host compile + benchmark | PASS (see BENCHMARK_RESULTS.md) |
| bundle assembly + IPA zip | PASS (6 entries) |

Not verifiable in this environment (stated honestly):
* On-device runtime behaviour (requires installing via KSign on your iPhone).
* Vision-framework pose quality on real photographs (device-only API).
* KSign acceptance of the unsigned binary (if it complains, use §3.1/§3.3).

## 5. Version history

| version | summary |
|---|---|
| v2 (supplied) | manual crosshair/loupe/pins; corrupted source; stale build script |
| **v3 (this build)** | automatic engine: acquisition → detection/reconstruction → single auto marker + results HUD; manual system fully removed; portable core benchmarked |
