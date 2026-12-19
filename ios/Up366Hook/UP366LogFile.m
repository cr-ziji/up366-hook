// SPDX-License-Identifier: GPL-3.0-or-later

#import "UP366LogFile.h"
#import "UP366Config.h"
#import "UP366Log.h"
#import <unistd.h>

static const NSUInteger UP366MaxFiles = 5;
static const unsigned long long UP366MaxBytes = 2ULL * 1024ULL * 1024ULL;
static const NSTimeInterval UP366RetryBackoff = 30.0;

static NSString *gDirectory;
static NSString *gCurrent;
static NSString *gReason = @"init_not_called";
static NSTimeInterval gNextRetry;
static dispatch_queue_t gQueue;
static NSFileHandle *gHandle;
static unsigned long long gBytes;

@implementation UP366LogFile

+ (void)prepare {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        gQueue = dispatch_queue_create("io.github.adkimsm.up366.log-file", DISPATCH_QUEUE_SERIAL);
    });
}

+ (NSString *)documentsDirectory {
    NSArray<NSString *> *paths =
        NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    return paths.firstObject;
}

+ (BOOL)ensureDirectory {
    @synchronized (self) {
        if (gCurrent.length > 0) return YES;
        NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
        if (now < gNextRetry) return NO;
        NSString *documents = [self documentsDirectory];
        if (documents.length == 0) {
            gReason = @"documents_dir_unavailable";
            gNextRetry = now + UP366RetryBackoff;
            return NO;
        }
        NSString *directory = [documents stringByAppendingPathComponent:@"up366/logs"];
        NSError *error = nil;
        if (![[NSFileManager defaultManager] createDirectoryAtPath:directory
                                       withIntermediateDirectories:YES
                                                        attributes:nil
                                                             error:&error]) {
            gReason = error ? [NSString stringWithFormat:@"mkdirs_failed:%@", error.localizedDescription]
                            : @"mkdirs_failed";
            gNextRetry = now + UP366RetryBackoff;
            return NO;
        }
        gDirectory = directory;
        gCurrent = [directory stringByAppendingPathComponent:[self newName]];
        gReason = @"ok";
        return YES;
    }
}

+ (NSString *)newName {
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    formatter.dateFormat = @"yyyyMMdd-HHmmss";
    return [NSString stringWithFormat:@"up366-%@-%d.log",
            [formatter stringFromDate:[NSDate date]], getpid()];
}

+ (void)start {
    [self prepare];
    [self ensureDirectory];
}

+ (void)announce {
    NSString *path = [self path];
    NSString *directory = [self directoryPath];
    UP366LogEvent(@"log_file_ready", @{
        @"path": path.length > 0 ? path : @"<unavailable>",
        @"directory": directory.length > 0 ? directory : @"<none>",
        @"status": path.length > 0 ? @"ok" : @"unavailable",
        @"reason": [self reason],
        @"enabled": [self enabled] ? @"true" : @"false"
    });
}

+ (NSString *)path {
    [self prepare];
    if ([self ensureDirectory]) return gCurrent ?: @"";
    return @"";
}

+ (NSString *)directoryPath {
    @synchronized (self) {
        return gDirectory ?: @"";
    }
}

+ (NSString *)reason {
    @synchronized (self) {
        return gReason ?: @"unknown";
    }
}

+ (BOOL)available {
    return [self ensureDirectory];
}

+ (BOOL)enabled {
    return [UP366Config logFile];
}

+ (void)writeLine:(NSString *)line {
    if (line.length == 0 || ![self enabled] || ![self available]) return;
    [self prepare];
    dispatch_async(gQueue, ^{
        [self append:line];
    });
}

+ (void)append:(NSString *)line {
    @autoreleasepool {
        @try {
            if (![self ensureWriter]) return;
            NSData *data = [[line stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding];
            if (data.length == 0) return;
            [gHandle writeData:data];
            gBytes += data.length;
        } @catch (NSException *exception) {
            [self closeQuietly];
        }
    }
}

+ (BOOL)ensureWriter {
    @synchronized (self) {
        if (gCurrent.length == 0) return NO;
        if (gHandle == nil) {
            if (![[NSFileManager defaultManager] fileExistsAtPath:gCurrent]) {
                [[NSFileManager defaultManager] createFileAtPath:gCurrent contents:nil attributes:nil];
            }
            gHandle = [NSFileHandle fileHandleForWritingAtPath:gCurrent];
            if (gHandle == nil) return NO;
            [gHandle seekToEndOfFile];
            NSDictionary *attributes = [[NSFileManager defaultManager] attributesOfItemAtPath:gCurrent error:NULL];
            gBytes = [attributes[NSFileSize] unsignedLongLongValue];
        }
        if (gBytes > UP366MaxBytes) {
            [self rotate];
        }
        return gHandle != nil;
    }
}

+ (void)rotate {
    [self closeQuietly];
    NSString *old = gCurrent;
    if (old.length > 0) [[NSFileManager defaultManager] removeItemAtPath:old error:NULL];
    if (gDirectory.length > 0) {
        gCurrent = [gDirectory stringByAppendingPathComponent:[self newName]];
        gBytes = 0;
        [self prune];
        [[NSFileManager defaultManager] createFileAtPath:gCurrent contents:nil attributes:nil];
        gHandle = [NSFileHandle fileHandleForWritingAtPath:gCurrent];
        [gHandle seekToEndOfFile];
    }
}

+ (void)closeQuietly {
    @try {
        [gHandle closeFile];
    } @catch (NSException *exception) {
        // Closing is best-effort.
    }
    gHandle = nil;
    gBytes = 0;
}

+ (void)prune {
    NSString *directory = gDirectory;
    if (directory.length == 0) return;
    NSArray<NSString *> *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:directory error:NULL];
    NSMutableArray<NSString *> *files = [NSMutableArray array];
    for (NSString *name in names) {
        if ([name hasPrefix:@"up366-"] && [name hasSuffix:@".log"]) {
            [files addObject:[directory stringByAppendingPathComponent:name]];
        }
    }
    if (files.count <= UP366MaxFiles) return;
    [files sortUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        NSDictionary *aa = [[NSFileManager defaultManager] attributesOfItemAtPath:a error:NULL];
        NSDictionary *bb = [[NSFileManager defaultManager] attributesOfItemAtPath:b error:NULL];
        return [aa[NSFileModificationDate] compare:bb[NSFileModificationDate]];
    }];
    for (NSUInteger i = 0; i + UP366MaxFiles < files.count; i++) {
        [[NSFileManager defaultManager] removeItemAtPath:files[i] error:NULL];
    }
}

@end
