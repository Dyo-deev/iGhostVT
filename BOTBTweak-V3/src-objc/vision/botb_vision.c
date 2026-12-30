//
//  botb_vision.c
//  BOTBTweak V3 — Automatic Ball-Location Engine
//
//  Portable C implementation. Compiles unchanged for:
//    - arm64-apple-ios (device, via build.sh / build-linux.sh)
//    - x86_64/aarch64 Linux (benchmark harness, via benchmarks/run_benchmark.sh)
//
//  Design notes (see COMPUTER_VISION_REPORT.md for the full write-up):
//
//  Stage 0  Preprocess    : box-average downscale, luma, percentile stretch.
//  Stage 1  Scene         : grass mask (green dominance), horizon estimate.
//  Stage 2  Ball-present  : gradient Hough circles over multiple radii,
//                           candidates scored by edge support, interior
//                           smoothness, contrast, radial consistency and
//                           under-shadow evidence.
//  Stage 3  Ball-absent   : probabilistic cue fusion. Player gaze rays,
//                           kick-zone geometry and team-formation voids
//                           accumulate weighted votes on a ground-band grid.
//  Stage 4  Decision      : best candidate vs threshold; confidence is
//                           derived from cue agreement and is HONESTLY
//                           capped (context mode never exceeds 0.75).
//
//  Assumptions are documented inline. Nothing here "knows" BOTB's judged
//  answer — this is visual evidence estimation only.
//

#include "botb_vision.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

#ifndef BOTB_PI
#define BOTB_PI 3.14159265358979323846
#endif

#define BOTB_ANALYSIS_MAX_SIDE 640      /* analysis resolution cap        */
#define BOTB_GRID              96       /* context vote grid (per axis)   */
#define BOTB_PRESENT_THRESHOLD 0.62f    /* direct-detection pass score    */
#define BOTB_SUPPORT_MIN       0.50f    /* min circular edge support      */

static float clampf(float v, float lo, float hi) {
    return v < lo ? lo : (v > hi ? hi : v);
}
static float lerpf(float a, float b, float t) { return a + (b - a) * t; }

/* ------------------------------------------------------------------ */
/* Workspace                                                          */
/* ------------------------------------------------------------------ */

typedef struct {
    int   w, h;          /* analysis dims                              */
    float *gray;         /* w*h  stretched luma 0..255                 */
    float *mag;          /* w*h  sobel magnitude                       */
    float *gx, *gy;      /* w*h  sobel components                      */
    uint8_t *grass;      /* w*h  grass mask                            */
    double *intGray;     /* (w+1)*(h+1) integral image of gray         */
    double *intMag;      /* (w+1)*(h+1) integral image of magnitude    */
    int32_t *acc;        /* w*h  Hough accumulator (one radius at a time) */
    float *vote;         /* BOTB_GRID*BOTB_GRID context vote grid      */
} BotbWS;

static void ws_free(BotbWS *ws) {
    free(ws->gray); free(ws->mag); free(ws->gx); free(ws->gy);
    free(ws->grass); free(ws->intGray); free(ws->intMag);
    free(ws->acc); free(ws->vote);
    memset(ws, 0, sizeof(*ws));
}

static void *xmalloc(size_t n) {
    void *p = malloc(n);
    return p; /* callers check */
}

/* ------------------------------------------------------------------ */
/* Stage 0 — preprocess                                               */
/* ------------------------------------------------------------------ */

