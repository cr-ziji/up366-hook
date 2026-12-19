// SPDX-License-Identifier: GPL-3.0-or-later

#import "UP366Timeout.h"
#import "UP366Config.h"
#import "UP366Log.h"
#import "UP366Swizzle.h"
#import "UP366Trust.h"

// Forward declarations: the replacement implementations are defined below the
// @implementation block, but their addresses are taken inside it.
static void UP366SetTimeoutInterval(id self, SEL _cmd, NSTimeInterval interval);

static NSURLSessionDataTask *UP366DataTaskWithRequest(id self, SEL _cmd, NSURLRequest *request);
static NSURLSessionDataTask *UP366DataTaskWithRequestCompletion(
    id self, SEL _cmd, NSURLRequest *request,
    void (^completion)(NSData *, NSURLResponse *, NSError *));
static NSURLSessionDownloadTask *UP366DownloadTaskWithRequest(id self, SEL _cmd, NSURLRequest *request);
static NSURLSessionDownloadTask *UP366DownloadTaskWithRequestCompletion(
    id self, SEL _cmd, NSURLRequest *request,
    void (^completion)(NSURL *, NSURLResponse *, NSError *));
static NSURLSessionUploadTask *UP366UploadTaskWithData(id self, SEL _cmd, NSURLRequest *request,
                                                       NSData *data);
static NSURLSessionUploadTask *UP366UploadTaskWithDataCompletion(
    id self, SEL _cmd, NSURLRequest *request, NSData *data,
    void (^completion)(NSData *, NSURLResponse *, NSError *));
static NSURLSessionUploadTask *UP366UploadTaskWithFile(id self, SEL _cmd, NSURLRequest *request,
                                                       NSURL *fileURL);
static NSURLSessionUploadTask *UP366UploadTaskWithFileCompletion(
    id self, SEL _cmd, NSURLRequest *request, NSURL *fileURL,
    void (^completion)(NSData *, NSURLResponse *, NSError *));
static NSURLSessionDataTask *UP366DataTaskWithURL(id self, SEL _cmd, NSURL *url);
static NSURLSessionDataTask *UP366DataTaskWithURLCompletion(
    id self, SEL _cmd, NSURL *url,
    void (^completion)(NSData *, NSURLResponse *, NSError *));
static NSURLSessionDownloadTask *UP366DownloadTaskWithURL(id self, SEL _cmd, NSURL *url);
static NSURLSessionDownloadTask *UP366DownloadTaskWithURLCompletion(
    id self, SEL _cmd, NSURL *url,
    void (^completion)(NSURL *, NSURLResponse *, NSError *));

static NSURLConnection *UP366ConnectionWithRequest(id self, SEL _cmd, NSURLRequest *request,
                                                   id delegate);
static NSURLConnection *UP366ConnectionInit(id self, SEL _cmd, NSURLRequest *request, id delegate);
static NSURLConnection *UP366ConnectionInitStart(id self, SEL _cmd, NSURLRequest *request,
                                                 id delegate, BOOL startImmediately);

static NSTimeInterval UP366TimeoutForRequestGetter(id self, SEL _cmd);
static NSTimeInterval UP366TimeoutForResourceGetter(id self, SEL _cmd);

static const NSTimeInterval UP366DownloadIdleTimeout = 10 * 60;
static const NSTimeInterval UP366MetadataIdleTimeout = 3 * 60;
static const NSTimeInterval UP366DownloadResourceTimeout = 7 * 24 * 60 * 60;

static NSMutableSet<NSString *> *gLoggedDownloads;
static NSLock *gLoggedLock;

static void UP366PrepareTimeout(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        gLoggedDownloads = [NSMutableSet set];
        gLoggedLock = [NSLock new];
    });
}

