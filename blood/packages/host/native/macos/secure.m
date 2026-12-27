// host.Native.Live's secure field (live.blood): an NSSecureTextField on a slot, placed by slots.m.
// What is typed leaves it only through mint_host_secure_take, straight into Blood's buffer, and the
// field is emptied there. Nothing here logs, queues or copies it: the field has no action, its
// editor keeps no undo, copy and cut give nothing, and only Return is reported, without the text.
// Every entry runs on the main thread inside an autorelease pool of its own.
#include <string.h>
#import <objc/runtime.h>
#include "answer.h"
#include "events.h"
#include "slots.h"

// The secure field editor AppKit lends gives nothing to copy, but its cut deletes the selection,
// so the key a learner pasted would vanish. A browser's password field does nothing on either, so
// the editor is switched to a subclass made here, named after its own class, that refuses both.
static BOOL quiet_validate(id self, SEL cmd, id<NSValidatedUserInterfaceItem> item) {
    if (item.action == @selector(cut:) || item.action == @selector(copy:)) return NO;
    Class up = class_getSuperclass(object_getClass(self));
    if (![up instancesRespondToSelector:cmd]) return YES;
    return ((BOOL (*)(id, SEL, id))class_getMethodImplementation(up, cmd))(self, cmd, item);
}
static void quiet_refuse(id self, SEL cmd, id sender) { (void)self; (void)cmd; (void)sender; }
static Class quiet_reported(id self, SEL cmd) { (void)cmd; return class_getSuperclass(object_getClass(self)); }

static Class quiet_class_of(Class original) {
    NSString *name = [@"MintQuiet_" stringByAppendingString:NSStringFromClass(original)];
    Class c = NSClassFromString(name);
    if (c) return c;
    c = objc_allocateClassPair(original, name.UTF8String, 0);
    if (!c) return nil;
    class_addMethod(c, @selector(cut:), (IMP)quiet_refuse, "v@:@");
    class_addMethod(c, @selector(copy:), (IMP)quiet_refuse, "v@:@");
    class_addMethod(c, @selector(validateUserInterfaceItem:), (IMP)quiet_validate, "c@:@");
    class_addMethod(c, @selector(validateMenuItem:), (IMP)quiet_validate, "c@:@");
    class_addMethod(c, @selector(class), (IMP)quiet_reported, "#@:");
    objc_registerClassPair(c);
    return c;
}

// The field editor AppKit lends the field while it is edited is shared by the window, so its undo
// and drops are turned off each time it starts editing this field, and again when typing starts.
static void quiet_editor(NSText *editor) {
    if (![editor isKindOfClass:[NSTextView class]]) return;
    NSTextView *tv = (NSTextView *)editor;
    if (![NSStringFromClass(object_getClass(tv)) hasPrefix:@"MintQuiet_"]) {
        Class c = quiet_class_of(object_getClass(tv));
        if (c) object_setClass(tv, c);
    }
    tv.allowsUndo = NO;
    [tv.undoManager removeAllActionsWithTarget:tv];
    [tv.undoManager removeAllActionsWithTarget:tv.textStorage];
    if (tv.registeredDraggedTypes.count) [tv unregisterDraggedTypes];
}

@interface MintSecureField : NSSecureTextField
@property (nonatomic) uint64_t mintHost;
@end

@implementation MintSecureField
- (BOOL)performKeyEquivalent:(NSEvent *)e {
    if (self.currentEditor && mint_slots_forward_chord(self.mintHost, e)) return YES;
    return [super performKeyEquivalent:e];
}
- (BOOL)becomeFirstResponder {
    BOOL ok = [super becomeFirstResponder];
    if (ok) quiet_editor(self.currentEditor);
    return ok;
}
@end

@interface MintSecure : MintSlot <NSTextFieldDelegate>
@property (nonatomic, strong) MintSecureField *field;
@end

