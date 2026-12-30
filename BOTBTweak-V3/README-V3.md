# BOTBTweak V3 — Automatic Ball-Location Engine

The manual crosshair/loupe/pin workflow from v2 has been **completely
removed**. v3 is an automatic computer-vision system:

1. Open the app → botb.com/spot-the-ball loads in the built-in browser.
2. When the competition image loads, the engine automatically:
   - acquires the image at natural resolution (URL download, snapshot fallback),
   - runs the portable CV core (detection + reconstruction pipelines),
   - places ONE predicted marker with an uncertainty ring,
   - shows X/Y %, mode, confidence and evidence in the read-only results bar.
3. Nothing is clicked or submitted on the page. The marker follows
   scroll/zoom and re-computes automatically for new competition images.

Two pipelines:
- **Ball detected** — gradient Hough circles + 7-cue scoring + strict gates.
- **Ball removed (real BOTB condition)** — probabilistic reconstruction from
  player gaze, kick geometry and formation voids (Vision framework on device),
  confidence honestly capped at 0.75, plus a low-confidence scene fallback.

Documents: ENGINEERING_AUDIT.md · COMPUTER_VISION_REPORT.md ·
BENCHMARK_RESULTS.md · BUILD_REPORT.md · KSIGN_GUIDE.md

Build: `./build.sh` (macOS) · `./build-linux.sh` (Linux cross-compile) ·
GitHub Actions workflow included. Benchmark: `cd benchmarks && python3
generate_scenes.py && python3 run_benchmark.py`.

Honesty statement: BOTB's judged ball position is server-side and is never
accessed or fabricated. All accuracy numbers in BENCHMARK_RESULTS.md are
measured on synthetic ground-truth scenes with the exact device code path.
