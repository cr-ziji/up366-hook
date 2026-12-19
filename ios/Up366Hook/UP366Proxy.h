// SPDX-License-Identifier: GPL-3.0-or-later

#import <Foundation/Foundation.h>
#import <Network/Network.h>

@interface UP366Proxy : NSObject

+ (void)install;
+ (void)applyEnabled:(BOOL)enabled host:(NSString *)host port:(NSInteger)port;

+ (BOOL)isEnabled;
+ (NSString *)host;
+ (NSInteger)port;

/// CFNetwork/NSURLSession connectionProxyDictionary for the panel proxy (nil when off).
+ (NSDictionary *)connectionProxyDictionary;

/// iOS 17+ Network.framework proxy configuration (used by WKWebView and URLSession).
+ (NSArray *)proxyConfigurations;

+ (void)applyToConfiguration:(NSURLSessionConfiguration *)configuration;
+ (void)hookConfigurationClass:(Class)cls;
+ (NSString *)statusText;

@end