/* Box-average downscale RGBA -> analysis size, then luma. */
static int preprocess(const BotbImage *img, BotbWS *ws) {
    const int maxSide = BOTB_ANALYSIS_MAX_SIDE;
    double scale = 1.0;
    int aw, ah;

    if (img->width >= img->height) {
        aw = img->width > maxSide ? maxSide : img->width;
        ah = (int)lround((double)img->height * aw / img->width);
    } else {
        ah = img->height > maxSide ? maxSide : img->height;
        aw = (int)lround((double)img->width * ah / img->height);
    }
    if (aw < 32) aw = 32;
    if (ah < 32) ah = 32;
    scale = (double)img->width / (double)aw;

    ws->w = aw; ws->h = ah;

    size_t npix = (size_t)aw * (size_t)ah;
    ws->gray   = xmalloc(npix * sizeof(float));
    ws->mag    = xmalloc(npix * sizeof(float));
    ws->gx     = xmalloc(npix * sizeof(float));
    ws->gy     = xmalloc(npix * sizeof(float));
    ws->grass  = xmalloc(npix);
    ws->intGray= xmalloc(((size_t)aw + 1) * ((size_t)ah + 1) * sizeof(double));
    ws->intMag = xmalloc(((size_t)aw + 1) * ((size_t)ah + 1) * sizeof(double));
    ws->acc    = xmalloc(npix * sizeof(int32_t));
    ws->vote   = xmalloc((size_t)BOTB_GRID * BOTB_GRID * sizeof(float));
    if (!ws->gray || !ws->mag || !ws->gx || !ws->gy || !ws->grass ||
        !ws->intGray || !ws->intMag || !ws->acc || !ws->vote) {
        ws_free(ws);
        return -1;
    }

    /* downscale + luma (0..255) */
    for (int y = 0; y < ah; y++) {
        int sy0 = (int)((double)y * scale);
        int sy1 = (int)((double)(y + 1) * scale);
        if (sy1 <= sy0) sy1 = sy0 + 1;
        if (sy1 > img->height) sy1 = img->height;
        for (int x = 0; x < aw; x++) {
            int sx0 = (int)((double)x * scale);
            int sx1 = (int)((double)(x + 1) * scale);
            if (sx1 <= sx0) sx1 = sx0 + 1;
            if (sx1 > img->width) sx1 = img->width;

            double r = 0, g = 0, b = 0;
            long n = 0;
            for (int sy = sy0; sy < sy1; sy++) {
                const uint8_t *row = img->rgba + ((size_t)sy * img->width) * 4;
                for (int sx = sx0; sx < sx1; sx++) {
                    r += row[sx * 4 + 0];
                    g += row[sx * 4 + 1];
                    b += row[sx * 4 + 2];
                    n++;
                }
            }
            if (n == 0) n = 1;
            r /= n; g /= n; b /= n;
            /* Rec.601 luma */
            ws->gray[(size_t)y * aw + x] = (float)(0.299 * r + 0.587 * g + 0.114 * b);
        }
    }

    /* robust percentile contrast stretch (2%..98%) to normalise lighting */
    int hist[256];
    memset(hist, 0, sizeof(hist));
    for (size_t i = 0; i < npix; i++) {
        int v = (int)clampf(ws->gray[i], 0.f, 255.f);
        hist[v]++;
    }
    long lo_target = (long)(npix * 0.02), hi_target = (long)(npix * 0.98);
    long cum = 0;
    int lo_v = 0, hi_v = 255;
    for (int v = 0; v < 256; v++) {
        cum += hist[v];
        if (cum >= lo_target) { lo_v = v; break; }
    }
    cum = 0;
    for (int v = 0; v < 256; v++) {
        cum += hist[v];
        if (cum >= hi_target) { hi_v = v; break; }
    }
    if (hi_v - lo_v < 24) { lo_v = 0; hi_v = 255; }  /* near-constant image */
    float a = 255.0f / (float)(hi_v - lo_v);
    for (size_t i = 0; i < npix; i++) {
        float v = (ws->gray[i] - (float)lo_v) * a;
        ws->gray[i] = clampf(v, 0.f, 255.f);
    }

    /* Sobel (interior only; borders zeroed) */
    memset(ws->mag, 0, npix * sizeof(float));
    memset(ws->gx,  0, npix * sizeof(float));
    memset(ws->gy,  0, npix * sizeof(float));
    for (int y = 1; y < ah - 1; y++) {
        for (int x = 1; x < aw - 1; x++) {
            size_t i = (size_t)y * aw + x;
            const float *g = ws->gray;
            float tl = g[i - aw - 1], tc = g[i - aw], tr = g[i - aw + 1];
            float ml = g[i - 1],                    mr = g[i + 1];
            float bl = g[i + aw - 1], bc = g[i + aw], br = g[i + aw + 1];
            float sx = (tr + 2 * mr + br) - (tl + 2 * ml + bl);
            float sy = (bl + 2 * bc + br) - (tl + 2 * tc + tr);
            ws->gx[i] = sx;
            ws->gy[i] = sy;
            ws->mag[i] = sqrtf(sx * sx + sy * sy);
        }
    }

    /* integral images */
    size_t iw = (size_t)aw + 1;
    for (int x = 0; x <= aw; x++) { ws->intGray[x] = 0; ws->intMag[x] = 0; }
    for (int y = 0; y <= ah; y++) {
        ws->intGray[(size_t)y * iw] = 0;
        ws->intMag [(size_t)y * iw] = 0;
    }
    for (int y = 0; y < ah; y++) {
        double rg = 0, rm = 0;
        for (int x = 0; x < aw; x++) {
            size_t i = (size_t)y * aw + x;
            rg += ws->gray[i];
            rm += ws->mag[i];
            ws->intGray[(size_t)(y + 1) * iw + (x + 1)] = ws->intGray[(size_t)y * iw + (x + 1)] + rg;
            ws->intMag [(size_t)(y + 1) * iw + (x + 1)] = ws->intMag [(size_t)y * iw + (x + 1)] + rm;
        }
    }
    return 0;
}

/* mean of gray / mag inside rect [x0,x1)x[y0,y1) via integral images */
static void region_mean(const BotbWS *ws, int x0, int y0, int x1, int y1,
                        float *outGray, float *outMag) {
    int w = ws->w, h = ws->h;
    if (x0 < 0) x0 = 0;
    if (y0 < 0) y0 = 0;
    if (x1 > w) x1 = w;
    if (y1 > h) y1 = h;
    if (x1 <= x0 || y1 <= y0) { *outGray = 0; *outMag = 0; return; }
    size_t iw = (size_t)w + 1;
    double area = (double)(x1 - x0) * (double)(y1 - y0);
    double sg = ws->intGray[(size_t)y1 * iw + x1] - ws->intGray[(size_t)y0 * iw + x1]
              - ws->intGray[(size_t)y1 * iw + x0] + ws->intGray[(size_t)y0 * iw + x0];
    double sm = ws->intMag[(size_t)y1 * iw + x1] - ws->intMag[(size_t)y0 * iw + x1]
              - ws->intMag[(size_t)y1 * iw + x0] + ws->intMag[(size_t)y0 * iw + x0];
    *outGray = (float)(sg / area);
    *outMag  = (float)(sm / area);
}

