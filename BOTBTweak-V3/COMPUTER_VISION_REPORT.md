# COMPUTER_VISION_REPORT — BOTBTweak V3 Automatic Ball-Location Engine

## 1. Design goal

A fully automatic pipeline that analyses the visible Spot-the-Ball image and
places exactly one predicted ball-position marker — no manual interaction.
Two distinct sub-problems are handled by two cooperating pipelines:

1. **Ball-present** — a ball-like object is visible → detect and localize it.
2. **Ball-absent** — the ball was digitally removed (the real BOTB condition)
   → reconstruct the most plausible position from visual evidence.

The engine never assumes it "knows" the judged answer. BOTB keeps the judged
coordinates server-side; everything here is visual-evidence estimation.

## 2. Architecture

```
BotbBridge.js ──imgmeta/imgbox──▶ ViewController (orchestrator)
                                     │
                     ImageAcquisition (URL download ▸ snapshot fallback)
                                     │ RGBA buffer (natural resolution, ≤2048)
                     ┌───────────────┴────────────────┐
              BotbPoseProvider                   botb_vision.c
        (Vision framework, on-device)        (portable C core)
        faces→yaw, body pose→joints            │
                                     ┌─────────┴──────────┐
                                     │ 0 preprocess       │ downscale 640, luma,
                                     │                    │ percentile stretch,
                                     │                    │ Sobel, integral imgs
                                     │ 1 scene            │ grass mask, horizon
                                     │ 2 ball-present     │ gradient Hough circles
                                     │                    │ + 7-cue scoring + gates
                                     │ 3 ball-absent      │ gaze/kick/formation
                                     │                    │ vote fusion on ground band
                                     │ 4 decision         │ confidence + uncertainty
                                     └─────────┬──────────┘
                                               ▼
                          PredictionMarkerView (single auto marker)
                          ResultHudView (X/Y %, confidence, evidence)
                          CSVLogger (botb_coordinates.csv, botb_detections.csv)
```

**Key property:** `vision/botb_vision.c` is plain C99 with no Apple or OpenCV
dependency. The *same compiled logic* runs on the iPhone and in the Linux
benchmark harness — measured numbers transfer to the device code path.

## 3. Image acquisition (legitimate access)

| priority | method | preserves resolution | notes |
|---|---|---|---|
| 1 | `URLSession` GET of the page-reported `src` | yes — natural size | the same public asset the browser renders; same-origin or CDN, no authentication bypassed |
| 2 | `WKWebView takeSnapshot` cropped to the element rect | rendered size | covers SVG, `data:` URIs, and any cross-origin pixel the app may not fetch |
| 3 | in-memory NSCache | — | repeat analyses of the same competition are instant |

If the browser security model ever blocks a fetch (private token URL), the
snapshot path still delivers pixels the user can already see — no security
control is circumvented.

## 4. Stage 0 — preprocess

* Box-average downscale to ≤640 px longest side (coordinates stay normalized,
  so accuracy is unaffected; ball radius range adapts).
* Rec.601 luma + robust 2–98 percentile contrast stretch (floodlights /
  shadows normalised).
* 3×3 Sobel → gx, gy, magnitude; integral images of luma & magnitude for O(1)
  region statistics.

## 5. Stage 1 — scene analysis

* **Grass mask:** green-dominance test (`g > 1.06r`, `g > 1.06b`, sane
  brightness) — deliberately permissive for real pitch variation.
* **Horizon:** first sustained run of rows with >30 % grass coverage, refined
  against the analysis image; sanity-checked and clamped to 0.05–0.92.

## 6. Stage 2 — ball-present detection

Gradient Hough for circles (OpenCV-style, both gradient directions) over 6
radii in the plausible football band (1.0–3.8 % of frame width), peaks found
with mean-shift and NMS dedupe. Each candidate is scored on **seven cues**:

| cue | weight | rationale |
|---|---|---|
| circular edge support | 0.26 | real ball = closed bright/dark boundary |
| radial gradient consistency (strict |dot| > 0.85) | 0.22 | texture edges are random (~33 % pass); ball boundaries ~85 % |
| interior smoothness | 0.10 | ball surface is uniform |
| interior/ring contrast | 0.08 | ball separates from grass |
| brightness bias (interior lighter than ring) | 0.14 | footballs are light on grass |
| under-shadow | 0.12 | contact shadow below the ball |
| size prior | 0.08 | plausible visible-ball size |

