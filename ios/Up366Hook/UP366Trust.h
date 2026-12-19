// SPDX-License-Identifier: GPL-3.0-or-later

#import <Foundation/Foundation.h>
#import <WebKit/WebKit.h>

@interface UP366Trust : NSObject

+ (void)install;
+ (BOOL)isEnabled;
+ (void)setEnabled:(BOOL)enabled;

/// Handles a server-trust challenge with the trust-all credential.  Returns NO when the
/// challenge is not a server-trust challenge or trust-all is disabled.
+ (BOOL)handleServerTrustChallenge:(NSURLAuthenticationChallenge *)challenge
                 completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition,
                                             NSURLCredential *))completionHandler;

/// NSURLConnection variant (no completion block).
+ (BOOL)handleConnectionChallenge:(NSURLAuthenticationChallenge *)challenge;

+ (void)hookSessionDelegateClass:(Class)cls;
+ (void)hookConnectionDelegateClass:(Class)cls;
+ (void)hookWKDelegateClass:(Class)cls;

/// Makes sure a WKWebView has a navigation delegate that can accept server trust.
+ (void)ensureWKDelegateForWebView:(WKWebView *)webView;

@end
