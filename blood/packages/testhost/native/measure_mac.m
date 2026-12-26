// What blood/scripts/perf reads from the test host: when the process started as the kernel
// recorded it, how long the guard's constructor took, when each early frame was handed to Core
// Animation and what a screen reader could read in it, and which WebKit helpers work for the app.
// Nothing here changes what the app does; it only watches.
#include <stdint.h>
#include <pthread.h>
#include <time.h>
#include <unistd.h>
#include <dlfcn.h>
#include <sys/sysctl.h>
#include <libproc.h>
#include <mach-o/dyld.h>
#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include "testhost_mac.h"

enum { NAMED_FRAMES = 120, MAX_WEBKIT = 64 };

static double wall_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_REALTIME, &ts);
    return ts.tv_sec * 1000.0 + ts.tv_nsec / 1e6;
}

static double process_start_ms(void) {
    struct kinfo_proc kp;
    size_t len = sizeof kp;
    int mib[4] = { CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid() };
    if (sysctl(mib, 4, &kp, &len, NULL, 0) != 0 || len == 0) return 0;
    return kp.kp_proc.p_starttime.tv_sec * 1000.0 + kp.kp_proc.p_starttime.tv_usec / 1000.0;
}

// ---- the guard's start-up ----

// Constructors run in link order. package.blood lists this file just before guard_mac.m and
// driver_mac.m just after it, so this one runs right before the guard's and the driver's right
// after; the time between them is the guard's alone. Whether NSWindow's orderFront: is still
// AppKit's at the first mark and the guard's at the second shows that order held in this binary.
static double g_before_guard, g_after_guard;
static int g_hooked_before = -1, g_hooked_after = -1;

static int guard_hooked(void) {
    Class w = objc_getClass("NSWindow");
    Method m = w ? class_getInstanceMethod(w, sel_registerName("orderFront:")) : NULL;
    Dl_info info;
    if (!m || !dladdr((const void *)method_getImplementation(m), &info)) return -1;
    return info.dli_fbase == (void *)_dyld_get_image_header(0) ? 1 : 0;
}

__attribute__((constructor)) static void measure_before_guard(void) {
    g_hooked_before = guard_hooked();
    g_before_guard = wall_ms();
}

void mint_testhost_measure_after_guard(void) {
    if (g_after_guard != 0) return;
    g_after_guard = wall_ms();
    g_hooked_after = guard_hooked();
}

// ---- frames ----

static pthread_mutex_t g_mu = PTHREAD_MUTEX_INITIALIZER;
static NSMutableArray<NSDictionary *> *g_frames;
static unsigned long g_frame_count, g_drawables;
static double g_ax_ms;

static NSView *find_metal(NSView *v) {
    if ([NSStringFromClass([v class]) isEqualToString:@"UiMetalView"]) return v;
    for (NSView *s in v.subviews) {
        NSView *hit = find_metal(s);
        if (hit) return hit;
    }
    return nil;
}

// The name a person would hear for each element, as testhost.mjs nameOf reads the driver's tree.
static void names_of(id el, int depth, NSMutableArray *into) {
    if (depth > 64 || into.count > 5000) return;
    if ([el respondsToSelector:@selector(isAccessibilityElement)] && [el isAccessibilityElement]) {
        NSString *name = nil;
        if ([el respondsToSelector:@selector(accessibilityTitle)]) name = [el accessibilityTitle];
        if (![name isKindOfClass:[NSString class]] || !name.length) name = [el respondsToSelector:@selector(accessibilityLabel)] ? [el accessibilityLabel] : nil;
        if (![name isKindOfClass:[NSString class]] || !name.length) {
            id v = [el respondsToSelector:@selector(accessibilityValue)] ? [el accessibilityValue] : nil;
            name = [v isKindOfClass:[NSString class]] ? v : nil;
        }
        if (name.length) [into addObject:name];
    }
    NSArray *kids = [el respondsToSelector:@selector(accessibilityChildren)] ? [el accessibilityChildren] : nil;
    for (id k in kids) names_of(k, depth + 1, into);
}

// Blood flushes a frame's accessibility tree just before it takes a drawable for the frame, so the
// tree read then is the one of the frame drawn into it.
static NSArray *frame_names(void) {
    NSMutableArray *names = [NSMutableArray array];
    for (NSWindow *w in NSApp.windows)
        if (w.contentView && find_metal(w.contentView)) names_of(w.contentView, 0, names);
    return names;
}

static void collect_webkit_pids(void);

