// The window loop's wake-up. The loop sleeps in AppKit (`nextEventMatchingMask:untilDate:`) until
// an event arrives, so work it cannot see as input would wait out the whole sleep. Whoever hands
// the loop such work pokes it here: the workers after each result, and the native views when a page
// posts a message, a text view changes or a page loads.
//
// A poke posts an application-defined event, which ends the sleep and which the toolkit drops
// without a message. A watched descriptor (`Shell.fd`) would end it too, but needs a pipe and hands
// the window a message for every wake.
//
// The loop enables the pokes once (`mint_wake_open`); before that a poke does nothing, so headless
// runs and tests never post. It clears the flag at the start of each turn (`mint_wake_drain`), then
// looks at everything. Safe from any thread.
#import <AppKit/AppKit.h>
#include <stdatomic.h>
#include <stdint.h>

static atomic_int g_enabled = 0;
// 1 while a wake is on its way or not yet seen, so a stream of results posts one event, not one per
// piece.
static atomic_int g_pending = 0;

// Turns the pokes on. Always 1: the loop can rely on them.
int32_t mint_wake_open(void) {
    atomic_store(&g_enabled, 1);
    return 1;
}

// 1 once the pokes are on. Work that would finish on another thread (`pdfview_darwin.m`) runs
// there only when a poke can bring its result back to the loop.
int32_t mint_wake_enabled(void) {
    return atomic_load(&g_enabled);
}

// Wakes the loop. 1 when a wake is on its way, 0 while the pokes are off.
int32_t mint_wake_poke(void) {
    if (atomic_load(&g_enabled) == 0) return 0;
    if (atomic_exchange(&g_pending, 1) != 0) return 1;
    // Posted from the main queue as the toolkit's own wake-ups are: it runs inside the loop's wait,
    // whichever thread poked.
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!NSApp) return;
        NSEvent *wake = [NSEvent otherEventWithType:NSEventTypeApplicationDefined
                                           location:NSZeroPoint
                                      modifierFlags:0
                                          timestamp:0
                                       windowNumber:0
                                            context:nil
                                            subtype:0
                                              data1:0
                                              data2:0];
        if (wake) [NSApp postEvent:wake atStart:NO];
    });
    return 1;
}

// Clears the flag; 1 when a poke had set it. The loop calls it before it reads its work: a poke
// that comes after reposts, and one that came before announced work the loop is about to see.
int32_t mint_wake_drain(void) {
    return atomic_exchange(&g_pending, 0);
}
