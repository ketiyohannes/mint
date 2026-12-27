// Web views: the diagram sandbox, the code runner and the browser, each a WKWebView.
//
// A sandboxed view (diagrams, code runs) loads `resources/diagram-sandbox` over the `mint-sandbox:`
// scheme from this file's scheme handler, with the Electron app's content policies as response
// headers, a non-persistent data store, and no navigation off `mint-sandbox://app/`. The pages post
// to `window.parent`; at the top level that is the page itself, so a user script forwards each
// posted message, as JSON text, to the `mint` message handler. Blood polls them with
// `mint_web_poll` and validates every one (`platform/webview.blood`); it sends with `mint_web_send`.
//
// A view is keyed by (window handle, slot). A window view lives in a slot of the view host
// (host_darwin.h); handle 0 is a view of no window, which the code runner uses. A browser view keeps
// a persistent data store and navigates freely. Everything here runs on the main thread.
#import "host_darwin.h"
#import <WebKit/WebKit.h>

// The browser's profile, UI delegate and navigation rules (`browser_darwin.m`).
WKWebsiteDataStore *mint_browser_store(void);
void mint_browser_adopt(WKWebView *view);
WKNavigationActionPolicy mint_browser_policy(WKNavigationAction *action);

// Kinds of view. Keep in step with `WEB_*` in platform/webview.blood.
enum {
    KIND_SANDBOX = 0,
    KIND_RUNNER = 1,
    KIND_BROWSER = 2,
};

// `mint_web_go` actions.
enum {
    GO_BACK = 0,
    GO_FORWARD = 1,
    GO_RELOAD = 2,
    GO_STOP = 3,
};

// The content policies of `src/shared/diagramProtocol.ts`, byte for byte; `index.html` and
// `runner.html` declare the same in a meta tag, which `platform/webview_tests.blood` checks.
static NSString *const SANDBOX_CSP = @"default-src 'none'; script-src 'self' 'unsafe-eval' 'unsafe-inline' mint-sandbox:; style-src 'self' 'unsafe-inline'; img-src data: blob:; connect-src 'none'; base-uri 'none'; form-action 'none'";
static NSString *const RUNNER_CSP = @"default-src 'none'; script-src 'self' 'unsafe-eval' 'wasm-unsafe-eval' mint-sandbox: blob:; worker-src blob:; connect-src mint-sandbox:; base-uri 'none'; form-action 'none'";

static NSString *const SCHEME = @"mint-sandbox";
static NSString *const HOST = @"app";
static NSString *const ORIGIN = @"mint-sandbox://app/";

// A hostile page must not fill memory through the bridge.
static const NSUInteger MAX_MESSAGE = 4u << 20;
static const NSUInteger MAX_INBOX = 512;

// Posted messages go to the native side as JSON text. Messages the host itself posts (the types
// the pages take in) are not echoed back.
static NSString *const FORWARDER = @"(function () {\n"
                                   @"  var h = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.mint;\n"
                                   @"  if (!h) return;\n"
                                   @"  var inbound = { load: 1, param: 1, highlight: 1, resize: 1, run: 1 };\n"
                                   @"  window.addEventListener('message', function (e) {\n"
                                   @"    if (e.source !== window) return;\n"
                                   @"    var d = e.data;\n"
                                   @"    if (!d || typeof d !== 'object' || inbound[d.type] === 1) return;\n"
                                   @"    try { h.postMessage(JSON.stringify(d)); } catch (err) {}\n"
                                   @"  }, false);\n"
                                   @"})();";

static NSDictionary<NSString *, NSString *> *content_types(void) {
    static NSDictionary *d;
    if (!d) {
        d = @{
            @"html": @"text/html; charset=utf-8",
            @"js": @"text/javascript; charset=utf-8",
            @"mjs": @"text/javascript; charset=utf-8",
            @"css": @"text/css; charset=utf-8",
            // The code runner's Python runtime.
            @"wasm": @"application/wasm",
            @"zip": @"application/zip",
            @"json": @"application/json; charset=utf-8",
        };
    }
    return d;
}