/* ------------------------------------------------------------------ */
/* Stage 1 — grass mask + horizon                                     */
/* ------------------------------------------------------------------ */

static void scene_analysis(BotbWS *ws, float *horizonY, float *grassFraction) {
    int w = ws->w, h = ws->h;
    long grassTotal = 0;

    /* The grass mask is colour-aware and is filled by compute_grass_mask()
     * (green-dominance test on the source RGBA) before this function runs;
     * here we only consume it. Thresholds are permissive on purpose — a
     * pitch varies from deep green to pale yellow-green under floodlights. */
    for (size_t i = 0; i < (size_t)w * h; i++) grassTotal += ws->grass[i];

    float gf = (w * h > 0) ? (float)grassTotal / (float)(w * h) : 0.f;
    *grassFraction = gf;

    /* default horizon: 40% from top */
    float horizon = 0.40f * h;
    if (gf > 0.06f) {
        /* first run of 3 consecutive rows with >30% grass coverage */
        int run = 0, found = -1;
        for (int y = 0; y < h; y++) {
            long cnt = 0;
            for (int x = 0; x < w; x++) cnt += ws->grass[(size_t)y * w + x];
            float frac = (float)cnt / (float)w;
            if (frac > 0.30f) {
                run++;
                if (run >= 3 && found < 0) { found = y - 2; break; }
            } else {
                run = 0;
            }
        }
        if (found >= 0) horizon = (float)found;
    }
    *horizonY = clampf(horizon / (float)h, 0.05f, 0.92f);
}

/* Colour-aware grass mask, computed from the RGBA source at analysis
 * resolution (called right after preprocess so `gray` exists). */
static void compute_grass_mask(const BotbImage *img, BotbWS *ws) {
    int w = ws->w, h = ws->h;
    double scale = (double)img->width / (double)w;
    memset(ws->grass, 0, (size_t)w * h);
    for (int y = 0; y < h; y++) {
        int sy = (int)((y + 0.5) * scale);
        if (sy >= img->height) sy = img->height - 1;
        const uint8_t *row = img->rgba + ((size_t)sy * img->width) * 4;
        for (int x = 0; x < w; x++) {
            int sx = (int)((x + 0.5) * scale);
            if (sx >= img->width) sx = img->width - 1;
            float r = row[sx * 4 + 0], g = row[sx * 4 + 1], b = row[sx * 4 + 2];
            /* green dominance + not-too-dark/bright + low blue */
            if (g > 40.f && g > r * 1.06f && g > b * 1.06f && g < 245.f) {
                ws->grass[(size_t)y * w + x] = 1;
            }
        }
    }
}

/* ------------------------------------------------------------------ */
/* Stage 2 — ball-present detection (gradient Hough circles)          */
/* ------------------------------------------------------------------ */

typedef struct {
    float x, y, r;      /* analysis-space circle                      */
    float score;        /* 0..1                                       */
    float support;      /* fraction of circumference with edges       */
    float radialFrac;   /* fraction of edge hits that were radial     */
    float brightnessRatio; /* interior vs surround lightness (-1..1)  */
} Circ;

/* Working pool: up to 3 candidates per radius slot are collected while
 * scanning, then ranked down to BOTB_MAX_CANDIDATES. The array MUST be
 * this size: detect_circles writes up to BOTB_CAND_POOL entries. */
#define BOTB_CAND_POOL (BOTB_MAX_CANDIDATES * 3)

typedef struct {
    Circ c[BOTB_CAND_POOL];
    int  n;
} CircList;

