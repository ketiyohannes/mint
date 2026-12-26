// Files, links and text dropped on mint's windows (live.blood's Event.Dropped). Blood's shell
// registers nothing for drops, and its content view is a plain NSView, so the first time
// slots.m places a window, that one view becomes an instance of a subclass made here (the way
// key-value observing does it, through the public runtime) that takes drops, and is registered for
// them. Every view of ours under it refuses drops (slots.m), so a drop anywhere in the window,
// over a web view too, reaches this and never the page.
//
// What it takes is what Electron's reader takes (src/renderer/src/views/Workspace.tsx): files
// first; with none, the web links a browser drags; with neither, plain text. A drag that starts
// in this process is not taken, as Electron ignores its own. It is reported with the window and
// the point in Blood's logical points from the window's top left.
#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#include "events.h"
#include "slots.h"

float blood_ui_ui_scale(uint64_t host);

static NSMapTable<NSWindow *, NSNumber *> *g_hosts;

static NSArray<NSPasteboardType> *drop_types(void) { return @[ NSPasteboardTypeFileURL, NSPasteboardTypeURL, NSPasteboardTypeString ]; }

// The items of a drop, each a kind letter (f file, l link, t text) and its text, ended by a 0.
static NSData *items_of(id<NSDraggingInfo> info) {
    if ([info draggingSource] != nil) return nil;
    NSPasteboard *pb = [info draggingPasteboard];
    NSMutableData *out = [NSMutableData data];
    void (^add)(char, NSString *) = ^(char kind, NSString *s) {
        NSString *clean = [s stringByReplacingOccurrencesOfString:[NSString stringWithFormat:@"%C", (unichar)0] withString:@""];
        [out appendBytes:&kind length:1];
        [out appendData:utf8(clean)];
        [out appendBytes:"" length:1];
    };
    NSArray<NSURL *> *files = [pb readObjectsForClasses:@[ [NSURL class] ] options:@{ NSPasteboardURLReadingFileURLsOnlyKey: @YES }];
    for (NSURL *u in files) if (u.isFileURL && u.path.length) add('f', u.path);
    if (out.length) return out;
    NSMutableArray<NSString *> *links = [NSMutableArray array];
    for (NSURL *u in [pb readObjectsForClasses:@[ [NSURL class] ] options:@{}]) {
        NSString *scheme = u.scheme.lowercaseString;
        if (u.isFileURL || !([scheme isEqual:@"http"] || [scheme isEqual:@"https"])) continue;
        NSString *s = u.absoluteString;
        if (s.length && ![links containsObject:s]) [links addObject:s];
    }
    for (NSString *s in links) add('l', s);
    if (out.length) return out;
    NSString *text = [pb stringForType:NSPasteboardTypeString];
    if (text.length) add('t', text);
    return out.length ? out : nil;
}

static NSDragOperation operation(id<NSDraggingInfo> info) {
    NSDragOperation allowed = [info draggingSourceOperationMask];
    if (!items_of(info)) return NSDragOperationNone;
    if (allowed & NSDragOperationCopy) return NSDragOperationCopy;
    if (allowed & NSDragOperationGeneric) return NSDragOperationGeneric;
    return allowed & NSDragOperationLink;
}

static NSView *metal_view(NSView *root) {
    for (NSView *s in root.subviews) if ([NSStringFromClass([s class]) isEqualToString:@"UiMetalView"]) return s;
    return root;
}

static NSDragOperation drop_entered(id self, SEL cmd, id<NSDraggingInfo> info) { (void)self; (void)cmd; return operation(info); }
static NSDragOperation drop_updated(id self, SEL cmd, id<NSDraggingInfo> info) { (void)self; (void)cmd; return operation(info); }
static BOOL drop_prepare(id self, SEL cmd, id<NSDraggingInfo> info) { (void)self; (void)cmd; return operation(info) != NSDragOperationNone; }

static BOOL drop_perform(id self, SEL cmd, id<NSDraggingInfo> info) {
    (void)cmd;
    @autoreleasepool {
        NSView *root = self;
        NSWindow *w = root.window;
        uint64_t host = [g_hosts objectForKey:w].unsignedLongLongValue;
        NSData *items = items_of(info);
        if (!host || !items) return NO;
        NSView *v = metal_view(root);
        NSPoint p = [v convertPoint:[info draggingLocation] fromView:nil];
        if (!v.isFlipped) p.y = v.bounds.size.height - p.y;
        CGFloat u = blood_ui_ui_scale(host);
        if (!isfinite(u) || u <= 0) u = 1;
        MintEvent *e = event_of(EV_DROPPED, host);
        // Hundredths of a point, as whole numbers: the head carries no floats.
        e.page = (uint64_t)llround(fmax(0, p.x / u) * 100);
        e.run = (uint64_t)llround(fmax(0, p.y / u) * 100);
        e.text = items;
        queue_event(e);
        return YES;
    }
}

// The subclass reports the class it came from, as key-value observing's do, so nothing that
// asks a view its class sees a difference.
static Class drop_class(id self, SEL cmd) { (void)cmd; return class_getSuperclass(object_getClass(self)); }

static Class drops_class_of(Class original) {
    NSString *name = [@"MintDrops_" stringByAppendingString:NSStringFromClass(original)];
    Class c = NSClassFromString(name);
    if (c) return c;
    c = objc_allocateClassPair(original, name.UTF8String, 0);
    if (!c) return nil;
    class_addMethod(c, @selector(draggingEntered:), (IMP)drop_entered, "Q@:@");
    class_addMethod(c, @selector(draggingUpdated:), (IMP)drop_updated, "Q@:@");
    class_addMethod(c, @selector(prepareForDragOperation:), (IMP)drop_prepare, "c@:@");
    class_addMethod(c, @selector(performDragOperation:), (IMP)drop_perform, "c@:@");
    class_addMethod(c, @selector(class), (IMP)drop_class, "#@:");
    objc_registerClassPair(c);
    return c;
}

void mint_drops_window(NSWindow *w, uint64_t host) {
    if (!g_hosts) g_hosts = [NSMapTable weakToStrongObjectsMapTable];
    NSNumber *had = [g_hosts objectForKey:w];
    if (had.unsignedLongLongValue != host) [g_hosts setObject:@(host) forKey:w];
    NSView *root = w.contentView;
    if (!root) return;
    if (![NSStringFromClass(object_getClass(root)) hasPrefix:@"MintDrops_"]) {
        // Only a view whose class is exactly NSView: a subclass of Blood's own might already
        // answer drags, and then it keeps them.
        if (object_getClass(root) != [NSView class]) return;
        Class c = drops_class_of([NSView class]);
        if (!c) return;
        object_setClass(root, c);
    }
    if (![root.registeredDraggedTypes containsObject:NSPasteboardTypeFileURL]) [root registerForDraggedTypes:drop_types()];
}
