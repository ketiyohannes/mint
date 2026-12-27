// Multi-line text boxes and code editors: an NSTextView in a slot of the view host (host_darwin.h).
//
// AppKit gives the typing itself: IME, undo, selection, spell check, services. Blood stays in
// charge of what the text means. `ui/text_box.blood` mounts a view per slot, reads its text, puts
// an owner's text in, colours code, and polls the keys an owner listens for (Enter, Cmd+Enter,
// Escape, Up at the start; Up, Down and Tab while a list is open). Everything here runs on the main thread, from the window loop.
//
// A code view also does what the original's CodeMirror `basicSetup` does: line numbers in a gutter,
// the caret's line highlighted, the bracket at the caret and its match marked, brackets and quotes
// closed as they are typed (and typed over), a find bar on Cmd+F, other matches of the selection
// marked, code folding (a fold gutter, Cmd+Alt+[ and ]), and a completion list with snippets.
// Where folds are and what to complete come from Blood (`mint_text_code_info`).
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
    KEY_SPACE = 49,
    KEY_LEFT_BRACKET = 33,
    KEY_RIGHT_BRACKET = 30,
    KEY_I = 34,
    KEY_GRAVE = 50,
    KEY_PAGE_UP = 116,
    KEY_PAGE_DOWN = 121,
    KEY_LEFT = 123,
    KEY_RIGHT = 124,
};

// What `mint_text_code_info` says about the language.
enum {
    // Completed from a grammar: quiet in strings and comments, after a dot, and on a name being defined.
    INFO_GRAMMAR = 1,
    // `$` is part of a name.
    INFO_DOLLAR = 2,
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
    COLOR_SELECTION_MATCH,
    COLOR_FOLD_FILL,
    COLOR_FOLD_TEXT,
    COLOR_FOLD_EDGE,
    COLOR_POPUP,
    COLOR_POPUP_EDGE,
    COLOR_POPUP_PICK,
    COLOR_POPUP_PICK_TEXT,
    COLOR_POPUP_SHADOW,
    COLOR_SNIPPET_FIELD,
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
// The fold gutter after the line numbers, one marker wide. Keep in step with `CODE_FOLD_GUTTER` in
// ui/text_box.blood.
static const CGFloat FOLD_GUTTER = 10.0;
// The fold markers and the placeholder of folded code, as CodeMirror's `foldGutter` draws them.
static NSString *const FOLD_OPEN = @"\u2304";
static NSString *const FOLD_CLOSED = @"\u203a";
static NSString *const FOLD_PLACEHOLDER = @"\u2026";
// CodeMirror's `highlightSelectionMatches`: selections this long at most, and no marks past this many.
static const NSUInteger MATCH_MAX_LENGTH = 200;
static const NSUInteger MATCH_MAX_COUNT = 100;

@class MintLineRuler;
@class MintCompletionView;

// One entry of the completion list as it shows: the completion, its score, and the characters of
// its label that matched what was typed.
@interface MintOption : NSObject
@property(nonatomic, copy) NSString *label;
@property(nonatomic, copy) NSString *kind;
@property(nonatomic, copy) NSString *detail;
@property(nonatomic, copy) NSString *apply;
@property(nonatomic) NSInteger score;
@property(nonatomic, strong) NSArray<NSValue *> *matched;
@end

@implementation MintOption
@end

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
@property(nonatomic, strong) NSColor *matchColor;
@property(nonatomic, strong) NSColor *foldFill;
@property(nonatomic, strong) NSColor *foldText;
@property(nonatomic, strong) NSColor *foldEdge;
@property(nonatomic, strong) NSColor *popupFill;
@property(nonatomic, strong) NSColor *popupEdge;
@property(nonatomic, strong) NSColor *popupPick;
@property(nonatomic, strong) NSColor *popupPickText;
@property(nonatomic, strong) NSColor *popupShadow;
@property(nonatomic, strong) NSColor *snippetColor;
// Ranges a fold marker folds (one per line at most), and the ones folded now. A folded range
// hides its characters; its first shows as the placeholder.
@property(nonatomic, strong) NSMutableArray<NSValue *> *foldable;
@property(nonatomic, strong) NSMutableArray<NSValue *> *folded;
// Strings and comments, where completion stays closed in a language completed from its grammar.
@property(nonatomic, strong) NSMutableArray<NSValue *> *quiet;
// What completion offers: label, kind, detail, snippet.
@property(nonatomic, strong) NSArray<NSArray<NSString *> *> *completionItems;
@property(nonatomic, strong) NSSet<NSString *> *definitionWords;
@property(nonatomic) uint32_t infoFlags;
// Set while a key is handled: a caret that lands in folded code steps over it instead of opening it.
@property(nonatomic) BOOL navigating;
// Set while the view types or moves the caret for completion: the list stays open through it.
@property(nonatomic) BOOL completing;
@property(nonatomic, strong) MintCompletionView *completionView;
@property(nonatomic) NSUInteger completionFrom;
@property(nonatomic) BOOL completionExplicit;
@property(nonatomic, strong) NSArray<MintOption *> *options;
@property(nonatomic) NSInteger selectedOption;
// A snippet's fields while it is being filled in: (field number, range) pairs, and the field at the caret.
@property(nonatomic, strong) NSMutableArray<NSArray *> *snippetFields;
@property(nonatomic) NSInteger snippetActive;
// What the last fold toggle did: 1 folded, 2 unfolded, 0 nothing to fold. For the tests.
@property(nonatomic) int32_t lastToggle;
@property(nonatomic) BOOL foldsMoved;
@end

// The completion list under the caret: CodeMirror's `.cm-tooltip-autocomplete`.
@interface MintCompletionView : NSView
@property(nonatomic, weak) MintTextView *text;
// The first row shown, when there are more than fit.
@property(nonatomic) NSInteger top;
- (CGFloat)rowHeight;
- (NSInteger)rowsShown;
@end

// The gutter of a code view: one number per line, the caret's line marked.
@interface MintLineRuler : NSRulerView
@property(nonatomic, weak) MintTextView *text;
@end

@interface MintTextDelegate : NSObject <NSTextViewDelegate, NSLayoutManagerDelegate>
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

// Where `p` goes when `range` is replaced by `length` characters, as CodeMirror's `mapPos`:
// a position the edit removed goes to its start (`assoc` < 0) or end; an insertion at `p` goes
// after `p` when `assoc` > 0.
static NSUInteger map_pos(NSUInteger p, NSRange range, NSUInteger length, int assoc) {
    if (p < range.location) return p;
    if (p > NSMaxRange(range)) return p - range.length + length;
    if (range.length == 0) return assoc > 0 ? p + length : p;
    if (p == range.location) return p;
    if (p == NSMaxRange(range)) return range.location + length;
    return assoc < 0 ? range.location : range.location + length;
}

// Maps ranges through an edit; a range the edit collapses is dropped. `start`/`end` are the
// associations of each end. YES when a range was dropped or moved.
static BOOL map_ranges(NSMutableArray<NSValue *> *ranges, NSRange edit, NSUInteger length, int start, int end) {
    BOOL changed = NO;
    for (NSInteger i = (NSInteger)ranges.count - 1; i >= 0; i--) {
        NSRange r = ranges[(NSUInteger)i].rangeValue;
        NSUInteger a = map_pos(r.location, edit, length, start), b = map_pos(NSMaxRange(r), edit, length, end);
        if (a >= b) {
            [ranges removeObjectAtIndex:(NSUInteger)i];
            changed = YES;
        } else if (a != r.location || b != NSMaxRange(r)) {
            ranges[(NSUInteger)i] = [NSValue valueWithRange:NSMakeRange(a, b - a)];
            changed = YES;
        }
    }
    return changed;
}

// --- CodeMirror's FuzzyMatcher -------------------------------------------------------------------

enum { PENALTY_GAP = -1100, PENALTY_NOT_START = -700, PENALTY_CASE_FOLD = -200, PENALTY_BY_WORD = -100, PENALTY_NOT_FULL = -100 };

static unichar fold_case(unichar c) {
    NSString *one = [NSString stringWithCharacters:&c length:1];
    NSString *upper = one.uppercaseString;
    NSString *other = [upper isEqualToString:one] ? one.lowercaseString : upper;
    return other.length == 1 ? [other characterAtIndex:0] : c;
}

// 0 not a word character, 1 upper case, 2 lower case or a digit.
static int char_type(unichar c) {
    if (c < 0xff) return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') ? 2 : (c >= 'A' && c <= 'Z') ? 1 : 0;
    unichar l = [[NSString stringWithCharacters:&c length:1].lowercaseString characterAtIndex:0];
    unichar u = [[NSString stringWithCharacters:&c length:1].uppercaseString characterAtIndex:0];
    return c != l ? 1 : c != u ? 2 : 0;
}

static NSArray<NSValue *> *spans_of(const NSUInteger *positions, NSUInteger n) {
    NSMutableArray<NSValue *> *out = [NSMutableArray array];
    for (NSUInteger i = 0; i < n; i++) {
        NSRange last = out.count ? out.lastObject.rangeValue : NSMakeRange(NSNotFound, 0);
        if (out.count && NSMaxRange(last) == positions[i]) out[out.count - 1] = [NSValue valueWithRange:NSMakeRange(last.location, last.length + 1)];
        else [out addObject:[NSValue valueWithRange:NSMakeRange(positions[i], 1)]];
    }
    return out;
}

// How well `word` matches `pattern`, as CodeMirror ranks completions: NO for no match, else the
// score (more negative is worse) and the matched spans of `word`.
static BOOL fuzzy_match(NSString *pattern, NSString *word, NSInteger *score, NSArray<NSValue *> **matched) {
    NSUInteger len = pattern.length, wl = word.length;
    if (len == 0) {
        *score = PENALTY_NOT_FULL;
        *matched = @[];
        return YES;
    }
    if (wl < len) return NO;
    unichar chars[len], folded[len];
    for (NSUInteger i = 0; i < len; i++) {
        chars[i] = [pattern characterAtIndex:i];
        folded[i] = fold_case(chars[i]);
    }
    if (len == 1) {
        unichar first = [word characterAtIndex:0];
        NSInteger s = wl == 1 ? 0 : PENALTY_NOT_FULL;
        if (first == chars[0]) {
        } else if (first == folded[0]) {
            s += PENALTY_CASE_FOLD;
        } else {
            return NO;
        }
        *score = s;
        *matched = @[ [NSValue valueWithRange:NSMakeRange(0, 1)] ];
        return YES;
    }
    NSRange found = [word rangeOfString:pattern];
    NSInteger direct = found.location == NSNotFound ? -1 : (NSInteger)found.location;
    if (direct == 0) {
        *score = wl == len ? 0 : PENALTY_NOT_FULL;
        *matched = @[ [NSValue valueWithRange:NSMakeRange(0, len)] ];
        return YES;
    }
    NSUInteger e = MIN(wl, 200);
    NSUInteger any[len], byWord[len];
    NSUInteger anyTo = 0;
    if (direct < 0) {
        for (NSUInteger i = 0; i < e && anyTo < len; i++) {
            unichar next = [word characterAtIndex:i];
            if (next == chars[anyTo] || next == folded[anyTo]) any[anyTo++] = i;
        }
        if (anyTo < len) return NO;
    }
    NSUInteger preciseTo = 0, byWordTo = 0, adjacentTo = 0;
    NSInteger adjacentStart = -1, adjacentEnd = -1;
    BOOL byWordFolded = NO, wordAdjacent = YES;
    BOOL hasLower = [word rangeOfCharacterFromSet:[NSCharacterSet characterSetWithRange:NSMakeRange('a', 26)]].location != NSNotFound;
    int prevType = 0;
    for (NSUInteger i = 0; i < e && byWordTo < len; i++) {
        unichar next = [word characterAtIndex:i];
        if (direct < 0) {
            if (preciseTo < len && next == chars[preciseTo]) preciseTo++;
            if (adjacentTo < len) {
                if (next == chars[adjacentTo] || next == folded[adjacentTo]) {
                    if (adjacentTo == 0) adjacentStart = (NSInteger)i;
                    adjacentEnd = (NSInteger)i + 1;
                    adjacentTo++;
                } else {
                    adjacentTo = 0;
                }
            }
        }
        int type = char_type(next);
        if (!i || (type == 1 && hasLower) || (prevType == 0 && type != 0)) {
            if (chars[byWordTo] == next || (folded[byWordTo] == next && (byWordFolded = YES))) byWord[byWordTo++] = i;
            else wordAdjacent = NO;
        }
        prevType = type;
    }
    NSInteger w = (NSInteger)wl;
    if (byWordTo == len && byWord[0] == 0 && wordAdjacent) {
        *score = PENALTY_BY_WORD + (byWordFolded ? PENALTY_CASE_FOLD : 0) - w;
        *matched = spans_of(byWord, len);
        return YES;
    }
    if (adjacentTo == len && adjacentStart == 0) {
        *score = PENALTY_CASE_FOLD - w + (adjacentEnd == w ? 0 : PENALTY_NOT_FULL);
        *matched = @[ [NSValue valueWithRange:NSMakeRange(0, (NSUInteger)adjacentEnd)] ];
        return YES;
    }
    if (direct > -1) {
        *score = PENALTY_NOT_START - w;
        *matched = @[ [NSValue valueWithRange:NSMakeRange((NSUInteger)direct, len)] ];
        return YES;
    }
    if (adjacentTo == len) {
        *score = PENALTY_CASE_FOLD + PENALTY_NOT_START - w;
        *matched = @[ [NSValue valueWithRange:NSMakeRange((NSUInteger)adjacentStart, (NSUInteger)(adjacentEnd - adjacentStart))] ];
        return YES;
    }
    if (byWordTo == len) {
        *score = PENALTY_BY_WORD + (byWordFolded ? PENALTY_CASE_FOLD : 0) + PENALTY_NOT_START + (wordAdjacent ? 0 : PENALTY_GAP) - w;
        *matched = spans_of(byWord, len);
        return YES;
    }
    if (len == 2) return NO;
    *score = (any[0] ? PENALTY_NOT_START : 0) + PENALTY_CASE_FOLD + PENALTY_GAP - w;
    *matched = spans_of(any, len);
    return YES;
}

// CodeMirror's tie-break between two entries with the same label: the one with more to it.
static NSInteger option_weight(MintOption *o) {
    return (o.apply.length ? 10 : 0) + (o.kind.length ? 1 : 0);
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
        // Folds, quiet ranges and snippet fields stay on their characters, as CodeMirror maps them.
        NSUInteger n = text.length;
        if (map_ranges(self.folded, range, n, 1, -1)) self.foldsMoved = YES;
        map_ranges(self.foldable, range, n, 1, -1);
        // Typing at the end of a string or comment goes on with it, but a line break ends it.
        map_ranges(self.quiet, range, n, 1, [text rangeOfString:@"\n"].location == NSNotFound ? 1 : -1);
        [self mapSnippet:range length:n];
        // An edit that is not typing (a paste, an undo, a reset) closes the completion list.
        if (!self.completing) [self closeCompletion];
    }
    return YES;
}

