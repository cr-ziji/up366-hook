// SPDX-License-Identifier: GPL-3.0-or-later
//
// TEMPORARY diagnostic hook.  Two mechanisms:
//   1. UP366Fishhook (chained-fixups-aware GOT rebind) on exit/_exit/abort.
//      Works for LC_LOAD_DYLIB injection + iOS 15+ chained fixups, unlike
//      __interpose (dyld ignores it for non-DYLD_INSERT_LIBRARIES dylibs).
//   2. ObjC swizzling for app lifecycle + jailbreak checks.
//
// Remove this file (and its build.sh entry) after diagnosis.

#import <objc/runtime.h>
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <execinfo.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>
#import <unistd.h>
#import <stdarg.h>
#import <sys/syscall.h>
#import <mach-o/dyld.h>
#import <dlfcn.h>
#import <signal.h>
#import "UP366Swizzle.h"
#import "UP366Fishhook.h"

// ------------------------------------------------------------------ backtrace helper

static void UP366DiagDumpStack(const char *name, int code) {
    void *frames[64];
    int n = backtrace(frames, 64);
    char buf[256];
    int hl = snprintf(buf, sizeof(buf),
                      "\n[UP366-DIAG] >>> %s(%d) CALLED, %d frames\n", name, code, n);
    if (hl > 0) write(2, buf, (size_t)hl);
    backtrace_symbols_fd(frames, n, 2);
    const char tail[] = "[UP366-DIAG] <<< end backtrace\n";
    write(2, tail, sizeof(tail) - 1);
}

// Unbuffered log: NSLog relies on os_log which may be dropped on an early crash
// (SIGSEGV), so for the +load probe we write straight to fd 2.
static void up366_wlog(const char *fmt, ...) {
    char buf[512];
    va_list ap;
    va_start(ap, fmt);
    int n = vsnprintf(buf, sizeof(buf), fmt, ap);
    va_end(ap);
    if (n > 0) write(2, buf, (size_t)n);
}

// ------------------------------------------------------------------ SIGTRAP handler
//
// Anti-tamper code uses `brk #1` (__builtin_trap / Swift fatalError), which the
// kernel delivers as SIGTRAP (signal 5).  A normal exit/abort hook never sees it.
// Here we install a real signal handler to dump the faulting PC + backtrace, then
// fall back to the default behaviour.

static void up366_sigtrap_handler(int sig, siginfo_t *info, void *ctx) {
    up366_wlog("\n[UP366-DIAG] >>>>>> SIGTRAP(%d) FAULT PC=0x%llx\n",
               sig, (unsigned long long)info->si_addr);
    void *frames[64];
    int n = backtrace(frames, 64);
    backtrace_symbols_fd(frames, n, 2);
    up366_wlog("[UP366-DIAG] <<<<<< end SIGTRAP backtrace\n");
    // restore default and re-raise so the system produces a normal crash report
    signal(sig, SIG_DFL);
    raise(sig);
}

static void UP366DiagHookTrap(void) {
    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_sigaction = up366_sigtrap_handler;
    sa.sa_flags = SA_SIGINFO;
    sigemptyset(&sa.sa_mask);
    sigaction(SIGTRAP, &sa, NULL);
    // also catch SIGILL (some traps emit SIGILL) and SIGSEGV for completeness
    sigaction(SIGILL, &sa, NULL);
    up366_wlog("[UP366-DIAG] SIGTRAP/SIGILL handlers installed\n");
}

// ------------------------------------------------------------------ exit family (fishhook)

static void (*g_orig_exit)(int);
static void (*g_orig__exit)(int);
static void (*g_orig_abort)(void);
static int (*g_orig_UIApplicationMain)(int, char *[], NSString *, NSString *);
static void *(*g_orig_pool_push)(void);
static void (*g_orig_quick_exit)(int);
static void (*g_orig_Exit)(int);
static long (*g_orig_syscall)(long, ...);
static int (*g_orig_raise)(int);
static void (*g_orig_objc_terminate)(void);

