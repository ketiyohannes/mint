// Multi-line text boxes and code editors: an NSTextView in a slot of the view host (host_darwin.h).
//
// AppKit gives the typing itself: IME, undo, selection, spell check, services. Blood stays in
// charge of what the text means. `ui/text_box.blood` mounts a view per slot, reads its text, puts
// an owner's text in, colours code, and polls the keys an owner listens for (Enter, Cmd+Enter,
// Escape, Up at the start; Up, Down and Tab while a list is open). Everything here runs on the main thread, from the window loop.
#import "host_darwin.h"

// Event bits `mint_text_poll` returns. Keep in step with `TEXT_EV_*` in ui/text_box.blood.
enum {
    EV_CHANGED = 1,
    EV_SUBMIT = 2,
    EV_RUN = 4,
    EV_ESCAPE = 8,
    EV_UP = 16,
    EV_FOCUS = 32,
    EV_BLUR = 64,
    EV_DOWN = 128,
    EV_TAB = 256,
};

// Mount flags.
enum {
    FLAG_CODE = 1,
    FLAG_SUBMIT_ON_ENTER = 2,
    FLAG_READ_ONLY = 4,
    // The owner shows a list under the box: Up, Down and Tab move through it, not the caret.
    FLAG_LIST_KEYS = 8,
    // No frame: the text sits in its owner's box, a textarea's 2 points in (`line_padding`).
    FLAG_FRAMELESS = 16,
};

// Key codes of the keys handled before AppKit's own key bindings.
enum {
    KEY_RETURN = 36,
    KEY_TAB = 48,
    KEY_ESCAPE = 53,
    KEY_ENTER = 76,
    KEY_DOWN = 125,
    KEY_UP = 126,
};

@interface MintTextView : NSTextView
@property(nonatomic) uint32_t flags;
@property(nonatomic) uint32_t indent;
@property(nonatomic) uint32_t events;
@property(nonatomic) uint64_t setSeq;
@property(nonatomic, strong) NSUndoManager *undo;
@end

@interface MintTextDelegate : NSObject <NSTextViewDelegate>
@end

static NSColor *color_of(const float *c) {
    return [NSColor colorWithSRGBRed:c[0] green:c[1] blue:c[2] alpha:c[3]];
}

// Leading spaces and tabs of the line holding `at`.
static NSString *line_indent(NSString *s, NSUInteger at) {
    NSRange line = [s lineRangeForRange:NSMakeRange(at, 0)];
    NSUInteger i = line.location;
    while (i < at && ([s characterAtIndex:i] == ' ' || [s characterAtIndex:i] == '\t')) i++;
    return [s substringWithRange:NSMakeRange(line.location, i - line.location)];
}

@implementation MintTextView

- (BOOL)isCode { return (self.flags & FLAG_CODE) != 0; }

// Replaces `range` with `text` as one undoable edit, as typing would.
- (void)replace:(NSRange)range with:(NSString *)text {
    if (![self shouldChangeTextInRange:range replacementString:text]) return;
    [self.textStorage replaceCharactersInRange:range withString:text];
    [self didChangeText];
}

// The lines `range` touches, as their start offsets, last first so edits keep the others valid.
- (NSArray<NSNumber *> *)lineStartsIn:(NSRange)range {
    NSString *s = self.string;
    NSMutableArray<NSNumber *> *starts = [NSMutableArray array];
    NSRange lines = [s lineRangeForRange:range];
    NSUInteger i = lines.location;
    while (YES) {
        [starts insertObject:@(i) atIndex:0];
        NSRange line = [s lineRangeForRange:NSMakeRange(i, 0)];
        NSUInteger next = NSMaxRange(line);
        // A selection ending at a line start does not take that line.
        if (next >= NSMaxRange(lines) || next <= i || (range.length > 0 && next >= NSMaxRange(range))) break;
        i = next;
    }
    return starts;
}