// After an edit that moved or dropped a fold, its characters are laid out again.
- (void)didChangeText {
    [super didChangeText];
    if (self.foldsMoved) {
        self.foldsMoved = NO;
        [self relayoutFolds];
    }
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
    self.completing = typed;
    if (!(typed && [self closeBracketsFor:[s characterAtIndex:0]])) [super insertText:string replacementRange:replacement];
    self.completing = NO;
    if (typed) [self completeAfterTyping:NO];
}

// Backspace between a pair takes both, as CodeMirror's `deleteBracketPair`.
- (void)deleteBackward:(id)sender {
    NSRange sel = self.selectedRange;
    BOOL open = self.completionView != nil;
    self.completing = open;
    if (self.isCode && self.editable && !self.hasMarkedText && sel.length == 0 && sel.location > 0 && closer_of([self charAt:(NSInteger)sel.location - 1]) != 0 && closer_of([self charAt:(NSInteger)sel.location - 1]) == [self charAt:(NSInteger)sel.location]) {
        [self replace:NSMakeRange(sel.location - 1, 2) with:@""];
    } else {
        [super deleteBackward:sender];
    }
    self.completing = NO;
    // An open list follows the word as it shrinks, and closes once the caret is back before it.
    if (open) [self completeAfterTyping:NO];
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

// Calls `each` with the number (from 1) and start of every line that meets `within`, the rect of
// its first line fragment and that fragment's baseline, in the view's coordinates. Lines inside
// folded code are left out, their numbers too, as CodeMirror's gutter leaves them.
- (void)eachLineIn:(NSRect)within do:(void (^)(NSUInteger number, NSUInteger start, NSRect line, CGFloat baseline))each {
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
        // An empty line's break sits lower than text does: its baseline is a line with text's.
        CGFloat text_base = -1;
        NSUInteger first_text = [s rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"\n"].invertedSet].location;
        if (first_text != NSNotFound) text_base = [lm locationForGlyphAtIndex:[lm glyphIndexForCharacterAtIndex:first_text]].y;
        while (at < s.length && at <= NSMaxRange(chars)) {
            if (![self lineHidden:at]) {
                NSUInteger glyph = [lm glyphIndexForCharacterAtIndex:at];
                NSRect frag = [lm lineFragmentRectForGlyphAtIndex:glyph effectiveRange:NULL];
                last_base = [s characterAtIndex:at] == '\n' && text_base >= 0 ? text_base : [lm locationForGlyphAtIndex:glyph].y;
                each(number, at, NSOffsetRect(frag, o.x, o.y), last_base);
            }
            NSUInteger next = NSMaxRange([s lineRangeForRange:NSMakeRange(at, 0)]);
            if (next <= at) break;
            at = next;
            number++;
        }
    }
    // The empty last line, after a final newline or in empty text, is the extra line fragment.
    NSRect extra = lm.extraLineFragmentRect;
    if (at >= s.length && !NSIsEmptyRect(extra) && ![self lineHidden:s.length]) {
        NSRect line = NSOffsetRect(extra, o.x, o.y);
        if (NSIntersectsRect(line, within) || NSIsEmptyRect(within)) {
            CGFloat base = last_base >= 0 ? last_base : extra.size.height + self.font.descender;
            each(number, s.length, line, base);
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
    return MAX(GUTTER_MIN, ceil(GUTTER_PAD_LEFT + GUTTER_PAD_RIGHT + digits * digit)) + FOLD_GUTTER;
}

// Under the text: the caret's line, and the brackets at the caret while the view has the keyboard.
- (void)drawViewBackgroundInRect:(NSRect)rect {
    [super drawViewBackgroundInRect:rect];
    if (!self.isCode) return;
    if (self.activeLineColor) {
        [self.activeLineColor setFill];
        NSRectFillUsingOperation(NSIntersectionRect(self.activeLineRect, rect), NSCompositingOperationSourceOver);
    }
    [self drawSnippetFields];
    if (self.matchColor) {
        [self.matchColor setFill];
        for (NSValue *m in self.selectionMatches) {
            for (NSValue *r in [self rectsOf:m.rangeValue]) NSRectFillUsingOperation(r.rectValue, NSCompositingOperationSourceOver);
        }
    }
    [self drawFoldPlaceholders];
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

// --- Selection matches -------------------------------------------------------------------------

// Every other place the selected text appears, as CodeMirror's `highlightSelectionMatches` marks
// them: a selection of one line and 1 to 200 characters, matches that do not overlap it, none at
// all past 100.
- (NSArray<NSValue *> *)selectionMatches {
    NSArray<NSValue *> *ranges = self.selectedRanges;
    NSRange sel = self.selectedRange;
    if (ranges.count != 1 || sel.length == 0 || sel.length > MATCH_MAX_LENGTH) return @[];
    NSString *s = self.string;
    NSString *query = [s substringWithRange:sel];
    NSMutableArray<NSValue *> *out = [NSMutableArray array];
    NSRange from = NSMakeRange(0, s.length);
    while (from.length > 0) {
        NSRange m = [s rangeOfString:query options:NSLiteralSearch range:from];
        if (m.location == NSNotFound) break;
        if (m.location >= NSMaxRange(sel) || NSMaxRange(m) <= sel.location) {
            if (![self foldHiding:m.location]) [out addObject:[NSValue valueWithRange:m]];
            if (out.count > MATCH_MAX_COUNT) return @[];
        }
        from = NSMakeRange(NSMaxRange(m), s.length - NSMaxRange(m));
    }
    return out;
}

// The rects `range` covers, line by line, in the view's coordinates.
- (NSArray<NSValue *> *)rectsOf:(NSRange)range {
    NSLayoutManager *lm = self.layoutManager;
    NSPoint o = self.textContainerOrigin;
    NSMutableArray<NSValue *> *out = [NSMutableArray array];
    NSRange glyphs = [lm glyphRangeForCharacterRange:range actualCharacterRange:NULL];
    [lm enumerateEnclosingRectsForGlyphRange:glyphs withinSelectedGlyphRange:NSMakeRange(NSNotFound, 0) inTextContainer:self.textContainer usingBlock:^(NSRect r, BOOL *stop) {
        [out addObject:[NSValue valueWithRect:NSOffsetRect(r, o.x, o.y)]];
    }];
    return out;
}

// --- Folding -----------------------------------------------------------------------------------

// The folds that show: folded ranges not inside another folded range.
- (NSArray<NSValue *> *)outerFolds {
    NSMutableArray<NSValue *> *out = [NSMutableArray array];
    for (NSValue *v in self.folded) {
        NSRange r = v.rangeValue;
        BOOL inner = NO;
        for (NSValue *w in self.folded) {
            NSRange q = w.rangeValue;
            if (v != w && q.location <= r.location && NSMaxRange(r) <= NSMaxRange(q) && !NSEqualRanges(q, r)) inner = YES;
        }
        if (!inner) [out addObject:v];
    }
    return out;
}

// The fold whose hidden characters hold `at` (after its first, which shows as the placeholder);
// nil when `at` shows.
- (NSValue *)foldHiding:(NSUInteger)at {
    for (NSValue *v in self.folded) {
        NSRange r = v.rangeValue;
        if (at > r.location && at < NSMaxRange(r)) return v;
    }
    return nil;
}

// 1 when `at` shows as a fold's placeholder, 2 when it is hidden by one, 0 when it shows as it is.
- (int)foldRoleAt:(NSUInteger)at {
    if (self.folded.count == 0) return 0;
    if ([self foldHiding:at]) return 2;
    for (NSValue *v in self.folded) {
        if (v.rangeValue.location == at) return 1;
    }
    return 0;
}

// Whether the line starting at `start` is inside folded code.
- (BOOL)lineHidden:(NSUInteger)start {
    for (NSValue *v in self.folded) {
        NSRange r = v.rangeValue;
        if (start > r.location && start <= NSMaxRange(r)) return YES;
    }
    return NO;
}

// The end of the line starting at `start`, before its line break.
- (NSUInteger)lineEnd:(NSUInteger)start {
    NSString *s = self.string;
    NSUInteger end = start;
    while (end < s.length && [s characterAtIndex:end] != '\n') end++;
    return end;
}

// The range of `list` that starts on the line at `start`, as CodeMirror's `findFold` and `foldable`
// look on a line; nil for none. With several, the one starting first.
- (NSValue *)rangeIn:(NSArray<NSValue *> *)list onLine:(NSUInteger)start {
    NSUInteger end = [self lineEnd:start];
    NSValue *found = nil;
    for (NSValue *v in list) {
        NSUInteger at = v.rangeValue.location;
        if (at >= start && at <= end && (!found || at < found.rangeValue.location)) found = v;
    }
    return found;
}

// The fold marker of the line at `start`: 1 it can fold, 2 it is folded, 0 none.
- (int)markerOnLine:(NSUInteger)start {
    if ([self rangeIn:self.folded onLine:start]) return 2;
    return [self rangeIn:self.foldable onLine:start] ? 1 : 0;
}

// Lays the text out again after folds changed, and lets the box take its new height.
- (void)relayoutFolds {
    NSLayoutManager *lm = self.layoutManager;
    NSRange all = NSMakeRange(0, self.textStorage.length);
    [lm invalidateGlyphsForCharacterRange:all changeInLength:0 actualCharacterRange:NULL];
    [lm invalidateLayoutForCharacterRange:all actualCharacterRange:NULL];
    [lm ensureLayoutForTextContainer:self.textContainer];
    [self sizeToFit];
    [self refreshCodeMarks];
    mint_wake_poke();
}

- (void)fold:(NSRange)r {
    for (NSValue *v in self.folded) {
        if (NSEqualRanges(v.rangeValue, r)) return;
    }
    [self.folded addObject:[NSValue valueWithRange:r]];
    // The caret does not stay in hidden code: it moves after the fold.
    NSRange sel = self.selectedRange;
    if (sel.location > r.location && sel.location < NSMaxRange(r)) {
        self.navigating = YES;
        self.selectedRange = NSMakeRange(NSMaxRange(r), 0);
        self.navigating = NO;
    }
    [self relayoutFolds];
}

- (void)unfold:(NSValue *)v {
    [self.folded removeObject:v];
    [self relayoutFolds];
}

// A click on the fold marker of the line at `start`: unfolds a fold there, or folds what can be.
- (int32_t)toggleFoldOnLine:(NSUInteger)start {
    NSValue *done = [self rangeIn:self.folded onLine:start];
    if (done) {
        [self unfold:done];
        return 2;
    }
    NSValue *can = [self rangeIn:self.foldable onLine:start];
    if (!can) return 0;
    [self fold:can.rangeValue];
    return 1;
}

// The starts of the lines the selection covers.
- (NSArray<NSNumber *> *)selectedLineStarts {
    NSString *s = self.string;
    NSRange sel = self.selectedRange;
    NSMutableArray<NSNumber *> *out = [NSMutableArray array];
    NSUInteger at = [s lineRangeForRange:NSMakeRange(MIN(sel.location, s.length), 0)].location;
    while (YES) {
        [out addObject:@(at)];
        NSUInteger end = [self lineEnd:at];
        if (end >= NSMaxRange(sel) || end >= s.length) break;
        at = end + 1;
    }
    return out;
}

// Cmd+Alt+[ folds the first foldable selected line, Cmd+Alt+] unfolds the folds on the selected
// lines, Ctrl+Alt+[ folds every outermost block and Ctrl+Alt+] unfolds all: CodeMirror's `foldKeymap`.
- (BOOL)foldKey:(NSEvent *)event {
    if (!self.isCode) return NO;
    NSEventModifierFlags mods = event.modifierFlags;
    BOOL cmd = (mods & NSEventModifierFlagCommand) != 0, alt = (mods & NSEventModifierFlagOption) != 0, ctrl = (mods & NSEventModifierFlagControl) != 0;
    BOOL fold = event.keyCode == KEY_LEFT_BRACKET, unfold = event.keyCode == KEY_RIGHT_BRACKET;
    if (!alt || !(fold || unfold) || (mods & NSEventModifierFlagShift)) return NO;
    if (cmd && !ctrl) {
        if (fold) {
            for (NSNumber *start in self.selectedLineStarts) {
                NSValue *can = [self rangeIn:self.foldable onLine:start.unsignedIntegerValue];
                if (can) {
                    [self fold:can.rangeValue];
                    return YES;
                }
            }
            return YES;
        }
        BOOL any = NO;
        for (NSNumber *start in self.selectedLineStarts) {
            NSUInteger a = start.unsignedIntegerValue, b = [self lineEnd:a];
            for (NSValue *v in [self.folded copy]) {
                NSRange r = v.rangeValue;
                if (r.location <= b && NSMaxRange(r) >= a) {
                    [self.folded removeObject:v];
                    any = YES;
                }
            }
        }
        if (any) [self relayoutFolds];
        return YES;
    }
    if (ctrl && !cmd) {
        if (unfold) {
            [self.folded removeAllObjects];
            [self relayoutFolds];
            return YES;
        }
        NSString *s = self.string;
        NSUInteger at = 0;
        while (at <= s.length) {
            NSValue *can = [self rangeIn:self.foldable onLine:at];
            if (can && ![self.folded containsObject:can]) [self.folded addObject:can];
            NSUInteger end = [self lineEnd:can ? NSMaxRange(can.rangeValue) : at];
            if (end >= s.length) break;
            at = end + 1;
        }
        [self relayoutFolds];
        return YES;
    }
    return NO;
}

// The rect of a fold's placeholder, as its glyph takes the room.
- (NSRect)placeholderRect:(NSRange)fold {
    NSLayoutManager *lm = self.layoutManager;
    NSUInteger glyph = [lm glyphIndexForCharacterAtIndex:fold.location];
    NSRect r = [lm boundingRectForGlyphRange:NSMakeRange(glyph, 1) inTextContainer:self.textContainer];
    NSPoint o = self.textContainerOrigin;
    CGFloat base = [lm lineFragmentRectForGlyphAtIndex:glyph effectiveRange:NULL].origin.y + [lm locationForGlyphAtIndex:glyph].y;
    NSFont *f = self.font;
    CGFloat h = ceil(f.ascender - f.descender) + 2;
    // CodeMirror's `.cm-foldPlaceholder`: a margin of 1 point each side, the box sits on the baseline.
    return NSMakeRect(r.origin.x + o.x + 1, base + o.y - f.ascender - 1, MAX(r.size.width - 2, 0), h);
}

// The width a placeholder takes: "…", 1 point of padding and of border, 1 point of margin each side.
- (CGFloat)placeholderWidth {
    return ceil([FOLD_PLACEHOLDER sizeWithAttributes:@{ NSFontAttributeName : self.font }].width) + 6;
}

- (void)drawFoldPlaceholders {
    if (self.folded.count == 0) return;
    for (NSValue *v in self.outerFolds) {
        NSRect r = [self placeholderRect:v.rangeValue];
        NSBezierPath *box = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r, 0.5, 0.5) xRadius:2.5 yRadius:2.5];
        [(self.foldFill ?: NSColor.controlColor) setFill];
        [box fill];
        [(self.foldEdge ?: NSColor.separatorColor) setStroke];
        box.lineWidth = 1;
        [box stroke];
        NSDictionary *attrs = @{ NSFontAttributeName : self.font, NSForegroundColorAttributeName : self.foldText ?: NSColor.secondaryLabelColor };
        NSSize size = [FOLD_PLACEHOLDER sizeWithAttributes:attrs];
        [FOLD_PLACEHOLDER drawAtPoint:NSMakePoint(NSMidX(r) - size.width / 2, r.origin.y + 1) withAttributes:attrs];
    }
}

