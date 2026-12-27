// host.Menus.Live: a native pop-up menu at a point of the key window. Building and reading a
// menu needs no screen, so tests do both; showing it runs AppKit's tracking loop on the main
// thread and is left to the test host, whose guard keeps every window off this screen.
#import <AppKit/AppKit.h>
#include "answer.h"

// The menu and its target. Every item sends `pick:` here, and `choose:` is what a click on an
// item does, so the answer is the same however the item was chosen.
@interface MintMenu : NSObject
@property(nonatomic, strong) NSMenu *menu;
@property(nonatomic) NSInteger picked;
@end

@implementation MintMenu
- (void)pick:(NSMenuItem *)item {
    [self choose:[self.menu indexOfItem:item]];
}
// A disabled item answers nothing: AppKit never sends its action, and neither does this.
- (void)choose:(NSInteger)index {
    if (index < 0 || index >= self.menu.numberOfItems) return;
    NSMenuItem *item = [self.menu itemAtIndex:index];
    if (item.isEnabled) self.picked = item.tag;
}
@end

static MintMenu *menu_of(uint64_t handle) { return (__bridge MintMenu *)(void *)(uintptr_t)handle; }

// `labels` holds one label per item, each ended by a 0 byte; `enabled` one byte per item.
uint64_t mint_host_menu_new(const uint8_t *labels, size_t len, const uint8_t *enabled, size_t count) {
    @autoreleasepool {
        MintMenu *m = [MintMenu new];
        m.menu = [[NSMenu alloc] initWithTitle:@""];
        // Items are enabled as mint says, not by AppKit asking each target.
        m.menu.autoenablesItems = NO;
        m.picked = -1;
        size_t at = 0;
        for (size_t i = 0; i < count; i++) {
            size_t end = at;
            while (end < len && labels[end] != 0) end++;
            NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:mint_host_string(labels + at, end - at) action:@selector(pick:) keyEquivalent:@""];
            item.target = m;
            item.tag = (NSInteger)i;
            item.enabled = enabled[i] != 0;
            [m.menu addItem:item];
            at = end < len ? end + 1 : len;
        }
        return (uint64_t)(uintptr_t)CFBridgingRetain(m);
    }
}

uint64_t mint_host_menu_count(uint64_t handle) { return (uint64_t)menu_of(handle).menu.numberOfItems; }

// The item's label, answered as text is; -1 for no such item, else 1 if it is enabled.
int32_t mint_host_menu_enabled(uint64_t handle, uint64_t index) {
    NSMenu *menu = menu_of(handle).menu;
    if (index >= (uint64_t)menu.numberOfItems) return -1;
    return [menu itemAtIndex:(NSInteger)index].isEnabled ? 1 : 0;
}

uint64_t mint_host_menu_label(uint64_t handle, uint64_t index, uint8_t *buf, size_t cap) {
    @autoreleasepool {
        NSMenu *menu = menu_of(handle).menu;
        NSString *s = index < (uint64_t)menu.numberOfItems ? [menu itemAtIndex:(NSInteger)index].title : nil;
        return mint_host_answer(s, buf, cap);
    }
}

// Chooses an item as a click would, without a screen; answers what the menu now holds as
// picked, -1 for nothing.
int64_t mint_host_menu_choose(uint64_t handle, uint64_t index) {
    MintMenu *m = menu_of(handle);
    [m choose:(NSInteger)MIN(index, (uint64_t)NSIntegerMax)];
    return m.picked;
}

// Shows the menu with its top left at (x, y), in points from the top left of the key window's
// content, and waits until the learner picks or dismisses it. Answers the index picked or -1.
// Only on the main thread, and only in a running app with a window: otherwise -1, at once.
int64_t mint_host_menu_show(uint64_t handle, double x, double y) {
    @autoreleasepool {
        if (![NSThread isMainThread] || NSApp == nil) return -1;
        NSWindow *w = NSApp.keyWindow ?: NSApp.mainWindow;
        NSView *view = w.contentView;
        if (view == nil) return -1;
        MintMenu *m = menu_of(handle);
        m.picked = -1;
        NSPoint at = NSMakePoint(x, view.isFlipped ? y : NSHeight(view.bounds) - y);
        [m.menu popUpMenuPositioningItem:nil atLocation:at inView:view];
        return m.picked;
    }
}

void mint_host_menu_free(uint64_t handle) {
    if (handle == 0) return;
    @autoreleasepool {
        MintMenu *m = (MintMenu *)CFBridgingRelease((CFTypeRef)(void *)(uintptr_t)handle);
        for (NSMenuItem *item in m.menu.itemArray) item.target = nil;
    }
}