// Tab in code: spaces to the next stop, or one step more indent on every selected line.
- (void)indentSelection {
    NSRange sel = self.selectedRange;
    NSString *s = self.string;
    NSUInteger step = self.indent == 0 ? 4 : self.indent;
    NSRange first = [s lineRangeForRange:NSMakeRange(sel.location, 0)];
    BOOL many = sel.length > 0 && NSMaxRange(sel) > NSMaxRange(first);
    if (!many) {
        NSUInteger column = sel.location - first.location;
        NSUInteger n = step - column % step;
        [self replace:sel with:[@"" stringByPaddingToLength:n withString:@" " startingAtIndex:0]];
        return;
    }
    NSString *pad = [@"" stringByPaddingToLength:step withString:@" " startingAtIndex:0];
    [self.undo beginUndoGrouping];
    NSUInteger added = 0;
    for (NSNumber *at in [self lineStartsIn:sel]) {
        [self replace:NSMakeRange(at.unsignedIntegerValue, 0) with:pad];
        added += step;
    }
    [self.undo endUndoGrouping];
    self.selectedRange = NSMakeRange(first.location, sel.length + (sel.location - first.location) + added);
}

// Shift+Tab in code: one step less indent on every selected line.
- (void)dedentSelection {
    NSRange sel = self.selectedRange;
    NSUInteger step = self.indent == 0 ? 4 : self.indent;
    NSRange first = [self.string lineRangeForRange:NSMakeRange(sel.location, 0)];
    NSUInteger removed = 0;
    [self.undo beginUndoGrouping];
    for (NSNumber *at in [self lineStartsIn:sel]) {
        NSString *s = self.string;
        NSUInteger i = at.unsignedIntegerValue;
        NSUInteger n = 0;
        while (n < step && i + n < s.length && [s characterAtIndex:i + n] == ' ') n++;
        if (n == 0 && i < s.length && [s characterAtIndex:i] == '\t') n = 1;
        if (n == 0) continue;
        [self replace:NSMakeRange(i, n) with:@""];
        removed += n;
    }
    [self.undo endUndoGrouping];
    NSUInteger end = NSMaxRange(sel) > removed ? NSMaxRange(sel) - removed : first.location;
    self.selectedRange = NSMakeRange(first.location, end > first.location ? end - first.location : 0);
}

- (void)keyDown:(NSEvent *)event {
    // While an input method composes, its keys are its own.
    if (self.hasMarkedText) {
        [super keyDown:event];
        return;
    }
    NSEventModifierFlags mods = event.modifierFlags;
    BOOL shift = (mods & NSEventModifierFlagShift) != 0;
    BOOL cmd = (mods & NSEventModifierFlagCommand) != 0;
    if ((self.flags & FLAG_LIST_KEYS) && !cmd) {
        switch (event.keyCode) {
        case KEY_UP:
            self.events |= EV_UP;
            return;
        case KEY_DOWN:
            self.events |= EV_DOWN;
            return;
        case KEY_TAB:
            self.events |= EV_TAB;
            return;
        default:
            break;
        }
    }
    switch (event.keyCode) {
    case KEY_RETURN:
    case KEY_ENTER:
        if (cmd) {
            self.events |= EV_RUN;
            return;
        }
        if ((self.flags & FLAG_SUBMIT_ON_ENTER) && !shift) {
            self.events |= EV_SUBMIT;
            return;
        }
        if (!self.editable) return;
        if (self.isCode) {
            [self replace:self.selectedRange with:[@"\n" stringByAppendingString:line_indent(self.string, self.selectedRange.location)]];
            return;
        }
        [self replace:self.selectedRange with:@"\n"];
        return;
    case KEY_TAB:
        if (self.isCode && self.editable) {
            if (shift) [self dedentSelection];
            else [self indentSelection];
            return;
        }
        // Prose takes no tabs: the key moves on, as it does out of a text area.
        if (shift) [self.window selectPreviousKeyView:self];
        else [self.window selectNextKeyView:self];
        return;
    case KEY_ESCAPE:
        self.events |= EV_ESCAPE;
        return;
    case KEY_UP:
        if (self.selectedRange.location == 0 && self.selectedRange.length == 0) self.events |= EV_UP;
        break;
    default:
        break;
    }
    [super keyDown:event];
}

