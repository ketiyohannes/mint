// The test host's driver. It reads JSON lines on descriptor 3 and answers on descriptor 4, never
// on stdout or stderr. A reader thread takes each line and acts on the main queue, which AppKit
// runs inside Blood's poll without ending it, so the driver never wakes the app by itself: only
// the input it posts does, as a person's would. polls, memory and blocked are answered on the
// reader thread, so a test can watch a busy or sleeping app without touching its main thread.
#include <stdint.h>
#include <stdatomic.h>
#include <pthread.h>
#include <fcntl.h>
#include <unistd.h>
#include <errno.h>
#include <string.h>
#include <stdio.h>
#include <libproc.h>
#include <dlfcn.h>
#include <sys/resource.h>
#include <dlfcn.h>
#import <AppKit/AppKit.h>
#import <Metal/Metal.h>
#import <PDFKit/PDFKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include "testhost_mac.h"

float blood_ui_ui_scale(uint64_t host);

enum { IN_FD = 3, OUT_FD = 4, MAX_LINE = 1 << 20, MAX_NODES = 5000, MAX_DEPTH = 64 };
static const NSInteger SENTINEL = 0x6d69;
static const double INPUT_LIMIT_S = 10.0;

// A child the app starts must never hold the driver's descriptors open, or the runner would wait
// on a pipe that no longer belongs to the test host.
__attribute__((constructor)) static void driver_close_on_exec(void) {
    mint_testhost_measure_after_guard();
    for (int fd = IN_FD; fd <= OUT_FD; fd++) {
        int flags = fcntl(fd, F_GETFD);
        if (flags >= 0) fcntl(fd, F_SETFD, flags | FD_CLOEXEC);
    }
}

// ---- answers ----

static pthread_mutex_t g_out_mu = PTHREAD_MUTEX_INITIALIZER;

static void send_line(NSDictionary *d) {
    NSError *err = nil;
    NSData *json = [NSJSONSerialization dataWithJSONObject:d options:0 error:&err];
    if (!json) json = [NSJSONSerialization dataWithJSONObject:@{ @"id": d[@"id"] ?: [NSNull null], @"ok": @NO, @"error": @"the answer could not be written as JSON" } options:0 error:nil];
    pthread_mutex_lock(&g_out_mu);
    const uint8_t *p = json.bytes;
    size_t left = json.length;
    bool ok = true;
    while (ok && left > 0) {
        ssize_t n = write(OUT_FD, p, left);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) ok = false; else { p += n; left -= (size_t)n; }
    }
    while (ok) {
        ssize_t n = write(OUT_FD, "\n", 1);
        if (n < 0 && errno == EINTR) continue;
        ok = n == 1;
        break;
    }
    pthread_mutex_unlock(&g_out_mu);
    if (!ok) {
        fprintf(stderr, "driver: the test runner stopped reading; ending the test host\n");
        _exit(70);
    }
}

static void answer(id rid, NSDictionary *result) { send_line(@{ @"id": rid ?: [NSNull null], @"ok": @YES, @"result": result ?: @{} }); }

static void refuse(id rid, NSString *why) { send_line(@{ @"id": rid ?: [NSNull null], @"ok": @NO, @"error": why }); }

// ---- arguments ----

static bool number(NSDictionary *d, NSString *key, double *out) {
    id v = d[key];
    if (![v isKindOfClass:[NSNumber class]] || CFGetTypeID((__bridge CFTypeRef)v) == CFBooleanGetTypeID()) return false;
    double x = [v doubleValue];
    if (!isfinite(x)) return false;
    *out = x;
    return true;
}

static NSString *text(NSDictionary *d, NSString *key) {
    id v = d[key];
    return [v isKindOfClass:[NSString class]] ? v : nil;
}

static NSDictionary *rect(NSRect r) { return @{ @"x": @(r.origin.x), @"y": @(r.origin.y), @"w": @(r.size.width), @"h": @(r.size.height) }; }

// ---- windows and Blood's view ----

static NSView *find_view(NSView *root, NSString *cls) {
    if ([NSStringFromClass([root class]) isEqualToString:cls]) return root;
    for (NSView *v in root.subviews) {
        NSView *hit = find_view(v, cls);
        if (hit) return hit;
    }
    return nil;
}

static NSView *metal_view(NSWindow *w) { return w.contentView ? find_view(w.contentView, @"UiMetalView") : nil; }

static double ui_scale(NSView *mv) {
    if (!mv) return 1.0;
    uint64_t handle = [[mv valueForKey:@"shellHandle"] unsignedLongLongValue];
    float u = handle ? blood_ui_ui_scale(handle) : 1.0f;
    return (isfinite(u) && u > 0.0f) ? (double)u : 1.0;
}

static NSArray<NSWindow *> *blood_windows(void) {
    NSMutableArray *out = [NSMutableArray array];
    for (NSWindow *w in NSApp.windows) if (metal_view(w)) [out addObject:w];
    return out;
}

// The window a command names by number, or the first Blood window.
static NSWindow *target_window(NSDictionary *d, NSString **why) {
    double n;
    if (d[@"window"] != nil) {
        if (!number(d, @"window", &n)) { *why = @"window must be a window number"; return nil; }
        for (NSWindow *w in NSApp.windows) if (w.windowNumber == (NSInteger)n) return w;
        *why = [NSString stringWithFormat:@"no window numbered %ld", (long)n];
        return nil;
    }
    NSWindow *w = blood_windows().firstObject;
    if (!w) *why = @"the app has no Blood window yet";
    return w;
}

// Logical points from the top left of Blood's view, as the app lays them out, to the window.
static NSPoint window_point(NSWindow *w, double x, double y) {
    NSView *mv = metal_view(w);
    if (!mv) {
        NSView *cv = w.contentView;
        return NSMakePoint(x, cv.bounds.size.height - y);
    }
    double u = ui_scale(mv);
    NSPoint p = NSMakePoint(x * u, y * u);
    if (!mv.isFlipped) p.y = mv.bounds.size.height - p.y;
    return [mv convertPoint:p toView:nil];
}

static NSRect logical_rect(NSWindow *w, NSRect screen) {
    NSRect r = [w convertRectFromScreen:screen];
    NSView *mv = metal_view(w);
    NSView *v = mv ?: w.contentView;
    r = [v convertRect:r fromView:nil];
    if (!v.isFlipped) r.origin.y = v.bounds.size.height - r.origin.y - r.size.height;
    double u = ui_scale(mv);
    return NSMakeRect(r.origin.x / u, r.origin.y / u, r.size.width / u, r.size.height / u);
}

// ---- polls and delivery ----

static IMP g_next_orig;
static IMP g_inner_orig;
static atomic_ulong g_polls = 0;
static atomic_ulong g_waits = 0;
static atomic_int g_waiting = 0;

typedef struct { unsigned long seq; NSInteger window; unsigned taken; unsigned windowless; unsigned stray; bool done; } Batch;
static NSMutableArray<NSValue *> *g_batches;
static NSMutableDictionary<NSNumber *, id> *g_batch_ids;
static unsigned long g_seq = 0;

static bool input_type(NSEventType t) {
    switch (t) {
    case NSEventTypeLeftMouseDown: case NSEventTypeLeftMouseUp: case NSEventTypeRightMouseDown: case NSEventTypeRightMouseUp:
    case NSEventTypeMouseMoved: case NSEventTypeLeftMouseDragged: case NSEventTypeRightMouseDragged: case NSEventTypeScrollWheel:
    case NSEventTypeKeyDown: case NSEventTypeKeyUp: case NSEventTypeFlagsChanged:
        return true;
    default:
        return false;
    }
}

static void finish_batch(NSUInteger i, NSString *timeout) {
    Batch b;
    [g_batches[i] getValue:&b];
    [g_batches removeObjectAtIndex:i];
    id rid = g_batch_ids[@(b.seq)];
    [g_batch_ids removeObjectForKey:@(b.seq)];
    if (timeout) { refuse(rid, timeout); return; }
    if (b.windowless || b.stray) {
        refuse(rid, [NSString stringWithFormat:@"the app took %u event(s), %u with no window and %u for another window", b.taken, b.windowless, b.stray]);
        return;
    }
    answer(rid, @{ @"taken": @(b.taken), @"window": @(b.window) });
}

// Every event the app takes passes here; an input batch is answered once the app has taken the
// sentinel posted after it, so a test's next step starts after the app has the input.
static void taken(NSEvent *e) {
    if (!g_batches.count) return;
    if (e.type == NSEventTypeApplicationDefined && e.subtype == SENTINEL) {
        for (NSUInteger i = 0; i < g_batches.count; i++) {
            Batch b;
            [g_batches[i] getValue:&b];
            if ((long)b.seq == (long)e.data1) { finish_batch(i, nil); return; }
        }
        return;
    }
    if (!input_type(e.type)) return;
    Batch b;
    [g_batches[0] getValue:&b];
    b.taken++;
    if (!e.window) b.windowless++;
    else if (e.window.windowNumber != b.window) b.stray++;
    g_batches[0] = [NSValue valueWithBytes:&b objCType:@encode(Batch)];
}

