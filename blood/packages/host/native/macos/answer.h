// Text going back to Blood. Blood 0.0.22 refuses its own out-sinks in user code, so Blood passes a
// buffer: an answer that fits is copied into it, and one that does not waits on this thread
// until mint_host_again fetches it into a buffer of the size the first call returned.
#pragma once
#include <stddef.h>
#include <stdint.h>
#import <Foundation/Foundation.h>

// Copies `s` as UTF-8 into buf, or keeps it for mint_host_again; returns its length in bytes.
uint64_t mint_host_answer(NSString *s, uint8_t *buf, size_t cap);
uint64_t mint_host_answer_bytes(NSData *d, uint8_t *buf, size_t cap);
uint64_t mint_host_again(uint8_t *buf, size_t cap);

static inline NSString *mint_host_string(const uint8_t *p, size_t n) {
    if (n == 0) return @"";
    NSString *s = [[NSString alloc] initWithBytes:p length:n encoding:NSUTF8StringEncoding];
    return s ?: @"";
}
