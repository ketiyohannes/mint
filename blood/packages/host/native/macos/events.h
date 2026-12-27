// The host's one event queue and its wake pipe (events.m), which every native view reports
// through, so one descriptor wakes the window loop for all of them and order is kept across them.
#pragma once
#include <stdint.h>
#include <time.h>
#import <Foundation/Foundation.h>

// The kinds live.blood reads in an event's head.
enum { EV_MESSAGE = 1, EV_LOADED = 2, EV_ENDED = 3, EV_NAVIGATED = 4, EV_PAGE_READ = 5, EV_PDF_PAGE = 6, EV_DROPPED = 7, EV_ENTERED = 8 };

@interface MintEvent : NSObject
@property (nonatomic) uint64_t kind, view, page, run, at, main, bits, titleLength;
@property (nonatomic, strong) NSData *text;
@end

void mint_events_queue(MintEvent *e);
MintEvent *mint_events_new(uint64_t kind, uint64_t view);
// A page message that could not be read; counted with those the bound dropped.
void mint_events_count_dropped(void);
NSData *mint_events_utf8(NSString *s);

// The short names the views' own files use.
static inline void queue_event(MintEvent *e) { mint_events_queue(e); }
static inline MintEvent *event_of(uint64_t kind, uint64_t view) { return mint_events_new(kind, view); }
static inline NSData *utf8(NSString *s) { return mint_events_utf8(s); }
// Milliseconds on CLOCK_UPTIME_RAW, which stops while the Mac sleeps.
static inline double uptime_ms(void) { return (double)clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e6; }