// A click on a placeholder unfolds it, as clicking CodeMirror's does.
- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    for (NSValue *v in self.outerFolds) {
        if (NSPointInRect(p, [self placeholderRect:v.rangeValue])) {
            [self unfold:v];
            return;
        }
    }
    [self closeCompletion];
    [super mouseDown:event];
}

// A caret that lands in folded code: moving by keys it steps over the fold; put there any other
// way (a find match, a click) it opens the fold, as CodeMirror's `clearTouchedFolds`.
- (void)setSelectedRanges:(NSArray<NSValue *> *)ranges affinity:(NSSelectionAffinity)affinity stillSelecting:(BOOL)still {
    if (self.folded.count && ranges.count == 1 && ranges[0].rangeValue.length == 0) {
        NSUInteger at = ranges[0].rangeValue.location;
        NSValue *fold = [self foldHiding:at];
        if (fold && self.navigating) {
            NSRange r = fold.rangeValue;
            NSUInteger to = at >= self.selectedRange.location ? NSMaxRange(r) : r.location;
            ranges = @[ [NSValue valueWithRange:NSMakeRange(to, 0)] ];
        } else if (fold) {
            [self.folded removeObject:fold];
            self.foldsMoved = YES;
        }
    }
    [super setSelectedRanges:ranges affinity:affinity stillSelecting:still];
    if (self.foldsMoved && !still) {
        self.foldsMoved = NO;
        [self relayoutFolds];
    }
}