static BOOL UP366LooksLikeDownloadURL(NSString *url) {
    if (url.length == 0) return NO;
    NSString *lower = url.lowercaseString;
    NSArray<NSString *> *needles = @[@".zip", @".7z", @".rar", @".tar", @".tgz", @".gz",
                                    @"download", @"resourcepack", @"resource_package"];
    for (NSString *needle in needles) {
        if ([lower containsString:needle]) return YES;
    }
    return NO;
}

static BOOL UP366LooksLikeDownloadType(NSString *value) {
    if (value.length == 0) return NO;
    NSString *lower = value.lowercaseString;
    return [lower containsString:@"zip"] || [lower containsString:@"octet-stream"];
}

static BOOL UP366LooksLikeMetadataURL(NSString *url) {
    return url.length > 0 && [url.lowercaseString containsString:@"/fileinfo/"];
}

static void UP366LogDownloadOnce(NSString *source, NSString *url) {
    if (url.length == 0) return;
    UP366PrepareTimeout();
    [gLoggedLock lock];
    BOOL seen = [gLoggedDownloads containsObject:url];
    if (!seen) {
        if (gLoggedDownloads.count >= 200) [gLoggedDownloads removeAllObjects];
        [gLoggedDownloads addObject:url];
    }
    [gLoggedLock unlock];
    if (!seen) UP366LogEvent(@"download_timeout_match", @{@"source": source, @"url": url});
}

@implementation UP366Timeout

+ (void)install {
    [self hookSessionTaskMethods];
    [self hookConnectionMethods];
    UP366SwizzleInstance([NSMutableURLRequest class], @selector(setTimeoutInterval:),
                         (IMP)UP366SetTimeoutInterval, NULL);
    UP366LogEvent(@"download_timeout_installed", @{
        @"state": [self isEnabled] ? @"on" : @"off"
    });
}

+ (BOOL)isEnabled {
    return [UP366Config noNetworkTimeout];
}

+ (BOOL)isDownloadRequest:(NSURLRequest *)request {
    if (request == nil) return NO;
    if (UP366LooksLikeDownloadURL(request.URL.absoluteString)) return YES;
    NSString *accept = [request valueForHTTPHeaderField:@"Accept"];
    return UP366LooksLikeDownloadType(accept);
}

+ (NSURLRequest *)adjustedRequest:(NSURLRequest *)request {
    if (request == nil || ![self isEnabled]) return request;
    BOOL metadata = UP366LooksLikeMetadataURL(request.URL.absoluteString);
    BOOL download = [self isDownloadRequest:request];
    if (!download && !metadata) return request;

    NSMutableURLRequest *adjusted = [request mutableCopy];
    NSTimeInterval timeout = download ? UP366DownloadIdleTimeout : UP366MetadataIdleTimeout;
    if (adjusted.timeoutInterval < timeout) adjusted.timeoutInterval = timeout;
    UP366LogDownloadOnce(download ? @"urlsession" : @"urlsession-metadata",
                         request.URL.absoluteString ?: @"");
    return adjusted;
}

+ (void)hookSessionTaskMethods {
    Class session = [NSURLSession class];
    UP366SwizzleInstance(session, @selector(dataTaskWithRequest:),
                         (IMP)UP366DataTaskWithRequest, NULL);
    UP366SwizzleInstance(session, @selector(dataTaskWithRequest:completionHandler:),
                         (IMP)UP366DataTaskWithRequestCompletion, NULL);
    UP366SwizzleInstance(session, @selector(downloadTaskWithRequest:),
                         (IMP)UP366DownloadTaskWithRequest, NULL);
    UP366SwizzleInstance(session, @selector(downloadTaskWithRequest:completionHandler:),
                         (IMP)UP366DownloadTaskWithRequestCompletion, NULL);
    UP366SwizzleInstance(session, @selector(uploadTaskWithRequest:fromData:),
                         (IMP)UP366UploadTaskWithData, NULL);
    UP366SwizzleInstance(session, @selector(uploadTaskWithRequest:fromData:completionHandler:),
                         (IMP)UP366UploadTaskWithDataCompletion, NULL);
    UP366SwizzleInstance(session, @selector(uploadTaskWithRequest:fromFile:),
                         (IMP)UP366UploadTaskWithFile, NULL);
    UP366SwizzleInstance(session, @selector(uploadTaskWithRequest:fromFile:completionHandler:),
                         (IMP)UP366UploadTaskWithFileCompletion, NULL);
    UP366SwizzleInstance(session, @selector(dataTaskWithURL:),
                         (IMP)UP366DataTaskWithURL, NULL);
    UP366SwizzleInstance(session, @selector(dataTaskWithURL:completionHandler:),
                         (IMP)UP366DataTaskWithURLCompletion, NULL);
    UP366SwizzleInstance(session, @selector(downloadTaskWithURL:),
                         (IMP)UP366DownloadTaskWithURL, NULL);
    UP366SwizzleInstance(session, @selector(downloadTaskWithURL:completionHandler:),
                         (IMP)UP366DownloadTaskWithURLCompletion, NULL);
}

