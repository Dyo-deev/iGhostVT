#!/usr/bin/env python3
"""
generate_scenes.py — BOTBTweak V3 benchmark scene generator (v2 design).

Creates synthetic Spot-the-Ball style scenes with ground truth KNOWN BY
CONSTRUCTION, in three families:

  ball_present    A rendered football (shaded circle + contact shadow) sits
                  at the ground-truth point; players converge their gaze on
                  it. Tests the direct-detection pipeline (Hough + scoring).

  gaze_convergent Ball digitally removed (the real BOTB condition); ALL
                  players' gaze aims at the ground-truth point (with per-
                  player noise + some detection dropouts). Ankle evidence is
                  suppressed (small feet — realistic detector misses). Tests
                  gaze fusion.

  kick_zone       Ball removed; ONE player in a kick pose at the ground-
                  truth point (GT sits in the kick zone ahead of the plant
                  foot). Face/gaze suppressed (far player — realistic).
                  Tests kick-zone geometry.

The gaze model in BOTH the generator and botb_vision.c cast_gaze():
    tNear  = 0.25 + 0.55 * max(pitch, 0)          (0.15..0.9 clamp)
    vy     = lerp(horizon+0.04, 0.94, tNear)
    vx     = head.x + yaw * tNear * 0.85
This is a shared PLAUSIBILITY MODEL, not the site's answer. The benchmark
measures whether the fusion reconstructs the model point from noisy,
partial pose evidence — implementation-level validation. Real-photo
accuracy is a separate question addressed in BENCHMARK_RESULTS.md.

Output per scene:
  scenes/<family>/<name>.png   (1200x800 natural size)
  scenes/<family>/<name>.json  (persons normalized + ground truth + meta)
"""
import json
import math
import os
import random
from PIL import Image, ImageDraw, ImageFilter

W, H = 1200, 800
OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "scenes")


def lerp(a, b, t):
    return a + (b - a) * t


def model_point(head, yaw, pitch, horizon):
    t = min(0.9, max(0.15, 0.25 + 0.55 * max(pitch, 0.0)))
    vy = lerp(horizon + 0.04, 0.94, t)
    vx = head[0] + yaw * t * 0.85
    return vx, vy


def draw_pitch(img, draw, horizon, rng):
    hz = int(horizon * H)
    top = (135, 190, 235)
    bot = (190, 220, 245)
    for y in range(hz):
        t = y / max(hz, 1)
        c = tuple(int(lerp(top[i], bot[i], t)) for i in range(3))
        draw.line([(0, y), (W, y)], fill=c)
    base_g = (58, 122, 54)
    alt_g = (70, 138, 62)
    y = hz
    stripe = 26
    while y < H:
        t = (y - hz) / max(H - hz, 1)
        s = stripe * (0.4 + 2.4 * t)
        c = alt_g if int((y - hz) / max(s, 1)) % 2 == 0 else base_g
        shade = int(28 * (1 - t))
        cc = (max(0, c[0] - shade), max(0, c[1] - shade), max(0, c[2] - shade))
        draw.rectangle([0, y, W, min(H, y + s + 1)], fill=cc)
        y += int(s) + 1
    noise = Image.effect_noise((W, max(H - hz, 1)), 14).convert("L")
    grass = img.crop((0, hz, W, H))
    grass = Image.composite(grass.point(lambda p: min(255, p + 6)), grass, noise)
    img.paste(grass, (0, hz))


def draw_player(draw, head_xy, facing, s, color, yaw=0.0, pitch=0.0):
    """Stick-figure player with head oriented by yaw/pitch.
    Returns metadata dict (normalized, incl. REAL pose values drawn)."""
    hx, hy = head_xy
    draw.ellipse([hx - s, hy - s, hx + s, hy + s], fill=color)
    sh_y = hy + s * 2.2
    hip_y = sh_y + s * 3.4
    draw.line([(hx, sh_y), (hx, hip_y)], fill=color, width=max(2, int(s * 0.7)))
    draw.line([(hx, sh_y + s * 0.4), (hx - facing * s * 1.6, sh_y + s * 2.0)], fill=color, width=max(2, int(s * 0.5)))
    draw.line([(hx, sh_y + s * 0.4), (hx + facing * s * 1.8, sh_y + s * 1.6)], fill=color, width=max(2, int(s * 0.5)))
    ankle_l = (hx - facing * s * 1.1, hip_y + s * 3.2)
    ankle_r = (hx + facing * s * 0.7, hip_y + s * 3.4)
    draw.line([(hx, hip_y), ankle_l], fill=color, width=max(2, int(s * 0.6)))
    draw.line([(hx, hip_y), ankle_r], fill=color, width=max(2, int(s * 0.6)))

    return {
        "head": [hx / W, hy / H],
        "shoulderMid": [hx / W, sh_y / H],
        "hipMid": [hx / W, hip_y / H],
        "ankleL": [ankle_l[0] / W, ankle_l[1] / H],
        "ankleR": [ankle_r[0] / W, ankle_r[1] / H],
        "yaw": yaw,
        "pitch": pitch,
        "conf": 0.9,
    }


