# BOTBTweak V3 — standalone unsigned dylib (BotbTweak.dylib)

Sideload build for **Add library (dylib, framework, deb)** in an IPA signer.
Not a jailbreak `.deb` tweak.

## What it is

`BotbTweak.dylib` contains the complete BOTBTweak V3 automatic engine:

- `src-objc/BotbTweakDylib.m` — `__attribute__((constructor))` entry point.
  When dyld loads the dylib, it opens a private overlay window with
  `BotbViewController` (the V3 UI) on the main thread. No target-app class
  or symbol is required; if UIKit is missing, it stays passive.
- `src-objc/BotbViewController.m` — WKWebView shell + automatic pipeline
  (acquire image → pose cues → `botb_vision` → marker + HUD).
- `src-objc/vision/botb_vision.c` — portable C vision core.
- `src-objc/BotbBridge.js` — embedded into the binary at build time
  (`tools/embed_js.py` → `src-objc/BotbBridgeJS.h`), so the dylib is a single
  self-contained file.
- `src-objc/PredictionMarkerView.m` — touch-through overlay marker
  (`userInteractionEnabled = NO`), main-thread and nil guarded.
- `src-objc/ResultHudView.m` — read-only results bar, main-thread and nil
  guarded.

`src-app/` holds the old app-only `main.m` / `AppDelegate` and is not part of
the dylib build.

## Requirements met

- Built with `clang -arch arm64 -mios-version-min=13.0` against the iPhoneOS
  SDK (`iPhoneOS26.5.sdk` on the build runner).
- Links only Apple system frameworks: Foundation, UIKit, CoreGraphics,
  QuartzCore, CoreImage. WebKit and Vision are weak-linked (standard Apple
  frameworks, optional at runtime, guarded with `NSClassFromString`).
- No `substrate.h`, CydiaSubstrate, ellekit or Theos headers; no hooks.
- Entry point is a constructor; install name is
  `@executable_path/BotbTweak.dylib`.
- Output is unsigned (any linker ad-hoc signature is removed).
- Also produces `BotbTweak.dylib.sha256` and `build.log`.

## Build

macOS with Xcode + iPhoneOS SDK:

```bash
./build-dylib.sh --verify
```

Artifacts:

- `build/BotbTweak.dylib`
- `build/BotbTweak.dylib.sha256`
- `build.log` (CI)

## Use

1. Open the decrypted target IPA in the IPA signer.
2. **Add library (dylib, framework, deb)** → choose `BotbTweak.dylib`.
3. Sign the IPA with your certificate and install it.
4. On launch the V3 engine UI appears over the app; the marker and HUD are
   non-intrusive and never submit anything to the site.
