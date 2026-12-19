// SPDX-License-Identifier: GPL-3.0-or-later
//
// 见 UP366Storage.h。

#import "UP366Storage.h"
#import "UP366Swizzle.h"
#import "UP366Log.h"

// 回退目录的根：App 沙盒内 Library/Application Support 下。语义上最接近 App
// Group 容器（都是「应用私有、随备份、跨启动持久」），且免费账号一定能写。
static NSString *UP366FallbackGroupRoot(void) {
    NSArray<NSString *> *appSupport = NSSearchPathForDirectoriesInDomains(
        NSApplicationSupportDirectory, NSUserDomainMask, YES);
    return appSupport.firstObject ?: [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support"];
}

static NSURL *UP366ContainerURLHook(id self, SEL _cmd, NSString *groupIdentifier) {
    IMP orig = UP366OriginalIMPForInstanceSelector([NSFileManager class], _cmd);
    NSURL *result = orig ? ((NSURL *(*)(id, SEL, NSString *))orig)(self, _cmd, groupIdentifier) : nil;

    if (result) {
        return result; // 有真实容器(付费账号/带 application-groups 的签名)直接用。
    }

    if (groupIdentifier.length == 0) {
        return nil;
    }

    NSString *fallback = [UP366FallbackGroupRoot() stringByAppendingPathComponent:groupIdentifier];
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:fallback]) {
        [fm createDirectoryAtPath:fallback
              withIntermediateDirectories:YES
                               attributes:nil
                                    error:nil];
    }

    UP366LogEvent(@"app_group_fallback", @{
        @"group": groupIdentifier,
        @"path": fallback
    });

    return [NSURL fileURLWithPath:fallback isDirectory:YES];
}

void UP366StorageInstall(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        UP366SwizzleInstance([NSFileManager class],
                             @selector(containerURLForSecurityApplicationGroupIdentifier:),
                             (IMP)UP366ContainerURLHook,
                             NULL);
    });
}
