// SPDX-License-Identifier: GPL-3.0-or-later

#import "UP366WebView.h"
#import "UP366Config.h"
#import "UP366Log.h"
#import "UP366Proxy.h"
#import "UP366Swizzle.h"
#import "UP366Trust.h"
#import <WebKit/WebKit.h>
#import <Network/Network.h>

static NSHashTable<WKWebView *> *gWebViews;
static NSHashTable<WKWebsiteDataStore *> *gDataStores;
static NSRecursiveLock *gLock;
static BOOL gProxyEnabled;
static NSString *gHost = @"";
static NSInteger gPort;
static BOOL gDebugEnabled;
static NSUInteger gPreparedCount;

static IMP gOrigInitWithFrame;
static IMP gOrigInitWithCoder;
static IMP gOrigSetNavigationDelegate;
static IMP gOrigSetWebsiteDataStore;
static IMP gOrigDefaultDataStore;
static IMP gOrigNonPersistentDataStore;
static IMP gOrigDataStoreForIdentifier;

@interface UP366WebView ()
+ (void)prepareWebView:(WKWebView *)webView;
@end

static void UP366PrepareWebViewState(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        gWebViews = [NSHashTable weakObjectsHashTable];
        gDataStores = [NSHashTable weakObjectsHashTable];
        gLock = [NSRecursiveLock new];
    });
}

static BOOL UP366WebViewProxySupported(void) {
    if (@available(iOS 17.0, *)) return YES;
    return NO;
}

static void UP366RememberDataStore(WKWebsiteDataStore *store) {
    if (store == nil) return;
    UP366PrepareWebViewState();
    [gLock lock];
    [gDataStores addObject:store];
    [gLock unlock];
}

static void UP366ApplyProxyToDataStore(WKWebsiteDataStore *store, BOOL enabled, NSArray *configs) {
    if (store == nil || !UP366WebViewProxySupported()) return;
    if (@available(iOS 17.0, *)) {
        if (![store respondsToSelector:@selector(setProxyConfigurations:)]) return;
        @try {
            store.proxyConfigurations = enabled ? (NSArray<nw_proxy_config_t> *)configs : nil;
        } @catch (NSException *exception) {
            UP366LogEvent(@"webview_proxy_set", @{
                @"status": @"failed",
                @"error": exception.reason ?: exception.name ?: @"exception"
            });
        }
    }
}

static void UP366ApplyProxyEverywhere(void) {
    UP366PrepareWebViewState();
    NSArray *configs = gProxyEnabled ? [UP366Proxy proxyConfigurations] : nil;
    [gLock lock];
    NSArray<WKWebsiteDataStore *> *stores = gDataStores.allObjects;
    NSArray<WKWebView *> *views = gWebViews.allObjects;
    [gLock unlock];
    for (WKWebsiteDataStore *store in stores) {
        UP366ApplyProxyToDataStore(store, gProxyEnabled, configs);
    }
    for (WKWebView *view in views) {
        UP366ApplyProxyToDataStore(view.configuration.websiteDataStore, gProxyEnabled, configs);
    }
}

static void UP366ApplyDebugToWebView(WKWebView *webView) {
    if (webView == nil) return;
    if (@available(iOS 16.4, *)) {
        if ([webView respondsToSelector:@selector(setInspectable:)]) {
            webView.inspectable = gDebugEnabled;
        }
    }
    // Older systems only expose the private switch.  It is a no-op when WebKit removed it.
    SEL remote = NSSelectorFromString(@"_setAllowsRemoteInspection:");
    if ([webView respondsToSelector:remote]) {
        IMP imp = [webView methodForSelector:remote];
        if (imp) ((void (*)(id, SEL, BOOL))imp)(webView, remote, gDebugEnabled);
    }
    WKPreferences *preferences = webView.configuration.preferences;
    SEL developer = NSSelectorFromString(@"_setDeveloperExtrasEnabled:");
    if ([preferences respondsToSelector:developer]) {
        IMP imp = [preferences methodForSelector:developer];
        if (imp) ((void (*)(id, SEL, BOOL))imp)(preferences, developer, gDebugEnabled);
    }
}

@implementation UP366WebView

