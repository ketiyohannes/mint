#include "answer.h"

// One waiting answer per thread: Blood asks for it again on the same thread, straight after.
static _Thread_local CFDataRef waiting;

static void forget(void) {
    if (waiting != NULL) CFRelease(waiting);
    waiting = NULL;
}

uint64_t mint_host_answer_bytes(NSData *d, uint8_t *buf, size_t cap) {
    forget();
    size_t n = d.length;
    if (n <= cap) {
        if (n > 0) memcpy(buf, d.bytes, n);
    } else {
        waiting = (CFDataRef)CFBridgingRetain(d);
    }
    return n;
}

uint64_t mint_host_answer(NSString *s, uint8_t *buf, size_t cap) {
    // Always UTF-8: a lone surrogate, which an NSString can hold, becomes U+FFFD.
    NSData *d = [s ?: @"" dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:YES];
    return mint_host_answer_bytes(d ?: [NSData data], buf, cap);
}

uint64_t mint_host_again(uint8_t *buf, size_t cap) {
    if (waiting == NULL) return 0;
    size_t n = (size_t)CFDataGetLength(waiting);
    if (n <= cap) memcpy(buf, CFDataGetBytePtr(waiting), n);
    forget();
    return n;
}