static long up366_hook_syscall(long number, ...) {
    if (number == 1 /* SYS_exit */ || number == 37 /* SYS_exit_group */) {
        UP366DiagDumpStack("syscall(SYS_exit)", (int)number);
    }
    va_list ap;
    va_start(ap, number);
    long a1 = va_arg(ap, long);
    long a2 = va_arg(ap, long);
    long a3 = va_arg(ap, long);
    long a4 = va_arg(ap, long);
    long a5 = va_arg(ap, long);
    va_end(ap);
    if (g_orig_syscall) return g_orig_syscall(number, a1, a2, a3, a4, a5);
    return -1;
}

static int up366_hook_raise(int sig) {
    UP366DiagDumpStack("raise", sig);
    if (g_orig_raise) return g_orig_raise(sig);
    return 0;
}

static void up366_hook_objc_terminate(void) {
    UP366DiagDumpStack("objc_terminate", 0);
    if (g_orig_objc_terminate) g_orig_objc_terminate();
    else syscall(1, 134);
}

static void *up366_hook_pool_push(void) {
    NSLog(@"[UP366-DIAG] >>> objc_autoreleasePoolPush CALLED (main is running)");
    if (g_orig_pool_push) return g_orig_pool_push();
    return NULL;
}

static void up366_hook_quick_exit(int code) {
    UP366DiagDumpStack("quick_exit", code);
    if (g_orig_quick_exit) g_orig_quick_exit(code);
    else syscall(SYS_exit, code);
}

static void up366_hook_Exit(int code) {
    UP366DiagDumpStack("_Exit", code);
    if (g_orig_Exit) g_orig_Exit(code);
    else syscall(SYS_exit, code);
}

static void up366_hook_exit(int code) {
    UP366DiagDumpStack("exit", code);
    if (g_orig_exit) g_orig_exit(code);
    else syscall(SYS_exit, code);
}

static void up366_hook__exit(int code) {
    UP366DiagDumpStack("_exit", code);
    if (g_orig__exit) g_orig__exit(code);
    else syscall(SYS_exit, code);
}

static void up366_hook_abort(void) {
    UP366DiagDumpStack("abort", 0);
    if (g_orig_abort) g_orig_abort();
    else syscall(SYS_exit, 134);
}

static int up366_hook_UIApplicationMain(int argc, char *argv[], NSString *principal,
                                        NSString *delegate) {
    NSLog(@"[UP366-DIAG] >>> UIApplicationMain CALLED principal=%@ delegate=%@",
          principal, delegate);
    UP366DiagDumpStack("UIApplicationMain", 0);
    int r = 0;
    if (g_orig_UIApplicationMain) r = g_orig_UIApplicationMain(argc, argv, principal, delegate);
    NSLog(@"[UP366-DIAG] >>> UIApplicationMain RETURNED %d !!!", r);
    return r;
}

static void UP366DiagHookExit(void) {
    // Hook exit family across ALL images (main binary + every loaded framework),
    // because a +load-time check may call exit() from inside a framework's got.
    uint32_t imgCount = _dyld_image_count();
    for (uint32_t i = 0; i < imgCount; i++) {
        int n = 0;
        if (!g_orig_exit)   g_orig_exit   = UP366RebindSymbol(i, "exit",   (void *)up366_hook_exit,   &n);
        if (!g_orig__exit)  g_orig__exit  = UP366RebindSymbol(i, "_exit",  (void *)up366_hook__exit,  &n);
        if (!g_orig_abort)  g_orig_abort  = UP366RebindSymbol(i, "abort",  (void *)up366_hook_abort,  &n);
        if (!g_orig_syscall) g_orig_syscall = UP366RebindSymbol(i, "syscall", (void *)up366_hook_syscall, &n);
        if (!g_orig_raise)  g_orig_raise  = UP366RebindSymbol(i, "raise",  (void *)up366_hook_raise,  &n);
        if (!g_orig_objc_terminate) g_orig_objc_terminate =
            UP366RebindSymbol(i, "objc_terminate", (void *)up366_hook_objc_terminate, &n);
    }
    g_orig_UIApplicationMain = UP366RebindSymbol(0, "UIApplicationMain",
                                                 (void *)up366_hook_UIApplicationMain, NULL);
    g_orig_pool_push = UP366RebindSymbol(0, "objc_autoreleasePoolPush",
                                         (void *)up366_hook_pool_push, NULL);
    NSLog(@"[UP366-DIAG] fishhook exit=%s _exit=%s abort=%s syscall=%s raise=%s objc_terminate=%s UIAppMain=%s",
          g_orig_exit ? "ok" : "FAIL",
          g_orig__exit ? "ok" : "FAIL",
          g_orig_abort ? "ok" : "FAIL",
          g_orig_syscall ? "ok" : "FAIL",
          g_orig_raise ? "ok" : "FAIL",
          g_orig_objc_terminate ? "ok" : "FAIL",
          g_orig_UIApplicationMain ? "ok" : "FAIL");
}

