// Multi-line text boxes and code editors: an NSTextView in a slot of the view host (host_darwin.h).
//
// AppKit gives the typing itself: IME, undo, selection, spell check, services. Blood stays in
// charge of what the text means. `ui/text_box.blood` mounts a view per slot, reads its text, puts
// an owner's text in, colours code, and polls the keys an owner listens for (Enter, Cmd+Enter,
// Escape, Up at the start; Up, Down and Tab while a list is open). Everything here runs on the main thread, from the window loop.
//
// A code view also does what the original's CodeMirror `basicSetup` does: line numbers in a gutter,
// the caret's line highlighted, the bracket at the caret and its match marked, brackets and quotes
// closed as they are typed (and typed over), and a find bar on Cmd+F.
#import "host_darwin.h"
#import <CoreText/CoreText.h>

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

// Key codes of the keys handled before AppKit's own key bindings, and of the ones the tests press.
enum {
    KEY_F = 3,
    KEY_G = 5,
    KEY_RETURN = 36,
    KEY_TAB = 48,
    KEY_DELETE = 51,
    KEY_ESCAPE = 53,
    KEY_ENTER = 76,
    KEY_DOWN = 125,
    KEY_UP = 126,
};

// The colours `mint_text_mount` takes, as RGBA floats, in this order. Keep in step with
// `view_colors` in ui/text_box.blood.
enum {
    COLOR_TEXT,
    COLOR_CARET,
    COLOR_SELECTION,
    COLOR_GUTTER,
    COLOR_ACTIVE_LINE,
    COLOR_BRACKET,
    COLOR_BRACKET_EDGE,
    COLOR_COUNT,
};

// The gutter is never narrower than this; CodeMirror's `.cm-lineNumbers` minimum. Keep in step
// with `CODE_GUTTER_MIN` in ui/text_box.blood.
static const CGFloat GUTTER_MIN = 20.0;
// Space left and right of a line number (CodeMirror's `padding: 0 3px 0 5px`).
static const CGFloat GUTTER_PAD_LEFT = 5.0;
static const CGFloat GUTTER_PAD_RIGHT = 3.0;
// How far a bracket's match is looked for, as CodeMirror's `maxScanDistance`.
static const NSUInteger BRACKET_SCAN = 10000;

@class MintLineRuler;

@interface MintTextView : NSTextView
@property(nonatomic) uint32_t flags;
@property(nonatomic) uint32_t indent;
@property(nonatomic) uint32_t events;
@property(nonatomic) uint64_t setSeq;
@property(nonatomic, strong) NSUndoManager *undo;
// What the font was made from, so a turn that changes neither makes no new font.
@property(nonatomic, copy) NSString *fontSpec;
@property(nonatomic) CGFloat fontSize;
@property(nonatomic, strong) NSColor *gutterColor;
@property(nonatomic, strong) NSColor *activeLineColor;
@property(nonatomic, strong) NSColor *bracketColor;
@property(nonatomic, strong) NSColor *bracketEdgeColor;
// Closing brackets and quotes this view typed for the learner, by offset: only these are typed over.
@property(nonatomic, strong) NSMutableIndexSet *closers;
@property(nonatomic, strong) NSTextFinder *finder;
@property(nonatomic, strong) MintLineRuler *ruler;
@end

// The gutter of a code view: one number per line, the caret's line marked.
@interface MintLineRuler : NSRulerView
@property(nonatomic, weak) MintTextView *text;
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

// The brackets and quotes CodeMirror's `closeBrackets` and `bracketMatching` take.
static BOOL is_opener(unichar c) { return c == '(' || c == '[' || c == '{'; }
static BOOL is_closer(unichar c) { return c == ')' || c == ']' || c == '}'; }
static BOOL is_quote(unichar c) { return c == '\'' || c == '"'; }

// A bracket opens a pair only before one of these, a space or the end of the line.
static BOOL closes_before(unichar c) { return is_closer(c) || c == ':' || c == ';' || c == '>'; }

static BOOL is_word(unichar c) {
    return c == '_' || (c != 0 && [NSCharacterSet.alphanumericCharacterSet characterIsMember:c]);
}

// The closer of a bracket or quote; 0 for any other character.
static unichar closer_of(unichar open) {
    switch (open) {
    case '(': return ')';
    case '[': return ']';
    case '{': return '}';
    case '\'':
    case '"': return open;
    default: return 0;
    }
}

