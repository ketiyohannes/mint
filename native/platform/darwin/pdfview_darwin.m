/* The pages of a PDF source, for `ui/pdf_page.blood`.
 *
 * mint draws PDF pages as images inside its own view rather than embedding a PDFView: Blood's
 * popovers, the selection toolbar and the pins then sit above the page, and the pages show in
 * headless screenshots. PDFKit renders each page into an RGBA buffer (white paper, optionally the
 * dark-page filter of the Electron app's CSS) and answers where text sits on a page, so Blood can
 * draw highlights and selections over the image.
 *
 * Geometry crosses the boundary as fractions of the displayed page (rotation applied), measured
 * from its top-left corner, so it holds at every zoom. Text offsets are UTF-16 units into
 * `-[PDFPage string]`, the indices PDFKit's own ranges use.
 *
 * A document opened from a file (`mint_pages_open_file`) is read by PDFKit from the file as it
 * needs, so its bytes are not copied into memory. While the window loop's wake-ups are on
 * (`wake_darwin.m`), opening it and rendering its pages run on the document's own serial queue:
 * the loop asks (`mint_pages_request`), each result pokes the loop, and the loop picks it up
 * (`mint_pages_take`). Renders run one per block on that queue, so a page's text or selection,
 * which the loop waits for, waits for the render running and not for every render asked before
 * it. Without wake-ups (headless runs, tests) nothing could bring a result back,
 * so the same calls do the work on the caller's thread. Every use of a PDFDocument goes through its
 * queue, so PDFKit never sees two threads at once.
 *
 * Documents live under handles that are never reused.
 */
#import <Foundation/Foundation.h>
#import <PDFKit/PDFKit.h>
#import <CoreGraphics/CoreGraphics.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#if !__has_feature(objc_arc)
#error "platform/darwin/pdfview_darwin.m must be compiled with -fobjc-arc"
#endif

#define MINT_PAGES_NOT_PDF (-1)
#define MINT_PAGES_LOCKED (-2)
#define MINT_PAGES_NO_DOC (-3)
#define MINT_PAGES_BAD_ARG (-4)
/* The document is still opening, or the page asked for is still rendering. */
#define MINT_PAGES_PENDING (-5)

/* How `mint_pages_open_file` works: in the background while the loop's wake-ups are on, always in
 * the background, or always on the caller's thread. */
#define MINT_PAGES_AUTO 0u
#define MINT_PAGES_BACKGROUND 1u
#define MINT_PAGES_HERE 2u
/* For tests: in the background, with the document's queue held until `mint_pages_resume`, so the
 * document is still opening for as long as a test needs. */
#define MINT_PAGES_PAUSED 3u

/* The largest page image, in pixels per side, so a huge zoom cannot ask for gigabytes. */
#define MINT_PAGES_MAX_SIDE 8192u

/* From `wake_darwin.m`. */
int32_t mint_wake_enabled(void);
int32_t mint_wake_poke(void);

/* What the background work did, for tests: pages rendered and documents opened on a thread other
 * than the one that asked, and results that poked the loop. */
static atomic_uint_fast64_t g_renders_elsewhere = 0;
static atomic_uint_fast64_t g_opens_elsewhere = 0;
static atomic_uint_fast64_t g_results_poked = 0;

/* How many page pixel buffers of a document are alive. Its own object, as a buffer can outlive the
 * document that rendered it. */
@interface MintPagesBuffers : NSObject {
@public
    _Atomic int64_t live;
}
@end
@implementation MintPagesBuffers
@end

/* One page image asked for in the background. Guarded by its document's lock. */
@interface MintPagesJob : NSObject {
@public
    uint64_t index;
    uint64_t w, h;
    uint32_t dark;
    BOOL cancelled;
    BOOL done;
    /* The pixels once done; nil when the render failed. */
    NSData *pixels;
}
@end
@implementation MintPagesJob
@end

