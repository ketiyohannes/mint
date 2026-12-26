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
enum { FLAG_WEBRTC_OFF = 1, FLAG_WORKS_HIDDEN = 2 };
enum { EV_MESSAGE = 1, EV_LOADED = 2, EV_ENDED = 3, EV_NAVIGATED = 4, EV_PAGE_READ = 5 };
enum { PLACE_VISIBLE = 1, PLACE_OVERLAY = 2 };
// Blood's host event kind for a key, as the window would have sent it.
enum { UI_EVENT_KEY = 7 };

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

@implementation MintWebView
- (BOOL)performKeyEquivalent:(NSEvent *)e {
    if (forward_chord(self, e)) return YES;
    return [super performKeyEquivalent:e];
}
- (void)keyDown:(NSEvent *)e {
    if (forward_chord(self, e)) return;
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
    if (!path || [path containsString:@"\\"] || [path containsString:@"\0"]) return nil;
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

static void deliver(MintWeb *v, NSString *text) {
    [v.wv callAsyncJavaScript:DELIVER arguments:@{ @"text": text } inFrame:nil inContentWorld:v.world completionHandler:nil];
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

static bool allowed(MintWeb *v, NSURL *url) {
    NSString *s = url.scheme.lowercaseString;
    if ([url.absoluteString isEqualToString:@"about:blank"]) return true;
    switch (v.reach) {
    case REACH_NOTHING: return [s isEqualToString:scheme_of(v)];
    case REACH_OPEN_WEB: return [s isEqualToString:@"http"] || [s isEqualToString:@"https"];
    case REACH_PLAYER: return [s isEqualToString:@"https"] && [url.host.lowercaseString isEqualToString:@"www.youtube-nocookie.com"];
    }
    return false;
}

@interface MintDelegate : NSObject <WKNavigationDelegate, WKUIDelegate>
@property (nonatomic) uint64_t view;
@end
@implementation MintDelegate
- (void)webView:(WKWebView *)wv decidePolicyForNavigationAction:(WKNavigationAction *)a decisionHandler:(void (^)(WKNavigationActionPolicy))h {
    (void)wv;
    MintWeb *v = view_of(self.view);
    h(v && allowed(v, a.request.URL) ? WKNavigationActionPolicyAllow : WKNavigationActionPolicyCancel);
}
- (void)webView:(WKWebView *)wv didCommitNavigation:(WKNavigation *)n {
    (void)wv; (void)n;
    @autoreleasepool {
        MintWeb *v = view_of(self.view);
        if (!v) return;
        v.page++;
        v.loaded = false;
        v.clipper.mintPage = v.page;
        MintEvent *e = event_of(EV_LOADED, v.ident);
        e.page = v.page;
        queue_event(e);
        navigated(v);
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
- (void)webViewWebContentProcessDidTerminate:(WKWebView *)wv {
    (void)wv;
    MintWeb *v = view_of(self.view);
    if (!v) return;
    v.loaded = false;
    queue_event(event_of(EV_ENDED, v.ident));
}
- (WKWebView *)webView:(WKWebView *)wv createWebViewWithConfiguration:(WKWebViewConfiguration *)c forNavigationAction:(WKNavigationAction *)a windowFeatures:(WKWindowFeatures *)f {
    (void)wv; (void)c; (void)a; (void)f;
    return nil;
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

static void rule_page(MintWeb *v) {
    if (v.reach != REACH_NOTHING) return;
    NSURL *url = [NSURL URLWithString:[scheme_of(v) stringByAppendingString:@"://app/index.html"]];
    [v.wv loadRequest:[NSURLRequest requestWithURL:url]];
}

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
        c.preferences.javaScriptCanOpenWindowsAutomatically = NO;
        c.mediaTypesRequiringUserActionForPlayback = WKAudiovisualMediaTypeAll;
        MintWebView *wv = [[MintWebView alloc] initWithFrame:NSMakeRect(0, 0, 100, 100) configuration:c];
        MintDelegate *d = [MintDelegate new];
        d.view = v.ident;
        wv.navigationDelegate = d;
        wv.UIDelegate = d;
        wv.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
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
        if (!v || !u || v.reach == REACH_NOTHING || !allowed(v, u)) return;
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
        [v.wv callAsyncJavaScript:@"return document.documentElement ? document.documentElement.outerHTML : ''" arguments:@{} inFrame:nil inContentWorld:v.world
                completionHandler:^(id value, NSError *err) {
            if (!view_of(which)) return;
            MintEvent *e = event_of(EV_PAGE_READ, which);
            e.text = utf8(!err && [value isKindOfClass:[NSString class]] ? value : @"");
            queue_event(e);
        }];
    }
}

void mint_host_web_seek(uint64_t ident, double seconds) {
    @autoreleasepool {
        MintWeb *v = view_of(ident);
        if (!v || v.bridge != BRIDGE_SEEK_ONLY || !isfinite(seconds) || seconds < 0) return;
        [v.wv callAsyncJavaScript:@"const m = document.querySelector('video'); if (m) m.currentTime = seconds" arguments:@{ @"seconds": @(seconds) } inFrame:nil inContentWorld:v.world completionHandler:nil];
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
