// Where the stage's pages are. The host's web views look this symbol up in the main executable,
// so only the test host can point them at pages of its own; the shipping app has no such symbol.
#include <limits.h>
#include <stdio.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <mach-o/dyld.h>

static char g_root[PATH_MAX];

// The pages beside the source: blood/out/mint-testhost reads blood/packages/testhost/web. A test
// host run from an .app made under blood/out finds them the same way, from a folder further up.
__attribute__((used, visibility("default"))) const char *mint_testhost_web_root(void) {
    if (g_root[0]) return g_root;
    char exe[PATH_MAX], real[PATH_MAX], pages[PATH_MAX];
    uint32_t n = sizeof exe;
    if (_NSGetExecutablePath(exe, &n) != 0 || !realpath(exe, real)) return NULL;
    for (char *slash = strrchr(real, '/'); slash && slash != real; slash = strrchr(real, '/')) {
        *slash = 0;
        snprintf(pages, sizeof pages, "%s/../packages/testhost/web", real);
        if (realpath(pages, g_root)) return g_root;
    }
    g_root[0] = 0;
    return NULL;
}

// 1 when the stage's pages are where the host will look for them.
int32_t mint_testhost_pages(void) {
    const char *root = mint_testhost_web_root();
    if (!root) return 0;
    char page[PATH_MAX];
    snprintf(page, sizeof page, "%s/editor/index.html", root);
    return access(page, R_OK) == 0 ? 1 : 0;
}

static char g_player[512];

// The video player's stand-in origin, as the stage was started with. The host's Video views look
// this symbol up the same way, so only the test host can point them away from YouTube.
void mint_testhost_set_player(const uint8_t *origin, size_t len) {
    if (len >= sizeof g_player) len = 0;
    memcpy(g_player, origin, len);
    g_player[len] = 0;
}

__attribute__((used, visibility("default"))) const char *mint_testhost_player_origin(void) { return g_player[0] ? g_player : NULL; }
