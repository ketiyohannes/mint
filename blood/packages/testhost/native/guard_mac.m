// The test host's guard. It is linked only into mint-testhost and runs before main. It keeps the
// process Prohibited (no Dock icon, never active), keeps every window out of the window list,
// transparent and click-through, stops menus, sounds, the cursor, alerts and anything that would
// open outside the process, and points the general pasteboard at a private one. A watchdog thread
// ends the process if a window of its tree is ever on screen. main refuses to start unless
// mint_testhost_token() vouches that all of it is in place and the process has a home of its own.
#include <stdint.h>
#include <stdatomic.h>
#include <pthread.h>
#include <pwd.h>
#include <unistd.h>
#include <dirent.h>
#include <limits.h>
#include <string.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <libproc.h>
#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>
#import <objc/runtime.h>
#include "testhost_mac.h"

void *blood_mac_nswindow(uint64_t host);
extern pid_t responsibility_get_pid_responsible_for_pid(pid_t);

typedef struct { Class target; SEL sel; IMP orig; IMP mine; } Hook;
static Hook g_hooks[1024];
static int g_hook_n = 0;
static atomic_int g_installed = 0;
static atomic_int g_watching = 0;
static char g_refusal[512];

static void refuse(const char *why) {
    if (!g_refusal[0]) snprintf(g_refusal, sizeof g_refusal, "%s", why);
}

// ---- what the guard stopped, for the driver ----

typedef struct { char call[128]; char arg[384]; } Blocked;
static Blocked g_blocked[256];
static unsigned g_blocked_n = 0;
static unsigned g_blocked_total = 0;
static pthread_mutex_t g_blocked_mu = PTHREAD_MUTEX_INITIALIZER;

static void note(id self, SEL cmd, NSString *arg) {
    Class c = object_getClass(self);
    char call[128];
    snprintf(call, sizeof call, "%c[%s %s]", class_isMetaClass(c) ? '+' : '-', class_getName(c), sel_getName(cmd));
    const char *a = arg ? arg.UTF8String : "";
    pthread_mutex_lock(&g_blocked_mu);
    g_blocked_total++;
    if (g_blocked_n < sizeof g_blocked / sizeof *g_blocked) {
        snprintf(g_blocked[g_blocked_n].call, sizeof g_blocked[0].call, "%s", call);
        snprintf(g_blocked[g_blocked_n].arg, sizeof g_blocked[0].arg, "%s", a ? a : "");
        g_blocked_n++;
    }
    pthread_mutex_unlock(&g_blocked_mu);
}

NSDictionary *mint_testhost_blocked(void) {
    NSMutableArray *calls = [NSMutableArray array];
    pthread_mutex_lock(&g_blocked_mu);
    for (unsigned i = 0; i < g_blocked_n; i++)
        [calls addObject:@{ @"call": @(g_blocked[i].call), @"arg": @(g_blocked[i].arg) }];
    unsigned total = g_blocked_total;
    pthread_mutex_unlock(&g_blocked_mu);
    return @{ @"calls": calls, @"total": @(total) };
}

static IMP orig_for(id self, SEL sel) {
    for (Class k = object_getClass(self); k; k = class_getSuperclass(k))
        for (int i = 0; i < g_hook_n; i++)
            if (g_hooks[i].target == k && g_hooks[i].sel == sel) return g_hooks[i].orig;
    return NULL;
}

static bool is_mine(IMP imp) {
    for (int i = 0; i < g_hook_n; i++)
        if (g_hooks[i].mine == imp) return true;
    return false;
}

// ---- replacements ----

static long g_zero(id self, SEL cmd) { note(self, cmd, nil); return 0; }

static void g_fatal(id self, SEL cmd) {
    fprintf(stderr, "guard: %s on %s would block on a modal or add a status item; ending the test host\n", sel_getName(cmd), class_getName(object_getClass(self)));
    _exit(3);
}

