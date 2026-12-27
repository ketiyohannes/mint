// macOS itself, for Settings and the focus timer: whether the system draws dark (followed live, for
// the System theme), whether mint is the active app (a block end notifies only when it is not), the
// focus chime, and opening the data folder in Finder. Also the app's life: the alert a failed start
// shows, and the quit and Dock reopen requests the window loop acts on. Called from the window loop
// on the main thread (`mint.ui.SystemSys`).
#import "host_darwin.h"
#import <objc/runtime.h>
#include <stdatomic.h>

// -1 until the first read; then 0 or 1, refreshed whenever macOS announces an appearance change,
// which also wakes the window loop so the System theme follows at once.
static atomic_int g_dark = -1;
static id g_observer;
static id g_zone_observer;

// The appearance macOS shows in, from the global defaults it writes on every switch (also in
// Auto mode, where it follows the time of day). Read from the preferences rather than from
// `NSApp.effectiveAppearance`, which lags the change notification and needs a running app.
static int read_dark(void) {
    CFPreferencesAppSynchronize(kCFPreferencesAnyApplication);
    CFPropertyListRef value = CFPreferencesCopyAppValue(CFSTR("AppleInterfaceStyle"), kCFPreferencesAnyApplication);
    int dark = 0;
    if (value) {
        if (CFGetTypeID(value) == CFStringGetTypeID()) {
            dark = CFStringCompare((CFStringRef)value, CFSTR("Dark"), kCFCompareCaseInsensitive) == kCFCompareEqualTo;
        }
        CFRelease(value);
    }
    return dark;
}

static void observe_appearance(void) {
    if (g_observer) return;
    g_observer = [[NSDistributedNotificationCenter defaultCenter]
        addObserverForName:@"AppleInterfaceThemeChangedNotification"
                    object:nil
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(__unused NSNotification *note) {
                    atomic_store(&g_dark, read_dark());
                    mint_wake_poke();
                }];
    // The focus timer follows the time zone, which the window loop reads on its turns.
    g_zone_observer = [[NSNotificationCenter defaultCenter]
        addObserverForName:NSSystemTimeZoneDidChangeNotification
                    object:nil
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(__unused NSNotification *note) {
                    mint_wake_poke();
                }];
}

// 1 when macOS draws dark. Cheap after the first call: the observer keeps the answer current.
uint32_t mint_system_dark(void) {
    @autoreleasepool {
        observe_appearance();
        int dark = atomic_load(&g_dark);
        if (dark < 0) {
            dark = read_dark();
            atomic_store(&g_dark, dark);
        }
        return dark ? 1u : 0u;
    }
}

// 1 when mint is the frontmost app.
uint32_t mint_system_active(void) {
    @autoreleasepool {
        return (NSApp && NSApp.isActive) ? 1u : 0u;
    }
}

static NSString *string_of(const uint8_t *bytes, size_t n) {
    if (!bytes || n == 0) return @"";
    NSString *s = [[NSString alloc] initWithBytes:bytes length:n encoding:NSUTF8StringEncoding];
    return s ?: @"";
}

// Sounds still playing. NSSound does not keep itself alive while it plays.
static NSMutableArray<NSSound *> *playing(void) {
    static NSMutableArray *list;
    if (!list) list = [NSMutableArray array];
    return list;
}

// Plays a WAV file held in memory. 1 when it started.
int32_t mint_system_play(const uint8_t *wav, size_t n) {
    @autoreleasepool {
        if (!wav || n < 44) return 0;
        NSSound *sound = [[NSSound alloc] initWithData:[NSData dataWithBytes:wav length:n]];
        if (!sound) return 0;
        NSMutableArray<NSSound *> *list = playing();
        [list filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSSound *s, __unused NSDictionary *b) { return s.isPlaying; }]];
        if (![sound play]) return 0;
        [list addObject:sound];
        return 1;
    }
}

