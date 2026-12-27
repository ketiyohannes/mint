// Placement of every native view the host shows (live.blood's place). Each entry runs on the main
// thread inside an autorelease pool of its own.
//
// A view is keyed by its slot, so moving it to another window reparents it and never reloads it.
// Its container sits in the window's content view above Blood's UiMetalView and below Blood's
// UiOverlayMetalView, which Blood adds lazily and on top, so that order is checked on every
// placement. A window that closes takes no view with it: its containers are detached first.
#include <string.h>
#import <QuartzCore/QuartzCore.h>
#include "slots.h"

void *blood_mac_nswindow(uint64_t host);
float blood_ui_ui_scale(uint64_t host);
uint64_t blood_ui_post_event(uint64_t host, uint64_t kind, uint64_t mods, int64_t a, int64_t b);

// Blood's host event kind for a key, as the window would have sent it.
enum { UI_EVENT_KEY = 7 };

enum { PLACE_VISIBLE = 1, PLACE_OVERLAY = 2 };

@implementation MintFlipView
- (BOOL)isFlipped { return YES; }
@end

@implementation MintSlotView
@end

@implementation MintSlot {
    float _nums[12];
}
- (const float *)numbers { return _nums; }
- (void)setNumbers:(const float *)n { memcpy(_nums, n, sizeof _nums); }
- (NSView *)content { return self.rounder.subviews.firstObject; }
- (void)hostChanged {}
@end

uint64_t g_next_view = 1;
static NSMutableDictionary<NSNumber *, MintSlot *> *g_slots;
static NSMutableDictionary<NSNumber *, NSNumber *> *g_by_slot;
static uint64_t g_generation = 0;
static NSArray<NSNumber *> *g_chord_keys, *g_chord_mods;

// ---- app shortcuts while a native view has the keyboard ----

static uint32_t mods_of(NSEventModifierFlags f) {
    uint32_t m = 0;
    if (f & NSEventModifierFlagCommand) m |= 1u;
    if (f & NSEventModifierFlagShift) m |= 2u;
    if (f & NSEventModifierFlagOption) m |= 4u;
    if (f & NSEventModifierFlagControl) m |= 8u;
    return m;
}

bool mint_slots_forward_chord(uint64_t host, NSEvent *e) {
    if (e.type != NSEventTypeKeyDown || host == 0 || g_chord_keys.count == 0) return false;
    NSString *plain = e.charactersIgnoringModifiers.lowercaseString;
    if (plain.length != 1) return false;
    uint32_t ch = [plain characterAtIndex:0];
    uint32_t mods = mods_of(e.modifierFlags);
    for (NSUInteger i = 0; i < g_chord_keys.count; i++) {
        if (g_chord_keys[i].unsignedIntValue != ch || g_chord_mods[i].unsignedIntValue != mods) continue;
        return blood_ui_post_event(host, UI_EVENT_KEY, mods, (int64_t)ch, (int64_t)e.keyCode) == 1;
    }
    return false;
}

void mint_host_views_shortcuts(const uint32_t *keys, size_t nk, const uint32_t *mods, size_t nm) {
    NSMutableArray *k = [NSMutableArray array], *m = [NSMutableArray array];
    for (size_t i = 0; i < nk && i < nm; i++) { [k addObject:@(keys[i])]; [m addObject:@(mods[i])]; }
    g_chord_keys = k;
    g_chord_mods = m;
}

// A drop over a view must reach mint, so no view of ours may take it first: WKWebView would load a
// dropped file in its page, and a text view would insert dropped text. AppKit gives a drop to the
// deepest registered view, so the window's own registration (drops.m) gets it once these are off.
static void refuse_drops(NSView *v) {
    if (v.registeredDraggedTypes.count) [v unregisterDraggedTypes];
    for (NSView *s in v.subviews) refuse_drops(s);
}

static void on_window_close(NSNotification *n) {
    NSWindow *w = n.object;
    for (MintSlot *v in g_slots.allValues) {
        if (v.clipper.window != w) continue;
        [v.clipper removeFromSuperview];
        v.host = 0;
        [v hostChanged];
        v.placed = false;
    }
}

