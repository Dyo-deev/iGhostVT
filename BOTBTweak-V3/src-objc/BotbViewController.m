//
//  BotbViewController.m
//  BOTBTweak V3 — Automatic Ball-Location Engine
//
//  v2 → v3 transformation summary:
//
//  REMOVED (manual workflow):
//    - PrecisionHUD, CrosshairOverlay, LoupeView (deleted sources)
//    - manual crosshair dragging, pin placement, loupe zoom, grid/thirds
//    - 0.5/1/5pt manual stepping, SYNC, SEND lens automation, tap tracker
//
//  KEPT / REUSED:
//    - WKWebView shell + botb.com spot-the-ball page
//    - page→native image-box reporting (now fresher + source URL)
//    - CSVLogger (repaired; extended with a detection log)
//
//  NEW (automatic engine):
//    - ImageAcquisition   : legitimate URL download w/ snapshot fallback
//    - BotbPoseProvider   : Vision-based player evidence (on-device)
//    - botb_vision core   : portable C detection + reconstruction pipeline
//    - PredictionMarker   : single engine-placed marker, zero interaction
//    - ResultHudView      : read-only results (X/Y %, confidence, evidence)
//
//  Dylib mode: all UI updates that originate from the acquisition callback
//  are hopped to the main thread. If WebKit is not available, the controller
//  shows a status message instead of crashing.
//
//  Workflow: launch → page loads → image reported → acquire → analyze →
//  marker placed automatically. No user action required. Nothing is
//  submitted to the site; the marker is a native overlay and never
//  interferes with page interaction.
//

#import "BotbViewController.h"
#import "ResultHudView.h"
#import "PredictionMarkerView.h"
#import "ImageAcquisition.h"
#import "BotbPoseProvider.h"
#import "BotbBridge.h"
#import "CSVLogger.h"
#import "vision/botb_vision.h"
#import <WebKit/WebKit.h>

typedef NS_ENUM(NSInteger, BotbAnalysisState) {
    BotbAnalysisStateIdle = 0,
    BotbAnalysisStateAcquiring,
    BotbAnalysisStateAnalyzing,
    BotbAnalysisStateDone,
    BotbAnalysisStateFailed,
};

@interface BotbViewController () <WKScriptMessageHandler, ResultHudDelegate>
@property (nonatomic, strong) WKWebView *webView;
@property (nonatomic, strong) ResultHudView *hud;
@property (nonatomic, strong) PredictionMarkerView *marker;

@property (nonatomic, assign) CGRect imgBox;        // game image rect, screen points
@property (nonatomic, assign) CGSize naturalSize;   // natural image pixels (0 = unknown)
@property (nonatomic, copy)   NSString *imageSrc;   // page-reported src
@property (nonatomic, copy)   NSString *fingerprint;// src + dims fingerprint
@property (nonatomic, strong) BotbPoseProvider *poseProvider;
@property (nonatomic, strong) dispatch_queue_t analysisQueue;
@property (nonatomic, assign) BotbAnalysisState state;
@property (nonatomic, assign) NSInteger pendingGeneration; // supersedes stale runs
@property (nonatomic, assign) NSInteger lastRunGeneration;
@end

