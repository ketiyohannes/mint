// The note editor: a rich NSTextView in a slot of the view host (host_darwin.h). Owned by U8.
//
// AppKit gives the typing (IME, undo, selection, spell check); `ui/note_editor.blood` stays in
// charge of what the note means. The body travels both ways as JSON paragraphs (`NoteLine` in
// `ui/note_html.blood`): each paragraph with its kind, alignment, code block and the quotes and
// list items around it, and its text as runs of marks, formulas and line breaks.
//
// In the text storage:
//   - every paragraph ends in "\n", the last one included. That final "\n" is never deleted and
//     the caret never goes past it, so every paragraph owns a terminator;
//   - a paragraph's block (`MintPara`) is an attribute of its terminator only, so typing never
//     carries it into another paragraph;
//   - marks (`MintMarks`, the `NOTE_MARK_*` bits) and links (`MintHref`) are attributes of the
//     characters; fonts, colours and paragraph styles are derived from them (`restyle`), never
//     read back;
//   - a formula is an attachment character holding its TeX. Blood lays formulas out with
//     `math.tex` and hands the glyphs and rules over (`mint_note_formula`); the cell draws them.
// Everything here runs on the main thread, from the window loop.
#import "host_darwin.h"
#import <CoreText/CoreText.h>

// Event bits `mint_note_poll` returns. Keep in step with `NOTE_EV_*` in ui/note_editor.blood.
enum {
    EV_CHANGED = 1,
    EV_STATE = 2,
    EV_MATH = 4,
    EV_WANT = 8,
    EV_LINK = 16,
    EV_FOCUS = 32,
    EV_BLUR = 64,
};

// Marks, as `NOTE_MARK_*` in ui/note_html.blood.
enum {
    MARK_BOLD = 1,
    MARK_CODE = 2,
    MARK_ITALIC = 4,
    MARK_STRIKE = 8,
    MARK_UNDERLINE = 16,
    MARK_HIGHLIGHT = 32,
    MARK_SUB = 64,
    MARK_SUP = 128,
    MARK_ALL = 255,
};

// What is active at the caret, as `mint_note_active` reports it. The low byte is the marks.
// Keep in step with `NOTE_ACTIVE_*` in ui/note_editor.blood.
enum {
    ACT_H1 = 1 << 8,
    ACT_H2 = 1 << 9,
    ACT_H3 = 1 << 10,
    ACT_BULLET = 1 << 11,
    ACT_ORDERED = 1 << 12,
    ACT_TASK = 1 << 13,
    ACT_QUOTE = 1 << 14,
    ACT_CODE_BLOCK = 1 << 15,
    ACT_LINK = 1 << 16,
    ACT_CENTER = 1 << 17,
    ACT_RIGHT = 1 << 18,
    ACT_UNDO = 1 << 19,
    ACT_REDO = 1 << 20,
};

// Commands `mint_note_command` applies. Keep in step with `note_command_code` in ui/note_editor.blood.
enum {
    CMD_UNDO = 1,
    CMD_REDO = 2,
    CMD_HEADING = 3,
    CMD_MARK = 4,
    CMD_BULLET = 5,
    CMD_ORDERED = 6,
    CMD_TASK = 7,
    CMD_QUOTE = 8,
    CMD_CODE_BLOCK = 9,
    CMD_INSERT_MATH = 10,
    CMD_SET_MATH = 11,
    CMD_LEAVE_MATH = 12,
    CMD_RULE = 13,
    CMD_LINK = 14,
    CMD_UNLINK = 15,
    CMD_ALIGN = 16,
    CMD_CLEAR = 17,
    CMD_FOCUS = 18,
};

enum {
    KEY_RETURN = 36,
    KEY_TAB = 48,
    KEY_DELETE = 51,
    KEY_ESCAPE = 53,
    KEY_ENTER = 76,
};

static NSString *const MintParaKey = @"MintPara";
static NSString *const MintMarksKey = @"MintMarks";
static NSString *const MintHrefKey = @"MintHref";
static const unichar ATTACHMENT = 0xFFFC;
static const unichar LINE_BREAK = 0x2028;

// --- Theme ------------------------------------------------------------------------------------

// The look the views draw in, set by `mint_note_mount`.
static struct {
    CGFloat size;
    CGFloat code_size;
    CGFloat inset_x;
    CGFloat inset_y;
    NSColor *fg, *fg2, *muted, *caret, *selection, *border, *border_strong, *code_bg, *code_inline, *highlight, *math_selected;
    // Font files; nil means the system's face.
    NSString *regular, *semibold, *italic, *mono;
} look;

static NSColor *color_at(const float *c) {
    return [NSColor colorWithSRGBRed:c[0] green:c[1] blue:c[2] alpha:c[3]];
}