+ (void)hookConnectionMethods {
    Class connection = [NSURLConnection class];
    UP366SwizzleClass(connection, @selector(connectionWithRequest:delegate:),
                      (IMP)UP366ConnectionWithRequest, NULL);
    UP366SwizzleInstance(connection, @selector(initWithRequest:delegate:),
                         (IMP)UP366ConnectionInit, NULL);
    UP366SwizzleInstance(connection, @selector(initWithRequest:delegate:startImmediately:),
                         (IMP)UP366ConnectionInitStart, NULL);
}

+ (void)hookConfigurationClass:(Class)cls {
    if (cls == Nil) return;
    UP366SwizzleInstance(cls, @selector(timeoutIntervalForRequest),
                         (IMP)UP366TimeoutForRequestGetter, NULL);
    UP366SwizzleInstance(cls, @selector(timeoutIntervalForResource),
                         (IMP)UP366TimeoutForResourceGetter, NULL);
}

+ (NSString *)statusText {
    return [self isEnabled]
        ? @"已开启：下载请求空闲超时 10 分钟，资源总超时 7 天"
        : @"未开启：使用应用默认超时";
}

@end

// ------------------------------------------------------------------ task creation hooks

static NSURLSessionDataTask *UP366DataTaskWithRequest(id self, SEL _cmd, NSURLRequest *request) {
    IMP original = UP366OriginalIMPForInstanceSelector(object_getClass(self), _cmd);
    NSURLRequest *adjusted = [UP366Timeout adjustedRequest:request];
    return original ? ((NSURLSessionDataTask *(*)(id, SEL, NSURLRequest *))original)
                          (self, _cmd, adjusted)
                    : nil;
}

static NSURLSessionDataTask *UP366DataTaskWithRequestCompletion(
    id self, SEL _cmd, NSURLRequest *request,
    void (^completion)(NSData *, NSURLResponse *, NSError *)) {
    IMP original = UP366OriginalIMPForInstanceSelector(object_getClass(self), _cmd);
    NSURLRequest *adjusted = [UP366Timeout adjustedRequest:request];
    return original ? ((NSURLSessionDataTask *(*)(id, SEL, NSURLRequest *,
                                                  void (^)(NSData *, NSURLResponse *, NSError *)))
                           original)(self, _cmd, adjusted, completion)
                    : nil;
}

static NSURLSessionDownloadTask *UP366DownloadTaskWithRequest(id self, SEL _cmd, NSURLRequest *request) {
    IMP original = UP366OriginalIMPForInstanceSelector(object_getClass(self), _cmd);
    NSURLRequest *adjusted = [UP366Timeout adjustedRequest:request];
    return original ? ((NSURLSessionDownloadTask *(*)(id, SEL, NSURLRequest *))original)
                          (self, _cmd, adjusted)
                    : nil;
}