@implementation MintTextView

// A new event wakes the window loop, which reads the events on its next turn: not every change
// comes with input that would wake it (a drop, an autocorrection, a menu command).
- (void)setEvents:(uint32_t)events {
    if (events & ~_events) mint_wake_poke();
    _events = events;
}

- (BOOL)isCode { return (self.flags & FLAG_CODE) != 0; }

- (unichar)charAt:(NSInteger)i {
    NSString *s = self.string;
    return i >= 0 && (NSUInteger)i < s.length ? [s characterAtIndex:(NSUInteger)i] : 0;
}

// Every edit, typed or not, keeps the typed closers on the characters they were.
- (BOOL)shouldChangeTextInRange:(NSRange)range replacementString:(NSString *)text {
    if (![super shouldChangeTextInRange:range replacementString:text]) return NO;
    if (text) {
        [self.finder noteClientStringWillChange];
        [self.closers removeIndexesInRange:range];
        [self.closers shiftIndexesStartingAtIndex:NSMaxRange(range) by:(NSInteger)text.length - (NSInteger)range.length];
    }
    return YES;
}

// --- Brackets and quotes ------------------------------------------------------------------------

// Puts `open` and its closer around the selection, keeping the selection inside them.
- (void)wrapSelectionIn:(unichar)open {
    NSRange sel = self.selectedRange;
    unichar close = closer_of(open);
    NSString *inner = [self.string substringWithRange:sel];
    [self replace:sel with:[NSString stringWithFormat:@"%C%@%C", open, inner, close]];
    self.selectedRange = NSMakeRange(sel.location + 1, sel.length);
}

// Types `open` and its closer with the caret between them, remembering the closer as typed.
- (void)insertPair:(unichar)open {
    NSUInteger at = self.selectedRange.location;
    [self replace:self.selectedRange with:[NSString stringWithFormat:@"%C%C", open, closer_of(open)]];
    self.selectedRange = NSMakeRange(at + 1, 0);
    [self.closers addIndex:at + 1];
}

// Steps over the closer at the caret that this view typed. NO when there is none.
- (BOOL)typeOver:(unichar)c {
    NSRange sel = self.selectedRange;
    if (sel.length > 0 || [self charAt:(NSInteger)sel.location] != c || ![self.closers containsIndex:sel.location]) return NO;
    [self.closers removeIndex:sel.location];
    self.selectedRange = NSMakeRange(sel.location + 1, 0);
    return YES;
}

// Whether the caret sits inside a string `quote` opened earlier on its line: an odd count of
// unescaped quotes before it. A stand-in for CodeMirror's syntax tree.
- (BOOL)insideString:(unichar)quote {
    NSString *s = self.string;
    NSUInteger at = self.selectedRange.location;
    NSUInteger i = [s lineRangeForRange:NSMakeRange(at, 0)].location;
    BOOL inside = NO;
    for (; i < at; i++) {
        unichar c = [s characterAtIndex:i];
        if (c == '\\') i++;
        else if (c == quote) inside = !inside;
    }
    return inside;
}

// CodeMirror's `closeBrackets` for one typed character `c`. YES when it handled the typing.
- (BOOL)closeBracketsFor:(unichar)c {
    NSRange sel = self.selectedRange;
    unichar next = [self charAt:(NSInteger)sel.location];
    BOOL open_here = next == 0 || [NSCharacterSet.whitespaceAndNewlineCharacterSet characterIsMember:next] || closes_before(next);
    if (is_opener(c)) {
        if (sel.length > 0) {
            [self wrapSelectionIn:c];
            return YES;
        }
        if (!open_here) return NO;
        [self insertPair:c];
        return YES;
    }
    if (is_closer(c)) return [self typeOver:c];
    if (!is_quote(c)) return NO;
    if (sel.length > 0) {
        [self wrapSelectionIn:c];
        return YES;
    }
    if (next == c) return [self typeOver:c];
    // A quote after a word is an apostrophe or a string prefix's end, not a string's start.
    if (is_word(next) || is_word([self charAt:(NSInteger)sel.location - 1]) || [self insideString:c]) return NO;
    [self insertPair:c];
    return YES;
}