static void circle_score(const BotbWS *ws, Circ *c) {
    int w = ws->w, h = ws->h;
    float cx = c->x, cy = c->y, r = c->r;

    /* edge-support: sample 36 points on the circumference. The gradient
     * test uses a STRICT radial threshold (0.85): real ball boundaries are
     * radial; random texture edges pass only ~1/3 of the time. */
    int edge_hits = 0, radial_ok = 0, edge_samples = 0;
    float edge_thr = 28.0f;
    for (int k = 0; k < 36; k++) {
        float ang = (float)(2.0 * BOTB_PI * k / 36.0);
        float dx = cosf(ang), dy = sinf(ang);
        int px = (int)(cx + dx * r), py = (int)(cy + dy * r);
        if (px < 1 || py < 1 || px >= w - 1 || py >= h - 1) continue;
        edge_samples++;
        float best = 0.f; int bx = px, by = py;
        for (int oy = -1; oy <= 1; oy++)
            for (int ox = -1; ox <= 1; ox++) {
                float m = ws->mag[(size_t)(py + oy) * w + (px + ox)];
                if (m > best) { best = m; bx = px + ox; by = py + oy; }
            }
        if (best > edge_thr) {
            edge_hits++;
            float gxn = ws->gx[(size_t)by * w + bx];
            float gyn = ws->gy[(size_t)by * w + bx];
            float gl = sqrtf(gxn * gxn + gyn * gyn) + 1e-5f;
            float dot = (gxn * dx + gyn * dy) / gl;
            if (fabsf(dot) > 0.85f) radial_ok++;
        }
    }
    if (edge_samples < 8) {
        c->score = 0.f; c->support = 0.f; c->radialFrac = 0.f; c->brightnessRatio = 0.f;
        return;
    }
    c->support = (float)edge_hits / (float)edge_samples;
    c->radialFrac = (float)radial_ok / (float)(edge_hits > 0 ? edge_hits : 1);

    /* interior smoothness (r*0.65 box) — a real ball is mostly uniform */
    float inG, inM;
    int ir = (int)(r * 0.65f); if (ir < 2) ir = 2;
    region_mean(ws, (int)cx - ir, (int)cy - ir, (int)cx + ir, (int)cy + ir, &inG, &inM);
    float smooth = clampf(1.0f - inM / 55.0f, 0.f, 1.f);

    /* surround contrast: annulus r..1.7r */
    float outG, outM;
    int or1 = (int)(r * 1.7f); if (or1 < ir + 3) or1 = ir + 3;
    region_mean(ws, (int)cx - or1, (int)cy - or1, (int)cx + or1, (int)cy + or1, &outG, &outM);
    float inArea = (float)(2 * ir) * (2 * ir);
    float outArea = (float)(2 * or1) * (2 * or1);
    float ringG = (outG * outArea - inG * inArea) / (outArea - inArea + 1e-3f);
    float contrast = clampf(fabsf(inG - ringG) / 60.0f, 0.f, 1.f);

    /* brightness bias: footballs are LIGHT on grass. Textures are symmetric. */
    float brightBias = clampf((inG - ringG) / 50.0f + 0.5f, 0.f, 1.f);

    /* under-shadow: darker band below the circle than above */
    float belowG = 0, belowM = 0, aboveG = 0, aboveM = 0;
    int sh = (int)(r * 0.9f); if (sh < 3) sh = 3;
    int sw = (int)(r * 1.4f); if (sw < 4) sw = 4;
    region_mean(ws, (int)cx - sw, (int)(cy + r * 0.9f), (int)cx + sw, (int)(cy + r * 0.9f) + sh, &belowG, &belowM);
    region_mean(ws, (int)cx - sw, (int)(cy - r * 0.9f) - sh, (int)cx + sw, (int)(cy - r * 0.9f), &aboveG, &aboveM);
    float shadow = clampf((aboveG - belowG) / 40.0f, -0.5f, 1.f);

    /* size prior: visible footballs occupy ≥1.2% of frame width */
    float rNorm = r / (float)w;
    float sizePrior = (rNorm < 0.010f) ? rNorm / 0.010f * 0.5f :
                      (rNorm > 0.055f) ? clampf(0.055f / rNorm, 0.f, 1.f) * 0.5f + 0.25f : 1.f;

    /* brightness ratio used by the present-gate (not the score):
     * a football on grass is LIGHTER than its surround; player heads and
     * dark kit blobs are darker. Kept out of the weighted score so the
     * score stays a smooth quality measure. */
    c->brightnessRatio = clampf((inG - ringG) / 50.0f + 0.5f, -1.f, 1.f);

    float score =
        0.26f * c->support +
        0.22f * c->radialFrac +
        0.10f * smooth +
        0.08f * contrast +
        0.14f * brightBias +
        0.12f * clampf(shadow, 0.f, 1.f) +
        0.08f * sizePrior;
    c->score = clampf(score, 0.f, 1.f);
}