// ------------------------------------------------------------------ ObjC lifecycle probes

static void UP366DiagLogStack(const char *tag) {
    NSLog(@"[UP366-DIAG] %s\n%@", tag, [NSThread callStackSymbols]);
}

static uint64_t UP366FileAddr(IMP imp);
static const char *UP366ImageName(IMP imp);

static void UP366ProbeVoidObj(id self, SEL _cmd, id arg) {
    IMP orig = UP366OriginalIMPForInstanceSelector(object_getClass(self), _cmd);
    NSLog(@"[UP366-DIAG] LIFECYCLE %s %s origImp=%p fileVmAddr=0x%llx image=%s",
          class_getName(object_getClass(self)), sel_getName(_cmd),
          orig, (unsigned long long)UP366FileAddr(orig), UP366ImageName(orig));
    if (orig) ((void (*)(id, SEL, id))orig)(self, _cmd, arg);
    NSLog(@"[UP366-DIAG] after %s: app.windows=%lu",
          sel_getName(_cmd), (unsigned long)[UIApplication sharedApplication].windows.count);
}

static void UP366ProbeTerminate(id self, SEL _cmd, int status) {
    NSLog(@"[UP366-DIAG] !!!!! _terminateWithStatus:%d", status);
    UP366DiagLogStack("terminate stack:");
    IMP orig = UP366OriginalIMPForInstanceSelector(object_getClass(self), _cmd);
    if (orig) ((void (*)(id, SEL, int))orig)(self, _cmd, status);
}

// 把 IMP 换算成文件内 vmaddr（减去所属 image 的 slide），便于离线反汇编。
static uint64_t UP366FileAddr(IMP imp) {
    if (imp == NULL) return 0;
    Dl_info info;
    if (dladdr((void *)imp, &info) == 0 || info.dli_fbase == NULL) return (uint64_t)imp;
    return (uint64_t)imp - (uint64_t)info.dli_fbase;
}

static const char *UP366ImageName(IMP imp) {
    if (imp == NULL) return "?";
    Dl_info info;
    if (dladdr((void *)imp, &info) == 0 || info.dli_fname == NULL) return "?";
    return info.dli_fname;
}

static void UP366ProbeSceneConnect(id self, SEL _cmd, id scene, id session, id options) {
    IMP orig = UP366OriginalIMPForInstanceSelector(object_getClass(self), _cmd);
    NSLog(@"[UP366-DIAG] LIFECYCLE %s %s  origImp=%p fileVmAddr=0x%llx",
          class_getName(object_getClass(self)), sel_getName(_cmd),
          orig, (unsigned long long)UP366FileAddr(orig));
    if (orig) ((void (*)(id, SEL, id, id, id))orig)(self, _cmd, scene, session, options);
    // 场景回调返回后，检查是否创建了主窗口
    NSLog(@"[UP366-DIAG] after %s: scene.windows=%lu, app.windows=%lu",
          sel_getName(_cmd),
          (unsigned long)[scene windows].count,
          (unsigned long)[UIApplication sharedApplication].windows.count);
}

static void UP366ProbeDidFinishLaunching(id self, SEL _cmd, id app, id options) {
    IMP orig = UP366OriginalIMPForInstanceSelector(object_getClass(self), _cmd);
    NSLog(@"[UP366-DIAG] LIFECYCLE %s didFinishLaunching origImp=%p fileVmAddr=0x%llx image=%s",
          class_getName(object_getClass(self)), orig, (unsigned long long)UP366FileAddr(orig),
          UP366ImageName(orig));
    if (orig) ((void (*)(id, SEL, id, id))orig)(self, _cmd, app, options);
    NSLog(@"[UP366-DIAG] after didFinishLaunching: app.windows=%lu",
          (unsigned long)[UIApplication sharedApplication].windows.count);
}

// ------------------------------------------------------------------ jailbreak probe

