// host.Native.Live's web views (live.blood). Every entry runs on the main thread inside an
// autorelease pool of its own: Blood's loop has a pool only around its event pump, and without
// one a destroyed WKWebView is never freed and its WebContent process stays up (embed spike).
//
// A view is keyed by its slot, so moving it to another window reparents it and never reloads it.
// Its container sits in the window's content view above Blood's UiMetalView and below Blood's
// UiOverlayMetalView, which Blood adds lazily and on top, so that order is checked on every
// placement. A window that closes takes no view with it: its containers are detached first.
//
// Events wait in one bounded queue, oldest first. Queuing one writes a byte to the wake pipe,
// which the window loop sleeps on; mint_host_web_next drains the pipe once the queue is empty.
// A flood of page messages past the bound drops messages and counts them; it never blocks.
#include <dlfcn.h>
#include <fcntl.h>
#include <unistd.h>
#include <errno.h>
#include <stdio.h>
#include <string.h>
#include <limits.h>
#include <signal.h>
#include <mach-o/dyld.h>
#include <objc/message.h>
#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>
#import <WebKit/WebKit.h>
#include "answer.h"

void *blood_mac_nswindow(uint64_t host);
float blood_ui_ui_scale(uint64_t host);
uint64_t blood_ui_post_event(uint64_t host, uint64_t kind, uint64_t mods, int64_t a, int64_t b);

// The codes live.blood passes; kinds.blood's rules are the one source of their values.
enum { KIND_BROWSER = 0, KIND_VIDEO = 1, KIND_EDITOR = 2, KIND_IMPORTER = 3, KIND_EXERCISE = 4, KIND_DIAGRAM = 5 };
enum { STORE_LASTING = 0, STORE_TEMPORARY = 1, STORE_PER_DOCUMENT = 2, STORE_NOTHING = 3 };
enum { REACH_OPEN_WEB = 0, REACH_PLAYER = 1, REACH_NOTHING = 2 };
enum { BRIDGE_ISOLATED_READS = 0, BRIDGE_SEEK_ONLY = 1, BRIDGE_BUNDLED = 2, BRIDGE_BYTES_IN = 3, BRIDGE_CHECKED = 4 };
enum { FLAG_WEBRTC_OFF = 1, FLAG_WORKS_HIDDEN = 2, FLAG_FULL_SCREEN = 4, FLAG_WRITES_CLIPBOARD = 8 };
enum { EV_MESSAGE = 1, EV_LOADED = 2, EV_ENDED = 3, EV_NAVIGATED = 4, EV_PAGE_READ = 5 };
enum { PLACE_VISIBLE = 1, PLACE_OVERLAY = 2 };
// Blood's host event kind for a key, as the window would have sent it.
enum { UI_EVENT_KEY = 7 };
// The F12 key's virtual key code (kVK_F12).
enum { KEY_F12 = 111 };

// Enough for any kind's largest message (an exercise result, 32 MiB) twice over, and for a
// burst of small ones; past either bound page messages are dropped and counted.
static const NSUInteger MAX_EVENTS = 4096;
static const NSUInteger MAX_EVENT_BYTES = 64u << 20;

// The Browser tab's one lasting store, so logins outlive the app.
static NSString *const LASTING_STORE = @"6D696E74-0000-4000-8000-62726F777365";

static double uptime_ms(void) { return (double)clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e6; }

// ---- events and the wake pipe ----

@interface MintEvent : NSObject
@property (nonatomic) uint64_t kind, view, page, run, at, main, bits, titleLength;
@property (nonatomic, strong) NSData *text;
@end
@implementation MintEvent
@end

static NSMutableArray<MintEvent *> *g_events;
static NSUInteger g_event_bytes = 0;
static uint64_t g_dropped = 0;
static int g_wake[2] = { -1, -1 };
static bool g_woken = false;

static bool open_wake(void) {
    if (g_wake[0] >= 0) return true;
    int fds[2];
    if (pipe(fds) != 0) return false;
    for (int i = 0; i < 2; i++) {
        fcntl(fds[i], F_SETFL, fcntl(fds[i], F_GETFL) | O_NONBLOCK);
        fcntl(fds[i], F_SETFD, FD_CLOEXEC);
    }
    g_wake[0] = fds[0];
    g_wake[1] = fds[1];
    return true;
}

static void wake(void) {
    if (g_woken || !open_wake()) return;
    char one = 1;
    ssize_t n;
    do n = write(g_wake[1], &one, 1); while (n < 0 && errno == EINTR);
    // A full pipe already wakes the loop.
    g_woken = true;
}

static void drain_wake(void) {
    if (g_wake[0] < 0) return;
    char buf[64];
    for (;;) {
        ssize_t n = read(g_wake[0], buf, sizeof buf);
        if (n > 0) continue;
        if (n < 0 && errno == EINTR) continue;
        break;
    }
    g_woken = false;
}

// Messages may be dropped; what a view's life depends on never is.
static void queue_event(MintEvent *e) {
    if (!g_events) g_events = [NSMutableArray array];
    NSUInteger n = e.text.length;
    if (e.kind == EV_MESSAGE && (g_events.count >= MAX_EVENTS || g_event_bytes + n > MAX_EVENT_BYTES)) {
        g_dropped++;
        return;
    }
    [g_events addObject:e];
    g_event_bytes += n;
    wake();
}

static MintEvent *event_of(uint64_t kind, uint64_t view) {
    MintEvent *e = [MintEvent new];
    e.kind = kind;
    e.view = view;
    e.at = (uint64_t)uptime_ms();
    e.text = [NSData data];
    return e;
}

static NSData *utf8(NSString *s) { return [s ?: @"" dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:YES] ?: [NSData data]; }

// ---- views ----

@interface MintFlipView : NSView
@end
@implementation MintFlipView
- (BOOL)isFlipped { return YES; }
@end

@class MintWeb;

// What sits in the window: it clips to the slot's clip, and holds the rounder that holds the web
// view. The test host reads its mint* properties to check placement from outside.
@interface MintSlotView : MintFlipView
@property (nonatomic) uint64_t mintView;
@property (nonatomic) uint32_t mintSlot;
@property (nonatomic) uint64_t mintPlaced;
@property (nonatomic) uint64_t mintParents;
@property (nonatomic) uint64_t mintPage;
@property (nonatomic) uint64_t mintLoads;
@end
@implementation MintSlotView
@end

@interface MintWebView : WKWebView
@property (nonatomic) uint64_t mintHost;
@end

@interface MintWeb : NSObject
@property (nonatomic) uint64_t ident;
@property (nonatomic) uint32_t kind, slot, storage, reach, bridge, flags;
@property (nonatomic) bool slotted, loaded;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, strong) MintWebView *wv;
@property (nonatomic, strong) MintSlotView *clipper;
@property (nonatomic, strong) MintFlipView *rounder;
@property (nonatomic, strong) WKContentWorld *world;
@property (nonatomic, strong) id delegate;
@property (nonatomic, strong) id bridgeHandler;
@property (nonatomic, strong) NSMutableArray<NSString *> *pending;
@property (nonatomic) uint64_t host, page, run, seen;
// The page the host loaded, and whether that load has not committed yet: an app view's main
// frame goes nowhere else.
@property (nonatomic, strong) NSURL *home;
@property (nonatomic) bool homeLoading;
// The hang check: when the unanswered ping was sent (0 for none), which ping it was, and whether
// the view's process was ended for not answering.
@property (nonatomic) double pingSent;
@property (nonatomic) uint64_t pingSeq;
@property (nonatomic) bool ended;
// The placement last applied, so a frame that changes nothing moves nothing.
@property (nonatomic) bool placed;
- (const float *)numbers;
- (void)setNumbers:(const float *)n;
@property (nonatomic) uint32_t placeFlags;
@property (nonatomic) CGFloat placedScale, placedHeight;
@end
@implementation MintWeb {
    float _nums[12];
}
- (const float *)numbers { return _nums; }
- (void)setNumbers:(const float *)n { memcpy(_nums, n, sizeof _nums); }
@end