- (void)insertText:(id)string replacementRange:(NSRange)replacement {
    NSString *s = [string isKindOfClass:NSAttributedString.class] ? ((NSAttributedString *)string).string : string;
    // One character typed, as a key gives it; a paste or an input method's text goes in as it is.
    BOOL typed = self.isCode && self.editable && !self.hasMarkedText && replacement.location == NSNotFound && s.length == 1;
    if (typed && [self closeBracketsFor:[s characterAtIndex:0]]) return;
    [super insertText:string replacementRange:replacement];
}

// Backspace between a pair takes both, as CodeMirror's `deleteBracketPair`.
- (void)deleteBackward:(id)sender {
    NSRange sel = self.selectedRange;
    if (self.isCode && self.editable && !self.hasMarkedText && sel.length == 0 && sel.location > 0) {
        unichar before = [self charAt:(NSInteger)sel.location - 1];
        unichar after = [self charAt:(NSInteger)sel.location];
        if (closer_of(before) != 0 && closer_of(before) == after) {
            [self replace:NSMakeRange(sel.location - 1, 2) with:@""];
            return;
        }
    }
    [super deleteBackward:sender];
}

// The bracket at the caret and its match, as CodeMirror's `bracketMatching` finds them: the
// character before the caret first, then the one after. NO when neither is a bracket. `end` is
// NSNotFound when the scan found no partner; `matched` is NO for a partner of the wrong kind.
- (BOOL)bracketAt:(NSUInteger *)start match:(NSUInteger *)end matched:(BOOL *)matched {
    NSRange sel = self.selectedRange;
    if (sel.length > 0) return NO;
    NSUInteger at = sel.location;
    // (offset of the bracket, direction): before the caret a closer looks back, an opener forward;
    // after it the same.
    NSInteger tries[4][2] = {{(NSInteger)at - 1, -1}, {(NSInteger)at - 1, 1}, {(NSInteger)at, 1}, {(NSInteger)at, -1}};
    NSString *s = self.string;
    for (int t = 0; t < 4; t++) {
        NSInteger pos = tries[t][0], dir = tries[t][1];
        unichar c = [self charAt:pos];
        if (!(dir > 0 ? is_opener(c) : is_closer(c))) continue;
        *start = (NSUInteger)pos;
        *end = NSNotFound;
        *matched = NO;
        NSInteger depth = 0;
        NSUInteger scanned = 0;
        for (NSInteger i = pos; i >= 0 && (NSUInteger)i < s.length && scanned <= BRACKET_SCAN; i += dir, scanned++) {
            unichar d = [s characterAtIndex:(NSUInteger)i];
            BOOL o = is_opener(d);
            if (!o && !is_closer(d)) continue;
            if (o == (dir > 0)) {
                depth++;
            } else if (depth == 1) {
                *end = (NSUInteger)i;
                *matched = dir > 0 ? closer_of(c) == d : closer_of(d) == c;
                return YES;
            } else {
                depth--;
            }
        }
        return YES;
    }
    return NO;
}

// --- Lines: the gutter and the caret's line -------------------------------------------------

// Calls `each` with the number (from 1) of every line that meets `within`, the rect of its first
// line fragment and that fragment's baseline, in the view's coordinates.
- (void)eachLineIn:(NSRect)within do:(void (^)(NSUInteger number, NSRect line, CGFloat baseline))each {
    NSLayoutManager *lm = self.layoutManager;
    NSTextContainer *tc = self.textContainer;
    NSString *s = self.string;
    NSPoint o = self.textContainerOrigin;
    [lm ensureLayoutForTextContainer:tc];
    NSUInteger number = 1;
    NSUInteger at = 0;
    CGFloat last_base = -1;
    if (s.length > 0) {
        NSRange glyphs = [lm glyphRangeForBoundingRect:NSOffsetRect(within, -o.x, -o.y) inTextContainer:tc];
        NSRange chars = [lm characterRangeForGlyphRange:glyphs actualGlyphRange:NULL];
        at = [s lineRangeForRange:NSMakeRange(MIN(chars.location, s.length - 1), 0)].location;
        for (NSUInteger i = 0; i < at; i++) {
            if ([s characterAtIndex:i] == '\n') number++;
        }
        while (at < s.length && at <= NSMaxRange(chars)) {
            NSUInteger glyph = [lm glyphIndexForCharacterAtIndex:at];
            NSRect frag = [lm lineFragmentRectForGlyphAtIndex:glyph effectiveRange:NULL];
            last_base = [lm locationForGlyphAtIndex:glyph].y;
            each(number, NSOffsetRect(frag, o.x, o.y), last_base);
            NSUInteger next = NSMaxRange([s lineRangeForRange:NSMakeRange(at, 0)]);
            if (next <= at) break;
            at = next;
            number++;
        }
    }
    // The empty last line, after a final newline or in empty text, is the extra line fragment.
    NSRect extra = lm.extraLineFragmentRect;
    if (at >= s.length && !NSIsEmptyRect(extra)) {
        NSRect line = NSOffsetRect(extra, o.x, o.y);
        if (NSIntersectsRect(line, within) || NSIsEmptyRect(within)) {
            CGFloat base = last_base >= 0 ? last_base : extra.size.height + self.font.descender;
            each(number, line, base);
        }
    }
}

