// Where every native view sits (slots.m): web views, PDF pages and the secure field share one
// registry, one id space and one placement, so a slot holds one view whatever its kind.
#pragma once
#include <stdint.h>
#import <AppKit/AppKit.h>

@interface MintFlipView : NSView
@end

// What sits in the window: it clips to the slot's clip, and holds the rounder that holds the
// view. The test host reads its mint* properties to check placement from outside.
@interface MintSlotView : MintFlipView
@property (nonatomic) uint64_t mintView;
@property (nonatomic) uint32_t mintSlot;
@property (nonatomic) uint64_t mintPlaced;
@property (nonatomic) uint64_t mintParents;
@property (nonatomic) uint64_t mintPage;
@property (nonatomic) uint64_t mintLoads;
@end

// One native view and where it was last put. Each kind subclasses it.
@interface MintSlot : NSObject
@property (nonatomic) uint64_t ident;
@property (nonatomic) uint32_t slot;
@property (nonatomic) bool slotted;
@property (nonatomic, strong) MintSlotView *clipper;
@property (nonatomic, strong) MintFlipView *rounder;
@property (nonatomic) uint64_t host, seen;
// The placement last applied, so a frame that changes nothing moves nothing.
@property (nonatomic) bool placed;
- (const float *)numbers;
- (void)setNumbers:(const float *)n;
@property (nonatomic) uint32_t placeFlags;
@property (nonatomic) CGFloat placedScale, placedHeight;
// The view the rounder holds; it always fills the rounder.
- (NSView *)content;
// Called after host changed, 0 when the view left every window.
- (void)hostChanged;
@end

// The next view's id; ids are never reused, so a destroyed id finds nothing.
extern uint64_t g_next_view;

// Builds the clipper and the rounder around content, hidden until it is placed.
void mint_slots_frame(MintSlot *s, NSView *content);
// Whether a view is open on slot.
bool mint_slots_taken(uint32_t slot);
void mint_slots_add(MintSlot *s);
void mint_slots_remove(MintSlot *s);
MintSlot *mint_slots_find(uint64_t ident);

// Whether e is one of the app's chords, sent on to the window host as the key it is; a native
// view that takes keys asks this first, so the app's shortcuts work while it has the keyboard.
bool mint_slots_forward_chord(uint64_t host, NSEvent *e);
// The window's views changed; drops.m registers it for drops.
void mint_drops_window(NSWindow *w, uint64_t host);