+ (void)install {
    UP366PrepareWebViewState();
    gDebugEnabled = [UP366Config webviewDebugEnabled];

    UP366SwizzleInstance([WKWebView class],
                         @selector(initWithFrame:configuration:),
                         (IMP)UP366WKInitWithFrame, &gOrigInitWithFrame);
    UP366SwizzleInstance([WKWebView class],
                         @selector(initWithCoder:),
                         (IMP)UP366WKInitWithCoder, &gOrigInitWithCoder);
    UP366SwizzleInstance([WKWebView class],
                         @selector(setNavigationDelegate:),
                         (IMP)UP366WKSetNavigationDelegate, &gOrigSetNavigationDelegate);
    UP366SwizzleInstance([WKWebViewConfiguration class],
                         @selector(setWebsiteDataStore:),
                         (IMP)UP366WKSetWebsiteDataStore, &gOrigSetWebsiteDataStore);

    UP366SwizzleClass([WKWebsiteDataStore class],
                      @selector(defaultDataStore),
                      (IMP)UP366WKDefaultDataStore, &gOrigDefaultDataStore);
    UP366SwizzleClass([WKWebsiteDataStore class],
                      @selector(nonPersistentDataStore),
                      (IMP)UP366WKNonPersistentDataStore, &gOrigNonPersistentDataStore);
    if ([WKWebsiteDataStore respondsToSelector:@selector(dataStoreForIdentifier:)]) {
        UP366SwizzleClass([WKWebsiteDataStore class],
                          @selector(dataStoreForIdentifier:),
                          (IMP)UP366WKDataStoreForIdentifier, &gOrigDataStoreForIdentifier);
    }

    UP366LogEvent(@"webview_hook", @{
        @"hook": @"WKWebView",
        @"proxy": UP366WebViewProxySupported() ? @"website_data_store" : @"unsupported_os",
        @"debug": gDebugEnabled ? @"on" : @"off"
    });
}

+ (void)applyProxyEnabled:(BOOL)enabled host:(NSString *)host port:(NSInteger)port {
    UP366PrepareWebViewState();
    BOOL valid = host.length > 0 && port > 0 && port <= 65535;
    BOOL on = enabled && valid;
    [gLock lock];
    gProxyEnabled = on;
    gHost = valid ? host : @"";
    gPort = valid ? port : 0;
    [gLock unlock];

    dispatch_async(dispatch_get_main_queue(), ^{
        UP366ApplyProxyEverywhere();
        UP366LogEvent(@"webview_proxy_applied", @{
            @"status": on ? @"on" : @"off",
            @"host": valid ? host : @"",
            @"port": [NSString stringWithFormat:@"%ld", (long)(valid ? port : 0)],
            @"supported": UP366WebViewProxySupported() ? @"true" : @"false"
        });
    });
}

+ (void)setDebugEnabled:(BOOL)enabled {
    [UP366Config setWebviewDebugEnabled:enabled];
    UP366PrepareWebViewState();
    [gLock lock];
    gDebugEnabled = enabled;
    [gLock unlock];
    dispatch_async(dispatch_get_main_queue(), ^{
        [self refreshAll];
        UP366LogEvent(@"webview_debug_applied", @{
            @"status": enabled ? @"on" : @"off"
        });
    });
}

+ (void)refreshAll {
    UP366PrepareWebViewState();
    [gLock lock];
    NSArray<WKWebView *> *views = gWebViews.allObjects;
    [gLock unlock];
    for (WKWebView *view in views) {
        UP366ApplyDebugToWebView(view);
        if ([UP366Trust isEnabled]) [UP366Trust ensureWKDelegateForWebView:view];
    }
    if (UP366WebViewProxySupported()) UP366ApplyProxyEverywhere();
}

+ (NSString *)proxyStatusText {
    if (!UP366WebViewProxySupported()) return @"不可用：WebView 代理需要 iOS 17 或更高版本";
    UP366PrepareWebViewState();
    [gLock lock];
    BOOL enabled = gProxyEnabled;
    NSString *host = gHost;
    NSInteger port = gPort;
    [gLock unlock];
    if (!enabled) return @"未启用";
    return [NSString stringWithFormat:@"已下发 %@:%ld（WKWebsiteDataStore）", host, (long)port];
}

+ (NSString *)debugStatusText {
    UP366PrepareWebViewState();
    [gLock lock];
    BOOL enabled = gDebugEnabled;
    [gLock unlock];
    if (!enabled) return @"未开启";
    if (@available(iOS 16.4, *)) {
        return @"已开启：Safari → 开发 → 设备 → 网页检查器";
    }
    return @"已开启（旧系统私有开关）：Safari → 开发 → 设备";
}

+ (NSString *)debugHint {
    return @"1. 必须使用开发签名安装（描述文件含 get-task-allow），App Store 签名无法附加检查器；\n"
           @"2. iPhone 解锁并信任这台 Mac；\n"
           @"3. Mac 上 Safari → 设置 → 高级 → 勾选「显示网页开发者功能」；\n"
           @"4. Safari 菜单「开发」→ 选择设备 → 选择天学网页面。\n"
           @"iOS 16.4 及以上使用官方 inspectable，旧系统尝试私有开关。";
}

// ------------------------------------------------------------------ WKWebView hooks

static id UP366WKInitWithFrame(id self, SEL _cmd, CGRect frame, WKWebViewConfiguration *configuration) {
    id result = gOrigInitWithFrame
        ? ((id (*)(id, SEL, CGRect, WKWebViewConfiguration *))gOrigInitWithFrame)
              (self, _cmd, frame, configuration)
        : nil;
    if (result) [UP366WebView prepareWebView:result];
    return result;
}