- (BOOL)becomeFirstResponder {
    BOOL ok = [super becomeFirstResponder];
    if (ok) self.events |= EV_FOCUS;
    return ok;
}

- (BOOL)resignFirstResponder {
    BOOL ok = [super resignFirstResponder];
    if (ok) self.events |= EV_BLUR;
    return ok;
}

@end

@implementation MintTextDelegate

- (void)textDidChange:(NSNotification *)note {
    ((MintTextView *)note.object).events |= EV_CHANGED;
}

// Each box keeps its own history: undo in one never reaches into another.
- (NSUndoManager *)undoManagerForTextView:(NSTextView *)view {
    return ((MintTextView *)view).undo;
}

@end

static MintTextDelegate *delegate(void) {
    static MintTextDelegate *d;
    if (!d) d = [[MintTextDelegate alloc] init];
    return d;
}

// The text view in `slot`, if one was mounted there.
static MintTextView *view_in(uint64_t handle, uint32_t slot) {
    NSView *content = mint_host_content(handle, slot);
    for (NSView *v in content.subviews) {
        if ([v isKindOfClass:NSScrollView.class] && [((NSScrollView *)v).documentView isKindOfClass:MintTextView.class]) {
            return (MintTextView *)((NSScrollView *)v).documentView;
        }
    }
    return nil;
}

static NSString *string_of(const uint8_t *bytes, size_t n) {
    if (n == 0) return @"";
    NSString *s = [[NSString alloc] initWithBytes:bytes length:n encoding:NSUTF8StringEncoding];
    return s ?: @"";
}

// Makes or updates the text view in `slot`. `colors` holds text, caret and selection as RGBA
// floats (12 values). `inset_x`/`inset_y` pad the text inside the view.
// 1 made, 0 updated, -1 no window has `handle`, -2 too few colours.
int32_t mint_text_mount(uint64_t handle, uint32_t slot, uint32_t flags, float font_size, uint32_t indent, float inset_x, float inset_y, const float *colors, size_t ncolors) {
    @autoreleasepool {
        if (ncolors < 12) return -2;
        NSView *content = mint_host_content(handle, slot);
        if (!content) return -1;
        MintTextView *tv = view_in(handle, slot);
        int32_t made = 0;
        if (!tv) {
            NSScrollView *sv = [[NSScrollView alloc] initWithFrame:content.bounds];
            sv.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
            sv.drawsBackground = NO;
            sv.hasVerticalScroller = YES;
            sv.autohidesScrollers = YES;
            sv.borderType = NSNoBorder;
            NSSize size = sv.contentSize;
            tv = [[MintTextView alloc] initWithFrame:NSMakeRect(0, 0, size.width, size.height)];
            tv.minSize = NSMakeSize(0, size.height);
            tv.maxSize = NSMakeSize(CGFLOAT_MAX, CGFLOAT_MAX);
            tv.verticallyResizable = YES;
            tv.horizontallyResizable = NO;
            tv.autoresizingMask = NSViewWidthSizable;
            tv.textContainer.widthTracksTextView = YES;
            tv.textContainer.containerSize = NSMakeSize(size.width, CGFLOAT_MAX);
            tv.undo = [[NSUndoManager alloc] init];
            tv.allowsUndo = YES;
            tv.richText = NO;
            tv.importsGraphics = NO;
            tv.drawsBackground = NO;
            tv.delegate = delegate();
            sv.documentView = tv;
            [content addSubview:sv];
            made = 1;
        }
        BOOL code = (flags & FLAG_CODE) != 0;
        tv.flags = flags;
        tv.indent = indent;
        tv.editable = (flags & FLAG_READ_ONLY) == 0;
        tv.selectable = YES;
        NSFont *font = code ? [NSFont monospacedSystemFontOfSize:font_size weight:NSFontWeightRegular] : [NSFont systemFontOfSize:font_size];
        NSMutableParagraphStyle *para = [[NSMutableParagraphStyle alloc] init];
        // The monospaced face's own line is about 1.2 of its size; 1.3 of that is mint's 1.55.
        if (code) para.lineHeightMultiple = 1.3;
        NSColor *text = color_of(colors);
        tv.font = font;
        tv.textColor = text;
        tv.insertionPointColor = color_of(colors + 4);
        tv.selectedTextAttributes = @{ NSBackgroundColorAttributeName : color_of(colors + 8) };
        tv.typingAttributes = @{ NSFontAttributeName : font, NSForegroundColorAttributeName : text, NSParagraphStyleAttributeName : para };
        NSRange all = NSMakeRange(0, tv.textStorage.length);
        [tv.textStorage addAttributes:tv.typingAttributes range:all];
        tv.textContainerInset = NSMakeSize(inset_x, inset_y);
        tv.textContainer.lineFragmentPadding = (flags & FLAG_FRAMELESS) ? 2.0 : 5.0;
        tv.automaticQuoteSubstitutionEnabled = !code;
        tv.automaticDashSubstitutionEnabled = !code;
        tv.automaticTextReplacementEnabled = !code;
        tv.automaticSpellingCorrectionEnabled = NO;
        tv.continuousSpellCheckingEnabled = !code;
        tv.smartInsertDeleteEnabled = !code;
        return made;
    }
}