static NSEvent *next_event(id app, SEL cmd, NSEventMask mask, NSDate *until, NSRunLoopMode mode, BOOL deq) {
    bool main = pthread_main_np() != 0;
    bool blocking = until && until.timeIntervalSinceNow > 0;
    if (main) {
        atomic_fetch_add(&g_polls, 1);
        if (blocking) { atomic_fetch_add(&g_waits, 1); atomic_fetch_add(&g_waiting, 1); }
    }
    NSEvent *e = ((NSEvent * (*)(id, SEL, NSEventMask, NSDate *, NSRunLoopMode, BOOL))g_next_orig)(app, cmd, mask, until, mode, deq);
    if (main && blocking) atomic_fetch_sub(&g_waiting, 1);
    if (main && e && deq && !g_inner_orig) taken(e);
    return e;
}

// AppKit's own tracking loops, such as a text field's while the mouse is down, take events from
// the private method under nextEventMatchingMask:, so input is counted there when it exists.
// Without it, input is counted as before, and a batch a tracking loop takes is answered late.

static NSEvent *inner_next_event(id app, SEL cmd, NSEventMask mask, NSDate *until, NSRunLoopMode mode, BOOL deq) {
    NSEvent *e = ((NSEvent * (*)(id, SEL, NSEventMask, NSDate *, NSRunLoopMode, BOOL))g_inner_orig)(app, cmd, mask, until, mode, deq);
    if (pthread_main_np() && e && deq) taken(e);
    return e;
}

// A text field that starts editing on a click discards every event still waiting, the sentinel
// of its batch included. The sentinels are taken out first, which answers their batches: the app
// is done with the input before them. Other events of the kind are put back.
static IMP g_discard_orig;

static void discard_events(id app, SEL cmd, NSEventMask mask, NSEvent *before) {
    if (pthread_main_np() && g_batches.count && (mask & NSEventMaskApplicationDefined)) {
        NSMutableArray *others = [NSMutableArray array];
        for (;;) {
            NSEvent *e = [NSApp nextEventMatchingMask:NSEventMaskApplicationDefined untilDate:[NSDate distantPast] inMode:NSDefaultRunLoopMode dequeue:YES];
            if (!e) break;
            if (e.subtype != SENTINEL) [others addObject:e];
        }
        for (NSEvent *e in others) [NSApp postEvent:e atStart:NO];
    }
    ((void (*)(id, SEL, NSEventMask, NSEvent *))g_discard_orig)(app, cmd, mask, before);
}

// ---- delivery to windows that were never ordered in ----

// AppKit never hit-tests a mouse-down for a window that was never ordered in, and routes keys to
// an internal key window that never exists. For such windows the test host does AppKit's part:
// hit-test from the theme frame, make the nearest accepting view first responder on a left
// press, send the mouse events to the hit view, and send keys to the event's own window. Blood's
// routing before it and the views after it are the real ones.
static IMP g_window_send_orig;
static IMP g_app_send_orig;
static IMP g_is_key_orig;
static IMP g_key_window_orig;
static __weak NSWindow *g_key;
static __weak NSView *g_pressed;

static bool hidden_window(NSWindow *w) { return w && !w.isVisible; }

static BOOL is_key_window(id self, SEL cmd) {
    NSWindow *k = g_key;
    if (k && self == k) return YES;
    return ((BOOL (*)(id, SEL))g_is_key_orig)(self, cmd);
}

static id key_window(id self, SEL cmd) {
    NSWindow *k = g_key;
    if (k) return k;
    return ((id (*)(id, SEL))g_key_window_orig)(self, cmd);
}

static void window_send(id self, SEL cmd, NSEvent *e) {
    NSWindow *w = self;
    NSEventType t = e.type;
    bool mouse = t == NSEventTypeLeftMouseDown || t == NSEventTypeLeftMouseUp || t == NSEventTypeLeftMouseDragged ||
        t == NSEventTypeRightMouseDown || t == NSEventTypeRightMouseUp || t == NSEventTypeRightMouseDragged ||
        t == NSEventTypeMouseMoved || t == NSEventTypeScrollWheel;
    if (!mouse || !hidden_window(w)) { ((void (*)(id, SEL, NSEvent *))g_window_send_orig)(self, cmd, e); return; }
    NSView *frame = w.contentView.superview ?: w.contentView;
    NSPoint p = frame.superview ? [frame.superview convertPoint:e.locationInWindow fromView:nil] : e.locationInWindow;
    NSView *hit = [frame hitTest:p];
    if (!hit) return;
    switch (t) {
    case NSEventTypeLeftMouseDown: {
        g_pressed = hit;
        NSView *r = hit;
        while (r && !r.acceptsFirstResponder) r = r.superview;
        if (r && w.firstResponder != r) [w makeFirstResponder:r];
        [hit mouseDown:e];
        break;
    }
    case NSEventTypeRightMouseDown: g_pressed = hit; [hit rightMouseDown:e]; break;
    case NSEventTypeLeftMouseUp: [(g_pressed ?: hit) mouseUp:e]; break;
    case NSEventTypeRightMouseUp: [(g_pressed ?: hit) rightMouseUp:e]; break;
    case NSEventTypeLeftMouseDragged: [(g_pressed ?: hit) mouseDragged:e]; break;
    case NSEventTypeRightMouseDragged: [(g_pressed ?: hit) rightMouseDragged:e]; break;
    case NSEventTypeScrollWheel: [hit scrollWheel:e]; break;
    default: [hit mouseMoved:e]; break;
    }
}

static void app_send(id self, SEL cmd, NSEvent *e) {
    NSEventType t = e.type;
    NSWindow *w = e.window;
    if ((t == NSEventTypeKeyDown || t == NSEventTypeKeyUp) && hidden_window(w) && w == g_key) {
        if (t == NSEventTypeKeyDown && (e.modifierFlags & NSEventModifierFlagCommand) && [w performKeyEquivalent:e]) return;
        [w sendEvent:e];
        return;
    }
    ((void (*)(id, SEL, NSEvent *))g_app_send_orig)(self, cmd, e);
}

static IMP swap(Class c, SEL s, IMP imp) { return method_setImplementation(class_getInstanceMethod(c, s), imp); }

// ---- input ----

static NSInteger g_event_number = 1;

static NSEvent *mouse_event(NSWindow *w, NSEventType t, NSPoint p, NSEventModifierFlags mods, NSInteger clicks) {
    bool down = t == NSEventTypeLeftMouseDown || t == NSEventTypeRightMouseDown || t == NSEventTypeLeftMouseDragged || t == NSEventTypeRightMouseDragged;
    return [NSEvent mouseEventWithType:t location:p modifierFlags:mods timestamp:NSProcessInfo.processInfo.systemUptime
                          windowNumber:w.windowNumber context:nil eventNumber:g_event_number++ clickCount:t == NSEventTypeMouseMoved ? 0 : clicks pressure:down ? 1.0f : 0.0f];
}

static NSEvent *key_event(NSWindow *w, bool down, NSString *chars, NSString *plain, unsigned short code, NSEventModifierFlags mods) {
    return [NSEvent keyEventWithType:down ? NSEventTypeKeyDown : NSEventTypeKeyUp location:NSZeroPoint modifierFlags:mods
                           timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:w.windowNumber context:nil
                          characters:chars charactersIgnoringModifiers:plain isARepeat:NO keyCode:code];
}

// The window input goes to becomes the in-process key window, with the notifications AppKit
// posts when a window becomes key, so views that track it (WebKit's do) see an active window.
// Answers whether it changed.
static bool make_key(NSWindow *w) {
    NSWindow *old = g_key;
    if (old == w) return false;
    g_key = w;
    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    if (old) [nc postNotificationName:NSWindowDidResignKeyNotification object:old];
    [nc postNotificationName:NSWindowDidBecomeKeyNotification object:w];
    return true;
}

// How long input waits after its window became key. WebKit sends a window's new state to its
// page later in the run loop than the input, so a page whose window just became key would drop
// the first press; a person never clicks that soon after a window comes forward.
static const double KEY_SETTLE_S = 0.1;

// Posts the events, then a sentinel; the command is answered when the app has taken it.
static void post_batch(id rid, NSWindow *w, NSArray<NSEvent *> *events) {
    if (!g_batches) { g_batches = [NSMutableArray array]; g_batch_ids = [NSMutableDictionary dictionary]; }
    bool fresh = make_key(w);
    unsigned long seq = ++g_seq;
    Batch b = { seq, w.windowNumber, 0, 0, 0, false };
    [g_batches addObject:[NSValue valueWithBytes:&b objCType:@encode(Batch)]];
    g_batch_ids[@(seq)] = rid ?: [NSNull null];
    NSEvent *s = [NSEvent otherEventWithType:NSEventTypeApplicationDefined location:NSZeroPoint modifierFlags:0 timestamp:0
                                windowNumber:w.windowNumber context:nil subtype:SENTINEL data1:(NSInteger)seq data2:0];
    void (^post)(void) = ^{
        for (NSEvent *e in events) [NSApp postEvent:e atStart:NO];
        [NSApp postEvent:s atStart:NO];
    };
    if (fresh) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(KEY_SETTLE_S * NSEC_PER_SEC)), dispatch_get_main_queue(), post);
    else post();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(INPUT_LIMIT_S * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        for (NSUInteger i = 0; i < g_batches.count; i++) {
            Batch x;
            [g_batches[i] getValue:&x];
            if (x.seq == seq) { finish_batch(i, [NSString stringWithFormat:@"the app did not take the input within %.0f s", INPUT_LIMIT_S]); return; }
        }
    });
}