static BOOL UP366JailBreakProbe(id self, SEL _cmd) {
    NSLog(@"[UP366-DIAG] jailbreak-check %s %s -> forcing NO",
          class_getName(object_getClass(self)), sel_getName(_cmd));
    UP366DiagLogStack("jailbreak stack:");
    return NO;
}

// ------------------------------------------------------------------ +load probe
//
// The runtime invokes +load through the metaclass method list (class_getLoadMethod),
// so method_setImplementation on the +load Method is honored.  We re-route every
// +load through this probe to (a) trace the +load order and (b) neutralise TXAnti.
//
// Re-entrancy guard: some SDK +load methods re-invoke +load on themselves or on
// sibling classes via objc_msgSend; without a guard that turns into unbounded
// recursion and a stack-overflow (SIGSEGV).  We track the in-progress class stack
// and bail out if we would re-enter the same class.

static Class gLoadStack[256];
static int  gLoadStackTop = 0;

static BOOL up366_load_in_stack(Class c) {
    for (int i = 0; i < gLoadStackTop; i++) {
        if (gLoadStack[i] == c) return YES;
    }
    return NO;
}

static void up366_probe_load(id self, SEL _cmd) {
    Class cls = object_getClass(self);
    const char *clsName = class_getName(cls);

    if (up366_load_in_stack(cls)) {
        up366_wlog("[UP366-DIAG] +[%s load] REENTRANCY (skipping re-entry)\n", clsName);
        return;
    }

    up366_wlog("[UP366-DIAG] +[%s load] CALLED\n", clsName);

    if (gLoadStackTop < 256) gLoadStack[gLoadStackTop++] = cls;
    IMP orig = UP366OriginalIMPForInstanceSelector(cls, _cmd);
    if (orig && orig != (IMP)up366_probe_load) {
        ((void (*)(id, SEL))orig)(self, _cmd);
    }
    if (gLoadStackTop > 0) gLoadStackTop--;

    up366_wlog("[UP366-DIAG] +[%s load] RETURNED\n", clsName);
}

static void UP366DiagHookLoadMethods(void) {
    // 只处理 TXAnti。反篡改的退出点(内联 svc #0x80 系统调用)已由
    // patch_antitamper.py 在二进制层面改成 NOP, 所以这里不再跳过 +load,
    // 而是让它正常跑(保留合法初始化), 仅用 probe 记录 CALLED/RETURNED 确认它
    // 能正常返回(不再退出)。全量 swizzle 会引入 +load 重入/二次调用风险, 故只 hook TXAnti。
    Class txanti = NSClassFromString(@"TXAnti");
    if (txanti == Nil) {
        up366_wlog("[UP366-DIAG] TXAnti class NOT found\n");
        return;
    }

    // 记录 TXAnti 原始 +load imp（swizzle 之前）
    IMP origImp = class_getMethodImplementation(object_getClass(txanti), @selector(load));
    const char *imgName = class_getImageName(txanti);
    intptr_t tslide = 0;
    uint32_t ic = _dyld_image_count();
    for (uint32_t i = 0; i < ic; i++) {
        if (strcmp(_dyld_get_image_name(i), imgName) == 0) {
            tslide = _dyld_get_image_vmaddr_slide(i);
            break;
        }
    }
    up366_wlog("[UP366-DIAG] TXAnti ORIG +load imp=%p image=%s fileVmAddr=0x%llx\n",
               origImp, imgName ? imgName : "?", (unsigned long long)((uintptr_t)origImp - tslide));

    BOOL ok = UP366SwizzleClass(txanti, @selector(load), (IMP)up366_probe_load, NULL);
    up366_wlog("[UP366-DIAG] hook +[TXAnti load] -> %s\n", ok ? "OK" : "FAILED");
}

// ------------------------------------------------------------------ UI tree dump

static int gUIDumpCount = 0;
#define UP366_DUMP_CAP 220