static NSMutableDictionary<NSNumber *, MintWeb *> *g_views;
static NSMutableDictionary<NSNumber *, NSNumber *> *g_by_slot;
static uint64_t g_next_view = 1;
static uint64_t g_generation = 0;
static NSArray<NSNumber *> *g_chord_keys, *g_chord_mods;

static MintWeb *view_of(uint64_t ident) { return ident ? g_views[@(ident)] : nil; }

// ---- app shortcuts while a web view has the keyboard ----

static uint32_t mods_of(NSEventModifierFlags f) {
    uint32_t m = 0;
    if (f & NSEventModifierFlagCommand) m |= 1u;
    if (f & NSEventModifierFlagShift) m |= 2u;
    if (f & NSEventModifierFlagOption) m |= 4u;
    if (f & NSEventModifierFlagControl) m |= 8u;
    return m;
}

// Sends a chord in the app's table to the window as the key it is, so the app's binding runs.
static bool forward_chord(MintWebView *wv, NSEvent *e) {
    if (e.type != NSEventTypeKeyDown || wv.mintHost == 0 || g_chord_keys.count == 0) return false;
    NSString *plain = e.charactersIgnoringModifiers.lowercaseString;
    if (plain.length != 1) return false;
    uint32_t ch = [plain characterAtIndex:0];
    uint32_t mods = mods_of(e.modifierFlags);
    for (NSUInteger i = 0; i < g_chord_keys.count; i++) {
        if (g_chord_keys[i].unsignedIntValue != ch || g_chord_mods[i].unsignedIntValue != mods) continue;
        return blood_ui_post_event(wv.mintHost, UI_EVENT_KEY, mods, (int64_t)ch, (int64_t)e.keyCode) == 1;
    }
    return false;
}

// ---- the Web Inspector ----

// A source build is one not inside an .app; only there does F12 open the Web Inspector.
static bool source_build(void) { return ![NSBundle.mainBundle.bundlePath hasSuffix:@".app"]; }

// The inspector is WebKit's private _WKInspector. A WebKit without it, or without one of the three
// calls used here, opens no inspector, and F12 reaches the page like any other key.
static bool toggle_inspector(WKWebView *wv) {
    if (!source_build()) return false;
    SEL get = NSSelectorFromString(@"_inspector");
    if (![wv respondsToSelector:get]) return false;
    id i = ((id (*)(id, SEL))objc_msgSend)(wv, get);
    SEL visible = NSSelectorFromString(@"isVisible"), show = NSSelectorFromString(@"show"), close = NSSelectorFromString(@"close");
    if (![i respondsToSelector:visible] || ![i respondsToSelector:show] || ![i respondsToSelector:close]) return false;
    bool open = ((BOOL (*)(id, SEL))objc_msgSend)(i, visible);
    ((void (*)(id, SEL))objc_msgSend)(i, open ? close : show);
    return true;
}

static bool is_f12(NSEvent *e) { return e.type == NSEventTypeKeyDown && e.keyCode == KEY_F12 && (e.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask & ~NSEventModifierFlagFunction) == 0; }

@implementation MintWebView
- (BOOL)performKeyEquivalent:(NSEvent *)e {
    if (forward_chord(self, e)) return YES;
    if (is_f12(e) && self.window.firstResponder == self && toggle_inspector(self)) return YES;
    return [super performKeyEquivalent:e];
}
- (void)keyDown:(NSEvent *)e {
    if (forward_chord(self, e)) return;
    if (is_f12(e) && toggle_inspector(self)) return;
    [super keyDown:e];
}
@end

// ---- mint's own pages ----

// The web root: what the test host names through mint_testhost_web_root, a symbol only it has;
// else Contents/Resources/web in a bundle; else the folder `web` beside the executable.
static NSString *web_root(void) {
    static NSString *root;
    if (root) return root;
    const char *(*testing)(void) = (const char *(*)(void))dlsym(RTLD_MAIN_ONLY, "mint_testhost_web_root");
    const char *given = testing ? testing() : NULL;
    if (given && given[0] == '/') {
        root = @(given);
    } else if ([NSBundle.mainBundle.bundlePath hasSuffix:@".app"]) {
        root = [NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"web"];
    } else {
        char exe[PATH_MAX], real[PATH_MAX];
        uint32_t n = sizeof exe;
        if (_NSGetExecutablePath(exe, &n) == 0 && realpath(exe, real)) root = [[@(real) stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"web"];
        else root = @"";
    }
    return root;
}

static NSDictionary<NSString *, NSString *> *content_types(void) {
    static NSDictionary *types;
    if (!types) types = @{ @"html": @"text/html; charset=utf-8", @"js": @"text/javascript; charset=utf-8", @"mjs": @"text/javascript; charset=utf-8",
                           @"css": @"text/css; charset=utf-8", @"wasm": @"application/wasm", @"zip": @"application/zip",
                           @"json": @"application/json; charset=utf-8", @"svg": @"image/svg+xml", @"png": @"image/png",
                           @"woff2": @"font/woff2" };
    return types;
}

// A kind's pages, from its own folder of the web root only. The path rules are those of
// src/main/diagramProtocol.ts: host `app`, no encoded separators or NULs, no dot segments or
// hidden files, known types only, runtime data only under pyodide/, nothing outside the folder.
@interface MintPages : NSObject <WKURLSchemeHandler>
@property (nonatomic, copy) NSString *scheme, *folder;
@end
@implementation MintPages
- (NSString *)fileFor:(NSURL *)url {
    if (![url.scheme isEqualToString:self.scheme] || ![url.host isEqualToString:@"app"]) return nil;
    NSString *path = url.path;
    if (!path || [path containsString:@"\\"] || [path rangeOfString:[NSString stringWithFormat:@"%C", (unichar)0]].location != NSNotFound) return nil;
    NSMutableArray *segments = [NSMutableArray array];
    for (NSString *s in [path componentsSeparatedByString:@"/"]) if (s.length) [segments addObject:s];
    if (!segments.count) [segments addObject:@"index.html"];
    for (NSString *s in segments) if ([s hasPrefix:@"."] || [s containsString:@"/"]) return nil;
    NSString *ext = [segments.lastObject pathExtension].lowercaseString;
    if (!content_types()[ext]) return nil;
    if (([ext isEqual:@"wasm"] || [ext isEqual:@"zip"] || [ext isEqual:@"json"]) && ![segments[0] isEqual:@"pyodide"]) return nil;
    NSString *base = self.folder.stringByStandardizingPath;
    NSString *file = [base stringByAppendingPathComponent:[segments componentsJoinedByString:@"/"]].stringByStandardizingPath;
    char real[PATH_MAX], realBase[PATH_MAX];
    if (!realpath(base.fileSystemRepresentation, realBase) || !realpath(file.fileSystemRepresentation, real)) return nil;
    NSString *r = @(real), *rb = @(realBase);
    return [r hasPrefix:[rb stringByAppendingString:@"/"]] ? r : nil;
}
- (void)webView:(WKWebView *)wv startURLSchemeTask:(id<WKURLSchemeTask>)task {
    (void)wv;
    @autoreleasepool {
        NSURL *url = task.request.URL;
        NSString *file = [task.request.HTTPMethod isEqualToString:@"GET"] ? [self fileFor:url] : nil;
        NSData *body = file ? [NSData dataWithContentsOfFile:file] : nil;
        NSInteger status = body ? 200 : 404;
        if (!body) body = [@"Not found" dataUsingEncoding:NSUTF8StringEncoding];
        NSString *type = file ? content_types()[file.pathExtension.lowercaseString] : @"text/plain; charset=utf-8";
        NSDictionary *headers = @{ @"Content-Type": type, @"Content-Length": [NSString stringWithFormat:@"%lu", (unsigned long)body.length],
                                   @"Content-Security-Policy": @"default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data: blob:; font-src 'self'; connect-src 'self'; object-src 'none'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'",
                                   @"X-Content-Type-Options": @"nosniff", @"Referrer-Policy": @"no-referrer", @"Cache-Control": @"no-cache" };
        [task didReceiveResponse:[[NSHTTPURLResponse alloc] initWithURL:url statusCode:status HTTPVersion:@"HTTP/1.1" headerFields:headers]];
        [task didReceiveData:body];
        [task didFinish];
    }
}
- (void)webView:(WKWebView *)wv stopURLSchemeTask:(id<WKURLSchemeTask>)task { (void)wv; (void)task; }
@end

static NSString *scheme_of(MintWeb *v) { return [@"mint-" stringByAppendingString:v.name]; }

// ---- messages from pages ----

@interface MintBridge : NSObject <WKScriptMessageHandler>
@property (nonatomic) uint64_t view;
@end
@implementation MintBridge
- (void)userContentController:(WKUserContentController *)ucc didReceiveScriptMessage:(WKScriptMessage *)m {
    (void)ucc;
    @autoreleasepool {
        MintWeb *v = view_of(self.view);
        if (!v) return;
        NSString *body = nil;
        if ([m.body isKindOfClass:[NSString class]]) body = m.body;
        else if ([NSJSONSerialization isValidJSONObject:m.body]) body = [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:m.body options:0 error:nil] encoding:NSUTF8StringEncoding];
        if (!body) { g_dropped++; return; }
        MintEvent *e = event_of(EV_MESSAGE, v.ident);
        e.page = v.page;
        e.run = v.run;
        e.main = m.frameInfo.isMainFrame ? 1 : 0;
        e.text = utf8(body);
        queue_event(e);
    }
}
@end

