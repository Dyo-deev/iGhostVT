//
//  BotbBridge.h
//  BOTBTweak V3
//

#import <Foundation/Foundation.h>

/// Returns the injected bridge JavaScript. Loads BotbBridge.js from the
/// app bundle; falls back to a compact built-in reporter if the resource
/// is missing (packaging safety net).
NSString *BotbBridgeLoadJS(void);
