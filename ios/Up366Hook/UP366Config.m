// SPDX-License-Identifier: GPL-3.0-or-later

#import "UP366Config.h"
#import "UP366Log.h"

NSString *const UP366KeyLogFile = @"p0_log_file";
NSString *const UP366KeyProxyEnabled = @"p0_proxy_enabled";
NSString *const UP366KeyProxyHost = @"p0_proxy_host";
NSString *const UP366KeyProxyPort = @"p0_proxy_port";
NSString *const UP366KeyTrustAllCerts = @"p0_trust_all_certs";
NSString *const UP366KeyNoNetworkTimeout = @"p0_no_network_timeout";
NSString *const UP366KeyWebViewDebugEnabled = @"p0_webview_debug_enabled";
NSString *const UP366KeyFloatX = @"p0_float_x";
NSString *const UP366KeyFloatY = @"p0_float_y";

@implementation UP366Config

+ (NSUserDefaults *)defaults {
    return [NSUserDefaults standardUserDefaults];
}

+ (BOOL)defaultValueForKey:(NSString *)key {
    // Large resource packages over a slow link should wait instead of timing out by default.
    return [key isEqualToString:UP366KeyNoNetworkTimeout];
}

+ (BOOL)enabledForKey:(NSString *)key {
    if (key.length == 0) return NO;
    id value = [[self defaults] objectForKey:key];
    if (value == nil) return [self defaultValueForKey:key];
    return [value boolValue];
}

+ (void)setEnabled:(BOOL)value forKey:(NSString *)key {
    if (key.length == 0) return;
    [[self defaults] setBool:value forKey:key];
    UP366LogEvent(@"config_updated", @{@"key": key, @"value": value ? @"true" : @"false"});
}

+ (BOOL)proxyEnabled {
    return [self enabledForKey:UP366KeyProxyEnabled];
}

+ (void)setProxyEnabled:(BOOL)value {
    [self setEnabled:value forKey:UP366KeyProxyEnabled];
}

+ (NSString *)proxyHost {
    id value = [[self defaults] objectForKey:UP366KeyProxyHost];
    return [value isKindOfClass:[NSString class]] ? value : @"";
}

+ (void)setProxyHost:(NSString *)value {
    NSString *host = [value ?: @"" stringByTrimmingCharactersInSet:
                      [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    [[self defaults] setObject:host forKey:UP366KeyProxyHost];
    UP366LogEvent(@"config_updated", @{@"key": UP366KeyProxyHost});
}

+ (NSInteger)proxyPort {
    id value = [[self defaults] objectForKey:UP366KeyProxyPort];
    return [value respondsToSelector:@selector(integerValue)] ? [value integerValue] : 0;
}

+ (void)setProxyPort:(NSInteger)value {
    [[self defaults] setInteger:value forKey:UP366KeyProxyPort];
    UP366LogEvent(@"config_updated", @{@"key": UP366KeyProxyPort});
}

+ (BOOL)trustAllCerts {
    return [self enabledForKey:UP366KeyTrustAllCerts];
}

+ (void)setTrustAllCerts:(BOOL)value {
    [self setEnabled:value forKey:UP366KeyTrustAllCerts];
}

+ (BOOL)noNetworkTimeout {
    return [self enabledForKey:UP366KeyNoNetworkTimeout];
}

+ (void)setNoNetworkTimeout:(BOOL)value {
    [self setEnabled:value forKey:UP366KeyNoNetworkTimeout];
}

+ (BOOL)webviewDebugEnabled {
    return [self enabledForKey:UP366KeyWebViewDebugEnabled];
}

+ (void)setWebviewDebugEnabled:(BOOL)value {
    [self setEnabled:value forKey:UP366KeyWebViewDebugEnabled];
}

+ (BOOL)logFile {
    return [self enabledForKey:UP366KeyLogFile];
}

+ (void)setLogFile:(BOOL)value {
    [self setEnabled:value forKey:UP366KeyLogFile];
}

+ (CGFloat)floatX:(CGFloat)fallback {
    id value = [[self defaults] objectForKey:UP366KeyFloatX];
    return value == nil ? fallback : [value doubleValue];
}

+ (CGFloat)floatY:(CGFloat)fallback {
    id value = [[self defaults] objectForKey:UP366KeyFloatY];
    return value == nil ? fallback : [value doubleValue];
}

+ (void)setFloatX:(CGFloat)x y:(CGFloat)y {
    [[self defaults] setDouble:x forKey:UP366KeyFloatX];
    [[self defaults] setDouble:y forKey:UP366KeyFloatY];
    UP366LogEvent(@"config_updated", @{@"key": @"float_position"});
}

@end
