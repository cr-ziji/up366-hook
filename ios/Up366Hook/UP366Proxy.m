// SPDX-License-Identifier: GPL-3.0-or-later

#import "UP366Proxy.h"
#import "UP366Config.h"
#import "UP366Log.h"
#import "UP366Swizzle.h"
#import "UP366Timeout.h"
#import "UP366Trust.h"

// NSURLSessionConfiguration.proxyConfigurations is a Network.framework category
// (iOS 17+) that is not part of the <Network/Network.h> umbrella header.
#if __has_include(<Network/NSURLSession+Network.h>)
#import <Network/NSURLSession+Network.h>
#endif

static BOOL gEnabled;
static NSString *gHost = @"";
static NSInteger gPort;

static IMP gOrigDefaultConfiguration;
static IMP gOrigEphemeralConfiguration;
static IMP gOrigBackgroundConfiguration;
static IMP gOrigSessionWithConfiguration;
static IMP gOrigSessionWithConfigurationDelegate;
static IMP gOrigSessionInit;

// Forward declarations: the replacement implementations are defined below the
// @implementation block, but their addresses are taken inside it.
static NSURLSessionConfiguration *UP366DefaultConfiguration(id self, SEL _cmd);
static NSURLSessionConfiguration *UP366EphemeralConfiguration(id self, SEL _cmd);
static NSURLSessionConfiguration *UP366BackgroundConfiguration(id self, SEL _cmd,
                                                               NSString *identifier);
static NSURLSession *UP366SessionWithConfiguration(id self, SEL _cmd,
                                                   NSURLSessionConfiguration *configuration);
static NSURLSession *UP366SessionWithConfigurationDelegate(id self, SEL _cmd,
                                                           NSURLSessionConfiguration *configuration,
                                                           id<NSURLSessionDelegate> delegate,
                                                           NSOperationQueue *queue);
static NSURLSession *UP366SessionInit(id self, SEL _cmd,
                                      NSURLSessionConfiguration *configuration,
                                      id<NSURLSessionDelegate> delegate,
                                      NSOperationQueue *queue);
static NSDictionary *UP366ConnectionProxyGetter(id self, SEL _cmd);
static void UP366ConnectionProxySetter(id self, SEL _cmd, NSDictionary *value);
static NSArray *UP366ProxyConfigurationsGetter(id self, SEL _cmd);
static void UP366ProxyConfigurationsSetter(id self, SEL _cmd, NSArray *value);

@implementation UP366Proxy

+ (void)install {
    @try {
        UP366SwizzleClass([NSURLSessionConfiguration class],
                          @selector(defaultSessionConfiguration),
                          (IMP)UP366DefaultConfiguration, &gOrigDefaultConfiguration);
        UP366SwizzleClass([NSURLSessionConfiguration class],
                          @selector(ephemeralSessionConfiguration),
                          (IMP)UP366EphemeralConfiguration, &gOrigEphemeralConfiguration);
        UP366SwizzleClass([NSURLSessionConfiguration class],
                          @selector(backgroundSessionConfigurationWithIdentifier:),
                          (IMP)UP366BackgroundConfiguration, &gOrigBackgroundConfiguration);
        UP366SwizzleClass([NSURLSession class],
                          @selector(sessionWithConfiguration:),
                          (IMP)UP366SessionWithConfiguration, &gOrigSessionWithConfiguration);
        UP366SwizzleClass([NSURLSession class],
                          @selector(sessionWithConfiguration:delegate:delegateQueue:),
                          (IMP)UP366SessionWithConfigurationDelegate,
                          &gOrigSessionWithConfigurationDelegate);
        UP366SwizzleInstance([NSURLSession class],
                             @selector(initWithConfiguration:delegate:delegateQueue:),
                             (IMP)UP366SessionInit, &gOrigSessionInit);
        [self hookConfigurationClass:[NSURLSessionConfiguration class]];

        // The concrete configuration class is a class cluster; hook its own overrides too.
        NSURLSessionConfiguration *sample = [NSURLSessionConfiguration defaultSessionConfiguration];
        if (sample != nil) [self hookConfigurationClass:[sample class]];

        UP366LogEvent(@"proxy_hook", @{@"hook": @"NSURLSession/NSURLConnection"});
    } @catch (NSException *exception) {
        UP366LogEvent(@"proxy_install_failed", @{
            @"error": exception.reason ?: exception.name ?: @"exception"
        });
    }
}