static void g_orderWindow(id self, SEL cmd, NSWindowOrderingMode place, NSInteger other) {
    if (place == NSWindowOut) {
        IMP o = orig_for(self, cmd);
        if (o) ((void (*)(id, SEL, NSWindowOrderingMode, NSInteger))o)(self, cmd, place, other);
        return;
    }
    note(self, cmd, nil);
}

static void g_setIsVisible(id self, SEL cmd, BOOL v) {
    if (!v) {
        IMP o = orig_for(self, cmd);
        if (o) ((void (*)(id, SEL, BOOL))o)(self, cmd, NO);
        return;
    }
    note(self, cmd, nil);
}

static BOOL g_setActivationPolicy(id self, SEL cmd, NSApplicationActivationPolicy p) {
    note(self, cmd, [NSString stringWithFormat:@"%ld", (long)p]);
    return YES;
}

// Alpha, mouse and shadow are pinned, whatever the caller asks for.
static void g_setAlpha(id self, SEL cmd, CGFloat a) {
    (void)a;
    IMP o = orig_for(self, cmd);
    if (o) ((void (*)(id, SEL, CGFloat))o)(self, cmd, 0.0);
}

static void g_setIgnoresMouse(id self, SEL cmd, BOOL b) {
    (void)b;
    IMP o = orig_for(self, cmd);
    if (o) ((void (*)(id, SEL, BOOL))o)(self, cmd, YES);
}

static void g_setHasShadow(id self, SEL cmd, BOOL b) {
    (void)b;
    IMP o = orig_for(self, cmd);
    if (o) ((void (*)(id, SEL, BOOL))o)(self, cmd, NO);
}

static id g_windowInit(id self, SEL cmd, NSRect r, NSWindowStyleMask m, NSBackingStoreType b, BOOL d) {
    IMP o = orig_for(self, cmd);
    id w = o ? ((id (*)(id, SEL, NSRect, NSWindowStyleMask, NSBackingStoreType, BOOL))o)(self, cmd, r, m, b, d) : nil;
    if (w) {
        NSWindow *win = (NSWindow *)w;
        win.alphaValue = 0.0;
        win.ignoresMouseEvents = YES;
        win.hasShadow = NO;
        win.animationBehavior = NSWindowAnimationBehaviorNone;
        win.sharingType = NSWindowSharingNone;
    }
    return w;
}

static NSString *describe(id arg) {
    if (!arg) return @"";
    if ([arg isKindOfClass:[NSURL class]]) return ((NSURL *)arg).absoluteString ?: @"";
    if ([arg isKindOfClass:[NSArray class]]) {
        NSMutableArray *parts = [NSMutableArray array];
        for (id x in (NSArray *)arg) [parts addObject:describe(x)];
        return [parts componentsJoinedByString:@" "];
    }
    return [arg description] ?: @"";
}

// Opening anything outside the process: the first argument is what would have opened.
static BOOL g_open(id self, SEL cmd, id what) { note(self, cmd, describe(what)); return NO; }

static void refused_open(void (^done)(id, NSError *)) {
    if (!done) return;
    NSError *e = [NSError errorWithDomain:NSCocoaErrorDomain code:NSUserCancelledError userInfo:@{ NSLocalizedDescriptionKey: @"the test host opens nothing outside" }];
    dispatch_async(dispatch_get_main_queue(), ^{ done(nil, e); });
}

static void g_open_then(id self, SEL cmd, id what, id config, void (^done)(id, NSError *)) {
    (void)config;
    note(self, cmd, describe(what));
    refused_open(done);
}

static void g_open_with_app(id self, SEL cmd, id urls, id app, id config, void (^done)(id, NSError *)) {
    (void)config;
    note(self, cmd, [NSString stringWithFormat:@"%@ with %@", describe(urls), describe(app)]);
    refused_open(done);
}

static BOOL g_select_file(id self, SEL cmd, NSString *path, NSString *root) {
    note(self, cmd, [NSString stringWithFormat:@"%@ in %@", path ?: @"", root ?: @""]);
    return NO;
}