@implementation BotbViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemBackgroundColor;

    self.state = BotbAnalysisStateIdle;
    self.analysisQueue = dispatch_queue_create("com.zai.botbtweak.analysis", DISPATCH_QUEUE_SERIAL);
    self.poseProvider = [[BotbPoseProvider alloc] init];
    self.pendingGeneration = 0;

    /* --- results HUD (bottom, read-only + Re-run) --- */
    self.hud = [[ResultHudView alloc] initWithFrame:CGRectZero];
    self.hud.delegate = self;
    self.hud.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.hud];

    /* --- automatic marker overlay (interaction-disabled) --- */
    self.marker = [[PredictionMarkerView alloc] initWithFrame:CGRectZero];
    self.marker.translatesAutoresizingMaskIntoConstraints = NO;
    self.marker.hidden = YES;
    [self.view addSubview:self.marker];

    /* --- WebView (read-only bridge; v1 tap tracker removed) ---
     * WebKit is weak-linked and optional: if the host has no WebKit, the
     * controller still builds the HUD and reports the condition. */
    BOOL hasWebKit = (NSClassFromString(@"WKWebView") != nil);
    if (hasWebKit) {
        WKWebViewConfiguration *config = [[WKWebViewConfiguration alloc] init];
        WKUserContentController *ucc = config.userContentController;
        NSString *bridgeJS = BotbBridgeLoadJS();
        if (ucc && bridgeJS.length > 0) {
            WKUserScript *bridge = [[WKUserScript alloc] initWithSource:bridgeJS
                                                          injectionTime:WKUserScriptInjectionTimeAtDocumentEnd
                                                       forMainFrameOnly:NO];
            if (bridge) [ucc addUserScript:bridge];
            [ucc addScriptMessageHandler:self name:@"botb"];
        }

        WKWebView *webView = [[WKWebView alloc] initWithFrame:CGRectZero configuration:config];
        self.webView = webView;
        if (self.webView) {
            self.webView.translatesAutoresizingMaskIntoConstraints = NO;
            [self.view addSubview:self.webView];
        }
    } else {
        [self.hud setStatus:@"WebKit is not available in this host app"
                        color:UIColor.systemRedColor];
    }

    NSMutableArray<NSLayoutConstraint *> *constraints = [NSMutableArray array];

    if (self.webView) {
        [constraints addObjectsFromArray:@[
            [self.webView.topAnchor constraintEqualToAnchor:self.view.topAnchor],
            [self.webView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
            [self.webView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
            [self.webView.bottomAnchor constraintEqualToAnchor:self.hud.topAnchor],
        ]];
    }

    [constraints addObjectsFromArray:@[
        [self.hud.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.hud.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.hud.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor],
        [self.hud.heightAnchor constraintEqualToConstant:96.0],
    ]];

    UIView *markerTopAnchorView = self.webView ?: self.view;
    UIView *markerBottomAnchorView = self.webView ?: self.hud;
    [constraints addObjectsFromArray:@[
        [self.marker.topAnchor constraintEqualToAnchor:markerTopAnchorView.topAnchor],
        [self.marker.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.marker.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.marker.bottomAnchor constraintEqualToAnchor:markerBottomAnchorView.bottomAnchor],
    ]];

    [NSLayoutConstraint activateConstraints:constraints];

    if (self.webView) {
        NSURL *url = [NSURL URLWithString:@"https://www.botb.com/spot-the-ball"];
        if (url) {
            [self.webView loadRequest:[NSURLRequest requestWithURL:url]];
        }
    }
}

- (void)dealloc {
    /* removeAllScriptMessageHandlers is iOS 14+; guard it for iOS 13 hosts. */
    if (@available(iOS 14.0, *)) {
        if (self.webView) {
            [self.webView.configuration.userContentController removeAllScriptMessageHandlers];
        }
    }
}

#pragma mark - Automatic pipeline

/* Entry point: the page reported an image (or a change to it). */
- (void)handleImageMetaSrc:(NSString *)src nw:(double)nw nh:(double)nh
                       box:(CGRect)box {
    self.imgBox = box;
    if (nw > 0 && nh > 0) self.naturalSize = CGSizeMake(nw, nh);
    if (src.length > 0) self.imageSrc = src;

    [self syncMarkerMapping];

    NSString *fp = [NSString stringWithFormat:@"%@|%.0fx%.0f",
                    self.imageSrc ?: @"", nw > 0 ? nw : 0, nh > 0 ? nh : 0];
    if (![fp isEqualToString:self.fingerprint]) {
        self.fingerprint = fp;
        [self startAnalysis];
    }
}

- (void)startAnalysis {
    if (self.state == BotbAnalysisStateAcquiring ||
        self.state == BotbAnalysisStateAnalyzing) {
        // A newer image supersedes the in-flight run.
        self.pendingGeneration++;
    } else {
        self.pendingGeneration++;
    }
    NSInteger gen = self.pendingGeneration;
    self.lastRunGeneration = gen;
    self.state = BotbAnalysisStateAcquiring;

    [self.hud showProgress:@"acquiring competition image…"];
    [self.marker hideMarker];

    WKWebView *wv = self.webView;
    NSString *src = self.imageSrc;
    CGRect box = self.imgBox;

    __weak typeof(self) weakSelf = self;
    [ImageAcquisition.shared acquireWithURLString:src
                                          webview:wv
                                      elementRect:box
                                             done:^(AcquiredImage *result) {
        /* Acquisition can complete on a URLSession or WebKit queue. Hop to
         * the main thread before touching any UIKit object or state. */
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) return;
            if (gen != strongSelf.pendingGeneration) return;   // superseded

            if (!result.image) {
                strongSelf.state = BotbAnalysisStateFailed;
                [strongSelf.hud setStatus:@"image acquisition failed — will retry on next page report"
                                    color:UIColor.systemRedColor];
                // gentle retry in case the page simply wasn't ready
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4 * NSEC_PER_SEC)),
                               dispatch_get_main_queue(), ^{
                    __strong typeof(weakSelf) s2 = weakSelf;
                    if (!s2) return;
                    if (s2.state == BotbAnalysisStateFailed && gen == s2.pendingGeneration) {
                        [s2 startAnalysis];
                    }
                });
                return;
            }

            strongSelf.state = BotbAnalysisStateAnalyzing;
            [strongSelf.hud showProgress:@"analysing image (detection + reconstruction)…"];

            dispatch_async(strongSelf.analysisQueue, ^{
                [strongSelf runAnalysisGen:gen image:result.image];
            });
        });
    }];
}

