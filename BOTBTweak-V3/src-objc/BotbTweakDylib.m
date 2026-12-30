//
//  BotbTweakDylib.m
//  BOTBTweak V3 — standalone unsigned iOS ARM64 dylib
//
//  Entry point for the injected dynamic library. There is NO dependency on
//  CydiaSubstrate / ellekit / substrate.h / Theos. The constructor below is
//  run by dyld when the dylib is loaded via @executable_path, and it only
//  schedules work on the main queue — it never touches UIKit at load time
//  and never requires any target-app class or symbol to exist.
//
//  When the host app is running, a private overlay window is created with
//  BotbViewController as its root. If UIKit is not available (or no window
//  scene can be found), the dylib stays completely passive: it logs and
//  returns without crashing.
//

#import <UIKit/UIKit.h>
#import "BotbViewController.h"

static UIWindow *gBotbOverlayWindow = nil;
static BotbViewController *gBotbOverlayController = nil;
static id gBotbLaunchObserver = nil;
static BOOL gBotbInstalled = NO;
static NSInteger gBotbAttempts = 0;

static void BotbScheduleAttempt(void);

/* Pick the active window scene (iOS 13+). Returns nil on older systems. */
static UIWindowScene *BotbPickWindowScene(UIApplication *app) {
    if (@available(iOS 13.0, *)) {
        if (!app) return nil;
        UIWindowScene *fallback = nil;
        for (UIScene *scene in app.connectedScenes) {
            if (![scene isKindOfClass:[UIWindowScene class]]) continue;
            UIWindowScene *ws = (UIWindowScene *)scene;
            if (ws.activationState == UISceneActivationStateForegroundActive) {
                return ws;
            }
            if (!fallback) fallback = ws;
        }
        return fallback;
    }
    return nil;
}

/* Create the overlay window and show the V3 engine UI. Main thread only. */
static void BotbInstallOverlay(void) {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            BotbInstallOverlay();
        });
        return;
    }
    if (gBotbInstalled) return;

    /* Guard: UIKit must be present and the app must exist. */
    if (NSClassFromString(@"UIApplication") == nil) return;
    UIApplication *app = nil;
    @try {
        app = [UIApplication sharedApplication];
    } @catch (NSException *ex) {
        (void)ex;
        app = nil;
    }
    if (!app) return;

    UIWindow *window = nil;
    if (@available(iOS 13.0, *)) {
        UIWindowScene *scene = BotbPickWindowScene(app);
        if (scene) {
            @try {
                window = [[UIWindow alloc] initWithWindowScene:scene];
            } @catch (NSException *ex) {
                (void)ex;
                window = nil;
            }
        }
    }
    if (!window) {
        UIScreen *screen = nil;
        @try {
            screen = [UIScreen mainScreen];
        } @catch (NSException *ex) {
            (void)ex;
            screen = nil;
        }
        if (!screen) return;
        window = [[UIWindow alloc] initWithFrame:screen.bounds];
    }
    if (!window) return;

    BotbViewController *vc = nil;
    @try {
        vc = [[BotbViewController alloc] init];
    } @catch (NSException *ex) {
        (void)ex;
        vc = nil;
    }
    if (!vc) return;

    window.windowLevel = UIWindowLevelNormal + 5.0;
    window.backgroundColor = [UIColor systemBackgroundColor];
    window.rootViewController = vc;
    window.hidden = NO;
    [window makeKeyAndVisible];

    gBotbOverlayWindow = window;
    gBotbOverlayController = vc;
    gBotbInstalled = YES;
    NSLog(@"[BotbTweak] V3 overlay installed");
}

/* Retry a few times: the scene or key window may not exist immediately at
 * launch (or when the dylib is loaded late). Gives up silently after ~20s. */
static void BotbScheduleAttempt(void) {
    if (gBotbInstalled) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        BotbInstallOverlay();
        if (!gBotbInstalled && gBotbAttempts < 30) {
            gBotbAttempts += 1;
            BotbScheduleAttempt();
        }
    });
}

/* Required entry point: runs when dyld loads the dylib. Stays minimal and
 * safe — only schedules main-queue work, no UIKit calls, no target symbols. */
__attribute__((constructor))
static void BotbTweakInit(void) {
    @autoreleasepool {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (gBotbLaunchObserver == nil) {
                NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
                if (nc) {
                    gBotbLaunchObserver =
                        [nc addObserverForName:UIApplicationDidFinishLaunchingNotification
                                        object:nil
                                         queue:[NSOperationQueue mainQueue]
                                    usingBlock:^(NSNotification *note) {
                                        (void)note;
                                        BotbScheduleAttempt();
                                    }];
                }
            }
            /* Works both for normal injection (constructor runs before the
             * app finishes launching) and late loading (app already running). */
            BotbScheduleAttempt();
        });
    }
}