static BOOL is_hex(unichar c) { return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F'); }

// The path of a `mint-sandbox://app` URL, percent-decoded, without its query and fragment; nil for
// another scheme or host, a malformed escape, or bytes that are not UTF-8.
static NSString *sandbox_path(NSString *url) {
    NSString *origin = @"mint-sandbox://app";
    if (url.length < origin.length || [[url substringToIndex:origin.length] caseInsensitiveCompare:origin] != NSOrderedSame) return nil;
    NSString *rest = [url substringFromIndex:origin.length];
    NSRange cut = [rest rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"?#"]];
    if (cut.location != NSNotFound) rest = [rest substringToIndex:cut.location];
    if (rest.length > 0 && [rest characterAtIndex:0] != '/') return nil;
    for (NSUInteger i = 0; i < rest.length; i++) {
        if ([rest characterAtIndex:i] != '%') continue;
        if (i + 2 >= rest.length || !is_hex([rest characterAtIndex:i + 1]) || !is_hex([rest characterAtIndex:i + 2])) return nil;
    }
    return rest.stringByRemovingPercentEncoding;
}

// The file a sandbox URL names inside `root` (the diagram-sandbox folder), or nil: a foreign scheme
// or host, an unknown file type, an encoded separator or NUL, a dot segment or hidden file, a
// runtime file outside `pyodide/`, or anything that would leave `root`. The port of
// `resolveSandboxPath` in src/main/diagramProtocol.ts.
static NSString *resolve_path(NSString *root, NSString *url) {
    if (root.length == 0 || url.length == 0) return nil;
    NSString *path = sandbox_path(url);
    if (!path) return nil;
    for (NSUInteger i = 0; i < path.length; i++) {
        unichar c = [path characterAtIndex:i];
        if (c == 0 || c == '\\') return nil;
    }
    NSMutableArray<NSString *> *segments = [NSMutableArray array];
    for (NSString *s in [path componentsSeparatedByString:@"/"]) {
        if (s.length > 0) [segments addObject:s];
    }
    if (segments.count == 0) [segments addObject:@"index.html"];
    for (NSString *s in segments) {
        if ([s hasPrefix:@"."]) return nil;
    }
    NSString *ext = segments.lastObject.pathExtension.lowercaseString;
    if (ext.length == 0 || !content_types()[ext]) return nil;
    BOOL runtime_only = [ext isEqualToString:@"wasm"] || [ext isEqualToString:@"zip"] || [ext isEqualToString:@"json"];
    if (runtime_only && ![segments.firstObject isEqualToString:@"pyodide"]) return nil;
    NSString *absolute = root.isAbsolutePath ? root : [NSFileManager.defaultManager.currentDirectoryPath stringByAppendingPathComponent:root];
    NSString *base = absolute.stringByStandardizingPath;
    NSString *file = [base stringByAppendingPathComponent:[segments componentsJoinedByString:@"/"]].stringByStandardizingPath;
    return [file hasPrefix:[base stringByAppendingString:@"/"]] ? file : nil;
}

@interface MintWeb : NSObject <WKScriptMessageHandler, WKURLSchemeHandler, WKNavigationDelegate>
@property(nonatomic, copy) NSString *root;
@property(nonatomic) uint32_t kind;
@property(nonatomic, strong) WKWebView *view;
@property(nonatomic, strong) NSMutableArray<NSString *> *inbox;
@property(nonatomic) uint32_t loads;
@property(nonatomic) uint32_t denied;
@property(nonatomic) uint32_t dropped;
// A browser view's address, title and progress are watched (`BROWSER_WATCHED`) while this is set.
@property(nonatomic) BOOL watching;
@end

// What the Browser tab shows of its view (`mint_web_info`). A change wakes the window loop, which
// reads the view only on its turns.
static NSArray<NSString *> *BROWSER_WATCHED(void) {
    return @[ @"URL", @"title", @"loading", @"canGoBack", @"canGoForward", @"estimatedProgress" ];
}

@implementation MintWeb

// Every message and load wakes the window loop: Blood reads them on its next turn.
- (void)push:(NSString *)text {
    if (text.length > MAX_MESSAGE || self.inbox.count >= MAX_INBOX) {
        self.dropped++;
        return;
    }
    [self.inbox addObject:text];
    mint_wake_poke();
}

