// SPDX-License-Identifier: GPL-3.0-or-later

#import <Foundation/Foundation.h>

/// Injected floating panel.  It lives in its own pass-through UIWindow above the app, so it does
/// not modify the target app's view hierarchy and cannot be dismissed by its navigation.
@interface UP366UI : NSObject

+ (void)install;

/// Re-reads the saved configuration and updates the visible controls.
+ (void)refresh;

@end