// --- Snippets ------------------------------------------------------------------------------------

// Keeps the fields on their characters through an edit; a field may be empty.
- (void)mapSnippet:(NSRange)edit length:(NSUInteger)length {
    for (NSUInteger i = 0; i < self.snippetFields.count; i++) {
        NSRange r = [self.snippetFields[i][1] rangeValue];
        NSUInteger a = map_pos(r.location, edit, length, -1), b = map_pos(NSMaxRange(r), edit, length, 1);
        self.snippetFields[i] = @[ self.snippetFields[i][0], [NSValue valueWithRange:NSMakeRange(a, b >= a ? b - a : 0)] ];
    }
}

- (void)clearSnippet {
    if (!self.snippetFields) return;
    self.snippetFields = nil;
    [self setNeedsDisplay:YES];
}

// Selects field `field`'s first range. The last field ends the snippet, as CodeMirror's does.
- (void)selectField:(NSInteger)field {
    [self closeCompletion];
    NSInteger last = 0;
    for (NSArray *f in self.snippetFields) last = MAX(last, [f[0] integerValue]);
    for (NSArray *f in self.snippetFields) {
        if ([f[0] integerValue] == field) {
            self.snippetActive = field;
            self.completing = YES;
            self.selectedRange = [f[1] rangeValue];
            self.completing = NO;
            break;
        }
    }
    if (field >= last) [self clearSnippet];
    [self setNeedsDisplay:YES];
}

// Tab and Shift+Tab move between a snippet's fields, Escape leaves it.
- (BOOL)snippetKey:(NSEvent *)event {
    NSEventModifierFlags mods = event.modifierFlags;
    if (mods & (NSEventModifierFlagCommand | NSEventModifierFlagControl | NSEventModifierFlagOption)) return NO;
    BOOL shift = (mods & NSEventModifierFlagShift) != 0;
    if (event.keyCode == KEY_TAB) {
        if (shift && self.snippetActive == 0) return YES;
        [self selectField:self.snippetActive + (shift ? -1 : 1)];
        return YES;
    }
    if (event.keyCode == KEY_ESCAPE) {
        [self clearSnippet];
        return YES;
    }
    return NO;
}

// Every selection inside a field: the snippet goes on.
- (BOOL)selectionInsideField {
    for (NSValue *v in self.selectedRanges) {
        NSRange sel = v.rangeValue;
        BOOL inside = NO;
        for (NSArray *f in self.snippetFields) {
            NSRange r = [f[1] rangeValue];
            if (r.location <= sel.location && NSMaxRange(sel) <= NSMaxRange(r)) inside = YES;
        }
        if (!inside) return NO;
    }
    return YES;
}

// Fields with text are shaded; an empty one is a dotted bar, as `.cm-snippetField` and
// `.cm-snippetFieldPosition`.
- (void)drawSnippetFields {
    if (!self.snippetFields.count || !self.snippetColor) return;
    for (NSArray *f in self.snippetFields) {
        NSRange r = [f[1] rangeValue];
        if (r.length > 0) {
            [self.snippetColor setFill];
            for (NSValue *rect in [self rectsOf:r]) NSRectFillUsingOperation(rect.rectValue, NSCompositingOperationSourceOver);
            continue;
        }
        NSRect at = [self firstRectForCharacterRange:r actualRange:NULL];
        at = [self convertRect:[self.window convertRectFromScreen:at] fromView:nil];
        NSBezierPath *bar = [NSBezierPath bezierPath];
        [bar moveToPoint:NSMakePoint(NSMinX(at), NSMinY(at))];
        [bar lineToPoint:NSMakePoint(NSMinX(at), NSMaxY(at))];
        CGFloat dash[2] = {1.4, 1.4};
        [bar setLineDash:dash count:2 phase:0];
        bar.lineWidth = 1.4;
        [(self.gutterColor ?: NSColor.secondaryLabelColor) setStroke];
        [bar stroke];
    }
}