// How many lines the text has.
- (NSUInteger)lineCount {
    NSString *s = self.string;
    NSUInteger n = 1;
    for (NSUInteger i = 0; i < s.length; i++) {
        if ([s characterAtIndex:i] == '\n') n++;
    }
    return n;
}

// The line (from 1) of the caret's moving end, as CodeMirror's `highlightActiveLine` takes it.
- (NSUInteger)activeLine {
    NSString *s = self.string;
    NSUInteger head = MIN(NSMaxRange(self.selectedRange), s.length);
    NSUInteger n = 1;
    for (NSUInteger i = 0; i < head; i++) {
        if ([s characterAtIndex:i] == '\n') n++;
    }
    return n;
}

// The caret's line across the view's width, every wrapped row of it, in the view's coordinates.
- (NSRect)activeLineRect {
    NSLayoutManager *lm = self.layoutManager;
    NSString *s = self.string;
    NSPoint o = self.textContainerOrigin;
    NSUInteger head = MIN(NSMaxRange(self.selectedRange), s.length);
    NSRect r;
    NSRange line = [s lineRangeForRange:NSMakeRange(head, 0)];
    BOOL on_extra = head == s.length && (s.length == 0 || [s characterAtIndex:s.length - 1] == '\n');
    if (on_extra) {
        r = lm.extraLineFragmentRect;
    } else {
        NSRange glyphs = [lm glyphRangeForCharacterRange:line actualCharacterRange:NULL];
        NSRect first = [lm lineFragmentRectForGlyphAtIndex:glyphs.location effectiveRange:NULL];
        NSRect last = [lm lineFragmentRectForGlyphAtIndex:NSMaxRange(glyphs) > 0 ? NSMaxRange(glyphs) - 1 : 0 effectiveRange:NULL];
        r = NSUnionRect(first, last);
    }
    return NSMakeRect(0, r.origin.y + o.y, self.bounds.size.width, r.size.height);
}

// The rect of the character at `at`, in the view's coordinates.
- (NSRect)charRect:(NSUInteger)at {
    NSLayoutManager *lm = self.layoutManager;
    NSRange glyphs = [lm glyphRangeForCharacterRange:NSMakeRange(at, 1) actualCharacterRange:NULL];
    NSRect r = [lm boundingRectForGlyphRange:glyphs inTextContainer:self.textContainer];
    NSPoint o = self.textContainerOrigin;
    return NSOffsetRect(r, o.x, o.y);
}

- (BOOL)isFocused {
    return self.window && self.window.firstResponder == self;
}

// The gutter's width for this many lines: the widest number, padded, as CodeMirror sizes it.
- (CGFloat)gutterWidth {
    NSUInteger digits = 1;
    for (NSUInteger n = self.lineCount; n >= 10; n /= 10) digits++;
    CGFloat digit = [@"9" sizeWithAttributes:@{ NSFontAttributeName : self.font }].width;
    return MAX(GUTTER_MIN, ceil(GUTTER_PAD_LEFT + GUTTER_PAD_RIGHT + digits * digit));
}

