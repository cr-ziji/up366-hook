// SPDX-License-Identifier: GPL-3.0-or-later

#import "UP366Trust.h"
#import "UP366Config.h"
#import "UP366Log.h"
#import "UP366Swizzle.h"
#import <Security/Security.h>
#import <dlfcn.h>

// Full interface (not just @class) so [UP366WKAuthDelegate class] and +shared
// resolve before the @implementation is reached at the bottom of this file.
@interface UP366WKAuthDelegate : NSObject <WKNavigationDelegate>
+ (instancetype)shared;
@end

// Forward declarations for the delegate hook implementations defined below.
static void UP366SessionDidReceiveChallenge(id self, SEL _cmd, NSURLSession *session,
                                            NSURLAuthenticationChallenge *challenge,
                                            void (^completion)(NSURLSessionAuthChallengeDisposition,
                                                               NSURLCredential *));
static void UP366TaskDidReceiveChallenge(id self, SEL _cmd, NSURLSession *session,
                                         NSURLSessionTask *task,
                                         NSURLAuthenticationChallenge *challenge,
                                         void (^completion)(NSURLSessionAuthChallengeDisposition,
                                                            NSURLCredential *));
static void UP366ConnectionDidReceiveChallenge(id self, SEL _cmd, NSURLConnection *connection,
                                               NSURLAuthenticationChallenge *challenge);
static void UP366ConnectionWillSendChallenge(id self, SEL _cmd, NSURLConnection *connection,
                                             NSURLAuthenticationChallenge *challenge);
static void UP366WKDidReceiveChallenge(id self, SEL _cmd, WKWebView *webView,
                                       NSURLAuthenticationChallenge *challenge,
                                       void (^completion)(NSURLSessionAuthChallengeDisposition,
                                                          NSURLCredential *));

// ------------------------------------------------------------------ delegate bookkeeping

static NSMutableDictionary<NSString *, NSValue *> *gOriginals;
static NSRecursiveLock *gOriginalLock;

static void UP366PrepareTrust(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        gOriginals = [NSMutableDictionary dictionary];
        gOriginalLock = [NSRecursiveLock new];
    });
}

static NSString *UP366OriginalKey(Class cls, SEL sel) {
    return [NSString stringWithFormat:@"%s|%s", class_getName(cls), sel_getName(sel)];
}

static void UP366RememberOriginal(Class cls, SEL sel, IMP original, IMP replacement) {
    if (original == NULL || original == replacement) return;
    UP366PrepareTrust();
    [gOriginalLock lock];
    gOriginals[UP366OriginalKey(cls, sel)] = [NSValue valueWithPointer:original];
    [gOriginalLock unlock];
}

static IMP UP366LookupOriginal(id object, SEL sel) {
    UP366PrepareTrust();
    Class cls = object_getClass(object);
    [gOriginalLock lock];
    for (Class current = cls; current != Nil; current = class_getSuperclass(current)) {
        NSValue *value = gOriginals[UP366OriginalKey(current, sel)];
        if (value != nil) {
            [gOriginalLock unlock];
            return [value pointerValue];
        }
    }
    [gOriginalLock unlock];
    return NULL;
}

static void UP366InstallDelegateMethod(Class cls, SEL sel, IMP replacement, const char *types) {
    if (cls == Nil) return;
    IMP original = NULL;
    if (!UP366OverrideInstance(cls, sel, replacement, types, &original)) {
        UP366LogEvent(@"trust_all_hook", @{
            @"hook": [NSString stringWithFormat:@"%@.%@", NSStringFromClass(cls), NSStringFromSelector(sel)],
            @"status": @"failed"
        });
        return;
    }
    UP366RememberOriginal(cls, sel, original, replacement);
    UP366LogEvent(@"trust_all_hook", @{
        @"hook": [NSString stringWithFormat:@"%@.%@", NSStringFromClass(cls), NSStringFromSelector(sel)]
    });
}

// ------------------------------------------------------------------ public API

@implementation UP366Trust

+ (void)install {
    UP366PrepareTrust();
    UP366LogEvent(@"trust_all_hook", @{
        @"hook": @"SecTrustEvaluate*",
        @"status": @"interposed"
    });
}

+ (BOOL)isEnabled {
    return [UP366Config trustAllCerts];
}

+ (void)setEnabled:(BOOL)enabled {
    [UP366Config setTrustAllCerts:enabled];
    UP366LogEvent(@"trust_all_applied", @{
        @"mode": @"process_defaults",
        @"status": enabled ? @"ok" : @"disabled"
    });
}

