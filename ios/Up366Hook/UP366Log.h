// SPDX-License-Identifier: GPL-3.0-or-later

#import <Foundation/Foundation.h>

/// Emits one already-redacted NDJSON diagnostic line to NSLog and the in-memory ring.
void UP366LogEvent(NSString *event, NSDictionary<NSString *, id> *fields);

/// Emits an error event; never throws and never touches the target app's control flow.
void UP366LogError(NSString *event, NSError *error);

/// Applies the same redaction rules as the Android module (tokens, cookies, answers, ids).
NSString *UP366Redact(NSString *value);

/// Stable short SHA-256 prefix used for identifiers.
NSString *UP366Hash(NSString *value);

/// Newest-first snapshot of the bounded in-memory ring (diagnostics only, never disk).
NSArray<NSString *> *UP366RecentEvents(NSUInteger limit);