static void UP366DumpView(UIView *v, int depth) {
    if (v == nil || gUIDumpCount >= UP366_DUMP_CAP || depth > 12) return;
    gUIDumpCount++;
    NSString *indent = [@"" stringByPaddingToLength:(NSUInteger)depth * 2
                                        withString:@" " startingAtIndex:0];
    UIColor *c = v.backgroundColor;
    const CGFloat *rgba = CGColorGetComponents(c.CGColor);
    NSString *bg = c ? [NSString stringWithFormat:@"(%.2f,%.2f,%.2f,a%.2f)",
                        rgba[0], rgba[1], rgba[2], CGColorGetAlpha(c.CGColor)] : @"nil";
    NSLog(@"[UP366-UI] %@%@ f=%@ bg=%@ hid=%d a=%.2f opaque=%d",
          indent, NSStringFromClass([v class]), NSStringFromCGRect(v.frame),
          bg, v.hidden, v.alpha, v.opaque);
    for (UIView *sub in v.subviews) UP366DumpView(sub, depth + 1);
}

static void UP366DumpVC(UIViewController *vc, int depth) {
    if (vc == nil || gUIDumpCount >= UP366_DUMP_CAP || depth > 10) return;
    NSString *indent = [@"" stringByPaddingToLength:(NSUInteger)depth * 2
                                        withString:@" " startingAtIndex:0];
    NSLog(@"[UP366-UI] %@VC %@ (view=%@, loaded=%d, parent=%@)",
          indent, NSStringFromClass([vc class]),
          vc.isViewLoaded ? NSStringFromClass([vc.view class]) : @"-",
          vc.isViewLoaded,
          vc.parentViewController ? NSStringFromClass([vc.parentViewController class]) : @"-");
    if (vc.isViewLoaded) UP366DumpView(vc.view, depth + 1);
    if (vc.presentedViewController) {
        NSLog(@"[UP366-UI] %@  -> presented:", indent);
        UP366DumpVC(vc.presentedViewController, depth + 1);
    }
    for (UIViewController *child in vc.childViewControllers) UP366DumpVC(child, depth + 1);
}

static void UP366DumpUI(void) {
    gUIDumpCount = 0;
    NSArray<UIWindow *> *wins = [UIApplication sharedApplication].windows;
    NSLog(@"[UP366-UI] ===== UI DUMP (%lu windows) =====", (unsigned long)wins.count);
    for (UIWindow *w in wins) {
        NSLog(@"[UP366-UI] WINDOW %@ f=%@ hid=%d level=%.0f key=%d scene=%@",
              NSStringFromClass([w class]), NSStringFromCGRect(w.frame),
              w.hidden, w.windowLevel, w.isKeyWindow, w.windowScene ? @"yes" : @"no");
        if (w.rootViewController) {
            UP366DumpVC(w.rootViewController, 1);
        } else {
            UP366DumpView(w, 1);
        }
    }
    NSLog(@"[UP366-UI] ===== UI DUMP END =====");
}

// ------------------------------------------------------------------ 可疑类/方法 dump

static void UP366DumpClassMethods(Class cls, BOOL isMeta) {
    unsigned int count = 0;
    Method *methods = class_copyMethodList(cls, &count);
    for (unsigned i = 0; i < count; i++) {
        SEL sel = method_getName(methods[i]);
        IMP imp = method_getImplementation(methods[i]);
        up366_wlog("    %c[%s %s] imp=%p fileVmAddr=0x%llx image=%s\n",
                   isMeta ? '+' : '-',
                   class_getName(cls), sel_getName(sel), imp,
                   (unsigned long long)UP366FileAddr(imp), UP366ImageName(imp));
    }
    if (methods) free(methods);
}

static void UP366DumpSuspiciousClasses(void) {
    unsigned int count = 0;
    Class *all = objc_copyClassList(&count);
    const char *keywords[] = {"Anti", "Sign", "Verify", "Check", "Integrity",
                              "Protect", "Jailbreak", "JailBreak", "Tamper", "Crack"};
    for (unsigned i = 0; i < count; i++) {
        Class cls = all[i];
        const char *name = class_getName(cls);
        int hit = 0;
        for (unsigned k = 0; k < sizeof(keywords) / sizeof(keywords[0]); k++) {
            if (strstr(name, keywords[k])) { hit = 1; break; }
        }
        if (!hit) continue;
        up366_wlog("[UP366-DIAG] SUSPICIOUS CLASS %s (image=%s)\n",
                   name, class_getImageName(cls) ? class_getImageName(cls) : "?");
        UP366DumpClassMethods(cls, NO);
        UP366DumpClassMethods(object_getClass(cls), YES);
    }
    free(all);
}