**Present-gates (all required):** score ≥ 0.62 · support ≥ 0.50 ·
radialFrac ≥ 0.50 · interior-lighter-than-surround ≥ 0.30 · radius ≥ 1.2 % of
width. The brightness + radial gates are what eliminate texture blobs and
dark player heads, which pure circle-fit measures accept.

Measured on the synthetic benchmark: **0 % false positives** on 120
ball-absent scenes, 98 % detection with median error 0.002 (normalized) when
present. Limits: dark balls, heavily occluded balls, or balls against bright
crowd backgrounds will legitimately miss the gates → fall through to the
context pipeline.

## 7. Stage 3 — ball-absent reconstruction

Treats players as **probabilistic evidence**, never ground truth.

* **Gaze cue** (weight-bearing): for each person, head position + yaw/pitch
  define a plausibility model point on the pitch:
  `tNear = 0.25 + 0.55·max(pitch,0)`; `vy = lerp(horizon+0.04, 0.94, tNear)`;
  `vx = head.x + yaw·tNear·0.85`. Gaussian splat at the model point plus two
  half-weight satellites for pose noise. Head-vs-shoulder offset backs yaw up
  when face yaw is unavailable.
* **Kick cue:** Gaussian votes in the kick zone ahead of the plant foot
  (hip→shoulder forward direction, else yaw). Dominant in close-ups.
* **Formation cue (weak, conservative):** with ≥3 players, a broad vote at
  the lateral centroid biased toward open space.
* **Fusion:** 96×96 vote grid masked to the ground band, 3×3 blur ×2, peak
  with parabolic sub-cell refinement, uncertainty = 2σ of the vote mass
  (clamped 0.04–0.18).

**Confidence is honestly capped at 0.75 in context mode** — composition:
evidence quantity (players seen), vote concentration, and gaze/kick vs
formation mix. Fallback (no persons at all): gradient-energy centroid of the
ground band, confidence 0.10, uncertainty 0.22.

## 8. Device-side pose provider (Vision)

* `VNDetectFaceRectanglesRequest` → head box + `yaw` (sign constant
  `BOTB_YAW_SIGN`, single-point calibration knob documented in code).
* `VNDetectHumanBodyPoseRequest` (iOS 14+) → nose/eyes/shoulders/hips/ankles
  with per-joint confidence; coordinates flipped to top-left origin.
* Vision failures degrade gracefully: head-only persons → scene saliency
  fallback. Everything runs on-device; no network, no page interaction.

## 9. Coordinate conversion & marker sync

* Engine outputs normalized (0–1) top-left coordinates.
* Natural-pixel output = normalized × reported natural size (original
  resolution preserved — analysis downscale never loses coordinate fidelity).
* Screen placement = normalized × page-reported element rect, with
  **contain/cover-crop mapping** when element aspect ≠ natural aspect.
* The page bridge re-reports the box every 1.5 s and on scroll / resize /
  DOM mutations; the marker re-projects instantly. A new `imgmeta`
  fingerprint (src + natural size) triggers full re-analysis and always
  replaces (never duplicates) the marker.

## 10. Limitations (honest)

1. Context estimates are probabilistic; if players are not looking at the
   ball's true spot, the estimate follows the players — by design.
2. Face yaw sign is calibrated by a constant; if field evidence shows
   mirrored gaze, flip `BOTB_YAW_SIGN` (one line).
3. Only persons/poses actually detected contribute. Wide shots with tiny
   players yield fewer cues → lower confidence (correctly reflected).
4. The direct detector is tuned for light footballs on pitch backgrounds;
   extreme lighting/crowd backgrounds reduce present-mode recall (falls back
   to context mode rather than guessing badly).
5. Benchmark ground truth is synthetic by construction (see
   BENCHMARK_RESULTS.md); real-photo accuracy requires field labelling using
   the CSV exports.