- (void)runAnalysisGen:(NSInteger)gen image:(UIImage *)image {
    if (gen != self.pendingGeneration) return;

    int w = 0, h = 0;
    uint8_t *rgba = [ImageAcquisition rgbaBytesFromImage:image width:&w height:&h];
    if (!rgba) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (gen != self.pendingGeneration) return;
            self.state = BotbAnalysisStateFailed;
            [self.hud setStatus:@"pixel decode failed" color:UIColor.systemRedColor];
        });
        return;
    }

    /* downscale-consistent copy for pose analysis (Vision works best ≤ 1024) */
    BotbPerson *persons = NULL;
    int personCount = 0;

    if ([BotbPoseProvider isSupported]) {
        int pw = w, ph = h;
        uint8_t *poseRGBA = rgba;   // Vision handles any size; reuse buffer
        dispatch_semaphore_t sem = dispatch_semaphore_create(0);
        __block BotbPerson *blockPersons = NULL;
        __block int blockCount = 0;
        [self.poseProvider detectPersonsInRGBA:poseRGBA width:pw height:ph
                                    completion:^(BotbPerson *p, NSInteger c) {
            blockPersons = p;
            blockCount = (int)c;
            dispatch_semaphore_signal(sem);
        }];
        // analysis queue is serial + background; wait is safe and bounded
        dispatch_wait(sem, DISPATCH_TIME_FOREVER);
        persons = blockPersons;
        personCount = blockCount;
    }

    BotbImage img;
    img.width = w;
    img.height = h;
    img.rgba = rgba;

    BotbResult result;
    memset(&result, 0, sizeof(result));
    int rc = botb_analyze(&img, persons, personCount, &result);

    if (persons) free(persons);
    free(rgba);

    if (rc != 0) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (gen != self.pendingGeneration) return;
            self.state = BotbAnalysisStateFailed;
            [self.hud setStatus:@"analysis error" color:UIColor.systemRedColor];
        });
        return;
    }

    /* Copy the result into the block. Passing &result directly would leave
     * the main-queue block with a pointer into this function's stack, which
     * is gone before the block runs (crash / garbage on publish). */
    BotbResult resultCopy = result;
    dispatch_async(dispatch_get_main_queue(), ^{
        BotbResult local = resultCopy;
        [self publishResult:&local naturalSize:image.size generation:gen];
    });
}