// Puts `text` in the view, once per `seq` (0: always): an owner's reset, not typing, so it is not
// undoable. 1 put, 0 this seq was put already, -1 no view.
int32_t mint_text_set(uint64_t handle, uint32_t slot, uint64_t seq, const uint8_t *bytes, size_t n) {
    @autoreleasepool {
        MintTextView *tv = view_in(handle, slot);
        if (!tv) return -1;
        // Seq 0 restores a new view's text without counting as an owner's change.
        if (seq != 0 && seq <= tv.setSeq) return 0;
        if (seq != 0) tv.setSeq = seq;
        NSString *text = string_of(bytes, n);
        if (![tv.string isEqualToString:text]) {
            [tv.textStorage replaceCharactersInRange:NSMakeRange(0, tv.textStorage.length) withString:text];
            [tv.textStorage setAttributes:tv.typingAttributes range:NSMakeRange(0, tv.textStorage.length)];
            tv.selectedRange = NSMakeRange(text.length, 0);
        }
        [tv.undo removeAllActions];
        return 1;
    }
}

// Copies the view's text, UTF-8, into `out`. 1 copied; 0 `out` is too small and `len` holds the
// size needed; -1 no view.
int32_t mint_text_get(uint64_t handle, uint32_t slot, uint8_t *out, size_t cap, uint64_t *len) {
    @autoreleasepool {
        MintTextView *tv = view_in(handle, slot);
        if (!tv) return -1;
        NSData *d = [tv.string dataUsingEncoding:NSUTF8StringEncoding];
        *len = d.length;
        if (d.length > cap) return 0;
        if (d.length > 0) memcpy(out, d.bytes, d.length);
        return 1;
    }
}

// What happened in the view since the last poll, as `EV_*` bits. 0 also when there is no view.
uint32_t mint_text_poll(uint64_t handle, uint32_t slot) {
    MintTextView *tv = view_in(handle, slot);
    if (!tv) return 0;
    uint32_t e = tv.events;
    tv.events = 0;
    return e;
}

// The height the text needs at the view's width, insets included. -1 no view.
float mint_text_height(uint64_t handle, uint32_t slot) {
    @autoreleasepool {
        MintTextView *tv = view_in(handle, slot);
        if (!tv) return -1.0f;
        [tv.layoutManager ensureLayoutForTextContainer:tv.textContainer];
        NSRect used = [tv.layoutManager usedRectForTextContainer:tv.textContainer];
        return (float)(used.size.height + 2.0 * tv.textContainerInset.height);
    }
}