// Under the text: the caret's line, and the brackets at the caret while the view has the keyboard.
- (void)drawViewBackgroundInRect:(NSRect)rect {
    [super drawViewBackgroundInRect:rect];
    if (!self.isCode) return;
    if (self.activeLineColor) {
        [self.activeLineColor setFill];
        NSRectFillUsingOperation(NSIntersectionRect(self.activeLineRect, rect), NSCompositingOperationSourceOver);
    }
    NSUInteger start, end;
    BOOL matched;
    if (!self.isFocused || ![self bracketAt:&start match:&end matched:&matched]) return;
    // CodeMirror's `.cm-nonmatchingBracket`, which mint's theme leaves as it is.
    NSColor *fill = matched ? self.bracketColor : [NSColor colorWithSRGBRed:0xbb / 255.0 green:0x55 / 255.0 blue:0x55 / 255.0 alpha:0x44 / 255.0];
    for (NSNumber *at in end == NSNotFound ? @[ @(start) ] : @[ @(start), @(end) ]) {
        NSRect r = [self charRect:at.unsignedIntegerValue];
        [fill setFill];
        NSRectFillUsingOperation(r, NSCompositingOperationSourceOver);
        if (matched && self.bracketEdgeColor) {
            [self.bracketEdgeColor setStroke];
            NSBezierPath *edge = [NSBezierPath bezierPathWithRect:NSInsetRect(r, 0.5, 0.5)];
            edge.lineWidth = 1.0;
            [edge stroke];
        }
    }
}

// The caret moved or the text changed: the caret's line, the brackets and the gutter follow.
- (void)refreshCodeMarks {
    if (!self.isCode) return;
    [self setNeedsDisplay:YES];
    if (self.ruler) {
        CGFloat w = self.gutterWidth;
        if (fabs(self.ruler.ruleThickness - w) > 0.1) self.ruler.ruleThickness = w;
        [self.ruler setNeedsDisplay:YES];
    }
}

// --- Find ----------------------------------------------------------------------------------------

// Runs one of the find bar's actions. NO when this view has no find bar.
- (BOOL)find:(NSTextFinderAction)action {
    if (!self.finder) return NO;
    [self.finder performAction:action];
    if (action == NSTextFinderActionHideFindInterface) [self.window makeFirstResponder:self];
    return YES;
}

- (BOOL)findBarShown {
    NSScrollView *sv = self.enclosingScrollView;
    return self.finder && sv.findBarVisible;
}

// Cmd+F opens the find bar, Cmd+G and Shift+Cmd+G go to the next and previous match.
- (BOOL)findKey:(NSEvent *)event {
    NSEventModifierFlags mods = event.modifierFlags;
    if ((mods & NSEventModifierFlagCommand) == 0 || (mods & (NSEventModifierFlagControl | NSEventModifierFlagOption)) != 0) return NO;
    BOOL shift = (mods & NSEventModifierFlagShift) != 0;
    NSString *ch = event.charactersIgnoringModifiers.lowercaseString;
    BOOL f = [ch isEqualToString:@"f"] || (ch.length == 0 && event.keyCode == KEY_F);
    BOOL g = [ch isEqualToString:@"g"] || (ch.length == 0 && event.keyCode == KEY_G);
    if (f && !shift) return [self find:NSTextFinderActionShowFindInterface];
    if (g) return [self find:shift ? NSTextFinderActionPreviousMatch : NSTextFinderActionNextMatch];
    return NO;
}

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
    if ([self findKey:event]) return;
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
            NSRange sel = self.selectedRange;
            NSString *indent = line_indent(self.string, sel.location);
            unichar before = [self charAt:(NSInteger)sel.location - 1];
            // Between a bracket pair the closer gets a line of its own and the caret an indented
            // line between them, as CodeMirror's `insertNewlineAndIndent`.
            if (sel.length == 0 && is_opener(before) && closer_of(before) == [self charAt:(NSInteger)sel.location]) {
                NSUInteger step = self.indent == 0 ? 4 : self.indent;
                NSString *inner = [indent stringByPaddingToLength:indent.length + step withString:@" " startingAtIndex:0];
                [self replace:sel with:[NSString stringWithFormat:@"\n%@\n%@", inner, indent]];
                self.selectedRange = NSMakeRange(sel.location + 1 + inner.length, 0);
                return;
            }
            [self replace:sel with:[@"\n" stringByAppendingString:indent]];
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
        // An open find bar closes first; the owner's Escape is the next one.
        if (self.findBarShown) {
            [self find:NSTextFinderActionHideFindInterface];
            return;
        }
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

@implementation MintLineRuler

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return NO; }

// No background of its own: the editor's box behind it is the gutter's colour, as in CodeMirror.
- (void)drawRect:(NSRect)rect {
    [self drawHashMarksAndLabelsInRect:rect];
}

