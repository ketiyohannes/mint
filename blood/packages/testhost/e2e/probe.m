// A library the test host's own tests put into it with DYLD_INSERT_LIBRARIES. A test builds it
// into its own fresh home; it never ships and the test host does not know it. MINT_PROBE picks
// what it does:
//   unhook    one of the guard's hooks never lands: method_setImplementation leaves orderFront: be
//   nothread  the guard's watchdog cannot start: every pthread_create fails
//   outside   once the app runs, it opens an address and writes the general pasteboard, as app
//             code would; it does neither unless the guard's hook is the one that will answer
#include <dlfcn.h>
#include <errno.h>
#include <pthread.h>
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#import <AppKit/AppKit.h>
#import <objc/runtime.h>

#define INTERPOSE(mine, theirs) \
    __attribute__((used)) static struct { const void *replacement; const void *replacee; } interpose_##theirs \
    __attribute__((section("__DATA,__interpose"))) = { (const void *)(unsigned long)&mine, (const void *)(unsigned long)&theirs };

static bool is(const char *m) {
    const char *v = getenv("MINT_PROBE");
    return v && !strcmp(v, m);
}

static IMP probe_set_implementation(Method m, IMP imp) {
    if (is("unhook") && method_getName(m) == @selector(orderFront:)) return method_getImplementation(m);
    return method_setImplementation(m, imp);
}
INTERPOSE(probe_set_implementation, method_setImplementation)

static int probe_pthread_create(pthread_t *t, const pthread_attr_t *a, void *(*f)(void *), void *arg) {
    if (is("nothread")) return EAGAIN;
    return pthread_create(t, a, f, arg);
}
INTERPOSE(probe_pthread_create, pthread_create)

// An implementation that still lives in AppKit would reach the real system: never call it.
static bool guarded(IMP imp) {
    Dl_info info;
    return imp && dladdr((void *)imp, &info) && info.dli_fname && !strstr(info.dli_fname, "/AppKit");
}

__attribute__((constructor)) static void probe_start(void) {
    if (!is("outside")) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        NSWorkspace *ws = NSWorkspace.sharedWorkspace;
        if (guarded(class_getMethodImplementation(object_getClass(ws), @selector(openURL:)))) {
            BOOL opened = [ws openURL:[NSURL URLWithString:@"https://example.com/mint-guard-test?from=app"]];
            fprintf(stderr, "probe: openURL: answered %d\n", opened);
        } else fprintf(stderr, "probe: openURL: is not guarded; not calling it\n");
        if (guarded(method_getImplementation(class_getClassMethod([NSPasteboard class], @selector(generalPasteboard))))) {
            NSPasteboard *pb = NSPasteboard.generalPasteboard;
            [pb clearContents];
            [pb setString:@"written by the app" forType:NSPasteboardTypeString];
            fprintf(stderr, "probe: wrote the pasteboard named %s\n", pb.name.UTF8String);
        } else fprintf(stderr, "probe: generalPasteboard is not guarded; not writing\n");
    });
}