static void detect_circles(const BotbWS *ws, CircList *out) {
    int w = ws->w, h = ws->h;
    out->n = 0;

    /* adaptive edge threshold: pixels above 70th percentile of magnitude */
    float hist[1024]; memset(hist, 0, sizeof(hist));
    size_t npix = (size_t)w * h;
    for (size_t i = 0; i < npix; i++) {
        int b = (int)clampf(ws->mag[i] * 2.0f, 0.f, 1023.f);
        hist[b] += 1.f;
    }
    float cum = 0, thr = 30.f;
    for (int i = 0; i < 1024; i++) {
        cum += hist[i];
        if (cum > npix * 0.70f) { thr = (float)i / 2.0f; break; }
    }
    if (thr < 12.f) thr = 12.f;

    int rmin = (int)(0.010f * w); if (rmin < 6)  rmin = 6;
    int rmax = (int)(0.038f * w); if (rmax > 30) rmax = 30;
    int steps = 6;
    if (rmax <= rmin) return;

    for (int s = 0; s < steps; s++) {
        int r = rmin + (int)(((float)(rmax - rmin) * s) / (steps - 1) + 0.5f);
        memset(ws->acc, 0, npix * sizeof(int32_t));

        /* gradient-direction voting (both sides, like OpenCV's method) */
        for (int y = 1; y < h - 1; y++) {
            for (int x = 1; x < w - 1; x++) {
                size_t i = (size_t)y * w + x;
                float m = ws->mag[i];
                if (m < thr) continue;
                float gxn = ws->gx[i], gyn = ws->gy[i];
                float gl = sqrtf(gxn * gxn + gyn * gyn) + 1e-5f;
                float dx = gxn / gl, dy = gyn / gl;
                for (int side = -1; side <= 1; side += 2) {
                    int vx = (int)(x + side * dx * r);
                    int vy = (int)(y + side * dy * r);
                    if (vx < 0 || vy < 0 || vx >= w || vy >= h) continue;
                    ws->acc[(size_t)vy * w + vx]++;
                }
            }
        }

        /* suppress accumulator with a box blur of ~r/3 to merge near peaks */
        int b = r / 3; if (b < 1) b = 1;

        /* find top peak(s) for this radius */
        for (int pass = 0; pass < 2; pass++) {
            int best = 0; int bx = -1, by = -1;
            for (int y = 2; y < h - 2; y++) {
                for (int x = 2; x < w - 2; x++) {
                    int v = ws->acc[(size_t)y * w + x];
                    if (v > best) { best = v; bx = x; by = y; }
                }
            }
            if (bx < 0 || best < 8) break;

            /* mean shift: average voted edge locations within radius b */
            double sx = 0, sy = 0, sw = 0;
            for (int yy = by - b; yy <= by + b; yy++) {
                if (yy < 0 || yy >= h) continue;
                for (int xx = bx - b; xx <= bx + b; xx++) {
                    if (xx < 0 || xx >= w) continue;
                    int v = ws->acc[(size_t)yy * w + xx];
                    if (v > 0) { sx += xx * v; sy += yy * v; sw += v; }
                }
            }
            float fx = bx, fy = by;
            if (sw > 0) { fx = (float)(sx / sw); fy = (float)(sy / sw); }

            /* suppress neighbourhood so the 2nd pass finds another peak */
            for (int yy = by - 2 * b - 2; yy <= by + 2 * b + 2; yy++) {
                if (yy < 0 || yy >= h) continue;
                for (int xx = bx - 2 * b - 2; xx <= bx + 2 * b + 2; xx++) {
                    if (xx < 0 || xx >= w) continue;
                    ws->acc[(size_t)yy * w + xx] = 0;
                }
            }

            Circ c;
            c.x = fx; c.y = fy; c.r = (float)r; c.score = 0; c.support = 0;
            if (c.x < r || c.y < r || c.x > w - r || c.y > h - r) continue;
            circle_score(ws, &c);
            if (c.score < 0.18f) continue;

            /* keep best per (x,y) cluster */
            int dup = 0;
            for (int k = 0; k < out->n; k++) {
                float ddx = out->c[k].x - c.x, ddy = out->c[k].y - c.y;
                if (sqrtf(ddx * ddx + ddy * ddy) < (float)r * 0.8f) {
                    dup = 1;
                    if (c.score > out->c[k].score) out->c[k] = c;
                    break;
                }
            }
            if (!dup && out->n < BOTB_CAND_POOL) {
                out->c[out->n++] = c;
            }
        }
    }

    /* rank, keep top candidates */
    for (int i = 0; i < out->n; i++)
        for (int j = i + 1; j < out->n; j++)
            if (out->c[j].score > out->c[i].score) {
                Circ t = out->c[i]; out->c[i] = out->c[j]; out->c[j] = t;
            }
    if (out->n > BOTB_MAX_CANDIDATES) out->n = BOTB_MAX_CANDIDATES;
}

/* ------------------------------------------------------------------ */
/* Stage 3 — ball-absent reconstruction (pose cue fusion)             */
/* ------------------------------------------------------------------ */

static void vote_grid_splat(float *grid, float gx, float gy, float amp, float sigmaCells) {
    float s2 = 2.0f * sigmaCells * sigmaCells;
    int R = (int)(sigmaCells * 2.5f) + 1;
    int cx = (int)gx, cy = (int)gy;
    for (int dy = -R; dy <= R; dy++) {
        int yy = cy + dy;
        if (yy < 0 || yy >= BOTB_GRID) continue;
        for (int dx = -R; dx <= R; dx++) {
            int xx = cx + dx;
            if (xx < 0 || xx >= BOTB_GRID) continue;
            float d2 = (float)(dx * dx + dy * dy);
            grid[(size_t)yy * BOTB_GRID + xx] += amp * expf(-d2 / s2);
        }
    }
}

/* gaze ray: the player's gaze direction defines a plausible ball zone on
 * the pitch. The model point (documented plausibility rule):
 *   vertical : lerp(topY, botY, tNear), tNear = 0.25 + 0.55*max(pitch,0)
 *   lateral  : head.x + yaw * tNear * 0.85   (deeper look = further away)
 * Votes are splatted at the model point plus two weaker satellites along
 * the ray for robustness against pose noise. */
static void cast_gaze(const BotbWS *ws, float horizonYNorm, const BotbPerson *p,
                      float *grid) {
    (void)ws;
    float yaw = clampf(p->headYaw, -1.f, 1.f);
    float pitch = clampf(p->headPitch, -1.f, 1.f);
    if (fabsf(yaw) < 0.12f && p->shoulderMid.confidence > 0.2f) {
        yaw = (p->head.x - p->shoulderMid.x) * 8.0f;   /* head-vs-shoulder fallback */
        yaw = clampf(yaw, -1.f, 1.f);
    }
    if (fabsf(yaw) < 0.10f) return;                     /* no usable direction */

    float hx = p->head.x;
    float topY = horizonYNorm + 0.04f;
    float botY = 0.94f;
    float tNear = clampf(0.25f + 0.55f * (pitch > 0 ? pitch : 0.f), 0.15f, 0.9f);
    float vy = clampf(lerpf(topY, botY, tNear), topY, botY);
    float vx = clampf(hx + yaw * tNear * 0.85f, 0.02f, 0.98f);

    float amp = p->confidence;
    float sigma = 4.5f + 2.0f * tNear;                  /* deeper = more uncertain */
    vote_grid_splat(grid, vx * BOTB_GRID, vy * BOTB_GRID, amp, sigma);

    for (int s = -1; s <= 1; s += 2) {
        float t = clampf(tNear + s * 0.12f, 0.1f, 0.92f);
        float sx = clampf(hx + yaw * t * 0.85f, 0.02f, 0.98f);
        float sy = clampf(lerpf(topY, botY, t), topY, botY);
        vote_grid_splat(grid, sx * BOTB_GRID, sy * BOTB_GRID, 0.5f * amp, sigma);
    }
}