// Types snippet `template` over `range`: a tab is one indent step, each new line keeps the line's
// indent, and `${name}` / `${}` are fields (fields with one name are one field).
- (void)insertSnippet:(NSString *)template over:(NSRange)range {
    NSString *s = self.string;
    NSString *indent = line_indent(s, range.location);
    NSUInteger step = self.indent == 0 ? 4 : self.indent;
    NSString *unit = [@"" stringByPaddingToLength:step withString:@" " startingAtIndex:0];
    NSMutableString *out = [NSMutableString string];
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    NSMutableArray<NSArray *> *fields = [NSMutableArray array];
    NSUInteger i = 0;
    while (i < template.length) {
        unichar c = [template characterAtIndex:i];
        if ((c == '$' || c == '#') && i + 1 < template.length && [template characterAtIndex:i + 1] == '{') {
            NSRange close = [template rangeOfString:@"}" options:0 range:NSMakeRange(i + 2, template.length - i - 2)];
            if (close.location != NSNotFound) {
                NSString *name = [template substringWithRange:NSMakeRange(i + 2, close.location - i - 2)];
                NSRange colon = [name rangeOfString:@":"];
                if (colon.location != NSNotFound) name = [name substringFromIndex:colon.location + 1];
                NSInteger field = name.length ? (NSInteger)[names indexOfObject:name] : NSNotFound;
                if (field == NSNotFound) {
                    field = (NSInteger)names.count;
                    [names addObject:name.length ? name : [NSString stringWithFormat:@"\x01%lu", (unsigned long)names.count]];
                }
                [fields addObject:@[ @(field), [NSValue valueWithRange:NSMakeRange(range.location + out.length, name.length)] ]];
                [out appendString:name];
                i = close.location + 1;
                continue;
            }
        }
        if (c == '\t') [out appendString:unit];
        else if (c == '\n') [out appendFormat:@"\n%@", indent];
        else [out appendFormat:@"%C", c];
        i++;
    }
    self.completing = YES;
    [self replace:range with:out];
    self.completing = NO;
    if (fields.count == 0) return;
    self.snippetFields = fields;
    [self selectField:0];
}

// --- Completion ----------------------------------------------------------------------------------

- (BOOL)isNameChar:(unichar)c {
    return c == '_' || (c < 0x80 && isalnum(c)) || c >= 0xa1 || (c == '$' && (self.infoFlags & INFO_DOLLAR));
}

// Whether completion stays closed at `pos` with the word starting at `from`: in a string or a
// comment, after a dot, or on a name being defined, where the original's grammar says so.
- (BOOL)quietAt:(NSUInteger)pos from:(NSUInteger)from {
    if (!(self.infoFlags & INFO_GRAMMAR)) return NO;
    // A string opened earlier on the line: the ranges from Blood may be a key behind.
    if ([self insideString:'"'] || [self insideString:'\''] || ((self.infoFlags & INFO_DOLLAR) && [self insideString:'`'])) return YES;
    for (NSValue *v in self.quiet) {
        NSRange r = v.rangeValue;
        if (pos > r.location && pos <= NSMaxRange(r)) return YES;
    }
    if ([self charAt:(NSInteger)from - 1] == '.') return YES;
    NSInteger i = (NSInteger)from - 1;
    while (i >= 0 && ([self charAt:i] == ' ' || [self charAt:i] == '\t')) i--;
    NSInteger end = i + 1;
    while (i >= 0 && [self isNameChar:[self charAt:i]]) i--;
    if (end > i + 1 && i + 1 < (NSInteger)from) {
        NSString *before = [self.string substringWithRange:NSMakeRange((NSUInteger)(i + 1), (NSUInteger)(end - i - 1))];
        if ([self.definitionWords containsObject:before]) return YES;
    }
    return NO;
}

// The entries that match `pattern`, best first, as CodeMirror's `sortOptions` orders and dedupes them.
- (NSArray<MintOption *> *)optionsFor:(NSString *)pattern {
    NSMutableArray<MintOption *> *all = [NSMutableArray array];
    for (NSArray<NSString *> *item in self.completionItems) {
        NSInteger score;
        NSArray<NSValue *> *matched;
        if (!fuzzy_match(pattern, item[0], &score, &matched)) continue;
        MintOption *o = [[MintOption alloc] init];
        o.label = item[0];
        o.kind = item[1];
        o.detail = item[2];
        o.apply = item[3];
        o.score = score;
        o.matched = matched;
        [all addObject:o];
    }
    [all sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(MintOption *a, MintOption *b) {
        if (a.score != b.score) return a.score > b.score ? NSOrderedAscending : NSOrderedDescending;
        return [a.label localizedCompare:b.label];
    }];
    NSMutableArray<MintOption *> *out = [NSMutableArray array];
    MintOption *prev = nil;
    for (MintOption *o in all) {
        BOOL same = prev && [prev.label isEqualToString:o.label] && [prev.detail isEqualToString:o.detail] && (prev.kind.length == 0 || o.kind.length == 0 || [prev.kind isEqualToString:o.kind]) && [prev.apply isEqualToString:o.apply];
        if (!same) [out addObject:o];
        else if (option_weight(o) > option_weight(prev)) out[out.count - 1] = o;
        prev = o;
    }
    return out;
}

// After a key typed (or `explicit`ly asked for): opens, narrows or closes the list for the word
// before the caret, as CodeMirror's `autocompletion` does with its default settings.
- (void)completeAfterTyping:(BOOL)explicit {
    NSRange sel = self.selectedRange;
    if (!self.isCode || !self.editable || sel.length > 0 || self.completionItems.count == 0) {
        [self closeCompletion];
        return;
    }
    NSUInteger pos = sel.location, from = pos;
    while (from > 0 && [self isNameChar:[self charAt:(NSInteger)from - 1]]) from--;
    explicit = explicit || (self.completionView && self.completionExplicit);
    if ((from == pos && !explicit) || [self quietAt:pos from:from]) {
        [self closeCompletion];
        return;
    }
    NSArray<MintOption *> *options = [self optionsFor:[self.string substringWithRange:NSMakeRange(from, pos - from)]];
    if (options.count == 0) {
        [self closeCompletion];
        return;
    }
    // The entry that was picked stays picked when it is still in the list.
    NSInteger picked = 0;
    if (self.completionView && self.selectedOption < (NSInteger)self.options.count) {
        MintOption *was = self.options[(NSUInteger)self.selectedOption];
        for (NSUInteger i = 0; i < options.count; i++) {
            if ([options[i].label isEqualToString:was.label] && [options[i].detail isEqualToString:was.detail]) {
                picked = (NSInteger)i;
                break;
            }
        }
    }
    self.completionFrom = from;
    self.completionExplicit = explicit;
    self.options = options;
    self.selectedOption = picked;
    [self showCompletion];
}

- (void)closeCompletion {
    if (!self.completionView) return;
    [self.completionView removeFromSuperview];
    self.completionView = nil;
    self.options = nil;
    self.completionExplicit = NO;
}

// Places the list under the start of the word, over the window's other views; above it when there
// is no room below.
- (void)showCompletion {
    NSView *slot = self.enclosingScrollView.superview.superview;
    NSView *root = slot.superview;
    if (!root) return;
    if (!self.completionView) {
        self.completionView = [[MintCompletionView alloc] initWithFrame:NSZeroRect];
        self.completionView.text = self;
        self.completionView.wantsLayer = YES;
        [root addSubview:self.completionView];
    }
    MintCompletionView *list = self.completionView;
    NSDictionary *label = @{ NSFontAttributeName : self.font };
    CGFloat em = self.font.pointSize;
    CGFloat width = 250;
    for (MintOption *o in self.options) {
        CGFloat w = 3 + 1.4 * em + [o.label sizeWithAttributes:label].width + 3;
        if (o.detail.length) w += 0.5 * em + [o.detail sizeWithAttributes:label].width;
        width = MAX(width, ceil(w));
    }
    width = MIN(MIN(width, 700), root.bounds.size.width * 0.95) + 2;
    CGFloat height = MIN((NSInteger)self.options.count, list.rowsShown) * list.rowHeight + 2;
    NSRect at = [self charRect:MIN(self.completionFrom, self.string.length > 0 ? self.string.length - 1 : 0)];
    if (self.completionFrom >= self.string.length) at = [self firstRectFor:self.completionFrom];
    NSRect line = [self convertRect:at toView:root];
    // `root` is y-up: below the line is under its minimum y.
    CGFloat x = MIN(NSMinX(line) - 1, root.bounds.size.width - width);
    CGFloat y = NSMinY(line) - height;
    if (y < 0 && NSMaxY(line) + height <= root.bounds.size.height) y = NSMaxY(line);
    list.frame = NSMakeRect(MAX(x, 0), y, width, height);
    NSInteger shown = list.rowsShown;
    if (self.selectedOption < list.top) list.top = self.selectedOption;
    if (self.selectedOption >= list.top + shown) list.top = self.selectedOption - shown + 1;
    list.top = MAX(0, MIN(list.top, (NSInteger)self.options.count - shown));
    if (self.popupShadow) {
        list.shadow = [[NSShadow alloc] init];
        list.shadow.shadowColor = self.popupShadow;
        list.shadow.shadowOffset = NSMakeSize(0, -6);
        list.shadow.shadowBlurRadius = 20;
    }
    [list setNeedsDisplay:YES];
}