static void start(void) {
    if (g_slots) return;
    g_slots = [NSMutableDictionary dictionary];
    g_by_slot = [NSMutableDictionary dictionary];
    [[NSNotificationCenter defaultCenter] addObserverForName:NSWindowWillCloseNotification object:nil queue:nil usingBlock:^(NSNotification *n) { on_window_close(n); }];
}

void mint_slots_frame(MintSlot *s, NSView *content) {
    MintSlotView *clipper = [[MintSlotView alloc] initWithFrame:NSZeroRect];
    clipper.wantsLayer = YES;
    clipper.layer.masksToBounds = YES;
    clipper.hidden = YES;
    clipper.mintView = s.ident;
    clipper.mintSlot = s.slot;
    MintFlipView *rounder = [[MintFlipView alloc] initWithFrame:NSZeroRect];
    rounder.wantsLayer = YES;
    rounder.layer.masksToBounds = YES;
    [clipper addSubview:rounder];
    [rounder addSubview:content];
    s.clipper = clipper;
    s.rounder = rounder;
    refuse_drops(clipper);
}

bool mint_slots_taken(uint32_t slot) { return g_by_slot[@(slot)] != nil; }

void mint_slots_add(MintSlot *s) {
    start();
    g_slots[@(s.ident)] = s;
    if (s.slotted) g_by_slot[@(s.slot)] = @(s.ident);
}

void mint_slots_remove(MintSlot *s) {
    [g_slots removeObjectForKey:@(s.ident)];
    if (s.slotted && [g_by_slot[@(s.slot)] isEqual:@(s.ident)]) [g_by_slot removeObjectForKey:@(s.slot)];
}

MintSlot *mint_slots_find(uint64_t ident) { return ident ? g_slots[@(ident)] : nil; }

uint64_t mint_host_views_open_count(void) { return g_slots.count; }

static NSView *subview_of(NSView *root, NSString *cls) {
    for (NSView *s in root.subviews.reverseObjectEnumerator) if ([NSStringFromClass([s class]) isEqualToString:cls]) return s;
    return nil;
}

// Above Blood's own view and, unless the slot is inside an overlay, below Blood's overlay.
static bool in_order(NSView *root, NSView *c, bool overlay) {
    NSArray *subs = root.subviews;
    NSUInteger at = [subs indexOfObjectIdenticalTo:c];
    if (at == NSNotFound) return false;
    NSView *metal = subview_of(root, @"UiMetalView"), *top = subview_of(root, @"UiOverlayMetalView");
    if (metal && [subs indexOfObjectIdenticalTo:metal] > at) return false;
    if (top && !overlay && [subs indexOfObjectIdenticalTo:top] < at) return false;
    if (top && overlay && [subs indexOfObjectIdenticalTo:top] > at) return false;
    return true;
}

static void insert(NSView *root, NSView *c, bool overlay) {
    NSView *top = subview_of(root, @"UiOverlayMetalView");
    if (top && !overlay) [root addSubview:c positioned:NSWindowBelow relativeTo:top];
    else [root addSubview:c];
}

static void apply(MintSlot *v, const float *n, uint32_t flags, NSRect C, NSRect R, CGFloat u, CGFloat H, bool flipped) {
    MintSlotView *c = v.clipper;
    c.frame = NSMakeRect(C.origin.x * u, flipped ? C.origin.y * u : H - (C.origin.y + C.size.height) * u, C.size.width * u, C.size.height * u);
    v.rounder.frame = NSMakeRect((R.origin.x - C.origin.x) * u, (R.origin.y - C.origin.y) * u, R.size.width * u, R.size.height * u);
    [v content].frame = v.rounder.bounds;
    CALayer *L = v.rounder.layer;
    float tl = n[4], tr = n[5], br = n[6], bl = n[7];
    if (tl == tr && tr == br && br == bl) {
        L.mask = nil;
        L.cornerRadius = tl * u;
    } else {
        L.cornerRadius = 0;
        CGFloat w = R.size.width * u, h = R.size.height * u;
        CGMutablePathRef p = CGPathCreateMutable();
        CGPathMoveToPoint(p, NULL, tl * u, 0);
        CGPathAddLineToPoint(p, NULL, w - tr * u, 0);
        CGPathAddArcToPoint(p, NULL, w, 0, w, tr * u, tr * u);
        CGPathAddLineToPoint(p, NULL, w, h - br * u);
        CGPathAddArcToPoint(p, NULL, w, h, w - br * u, h, br * u);
        CGPathAddLineToPoint(p, NULL, bl * u, h);
        CGPathAddArcToPoint(p, NULL, 0, h, 0, h - bl * u, bl * u);
        CGPathAddLineToPoint(p, NULL, 0, tl * u);
        CGPathAddArcToPoint(p, NULL, 0, 0, tl * u, 0, tl * u);
        CAShapeLayer *m = [CAShapeLayer layer];
        m.path = p;
        CGPathRelease(p);
        L.mask = m;
    }
    c.hidden = (flags & PLACE_VISIBLE) == 0;
}

