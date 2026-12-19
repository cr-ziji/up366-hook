// SPDX-License-Identifier: GPL-3.0-or-later

#import "UP366Log.h"
#import "UP366LogFile.h"
#import <CommonCrypto/CommonDigest.h>
#import <unistd.h>

static const NSUInteger UP366RingCapacity = 200;
static NSMutableArray<NSString *> *gRing;
static NSRegularExpression *gSecretRegex;
static NSRegularExpression *gIdentifierRegex;

static void UP366PrepareLog(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        gRing = [NSMutableArray array];
        gSecretRegex = [NSRegularExpression regularExpressionWithPattern:
            @"(?i)(\"?(?:access[_-]?token|refresh[_-]?token|token|authorization|cookie|password|passwd|secret|phone|mobile|idcard|user[_-]?answer|answer(?:[_-]?text)?|score|user[_-]?score|timestamp|duration|record[_-]?url)\"?\\s*[:=]\\s*\"?)[^\"&,}\\s]+"
            options:0 error:NULL];
        gIdentifierRegex = [NSRegularExpression regularExpressionWithPattern:
            @"(?i)(\"?(?:uId|userId|clientId|traceparent|tracestate)\"?\\s*[:=]\\s*\"?)([^\"&,}\\s]+)"
            options:0 error:NULL];
    });
}

NSString *UP366Hash(NSString *value) {
    if (value.length == 0) return @"";
    NSData *data = [value dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *result = [NSMutableString stringWithCapacity:12];
    for (int i = 0; i < 6; i++) [result appendFormat:@"%02x", digest[i]];
    return result;
}

NSString *UP366Redact(NSString *value) {
    if (value.length == 0) return @"";
    UP366PrepareLog();
    NSString *redacted = value;
    if (gSecretRegex) {
        redacted = [gSecretRegex stringByReplacingMatchesInString:redacted
                                                          options:0
                                                            range:NSMakeRange(0, redacted.length)
                                                     withTemplate:@"$1<redacted>"];
    }
    if (gIdentifierRegex) {
        NSArray<NSTextCheckingResult *> *matches =
            [gIdentifierRegex matchesInString:redacted
                                      options:0
                                        range:NSMakeRange(0, redacted.length)];
        NSMutableString *out = [redacted mutableCopy];
        for (NSTextCheckingResult *match in [matches reverseObjectEnumerator]) {
            if (match.numberOfRanges < 3) continue;
            NSString *identifier = [redacted substringWithRange:[match rangeAtIndex:2]];
            NSString *prefix = [redacted substringWithRange:[match rangeAtIndex:1]];
            NSString *replacement = [prefix stringByAppendingString:UP366Hash(identifier)];
            [out replaceCharactersInRange:match.range withString:replacement];
        }
        redacted = out;
    }
    return redacted;
}

static NSString *UP366EscapeJSON(NSString *value) {
    if (value.length == 0) return @"";
    NSMutableString *out = [NSMutableString stringWithCapacity:value.length + 8];
    for (NSUInteger i = 0; i < value.length; i++) {
        unichar c = [value characterAtIndex:i];
        switch (c) {
            case '\\': [out appendString:@"\\\\"]; break;
            case '"': [out appendString:@"\\\""]; break;
            case '\n': [out appendString:@"\\n"]; break;
            case '\r': [out appendString:@"\\r"]; break;
            case '\t': [out appendString:@"\\t"]; break;
            default:
                if (c < 0x20) [out appendString:@" "];
                else [out appendFormat:@"%C", c];
                break;
        }
    }
    return out;
}

static NSString *UP366Limit(NSString *value, NSUInteger max) {
    if (value.length <= max) return value;
    return [[value substringToIndex:max] stringByAppendingString:@"...<truncated>"];
}

static void UP366AppendField(NSMutableString *json, NSString *key, NSString *value) {
    if (json.length > 1) [json appendString:@","];
    [json appendFormat:@"\"%@\":\"%@\"",
        UP366EscapeJSON(key ?: @""),
        UP366EscapeJSON(UP366Limit(value ?: @"", 16384))];
}

static NSString *UP366BuildLine(NSString *event, NSDictionary<NSString *, id> *fields) {
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    formatter.dateFormat = @"yyyy-MM-dd'T'HH:mm:ss.SSSZ";

    NSMutableString *json = [NSMutableString stringWithCapacity:256];
    [json appendString:@"{"];
    UP366AppendField(json, @"time", [formatter stringFromDate:[NSDate date]]);
    UP366AppendField(json, @"pid", [NSString stringWithFormat:@"%d", getpid()]);
    UP366AppendField(json, @"processRole", @"target_hook");
    UP366AppendField(json, @"event", event ?: @"unknown");
    NSArray<NSString *> *keys = [[fields allKeys] sortedArrayUsingSelector:@selector(compare:)];
    for (NSString *key in keys) {
        id value = fields[key];
        if (value == nil || value == [NSNull null]) continue;
        UP366AppendField(json, key, [value description]);
    }
    [json appendString:@"}"];
    return json;
}

void UP366LogEvent(NSString *event, NSDictionary<NSString *, id> *fields) {
    @autoreleasepool {
        UP366PrepareLog();
        NSString *line = UP366Redact(UP366BuildLine(event, fields));
        @synchronized (gRing) {
            [gRing addObject:line];
            while (gRing.count > UP366RingCapacity) [gRing removeObjectAtIndex:0];
        }
        NSLog(@"[UP366-P0] %@", line);
        [UP366LogFile writeLine:line];
    }
}

void UP366LogError(NSString *event, NSError *error) {
    UP366LogEvent(event ?: @"error", @{
        @"error_type": error.domain ?: @"unknown",
        @"error_code": [NSString stringWithFormat:@"%ld", (long)error.code],
        @"detail": error.localizedDescription ?: @""
    });
}

NSArray<NSString *> *UP366RecentEvents(NSUInteger limit) {
    UP366PrepareLog();
    NSMutableArray<NSString *> *result = [NSMutableArray array];
    @synchronized (gRing) {
        NSInteger count = (NSInteger)MIN(MAX(limit, 1), gRing.count);
        for (NSInteger i = 0; i < count; i++) {
            [result addObject:gRing[gRing.count - 1 - (NSUInteger)i]];
        }
    }
    return result;
}