+ (BOOL)handleServerTrustChallenge:(NSURLAuthenticationChallenge *)challenge
                 completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition,
                                             NSURLCredential *))completionHandler {
    if (completionHandler == nil || ![self isEnabled]) return NO;
    NSURLProtectionSpace *space = challenge.protectionSpace;
    if (![space.authenticationMethod isEqualToString:NSURLAuthenticationMethodServerTrust]) return NO;
    SecTrustRef trust = space.serverTrust;
    if (trust == NULL) return NO;
    NSURLCredential *credential = [NSURLCredential credentialForTrust:trust];
    completionHandler(NSURLSessionAuthChallengeUseCredential, credential);
    UP366LogEvent(@"trust_all_challenge", @{
        @"host": space.host ?: @"",
        @"status": @"accepted"
    });
    return YES;
}

+ (BOOL)handleConnectionChallenge:(NSURLAuthenticationChallenge *)challenge {
    if (![self isEnabled]) return NO;
    NSURLProtectionSpace *space = challenge.protectionSpace;
    if (![space.authenticationMethod isEqualToString:NSURLAuthenticationMethodServerTrust]) return NO;
    SecTrustRef trust = space.serverTrust;
    if (trust == NULL) return NO;
    id<NSURLAuthenticationChallengeSender> sender = challenge.sender;
    if (sender == nil) return NO;
    NSURLCredential *credential = [NSURLCredential credentialForTrust:trust];
    [sender useCredential:credential forAuthenticationChallenge:challenge];
    UP366LogEvent(@"trust_all_challenge", @{
        @"host": space.host ?: @"",
        @"status": @"accepted",
        @"stack": @"nsurlconnection"
    });
    return YES;
}

+ (void)hookSessionDelegateClass:(Class)cls {
    UP366InstallDelegateMethod(cls,
        @selector(URLSession:didReceiveChallenge:completionHandler:),
        (IMP)UP366SessionDidReceiveChallenge, "v@:@@@?");
    UP366InstallDelegateMethod(cls,
        @selector(URLSession:task:didReceiveChallenge:completionHandler:),
        (IMP)UP366TaskDidReceiveChallenge, "v@:@@@@?");
}

+ (void)hookConnectionDelegateClass:(Class)cls {
    UP366InstallDelegateMethod(cls,
        @selector(connection:didReceiveAuthenticationChallenge:),
        (IMP)UP366ConnectionDidReceiveChallenge, "v@:@@@");
    UP366InstallDelegateMethod(cls,
        @selector(connection:willSendRequestForAuthenticationChallenge:),
        (IMP)UP366ConnectionWillSendChallenge, "v@:@@@");
}

+ (void)hookWKDelegateClass:(Class)cls {
    if (cls == Nil || cls == [UP366WKAuthDelegate class]) return;
    UP366InstallDelegateMethod(cls,
        @selector(webView:didReceiveAuthenticationChallenge:completionHandler:),
        (IMP)UP366WKDidReceiveChallenge, "v@:@@@?");
}

+ (void)ensureWKDelegateForWebView:(WKWebView *)webView {
    if (webView == nil) return;
    id<WKNavigationDelegate> delegate = webView.navigationDelegate;
    if (delegate == nil) {
        if ([self isEnabled]) webView.navigationDelegate = [UP366WKAuthDelegate shared];
        return;
    }
    if (delegate == (id)[UP366WKAuthDelegate shared]) return;
    [self hookWKDelegateClass:[delegate class]];
}

@end

// ------------------------------------------------------------------ session delegate hooks

static void UP366SessionDidReceiveChallenge(id self, SEL _cmd, NSURLSession *session,
                                            NSURLAuthenticationChallenge *challenge,
                                            void (^completion)(NSURLSessionAuthChallengeDisposition,
                                                               NSURLCredential *)) {
    if ([UP366Trust handleServerTrustChallenge:challenge completionHandler:completion]) return;
    IMP original = UP366LookupOriginal(self, _cmd);
    if (original) {
        ((void (*)(id, SEL, NSURLSession *, NSURLAuthenticationChallenge *,
                   void (^)(NSURLSessionAuthChallengeDisposition, NSURLCredential *)))original)
            (self, _cmd, session, challenge, completion);
        return;
    }
    completion(NSURLSessionAuthChallengePerformDefaultHandling, nil);
}

