//
//  CSVLogger.h
//  BOTBTweak V3
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface CSVLogger : NSObject
+ (instancetype)shared;

/// v3: one row per automatic prediction (keeps the v1/v2 schema so old
/// analysis tooling still parses the file). x/y are normalized PERCENT
/// (0..100) of the game image.
- (void)logSource:(NSString *)source x:(double)x y:(double)y;

/// v3: richer detection log with confidence + evidence. Appends to
/// Documents/botb_detections.csv.
- (void)logDetectionMode:(NSString *)mode
                 percentX:(double)px percentY:(double)py
               naturalX:(double)nx naturalY:(double)ny
             naturalW:(double)nw naturalH:(double)nh
             confidence:(double)conf
            uncertainty:(double)unc
                  source:(NSString *)srcFingerprint
                 persons:(int)persons
                 horizon:(double)horizonY
                 grass:(double)grassFraction;

/// Exported URLs for the results HUD / file sharing.
@property (nonatomic, readonly) NSURL *coordinatesURL;
@property (nonatomic, readonly) NSURL *detectionsURL;
@end

NS_ASSUME_NONNULL_END
