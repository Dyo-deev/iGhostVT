//
//  ResultHudView.h
//  BOTBTweak V3
//
//  Read-only results bar. Shows what the automatic engine produced:
//  predicted X/Y (percent of the image), mode, confidence, uncertainty,
//  evidence summary. The only interactive element is "Re-run" which
//  re-triggers the automatic pipeline — there are no manual positioning
//  controls anywhere in v3.
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@protocol ResultHudDelegate <NSObject>
- (void)hudDidRequestRerun;
@end

@interface ResultHudView : UIView
@property (nonatomic, weak) id<ResultHudDelegate> delegate;

- (void)setStatus:(NSString *)statusText color:(UIColor *)color;
- (void)showResultMode:(NSString *)mode
              percentX:(double)px percentY:(double)py
            confidence:(double)conf
           uncertainty:(double)unc
             extraInfo:(NSString *)extra;
- (void)showProgress:(NSString *)message;
@end

NS_ASSUME_NONNULL_END
