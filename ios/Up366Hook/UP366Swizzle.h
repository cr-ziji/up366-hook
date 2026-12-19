// SPDX-License-Identifier: GPL-3.0-or-later

#import <Foundation/Foundation.h>
#import <objc/runtime.h>

/// Replaces an instance method on exactly @c cls (the method may be inherited).
/// Returns NO only when the runtime cannot add/replace the method.
BOOL UP366SwizzleInstance(Class cls, SEL sel, IMP replacement, IMP *original);

/// Replaces a class method on @c cls.
BOOL UP366SwizzleClass(Class cls, SEL sel, IMP replacement, IMP *original);

/// Adds an override to @c cls even when the implementation is inherited.  This is used for
/// optional delegate methods: it must not modify the superclass's implementation.
BOOL UP366OverrideInstance(Class cls, SEL sel, IMP replacement, const char *types, IMP *original);

/// Adds @c sel to @c cls only when neither the class nor its superclasses implement it.
BOOL UP366AddInstanceIfMissing(Class cls, SEL sel, IMP replacement, const char *types);

/// Returns the implementation that was installed before this module replaced @c method.
/// Returns NULL when the method was added by the module (there was no original).
IMP UP366OriginalIMPForMethod(Method method);

/// Convenience lookup for hooks that only receive @c self and @c _cmd.
IMP UP366OriginalIMPForInstanceSelector(Class cls, SEL sel);

/// Logs (and swallows) a failed hook so one missing framework cannot abort installation.
void UP366HookFailure(NSString *name, NSError *error);