static NSMutableDictionary<NSNumber *, MintSecure *> *g_fields;

static MintSecure *field_of(uint64_t ident) { return ident ? g_fields[@(ident)] : nil; }

@implementation MintSecure
- (NSView *)content { return self.field; }
- (void)hostChanged { self.field.mintHost = self.host; }
- (void)controlTextDidBeginEditing:(NSNotification *)n { quiet_editor(n.userInfo[@"NSFieldEditor"] ?: self.field.currentEditor); }
- (BOOL)control:(NSControl *)c textView:(NSTextView *)tv doCommandBySelector:(SEL)cmd {
    (void)c;
    quiet_editor(tv);
    if (cmd == @selector(insertNewline:)) {
        queue_event(event_of(EV_ENTERED, self.ident));
        return YES;
    }
    return NO;
}
@end

// Empties the field and the editor that holds its text while it is edited.
static void wipe(MintSecure *v) {
    NSText *editor = v.field.currentEditor;
    if ([editor isKindOfClass:[NSTextView class]]) {
        NSTextStorage *ts = ((NSTextView *)editor).textStorage;
        [ts replaceCharactersInRange:NSMakeRange(0, ts.length) withString:@""];
        [((NSTextView *)editor).undoManager removeAllActions];
    }
    v.field.stringValue = @"";
}

uint64_t mint_host_secure_open(uint32_t slot, uint32_t slotted) {
    @autoreleasepool {
        if (slotted && mint_slots_taken(slot)) return 0;
        if (!g_fields) g_fields = [NSMutableDictionary dictionary];
        MintSecure *v = [MintSecure new];
        v.ident = g_next_view++;
        v.slot = slot;
        v.slotted = slotted != 0;
        MintSecureField *f = [[MintSecureField alloc] initWithFrame:NSMakeRect(0, 0, 100, 24)];
        f.placeholderString = @"sk-ant-…";
        f.delegate = v;
        f.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        f.cell.scrollable = YES;
        f.cell.wraps = NO;
        f.allowsEditingTextAttributes = NO;
        f.importsGraphics = NO;
        f.automaticTextCompletionEnabled = NO;
        f.contentType = NSTextContentTypePassword;
        v.field = f;
        [f setAccessibilityLabel:@"Anthropic API key"];
        mint_slots_frame(v, f);
        g_fields[@(v.ident)] = v;
        mint_slots_add(v);
        return v.ident;
    }
}

// The typed text as UTF-8 in buf, and the field emptied; answers its length. Text longer than
// buf stays in the field and only its length is answered, for a call with a buffer that size.
uint64_t mint_host_secure_take(uint64_t ident, uint8_t *buf, size_t cap) {
    @autoreleasepool {
        MintSecure *v = field_of(ident);
        if (!v) return 0;
        NSText *editor = v.field.currentEditor;
        NSString *s = editor ? editor.string : v.field.stringValue;
        NSUInteger n = [s lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
        if (n > cap) return n;
        NSUInteger used = 0;
        if (n > 0 && ![s getBytes:buf maxLength:cap usedLength:&used encoding:NSUTF8StringEncoding options:0 range:NSMakeRange(0, s.length) remainingRange:NULL]) used = 0;
        s = nil;
        wipe(v);
        return used;
    }
}

void mint_host_secure_destroy(uint64_t ident) {
    @autoreleasepool {
        MintSecure *v = field_of(ident);
        if (!v) return;
        [g_fields removeObjectForKey:@(ident)];
        mint_slots_remove(v);
        wipe(v);
        NSWindow *w = v.field.window;
        if (v.field.currentEditor && w) [w makeFirstResponder:nil];
        v.field.delegate = nil;
        [v.field removeFromSuperview];
        [v.clipper removeFromSuperview];
        v.field = nil;
        v.rounder = nil;
        v.clipper = nil;
    }
}

uint64_t mint_host_secure_open_count(void) { return g_fields.count; }