// A drawable carries the names read when Blood took it, because Metal may present it later on
// another thread, where AppKit's objects cannot be read.
static char NAMES_KEY;

static void frame_presented(id drawable, double t) {
    pthread_mutex_lock(&g_mu);
    unsigned long n = g_frame_count++;
    pthread_mutex_unlock(&g_mu);
    if (n >= NAMED_FRAMES) return;
    NSArray *names = objc_getAssociatedObject(drawable, &NAMES_KEY);
    pthread_mutex_lock(&g_mu);
    [g_frames addObject:@{ @"t": @(t), @"main": @((bool)(pthread_main_np() != 0)), @"names": names ?: [NSNull null] }];
    pthread_mutex_unlock(&g_mu);
}

typedef struct { Class cls; SEL sel; IMP orig; } Hooked;
static Hooked g_hooked[16];
static int g_hooked_n;
static pthread_mutex_t g_hook_mu = PTHREAD_MUTEX_INITIALIZER;

static IMP orig_of(id self, SEL sel) {
    IMP found = NULL;
    pthread_mutex_lock(&g_hook_mu);
    for (Class c = object_getClass(self); c && !found; c = class_getSuperclass(c))
        for (int i = 0; i < g_hooked_n && !found; i++)
            if (g_hooked[i].cls == c && g_hooked[i].sel == sel) found = g_hooked[i].orig;
    pthread_mutex_unlock(&g_hook_mu);
    return found;
}

static void drawable_present(id self, SEL cmd) {
    double t = wall_ms();
    IMP orig = orig_of(self, cmd);
    if (orig) ((void (*)(id, SEL))orig)(self, cmd);
    frame_presented(self, t);
}

// Hooks sel on cls itself, adding the method there when only a superclass has it, so other
// classes keep theirs.
static void hook_on(Class cls, SEL sel, IMP mine) {
    pthread_mutex_lock(&g_hook_mu);
    bool done = g_hooked_n >= (int)(sizeof g_hooked / sizeof *g_hooked);
    for (int i = 0; i < g_hooked_n && !done; i++) done = g_hooked[i].cls == cls && g_hooked[i].sel == sel;
    Method m = done ? NULL : class_getInstanceMethod(cls, sel);
    if (m) {
        IMP orig = method_getImplementation(m);
        if (!class_addMethod(cls, sel, mine, method_getTypeEncoding(m))) orig = method_setImplementation(m, mine);
        g_hooked[g_hooked_n++] = (Hooked){ cls, sel, orig };
    }
    pthread_mutex_unlock(&g_hook_mu);
}

static IMP g_next_drawable;

static id next_drawable(id self, SEL cmd) {
    id d = ((id (*)(id, SEL))g_next_drawable)(self, cmd);
    if (d) {
        pthread_mutex_lock(&g_mu);
        unsigned long n = g_drawables++;
        pthread_mutex_unlock(&g_mu);
        hook_on(object_getClass(d), @selector(present), (IMP)drawable_present);
        if (n < NAMED_FRAMES && pthread_main_np()) {
            double a0 = wall_ms();
            objc_setAssociatedObject(d, &NAMES_KEY, frame_names(), OBJC_ASSOCIATION_RETAIN);
            collect_webkit_pids();
            g_ax_ms += wall_ms() - a0;
        }
    }
    return d;
}

// ---- WebKit helpers ----

// WebKit's helpers are XPC services: neither children of the app nor linked to it by
// responsibility_get_pid_responsible_for_pid, so WebKit is asked for their pids, as the embed
// spike did. Every pid it ever names is kept and counted while it lives, so a helper left
// behind by a destroyed view still counts.
static NSHashTable *g_web_views;
static pid_t g_webkit[MAX_WEBKIT];
static int g_webkit_n;
static IMP g_wk_init;

static id wk_init(id self, SEL cmd, NSRect frame, id config) {
    id v = ((id (*)(id, SEL, NSRect, id))g_wk_init)(self, cmd, frame, config);
    if (v) [g_web_views addObject:v];
    return v;
}

static void add_webkit_pid(pid_t p) {
    if (p <= 0 || p == getpid()) return;
    pthread_mutex_lock(&g_mu);
    bool seen = false;
    for (int i = 0; i < g_webkit_n && !seen; i++) seen = g_webkit[i] == p;
    if (!seen && g_webkit_n < MAX_WEBKIT) g_webkit[g_webkit_n++] = p;
    pthread_mutex_unlock(&g_mu);
}

