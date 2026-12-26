// The host's events wait in one bounded queue, oldest first. Queuing one writes a byte to the wake
// pipe, which the window loop sleeps on; mint_host_events_next drains the pipe once the queue is
// empty. A flood of page messages past the bound drops messages and counts them; it never blocks.
#include <fcntl.h>
#include <unistd.h>
#include <errno.h>
#include "answer.h"
#include "events.h"

@implementation MintEvent
@end

// Enough for any kind's largest message (an exercise result, 32 MiB) twice over, and for a
// burst of small ones; past either bound page messages are dropped and counted.
static const NSUInteger MAX_EVENTS = 4096;
static const NSUInteger MAX_EVENT_BYTES = 64u << 20;

static NSMutableArray<MintEvent *> *g_events;
static NSUInteger g_event_bytes = 0;
static uint64_t g_dropped = 0;
static int g_wake[2] = { -1, -1 };
static bool g_woken = false;

static double uptime_ms(void) { return (double)clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e6; }

static bool open_wake(void) {
    if (g_wake[0] >= 0) return true;
    int fds[2];
    if (pipe(fds) != 0) return false;
    for (int i = 0; i < 2; i++) {
        fcntl(fds[i], F_SETFL, fcntl(fds[i], F_GETFL) | O_NONBLOCK);
        fcntl(fds[i], F_SETFD, FD_CLOEXEC);
    }
    g_wake[0] = fds[0];
    g_wake[1] = fds[1];
    return true;
}

static void wake(void) {
    if (g_woken || !open_wake()) return;
    char one = 1;
    ssize_t n;
    do n = write(g_wake[1], &one, 1); while (n < 0 && errno == EINTR);
    // A full pipe already wakes the loop.
    g_woken = true;
}

static void drain_wake(void) {
    if (g_wake[0] < 0) return;
    char buf[64];
    for (;;) {
        ssize_t n = read(g_wake[0], buf, sizeof buf);
        if (n > 0) continue;
        if (n < 0 && errno == EINTR) continue;
        break;
    }
    g_woken = false;
}

// Messages may be dropped; what a view's life depends on never is.
void mint_events_queue(MintEvent *e) {
    if (!g_events) g_events = [NSMutableArray array];
    NSUInteger n = e.text.length;
    if (e.kind == EV_MESSAGE && (g_events.count >= MAX_EVENTS || g_event_bytes + n > MAX_EVENT_BYTES)) {
        g_dropped++;
        return;
    }
    [g_events addObject:e];
    g_event_bytes += n;
    wake();
}

MintEvent *mint_events_new(uint64_t kind, uint64_t view) {
    MintEvent *e = [MintEvent new];
    e.kind = kind;
    e.view = view;
    e.at = (uint64_t)uptime_ms();
    e.text = [NSData data];
    return e;
}

void mint_events_count_dropped(void) { g_dropped++; }

NSData *mint_events_utf8(NSString *s) { return [s ?: @"" dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:YES] ?: [NSData data]; }

uint64_t mint_host_events_dropped(void) { return g_dropped; }

int32_t mint_host_events_wake_fd(void) { return open_wake() ? g_wake[0] : -1; }

uint64_t mint_host_events_next(uint64_t *head, size_t nh, uint8_t *buf, size_t cap) {
    @autoreleasepool {
        for (size_t i = 0; i < nh; i++) head[i] = 0;
        if (!g_events.count) { drain_wake(); return 0; }
        MintEvent *e = g_events.firstObject;
        [g_events removeObjectAtIndex:0];
        g_event_bytes -= e.text.length;
        uint64_t fields[8] = { e.kind, e.view, e.page, e.run, e.at, e.main, e.bits, e.titleLength };
        for (size_t i = 0; i < nh && i < 8; i++) head[i] = fields[i];
        if (!g_events.count) drain_wake();
        return mint_host_answer_bytes(e.text, buf, cap);
    }
}
