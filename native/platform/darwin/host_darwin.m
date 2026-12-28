// The native view host: see host_darwin.h. Runs on the main thread, like the window it serves.
#import "host_darwin.h"
#import <QuartzCore/CAMetalLayer.h>

// The shell's own view class and the handle property it carries. Both are private to pkg/ui, so the
// toolchain is pinned and `platform/host_tests.blood` checks them against the real class.
static NSString *const METAL_VIEW_CLASS = @"UiMetalView";
static NSString *const HANDLE_KEY = @"shellHandle";

// A y-down view, so slot rects from Blood need no flipping inside the container.
@interface MintHostSlot : NSView
@property(nonatomic, strong) NSView *content;
@end

@implementation MintHostSlot
- (BOOL)isFlipped { return YES; }
@end

@interface MintHostContent : NSView
@end

@implementation MintHostContent
- (BOOL)isFlipped { return YES; }
@end

static NSView *metal_view(uint64_t handle) {
    if (handle == 0) return nil;
    for (NSWindow *w in NSApp.windows) {
        for (NSView *v in w.contentView.subviews) {
            if (![NSStringFromClass(v.class) isEqualToString:METAL_VIEW_CLASS]) continue;
            if ([[v valueForKey:HANDLE_KEY] unsignedLongLongValue] == handle) return v;
        }
    }
    return nil;
}

// Slots by window handle, then by slot id.
static NSMutableDictionary<NSNumber *, NSMutableDictionary<NSNumber *, MintHostSlot *> *> *windows(void) {
    static NSMutableDictionary *d;
    if (!d) d = [NSMutableDictionary dictionary];
    return d;
}

static NSMutableDictionary<NSNumber *, MintHostSlot *> *slots_of(uint64_t handle) {
    NSMutableDictionary *s = windows()[@(handle)];
    if (!s) {
        s = [NSMutableDictionary dictionary];
        windows()[@(handle)] = s;
    }
    return s;
}

static MintHostSlot *slot_view(uint64_t handle, uint32_t slot) {
    NSView *mv = metal_view(handle);
    if (!mv) return nil;
    NSMutableDictionary<NSNumber *, MintHostSlot *> *slots = slots_of(handle);
    MintHostSlot *v = slots[@(slot)];
    if (v && v.superview == mv.superview) return v;
    if (v) [v removeFromSuperview];
    v = [[MintHostSlot alloc] initWithFrame:NSZeroRect];
    v.wantsLayer = YES;
    v.clipsToBounds = YES;
    v.hidden = YES;
    // Keeps the top-left corner in place when the window is resized: Blood's rects are from the top.
    v.autoresizingMask = NSViewMaxXMargin | NSViewMinYMargin;
    v.content = [[MintHostContent alloc] initWithFrame:NSZeroRect];
    [v addSubview:v.content];
    // Above the metal view: the shell then routes mouse, scroll and keys to it.
    [mv.superview addSubview:v positioned:NSWindowAbove relativeTo:mv];
    slots[@(slot)] = v;
    return v;
}

NSView *mint_host_content(uint64_t handle, uint32_t slot) {
    return slot_view(handle, slot).content;
}

// Shows `slot` at `rect`, cut to `clip` (all zero when nothing clips it), with rounded corners.
// Rects are window points, y-down from the top, as Blood lays them out.
// 1 placed, 0 no window has `handle`.
int32_t mint_host_place(uint64_t handle, uint32_t slot, float x, float y, float w, float h, float cx, float cy, float cw, float ch, float radius, uint32_t visible) {
    @autoreleasepool {
        MintHostSlot *v = slot_view(handle, slot);
        if (!v) return 0;
        NSRect r = NSMakeRect(x, y, w, h);
        NSRect shown = (cw == 0 && ch == 0 && cx == 0 && cy == 0) ? r : NSIntersectionRect(r, NSMakeRect(cx, cy, cw, ch));
        BOOL show = visible != 0 && shown.size.width > 0 && shown.size.height > 0;
        v.hidden = !show;
        if (!show) return 1;
        // The container's parent is y-up, so its origin is flipped there.
        CGFloat height = v.superview.bounds.size.height;
        v.frame = NSMakeRect(shown.origin.x, height - shown.origin.y - shown.size.height, shown.size.width, shown.size.height);
        v.content.frame = NSMakeRect(r.origin.x - shown.origin.x, r.origin.y - shown.origin.y, r.size.width, r.size.height);
        v.layer.cornerRadius = radius;
        return 1;
    }
}

// Hides every slot of the window not listed in `keep`: its screen was not drawn this frame.
// Returns how many were hidden.
uint32_t mint_host_hide_others(uint64_t handle, const uint32_t *keep, size_t n) {
    uint32_t hidden = 0;
    NSMutableDictionary<NSNumber *, MintHostSlot *> *slots = windows()[@(handle)];
    for (NSNumber *k in slots) {
        uint32_t id = k.unsignedIntValue;
        BOOL kept = NO;
        for (size_t i = 0; i < n; i++) if (keep[i] == id) kept = YES;
        if (kept || slots[k].hidden) continue;
        slots[k].hidden = YES;
        hidden++;
    }
    return hidden;
}

