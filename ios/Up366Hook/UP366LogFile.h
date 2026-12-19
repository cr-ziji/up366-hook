// SPDX-License-Identifier: GPL-3.0-or-later

#import <Foundation/Foundation.h>

@interface UP366LogFile : NSObject

/// Creates the log directory lazily.  Safe to call repeatedly.
+ (void)start;

/// Writes one already-redacted NDJSON line when file logging is enabled.
+ (void)writeLine:(NSString *)line;

/// Emits a log_file_ready event that names the file or the exact failure reason.
+ (void)announce;

+ (NSString *)path;
+ (NSString *)directoryPath;
+ (NSString *)reason;
+ (BOOL)available;
+ (BOOL)enabled;

@end