// ---- menus ----
//
// A real pop-up menu runs AppKit's tracking loop in a window of its own, which the guard cannot
// keep off this screen, so it never opens. In its place the guard keeps where the menu was asked
// to open and its items, and then does what the test planned: pick an item as a click on it does
// (performActionForItemAtIndex: sends that item's action), or nothing, as a dismissal does.

static NSMutableArray<NSDictionary *> *g_menus;
static NSInteger g_menu_pick = -1;

void mint_testhost_menu_plan(NSInteger pick) {
    @synchronized([NSMenu class]) { g_menu_pick = pick; }
}

NSArray *mint_testhost_menus(void) {
    @synchronized([NSMenu class]) { return [g_menus copy] ?: @[]; }
}

static BOOL g_popUp(id self, SEL cmd, NSMenuItem *item, NSPoint at, NSView *view) {
    (void)item;
    NSMenu *menu = self;
    note(self, cmd, [NSString stringWithFormat:@"%.1f,%.1f in %@", at.x, at.y, view ? NSStringFromClass([view class]) : @"no view"]);
    NSMutableArray *titles = [NSMutableArray array];
    for (NSMenuItem *i in menu.itemArray) [titles addObject:@{ @"title": i.title ?: @"", @"enabled": @(i.isEnabled) }];
    // The point from the top left of the view, as mint gives it.
    NSPoint top = NSMakePoint(at.x, view && !view.isFlipped ? view.bounds.size.height - at.y : at.y);
    NSInteger pick;
    @synchronized([NSMenu class]) {
        pick = g_menu_pick;
        g_menu_pick = -1;
        if (!g_menus) g_menus = [NSMutableArray array];
        [g_menus addObject:@{ @"x": @(top.x), @"y": @(top.y), @"view": view ? NSStringFromClass([view class]) : @"", @"window": @(view.window.windowNumber),
                              @"items": titles, @"pick": @(pick) }];
    }
    if (pick < 0 || pick >= menu.numberOfItems) return NO;
    [menu performActionForItemAtIndex:pick];
    return YES;
}

// ---- the private pasteboards ----

static NSPasteboard *g_general;
static NSPasteboard *g_find;
static IMP g_unique_orig;

static NSPasteboard *private_board(NSPasteboard *__strong *slot) {
    @synchronized([NSPasteboard class]) {
        if (!*slot) *slot = ((id (*)(id, SEL))g_unique_orig)([NSPasteboard class], @selector(pasteboardWithUniqueName));
        return *slot;
    }
}

static id g_general_board(id self, SEL cmd) { (void)self; (void)cmd; return private_board(&g_general); }

static id g_named_board(id self, SEL cmd, NSPasteboardName name) {
    if ([name isEqualToString:NSPasteboardNameGeneral]) return private_board(&g_general);
    if ([name isEqualToString:NSPasteboardNameFind]) return private_board(&g_find);
    IMP o = orig_for(self, cmd);
    return o ? ((id (*)(id, SEL, NSPasteboardName))o)(self, cmd, name) : nil;
}

NSString *mint_testhost_clipboard(void) {
    NSPasteboard *pb = private_board(&g_general);
    return [pb stringForType:NSPasteboardTypeString] ?: @"";
}

static void release_boards(void) {
    @autoreleasepool {
        [g_general releaseGlobally];
        [g_find releaseGlobally];
    }
}

// ---- installing ----

static bool is_sub(Class c, Class root) {
    for (Class k = c; k; k = class_getSuperclass(k))
        if (k == root) return true;
    return false;
}