// The caret's rect at `at` when there is no character there (the end of the text).
- (NSRect)firstRectFor:(NSUInteger)at {
    NSRect screen = [self firstRectForCharacterRange:NSMakeRange(at, 0) actualRange:NULL];
    if (!self.window) return NSZeroRect;
    return [self convertRect:[self.window convertRectFromScreen:screen] fromView:nil];
}

// Types the picked entry over the word: its label, or its snippet.
- (void)acceptCompletion:(NSInteger)index {
    if (index < 0 || index >= (NSInteger)self.options.count) return;
    MintOption *o = self.options[(NSUInteger)index];
    NSRange word = NSMakeRange(self.completionFrom, self.selectedRange.location - self.completionFrom);
    [self closeCompletion];
    if (o.apply.length) {
        [self insertSnippet:o.apply over:word];
        return;
    }
    self.completing = YES;
    [self replace:word with:o.label];
    self.completing = NO;
}

- (void)moveCompletion:(NSInteger)by page:(BOOL)page {
    NSInteger n = (NSInteger)self.options.count;
    NSInteger at = self.selectedOption + by;
    if (page) at = MAX(0, MIN(n - 1, at));
    else if (at < 0) at = n - 1;
    else if (at >= n) at = 0;
    self.selectedOption = at;
    [self showCompletion];
}

// While the list shows: Up, Down, Page Up and Page Down pick, Enter takes the pick, Escape closes.
- (BOOL)completionKey:(NSEvent *)event {
    NSEventModifierFlags mods = event.modifierFlags;
    if (mods & (NSEventModifierFlagCommand | NSEventModifierFlagControl | NSEventModifierFlagOption)) return NO;
    NSInteger page = MAX(1, self.completionView.rowsShown - 1);
    switch (event.keyCode) {
    case KEY_DOWN: [self moveCompletion:1 page:NO]; return YES;
    case KEY_UP: [self moveCompletion:-1 page:NO]; return YES;
    case KEY_PAGE_DOWN: [self moveCompletion:page page:YES]; return YES;
    case KEY_PAGE_UP: [self moveCompletion:-page page:YES]; return YES;
    case KEY_RETURN:
    case KEY_ENTER: [self acceptCompletion:self.selectedOption]; return YES;
    case KEY_ESCAPE: [self closeCompletion]; return YES;
    default: return NO;
    }
}

// Ctrl+Space (Alt+` and Alt+I on macOS) opens the list even before a word is typed.
- (BOOL)completionStartKey:(NSEvent *)event {
    if (!self.isCode || !self.editable) return NO;
    NSEventModifierFlags mods = event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagControl | NSEventModifierFlagOption | NSEventModifierFlagShift);
    BOOL start = (mods == NSEventModifierFlagControl && event.keyCode == KEY_SPACE) || (mods == NSEventModifierFlagOption && (event.keyCode == KEY_GRAVE || event.keyCode == KEY_I));
    if (!start) return NO;
    [self completeAfterTyping:YES];
    return YES;
}

- (void)viewDidHide {
    [super viewDidHide];
    [self closeCompletion];
}

- (void)viewWillMoveToWindow:(NSWindow *)window {
    if (!window) [self closeCompletion];
    [super viewWillMoveToWindow:window];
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
    if (self.completionView && [self completionKey:event]) return;
    if ([self findKey:event]) return;
    if ([self foldKey:event] || [self completionStartKey:event]) return;
    if (self.snippetFields && [self snippetKey:event]) return;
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
    self.navigating = YES;
    [super keyDown:event];
    self.navigating = NO;
}

- (BOOL)becomeFirstResponder {
    BOOL ok = [super becomeFirstResponder];
    if (ok) self.events |= EV_FOCUS;
    return ok;
}

- (BOOL)resignFirstResponder {
    BOOL ok = [super resignFirstResponder];
    if (ok) {
        self.events |= EV_BLUR;
        [self closeCompletion];
    }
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
    [tv eachLineIn:within do:^(NSUInteger number, NSUInteger start, NSRect line, CGFloat baseline) {
        NSString *label = [NSString stringWithFormat:@"%lu", (unsigned long)number];
        NSSize size = [label sizeWithAttributes:attrs];
        NSPoint top = [self convertPoint:NSMakePoint(0, line.origin.y + baseline - tv.font.ascender) fromView:tv];
        [label drawAtPoint:NSMakePoint(width - FOLD_GUTTER - GUTTER_PAD_RIGHT - size.width, top.y) withAttributes:attrs];
        int marker = [tv markerOnLine:start];
        if (marker) {
            NSString *mark = marker == 2 ? FOLD_CLOSED : FOLD_OPEN;
            NSSize ms = [mark sizeWithAttributes:attrs];
            [mark drawAtPoint:NSMakePoint(width - FOLD_GUTTER + (FOLD_GUTTER - ms.width) / 2, top.y) withAttributes:attrs];
        }
    }];
}

// The start of the line drawn at `y` (the ruler's coordinates), or NSNotFound.
- (NSUInteger)lineAtY:(CGFloat)y {
    MintTextView *tv = self.text;
    __block NSUInteger found = NSNotFound;
    CGFloat in_text = [tv convertPoint:[self convertPoint:NSMakePoint(0, y) toView:nil] fromView:nil].y;
    [tv eachLineIn:NSMakeRect(0, 0, 1e7, 1e7) do:^(NSUInteger number, NSUInteger start, NSRect line, CGFloat baseline) {
        if (in_text >= NSMinY(line) && in_text < NSMaxY(line)) found = start;
    }];
    return found;
}

// A click in the fold column folds or unfolds that line, as CodeMirror's fold gutter.
- (void)mouseDown:(NSEvent *)event {
    MintTextView *tv = self.text;
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    tv.lastToggle = 0;
    if (p.x < self.ruleThickness - FOLD_GUTTER) return;
    NSUInteger start = [self lineAtY:p.y];
    if (start != NSNotFound) tv.lastToggle = [tv toggleFoldOnLine:start];
}

@end

@implementation MintCompletionView

- (BOOL)isFlipped { return YES; }

// A row: CodeMirror's `li` with `padding: 1px 3px` and `line-height: 1.2`.
- (CGFloat)rowHeight {
    return round(self.text.font.pointSize * 1.2) + 2;
}

// As many rows as fit in the list's `max-height: 10em`.
- (NSInteger)rowsShown {
    return MAX(1, (NSInteger)floor(10 * self.text.font.pointSize / self.rowHeight));
}

// The icon of a kind, as `.cm-completionIcon-*`; empty for a kind without one.
static NSString *icon_of(NSString *kind) {
    static NSDictionary<NSString *, NSString *> *icons;
    if (!icons) icons = @{
        @"function" : @"\u0192", @"method" : @"\u0192", @"class" : @"\u25cb", @"interface" : @"\u25cc", @"variable" : @"\U0001d465",
        @"constant" : @"\U0001d436", @"type" : @"\U0001d461", @"enum" : @"\u222a", @"property" : @"\u25a1", @"keyword" : @"\U0001f511\ufe0e",
        @"namespace" : @"\u25a2", @"text" : @"abc",
    };
    return icons[kind] ?: @"";
}

- (void)drawRect:(NSRect)rect {
    MintTextView *tv = self.text;
    if (!tv) return;
    NSRect bounds = self.bounds;
    [(tv.popupFill ?: NSColor.windowBackgroundColor) setFill];
    NSRectFill(bounds);
    NSFont *font = tv.font;
    CGFloat em = font.pointSize;
    NSFont *iconFont = [NSFont fontWithDescriptor:font.fontDescriptor size:em * 0.9] ?: font;
    NSFont *italic = [NSFontManager.sharedFontManager convertFont:font toHaveTrait:NSItalicFontMask];
    CGFloat row = self.rowHeight;
    NSInteger shown = self.rowsShown;
    for (NSInteger i = self.top; i < (NSInteger)tv.options.count && i < self.top + shown; i++) {
        MintOption *o = tv.options[(NSUInteger)i];
        NSRect r = NSMakeRect(1, 1 + (i - self.top) * row, bounds.size.width - 2, row);
        BOOL picked = i == tv.selectedOption;
        NSColor *ink = picked ? (tv.popupPickText ?: NSColor.whiteColor) : (tv.textColor ?: NSColor.labelColor);
        if (picked) {
            [(tv.popupPick ?: NSColor.selectedContentBackgroundColor) setFill];
            NSRectFill(r);
        }
        CGFloat x = r.origin.x + 3;
        CGFloat base = r.origin.y + 1 + (row - 2 - (font.ascender - font.descender)) / 2;
        // The icon: 0.8em wide, centred, at 60% opacity, then 0.6em of space.
        NSString *icon = icon_of(o.kind);
        if (icon.length) {
            BOOL text = [o.kind isEqualToString:@"text"];
            NSFont *f = text ? [NSFont fontWithDescriptor:font.fontDescriptor size:em * 0.5] : iconFont;
            NSDictionary *a = @{ NSFontAttributeName : f ?: font, NSForegroundColorAttributeName : [ink colorWithAlphaComponent:ink.alphaComponent * 0.6] };
            NSSize size = [icon sizeWithAttributes:a];
            [icon drawAtPoint:NSMakePoint(x + (0.8 * em - size.width) / 2, base + (font.ascender - f.ascender)) withAttributes:a];
        }
        x += 1.4 * em;
        NSMutableAttributedString *label = [[NSMutableAttributedString alloc] initWithString:o.label attributes:@{ NSFontAttributeName : font, NSForegroundColorAttributeName : ink }];
        for (NSValue *m in o.matched) {
            NSRange mr = NSIntersectionRange(m.rangeValue, NSMakeRange(0, o.label.length));
            if (mr.length) [label addAttribute:NSUnderlineStyleAttributeName value:@(NSUnderlineStyleSingle) range:mr];
        }
        [label drawAtPoint:NSMakePoint(x, base)];
        x += label.size.width;
        if (o.detail.length) {
            [o.detail drawAtPoint:NSMakePoint(x + 0.5 * em, base) withAttributes:@{ NSFontAttributeName : italic ?: font, NSForegroundColorAttributeName : ink }];
        }
    }
    [(tv.popupEdge ?: NSColor.separatorColor) setStroke];
    NSBezierPath *edge = [NSBezierPath bezierPathWithRect:NSInsetRect(bounds, 0.5, 0.5)];
    edge.lineWidth = 1;
    [edge stroke];
}

