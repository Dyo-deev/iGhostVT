//
//  BotbPoseProvider.h
//  BOTBTweak V3
//
//  Device-side cue provider. Uses Apple's Vision framework (on-device,
//  no network) to detect people and derive the probabilistic evidence
//  the context engine consumes:
//
//    - face rectangles  -> head position + yaw (gaze direction proxy)
//    - body pose joints -> shoulders / hips / ankles (kick geometry)
//
//  All output is normalized, TOP-LEFT origin, ready for botb_vision.h.
//  These are PROBABILISTIC clues, not ground truth — the fusion engine
//  treats them accordingly.
//

#import <Foundation/Foundation.h>
#import "vision/botb_vision.h"

NS_ASSUME_NONNULL_BEGIN

@interface BotbPoseProvider : NSObject

/// Analyse a RGBA buffer (top-left origin). Calls `done` on an arbitrary
/// queue with the list of detected persons (may be empty — never nil).
- (void)detectPersonsInRGBA:(const uint8_t *)rgba
                      width:(int)width
                     height:(int)height
                 completion:(void (^)(BotbPerson *persons, NSInteger count))done;

/// YES when Vision's human-body-pose API is available on this OS version.
+ (BOOL)isSupported;

@end

NS_ASSUME_NONNULL_END