// The relay of a kind that talks only through an isolated world, in that world of the main frame
// only. The page posts with window.postMessage; the relay passes on what the page itself posted
// (trusted events from this window) as JSON text. mint's own messages arrive as `message` events
// mint dispatches, which are untrusted, so the relay never sends them back.
static NSString *const RELAY =
    @"(() => {\n"
     "  const out = window.webkit.messageHandlers.mint\n"
     "  addEventListener('message', (e) => {\n"
     "    if (!e.isTrusted || e.source !== window) return\n"
     "    let text\n"
     "    try { text = JSON.stringify(e.data) } catch { return }\n"
     "    if (typeof text === 'string') out.postMessage(text)\n"
     "  })\n"
     "})()\n";

// How mint's message reaches the page: a `message` event whose data is the JSON text.
static NSString *const DELIVER = @"dispatchEvent(new MessageEvent('message', { data: text }))";

// What mint runs in a page carries no user gesture, so a page cannot borrow one from mint's
// message, seek or ping to open a window as if the learner had clicked: WebKit's public call runs
// its script as if the learner had acted, and its private one can say otherwise. A WebKit without
// that call runs mint's scripts with a gesture, and then nothing an exercise or a diagram opens
// reaches the system browser (learner_did).
static SEL gestureless(void) { return NSSelectorFromString(@"_callAsyncJavaScript:arguments:inFrame:inContentWorld:withUserGesture:completionHandler:"); }

static bool runs_without_gesture(WKWebView *wv) { return [wv respondsToSelector:gestureless()]; }

static void run_script(WKWebView *wv, NSString *body, NSDictionary *args, WKContentWorld *world, void (^done)(id, NSError *)) {
    if (runs_without_gesture(wv)) {
        ((void (*)(id, SEL, NSString *, NSDictionary *, id, WKContentWorld *, BOOL, void (^)(id, NSError *)))objc_msgSend)(wv, gestureless(), body, args, nil, world, NO, done);
        return;
    }
    [wv callAsyncJavaScript:body arguments:args inFrame:nil inContentWorld:world completionHandler:done];
}

static void deliver(MintWeb *v, NSString *text) { run_script(v.wv, DELIVER, @{ @"text": text }, v.world, nil); }

// ---- the video player ----

// Electron's player address and the Referer it sends, without which YouTube refuses to play.
static NSString *const PLAYER_ORIGIN = @"https://www.youtube-nocookie.com";
static NSString *const PLAYER_QUERY = @"?enablejsapi=1&rel=0&modestbranding=1";
static NSString *const PLAYER_REFERER = @"https://mint.local/";

// Whether this is the test host, which has a symbol the shipped app does not.
static bool test_host(void) { return dlsym(RTLD_MAIN_ONLY, "mint_testhost_web_root") != NULL; }

// The player's origin: YouTube's, or a local stand-in the test host names through
// mint_testhost_player_origin, so no test reaches the internet. The test host without a stand-in
// gets none, and its Video views load nothing.
static NSString *player_origin(void) {
    if (!test_host()) return PLAYER_ORIGIN;
    const char *(*given)(void) = (const char *(*)(void))dlsym(RTLD_MAIN_ONLY, "mint_testhost_player_origin");
    const char *o = given ? given() : NULL;
    return o && o[0] ? @(o) : nil;
}

static bool video_id(NSString *s) {
    if (s.length != 11) return false;
    NSCharacterSet *ok = [NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-"];
    return [s rangeOfCharacterFromSet:ok.invertedSet].location == NSNotFound;
}

static NSString *pattern_of(NSString *s) { return [NSRegularExpression escapedPatternForString:s]; }

// What the player may load besides its own page: YouTube's player code and images, its video
// streams and fonts, and the script it checks the viewer with. Everything else is blocked, in
// every frame, redirects included. With a stand-in, only the stand-in's origin.
static NSArray<NSString *> *player_allows(NSString *origin) {
    if (![origin isEqualToString:PLAYER_ORIGIN]) return @[ [@"^" stringByAppendingString:[pattern_of(origin) stringByAppendingString:@"[/?#]"]] ];
    return @[ @"^https://([^/?#]+\\.)?youtube-nocookie\\.com[/?#]", @"^https://([^/?#]+\\.)?youtube\\.com[/?#]", @"^https://([^/?#]+\\.)?ytimg\\.com[/?#]",
              @"^https://([^/?#]+\\.)?ggpht\\.com[/?#]", @"^https://([^/?#]+\\.)?googlevideo\\.com[/?#]", @"^https://fonts\\.gstatic\\.com[/?#]",
              @"^https://jnn-pa\\.googleapis\\.com[/?#]", @"^https://www\\.google\\.com/js/" ];
}

// The frames the player's page may hold: its own origin's, or YouTube's.
static bool player_frame(NSURL *url, NSString *origin) {
    NSString *u = url.absoluteString;
    if (![origin isEqualToString:PLAYER_ORIGIN]) return [u hasPrefix:[origin stringByAppendingString:@"/"]];
    NSString *h = url.host.lowercaseString;
    bool yt = [h isEqualToString:@"youtube-nocookie.com"] || [h hasSuffix:@".youtube-nocookie.com"] || [h isEqualToString:@"youtube.com"] || [h hasSuffix:@".youtube.com"];
    return [url.scheme.lowercaseString isEqualToString:@"https"] && yt;
}

// The content rules every Video view loads with, compiled once; views opened before they are
// ready wait for them.
static WKContentRuleList *g_player_rules;
static bool g_player_compiling = false;
static NSMutableArray<NSNumber *> *g_player_waiting;

static void load_player(MintWeb *v);
static void watch_hangs(void);

static void compile_player_rules(NSString *origin) {
    if (g_player_rules || g_player_compiling) return;
    g_player_compiling = true;
    NSMutableArray *rules = [NSMutableArray arrayWithObject:@{ @"trigger": @{ @"url-filter": @".*" }, @"action": @{ @"type": @"block" } }];
    for (NSString *p in [player_allows(origin) arrayByAddingObjectsFromArray:@[ @"^data:", @"^blob:" ]])
        [rules addObject:@{ @"trigger": @{ @"url-filter": p }, @"action": @{ @"type": @"ignore-previous-rules" } }];
    NSString *json = [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:rules options:0 error:nil] encoding:NSUTF8StringEncoding];
    [[WKContentRuleListStore defaultStore] compileContentRuleListForIdentifier:@"mint-player" encodedContentRuleList:json completionHandler:^(WKContentRuleList *list, NSError *err) {
        g_player_compiling = false;
        if (!list) fprintf(stderr, "mint: the video player's rules did not compile (%s), so videos will not load\n", err.localizedDescription.UTF8String ?: "");
        g_player_rules = list;
        NSArray *waiting = g_player_waiting;
        g_player_waiting = nil;
        for (NSNumber *n in waiting) {
            MintWeb *w = g_views[n];
            if (w) load_player(w);
        }
    }];
}

