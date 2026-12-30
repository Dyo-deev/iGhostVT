//
//  ImageAcquisition.h
//  BOTBTweak V3
//
//  Legitimate image acquisition. Priority order:
//
//   1. Direct download of the image URL reported by the page (the same
//      public asset any browser loads). Preserves NATURAL resolution.
//   2. WKWebView snapshot of the image element's rect (works for SVG /
//      data: URIs / cross-origin pixels the app cannot fetch directly).
//
//  Nothing here bypasses authentication or access controls: it reads what
//  the page already renders for the user.
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

@class WKWebView;

NS_ASSUME_NONNULL_BEGIN

@interface AcquiredImage : NSObject
@property (nonatomic, strong) UIImage *image;   // full-res decoded image
@property (nonatomic, assign) CGSize naturalSize; // page-reported natural size (may be 0)
@property (nonatomic, copy)   NSString *method; // "url" | "snapshot" | "cache"
@end

typedef void (^ImageAcquireBlock)(AcquiredImage * _Nullable result);

@interface ImageAcquisition : NSObject

+ (instancetype)shared;

/// Fetch the competition image.
/// @param urlString  page-reported src (may be relative — resolved by caller).
/// @param webview    web view for the snapshot fallback.
/// @param rectInView element rect in the web view's coordinate space.
/// @param done       called on a background queue; nil result on failure.
- (void)acquireWithURLString:(nullable NSString *)urlString
                     webview:(nullable WKWebView *)webview
                 elementRect:(CGRect)rectInView
                          done:(ImageAcquireBlock)done;

/// Convert UIImage -> RGBA8888 bytes (top-left origin, premultiplied-off).
/// Caller frees with free(). Returns NULL on failure.
+ (uint8_t *)rgbaBytesFromImage:(UIImage *)image
                          width:(int *)outW
                         height:(int *)outH;

@end

NS_ASSUME_NONNULL_END