static bool mods_of(NSDictionary *d, NSEventModifierFlags *out, NSString **why) {
    *out = 0;
    id list = d[@"mods"];
    if (!list) return true;
    if (![list isKindOfClass:[NSArray class]]) { *why = @"mods must be a list such as [\"cmd\", \"shift\"]"; return false; }
    for (id m in (NSArray *)list) {
        if ([m isEqual:@"cmd"]) *out |= NSEventModifierFlagCommand;
        else if ([m isEqual:@"shift"]) *out |= NSEventModifierFlagShift;
        else if ([m isEqual:@"alt"] || [m isEqual:@"option"]) *out |= NSEventModifierFlagOption;
        else if ([m isEqual:@"ctrl"]) *out |= NSEventModifierFlagControl;
        else { *why = [NSString stringWithFormat:@"unknown modifier %@; use cmd, shift, alt or ctrl", m]; return false; }
    }
    return true;
}

static bool point_arg(NSDictionary *d, NSString *key, double *x, double *y, NSString **why) {
    NSDictionary *p = key ? d[key] : d;
    if (key && ![p isKindOfClass:[NSDictionary class]]) { *why = [NSString stringWithFormat:@"%@ must be {\"x\": X, \"y\": Y}", key]; return false; }
    if (!number(p, @"x", x) || !number(p, @"y", y)) { *why = key ? [NSString stringWithFormat:@"%@ needs numbers x and y", key] : @"needs numbers x and y"; return false; }
    return true;
}

static void cmd_click(id rid, NSDictionary *d, bool right_default) {
    NSString *why = nil;
    NSWindow *w = target_window(d, &why);
    double x, y, count = 1;
    if (!w || !point_arg(d, nil, &x, &y, &why)) { refuse(rid, why); return; }
    NSString *button = text(d, @"button") ?: (right_default ? @"right" : @"left");
    if (![button isEqual:@"left"] && ![button isEqual:@"right"]) { refuse(rid, @"button must be left or right"); return; }
    if (d[@"count"] && (!number(d, @"count", &count) || count < 1 || count > 3 || count != floor(count))) { refuse(rid, @"count must be 1, 2 or 3"); return; }
    NSEventModifierFlags mods;
    if (!mods_of(d, &mods, &why)) { refuse(rid, why); return; }
    bool right = [button isEqual:@"right"];
    NSPoint p = window_point(w, x, y);
    NSMutableArray *ev = [NSMutableArray arrayWithObject:mouse_event(w, NSEventTypeMouseMoved, p, mods, 0)];
    for (NSInteger i = 1; i <= (NSInteger)count; i++) {
        [ev addObject:mouse_event(w, right ? NSEventTypeRightMouseDown : NSEventTypeLeftMouseDown, p, mods, i)];
        [ev addObject:mouse_event(w, right ? NSEventTypeRightMouseUp : NSEventTypeLeftMouseUp, p, mods, i)];
    }
    post_batch(rid, w, ev);
}

static void cmd_drag(id rid, NSDictionary *d) {
    NSString *why = nil;
    NSWindow *w = target_window(d, &why);
    double x0, y0, x1, y1, steps = 8;
    if (!w || !point_arg(d, @"from", &x0, &y0, &why) || !point_arg(d, @"to", &x1, &y1, &why)) { refuse(rid, why); return; }
    if (d[@"steps"] && (!number(d, @"steps", &steps) || steps < 1 || steps > 200 || steps != floor(steps))) { refuse(rid, @"steps must be a whole number from 1 to 200"); return; }
    NSPoint a = window_point(w, x0, y0);
    NSMutableArray *ev = [NSMutableArray array];
    [ev addObject:mouse_event(w, NSEventTypeMouseMoved, a, 0, 0)];
    [ev addObject:mouse_event(w, NSEventTypeLeftMouseDown, a, 0, 1)];
    for (int i = 1; i <= (int)steps; i++) {
        double f = (double)i / steps;
        [ev addObject:mouse_event(w, NSEventTypeLeftMouseDragged, window_point(w, x0 + (x1 - x0) * f, y0 + (y1 - y0) * f), 0, 1)];
    }
    [ev addObject:mouse_event(w, NSEventTypeLeftMouseUp, window_point(w, x1, y1), 0, 1)];
    post_batch(rid, w, ev);
}

static void cmd_scroll(id rid, NSDictionary *d) {
    NSString *why = nil;
    NSWindow *w = target_window(d, &why);
    double x, y, dx = 0, dy = 0;
    if (!w || !point_arg(d, nil, &x, &y, &why)) { refuse(rid, why); return; }
    if ((d[@"dx"] && !number(d, @"dx", &dx)) || (d[@"dy"] && !number(d, @"dy", &dy)) || fabs(dx) > 10000 || fabs(dy) > 10000) { refuse(rid, @"dx and dy must be numbers of points, at most 10000"); return; }
    NSPoint p = window_point(w, x, y);
    NSPoint s = [w convertPointToScreen:p];
    CGFloat top = NSScreen.screens.firstObject.frame.size.height;
    CGEventRef cg = CGEventCreateScrollWheelEvent(NULL, kCGScrollEventUnitPixel, 2, (int32_t)lround(dy), (int32_t)lround(dx));
    if (!cg) { refuse(rid, @"could not make a scroll event"); return; }
    CGEventSetLocation(cg, CGPointMake(s.x, top - s.y));
    // NSEvent takes its window from field 51, the one a mouse event made with windowNumber: carries;
    // the public window-under-pointer fields do not give a scroll event a window.
    CGEventSetIntegerValueField(cg, (CGEventField)51, w.windowNumber);
    // The window server cannot place an event in a window it never showed, so NSEvent would give the
    // wheel a point outside it, and Blood would never pass it to a native view under the pointer.
    // CGEventSetWindowLocation is private: without it, the wheel still reaches Blood's own view.
    void (*set_at)(CGEventRef, CGPoint) = (void (*)(CGEventRef, CGPoint))dlsym(RTLD_DEFAULT, "CGEventSetWindowLocation");
    if (set_at) set_at(cg, CGPointMake(p.x, w.frame.size.height - p.y));
    NSEvent *e = [NSEvent eventWithCGEvent:cg];
    CFRelease(cg);
    if (!e) { refuse(rid, @"could not make a scroll event"); return; }
    post_batch(rid, w, @[ mouse_event(w, NSEventTypeMouseMoved, p, 0, 0), e ]);
}

typedef struct { const char *name; unsigned short code; unichar ch; } NamedKey;
static const NamedKey NAMED[] = {
    { "Enter", 36, '\r' }, { "Return", 36, '\r' }, { "Tab", 48, '\t' }, { "Escape", 53, 0x1b }, { "Backspace", 51, 0x7f },
    { "Space", 49, ' ' }, { "Delete", 117, NSDeleteFunctionKey }, { "Up", 126, NSUpArrowFunctionKey },
    { "Down", 125, NSDownArrowFunctionKey }, { "Left", 123, NSLeftArrowFunctionKey }, { "Right", 124, NSRightArrowFunctionKey },
    { "Home", 115, NSHomeFunctionKey }, { "End", 119, NSEndFunctionKey }, { "PageUp", 116, NSPageUpFunctionKey },
    { "PageDown", 121, NSPageDownFunctionKey }, { "F1", 122, NSF1FunctionKey }, { "F2", 120, NSF2FunctionKey },
    { "F3", 99, NSF3FunctionKey }, { "F4", 118, NSF4FunctionKey }, { "F5", 96, NSF5FunctionKey }, { "F6", 97, NSF6FunctionKey },
    { "F7", 98, NSF7FunctionKey }, { "F8", 100, NSF8FunctionKey }, { "F9", 101, NSF9FunctionKey }, { "F10", 109, NSF10FunctionKey },
    { "F11", 103, NSF11FunctionKey }, { "F12", 111, NSF12FunctionKey },
};

// ANSI key codes for the characters on a US keyboard, so a chord names the key a person presses.
static unsigned short char_code(unichar c) {
    static const char keys[51] = "asdfhgzxcv\0bqweryt123465=97-80]ou[ip\0lj'k;\\,/nm.\0\0\x60";
    if (c >= 'A' && c <= 'Z') c += 32;
    for (unsigned short i = 0; i < 51; i++) if (keys[i] && (unichar)keys[i] == c) return i;
    if (c == ' ') return 49;
    return 0;
}

static void key_pair(NSMutableArray *ev, NSWindow *w, NSString *chars, NSString *plain, unsigned short code, NSEventModifierFlags mods) {
    [ev addObject:key_event(w, true, chars, plain, code, mods)];
    [ev addObject:key_event(w, false, chars, plain, code, mods)];
}

