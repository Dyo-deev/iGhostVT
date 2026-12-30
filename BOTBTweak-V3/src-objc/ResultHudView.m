//
//  ResultHudView.m
//  BOTBTweak V3
//
//  Read-only results bar. Safe on the main thread: every UI mutation is
//  dispatched to the main queue, and nil views/labels are guarded. The only
//  interactive control is the Re-run button.
//

#import "ResultHudView.h"

@interface ResultHudView ()
@property (nonatomic, strong) UILabel *modeLabel;
@property (nonatomic, strong) UILabel *coordLabel;
@property (nonatomic, strong) UILabel *detailLabel;
@property (nonatomic, strong) UIButton *rerunButton;
@property (nonatomic, strong) UILabel *statusLabel;
@end

@implementation ResultHudView

/* Run a UI block on the main thread. Never blocks the caller. */
static void botb_hud_on_main(dispatch_block_t block) {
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
        self.backgroundColor = [UIColor secondarySystemBackgroundColor];

        _modeLabel = [[UILabel alloc] init];
        _modeLabel.font = [UIFont boldSystemFontOfSize:12];
        _modeLabel.textColor = [UIColor labelColor];
        _modeLabel.text = @"AUTO-ENGINE";

        _statusLabel = [[UILabel alloc] init];
        _statusLabel.font = [UIFont systemFontOfSize:11];
        _statusLabel.textColor = [UIColor secondaryLabelColor];
        _statusLabel.text = @"waiting for competition image…";

        _coordLabel = [[UILabel alloc] init];
        _coordLabel.font = [UIFont monospacedDigitSystemFontOfSize:22 weight:UIFontWeightSemibold];
        _coordLabel.textColor = [UIColor labelColor];
        _coordLabel.text = @"X —.—%  Y —.—%";

        _detailLabel = [[UILabel alloc] init];
        _detailLabel.font = [UIFont monospacedDigitSystemFontOfSize:11 weight:UIFontWeightRegular];
        _detailLabel.textColor = [UIColor secondaryLabelColor];
        _detailLabel.numberOfLines = 2;
        _detailLabel.text = @"";

        _rerunButton = [UIButton buttonWithType:UIButtonTypeSystem];
        if (_rerunButton) {
            [_rerunButton setTitle:@"Re-run" forState:UIControlStateNormal];
            _rerunButton.titleLabel.font = [UIFont boldSystemFontOfSize:14];
            _rerunButton.contentEdgeInsets = UIEdgeInsetsMake(10, 16, 10, 16);
            [_rerunButton addTarget:self action:@selector(rerunTapped:)
                   forControlEvents:UIControlEventTouchUpInside];
        }

        if (_modeLabel) [self addSubview:_modeLabel];
        if (_statusLabel) [self addSubview:_statusLabel];
        if (_coordLabel) [self addSubview:_coordLabel];
        if (_detailLabel) [self addSubview:_detailLabel];
        if (_rerunButton) [self addSubview:_rerunButton];

        // hairline top border
        UIView *line = [[UIView alloc] initWithFrame:CGRectZero];
        line.backgroundColor = [UIColor separatorColor];
        line.translatesAutoresizingMaskIntoConstraints = NO;
        if (line) {
            [self addSubview:line];
            [NSLayoutConstraint activateConstraints:@[
                [line.topAnchor constraintEqualToAnchor:self.topAnchor],
                [line.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
                [line.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
                [line.heightAnchor constraintEqualToConstant:0.5],
            ]];
        }
    }
    return self;
}

- (void)rerunTapped:(id)sender {
    (void)sender;
    __weak typeof(self) weakSelf = self;
    botb_hud_on_main(^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        id<ResultHudDelegate> delegate = strongSelf.delegate;
        if (delegate && [delegate respondsToSelector:@selector(hudDidRequestRerun)]) {
            [delegate hudDidRequestRerun];
        }
    });
}

- (void)layoutSubviews {
    [super layoutSubviews];
    if (![NSThread isMainThread]) return;
    CGFloat pad = 14;
    CGFloat w = self.bounds.size.width;
    CGFloat h = self.bounds.size.height;
    if (w < 1 || h < 1) return;

    /* Keep the right ~96pt free for the Re-run button on every phone width. */
    CGFloat leftWidth = MAX(40.0, w - pad * 2 - 96.0);

    if (_modeLabel)   _modeLabel.frame  = CGRectMake(pad, 4, 170, 16);
    if (_statusLabel) _statusLabel.frame = CGRectMake(pad, 20, leftWidth, 14);
    if (_coordLabel)  _coordLabel.frame = CGRectMake(pad, 32, leftWidth, 26);
    if (_detailLabel) _detailLabel.frame = CGRectMake(pad, 60, leftWidth, 28);

    if (_rerunButton) {
        [_rerunButton sizeToFit];
        CGSize bs = _rerunButton.bounds.size;
        if (bs.width < 64.0) bs.width = 64.0;
        CGFloat bh = MAX(bs.height, 44.0);
        _rerunButton.frame = CGRectMake(w - bs.width - pad,
                                        (h - bh) / 2.0,
                                        bs.width, bh);
    }
}

- (void)setStatus:(NSString *)statusText color:(UIColor *)color {
    NSString *text = [statusText copy];
    UIColor *c = color;
    __weak typeof(self) weakSelf = self;
    botb_hud_on_main(^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || !strongSelf.statusLabel) return;
        strongSelf.statusLabel.text = text ?: @"";
        strongSelf.statusLabel.textColor = c ?: [UIColor secondaryLabelColor];
    });
}

- (void)showProgress:(NSString *)message {
    NSString *text = [message copy];
    __weak typeof(self) weakSelf = self;
    botb_hud_on_main(^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || !strongSelf.statusLabel) return;
        strongSelf.statusLabel.text = text ?: @"";
        strongSelf.statusLabel.textColor = [UIColor secondaryLabelColor];
    });
}

- (void)showResultMode:(NSString *)mode
              percentX:(double)px percentY:(double)py
            confidence:(double)conf
           uncertainty:(double)unc
             extraInfo:(NSString *)extra {
    NSString *modeCopy = [mode copy];
    NSString *extraCopy = [extra copy];
    __weak typeof(self) weakSelf = self;
    botb_hud_on_main(^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;

        if (strongSelf.coordLabel) {
            strongSelf.coordLabel.text = [NSString stringWithFormat:@"X %5.1f%%  Y %5.1f%%", px, py];
        }
        if (strongSelf.detailLabel) {
            strongSelf.detailLabel.text = [NSString stringWithFormat:
                @"conf %.2f ±%.1f%%  %@", conf, unc * 100.0, extraCopy ?: @""].copy;
        }
        if (!strongSelf.modeLabel) return;

        if ([modeCopy isEqualToString:@"ball"]) {
            strongSelf.modeLabel.text = @"● BALL DETECTED";
            strongSelf.modeLabel.textColor = [UIColor systemGreenColor];
        } else if ([modeCopy isEqualToString:@"context"]) {
            strongSelf.modeLabel.text = @"● CONTEXT ESTIMATE";
            strongSelf.modeLabel.textColor = [UIColor systemOrangeColor];
        } else {
            strongSelf.modeLabel.text = @"● LOW CONFIDENCE";
            strongSelf.modeLabel.textColor = [UIColor systemGrayColor];
        }
    });
}

@end