static void UP366TaskDidReceiveChallenge(id self, SEL _cmd, NSURLSession *session,
                                         NSURLSessionTask *task,
                                         NSURLAuthenticationChallenge *challenge,
                                         void (^completion)(NSURLSessionAuthChallengeDisposition,
                                                            NSURLCredential *)) {
    if ([UP366Trust handleServerTrustChallenge:challenge completionHandler:completion]) return;
    IMP original = UP366LookupOriginal(self, _cmd);
    if (original) {
        ((void (*)(id, SEL, NSURLSession *, NSURLSessionTask *, NSURLAuthenticationChallenge *,
                   void (^)(NSURLSessionAuthChallengeDisposition, NSURLCredential *)))original)
            (self, _cmd, session, task, challenge, completion);
        return;
    }
    completion(NSURLSessionAuthChallengePerformDefaultHandling, nil);
}

static void UP366ConnectionDidReceiveChallenge(id self, SEL _cmd, NSURLConnection *connection,
                                               NSURLAuthenticationChallenge *challenge) {
    if ([UP366Trust handleConnectionChallenge:challenge]) return;
    IMP original = UP366LookupOriginal(self, _cmd);
    if (original) {
        ((void (*)(id, SEL, NSURLConnection *, NSURLAuthenticationChallenge *))original)
            (self, _cmd, connection, challenge);
        return;
    }
    [challenge.sender performDefaultHandlingForAuthenticationChallenge:challenge];
}

static void UP366ConnectionWillSendChallenge(id self, SEL _cmd, NSURLConnection *connection,
                                             NSURLAuthenticationChallenge *challenge) {
    if ([UP366Trust handleConnectionChallenge:challenge]) return;
    IMP original = UP366LookupOriginal(self, _cmd);
    if (original) {
        ((void (*)(id, SEL, NSURLConnection *, NSURLAuthenticationChallenge *))original)
            (self, _cmd, connection, challenge);
        return;
    }
    [challenge.sender performDefaultHandlingForAuthenticationChallenge:challenge];
}

static void UP366WKDidReceiveChallenge(id self, SEL _cmd, WKWebView *webView,
                                       NSURLAuthenticationChallenge *challenge,
                                       void (^completion)(NSURLSessionAuthChallengeDisposition,
                                                          NSURLCredential *)) {
    if ([UP366Trust handleServerTrustChallenge:challenge completionHandler:completion]) return;
    IMP original = UP366LookupOriginal(self, _cmd);
    if (original) {
        ((void (*)(id, SEL, WKWebView *, NSURLAuthenticationChallenge *,
                   void (^)(NSURLSessionAuthChallengeDisposition, NSURLCredential *)))original)
            (self, _cmd, webView, challenge, completion);
        return;
    }
    completion(NSURLSessionAuthChallengePerformDefaultHandling, nil);
}

// ------------------------------------------------------------------ WKWebView fallback delegate

@implementation UP366WKAuthDelegate

+ (instancetype)shared {
    static UP366WKAuthDelegate *delegate;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        delegate = [UP366WKAuthDelegate new];
    });
    return delegate;
}

- (void)webView:(WKWebView *)webView
    didReceiveAuthenticationChallenge:(NSURLAuthenticationChallenge *)challenge
    completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition,
                                NSURLCredential *))completionHandler {
    if ([UP366Trust handleServerTrustChallenge:challenge completionHandler:completionHandler]) return;
    completionHandler(NSURLSessionAuthChallengePerformDefaultHandling, nil);
}

@end

// ------------------------------------------------------------------ SecTrust interposition

typedef OSStatus (*UP366SecTrustEvaluateFn)(SecTrustRef, SecTrustResultType *);
typedef bool (*UP366SecTrustEvaluateWithErrorFn)(SecTrustRef, CFErrorRef *);
typedef void (^UP366SecTrustCallback)(SecTrustRef, SecTrustResultType);
typedef void (^UP366SecTrustCallbackWithError)(SecTrustRef, bool, CFErrorRef);
typedef OSStatus (*UP366SecTrustEvaluateAsyncFn)(SecTrustRef, dispatch_queue_t, UP366SecTrustCallback);
typedef OSStatus (*UP366SecTrustEvaluateAsyncWithErrorFn)(SecTrustRef, dispatch_queue_t,
                                                           UP366SecTrustCallbackWithError);
typedef OSStatus (*UP366SecTrustGetTrustResultFn)(SecTrustRef, SecTrustResultType *);