static void load_player(MintWeb *v) {
    if (!g_player_rules || !v.home) return;
    [v.wv.configuration.userContentController addContentRuleList:g_player_rules];
    NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:v.home];
    [r setValue:PLAYER_REFERER forHTTPHeaderField:@"Referer"];
    v.homeLoading = true;
    [v.wv loadRequest:r];
}

// ---- navigation ----

static void navigated(MintWeb *v) {
    if (v.kind != KIND_BROWSER) return;
    MintEvent *e = event_of(EV_NAVIGATED, v.ident);
    NSString *url = v.wv.URL.absoluteString ?: @"", *title = v.wv.title ?: @"";
    NSData *t = utf8(title);
    NSMutableData *text = [utf8(url) mutableCopy];
    [text appendData:t];
    e.text = text;
    e.titleLength = t.length;
    e.bits = (v.wv.isLoading ? 1u : 0u) | (v.wv.canGoBack ? 2u : 0u) | (v.wv.canGoForward ? 4u : 0u);
    queue_event(e);
}

static bool web_address(NSURL *url) {
    NSString *s = url.scheme.lowercaseString;
    return [s isEqualToString:@"http"] || [s isEqualToString:@"https"];
}

static bool blank(NSURL *url) {
    NSString *u = url.absoluteString;
    return [u isEqualToString:@"about:blank"] || [u isEqualToString:@"about:srcdoc"];
}

static NSString *without_fragment(NSURL *url) {
    NSURLComponents *c = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
    c.fragment = nil;
    return c.string ?: @"";
}

// The Browser tab's pages: http and https only, in every frame. mint's own schemes have no
// handler there, so its pages cannot load in it even by address.
static bool browser_may_load(NSURL *url) { return web_address(url) || blank(url); }

// A frame inside an app view: its own kind's pages, a blank frame, or for the player YouTube's.
static bool frame_may_load(MintWeb *v, NSURL *url) {
    if (blank(url)) return true;
    if (v.reach == REACH_PLAYER) { NSString *o = player_origin(); return o && player_frame(url, o); }
    return [url.scheme.lowercaseString isEqualToString:scheme_of(v)] && [url.host isEqualToString:@"app"];
}

// An app view's main frame shows the page the host loaded and nothing else: while that load is
// on its way it may follow the player's redirects, and afterwards it may only move within the page
// it shows (a fragment, or a reload of the same address).
static bool main_may_load(MintWeb *v, NSURL *url) {
    if (v.homeLoading) {
        if (v.reach == REACH_PLAYER) { NSString *o = player_origin(); return o && player_frame(url, o); }
        return v.home && [without_fragment(url) isEqualToString:without_fragment(v.home)];
    }
    NSURL *now = v.wv.URL;
    return now && [without_fragment(url) isEqualToString:without_fragment(now)];
}

// Whether the learner did this: WebKit's private _isUserInitiated says so for a link or a
// window.open. A WebKit without it trusts nothing an exercise or a diagram did, and for mint's own
// pages and the player relies on WebKit's pop-up blocker, which lets window.open through only
// while the learner acts, and on the link having been clicked.
static bool learner_did(MintWeb *v, WKNavigationAction *a) {
    if (v.bridge == BRIDGE_CHECKED && !runs_without_gesture(v.wv)) return false;
    SEL s = NSSelectorFromString(@"_isUserInitiated");
    if ([a respondsToSelector:s]) return ((BOOL (*)(id, SEL))objc_msgSend)(a, s);
    if (v.bridge == BRIDGE_CHECKED) return false;
    return a.navigationType == WKNavigationTypeLinkActivated || a.targetFrame == nil;
}

// A link the learner followed, or a window the learner opened, in an app view: an http or https
// address opens in the system browser, and nothing else opens anywhere.
static void open_outside(MintWeb *v, WKNavigationAction *a) {
    NSURL *url = a.request.URL;
    if (!url || !web_address(url) || !learner_did(v, a)) return;
    [[NSWorkspace sharedWorkspace] openURL:url];
}

@interface MintDelegate : NSObject <WKNavigationDelegate, WKUIDelegate>
@property (nonatomic) uint64_t view;
@end
@implementation MintDelegate
- (void)webView:(WKWebView *)wv decidePolicyForNavigationAction:(WKNavigationAction *)a decisionHandler:(void (^)(WKNavigationActionPolicy))h {
    (void)wv;
    @autoreleasepool {
        MintWeb *v = view_of(self.view);
        NSURL *url = a.request.URL;
        bool ok = false;
        if (@available(macOS 11.3, *)) {
            if (a.shouldPerformDownload) { h(WKNavigationActionPolicyCancel); return; }
        }
        if (v && url) {
            bool main = a.targetFrame == nil || a.targetFrame.isMainFrame;
            if (v.reach == REACH_OPEN_WEB) ok = browser_may_load(url);
            else if (main) {
                ok = main_may_load(v, url);
                if (!ok && a.navigationType == WKNavigationTypeLinkActivated) open_outside(v, a);
            } else ok = frame_may_load(v, url);
        }
        h(ok ? WKNavigationActionPolicyAllow : WKNavigationActionPolicyCancel);
    }
}
// Nothing is downloaded: what a view cannot show, or what is sent as an attachment, never loads.
- (void)webView:(WKWebView *)wv decidePolicyForNavigationResponse:(WKNavigationResponse *)r decisionHandler:(void (^)(WKNavigationResponsePolicy))h {
    (void)wv;
    NSString *disposition = nil;
    if ([r.response isKindOfClass:[NSHTTPURLResponse class]]) disposition = [((NSHTTPURLResponse *)r.response) valueForHTTPHeaderField:@"Content-Disposition"];
    bool attachment = [disposition.lowercaseString hasPrefix:@"attachment"];
    h(r.canShowMIMEType && !attachment ? WKNavigationResponsePolicyAllow : WKNavigationResponsePolicyCancel);
}
- (void)webView:(WKWebView *)wv didCommitNavigation:(WKNavigation *)n {
    (void)wv; (void)n;
    @autoreleasepool {
        MintWeb *v = view_of(self.view);
        if (!v) return;
        v.page++;
        v.loaded = false;
        v.homeLoading = false;
        v.ended = false;
        v.pingSent = 0;
        v.clipper.mintPage = v.page;
        MintEvent *e = event_of(EV_LOADED, v.ident);
        e.page = v.page;
        queue_event(e);
        navigated(v);
        watch_hangs();
    }
}
- (void)webView:(WKWebView *)wv didFinishNavigation:(WKNavigation *)n {
    (void)wv; (void)n;
    @autoreleasepool {
        MintWeb *v = view_of(self.view);
        if (!v) return;
        v.loaded = true;
        v.clipper.mintLoads++;
        NSArray *waiting = v.pending;
        v.pending = [NSMutableArray array];
        for (NSString *text in waiting) deliver(v, text);
        navigated(v);
    }
}
- (void)webView:(WKWebView *)wv didFailNavigation:(WKNavigation *)n withError:(NSError *)err {
    (void)wv; (void)n; (void)err;
    MintWeb *v = view_of(self.view);
    if (v) navigated(v);
}
- (void)webView:(WKWebView *)wv didFailProvisionalNavigation:(WKNavigation *)n withError:(NSError *)err {
    (void)wv; (void)n; (void)err;
    MintWeb *v = view_of(self.view);
    if (!v) return;
    v.homeLoading = false;
    navigated(v);
}
- (void)webViewWebContentProcessDidTerminate:(WKWebView *)wv {
    (void)wv;
    MintWeb *v = view_of(self.view);
    if (!v) return;
    v.loaded = false;
    v.ended = true;
    v.pingSent = 0;
    queue_event(event_of(EV_ENDED, v.ident));
    watch_hangs();
}
// A new window never opens. In the Browser tab an http or https page loads in the same view; in
// an app view it opens in the system browser, when the learner opened it.
- (WKWebView *)webView:(WKWebView *)wv createWebViewWithConfiguration:(WKWebViewConfiguration *)c forNavigationAction:(WKNavigationAction *)a windowFeatures:(WKWindowFeatures *)f {
    (void)c; (void)f;
    @autoreleasepool {
        MintWeb *v = view_of(self.view);
        NSURL *url = a.request.URL;
        if (!v || !url) return nil;
        if (v.reach == REACH_OPEN_WEB) {
            if (web_address(url)) [wv loadRequest:[NSURLRequest requestWithURL:url]];
        } else {
            open_outside(v, a);
        }
        return nil;
    }
}