// ------------------------------------------------------------------ UIWindow creation probe

static id UP366WindowInitScene(id self, SEL _cmd, id scene) {
    NSLog(@"[UP366-DIAG] >>> UIWindow initWithWindowScene: cls=%s scene=%@\n%@",
          class_getName(object_getClass(self)), scene, [NSThread callStackSymbols]);
    IMP orig = UP366OriginalIMPForInstanceSelector([UIWindow class], _cmd);
    if (orig) return ((id (*)(id, SEL, id))orig)(self, _cmd, scene);
    return nil;
}

static id UP366WindowInitFrame(id self, SEL _cmd, CGRect frame) {
    NSLog(@"[UP366-DIAG] >>> UIWindow initWithFrame: cls=%s\n%@",
          class_getName(object_getClass(self)), [NSThread callStackSymbols]);
    IMP orig = UP366OriginalIMPForInstanceSelector([UIWindow class], _cmd);
    if (orig) return ((id (*)(id, SEL, CGRect))orig)(self, _cmd, frame);
    return nil;
}

// ------------------------------------------------------------------ setup

void UP366DiagHookLifecycle(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // app delegate
        unsigned int count = 0;
        Class *all = objc_copyClassList(&count);
        for (unsigned i = 0; i < count; i++) {
            Class cls = all[i];
            Method m = class_getInstanceMethod(cls, @selector(application:didFinishLaunchingWithOptions:));
            if (m != NULL) {
                if (method_getImplementation(m) != (IMP)UP366ProbeDidFinishLaunching) {
                    UP366SwizzleInstance(cls,
                        @selector(application:didFinishLaunchingWithOptions:),
                        (IMP)UP366ProbeDidFinishLaunching, NULL);
                    NSLog(@"[UP366-DIAG] hooked -[%s application:didFinishLaunchingWithOptions:]",
                          class_getName(cls));
                }
            }
            Method m2 = class_getInstanceMethod(cls, @selector(applicationWillTerminate:));
            if (m2 != NULL) {
                if (method_getImplementation(m2) != (IMP)UP366ProbeVoidObj) {
                    UP366SwizzleInstance(cls, @selector(applicationWillTerminate:),
                                         (IMP)UP366ProbeVoidObj, NULL);
                    NSLog(@"[UP366-DIAG] hooked -[%s applicationWillTerminate:]", class_getName(cls));
                }
            }
        }
        free(all);

        // scene delegate lifecycle
        Class sceneCls = NSClassFromString(@"TXSceneDelegate");
        if (sceneCls) {
            UP366SwizzleInstance(sceneCls, @selector(sceneDidBecomeActive:),
                                 (IMP)UP366ProbeVoidObj, NULL);
            UP366SwizzleInstance(sceneCls, @selector(sceneWillEnterForeground:),
                                 (IMP)UP366ProbeVoidObj, NULL);
            UP366SwizzleInstance(sceneCls,
                                 @selector(scene:willConnectToSession:options:),
                                 (IMP)UP366ProbeSceneConnect, NULL);
            NSLog(@"[UP366-DIAG] hooked TXSceneDelegate lifecycle");
        } else {
            NSLog(@"[UP366-DIAG] TXSceneDelegate class NOT found");
        }

        // UIWindow 创建探针：定位窗口到底在哪被创建（是否被跳过）。
        UP366SwizzleInstance([UIWindow class], @selector(initWithWindowScene:),
                             (IMP)UP366WindowInitScene, NULL);
        UP366SwizzleInstance([UIWindow class], @selector(initWithFrame:),
                             (IMP)UP366WindowInitFrame, NULL);
        NSLog(@"[UP366-DIAG] hooked UIWindow initWithWindowScene:/initWithFrame:");

        // UIApplication termination
        SEL termSel = NSSelectorFromString(@"_terminateWithStatus:");
        if ([UIApplication instancesRespondToSelector:termSel]) {
            UP366SwizzleInstance([UIApplication class], termSel,
                                 (IMP)UP366ProbeTerminate, NULL);
            NSLog(@"[UP366-DIAG] hooked UIApplication _terminateWithStatus:");
        }

        // jailbreak checks
        const char *sels[] = {"isDeviceJailBreak", "isJailBreak", "isJailbreak", "isDeviceBlackList"};
        unsigned int count2 = 0;
        Class *all2 = objc_copyClassList(&count2);
        int jb = 0;
        for (unsigned i = 0; i < count2; i++) {
            Class cls = all2[i];
            for (int j = 0; j < 4; j++) {
                SEL sel = sel_registerName(sels[j]);
                Method m = class_getInstanceMethod(cls, sel);
                if (m == NULL) continue;
                if (method_getImplementation(m) == (IMP)UP366JailBreakProbe) continue;
                method_setImplementation(m, (IMP)UP366JailBreakProbe);
                jb++;
                NSLog(@"[UP366-DIAG] hooked -[%s %s]", class_getName(cls), sels[j]);
            }
        }
        free(all2);
        NSLog(@"[UP366-DIAG] all diag hooks installed (fishhook-exit + lifecycle + jailbreak=%d)", jb);
    });
}

