package io.github.adkimsm.up366.hook;

import android.app.Application;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.net.ProxyInfo;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.webkit.WebView;

import java.lang.reflect.InvocationHandler;
import java.lang.reflect.Method;
import java.util.concurrent.Executor;

import de.robv.android.xposed.XC_MethodHook;
import de.robv.android.xposed.XposedBridge;

/**
 * Applies the panel proxy to the WebView network stack.
 *
 * <p>WebView runs Chromium with its own network stack, so {@code ProxySelector} and the OkHttp
 * hooks do not reach it. Chromium offers exactly one supported, process-wide, live mechanism:
 * {@code ProxyController.setProxyOverride}. It is reached here in two ways, both without touching
 * a single Chromium class (which is what used to trap inside the WebView native glue and kill the
 * app):
 *
 * <ol>
 *   <li>the app's own {@code androidx.webkit.ProxyController}, when the APK bundles it;
 *   <li>otherwise the support-library glue from the WebView APK itself:
 *       {@link WebView#getWebViewClassLoader()} →
 *       {@code SupportLibReflectionUtil.createWebViewProviderFactory()} →
 *       {@code WebViewProviderFactoryBoundaryInterface#getProxyController()}.
 * </ol>
 *
 * <p>No {@code WebView.<init>}, {@code WebViewFactory} or {@code org.chromium.net.*} hook is
 * installed: merely creating a WebView cannot execute module code. The override is pushed when the
 * panel changes, shortly after startup when the proxy is already enabled, and again (bounded) when
 * an Activity comes to the foreground so a Chromium that started later still picks it up.
 *
 * <p>Chromium also reads the {@code http.proxyHost}/{@code https.proxyHost} system properties at
 * startup ({@code ProxyConfigServiceAndroid} → {@code ProxyChangeListener.getProperty()}), which
 * {@link ProxyHelper} already sets before any WebView exists; that covers the cold-start case even
 * if the override call is unavailable.
 */
final class WebViewProxy {
    /** In-app broadcast so every process of the target app applies a panel change immediately. */
    private static final String ACTION_PROXY_UPDATED = "io.github.adkimsm.up366.PROXY_UPDATED";

    private static final String GLUE_ENTRY =
            "org.chromium.support_lib_glue.SupportLibReflectionUtil";
    private static final String FACTORY_INTERFACE =
            "org.chromium.support_lib_boundary.WebViewProviderFactoryBoundaryInterface";
    private static final String PROXY_INTERFACE =
            "org.chromium.support_lib_boundary.ProxyControllerBoundaryInterface";

    private static final String ANDROIDX_CONTROLLER = "androidx.webkit.ProxyController";
    private static final String ANDROIDX_CONFIG = "androidx.webkit.ProxyConfig";

    private static final Executor MAIN_EXECUTOR = new Executor() {
        @Override
        public void execute(Runnable command) {
            if (command == null) return;
            if (Looper.myLooper() == Looper.getMainLooper()) {
                command.run();
                return;
            }
            new Handler(Looper.getMainLooper()).post(command);
        }
    };

    /** The proxy API wants a completion callback; the module does not need one. */
    private static final Runnable NO_OP = new Runnable() {
        @Override
        public void run() {
        }
    };

    private static final int MAX_RESUME_PUSHES = 3;
    private static final int MAX_TRANSIENT_RETRIES = 4;

    private static volatile Context context;
    private static volatile String processName;
    private static volatile boolean installed;
    private static volatile boolean mainProcess;
    private static volatile BroadcastReceiver updateReceiver;

    private static volatile boolean desiredEnabled;
    private static volatile String desiredHost = "";
    private static volatile int desiredPort;

    private static volatile boolean applied;
    private static volatile String appliedHost = "";
    private static volatile int appliedPort;

    /** Chosen transport to the WebView proxy API, resolved lazily on the first push. */
    private static volatile Route route;
    private static volatile boolean routeUnavailable;
    private static volatile boolean legacyHooked;

