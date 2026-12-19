// SPDX-License-Identifier: GPL-3.0-or-later

#import "UP366Swizzle.h"
#import "UP366Log.h"

static NSMutableSet<NSValue *> *gSwizzled;
static NSMutableDictionary<NSValue *, NSValue *> *gOriginals;
static NSRecursiveLock *gSwizzleLock;

static void UP366PrepareSwizzle(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        gSwizzled = [NSMutableSet set];
        gOriginals = [NSMutableDictionary dictionary];
        gSwizzleLock = [NSRecursiveLock new];
    });
}

static BOOL UP366ReplaceMethod(Method method, IMP replacement, IMP *original) {
    if (method == NULL) return NO;
    UP366PrepareSwizzle();
    [gSwizzleLock lock];
    NSValue *key = [NSValue valueWithPointer:method];
    if ([gSwizzled containsObject:key]) {
        [gSwizzleLock unlock];
        return YES;
    }
    IMP old = method_getImplementation(method);
    if (old == replacement) {
        [gSwizzled addObject:key];
        [gSwizzleLock unlock];
        if (original) *original = old;
        return YES;
    }
    gOriginals[key] = [NSValue valueWithPointer:old];
    method_setImplementation(method, replacement);
    [gSwizzled addObject:key];
    [gSwizzleLock unlock];
    if (original) *original = old;
    return YES;
}

IMP UP366OriginalIMPForMethod(Method method) {
    if (method == NULL) return NULL;
    UP366PrepareSwizzle();
    [gSwizzleLock lock];
    NSValue *value = gOriginals[[NSValue valueWithPointer:method]];
    [gSwizzleLock unlock];
    return value ? [value pointerValue] : NULL;
}

IMP UP366OriginalIMPForInstanceSelector(Class cls, SEL sel) {
    return UP366OriginalIMPForMethod(class_getInstanceMethod(cls, sel));
}

BOOL UP366SwizzleInstance(Class cls, SEL sel, IMP replacement, IMP *original) {
    if (cls == Nil || sel == NULL || replacement == NULL) return NO;
    return UP366ReplaceMethod(class_getInstanceMethod(cls, sel), replacement, original);
}

BOOL UP366SwizzleClass(Class cls, SEL sel, IMP replacement, IMP *original) {
    if (cls == Nil || sel == NULL || replacement == NULL) return NO;
    return UP366ReplaceMethod(class_getClassMethod(cls, sel), replacement, original);
}

static BOOL UP366ClassImplements(Class cls, SEL sel) {
    unsigned int count = 0;
    Method *methods = class_copyMethodList(cls, &count);
    BOOL found = NO;
    for (unsigned int i = 0; i < count; i++) {
        if (method_getName(methods[i]) == sel) {
            found = YES;
            break;
        }
    }
    free(methods);
    return found;
}

BOOL UP366OverrideInstance(Class cls, SEL sel, IMP replacement, const char *types, IMP *original) {
    if (cls == Nil || sel == NULL || replacement == NULL) return NO;
    Method inherited = class_getInstanceMethod(cls, sel);
    IMP old = inherited ? method_getImplementation(inherited) : NULL;
    if (old == replacement) {
        if (original) *original = NULL;
        return YES;
    }
    if (UP366ClassImplements(cls, sel)) {
        method_setImplementation(inherited, replacement);
        if (original) *original = old;
        return YES;
    }
    if (class_addMethod(cls, sel, replacement, types)) {
        if (original) *original = old;
        return YES;
    }
    // The method appeared between the two checks; fall back to a normal replacement.
    return UP366ReplaceMethod(class_getInstanceMethod(cls, sel), replacement, original);
}

BOOL UP366AddInstanceIfMissing(Class cls, SEL sel, IMP replacement, const char *types) {
    if (cls == Nil || sel == NULL || replacement == NULL) return NO;
    if (class_getInstanceMethod(cls, sel) != NULL) return YES;
    return class_addMethod(cls, sel, replacement, types);
}

void UP366HookFailure(NSString *name, NSError *error) {
    UP366LogEvent(@"hook_failed", @{
        @"hook": name ?: @"unknown",
        @"error": error.localizedDescription ?: @"unknown"
    });
}
