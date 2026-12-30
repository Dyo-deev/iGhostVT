//
//  BotbPoseProvider.m
//  BOTBTweak V3
//
//  Device-side pose/face evidence extraction with Apple Vision.
//  Everything runs on-device; no network calls, no page interaction.
//
//  API notes (verified against iPhoneOS14.5 SDK headers):
//    - VNHumanBodyPoseObservation → -recognizedPointForJointName:error:
//    - VNRecognizedPoint : VNDetectedPoint → .confidence, .location (CGPoint)
//
//  Sign conventions (see COMPUTER_VISION_REPORT.md):
//    - headYaw: -1 = looking image LEFT, +1 = image RIGHT, from
//      VNFaceObservation.yaw scaled by BOTB_YAW_SIGN.
//

#import "BotbPoseProvider.h"
#import <UIKit/UIKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <Vision/Vision.h>

/* Apple's yaw sign vs image direction — single-point calibration knob. */
#define BOTB_YAW_SIGN (-1.0f)

static CGPoint topDown(CGPoint p) { return CGPointMake(p.x, 1.0 - p.y); }

static BotbPoint makePoint(CGPoint p, float conf) {
    BotbPoint b;
    b.x = (float)p.x;
    b.y = (float)p.y;
    b.confidence = conf;
    return b;
}

/* Body-pose Vision APIs (VNDetectHumanBodyPoseRequest, VNHumanBodyPoseObservation,
 * VNRecognizedPoint and the joint-name constants) exist only on iOS 14+.
 * Every use below is reachable only after an @available(iOS 14.0, *) check or
 * the isSupported runtime class check (poseResults stays nil on older iOS),
 * so the static unguarded-availability warning is intentionally suppressed. */
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wunguarded-availability-new"
@implementation BotbPoseProvider

+ (BOOL)isSupported {
    if (@available(iOS 14.0, *)) {
        return (NSClassFromString(@"VNDetectFaceRectanglesRequest") != nil &&
                NSClassFromString(@"VNDetectHumanBodyPoseRequest") != nil &&
                NSClassFromString(@"VNImageRequestHandler") != nil);
    }
    return NO;
}