// Replaces sel on root and on every loaded subclass that implements it itself. A required hook
// that finds nothing to replace makes the guard refuse.
static void hook(Class *all, int n, Class root, bool meta, const char *name, IMP imp, bool required) {
    SEL sel = sel_registerName(name);
    int hooked = 0;
    for (int i = -1; i < n; i++) {
        Class c = i < 0 ? root : all[i];
        if (i >= 0 && (c == root || !is_sub(c, root))) continue;
        Class target = meta ? object_getClass(c) : c;
        Method m = class_getInstanceMethod(target, sel);
        if (!m) continue;
        Class sup = class_getSuperclass(target);
        if (i >= 0 && sup && class_getInstanceMethod(sup, sel) == m) continue;
        IMP orig = method_getImplementation(m);
        if (orig == imp) { hooked++; continue; }
        if (g_hook_n >= (int)(sizeof g_hooks / sizeof *g_hooks)) { refuse("the guard's hook table is full"); return; }
        g_hooks[g_hook_n++] = (Hook){ target, sel, orig, imp };
        method_setImplementation(m, imp);
        hooked++;
    }
    if (required && hooked == 0) {
        char why[256];
        snprintf(why, sizeof why, "could not guard %c[%s %s]", meta ? '+' : '-', class_getName(root), name);
        refuse(why);
    }
}

static void hook_all(Class *all, int n, Class root, bool meta, const char *const *names, size_t count, IMP imp) {
    for (size_t i = 0; i < count; i++) hook(all, n, root, meta, names[i], imp, false);
}

#define LEN(a) (sizeof(a) / sizeof *(a))