static void pids_of(id wv) {
    static const char *const sels[] = { "_webProcessIdentifier", "_networkProcessIdentifier", "_gpuProcessIdentifier", "_modelProcessIdentifier" };
    for (size_t i = 0; i < sizeof sels / sizeof *sels; i++) {
        SEL s = sel_registerName(sels[i]);
        if ([wv respondsToSelector:s]) add_webkit_pid(((pid_t (*)(id, SEL))objc_msgSend)(wv, s));
    }
    id config = [wv respondsToSelector:@selector(configuration)] ? ((id (*)(id, SEL))objc_msgSend)(wv, @selector(configuration)) : nil;
    id pool = [config respondsToSelector:@selector(processPool)] ? ((id (*)(id, SEL))objc_msgSend)(config, @selector(processPool)) : nil;
    SEL pre = sel_registerName("_prewarmedProcessIdentifiersForTesting");
    if ([pool respondsToSelector:pre]) {
        id list = ((id (*)(id, SEL))objc_msgSend)(pool, pre);
        if ([list conformsToProtocol:@protocol(NSFastEnumeration)])
            for (id x in list) if ([x respondsToSelector:@selector(intValue)]) add_webkit_pid([x intValue]);
    }
}

static void web_views_in(NSView *v, Class wk, NSMutableSet *into) {
    if ([v isKindOfClass:wk]) [into addObject:v];
    for (NSView *s in v.subviews) web_views_in(s, wk, into);
}

// Main thread only: WebKit's objects are not to be touched from another one.
static void collect_webkit_pids(void) {
    Class wk = NSClassFromString(@"WKWebView");
    if (!wk) return;
    NSMutableSet *views = [NSMutableSet set];
    for (id v in g_web_views) [views addObject:v];
    for (NSWindow *w in NSApp.windows) if (w.contentView) web_views_in(w.contentView.superview ?: w.contentView, wk, views);
    for (id v in views) pids_of(v);
}

// The guard's tree (the test host, its children and what it is responsible for) and every live
// WebKit helper, each pid once. From another thread the WebKit pids are asked for on the main
// queue, which runs inside the app's poll without waking its loop; if the main thread is busy for
// 2 s the pids known so far are used.
int mint_testhost_measured_tree(pid_t *out, int cap) {
    if (pthread_main_np()) collect_webkit_pids();
    else {
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        dispatch_async(dispatch_get_main_queue(), ^{
            @autoreleasepool { collect_webkit_pids(); }
            dispatch_semaphore_signal(done);
        });
        dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC));
    }
    int n = mint_testhost_tree(out, cap);
    pthread_mutex_lock(&g_mu);
    for (int i = 0; i < g_webkit_n && n < cap; i++) {
        bool seen = false;
        for (int k = 0; k < n && !seen; k++) seen = out[k] == g_webkit[i];
        struct proc_bsdinfo info;
        bool alive = proc_pidinfo(g_webkit[i], PROC_PIDTBSDINFO, 0, &info, sizeof info) == (int)sizeof info;
        if (!seen && alive) out[n++] = g_webkit[i];
    }
    pthread_mutex_unlock(&g_mu);
    return n;
}

// ---- starting and reading ----

// Called by the driver once it runs in app mode, before the app starts.
void mint_testhost_measure_start(void) {
    @autoreleasepool {
        g_frames = [NSMutableArray array];
        g_web_views = [NSHashTable weakObjectsHashTable];
        Method nd = class_getInstanceMethod([CAMetalLayer class], @selector(nextDrawable));
        if (nd) g_next_drawable = method_setImplementation(nd, (IMP)next_drawable);
        Class wk = NSClassFromString(@"WKWebView");
        Method wi = wk ? class_getInstanceMethod(wk, @selector(initWithFrame:configuration:)) : NULL;
        if (wi) g_wk_init = method_setImplementation(wi, (IMP)wk_init);
    }
}

// Every time is wall-clock milliseconds, as the kernel keeps the process start.
NSDictionary *mint_testhost_startup(void) {
    pthread_mutex_lock(&g_mu);
    NSDictionary *d = @{ @"process_start": @(process_start_ms()), @"before_guard": @(g_before_guard), @"after_guard": @(g_after_guard),
                         @"guard_between": @((bool)(g_hooked_before == 0 && g_hooked_after == 1)),
                         @"frames": [g_frames copy] ?: @[], @"frame_count": @(g_frame_count), @"drawables": @(g_drawables), @"ax_ms": @(g_ax_ms),
                         @"webkit": @(g_webkit_n), @"watching": @((bool)(g_next_drawable != NULL)) };
    pthread_mutex_unlock(&g_mu);
    return d;
}