- (void)publishResult:(const BotbResult *)result
          naturalSize:(CGSize)naturalSize
           generation:(NSInteger)gen {
    if (gen != self.pendingGeneration) return;
    self.state = BotbAnalysisStateDone;

    double px = result->x * 100.0;
    double py = result->y * 100.0;

    double nw = (naturalSize.width > 0) ? naturalSize.width :
                (self.naturalSize.width > 0 ? self.naturalSize.width : 0);
    double nh = (naturalSize.height > 0) ? naturalSize.height :
                (self.naturalSize.height > 0 ? self.naturalSize.height : 0);
    double nx = result->x * nw;
    double ny = result->y * nh;

    NSString *extra;
    if (result->personCount > 0) {
        extra = [NSString stringWithFormat:@"%d player cue%@ · horizon %.0f%%",
                 result->personCount, result->personCount == 1 ? @"" : @"s",
                 result->horizonY * 100.0];
    } else {
        extra = [NSString stringWithFormat:@"no player cues · horizon %.0f%%",
                 result->horizonY * 100.0];
    }

    NSString *modeStr = [NSString stringWithUTF8String:result->mode];
    UIColor *color;
    if ([modeStr isEqualToString:@"ball"]) {
        color = UIColor.systemGreenColor;
    } else if ([modeStr isEqualToString:@"context"]) {
        color = UIColor.systemOrangeColor;
    } else {
        color = UIColor.systemGrayColor;
    }

    [self.hud showResultMode:modeStr
                    percentX:px percentY:py
                  confidence:result->confidence
                 uncertainty:result->uncertainty
                   extraInfo:extra];
    [self.hud setStatus:[NSString stringWithFormat:@"prediction ready (%@)", modeStr]
                  color:color];

    [self.marker showAtNormalizedX:result->x
                                 Y:result->y
                       uncertainty:result->uncertainty
                             title:modeStr
                             color:color];
    [self syncMarkerMapping];

    [[CSVLogger shared] logSource:[NSString stringWithFormat:@"auto@%@", modeStr]
                                x:px y:py];
    [[CSVLogger shared] logDetectionMode:modeStr
                                 percentX:px percentY:py
                               naturalX:nx naturalY:ny
                             naturalW:nw naturalH:nh
                             confidence:result->confidence
                            uncertainty:result->uncertainty
                                  source:(self.imageSrc ?: @"")
                                 persons:result->personCount
                                 horizon:result->horizonY
                                   grass:result->grassFraction];
}

/* Keep the marker glued to the image through scroll/zoom/resize. The page
 * re-reports the box every ~1.5s and on scroll/resize events. */
- (void)syncMarkerMapping {
    if (CGRectIsEmpty(self.imgBox)) return;
    [self.marker updateImageBox:self.imgBox];
}

#pragma mark - JS bridge

- (void)userContentController:(WKUserContentController *)userContentController
      didReceiveScriptMessage:(WKScriptMessage *)message {
    if (![message.name isEqualToString:@"botb"]) return;
    NSDictionary *body = message.body;
    if (![body isKindOfClass:[NSDictionary class]]) return;
    NSString *type = body[@"type"];
    if (![type isKindOfClass:[NSString class]]) return;

    NSNumber *x = body[@"x"], *y = body[@"y"], *w = body[@"w"], *h = body[@"h"];
    if (![type isEqualToString:@"imgtick"] && (!x || !y || !w || !h)) return;

    CGRect box = CGRectIsEmpty(self.imgBox) ? CGRectZero : self.imgBox;
    if (x && y && w && h) {
        box = CGRectMake(x.doubleValue, y.doubleValue, w.doubleValue, h.doubleValue);
    }
    if (CGRectIsEmpty(box)) return;

    if ([type isEqualToString:@"imgmeta"]) {
        [self handleImageMetaSrc:body[@"src"]
                              nw:[body[@"nw"] doubleValue]
                              nh:[body[@"nh"] doubleValue]
                             box:box];
    } else if ([type isEqualToString:@"imgbox"]) {
        self.imgBox = box;
        NSNumber *nw = body[@"nw"], *nh = body[@"nh"];
        if (nw && nh && nw.doubleValue > 0 && nh.doubleValue > 0) {
            self.naturalSize = CGSizeMake(nw.doubleValue, nh.doubleValue);
        }
        NSString *src = body[@"src"];
        if (src.length > 0 && ![src isEqualToString:self.imageSrc]) {
            self.imageSrc = src;
            [self handleImageMetaSrc:src nw:self.naturalSize.width nh:self.naturalSize.height box:box];
        } else {
            [self syncMarkerMapping];
        }
    }
    // imgtick: mapping still valid — nothing to do (marker already placed).
}

#pragma mark - ResultHudDelegate

- (void)hudDidRequestRerun {
    // Re-runs the AUTOMATIC pipeline on the current image. This is not a
    // manual positioning control; coordinates always come from the engine.
    [self startAnalysis];
}

@end