// The font in file `path`, read once; NULL for an empty path or a file Core Text cannot read.
// Fonts are made from their files, not looked up by name: the bundled weights of a family are
// instances of one variable font and share a PostScript name, so a lookup would find one weight.
static CGFontRef font_file(NSString *path) {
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

static NSFont *font_named(NSString *path, CGFloat size, NSFontWeight fallback_weight, BOOL italic, BOOL mono) {
    CGFontRef file = font_file(path);
    NSFont *f = file ? (__bridge_transfer NSFont *)CTFontCreateWithGraphicsFont(file, size, NULL, NULL) : nil;
    if (f) return f;
    if (mono) return [NSFont monospacedSystemFontOfSize:size weight:fallback_weight];
    f = [NSFont systemFontOfSize:size weight:fallback_weight];
    if (italic) f = [NSFontManager.sharedFontManager convertFont:f toHaveTrait:NSItalicFontMask];
    return f;
}

// The face of text with `marks` at `size`; `strong` for headings, which are semibold already.
static NSFont *face(uint64_t marks, CGFloat size, BOOL strong, BOOL code_block) {
    if (code_block || (marks & MARK_CODE)) return font_named(look.mono, code_block ? size : size * 0.88, NSFontWeightRegular, NO, YES);
    BOOL bold = strong || (marks & MARK_BOLD);
    BOOL italic = (marks & MARK_ITALIC) != 0;
    if (italic && !bold) return font_named(look.italic, size, NSFontWeightRegular, YES, NO);
    NSFont *f = bold ? font_named(look.semibold, size, NSFontWeightSemibold, NO, NO) : font_named(look.regular, size, NSFontWeightRegular, NO, NO);
    if (italic) {
        NSFont *slanted = [NSFontManager.sharedFontManager convertFont:f toHaveTrait:NSItalicFontMask];
        if (slanted) f = slanted;
    }
    return f;
}

// --- Blocks -----------------------------------------------------------------------------------

@interface MintLevel : NSObject <NSCopying>
@property(nonatomic, copy) NSString *kind;
@property(nonatomic) uint64_t group;
@property(nonatomic) uint64_t item;
@property(nonatomic) BOOL checked;
@property(nonatomic) uint64_t start;
@end

@implementation MintLevel
- (id)copyWithZone:(NSZone *)zone {
    MintLevel *l = [[MintLevel allocWithZone:zone] init];
    l.kind = self.kind;
    l.group = self.group;
    l.item = self.item;
    l.checked = self.checked;
    l.start = self.start;
    return l;
}
- (BOOL)isEqual:(id)o {
    if (![o isKindOfClass:MintLevel.class]) return NO;
    MintLevel *l = o;
    return [l.kind isEqualToString:self.kind] && l.group == self.group && l.item == self.item && l.checked == self.checked && l.start == self.start;
}
- (NSUInteger)hash { return self.kind.hash ^ (NSUInteger)(self.group * 31 + self.item); }
- (BOOL)isList { return ![self.kind isEqualToString:@"quote"]; }
@end

// A paragraph's block: what kind it is and what it sits in. Treated as immutable once stored.
@interface MintPara : NSObject <NSCopying>
@property(nonatomic, copy) NSString *kind;
@property(nonatomic, copy) NSString *align;
@property(nonatomic, copy) NSString *lang;
@property(nonatomic) uint64_t block;
@property(nonatomic, copy) NSArray<MintLevel *> *levels;
@end

@implementation MintPara
+ (MintPara *)plain {
    MintPara *p = [[MintPara alloc] init];
    p.kind = @"p";
    p.align = @"";
    p.lang = @"";
    p.levels = @[];
    return p;
}
- (id)copyWithZone:(NSZone *)zone {
    MintPara *p = [[MintPara allocWithZone:zone] init];
    p.kind = self.kind;
    p.align = self.align;
    p.lang = self.lang;
    p.block = self.block;
    NSMutableArray *ls = [NSMutableArray array];
    for (MintLevel *l in self.levels) [ls addObject:[l copy]];
    p.levels = ls;
    return p;
}
- (BOOL)isEqual:(id)o {
    if (![o isKindOfClass:MintPara.class]) return NO;
    MintPara *p = o;
    return [p.kind isEqualToString:self.kind] && [p.align isEqualToString:self.align] && [p.lang isEqualToString:self.lang] && p.block == self.block && [p.levels isEqualToArray:self.levels];
}
- (NSUInteger)hash { return self.kind.hash ^ self.levels.count ^ (NSUInteger)self.block; }
- (BOOL)isHeading { return [self.kind isEqualToString:@"h1"] || [self.kind isEqualToString:@"h2"] || [self.kind isEqualToString:@"h3"]; }
- (BOOL)isCode { return [self.kind isEqualToString:@"code"]; }
- (BOOL)isRule { return [self.kind isEqualToString:@"hr"]; }
// The depth of the innermost list level, or -1.
- (NSInteger)listDepth {
    for (NSInteger i = (NSInteger)self.levels.count - 1; i >= 0; i--) {
        if ([self.levels[i] isList]) return i;
    }
    return -1;
}
- (NSInteger)quoteDepth {
    for (NSInteger i = (NSInteger)self.levels.count - 1; i >= 0; i--) {
        if (![self.levels[i] isList]) return i;
    }
    return -1;
}
- (BOOL)checkedTask {
    for (MintLevel *l in self.levels) {
        if ([l.kind isEqualToString:@"task"] && l.checked) return YES;
    }
    return NO;
}
@end

// --- Formulas ---------------------------------------------------------------------------------

// A formula laid out by Blood: its extent around the baseline and what to draw, as floats of
// (kind, x, y, a, b): glyph (0, x, y, size, codepoint), rule (1, x, y, width, height); baseline-
// relative, y up.
@interface MintFormula : NSObject
@property(nonatomic) CGFloat width, ascent, descent;
@property(nonatomic, strong) NSData *items;
@property(nonatomic) BOOL bad;
@end
@implementation MintFormula
@end

static NSMutableDictionary<NSString *, MintFormula *> *formulas(void) {
    static NSMutableDictionary *d;
    if (!d) d = [NSMutableDictionary dictionary];
    return d;
}

static NSString *formula_key(NSString *latex, BOOL display) {
    return [NSString stringWithFormat:@"%d|%@", display ? 1 : 0, latex];
}

@class MintNoteView;
static NSMutableSet<NSString *> *wanted_formulas(void) {
    static NSMutableSet *s;
    if (!s) s = [NSMutableSet set];
    return s;
}

@interface MintMath : NSTextAttachment
@property(nonatomic, copy) NSString *latex;
@property(nonatomic) BOOL display;
@property(nonatomic) BOOL selected;
@end

@interface MintMathCell : NSTextAttachmentCell
@end

@interface MintRule : NSTextAttachment
@end

@interface MintRuleCell : NSTextAttachmentCell
@end

@implementation MintMath
- (instancetype)initWithLatex:(NSString *)latex display:(BOOL)display {
    self = [super initWithData:nil ofType:nil];
    self.latex = latex;
    self.display = display;
    self.attachmentCell = [[MintMathCell alloc] init];
    return self;
}
@end

// What an empty formula shows, as the original renders `\square`.
static NSString *shown_latex(NSString *latex) {
    return latex.length ? latex : @"\\square";
}

static MintFormula *layout_of(MintMath *m) {
    NSString *key = formula_key(shown_latex(m.latex), m.display);
    MintFormula *f = formulas()[key];
    if (!f) [wanted_formulas() addObject:key];
    return f;
}

static NSDictionary *source_attrs(void) {
    return @{ NSFontAttributeName : font_named(look.mono, look.size * 0.88, NSFontWeightRegular, NO, YES), NSForegroundColorAttributeName : look.muted ?: NSColor.grayColor };
}

@implementation MintMathCell
- (MintMath *)math { return (MintMath *)self.attachment; }

// A formula Blood has not laid out yet, or one that does not parse, shows its source.
- (NSSize)sourceSize {
    NSString *src = [NSString stringWithFormat:(self.math.display ? @"$$%@$$" : @"$%@$"), self.math.latex];
    return [src sizeWithAttributes:source_attrs()];
}

- (NSRect)cellFrameForTextContainer:(NSTextContainer *)container proposedLineFragment:(NSRect)line glyphPosition:(NSPoint)position characterIndex:(NSUInteger)index {
    MintFormula *f = layout_of(self.math);
    CGFloat pad = 2.0;
    CGFloat w, up, down;
    if (f && !f.bad) {
        w = f.width + 2 * pad;
        up = f.ascent;
        down = f.descent;
    } else {
        NSSize s = [self sourceSize];
        w = s.width + 2 * pad;
        up = s.height * 0.8;
        down = s.height * 0.2;
    }
    if (self.math.display) {
        // A display formula takes a line of its own, as the original's block formula does.
        CGFloat full = line.size.width - 2 * container.lineFragmentPadding - 1.0;
        w = MAX(w, full);
        up += look.size * 0.6;
        down += look.size * 0.6;
    }
    return NSMakeRect(0, -down, w, up + down);
}

- (void)drawWithFrame:(NSRect)frame inView:(NSView *)view {
    MintMath *m = self.math;
    if (m.selected && look.math_selected) {
        [look.math_selected setFill];
        [[NSBezierPath bezierPathWithRoundedRect:frame xRadius:4 yRadius:4] fill];
    }
    MintFormula *f = layout_of(m);
    BOOL flipped = view.isFlipped;
    if (!f || f.bad) {
        NSString *src = [NSString stringWithFormat:(m.display ? @"$$%@$$" : @"$%@$"), m.latex];
        NSSize s = [src sizeWithAttributes:source_attrs()];
        NSPoint at = NSMakePoint(NSMidX(frame) - (m.display ? s.width / 2 : NSWidth(frame) / 2 - 2), NSMidY(frame) - s.height / 2);
        [src drawAtPoint:at withAttributes:source_attrs()];
        return;
    }
    CGFloat x0 = m.display ? NSMidX(frame) - f.width / 2 : NSMinX(frame) + 2.0;
    // The baseline: `descent` above the bottom (plus the display margin).
    CGFloat margin = m.display ? look.size * 0.6 : 0.0;
    CGFloat base = flipped ? NSMaxY(frame) - f.descent - margin : NSMinY(frame) + f.descent + margin;
    const float *it = f.items.bytes;
    size_t n = f.items.length / sizeof(float);
    NSColor *ink = look.fg ?: NSColor.textColor;
    // Text runs (`\text{}`) set each character after the one before, from where the run starts.
    CGFloat penX = x0, penY = 0;
    for (size_t i = 0; i + 4 < n; i += 5) {
        int kind = (int)it[i];
        CGFloat x = x0 + it[i + 1];
        CGFloat y = it[i + 2];
        if (kind == 3) {
            penX = x;
            penY = y;
        }
        if (kind == 0 || kind == 2 || kind == 3) {
            uint32_t cp = (uint32_t)it[i + 4];
            CGFloat size = it[i + 3];
            NSString *ch = cp > 0xFFFF ? [[NSString alloc] initWithBytes:&cp length:4 encoding:NSUTF32LittleEndianStringEncoding] : [NSString stringWithFormat:@"%C", (unichar)cp];
            if (!ch) continue;
            BOOL text = kind != 0;
            NSFont *font = text ? face(0, size, NO, NO) : ([NSFont fontWithName:@"STIXTwoMath-Regular" size:size] ?: [NSFont systemFontOfSize:size]);
            NSDictionary *a = @{ NSFontAttributeName : font, NSForegroundColorAttributeName : ink };
            CGFloat gx = text ? penX : x, by = text ? penY : y;
            // drawAtPoint puts the line's top (flipped) or bottom at the point; place by baseline.
            CGFloat gy = flipped ? base - by - font.ascender : base + by + font.descender;
            [ch drawAtPoint:NSMakePoint(gx, gy) withAttributes:a];
            if (text) penX += [ch sizeWithAttributes:a].width;
        } else {
            CGFloat w = MAX(it[i + 3], 0.6), h = MAX(it[i + 4], 0.6);
            CGFloat ry = flipped ? base - y - h : base + y;
            [ink setFill];
            NSRectFill(NSMakeRect(x, ry, w, h));
        }
    }
}

- (BOOL)wantsToTrackMouse { return NO; }
@end

@implementation MintRule
- (instancetype)initRule {
    self = [super initWithData:nil ofType:nil];
    self.attachmentCell = [[MintRuleCell alloc] init];
    return self;
}
@end

@implementation MintRuleCell
- (NSRect)cellFrameForTextContainer:(NSTextContainer *)container proposedLineFragment:(NSRect)line glyphPosition:(NSPoint)position characterIndex:(NSUInteger)index {
    CGFloat full = line.size.width - 2 * container.lineFragmentPadding - 1.0;
    // `hr { margin: 1.2em 0 }`.
    CGFloat h = look.size * 2.4 + 1.0;
    return NSMakeRect(0, -look.size * 0.3, MAX(full, 10.0), h);
}
- (void)drawWithFrame:(NSRect)frame inView:(NSView *)view {
    [(look.border_strong ?: NSColor.gridColor) setFill];
    NSRectFill(NSMakeRect(NSMinX(frame), floor(NSMidY(frame)), NSWidth(frame), 1.0));
}
- (BOOL)wantsToTrackMouse { return NO; }
@end

// --- Paragraph index --------------------------------------------------------------------------

// One paragraph of the text, as the drawing and the commands need it.
@interface MintParaInfo : NSObject
@property(nonatomic) NSRange range;  // with its terminator
@property(nonatomic, strong) MintPara *para;
// For each level that starts an item here, its marker: "•", "◦", "▪", "3.", or "[ ]" / "[x]".
@property(nonatomic, strong) NSDictionary<NSNumber *, NSString *> *markers;
@property(nonatomic) BOOL firstOfQuote, lastOfQuote, firstOfCode, lastOfCode, lastOfList;
@end
@implementation MintParaInfo
@end

// --- Indents ----------------------------------------------------------------------------------

// How far a level indents its text: `ul, ol { padding-left: 1.4em }`, a task list's checkbox and
// gap, `blockquote { padding-left: 12px; border-left: 2px }`.
static CGFloat level_indent(MintLevel *l) {
    if ([l.kind isEqualToString:@"quote"]) return 14.0;
    if ([l.kind isEqualToString:@"task"]) return look.size * 0.1 + 14.0 + 8.0;
    return look.size * 1.4;
}

static CGFloat indent_to(MintPara *p, NSUInteger depth) {
    CGFloat x = 0;
    for (NSUInteger i = 0; i < depth && i < p.levels.count; i++) x += level_indent(p.levels[i]);
    return x;
}

// --- The view ---------------------------------------------------------------------------------

@interface MintNoteLayout : NSLayoutManager
@property(nonatomic, weak) MintNoteView *note;
@end

@interface MintNoteView : NSTextView <NSTextStorageDelegate>
@property(nonatomic) uint32_t events;
@property(nonatomic) uint64_t loadSeq;
@property(nonatomic) uint64_t nextId;
@property(nonatomic, strong) NSUndoManager *undo;
@property(nonatomic, strong) NSArray<MintParaInfo *> *paras;
// Marks a toolbar toggle set at a caret, until the caret moves; -1 when none.
@property(nonatomic) int64_t storedMarks;
@property(nonatomic) uint64_t lastActive;
@property(nonatomic, weak) MintMath *selectedMath;
@property(nonatomic, copy) NSString *openLink;
@property(nonatomic) BOOL settingSelection;
@property(nonatomic) BOOL restyling;
// An edit made here, already in the shape it should have: the join rule leaves it alone.
@property(nonatomic) BOOL internalEdit;
// The source box of the selected formula, while one is selected.
@property(nonatomic, strong) NSTextField *mathField;
@end

@interface MintMathFieldDelegate : NSObject <NSTextFieldDelegate>
@property(nonatomic, weak) MintNoteView *note;
@end

@interface MintNoteDelegate : NSObject <NSTextViewDelegate>
@end

static MintNoteDelegate *note_delegate(void) {
    static MintNoteDelegate *d;
    if (!d) d = [[MintNoteDelegate alloc] init];
    return d;
}

@implementation MintNoteView

// A new event wakes the window loop, which reads the events on its next turn: not every change
// comes with input that would wake it (a drop, an autocorrection, a menu command).
- (void)setEvents:(uint32_t)events {
    if (events & ~_events) mint_wake_poke();
    _events = events;
}

- (uint64_t)takeId { return self.nextId++; }

- (NSTextStorage *)ts { return self.textStorage; }

- (NSString *)str { return self.textStorage.string; }

// The terminator of the paragraph holding `at`.
- (NSUInteger)terminatorFor:(NSUInteger)at {
    NSString *s = self.str;
    NSUInteger n = s.length;
    if (n == 0) return 0;
    if (at >= n) return n - 1;
    NSRange r = [s rangeOfString:@"\n" options:0 range:NSMakeRange(at, n - at)];
    return r.location == NSNotFound ? n - 1 : r.location;
}

- (NSRange)paragraphAt:(NSUInteger)at {
    NSUInteger end = [self terminatorFor:at];
    NSString *s = self.str;
    NSUInteger start = at > end ? end : at;
    while (start > 0 && [s characterAtIndex:start - 1] != '\n') start--;
    return NSMakeRange(start, end + 1 - start);
}

- (MintPara *)paraAtTerminator:(NSUInteger)t {
    if (t >= self.ts.length) return [MintPara plain];
    MintPara *p = [self.ts attribute:MintParaKey atIndex:t effectiveRange:NULL];
    return p ?: [MintPara plain];
}

- (MintPara *)paraAt:(NSUInteger)at { return [self paraAtTerminator:[self terminatorFor:at]]; }

// The paragraphs the selection touches, as terminator indexes.
- (NSArray<NSNumber *> *)selectedTerminators {
    NSRange sel = self.selectedRange;
    NSMutableArray *out = [NSMutableArray array];
    NSUInteger at = sel.location;
    NSUInteger end = NSMaxRange(sel);
    while (YES) {
        NSUInteger t = [self terminatorFor:at];
        [out addObject:@(t)];
        if (t + 1 >= self.ts.length || t + 1 > end || (sel.length > 0 && t + 1 == end)) break;
        at = t + 1;
    }
    return out;
}

// --- Styling ---

- (NSParagraphStyle *)styleFor:(MintParaInfo *)info size:(CGFloat *)outSize {
    MintPara *p = info.para;
    NSMutableParagraphStyle *ps = [[NSMutableParagraphStyle alloc] init];
    CGFloat size = look.size;
    CGFloat line = 1.7;
    CGFloat before = 0, after = 0;
    if ([p.kind isEqualToString:@"h1"]) size *= 1.55;
    else if ([p.kind isEqualToString:@"h2"]) size *= 1.28;
    else if ([p.kind isEqualToString:@"h3"]) size *= 1.08;
    else if (p.isCode) size = look.code_size;
    BOOL inList = p.listDepth >= 0;
    if (p.isHeading) {
        line = 1.3;
        before = size * 1.0;
        after = size * 0.35;
    } else if (p.isCode) {
        line = 1.5;
        if (info.firstOfCode) before = look.size * 0.6 + 10.0;
        if (info.lastOfCode) after = look.size * 0.6 + 10.0;
    } else if (!p.isRule) {
        // `p { margin-bottom: .6em }`, none inside a list item.
        after = inList ? 0 : look.size * 0.6;
    }
    if (info.lastOfList) after = MAX(after, look.size * 0.6);
    if (info.firstOfQuote) before = MAX(before, look.size * 0.6);
    if (info.lastOfQuote) after = MAX(after, look.size * 0.6);
    CGFloat indent = indent_to(p, p.levels.count);
    if (p.isCode) indent += 12.0;
    ps.firstLineHeadIndent = indent;
    ps.headIndent = indent;
    ps.tailIndent = p.isCode ? -12.0 : 0;
    ps.minimumLineHeight = ps.maximumLineHeight = round(size * line);
    ps.paragraphSpacingBefore = before;
    ps.paragraphSpacing = after;
    if ([p.align isEqualToString:@"center"]) ps.alignment = NSTextAlignmentCenter;
    else if ([p.align isEqualToString:@"right"]) ps.alignment = NSTextAlignmentRight;
    else if ([p.align isEqualToString:@"justify"]) ps.alignment = NSTextAlignmentJustified;
    else ps.alignment = NSTextAlignmentNatural;
    *outSize = size;
    return ps;
}

// The look of text with `marks` and `href` in paragraph `info`.
- (NSDictionary *)visualFor:(MintParaInfo *)info marks:(uint64_t)marks href:(NSString *)href style:(NSParagraphStyle *)ps size:(CGFloat)size {
    MintPara *p = info.para;
    NSMutableDictionary *a = [NSMutableDictionary dictionary];
    CGFloat sz = size;
    if (marks & (MARK_SUB | MARK_SUP)) sz = size * 0.83;
    NSFont *font = face(p.isCode ? 0 : marks, sz, p.isHeading, p.isCode);
    a[NSFontAttributeName] = font;
    a[NSParagraphStyleAttributeName] = ps;
    BOOL checked = p.checkedTask;
    NSColor *ink = checked ? look.muted : (p.quoteDepth >= 0 ? look.fg2 : look.fg);
    a[NSForegroundColorAttributeName] = ink ?: NSColor.textColor;
    // Centre the glyphs in the line: AppKit puts a fixed line's extra height above the text.
    NSFont *body = face(0, size, p.isHeading, p.isCode);
    CGFloat base = MAX(0.0, (ps.minimumLineHeight - (body.ascender - body.descender)) / 2.0);
    if (!p.isCode) {
        if (marks & MARK_SUP) base += size * 0.33;
        if (marks & MARK_SUB) base -= size * 0.2;
    }
    if (base != 0) a[NSBaselineOffsetAttributeName] = @(base);
    if (!p.isCode) {
        if (marks & MARK_HIGHLIGHT) a[NSBackgroundColorAttributeName] = look.highlight;
        else if (marks & MARK_CODE) a[NSBackgroundColorAttributeName] = look.code_inline;
        BOOL underline = (marks & MARK_UNDERLINE) || href.length > 0;
        if (underline) a[NSUnderlineStyleAttributeName] = @(NSUnderlineStyleSingle);
        if ((marks & MARK_STRIKE) || checked) a[NSStrikethroughStyleAttributeName] = @(NSUnderlineStyleSingle);
    }
    return a;
}

// Rebuilds the paragraph index: ranges, blocks, list markers and the edges of quotes, code
// blocks and lists.
- (void)reindex {
    NSString *s = self.str;
    NSMutableArray<MintParaInfo *> *out = [NSMutableArray array];
    NSUInteger at = 0, n = s.length;
    while (at < n) {
        NSRange line = [s rangeOfString:@"\n" options:0 range:NSMakeRange(at, n - at)];
        NSUInteger t = line.location == NSNotFound ? n - 1 : line.location;
        MintParaInfo *info = [[MintParaInfo alloc] init];
        info.range = NSMakeRange(at, t + 1 - at);
        info.para = [self paraAtTerminator:t];
        [out addObject:info];
        at = t + 1;
    }
    // Markers: an item's marker sits on its first paragraph; an ordered item counts the items of
    // its list before it.
    NSMutableDictionary<NSNumber *, NSNumber *> *counts = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSNumber *, NSNumber *> *lastItem = [NSMutableDictionary dictionary];
    for (NSUInteger i = 0; i < out.count; i++) {
        MintParaInfo *info = out[i];
        MintPara *p = info.para;
        MintPara *prev = i > 0 ? out[i - 1].para : nil;
        MintPara *next = i + 1 < out.count ? out[i + 1].para : nil;
        NSMutableDictionary *markers = [NSMutableDictionary dictionary];
        NSUInteger listNesting = 0;
        for (NSUInteger d = 0; d < p.levels.count; d++) {
            MintLevel *l = p.levels[d];
            if (![l isList]) continue;
            NSNumber *g = @(l.group);
            BOOL starts = !lastItem[g] || lastItem[g].unsignedLongLongValue != l.item;
            // The same item continues only from the paragraph just before in the same list.
            if (!starts && prev && (prev.levels.count <= d || prev.levels[d].group != l.group)) starts = prev.levels.count <= d;
            if (starts) {
                NSUInteger k = counts[g].unsignedIntegerValue;
                counts[g] = @(k + 1);
                lastItem[g] = @(l.item);
                NSString *m;
                if ([l.kind isEqualToString:@"ordered"]) m = [NSString stringWithFormat:@"%llu.", l.start + k];
                else if ([l.kind isEqualToString:@"task"]) m = l.checked ? @"[x]" : @"[ ]";
                else m = listNesting % 3 == 0 ? @"•" : listNesting % 3 == 1 ? @"◦" : @"▪";
                markers[@(d)] = m;
            }
            listNesting++;
        }
        info.markers = markers;
        NSInteger qd = p.quoteDepth;
        if (qd >= 0) {
            uint64_t g = p.levels[qd].group;
            info.firstOfQuote = !(prev && prev.levels.count > (NSUInteger)qd && prev.levels[qd].group == g);
            info.lastOfQuote = !(next && next.levels.count > (NSUInteger)qd && next.levels[qd].group == g);
        }
        if (p.isCode) {
            info.firstOfCode = !(prev && prev.isCode && prev.block == p.block && [prev.levels isEqualToArray:p.levels]);
            info.lastOfCode = !(next && next.isCode && next.block == p.block && [next.levels isEqualToArray:p.levels]);
        }
        NSInteger ld = p.listDepth;
        if (ld >= 0) {
            NSInteger outer = -1;
            for (NSInteger d = 0; d <= ld; d++) {
                if ([p.levels[d] isList]) {
                    outer = d;
                    break;
                }
            }
            uint64_t g = p.levels[outer].group;
            info.lastOfList = !(next && next.levels.count > (NSUInteger)outer && next.levels[outer].group == g);
        }
    }
    self.paras = out;
}

- (MintParaInfo *)infoAt:(NSUInteger)at {
    for (MintParaInfo *info in self.paras) {
        if (at < NSMaxRange(info.range)) return info;
    }
    return self.paras.lastObject;
}

// Derives fonts, colours and paragraph styles of `range` (whole paragraphs) from its blocks and
// marks. Keeps the meaning attributes as they are.
- (void)restyle:(NSRange)range {
    NSTextStorage *ts = self.ts;
    if (ts.length == 0) return;
    self.restyling = YES;
    for (MintParaInfo *info in self.paras) {
        if (NSMaxRange(info.range) <= range.location) continue;
        if (info.range.location >= NSMaxRange(range)) break;
        CGFloat size = look.size;
        NSParagraphStyle *ps = [self styleFor:info size:&size];
        NSRange r = info.range;
        [ts enumerateAttributesInRange:r options:0 usingBlock:^(NSDictionary *attrs, NSRange run, __unused BOOL *stop) {
            uint64_t marks = [attrs[MintMarksKey] unsignedLongLongValue];
            NSString *href = attrs[MintHrefKey];
            NSMutableDictionary *a = [[self visualFor:info marks:marks href:href style:ps size:size] mutableCopy];
            for (NSString *k in @[ MintParaKey, MintMarksKey, MintHrefKey, NSAttachmentAttributeName ]) {
                if (attrs[k]) a[k] = attrs[k];
            }
            [ts setAttributes:a range:run];
        }];
    }
    self.restyling = NO;
}

- (void)restyleAll {
    [self reindex];
    [self restyle:NSMakeRange(0, self.ts.length)];
    [self setNeedsDisplay:YES];
}

// --- Text storage processing ---

- (void)textStorage:(NSTextStorage *)ts didProcessEditing:(NSTextStorageEditActions)mask range:(NSRange)edited changeInLength:(NSInteger)delta {
    if (self.restyling) return;
    NSString *s = ts.string;
    NSUInteger n = s.length;
    if (n == 0) return;
    // A "\n" that came in by typing or pasting takes the block of the paragraph it split.
    if (mask & NSTextStorageEditedCharacters) {
        NSUInteger end = MIN(NSMaxRange(edited), n);
        for (NSUInteger i = edited.location; i < end; i++) {
            if ([s characterAtIndex:i] != '\n' || [ts attribute:MintParaKey atIndex:i effectiveRange:NULL]) continue;
            NSUInteger t = i + 1 < n ? [self terminatorFor:i + 1] : i;
            MintPara *p = t != i ? [self paraAtTerminator:t] : [MintPara plain];
            [ts addAttribute:MintParaKey value:p range:NSMakeRange(i, 1)];
        }
    }
    [self reindex];
    NSUInteger from = edited.location > 0 ? edited.location - 1 : 0;
    NSRange para = [self paragraphAt:MIN(from, n - 1)];
    NSRange last = [self paragraphAt:MIN(NSMaxRange(edited), n - 1)];
    [self restyle:NSUnionRange(para, last)];
}

// --- Editing ---

// Replaces `range` with `text` as one undoable edit.
- (void)replace:(NSRange)range withAttributed:(NSAttributedString *)text {
    BOOL was = self.internalEdit;
    self.internalEdit = YES;
    BOOL ok = [self shouldChangeTextInRange:range replacementString:text.string];
    self.internalEdit = was;
    if (!ok) return;
    [self.ts replaceCharactersInRange:range withAttributedString:text];
    [self didChangeText];
}

// Sets the blocks of the paragraphs ending at `terminators` as one undoable change.
- (void)setParas:(NSArray<MintPara *> *)paras at:(NSArray<NSNumber *> *)terminators {
    if (terminators.count == 0) return;
    NSUInteger lo = terminators.firstObject.unsignedIntegerValue, hi = lo;
    for (NSNumber *t in terminators) {
        lo = MIN(lo, t.unsignedIntegerValue);
        hi = MAX(hi, t.unsignedIntegerValue);
    }
    NSRange span = NSMakeRange(lo, hi + 1 - lo);
    if (![self shouldChangeTextInRange:span replacementString:nil]) return;
    [self.ts beginEditing];
    for (NSUInteger i = 0; i < terminators.count; i++) {
        [self.ts addAttribute:MintParaKey value:paras[i] range:NSMakeRange(terminators[i].unsignedIntegerValue, 1)];
    }
    // The paragraphs between change shape too (markers, spacing), so the span is restyled whole.
    [self.ts edited:NSTextStorageEditedAttributes range:[self.str paragraphRangeForRange:span] changeInLength:0];
    [self.ts endEditing];
    [self didChangeText];
    [self restyleAll];
}

- (NSDictionary *)typingFor:(NSUInteger)at marks:(uint64_t)marks href:(NSString *)href {
    MintParaInfo *info = [self infoAt:at];
    if (!info) return self.typingAttributes;
    CGFloat size = look.size;
    NSParagraphStyle *ps = [self styleFor:info size:&size];
    NSMutableDictionary *a = [[self visualFor:info marks:marks href:href style:ps size:size] mutableCopy];
    if (marks) a[MintMarksKey] = @(marks);
    if (href.length) a[MintHrefKey] = href;
    return a;
}

// Marks and link the next typed character takes: those of the character before the caret in
// its paragraph, else of the one after, as the original's editor does.
- (void)refreshTyping {
    NSRange sel = self.selectedRange;
    NSUInteger at = sel.location;
    NSRange para = [self paragraphAt:at];
    uint64_t marks = 0;
    NSString *href = nil;
    NSUInteger from = NSNotFound;
    if (at > para.location) from = at - 1;
    else if (at < NSMaxRange(para) - 1) from = at;
    if (from != NSNotFound && [self.str characterAtIndex:from] != ATTACHMENT) {
        marks = [[self.ts attribute:MintMarksKey atIndex:from effectiveRange:NULL] unsignedLongLongValue];
        href = [self.ts attribute:MintHrefKey atIndex:from effectiveRange:NULL];
    }
    if (self.storedMarks >= 0) marks = (uint64_t)self.storedMarks;
    self.typingAttributes = [self typingFor:at marks:marks href:href];
}

- (void)setSelectedRanges:(NSArray<NSValue *> *)ranges affinity:(NSSelectionAffinity)affinity stillSelecting:(BOOL)still {
    // The final "\n" is never selected and the caret never goes past it.
    NSUInteger n = self.ts.length;
    NSUInteger cap = n > 0 ? n - 1 : 0;
    NSMutableArray *fixed = [NSMutableArray array];
    for (NSValue *v in ranges) {
        NSRange r = v.rangeValue;
        NSUInteger lo = MIN(r.location, cap), hi = MIN(NSMaxRange(r), cap);
        [fixed addObject:[NSValue valueWithRange:NSMakeRange(lo, hi - lo)]];
    }
    [super setSelectedRanges:fixed affinity:affinity stillSelecting:still];
}

// Deleting across paragraphs keeps the first paragraph's block, as the original's editor joins
// blocks; and the final "\n" stays. Both are done by widening the edit to the next terminator.
- (BOOL)shouldChangeTextInRanges:(NSArray<NSValue *> *)ranges replacementStrings:(NSArray<NSString *> *)strings {
    if (!strings || ranges.count != 1 || self.hasMarkedText || self.internalEdit) return [super shouldChangeTextInRanges:ranges replacementStrings:strings];
    NSRange r = ranges[0].rangeValue;
    NSString *s = strings[0];
    NSUInteger n = self.ts.length;
    if (n == 0) return [super shouldChangeTextInRanges:ranges replacementStrings:strings];
    BOOL eatsLast = NSMaxRange(r) >= n;
    NSRange inside = r.length > 0 ? r : NSMakeRange(r.location, 0);
    BOOL joins = [self.str rangeOfString:@"\n" options:0 range:NSMakeRange(inside.location, MIN(inside.length, n - inside.location))].location != NSNotFound;
    if (!eatsLast && !joins) return [super shouldChangeTextInRanges:ranges replacementStrings:strings];
    if (eatsLast) {
        r.length = n - 1 > r.location ? n - 1 - r.location : 0;
        joins = [self.str rangeOfString:@"\n" options:0 range:r].location != NSNotFound;
        if (!joins) {
            [self insertPlain:s range:r];
            return NO;
        }
    }
    MintPara *first = [self paraAt:r.location];
    NSUInteger t2 = [self terminatorFor:NSMaxRange(r)];
    NSMutableAttributedString *repl = [[NSMutableAttributedString alloc] initWithString:s attributes:self.typingAttributes];
    [repl removeAttribute:MintParaKey range:NSMakeRange(0, repl.length)];
    [repl appendAttributedString:[self.ts attributedSubstringFromRange:NSMakeRange(NSMaxRange(r), t2 - NSMaxRange(r))]];
    NSMutableAttributedString *term = [[self.ts attributedSubstringFromRange:NSMakeRange(t2, 1)] mutableCopy];
    [term addAttribute:MintParaKey value:first range:NSMakeRange(0, 1)];
    [repl appendAttributedString:term];
    NSUInteger caret = r.location + s.length;
    [self replace:NSMakeRange(r.location, t2 + 1 - r.location) withAttributed:repl];
    self.selectedRange = NSMakeRange(caret, 0);
    return NO;
}

- (void)insertPlain:(NSString *)s range:(NSRange)r {
    NSMutableAttributedString *a = [[NSMutableAttributedString alloc] initWithString:s attributes:self.typingAttributes];
    [a removeAttribute:MintParaKey range:NSMakeRange(0, a.length)];
    [self replace:r withAttributed:a];
    self.selectedRange = NSMakeRange(r.location + s.length, 0);
}

// Paste takes plain text: marks and blocks come from the note, never from elsewhere.
- (NSArray<NSPasteboardType> *)readablePasteboardTypes { return @[ NSPasteboardTypeString ]; }

- (void)insertText:(id)text replacementRange:(NSRange)range {
    [super insertText:text replacementRange:range];
    NSString *typed = [text isKindOfClass:NSAttributedString.class] ? [text string] : text;
    if ([typed hasSuffix:@"$"]) [self formulaRule];
}

// `$x^2$` or `$$…$$` just typed becomes a formula; "$5 and $10" stays text (no space just inside
// the dollars), as do "$$" and "\$".
- (void)formulaRule {
    NSUInteger at = self.selectedRange.location;
    NSRange para = [self paragraphAt:at];
    if ([self paraAt:at].isCode) return;
    NSString *before = [self.str substringWithRange:NSMakeRange(para.location, at - para.location)];
    static NSRegularExpression *display, *inl;
    if (!display) {
        display = [NSRegularExpression regularExpressionWithPattern:@"\\$\\$([^$\\n\\x{FFFC}]+)\\$\\$$" options:0 error:nil];
        inl = [NSRegularExpression regularExpressionWithPattern:@"(^|[^$\\\\])\\$([^\\s$\\x{FFFC}](?:[^$\\n\\x{FFFC}]*[^\\s$\\x{FFFC}])?)\\$$" options:0 error:nil];
    }
    NSTextCheckingResult *m = [display firstMatchInString:before options:0 range:NSMakeRange(0, before.length)];
    BOOL isDisplay = m != nil;
    NSRange whole, src;
    if (m) {
        whole = m.range;
        src = [m rangeAtIndex:1];
    } else {
        m = [inl firstMatchInString:before options:0 range:NSMakeRange(0, before.length)];
        if (!m) return;
        NSRange lead = [m rangeAtIndex:1];
        whole = NSMakeRange(m.range.location + lead.length, m.range.length - lead.length);
        src = [m rangeAtIndex:2];
    }
    NSString *latex = [[before substringWithRange:src] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    NSRange target = NSMakeRange(para.location + whole.location, whole.length);
    [self insertFormula:latex display:isDisplay range:target select:NO];
}

- (NSAttributedString *)formulaString:(NSString *)latex display:(BOOL)display at:(NSUInteger)at {
    MintMath *m = [[MintMath alloc] initWithLatex:latex display:display];
    NSMutableAttributedString *a = [[NSAttributedString attributedStringWithAttachment:m] mutableCopy];
    uint64_t marks = [self.typingAttributes[MintMarksKey] unsignedLongLongValue] & ~(uint64_t)MARK_CODE;
    NSMutableDictionary *t = [[self typingFor:at marks:marks href:nil] mutableCopy];
    t[NSAttachmentAttributeName] = m;
    [a setAttributes:t range:NSMakeRange(0, a.length)];
    return a;
}

- (void)insertFormula:(NSString *)latex display:(BOOL)display range:(NSRange)range select:(BOOL)select {
    [self replace:range withAttributed:[self formulaString:latex display:display at:range.location]];
    self.selectedRange = select ? NSMakeRange(range.location, 1) : NSMakeRange(range.location + 1, 0);
    self.events |= EV_WANT;
}

// --- Keys ---

- (void)keyDown:(NSEvent *)event {
    if (self.hasMarkedText) {
        [super keyDown:event];
        return;
    }
    NSEventModifierFlags mods = event.modifierFlags;
    BOOL shift = (mods & NSEventModifierFlagShift) != 0;
    BOOL cmd = (mods & NSEventModifierFlagCommand) != 0;
    if (event.keyCode == KEY_TAB && !cmd) {
        MintPara *p = [self paraAt:self.selectedRange.location];
        if (p.listDepth >= 0) {
            if (shift) [self liftItems];
            else [self sinkItems];
            return;
        }
        if (shift) [self.window selectPreviousKeyView:self];
        else [self.window selectNextKeyView:self];
        return;
    }
    [super keyDown:event];
}

- (BOOL)performKeyEquivalent:(NSEvent *)event {
    if (self.window.firstResponder != self) return [super performKeyEquivalent:event];
    NSEventModifierFlags mods = event.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask;
    if (mods != NSEventModifierFlagCommand) return [super performKeyEquivalent:event];
    NSString *k = event.charactersIgnoringModifiers.lowercaseString;
    if ([k isEqualToString:@"b"]) [self toggleMark:MARK_BOLD];
    else if ([k isEqualToString:@"i"]) [self toggleMark:MARK_ITALIC];
    else if ([k isEqualToString:@"u"]) [self toggleMark:MARK_UNDERLINE];
    else return [super performKeyEquivalent:event];
    return YES;
}

// Enter: a new item in a list, out of a list or quote from an empty paragraph, a paragraph after
// a heading, a new line in code (and out of it after two empty lines).
- (void)insertNewline:(id)sender {
    NSRange sel = self.selectedRange;
    if (sel.length > 0) {
        [self insertText:@"" replacementRange:sel];
        sel = self.selectedRange;
    }
    NSUInteger at = sel.location;
    NSRange para = [self paragraphAt:at];
    NSUInteger t = NSMaxRange(para) - 1;
    MintPara *p = [self paraAtTerminator:t];
    BOOL empty = para.length == 1;
    if (p.isCode) {
        MintParaInfo *info = [self infoAt:at];
        if (empty && info.lastOfCode && para.location > 0) {
            NSRange prev = [self paragraphAt:para.location - 1];
            MintPara *pp = [self paraAtTerminator:para.location - 1];
            if (prev.length == 1 && pp.isCode && pp.block == p.block) {
                MintPara *np = [p copy];
                np.kind = @"p";
                np.lang = @"";
                np.block = 0;
                NSMutableAttributedString *nl = [[self.ts attributedSubstringFromRange:NSMakeRange(t, 1)] mutableCopy];
                [nl addAttribute:MintParaKey value:np range:NSMakeRange(0, 1)];
                [self replace:NSMakeRange(prev.location, 2) withAttributed:nl];
                self.selectedRange = NSMakeRange(prev.location, 0);
                [self restyleAll];
                return;
            }
        }
        [self splitAt:at newPara:p];
        return;
    }
    if (empty && p.levels.count > 0) {
        if (p.listDepth == (NSInteger)p.levels.count - 1) [self liftItems];
        else {
            MintPara *np = [p copy];
            NSMutableArray *ls = [np.levels mutableCopy];
            [ls removeLastObject];
            np.levels = ls;
            [self setParas:@[ np ] at:@[ @(t) ]];
        }
        return;
    }
    MintPara *np = [p copy];
    if (p.isHeading && at == t) {
        np.kind = @"p";
        np.align = @"";
    }
    if (p.isRule) {
        np = [p copy];
        np.kind = @"p";
    }
    NSInteger d = p.listDepth;
    if (d >= 0) {
        NSMutableArray *ls = [NSMutableArray array];
        for (NSInteger i = 0; i <= d; i++) [ls addObject:[p.levels[i] copy]];
        MintLevel *l = ls[d];
        l.item = [self takeId];
        l.checked = NO;
        np.levels = ls;
        if (np.isHeading) np.kind = @"p";
    }
    [self splitAt:at newPara:np];
}

// Splits the paragraph at `at`: the text before keeps the block, the text after takes `np`.
- (void)splitAt:(NSUInteger)at newPara:(MintPara *)np {
    MintPara *p = [self paraAt:at];
    NSUInteger t = [self terminatorFor:at];
    NSMutableAttributedString *a = [[NSMutableAttributedString alloc] initWithString:@"\n" attributes:@{ MintParaKey : p }];
    [a appendAttributedString:[self.ts attributedSubstringFromRange:NSMakeRange(at, t - at)]];
    NSMutableAttributedString *term = [[self.ts attributedSubstringFromRange:NSMakeRange(t, 1)] mutableCopy];
    [term addAttribute:MintParaKey value:np range:NSMakeRange(0, 1)];
    [a appendAttributedString:term];
    [self replace:NSMakeRange(at, t + 1 - at) withAttributed:a];
    self.selectedRange = NSMakeRange(at + 1, 0);
    [self restyleAll];
    [self scrollRangeToVisible:self.selectedRange];
}

- (void)insertLineBreak:(id)sender {
    if ([self paraAt:self.selectedRange.location].isCode) {
        [self insertNewline:sender];
        return;
    }
    [self insertText:[NSString stringWithFormat:@"%C", LINE_BREAK] replacementRange:self.selectedRange];
}

// Backspace at the start of a list item or quote lifts it out first, as the original does.
- (void)deleteBackward:(id)sender {
    NSRange sel = self.selectedRange;
    if (sel.length == 0) {
        NSRange para = [self paragraphAt:sel.location];
        MintPara *p = [self paraAtTerminator:NSMaxRange(para) - 1];
        if (sel.location == para.location && p.levels.count > 0) {
            if ([p.levels.lastObject isList]) [self liftItems];
            else {
                MintPara *np = [p copy];
                NSMutableArray *ls = [np.levels mutableCopy];
                [ls removeLastObject];
                np.levels = ls;
                [self setParas:@[ np ] at:@[ @(NSMaxRange(para) - 1) ]];
            }
            return;
        }
        if (sel.location == para.location && (p.isHeading || p.isCode) && para.location == 0) {
            MintPara *np = [p copy];
            np.kind = @"p";
            np.lang = @"";
            np.block = 0;
            [self setParas:@[ np ] at:@[ @(NSMaxRange(para) - 1) ]];
            return;
        }
    }
    [super deleteBackward:sender];
}

// --- Mouse ---

- (NSUInteger)charAt:(NSPoint)p {
    NSPoint c = NSMakePoint(p.x - self.textContainerOrigin.x, p.y - self.textContainerOrigin.y);
    CGFloat frac = 0;
    NSUInteger g = [self.layoutManager glyphIndexForPoint:c inTextContainer:self.textContainer fractionOfDistanceThroughGlyph:&frac];
    return [self.layoutManager characterIndexForGlyphAtIndex:g];
}

// The checkbox of a task item drawn at the start of `info`, in view coordinates.
- (NSRect)checkboxFor:(MintParaInfo *)info depth:(NSUInteger)d {
    NSRange g = [self.layoutManager glyphRangeForCharacterRange:NSMakeRange(info.range.location, 1) actualCharacterRange:NULL];
    NSRect used = [self.layoutManager lineFragmentUsedRectForGlyphAtIndex:g.location effectiveRange:NULL];
    NSRect frag = [self.layoutManager lineFragmentRectForGlyphAtIndex:g.location effectiveRange:NULL];
    CGFloat x = self.textContainerOrigin.x + self.textContainer.lineFragmentPadding + indent_to(info.para, d) + look.size * 0.1;
    CGFloat lineH = NSHeight(used) > 0 ? NSHeight(used) : NSHeight(frag);
    CGFloat top = self.textContainerOrigin.y + NSMaxY(used) - lineH + (lineH - 14.0) / 2.0;
    return NSMakeRect(x, top, 14.0, 14.0);
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    for (MintParaInfo *info in self.paras) {
        for (NSNumber *d in info.markers) {
            MintLevel *l = info.para.levels[d.unsignedIntegerValue];
            if (![l.kind isEqualToString:@"task"]) continue;
            if (NSPointInRect(p, NSInsetRect([self checkboxFor:info depth:d.unsignedIntegerValue], -3, -3))) {
                [self toggleTask:l];
                return;
            }
        }
    }
    if (event.modifierFlags & NSEventModifierFlagCommand) {
        NSUInteger at = [self charAt:p];
        if (at < self.ts.length) {
            NSString *href = [self.ts attribute:MintHrefKey atIndex:at effectiveRange:NULL];
            if (href.length) {
                self.openLink = href;
                self.events |= EV_LINK;
                return;
            }
        }
    }
    [super mouseDown:event];
}

- (void)toggleTask:(MintLevel *)level {
    NSMutableArray *paras = [NSMutableArray array], *terms = [NSMutableArray array];
    for (MintParaInfo *info in self.paras) {
        MintPara *p = info.para;
        BOOL hit = NO;
        MintPara *np = [p copy];
        for (MintLevel *l in np.levels) {
            if (l.group == level.group && l.item == level.item && [l.kind isEqualToString:@"task"]) {
                l.checked = !level.checked;
                hit = YES;
            }
        }
        if (hit) {
            [paras addObject:np];
            [terms addObject:@(NSMaxRange(info.range) - 1)];
        }
    }
    [self setParas:paras at:terms];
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

// --- Commands ---

// Marks common to every character of the selection (formulas aside); at a caret, the typing marks.
- (uint64_t)activeMarks {
    NSRange sel = self.selectedRange;
    if (sel.length == 0) return [self.typingAttributes[MintMarksKey] unsignedLongLongValue];
    __block uint64_t common = MARK_ALL;
    __block BOOL any = NO;
    [self.ts enumerateAttributesInRange:sel options:0 usingBlock:^(NSDictionary *a, NSRange r, __unused BOOL *stop) {
        if (a[NSAttachmentAttributeName]) return;
        NSString *text = [self.str substringWithRange:r];
        if ([text stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"\n"]].length == 0) return;
        common &= [a[MintMarksKey] unsignedLongLongValue];
        any = YES;
    }];
    return any ? common : 0;
}

- (void)toggleMark:(uint64_t)mark {
    NSRange sel = self.selectedRange;
    uint64_t active = [self activeMarks];
    BOOL on = (active & mark) == 0;
    if (sel.length == 0) {
        uint64_t marks = active;
        marks = on ? marks | mark : marks & ~mark;
        if (on && mark == MARK_CODE) marks = MARK_CODE;
        else if (on) marks &= ~(uint64_t)MARK_CODE;
        self.storedMarks = (int64_t)marks;
        [self refreshTyping];
        self.events |= EV_STATE;
        return;
    }
    if (![self shouldChangeTextInRange:sel replacementString:nil]) return;
    [self.ts beginEditing];
    [self.ts enumerateAttributesInRange:sel options:0 usingBlock:^(NSDictionary *a, NSRange r, __unused BOOL *stop) {
        if ([self paraAt:r.location].isCode) return;
        uint64_t m = [a[MintMarksKey] unsignedLongLongValue];
        if (on) {
            // Code takes no other mark; marks never go onto code.
            if (mark == MARK_CODE) m = MARK_CODE;
            else if (m & MARK_CODE) return;
            else m |= mark;
        } else {
            m &= ~mark;
        }
        if (m) [self.ts addAttribute:MintMarksKey value:@(m) range:r];
        else [self.ts removeAttribute:MintMarksKey range:r];
        if (on && mark == MARK_CODE) [self.ts removeAttribute:MintHrefKey range:r];
    }];
    [self.ts endEditing];
    [self didChangeText];
    [self restyleAll];
}

- (void)setHeading:(NSString *)kind {
    NSArray *terms = [self selectedTerminators];
    BOOL all = YES;
    for (NSNumber *t in terms) all = all && [[self paraAtTerminator:t.unsignedIntegerValue].kind isEqualToString:kind];
    NSMutableArray *paras = [NSMutableArray array];
    for (NSNumber *t in terms) {
        MintPara *np = [[self paraAtTerminator:t.unsignedIntegerValue] copy];
        if (np.isRule) {
            [paras addObject:np];
            continue;
        }
        np.kind = all ? @"p" : kind;
        np.lang = @"";
        np.block = 0;
        [paras addObject:np];
    }
    [self setParas:paras at:terms];
}

- (void)toggleList:(NSString *)kind {
    NSArray *terms = [self selectedTerminators];
    BOOL all = YES, anyList = YES;
    for (NSNumber *t in terms) {
        MintPara *p = [self paraAtTerminator:t.unsignedIntegerValue];
        NSInteger d = p.listDepth;
        all = all && d >= 0 && [p.levels[d].kind isEqualToString:kind];
        anyList = anyList && d >= 0;
    }
    NSMutableArray *paras = [NSMutableArray array];
    if (all) {
        [self liftItems];
        return;
    }
    if (anyList) {
        // Already a list of another kind: the whole list changes kind, items kept, as in Tiptap.
        NSMutableSet *groups = [NSMutableSet set];
        for (NSNumber *t in terms) {
            MintPara *p = [self paraAtTerminator:t.unsignedIntegerValue];
            [groups addObject:@(p.levels[p.listDepth].group)];
        }
        NSMutableArray *changed = [NSMutableArray array];
        NSString *s = self.str;
        for (NSUInteger t = 0; t < s.length; t++) {
            if ([s characterAtIndex:t] != '\n') continue;
            MintPara *np = [[self paraAtTerminator:t] copy];
            BOOL hit = NO;
            for (MintLevel *l in np.levels) {
                if (!l.isList || ![groups containsObject:@(l.group)]) continue;
                l.kind = kind;
                l.checked = NO;
                l.start = 1;
                hit = YES;
            }
            if (!hit) continue;
            [paras addObject:np];
            [changed addObject:@(t)];
        }
        [self setParas:paras at:changed];
        return;
    }
    uint64_t group = [self takeId];
    for (NSNumber *t in terms) {
        MintPara *np = [[self paraAtTerminator:t.unsignedIntegerValue] copy];
        if (np.isHeading || np.isCode) {
            np.kind = @"p";
            np.lang = @"";
            np.block = 0;
        }
        MintLevel *l = [[MintLevel alloc] init];
        l.kind = kind;
        l.group = group;
        l.item = [self takeId];
        l.start = 1;
        np.levels = [np.levels arrayByAddingObject:l];
        [paras addObject:np];
    }
    [self setParas:paras at:terms];
}

- (void)toggleQuote {
    NSArray *terms = [self selectedTerminators];
    BOOL all = YES;
    for (NSNumber *t in terms) all = all && [self paraAtTerminator:t.unsignedIntegerValue].quoteDepth >= 0;
    NSMutableArray *paras = [NSMutableArray array];
    uint64_t group = [self takeId];
    for (NSNumber *t in terms) {
        MintPara *np = [[self paraAtTerminator:t.unsignedIntegerValue] copy];
        NSMutableArray *ls = [np.levels mutableCopy];
        if (all) {
            [ls removeObjectAtIndex:(NSUInteger)np.quoteDepth];
        } else {
            MintLevel *l = [[MintLevel alloc] init];
            l.kind = @"quote";
            l.group = group;
            [ls addObject:l];
        }
        np.levels = ls;
        [paras addObject:np];
    }
    [self setParas:paras at:terms];
}

- (void)toggleCodeBlock {
    NSArray *terms = [self selectedTerminators];
    BOOL all = YES;
    for (NSNumber *t in terms) all = all && [self paraAtTerminator:t.unsignedIntegerValue].isCode;
    NSMutableArray *paras = [NSMutableArray array];
    for (NSNumber *t in terms) {
        MintPara *np = [[self paraAtTerminator:t.unsignedIntegerValue] copy];
        if (np.isRule) {
            [paras addObject:np];
            continue;
        }
        np.kind = all ? @"p" : @"code";
        np.align = @"";
        np.lang = @"";
        np.block = all ? 0 : [self takeId];
        [paras addObject:np];
    }
    [self setParas:paras at:terms];
    if (!all) {
        // Code holds plain text: marks, links and formulas go.
        NSRange span = [self.str paragraphRangeForRange:self.selectedRange];
        [self plainIn:span];
    }
}

// Removes marks and links in `range`, and turns formulas back into their `$…$` source.
- (void)plainIn:(NSRange)range {
    if (range.length == 0) return;
    NSMutableAttributedString *a = [[self.ts attributedSubstringFromRange:range] mutableCopy];
    for (NSInteger i = (NSInteger)a.length - 1; i >= 0; i--) {
        id att = [a attribute:NSAttachmentAttributeName atIndex:(NSUInteger)i effectiveRange:NULL];
        if ([att isKindOfClass:MintMath.class]) {
            MintMath *m = att;
            NSString *src = [NSString stringWithFormat:(m.display ? @"$$%@$$" : @"$%@$"), m.latex];
            [a replaceCharactersInRange:NSMakeRange((NSUInteger)i, 1) withAttributedString:[[NSAttributedString alloc] initWithString:src attributes:@{}]];
        }
    }
    [a removeAttribute:MintMarksKey range:NSMakeRange(0, a.length)];
    [a removeAttribute:MintHrefKey range:NSMakeRange(0, a.length)];
    [a removeAttribute:NSAttachmentAttributeName range:NSMakeRange(0, a.length)];
    if ([a isEqualToAttributedString:[self.ts attributedSubstringFromRange:range]]) return;
    NSRange keep = self.selectedRange;
    [self replace:range withAttributed:a];
    self.selectedRange = NSMakeRange(MIN(keep.location, self.ts.length - 1), 0);
    [self restyleAll];
}

// Shift-Tab, or Enter on an empty item: the selected items move out one list level.
- (void)liftItems {
    NSArray *terms = [self selectedTerminators];
    NSMutableArray *paras = [NSMutableArray array], *ts = [NSMutableArray array];
    NSMutableDictionary<NSNumber *, NSNumber *> *newItems = [NSMutableDictionary dictionary];
    for (NSNumber *t in terms) {
        MintPara *p = [self paraAtTerminator:t.unsignedIntegerValue];
        NSInteger d = p.listDepth;
        if (d < 0) continue;
        MintPara *np = [p copy];
        NSMutableArray *ls = [NSMutableArray array];
        for (NSInteger i = 0; i < d; i++) [ls addObject:[p.levels[i] copy]];
        // Out of a nested list it becomes an item of the list around it.
        NSInteger outer = -1;
        for (NSInteger i = d - 1; i >= 0; i--) {
            if ([ls[i] isList]) {
                outer = i;
                break;
            }
        }
        if (outer >= 0) {
            NSNumber *key = @(p.levels[d].item);
            if (!newItems[key]) newItems[key] = @([self takeId]);
            MintLevel *l = ls[outer];
            l.item = newItems[key].unsignedLongLongValue;
            l.checked = NO;
            ls = [[ls subarrayWithRange:NSMakeRange(0, outer + 1)] mutableCopy];
        }
        np.levels = ls;
        [paras addObject:np];
        [ts addObject:t];
    }
    [self setParas:paras at:ts];
}

// Tab in a list: the selected items nest under the item before them.
- (void)sinkItems {
    NSArray *terms = [self selectedTerminators];
    NSUInteger first = [terms.firstObject unsignedIntegerValue];
    NSRange para = [self paragraphAt:first];
    if (para.location == 0) return;
    MintPara *p = [self paraAtTerminator:first];
    NSInteger d = p.listDepth;
    MintPara *prev = [self paraAtTerminator:para.location - 1];
    if (d < 0 || prev.levels.count <= (NSUInteger)d || prev.levels[d].group != p.levels[d].group || prev.levels[d].item == p.levels[d].item) return;
    uint64_t parentItem = prev.levels[d].item;
    // Join a nested list of the same kind the previous item already has, else start one.
    uint64_t group = prev.levels.count > (NSUInteger)d + 1 && [prev.levels[d + 1].kind isEqualToString:p.levels[d].kind] ? prev.levels[d + 1].group : [self takeId];
    NSMutableArray *paras = [NSMutableArray array], *ts = [NSMutableArray array];
    NSMutableDictionary<NSNumber *, NSNumber *> *items = [NSMutableDictionary dictionary];
    for (NSNumber *t in terms) {
        MintPara *q = [self paraAtTerminator:t.unsignedIntegerValue];
        if (q.listDepth != d || q.levels[d].group != p.levels[d].group) continue;
        MintPara *np = [q copy];
        NSMutableArray *ls = [NSMutableArray array];
        for (NSInteger i = 0; i < d; i++) [ls addObject:[q.levels[i] copy]];
        MintLevel *parent = [q.levels[d] copy];
        NSNumber *key = @(parent.item);
        parent.item = parentItem;
        parent.checked = prev.levels[d].checked;
        [ls addObject:parent];
        MintLevel *inner = [q.levels[d] copy];
        inner.group = group;
        inner.start = 1;
        if (!items[key]) items[key] = @(key.unsignedLongLongValue);
        inner.item = items[key].unsignedLongLongValue;
        [ls addObject:inner];
        for (NSUInteger i = (NSUInteger)d + 1; i < q.levels.count; i++) [ls addObject:[q.levels[i] copy]];
        np.levels = ls;
        [paras addObject:np];
        [ts addObject:t];
    }
    [self setParas:paras at:ts];
}

- (void)setAlign:(NSString *)align {
    NSArray *terms = [self selectedTerminators];
    NSMutableArray *paras = [NSMutableArray array], *ts = [NSMutableArray array];
    for (NSNumber *t in terms) {
        MintPara *np = [[self paraAtTerminator:t.unsignedIntegerValue] copy];
        // Only paragraphs and headings take an alignment.
        if (!([np.kind isEqualToString:@"p"] || np.isHeading)) continue;
        np.align = align;
        [paras addObject:np];
        [ts addObject:t];
    }
    [self setParas:paras at:ts];
}

- (void)insertRule {
    NSRange sel = self.selectedRange;
    if (sel.length > 0) {
        [self insertText:@"" replacementRange:sel];
        sel = self.selectedRange;
    }
    NSUInteger at = sel.location;
    NSRange para = [self paragraphAt:at];
    MintPara *p = [self paraAtTerminator:NSMaxRange(para) - 1];
    MintPara *hr = [p copy];
    hr.kind = @"hr";
    hr.align = @"";
    hr.lang = @"";
    hr.block = 0;
    NSMutableAttributedString *a = [[NSMutableAttributedString alloc] init];
    if (at > para.location) [a appendAttributedString:[[NSAttributedString alloc] initWithString:@"\n" attributes:@{ MintParaKey : p }]];
    MintRule *rule = [[MintRule alloc] initRule];
    NSMutableAttributedString *r = [[NSAttributedString attributedStringWithAttachment:rule] mutableCopy];
    [a appendAttributedString:r];
    [a appendAttributedString:[[NSAttributedString alloc] initWithString:@"\n" attributes:@{ MintParaKey : hr }]];
    [self replace:NSMakeRange(at, 0) withAttributed:a];
    // The caret goes to the paragraph after the rule; a rule at the end gets an empty one.
    NSUInteger after = at + a.length;
    if (after >= self.ts.length - 0 || ([self paragraphAt:after].length == 1 && after == self.ts.length - 1 && [self paraAt:after].isRule)) {
        MintPara *np = [p copy];
        if (np.isRule || np.isHeading) np.kind = @"p";
        [self replace:NSMakeRange(after, 0) withAttributed:[[NSAttributedString alloc] initWithString:@"\n" attributes:@{ MintParaKey : np }]];
    }
    self.selectedRange = NSMakeRange(MIN(after, self.ts.length - 1), 0);
    [self restyleAll];
}

- (NSRange)linkRangeAt:(NSUInteger)at {
    NSRange r = NSMakeRange(NSNotFound, 0);
    if (at < self.ts.length && [self.ts attribute:MintHrefKey atIndex:at longestEffectiveRange:&r inRange:[self paragraphAt:at]]) return r;
    if (at > 0 && [self.ts attribute:MintHrefKey atIndex:at - 1 longestEffectiveRange:&r inRange:[self paragraphAt:at - 1]]) return r;
    return NSMakeRange(NSNotFound, 0);
}

- (void)setLink:(NSString *)href text:(NSString *)text {
    NSRange sel = self.selectedRange;
    NSRange link = [self linkRangeAt:sel.location];
    if (sel.length == 0 && link.location == NSNotFound) {
        // Nothing selected: the address itself becomes the linked text.
        uint64_t marks = [self.typingAttributes[MintMarksKey] unsignedLongLongValue] & ~(uint64_t)MARK_CODE;
        NSMutableDictionary *t = [[self typingFor:sel.location marks:marks href:href] mutableCopy];
        NSAttributedString *a = [[NSAttributedString alloc] initWithString:text attributes:t];
        [self replace:sel withAttributed:a];
        self.selectedRange = NSMakeRange(sel.location + text.length, 0);
        self.typingAttributes = [self typingFor:sel.location + text.length marks:marks href:nil];
        [self restyleAll];
        return;
    }
    NSRange r = sel.length > 0 ? sel : link;
    if (![self shouldChangeTextInRange:r replacementString:nil]) return;
    [self.ts addAttribute:MintHrefKey value:href range:r];
    [self didChangeText];
    [self restyleAll];
}

- (void)unlink {
    NSRange sel = self.selectedRange;
    NSRange r = sel.length > 0 ? sel : [self linkRangeAt:sel.location];
    if (r.location == NSNotFound || r.length == 0) return;
    NSRange link = [self linkRangeAt:r.location];
    if (link.location != NSNotFound) r = NSUnionRange(r, link);
    if (![self shouldChangeTextInRange:r replacementString:nil]) return;
    [self.ts removeAttribute:MintHrefKey range:r];
    [self didChangeText];
    [self restyleAll];
}

- (void)clearFormatting {
    NSRange sel = self.selectedRange;
    if (sel.length > 0 && [self shouldChangeTextInRange:sel replacementString:nil]) {
        [self.ts removeAttribute:MintMarksKey range:sel];
        [self.ts removeAttribute:MintHrefKey range:sel];
        [self didChangeText];
    }
    self.storedMarks = 0;
    NSArray *terms = [self selectedTerminators];
    NSMutableArray *paras = [NSMutableArray array];
    for (NSNumber *t in terms) {
        MintPara *np = [[self paraAtTerminator:t.unsignedIntegerValue] copy];
        if (!np.isRule) {
            np.kind = @"p";
            np.lang = @"";
            np.block = 0;
        }
        np.levels = @[];
        [paras addObject:np];
    }
    [self setParas:paras at:terms];
    [self refreshTyping];
}

// The source box opens over the selected formula, or under it at the top of the note, and leftwards
// near the right edge so it stays inside the note; it takes the keyboard.
- (void)showMathField {
    MintMath *m = self.selectedMath;
    if (!m) return;
    if (!self.mathField) {
        NSTextField *f = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 260, 24)];
        f.bezelStyle = NSTextFieldRoundedBezel;
        f.font = font_named(look.mono, 12.0, NSFontWeightRegular, NO, YES);
        f.placeholderString = @"LaTeX, e.g. A\\mathbf{v} = \\lambda\\mathbf{v}";
        static MintMathFieldDelegate *d;
        if (!d) d = [[MintMathFieldDelegate alloc] init];
        d.note = self;
        f.delegate = d;
        f.identifier = @"note-math-input";
        self.mathField = f;
    }
    NSTextField *f = self.mathField;
    f.stringValue = m.latex;
    NSRange sel = self.selectedRange;
    NSRange g = [self.layoutManager glyphRangeForCharacterRange:sel actualCharacterRange:NULL];
    NSRect box = [self.layoutManager boundingRectForGlyphRange:g inTextContainer:self.textContainer];
    box = NSOffsetRect(box, self.textContainerOrigin.x, self.textContainerOrigin.y);
    CGFloat w = MAX(240.0, f.intrinsicContentSize.width), h = 24.0;
    CGFloat x = m.display ? NSMidX(box) - w / 2 : NSMinX(box);
    CGFloat maxX = NSWidth(self.bounds) - 8.0;
    if (x + w > maxX) x = MAX(4.0, NSMaxX(box) - w);
    CGFloat y = self.isFlipped ? NSMinY(box) - h - 4.0 : NSMaxY(box) + 4.0;
    if (self.isFlipped && y < 0) y = NSMaxY(box) + 4.0;
    f.frame = NSMakeRect(x, y, w, h);
    if (f.superview != self) [self addSubview:f];
    // After the click that selected it is done, so the click does not take the keyboard back.
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.mathField.superview && self.window) [self.window makeFirstResponder:self.mathField];
    });
}

