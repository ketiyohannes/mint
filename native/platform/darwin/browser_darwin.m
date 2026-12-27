// The Browser tab's web view (the browser kind of `webview_darwin.m`), hardened as the Electron
// app hardened its <webview> (`src/main/index.ts` configureBrowser):
//   - its own persistent profile, `mint-browser`, apart from every other web view, so sign-ins
//     there stay there;
//   - links that ask for a new window load in the same view, when they are web addresses;
//   - only http(s) pages, and the frames and blank pages they make, load in it;
//   - no camera, microphone or other device for any page.
// `webview_darwin.m` calls these three when it makes and drives a browser view. Main thread only.
#import "host_darwin.h"
#import <WebKit/WebKit.h>

WKWebsiteDataStore *mint_browser_store(void);
void mint_browser_adopt(WKWebView *view);
WKNavigationActionPolicy mint_browser_policy(WKNavigationAction *action);

// The profile's fixed identifier: the same store every run, so sign-ins last.
static NSString *const PROFILE_ID = @"6D696E74-2D62-726F-7773-657200000001";

static BOOL is_web(NSURL *url) {
    NSString *scheme = url.scheme.lowercaseString;
    return [scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"];
}

@interface MintBrowserDelegate : NSObject <WKUIDelegate>
@end

@implementation MintBrowserDelegate

// A link with target=_blank or window.open: the page loads here instead of a new window.
- (WKWebView *)webView:(WKWebView *)view createWebViewWithConfiguration:(WKWebViewConfiguration *)configuration forNavigationAction:(WKNavigationAction *)action windowFeatures:(WKWindowFeatures *)features {
    (void)configuration;
    (void)features;
    NSURL *url = action.request.URL;
    if (url && is_web(url)) [view loadRequest:[NSURLRequest requestWithURL:url]];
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

// The browser's data store: persistent, and its own where macOS has named stores.
WKWebsiteDataStore *mint_browser_store(void) {
    if (@available(macOS 14.0, *)) {
        NSUUID *uuid = [[NSUUID alloc] initWithUUIDString:PROFILE_ID];
        if (uuid) return [WKWebsiteDataStore dataStoreForIdentifier:uuid];
    }
    return WKWebsiteDataStore.defaultDataStore;
}

// Gives a new browser view its UI delegate. The view keeps the delegate weakly, so one lives here.
void mint_browser_adopt(WKWebView *view) {
    static MintBrowserDelegate *delegate;
    if (!delegate) delegate = [[MintBrowserDelegate alloc] init];
    view.UIDelegate = delegate;
}

// Pages leave the web only for the blank and data pages they make themselves in frames; a main
// frame stays on http(s).
WKNavigationActionPolicy mint_browser_policy(WKNavigationAction *action) {
    NSURL *url = action.request.URL;
    if (!url) return WKNavigationActionPolicyCancel;
    if (is_web(url)) return WKNavigationActionPolicyAllow;
    NSString *scheme = url.scheme.lowercaseString;
    BOOL frame_only = [scheme isEqualToString:@"about"] || [scheme isEqualToString:@"data"] || [scheme isEqualToString:@"blob"];
    if (frame_only && action.targetFrame && !action.targetFrame.isMainFrame) return WKNavigationActionPolicyAllow;
    if ([url.absoluteString isEqualToString:@"about:blank"]) return WKNavigationActionPolicyAllow;
    return WKNavigationActionPolicyCancel;
}
