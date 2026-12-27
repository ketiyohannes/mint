// The native view host shared by every Objective-C shim in mint.
//
// Blood draws each window into one `UiMetalView`. A screen that needs an AppKit view (a PDF page,
// a web view, a text view) declares a surface slot with `v.surface(key, slot, ...)`; the host keeps
// one container per (window, slot) above the metal view and moves it to where the slot was drawn.
// A shim puts its own view inside the slot's content view and lets it fill it.
#import <AppKit/AppKit.h>
#include <stdint.h>

// The content view of `slot` in the window whose host handle is `handle`, created on first use.
// Nil when no window has that handle. Its size follows the slot; add subviews with
// `NSViewWidthSizable | NSViewHeightSizable` so they follow it too.
NSView *mint_host_content(uint64_t handle, uint32_t slot);

// Wakes the window loop (`wake_darwin.m`): call it after leaving something for Blood to read on
// its next turn that arrived without input, such as a page's message. Safe from any thread.
int32_t mint_wake_poke(void);
