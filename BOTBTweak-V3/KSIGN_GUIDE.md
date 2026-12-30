# KSIGN_GUIDE — Signing & installing BOTBTweak-V3.ipa

`BOTBTweak-V3.ipa` ships **unsigned** (compiled on Linux; no codesign
toolchain exists there). KSign performs the actual signing on your device.
Two things matter: a valid signing certificate, and letting KSign re-sign
everything inside the bundle.

---

## 1. Prerequisites

* iPhone on iOS 14.0+ (the app links Vision's body-pose API, available 14.0+).
* KSign (or ESign/Scarlet — same concepts) installed.
* One of:
  * a **free Apple ID** (7-day signing validity, 3-app limit), or
  * a **paid Apple Developer certificate** (p12 + mobileprovision, 1-year validity).

## 2. Sign BOTBTweak-V3.ipa with KSign

1. Get `BOTBTweak-V3.ipa` onto the device (AirDrop, Files, or download link).
2. Open **KSign → File signing / Sign IPA**.
3. Choose `BOTBTweak-V3.ipa`.
4. Certificate options:
   * **Apple ID path:** sign in with the Apple ID when prompted; KSign creates
     the free provisioning profile automatically.
   * **p12 path:** import your `.p12` + `.mobileprovision`; select them.
5. KSign reads `Payload/BOTBTweak.app/Info.plist` (bundle id
   `com.zai.botbtweak`). If your profile pins a different bundle id, let
   KSign **re-brand the bundle id** to match — nothing else needs changing.
6. Sign → Install. If iOS prompts *"Untrusted Developer"*, allow it in
   Settings → General → VPN & Device Management → trust the certificate.

KSign re-signs the executable and the bundle — the fact that the shipped
binary is unsigned is expected and handled by this step.

## 3. First launch — what you should see

1. The app opens botb.com/spot-the-ball in its built-in browser.
2. When the competition image loads, the bottom bar shows
   `analysing image…` then the result:
   * `● BALL DETECTED` (green) — direct visual detection; high confidence.
   * `● CONTEXT ESTIMATE` (orange) — ball removed; reconstructed from player
     gaze/posture evidence (confidence capped at 0.75).
   * `● LOW CONFIDENCE` (gray) — insufficient evidence; wide uncertainty ring.
3. One marker (crosshair + uncertainty ring + label) is placed
   automatically on the image. It follows scroll/zoom instantly and re-runs
   automatically if a different competition image loads.
4. Nothing is ever clicked or submitted on the page for you.

## 4. Reading the output

* **X / Y percent** — predicted position as a percentage of the game image
  (the same convention BOTB's own grid uses).
* **conf** — engine confidence (0–1). See BENCHMARK_RESULTS.md for what the
  numbers mean and their measured calibration.
* **±uncertainty** — the engine's estimated error radius (the ring on the
  image). Bigger ring = less agreement in the evidence.
* **evidence line** — player cues used + estimated horizon position.

## 5. Exporting data

`Files → On My iPhone → BOTBTweak`:
* `botb_coordinates.csv` — v2-compatible rows (`auto@ball`, `auto@context`, …).
* `botb_detections.csv` — full detail per prediction (percent + natural px,
  confidence, uncertainty, image fingerprint, player count, horizon).

Use `botb_detections.csv` + the published competition answers to build your
own real-photo accuracy log (workflow in BENCHMARK_RESULTS.md §6).

## 6. Troubleshooting

| symptom | cause / fix |
|---|---|
| KSign: "unsupported/unsigned binary" | use the macOS build (`./build.sh`) or the GitHub Actions artifact — both are ad-hoc signed |
| marker never appears | the page's image element wasn't found (selectors cover `#botbSpotImage img/svg`, `img[src*=spot]`, largest visible image). Check the HUD status line; press **Re-run** |
| `LOW CONFIDENCE` every time | wide shot / players too small for Vision; that is the honest output, not a bug |
| gaze appears mirrored | flip `BOTB_YAW_SIGN` in `src-objc/BotbPoseProvider.m` and rebuild (documented convention) |
| app expires after 7 days | free Apple ID profile lifetime — re-sign, or use a paid cert |

## 7. Fair-play note

The engine analyses the image the site already shows you and never touches
the site's network calls, storage, or submission flow. BOTB judges the
winner centrally; this tool can only *inform* your own judgement —
it cannot know the judged answer.