- (void)detectPersonsInRGBA:(const uint8_t *)rgba
                      width:(int)width
                     height:(int)height
                 completion:(void (^)(BotbPerson *persons, NSInteger count))done {
    if (!rgba || width < 8 || height < 8 || !done) {
        if (done) done(NULL, 0);
        return;
    }

    /* Vision is weak-linked: stay passive when the framework is missing. */
    if (NSClassFromString(@"VNDetectFaceRectanglesRequest") == nil ||
        NSClassFromString(@"VNImageRequestHandler") == nil) {
        done(NULL, 0);
        return;
    }

    BotbPerson *outPersons = (BotbPerson *)calloc(BOTB_MAX_PERSONS, sizeof(BotbPerson));
    if (!outPersons) { done(NULL, 0); return; }

    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate((void *)rgba, width, height, 8, (size_t)width * 4, cs,
                                             kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(cs);
    if (!ctx) { free(outPersons); done(NULL, 0); return; }
    CGImageRef cgImage = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    if (!cgImage) { free(outPersons); done(NULL, 0); return; }

    __block NSArray<VNFaceObservation *> *faceResults = nil;
    __block NSArray<VNHumanBodyPoseObservation *> *poseResults = nil;

    VNDetectFaceRectanglesRequest *faceReq =
        [[VNDetectFaceRectanglesRequest alloc] initWithCompletionHandler:
         ^(VNRequest *request, NSError *error) {
             if (!error) {
                 NSMutableArray<VNFaceObservation *> *arr = [NSMutableArray array];
                 for (VNObservation *obs in request.results) {
                     if ([obs isKindOfClass:[VNFaceObservation class]]) {
                         [arr addObject:(VNFaceObservation *)obs];
                     }
                 }
                 faceResults = arr;
             }
         }];

    __block BOOL poseRequested = NO;
    VNDetectHumanBodyPoseRequest *poseReq = nil;
    if (@available(iOS 14.0, *)) {
        if (NSClassFromString(@"VNDetectHumanBodyPoseRequest") != nil) {
            poseReq = [[VNDetectHumanBodyPoseRequest alloc] initWithCompletionHandler:
                       ^(VNRequest *request, NSError *error) {
                           if (!error) {
                               NSMutableArray<VNHumanBodyPoseObservation *> *arr = [NSMutableArray array];
                               for (VNObservation *obs in request.results) {
                                   if ([obs isKindOfClass:[VNHumanBodyPoseObservation class]]) {
                                       [arr addObject:(VNHumanBodyPoseObservation *)obs];
                                   }
                               }
                               poseResults = arr;
                           }
                       }];
            poseRequested = (poseReq != nil);
        }
    }

    VNImageRequestHandler *handler = nil;
    @try {
        handler = [[VNImageRequestHandler alloc] initWithCGImage:cgImage options:@{}];
    } @catch (NSException *ex) {
        (void)ex;
        handler = nil;
    }
    if (!handler) { CGImageRelease(cgImage); free(outPersons); done(NULL, 0); return; }

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableArray<VNRequest *> *reqs = [NSMutableArray array];
        [reqs addObject:faceReq];
        if (poseReq) [reqs addObject:poseReq];
        NSError *vErr = nil;
        @try {
            [handler performRequests:reqs error:&vErr];
        } @catch (NSException *ex) {
            (void)ex; /* Vision failures degrade to the fallback path — never crash */
        }
        (void)vErr;

        /* face yaw lookup table */
        NSMutableArray<NSNumber *> *faceYaw = [NSMutableArray array];
        NSMutableArray<NSValue *> *faceCenter = [NSMutableArray array];
        for (VNFaceObservation *f in faceResults) {
            CGFloat yawVal = f.yaw ? f.yaw.doubleValue : 0.0;
            [faceYaw addObject:@(yawVal)];
            [faceCenter addObject:[NSValue valueWithCGPoint:
                CGPointMake(f.boundingBox.origin.x + f.boundingBox.size.width / 2.0,
                            f.boundingBox.origin.y + f.boundingBox.size.height / 2.0)]];
        }

        NSInteger count = 0;

        if (!poseRequested || poseResults.count == 0) {
            /* Head-only persons from faces (gaze evidence survives even
             * when body pose is unavailable). */
            for (NSUInteger i = 0; i < faceResults.count && count < BOTB_MAX_PERSONS; i++) {
                VNFaceObservation *f = faceResults[i];
                if (f.confidence < 0.3) continue;
                BotbPerson p; memset(&p, 0, sizeof(p));
                CGPoint c = CGPointMake(f.boundingBox.origin.x + f.boundingBox.size.width / 2.0,
                                        f.boundingBox.origin.y + f.boundingBox.size.height / 2.0);
                p.head = makePoint(topDown(c), (float)f.confidence);
                float yaw = (float)(BOTB_YAW_SIGN * (faceYaw[i].doubleValue / (M_PI / 4.0)));
                p.headYaw = yaw < -1 ? -1 : (yaw > 1 ? 1 : yaw);
                p.headPitch = 0.15f;
                p.confidence = (float)f.confidence * 0.7f;
                p.valid = 1;
                outPersons[count++] = p;
            }
        } else {
            for (VNHumanBodyPoseObservation *obs in poseResults) {
                if (count >= BOTB_MAX_PERSONS) break;
                if (obs.confidence < 0.2) continue;

                CGPoint nose = CGPointZero, eyeL = CGPointZero, eyeR = CGPointZero;
                CGPoint shL = CGPointZero, shR = CGPointZero;
                CGPoint hipL = CGPointZero, hipR = CGPointZero;
                CGPoint ankL = CGPointZero, ankR = CGPointZero;
                float noseC = 0, shLC = 0, shRC = 0, ankLC = 0, ankRC = 0;

                VNRecognizedPoint *rp = [obs recognizedPointForJointName:VNHumanBodyPoseObservationJointNameNose error:nil];
                if (rp.confidence > 0.15) { nose = topDown(rp.location); noseC = rp.confidence; }
                rp = [obs recognizedPointForJointName:VNHumanBodyPoseObservationJointNameLeftEye error:nil];
                if (rp.confidence > 0.15) eyeL = topDown(rp.location);
                rp = [obs recognizedPointForJointName:VNHumanBodyPoseObservationJointNameRightEye error:nil];
                if (rp.confidence > 0.15) eyeR = topDown(rp.location);
                rp = [obs recognizedPointForJointName:VNHumanBodyPoseObservationJointNameLeftShoulder error:nil];
                if (rp.confidence > 0.15) { shL = topDown(rp.location); shLC = rp.confidence; }
                rp = [obs recognizedPointForJointName:VNHumanBodyPoseObservationJointNameRightShoulder error:nil];
                if (rp.confidence > 0.15) { shR = topDown(rp.location); shRC = rp.confidence; }
                rp = [obs recognizedPointForJointName:VNHumanBodyPoseObservationJointNameLeftHip error:nil];
                if (rp.confidence > 0.15) hipL = topDown(rp.location);
                rp = [obs recognizedPointForJointName:VNHumanBodyPoseObservationJointNameRightHip error:nil];
                if (rp.confidence > 0.15) hipR = topDown(rp.location);
                rp = [obs recognizedPointForJointName:VNHumanBodyPoseObservationJointNameLeftAnkle error:nil];
                if (rp.confidence > 0.15) { ankL = topDown(rp.location); ankLC = rp.confidence; }
                rp = [obs recognizedPointForJointName:VNHumanBodyPoseObservationJointNameRightAnkle error:nil];
                if (rp.confidence > 0.15) { ankR = topDown(rp.location); ankRC = rp.confidence; }

                CGPoint head = CGPointZero;
                if (noseC > 0.15) {
                    if (!CGPointEqualToPoint(eyeL, CGPointZero) && !CGPointEqualToPoint(eyeR, CGPointZero)) {
                        head = CGPointMake((eyeL.x + eyeR.x) / 2.0, (eyeL.y + eyeR.y) / 2.0);
                    } else {
                        head = nose;
                    }
                } else if (!CGPointEqualToPoint(eyeL, CGPointZero) || !CGPointEqualToPoint(eyeR, CGPointZero)) {
                    head = CGPointEqualToPoint(eyeL, CGPointZero) ? eyeR : eyeL;
                } else {
                    continue; /* no head evidence at all */
                }

                BotbPerson p; memset(&p, 0, sizeof(p));
                p.head = makePoint(head, noseC > 0.15f ? noseC : 0.3f);

                if (shLC > 0.15 && shRC > 0.15) {
                    p.shoulderMid = makePoint(CGPointMake((shL.x + shR.x) / 2.0, (shL.y + shR.y) / 2.0),
                                              (shLC + shRC) / 2.0f);
                }
                if (!CGPointEqualToPoint(hipL, CGPointZero) && !CGPointEqualToPoint(hipR, CGPointZero)) {
                    p.hipMid = makePoint(CGPointMake((hipL.x + hipR.x) / 2.0, (hipL.y + hipR.y) / 2.0),
                                         (float)obs.confidence);
                }
                if (ankLC > 0.15) p.ankleL = makePoint(ankL, ankLC);
                if (ankRC > 0.15) p.ankleR = makePoint(ankR, ankRC);

                /* yaw from the nearest detected face */
                float yaw = 0;
                float bestD = 0.15f;
                for (NSUInteger i = 0; i < faceCenter.count; i++) {
                    CGPoint fc = topDown(faceCenter[i].CGPointValue);
                    float d = (float)hypot(fc.x - head.x, fc.y - head.y);
                    if (d < bestD) {
                        bestD = d;
                        float y = (float)(BOTB_YAW_SIGN * (faceYaw[i].doubleValue / (M_PI / 4.0)));
                        yaw = y < -1 ? -1 : (y > 1 ? 1 : y);
                    }
                }
                p.headYaw = yaw;
                p.headPitch = 0.15f;      /* mild downward prior; fusion refines */
                p.confidence = (float)obs.confidence;
                p.valid = 1;
                outPersons[count++] = p;
            }
        }

        CGImageRelease(cgImage);
        done(outPersons, count);   /* ownership transfers to caller */
    });
}

@end
#pragma clang diagnostic pop