// ---- what a page may ask for: nothing ----
//
// Alerts, confirms and prompts answer at once, as if dismissed, so a page never waits on a dialog
// nobody sees. File pickers choose nothing. Every permission is denied: camera and microphone
// through the public delegate call, and the others through WebKit's private ones below. A WebKit
// that never calls a private one denies on its own (notifications, storage access, screen capture,
// pointer lock) or never answers the page (geolocation), and nothing is granted either way.
- (void)webView:(WKWebView *)wv runJavaScriptAlertPanelWithMessage:(NSString *)m initiatedByFrame:(WKFrameInfo *)f completionHandler:(void (^)(void))done {
    (void)wv; (void)m; (void)f;
    done();
}
- (void)webView:(WKWebView *)wv runJavaScriptConfirmPanelWithMessage:(NSString *)m initiatedByFrame:(WKFrameInfo *)f completionHandler:(void (^)(BOOL))done {
    (void)wv; (void)m; (void)f;
    done(NO);
}
- (void)webView:(WKWebView *)wv runJavaScriptTextInputPanelWithPrompt:(NSString *)p defaultText:(NSString *)t initiatedByFrame:(WKFrameInfo *)f completionHandler:(void (^)(NSString *))done {
    (void)wv; (void)p; (void)t; (void)f;
    done(nil);
}
- (void)webView:(WKWebView *)wv runOpenPanelWithParameters:(WKOpenPanelParameters *)p initiatedByFrame:(WKFrameInfo *)f completionHandler:(void (^)(NSArray<NSURL *> *))done {
    (void)wv; (void)p; (void)f;
    done(nil);
}
- (void)webView:(WKWebView *)wv requestMediaCapturePermissionForOrigin:(WKSecurityOrigin *)o initiatedByFrame:(WKFrameInfo *)f type:(WKMediaCaptureType)t decisionHandler:(void (^)(WKPermissionDecision))h API_AVAILABLE(macos(12.0)) {
    (void)wv; (void)o; (void)f; (void)t;
    h(WKPermissionDecisionDeny);
}
- (void)_webView:(WKWebView *)wv requestGeolocationPermissionForOrigin:(WKSecurityOrigin *)o initiatedByFrame:(WKFrameInfo *)f decisionHandler:(void (^)(WKPermissionDecision))h API_AVAILABLE(macos(12.0)) {
    (void)wv; (void)o; (void)f;
    h(WKPermissionDecisionDeny);
}
- (void)_webView:(WKWebView *)wv requestGeolocationPermissionForFrame:(WKFrameInfo *)f decisionHandler:(void (^)(BOOL))h {
    (void)wv; (void)f;
    h(NO);
}
- (void)_webView:(WKWebView *)wv requestNotificationPermissionForSecurityOrigin:(WKSecurityOrigin *)o decisionHandler:(void (^)(BOOL))h {
    (void)wv; (void)o;
    h(NO);
}
- (void)_webView:(WKWebView *)wv requestStorageAccessPanelForDomain:(NSString *)d underCurrentDomain:(NSString *)c completionHandler:(void (^)(BOOL))h {
    (void)wv; (void)d; (void)c;
    h(NO);
}
// WebKit's _WKDisplayCapturePermissionDecision: 0 denies.
- (void)_webView:(WKWebView *)wv requestDisplayCapturePermissionForOrigin:(WKSecurityOrigin *)o initiatedByFrame:(WKFrameInfo *)f withSystemAudio:(BOOL)a decisionHandler:(void (^)(NSInteger))h {
    (void)wv; (void)o; (void)f; (void)a;
    h(0);
}
- (void)_webView:(WKWebView *)wv requestDeviceOrientationAndMotionPermissionForOrigin:(WKSecurityOrigin *)o initiatedByFrame:(WKFrameInfo *)f decisionHandler:(void (^)(WKPermissionDecision))h API_AVAILABLE(macos(12.0)) {
    (void)wv; (void)o; (void)f;
    h(WKPermissionDecisionDeny);
}
// Reading the clipboard from a page: WebKit asks before it pastes. Its _WKDOMPasteAccessResponse
// 0 denies; without this call WebKit would show its own paste menu instead.
- (void)_webView:(WKWebView *)wv requestDOMPasteAccessForCategory:(NSInteger)cat elementRect:(CGRect)r originIdentifier:(NSString *)o completionHandler:(void (^)(NSInteger))h {
    (void)wv; (void)cat; (void)r; (void)o;
    h(0);
}
- (void)_webView:(WKWebView *)wv requestDOMPasteAccessWithElementRect:(CGRect)r originIdentifier:(NSString *)o completionHandler:(void (^)(NSInteger))h {
    (void)wv; (void)r; (void)o;
    h(0);
}
@end

// ---- a kind's rules ----
//
// One function per rule, each reading only what live.blood passed from WebKind.rules().

static bool g_switches_checked = false;
static bool g_can_webrtc_off = false, g_can_unthrottle = false;

static void check_switches(void) {
    if (g_switches_checked) return;
    g_switches_checked = true;
    WKPreferences *p = [WKPreferences new];
    g_can_webrtc_off = [p respondsToSelector:NSSelectorFromString(@"_setPeerConnectionEnabled:")];
    g_can_unthrottle = [p respondsToSelector:NSSelectorFromString(@"_setHiddenPageDOMTimerThrottlingEnabled:")];
    if (!g_can_webrtc_off) fprintf(stderr, "mint: this WebKit cannot switch WebRTC off, so exercises and diagrams will not open\n");
    if (!g_can_unthrottle) fprintf(stderr, "mint: this WebKit cannot stop slowing the timers of hidden pages, so imports and runs will be slow\n");
}

static void set_switch(WKPreferences *p, NSString *name, BOOL on) {
    SEL s = NSSelectorFromString(name);
    if ([p respondsToSelector:s]) ((void (*)(id, SEL, BOOL))objc_msgSend)(p, s, on);
}

// Storage: the Browser tab's lasting store, or a new store of the view's own that is forgotten
// with it. A view shows one document, so its own store is a store per document.
static void rule_storage(WKWebViewConfiguration *c, uint32_t storage) {
    WKWebsiteDataStore *store = nil;
    if (storage == STORE_LASTING) {
        if (@available(macOS 14.0, *)) store = [WKWebsiteDataStore dataStoreForIdentifier:[[NSUUID alloc] initWithUUIDString:LASTING_STORE]];
    }
    c.websiteDataStore = store ?: [WKWebsiteDataStore nonPersistentDataStore];
}

// Reach: a kind that reaches nothing outside shows mint's own pages, from its own scheme.
static void rule_reach(WKWebViewConfiguration *c, MintWeb *v) {
    if (v.reach != REACH_NOTHING) return;
    MintPages *pages = [MintPages new];
    pages.scheme = scheme_of(v);
    pages.folder = [web_root() stringByAppendingPathComponent:v.name];
    [c setURLSchemeHandler:pages forURLScheme:pages.scheme];
}

// Bridge: mint's own code talks in the page's world; untrusted code only reaches the relay in an
// isolated world, and cannot see the handler at all. Kinds that send nothing get no handler.
static void rule_bridge(WKWebViewConfiguration *c, MintWeb *v) {
    if (v.bridge == BRIDGE_BUNDLED || v.bridge == BRIDGE_BYTES_IN) {
        v.world = WKContentWorld.pageWorld;
    } else if (v.bridge == BRIDGE_CHECKED) {
        v.world = [WKContentWorld worldWithName:@"mint-bridge"];
        [c.userContentController addUserScript:[[WKUserScript alloc] initWithSource:RELAY injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:YES inContentWorld:v.world]];
    } else {
        v.world = [WKContentWorld worldWithName:@"mint-reader"];
        return;
    }
    MintBridge *b = [MintBridge new];
    b.view = v.ident;
    v.bridgeHandler = b;
    [c.userContentController addScriptMessageHandler:b contentWorld:v.world name:@"mint"];
}