static void install(void) {
    unsigned int count = 0;
    Class *all = objc_copyClassList(&count);
    int n = (int)count;
    Class W = [NSWindow class], A = [NSApplication class], R = [NSRunningApplication class];
    Class M = [NSMenu class], C = [NSCursor class], RS = [NSResponder class], WS = [NSWorkspace class];
    Class S = [NSSound class], AL = [NSAlert class], SB = [NSStatusBar class], PB = [NSPasteboard class];

    // Windows: never ordered in, never key or main, never full screen, never a sheet.
    hook(all, n, W, false, "orderWindow:relativeTo:", (IMP)g_orderWindow, true);
    hook(all, n, W, false, "setIsVisible:", (IMP)g_setIsVisible, true);
    static const char *const window_shows[] = { "orderFront:", "orderFrontRegardless", "makeKeyAndOrderFront:", "orderBack:",
        "makeKeyWindow", "makeMainWindow", "toggleFullScreen:", "deminiaturize:", "orderWindowWithOptions:",
        "_makeKeyRegardlessOfVisibility", "_orderFrontRelativeToWindow:", "_doTabbedWindowOrderFront",
        "_deminiaturizeBypassingWindowManager", "showDeminiaturizedWindow", "orderFrontWithAnimation:",
        "makeKeyAndOrderFrontWithAnimation:", "beginSheet:completionHandler:", "beginCriticalSheet:completionHandler:",
        "zoom:", "performZoom:", "miniaturize:", "performMiniaturize:" };
    hook_all(all, n, W, false, window_shows, LEN(window_shows), (IMP)g_zero);
    hook(all, n, W, false, "orderFront:", (IMP)g_zero, true);
    hook(all, n, W, false, "makeKeyAndOrderFront:", (IMP)g_zero, true);
    hook(all, n, W, false, "setAlphaValue:", (IMP)g_setAlpha, true);
    hook(all, n, W, false, "setIgnoresMouseEvents:", (IMP)g_setIgnoresMouse, true);
    hook(all, n, W, false, "setHasShadow:", (IMP)g_setHasShadow, true);
    hook(NULL, 0, W, false, "initWithContentRect:styleMask:backing:defer:", (IMP)g_windowInit, true);

    // The application: never Regular or Accessory, never active, no attention requests, no modal sessions.
    hook(all, n, A, false, "setActivationPolicy:", (IMP)g_setActivationPolicy, true);
    static const char *const app_shows[] = { "activateIgnoringOtherApps:", "activate", "activateUsingEvent:", "_activateWithInfo:",
        "_activateWindows", "_activateForTesting", "unhide:", "unhideWithoutActivation", "_doUnhideWithoutActivation:",
        "arrangeInFront:", "alternateArrangeInFront:", "requestUserAttention:", "yieldActivationToApplication:",
        "yieldActivationToApplicationWithBundleIdentifier:", "setPresentationOptions:", "unhideAllApplications:",
        "orderFrontStandardAboutPanel:", "orderFrontStandardAboutPanelWithOptions:", "orderFrontCharacterPalette:",
        "orderFrontColorPanel:", "setApplicationIconImage:", "hide:", "hideOtherApplications:", "showHelp:",
        "activateContextHelpMode:" };
    hook_all(all, n, A, false, app_shows, LEN(app_shows), (IMP)g_zero);
    hook(all, n, A, false, "activateIgnoringOtherApps:", (IMP)g_zero, true);
    static const char *const app_modal[] = { "runModalForWindow:", "beginModalSessionForWindow:", "runModalSession:" };
    hook_all(all, n, A, false, app_modal, LEN(app_modal), (IMP)g_fatal);

    // Other apps: Blood's hide_to_app activates the app that was frontmost before.
    static const char *const other_apps[] = { "activateWithOptions:", "activateFromApplication:", "activateFromApplication:options:", "unhide", "hide" };
    hook_all(all, n, R, false, other_apps, LEN(other_apps), (IMP)g_zero);

    // Menus never pop up.
    hook(all, n, M, false, "popUpMenuPositioningItem:atLocation:inView:", (IMP)g_popUp, true);
    static const char *const menus[] = { "popUpMenuPositioningItem:atLocation:inView:appearance:",
        "_popUpContextMenu:withEvent:forView:", "_popUpContextMenu:withEvent:forView:withFont:",
        "_popUpContextMenu:withEvent:forView:withFont:completionBlock:", "_popUpContextMenu:withContext:forView:",
        "_popUpContextMenu:withContext:forView:withFont:", "_popUpContextMenu:withContext:forView:withFont:completionBlock:",
        "_popUpMenuPositioningItem:atLocation:inView:completionBlock:", "_popUpMenuRelativeToRect:inView:preferredEdge:",
        "_popUpMenuRelativeToRect:inView:preferredEdge:flags:options:", "_popUpMenuWithEvent:forView:", "_popUpMenuWithContext:forView:" };
    hook_all(all, n, M, false, menus, LEN(menus), (IMP)g_zero);
    static const char *const menu_classes[] = { "popUpContextMenu:withEvent:forView:", "popUpContextMenu:withEvent:forView:withFont:",
        "_popUpContextMenu:withEvent:forView:completionBlock:", "_popUpContextMenu:withContext:forView:completionBlock:" };
    hook_all(all, n, M, true, menu_classes, LEN(menu_classes), (IMP)g_zero);

    // The cursor stays the user's.
    static const char *const cursor[] = { "set", "push", "pop", "_reallySet", "forceSet" };
    hook_all(all, n, C, false, cursor, LEN(cursor), (IMP)g_zero);
    static const char *const cursor_class[] = { "hide", "unhide", "pop", "setHiddenUntilMouseMoves:", "hideUntilChanged" };
    hook_all(all, n, C, true, cursor_class, LEN(cursor_class), (IMP)g_zero);

    // No beeps for unhandled keys, no sounds, no alerts, no status items.
    hook(all, n, RS, false, "noResponderFor:", (IMP)g_zero, true);
    hook(all, n, RS, false, "_noResponderFor:duringForwardingOfEvent:", (IMP)g_zero, false);
    hook(all, n, S, false, "play", (IMP)g_zero, true);
    hook(all, n, AL, false, "runModal", (IMP)g_fatal, true);
    hook(all, n, AL, false, "beginSheetModalForWindow:completionHandler:", (IMP)g_zero, false);
    hook(all, n, SB, false, "statusItemWithLength:", (IMP)g_fatal, true);

    // Nothing opens outside the process; each call is kept with what it would have opened.
    hook(all, n, WS, false, "openURL:", (IMP)g_open, true);
    hook(all, n, WS, false, "openFile:", (IMP)g_open, false);
    hook(all, n, WS, false, "launchApplication:", (IMP)g_open, false);
    hook(all, n, WS, false, "activateFileViewerSelectingURLs:", (IMP)g_open, false);
    hook(all, n, WS, false, "selectFile:inFileViewerRootedAtPath:", (IMP)g_select_file, false);
    hook(all, n, WS, false, "openURL:configuration:completionHandler:", (IMP)g_open_then, false);
    hook(all, n, WS, false, "openApplicationAtURL:configuration:completionHandler:", (IMP)g_open_then, false);
    hook(all, n, WS, false, "openURLs:withApplicationAtURL:configuration:completionHandler:", (IMP)g_open_with_app, false);

    // The pasteboards every app shares are swapped for private ones.
    g_unique_orig = method_getImplementation(class_getClassMethod(PB, @selector(pasteboardWithUniqueName)));
    hook(all, n, PB, true, "generalPasteboard", (IMP)g_general_board, true);
    hook(all, n, PB, true, "pasteboardWithName:", (IMP)g_named_board, true);
    atexit(release_boards);
    free(all);
}