// The row under `p` (the view's coordinates), or -1.
- (NSInteger)rowAt:(NSPoint)p {
    NSInteger i = self.top + (NSInteger)floor((p.y - 1) / self.rowHeight);
    return p.y >= 1 && i < (NSInteger)self.text.options.count ? i : -1;
}

// A press on an entry takes it, as CodeMirror's list does.
- (void)mouseDown:(NSEvent *)event {
    NSInteger i = [self rowAt:[self convertPoint:event.locationInWindow fromView:nil]];
    if (i >= 0) [self.text acceptCompletion:i];
}

- (void)scrollWheel:(NSEvent *)event {
    NSInteger by = event.scrollingDeltaY > 0 ? -1 : event.scrollingDeltaY < 0 ? 1 : 0;
    self.top = MAX(0, MIN(self.top + by, (NSInteger)self.text.options.count - self.rowsShown));
    [self setNeedsDisplay:YES];
}

@end

@implementation MintTextDelegate

- (void)textDidChange:(NSNotification *)note {
    MintTextView *tv = note.object;
    tv.events |= EV_CHANGED;
    [tv refreshCodeMarks];
}

// Typed closers are forgotten once the caret leaves their line, as CodeMirror forgets them. A caret
// moved by anything but typing closes the completion list; one that leaves a snippet's fields ends it.
- (void)textViewDidChangeSelection:(NSNotification *)note {
    MintTextView *tv = note.object;
    NSUInteger line = [tv.string lineRangeForRange:NSMakeRange(MIN(tv.selectedRange.location, tv.string.length), 0)].location;
    if (line > 0) [tv.closers removeIndexesInRange:NSMakeRange(0, line)];
    if (!tv.completing) [tv closeCompletion];
    if (tv.snippetFields && !tv.completing && !tv.selectionInsideField) [tv clearSnippet];
    [tv refreshCodeMarks];
}

// Folded code: its first character is the placeholder, the rest has no glyphs and its line breaks
// break nothing, so the lines it was on close up.
- (NSUInteger)layoutManager:(NSLayoutManager *)lm shouldGenerateGlyphs:(const CGGlyph *)glyphs properties:(const NSGlyphProperty *)props characterIndexes:(const NSUInteger *)chars font:(NSFont *)font forGlyphRange:(NSRange)range {
    MintTextView *tv = (MintTextView *)lm.firstTextView;
    if (![tv isKindOfClass:MintTextView.class] || tv.folded.count == 0) return 0;
    NSString *s = lm.textStorage.string;
    NSGlyphProperty *mine = malloc(sizeof(NSGlyphProperty) * MAX(range.length, 1));
    BOOL changed = NO;
    for (NSUInteger i = 0; i < range.length; i++) {
        mine[i] = props[i];
        int role = [tv foldRoleAt:chars[i]];
        if (role == 1) {
            mine[i] = NSGlyphPropertyControlCharacter;
            changed = YES;
        } else if (role == 2) {
            unichar c = chars[i] < s.length ? [s characterAtIndex:chars[i]] : 0;
            mine[i] = c == '\n' || c == '\r' ? NSGlyphPropertyControlCharacter : NSGlyphPropertyNull;
            changed = YES;
        }
    }
    if (changed) [lm setGlyphs:glyphs properties:mine characterIndexes:chars font:font forGlyphRange:range];
    free(mine);
    return changed ? range.length : 0;
}

- (NSControlCharacterAction)layoutManager:(NSLayoutManager *)lm shouldUseAction:(NSControlCharacterAction)action forControlCharacterAtIndex:(NSUInteger)at {
    MintTextView *tv = (MintTextView *)lm.firstTextView;
    if (![tv isKindOfClass:MintTextView.class]) return action;
    int role = [tv foldRoleAt:at];
    if (role == 1) return NSControlCharacterActionWhitespace;
    if (role == 2) return NSControlCharacterActionZeroAdvancement;
    return action;
}

// The placeholder takes the width of its box.
- (NSRect)layoutManager:(NSLayoutManager *)lm boundingBoxForControlGlyphAtIndex:(NSUInteger)glyph forTextContainer:(NSTextContainer *)tc proposedLineFragment:(NSRect)frag glyphPosition:(NSPoint)position characterIndex:(NSUInteger)at {
    MintTextView *tv = (MintTextView *)lm.firstTextView;
    CGFloat w = [tv isKindOfClass:MintTextView.class] && [tv foldRoleAt:at] == 1 ? tv.placeholderWidth : 0;
    return NSMakeRect(position.x, 0, w, frag.size.height);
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
            tv.layoutManager.delegate = delegate();
            tv.closers = [NSMutableIndexSet indexSet];
            tv.foldable = [NSMutableArray array];
            tv.folded = [NSMutableArray array];
            tv.quiet = [NSMutableArray array];
            sv.documentView = tv;
            [content addSubview:sv];
            made = 1;
        }
        BOOL code = (flags & FLAG_CODE) != 0;
        BOOL kind_changed = made == 0 && tv.isCode != code;
        if (kind_changed) {
            // Prose has no folds or completion; code turned prose drops them.
            [tv closeCompletion];
            [tv clearSnippet];
            [tv.foldable removeAllObjects];
            [tv.quiet removeAllObjects];
            tv.completionItems = nil;
            if (tv.folded.count) {
                [tv.folded removeAllObjects];
                [tv relayoutFolds];
            }
        }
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
        tv.matchColor = color_of(colors + 4 * COLOR_SELECTION_MATCH);
        tv.foldFill = color_of(colors + 4 * COLOR_FOLD_FILL);
        tv.foldText = color_of(colors + 4 * COLOR_FOLD_TEXT);
        tv.foldEdge = color_of(colors + 4 * COLOR_FOLD_EDGE);
        tv.popupFill = color_of(colors + 4 * COLOR_POPUP);
        tv.popupEdge = color_of(colors + 4 * COLOR_POPUP_EDGE);
        tv.popupPick = color_of(colors + 4 * COLOR_POPUP_PICK);
        tv.popupPickText = color_of(colors + 4 * COLOR_POPUP_PICK_TEXT);
        tv.popupShadow = color_of(colors + 4 * COLOR_POPUP_SHADOW);
        tv.snippetColor = color_of(colors + 4 * COLOR_SNIPPET_FIELD);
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
            // New text: nothing of the old one stays folded, listed or in a snippet.
            [tv closeCompletion];
            [tv clearSnippet];
            [tv.folded removeAllObjects];
            [tv.foldable removeAllObjects];
            [tv.quiet removeAllObjects];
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

static NSMutableArray<NSValue *> *ranges_of(const uint32_t *pairs, size_t n, NSUInteger length) {
    NSMutableArray<NSValue *> *out = [NSMutableArray array];
    for (size_t i = 0; i + 1 < n; i += 2) {
        if (pairs[i] < pairs[i + 1] && pairs[i + 1] <= length) [out addObject:[NSValue valueWithRange:NSMakeRange(pairs[i], pairs[i + 1] - pairs[i])]];
    }
    return out;
}