- (void)setLoads:(uint32_t)loads {
    _loads = loads;
    mint_wake_poke();
}

- (void)observeValueForKeyPath:(NSString *)path ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    (void)path;
    (void)object;
    (void)change;
    (void)context;
    mint_wake_poke();
}

- (void)userContentController:(WKUserContentController *)controller didReceiveScriptMessage:(WKScriptMessage *)message {
    (void)controller;
    // Only the main frame's forwarder speaks; anything else is not the page mint loaded.
    if (!message.frameInfo.isMainFrame || ![message.body isKindOfClass:NSString.class]) return;
    [self push:(NSString *)message.body];
}

- (void)webView:(WKWebView *)view startURLSchemeTask:(id<WKURLSchemeTask>)task {
    (void)view;
    NSURL *url = task.request.URL;
    NSString *file = [task.request.HTTPMethod.uppercaseString isEqualToString:@"GET"] ? resolve_path(self.root, url.absoluteString) : nil;
    NSData *body = file ? [NSData dataWithContentsOfFile:file] : nil;
    NSMutableDictionary *headers = [NSMutableDictionary dictionaryWithDictionary:@{
        @"X-Content-Type-Options": @"nosniff",
        @"Referrer-Policy": @"no-referrer",
        @"Cache-Control": @"no-cache",
        @"Access-Control-Allow-Origin": @"*",
    }];
    if (body) {
        headers[@"Content-Type"] = content_types()[file.pathExtension.lowercaseString];
        headers[@"Content-Security-Policy"] = [file.lastPathComponent isEqualToString:@"runner.html"] ? RUNNER_CSP : SANDBOX_CSP;
    } else {
        headers[@"Content-Type"] = @"text/plain; charset=utf-8";
        body = [@"Not found" dataUsingEncoding:NSUTF8StringEncoding];
    }
    NSHTTPURLResponse *response = [[NSHTTPURLResponse alloc] initWithURL:url statusCode:file ? 200 : 404 HTTPVersion:@"HTTP/1.1" headerFields:headers];
    [task didReceiveResponse:response];
    [task didReceiveData:body];
    [task didFinish];
}

- (void)webView:(WKWebView *)view stopURLSchemeTask:(id<WKURLSchemeTask>)task {
    (void)view;
    (void)task;
}

// A sandboxed page never leaves `mint-sandbox://app/`: a sketch could otherwise reach the network by
// navigating.
- (void)webView:(WKWebView *)view decidePolicyForNavigationAction:(WKNavigationAction *)action decisionHandler:(void (^)(WKNavigationActionPolicy))decide {
    (void)view;
    if (self.kind == KIND_BROWSER) {
        decide(mint_browser_policy(action));
        return;
    }
    NSString *url = action.request.URL.absoluteString ?: @"";
    BOOL inside = [url hasPrefix:ORIGIN] || [url isEqualToString:@"mint-sandbox://app"] || [url isEqualToString:@"about:blank"];
    if (!inside) self.denied++;
    decide(inside ? WKNavigationActionPolicyAllow : WKNavigationActionPolicyCancel);
}

- (void)webView:(WKWebView *)view didFinishNavigation:(WKNavigation *)navigation {
    (void)view;
    (void)navigation;
    self.loads++;
}

// The page's process died (memory, a crash): load it again. The page says `ready` once more and Blood
// sends its state again.
- (void)webViewWebContentProcessDidTerminate:(WKWebView *)view {
    [view reload];
}

@end

static NSMutableDictionary<NSString *, MintWeb *> *webs(void) {
    static NSMutableDictionary *d;
    if (!d) d = [NSMutableDictionary dictionary];
    return d;
}

static NSString *web_key(uint64_t handle, uint32_t slot) { return [NSString stringWithFormat:@"%llu/%u", handle, slot]; }

static NSString *string_of(const uint8_t *bytes, size_t n) {
    if (n == 0) return @"";
    return [[NSString alloc] initWithBytes:bytes length:n encoding:NSUTF8StringEncoding] ?: @"";
}

