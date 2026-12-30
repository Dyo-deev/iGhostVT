# ENGINEERING_AUDIT — BOTBTweak v2 → v3

**Scope:** complete source-level audit of the supplied `ios-botbtweak-src-v2 2.zip`
and `BOTBTweak-v2.ipa`, removal of the manual crosshair system, and repair of
every defect that blocked legitimate automatic image analysis.

---

## 1. Supplied artefacts

| artefact | state on arrival |
|---|---|
| `BOTBTweak-v2.ipa` | Valid IPA. arm64 Mach-O executable (130 KB), `Payload/BOTBTweak.app` with `Info.plist` (bundle `com.zai.botbtweak`, MinimumOSVersion 14.0), `PkgInfo`. |
| `ios-botbtweak-src-v2 2.zip` | **Corrupted / stale.** Does not correspond to the shipped binary and cannot compile. |

## 2. Defects found in the v2 source

### 2.1 Source corruption (hard compile blockers)
`src-objc/CSVLogger.m` contained truncated tokens on three lines:

* `eader writeToFile:_fileURL.path …` — should be `[header writeToFile:…]`
* `andle seekToEndOfFile];` — should be `[handle seekToEndOfFile];`
* `andle writeData:…` / `andle closeFile];` — same truncation

The v2 zip therefore **never compiled as shipped**; the IPA binary had been
built from a different (not supplied) source tree.

### 2.2 Build system defects
* `build.sh` invokes `xcrun swiftc … src/*.swift` — **there is no `src/`
  folder and no Swift file anywhere in the zip**. The script is stale.
* The README references `scripts/build-objc-linux.sh`, which is not in the zip.
* No `Info.plist` / `PkgInfo` in the source tree (only inside the IPA), so the
  bundle could not be re-assembled from source as-is.

### 2.3 v1 JS tracker (obsolete telemetry)
`ViewController.m` injected `BOTBTrackerJS`, which reported every user
tap/touch on the page to the native CSV logger. This is manual-workflow
instrumentation and was **removed entirely** in v3.

### 2.4 Technical blockers for automatic analysis (investigated & resolved)

| blocker | v2 state | v3 resolution |
|---|---|---|
| Image pixel access | only the element's *bounding box* was reported; the pixels themselves were never obtained | `ImageAcquisition`: (1) direct download of the page-reported image URL (same public asset any browser loads — preserves **natural resolution**); (2) `WKWebView takeSnapshot` of the element rect as fallback (works for SVG / `data:` URIs / cross-origin pixels); plus an NSCache |
| Cross-origin canvas taint | not handled | not relied upon — URL download + snapshot never touch `canvas.toDataURL`, so taint rules cannot block acquisition |
| Coordinate transforms (screen ↔ natural) | `imgBox` mapped screen→percent, assuming the element shows the full image | v3 compares element aspect vs natural aspect and applies **contain/cover-crop mapping** when they differ; marker re-projects on every `imgbox` heartbeat (1.5 s) + scroll/resize/MutationObserver events, so zoom / rotation / DPR changes stay in sync |
| WebKit rendering | n/a (page rendering is untouched in v3) | marker is a **native overlay** (`userInteractionEnabled = NO`) above the web view — page interaction, scroll and navigation are never intercepted |
| Image change detection | none — v2 only tracked one box | `imgmeta` fingerprint = `src + naturalWidth×naturalHeight`; any change cancels in-flight work (`generation` counter) and re-runs the pipeline automatically |
| Memory limits | n/a | decode capped at 2048 px, analysis at 640 px longest side, single workspace malloc/free per run, NSCache capped at 48 MB |
| Duplicate markers | n/a (no marker existed) | single `PredictionMarkerView` instance — `showAtNormalizedX:` re-uses the same layer; `hideMarker` on navigation |
| Objective-C runtime errors | corrupted source (2.1) | all sources rewritten/verified — the v3 tree compiles warning-clean |

## 3. Manual workflow — removal inventory

The user requirement was **complete removal** of the manual crosshair system,
not hiding it. Removed files/behaviour:

| v2 component | role | v3 action |
|---|---|---|
| `CrosshairOverlay.h/.m` (298 lines) | draggable manual crosshair, pins, grid/thirds, loupe anchor | **deleted** |
| `LoupeView.h/.m` (73 lines) | manual magnifier | **deleted** |
| `PrecisionHUD.h/.m` (279 lines) | manual control bar (zoom cycle, grid, 3rds, pins, step 0.5/1/5 pt, SYNC, SEND, LOG) | **deleted** |
| `BOTBTrackerJS` | tap/touch telemetry | **deleted** |
| `BOTBSyncJS` + `hudDidRequestSync:` | move crosshair onto the site lens | **deleted** |
| `hudDidRequestSend:` | synthesized touch/mouse events at the crosshair to move the site's lens | **deleted** — v3 never synthesizes input or submits anything |
| `CSVLogger` tap/pin logging | manual coordinate logging | **kept + repaired** (schema-compatible `auto@…` rows; new `botb_detections.csv` with confidence/evidence) |

Preserved infrastructure: WKWebView shell, page→native image-box reporting
(extended), CSV logging, bundle identity, file-sharing entitlement for
`Documents/` access in the Files app.

## 4. What v3 adds

```
src-objc/
  ViewController.m          orchestrator: page events → acquire → analyse → publish
  BotbBridge.h/.m           loads BotbBridge.js (imgbox/imgmeta/imgtick reporting)
  BotbBridge.js             read-only page bridge (no clicks, no submission)
  ImageAcquisition.h/.m     legitimate URL download + snapshot fallback + RGBA decode
  BotbPoseProvider.h/.m     Vision framework: faces (yaw) + body pose (joints)
  PredictionMarkerView.h/.m the single automatic marker (uncertainty ring + label)
  ResultHudView.h/.m        read-only results bar (X/Y %, confidence, evidence, Re-run)
  CSVLogger.h/.m            repaired + extended (coordinates + detections CSVs)
  vision/botb_vision.h/.c   portable C computer-vision core (see COMPUTER_VISION_REPORT.md)
```

Manual positioning controls in v3: **none**. The only interactive HUD element
is "Re-run", which re-executes the *automatic* pipeline — coordinates always
come from the engine.

## 5. Honest limits observed during audit

* The judged ball position lives **server-side** (the site's own `GetTickets`
  response returns `X: null, Y: null`). No client-side analysis can read it.
  v3 does not attempt to and does not fabricate it.
* For removed-ball images the engine produces a *probabilistic estimate*
  from visual evidence (gaze, posture, scene geometry). It is not a
  guarantee; BENCHMARK_RESULTS.md quantifies measured accuracy and its
  synthetic-scene limits.
