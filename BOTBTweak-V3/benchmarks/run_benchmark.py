#!/usr/bin/env python3
"""
run_benchmark.py — BOTBTweak V3 benchmark runner (host platform).

Compiles the portable C core + CLI natively, then runs it on every
generated scene and computes the metrics the user asked for:

  - mean / median coordinate error (normalized + pixel distance)
  - detection success / failure counts
  - false-positive rate of direct detection on ball-absent scenes
  - confidence calibration (bucketed hit-rate vs claimed confidence)

Results go to benchmark_results.json and a markdown summary fragment.
"""
import json
import math
import os
import statistics
import subprocess
import sys
import tempfile

from PIL import Image

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.join(HERE, "..")
SCENES = os.path.join(HERE, "scenes")
BIN = os.path.join(HERE, "botb_vision_cli")

REF_W, REF_H = 1200, 800   # "natural size" reference for pixel metrics


def build_cli():
    core = os.path.join(ROOT, "src-objc", "vision")
    cmd = [
        "gcc", "-O2", "-std=c99", "-Wall",
        "-I", core,
        os.path.join(core, "botb_vision.c"),
        os.path.join(HERE, "botb_vision_cli.c"),
        "-o", BIN, "-lm",
    ]
    subprocess.run(cmd, check=True)


def run_scene(path_png, meta):
    with tempfile.TemporaryDirectory() as td:
        img = Image.open(path_png).convert("RGBA")
        w, h = img.size
        binpath = os.path.join(td, "img.bin")
        with open(binpath, "wb") as bf:
            bf.write(img.tobytes("raw", "RGBA"))
        persons_path = "-"
        if meta.get("persons"):
            persons_path = os.path.join(td, "persons.txt")
            with open(persons_path, "w") as f:
                for p in meta["persons"]:
                    ank = p.get("_ankConf", 0.05)
                    f.write(
                        f"{p['head'][0]:.5f} {p['head'][1]:.5f} "
                        f"{p['shoulderMid'][0]:.5f} {p['shoulderMid'][1]:.5f} "
                        f"{p['hipMid'][0]:.5f} {p['hipMid'][1]:.5f} "
                        f"{p['ankleL'][0]:.5f} {p['ankleL'][1]:.5f} "
                        f"{p['ankleR'][0]:.5f} {p['ankleR'][1]:.5f} "
                        f"{p['yaw']:.4f} {p['pitch']:.4f} {p['conf']:.3f} {ank:.3f}\n"
                    )
        out = subprocess.run([BIN, binpath, str(w), str(h), persons_path],
                             capture_output=True, text=True, timeout=60)
        if out.returncode != 0:
            return {"error": out.stderr.strip()[:200]}
        return json.loads(out.stdout)


def dist(a, b):
    return math.hypot(a[0] - b[0], a[1] - b[1])


def evaluate(name_filter, tol_norm):
    rows = []
    for sub in sorted(os.listdir(SCENES)):
        subdir = os.path.join(SCENES, sub)
        if not os.path.isdir(subdir):
            continue
        for fn in sorted(os.listdir(subdir)):
            if not fn.endswith(".json"):
                continue
            if name_filter and name_filter not in sub:
                continue
            meta = json.load(open(os.path.join(subdir, fn)))
            png = os.path.join(subdir, fn.replace(".json", ".png"))
            res = run_scene(png, meta)
            if "error" in res:
                rows.append({"name": meta["name"], "family": sub, "failed": True})
                continue
            err_norm = dist([res["x"], res["y"]], meta["gt"])
            err_px = err_norm * REF_W  # horizontal-referenced pixel distance
            rows.append({
                "name": meta["name"],
                "family": sub,
                "present": meta["present"],
                "gt": meta["gt"],
                "pred": [res["x"], res["y"]],
                "confidence": res["confidence"],
                "uncertainty": res["uncertainty"],
                "mode": res["mode"],
                "err_norm": err_norm,
                "err_px": err_px,
                "err_px_y": err_norm * REF_H,
                "hit": err_norm <= tol_norm,
                "in_uncertainty": err_norm <= res["uncertainty"],
                "detected_present": res["present"],
                "err_horizon": abs(res["horizonY"] - meta["horizon"]),
            })
    return rows


def summarize(rows, tol_norm):
    ok = [r for r in rows if not r.get("failed")]
    mean_err = statistics.mean(r["err_norm"] for r in ok) if ok else None
    med_err = statistics.median(r["err_norm"] for r in ok) if ok else None
    mean_px = statistics.mean(r["err_px"] for r in ok) if ok else None
    med_px = statistics.median(r["err_px"] for r in ok) if ok else None
    p90 = (sorted(r["err_norm"] for r in ok)[int(0.9 * (len(ok) - 1))] if ok else None)
    hits = sum(1 for r in ok if r["hit"])
    unc_hits = sum(1 for r in ok if r["in_uncertainty"])
    fails = sum(1 for r in rows if r.get("failed"))

    # confidence calibration: bucket by claimed confidence
    buckets = {}
    for r in ok:
        b = round(min(0.95, max(0.05, r["confidence"])), 2)
        key = round(b * 10) / 10
        buckets.setdefault(key, []).append(r["hit"])
    calibration = [
        {"claimed": round(k, 2), "n": len(v), "hit_rate": sum(v) / len(v)}
        for k, v in sorted(buckets.items())
    ]

    return {
        "n": len(rows), "usable": len(ok), "failed": fails,
        "mean_err_norm": mean_err, "median_err_norm": med_err,
        "p90_err_norm": p90,
        "mean_err_px": mean_px, "median_err_px": med_px,
        "hit_rate@tol": (hits / len(ok)) if ok else None,
        "tol_norm": tol_norm,
        "pred_in_uncertainty_rate": (unc_hits / len(ok)) if ok else None,
        "confidence_calibration": calibration,
    }


def main():
    build_cli()
    tol = float(os.environ.get("BOTB_BENCH_TOL", "0.07"))

    present_rows = evaluate("ball_present", tol)
    gaze_rows = evaluate("gaze_convergent", tol)
    kick_rows = evaluate("kick_zone", tol)
    absent_rows = gaze_rows + kick_rows

    summary_present = summarize(present_rows, tol)
    summary_absent = summarize(absent_rows, tol)
    summary_gaze = summarize(gaze_rows, tol)
    summary_kick = summarize(kick_rows, tol)

    # false positives: direct detector claiming "present" on absent scenes
    fp = [r for r in absent_rows if not r.get("failed") and r["detected_present"]]

    report = {
        "meta": {
            "tolerance_norm": tol,
            "reference_size": [REF_W, REF_H],
            "core": "src-objc/vision/botb_vision.c (identical device code path)",
        },
        "ball_present": summary_present,
        "ball_absent": summary_absent,
        "gaze_convergent": summary_gaze,
        "kick_zone": summary_kick,
        "false_positives_on_absent": {
            "count": len(fp),
            "rate": (len(fp) / len(absent_rows)) if absent_rows else None,
            "names": [r["name"] for r in fp][:10],
        },
    }
    out = os.path.join(HERE, "benchmark_results.json")
    with open(out, "w") as f:
        json.dump(report, f, indent=1)
    print(json.dumps(report, indent=1))
    print(f"\nwritten: {out}")


if __name__ == "__main__":
    main()
