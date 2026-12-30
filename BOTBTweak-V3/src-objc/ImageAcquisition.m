//
//  ImageAcquisition.m
//  BOTBTweak V3
//

#import "ImageAcquisition.h"
#import <WebKit/WebKit.h>

@implementation AcquiredImage
@end

@interface ImageAcquisition ()
@property (nonatomic, strong) NSCache *cache;
@property (nonatomic, strong) dispatch_queue_t queue;
@end

@implementation ImageAcquisition

+ (instancetype)shared {
    static ImageAcquisition *shared = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        shared = [[ImageAcquisition alloc] init];
    });
    return shared;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _cache = [[NSCache alloc] init];
        _cache.countLimit = 6;          // small: competition images only
        _cache.totalCostLimit = 48 * 1024 * 1024;
        _queue = dispatch_queue_create("com.zai.botbtweak.acquire", DISPATCH_QUEUE_SERIAL);
    }
    return self;
}

- (void)acquireWithURLString:(NSString *)urlString
                     webview:(WKWebView *)webview
                 elementRect:(CGRect)rectInView
                          done:(ImageAcquireBlock)done {
    if (!done) return;

    /* --- 1. direct URL download (preserves natural resolution) --- */
    if (urlString.length > 0) {
        NSURL *url = nil;
        if ([urlString hasPrefix:@"http://"] || [urlString hasPrefix:@"https://"]) {
            url = [NSURL URLWithString:urlString];
        } else if ([urlString hasPrefix:@"data:"]) {
            url = nil; // handled via snapshot path
        } else if (webview.URL) {
            url = [NSURL URLWithString:urlString relativeToURL:webview.URL];
        }
        if (url) {
            UIImage *cached = [self.cache objectForKey:url.absoluteString];
            if (cached) {
                AcquiredImage *ai = [[AcquiredImage alloc] init];
                ai.image = cached; ai.naturalSize = cached.size; ai.method = @"cache";
                done(ai);
                return;
            }
            NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
            req.timeoutInterval = 15.0;
            // Match the site's own request context politely.
            [req setValue:@"image/avif,image/webp,image/*,*/*;q=0.8" forHTTPHeaderField:@"Accept"];
            if (webview.URL) [req setValue:webview.URL.absoluteString forHTTPHeaderField:@"Referer"];
            NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithURL:url
                                                                     completionHandler:^(NSData *data, NSURLResponse *resp, NSError *error) {
                UIImage *img = nil;
                NSInteger status = [(NSHTTPURLResponse *)resp statusCode] ?: 0;
                if (data.length > 0 && status < 400 && !error) {
                    img = [UIImage imageWithData:data];
                }
                if (img) {
                    [self.cache setObject:img forKey:url.absoluteString cost:(int)(data.length)];
                    AcquiredImage *ai = [[AcquiredImage alloc] init];
                    ai.image = img;
                    ai.naturalSize = img.size;
                    ai.method = @"url";
                    done(ai);
                } else {
                    [self snapshotFallback:webview rect:rectInView done:done
                                      note:[NSString stringWithFormat:@"url-failed(%ld)", (long)status]];
                }
            }];
            [task resume];
            return;
        }
    }

    /* --- 2. snapshot fallback --- */
    [self snapshotFallback:webview rect:rectInView done:done note:@"no-url"];
}

- (void)snapshotFallback:(WKWebView *)webview
                    rect:(CGRect)rect
                     done:(ImageAcquireBlock)done
                    note:(NSString *)note {
    if (!webview || CGRectIsEmpty(rect) || rect.size.width < 24 || rect.size.height < 24) {
        done(nil);
        return;
    }
    /* WebKit is weak-linked: no snapshot support means acquisition fails cleanly. */
    if (NSClassFromString(@"WKSnapshotConfiguration") == nil) { done(nil); return; }
    CGRect clipped = CGRectIntersection(rect, CGRectMake(0, 0, webview.bounds.size.width, webview.bounds.size.height));
    if (CGRectIsEmpty(clipped)) { done(nil); return; }

    // Capture the scroll-view content around the element rect.
    // takeSnapshot works in the web view's own coordinate space.
    WKSnapshotConfiguration *cfg = [[WKSnapshotConfiguration alloc] init];
    cfg.rect = clipped;
    dispatch_async(dispatch_get_main_queue(), ^{
        [webview takeSnapshotWithConfiguration:cfg
                             completionHandler:^(UIImage *snapshot, NSError *error) {
            if (!snapshot || error) { done(nil); return; }
            AcquiredImage *ai = [[AcquiredImage alloc] init];
            ai.image = snapshot;
            ai.naturalSize = CGSizeZero;  // unknown; analysis still works
            ai.method = [NSString stringWithFormat:@"snapshot(%@)", note];
            done(ai);
        }];
    });
}

+ (uint8_t *)rgbaBytesFromImage:(UIImage *)image
                          width:(int *)outW
                         height:(int *)outH {
    if (!image || !outW || !outH) return NULL;
    CGImageRef cg = image.CGImage;
    if (!cg) return NULL;

    int w = (int)CGImageGetWidth(cg);
    int h = (int)CGImageGetHeight(cg);
    if (w < 8 || h < 8) return NULL;

    // Cap decode size to protect memory on old devices; the vision core
    // downsamples again internally. 2048 keeps full coordinate fidelity
    // (all coordinates are normalized before leaving the core).
    const int cap = 2048;
    if (w > cap || h > cap) {
        double s = (w > h) ? (double)cap / w : (double)cap / h;
        w = (int)lround(w * s);
        h = (int)lround(h * s);
        UIGraphicsImageRendererFormat *fmt = [[UIGraphicsImageRendererFormat alloc] init];
        fmt.scale = 1.0;
        UIGraphicsImageRenderer *rend = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(w, h) format:fmt];
        image = [rend imageWithActions:^(UIGraphicsImageRendererContext *rctx) {
            [image drawInRect:CGRectMake(0, 0, w, h)];
        }];
        cg = image.CGImage;
        if (!cg) return NULL;
    }

    size_t bytesPerRow = (size_t)w * 4;
    uint8_t *buf = (uint8_t *)malloc(bytesPerRow * (size_t)h);
    if (!buf) return NULL;

    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(buf, w, h, 8, bytesPerRow, cs,
                                             kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(cs);
    if (!ctx) { free(buf); return NULL; }
    CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
    CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), cg);
    CGContextRelease(ctx);

    // CG draws bottom-up? No: CGBitmapContext is top-down in memory as we
    // allocate it, but CGContextDrawImage draws with origin at BOTTOM-left,
    // so the buffer rows end up flipped relative to the visual image.
    // Flip vertically so botb_vision's top-left convention holds.
    uint8_t *rowTmp = (uint8_t *)malloc(bytesPerRow);
    if (rowTmp) {
        for (int y = 0; y < h / 2; y++) {
            uint8_t *a = buf + (size_t)y * bytesPerRow;
            uint8_t *b = buf + (size_t)(h - 1 - y) * bytesPerRow;
            memcpy(rowTmp, a, bytesPerRow);
            memcpy(a, b, bytesPerRow);
            memcpy(b, rowTmp, bytesPerRow);
        }
        free(rowTmp);
    }

    *outW = w;
    *outH = h;
    return buf;
}

@end