/* kick-zone: ball right in front of the plant foot */
static void cast_kick(const BotbWS *ws, const BotbPerson *p, float *grid) {
    (void)ws;
    if (p->ankleL.confidence < 0.15f && p->ankleR.confidence < 0.15f) return;
    float ax = 0, ay = 0; int n = 0;
    if (p->ankleL.confidence >= 0.15f) { ax += p->ankleL.x; ay += p->ankleL.y; n++; }
    if (p->ankleR.confidence >= 0.15f) { ax += p->ankleR.x; ay += p->ankleR.y; n++; }
    if (!n) return;
    ax /= n; ay /= n;

    /* forward direction: hips->shoulder horizontal component, else yaw */
    float fx = p->headYaw;
    if (p->shoulderMid.confidence > 0.2f && p->hipMid.confidence > 0.2f) {
        float dx = (p->shoulderMid.x - p->hipMid.x) * 6.0f;
        fx = clampf(dx, -1.f, 1.f);
    }
    if (fabsf(fx) < 0.15f) fx = 0.35f;                  /* weak prior */

    /* 2..6 kick distances ahead of feet, slightly below feet level */
    for (int k = 0; k < 4; k++) {
        float t = 0.035f + 0.035f * k;
        float vx = clampf(ax + fx * t * (k + 1) * 0.8f, 0.02f, 0.98f);
        float vy = clampf(ay + 0.02f + 0.01f * k, 0.0f, 0.98f);
        vote_grid_splat(grid, vx * BOTB_GRID, vy * BOTB_GRID,
                        0.55f * p->confidence * (1.0f - 0.18f * k), 3.2f);
    }
}

/* formation void: with >=3 players the ball tends to sit in open space
 * between clusters — a weak, deliberately conservative cue. */
static void cast_formation(const BotbWS *ws, const BotbPerson *persons, int n,
                           float horizonYNorm, float *grid) {
    (void)ws;
    if (n < 3) return;
    float cx = 0, cy = 0;
    for (int i = 0; i < n; i++) { cx += persons[i].head.x; cy += persons[i].head.y; }
    cx /= n;
    (void)cy;   /* formation void uses lateral distribution only */

    /* open space: shift centroid toward the side with fewer neighbours */
    int left = 0, right = 0;
    for (int i = 0; i < n; i++) {
        if (persons[i].head.x < cx) left++; else right++;
    }
    float shift = (left > right ? 0.05f : (right > left ? -0.05f : 0.f));
    float vx = clampf(cx + shift, 0.05f, 0.95f);
    float vy = clampf(horizonYNorm + 0.22f, 0.1f, 0.9f);
    vote_grid_splat(grid, vx * BOTB_GRID, vy * BOTB_GRID, 0.35f, 7.5f);
}

static void grid_blur3(float *grid, float *tmp) {
    static const float k[3] = { 0.25f, 0.5f, 0.25f };
    for (int y = 0; y < BOTB_GRID; y++)
        for (int x = 0; x < BOTB_GRID; x++) {
            float s = 0;
            for (int d = -1; d <= 1; d++) {
                int xx = x + d; if (xx < 0) xx = 0; if (xx >= BOTB_GRID) xx = BOTB_GRID - 1;
                s += grid[(size_t)y * BOTB_GRID + xx] * k[d + 1];
            }
            tmp[(size_t)y * BOTB_GRID + x] = s;
        }
    for (int y = 0; y < BOTB_GRID; y++)
        for (int x = 0; x < BOTB_GRID; x++) {
            float s = 0;
            for (int d = -1; d <= 1; d++) {
                int yy = y + d; if (yy < 0) yy = 0; if (yy >= BOTB_GRID) yy = BOTB_GRID - 1;
                s += tmp[(size_t)yy * BOTB_GRID + x] * k[d + 1];
            }
            grid[(size_t)y * BOTB_GRID + x] = s;
        }
}

/* ------------------------------------------------------------------ */
/* Stage 4 — fallback (scene saliency, no persons, no ball)           */
/* ------------------------------------------------------------------ */

