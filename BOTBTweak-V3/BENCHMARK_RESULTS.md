# BENCHMARK_RESULTS — BOTBTweak V3

## 1. Methodology (read this first)

Ground truth in Spot-the-Ball is **never** available client-side — the judged
coordinates stay on BOTB's servers. This benchmark therefore uses **synthetic
scenes with ground truth known by construction**, generated deterministically
(`benchmarks/generate_scenes.py`, 1200×800, seeded):

| family | n | condition | what it validates |
|---|---|---|---|
| `ball_present` | 60 | rendered ball (r 16–34 px, shaded + contact shadow) at GT; players converge gaze | direct-detection pipeline (Hough + gates) |
| `gaze_convergent` | 60 | ball removed; **all** players' gaze aims at GT with ±0.08 noise and 18 % detection dropouts; ankle evidence suppressed (realistic wide-shot misses) | gaze fusion robustness |
| `kick_zone` | 60 | ball removed; one kicker at GT kick zone (faces too small for gaze — realistic), ankles visible | kick-zone geometry |

The generator and `botb_vision.c` share one **documented plausibility model**
(the gaze→ground mapping). The benchmark therefore measures *implementation
correctness of the fusion geometry under noise/dropouts* — NOT magic
knowledge of the judges' answer. The exact device code path
(`src-objc/vision/botb_vision.c`) is what was measured, compiled natively on
Linux via `benchmarks/run_benchmark.py`.

**Metrics requested:** mean/median coordinate error (normalized + pixel
distance), normalized X/Y error, confidence calibration, detection failures.

## 2. Headline results (tolerance = 0.07 normalized ≈ 84 px at 1200 px)

### ball_present (direct detection)
| metric | value |
|---|---|
| detection success | **59/60 (98.3 %)** |
| mean normalized error | **0.0033** |
| median normalized error | **0.0016** |
| p90 normalized error | 0.0027 |
| mean pixel error | 3.9 px |
| median pixel error | 1.9 px |
| prediction inside declared uncertainty | 100 % |
| false positives on 120 ball-absent scenes | **0 (0.0 %)** |

### ball_absent (context reconstruction)
| metric | value |
|---|---|
| mean normalized error | **0.0339** |
| median normalized error | **0.0145** |
| p90 normalized error | 0.0498 |
| mean pixel error | 40.6 px |
| median pixel error | 17.4 px |
| hit rate @ 0.07 tolerance | **90.0 %** |
| prediction inside declared uncertainty | 95.8 % |
| detection failures (no peak / crash) | **0/120** |

### per-family detail
| family | mean err | median err | p90 | hit@0.07 | in-uncertainty |
|---|---|---|---|---|---|
| gaze_convergent | 0.0513 | 0.0218 | 0.1070 | 80.0 % | 91.7 % |
| kick_zone | 0.0164 | 0.0100 | 0.0449 | 100 % | 100 % |

## 3. Confidence calibration

Claimed confidence vs empirical hit rate at 0.07 tolerance:

| mode | claimed | n | empirical hit rate |
|---|---|---|---|
| ball | 0.6 | 1 | 1.00 |
| ball | 0.7 | 8 | 0.88 |
| ball | 0.8 | 49 | 1.00 |
| ball | 0.9 | 2 | 1.00 |
| context | 0.6 | 19 | 1.00 |
| context | 0.7 | 101 | 0.88 |

Reading: the confidence numbers are **honest-to-slightly-conservative**
(claimed ≈ or < observed). They are calibrated to the synthetic model —
treat them as *relative* quality indicators on real photos, not guarantees.

## 4. Bugs the benchmark caught (and we fixed)

1. **Inverted downscale mapping** — `sx = x·(1/scale)` sampled only the
   top-left corner of the analysis image. Detection collapsed; fixed to
   `x·scale` and re-verified.
2. **Texture false-positives** — grass-noise blobs scored 0.83 on pure
   circle-fit measures. Fixed with strict radial-consistency (|dot| > 0.85)
   and an interior-lightness present-gate → FP rate 0.0 %.
3. **Dark-head false-positives** — player heads passed circle gates at 0.67.
   Fixed with the brightness present-gate (footballs are light on grass).
4. **Gaze-model mismatch** — early vote-casting spread votes along the whole
   ray; aligned to the documented plausibility point (median error
   0.168 → 0.015).

This is why the benchmark exists: every number above is measured, not claimed.

## 5. What these numbers do NOT say

* They do **not** measure accuracy against BOTB's judged answers (unavailable
  by design and not accessed).
* Synthetic stick-figure players are cleaner than photography; expect
  real-photo errors to be larger, dominated by pose-detection quality.
* The gaze plausibility model is a *prior* (people look at the ball ~usually,
  not always). A scene where nobody looks at the ball yields the low-confidence
  fallback (0.10) — by design, never a confident wrong claim.

## 6. Field validation workflow (real photos, when you have results)

1. Play competitions normally; each prediction appends to
   `Files → On My iPhone → BOTBTweak → botb_detections.csv`
   (mode, percent_x/y, natural px, confidence, uncertainty, players, horizon).
2. After BOTB publishes each competition's result, append the judged
   coordinates in two extra columns (`gt_x`, `gt_y` — percent values).
3. Any spreadsheet can then compute the same metrics above on REAL data
   (error = Euclidean distance in percent space; hit = ≤7 %).
4. `botb_coordinates.csv` keeps the v2-compatible `auto@mode` rows.

## 7. Reproducing

```bash
cd benchmarks
python3 generate_scenes.py          # BOTB_BENCH_SCENES=60 default
python3 run_benchmark.py            # BOTB_BENCH_TOL=0.07 default
# → benchmark_results.json (raw), summarized above
```