- (void)hideMathField {
    if (self.mathField.superview) [self.mathField removeFromSuperview];
}

- (void)setMath:(NSString *)latex {
    MintMath *m = self.selectedMath;
    if (!m) return;
    m.latex = latex;
    self.events |= EV_WANT | EV_CHANGED;
    [self.layoutManager invalidateLayoutForCharacterRange:NSMakeRange(0, self.ts.length) actualCharacterRange:NULL];
    [self setNeedsDisplay:YES];
}

- (void)leaveMath {
    MintMath *m = self.selectedMath;
    NSRange sel = self.selectedRange;
    if (!m) return;
    [self hideMathField];
    if (m.latex.length == 0) {
        [self insertText:@"" replacementRange:sel];
    } else {
        self.selectedRange = NSMakeRange(NSMaxRange(sel), 0);
    }
    [self.window makeFirstResponder:self];
}

- (uint64_t)active {
    uint64_t a = [self activeMarks];
    NSRange sel = self.selectedRange;
    MintPara *p = [self paraAt:sel.location];
    if ([p.kind isEqualToString:@"h1"]) a |= ACT_H1;
    if ([p.kind isEqualToString:@"h2"]) a |= ACT_H2;
    if ([p.kind isEqualToString:@"h3"]) a |= ACT_H3;
    if (p.isCode) a |= ACT_CODE_BLOCK;
    NSInteger d = p.listDepth;
    if (d >= 0) {
        NSString *k = p.levels[d].kind;
        // The original reports every list the caret is in.
        for (MintLevel *l in p.levels) {
            if ([l.kind isEqualToString:@"bullet"]) a |= ACT_BULLET;
            if ([l.kind isEqualToString:@"ordered"]) a |= ACT_ORDERED;
            if ([l.kind isEqualToString:@"task"]) a |= ACT_TASK;
        }
        (void)k;
    }
    if (p.quoteDepth >= 0) a |= ACT_QUOTE;
    if ([p.align isEqualToString:@"center"]) a |= ACT_CENTER;
    if ([p.align isEqualToString:@"right"]) a |= ACT_RIGHT;
    NSUInteger at = sel.length > 0 ? sel.location : sel.location;
    if ([self linkRangeAt:at].location != NSNotFound && (sel.length > 0 || at > [self paragraphAt:at].location || [self.ts attribute:MintHrefKey atIndex:at effectiveRange:NULL])) a |= ACT_LINK;
    if (self.undo.canUndo) a |= ACT_UNDO;
    if (self.undo.canRedo) a |= ACT_REDO;
    return a;
}