// What the language says about a code view's text, read again after each change: `folds` the
// ranges a fold marker folds and `quiet` the strings and comments, as (from, to) UTF-16 pairs;
// `words` the completions, records split by 0x1e and their fields (label, kind, detail, snippet) by
// 0x1f; `defs` the words before a name being defined, split by spaces; `flags` the `INFO_*` bits.
// An open list follows the new completions. 1 done, -1 no view.
int32_t mint_text_code_info(uint64_t handle, uint32_t slot, uint32_t flags, const uint32_t *folds, size_t nf, const uint32_t *quiet, size_t nq, const uint8_t *words, size_t nw, const uint8_t *defs, size_t nd) {
    @autoreleasepool {
        MintTextView *tv = view_in(handle, slot);
        if (!tv) return -1;
        NSUInteger length = tv.textStorage.length;
        tv.infoFlags = flags;
        tv.foldable = ranges_of(folds, nf, length);
        tv.quiet = ranges_of(quiet, nq, length);
        NSMutableArray<NSArray<NSString *> *> *items = [NSMutableArray array];
        NSString *all = string_of(words, nw);
        if (all.length) {
            for (NSString *record in [all componentsSeparatedByString:@"\x1e"]) {
                NSMutableArray<NSString *> *fields = [[record componentsSeparatedByString:@"\x1f"] mutableCopy];
                if (fields.count == 0 || [fields[0] length] == 0) continue;
                while (fields.count < 4) [fields addObject:@""];
                [items addObject:fields];
            }
        }
        tv.completionItems = items;
        NSString *d = string_of(defs, nd);
        tv.definitionWords = d.length ? [NSSet setWithArray:[d componentsSeparatedByString:@" "]] : [NSSet set];
        if (tv.completionView) [tv completeAfterTyping:NO];
        [tv refreshCodeMarks];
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
        if (mods & 4) flags |= NSEventModifierFlagOption;
        if (mods & 8) flags |= NSEventModifierFlagControl;
        NSString *chars = key == KEY_RETURN || key == KEY_ENTER ? @"\r" : key == KEY_TAB ? @"\t" : key == KEY_ESCAPE ? @"\x1b" : key == KEY_DELETE ? @"\x7f" : key == KEY_F ? @"f" : key == KEY_G ? @"g" : key == KEY_SPACE ? @" " : key == KEY_LEFT_BRACKET ? @"[" : key == KEY_RIGHT_BRACKET ? @"]" : key == KEY_I ? @"i" : key == KEY_GRAVE ? @"`" : @"";
        if (key == KEY_LEFT) chars = [NSString stringWithFormat:@"%C", (unichar)NSLeftArrowFunctionKey];
        if (key == KEY_RIGHT) chars = [NSString stringWithFormat:@"%C", (unichar)NSRightArrowFunctionKey];
        if (key == KEY_PAGE_UP) chars = [NSString stringWithFormat:@"%C", (unichar)NSPageUpFunctionKey];
        if (key == KEY_PAGE_DOWN) chars = [NSString stringWithFormat:@"%C", (unichar)NSPageDownFunctionKey];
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
        [tv eachLineIn:NSMakeRect(0, 0, 1e7, 1e7) do:^(NSUInteger number, NSUInteger start, NSRect line, CGFloat baseline) {
            // Numbers come in order, one per line shown; folded lines are skipped.
            if (number > last) shown++;
            last = number;
        }];
        out[0] = shown;
        out[1] = tv.activeLine;
        out[2] = (uint64_t)lround(tv.ruler.ruleThickness);
        return 1;
    }
}

// The other matches of the selection, as the view marks them: `out` gets (start, length) pairs.
// Returns how many there are (more than fit are counted, not copied), -1 no view.
int32_t mint_text_matches(uint64_t handle, uint32_t slot, uint64_t *out, size_t cap) {
    @autoreleasepool {
        MintTextView *tv = view_in(handle, slot);
        if (!tv) return -1;
        NSArray<NSValue *> *matches = tv.isCode ? tv.selectionMatches : @[];
        for (NSUInteger i = 0; i < matches.count && 2 * i + 1 < cap; i++) {
            out[2 * i] = matches[i].rangeValue.location;
            out[2 * i + 1] = matches[i].rangeValue.length;
        }
        return (int32_t)matches.count;
    }
}

// The start of line `line` (from 1), or NSNotFound past the end.
static NSUInteger line_start(MintTextView *tv, uint64_t line) {
    NSString *s = tv.string;
    NSUInteger at = 0;
    for (uint64_t n = 1; n < line; n++) {
        NSUInteger end = [tv lineEnd:at];
        if (end >= s.length) return NSNotFound;
        at = end + 1;
    }
    return at;
}

// The fold marker of line `line` (from 1): 1 it can fold, 2 folded, 0 none; -1 no view or line.
int32_t mint_text_marker(uint64_t handle, uint32_t slot, uint64_t line) {
    MintTextView *tv = view_in(handle, slot);
    if (!tv) return -1;
    NSUInteger start = line_start(tv, line);
    return start == NSNotFound ? -1 : [tv markerOnLine:start];
}

// Clicks the fold column of line `line` (from 1), as the pointer would: 1 folded, 2 unfolded,
// 0 nothing there to fold, -1 no view, gutter or line, or the line is hidden.
int32_t mint_text_click_fold(uint64_t handle, uint32_t slot, uint64_t line) {
    @autoreleasepool {
        MintTextView *tv = view_in(handle, slot);
        if (!tv || !tv.ruler || !tv.window) return -1;
        NSUInteger start = line_start(tv, line);
        if (start == NSNotFound) return -1;
        __block NSRect found = NSZeroRect;
        [tv eachLineIn:NSMakeRect(0, 0, 1e7, 1e7) do:^(NSUInteger number, NSUInteger at, NSRect r, CGFloat baseline) {
            if (at == start) found = r;
        }];
        if (NSIsEmptyRect(found)) return -1;
        MintLineRuler *ruler = tv.ruler;
        NSPoint in_ruler = [ruler convertPoint:[tv convertPoint:NSMakePoint(0, NSMidY(found)) toView:nil] fromView:nil];
        in_ruler.x = ruler.ruleThickness - FOLD_GUTTER / 2;
        NSPoint in_window = [ruler convertPoint:in_ruler toView:nil];
        NSEvent *ev = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown location:in_window modifierFlags:0 timestamp:0 windowNumber:tv.window.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1];
        [ruler mouseDown:ev];
        return tv.lastToggle;
    }
}

// Clicks the placeholder of the fold starting at UTF-16 offset `at`. 1 it unfolded, 0 no fold
// shows there, -1 no view.
int32_t mint_text_click_placeholder(uint64_t handle, uint32_t slot, uint64_t at) {
    @autoreleasepool {
        MintTextView *tv = view_in(handle, slot);
        if (!tv || !tv.window) return -1;
        for (NSValue *v in tv.outerFolds) {
            if (v.rangeValue.location != at) continue;
            NSRect r = [tv placeholderRect:v.rangeValue];
            NSPoint p = [tv convertPoint:NSMakePoint(NSMidX(r), NSMidY(r)) toView:nil];
            NSEvent *ev = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown location:p modifierFlags:0 timestamp:0 windowNumber:tv.window.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1];
            [tv mouseDown:ev];
            return [tv.folded containsObject:v] ? 0 : 1;
        }
        return 0;
    }
}

// The completion list: `out` gets the labels it shows, one per line (UTF-8), `picked` the picked
// entry. 1 open, 2 open but `out` is too small (`len` is the size needed), 0 closed, -1 no view.
int32_t mint_text_completions(uint64_t handle, uint32_t slot, uint8_t *out, size_t cap, uint64_t *len, uint64_t *picked) {
    @autoreleasepool {
        MintTextView *tv = view_in(handle, slot);
        if (!tv) return -1;
        if (!tv.completionView) return 0;
        NSMutableArray<NSString *> *labels = [NSMutableArray array];
        for (MintOption *o in tv.options) [labels addObject:o.detail.length ? [NSString stringWithFormat:@"%@ %@", o.label, o.detail] : o.label];
        NSData *d = [[labels componentsJoinedByString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding];
        *len = d.length;
        *picked = (uint64_t)tv.selectedOption;
        if (d.length > cap) return 2;
        if (d.length) memcpy(out, d.bytes, d.length);
        return 1;
    }
}

// Clicks entry `index` of the completion list. 1 taken, 0 no list or no such entry, -1 no view.
int32_t mint_text_click_completion(uint64_t handle, uint32_t slot, uint64_t index) {
    @autoreleasepool {
        MintTextView *tv = view_in(handle, slot);
        if (!tv) return -1;
        MintCompletionView *list = tv.completionView;
        if (!list || !tv.window || (NSInteger)index < list.top || (NSInteger)index >= list.top + list.rowsShown || index >= tv.options.count) return 0;
        NSPoint p = [list convertPoint:NSMakePoint(10, 1 + ((NSInteger)index - list.top + 0.5) * list.rowHeight) toView:nil];
        NSEvent *ev = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown location:p modifierFlags:0 timestamp:0 windowNumber:tv.window.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1];
        [list mouseDown:ev];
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
        NSRect area = v.bounds;
        // With the completion list open, the window's views around the editor and the list.
        if (tv.completionView && tv.completionView.superview) {
            NSView *root = tv.completionView.superview;
            area = NSInsetRect(NSUnionRect([v convertRect:v.bounds toView:root], tv.completionView.frame), -8, -8);
            v = root;
        }
        NSBitmapImageRep *rep = [v bitmapImageRepForCachingDisplayInRect:area];
        if (!rep) return 0;
        [v cacheDisplayInRect:area toBitmapImageRep:rep];
        NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        return [png writeToFile:string_of(path, n) atomically:YES] ? 1 : 0;
    }
}