// ------------------------------------------------------------------ App Group probe
//
// 天学网把登录态/资源缓存在 App Group 容器 group.impush 里(原始 entitlements 里
// com.apple.security.application-groups = [group.impush])。重签后(免费个人账号)描述文件
// 没有这个 entitlement, 容器访问会失败, 导致数据每次启动都丢。这里打印实际返回值验证。

static void UP366DiagAppGroup(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSURL *grp = [fm containerURLForSecurityApplicationGroupIdentifier:@"group.impush"];
    NSUserDefaults *suite = [[NSUserDefaults alloc] initWithSuiteName:@"group.impush"];
    NSString *home = NSHomeDirectory();
    NSArray<NSString *> *docs = NSSearchPathForDirectoriesInDomains(
        NSDocumentDirectory, NSUserDomainMask, YES);
    NSArray<NSString *> *appSupport = NSSearchPathForDirectoriesInDomains(
        NSApplicationSupportDirectory, NSUserDomainMask, YES);

    // 列出沙盒 Library 下的目录, 观察数据到底有没有落盘
    NSString *lib = [home stringByAppendingPathComponent:@"Library"];
    NSArray *libChildren = [fm contentsOfDirectoryAtPath:lib error:nil] ?: @[];

    // 尝试读 group.impush 里的一个 key (登录态可能存这里)
    id suiteToken = suite ? [suite objectForKey:@"access_token"] : nil;
    id suiteLogin = suite ? [suite objectForKey:@"isLogin"] : nil;

    up366_wlog("[UP366-DIAG] ==== App Group probe ====\n");
    up366_wlog("[UP366-DIAG] home=%s\n", home.UTF8String);
    up366_wlog("[UP366-DIAG] containerURL(group.impush)=%s\n",
               grp.path.UTF8String ?: "(nil)");
    up366_wlog("[UP366-DIAG] NSUserDefaults(suite group.impush)=%s\n",
               suite ? "created" : "(nil)");
    up366_wlog("[UP366-DIAG] suite access_token=%s isLogin=%s\n",
               suiteToken ? "yes" : "(nil)", suiteLogin ? "yes" : "(nil)");
    up366_wlog("[UP366-DIAG] Documents=%s\n",
               docs.firstObject.UTF8String ?: "(nil)");
    up366_wlog("[UP366-DIAG] AppSupport=%s\n",
               appSupport.firstObject.UTF8String ?: "(nil)");
    for (NSString *child in libChildren) {
        up366_wlog("[UP366-DIAG]   Library/%s\n", child.UTF8String);
    }
    up366_wlog("[UP366-DIAG] ==== end App Group probe ====\n");
}

__attribute__((constructor)) static void UP366DiagLoad(void) {
    up366_wlog("[UP366-DIAG] diagnostic loaded (constructor)\n");
    UP366DiagHookTrap();
    UP366DiagHookExit();
    UP366DiagHookLoadMethods();
    UP366DiagHookLifecycle();
    UP366DumpSuspiciousClasses();

    // 延迟到主 RunLoop 起来后再 probe App Group(构造阶段主线程可能还没准备好)
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ UP366DiagAppGroup(); });

    // 延迟 dump UI 树：启动后 3s / 8s / 15s 各一次，观察黑屏是否随时间变化
    // （例如 WebView 稍后加载成功 / 根控制器稍后才挂上）。
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ UP366DumpUI(); });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(8.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ UP366DumpUI(); });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(15.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ UP366DumpUI(); });
}