@end

@implementation MintNoteDelegate

- (void)textDidChange:(NSNotification *)note {
    MintNoteView *v = note.object;
    v.events |= EV_CHANGED | EV_STATE;
}

- (void)textViewDidChangeSelection:(NSNotification *)note {
    MintNoteView *v = note.object;
    if (v.settingSelection) return;
    v.storedMarks = -1;
    [v refreshTyping];
    NSRange sel = v.selectedRange;
    MintMath *m = nil;
    if (sel.length == 1 && sel.location < v.ts.length) {
        id att = [v.ts attribute:NSAttachmentAttributeName atIndex:sel.location effectiveRange:NULL];
        if ([att isKindOfClass:MintMath.class]) m = att;
    }
    if (m != v.selectedMath) {
        v.selectedMath.selected = NO;
        m.selected = YES;
        v.selectedMath = m;
        v.events |= EV_MATH;
        [v setNeedsDisplay:YES];
        if (m) [v showMathField];
        else [v hideMathField];
    }
    v.events |= EV_STATE;
}

// A click on a formula selects it, which opens its source.
- (void)textView:(NSTextView *)view clickedOnCell:(id<NSTextAttachmentCell>)cell inRect:(NSRect)rect atIndex:(NSUInteger)index {
    if ([cell.attachment isKindOfClass:MintMath.class]) view.selectedRange = NSMakeRange(index, 1);
}