    private static int resumePushes;
    private static int transientRetries;
    private static volatile boolean forceNext;
    private static volatile boolean pushScheduled;

    private WebViewProxy() {}

    static void install(Context value, ClassLoader loader) {
        if (value == null) return;
        Context app = value.getApplicationContext();
        context = app != null ? app : value;
        mainProcess = isMainProcess(context);
        synchronized (WebViewProxy.class) {
            if (installed) return;
            installed = true;
            // Nothing provider-specific is installed here: merely creating a WebView must never
            // execute module code. The proxy route is resolved lazily on the first push, and the
            // deprecated android.net.Proxy hooks are only installed if no route exists at all.
            registerUpdateReceiver(context);
        }
    }

    /**
     * Stores the desired state and schedules a push on the UI thread. Returns {@code false} only
     * when the WebView proxy cannot be applied (unusable address or no usable API).
     */
    static boolean apply(boolean enabled, String host, int port) {
        desiredEnabled = enabled;
        desiredHost = host == null ? "" : host;
        desiredPort = port;
        if (enabled && (desiredHost.isEmpty() || desiredPort <= 0 || desiredPort > 65535)) {
            return false;
        }
        if (!installed) return true;
        // A WebView lives in the main process (the renderer/sandbox process has no app WebView).
        // Pushing from the push service would only force Chromium to start there for nothing.
        if (!mainProcess) return true;
        if (routeUnavailable) return false;
        if (enabled || applied) schedulePush();
        return true;
    }

    /**
     * Re-asserts the override when the user actually brings an Activity to the front. Chromium may
     * not have been running yet when the startup push happened, and a WebView process restart
     * drops the process-wide override. Cheap, and touches only the public proxy API.
     */
    static void onForegroundActivity() {
        if (!installed || !desiredEnabled || routeUnavailable) return;
        // An Activity only exists in a UI process, so this is a cheap correctness net even if the
        // process-name check above guessed wrong.
        if (resumePushes >= MAX_RESUME_PUSHES) return;
        resumePushes++;
        forceNext = true;
        schedulePush(0L);
    }

    /**
     * Tells the other processes of the target app that the proxy configuration changed. They
     * re-read SharedPreferences and update their own Java stacks; only the main process owns a
     * WebView proxy controller.
     */
    static void notifyChanged(Context value) {
        Context ctx = value == null ? null : value.getApplicationContext();
        if (ctx == null) ctx = value;
        if (ctx == null) return;
        try {
            Intent intent = new Intent(ACTION_PROXY_UPDATED).setPackage(ctx.getPackageName());
            ctx.sendBroadcast(intent);
        } catch (Throwable error) {
            LogSink.error("webview_proxy_notify", error);
        }
    }

