// SPDX-License-Identifier: GPL-3.0-or-later

#import "UP366Hook.h"
#import "UP366Config.h"
#import "UP366Log.h"
#import "UP366LogFile.h"
#import "UP366Proxy.h"
#import "UP366Storage.h"
#import "UP366Timeout.h"
#import "UP366Trust.h"
#import "UP366UI.h"
#import "UP366WebView.h"

void UP366Install(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        @autoreleasepool {
            UP366LogEvent(@"hook_installed", @{
                @"platform": @"ios",
                @"bundle": [NSBundle mainBundle].bundleIdentifier ?: @"unknown",
                @"version": [[NSBundle mainBundle]
                    objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"unknown"
            });

            [UP366LogFile start];
            [UP366Proxy install];
            UP366StorageInstall();
            [UP366Trust install];
            [UP366Timeout install];
            [UP366WebView install];

            BOOL proxyEnabled = [UP366Config proxyEnabled];
            NSString *host = [UP366Config proxyHost];
            NSInteger port = [UP366Config proxyPort];
            [UP366Proxy applyEnabled:proxyEnabled host:host port:port];
            [UP366WebView applyProxyEnabled:proxyEnabled host:host port:port];
            [UP366WebView setDebugEnabled:[UP366Config webviewDebugEnabled]];

            if ([UP366Config logFile]) {
                [UP366LogFile start];
                [UP366LogFile announce];
            }

            [UP366UI install];
        }
    });
}

__attribute__((constructor)) static void UP366HookConstructor(void) {
    @autoreleasepool {
        UP366Install();
    }
}