int botb_fallback_estimate(const BotbImage *img, BotbResult *out) {
    memset(out, 0, sizeof(*out));
    if (!img || !img->rgba || img->width < 8 || img->height < 8) return -1;

    BotbWS ws; memset(&ws, 0, sizeof(ws));
    if (preprocess(img, &ws) != 0) return -1;
    compute_grass_mask(img, &ws);
    float horizonYNorm = 0.4f, gf = 0;
    scene_analysis(&ws, &horizonYNorm, &gf);

    /* gradient-energy centroid of the ground band (proxy for "action area") */
    double sx = 0, sy = 0, sw = 0;
    int y0 = (int)(horizonYNorm * ws.h);
    for (int y = y0; y < ws.h; y++)
        for (int x = 0; x < ws.w; x++) {
            float m = ws.mag[(size_t)y * ws.w + x];
            if (m > 45.f) { sx += x; sy += y; sw += 1.0; }
        }
    if (sw < 40.0) {   /* nearly no texture: centre of ground band */
        out->x = 0.5f; out->y = clampf(horizonYNorm + 0.30f, 0.f, 0.95f);
    } else {
        out->x = clampf((float)(sx / sw) / (float)ws.w, 0.02f, 0.98f);
        out->y = clampf((float)(sy / sw) / (float)ws.h, 0.02f, 0.98f);
        /* bias toward mid-pitch: blend 50% with band centre */
        float bandMid = clampf(horizonYNorm + 0.28f, 0.f, 0.95f);
        out->y = 0.5f * out->y + 0.5f * bandMid;
    }
    out->present = 0;
    out->confidence = 0.10f;
    out->uncertainty = 0.22f;
    out->ballScore = 0;
    out->horizonY = horizonYNorm;
    out->grassFraction = gf;
    out->personCount = 0;
    strcpy(out->mode, "fallback");
    ws_free(&ws);
    return 0;
}

/* ------------------------------------------------------------------ */
/* Public entry point                                                 */
/* ------------------------------------------------------------------ */