- (NSUndoManager *)undoManagerForTextView:(NSTextView *)view {
    return ((MintNoteView *)view).undo;
}

// Links open with ⌘-click (`mouseDown`), never with a plain click.
- (BOOL)textView:(NSTextView *)view clickedOnLink:(id)link atIndex:(NSUInteger)index {
    return YES;
}

@end

@implementation MintMathFieldDelegate

- (void)controlTextDidChange:(NSNotification *)note {
    [self.note setMath:((NSTextField *)note.object).stringValue];
}

// Enter or Escape leaves the formula, back to the note after it; an empty formula goes.
- (BOOL)control:(NSControl *)control textView:(NSTextView *)view doCommandBySelector:(SEL)command {
    if (command == @selector(insertNewline:) || command == @selector(cancelOperation:)) {
        [self.note leaveMath];
        return YES;
    }
    return NO;
}

@end

@implementation MintNoteLayout

- (void)drawBackgroundForGlyphRange:(NSRange)glyphs atPoint:(NSPoint)origin {
    [super drawBackgroundForGlyphRange:glyphs atPoint:origin];
    MintNoteView *v = self.note;
    if (!v) return;
    NSRange chars = [self characterRangeForGlyphRange:glyphs actualGlyphRange:NULL];
    NSTextContainer *tc = v.textContainer;
    CGFloat pad = tc.lineFragmentPadding;
    CGFloat width = tc.size.width;
    for (MintParaInfo *info in v.paras) {
        if (NSMaxRange(info.range) <= chars.location) continue;
        if (info.range.location > NSMaxRange(chars)) break;
        MintPara *p = info.para;
        NSRange g = [self glyphRangeForCharacterRange:info.range actualCharacterRange:NULL];
        if (g.length == 0) continue;
        __block NSRect used = NSZeroRect, whole = NSZeroRect;
        [self enumerateLineFragmentsForGlyphRange:g usingBlock:^(NSRect rect, NSRect usedRect, __unused NSTextContainer *c, __unused NSRange range, __unused BOOL *stop) {
            used = NSIsEmptyRect(used) ? usedRect : NSUnionRect(used, usedRect);
            whole = NSIsEmptyRect(whole) ? rect : NSUnionRect(whole, rect);
        }];
        CGFloat lineTop = NSMinY(used), lineBottom = NSMaxY(used);
        if (p.isCode) {
            CGFloat x0 = origin.x + pad + indent_to(p, p.levels.count);
            CGFloat top = info.firstOfCode ? lineTop - 10.0 : NSMinY(whole);
            CGFloat bottom = info.lastOfCode ? lineBottom + 10.0 : NSMaxY(whole);
            NSRect r = NSMakeRect(x0, origin.y + top, width - pad - x0 + origin.x, bottom - top);
            [look.code_bg setFill];
            NSRectFillUsingOperation(r, NSCompositingOperationSourceOver);
            [look.border setFill];
            NSRectFill(NSMakeRect(NSMinX(r), NSMinY(r), 1, NSHeight(r)));
            NSRectFill(NSMakeRect(NSMaxX(r) - 1, NSMinY(r), 1, NSHeight(r)));
            if (info.firstOfCode) NSRectFill(NSMakeRect(NSMinX(r), NSMinY(r), NSWidth(r), 1));
            if (info.lastOfCode) NSRectFill(NSMakeRect(NSMinX(r), NSMaxY(r) - 1, NSWidth(r), 1));
        }
        for (NSUInteger d = 0; d < p.levels.count; d++) {
            MintLevel *l = p.levels[d];
            CGFloat x = origin.x + pad + indent_to(p, d);
            if (![l isList]) {
                CGFloat top = info.firstOfQuote ? lineTop : NSMinY(whole);
                CGFloat bottom = info.lastOfQuote ? lineBottom : NSMaxY(whole);
                [look.border_strong setFill];
                NSRectFill(NSMakeRect(x, origin.y + top, 2.0, bottom - top));
                continue;
            }
            NSString *marker = info.markers[@(d)];
            if (!marker) continue;
            // The first line of the item: its used rect's top, one line high.
            NSRect first = [self lineFragmentUsedRectForGlyphAtIndex:g.location effectiveRange:NULL];
            if ([l.kind isEqualToString:@"task"]) {
                NSRect box = NSOffsetRect([v checkboxFor:info depth:d], 0, 0);
                NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(box, 0.5, 0.5) xRadius:3 yRadius:3];
                if (l.checked) {
                    [look.fg setFill];
                    [path fill];
                    NSBezierPath *tick = [NSBezierPath bezierPath];
                    tick.lineWidth = 1.6;
                    BOOL fl = v.isFlipped;
                    CGFloat bx = NSMinX(box), by = NSMinY(box), s = NSWidth(box);
                    [tick moveToPoint:NSMakePoint(bx + s * 0.25, by + (fl ? s * 0.52 : s * 0.48))];
                    [tick lineToPoint:NSMakePoint(bx + s * 0.43, by + (fl ? s * 0.7 : s * 0.3))];
                    [tick lineToPoint:NSMakePoint(bx + s * 0.76, by + (fl ? s * 0.32 : s * 0.68))];
                    [(look.code_bg ?: NSColor.whiteColor) setStroke];
                    [tick stroke];
                } else {
                    [look.border_strong setStroke];
                    path.lineWidth = 1.0;
                    [path stroke];
                }
                continue;
            }
            NSFont *font = face(0, look.size, NO, NO);
            NSDictionary *a = @{ NSFontAttributeName : font, NSForegroundColorAttributeName : look.fg2 ?: NSColor.textColor };
            NSSize s = [marker sizeWithAttributes:a];
            CGFloat right = x + level_indent(l) - look.size * 0.35;
            CGFloat lineH = NSHeight(first);
            CGFloat y = origin.y + NSMaxY(first) - lineH + (lineH - s.height) / 2.0;
            [marker drawAtPoint:NSMakePoint(right - s.width, y) withAttributes:a];
        }
    }
}

