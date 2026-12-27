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
 * Documents live under handles that are never reused, on the main thread only.
 */
#import <Foundation/Foundation.h>
#import <PDFKit/PDFKit.h>
#import <CoreGraphics/CoreGraphics.h>
#include <stdint.h>
#include <string.h>

#if !__has_feature(objc_arc)
#error "platform/darwin/pdfview_darwin.m must be compiled with -fobjc-arc"
#endif

#define MINT_PAGES_NOT_PDF (-1)
#define MINT_PAGES_LOCKED (-2)
#define MINT_PAGES_NO_DOC (-3)
#define MINT_PAGES_BAD_ARG (-4)

/* The largest page image, in pixels per side, so a huge zoom cannot ask for gigabytes. */
#define MINT_PAGES_MAX_SIDE 8192u

static NSMutableDictionary<NSNumber *, PDFDocument *> *open_docs(void) {
    static NSMutableDictionary<NSNumber *, PDFDocument *> *docs;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        docs = [NSMutableDictionary dictionary];
    });
    return docs;
}

static uint64_t last_handle = 0;

static PDFPage *page_of(uint64_t handle, uint64_t index) {
    PDFDocument *doc = open_docs()[@(handle)];
    if (doc == nil || index >= (uint64_t)doc.pageCount) {
        return nil;
    }
    return [doc pageAtIndex:(NSUInteger)index];
}

/* Opens `data` as a PDF. Returns a handle above zero, or a negative error. */
int64_t mint_pages_open(const uint8_t *data, uint64_t len) {
    if (data == NULL || len == 0) {
        return MINT_PAGES_NOT_PDF;
    }
    @autoreleasepool {
        NSData *bytes = [NSData dataWithBytes:data length:(NSUInteger)len];
        PDFDocument *doc = [[PDFDocument alloc] initWithData:bytes];
        if (doc == nil) {
            return MINT_PAGES_NOT_PDF;
        }
        if (doc.isLocked) {
            return MINT_PAGES_LOCKED;
        }
        last_handle += 1;
        open_docs()[@(last_handle)] = doc;
        return (int64_t)last_handle;
    }
}

/* Forgets a document. Returns 1 when it was open. */
int32_t mint_pages_close(uint64_t handle) {
    NSNumber *key = @(handle);
    if (open_docs()[key] == nil) {
        return 0;
    }
    [open_docs() removeObjectForKey:key];
    return 1;
}

int64_t mint_pages_count(uint64_t handle) {
    PDFDocument *doc = open_docs()[@(handle)];
    return doc == nil ? MINT_PAGES_NO_DOC : (int64_t)doc.pageCount;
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

/* Writes the displayed width and height of page `index` in points into `out[0..2]`. */
int32_t mint_pages_size(uint64_t handle, uint64_t index, float *out, size_t n) {
    PDFPage *page = page_of(handle, index);
    if (page == nil) {
        return MINT_PAGES_NO_DOC;
    }
    if (out == NULL || n < 2) {
        return MINT_PAGES_BAD_ARG;
    }
    NSSize s = shown_size(page);
    out[0] = (float)s.width;
    out[1] = (float)s.height;
    return 0;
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

/* Renders page `index` as `w` by `h` RGBA pixels into `out` (top row first), on white paper,
 * darkened when `dark` is set. */
int32_t mint_pages_render(uint64_t handle, uint64_t index, uint64_t w, uint64_t h, uint32_t dark, uint8_t *out, size_t n) {
    PDFPage *page = page_of(handle, index);
    if (page == nil) {
        return MINT_PAGES_NO_DOC;
    }
    if (w == 0 || h == 0 || w > MINT_PAGES_MAX_SIDE || h > MINT_PAGES_MAX_SIDE || out == NULL || n < w * h * 4) {
        return MINT_PAGES_BAD_ARG;
    }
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

/* Copies the UTF-8 text of page `index` into `out`; returns its full length, which may exceed
 * `n` (the caller asks again with a buffer that size). */
int64_t mint_pages_text(uint64_t handle, uint64_t index, uint8_t *out, size_t n) {
    PDFPage *page = page_of(handle, index);
    if (page == nil) {
        return MINT_PAGES_NO_DOC;
    }
    @autoreleasepool {
        NSData *bytes = [(page.string ?: @"") dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:YES];
        size_t len = bytes.length;
        if (out != NULL && len <= n) {
            memcpy(out, bytes.bytes, len);
        }
        return (int64_t)len;
    }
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
    PDFPage *page = page_of(handle, index);
    if (page == nil) {
        return MINT_PAGES_NO_DOC;
    }
    @autoreleasepool {
        NSUInteger total = page.string.length;
        if (len == 0 || start >= total) {
            return 0;
        }
        NSUInteger take = (NSUInteger)MIN((uint64_t)(total - start), len);
        PDFSelection *sel = [page selectionForRange:NSMakeRange((NSUInteger)start, take)];
        return line_rects(page, sel, out, n / 4);
    }
}

/* The text selected by dragging from (x0, y0) to (x1, y1), fractions of the displayed page: its
 * UTF-8 text into `text` (full length in `*text_len`, which may exceed `tn`) and its line boxes
 * into `out`; returns how many lines. */
int64_t mint_pages_select(uint64_t handle, uint64_t index, float x0, float y0, float x1, float y1, float *out, size_t n, uint8_t *text, size_t tn, uint64_t *text_len) {
    PDFPage *page = page_of(handle, index);
    if (page == nil) {
        return MINT_PAGES_NO_DOC;
    }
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
}