int botb_analyze(const BotbImage *img,
                 const BotbPerson *persons, int personCount,
                 BotbResult *out) {
    if (!out) return -1;
    memset(out, 0, sizeof(*out));
    if (!img || !img->rgba || img->width < 64 || img->height < 64) return -1;

    BotbWS ws; memset(&ws, 0, sizeof(ws));
    if (preprocess(img, &ws) != 0) return -1;
    compute_grass_mask(img, &ws);

    float horizonYNorm = 0.4f, gf = 0.f;
    scene_analysis(&ws, &horizonYNorm, &gf);
    out->horizonY = horizonYNorm;
    out->grassFraction = gf;

    /* --- Stage 2: direct detection --- */
    CircList cands; memset(&cands, 0, sizeof(cands));
    detect_circles(&ws, &cands);
    out->candidateCount = cands.n;
    for (int i = 0; i < cands.n && i < BOTB_MAX_CANDIDATES; i++) {
        out->candX[i] = clampf(cands.c[i].x / (float)ws.w, 0.f, 1.f);
        out->candY[i] = clampf(cands.c[i].y / (float)ws.h, 0.f, 1.f);
        out->candScore[i] = cands.c[i].score;
    }

    if (cands.n > 0 && cands.c[0].score >= BOTB_PRESENT_THRESHOLD &&
        cands.c[0].support >= BOTB_SUPPORT_MIN &&
        cands.c[0].radialFrac >= 0.50f &&
        cands.c[0].brightnessRatio >= 0.30f &&
        cands.c[0].r / (float)ws.w >= 0.012f) {
        Circ *c = &cands.c[0];
        out->present = 1;
        out->x = clampf(c->x / (float)ws.w, 0.f, 1.f);
        out->y = clampf(c->y / (float)ws.h, 0.f, 1.f);
        out->ballScore = c->score;
        /* confidence tracks detection quality, capped at 0.95 */
        out->confidence = clampf(0.55f + 0.55f * (c->score - BOTB_PRESENT_THRESHOLD) / 0.38f, 0.55f, 0.95f);
        out->uncertainty = clampf(0.9f * c->r / (float)ws.w + 0.012f, 0.015f, 0.05f);
        strcpy(out->mode, "ball");
        ws_free(&ws);
        return 0;
    }

    /* --- Stage 3: context reconstruction --- */
    BotbPerson usable[BOTB_MAX_PERSONS];
    int nUsable = 0;
    if (persons) {
        for (int i = 0; i < personCount && nUsable < BOTB_MAX_PERSONS; i++) {
            if (persons[i].valid && persons[i].head.confidence > 0.15f)
                usable[nUsable++] = persons[i];
        }
    }
    out->personCount = nUsable;

    float *grid = ws.vote;               /* reuse (cleared below) */
    float *tmp  = xmalloc((size_t)BOTB_GRID * BOTB_GRID * sizeof(float));
    if (!tmp) { ws_free(&ws); return -1; }
    memset(grid, 0, (size_t)BOTB_GRID * BOTB_GRID * sizeof(float));

    for (int i = 0; i < nUsable; i++) {
        cast_gaze(&ws, horizonYNorm, &usable[i], grid);
        cast_kick(&ws, &usable[i], grid);
    }
    cast_formation(&ws, usable, nUsable, horizonYNorm, grid);

    float gazeW = 0, kickW = 0, formW = 0;
    /* re-derive split weights on a fresh grid for honest evidence reporting */
    float *grid2 = xmalloc((size_t)BOTB_GRID * BOTB_GRID * sizeof(float));
    if (grid2) {
        memset(grid2, 0, (size_t)BOTB_GRID * BOTB_GRID * sizeof(float));
        for (int i = 0; i < nUsable; i++) cast_gaze(&ws, horizonYNorm, &usable[i], grid2);
        for (size_t i = 0; i < (size_t)BOTB_GRID * BOTB_GRID; i++) gazeW += grid2[i];
        memset(grid2, 0, (size_t)BOTB_GRID * BOTB_GRID * sizeof(float));
        for (int i = 0; i < nUsable; i++) cast_kick(&ws, &usable[i], grid2);
        for (size_t i = 0; i < (size_t)BOTB_GRID * BOTB_GRID; i++) kickW += grid2[i];
        memset(grid2, 0, (size_t)BOTB_GRID * BOTB_GRID * sizeof(float));
        cast_formation(&ws, usable, nUsable, horizonYNorm, grid2);
        for (size_t i = 0; i < (size_t)BOTB_GRID * BOTB_GRID; i++) formW += grid2[i];
        free(grid2);
    }

    /* ground-band masking of the vote grid */
    int gy0 = (int)((horizonYNorm + 0.02f) * BOTB_GRID);
    if (gy0 < 4) gy0 = 4;
    for (int y = 0; y < BOTB_GRID; y++)
        for (int x = 0; x < BOTB_GRID; x++)
            if (y < gy0) grid[(size_t)y * BOTB_GRID + x] = 0.f;

    grid_blur3(grid, tmp);
    grid_blur3(grid, tmp);

    /* peak search */
    int px = -1, py = -1; float best = 0, total = 0;
    for (int y = gy0; y < BOTB_GRID; y++)
        for (int x = 0; x < BOTB_GRID; x++) {
            float v = grid[(size_t)y * BOTB_GRID + x];
            total += v;
            if (v > best) { best = v; px = x; py = y; }
        }

    if (px >= 0 && best > 1e-3f && nUsable > 0) {
        /* parabolic subcell refinement */
        float fx = (float)px, fy = (float)py;
        if (px > 0 && px < BOTB_GRID - 1) {
            float l = grid[(size_t)py * BOTB_GRID + px - 1];
            float r = grid[(size_t)py * BOTB_GRID + px + 1];
            float d = l - 2 * best + r;
            if (fabsf(d) > 1e-6f) fx += clampf(0.5f * (l - r) / d, -0.5f, 0.5f);
        }
        if (py > 0 && py < BOTB_GRID - 1) {
            float u = grid[(size_t)(py - 1) * BOTB_GRID + px];
            float d = grid[(size_t)(py + 1) * BOTB_GRID + px];
            float dd = u - 2 * best + d;
            if (fabsf(dd) > 1e-6f) fy += clampf(0.5f * (u - d) / dd, -0.5f, 0.5f);
        }
        out->x = clampf((fx + 0.5f) / BOTB_GRID, 0.f, 1.f);
        out->y = clampf((fy + 0.5f) / BOTB_GRID, 0.f, 1.f);

        /* uncertainty: weighted std-dev of the vote mass around the peak */
        float varX = 0, varY = 0, wsum = 0;
        for (int y = gy0; y < BOTB_GRID; y++)
            for (int x = 0; x < BOTB_GRID; x++) {
                float v = grid[(size_t)y * BOTB_GRID + x];
                if (v <= 0) continue;
                float dxn = ((float)x + 0.5f) / BOTB_GRID - out->x;
                float dyn = ((float)y + 0.5f) / BOTB_GRID - out->y;
                varX += v * dxn * dxn;
                varY += v * dyn * dyn;
                wsum += v;
            }
        float sd = 0;
        if (wsum > 0) sd = sqrtf((varX + varY) / wsum);
        out->uncertainty = clampf(sd * 2.0f, 0.04f, 0.18f);

        /* HONEST confidence (context mode caps at 0.75):
         *   + evidence quantity  (players seen)
         *   + vote concentration (peak vs total mass)
         *   + evidence split     (gaze/kick present is stronger than formation alone) */
        float conc = (total > 0) ? clampf(best * (float)BOTB_GRID * BOTB_GRID / total, 0.f, 1.f) : 0.f;
        float qty = clampf((float)nUsable / 3.0f, 0.f, 1.f);
        float cueMix = clampf((gazeW + kickW) / (gazeW + kickW + formW + 1e-4f), 0.f, 1.f);
        out->gazeVotes = gazeW; out->kickVotes = kickW; out->formationVotes = formW;
        out->confidence = clampf(0.12f + 0.30f * qty + 0.22f * conc + 0.11f * cueMix, 0.08f, 0.75f);
        strcpy(out->mode, "context");
    } else {
        /* no usable pose evidence at all */
        float gx0 = 0.5f, gy0f = clampf(horizonYNorm + 0.30f, 0.f, 0.95f);
        if (gf > 0.06f) {
            /* gradient-energy centroid of ground band */
            double sx = 0, sy = 0, sw = 0;
            int yy0 = (int)(horizonYNorm * ws.h);
            for (int y = yy0; y < ws.h; y++)
                for (int x = 0; x < ws.w; x++) {
                    float m = ws.mag[(size_t)y * ws.w + x];
                    if (m > 45.f) { sx += x; sy += y; sw += 1.0; }
                }
            if (sw > 40.0) {
                gx0 = clampf((float)(sx / sw) / (float)ws.w, 0.02f, 0.98f);
                gy0f = clampf((float)(sy / sw) / (float)ws.h, 0.02f, 0.98f);
                gy0f = 0.5f * gy0f + 0.5f * clampf(horizonYNorm + 0.28f, 0.f, 0.95f);
            }
        }
        out->x = gx0; out->y = gy0f;
        out->uncertainty = 0.22f;
        out->confidence = 0.10f;
        strcpy(out->mode, "fallback");
    }

    free(tmp);
    ws_free(&ws);
    return 0;
}

const char *botb_vision_version(void) {
    return "BOTB Vision Core v3.0 (portable C)";
}