@end

// --- The host side ----------------------------------------------------------------------------

static MintNoteView *note_in(uint64_t handle, uint32_t slot) {
    NSView *content = mint_host_content(handle, slot);
    for (NSView *v in content.subviews) {
        if ([v isKindOfClass:NSScrollView.class] && [((NSScrollView *)v).documentView isKindOfClass:MintNoteView.class]) {
            return (MintNoteView *)((NSScrollView *)v).documentView;
        }
    }
    return nil;
}

static NSString *utf8(const uint8_t *bytes, size_t n) {
    if (n == 0) return @"";
    return [[NSString alloc] initWithBytes:bytes length:n encoding:NSUTF8StringEncoding] ?: @"";
}

static int32_t copy_out(NSString *s, uint8_t *out, size_t cap, uint64_t *len) {
    NSData *d = [s dataUsingEncoding:NSUTF8StringEncoding];
    *len = d.length;
    if (d.length > cap) return 0;
    if (d.length > 0) memcpy(out, d.bytes, d.length);
    return 1;
}

// Makes or updates the note view in `slot`. `style` holds sizes (body, code, inset x, inset y),
// then 11 RGBA colours: text, quote text, muted, caret, selection, border, strong border, code
// block, inline code, highlight, selected formula. `fonts` is four font file paths, one per
// line: regular, semibold, italic, mono (an empty line for the system font).
// 1 made, 0 updated, -1 no window has `handle`, -2 too few values.
int32_t mint_note_mount(uint64_t handle, uint32_t slot, const float *style, size_t nstyle, const uint8_t *fonts, size_t nfonts) {
    @autoreleasepool {
        if (nstyle < 4 + 11 * 4) return -2;
        NSView *content = mint_host_content(handle, slot);
        if (!content) return -1;
        BOOL changed = look.size != style[0] || look.code_size != style[1];
        // Formulas were laid out at the old size.
        if (look.size != style[0]) [formulas() removeAllObjects];
        look.size = style[0];
        look.code_size = style[1];
        look.inset_x = style[2];
        look.inset_y = style[3];
        const float *c = style + 4;
        NSColor *__strong *slots[] = { &look.fg, &look.fg2, &look.muted, &look.caret, &look.selection, &look.border, &look.border_strong, &look.code_bg, &look.code_inline, &look.highlight, &look.math_selected };
        for (int i = 0; i < 11; i++) {
            NSColor *col = color_at(c + i * 4);
            if (![*slots[i] isEqual:col]) changed = YES;
            *slots[i] = col;
        }
        NSArray<NSString *> *paths = [utf8(fonts, nfonts) componentsSeparatedByString:@"\n"];
        NSString *names[4] = { nil, nil, nil, nil };
        for (NSUInteger i = 0; i < 4 && i < paths.count; i++) names[i] = font_file(paths[i]) ? paths[i] : nil;
        if (![names[0] ?: @"" isEqualToString:look.regular ?: @""] || ![names[3] ?: @"" isEqualToString:look.mono ?: @""]) changed = YES;
        look.regular = names[0];
        look.semibold = names[1];
        look.italic = names[2];
        look.mono = names[3];
        MintNoteView *tv = note_in(handle, slot);
        int32_t made = 0;
        if (!tv) {
            NSScrollView *sv = [[NSScrollView alloc] initWithFrame:content.bounds];
            sv.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
            sv.drawsBackground = NO;
            sv.hasVerticalScroller = YES;
            sv.autohidesScrollers = YES;
            sv.borderType = NSNoBorder;
            NSSize size = sv.contentSize;
            NSTextStorage *storage = [[NSTextStorage alloc] init];
            MintNoteLayout *lm = [[MintNoteLayout alloc] init];
            [storage addLayoutManager:lm];
            NSTextContainer *container = [[NSTextContainer alloc] initWithSize:NSMakeSize(size.width, CGFLOAT_MAX)];
            container.widthTracksTextView = YES;
            [lm addTextContainer:container];
            tv = [[MintNoteView alloc] initWithFrame:NSMakeRect(0, 0, size.width, size.height) textContainer:container];
            lm.note = tv;
            storage.delegate = tv;
            tv.minSize = NSMakeSize(0, size.height);
            tv.maxSize = NSMakeSize(CGFLOAT_MAX, CGFLOAT_MAX);
            tv.verticallyResizable = YES;
            tv.horizontallyResizable = NO;
            tv.autoresizingMask = NSViewWidthSizable;
            tv.undo = [[NSUndoManager alloc] init];
            tv.allowsUndo = YES;
            tv.richText = YES;
            tv.importsGraphics = NO;
            tv.usesFontPanel = NO;
            tv.drawsBackground = NO;
            tv.storedMarks = -1;
            tv.nextId = 1;
            tv.delegate = note_delegate();
            tv.automaticQuoteSubstitutionEnabled = YES;
            tv.automaticDashSubstitutionEnabled = YES;
            tv.automaticTextReplacementEnabled = YES;
            tv.automaticSpellingCorrectionEnabled = NO;
            tv.continuousSpellCheckingEnabled = YES;
            tv.smartInsertDeleteEnabled = YES;
            tv.automaticLinkDetectionEnabled = NO;
            sv.documentView = tv;
            [content addSubview:sv];
            [storage replaceCharactersInRange:NSMakeRange(0, 0) withAttributedString:[[NSAttributedString alloc] initWithString:@"\n" attributes:@{ MintParaKey : [MintPara plain] }]];
            made = 1;
            changed = YES;
        }
        tv.insertionPointColor = look.caret;
        tv.selectedTextAttributes = @{ NSBackgroundColorAttributeName : look.selection };
        tv.linkTextAttributes = @{};
        tv.textContainerInset = NSMakeSize(look.inset_x, look.inset_y);
        // The inset alone is the page margin, as `.note-editor .tiptap` pads it.
        tv.textContainer.lineFragmentPadding = 0;
        if (changed) {
            [tv restyleAll];
            [tv refreshTyping];
        }
        return made;
    }
}

