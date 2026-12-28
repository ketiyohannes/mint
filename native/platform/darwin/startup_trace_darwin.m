// The startup trace (`platform/startup_trace.blood`). With MINT_STARTUP_TRACE=1 each milestone of a
// launch prints once to stderr as milliseconds since the kernel started the process, so dyld and the
// runtime count too. The state lives here, not in Blood, because the milestones fire from the loop's
// draw callback and from a main-queue block, far from any value the loop owns.
//
// Unset, every call is one relaxed atomic load and a return.
#import <Foundation/Foundation.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/sysctl.h>
#include <sys/time.h>
#include <unistd.h>

enum {
    MARK_MAIN = 0,
    MARK_LOOP = 1,
    MARK_WINDOW = 2,
    MARK_FRAME = 3,
    MARK_DATA = 4,
    MARK_READY = 5,
    MARK_CLASS = 6,
    MARK_COUNT = 7,
};

static const char *const g_names[MARK_COUNT] = {
    "main_entered", "loop_started", "window_opened", "first_frame", "data_booted", "first_booted_frame", "first_class_frame",
};

// What a drawn frame showed (`mint_startup_drew`); the same bits mark it pending until presented.
enum {
    DREW_ANY = 1u,
    DREW_BOOTED = 2u,
    DREW_CLASS = 4u,
};

// -1 until the environment was read, then 0 or 1.
static atomic_int g_on = -1;
// One bit per milestone already printed.
static atomic_uint g_done = 0;
// Frames drawn but not yet seen presented, as `DREW_*` bits.
static atomic_uint g_pending = 0;

// When the kernel started this process, in microseconds of wall time; -1 when it cannot say.
static double start_us(void) {
    struct kinfo_proc kp;
    size_t len = sizeof kp;
    int mib[4] = {CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()};
    memset(&kp, 0, sizeof kp);
    if (sysctl(mib, 4, &kp, &len, NULL, 0) != 0 || len == 0) return -1.0;
    return (double)kp.kp_proc.p_starttime.tv_sec * 1e6 + (double)kp.kp_proc.p_starttime.tv_usec;
}

// Milliseconds since the kernel started this process; negative when it cannot say.
double mint_startup_since_ms(void) {
    double start = start_us();
    if (start < 0) return -1.0;
    struct timeval tv;
    gettimeofday(&tv, NULL);
    return ((double)tv.tv_sec * 1e6 + (double)tv.tv_usec - start) / 1000.0;
}

static int trace_on(void) {
    int on = atomic_load_explicit(&g_on, memory_order_relaxed);
    if (on >= 0) return on;
    const char *v = getenv("MINT_STARTUP_TRACE");
    on = (v != NULL && v[0] != '\0' && strcmp(v, "0") != 0) ? 1 : 0;
    atomic_store(&g_on, on);
    return on;
}

// Prints milestone `which` unless it was printed before. 1 when this call printed it.
static int32_t mark(int32_t which) {
    if (which < 0 || which >= MARK_COUNT) return 0;
    unsigned bit = 1u << (unsigned)which;
    if (atomic_fetch_or(&g_done, bit) & bit) return 0;
    fprintf(stderr, "mint startup: %s %.2f ms\n", g_names[which], mint_startup_since_ms());
    return 1;
}

int32_t mint_startup_mark(int32_t which) {
    if (!trace_on()) return 0;
    return mark(which);
}

// 1 when MINT_STARTUP_TRACE is set, so a caller can skip working out what a frame showed.
int32_t mint_startup_on(void) {
    return trace_on();
}

// The frames drawn since the last call are on screen.
static void presented(void) {
    unsigned bits = atomic_exchange(&g_pending, 0u);
    if (bits & DREW_ANY) mark(MARK_FRAME);
    if (bits & DREW_BOOTED) mark(MARK_READY);
    if (bits & DREW_CLASS) mark(MARK_CLASS);
}

void mint_startup_presented(void) {
    if (!trace_on()) return;
    presented();
}

// A window starts drawing a frame that shows what `drew`'s `DREW_*` bits say. The frame is presented
// before the loop next waits for input; a block on the main queue runs as that wait begins, so it
// marks the frame then. Headless runs have no main-queue wait: `mint_startup_presented` after the
// turn marks theirs.
void mint_startup_drew(int32_t drew) {
    if (!trace_on()) return;
    mark(MARK_WINDOW);
    unsigned want = ((unsigned)drew & (DREW_BOOTED | DREW_CLASS)) | DREW_ANY;
    unsigned done = atomic_load(&g_done);
    unsigned left = 0;
    if ((want & DREW_ANY) && !(done & (1u << MARK_FRAME))) left |= DREW_ANY;
    if ((want & DREW_BOOTED) && !(done & (1u << MARK_READY))) left |= DREW_BOOTED;
    if ((want & DREW_CLASS) && !(done & (1u << MARK_CLASS))) left |= DREW_CLASS;
    if (left == 0) return;
    if (atomic_fetch_or(&g_pending, left) & left) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        presented();
    });
}