+ (void)applyEnabled:(BOOL)enabled host:(NSString *)host port:(NSInteger)port {
    BOOL valid = host.length > 0 && port > 0 && port <= 65535;
    BOOL on = enabled && valid;
    NSString *safeHost = valid ? host : @"";
    NSInteger safePort = valid ? port : 0;
    @synchronized (self) {
        gEnabled = on;
        gHost = safeHost ?: @"";
        gPort = safePort;
    }
    UP366LogEvent(@"proxy_applied", @{
        @"status": on ? @"on" : @"off",
        @"host": gHost,
        @"port": [NSString stringWithFormat:@"%ld", (long)gPort],
        @"stack": @"urlsession,cfnetwork",
        @"webview": @"see webview_proxy"
    });
}

+ (BOOL)isEnabled {
    @synchronized (self) {
        return gEnabled && gHost.length > 0 && gPort > 0 && gPort <= 65535;
    }
}

+ (NSString *)host {
    @synchronized (self) {
        return gHost ?: @"";
    }
}

+ (NSInteger)port {
    @synchronized (self) {
        return gPort;
    }
}

+ (NSDictionary *)connectionProxyDictionary {
    if (![self isEnabled]) return nil;
    NSString *host = [self host];
    NSNumber *port = @([self port]);
    return @{
        @"HTTPEnable": @YES,
        @"HTTPProxy": host,
        @"HTTPPort": port,
        @"HTTPSEnable": @YES,
        @"HTTPSProxy": host,
        @"HTTPSPort": port,
        @"ExceptionsList": @[@"localhost", @"127.0.0.1", @"::1"],
        @"ExcludeSimpleHostnames": @YES
    };
}

+ (NSArray *)proxyConfigurations {
    if (![self isEnabled]) return nil;
    if (@available(iOS 17.0, *)) {
        NSString *host = [self host];
        NSString *port = [NSString stringWithFormat:@"%ld", (long)[self port]];
        nw_endpoint_t endpoint = nw_endpoint_create_host(host.UTF8String, port.UTF8String);
        if (endpoint == nil) return nil;
        nw_proxy_config_t config = nw_proxy_config_create_http_connect(endpoint, NULL);
        if (config == nil) return nil;
        nw_proxy_config_set_failover_allowed(config, false);
        return @[config];
    }
    return nil;
}

+ (void)applyToConfiguration:(NSURLSessionConfiguration *)configuration {
    if (configuration == nil || ![self isEnabled]) return;
    @try {
        NSDictionary *dictionary = [self connectionProxyDictionary];
        if (dictionary != nil) {
            [configuration setConnectionProxyDictionary:dictionary];
        }
        if (@available(iOS 17.0, *)) {
            if ([configuration respondsToSelector:@selector(setProxyConfigurations:)]) {
                NSArray *configurations = [self proxyConfigurations];
                if (configurations != nil) {
                    [configuration setProxyConfigurations:configurations];
                }
            }
        }
    } @catch (NSException *exception) {
        UP366LogEvent(@"proxy_configuration_failed", @{
            @"error": exception.reason ?: exception.name ?: @"exception"
        });
    }
}

+ (void)hookConfigurationClass:(Class)cls {
    if (cls == Nil) return;
    UP366SwizzleInstance(cls, @selector(connectionProxyDictionary),
                         (IMP)UP366ConnectionProxyGetter, NULL);
    UP366SwizzleInstance(cls, @selector(setConnectionProxyDictionary:),
                         (IMP)UP366ConnectionProxySetter, NULL);
    if ([cls instancesRespondToSelector:NSSelectorFromString(@"proxyConfigurations")]) {
        UP366SwizzleInstance(cls, NSSelectorFromString(@"proxyConfigurations"),
                             (IMP)UP366ProxyConfigurationsGetter, NULL);
        UP366SwizzleInstance(cls, NSSelectorFromString(@"setProxyConfigurations:"),
                             (IMP)UP366ProxyConfigurationsSetter, NULL);
    }
    [UP366Timeout hookConfigurationClass:cls];
}

+ (NSString *)statusText {
    if (![self isEnabled]) return @"未启用";
    return [NSString stringWithFormat:@"已应用 %@:%ld（URLSession 新会话生效）",
            [self host], (long)[self port]];
}

@end

// ------------------------------------------------------------------ configuration hooks

static NSURLSessionConfiguration *UP366DefaultConfiguration(id self, SEL _cmd) {
    NSURLSessionConfiguration *configuration =
        gOrigDefaultConfiguration
            ? ((NSURLSessionConfiguration *(*)(id, SEL))gOrigDefaultConfiguration)(self, _cmd)
            : nil;
    [UP366Proxy hookConfigurationClass:[configuration class]];
    [UP366Proxy applyToConfiguration:configuration];
    return configuration;
}