- (void)drawHashMarksAndLabelsInRect:(NSRect)rect {
    MintTextView *tv = self.text;
    if (!tv || !tv.font) return;
    CGFloat width = self.ruleThickness;
    if (tv.activeLineColor) {
        NSRect line = [self convertRect:tv.activeLineRect fromView:tv];
        [tv.activeLineColor setFill];
        NSRectFillUsingOperation(NSIntersectionRect(NSMakeRect(0, line.origin.y, width, line.size.height), rect), NSCompositingOperationSourceOver);
    }
    NSDictionary *attrs = @{ NSFontAttributeName : tv.font, NSForegroundColorAttributeName : tv.gutterColor ?: NSColor.secondaryLabelColor };
    NSRect within = [tv convertRect:rect fromView:self];
    within.origin.x = 0;
    within.size.width = MAX(tv.bounds.size.width, 1);
    [tv eachLineIn:within do:^(NSUInteger number, NSRect line, CGFloat baseline) {
        NSString *label = [NSString stringWithFormat:@"%lu", (unsigned long)number];
        NSSize size = [label sizeWithAttributes:attrs];
        NSPoint top = [self convertPoint:NSMakePoint(0, line.origin.y + baseline - tv.font.ascender) fromView:tv];
        [label drawAtPoint:NSMakePoint(width - GUTTER_PAD_RIGHT - size.width, top.y) withAttributes:attrs];
    }];
}

@end

@implementation MintTextDelegate

- (void)textDidChange:(NSNotification *)note {
    MintTextView *tv = note.object;
    tv.events |= EV_CHANGED;
    [tv refreshCodeMarks];
}