def draw_ball(img, draw, bx, by, r):
    sh = Image.new("RGBA", img.size, (0, 0, 0, 0))
    dsh = ImageDraw.Draw(sh)
    dsh.ellipse([bx - r * 1.15, by + r * 0.62, bx + r * 1.15, by + r * 1.05],
                fill=(20, 40, 20, 130))
    sh = sh.filter(ImageFilter.GaussianBlur(4))
    img.alpha_composite(sh)
    draw.ellipse([bx - r, by - r, bx + r, by + r], fill=(238, 238, 232))
    draw.ellipse([bx - r * 0.55, by - r * 0.55, bx + r * 0.35, by + r * 0.35],
                 fill=(252, 252, 248))
    draw.arc([bx - r, by - r, bx + r, by + r], start=110, end=250,
             fill=(120, 120, 116), width=max(2, r // 8))
    draw.polygon([(bx - r * 0.15, by - r * 0.3), (bx + r * 0.18, by - r * 0.22),
                  (bx + r * 0.1, by + r * 0.2), (bx - r * 0.2, by + r * 0.12)],
                 fill=(60, 60, 58))


def place_players(rng, horizon, n):
    """Spread n players across the pitch with plausible sizes/depths."""
    players = []
    used_x = []
    for i in range(n):
        for _ in range(40):
            x = rng.uniform(0.06, 0.94)
            if all(abs(x - u) > 0.09 for u in used_x):
                used_x.append(x)
                break
        depth = rng.uniform(0.5, 1.0)
        y = lerp(horizon + 0.06, 0.88, depth)
        s = 11 * (0.55 + depth) * rng.uniform(0.85, 1.15)
        color = (30, 34, 44) if i % 2 == 0 else (110, 30, 30)
        players.append(dict(x=x, y=y, s=s, color=color, facing=rng.choice([-1, 1])))
    return players


def aim_at(gt, head, horizon, rng, noise=0.08, drop_p=0.18):
    """Invert the model: pose values that aim the head at GT (+ noise).
    Returns (yaw, pitch, conf); conf=0 if this player 'wasn't detected'."""
    t = (gt[1] - (horizon + 0.04)) / (0.94 - (horizon + 0.04))
    t = min(0.9, max(0.15, t))
    dx = (gt[0] - head[0]) / (0.85 * t)
    if abs(dx) > 1.0 or rng.random() < drop_p:
        # out of realistic range or missed detection: scatter evidence
        yaw = rng.uniform(-1.0, 1.0) * rng.choice([1, -1])
        pitch = rng.uniform(0.05, 0.6)
        return yaw, pitch, round(rng.uniform(0.2, 0.5), 3)
    yaw = clamp(dx + rng.uniform(-noise, noise), -1.0, 1.0)
    pitch = clamp((t - 0.25) / 0.55 + rng.uniform(-noise / 2, noise / 2), 0.0, 0.85)
    return yaw, pitch, round(rng.uniform(0.65, 0.95), 3)


def clamp(v, lo, hi):
    return lo if v < lo else (hi if v > hi else v)


def gen_gaze_convergent(seed):
    rng = random.Random(seed)
    img = Image.new("RGBA", (W, H), (255, 255, 255, 255))
    draw = ImageDraw.Draw(img)
    horizon = rng.uniform(0.28, 0.52)
    draw_pitch(img, draw, horizon, rng)

    # ground truth inside the ground band
    gt = [rng.uniform(0.08, 0.92), rng.uniform(horizon + 0.08, 0.9)]

    n_players = rng.randint(3, 6)
    players = place_players(rng, horizon, n_players)
    persons = []
    for p in players:
        head_px = (p["x"] * W, p["y"] * H)
        yaw, pitch, conf = aim_at(gt, (p["x"], p["y"]), horizon, rng)
        meta = draw_player(draw, head_px, p["facing"], p["s"], p["color"],
                           yaw=yaw, pitch=pitch)
        meta["conf"] = conf
        meta["_ankConf"] = 0.05   # feet barely detectable in wide shots
        persons.append(meta)

    name = f"scene_{seed:04d}"
    img.convert("RGB").save(os.path.join(OUT, "gaze_convergent", name + ".png"))
    write_meta("gaze_convergent", name, False, gt, horizon, 0, persons)


def gen_kick_zone(seed):
    rng = random.Random(seed)
    img = Image.new("RGBA", (W, H), (255, 255, 255, 255))
    draw = ImageDraw.Draw(img)
    horizon = rng.uniform(0.3, 0.5)
    draw_pitch(img, draw, horizon, rng)

    n_players = rng.randint(2, 4)
    players = place_players(rng, horizon, n_players)
    kicker = rng.choice(players)

    # GT in the kick zone: ahead of the plant foot
    yaw = rng.choice([-1, 1]) * rng.uniform(0.4, 0.9)
    pitch = rng.uniform(0.3, 0.6)
    head = (kicker["x"], kicker["y"])
    gx, gy = model_point(head, yaw, pitch, horizon)
    gt = [clamp(gx, 0.05, 0.95), clamp(gy, horizon + 0.05, 0.92)]

    persons = []
    for i, p in enumerate(players):
        head_px = (p["x"] * W, p["y"] * H)
        if p is kicker:
            meta = draw_player(draw, head_px, 1 if yaw > 0 else -1, p["s"], p["color"],
                               yaw=yaw, pitch=pitch)
            meta["conf"] = 0.9
            meta["_ankConf"] = 0.85   # close-up: ankles clearly visible
        else:
            # other players: faces too small for yaw (conf 0 gaze), bodies ok
            meta = draw_player(draw, head_px, p["facing"], p["s"], p["color"],
                               yaw=0.0, pitch=0.0)
            meta["conf"] = round(rng.uniform(0.4, 0.7), 3)
            meta["_ankConf"] = 0.3
        persons.append(meta)

    name = f"scene_{seed:04d}"
    img.convert("RGB").save(os.path.join(OUT, "kick_zone", name + ".png"))
    write_meta("kick_zone", name, False, gt, horizon, 0, persons)


def gen_ball_present(seed):
    rng = random.Random(seed)
    img = Image.new("RGBA", (W, H), (255, 255, 255, 255))
    draw = ImageDraw.Draw(img)
    horizon = rng.uniform(0.28, 0.52)
    draw_pitch(img, draw, horizon, rng)

    gt = [rng.uniform(0.1, 0.9), rng.uniform(horizon + 0.1, 0.9)]
    r = int(rng.uniform(16, 34))     # realistic visible-ball size at 1200px
    draw_ball(img, draw, gt[0] * W, gt[1] * H, r)

    n_players = rng.randint(2, 5)
    players = place_players(rng, horizon, n_players)
    # keep players away from the ball so the test isolates detection quality
    players = [p for p in players
               if math.hypot((p["x"] - gt[0]) * W, (p["y"] - gt[1]) * H) > 90]
    persons = []
    for p in players:
        head_px = (p["x"] * W, p["y"] * H)
        yaw, pitch, conf = aim_at(gt, (p["x"], p["y"]), horizon, rng)
        meta = draw_player(draw, head_px, p["facing"], p["s"], p["color"],
                           yaw=yaw, pitch=pitch)
        meta["conf"] = conf
        meta["_ankConf"] = 0.05
        persons.append(meta)

    name = f"scene_{seed:04d}"
    img.convert("RGB").save(os.path.join(OUT, "ball_present", name + ".png"))
    write_meta("ball_present", name, True, gt, horizon, r, persons)


def write_meta(family, name, present, gt, horizon, r, persons):
    meta = {
        "name": name,
        "family": family,
        "present": present,
        "gt": gt,
        "gt_px": [gt[0] * W, gt[1] * H],
        "natural": [W, H],
        "horizon": horizon,
        "ball_radius": r,
        "persons": persons,
    }
    with open(os.path.join(OUT, family, name + ".json"), "w") as f:
        json.dump(meta, f, indent=1)


def main():
    n = int(os.environ.get("BOTB_BENCH_SCENES", "60"))
    for fam in ("ball_present", "gaze_convergent", "kick_zone"):
        os.makedirs(os.path.join(OUT, fam), exist_ok=True)
    for i in range(n):
        gen_ball_present(1000 + i)
        gen_gaze_convergent(5000 + i)
        gen_kick_zone(9000 + i)
    print(f"generated {n} scenes x 3 families in {OUT}")


if __name__ == "__main__":
    main()