// ---- the watchdog ----

static pid_t g_tree[64];
static _Atomic int g_tree_n = 0;

static int tree_pids(pid_t *out, int cap) {
    int n = 0;
    pid_t me = getpid();
    out[n++] = me;
    int cnt = proc_listallpids(NULL, 0);
    if (cnt <= 0) return n;
    pid_t *all = calloc((size_t)cnt + 64, sizeof(pid_t));
    if (!all) return n;
    cnt = proc_listallpids(all, (int)(((size_t)cnt + 64) * sizeof(pid_t)));
    for (int i = 0; i < cnt && n < cap; i++) {
        if (all[i] <= 0 || all[i] == me) continue;
        struct proc_bsdinfo info;
        bool child = proc_pidinfo(all[i], PROC_PIDTBSDINFO, 0, &info, sizeof info) == (int)sizeof info && (pid_t)info.pbi_ppid == me;
        if (child || responsibility_get_pid_responsible_for_pid(all[i]) == me) out[n++] = all[i];
    }
    free(all);
    return n;
}

int mint_testhost_tree(pid_t *out, int cap) { return tree_pids(out, cap); }

static int onscreen_windows(void) {
    int on = 0;
    int tn = atomic_load(&g_tree_n);
    CFArrayRef a = CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly, kCGNullWindowID);
    if (!a) return 0;
    for (CFIndex i = 0; i < CFArrayGetCount(a); i++) {
        CFDictionaryRef d = CFArrayGetValueAtIndex(a, i);
        CFNumberRef pn = CFDictionaryGetValue(d, kCGWindowOwnerPID);
        int pid = 0;
        if (pn) CFNumberGetValue(pn, kCFNumberIntType, &pid);
        bool mine = pid == getpid();
        for (int k = 0; k < tn && !mine; k++) mine = g_tree[k] == pid;
        if (mine) on++;
    }
    CFRelease(a);
    return on;
}

int32_t mint_testhost_onscreen(void) { return onscreen_windows(); }

static void *watch(void *arg) {
    (void)arg;
    atomic_store(&g_watching, 1);
    for (unsigned tick = 0;; tick++) {
        @autoreleasepool {
            if (tick % 50u == 0u) {
                pid_t tmp[64];
                int n = tree_pids(tmp, 64);
                for (int i = 0; i < n; i++) g_tree[i] = tmp[i];
                atomic_store(&g_tree_n, n);
            }
            int on = onscreen_windows();
            if (on > 0) { fprintf(stderr, "guard: %d window(s) of the test host's tree went on screen; ending it\n", on); _exit(3); }
            // Before LaunchServices knows the process the policy reads as -1, which shows nothing.
            NSApplicationActivationPolicy p = [[NSRunningApplication currentApplication] activationPolicy];
            if (p == NSApplicationActivationPolicyRegular || p == NSApplicationActivationPolicyAccessory) { fprintf(stderr, "guard: activation policy became %ld; ending the test host\n", (long)p); _exit(3); }
        }
        usleep(20000);
    }
    return NULL;
}