static void cmd_key(id rid, NSDictionary *d) {
    NSString *why = nil;
    NSWindow *w = target_window(d, &why);
    if (!w) { refuse(rid, why); return; }
    NSString *key = text(d, @"key");
    NSEventModifierFlags mods;
    if (!key || !key.length) { refuse(rid, @"key must name a key, such as \"Enter\", \"Right\" or \"a\""); return; }
    if (!mods_of(d, &mods, &why)) { refuse(rid, why); return; }
    NSMutableArray *ev = [NSMutableArray array];
    for (size_t i = 0; i < sizeof NAMED / sizeof *NAMED; i++) {
        if ([key isEqualToString:@(NAMED[i].name)]) {
            NSString *c = [NSString stringWithCharacters:&NAMED[i].ch length:1];
            key_pair(ev, w, c, c, NAMED[i].code, mods);
            post_batch(rid, w, ev);
            return;
        }
    }
    if ([key rangeOfComposedCharacterSequenceAtIndex:0].length != key.length) { refuse(rid, [NSString stringWithFormat:@"unknown key %@; name one such as Enter or give one character", key]); return; }
    unichar c = [key characterAtIndex:0];
    if (c >= 'A' && c <= 'Z') mods |= NSEventModifierFlagShift;
    key_pair(ev, w, key, key.lowercaseString, char_code(c), mods);
    post_batch(rid, w, ev);
}

static void cmd_type(id rid, NSDictionary *d) {
    NSString *why = nil;
    NSWindow *w = target_window(d, &why);
    NSString *s = text(d, @"text");
    if (!w) { refuse(rid, why); return; }
    if (!s) { refuse(rid, @"text must be a string"); return; }
    if (s.length > 10000) { refuse(rid, @"text is longer than 10000 characters"); return; }
    NSMutableArray *ev = [NSMutableArray array];
    [s enumerateSubstringsInRange:NSMakeRange(0, s.length) options:NSStringEnumerationByComposedCharacterSequences usingBlock:^(NSString *ch, NSRange r1, NSRange r2, BOOL *stop) {
        (void)r1; (void)r2; (void)stop;
        unichar c = [ch characterAtIndex:0];
        if (c == '\n' || c == '\r') { key_pair(ev, w, @"\r", @"\r", 36, 0); return; }
        if (c == '\t') { key_pair(ev, w, @"\t", @"\t", 48, 0); return; }
        NSEventModifierFlags mods = (c >= 'A' && c <= 'Z') ? NSEventModifierFlagShift : 0;
        key_pair(ev, w, ch, ch.lowercaseString, ch.length == 1 ? char_code(c) : 0, mods);
    }];
    post_batch(rid, w, ev);
}

// ---- looking ----

static NSDictionary *window_info(NSWindow *w) {
    NSView *mv = metal_view(w);
    double u = ui_scale(mv);
    NSSize c = w.contentView.bounds.size;
    return @{ @"number": @(w.windowNumber), @"class": NSStringFromClass([w class]), @"title": w.title ?: @"", @"frame": rect(w.frame),
              @"content": @{ @"w": @(c.width / u), @"h": @(c.height / u) }, @"visible": @(w.isVisible), @"onscreen": @((bool)(w.isOnActiveSpace && w.isVisible)),
              @"alpha": @(w.alphaValue), @"key": @(w.isKeyWindow), @"blood": @((bool)(mv != nil)), @"scale": @(u),
              @"occluded": @((bool)((w.occlusionState & NSWindowOcclusionStateVisible) == 0)),
              @"responder": w.firstResponder ? NSStringFromClass([w.firstResponder class]) : @"" };
}

static void cmd_windows(id rid) {
    NSMutableArray *list = [NSMutableArray array];
    for (NSWindow *w in NSApp.windows) [list addObject:window_info(w)];
    NSRunningApplication *front = NSWorkspace.sharedWorkspace.frontmostApplication;
    answer(rid, @{ @"windows": list, @"onscreen": @(mint_testhost_onscreen()), @"active": @(NSApp.isActive),
                   @"frontmost": @((bool)(front && front.processIdentifier == getpid())), @"policy": @((long)NSApp.activationPolicy),
                   @"ls_policy": @((long)NSRunningApplication.currentApplication.activationPolicy) });
}

static NSDictionary *view_node(NSView *v, int depth) {
    NSMutableArray *kids = [NSMutableArray array];
    if (depth < MAX_DEPTH) for (NSView *s in v.subviews) [kids addObject:view_node(s, depth + 1)];
    return @{ @"class": NSStringFromClass([v class]), @"frame": rect(v.frame), @"hidden": @(v.isHidden), @"children": kids };
}

static void cmd_views(id rid, NSDictionary *d) {
    NSString *why = nil;
    NSWindow *w = target_window(d, &why);
    if (!w) { refuse(rid, why); return; }
    NSView *root = w.contentView.superview ?: w.contentView;
    answer(rid, @{ @"window": @(w.windowNumber), @"root": root ? view_node(root, 0) : @{} });
}

static id ax_value(id el) {
    if (![el respondsToSelector:@selector(accessibilityValue)]) return [NSNull null];
    id v = [el accessibilityValue];
    if (!v) return [NSNull null];
    if ([v isKindOfClass:[NSString class]] || [v isKindOfClass:[NSNumber class]]) return v;
    return [v description] ?: [NSNull null];
}

static NSString *ax_text(id el, SEL s) {
    if (![el respondsToSelector:s]) return @"";
    id v = ((id (*)(id, SEL))objc_msgSend)(el, s);
    return [v isKindOfClass:[NSString class]] ? v : @"";
}

static bool ax_flag(id el, SEL s) {
    return [el respondsToSelector:s] && ((BOOL (*)(id, SEL))objc_msgSend)(el, s);
}

// The tree a screen reader sees: elements only, with the frames in Blood's logical points.
static void ax_walk(NSWindow *w, id el, int depth, NSMutableArray *into, int *count) {
    if (depth > MAX_DEPTH || *count >= MAX_NODES) return;
    NSArray *kids = [el respondsToSelector:@selector(accessibilityChildren)] ? [el accessibilityChildren] : nil;
    bool element = [el respondsToSelector:@selector(isAccessibilityElement)] && [el isAccessibilityElement];
    if (!element) {
        for (id k in kids) ax_walk(w, k, depth + 1, into, count);
        return;
    }
    (*count)++;
    NSMutableArray *children = [NSMutableArray array];
    for (id k in kids) ax_walk(w, k, depth + 1, children, count);
    NSRect frame = [el respondsToSelector:@selector(accessibilityFrame)] ? [el accessibilityFrame] : NSZeroRect;
    [into addObject:@{ @"role": ax_text(el, @selector(accessibilityRole)), @"subrole": ax_text(el, @selector(accessibilitySubrole)),
                       @"title": ax_text(el, @selector(accessibilityTitle)), @"label": ax_text(el, @selector(accessibilityLabel)),
                       @"value": ax_value(el), @"frame": rect(logical_rect(w, frame)),
                       @"focused": @(ax_flag(el, @selector(isAccessibilityFocused))),
                       @"enabled": @(ax_flag(el, @selector(isAccessibilityEnabled))), @"children": children }];
}

static void cmd_tree(id rid, NSDictionary *d) {
    NSArray *wins;
    if (d[@"window"] != nil) {
        NSString *why = nil;
        NSWindow *w = target_window(d, &why);
        if (!w) { refuse(rid, why); return; }
        wins = @[ w ];
    } else {
        wins = blood_windows();
    }
    NSMutableArray *out = [NSMutableArray array];
    for (NSWindow *w in wins) {
        NSMutableArray *nodes = [NSMutableArray array];
        int count = 0;
        if (w.contentView) ax_walk(w, w.contentView, 0, nodes, &count);
        [out addObject:@{ @"window": @(w.windowNumber), @"nodes": nodes }];
    }
    answer(rid, @{ @"windows": out });
}

static void collect_web_views(NSView *v, Class wk, NSMutableArray *into) {
    if ([v isKindOfClass:wk]) { [into addObject:v]; return; }
    for (NSView *s in v.subviews) collect_web_views(s, wk, into);
}

// ---- the host's web views ----
//
// The host's slot views (packages/host/native/macos/web.m) carry mint* properties for this: the
// view and slot they hold, and how often they were placed, parented and loaded. They are read by
// key, so nothing here links against the host.

static void collect_slot_views(NSView *v, Class slot, NSMutableArray *into) {
    if ([v isKindOfClass:slot]) { [into addObject:v]; return; }
    for (NSView *s in v.subviews) collect_slot_views(s, slot, into);
}

static NSArray<NSView *> *slot_views(void) {
    Class slot = NSClassFromString(@"MintSlotView");
    NSMutableArray *out = [NSMutableArray array];
    if (slot) for (NSWindow *w in NSApp.windows) if (w.contentView) collect_slot_views(w.contentView, slot, out);
    return out;
}

static NSView *web_in(NSView *v) {
    Class wk = NSClassFromString(@"WKWebView");
    NSMutableArray *found = [NSMutableArray array];
    if (wk) collect_web_views(v, wk, found);
    return found.firstObject;
}

static uint64_t prop(NSView *v, NSString *key) { return [[v valueForKey:key] unsignedLongLongValue]; }

// Every host web view ever made, so a view that is in no window (an exercise, an importer, a
// slot not drawn) can still be reached. The host's MintWebView gets an init of its own that
// records it and then runs WKWebView's, whoever else has wrapped that.
static NSHashTable *g_host_webs;

static id host_web_init(id self, SEL cmd, NSRect frame, id config) {
    Class mine = NSClassFromString(@"MintWebView");
    struct objc_super sup = { self, class_getSuperclass(mine) };
    id v = ((id (*)(struct objc_super *, SEL, NSRect, id))objc_msgSendSuper)(&sup, cmd, frame, config);
    if (v) [g_host_webs addObject:v];
    return v;
}

