//
//  PredictionMarkerView.h
//  BOTBTweak V3
//
//  The single automatic prediction marker. Drawn natively ABOVE the web
//  view (never inside the page DOM), user-interaction disabled so normal
//  BOTB navigation is untouched. Positioned exclusively by the analysis
//  engine via normalized coordinates + the page-reported image box.
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface PredictionMarkerView : UIView

/// Place / replace the marker. Normalized coords [0..1] top-left origin
/// within the game image. `uncertainty` is a normalized radius.
- (void)showAtNormalizedX:(float)nx
                        Y:(float)ny
              uncertainty:(float)uncertainty
                    title:(NSString *)title
                    color:(UIColor *)color;

/// Update the screen-space mapping without re-analysis (scroll/zoom).
- (void)updateImageBox:(CGRect)imgBoxInSuperview;

/// Remove the marker (e.g. page navigated away).
- (void)hideMarker;

@end

NS_ASSUME_NONNULL_END
