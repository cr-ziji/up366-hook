// SPDX-License-Identifier: GPL-3.0-or-later

#import <Foundation/Foundation.h>

// Keys are intentionally prefixed and live in the target app's own NSUserDefaults.
// No App Group, no shared container, no cross-process surface.
extern NSString *const UP366KeyLogFile;
extern NSString *const UP366KeyProxyEnabled;
extern NSString *const UP366KeyProxyHost;
extern NSString *const UP366KeyProxyPort;
extern NSString *const UP366KeyTrustAllCerts;
extern NSString *const UP366KeyNoNetworkTimeout;
extern NSString *const UP366KeyWebViewDebugEnabled;
extern NSString *const UP366KeyFloatX;
extern NSString *const UP366KeyFloatY;

@interface UP366Config : NSObject

+ (BOOL)enabledForKey:(NSString *)key;
+ (void)setEnabled:(BOOL)value forKey:(NSString *)key;
+ (BOOL)defaultValueForKey:(NSString *)key;

+ (BOOL)proxyEnabled;
+ (void)setProxyEnabled:(BOOL)value;
+ (NSString *)proxyHost;
+ (void)setProxyHost:(NSString *)value;
+ (NSInteger)proxyPort;
+ (void)setProxyPort:(NSInteger)value;

+ (BOOL)trustAllCerts;
+ (void)setTrustAllCerts:(BOOL)value;

+ (BOOL)noNetworkTimeout;
+ (void)setNoNetworkTimeout:(BOOL)value;

+ (BOOL)webviewDebugEnabled;
+ (void)setWebviewDebugEnabled:(BOOL)value;

+ (BOOL)logFile;
+ (void)setLogFile:(BOOL)value;

+ (CGFloat)floatX:(CGFloat)fallback;
+ (CGFloat)floatY:(CGFloat)fallback;
+ (void)setFloatX:(CGFloat)x y:(CGFloat)y;

@end