// Moves one view onto its slot; answers whether anything changed.
static bool place_one(MintSlot *v, uint64_t host, NSView *root, const float *n, uint32_t flags) {
    bool overlay = (flags & PLACE_OVERLAY) != 0;
    bool moved = false;
    if (v.host != host || v.clipper.superview != root) {
        [v.clipper removeFromSuperview];
        insert(root, v.clipper, overlay);
        v.host = host;
        [v hostChanged];
        v.clipper.mintParents++;
        // A view may register again when it joins a window.
        refuse_drops(v.clipper);
        moved = true;
    } else if (!in_order(root, v.clipper, overlay)) {
        [v.clipper removeFromSuperview];
        insert(root, v.clipper, overlay);
        moved = true;
    }
    CGFloat u = blood_ui_ui_scale(host);
    if (!isfinite(u) || u <= 0) u = 1;
    CGFloat H = root.bounds.size.height;
    bool same = v.placed && v.placeFlags == flags && v.placedScale == u && v.placedHeight == H && memcmp([v numbers], n, 12 * sizeof(float)) == 0;
    if (same && !moved) return false;
    NSRect R = NSMakeRect(n[0], n[1], n[2], n[3]);
    bool unclipped = n[8] == 0 && n[9] == 0 && n[10] == 0 && n[11] == 0;
    NSRect C = unclipped ? R : NSIntersectionRect(R, NSMakeRect(n[8], n[9], n[10], n[11]));
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    apply(v, n, flags, C, R, u, H, root.isFlipped);
    [CATransaction commit];
    [v setNumbers:n];
    v.placeFlags = flags;
    v.placedScale = u;
    v.placedHeight = H;
    v.placed = true;
    v.clipper.mintPlaced++;
    return true;
}

uint64_t mint_host_place(const uint64_t *windows, size_t nw, const uint32_t *counts, size_t nc, const uint32_t *slots, size_t ns,
                         const float *numbers, size_t nn, const uint32_t *flags, size_t nf) {
    @autoreleasepool {
        for (size_t w = 0; w < nw; w++) {
            NSWindow *win = windows[w] ? (__bridge NSWindow *)blood_mac_nswindow(windows[w]) : nil;
            if (win) mint_drops_window(win, windows[w]);
        }
        if (!g_slots.count) return 0;
        uint64_t changed = 0;
        uint64_t gen = ++g_generation;
        size_t at = 0;
        for (size_t w = 0; w < nw && w < nc; w++) {
            NSWindow *win = windows[w] ? (__bridge NSWindow *)blood_mac_nswindow(windows[w]) : nil;
            NSView *root = win.contentView;
            for (uint32_t k = 0; k < counts[w]; k++, at++) {
                if (at >= ns || at >= nf || 12 * (at + 1) > nn) return changed;
                MintSlot *v = mint_slots_find(g_by_slot[@(slots[at])].unsignedLongLongValue);
                if (!v || !root || v.seen == gen) continue;
                v.seen = gen;
                if (place_one(v, windows[w], root, numbers + 12 * at, flags[at])) changed++;
            }
        }
        // A slot no window drew: the view stays where it was, hidden, with its page.
        for (MintSlot *v in g_slots.allValues) {
            if (!v.slotted || v.seen == gen || !v.clipper.superview || v.clipper.hidden) continue;
            v.clipper.hidden = YES;
            v.placeFlags &= ~(uint32_t)PLACE_VISIBLE;
            v.clipper.mintPlaced++;
            changed++;
        }
        return changed;
    }
}