@interface MintPagesDoc : NSObject {
@public
    /* Used on `queue` only, once `state` is a page count. */
    PDFDocument *doc;
    dispatch_queue_t queue;
    BOOL background;
    /* The fields below are guarded by `@synchronized` on the document. */
    /* MINT_PAGES_PENDING while opening, then the page count or an error. */
    int64_t state;
    /* Each page's displayed width and height in points, two floats a page. */
    NSData *sizes;
    BOOL closed;
    /* The queue is held (MINT_PAGES_PAUSED) until `mint_pages_resume` or close. */
    BOOL paused;
    NSMutableDictionary<NSNumber *, MintPagesJob *> *jobs;
    /* Renders still to run, in the order asked, and whether a block that runs them is queued. */
    NSMutableArray<MintPagesJob *> *waiting;
    BOOL pumping;
    /* Renders run, finished or not, and how many had run when a page's text or selection last ran. */
    uint64_t renders_run;
    uint64_t renders_before_page;
    MintPagesBuffers *buffers;
}
@end
@implementation MintPagesDoc
@end

static NSMutableDictionary<NSNumber *, MintPagesDoc *> *open_docs(void) {
    static NSMutableDictionary<NSNumber *, MintPagesDoc *> *docs;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        docs = [NSMutableDictionary dictionary];
    });
    return docs;
}

/* Guarded by `@synchronized (open_docs())`. */
static uint64_t last_handle = 0;

/* The document under `handle`. Callers on the loop's thread run inside `@autoreleasepool`, which
 * may otherwise never drain there, so nothing they look up outlives the call. */
static MintPagesDoc *doc_of(uint64_t handle) {
    NSMutableDictionary<NSNumber *, MintPagesDoc *> *docs = open_docs();
    @synchronized (docs) {
        return [docs objectForKey:@(handle)];
    }
}

static int64_t keep_doc(MintPagesDoc *rec) {
    NSMutableDictionary<NSNumber *, MintPagesDoc *> *docs = open_docs();
    @synchronized (docs) {
        last_handle += 1;
        docs[@(last_handle)] = rec;
        return (int64_t)last_handle;
    }
}

static MintPagesDoc *new_doc(BOOL background, BOOL paused) {
    MintPagesDoc *rec = [[MintPagesDoc alloc] init];
    // Each block drains its own autoreleased objects, so a page's pixels go once taken rather than
    // when the queue's thread next idles.
    dispatch_queue_attr_t attr = dispatch_queue_attr_make_with_autorelease_frequency(DISPATCH_QUEUE_SERIAL, DISPATCH_AUTORELEASE_FREQUENCY_WORK_ITEM);
    if (paused) {
        attr = dispatch_queue_attr_make_initially_inactive(attr);
    }
    rec->queue = dispatch_queue_create("mint.pages", attr);
    rec->background = background;
    rec->paused = paused;
    rec->state = MINT_PAGES_PENDING;
    rec->jobs = [NSMutableDictionary dictionary];
    rec->waiting = [NSMutableArray array];
    rec->buffers = [[MintPagesBuffers alloc] init];
    return rec;
}

/* Lets a held queue run. An inactive queue must be activated before it is released. */
static void unpause(MintPagesDoc *rec) {
    BOOL was;
    @synchronized (rec) {
        was = rec->paused;
        rec->paused = NO;
    }
    if (was) {
        dispatch_activate(rec->queue);
    }
}

static int rotation_of(PDFPage *page) {
    int r = (int)page.rotation % 360;
    return r < 0 ? r + 360 : r;
}

/* The displayed size of a page in points: its crop box, turned by its rotation. */
static NSSize shown_size(PDFPage *page) {
    NSRect b = [page boundsForBox:kPDFDisplayBoxCropBox];
    int r = rotation_of(page);
    return (r == 90 || r == 270) ? NSMakeSize(b.size.height, b.size.width) : b.size;
}