// Removes every slot of a window that closed. Returns how many there were.
uint32_t mint_host_drop(uint64_t handle) {
    NSMutableDictionary<NSNumber *, MintHostSlot *> *slots = windows()[@(handle)];
    uint32_t n = (uint32_t)slots.count;
    for (NSNumber *k in slots) [slots[k] removeFromSuperview];
    [windows() removeObjectForKey:@(handle)];
    return n;
}

// The slot's shown frame, y-down, then 1 when it is shown: x, y, w, h, shown. -1 when it does not exist.
int32_t mint_host_frame(uint64_t handle, uint32_t slot, float *out, size_t n) {
    MintHostSlot *v = windows()[@(handle)][@(slot)];
    if (!v || !v.superview || n < 5) return -1;
    CGFloat height = v.superview.bounds.size.height;
    out[0] = (float)v.frame.origin.x;
    out[1] = (float)(height - v.frame.origin.y - v.frame.size.height);
    out[2] = (float)v.frame.size.width;
    out[3] = (float)v.frame.size.height;
    out[4] = v.hidden ? 0.0f : 1.0f;
    return 1;
}

// Brings the window holding `handle` to the front and makes it key. 1 done, 0 no such window.
uint32_t mint_host_front(uint64_t handle) {
    @autoreleasepool {
        NSWindow *w = metal_view(handle).window;
        if (!w) return 0;
        [w makeKeyAndOrderFront:nil];
        return 1;
    }
}

// Caps how many drawables the window's layer keeps at `most` and returns the cap it has then; 0 when
// no window has `handle` or its view draws into no Metal layer. pkg/ui asks for three, and once two
// quick frames make CoreAnimation allocate a third full-window drawable (20 MB at 2x) it keeps it
// for good. Two is what the window needs: it presents at most one frame while showing another.
uint32_t mint_host_cap_drawables(uint64_t handle, uint32_t most) {
    @autoreleasepool {
        CALayer *layer = metal_view(handle).layer;
        Class metal = NSClassFromString(@"CAMetalLayer");
        if (!layer || !metal || ![layer isKindOfClass:metal]) return 0;
        CAMetalLayer *ml = (CAMetalLayer *)layer;
        if (most >= 2 && ml.maximumDrawableCount > most) ml.maximumDrawableCount = most;
        return (uint32_t)ml.maximumDrawableCount;
    }
}

// What a click at (x, y), y-down, lands on: 0 nothing, 1 Blood's own view, 2 + slot a hosted slot.
uint64_t mint_host_hit(uint64_t handle, float x, float y) {
    @autoreleasepool {
        NSView *mv = metal_view(handle);
        if (!mv) return 0;
        NSView *root = mv.superview;
        NSView *hit = [root hitTest:[root convertPoint:NSMakePoint(x, root.bounds.size.height - y) toView:root.superview]];
        if (!hit) return 0;
        NSMutableDictionary<NSNumber *, MintHostSlot *> *slots = windows()[@(handle)];
        for (NSNumber *k in slots) {
            if ([hit isDescendantOf:slots[k]]) return 2u + (uint64_t)k.unsignedIntValue;
        }
        return hit == mv ? 1u : 0u;
    }
}

// An unshown window holding the real `UiMetalView` under `handle`, laid out as the shell lays out
// its own. Headless runs have no window, so this is where their slots go. 1 made, -1 the shell's
// view class is gone, -2 the window was shown.
int32_t mint_host_offscreen(uint64_t handle, float w, float h) {
    @autoreleasepool {
        static NSMutableArray<NSWindow *> *kept;
        if (!kept) kept = [NSMutableArray array];
        [NSApplication sharedApplication];
        Class c = NSClassFromString(METAL_VIEW_CLASS);
        if (!c) return -1;
        NSWindow *win = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, w, h) styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:YES];
        win.releasedWhenClosed = NO;
        NSView *root = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, w, h)];
        win.contentView = root;
        NSView *mv = [[c alloc] initWithFrame:root.bounds];
        [mv setValue:@(handle) forKey:HANDLE_KEY];
        [root addSubview:mv];
        [kept addObject:win];
        return win.isVisible ? -2 : 1;
    }
}

// Starts AppKit's window drag for the press being handled, as a title bar does, so a header drags
// the window it is in. The loop reads input before it gets here, and a wake-up may have come in
// since, so when the current event is not the left button's, a press is made where the pointer is,
// in the window under it. 1 the drag ran, 0 the button is up or no window of mint's is under it.
uint32_t mint_window_drag(void) {
    @autoreleasepool {
        if (!NSApp || ([NSEvent pressedMouseButtons] & 1) == 0) return 0;
        NSEvent *e = NSApp.currentEvent;
        BOOL left = e.window && (e.type == NSEventTypeLeftMouseDown || e.type == NSEventTypeLeftMouseDragged);
        if (!left) {
            NSInteger number = [NSWindow windowNumberAtPoint:NSEvent.mouseLocation belowWindowWithWindowNumber:0];
            NSWindow *w = [NSApp windowWithWindowNumber:number];
            if (!w || !w.isVisible) return 0;
            e = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown
                                   location:w.mouseLocationOutsideOfEventStream
                              modifierFlags:0
                                  timestamp:NSProcessInfo.processInfo.systemUptime
                               windowNumber:w.windowNumber
                                    context:nil
                                eventNumber:0
                                 clickCount:1
                                   pressure:1.0];
            if (!e) return 0;
        }
        [e.window performWindowDragWithEvent:e];
        return 1;
    }
}