// ---- the home check ----

static bool real_path(const char *p, char *out) { return p && p[0] == '/' && realpath(p, out) != NULL; }

static bool inside(const char *dir, const char *path) {
    size_t n = strlen(dir);
    return strncmp(dir, path, n) == 0 && (path[n] == '/' || path[n] == 0);
}

// HOME, CFFIXED_USER_HOME and TMPDIR must name a fresh folder of this user's under a temporary
// folder, so nothing the app or AppKit writes can reach the learner's real data.
static bool own_home(void) {
    char home[PATH_MAX], fixed[PATH_MAX], tmp[PATH_MAX], real[PATH_MAX], temp_root[PATH_MAX], conf[PATH_MAX];
    struct passwd *pw = getpwuid(getuid());
    if (!pw || !real_path(pw->pw_dir, real)) { refuse("cannot tell where the real home folder is"); return false; }
    if (!real_path(getenv("HOME"), home)) { refuse("HOME is not set to an existing absolute folder"); return false; }
    if (inside(real, home) || inside(home, real)) { refuse("HOME is the real home folder, or inside or around it"); return false; }
    if (!real_path(getenv("CFFIXED_USER_HOME"), fixed) || strcmp(fixed, home) != 0) { refuse("CFFIXED_USER_HOME is not the same folder as HOME"); return false; }
    if (!real_path(getenv("TMPDIR"), tmp) || !inside(home, tmp)) { refuse("TMPDIR is not inside HOME"); return false; }
    bool temp = false;
    if (confstr(_CS_DARWIN_USER_TEMP_DIR, conf, sizeof conf) > 0 && real_path(conf, temp_root)) temp = inside(temp_root, home) && strcmp(temp_root, home) != 0;
    if (!temp && real_path("/private/tmp", temp_root)) temp = inside(temp_root, home) && strcmp(temp_root, home) != 0;
    if (!temp) { refuse("HOME is not under a temporary folder"); return false; }
    struct stat st;
    if (stat(home, &st) != 0 || st.st_uid != getuid() || (st.st_mode & 077) != 0) { refuse("HOME is not a private folder of this user's (mode 700)"); return false; }
    DIR *d = opendir(home);
    if (!d) { refuse("HOME cannot be listed"); return false; }
    bool fresh = true;
    for (struct dirent *e; (e = readdir(d));) {
        if (!strcmp(e->d_name, ".") || !strcmp(e->d_name, "..")) continue;
        char child[PATH_MAX], resolved[PATH_MAX];
        snprintf(child, sizeof child, "%s/%s", home, e->d_name);
        if (!real_path(child, resolved) || !inside(resolved, tmp)) fresh = false;
    }
    closedir(d);
    if (!fresh) { refuse("HOME is not fresh: it holds more than the TMPDIR folder"); return false; }
    return true;
}

__attribute__((constructor)) static void guard_install(void) {
    // Refusing before anything is hooked keeps a misconfigured run from doing anything at all.
    if (!own_home()) return;
    @autoreleasepool { install(); }
    if (g_refusal[0]) return;
    pthread_t th;
    if (pthread_create(&th, NULL, watch, NULL) != 0) { refuse("the watchdog thread did not start"); return; }
    pthread_detach(th);
    for (int i = 0; i < 500 && !atomic_load(&g_watching); i++) usleep(1000);
    if (!atomic_load(&g_watching)) { refuse("the watchdog thread did not start"); return; }
    atomic_store(&g_installed, 1);
}