static NSURLSessionDownloadTask *UP366DownloadTaskWithRequestCompletion(
    id self, SEL _cmd, NSURLRequest *request,
    void (^completion)(NSURL *, NSURLResponse *, NSError *)) {
    IMP original = UP366OriginalIMPForInstanceSelector(object_getClass(self), _cmd);
    NSURLRequest *adjusted = [UP366Timeout adjustedRequest:request];
    return original ? ((NSURLSessionDownloadTask *(*)(id, SEL, NSURLRequest *,
                                                      void (^)(NSURL *, NSURLResponse *, NSError *)))
                           original)(self, _cmd, adjusted, completion)
                    : nil;
}

static NSURLSessionUploadTask *UP366UploadTaskWithData(id self, SEL _cmd, NSURLRequest *request,
                                                       NSData *data) {
    IMP original = UP366OriginalIMPForInstanceSelector(object_getClass(self), _cmd);
    NSURLRequest *adjusted = [UP366Timeout adjustedRequest:request];
    return original ? ((NSURLSessionUploadTask *(*)(id, SEL, NSURLRequest *, NSData *))original)
                          (self, _cmd, adjusted, data)
                    : nil;
}

static NSURLSessionUploadTask *UP366UploadTaskWithDataCompletion(
    id self, SEL _cmd, NSURLRequest *request, NSData *data,
    void (^completion)(NSData *, NSURLResponse *, NSError *)) {
    IMP original = UP366OriginalIMPForInstanceSelector(object_getClass(self), _cmd);
    NSURLRequest *adjusted = [UP366Timeout adjustedRequest:request];
    return original ? ((NSURLSessionUploadTask *(*)(id, SEL, NSURLRequest *, NSData *,
                                                    void (^)(NSData *, NSURLResponse *, NSError *)))
                           original)(self, _cmd, adjusted, data, completion)
                    : nil;
}

static NSURLSessionUploadTask *UP366UploadTaskWithFile(id self, SEL _cmd, NSURLRequest *request,
                                                       NSURL *fileURL) {
    IMP original = UP366OriginalIMPForInstanceSelector(object_getClass(self), _cmd);
    NSURLRequest *adjusted = [UP366Timeout adjustedRequest:request];
    return original ? ((NSURLSessionUploadTask *(*)(id, SEL, NSURLRequest *, NSURL *))original)
                          (self, _cmd, adjusted, fileURL)
                    : nil;
}

static NSURLSessionUploadTask *UP366UploadTaskWithFileCompletion(
    id self, SEL _cmd, NSURLRequest *request, NSURL *fileURL,
    void (^completion)(NSData *, NSURLResponse *, NSError *)) {
    IMP original = UP366OriginalIMPForInstanceSelector(object_getClass(self), _cmd);
    NSURLRequest *adjusted = [UP366Timeout adjustedRequest:request];
    return original ? ((NSURLSessionUploadTask *(*)(id, SEL, NSURLRequest *, NSURL *,
                                                    void (^)(NSData *, NSURLResponse *, NSError *)))
                           original)(self, _cmd, adjusted, fileURL, completion)
                    : nil;
}

static NSURLSessionDataTask *UP366DataTaskWithURL(id self, SEL _cmd, NSURL *url) {
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    NSURLRequest *adjusted = [UP366Timeout adjustedRequest:request];
    return [self dataTaskWithRequest:adjusted];
}

static NSURLSessionDataTask *UP366DataTaskWithURLCompletion(
    id self, SEL _cmd, NSURL *url,
    void (^completion)(NSData *, NSURLResponse *, NSError *)) {
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    NSURLRequest *adjusted = [UP366Timeout adjustedRequest:request];
    return [self dataTaskWithRequest:adjusted completionHandler:completion];
}

static NSURLSessionDownloadTask *UP366DownloadTaskWithURL(id self, SEL _cmd, NSURL *url) {
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    NSURLRequest *adjusted = [UP366Timeout adjustedRequest:request];
    return [self downloadTaskWithRequest:adjusted];
}