/* Opens the document from `url`, or from `data` when `url` is nil, and reads each page's size. */
static void load_doc(MintPagesDoc *rec, NSURL *url, NSData *data) {
    @autoreleasepool {
        PDFDocument *doc = url != nil ? [[PDFDocument alloc] initWithURL:url] : [[PDFDocument alloc] initWithData:data];
        int64_t state;
        NSMutableData *sizes = nil;
        if (doc == nil) {
            state = MINT_PAGES_NOT_PDF;
        } else if (doc.isLocked) {
            state = MINT_PAGES_LOCKED;
        } else {
            NSUInteger n = doc.pageCount;
            sizes = [NSMutableData dataWithLength:n * 2 * sizeof(float)];
            float *out = (float *)sizes.mutableBytes;
            for (NSUInteger i = 0; i < n; i++) {
                PDFPage *page = [doc pageAtIndex:i];
                NSSize s = page != nil ? shown_size(page) : NSMakeSize(612, 792);
                out[i * 2] = (float)s.width;
                out[i * 2 + 1] = (float)s.height;
            }
            state = (int64_t)n;
        }
        rec->doc = state >= 0 ? doc : nil;
        @synchronized (rec) {
            rec->sizes = sizes;
            rec->state = state;
        }
    }
}

/* A result is ready on another thread: the loop's next turn picks it up. Counted only when a wake
 * is on its way, which it is not while the loop's wake-ups are off. */
static void announce(void) {
    if (mint_wake_poke() != 0) {
        atomic_fetch_add(&g_results_poked, 1);
    }
}

/* Opens `data` as a PDF, on the caller's thread. Returns a handle above zero, or a negative error.
 * PDFKit keeps a copy of the bytes: for documents that exist only in memory. */
int64_t mint_pages_open(const uint8_t *data, uint64_t len) {
    @autoreleasepool {
        if (data == NULL || len == 0) {
            return MINT_PAGES_NOT_PDF;
        }
        MintPagesDoc *rec = new_doc(NO, NO);
        load_doc(rec, nil, [NSData dataWithBytes:data length:(NSUInteger)len]);
        if (rec->state < 0) {
            return rec->state;
        }
        return keep_doc(rec);
    }
}

/* Opens the PDF at the UTF-8 path `path`, read from the file as PDFKit needs it. Returns a handle
 * above zero, or a negative error. In the background (`mode`) the handle comes back at once and
 * `mint_pages_count` says MINT_PAGES_PENDING until the document is open, then its page count or
 * why it could not open. */
int64_t mint_pages_open_file(const uint8_t *path, size_t n, uint32_t mode) {
    @autoreleasepool {
        if (path == NULL || n == 0) {
            return MINT_PAGES_NOT_PDF;
        }
        NSString *p = [[NSString alloc] initWithBytes:path length:n encoding:NSUTF8StringEncoding];
        if (p == nil) {
            return MINT_PAGES_NOT_PDF;
        }
        NSURL *url = [NSURL fileURLWithPath:p];
        BOOL paused = mode == MINT_PAGES_PAUSED;
        BOOL background = paused || mode == MINT_PAGES_BACKGROUND || (mode == MINT_PAGES_AUTO && mint_wake_enabled() != 0);
        MintPagesDoc *rec = new_doc(background, paused);
        if (!background) {
            load_doc(rec, url, nil);
            if (rec->state < 0) {
                return rec->state;
            }
            return keep_doc(rec);
        }
        int64_t handle = keep_doc(rec);
        pthread_t asker = pthread_self();
        dispatch_async(rec->queue, ^{
            BOOL closed;
            @synchronized (rec) {
                closed = rec->closed;
            }
            if (closed) {
                return;
            }
            load_doc(rec, url, nil);
            if (!pthread_equal(asker, pthread_self())) {
                atomic_fetch_add(&g_opens_elsewhere, 1);
            }
            announce();
        });
        return handle;
    }
}

/* Forgets a document, dropping the work still queued for it. Returns 1 when it was open. */
int32_t mint_pages_close(uint64_t handle) {
    @autoreleasepool {
        NSMutableDictionary<NSNumber *, MintPagesDoc *> *docs = open_docs();
        MintPagesDoc *rec;
        @synchronized (docs) {
            rec = docs[@(handle)];
            if (rec == nil) {
                return 0;
            }
            [docs removeObjectForKey:@(handle)];
        }
        @synchronized (rec) {
            rec->closed = YES;
            for (MintPagesJob *job in rec->jobs.allValues) {
                job->cancelled = YES;
            }
            [rec->jobs removeAllObjects];
            [rec->waiting removeAllObjects];
        }
        unpause(rec);
        // After the work already queued, which now does nothing, so the document goes now.
        dispatch_async(rec->queue, ^{
            rec->doc = nil;
        });
        return 1;
    }
}

