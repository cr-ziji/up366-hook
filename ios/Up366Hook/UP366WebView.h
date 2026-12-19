// SPDX-License-Identifier: GPL-3.0-or-later

#import <Foundation/Foundation.h>

/// WKWebView integration: proxy, server-trust delegate and Web Inspector.
///
/// WebKit runs its network stack in a separate process, so the NSURLSession hooks do not reach it.
/// On iOS 17+ the panel proxy is applied through `WKWebsiteDataStore.proxyConfigurations`; older
/// systems have no supported per-app WebView proxy and the panel says so instead of pretending.
@interface UP366WebView : NSObject

+ (void)install;

/// Stores the desired proxy state and pushes it to every data store created by this process.
+ (void)applyProxyEnabled:(BOOL)enabled host:(NSString *)host port:(NSInteger)port;

/// Applies the saved Web Inspector switch to existing and future web views.
+ (void)setDebugEnabled:(BOOL)enabled;

/// Re-applies the current debug/trust state to every web view created so far.
+ (void)refreshAll;

+ (NSString *)proxyStatusText;
+ (NSString *)debugStatusText;

/// Instructions for connecting Safari's Web Inspector to this app.
+ (NSString *)debugHint;

@end