// Colours code: `runs` is (start, length, rgba) triples in UTF-16 units, rgba packed 0xRRGGBBAA.
// Replaces the previous colours. 1 done, -1 no view.
int32_t mint_text_colour(uint64_t handle, uint32_t slot, const uint32_t *runs, size_t n) {
    @autoreleasepool {
        MintTextView *tv = view_in(handle, slot);
        if (!tv) return -1;
        NSLayoutManager *lm = tv.layoutManager;
        NSUInteger len = tv.textStorage.length;
        [lm removeTemporaryAttribute:NSForegroundColorAttributeName forCharacterRange:NSMakeRange(0, len)];
        for (size_t i = 0; i + 2 < n; i += 3) {
            NSUInteger start = runs[i];
            NSUInteger count = runs[i + 1];
            // A run past the end comes from text that changed since it was lexed.
            if (start >= len) continue;
            if (start + count > len) count = len - start;
            uint32_t c = runs[i + 2];
            NSColor *col = [NSColor colorWithSRGBRed:((c >> 24) & 0xff) / 255.0 green:((c >> 16) & 0xff) / 255.0 blue:((c >> 8) & 0xff) / 255.0 alpha:(c & 0xff) / 255.0];
            [lm addTemporaryAttribute:NSForegroundColorAttributeName value:col forCharacterRange:NSMakeRange(start, count)];
        }
        return 1;
    }
}

