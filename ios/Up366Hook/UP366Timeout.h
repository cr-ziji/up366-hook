// SPDX-License-Identifier: GPL-3.0-or-later

#import <Foundation/Foundation.h>

@interface UP366Timeout : NSObject

+ (void)install;
+ (BOOL)isEnabled;
+ (BOOL)isDownloadRequest:(NSURLRequest *)request;
+ (NSURLRequest *)adjustedRequest:(NSURLRequest *)request;
+ (void)hookConfigurationClass:(Class)cls;
+ (NSString *)statusText;

@end