static void record_host_webs(void) {
    g_host_webs = [NSHashTable weakObjectsHashTable];
    Class mine = NSClassFromString(@"MintWebView");
    SEL s = @selector(initWithFrame:configuration:);
    Method m = mine ? class_getInstanceMethod(mine, s) : NULL;
    if (m) class_addMethod(mine, s, (IMP)host_web_init, method_getTypeEncoding(m));
}

// The host's web view `which`, in a window or not: the one inside the slot view naming it.
static NSView *host_web(uint64_t which) {
    for (NSView *c in slot_views()) if (prop(c, @"mintView") == which && web_in(c)) return web_in(c);
    Class slot = NSClassFromString(@"MintSlotView");
    for (NSView *w in g_host_webs) {
        NSView *c = w.superview;
        while (c && !(slot && [c isKindOfClass:slot])) c = c.superview;
        if (c && prop(c, @"mintView") == which) return w;
    }
    return nil;
}

// A view's frame in Blood's logical points from the top left of its window's Blood view.
static NSDictionary *logical_frame(NSView *v) {
    NSWindow *w = v.window;
    if (!w) return rect(NSZeroRect);
    return rect(logical_rect(w, [w convertRectToScreen:[v convertRect:v.bounds toView:nil]]));
}

static NSDictionary *slot_info(NSView *c) {
    NSWindow *w = c.window;
    NSView *root = c.superview;
    NSView *web = web_in(c);
    NSView *rounder = c.subviews.firstObject;
    double u = ui_scale(metal_view(w));
    NSUInteger at = [root.subviews indexOfObjectIdenticalTo:c];
    pid_t pid = 0;
    SEL ps = NSSelectorFromString(@"_webProcessIdentifier");
    if ([web respondsToSelector:ps]) pid = ((pid_t (*)(id, SEL))objc_msgSend)(web, ps);
    NSURL *url = [web respondsToSelector:@selector(URL)] ? [web valueForKey:@"URL"] : nil;
    return @{ @"view": @(prop(c, @"mintView")), @"slot": @(prop(c, @"mintSlot")), @"window": @(w.windowNumber),
              @"frame": logical_frame(c), @"web": web ? logical_frame(web) : rect(NSZeroRect), @"hidden": @(c.isHidden),
              @"index": @(at == NSNotFound ? -1 : (long)at), @"placed": @(prop(c, @"mintPlaced")), @"parents": @(prop(c, @"mintParents")),
              @"page": @(prop(c, @"mintPage")), @"loads": @(prop(c, @"mintLoads")), @"clips": @(c.layer.masksToBounds),
              @"radius": @(rounder.layer.cornerRadius / u), @"masked": @((bool)(rounder.layer.mask != nil)), @"pid": @(pid),
              @"url": url.absoluteString ?: @"" };
}

static NSArray *subview_classes(NSView *root) {
    NSMutableArray *out = [NSMutableArray array];
    for (NSView *s in root.subviews) [out addObject:NSStringFromClass([s class])];
    return out;
}

// Every web view the host has in a window, and each window's content view order, bottom first.
static void cmd_slots(id rid) {
    NSMutableArray *slots = [NSMutableArray array];
    for (NSView *c in slot_views()) [slots addObject:slot_info(c)];
    NSMutableArray *order = [NSMutableArray array];
    for (NSWindow *w in blood_windows()) [order addObject:@{ @"window": @(w.windowNumber), @"subviews": subview_classes(w.contentView) }];
    answer(rid, @{ @"slots": slots, @"order": order });
}

// What AppKit's hit test finds at a point, as a click there would reach it.
static void cmd_hit(id rid, NSDictionary *d) {
    NSString *why = nil;
    NSWindow *w = target_window(d, &why);
    double x, y;
    if (!w || !point_arg(d, nil, &x, &y, &why)) { refuse(rid, why); return; }
    NSView *frame = w.contentView.superview ?: w.contentView;
    NSPoint p = window_point(w, x, y);
    NSView *hit = [frame hitTest:frame.superview ? [frame.superview convertPoint:p fromView:nil] : p];
    Class slot = NSClassFromString(@"MintSlotView");
    NSView *in = hit;
    while (in && !(slot && [in isKindOfClass:slot])) in = in.superview;
    answer(rid, @{ @"class": hit ? NSStringFromClass([hit class]) : @"", @"view": @(in ? prop(in, @"mintView") : 0) });
}

// Text through the key window's first responder as an input method gives it: marked text first,
// then the committed text in its place.
static void cmd_ime(id rid, NSDictionary *d) {
    NSString *why = nil;
    NSWindow *w = target_window(d, &why);
    NSString *marked = text(d, @"marked"), *commit = text(d, @"commit");
    if (!w) { refuse(rid, why); return; }
    if (!marked || !commit) { refuse(rid, @"marked and commit must be strings"); return; }
    id r = w.firstResponder;
    if (![r conformsToProtocol:@protocol(NSTextInputClient)]) { refuse(rid, [NSString stringWithFormat:@"the first responder %@ takes no input method text", NSStringFromClass([r class])]); return; }
    id<NSTextInputClient> c = r;
    [c setMarkedText:marked selectedRange:NSMakeRange(marked.length, 0) replacementRange:NSMakeRange(NSNotFound, 0)];
    bool had = [c hasMarkedText];
    [c insertText:commit replacementRange:NSMakeRange(NSNotFound, 0)];
    answer(rid, @{ @"marked": @(had), @"after": @([c hasMarkedText]), @"responder": NSStringFromClass([r class]) });
}

static void cmd_js(id rid, NSDictionary *d) {
    NSString *code = text(d, @"code");
    double index = 0, which = 0;
    if (!code) { refuse(rid, @"code must be a string of JavaScript"); return; }
    if (d[@"view"] && (!number(d, @"view", &index) || index < 0 || index != floor(index))) { refuse(rid, @"view must be the index of a web view, from 0"); return; }
    if (d[@"web"] && (!number(d, @"web", &which) || which < 1 || which != floor(which))) { refuse(rid, @"web must be the id of one of the host's views, from 1"); return; }
    Class wk = NSClassFromString(@"WKWebView");
    NSMutableArray *views = [NSMutableArray array];
    if (d[@"web"]) {
        NSView *w = host_web((uint64_t)which);
        if (w) [views addObject:w];
        if (!views.count) { refuse(rid, [NSString stringWithFormat:@"the host has no view %llu", (unsigned long long)which]); return; }
    } else if (wk) {
        for (NSWindow *w in NSApp.windows) if (w.contentView) collect_web_views(w.contentView.superview ?: w.contentView, wk, views);
    }
    if ((NSUInteger)index >= views.count) { refuse(rid, [NSString stringWithFormat:@"no web view %ld: the app has %lu", (long)index, (unsigned long)views.count]); return; }
    __block bool done = false;
    void (^finish)(id, NSError *) = ^(id value, NSError *err) {
        if (done) return;
        done = true;
        if (err) { refuse(rid, [NSString stringWithFormat:@"JavaScript failed: %@", err.localizedDescription]); return; }
        id v = value ?: [NSNull null];
        if (![NSJSONSerialization isValidJSONObject:@[ v ]]) v = [v description] ?: [NSNull null];
        answer(rid, @{ @"value": v });
    };
    ((void (*)(id, SEL, NSString *, id))objc_msgSend)(views[(NSUInteger)index], NSSelectorFromString(@"evaluateJavaScript:completionHandler:"), code, finish);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(INPUT_LIMIT_S * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (!done) { done = true; refuse(rid, @"JavaScript did not answer within 10 s"); }
    });
}

// ---- the host's PDF pages and secure field ----

static NSView *slot_view(uint64_t view) {
    for (NSView *c in slot_views()) if (prop(c, @"mintView") == view) return c;
    return nil;
}

// Every text an element and the elements under it give a screen reader.
static void ax_texts(id el, int depth, NSMutableArray *into) {
    if (!el || depth > MAX_DEPTH || into.count > 2000) return;
    SEL sels[] = { @selector(accessibilityValue), @selector(accessibilityTitle), @selector(accessibilityLabel), @selector(accessibilityHelp),
                   @selector(accessibilityPlaceholderValue), @selector(accessibilitySelectedText), @selector(accessibilityValueDescription) };
    for (size_t i = 0; i < sizeof sels / sizeof *sels; i++) {
        if (![el respondsToSelector:sels[i]]) continue;
        id v = ((id (*)(id, SEL))objc_msgSend)(el, sels[i]);
        if ([v isKindOfClass:[NSString class]] && [v length]) [into addObject:v];
        else if ([v isKindOfClass:[NSAttributedString class]] && [v length]) [into addObject:[v string]];
    }
    if ([el respondsToSelector:@selector(accessibilityNumberOfCharacters)] && [el respondsToSelector:@selector(accessibilityStringForRange:)]) {
        NSInteger n = [el accessibilityNumberOfCharacters];
        if (n > 0 && n < 100000) {
            NSString *t = [el accessibilityStringForRange:NSMakeRange(0, (NSUInteger)n)];
            if (t.length) [into addObject:t];
        }
    }
    NSArray *kids = [el respondsToSelector:@selector(accessibilityChildren)] ? [el accessibilityChildren] : nil;
    for (id k in kids) ax_texts(k, depth + 1, into);
}

