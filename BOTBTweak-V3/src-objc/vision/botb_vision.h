//
//  botb_vision.h
//  BOTBTweak V3 — Automatic Ball-Location Engine
//
//  Portable C computer-vision core. No Apple frameworks, no OpenCV — this
//  exact source compiles for arm64 iOS (device) AND for the host platform
//  (Linux benchmark harness), so every on-device prediction is produced by
//  the same measured code path that is benchmarked.
//
//  Pipeline:
//    [0] preprocess: downscale, grayscale, robust contrast stretch
//    [1] scene analysis: grass mask, horizon estimate
//    [2] ball-present detection: gradient Hough circles + multi-cue scoring
//    [3] ball-absent reconstruction: pose-cue fusion (gaze / kick / formation)
//    [4] fusion + confidence + uncertainty region
//
//  All output coordinates are NORMALIZED [0..1] with origin at the TOP-LEFT
//  of the image (x right, y down). Callers convert to natural pixel or
//  screen space.
//
#ifndef BOTB_VISION_H
#define BOTB_VISION_H

#include <stdint.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

#define BOTB_MAX_PERSONS     16
#define BOTB_MAX_CANDIDATES  5

/* A normalized 2D point with a confidence weight. */
typedef struct {
    float x, y;            /* normalized [0..1], top-left origin        */
    float confidence;      /* 0..1                                      */
} BotbPoint;

/* One detected person, supplied by the pose provider (Vision on device,
 * synthetic ground truth in the benchmark). All coordinates normalized,
 * top-left origin. Values of 0 with confidence 0 mean "unknown". */
typedef struct {
    BotbPoint head;        /* head/eye centroid                         */
    BotbPoint shoulderMid; /* midpoint between shoulders                */
    BotbPoint hipMid;      /* midpoint between hips                     */
    BotbPoint ankleL;      /* left ankle                                */
    BotbPoint ankleR;      /* right ankle                               */
    float headYaw;         /* -1 = looking hard left, +1 = hard right (image plane) */
    float headPitch;       /* -1 = looking up,        +1 = looking down */
    float confidence;      /* overall pose confidence 0..1              */
    int   valid;           /* 1 if this entry carries usable evidence   */
} BotbPerson;

/* Input image: RGBA8888, 4 bytes per pixel, row-major, top-left origin. */
typedef struct {
    int            width;
    int            height;
    const uint8_t *rgba;   /* length = width * height * 4               */
} BotbImage;

/* Full analysis result. */
typedef struct {
    int   present;             /* 1 = direct ball-like detection passed   */
    float x, y;                /* normalized predicted ball position      */
    float confidence;          /* 0..1 (see COMPUTER_VISION_REPORT.md)    */
    float uncertainty;         /* normalized radius of uncertainty circle */

    float ballScore;           /* best direct-detection score 0..1        */
    float horizonY;            /* normalized horizon estimate (0=top)     */
    float grassFraction;       /* fraction of frame classified as grass   */
    int   personCount;         /* usable persons fed to the fusion stage  */

    /* evidence weights actually used (sum ~ 1 for context mode) */
    float gazeVotes;
    float kickVotes;
    float formationVotes;

    /* top direct-detection candidates (for transparency/debug) */
    int   candidateCount;
    float candX[BOTB_MAX_CANDIDATES];
    float candY[BOTB_MAX_CANDIDATES];
    float candScore[BOTB_MAX_CANDIDATES];

    char  mode[16];            /* "ball" | "context" | "fallback"         */
} BotbResult;

/* Run the full pipeline. Returns 0 on success, non-zero on bad input.
 * `persons` may be NULL / personCount 0 (context stage then degrades to a
 * low-confidence scene-saliency fallback). */
int botb_analyze(const BotbImage *img,
                 const BotbPerson *persons, int personCount,
                 BotbResult *out);

/* Fill a result with the deterministic scene-saliency fallback used when
 * no persons and no ball candidate are available. Exposed for tests. */
int botb_fallback_estimate(const BotbImage *img, BotbResult *out);

const char *botb_vision_version(void);

#ifdef __cplusplus
}
#endif

#endif /* BOTB_VISION_H */