static NSURLSessionConfiguration *UP366EphemeralConfiguration(id self, SEL _cmd) {
    NSURLSessionConfiguration *configuration =
        gOrigEphemeralConfiguration
            ? ((NSURLSessionConfiguration *(*)(id, SEL))gOrigEphemeralConfiguration)(self, _cmd)
            : nil;
    [UP366Proxy hookConfigurationClass:[configuration class]];
    [UP366Proxy applyToConfiguration:configuration];
    return configuration;
}

static NSURLSessionConfiguration *UP366BackgroundConfiguration(id self, SEL _cmd, NSString *identifier) {
    NSURLSessionConfiguration *configuration =
        gOrigBackgroundConfiguration
            ? ((NSURLSessionConfiguration *(*)(id, SEL, NSString *))gOrigBackgroundConfiguration)
                  (self, _cmd, identifier)
            : nil;
    [UP366Proxy hookConfigurationClass:[configuration class]];
    [UP366Proxy applyToConfiguration:configuration];
    return configuration;
}

static NSURLSession *UP366SessionWithConfiguration(id self, SEL _cmd, NSURLSessionConfiguration *configuration) {
    [UP366Proxy hookConfigurationClass:[configuration class]];
    [UP366Proxy applyToConfiguration:configuration];
    return gOrigSessionWithConfiguration
        ? ((NSURLSession *(*)(id, SEL, NSURLSessionConfiguration *))gOrigSessionWithConfiguration)
              (self, _cmd, configuration)
        : nil;
}

static NSURLSession *UP366SessionWithConfigurationDelegate(id self, SEL _cmd,
                                                           NSURLSessionConfiguration *configuration,
                                                           id<NSURLSessionDelegate> delegate,
                                                           NSOperationQueue *queue) {
    [UP366Proxy hookConfigurationClass:[configuration class]];
    [UP366Proxy applyToConfiguration:configuration];
    if (delegate != nil) [UP366Trust hookSessionDelegateClass:[delegate class]];
    return gOrigSessionWithConfigurationDelegate
        ? ((NSURLSession *(*)(id, SEL, NSURLSessionConfiguration *, id, NSOperationQueue *))
              gOrigSessionWithConfigurationDelegate)(self, _cmd, configuration, delegate, queue)
        : nil;
}

static NSURLSession *UP366SessionInit(id self, SEL _cmd, NSURLSessionConfiguration *configuration,
                                      id<NSURLSessionDelegate> delegate, NSOperationQueue *queue) {
    [UP366Proxy hookConfigurationClass:[configuration class]];
    [UP366Proxy applyToConfiguration:configuration];
    if (delegate != nil) [UP366Trust hookSessionDelegateClass:[delegate class]];
    return gOrigSessionInit
        ? ((NSURLSession *(*)(id, SEL, NSURLSessionConfiguration *, id, NSOperationQueue *))
              gOrigSessionInit)(self, _cmd, configuration, delegate, queue)
        : nil;
}

static NSDictionary *UP366ConnectionProxyGetter(id self, SEL _cmd) {
    if ([UP366Proxy isEnabled]) return [UP366Proxy connectionProxyDictionary];
    IMP original = UP366OriginalIMPForInstanceSelector(object_getClass(self), _cmd);
    return original ? ((NSDictionary *(*)(id, SEL))original)(self, _cmd) : nil;
}

static void UP366ConnectionProxySetter(id self, SEL _cmd, NSDictionary *value) {
    if ([UP366Proxy isEnabled]) value = [UP366Proxy connectionProxyDictionary];
    IMP original = UP366OriginalIMPForInstanceSelector(object_getClass(self), _cmd);
    if (original) ((void (*)(id, SEL, NSDictionary *))original)(self, _cmd, value);
}

static NSArray *UP366ProxyConfigurationsGetter(id self, SEL _cmd) {
    if (@available(iOS 17.0, *)) {
        if ([UP366Proxy isEnabled]) return [UP366Proxy proxyConfigurations];
    }
    IMP original = UP366OriginalIMPForInstanceSelector(object_getClass(self), _cmd);
    return original ? ((NSArray *(*)(id, SEL))original)(self, _cmd) : nil;
}

static void UP366ProxyConfigurationsSetter(id self, SEL _cmd, NSArray *value) {
    if (@available(iOS 17.0, *)) {
        if ([UP366Proxy isEnabled]) value = [UP366Proxy proxyConfigurations];
    }
    IMP original = UP366OriginalIMPForInstanceSelector(object_getClass(self), _cmd);
    if (original) ((void (*)(id, SEL, NSArray *))original)(self, _cmd, value);
}