// WebRTC off for untrusted code; a WebKit that cannot switch it off opens no such view.
static bool rule_webrtc(WKWebViewConfiguration *c, uint32_t flags) {
    if (!(flags & FLAG_WEBRTC_OFF)) return true;
    if (!g_can_webrtc_off) return false;
    set_switch(c.preferences, @"_setPeerConnectionEnabled:", NO);
    return true;
}

// A kind that works while no one sees it keeps its timers running at full speed.
static void rule_hidden(WKWebViewConfiguration *c, uint32_t flags) {
    if (!(flags & FLAG_WORKS_HIDDEN)) return;
    if (@available(macOS 14.0, *)) c.preferences.inactiveSchedulingPolicy = WKInactiveSchedulingPolicyNone;
    set_switch(c.preferences, @"_setHiddenPageDOMTimerThrottlingEnabled:", NO);
    set_switch(c.preferences, @"_setHiddenPageDOMTimerThrottlingAutoIncreases:", NO);
}

// Clipboard: writing it is a permission Electron grants only to the main frame of mint's own
// pages, never to the video or a diagram, which were frames there, nor to the Browser tab. A kind
// without it loses the asynchronous clipboard API in every frame (WebKit's private feature switch;
// without it the script below still runs) and document.execCommand's copy and cut; a kind with it
// keeps both in its main frame only. No page may read the clipboard: WebKit pastes only after
// asking the delegate, which denies, except what the same page wrote, so the clipboard API's read
// calls are refused outright in every frame of every kind.
static NSString *const NO_CLIPBOARD =
    @"(() => {\n"
     "  try { Object.defineProperty(Navigator.prototype, 'clipboard', { get: () => undefined, configurable: false }) } catch {}\n"
     "  const exec = Document.prototype.execCommand\n"
     "  const refused = new Set(['copy', 'cut', 'paste'])\n"
     "  Object.defineProperty(Document.prototype, 'execCommand', { configurable: false, writable: false,\n"
     "    value: function (name, ...rest) { return refused.has(String(name).toLowerCase()) ? false : exec.call(this, name, ...rest) } })\n"
     "})()\n";

static NSString *const NO_CLIPBOARD_READS =
    @"(() => {\n"
     "  if (typeof Clipboard !== 'undefined') for (const name of ['read', 'readText']) Object.defineProperty(Clipboard.prototype, name, { configurable: false, writable: false,\n"
     "    value: () => Promise.reject(new DOMException('Reading the clipboard is not allowed.', 'NotAllowedError')) })\n"
     "  const exec = Document.prototype.execCommand\n"
     "  try { Object.defineProperty(Document.prototype, 'execCommand', { configurable: false, writable: false,\n"
     "    value: function (name, ...rest) { return String(name).toLowerCase() === 'paste' ? false : exec.call(this, name, ...rest) } }) } catch {}\n"
     "})()\n";

static void set_feature(WKPreferences *p, NSString *key, BOOL on) {
    SEL list = NSSelectorFromString(@"_features"), set = NSSelectorFromString(@"_setEnabled:forFeature:");
    if (![WKPreferences respondsToSelector:list] || ![p respondsToSelector:set]) return;
    for (id f in ((NSArray *(*)(id, SEL))objc_msgSend)([WKPreferences class], list)) {
        if (![f respondsToSelector:NSSelectorFromString(@"key")] || ![[f valueForKey:@"key"] isEqual:key]) continue;
        ((void (*)(id, SEL, BOOL, id))objc_msgSend)(p, set, on, f);
    }
}

static void rule_clipboard(WKWebViewConfiguration *c, uint32_t flags) {
    set_switch(c.preferences, @"_setDOMPasteAllowed:", NO);
    set_switch(c.preferences, @"_setJavaScriptCanAccessClipboard:", NO);
    bool writes = (flags & FLAG_WRITES_CLIPBOARD) != 0;
    if (!writes) set_feature(c.preferences, @"AsyncClipboardAPIEnabled", NO);
    NSString *src = writes ? [@"if (window !== window.top) " stringByAppendingString:NO_CLIPBOARD] : NO_CLIPBOARD;
    [c.userContentController addUserScript:[[WKUserScript alloc] initWithSource:src injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:NO inContentWorld:WKContentWorld.pageWorld]];
    [c.userContentController addUserScript:[[WKUserScript alloc] initWithSource:NO_CLIPBOARD_READS injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:NO inContentWorld:WKContentWorld.pageWorld]];
}

// Full screen: Electron grants it so the video player can fill the screen; here only the Video
// view may ask for it.
static void rule_full_screen(WKWebViewConfiguration *c, uint32_t flags) {
    if (@available(macOS 12.3, *)) c.preferences.elementFullscreenEnabled = (flags & FLAG_FULL_SCREEN) != 0;
}

// The Web Inspector needs WebKit's developer extras, switched on in source builds only.
static void rule_inspector(WKWebViewConfiguration *c) {
    if (source_build()) set_switch(c.preferences, @"_setDeveloperExtrasEnabled:", YES);
}

// The first page: a kind of mint's own loads its index page; the player loads with its video
// (mint_host_web_play); the Browser tab loads what it is sent to.
static void rule_page(MintWeb *v) {
    if (v.reach != REACH_NOTHING) return;
    v.home = [NSURL URLWithString:[scheme_of(v) stringByAppendingString:@"://app/index.html"]];
    v.homeLoading = true;
    [v.wv loadRequest:[NSURLRequest requestWithURL:v.home]];
}

// ---- the hang check ----
//
// Every view with a page is pinged every PING_S seconds while any view has one, and the timer is
// off otherwise. A ping waits behind whatever the page is running, so a page that has not
// answered for HANG_MS is stuck in one task: its own WebContent process is ended by pid, and
// WebKit reports that as Ended, so the app opens the view again. A page that is only slow answers
// between its tasks. A hidden page still answers, since a script from the app is not one of the
// page's timers that WebKit slows. The clock is CLOCK_UPTIME_RAW, which stops while the Mac
// sleeps, so a sleep never counts as waiting. 10 s is long past any one task of mint's own pages
// (the slowest, a large import, works in many short tasks) and well under the time a learner
// would wait before giving up on a frozen diagram. The timer runs on the main queue, which AppKit
// serves inside the window loop's poll without ending it, so it never wakes the app.
static const double PING_S = 2.0;
static const double HANG_MS = 10000.0;
static dispatch_source_t g_ping_timer;

static bool pinged(MintWeb *v) { return v.page > 0 && !v.ended && v.wv; }

// Ends a view's own process: WebKit's private _webProcessIdentifier names it, and it is ended
// only when no other view shares it. Without that name, or when it is shared, the view is
// reported Ended as it is, and the app's reopening destroys it, which ends its process.
static void end_view(MintWeb *v) {
    v.ended = true;
    v.pingSent = 0;
    SEL s = NSSelectorFromString(@"_webProcessIdentifier");
    pid_t pid = [v.wv respondsToSelector:s] ? ((pid_t (*)(id, SEL))objc_msgSend)(v.wv, s) : 0;
    bool shared = false;
    for (MintWeb *o in g_views.allValues)
        if (o != v && o.wv && [o.wv respondsToSelector:s] && ((pid_t (*)(id, SEL))objc_msgSend)(o.wv, s) == pid) shared = true;
    if (pid > 1 && pid != getpid() && !shared && kill(pid, SIGKILL) == 0) return;
    v.loaded = false;
    queue_event(event_of(EV_ENDED, v.ident));
}

