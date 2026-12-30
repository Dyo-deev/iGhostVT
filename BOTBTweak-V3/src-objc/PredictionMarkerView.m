//
//  PredictionMarkerView.m
//  BOTBTweak V3
//
//  Strictly non-intrusive overlay: userInteractionEnabled = NO, so touches
//  always pass through to the web view / host UI. Every UI mutation is done
//  on the main thread, and nil windows/views/layers are guarded.
//

#import "PredictionMarkerView.h"

@interface PredictionMarkerView ()
@property (nonatomic, strong) CAShapeLayer *ringLayer;      // uncertainty ring
@property (nonatomic, strong) CAShapeLayer *crosshairLayer; // cross + dot
@property (nonatomic, strong) CATextLayer *labelLayer;      // mode label
@property (nonatomic, assign) CGPoint normalizedPoint;
@property (nonatomic, assign) float uncertaintyNorm;
@property (nonatomic, assign) CGRect imgBox;   // in our superview's coords
@end

@implementation PredictionMarkerView

static inline CGFloat clamp01(CGFloat v) { return v < 0 ? 0 : (v > 1 ? 1 : v); }

/* Run a UI block on the main thread. Never blocks the caller. */
static void botb_marker_on_main(dispatch_block_t block) {
    if (!block) return;
    if ([NSThread isMainThread]) {
        block();
    } else {
        dispatch_async(dispatch_get_main_queue(), block);
    }
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.userInteractionEnabled = NO;
        self.backgroundColor = [UIColor clearColor];
        self.opaque = NO;

        _ringLayer = [CAShapeLayer layer];
        _ringLayer.fillColor = [UIColor colorWithWhite:1 alpha:0.10].CGColor;
        _ringLayer.lineWidth = 1.5;
        if (_ringLayer && self.layer) [self.layer addSublayer:_ringLayer];

        _crosshairLayer = [CAShapeLayer layer];
        _crosshairLayer.fillColor = [UIColor clearColor].CGColor;
        _crosshairLayer.lineWidth = 2.0;
        if (_crosshairLayer && self.layer) [self.layer addSublayer:_crosshairLayer];

        _labelLayer = [CATextLayer layer];
        _labelLayer.fontSize = 10.0;
        CGFloat screenScale = 2.0;
        UIScreen *screen = [UIScreen mainScreen];
        if (screen && screen.scale > 0) screenScale = screen.scale;
        _labelLayer.contentsScale = screenScale;
        _labelLayer.alignmentMode = kCAAlignmentCenter;
        if (_labelLayer && self.layer) [self.layer addSublayer:_labelLayer];

        self.imgBox = CGRectZero;
        self.hidden = YES;
    }
    return self;
}

- (void)showAtNormalizedX:(float)nx Y:(float)ny uncertainty:(float)uncertainty
                    title:(NSString *)title color:(UIColor *)color {
    NSString *safeTitle = [title copy];
    UIColor *safeColor = color;
    __weak typeof(self) weakSelf = self;
    botb_marker_on_main(^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || !strongSelf.layer) return;
        if (!strongSelf.ringLayer || !strongSelf.crosshairLayer || !strongSelf.labelLayer) return;

        strongSelf.normalizedPoint = CGPointMake(clamp01(nx), clamp01(ny));
        strongSelf.uncertaintyNorm = uncertainty > 0.005f ? uncertainty : 0.05f;

        UIColor *c = safeColor ?: [UIColor systemYellowColor];
        strongSelf.ringLayer.strokeColor = c.CGColor;
        strongSelf.crosshairLayer.strokeColor = c.CGColor;
        strongSelf.labelLayer.foregroundColor = c.CGColor;
        strongSelf.labelLayer.string = safeTitle ?: @"";

        strongSelf.hidden = NO;
        [strongSelf setNeedsLayout];
    });
}

- (void)updateImageBox:(CGRect)imgBoxInSuperview {
    __weak typeof(self) weakSelf = self;
    botb_marker_on_main(^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.imgBox = imgBoxInSuperview;
        [strongSelf setNeedsLayout];
    });
}

- (void)hideMarker {
    __weak typeof(self) weakSelf = self;
    botb_marker_on_main(^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.hidden = YES;
    });
}

- (void)layoutSubviews {
    [super layoutSubviews];
    if (![NSThread isMainThread]) return;
    if (self.hidden || CGRectIsEmpty(self.imgBox)) return;
    if (!self.ringLayer || !self.crosshairLayer || !self.labelLayer) return;
    if (self.bounds.size.width <= 0 || self.bounds.size.height <= 0) return;

    CGPoint p = CGPointMake(self.imgBox.origin.x + self.normalizedPoint.x * self.imgBox.size.width,
                            self.imgBox.origin.y + self.normalizedPoint.y * self.imgBox.size.height);
    CGFloat urad = self.uncertaintyNorm * self.imgBox.size.width;
    urad = MIN(urad, self.imgBox.size.width * 0.45);
    if (!isfinite(urad) || urad < 1.0) urad = 1.0;

    /* uncertainty ring */
    UIBezierPath *ring = [UIBezierPath bezierPathWithOvalInRect:
        CGRectMake(p.x - urad, p.y - urad * 0.8, urad * 2, urad * 1.6)];
    self.ringLayer.path = ring.CGPath;
    self.ringLayer.frame = self.bounds;

    /* crosshair: 26pt cross + 4pt dot */
    UIBezierPath *ch = [UIBezierPath bezierPath];
    CGFloat arm = 13.0;
    [ch moveToPoint:CGPointMake(p.x - arm, p.y)]; [ch addLineToPoint:CGPointMake(p.x - 4, p.y)];
    [ch moveToPoint:CGPointMake(p.x + 4, p.y)]; [ch addLineToPoint:CGPointMake(p.x + arm, p.y)];
    [ch moveToPoint:CGPointMake(p.x, p.y - arm)]; [ch addLineToPoint:CGPointMake(p.x, p.y - 4)];
    [ch moveToPoint:CGPointMake(p.x, p.y + 4)]; [ch addLineToPoint:CGPointMake(p.x, p.y + arm)];
    UIBezierPath *dot = [UIBezierPath bezierPathWithArcCenter:p radius:2.5 startAngle:0 endAngle:M_PI * 2 clockwise:YES];
    [ch appendPath:dot];
    self.crosshairLayer.path = ch.CGPath;
    self.crosshairLayer.frame = self.bounds;

    /* label (fixed-size chip; the text is short by design) */
    CGFloat lw = 130, lh = 14;
    CGFloat ly = p.y + MAX(urad * 0.8, 16.0) + 4;
    if (ly + lh > self.imgBox.origin.y + self.imgBox.size.height) {
        ly = p.y - MAX(urad * 0.8, 16.0) - lh - 4;
    }
    self.labelLayer.frame = CGRectMake(p.x - lw / 2 - 2, ly, lw + 4, lh);
}

@end
