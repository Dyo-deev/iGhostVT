//
//  botb_vision_cli.c
//  BOTBTweak V3 — benchmark harness (host platform)
//
//  Runs the EXACT device pipeline (botb_vision.c) on a raw RGBA image and
//  prints a JSON result. Used by benchmarks/run_benchmark.py.
//
//  Usage:
//    botb_vision_cli <image.bin> <width> <height> [persons.txt] [out.json]
//
//  image.bin   : raw RGBA8888, width*height*4 bytes, top-left origin
//  persons.txt : one person per line:
//                headX headY shMidX shMidY hipMidX hipMidY
//                ankLX ankLY ankRX ankRY yaw pitch conf
//                (all normalized [0..1]; confidence 0 disables the person)
//

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "botb_vision.h"

int main(int argc, char **argv) {
    if (argc < 4) {
        fprintf(stderr, "usage: %s image.bin w h [persons.txt] [out.json]\n", argv[0]);
        return 2;
    }
    int w = atoi(argv[2]), h = atoi(argv[3]);
    if (w < 8 || h < 8 || w > 8192 || h > 8192) {
        fprintf(stderr, "bad dims\n");
        return 2;
    }
    size_t need = (size_t)w * h * 4;
    uint8_t *rgba = (uint8_t *)malloc(need);
    if (!rgba) return 2;
    FILE *f = fopen(argv[1], "rb");
    if (!f) { fprintf(stderr, "cannot open %s\n", argv[1]); return 2; }
    size_t got = fread(rgba, 1, need, f);
    fclose(f);
    if (got != need) { fprintf(stderr, "truncated image data\n"); return 2; }

    BotbPerson persons[BOTB_MAX_PERSONS];
    int personCount = 0;
    if (argc >= 5 && strcmp(argv[4], "-") != 0) {
        FILE *pf = fopen(argv[4], "r");
        if (pf) {
            char line[512];
            while (fgets(line, sizeof(line), pf) && personCount < BOTB_MAX_PERSONS) {
                if (line[0] == '#' || line[0] == '\n') continue;
                BotbPerson p; memset(&p, 0, sizeof(p));
                double v[14];
                int n = sscanf(line, "%lf %lf %lf %lf %lf %lf %lf %lf %lf %lf %lf %lf %lf %lf",
                    &v[0],&v[1],&v[2],&v[3],&v[4],&v[5],&v[6],&v[7],&v[8],&v[9],&v[10],&v[11],&v[12],&v[13]);
                if (n < 12) continue;
                p.head.x = (float)v[0];  p.head.y = (float)v[1];
                p.head.confidence = 0.9f;
                p.shoulderMid.x = (float)v[2]; p.shoulderMid.y = (float)v[3];
                p.shoulderMid.confidence = (float)v[12] * 0.9f;
                p.hipMid.x = (float)v[4]; p.hipMid.y = (float)v[5];
                p.hipMid.confidence = (float)v[12] * 0.9f;
                double ankConf = (n >= 14) ? v[13] : v[12] * 0.8;
                p.ankleL.x = (float)v[6]; p.ankleL.y = (float)v[7];
                p.ankleL.confidence = (float)ankConf;
                p.ankleR.x = (float)v[8]; p.ankleR.y = (float)v[9];
                p.ankleR.confidence = (float)ankConf;
                p.headYaw = (float)v[10];
                p.headPitch = (float)v[11];
                p.confidence = (float)v[12];
                p.valid = v[12] > 0.15 ? 1 : 0;
                persons[personCount++] = p;
            }
            fclose(pf);
        }
    }

    BotbImage img; img.width = w; img.height = h; img.rgba = rgba;
    BotbResult res; memset(&res, 0, sizeof(res));
    int rc = botb_analyze(&img, persons, personCount, &res);
    free(rgba);
    if (rc != 0) { fprintf(stderr, "analyze failed\n"); return 3; }

    printf("{\n");
    printf("  \"present\": %d,\n", res.present);
    printf("  \"x\": %.6f,\n", res.x);
    printf("  \"y\": %.6f,\n", res.y);
    printf("  \"confidence\": %.4f,\n", res.confidence);
    printf("  \"uncertainty\": %.4f,\n", res.uncertainty);
    printf("  \"ballScore\": %.4f,\n", res.ballScore);
    printf("  \"horizonY\": %.4f,\n", res.horizonY);
    printf("  \"grassFraction\": %.4f,\n", res.grassFraction);
    printf("  \"personCount\": %d,\n", res.personCount);
    printf("  \"mode\": \"%s\",\n", res.mode);
    printf("  \"candidates\": [\n");
    for (int i = 0; i < res.candidateCount; i++) {
        printf("    {\"x\": %.4f, \"y\": %.4f, \"score\": %.4f}%s\n",
               res.candX[i], res.candY[i], res.candScore[i],
               i + 1 < res.candidateCount ? "," : "");
    }
    printf("  ]\n}\n");
    return 0;
}