/* The page count; MINT_PAGES_PENDING while the document opens, or why it could not open. */
int64_t mint_pages_count(uint64_t handle) {
    @autoreleasepool {
        MintPagesDoc *rec = doc_of(handle);
        if (rec == nil) {
            return MINT_PAGES_NO_DOC;
        }
        @synchronized (rec) {
            return rec->state;
        }
    }
}

/* Writes each page's displayed width and height in points into `out`, two floats a page, as many
 * pages as fit; returns the page count, or MINT_PAGES_PENDING while the document opens. */
int64_t mint_pages_sizes(uint64_t handle, float *out, size_t n) {
    @autoreleasepool {
        MintPagesDoc *rec = doc_of(handle);
        if (rec == nil) {
            return MINT_PAGES_NO_DOC;
        }
        @synchronized (rec) {
            if (rec->state < 0) {
                return rec->state;
            }
            size_t have = rec->sizes.length / sizeof(float);
            size_t take = have < n ? have : n;
            if (out != NULL && take > 0) {
                memcpy(out, rec->sizes.bytes, take * sizeof(float));
            }
            return rec->state;
        }
    }
}

/* Runs `body` with page `index` on the document's queue; MINT_PAGES_NO_DOC when there is no such
 * page. Waits for the page image rendering at the time, if any. */
static int64_t with_page(uint64_t handle, uint64_t index, int64_t (^body)(PDFPage *page)) {
    @autoreleasepool {
        MintPagesDoc *rec = doc_of(handle);
        if (rec == nil) {
            return MINT_PAGES_NO_DOC;
        }
        @synchronized (rec) {
            if (rec->state < 0 || index >= (uint64_t)rec->state) {
                return rec->state == MINT_PAGES_PENDING ? MINT_PAGES_PENDING : MINT_PAGES_NO_DOC;
            }
        }
        __block int64_t result = MINT_PAGES_NO_DOC;
        dispatch_sync(rec->queue, ^{
            @synchronized (rec) {
                rec->renders_before_page = rec->renders_run;
            }
            PDFPage *page = rec->doc != nil ? [rec->doc pageAtIndex:(NSUInteger)index] : nil;
            if (page != nil) {
                result = body(page);
            }
        });
        return result;
    }
}

/* The Electron app's dark pages: `filter: invert(0.9) hue-rotate(180deg)` on each pixel. */
static void darken(uint8_t *px, size_t count) {
    for (size_t i = 0; i < count; i++) {
        uint8_t *p = px + i * 4;
        float r = 0.9f - 0.8f * (p[0] / 255.0f);
        float g = 0.9f - 0.8f * (p[1] / 255.0f);
        float b = 0.9f - 0.8f * (p[2] / 255.0f);
        float rr = -0.574f * r + 1.430f * g + 0.144f * b;
        float gg = 0.426f * r + 0.430f * g + 0.144f * b;
        float bb = 0.426f * r + 1.430f * g - 0.856f * b;
        rr = rr < 0 ? 0 : (rr > 1 ? 1 : rr);
        gg = gg < 0 ? 0 : (gg > 1 ? 1 : gg);
        bb = bb < 0 ? 0 : (bb > 1 ? 1 : bb);
        p[0] = (uint8_t)(rr * 255.0f + 0.5f);
        p[1] = (uint8_t)(gg * 255.0f + 0.5f);
        p[2] = (uint8_t)(bb * 255.0f + 0.5f);
    }
}

static BOOL bad_size(uint64_t w, uint64_t h) {
    return w == 0 || h == 0 || w > MINT_PAGES_MAX_SIDE || h > MINT_PAGES_MAX_SIDE;
}

/* Draws `page` as `w` by `h` RGBA pixels into `out` (top row first), on white paper, darkened when
 * `dark` is set. */