// Copies `s` into `out`. 1 copied, 2 `out` is too small (`*len` is the size needed).
static int32_t copy_out(NSString *s, uint8_t *out, size_t cap, uint64_t *len) {
    NSData *d = [s dataUsingEncoding:NSUTF8StringEncoding] ?: [NSData data];
    *len = d.length;
    if (d.length > cap) return 2;
    if (d.length) memcpy(out, d.bytes, d.length);
    return 1;
}

// Stops watching the view of `w` before it goes.
static void forget_view(MintWeb *w) {
    if (!w.watching) return;
    for (NSString *key in BROWSER_WATCHED()) [w.view removeObserver:w forKeyPath:key];
    w.watching = NO;
}

static MintWeb *web_at(uint64_t handle, uint32_t slot) {
    MintWeb *w = webs()[web_key(handle, slot)];
    if (!w) return nil;
    // A window that closed took its slot views along (`mint_host_drop`): the web view goes too.
    if (handle != 0 && !w.view.superview) {
        [w.view.configuration.userContentController removeScriptMessageHandlerForName:@"mint"];
        forget_view(w);
        [webs() removeObjectForKey:web_key(handle, slot)];
        return nil;
    }
    return w;
}

static WKWebView *make_view(MintWeb *w, NSRect frame) {
    WKWebViewConfiguration *cfg = [[WKWebViewConfiguration alloc] init];
    if (w.kind == KIND_BROWSER) {
        cfg.websiteDataStore = mint_browser_store();
    } else {
        cfg.websiteDataStore = WKWebsiteDataStore.nonPersistentDataStore;
        [cfg setURLSchemeHandler:w forURLScheme:SCHEME];
        WKUserScript *forward = [[WKUserScript alloc] initWithSource:FORWARDER injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:YES];
        [cfg.userContentController addUserScript:forward];
    }
    [cfg.userContentController addScriptMessageHandler:w name:@"mint"];
    WKWebView *v = [[WKWebView alloc] initWithFrame:frame configuration:cfg];
    v.navigationDelegate = w;
    if (w.kind == KIND_BROWSER) {
        mint_browser_adopt(v);
        for (NSString *key in BROWSER_WATCHED()) [v addObserver:w forKeyPath:key options:0 context:NULL];
        w.watching = YES;
    }
    return v;
}


// Makes the view of (handle, slot) and loads `page` in it, or leaves the one there. Sandboxed kinds
// load `mint-sandbox://app/<page>` from `root`; a browser loads `page` as a URL when it is not empty.
// 1 made, 0 already there, -1 no window has `handle`, -2 a sandboxed view with no `root`.
int32_t mint_web_mount(uint64_t handle, uint32_t slot, uint32_t kind, const uint8_t *root, size_t rn, const uint8_t *page, size_t pn) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        if (web_at(handle, slot)) return 0;
        NSString *dir = string_of(root, rn);
        if (kind != KIND_BROWSER && dir.length == 0) return -2;
        NSView *content = nil;
        if (handle != 0) {
            content = mint_host_content(handle, slot);
            if (!content) return -1;
        }
        MintWeb *w = [[MintWeb alloc] init];
        w.root = dir;
        w.kind = kind;
        w.inbox = [NSMutableArray array];
        NSRect frame = content ? content.bounds : NSMakeRect(0, 0, 800, 600);
        w.view = make_view(w, frame);
        if (content) {
            w.view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
            [content addSubview:w.view];
        }
        webs()[web_key(handle, slot)] = w;
        NSString *target = string_of(page, pn);
        NSString *address = kind == KIND_BROWSER ? target : [ORIGIN stringByAppendingString:target];
        NSURL *url = address.length ? [NSURL URLWithString:address] : nil;
        if (url) [w.view loadRequest:[NSURLRequest requestWithURL:url]];
        return 1;
    }
}

// Removes the view of (handle, slot). 1 removed, 0 there was none.
int32_t mint_web_unmount(uint64_t handle, uint32_t slot) {
    @autoreleasepool {
        MintWeb *w = web_at(handle, slot);
        if (!w) return 0;
        [w.view stopLoading];
        [w.view.configuration.userContentController removeScriptMessageHandlerForName:@"mint"];
        [w.view removeFromSuperview];
        forget_view(w);
        [webs() removeObjectForKey:web_key(handle, slot)];
        return 1;
    }
}