// The colour at UTF-16 offset `at`, packed 0xRRGGBBAA; 0 for none or no view. For the tests.
uint32_t mint_text_colour_at(uint64_t handle, uint32_t slot, uint64_t at) {
    @autoreleasepool {
        MintTextView *tv = view_in(handle, slot);
        if (!tv || at >= tv.textStorage.length) return 0;
        NSColor *c = [tv.layoutManager temporaryAttribute:NSForegroundColorAttributeName atCharacterIndex:at effectiveRange:NULL];
        NSColor *rgb = [c colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
        if (!rgb) return 0;
        uint32_t r = (uint32_t)lround(rgb.redComponent * 255.0), g = (uint32_t)lround(rgb.greenComponent * 255.0);
        uint32_t b = (uint32_t)lround(rgb.blueComponent * 255.0), a = (uint32_t)lround(rgb.alphaComponent * 255.0);
        return (r << 24) | (g << 16) | (b << 8) | a;
    }
}

// Gives the view the keyboard. 1 taken, 0 refused, -1 no view.
int32_t mint_text_focus(uint64_t handle, uint32_t slot) {
    MintTextView *tv = view_in(handle, slot);
    if (!tv || !tv.window) return -1;
    return [tv.window makeFirstResponder:tv] ? 1 : 0;
}

// --- The system: clipboard and links -----------------------------------------------------------

static NSString *board_name;

// Tests write to a private pasteboard named `name`, never the learner's clipboard.
int32_t mint_text_use_pasteboard(const uint8_t *name, size_t n) {
    @autoreleasepool {
        board_name = string_of(name, n);
        return 1;
    }
}

static NSPasteboard *current_board(void) {
    return board_name.length > 0 ? [NSPasteboard pasteboardWithName:board_name] : NSPasteboard.generalPasteboard;
}

// Puts `text` on the clipboard once per `seq`. Returns the milliseconds since the last one was
// written, so the caller knows when a "Copied" moment is over.
uint64_t mint_text_clip(uint64_t seq, const uint8_t *bytes, size_t n) {
    @autoreleasepool {
        static uint64_t last_seq;
        static NSDate *written;
        if (seq > last_seq) {
            last_seq = seq;
            NSPasteboard *pb = current_board();
            [pb clearContents];
            [pb setString:string_of(bytes, n) forType:NSPasteboardTypeString];
            written = [NSDate date];
        }
        if (!written) return UINT64_MAX;
        return (uint64_t)(-written.timeIntervalSinceNow * 1000.0);
    }
}

// The clipboard's text, UTF-8, as `mint_text_get` copies. For the tests.
int32_t mint_text_clipboard(uint8_t *out, size_t cap, uint64_t *len) {
    @autoreleasepool {
        NSString *s = [current_board() stringForType:NSPasteboardTypeString] ?: @"";
        NSData *d = [s dataUsingEncoding:NSUTF8StringEncoding];
        *len = d.length;
        if (d.length > cap) return 0;
        if (d.length > 0) memcpy(out, d.bytes, d.length);
        return 1;
    }
}

// Opens `url` in the system browser once per `seq`. Only http, https and mailto get through.
// 1 opened, 0 this seq was handled already or the link was refused.
int32_t mint_text_open(uint64_t seq, const uint8_t *bytes, size_t n) {
    @autoreleasepool {
        static uint64_t last_seq;
        if (seq <= last_seq) return 0;
        last_seq = seq;
        NSURL *url = [NSURL URLWithString:string_of(bytes, n)];
        NSString *scheme = url.scheme.lowercaseString;
        if (!url || !([scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"] || [scheme isEqualToString:@"mailto"])) return 0;
        return [NSWorkspace.sharedWorkspace openURL:url] ? 1 : 0;
    }
}

// --- Driving a view from the tests -------------------------------------------------------------

// Types `text` at the caret as one undo step, as an input method commits it.
int32_t mint_text_type(uint64_t handle, uint32_t slot, const uint8_t *bytes, size_t n) {
    @autoreleasepool {
        MintTextView *tv = view_in(handle, slot);
        if (!tv) return -1;
        [tv breakUndoCoalescing];
        [tv insertText:string_of(bytes, n) replacementRange:NSMakeRange(NSNotFound, 0)];
        [tv breakUndoCoalescing];
        // The undo manager closes its group at the end of a run loop turn, as between keystrokes.
        [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
        return 1;
    }
}

// Composes `marked` with an input method, then commits `commit`. 1 when the view showed the
// composition as marked text while it lasted.
int32_t mint_text_compose(uint64_t handle, uint32_t slot, const uint8_t *marked, size_t nm, const uint8_t *commit, size_t nc) {
    @autoreleasepool {
        MintTextView *tv = view_in(handle, slot);
        if (!tv) return -1;
        NSString *m = string_of(marked, nm);
        [tv setMarkedText:m selectedRange:NSMakeRange(m.length, 0) replacementRange:NSMakeRange(NSNotFound, 0)];
        BOOL was = tv.hasMarkedText;
        [tv insertText:string_of(commit, nc) replacementRange:NSMakeRange(NSNotFound, 0)];
        [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
        return was && !tv.hasMarkedText ? 1 : 0;
    }
}

// Presses a key in the view: `key` is a key code (`KEY_*`), `mods` 1 Shift, 2 Cmd.
int32_t mint_text_key(uint64_t handle, uint32_t slot, uint32_t key, uint32_t mods) {
    @autoreleasepool {
        MintTextView *tv = view_in(handle, slot);
        if (!tv) return -1;
        NSEventModifierFlags flags = 0;
        if (mods & 1) flags |= NSEventModifierFlagShift;
        if (mods & 2) flags |= NSEventModifierFlagCommand;
        NSString *chars = key == KEY_RETURN || key == KEY_ENTER ? @"\r" : key == KEY_TAB ? @"\t" : key == KEY_ESCAPE ? @"\x1b" : @"";
        if (key == KEY_UP) chars = [NSString stringWithFormat:@"%C", (unichar)NSUpArrowFunctionKey];
        if (key == KEY_DOWN) chars = [NSString stringWithFormat:@"%C", (unichar)NSDownArrowFunctionKey];
        NSEvent *ev = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:flags timestamp:0 windowNumber:tv.window.windowNumber context:nil characters:chars charactersIgnoringModifiers:chars isARepeat:NO keyCode:(unsigned short)key];
        [tv keyDown:ev];
        [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
        return 1;
    }
}

// Selects UTF-16 range `start..start+len`. 1 done, -1 no view or out of range.
int32_t mint_text_select(uint64_t handle, uint32_t slot, uint64_t start, uint64_t len) {
    MintTextView *tv = view_in(handle, slot);
    if (!tv || start + len > tv.textStorage.length) return -1;
    tv.selectedRange = NSMakeRange(start, len);
    return 1;
}

// Undoes the last edit. 1 undone, 0 nothing to undo, -1 no view.
int32_t mint_text_undo(uint64_t handle, uint32_t slot) {
    @autoreleasepool {
        MintTextView *tv = view_in(handle, slot);
        if (!tv) return -1;
        if (!tv.undo.canUndo) return 0;
        [tv.undo undo];
        return 1;
    }
}