// A picture of the view and every view in it, as they draw themselves: its size and a hash of
// its pixels, and the PNG when asked.
static NSDictionary *snapshot(NSView *v, bool png) {
    NSRect b = v.bounds;
    if (b.size.width < 1 || b.size.height < 1) return @{ @"w": @0, @"h": @0, @"hash": @0 };
    NSBitmapImageRep *rep = [v bitmapImageRepForCachingDisplayInRect:b];
    [v cacheDisplayInRect:b toBitmapImageRep:rep];
    uint64_t h = 1469598103934665603ull;
    const uint8_t *px = rep.bitmapData;
    size_t n = (size_t)rep.bytesPerRow * (size_t)rep.pixelsHigh;
    for (size_t i = 0; i < n; i++) h = (h ^ px[i]) * 1099511628211ull;
    NSMutableDictionary *out = [@{ @"w": @(rep.pixelsWide), @"h": @(rep.pixelsHigh), @"hash": [NSString stringWithFormat:@"%016llx", h] } mutableCopy];
    if (png) out[@"png"] = [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] base64EncodedStringWithOptions:0] ?: @"";
    return out;
}

// What a host view other than a web view shows: a PDF's page, its page count and the text
// selected; a secure field's length and whether it is being edited, never its text.
static void cmd_native(id rid, NSDictionary *d) {
    double which = 0;
    if (!number(d, @"web", &which) || which < 1 || which != floor(which)) { refuse(rid, @"web must be the id of one of the host's views, from 1"); return; }
    NSView *c = slot_view((uint64_t)which);
    if (!c) { refuse(rid, [NSString stringWithFormat:@"the host has no view %llu in a window", (unsigned long long)which]); return; }
    NSView *content = [c.subviews.firstObject subviews].firstObject;
    NSMutableDictionary *out = [@{ @"class": content ? NSStringFromClass([content class]) : @"", @"frame": logical_frame(c), @"hidden": @(c.isHidden) } mutableCopy];
    NSWindow *w = c.window;
    if ([content isKindOfClass:[PDFView class]]) {
        PDFView *pv = (PDFView *)content;
        PDFPage *page = pv.currentPage;
        out[@"page"] = @(page ? [pv.document indexForPage:page] + 1 : 0);
        out[@"pages"] = @(pv.document.pageCount);
        out[@"selection"] = pv.currentSelection.string ?: @"";
        out[@"focused"] = @((bool)(w.firstResponder && [w.firstResponder isKindOfClass:[NSView class]] && [(NSView *)w.firstResponder isDescendantOf:pv]));
        out[@"url"] = pv.document.documentURL.path ?: @"";
        // The links of the page shown, where a click on each lands.
        NSMutableArray *links = [NSMutableArray array];
        for (PDFAnnotation *an in page.annotations) {
            NSURL *u = an.URL ?: ([an.action isKindOfClass:[PDFActionURL class]] ? ((PDFActionURL *)an.action).URL : nil);
            PDFDestination *dest = an.destination ?: ([an.action isKindOfClass:[PDFActionGoTo class]] ? ((PDFActionGoTo *)an.action).destination : nil);
            if (!u && !dest) continue;
            NSRect r = [pv convertRect:an.bounds fromPage:page];
            NSRect inWindow = [pv convertRect:r toView:nil];
            [links addObject:@{ @"url": u.absoluteString ?: @"", @"page": @(dest.page ? [pv.document indexForPage:dest.page] + 1 : 0),
                                @"frame": rect(logical_rect(w, [w convertRectToScreen:inWindow])) }];
        }
        out[@"links"] = links;
    } else if ([content isKindOfClass:[NSSecureTextField class]]) {
        NSTextField *f = (NSTextField *)content;
        NSText *editor = f.currentEditor;
        out[@"length"] = @((editor ? editor.string : f.stringValue).length);
        out[@"editing"] = @((bool)(editor != nil));
        NSUndoManager *um = editor ? editor.undoManager : w.undoManager;
        out[@"can_undo"] = @((bool)um.canUndo);
        out[@"can_redo"] = @((bool)um.canRedo);
        out[@"allows_undo"] = @((bool)([editor isKindOfClass:[NSTextView class]] && ((NSTextView *)editor).allowsUndo));
    }
    NSMutableArray *texts = [NSMutableArray array];
    ax_texts(content, 0, texts);
    out[@"ax"] = texts;
    if ([d[@"picture"] isEqual:@YES]) out[@"picture"] = snapshot(c, [d[@"png"] isEqual:@YES]);
    answer(rid, out);
}

// What a click on a link of the PDF view's page does in PDFKit's public terms: the view performs
// the link's action, in the order the native command lists them. A real click reaches PDFKit
// through gesture recognizers, which AppKit feeds only in a window that was ordered in, and the
// delivery above sends a hidden window's mouse events straight to the hit view.
static void cmd_pdf_link(id rid, NSDictionary *d) {
    double which = 0, index = 0;
    if (!number(d, @"web", &which) || !number(d, @"index", &index) || index < 0 || index != floor(index)) { refuse(rid, @"web must be a view's id and index a link's, from 0"); return; }
    NSView *c = slot_view((uint64_t)which);
    PDFView *pv = (PDFView *)[c.subviews.firstObject subviews].firstObject;
    if (![pv isKindOfClass:[PDFView class]]) { refuse(rid, @"that view shows no PDF"); return; }
    NSMutableArray<PDFAction *> *actions = [NSMutableArray array];
    for (PDFAnnotation *an in pv.currentPage.annotations) {
        PDFAction *a = an.action;
        if (!a && an.URL) a = [[PDFActionURL alloc] initWithURL:an.URL];
        if (!a && an.destination) a = [[PDFActionGoTo alloc] initWithDestination:an.destination];
        if (a) [actions addObject:a];
    }
    if ((NSUInteger)index >= actions.count) { refuse(rid, [NSString stringWithFormat:@"the page has %lu links", (unsigned long)actions.count]); return; }
    PDFAction *a = actions[(NSUInteger)index];
    [pv performAction:a];
    answer(rid, @{ @"action": NSStringFromClass([a class]) });
}

// An edit menu command, sent to the key window's first responder as its menu item would: only
// when the target leaves the item on.
static void cmd_action(id rid, NSDictionary *d) {
    NSString *name = text(d, @"name");
    NSArray *known = @[ @"copy:", @"cut:", @"paste:", @"selectAll:", @"undo:", @"redo:", @"delete:" ];
    if (!name || ![known containsObject:name]) { refuse(rid, [NSString stringWithFormat:@"name must be one of %@", [known componentsJoinedByString:@", "]]); return; }
    NSWindow *k = g_key;
    id r = k.firstResponder;
    SEL sel = NSSelectorFromString(name);
    id target = [NSApp targetForAction:sel to:nil from:nil];
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:name action:sel keyEquivalent:@""];
    bool enabled = target != nil;
    if (enabled && [target respondsToSelector:@selector(validateMenuItem:)]) enabled = [target validateMenuItem:item];
    else if (enabled && [target respondsToSelector:@selector(validateUserInterfaceItem:)]) enabled = [target validateUserInterfaceItem:item];
    bool handled = enabled && [NSApp sendAction:sel to:target from:nil];
    answer(rid, @{ @"handled": @(handled), @"enabled": @(enabled), @"responder": r ? NSStringFromClass([r class]) : @"", @"target": target ? NSStringFromClass([target class]) : @"" });
}

// Every pasteboard the app writes to through AppKit's names: the guard's private ones.
static void cmd_boards(id rid) {
    NSPasteboard *general = [NSPasteboard generalPasteboard], *find = [NSPasteboard pasteboardWithName:NSPasteboardNameFind];
    answer(rid, @{ @"general": [general stringForType:NSPasteboardTypeString] ?: @"", @"general_types": general.types ?: @[], @"general_changes": @(general.changeCount),
                   @"find": [find stringForType:NSPasteboardTypeString] ?: @"", @"find_types": find.types ?: @[] });
}

// ---- drops ----
//
// A drop without a drag session: a stand-in for what AppKit hands a destination, on a pasteboard
// of its own that nobody else reads. The driver does AppKit's part, as for clicks: it finds the
// deepest view under the point registered for one of the pasteboard's types and sends it the
// destination's messages in AppKit's order.

@interface MintStandInDrag : NSObject <NSDraggingInfo>
@property (nonatomic, strong) NSWindow *window;
@property (nonatomic) NSPoint location;
@property (nonatomic, strong) NSPasteboard *board;
@property (nonatomic, strong) id source;
@property (nonatomic) NSDragOperation mask;
@property (nonatomic) NSInteger sequence;
@property NSDraggingFormation draggingFormation;
@property BOOL animatesToDestination;
@property NSInteger numberOfValidItemsForDrop;
@end