static void ping_all(void) {
    @autoreleasepool {
        double now = uptime_ms();
        for (MintWeb *v in g_views.allValues) {
            if (!pinged(v)) continue;
            if (v.pingSent > 0) {
                if (now - v.pingSent >= HANG_MS) end_view(v);
                continue;
            }
            uint64_t ident = v.ident, seq = ++v.pingSeq;
            v.pingSent = now;
            run_script(v.wv, @"return 0", @{}, WKContentWorld.defaultClientWorld, ^(id value, NSError *err) {
                (void)value; (void)err;
                MintWeb *w = view_of(ident);
                if (w && w.pingSeq == seq) w.pingSent = 0;
            });
        }
        watch_hangs();
    }
}

static void watch_hangs(void) {
    bool any = false;
    for (MintWeb *v in g_views.allValues) any = any || pinged(v);
    if (any && !g_ping_timer) {
        g_ping_timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
        dispatch_source_set_timer(g_ping_timer, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(PING_S * NSEC_PER_SEC)), (uint64_t)(PING_S * NSEC_PER_SEC), (uint64_t)(0.5 * NSEC_PER_SEC));
        dispatch_source_set_event_handler(g_ping_timer, ^{ ping_all(); });
        dispatch_resume(g_ping_timer);
    } else if (!any && g_ping_timer) {
        dispatch_source_cancel(g_ping_timer);
        g_ping_timer = nil;
    }
}

// Whether the hang timer runs, for the test host to check that it stops.
__attribute__((used, visibility("default"))) uint32_t mint_host_web_watching(void) { return g_ping_timer ? 1 : 0; }

// ---- opening and destroying ----

static void on_window_close(NSNotification *n) {
    NSWindow *w = n.object;
    for (MintWeb *v in g_views.allValues) {
        if (v.clipper.window != w) continue;
        [v.clipper removeFromSuperview];
        v.host = 0;
        v.wv.mintHost = 0;
        v.placed = false;
    }
}

static void start(void) {
    if (g_views) return;
    g_views = [NSMutableDictionary dictionary];
    g_by_slot = [NSMutableDictionary dictionary];
    [[NSNotificationCenter defaultCenter] addObserverForName:NSWindowWillCloseNotification object:nil queue:nil usingBlock:^(NSNotification *n) { on_window_close(n); }];
    check_switches();
}

uint64_t mint_host_web_open(uint32_t kind, const uint8_t *name, size_t name_len, uint32_t slot, uint32_t slotted, uint32_t storage, uint32_t reach, uint32_t bridge, uint32_t flags) {
    @autoreleasepool {
        start();
        if (slotted && g_by_slot[@(slot)]) return 0;
        MintWeb *v = [MintWeb new];
        v.ident = g_next_view;
        v.kind = kind;
        v.name = mint_host_string(name, name_len);
        v.slot = slot;
        v.slotted = slotted != 0;
        v.storage = storage;
        v.reach = reach;
        v.bridge = bridge;
        v.flags = flags;
        v.pending = [NSMutableArray array];
        WKWebViewConfiguration *c = [WKWebViewConfiguration new];
        if (!rule_webrtc(c, flags)) return 0;
        g_next_view++;
        rule_storage(c, storage);
        rule_reach(c, v);
        rule_bridge(c, v);
        rule_hidden(c, flags);
        rule_clipboard(c, flags);
        rule_full_screen(c, flags);
        rule_inspector(c);
        c.preferences.javaScriptCanOpenWindowsAutomatically = NO;
        c.mediaTypesRequiringUserActionForPlayback = WKAudiovisualMediaTypeAll;
        MintWebView *wv = [[MintWebView alloc] initWithFrame:NSZeroRect configuration:c];
        MintDelegate *d = [MintDelegate new];
        d.view = v.ident;
        wv.navigationDelegate = d;
        wv.UIDelegate = d;
        MintSlotView *clipper = [[MintSlotView alloc] initWithFrame:NSZeroRect];
        clipper.wantsLayer = YES;
        clipper.layer.masksToBounds = YES;
        clipper.hidden = YES;
        clipper.mintView = v.ident;
        clipper.mintSlot = slot;
        MintFlipView *rounder = [[MintFlipView alloc] initWithFrame:NSZeroRect];
        rounder.wantsLayer = YES;
        rounder.layer.masksToBounds = YES;
        [clipper addSubview:rounder];
        [rounder addSubview:wv];
        v.wv = wv;
        v.delegate = d;
        v.clipper = clipper;
        v.rounder = rounder;
        g_views[@(v.ident)] = v;
        if (v.slotted) g_by_slot[@(slot)] = @(v.ident);
        rule_page(v);
        return v.ident;
    }
}

void mint_host_web_destroy(uint64_t ident) {
    @autoreleasepool {
        MintWeb *v = view_of(ident);
        if (!v) return;
        [g_views removeObjectForKey:@(ident)];
        if (v.slotted && [g_by_slot[@(v.slot)] isEqual:@(ident)]) [g_by_slot removeObjectForKey:@(v.slot)];
        WKUserContentController *ucc = v.wv.configuration.userContentController;
        [ucc removeAllScriptMessageHandlers];
        [ucc removeAllUserScripts];
        v.wv.navigationDelegate = nil;
        v.wv.UIDelegate = nil;
        [v.wv stopLoading];
        [v.wv removeFromSuperview];
        [v.clipper removeFromSuperview];
        v.wv = nil;
        v.rounder = nil;
        v.clipper = nil;
        v.pending = nil;
        watch_hangs();
    }
}

// The player for one video, in a Video view: the id must be exactly 11 characters of A to Z,
// a to z, 0 to 9, _ and -, whatever the caller checked.
void mint_host_web_play(uint64_t ident, const uint8_t *video, size_t len) {
    @autoreleasepool {
        MintWeb *v = view_of(ident);
        NSString *id = mint_host_string(video, len);
        if (!v || v.reach != REACH_PLAYER || v.home || !video_id(id)) return;
        NSString *origin = player_origin();
        if (!origin) { fprintf(stderr, "mint: the test host named no stand-in for the video player, so the video does not load\n"); return; }
        v.home = [NSURL URLWithString:[NSString stringWithFormat:@"%@/embed/%@%@", origin, id, PLAYER_QUERY]];
        if (g_player_rules) { load_player(v); return; }
        if (!g_player_waiting) g_player_waiting = [NSMutableArray array];
        [g_player_waiting addObject:@(ident)];
        compile_player_rules(origin);
    }
}

uint64_t mint_host_web_open_count(void) { return g_views.count; }

uint64_t mint_host_web_dropped(void) { return g_dropped; }

// ---- talking to pages ----

void mint_host_web_send(uint64_t ident, uint64_t run, const uint8_t *body, size_t len) {
    @autoreleasepool {
        MintWeb *v = view_of(ident);
        if (!v || v.bridge == BRIDGE_ISOLATED_READS || v.bridge == BRIDGE_SEEK_ONLY) return;
        v.run = run;
        NSString *text = mint_host_string(body, len);
        if (v.loaded) deliver(v, text);
        else [v.pending addObject:text];
    }
}

void mint_host_web_navigate(uint64_t ident, const uint8_t *url, size_t len) {
    @autoreleasepool {
        MintWeb *v = view_of(ident);
        NSURL *u = [NSURL URLWithString:mint_host_string(url, len)];
        if (!v || !u || v.reach != REACH_OPEN_WEB || !browser_may_load(u)) return;
        [v.wv loadRequest:[NSURLRequest requestWithURL:u]];
    }
}

void mint_host_web_go(uint64_t ident, uint32_t nav) {
    @autoreleasepool {
        MintWeb *v = view_of(ident);
        if (!v) return;
        switch (nav) {
        case 0: [v.wv goBack]; break;
        case 1: [v.wv goForward]; break;
        case 2: [v.wv reload]; break;
        default: [v.wv stopLoading]; break;
        }
    }
}

void mint_host_web_read_page(uint64_t ident) {
    @autoreleasepool {
        MintWeb *v = view_of(ident);
        if (!v || v.bridge != BRIDGE_ISOLATED_READS) return;
        uint64_t which = v.ident;
        run_script(v.wv, @"return document.documentElement ? document.documentElement.outerHTML : ''", @{}, v.world, ^(id value, NSError *err) {
            if (!view_of(which)) return;
            MintEvent *e = event_of(EV_PAGE_READ, which);
            e.text = utf8(!err && [value isKindOfClass:[NSString class]] ? value : @"");
            queue_event(e);
        });
    }
}