static UP366SecTrustEvaluateFn gSecTrustEvaluate;
static UP366SecTrustEvaluateWithErrorFn gSecTrustEvaluateWithError;
static UP366SecTrustEvaluateAsyncFn gSecTrustEvaluateAsync;
static UP366SecTrustEvaluateAsyncWithErrorFn gSecTrustEvaluateAsyncWithError;
static UP366SecTrustGetTrustResultFn gSecTrustGetTrustResult;

static OSStatus UP366SecTrustEvaluate(SecTrustRef trust, SecTrustResultType *result) {
    if ([UP366Trust isEnabled]) {
        if (result) *result = kSecTrustResultProceed;
        return errSecSuccess;
    }
    if (gSecTrustEvaluate == NULL) {
        gSecTrustEvaluate = (UP366SecTrustEvaluateFn)dlsym(RTLD_NEXT, "SecTrustEvaluate");
    }
    return gSecTrustEvaluate ? gSecTrustEvaluate(trust, result) : errSecSuccess;
}

static bool UP366SecTrustEvaluateWithError(SecTrustRef trust, CFErrorRef *error) {
    if ([UP366Trust isEnabled]) {
        if (error) *error = NULL;
        return true;
    }
    if (gSecTrustEvaluateWithError == NULL) {
        gSecTrustEvaluateWithError =
            (UP366SecTrustEvaluateWithErrorFn)dlsym(RTLD_NEXT, "SecTrustEvaluateWithError");
    }
    return gSecTrustEvaluateWithError ? gSecTrustEvaluateWithError(trust, error) : true;
}

static OSStatus UP366SecTrustEvaluateAsync(SecTrustRef trust, dispatch_queue_t queue,
                                           UP366SecTrustCallback callback) {
    if ([UP366Trust isEnabled]) {
        if (callback) {
            dispatch_async(queue ?: dispatch_get_main_queue(), ^{
                callback(trust, kSecTrustResultProceed);
            });
        }
        return errSecSuccess;
    }
    if (gSecTrustEvaluateAsync == NULL) {
        gSecTrustEvaluateAsync =
            (UP366SecTrustEvaluateAsyncFn)dlsym(RTLD_NEXT, "SecTrustEvaluateAsync");
    }
    return gSecTrustEvaluateAsync ? gSecTrustEvaluateAsync(trust, queue, callback) : errSecSuccess;
}

static OSStatus UP366SecTrustEvaluateAsyncWithError(SecTrustRef trust, dispatch_queue_t queue,
                                                     UP366SecTrustCallbackWithError callback) {
    if ([UP366Trust isEnabled]) {
        if (callback) {
            dispatch_async(queue ?: dispatch_get_main_queue(), ^{
                callback(trust, true, NULL);
            });
        }
        return errSecSuccess;
    }
    if (gSecTrustEvaluateAsyncWithError == NULL) {
        gSecTrustEvaluateAsyncWithError =
            (UP366SecTrustEvaluateAsyncWithErrorFn)dlsym(RTLD_NEXT, "SecTrustEvaluateAsyncWithError");
    }
    return gSecTrustEvaluateAsyncWithError
        ? gSecTrustEvaluateAsyncWithError(trust, queue, callback)
        : errSecSuccess;
}

static OSStatus UP366SecTrustGetTrustResult(SecTrustRef trust, SecTrustResultType *result) {
    if ([UP366Trust isEnabled]) {
        if (result) *result = kSecTrustResultProceed;
        return errSecSuccess;
    }
    if (gSecTrustGetTrustResult == NULL) {
        gSecTrustGetTrustResult =
            (UP366SecTrustGetTrustResultFn)dlsym(RTLD_NEXT, "SecTrustGetTrustResult");
    }
    return gSecTrustGetTrustResult ? gSecTrustGetTrustResult(trust, result) : errSecSuccess;
}

#define UP366_INTERPOSE(variable, symbol) \
    __attribute__((used)) static struct { \
        const void *replacement; \
        const void *replacee; \
    } variable __attribute__((section("__DATA,__interpose"))) = { \
        (const void *)UP366##symbol, (const void *)symbol \
    }

UP366_INTERPOSE(up366_interpose_sec_trust_evaluate, SecTrustEvaluate);
UP366_INTERPOSE(up366_interpose_sec_trust_evaluate_with_error, SecTrustEvaluateWithError);
UP366_INTERPOSE(up366_interpose_sec_trust_evaluate_async, SecTrustEvaluateAsync);
UP366_INTERPOSE(up366_interpose_sec_trust_evaluate_async_with_error, SecTrustEvaluateAsyncWithError);
UP366_INTERPOSE(up366_interpose_sec_trust_get_trust_result, SecTrustGetTrustResult);