@implementation MintStandInDrag
- (NSWindow *)draggingDestinationWindow { return self.window; }
- (NSDragOperation)draggingSourceOperationMask { return self.mask; }
- (NSPoint)draggingLocation { return self.location; }
- (NSPoint)draggedImageLocation { return self.location; }
- (NSImage *)draggedImage { return nil; }
- (NSPasteboard *)draggingPasteboard { return self.board; }
- (id)draggingSource { return self.source; }
- (NSInteger)draggingSequenceNumber { return self.sequence; }
- (void)slideDraggedImageTo:(NSPoint)p { (void)p; }
- (NSArray<NSString *> *)namesOfPromisedFilesDroppedAtDestination:(NSURL *)u { (void)u; return nil; }
- (void)enumerateDraggingItemsWithOptions:(NSDraggingItemEnumerationOptions)o forView:(NSView *)v classes:(NSArray<Class> *)c searchOptions:(NSDictionary *)s usingBlock:(void (^)(NSDraggingItem *, NSInteger, BOOL *))b {
    (void)o; (void)v; (void)c; (void)s; (void)b;
}
- (NSSpringLoadingHighlight)springLoadingHighlight { return NSSpringLoadingHighlightNone; }
- (void)resetSpringLoading {}
@end

static bool accepts(NSView *v, NSArray *types) {
    for (NSString *t in v.registeredDraggedTypes) if ([types containsObject:t]) return true;
    return false;
}

static void cmd_drop(id rid, NSDictionary *d) {
    NSString *why = nil;
    NSWindow *w = target_window(d, &why);
    double x, y;
    if (!w || !point_arg(d, nil, &x, &y, &why)) { refuse(rid, why); return; }
    NSArray *files = d[@"files"], *links = d[@"links"];
    NSString *str = text(d, @"text");
    if ((files && ![files isKindOfClass:[NSArray class]]) || (links && ![links isKindOfClass:[NSArray class]])) { refuse(rid, @"files and links must be lists of strings"); return; }
    NSMutableArray *objects = [NSMutableArray array];
    for (id f in files) { if (![f isKindOfClass:[NSString class]]) { refuse(rid, @"files must be paths"); return; } [objects addObject:[NSURL fileURLWithPath:f]]; }
    for (id l in links) {
        NSURL *u = [l isKindOfClass:[NSString class]] ? [NSURL URLWithString:l] : nil;
        if (!u) { refuse(rid, @"links must be addresses"); return; }
        [objects addObject:u];
    }
    if (str) [objects addObject:str];
    if (!objects.count) { refuse(rid, @"give files, links or text to drop"); return; }
    NSPasteboard *pb = [NSPasteboard pasteboardWithUniqueName];
    [pb clearContents];
    [pb writeObjects:objects];
    MintStandInDrag *info = [MintStandInDrag new];
    info.window = w;
    info.location = window_point(w, x, y);
    info.board = pb;
    info.mask = NSDragOperationCopy | NSDragOperationLink | NSDragOperationGeneric;
    info.sequence = ++g_event_number;
    if ([d[@"own"] isEqual:@YES]) info.source = w.contentView;
    NSView *frame = w.contentView.superview ?: w.contentView;
    NSView *hit = [frame hitTest:frame.superview ? [frame.superview convertPoint:info.location fromView:nil] : info.location];
    NSView *dest = hit;
    while (dest && !accepts(dest, pb.types)) dest = dest.superview;
    NSMutableDictionary *out = [@{ @"hit": hit ? NSStringFromClass([hit class]) : @"", @"target": dest ? NSStringFromClass([dest class]) : @"" } mutableCopy];
    if (dest) {
        id<NSDraggingDestination> t = (id<NSDraggingDestination>)dest;
        NSDragOperation op = [t respondsToSelector:@selector(draggingEntered:)] ? [t draggingEntered:info] : NSDragOperationNone;
        if ([t respondsToSelector:@selector(draggingUpdated:)]) op = [t draggingUpdated:info];
        bool done = false;
        if (op != NSDragOperationNone) {
            bool ready = ![t respondsToSelector:@selector(prepareForDragOperation:)] || [t prepareForDragOperation:info];
            done = ready && [t respondsToSelector:@selector(performDragOperation:)] && [t performDragOperation:info];
            if (done && [t respondsToSelector:@selector(concludeDragOperation:)]) [t concludeDragOperation:info];
        } else if ([t respondsToSelector:@selector(draggingExited:)]) {
            [t draggingExited:info];
        }
        out[@"operation"] = @(op);
        out[@"performed"] = @(done);
    }
    [pb releaseGlobally];
    answer(rid, out);
}

// ---- menus ----

static void cmd_menu_plan(id rid, NSDictionary *d) {
    double pick = -1;
    if (d[@"pick"] != nil && d[@"pick"] != [NSNull null] && (!number(d, @"pick", &pick) || pick < 0 || pick != floor(pick))) { refuse(rid, @"pick must be an item's index, from 0, or null to dismiss"); return; }
    mint_testhost_menu_plan((NSInteger)pick);
    answer(rid, @{ @"pick": @(pick) });
}

// ---- what a host web view grants ----

// Asks the view's UI delegate every permission WebKit can ask it for, as WebKit would, and
// answers what it decided. Nothing reaches the system's permission service: the page never asks.
// Each answer is the raw decision, named; a delegate that does not take a question says so.
static void cmd_permissions(id rid, NSDictionary *d) {
    double which = 0;
    if (!number(d, @"web", &which) || which < 1) { refuse(rid, @"web must be the id of one of the host's views, from 1"); return; }
    NSView *wv = host_web((uint64_t)which);
    if (!wv) { refuse(rid, [NSString stringWithFormat:@"the host has no view %.0f", which]); return; }
    id ui = [wv valueForKey:@"UIDelegate"];
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    __block NSInteger got;
    typedef void (^Decide)(NSInteger);
    Decide keep = ^(NSInteger x) { got = x; };
    // WKPermissionDecision: 0 prompt, 1 grant, 2 deny. BOOL: 0 deny, 1 grant. Display capture and DOM paste: 0 deny.
    struct { const char *name, *sel; int args; const char *scale; } asks[] = {
        { "camera_microphone", "webView:requestMediaCapturePermissionForOrigin:initiatedByFrame:type:decisionHandler:", 4, "decision" },
        { "geolocation", "_webView:requestGeolocationPermissionForOrigin:initiatedByFrame:decisionHandler:", 3, "decision" },
        { "geolocation_frame", "_webView:requestGeolocationPermissionForFrame:decisionHandler:", 2, "bool" },
        { "notifications", "_webView:requestNotificationPermissionForSecurityOrigin:decisionHandler:", 2, "bool" },
        { "storage_access", "_webView:requestStorageAccessPanelForDomain:underCurrentDomain:completionHandler:", 3, "bool" },
        { "screen_capture", "_webView:requestDisplayCapturePermissionForOrigin:initiatedByFrame:withSystemAudio:decisionHandler:", 4, "zero_denies" },
        { "motion", "_webView:requestDeviceOrientationAndMotionPermissionForOrigin:initiatedByFrame:decisionHandler:", 3, "decision" },
        { "paste", "_webView:requestDOMPasteAccessForCategory:elementRect:originIdentifier:completionHandler:", 4, "zero_denies" },
        { "paste_older", "_webView:requestDOMPasteAccessWithElementRect:originIdentifier:completionHandler:", 3, "zero_denies" },
    };
    for (size_t i = 0; i < sizeof asks / sizeof *asks; i++) {
        SEL sel = sel_registerName(asks[i].sel);
        NSString *name = @(asks[i].name);
        if (![ui respondsToSelector:sel]) { out[name] = @"not asked"; continue; }
        got = -1;
        id obj = nil;
        switch (i) {
        case 0: ((void (*)(id, SEL, id, id, id, NSInteger, Decide))objc_msgSend)(ui, sel, wv, obj, obj, 1, keep); break;
        case 1: case 6: ((void (*)(id, SEL, id, id, id, Decide))objc_msgSend)(ui, sel, wv, obj, obj, keep); break;
        case 2: case 3: ((void (*)(id, SEL, id, id, Decide))objc_msgSend)(ui, sel, wv, obj, keep); break;
        case 4: ((void (*)(id, SEL, id, id, id, Decide))objc_msgSend)(ui, sel, wv, @"example.com", @"mint.local", keep); break;
        case 5: ((void (*)(id, SEL, id, id, id, BOOL, Decide))objc_msgSend)(ui, sel, wv, obj, obj, NO, keep); break;
        case 7: ((void (*)(id, SEL, id, NSInteger, CGRect, id, Decide))objc_msgSend)(ui, sel, wv, 0, CGRectZero, @"x", keep); break;
        case 8: ((void (*)(id, SEL, id, CGRect, id, Decide))objc_msgSend)(ui, sel, wv, CGRectZero, @"x", keep); break;
        }
        NSString *scale = @(asks[i].scale);
        NSString *said = got < 0 ? @"no answer" : [scale isEqual:@"decision"] ? (got == 2 ? @"deny" : got == 1 ? @"grant" : @"prompt")
                       : [scale isEqual:@"bool"] ? (got ? @"grant" : @"deny") : (got == 0 ? @"deny" : @"grant");
        out[name] = said;
    }
    answer(rid, out);
}

// Whether the view's Web Inspector shows, through WebKit's private _inspector.
static void cmd_inspector(id rid, NSDictionary *d) {
    double which = 0;
    if (!number(d, @"web", &which) || which < 1) { refuse(rid, @"web must be the id of one of the host's views, from 1"); return; }
    NSView *wv = host_web((uint64_t)which);
    SEL get = NSSelectorFromString(@"_inspector"), vis = NSSelectorFromString(@"isVisible");
    if (!wv || ![wv respondsToSelector:get]) { refuse(rid, @"no such view, or this WebKit has no inspector"); return; }
    id i = ((id (*)(id, SEL))objc_msgSend)(wv, get);
    bool shown = [i respondsToSelector:vis] && ((BOOL (*)(id, SEL))objc_msgSend)(i, vis);
    NSMutableArray *windows = [NSMutableArray array];
    for (NSWindow *w in NSApp.windows) [windows addObject:@{ @"class": NSStringFromClass([w class]), @"visible": @(w.isVisible), @"number": @(w.windowNumber) }];
    answer(rid, @{ @"shown": @(shown), @"windows": windows, @"onscreen": @(mint_testhost_onscreen()) });
}