static id UP366WKInitWithCoder(id self, SEL _cmd, NSCoder *coder) {
    id result = gOrigInitWithCoder
        ? ((id (*)(id, SEL, NSCoder *))gOrigInitWithCoder)(self, _cmd, coder)
        : nil;
    if (result) [UP366WebView prepareWebView:result];
    return result;
}

static void UP366WKSetNavigationDelegate(id self, SEL _cmd, id<WKNavigationDelegate> delegate) {
    if (delegate != nil) [UP366Trust hookWKDelegateClass:[delegate class]];
    if (gOrigSetNavigationDelegate) {
        ((void (*)(id, SEL, id<WKNavigationDelegate>))gOrigSetNavigationDelegate)
            (self, _cmd, delegate);
    }
    if ([UP366Trust isEnabled]) [UP366Trust ensureWKDelegateForWebView:self];
}

static void UP366WKSetWebsiteDataStore(id self, SEL _cmd, WKWebsiteDataStore *store) {
    if (gOrigSetWebsiteDataStore) {
        ((void (*)(id, SEL, WKWebsiteDataStore *))gOrigSetWebsiteDataStore)(self, _cmd, store);
    }
    if (store != nil) {
        UP366RememberDataStore(store);
        UP366PrepareWebViewState();
        [gLock lock];
        BOOL enabled = gProxyEnabled;
        [gLock unlock];
        if (enabled) {
            UP366ApplyProxyToDataStore(store, YES, [UP366Proxy proxyConfigurations]);
        }
    }
}

// ------------------------------------------------------------------ WKWebsiteDataStore hooks

static WKWebsiteDataStore *UP366WKDefaultDataStore(id self, SEL _cmd) {
    WKWebsiteDataStore *store = gOrigDefaultDataStore
        ? ((WKWebsiteDataStore *(*)(id, SEL))gOrigDefaultDataStore)(self, _cmd)
        : nil;
    UP366RememberDataStore(store);
    UP366PrepareWebViewState();
    [gLock lock];
    BOOL enabled = gProxyEnabled;
    [gLock unlock];
    if (enabled) UP366ApplyProxyToDataStore(store, YES, [UP366Proxy proxyConfigurations]);
    return store;
}

static WKWebsiteDataStore *UP366WKNonPersistentDataStore(id self, SEL _cmd) {
    WKWebsiteDataStore *store = gOrigNonPersistentDataStore
        ? ((WKWebsiteDataStore *(*)(id, SEL))gOrigNonPersistentDataStore)(self, _cmd)
        : nil;
    UP366RememberDataStore(store);
    UP366PrepareWebViewState();
    [gLock lock];
    BOOL enabled = gProxyEnabled;
    [gLock unlock];
    if (enabled) UP366ApplyProxyToDataStore(store, YES, [UP366Proxy proxyConfigurations]);
    return store;
}

static WKWebsiteDataStore *UP366WKDataStoreForIdentifier(id self, SEL _cmd, NSUUID *identifier) {
    WKWebsiteDataStore *store = gOrigDataStoreForIdentifier
        ? ((WKWebsiteDataStore *(*)(id, SEL, NSUUID *))gOrigDataStoreForIdentifier)
              (self, _cmd, identifier)
        : nil;
    UP366RememberDataStore(store);
    UP366PrepareWebViewState();
    [gLock lock];
    BOOL enabled = gProxyEnabled;
    [gLock unlock];
    if (enabled) UP366ApplyProxyToDataStore(store, YES, [UP366Proxy proxyConfigurations]);
    return store;
}

// ------------------------------------------------------------------ internal

+ (void)prepareWebView:(WKWebView *)webView {
    if (webView == nil) return;
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self prepareWebView:webView];
        });
        return;
    }
    UP366PrepareWebViewState();
    [gLock lock];
    [gWebViews addObject:webView];
    NSUInteger count = ++gPreparedCount;
    BOOL enabled = gProxyEnabled;
    BOOL debug = gDebugEnabled;
    [gLock unlock];

    UP366ApplyDebugToWebView(webView);
    WKWebsiteDataStore *store = webView.configuration.websiteDataStore;
    if (store != nil) {
        UP366RememberDataStore(store);
        if (enabled) UP366ApplyProxyToDataStore(store, YES, [UP366Proxy proxyConfigurations]);
    }
    if ([UP366Trust isEnabled]) [UP366Trust ensureWKDelegateForWebView:webView];
    if (count <= 20) {
        UP366LogEvent(@"webview_created", @{
            @"index": [NSString stringWithFormat:@"%lu", (unsigned long)count],
            @"debug": debug ? @"on" : @"off",
            @"proxy": enabled ? @"on" : @"off"
        });
    }
}

@end