    /**
     * Registers a process-local receiver so a panel change in the UI process reaches every other
     * process of the target app (push/web/remote) without waiting for a restart. The broadcast is
     * package-scoped and not exported.
     */
    private static void registerUpdateReceiver(Context value) {
        Context ctx = value == null ? null : value.getApplicationContext();
        if (ctx == null) ctx = value;
        if (ctx == null) return;
        synchronized (WebViewProxy.class) {
            if (updateReceiver != null) return;
            BroadcastReceiver receiver = new BroadcastReceiver() {
                @Override
                public void onReceive(Context source, Intent intent) {
                    if (intent == null || !ACTION_PROXY_UPDATED.equals(intent.getAction())) return;
                    Context local = source != null ? source : context;
                    if (local != null) {
                        ProxyHelper.apply(Config.proxyEnabled(local), Config.proxyHost(local),
                                Config.proxyPort(local));
                    }
                }
            };
            try {
                IntentFilter filter = new IntentFilter(ACTION_PROXY_UPDATED);
                if (Build.VERSION.SDK_INT >= 33) {
                    ctx.registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED);
                } else {
                    ctx.registerReceiver(receiver, filter);
                }
                updateReceiver = receiver;
            } catch (Throwable error) {
                LogSink.error("webview_proxy_receiver", error);
            }
        }
    }

    /**
     * Records the process name reported by the loader. This is cheaper and more reliable than
     * {@link Application#getProcessName()} before {@code Application.attach()}, and it lets the
     * push service be excluded deterministically.
     */
    static void setProcessName(String name) {
        if (name != null && !name.isEmpty()) processName = name;
    }

    private static boolean isMainProcess(Context ctx) {
        String name = processName;
        if (name == null || name.isEmpty()) {
            try {
                if (Build.VERSION.SDK_INT >= 28) name = Application.getProcessName();
            } catch (Throwable ignored) {
                // Fall back to the conservative "this is the main process" answer.
            }
        }
        String pkg = null;
        if (ctx != null) {
            pkg = ctx.getPackageName();
        }
        if (name != null && !name.isEmpty()) {
            return pkg == null || name.equals(pkg);
        }
        return true;
    }

    private static void schedulePush() {
        // The first push may start Chromium and is deferred a little so it never lands inside
        // Application.attach()/onCreate(). Later panel changes are posted right away.
        schedulePush(applied ? 0L : 1_500L);
    }

    private static void schedulePush(long delay) {
        final long delayMs = Math.max(0L, delay);
        synchronized (WebViewProxy.class) {
            if (pushScheduled) return;
            pushScheduled = true;
        }
        try {
            // Always post: pushing may load Chromium, which must never run inside
            // Application.attach() or inside a broadcast receiver.
            boolean posted = new Handler(Looper.getMainLooper()).postDelayed(new Runnable() {
                @Override
                public void run() {
                    synchronized (WebViewProxy.class) {
                        pushScheduled = false;
                    }
                    try {
                        push();
                    } catch (Throwable error) {
                        LogSink.error("webview_proxy_push", error);
                    }
                }
            }, delayMs);
            if (!posted) throw new IllegalStateException("handler_rejected");
        } catch (Throwable error) {
            synchronized (WebViewProxy.class) {
                pushScheduled = false;
            }
            LogSink.error("webview_proxy_schedule", error);
        }
    }

    /** Must run on the UI thread. Applies the desired state only when it actually changed. */
    private static void push() {
        boolean enabled = desiredEnabled;
        String host = desiredHost;
        int port = desiredPort;

        if (!enabled) {
            if (!applied) return;
            Route active = route;
            if (active == null) return;
            try {
                active.clear();
                applied = false;
                appliedHost = "";
                appliedPort = 0;
            } catch (Throwable error) {
                LogSink.error("webview_proxy_clear", error);
            }
            return;
        }

        boolean forced = forceNext;
        forceNext = false;
        if (!forced && applied && appliedPort == port && appliedHost.equals(host)) {
            return;
        }
        Route active = route;
        if (active == null) {
            active = ensureRoute();
            if (active == null) {
                if (!routeUnavailable) retryLater();
                return;
            }
        }

        try {
            active.set(host, port);
            applied = true;
            appliedHost = host;
            appliedPort = port;
            transientRetries = 0;
        } catch (Throwable error) {
            LogSink.error("webview_proxy_set", error);
            retryLater();
        }
    }

    /** Bounded retry for a transient failure; never floods the main thread. */
    private static void retryLater() {
        if (transientRetries >= MAX_TRANSIENT_RETRIES) return;
        transientRetries++;
        schedulePush(3_000L);
    }

    // ------------------------------------------------------------------ route resolution

    /**
     * Resolves one working transport to {@code ProxyController}. The app's own androidx.webkit is
     * preferred because every class then comes from a single class loader; the raw glue is used
     * when the APK does not bundle that API.
     */
    private static Route ensureRoute() {
        Route current = route;
        if (current != null) return current;
        synchronized (WebViewProxy.class) {
            if (route != null) return route;
            if (routeUnavailable) return null;

            boolean permanent = true;
            try {
                Route androidX = createAndroidxRoute();
                if (androidX != null) {
                    route = androidX;
                    return route;
                }
            } catch (Throwable error) {
                permanent = isPermanent(error);
            }

            try {
                Route glue = createGlueRoute();
                if (glue != null) {
                    route = glue;
                    return route;
                }
            } catch (Throwable error) {
                permanent = permanent && isPermanent(error);
            }

            if (permanent) {
                routeUnavailable = true;
                // Last resort for pre-Chromium WebViews and vendor builds.
                hookLegacyProxy();
            }
            return null;
        }
    }

    /**
     * {@code androidx.webkit.ProxyController.getInstance().setProxyOverride(ProxyConfig, ...)}.
     * The app bundles androidx.webkit (its own code calls {@code WebViewCompat}), so this usually
     * exists and keeps every reflective call inside the app's class loader.
     */
    private static Route createAndroidxRoute() throws Throwable {
        if (context == null) return null;
        ClassLoader loader = context.getClassLoader();
        if (loader == null) return null;
        final Class<?> controllerClass;
        try {
            controllerClass = Class.forName(ANDROIDX_CONTROLLER, false, loader);
        } catch (ClassNotFoundException missing) {
            // androidx.webkit without ProxyController (older than 1.5.0).
            return null;
        }
        final Class<?> configClass = Class.forName(ANDROIDX_CONFIG, false, loader);
        final Class<?> builderClass = Class.forName(ANDROIDX_CONFIG + "$Builder", false, loader);

        final Object controller = controllerClass.getMethod("getInstance").invoke(null);
        if (controller == null) return null;

        final java.lang.reflect.Constructor<?> builderCtor = builderClass.getConstructor();
        final Method addProxyRule = builderClass.getMethod("addProxyRule", String.class);
        final Method addBypassRule = builderClass.getMethod("addBypassRule", String.class);
        final Method build = builderClass.getMethod("build");
        final Method set = controllerClass.getMethod("setProxyOverride",
                configClass, Executor.class, Runnable.class);
        final Method clear = controllerClass.getMethod("clearProxyOverride",
                Executor.class, Runnable.class);

        return new Route() {
            @Override
            void set(String host, int port) throws Throwable {
                Object builder = builderCtor.newInstance();
                addProxyRule.invoke(builder, proxyUrl(host, port));
                for (String bypass : BYPASS) addBypassRule.invoke(builder, bypass);
                Object config = build.invoke(builder);
                set.invoke(controller, config, MAIN_EXECUTOR, NO_OP);
            }

            @Override
            void clear() throws Throwable {
                clear.invoke(controller, MAIN_EXECUTOR, NO_OP);
            }
        };
    }

    /**
     * Raw support-library glue from the WebView APK. Mirrors what androidx.webkit does internally:
     * the glue factory is an {@link InvocationHandler}, and so is its proxy controller.
     */
    private static Route createGlueRoute() throws Throwable {
        final ClassLoader loader = webViewClassLoader();
        if (loader == null) {
            throw new IllegalStateException("webview_class_loader_unavailable");
        }

        Class<?> entry = Class.forName(GLUE_ENTRY, false, loader);
        Object factory = entry.getDeclaredMethod("createWebViewProviderFactory").invoke(null);
        if (!(factory instanceof InvocationHandler)) {
            throw new IllegalStateException("glue factory is not an InvocationHandler");
        }

        Class<?> factoryInterface = Class.forName(FACTORY_INTERFACE, false, loader);
        Object controller = ((InvocationHandler) factory)
                .invoke(null, factoryInterface.getMethod("getProxyController"), null);
        if (!(controller instanceof InvocationHandler)) {
            throw new IllegalStateException("proxy controller is not an InvocationHandler");
        }

        Class<?> proxyInterface = Class.forName(PROXY_INTERFACE, false, loader);
        final Method set = proxyInterface.getMethod("setProxyOverride", String[][].class,
                String[].class, Runnable.class, Executor.class);
        final Method clear = proxyInterface.getMethod("clearProxyOverride", Runnable.class,
                Executor.class);
        final InvocationHandler handler = (InvocationHandler) controller;

        return new Route() {
            @Override
            void set(String host, int port) throws Throwable {
                set.invoke(handler, new String[][]{{null, proxyUrl(host, port)}}, BYPASS,
                        NO_OP, MAIN_EXECUTOR);
            }

            @Override
            void clear() throws Throwable {
                clear.invoke(handler, NO_OP, MAIN_EXECUTOR);
            }
        };
    }

    private static final String[] BYPASS = new String[]{"localhost", "127.0.0.1", "[::1]"};

    /** One resolved transport to the WebView proxy API. */
    private abstract static class Route {
        abstract void set(String host, int port) throws Throwable;

        abstract void clear() throws Throwable;
    }

    /** Missing glue is permanent; a not-yet-initialised provider is not. */
    private static boolean isPermanent(Throwable error) {
        return error instanceof ClassNotFoundException
                || error instanceof NoSuchMethodException
                || error instanceof NoClassDefFoundError;
    }

    private static ClassLoader webViewClassLoader() {
        if (Build.VERSION.SDK_INT < 28) return null;
        try {
            // Public API since API 28; it loads the WebView provider, so only call it while a
            // proxy is being pushed.
            return WebView.getWebViewClassLoader();
        } catch (Throwable error) {
            return null;
        }
    }

    private static String proxyUrl(String host, int port) {
        String value = host == null ? "" : host.trim();
        while (value.endsWith("/")) value = value.substring(0, value.length() - 1);
        if (value.startsWith("http://") || value.startsWith("https://")
                || value.startsWith("socks://") || value.startsWith("socks4://")
                || value.startsWith("socks5://")) {
            return value;
        }
        return "http://" + value + ":" + port;
    }

    // ------------------------------------------------------------------ legacy WebView

    /**
     * Very old providers read the deprecated {@code android.net.Proxy} helpers instead of the
     * Chromium service. They are plain static getters, cheap to hook, and only installed when no
     * modern route exists.
     */
    private static void hookLegacyProxy() {
        synchronized (WebViewProxy.class) {
            if (legacyHooked) return;
            legacyHooked = true;
        }
        Class<?> proxy;
        try {
            proxy = Class.forName("android.net.Proxy");
        } catch (Throwable error) {
            return;
        }
        hookLegacyValue(proxy, "getDefaultHost", true);
        hookLegacyValue(proxy, "getHost", true);
        hookLegacyValue(proxy, "getDefaultPort", false);
        hookLegacyValue(proxy, "getPort", false);
        try {
            XposedBridge.hookAllMethods(proxy, "getProxy", new XC_MethodHook() {
                @Override
                protected void beforeHookedMethod(MethodHookParam param) {
                    if (!desiredEnabled || desiredHost.isEmpty() || desiredPort <= 0) return;
                    Class<?> returnType = ((Method) param.method).getReturnType();
                    if (returnType != ProxyInfo.class) return;
                    param.setResult(ProxyInfo.buildDirectProxy(desiredHost, desiredPort));
                }
            });
        } catch (Throwable ignored) {
            // Method not present on this platform.
        }
    }

    private static void hookLegacyValue(Class<?> proxy, String name, final boolean host) {
        try {
            XposedBridge.hookAllMethods(proxy, name, new XC_MethodHook() {
                @Override
                protected void beforeHookedMethod(MethodHookParam param) {
                    if (!desiredEnabled || desiredHost.isEmpty() || desiredPort <= 0) return;
                    if (host) {
                        param.setResult(desiredHost);
                    } else {
                        param.setResult(desiredPort);
                    }
                }
            });
        } catch (Throwable ignored) {
            // Method not present on this platform.
        }
    }
}
