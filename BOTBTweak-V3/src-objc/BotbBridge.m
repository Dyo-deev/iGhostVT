//
//  BotbBridge.m
//  BOTBTweak V3
//
//  Dylib mode: the full bridge script (BotbBridge.js) is embedded into the
//  binary by tools/embed_js.py, so one BotbTweak.dylib is fully self-contained
//  and does not need any resource file inside the host bundle.
//

#import "BotbBridge.h"
#import "BotbBridgeJS.h"   // generated at build time from BotbBridge.js

/* Minimal fallback: locate the game image, report box + natural size, keep
 * fresh. This is only used if the embedded script is somehow empty. */
static NSString * const BotbBridgeFallbackJS =
@"(function(){if(window.__botbV3){return;}window.__botbV3=true;"
@"function f(){return document.querySelector('#botbSpotImage img')||document.querySelector('#botbSpotImage svg')||document.querySelector('#botbSpotImage')||document.querySelector('img[src*=\"spot\"]');}"
@"function s(){try{var e=f();if(!e)return;var r=e.getBoundingClientRect();if(r.width<=2)return;var w=e.naturalWidth||0,h=e.naturalHeight||0;"
@"if(e.viewBox&&e.viewBox.baseVal&&e.viewBox.baseVal.width){w=e.viewBox.baseVal.width;h=e.viewBox.baseVal.height;}"
@"window.webkit.messageHandlers.botb.postMessage({type:'imgmeta',src:(e.currentSrc||e.src||''),nw:w,nh:h,x:r.left,y:r.top,width:r.width,height:r.height});}catch(err){}}"
@"window.addEventListener('load',function(){setTimeout(s,300);});"
@"window.addEventListener('resize',function(){setTimeout(s,150);});"
@"setInterval(s,1500);})();";

NSString *BotbBridgeLoadJS(void) {
    /* 1. Embedded copy (always present in the dylib). */
    if (kBotbBridgeEmbeddedJS.length > 0) {
        return kBotbBridgeEmbeddedJS;
    }
    /* 2. Optional resource in the host bundle. */
    NSString *path = [[NSBundle mainBundle] pathForResource:@"BotbBridge" ofType:@"js"];
    if (path) {
        NSError *err = nil;
        NSString *js = [NSString stringWithContentsOfFile:path
                                                 encoding:NSUTF8StringEncoding
                                                    error:&err];
        if (js.length > 0 && !err) return js;
    }
    /* 3. Compact built-in fallback. */
    return BotbBridgeFallbackJS;
}