// Whether the host's hang timer runs, through the host's own mint_host_web_watching.
static void cmd_watching(id rid) {
    uint32_t (*f)(void) = (uint32_t (*)(void))dlsym(RTLD_MAIN_ONLY, "mint_host_web_watching");
    if (!f) { refuse(rid, @"the host has no mint_host_web_watching"); return; }
    answer(rid, @{ @"watching": @((bool)f()) });
}

// ---- reader-thread answers ----

static NSDictionary *memory(void) {
    pid_t pids[64];
    int n = mint_testhost_measured_tree(pids, 64);
    NSMutableArray *list = [NSMutableArray array];
    uint64_t foot = 0, rss = 0;
    for (int i = 0; i < n; i++) {
        struct rusage_info_v4 ri;
        if (proc_pid_rusage(pids[i], RUSAGE_INFO_V4, (rusage_info_t *)&ri) != 0) continue;
        char name[64] = { 0 };
        proc_name(pids[i], name, sizeof name);
        foot += ri.ri_phys_footprint;
        rss += ri.ri_resident_size;
        [list addObject:@{ @"pid": @(pids[i]), @"name": @(name), @"footprint": @(ri.ri_phys_footprint), @"rss": @(ri.ri_resident_size) }];
    }
    return @{ @"processes": list, @"footprint": @(foot), @"rss": @(rss) };
}

static NSDictionary *polls(void) {
    return @{ @"polls": @(atomic_load(&g_polls)), @"waits": @(atomic_load(&g_waits)), @"waiting": @((bool)(atomic_load(&g_waiting) > 0)) };
}

static NSString *const COMMANDS = @"ping, windows, views, tree, click, right_click, key, type, ime, scroll, drag, js, slots, hit, polls, blocked, clipboard, memory, startup, permissions, inspector, guarded, watching, quit, native, pdf_link, action, boards, drop, menu_plan, menus";

static void on_main(id rid, NSString *cmd, NSDictionary *d) {
    @try {
        if ([cmd isEqual:@"windows"]) cmd_windows(rid);
        else if ([cmd isEqual:@"views"]) cmd_views(rid, d);
        else if ([cmd isEqual:@"tree"]) cmd_tree(rid, d);
        else if ([cmd isEqual:@"click"]) cmd_click(rid, d, false);
        else if ([cmd isEqual:@"right_click"]) cmd_click(rid, d, true);
        else if ([cmd isEqual:@"key"]) cmd_key(rid, d);
        else if ([cmd isEqual:@"type"]) cmd_type(rid, d);
        else if ([cmd isEqual:@"scroll"]) cmd_scroll(rid, d);
        else if ([cmd isEqual:@"drag"]) cmd_drag(rid, d);
        else if ([cmd isEqual:@"js"]) cmd_js(rid, d);
        else if ([cmd isEqual:@"ime"]) cmd_ime(rid, d);
        else if ([cmd isEqual:@"slots"]) cmd_slots(rid);
        else if ([cmd isEqual:@"hit"]) cmd_hit(rid, d);
        else if ([cmd isEqual:@"clipboard"]) answer(rid, @{ @"text": mint_testhost_clipboard() });
        else if ([cmd isEqual:@"permissions"]) cmd_permissions(rid, d);
        else if ([cmd isEqual:@"inspector"]) cmd_inspector(rid, d);
        else if ([cmd isEqual:@"watching"]) cmd_watching(rid);
        else if ([cmd isEqual:@"guarded"]) {
            NSString *name = text(d, @"class");
            Class c = name ? NSClassFromString(name) : Nil;
            if (!c) refuse(rid, [NSString stringWithFormat:@"no class %@", name ?: @""]);
            else answer(rid, mint_testhost_guards(c));
        }
        else if ([cmd isEqual:@"quit"]) { answer(rid, @{ @"quitting": @YES }); [NSApp terminate:nil]; }
        else if ([cmd isEqual:@"native"]) cmd_native(rid, d);
        else if ([cmd isEqual:@"pdf_link"]) cmd_pdf_link(rid, d);
        else if ([cmd isEqual:@"action"]) cmd_action(rid, d);
        else if ([cmd isEqual:@"boards"]) cmd_boards(rid);
        else if ([cmd isEqual:@"drop"]) cmd_drop(rid, d);
        else if ([cmd isEqual:@"menu_plan"]) cmd_menu_plan(rid, d);
        else if ([cmd isEqual:@"menus"]) answer(rid, @{ @"menus": mint_testhost_menus() });
    } @catch (NSException *e) {
        refuse(rid, [NSString stringWithFormat:@"%@ raised %@: %@", cmd, e.name, e.reason]);
    }
}

static void handle(NSData *line) {
    @autoreleasepool {
        NSError *err = nil;
        id d = [NSJSONSerialization JSONObjectWithData:line options:0 error:&err];
        if (![d isKindOfClass:[NSDictionary class]]) { refuse(nil, @"each line must be one JSON object"); return; }
        id rid = d[@"id"] ?: [NSNull null];
        if (![rid isKindOfClass:[NSNumber class]] && ![rid isKindOfClass:[NSString class]] && rid != [NSNull null]) { refuse(nil, @"id must be a number or a string"); return; }
        NSString *cmd = text(d, @"cmd");
        if (!cmd) { refuse(rid, @"cmd must be a string"); return; }
        if ([cmd isEqual:@"ping"]) answer(rid, @{ @"pid": @(getpid()) });
        else if ([cmd isEqual:@"polls"]) answer(rid, polls());
        else if ([cmd isEqual:@"memory"]) answer(rid, memory());
        else if ([cmd isEqual:@"startup"]) answer(rid, mint_testhost_startup());
        else if ([cmd isEqual:@"blocked"]) answer(rid, mint_testhost_blocked());
        else if ([[COMMANDS componentsSeparatedByString:@", "] containsObject:cmd]) dispatch_async(dispatch_get_main_queue(), ^{ on_main(rid, cmd, d); });
        else refuse(rid, [NSString stringWithFormat:@"unknown command %@; known: %@", cmd, COMMANDS]);
    }
}

static void *reader(void *arg) {
    (void)arg;
    NSMutableData *line = [NSMutableData data];
    bool overlong = false;
    uint8_t buf[65536];
    for (;;) {
        ssize_t n = read(IN_FD, buf, sizeof buf);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) break;
        for (ssize_t i = 0; i < n; i++) {
            if (buf[i] != '\n') {
                if (line.length < MAX_LINE) [line appendBytes:&buf[i] length:1]; else overlong = true;
                continue;
            }
            if (overlong) refuse(nil, @"a command line is longer than 1 MiB");
            else if (line.length) handle([line copy]);
            line = [NSMutableData data];
            overlong = false;
        }
    }
    // The runner is gone, so nobody can end this process any more: end it here.
    fprintf(stderr, "driver: the test runner closed the command pipe; ending the test host\n");
    _exit(70);
    return NULL;
}

// 1 when this Mac has a Metal device, without which Blood cannot draw a window.
int32_t mint_testhost_has_metal(void) {
    @autoreleasepool {
        id<MTLDevice> d = MTLCreateSystemDefaultDevice();
        return d ? 1 : 0;
    }
}

// 1: the driver runs; 0: there are no driver descriptors; -1: it could not start.
int32_t mint_testhost_driver_start(void) {
    if (fcntl(IN_FD, F_GETFD) < 0 || fcntl(OUT_FD, F_GETFD) < 0) return 0;
    fcntl(OUT_FD, F_SETNOSIGPIPE, 1);
    @autoreleasepool {
        [NSApplication sharedApplication];
        mint_testhost_measure_start();
        record_host_webs();
        g_next_orig = swap([NSApplication class], @selector(nextEventMatchingMask:untilDate:inMode:dequeue:), (IMP)next_event);
        SEL inner = NSSelectorFromString(@"_nextEventMatchingEventMask:untilDate:inMode:dequeue:");
        if (class_getInstanceMethod([NSApplication class], inner)) g_inner_orig = swap([NSApplication class], inner, (IMP)inner_next_event);
        g_app_send_orig = swap([NSApplication class], @selector(sendEvent:), (IMP)app_send);
        g_discard_orig = swap([NSApplication class], @selector(discardEventsMatchingMask:beforeEvent:), (IMP)discard_events);
        g_window_send_orig = swap([NSWindow class], @selector(sendEvent:), (IMP)window_send);
        g_is_key_orig = swap([NSWindow class], @selector(isKeyWindow), (IMP)is_key_window);
        g_key_window_orig = swap([NSApplication class], @selector(keyWindow), (IMP)key_window);
    }
    pthread_t th;
    if (pthread_create(&th, NULL, reader, NULL) != 0) return -1;
    pthread_detach(th);
    send_line(@{ @"event": @"ready", @"pid": @(getpid()) });
    return 1;
}