// Typed closers are forgotten once the caret leaves their line, as CodeMirror forgets them.
- (void)textViewDidChangeSelection:(NSNotification *)note {
    MintTextView *tv = note.object;
    NSUInteger line = [tv.string lineRangeForRange:NSMakeRange(MIN(tv.selectedRange.location, tv.string.length), 0)].location;
    if (line > 0) [tv.closers removeIndexesInRange:NSMakeRange(0, line)];
    [tv refreshCodeMarks];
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

// The font in file `path`, read once; NULL when it is not a file Core Text can read (a family name
// such as the system's). Made from the file, not looked up by name: the bundled weights of a family
// are instances of one variable font and share a PostScript name.
static CGFontRef text_font_file(NSString *path) {
    static NSMutableDictionary<NSString *, id> *fonts;
    if (!fonts) fonts = [NSMutableDictionary dictionary];
    if (path.length == 0) return NULL;
    id known = fonts[path];
    if (known) return known == NSNull.null ? NULL : (__bridge CGFontRef)known;
    CGFontRef font = NULL;
    CGDataProviderRef data = CGDataProviderCreateWithFilename(path.fileSystemRepresentation);
    if (data) {
        font = CGFontCreateWithDataProvider(data);
        CGDataProviderRelease(data);
    }
    fonts[path] = font ? (__bridge_transfer id)font : NSNull.null;
    return font;
}

// The font a view draws in: the file Settings picked, else the system's face.
static NSFont *text_font(NSString *spec, CGFloat size, BOOL code) {
    CGFontRef file = text_font_file(spec);
    NSFont *f = file ? (__bridge_transfer NSFont *)CTFontCreateWithGraphicsFont(file, size, NULL, NULL) : nil;
    if (f) return f;
    return code ? [NSFont monospacedSystemFontOfSize:size weight:NSFontWeightRegular] : [NSFont systemFontOfSize:size];
}

// Gives a code view its gutter and find bar, or takes them from a view that is prose now.
static void code_chrome(MintTextView *tv, BOOL code) {
    NSScrollView *sv = tv.enclosingScrollView;
    if (code && !tv.ruler) {
        tv.ruler = [[MintLineRuler alloc] initWithScrollView:sv orientation:NSVerticalRuler];
        tv.ruler.text = tv;
        tv.ruler.clientView = tv;
        tv.ruler.reservedThicknessForMarkers = 0;
        tv.ruler.reservedThicknessForAccessoryView = 0;
        tv.ruler.ruleThickness = GUTTER_MIN;
        sv.verticalRulerView = tv.ruler;
    }
    if (code && !tv.finder) {
        NSTextFinder *finder = [[NSTextFinder alloc] init];
        finder.client = (id<NSTextFinderClient>)tv;
        finder.findBarContainer = sv;
        finder.incrementalSearchingEnabled = YES;
        // Matches are marked in place, as CodeMirror's search does; the code is not dimmed.
        finder.incrementalSearchingShouldDimContentView = NO;
        tv.finder = finder;
    }
    if (!code && tv.finder) {
        [tv.finder performAction:NSTextFinderActionHideFindInterface];
        tv.finder.client = nil;
        tv.finder.findBarContainer = nil;
        tv.finder = nil;
    }
    sv.hasVerticalRuler = code;
    sv.rulersVisible = code;
}

// Makes or updates the text view in `slot`. `colors` holds the `COLOR_*` colours as RGBA floats.
// `inset_x`/`inset_y` pad the text inside the view. `font` is the font file to draw in; empty, or
// a name that is not a file, draws in the system's face.
// 1 made, 0 updated, -1 no window has `handle`, -2 too few colours.
int32_t mint_text_mount(uint64_t handle, uint32_t slot, uint32_t flags, float font_size, uint32_t indent, float inset_x, float inset_y, const float *colors, size_t ncolors, const uint8_t *font_spec, size_t nfont) {
    @autoreleasepool {
        if (ncolors < COLOR_COUNT * 4) return -2;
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
            tv.closers = [NSMutableIndexSet indexSet];
            sv.documentView = tv;
            [content addSubview:sv];
            made = 1;
        }
        BOOL code = (flags & FLAG_CODE) != 0;
        BOOL kind_changed = made == 0 && tv.isCode != code;
        tv.flags = flags;
        tv.indent = indent;
        tv.editable = (flags & FLAG_READ_ONLY) == 0;
        tv.selectable = YES;
        NSString *spec = string_of(font_spec, nfont);
        NSFont *font = tv.font;
        if (!font || ![tv.fontSpec isEqualToString:spec] || tv.fontSize != font_size || kind_changed) {
            font = text_font(spec, font_size, code);
            tv.fontSpec = spec;
            tv.fontSize = font_size;
        }
        NSMutableParagraphStyle *para = [[NSMutableParagraphStyle alloc] init];
        // Code lines are mint's 1.55 of the size, whatever the face's own line height.
        if (code) para.lineHeightMultiple = 1.55 * font_size / [tv.layoutManager defaultLineHeightForFont:font];
        NSColor *text = color_of(colors + 4 * COLOR_TEXT);
        tv.font = font;
        tv.textColor = text;
        tv.insertionPointColor = color_of(colors + 4 * COLOR_CARET);
        tv.selectedTextAttributes = @{ NSBackgroundColorAttributeName : color_of(colors + 4 * COLOR_SELECTION) };
        tv.gutterColor = color_of(colors + 4 * COLOR_GUTTER);
        tv.activeLineColor = color_of(colors + 4 * COLOR_ACTIVE_LINE);
        tv.bracketColor = color_of(colors + 4 * COLOR_BRACKET);
        tv.bracketEdgeColor = color_of(colors + 4 * COLOR_BRACKET_EDGE);
        code_chrome(tv, code);
        tv.typingAttributes = @{ NSFontAttributeName : font, NSForegroundColorAttributeName : text, NSParagraphStyleAttributeName : para };
        NSRange all = NSMakeRange(0, tv.textStorage.length);
        [tv.textStorage addAttributes:tv.typingAttributes range:all];
        tv.textContainerInset = NSMakeSize(inset_x, inset_y);
        tv.textContainer.lineFragmentPadding = (flags & FLAG_FRAMELESS) ? 2.0 : 5.0;
        // Typed text stays as typed, as in the original's textareas: `print("x")` in the chat stays
        // code. Only notes (noteview_darwin.m) curl quotes, as Tiptap's Typography does there.
        tv.automaticQuoteSubstitutionEnabled = NO;
        tv.automaticDashSubstitutionEnabled = NO;
        tv.automaticTextReplacementEnabled = NO;
        tv.automaticSpellingCorrectionEnabled = NO;
        tv.continuousSpellCheckingEnabled = !code;
        tv.smartInsertDeleteEnabled = !code;
        [tv refreshCodeMarks];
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
            [tv.finder noteClientStringWillChange];
            [tv.closers removeAllIndexes];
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
        // An open find bar sits above the code, so the box grows by it.
        CGFloat bar = tv.findBarShown ? tv.enclosingScrollView.findBarView.frame.size.height : 0;
        return (float)(used.size.height + 2.0 * tv.textContainerInset.height + bar);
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

// Runs AppKit's text checking over the whole view now, as it runs on its own once typing pauses:
// the automatic substitutions the view has on (quotes, dashes, replacements) are applied here.
// 1 done, -1 no view.
int32_t mint_text_check(uint64_t handle, uint32_t slot) {
    @autoreleasepool {
        MintTextView *tv = view_in(handle, slot);
        if (!tv) return -1;
        [tv checkTextInDocument:nil];
        return 1;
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
        NSString *chars = key == KEY_RETURN || key == KEY_ENTER ? @"\r" : key == KEY_TAB ? @"\t" : key == KEY_ESCAPE ? @"\x1b" : key == KEY_DELETE ? @"\x7f" : key == KEY_F ? @"f" : key == KEY_G ? @"g" : @"";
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

// The caret and selection, UTF-16 offsets. 1 read, -1 no view.
int32_t mint_text_selection(uint64_t handle, uint32_t slot, uint64_t *start, uint64_t *len) {
    MintTextView *tv = view_in(handle, slot);
    if (!tv) return -1;
    *start = tv.selectedRange.location;
    *len = tv.selectedRange.length;
    return 1;
}

// The bracket at the caret and its partner, as the view marks them: `out` gets the bracket's
// offset and the partner's (UINT64_MAX for none). 1 matched, 2 not matched, 0 no bracket at the
// caret, -1 no view or `out` too small.
int32_t mint_text_brackets(uint64_t handle, uint32_t slot, uint64_t *out, size_t cap) {
    MintTextView *tv = view_in(handle, slot);
    if (!tv || cap < 2) return -1;
    NSUInteger start, end;
    BOOL matched;
    if (![tv bracketAt:&start match:&end matched:&matched]) return 0;
    out[0] = start;
    out[1] = end == NSNotFound ? UINT64_MAX : end;
    return matched ? 1 : 2;
}

// The gutter as it draws: `out` gets how many line numbers it shows for the whole text, the
// highlighted line's number, and its width in points. 1 read, 0 the view has no gutter (prose),
// -1 no view or `out` too small.
int32_t mint_text_gutter(uint64_t handle, uint32_t slot, uint64_t *out, size_t cap) {
    @autoreleasepool {
        MintTextView *tv = view_in(handle, slot);
        if (!tv || cap < 3) return -1;
        if (!tv.ruler || !tv.enclosingScrollView.rulersVisible) return 0;
        __block uint64_t shown = 0;
        __block uint64_t last = 0;
        // All of the text, not only the part the view's frame has grown to yet.
        [tv eachLineIn:NSMakeRect(0, 0, 1e7, 1e7) do:^(NSUInteger number, NSRect line, CGFloat baseline) {
            // Numbers come in order, one per line.
            if (number == last + 1) shown++;
            last = number;
        }];
        out[0] = shown;
        out[1] = tv.activeLine;
        out[2] = (uint64_t)lround(tv.ruler.ruleThickness);
        return 1;
    }
}

// Whether the find bar is open: 1 open, 0 closed or no find bar, -1 no view.
int32_t mint_text_find_shown(uint64_t handle, uint32_t slot) {
    MintTextView *tv = view_in(handle, slot);
    if (!tv) return -1;
    return tv.findBarShown ? 1 : 0;
}

// The family of the font the view draws in, UTF-8, as `mint_text_get` copies.
int32_t mint_text_font_family(uint64_t handle, uint32_t slot, uint8_t *out, size_t cap, uint64_t *len) {
    @autoreleasepool {
        MintTextView *tv = view_in(handle, slot);
        if (!tv) return -1;
        NSData *d = [(tv.font.familyName ?: @"") dataUsingEncoding:NSUTF8StringEncoding];
        *len = d.length;
        if (d.length > cap) return 0;
        if (d.length > 0) memcpy(out, d.bytes, d.length);
        return 1;
    }
}

// Draws the view into a PNG at `path`, gutter included, for the tests to look at. 1 written.
int32_t mint_text_snapshot(uint64_t handle, uint32_t slot, const uint8_t *path, size_t n) {
    @autoreleasepool {
        MintTextView *tv = view_in(handle, slot);
        if (!tv) return -1;
        NSView *v = tv.enclosingScrollView;
        NSBitmapImageRep *rep = [v bitmapImageRepForCachingDisplayInRect:v.bounds];
        if (!rep) return 0;
        [v cacheDisplayInRect:v.bounds toBitmapImageRep:rep];
        NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        return [png writeToFile:string_of(path, n) atomically:YES] ? 1 : 0;
    }
}