// --- JSON both ways ---

static MintPara *para_of(NSDictionary *line) {
    MintPara *p = [MintPara plain];
    if ([line[@"kind"] isKindOfClass:NSString.class]) p.kind = line[@"kind"];
    if ([line[@"align"] isKindOfClass:NSString.class]) p.align = line[@"align"];
    if ([line[@"lang"] isKindOfClass:NSString.class]) p.lang = line[@"lang"];
    p.block = [line[@"block"] unsignedLongLongValue];
    NSMutableArray *ls = [NSMutableArray array];
    for (NSDictionary *l in line[@"levels"]) {
        if (![l isKindOfClass:NSDictionary.class]) continue;
        MintLevel *lv = [[MintLevel alloc] init];
        lv.kind = [l[@"kind"] isKindOfClass:NSString.class] ? l[@"kind"] : @"bullet";
        lv.group = [l[@"group"] unsignedLongLongValue];
        lv.item = [l[@"item"] unsignedLongLongValue];
        lv.checked = [l[@"checked"] boolValue];
        lv.start = l[@"start"] ? [l[@"start"] unsignedLongLongValue] : 1;
        [ls addObject:lv];
    }
    p.levels = ls;
    return p;
}

// Loads `json` (an array of `NoteLine`) into the view, once per `seq`: a note opening, not an
// edit, so it is not undoable. 1 loaded, 0 this seq was loaded already, -1 no view, -2 bad JSON.
int32_t mint_note_load(uint64_t handle, uint32_t slot, uint64_t seq, const uint8_t *bytes, size_t n) {
    @autoreleasepool {
        MintNoteView *tv = note_in(handle, slot);
        if (!tv) return -1;
        if (seq <= tv.loadSeq) return 0;
        NSData *data = [NSData dataWithBytes:bytes length:n];
        NSArray *lines = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if (![lines isKindOfClass:NSArray.class]) return -2;
        tv.loadSeq = seq;
        NSMutableAttributedString *a = [[NSMutableAttributedString alloc] init];
        uint64_t maxId = 0;
        for (NSDictionary *line in lines) {
            if (![line isKindOfClass:NSDictionary.class]) continue;
            MintPara *p = para_of(line);
            maxId = MAX(maxId, p.block);
            for (MintLevel *l in p.levels) maxId = MAX(maxId, MAX(l.group, l.item));
            if (p.isRule) {
                [a appendAttributedString:[NSAttributedString attributedStringWithAttachment:[[MintRule alloc] initRule]]];
            }
            for (NSDictionary *run in line[@"runs"]) {
                if (![run isKindOfClass:NSDictionary.class]) continue;
                NSMutableDictionary *attrs = [NSMutableDictionary dictionary];
                uint64_t marks = [run[@"marks"] unsignedLongLongValue];
                NSString *href = [run[@"href"] isKindOfClass:NSString.class] ? run[@"href"] : @"";
                if (marks) attrs[MintMarksKey] = @(marks);
                if (href.length) attrs[MintHrefKey] = href;
                NSString *text = [run[@"text"] isKindOfClass:NSString.class] ? run[@"text"] : @"";
                if ([run[@"br"] boolValue]) {
                    [a appendAttributedString:[[NSAttributedString alloc] initWithString:[NSString stringWithFormat:@"%C", LINE_BREAK] attributes:attrs]];
                } else if ([run[@"math"] boolValue]) {
                    MintMath *m = [[MintMath alloc] initWithLatex:text display:[run[@"display"] boolValue]];
                    attrs[NSAttachmentAttributeName] = m;
                    [a appendAttributedString:[[NSAttributedString alloc] initWithString:[NSString stringWithFormat:@"%C", ATTACHMENT] attributes:attrs]];
                } else if (text.length) {
                    [a appendAttributedString:[[NSAttributedString alloc] initWithString:text attributes:attrs]];
                }
            }
            [a appendAttributedString:[[NSAttributedString alloc] initWithString:@"\n" attributes:@{ MintParaKey : p }]];
        }
        if (a.length == 0) [a appendAttributedString:[[NSAttributedString alloc] initWithString:@"\n" attributes:@{ MintParaKey : [MintPara plain] }]];
        tv.nextId = MAX(maxId + 1, (uint64_t)1000);
        tv.restyling = YES;
        [tv.textStorage replaceCharactersInRange:NSMakeRange(0, tv.textStorage.length) withAttributedString:a];
        tv.restyling = NO;
        [tv restyleAll];
        tv.selectedRange = NSMakeRange(0, 0);
        [tv.undo removeAllActions];
        tv.events |= EV_WANT | EV_STATE;
        tv.events &= ~(uint32_t)EV_CHANGED;
        return 1;
    }
}

static NSDictionary *run_json(NSString *text, uint64_t marks, NSString *href, BOOL math, BOOL display, BOOL br) {
    NSMutableDictionary *r = [NSMutableDictionary dictionary];
    r[@"text"] = text;
    r[@"math"] = @(math);
    r[@"display"] = @(display);
    r[@"br"] = @(br);
    r[@"marks"] = @(marks);
    r[@"href"] = href ?: @"";
    return r;
}

static NSArray *lines_json(MintNoteView *tv) {
    NSMutableArray *lines = [NSMutableArray array];
    NSTextStorage *ts = tv.textStorage;
    NSString *s = ts.string;
    for (MintParaInfo *info in tv.paras) {
        MintPara *p = info.para;
        NSMutableArray *levels = [NSMutableArray array];
        for (MintLevel *l in p.levels) {
            [levels addObject:@{ @"kind" : l.kind, @"group" : @(l.group), @"item" : @(l.item), @"checked" : @(l.checked), @"start" : @(l.start) }];
        }
        NSMutableArray *runs = [NSMutableArray array];
        NSRange body = NSMakeRange(info.range.location, info.range.length - 1);
        if (!p.isRule) {
            [ts enumerateAttributesInRange:body options:0 usingBlock:^(NSDictionary *a, NSRange r, __unused BOOL *stop) {
                uint64_t marks = [a[MintMarksKey] unsignedLongLongValue];
                NSString *href = a[MintHrefKey] ?: @"";
                if (p.isCode) {
                    marks = 0;
                    href = @"";
                }
                NSUInteger i = r.location, end = NSMaxRange(r), from = r.location;
                while (i <= end) {
                    unichar ch = i < end ? [s characterAtIndex:i] : 0;
                    BOOL special = i < end && (ch == ATTACHMENT || ch == LINE_BREAK);
                    if (i == end || special) {
                        if (i > from) {
                            NSString *text = [s substringWithRange:NSMakeRange(from, i - from)];
                            NSDictionary *last = runs.lastObject;
                            if (last && ![last[@"math"] boolValue] && ![last[@"br"] boolValue] && [last[@"marks"] unsignedLongLongValue] == marks && [last[@"href"] isEqualToString:href]) {
                                runs[runs.count - 1] = run_json([last[@"text"] stringByAppendingString:text], marks, href, NO, NO, NO);
                            } else {
                                [runs addObject:run_json(text, marks, href, NO, NO, NO)];
                            }
                        }
                        if (special) {
                            if (ch == LINE_BREAK) [runs addObject:run_json(@"", marks, href, NO, NO, YES)];
                            else if ([a[NSAttachmentAttributeName] isKindOfClass:MintMath.class]) {
                                MintMath *m = a[NSAttachmentAttributeName];
                                [runs addObject:run_json(m.latex, marks, href, YES, m.display, NO)];
                            }
                        }
                        from = i + 1;
                    }
                    i++;
                }
            }];
        }
        [lines addObject:@{ @"levels" : levels, @"kind" : p.kind, @"align" : p.align, @"lang" : p.lang, @"block" : @(p.block), @"runs" : runs }];
    }
    return lines;
}