// Opens a folder in Finder. 1 when Finder took it.
int32_t mint_system_open_folder(const uint8_t *path, size_t n) {
    @autoreleasepool {
        NSString *p = string_of(path, n);
        BOOL dir = NO;
        if (p.length == 0 || ![[NSFileManager defaultManager] fileExistsAtPath:p isDirectory:&dir] || !dir) return 0;
        return [[NSWorkspace sharedWorkspace] openURL:[NSURL fileURLWithPath:p isDirectory:YES]] ? 1 : 0;
    }
}

// Shows a modal alert and waits for OK: the start failed before any window opened, and a binary
// launched from Finder has no other way to say why (`dialog.showErrorBox` in the Electron app).
int32_t mint_system_alert(const uint8_t *title, size_t title_n, const uint8_t *body, size_t body_n) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        // A binary started outside its bundle has no Dock icon, and its alert would open behind.
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        if (@available(macOS 14.0, *)) {
            [NSApp activate];
        } else {
            [NSApp activateIgnoringOtherApps:YES];
        }
        NSAlert *alert = [[NSAlert alloc] init];
        alert.alertStyle = NSAlertStyleCritical;
        alert.messageText = string_of(title, title_n);
        alert.informativeText = string_of(body, body_n);
        [alert addButtonWithTitle:@"OK"];
        [alert runModal];
        return 1;
    }
}

// What macOS asked of the app since the window loop last looked, as `MINT_APP_*` bits. The
// toolkit turns a quit into a close of every window and drops the Dock's reopen, so once the
// main window hides on close, neither would reach mint: its app delegate is wrapped to note them.
enum { MINT_APP_QUIT = 1u, MINT_APP_REOPEN = 2u };
static atomic_uint g_app_events;
static IMP g_should_terminate;
static IMP g_cmd_quit;
static IMP g_should_reopen;

static void note_app_event(unsigned bit) {
    atomic_fetch_or(&g_app_events, bit);
    mint_wake_poke();
}

// ⌘Q, the Dock's Quit, logging out.
static NSApplicationTerminateReply mint_should_terminate(id self, SEL cmd, NSApplication *sender) {
    note_app_event(MINT_APP_QUIT);
    return ((NSApplicationTerminateReply (*)(id, SEL, NSApplication *))g_should_terminate)(self, cmd, sender);
}

// The app menu's Quit item, and ⌘Q through it.
static void mint_cmd_quit(id self, SEL cmd, id sender) {
    note_app_event(MINT_APP_QUIT);
    ((void (*)(id, SEL, id))g_cmd_quit)(self, cmd, sender);
}

// A click on the Dock icon, or a launch of the app while it runs.
static BOOL mint_should_reopen(id self, SEL cmd, NSApplication *sender, BOOL visible) {
    note_app_event(MINT_APP_REOPEN);
    return ((BOOL (*)(id, SEL, NSApplication *, BOOL))g_should_reopen)(self, cmd, sender, visible);
}

static IMP wrap_method(Class cls, SEL sel, IMP wrapper) {
    Method m = class_getInstanceMethod(cls, sel);
    return m ? method_setImplementation(m, wrapper) : NULL;
}

// Wraps the delegate once it exists: the toolkit sets it when its first window opens.
static void wrap_app_delegate(void) {
    static bool wrapped;
    if (wrapped || !NSApp || !NSApp.delegate) return;
    wrapped = true;
    Class cls = object_getClass(NSApp.delegate);
    g_should_terminate = wrap_method(cls, @selector(applicationShouldTerminate:), (IMP)mint_should_terminate);
    g_cmd_quit = wrap_method(cls, NSSelectorFromString(@"cmdQuit:"), (IMP)mint_cmd_quit);
    g_should_reopen = wrap_method(cls, @selector(applicationShouldHandleReopen:hasVisibleWindows:), (IMP)mint_should_reopen);
}

uint32_t mint_system_app_events(void) {
    @autoreleasepool {
        wrap_app_delegate();
        return atomic_exchange(&g_app_events, 0u);
    }
}