void mint_host_web_seek(uint64_t ident, double seconds) {
    @autoreleasepool {
        MintWeb *v = view_of(ident);
        if (!v || v.bridge != BRIDGE_SEEK_ONLY || !isfinite(seconds) || seconds < 0) return;
        run_script(v.wv, @"const m = document.querySelector('video'); if (m) m.currentTime = seconds", @{ @"seconds": @(seconds) }, v.world, nil);
    }
}

void mint_host_web_shortcuts(const uint32_t *keys, size_t nk, const uint32_t *mods, size_t nm) {
    NSMutableArray *k = [NSMutableArray array], *m = [NSMutableArray array];
    for (size_t i = 0; i < nk && i < nm; i++) { [k addObject:@(keys[i])]; [m addObject:@(mods[i])]; }
    g_chord_keys = k;
    g_chord_mods = m;
}

// ---- events ----

int32_t mint_host_web_wake_fd(void) { return open_wake() ? g_wake[0] : -1; }

uint64_t mint_host_web_next(uint64_t *head, size_t nh, uint8_t *buf, size_t cap) {
    @autoreleasepool {
        for (size_t i = 0; i < nh; i++) head[i] = 0;
        if (!g_events.count) { drain_wake(); return 0; }
        MintEvent *e = g_events.firstObject;
        [g_events removeObjectAtIndex:0];
        g_event_bytes -= e.text.length;
        uint64_t fields[8] = { e.kind, e.view, e.page, e.run, e.at, e.main, e.bits, e.titleLength };
        for (size_t i = 0; i < nh && i < 8; i++) head[i] = fields[i];
        if (!g_events.count) drain_wake();
        return mint_host_answer_bytes(e.text, buf, cap);
    }
}

// ---- placement ----

static NSView *subview_of(NSView *root, NSString *cls) {
    for (NSView *s in root.subviews.reverseObjectEnumerator) if ([NSStringFromClass([s class]) isEqualToString:cls]) return s;
    return nil;
}

// Above Blood's own view and, unless the slot is inside an overlay, below Blood's overlay.
static bool in_order(NSView *root, NSView *c, bool overlay) {
    NSArray *subs = root.subviews;
    NSUInteger at = [subs indexOfObjectIdenticalTo:c];
    if (at == NSNotFound) return false;
    NSView *metal = subview_of(root, @"UiMetalView"), *top = subview_of(root, @"UiOverlayMetalView");
    if (metal && [subs indexOfObjectIdenticalTo:metal] > at) return false;
    if (top && !overlay && [subs indexOfObjectIdenticalTo:top] < at) return false;
    if (top && overlay && [subs indexOfObjectIdenticalTo:top] > at) return false;
    return true;
}

static void insert(NSView *root, NSView *c, bool overlay) {
    NSView *top = subview_of(root, @"UiOverlayMetalView");
    if (top && !overlay) [root addSubview:c positioned:NSWindowBelow relativeTo:top];
    else [root addSubview:c];
}

static void apply(MintWeb *v, const float *n, uint32_t flags, NSRect C, NSRect R, CGFloat u, CGFloat H, bool flipped) {
    MintSlotView *c = v.clipper;
    c.frame = NSMakeRect(C.origin.x * u, flipped ? C.origin.y * u : H - (C.origin.y + C.size.height) * u, C.size.width * u, C.size.height * u);
    v.rounder.frame = NSMakeRect((R.origin.x - C.origin.x) * u, (R.origin.y - C.origin.y) * u, R.size.width * u, R.size.height * u);
    v.wv.frame = v.rounder.bounds;
    CALayer *L = v.rounder.layer;
    float tl = n[4], tr = n[5], br = n[6], bl = n[7];
    if (tl == tr && tr == br && br == bl) {
        L.mask = nil;
        L.cornerRadius = tl * u;
    } else {
        L.cornerRadius = 0;
        CGFloat w = R.size.width * u, h = R.size.height * u;
        CGMutablePathRef p = CGPathCreateMutable();
        CGPathMoveToPoint(p, NULL, tl * u, 0);
        CGPathAddLineToPoint(p, NULL, w - tr * u, 0);
        CGPathAddArcToPoint(p, NULL, w, 0, w, tr * u, tr * u);
        CGPathAddLineToPoint(p, NULL, w, h - br * u);
        CGPathAddArcToPoint(p, NULL, w, h, w - br * u, h, br * u);
        CGPathAddLineToPoint(p, NULL, bl * u, h);
        CGPathAddArcToPoint(p, NULL, 0, h, 0, h - bl * u, bl * u);
        CGPathAddLineToPoint(p, NULL, 0, tl * u);
        CGPathAddArcToPoint(p, NULL, 0, 0, tl * u, 0, tl * u);
        CAShapeLayer *m = [CAShapeLayer layer];
        m.path = p;
        CGPathRelease(p);
        L.mask = m;
    }
    c.hidden = (flags & PLACE_VISIBLE) == 0;
}

// Moves one view onto its slot; answers whether anything changed.
static bool place_one(MintWeb *v, uint64_t host, NSView *root, const float *n, uint32_t flags) {
    bool overlay = (flags & PLACE_OVERLAY) != 0;
    bool moved = false;
    if (v.host != host || v.clipper.superview != root) {
        [v.clipper removeFromSuperview];
        insert(root, v.clipper, overlay);
        v.host = host;
        v.wv.mintHost = host;
        v.clipper.mintParents++;
        moved = true;
    } else if (!in_order(root, v.clipper, overlay)) {
        [v.clipper removeFromSuperview];
        insert(root, v.clipper, overlay);
        moved = true;
    }
    CGFloat u = blood_ui_ui_scale(host);
    if (!isfinite(u) || u <= 0) u = 1;
    CGFloat H = root.bounds.size.height;
    bool same = v.placed && v.placeFlags == flags && v.placedScale == u && v.placedHeight == H && memcmp([v numbers], n, 12 * sizeof(float)) == 0;
    if (same && !moved) return false;
    NSRect R = NSMakeRect(n[0], n[1], n[2], n[3]);
    bool unclipped = n[8] == 0 && n[9] == 0 && n[10] == 0 && n[11] == 0;
    NSRect C = unclipped ? R : NSIntersectionRect(R, NSMakeRect(n[8], n[9], n[10], n[11]));
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    apply(v, n, flags, C, R, u, H, root.isFlipped);
    [CATransaction commit];
    [v setNumbers:n];
    v.placeFlags = flags;
    v.placedScale = u;
    v.placedHeight = H;
    v.placed = true;
    v.clipper.mintPlaced++;
    return true;
}

uint64_t mint_host_web_place(const uint64_t *windows, size_t nw, const uint32_t *counts, size_t nc, const uint32_t *slots, size_t ns,
                             const float *numbers, size_t nn, const uint32_t *flags, size_t nf) {
    @autoreleasepool {
        if (!g_views.count) return 0;
        uint64_t changed = 0;
        uint64_t gen = ++g_generation;
        size_t at = 0;
        for (size_t w = 0; w < nw && w < nc; w++) {
            NSWindow *win = windows[w] ? (__bridge NSWindow *)blood_mac_nswindow(windows[w]) : nil;
            NSView *root = win.contentView;
            for (uint32_t k = 0; k < counts[w]; k++, at++) {
                if (at >= ns || at >= nf || 12 * (at + 1) > nn) return changed;
                MintWeb *v = view_of(g_by_slot[@(slots[at])].unsignedLongLongValue);
                if (!v || !root || v.seen == gen) continue;
                v.seen = gen;
                if (place_one(v, windows[w], root, numbers + 12 * at, flags[at])) changed++;
            }
        }
        // A slot no window drew: the view stays where it was, hidden, with its page.
        for (MintWeb *v in g_views.allValues) {
            if (!v.slotted || v.seen == gen || !v.clipper.superview || v.clipper.hidden) continue;
            v.clipper.hidden = YES;
            v.placeFlags &= ~(uint32_t)PLACE_VISIBLE;
            v.clipper.mintPlaced++;
            changed++;
        }
        return changed;
    }
}
