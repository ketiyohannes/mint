#include <stdint.h>
#import <AppKit/AppKit.h>

void *blood_mac_nswindow(uint64_t host);

// 0: no host, 1: offscreen host with no NSWindow, 2: host backed by an NSWindow, -1: unknown object.
int32_t mint_testhost_window_kind(uint64_t host) {
    if (host == 0) return 0;
    void *w = blood_mac_nswindow(host);
    if (w == NULL) return 1;
    return [(__bridge id)w isKindOfClass:[NSWindow class]] ? 2 : -1;
}