static NSURLSessionDownloadTask *UP366DownloadTaskWithURLCompletion(
    id self, SEL _cmd, NSURL *url,
    void (^completion)(NSURL *, NSURLResponse *, NSError *)) {
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    NSURLRequest *adjusted = [UP366Timeout adjustedRequest:request];
    return [self downloadTaskWithRequest:adjusted completionHandler:completion];
}

// ------------------------------------------------------------------ NSURLConnection

static NSURLConnection *UP366ConnectionWithRequest(id self, SEL _cmd, NSURLRequest *request,
                                                   id delegate) {
    IMP original = UP366OriginalIMPForMethod(class_getClassMethod([NSURLConnection class], _cmd));
    NSURLRequest *adjusted = [UP366Timeout adjustedRequest:request];
    if (delegate != nil) [UP366Trust hookConnectionDelegateClass:[delegate class]];
    return original ? ((NSURLConnection *(*)(id, SEL, NSURLRequest *, id))original)
                          (self, _cmd, adjusted, delegate)
                    : nil;
}

static NSURLConnection *UP366ConnectionInit(id self, SEL _cmd, NSURLRequest *request, id delegate) {
    IMP original = UP366OriginalIMPForInstanceSelector(object_getClass(self), _cmd);
    NSURLRequest *adjusted = [UP366Timeout adjustedRequest:request];
    if (delegate != nil) [UP366Trust hookConnectionDelegateClass:[delegate class]];
    return original ? ((NSURLConnection *(*)(id, SEL, NSURLRequest *, id))original)
                          (self, _cmd, adjusted, delegate)
                    : nil;
}

static NSURLConnection *UP366ConnectionInitStart(id self, SEL _cmd, NSURLRequest *request,
                                                 id delegate, BOOL startImmediately) {
    IMP original = UP366OriginalIMPForInstanceSelector(object_getClass(self), _cmd);
    NSURLRequest *adjusted = [UP366Timeout adjustedRequest:request];
    if (delegate != nil) [UP366Trust hookConnectionDelegateClass:[delegate class]];
    return original ? ((NSURLConnection *(*)(id, SEL, NSURLRequest *, id, BOOL))original)
                          (self, _cmd, adjusted, delegate, startImmediately)
                    : nil;
}

// ------------------------------------------------------------------ request / configuration

static void UP366SetTimeoutInterval(id self, SEL _cmd, NSTimeInterval interval) {
    NSURL *url = [(NSURLRequest *)self URL];
    if ([UP366Timeout isEnabled]) {
        if (UP366LooksLikeMetadataURL(url.absoluteString) && interval < UP366MetadataIdleTimeout) {
            interval = UP366MetadataIdleTimeout;
        } else if (UP366LooksLikeDownloadURL(url.absoluteString) &&
                   interval < UP366DownloadIdleTimeout) {
            interval = UP366DownloadIdleTimeout;
        }
    }
    IMP original = UP366OriginalIMPForInstanceSelector(object_getClass(self), _cmd);
    if (original) ((void (*)(id, SEL, NSTimeInterval))original)(self, _cmd, interval);
}

static NSTimeInterval UP366TimeoutForRequestGetter(id self, SEL _cmd) {
    IMP original = UP366OriginalIMPForInstanceSelector(object_getClass(self), _cmd);
    NSTimeInterval value = original ? ((NSTimeInterval (*)(id, SEL))original)(self, _cmd) : 60.0;
    if ([UP366Timeout isEnabled] && value < UP366DownloadIdleTimeout) {
        return UP366DownloadIdleTimeout;
    }
    return value;
}

static NSTimeInterval UP366TimeoutForResourceGetter(id self, SEL _cmd) {
    IMP original = UP366OriginalIMPForInstanceSelector(object_getClass(self), _cmd);
    NSTimeInterval value = original ? ((NSTimeInterval (*)(id, SEL))original)(self, _cmd)
                                    : UP366DownloadResourceTimeout;
    if ([UP366Timeout isEnabled] && value < UP366DownloadResourceTimeout) {
        return UP366DownloadResourceTimeout;
    }
    return value;
}