// Every hook must still dispatch to the guard, on the classes it was installed on and on the
// classes of every live object it covers.
static bool covers(Class cls) {
    for (int i = 0; i < g_hook_n; i++) {
        Class target = g_hooks[i].target;
        if (class_isMetaClass(target) != class_isMetaClass(cls) || !is_sub(cls, target)) continue;
        // Window init is hooked on NSWindow alone; a subclass's own init still calls through it.
        if (target != cls && g_hooks[i].sel == @selector(initWithContentRect:styleMask:backing:defer:)) continue;
        IMP got = class_getMethodImplementation(cls, g_hooks[i].sel);
        if (!is_mine(got)) {
            char why[256];
            snprintf(why, sizeof why, "%c[%s %s] is not guarded", class_isMetaClass(cls) ? '+' : '-', class_getName(cls), sel_getName(g_hooks[i].sel));
            refuse(why);
            return false;
        }
    }
    return true;
}

// For a class that may be shown later, such as a WebKit window made only when asked for: which of
// the guard's hooks on its ancestors still dispatch to the guard for it. It refuses nothing.
NSDictionary *mint_testhost_guards(Class cls) {
    NSMutableArray *open = [NSMutableArray array];
    int checked = 0;
    for (int i = 0; i < g_hook_n; i++) {
        Class target = g_hooks[i].target;
        if (class_isMetaClass(target) || !is_sub(cls, target)) continue;
        if (target != cls && g_hooks[i].sel == @selector(initWithContentRect:styleMask:backing:defer:)) continue;
        checked++;
        if (!is_mine(class_getMethodImplementation(cls, g_hooks[i].sel))) [open addObject:@(sel_getName(g_hooks[i].sel))];
    }
    return @{ @"class": @(class_getName(cls)), @"checked": @(checked), @"unguarded": open, @"window": @(is_sub(cls, [NSWindow class])) };
}

uint64_t mint_testhost_token(void) {
    if (!g_refusal[0] && !atomic_load(&g_installed)) refuse("the guard did not install");
    if (!g_refusal[0] && !atomic_load(&g_watching)) refuse("the watchdog is not running");
    if (!g_refusal[0]) {
        @autoreleasepool {
            for (int i = 0; i < g_hook_n && !g_refusal[0]; i++) (void)covers(g_hooks[i].target);
            if (!g_refusal[0]) {
                [NSApplication sharedApplication];
                (void)(covers(object_getClass(NSApp)) && covers(object_getClass(NSWorkspace.sharedWorkspace)) && covers(object_getClass([NSPasteboard class])));
                for (NSWindow *w in NSApp.windows) if (!g_refusal[0]) (void)covers(object_getClass(w));
            }
            if (!g_refusal[0] && NSApp.activationPolicy != NSApplicationActivationPolicyProhibited) refuse("the activation policy is not Prohibited");
        }
    }
    if (g_refusal[0]) {
        fprintf(stderr, "guard: refusing to start: %s\n", g_refusal);
        return 0;
    }
    return MINT_TESTHOST_TOKEN;
}


// 0: no host, 1: offscreen host with no NSWindow, 2: host backed by an NSWindow, -1: unknown object.
int32_t mint_testhost_window_kind(uint64_t host) {
    if (host == 0) return 0;
    void *w = blood_mac_nswindow(host);
    if (w == NULL) return 1;
    return [(__bridge id)w isKindOfClass:[NSWindow class]] ? 2 : -1;
}

// Link-time override: Blood's shell resolves RegisterEventHotKey to this definition, so this
// binary can never register a system-wide hot key.
OSStatus RegisterEventHotKey(UInt32 code, UInt32 mods, EventHotKeyID hk, EventTargetRef target, OptionBits opts, EventHotKeyRef *out) {
    (void)code; (void)mods; (void)hk; (void)target; (void)opts;
    if (out) *out = NULL;
    fprintf(stderr, "guard: blocked RegisterEventHotKey\n");
    return eventInternalErr;
}