// Posts `json` (one JSON value) to the page, as the Electron host posts to its frame.
// 1 sent, -1 no view.
int32_t mint_web_send(uint64_t handle, uint32_t slot, const uint8_t *json, size_t n) {
    @autoreleasepool {
        MintWeb *w = web_at(handle, slot);
        if (!w) return -1;
        NSString *script = [NSString stringWithFormat:@"window.postMessage(%@, '*');", string_of(json, n)];
        [w.view evaluateJavaScript:script completionHandler:nil];
        return 1;
    }
}

// Takes the oldest message the page posted. 1 taken, 0 none waiting, 2 `out` is too small (`*len`
// is the size needed; the message stays), -1 no view.
int32_t mint_web_poll(uint64_t handle, uint32_t slot, uint8_t *out, size_t cap, uint64_t *len) {
    @autoreleasepool {
        MintWeb *w = web_at(handle, slot);
        if (!w) return -1;
        if (w.inbox.count == 0) return 0;
        int32_t rc = copy_out(w.inbox.firstObject, out, cap, len);
        if (rc == 1) [w.inbox removeObjectAtIndex:0];
        return rc;
    }
}

// How many times the page finished loading; -1 no view.
int32_t mint_web_loads(uint64_t handle, uint32_t slot) {
    MintWeb *w = web_at(handle, slot);
    return w ? (int32_t)w.loads : -1;
}

// How many navigations off `mint-sandbox://app/` were refused; -1 no view.
int32_t mint_web_denied(uint64_t handle, uint32_t slot) {
    MintWeb *w = web_at(handle, slot);
    return w ? (int32_t)w.denied : -1;
}