// Copies the note's paragraphs as JSON (`NoteLine`s), UTF-8, into `out`. 1 copied; 0 `out` is too
// small and `len` holds the size needed; -1 no view.
int32_t mint_note_get(uint64_t handle, uint32_t slot, uint8_t *out, size_t cap, uint64_t *len) {
    @autoreleasepool {
        MintNoteView *tv = note_in(handle, slot);
        if (!tv) return -1;
        NSData *d = [NSJSONSerialization dataWithJSONObject:lines_json(tv) options:0 error:nil];
        NSString *s = d ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] : @"[]";
        return copy_out(s, out, cap, len);
    }
}

// What happened in the view since the last poll, as `EV_*` bits. 0 also when there is no view.
uint32_t mint_note_poll(uint64_t handle, uint32_t slot) {
    MintNoteView *tv = note_in(handle, slot);
    if (!tv) return 0;
    if (wanted_formulas().count > 0) tv.events |= EV_WANT;
    uint32_t e = tv.events;
    tv.events = 0;
    return e;
}

// What is active at the caret, as `ACT_*` bits and the marks; 0 when there is no view.
uint64_t mint_note_active(uint64_t handle, uint32_t slot) {
    @autoreleasepool {
        MintNoteView *tv = note_in(handle, slot);
        return tv ? [tv active] : 0;
    }
}

// The TeX of the selected formula. 1 copied, 2 no formula is selected, 0 `out` too small, -1 no view.
int32_t mint_note_math(uint64_t handle, uint32_t slot, uint8_t *out, size_t cap, uint64_t *len) {
    @autoreleasepool {
        MintNoteView *tv = note_in(handle, slot);
        if (!tv) return -1;
        if (!tv.selectedMath) {
            *len = 0;
            return 2;
        }
        return copy_out(tv.selectedMath.latex, out, cap, len);
    }
}

// The formulas waiting for a layout, one per line as "<display 0|1>|<tex>", and forgets them. 1
// copied, 0 `out` too small (nothing forgotten), -1 no view.
int32_t mint_note_wanted(uint64_t handle, uint32_t slot, uint8_t *out, size_t cap, uint64_t *len) {
    @autoreleasepool {
        MintNoteView *tv = note_in(handle, slot);
        if (!tv) return -1;
        // Laying the whole note out finds every formula it shows.
        [tv.layoutManager ensureLayoutForTextContainer:tv.textContainer];
        NSString *s = [wanted_formulas().allObjects componentsJoinedByString:@"\n"];
        int32_t rc = copy_out(s, out, cap, len);
        if (rc == 1) [wanted_formulas() removeAllObjects];
        return rc;
    }
}

// The layout of a formula: `metrics` is width, ascent, descent; `items` as `MintFormula.items`.
// `bad` marks TeX that does not parse, which shows as its source. 1 stored.
int32_t mint_note_formula(uint64_t handle, uint32_t slot, uint32_t display, const uint8_t *tex, size_t ntex, const float *metrics, size_t nmetrics, const float *items, size_t nitems, uint32_t bad) {
    @autoreleasepool {
        MintFormula *f = [[MintFormula alloc] init];
        f.bad = bad != 0 || nmetrics < 3;
        if (nmetrics >= 3) {
            f.width = metrics[0];
            f.ascent = metrics[1];
            f.descent = metrics[2];
        }
        f.items = [NSData dataWithBytes:items length:nitems * sizeof(float)];
        formulas()[formula_key(utf8(tex, ntex), display != 0)] = f;
        MintNoteView *tv = note_in(handle, slot);
        if (tv) {
            [tv.layoutManager invalidateLayoutForCharacterRange:NSMakeRange(0, tv.textStorage.length) actualCharacterRange:NULL];
            [tv setNeedsDisplay:YES];
        }
        return 1;
    }
}

// The link a ⌘-click asked to open, then forgets it. 1 copied, 2 none, 0 too small, -1 no view.
int32_t mint_note_link(uint64_t handle, uint32_t slot, uint8_t *out, size_t cap, uint64_t *len) {
    @autoreleasepool {
        MintNoteView *tv = note_in(handle, slot);
        if (!tv) return -1;
        if (!tv.openLink) {
            *len = 0;
            return 2;
        }
        int32_t rc = copy_out(tv.openLink, out, cap, len);
        if (rc == 1) tv.openLink = nil;
        return rc;
    }
}

// Applies a toolbar command to the selection. `arg` is the command's text: a heading level, a
// mark bit, TeX, "href\ntext", an alignment, or "start". 1 applied, -1 no view, -2 unknown.
int32_t mint_note_command(uint64_t handle, uint32_t slot, uint32_t code, const uint8_t *bytes, size_t n) {
    @autoreleasepool {
        MintNoteView *tv = note_in(handle, slot);
        if (!tv) return -1;
        NSString *arg = utf8(bytes, n);
        BOOL refocus = YES;
        switch (code) {
        case CMD_UNDO:
            if (tv.undo.canUndo) [tv.undo undo];
            break;
        case CMD_REDO:
            if (tv.undo.canRedo) [tv.undo redo];
            break;
        case CMD_HEADING:
            [tv setHeading:[@"h" stringByAppendingString:arg]];
            break;
        case CMD_MARK:
            [tv toggleMark:(uint64_t)arg.longLongValue];
            break;
        case CMD_BULLET:
            [tv toggleList:@"bullet"];
            break;
        case CMD_ORDERED:
            [tv toggleList:@"ordered"];
            break;
        case CMD_TASK:
            [tv toggleList:@"task"];
            break;
        case CMD_QUOTE:
            [tv toggleQuote];
            break;
        case CMD_CODE_BLOCK:
            [tv toggleCodeBlock];
            break;
        case CMD_INSERT_MATH: {
            NSRange sel = tv.selectedRange;
            [tv insertFormula:@"" display:NO range:sel select:YES];
            refocus = NO;
            break;
        }
        case CMD_SET_MATH:
            [tv setMath:arg];
            refocus = NO;
            break;
        case CMD_LEAVE_MATH:
            [tv leaveMath];
            break;
        case CMD_RULE:
            [tv insertRule];
            break;
        case CMD_LINK: {
            NSRange nl = [arg rangeOfString:@"\n"];
            NSString *href = nl.location == NSNotFound ? arg : [arg substringToIndex:nl.location];
            NSString *text = nl.location == NSNotFound ? arg : [arg substringFromIndex:NSMaxRange(nl)];
            [tv setLink:href text:text];
            break;
        }
        case CMD_UNLINK:
            [tv unlink];
            break;
        case CMD_ALIGN:
            [tv setAlign:arg];
            break;
        case CMD_CLEAR:
            [tv clearFormatting];
            break;
        case CMD_FOCUS:
            if ([arg isEqualToString:@"start"]) tv.selectedRange = NSMakeRange(0, 0);
            break;
        default:
            return -2;
        }
        if (refocus && tv.window) [tv.window makeFirstResponder:tv];
        tv.events |= EV_STATE;
        return 1;
    }
}

// --- Driving a view from the tests -------------------------------------------------------------

// Types `text` at the caret as one undo step, as an input method commits it.
int32_t mint_note_type(uint64_t handle, uint32_t slot, const uint8_t *bytes, size_t n) {
    @autoreleasepool {
        MintNoteView *tv = note_in(handle, slot);
        if (!tv) return -1;
        NSString *s = utf8(bytes, n);
        // One character at a time, so the formula rule sees each `$` as typed.
        [s enumerateSubstringsInRange:NSMakeRange(0, s.length) options:NSStringEnumerationByComposedCharacterSequences usingBlock:^(NSString *ch, __unused NSRange r, __unused NSRange e, __unused BOOL *stop) {
            [tv insertText:ch replacementRange:NSMakeRange(NSNotFound, 0)];
        }];
        [tv breakUndoCoalescing];
        [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
        return 1;
    }
}

// Presses a key: `key` a key code (Return, Tab, Delete, Escape), `mods` 1 Shift, 2 Cmd.
int32_t mint_note_key(uint64_t handle, uint32_t slot, uint32_t key, uint32_t mods) {
    @autoreleasepool {
        MintNoteView *tv = note_in(handle, slot);
        if (!tv) return -1;
        BOOL shift = (mods & 1) != 0;
        if (key == KEY_RETURN || key == KEY_ENTER) {
            if (shift) [tv insertLineBreak:nil];
            else [tv insertNewline:nil];
        } else if (key == KEY_DELETE) {
            [tv deleteBackward:nil];
        } else {
            NSEventModifierFlags flags = 0;
            if (shift) flags |= NSEventModifierFlagShift;
            if (mods & 2) flags |= NSEventModifierFlagCommand;
            NSString *chars = key == KEY_TAB ? @"\t" : key == KEY_ESCAPE ? @"\x1b" : @"";
            NSEvent *ev = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:flags timestamp:0 windowNumber:tv.window.windowNumber context:nil characters:chars charactersIgnoringModifiers:chars isARepeat:NO keyCode:(unsigned short)key];
            [tv keyDown:ev];
        }
        [tv breakUndoCoalescing];
        [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
        return 1;
    }
}

// Selects UTF-16 range `start..start+len`. 1 done, -1 no view or out of range.
int32_t mint_note_select(uint64_t handle, uint32_t slot, uint64_t start, uint64_t len) {
    MintNoteView *tv = note_in(handle, slot);
    if (!tv || start + len >= tv.textStorage.length + (len == 0 ? 1 : 0)) return -1;
    tv.selectedRange = NSMakeRange(start, len);
    return 1;
}

// Clicks the checkbox of the task item whose first paragraph is paragraph `index`. 1 clicked,
// 0 that paragraph starts no task item, -1 no view.
int32_t mint_note_click_task(uint64_t handle, uint32_t slot, uint64_t index) {
    @autoreleasepool {
        MintNoteView *tv = note_in(handle, slot);
        if (!tv) return -1;
        if (index >= tv.paras.count) return 0;
        MintParaInfo *info = tv.paras[index];
        for (NSNumber *d in info.markers) {
            MintLevel *l = info.para.levels[d.unsignedIntegerValue];
            if ([l.kind isEqualToString:@"task"]) {
                [tv toggleTask:l];
                return 1;
            }
        }
        return 0;
    }
}

// Types `text` into the selected formula's source box, replacing it, as the learner would. 1 typed,
// 0 no box is open, -1 no view.
int32_t mint_note_math_type(uint64_t handle, uint32_t slot, const uint8_t *bytes, size_t n) {
    @autoreleasepool {
        MintNoteView *tv = note_in(handle, slot);
        if (!tv) return -1;
        if (!tv.mathField.superview) return 0;
        tv.mathField.stringValue = utf8(bytes, n);
        [tv.mathField.delegate controlTextDidChange:[NSNotification notificationWithName:NSControlTextDidChangeNotification object:tv.mathField]];
        return 1;
    }
}

// Presses Enter in the formula's source box. 1 pressed, 0 no box is open, -1 no view.
int32_t mint_note_math_enter(uint64_t handle, uint32_t slot) {
    @autoreleasepool {
        MintNoteView *tv = note_in(handle, slot);
        if (!tv) return -1;
        if (!tv.mathField.superview) return 0;
        [(id<NSTextFieldDelegate>)tv.mathField.delegate control:tv.mathField textView:[[NSTextView alloc] init] doCommandBySelector:@selector(insertNewline:)];
        [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
        return 1;
    }
}

// The count of loads the view has taken (`mint_note_load`'s seq); 0 also when there is no view.
uint64_t mint_note_loaded(uint64_t handle, uint32_t slot) {
    MintNoteView *tv = note_in(handle, slot);
    return tv ? tv.loadSeq : 0;
}

// Lets the run loop turn, as it does between two clicks, so the undo manager closes its group.
int32_t mint_note_settle(void) {
    [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
    return 1;
}

// Gives the view the keyboard. 1 taken, 0 refused, -1 no view.
int32_t mint_note_focus(uint64_t handle, uint32_t slot) {
    MintNoteView *tv = note_in(handle, slot);
    if (!tv || !tv.window) return -1;
    return [tv.window makeFirstResponder:tv] ? 1 : 0;
}

// The view's plain text, terminators as "\n" and formulas as U+FFFC; for the tests.
int32_t mint_note_text(uint64_t handle, uint32_t slot, uint8_t *out, size_t cap, uint64_t *len) {
    @autoreleasepool {
        MintNoteView *tv = note_in(handle, slot);
        if (!tv) return -1;
        return copy_out(tv.textStorage.string, out, cap, len);
    }
}

// Draws the slot's view into a PNG at `path`, for the screenshots. 1 written, 0 failed, -1 no view.
int32_t mint_note_snapshot(uint64_t handle, uint32_t slot, const uint8_t *path, size_t n) {
    @autoreleasepool {
        NSView *content = mint_host_content(handle, slot);
        MintNoteView *tv = note_in(handle, slot);
        if (!content || !tv) return -1;
        NSRect b = content.bounds;
        if (NSIsEmptyRect(b)) return 0;
        NSBitmapImageRep *rep = [content bitmapImageRepForCachingDisplayInRect:b];
        [content cacheDisplayInRect:b toBitmapImageRep:rep];
        NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        return [png writeToFile:utf8(path, n) atomically:YES] ? 1 : 0;
    }
}
