// host.Native.Live's web views (live.blood). Every entry runs on the main thread inside an
// autorelease pool of its own: Blood's loop has a pool only around its event pump, and without
// one a destroyed WKWebView is never freed and its WebContent process stays up (embed spike).
//
// Where a view sits is slots.m's, shared with every native view, and what it reports goes through
// events.m's queue and wake pipe.
#include <dlfcn.h>
#include <unistd.h>
#include <stdio.h>
#include <string.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <objc/message.h>
#import <AppKit/AppKit.h>
#import <WebKit/WebKit.h>
#include "answer.h"
#include "events.h"
#include "slots.h"

uint64_t blood_ui_post_event(uint64_t host, uint64_t kind, uint64_t mods, int64_t a, int64_t b);

// The codes live.blood passes; kinds.blood's rules are the one source of their values.
enum { KIND_BROWSER = 0, KIND_VIDEO = 1, KIND_EDITOR = 2, KIND_IMPORTER = 3, KIND_EXERCISE = 4, KIND_DIAGRAM = 5 };
enum { STORE_LASTING = 0, STORE_TEMPORARY = 1, STORE_PER_DOCUMENT = 2, STORE_NOTHING = 3 };
enum { REACH_OPEN_WEB = 0, REACH_PLAYER = 1, REACH_NOTHING = 2 };
enum { BRIDGE_ISOLATED_READS = 0, BRIDGE_SEEK_ONLY = 1, BRIDGE_BUNDLED = 2, BRIDGE_BYTES_IN = 3, BRIDGE_CHECKED = 4 };
enum { FLAG_WEBRTC_OFF = 1, FLAG_WORKS_HIDDEN = 2 };
// Blood's host event kind for a key, as the window would have sent it.
enum { UI_EVENT_KEY = 7 };

// The Browser tab's one lasting store, so logins outlive the app.
static NSString *const LASTING_STORE = @"6D696E74-0000-4000-8000-62726F777365";

// ---- views ----

@interface MintWebView : WKWebView
@property (nonatomic) uint64_t mintHost;
@end

@interface MintWeb : MintSlot
@property (nonatomic) uint32_t kind, storage, reach, bridge, flags;
@property (nonatomic) bool loaded;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, strong) MintWebView *wv;
@property (nonatomic, strong) WKContentWorld *world;
@property (nonatomic, strong) id delegate;
@property (nonatomic, strong) id bridgeHandler;
@property (nonatomic, strong) NSMutableArray<NSString *> *pending;
@property (nonatomic) uint64_t page, run;
@end
@implementation MintWeb
- (NSView *)content { return self.wv; }
- (void)hostChanged { self.wv.mintHost = self.host; }
@end

static NSMutableDictionary<NSNumber *, MintWeb *> *g_views;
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
        if (!body) { mint_events_count_dropped(); return; }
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

static void start(void) {
    if (g_views) return;
    g_views = [NSMutableDictionary dictionary];
    check_switches();
}

uint64_t mint_host_web_open(uint32_t kind, const uint8_t *name, size_t name_len, uint32_t slot, uint32_t slotted, uint32_t storage, uint32_t reach, uint32_t bridge, uint32_t flags) {
    @autoreleasepool {
        start();
        if (slotted && mint_slots_taken(slot)) return 0;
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
        v.wv = wv;
        v.delegate = d;
        mint_slots_frame(v, wv);
        g_views[@(v.ident)] = v;
        mint_slots_add(v);
        rule_page(v);
        return v.ident;
    }
}

void mint_host_web_destroy(uint64_t ident) {
    @autoreleasepool {
        MintWeb *v = view_of(ident);
        if (!v) return;
        [g_views removeObjectForKey:@(ident)];
        mint_slots_remove(v);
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