// Runs `js` in the page. Its value comes back as a message `{"type":"eval","id":id,"ok":bool,
// "value":string}` (a string is kept, anything else is described). The browser reads a page's HTML
// this way. 1 started, -1 no view.
int32_t mint_web_eval(uint64_t handle, uint32_t slot, uint64_t eval_id, const uint8_t *js, size_t n) {
    @autoreleasepool {
        MintWeb *w = web_at(handle, slot);
        if (!w) return -1;
        __weak MintWeb *weak = w;
        [w.view evaluateJavaScript:string_of(js, n) completionHandler:^(id result, NSError *error) {
            MintWeb *strong = weak;
            if (!strong) return;
            NSString *text = error ? error.localizedDescription : ([result isKindOfClass:NSString.class] ? (NSString *)result : (result ? [NSString stringWithFormat:@"%@", result] : @""));
            NSDictionary *m = @{ @"type": @"eval", @"id": @(eval_id), @"ok": @(error == nil), @"value": text ?: @"" };
            NSData *d = [NSJSONSerialization dataWithJSONObject:m options:0 error:nil];
            if (d) [strong push:[[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding]];
        }];
        return 1;
    }
}

// Loads `url` in a browser view. 1 started, 0 not a URL, -1 no view, -2 not a browser.
int32_t mint_web_navigate(uint64_t handle, uint32_t slot, const uint8_t *url, size_t n) {
    @autoreleasepool {
        MintWeb *w = web_at(handle, slot);
        if (!w) return -1;
        if (w.kind != KIND_BROWSER) return -2;
        NSURL *u = [NSURL URLWithString:string_of(url, n)];
        if (!u) return 0;
        [w.view loadRequest:[NSURLRequest requestWithURL:u]];
        return 1;
    }
}

// Back, forward, reload or stop. 1 done, 0 nothing to do, -1 no view.
int32_t mint_web_go(uint64_t handle, uint32_t slot, uint32_t action) {
    @autoreleasepool {
        MintWeb *w = web_at(handle, slot);
        if (!w) return -1;
        switch (action) {
        case GO_BACK:
            if (!w.view.canGoBack) return 0;
            [w.view goBack];
            return 1;
        case GO_FORWARD:
            if (!w.view.canGoForward) return 0;
            [w.view goForward];
            return 1;
        case GO_RELOAD:
            [w.view reload];
            return 1;
        case GO_STOP:
            [w.view stopLoading];
            return 1;
        default:
            return 0;
        }
    }
}

// Where the view is, as JSON: {"url","title","loading","back","forward","progress"}. 1 copied, 2
// `out` is too small (`*len` is the size needed), -1 no view.
int32_t mint_web_info(uint64_t handle, uint32_t slot, uint8_t *out, size_t cap, uint64_t *len) {
    @autoreleasepool {
        MintWeb *w = web_at(handle, slot);
        if (!w) return -1;
        WKWebView *v = w.view;
        NSDictionary *m = @{
            @"url": v.URL.absoluteString ?: @"",
            @"title": v.title ?: @"",
            @"loading": @(v.loading),
            @"back": @(v.canGoBack),
            @"forward": @(v.canGoForward),
            @"progress": @(v.estimatedProgress),
        };
        NSData *d = [NSJSONSerialization dataWithJSONObject:m options:0 error:nil];
        return copy_out([[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] ?: @"{}", out, cap, len);
    }
}

// Turns the main run loop for `ms` milliseconds, so WebKit can deliver. The window loop does this by
// waiting for input; headless tests have no window loop. Returns 1.
int32_t mint_web_spin(uint32_t ms) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        NSDate *end = [NSDate dateWithTimeIntervalSinceNow:ms / 1000.0];
        while (end.timeIntervalSinceNow > 0) {
            [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
        }
        return 1;
    }
}

// The file the scheme handler would serve for `url` from `root`. 1 found (copied to `out`), 0
// refused, 2 `out` is too small (`*len` is the size needed).
int32_t mint_web_resolve(const uint8_t *root, size_t rn, const uint8_t *url, size_t un, uint8_t *out, size_t cap, uint64_t *len) {
    @autoreleasepool {
        NSString *file = resolve_path(string_of(root, rn), string_of(url, un));
        if (!file) {
            *len = 0;
            return 0;
        }
        return copy_out(file, out, cap, len);
    }
}

// ---------------------------------------------------------------------------------------------
// The video player
// ---------------------------------------------------------------------------------------------
//
// The reader's YouTube player (Reader.tsx `.video-frame`). Blood builds the page: a youtube-nocookie
// iframe with the original's parameters, sandbox, permissions and referrer policy, and a small
// script that turns `{"type":"seek","t":..}` (sent with `mint_web_send`) into the embed API's
// `seekTo` and `playVideo` commands. The page loads from a string with `https://mint.local/` as its
// base, so the embed is asked for with that page as its referrer, as the Electron app sends it
// (`src/main/index.ts` configureSession): the embedded player refuses to play without one.
//
// The view is kept with the other web views under (handle, slot), so `mint_web_unmount`,
// `mint_web_send`, `mint_web_eval`, `mint_web_poll` and `mint_web_loads` reach it. It has its own
// navigation and UI delegate: the page never leaves its base, frames stay on the web, no window
// opens, and no page gets the camera or microphone.

#import <objc/runtime.h>

// Keep in step with `WEB_PLAYER` in platform/webview.blood.
static const uint32_t KIND_PLAYER = 3;

// Where the player keeps its delegate: the view holds its delegates weakly.
static char PLAYER_DELEGATE_KEY;

static BOOL player_is_web(NSURL *url) {
    NSString *scheme = url.scheme.lowercaseString;
    return [scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"];
}

@interface MintPlayer : NSObject <WKNavigationDelegate, WKUIDelegate>
@property(nonatomic, weak) MintWeb *web;
@property(nonatomic, copy) NSString *html;
@property(nonatomic, strong) NSURL *base;
@end

@implementation MintPlayer

// The page itself stays the one loaded at the base; its frames may go anywhere on the web, and make
// their own blank, data and blob documents.
- (void)webView:(WKWebView *)view decidePolicyForNavigationAction:(WKNavigationAction *)action decisionHandler:(void (^)(WKNavigationActionPolicy))decide {
    (void)view;
    NSURL *url = action.request.URL;
    BOOL main = action.targetFrame == nil || action.targetFrame.isMainFrame;
    BOOL allow;
    if (main) {
        allow = url && ([url.absoluteString isEqualToString:self.base.absoluteString] || [url.absoluteString isEqualToString:@"about:blank"]);
    } else {
        NSString *scheme = url.scheme.lowercaseString ?: @"";
        allow = url && (player_is_web(url) || [scheme isEqualToString:@"about"] || [scheme isEqualToString:@"data"] || [scheme isEqualToString:@"blob"]);
    }
    if (!allow) self.web.denied++;
    decide(allow ? WKNavigationActionPolicyAllow : WKNavigationActionPolicyCancel);
}

- (void)webView:(WKWebView *)view didFinishNavigation:(WKNavigation *)navigation {
    (void)view;
    (void)navigation;
    self.web.loads++;
}

// The page's process died: load the page again; Blood's next seek reaches the new one.
- (void)webViewWebContentProcessDidTerminate:(WKWebView *)view {
    [view loadHTMLString:self.html baseURL:self.base];
}

// The iframe is sandboxed without popups; nothing opens a window here either.
- (WKWebView *)webView:(WKWebView *)view createWebViewWithConfiguration:(WKWebViewConfiguration *)configuration forNavigationAction:(WKNavigationAction *)action windowFeatures:(WKWindowFeatures *)features {
    (void)view;
    (void)configuration;
    (void)action;
    (void)features;
    return nil;
}

- (void)webView:(WKWebView *)view requestMediaCapturePermissionForOrigin:(WKSecurityOrigin *)origin initiatedByFrame:(WKFrameInfo *)frame type:(WKMediaCaptureType)type decisionHandler:(void (^)(WKPermissionDecision))decide API_AVAILABLE(macos(12.0)) {
    (void)view;
    (void)origin;
    (void)frame;
    (void)type;
    decide(WKPermissionDecisionDeny);
}

- (void)webView:(WKWebView *)view requestDeviceOrientationAndMotionPermissionForOrigin:(WKSecurityOrigin *)origin initiatedByFrame:(WKFrameInfo *)frame decisionHandler:(void (^)(WKPermissionDecision))decide API_AVAILABLE(macos(12.0)) {
    (void)view;
    (void)origin;
    (void)frame;
    decide(WKPermissionDecisionDeny);
}

@end

// Makes the player view of (handle, slot) and loads `html` with `base` as its address, or leaves the
// one there. Nothing is stored: a fresh, non-persistent data store each time. Media may start without
// a click in the page, so a cue clicked in the reader plays (Electron plays without a gesture too);
// the element may go full screen, as the iframe's `allow` lets it.
// 1 made, 0 already there, -1 no window has `handle`, -2 `base` is not a web address.
int32_t mint_web_player_mount(uint64_t handle, uint32_t slot, const uint8_t *html, size_t hn, const uint8_t *base, size_t bn) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        if (web_at(handle, slot)) return 0;
        NSURL *base_url = [NSURL URLWithString:string_of(base, bn)];
        if (!base_url || !player_is_web(base_url)) return -2;
        NSView *content = nil;
        if (handle != 0) {
            content = mint_host_content(handle, slot);
            if (!content) return -1;
        }
        MintWeb *w = [[MintWeb alloc] init];
        w.root = @"";
        w.kind = KIND_PLAYER;
        w.inbox = [NSMutableArray array];
        WKWebViewConfiguration *cfg = [[WKWebViewConfiguration alloc] init];
        cfg.websiteDataStore = WKWebsiteDataStore.nonPersistentDataStore;
        cfg.mediaTypesRequiringUserActionForPlayback = WKAudiovisualMediaTypeNone;
        if (@available(macOS 12.3, *)) cfg.preferences.elementFullscreenEnabled = YES;
        NSRect frame = content ? content.bounds : NSMakeRect(0, 0, 640, 360);
        WKWebView *v = [[WKWebView alloc] initWithFrame:frame configuration:cfg];
        MintPlayer *p = [[MintPlayer alloc] init];
        p.web = w;
        p.html = string_of(html, hn);
        p.base = base_url;
        v.navigationDelegate = p;
        v.UIDelegate = p;
        objc_setAssociatedObject(v, &PLAYER_DELEGATE_KEY, p, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        w.view = v;
        if (content) {
            v.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
            [content addSubview:v];
        }
        webs()[web_key(handle, slot)] = w;
        [v loadHTMLString:p.html baseURL:base_url];
        return 1;
    }
}