static int32_t draw_page(PDFPage *page, uint64_t w, uint64_t h, uint32_t dark, uint8_t *out) {
    @autoreleasepool {
        CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        CGContextRef ctx = CGBitmapContextCreate(out, (size_t)w, (size_t)h, 8, (size_t)w * 4, space, kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
        CGColorSpaceRelease(space);
        if (ctx == NULL) {
            return MINT_PAGES_BAD_ARG;
        }
        CGContextSetRGBFillColor(ctx, 1, 1, 1, 1);
        CGContextFillRect(ctx, CGRectMake(0, 0, (CGFloat)w, (CGFloat)h));
        NSSize s = shown_size(page);
        if (s.width > 0 && s.height > 0) {
            CGContextScaleCTM(ctx, (CGFloat)w / s.width, (CGFloat)h / s.height);
            CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
            [page transformContext:ctx forBox:kPDFDisplayBoxCropBox];
            [page drawWithBox:kPDFDisplayBoxCropBox toContext:ctx];
        }
        CGContextFlush(ctx);
        CGContextRelease(ctx);
    }
    if (dark) {
        darken(out, (size_t)(w * h));
    }
    return 0;
}

/* Renders page `index` as `w` by `h` RGBA pixels into `out` now, on the caller's thread. */
int32_t mint_pages_render(uint64_t handle, uint64_t index, uint64_t w, uint64_t h, uint32_t dark, uint8_t *out, size_t n) {
    if (bad_size(w, h) || out == NULL || n < w * h * 4) {
        return doc_of(handle) == nil ? MINT_PAGES_NO_DOC : MINT_PAGES_BAD_ARG;
    }
    return (int32_t)with_page(handle, index, ^int64_t(PDFPage *page) {
        return draw_page(page, w, h, dark, out);
    });
}

/* Renders the job's page in the background, unless it was dropped while it waited. */
static void run_job(MintPagesDoc *rec, MintPagesJob *job, pthread_t asker) {
    uint64_t index = job->index;
    @synchronized (rec) {
        if (job->cancelled || rec->closed) {
            return;
        }
    }
    // draw_page paints every pixel, so the buffer needs no clearing. Each buffer is counted while
    // it lives, so tests can see dropped renders give their pixels back.
    NSUInteger len = (NSUInteger)(job->w * job->h * 4);
    uint8_t *bytes = malloc(len);
    MintPagesBuffers *buffers = rec->buffers;
    if (bytes != NULL) {
        atomic_fetch_add(&buffers->live, 1);
    }
    BOOL ok;
    @autoreleasepool {
        PDFPage *page = rec->doc != nil ? [rec->doc pageAtIndex:(NSUInteger)index] : nil;
        ok = page != nil && bytes != NULL && draw_page(page, job->w, job->h, job->dark, bytes) == 0;
    }
    NSData *px = nil;
    if (ok) {
        px = [[NSData alloc] initWithBytesNoCopy:bytes length:len deallocator:^(void *gone, NSUInteger n) {
            (void)n;
            free(gone);
            atomic_fetch_sub(&buffers->live, 1);
        }];
    } else if (bytes != NULL) {
        free(bytes);
        atomic_fetch_sub(&buffers->live, 1);
    }
    BOOL kept = NO;
    @synchronized (rec) {
        rec->renders_run += 1;
        if (!job->cancelled && !rec->closed) {
            job->pixels = px;
            job->done = YES;
            kept = YES;
        }
    }
    px = nil;
    if (kept) {
        if (!pthread_equal(asker, pthread_self())) {
            atomic_fetch_add(&g_renders_elsewhere, 1);
        }
        announce();
    }
}

/* Runs the next render still wanted, then queues itself again behind whatever was queued
 * meanwhile, until none is left. */
static void pump(MintPagesDoc *rec, pthread_t asker) {
    MintPagesJob *job = nil;
    @synchronized (rec) {
        while (rec->waiting.count > 0 && job == nil) {
            MintPagesJob *next = rec->waiting[0];
            [rec->waiting removeObjectAtIndex:0];
            if (!next->cancelled && !rec->closed) {
                job = next;
            }
        }
        if (job == nil) {
            rec->pumping = NO;
            return;
        }
    }
    run_job(rec, job, asker);
    BOOL more;
    @synchronized (rec) {
        more = rec->waiting.count > 0 && !rec->closed;
        rec->pumping = more;
    }
    if (more) {
        dispatch_async(rec->queue, ^{
            pump(rec, asker);
        });
    }
}

/* Drops the renders no longer wanted from those still to run. Under the document's lock. */
static void forget_cancelled(MintPagesDoc *rec) {
    NSIndexSet *gone = [rec->waiting indexesOfObjectsPassingTest:^BOOL(MintPagesJob *job, NSUInteger i, BOOL *stop) {
        (void)i;
        (void)stop;
        return job->cancelled;
    }];
    [rec->waiting removeObjectsAtIndexes:gone];
}

/* Asks for page `index` as `w` by `h` pixels, dark or not. Returns 1 when `mint_pages_take` has
 * it, 0 while it renders in the background, or a negative error. Asking for the page again at
 * another size or shade drops the render asked before. */
int32_t mint_pages_request(uint64_t handle, uint64_t index, uint64_t w, uint64_t h, uint32_t dark) {
    @autoreleasepool {
        MintPagesDoc *rec = doc_of(handle);
        if (rec == nil) {
            return MINT_PAGES_NO_DOC;
        }
        if (bad_size(w, h)) {
            return MINT_PAGES_BAD_ARG;
        }
        BOOL start;
        @synchronized (rec) {
            if (rec->state < 0 || index >= (uint64_t)rec->state) {
                return rec->state == MINT_PAGES_PENDING ? MINT_PAGES_PENDING : MINT_PAGES_NO_DOC;
            }
            if (!rec->background) {
                return 1;
            }
            MintPagesJob *had = rec->jobs[@(index)];
            if (had != nil && had->w == w && had->h == h && had->dark == dark) {
                return had->done ? 1 : 0;
            }
            if (had != nil) {
                had->cancelled = YES;
                [rec->waiting removeObjectIdenticalTo:had];
            }
            MintPagesJob *job = [[MintPagesJob alloc] init];
            job->index = index;
            job->w = w;
            job->h = h;
            job->dark = dark;
            rec->jobs[@(index)] = job;
            [rec->waiting addObject:job];
            start = !rec->pumping;
            rec->pumping = YES;
        }
        if (start) {
            pthread_t asker = pthread_self();
            dispatch_async(rec->queue, ^{
                pump(rec, asker);
            });
        }
        return 0;
    }
}

/* Copies page `index` as `w` by `h` RGBA pixels, dark or not, into `out` once
 * `mint_pages_request` says it is ready: from the background render, which is then forgotten, or
 * rendered now for a document that does its work on the caller's thread. MINT_PAGES_PENDING while
 * it is not ready. */
int32_t mint_pages_take(uint64_t handle, uint64_t index, uint64_t w, uint64_t h, uint32_t dark, uint8_t *out, size_t n) {
    MintPagesDoc *rec = doc_of(handle);
    if (rec == nil) {
        return MINT_PAGES_NO_DOC;
    }
    if (bad_size(w, h) || out == NULL || n < w * h * 4) {
        return MINT_PAGES_BAD_ARG;
    }
    if (!rec->background) {
        return mint_pages_render(handle, index, w, h, dark, out, n);
    }
    // The loop's thread may have no autorelease pool that drains: the pixels must go on return.
    @autoreleasepool {
        NSData *px;
        @synchronized (rec) {
            MintPagesJob *job = rec->jobs[@(index)];
            if (job == nil || !job->done || job->w != w || job->h != h || job->dark != dark) {
                return MINT_PAGES_PENDING;
            }
            // A failed render stays asked for, so it is not tried again every turn.
            if (job->pixels == nil) {
                return MINT_PAGES_BAD_ARG;
            }
            px = job->pixels;
            [rec->jobs removeObjectForKey:@(index)];
        }
        memcpy(out, px.bytes, (size_t)(w * h * 4));
        return 0;
    }
}

/* Drops the renders asked for pages before `first` or after `last`, finished or not. Returns how
 * many it dropped. */
int64_t mint_pages_cancel_outside(uint64_t handle, uint64_t first, uint64_t last) {
    @autoreleasepool {
        MintPagesDoc *rec = doc_of(handle);
        if (rec == nil) {
            return MINT_PAGES_NO_DOC;
        }
        int64_t dropped = 0;
        @synchronized (rec) {
            for (NSNumber *key in rec->jobs.allKeys) {
                uint64_t page = key.unsignedLongLongValue;
                if (page < first || page > last) {
                    rec->jobs[key]->cancelled = YES;
                    [rec->jobs removeObjectForKey:key];
                    dropped += 1;
                }
            }
            forget_cancelled(rec);
        }
        return dropped;
    }
}

/* Waits until the work queued so far for a document is done, every render asked included. 1 when
 * it was open. A held queue (MINT_PAGES_PAUSED) must be resumed first. */
int32_t mint_pages_settle(uint64_t handle) {
    @autoreleasepool {
        MintPagesDoc *rec = doc_of(handle);
        if (rec == nil) {
            return 0;
        }
        // Renders queue one block at a time behind other work: wait until none is left to run.
        for (;;) {
            dispatch_sync(rec->queue, ^{
            });
            BOOL busy;
            @synchronized (rec) {
                busy = rec->pumping;
            }
            if (!busy) {
                return 1;
            }
        }
    }
}

/* Lets a document opened with MINT_PAGES_PAUSED open and render. 1 when it was open. */
int32_t mint_pages_resume(uint64_t handle) {
    MintPagesDoc *rec = doc_of(handle);
    if (rec == nil) {
        return 0;
    }
    unpause(rec);
    return 1;
}

/* Writes what a document holds into `out`, for tests: renders asked for and not yet taken or
 * dropped, those of them still waiting to run, page pixel buffers alive, renders run, and how many
 * had run when a page's text or selection last ran. Returns how many it wrote. */
int64_t mint_pages_held(uint64_t handle, uint64_t *out, size_t n) {
    @autoreleasepool {
        MintPagesDoc *rec = doc_of(handle);
        if (rec == nil) {
            return MINT_PAGES_NO_DOC;
        }
        uint64_t all[5] = {0, 0, 0, 0, 0};
        @synchronized (rec) {
            all[0] = (uint64_t)rec->jobs.count;
            for (MintPagesJob *job in rec->jobs.allValues) {
                if (!job->done) {
                    all[1] += 1;
                }
            }
            all[3] = rec->renders_run;
            all[4] = rec->renders_before_page;
        }
        int64_t live = atomic_load(&rec->buffers->live);
        all[2] = live > 0 ? (uint64_t)live : 0;
        size_t take = n < 5 ? n : 5;
        for (size_t i = 0; i < take; i++) {
            out[i] = all[i];
        }
        return (int64_t)take;
    }
}

/* Writes the background counts into `out`: pages rendered and documents opened on a thread other
 * than the asker's, and results that poked the loop. Returns how many it wrote. */
int32_t mint_pages_stats(uint64_t *out, size_t n) {
    uint64_t all[3] = {atomic_load(&g_renders_elsewhere), atomic_load(&g_opens_elsewhere), atomic_load(&g_results_poked)};
    size_t take = n < 3 ? n : 3;
    for (size_t i = 0; i < take; i++) {
        out[i] = all[i];
    }
    return (int32_t)take;
}

/* Copies the UTF-8 text of page `index` into `out`; returns its full length, which may exceed
 * `n` (the caller asks again with a buffer that size). */
int64_t mint_pages_text(uint64_t handle, uint64_t index, uint8_t *out, size_t n) {
    return with_page(handle, index, ^int64_t(PDFPage *page) {
        @autoreleasepool {
            NSData *bytes = [(page.string ?: @"") dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:YES];
            size_t len = bytes.length;
            if (out != NULL && len <= n) {
                memcpy(out, bytes.bytes, len);
            }
            return (int64_t)len;
        }
    });
}

/* A point in page space as a fraction of the displayed page, from its top-left corner. */
static NSPoint to_shown(PDFPage *page, NSPoint p) {
    NSRect b = [page boundsForBox:kPDFDisplayBoxCropBox];
    CGFloat bw = b.size.width > 0 ? b.size.width : 1;
    CGFloat bh = b.size.height > 0 ? b.size.height : 1;
    CGFloat x = p.x - b.origin.x;
    CGFloat y = p.y - b.origin.y;
    switch (rotation_of(page)) {
    case 90: return NSMakePoint(y / bh, x / bw);
    case 180: return NSMakePoint((bw - x) / bw, y / bh);
    case 270: return NSMakePoint((bh - y) / bh, (bw - x) / bw);
    default: return NSMakePoint(x / bw, (bh - y) / bh);
    }
}

/* The inverse of `to_shown`. */
static NSPoint from_shown(PDFPage *page, CGFloat u, CGFloat v) {
    NSRect b = [page boundsForBox:kPDFDisplayBoxCropBox];
    CGFloat bw = b.size.width, bh = b.size.height;
    CGFloat x, y;
    switch (rotation_of(page)) {
    case 90: x = v * bw; y = u * bh; break;
    case 180: x = bw - u * bw; y = v * bh; break;
    case 270: x = bw - v * bw; y = bh - u * bh; break;
    default: x = u * bw; y = bh - v * bh; break;
    }
    return NSMakePoint(b.origin.x + x, b.origin.y + y);
}

/* Writes each line of `sel` as four floats (x, y, w, h fractions) into `out`, at most `cap`
 * lines; returns how many lines there are. */
static int64_t line_rects(PDFPage *page, PDFSelection *sel, float *out, size_t cap) {
    if (sel == nil) {
        return 0;
    }
    int64_t count = 0;
    for (PDFSelection *line in sel.selectionsByLine) {
        NSRect r = [line boundsForPage:page];
        if (r.size.width <= 0 || r.size.height <= 0) {
            continue;
        }
        NSPoint a = to_shown(page, r.origin);
        NSPoint c = to_shown(page, NSMakePoint(r.origin.x + r.size.width, r.origin.y + r.size.height));
        if ((size_t)count < cap && out != NULL) {
            float *o = out + count * 4;
            o[0] = (float)MIN(a.x, c.x);
            o[1] = (float)MIN(a.y, c.y);
            o[2] = (float)fabs(c.x - a.x);
            o[3] = (float)fabs(c.y - a.y);
        }
        count += 1;
    }
    return count;
}

/* The line boxes of the text between UTF-16 offsets `start` and `start + len` of page `index`'s
 * text (a quote to flash, a mark to draw). `out` holds `n / 4` boxes. */
int64_t mint_pages_rects(uint64_t handle, uint64_t index, uint64_t start, uint64_t len, float *out, size_t n) {
    return with_page(handle, index, ^int64_t(PDFPage *page) {
        @autoreleasepool {
            NSUInteger total = page.string.length;
            if (len == 0 || start >= total) {
                return 0;
            }
            NSUInteger take = (NSUInteger)MIN((uint64_t)(total - start), len);
            PDFSelection *sel = [page selectionForRange:NSMakeRange((NSUInteger)start, take)];
            return line_rects(page, sel, out, n / 4);
        }
    });
}

/* The text selected by dragging from (x0, y0) to (x1, y1), fractions of the displayed page: its
 * UTF-8 text into `text` (full length in `*text_len`, which may exceed `tn`) and its line boxes
 * into `out`; returns how many lines. */
int64_t mint_pages_select(uint64_t handle, uint64_t index, float x0, float y0, float x1, float y1, float *out, size_t n, uint8_t *text, size_t tn, uint64_t *text_len) {
    return with_page(handle, index, ^int64_t(PDFPage *page) {
        @autoreleasepool {
            PDFSelection *sel = [page selectionFromPoint:from_shown(page, x0, y0) toPoint:from_shown(page, x1, y1)];
            NSData *bytes = [(sel.string ?: @"") dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:YES];
            if (text_len != NULL) {
                *text_len = (uint64_t)bytes.length;
            }
            if (text != NULL && bytes.length <= tn) {
                memcpy(text, bytes.bytes, bytes.length);
            }
            return line_rects(page, sel, out, n / 4);
        }
    });
}
