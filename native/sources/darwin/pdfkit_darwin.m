/* PDF text through macOS PDFKit, for `PdfReader.Native` in `sources/pdf_reader.blood`.
 *
 * mint's own parser (`pkg/pdf`) cannot decode embedded, Type0 or Type3 fonts, which most
 * producers use. PDFKit maps them through their `ToUnicode` tables, as Preview does.
 *
 * Output layout, all UTF-8: title, NUL, author, NUL, then each page's text followed by a form
 * feed. NUL and form feed never appear inside a field.
 *
 * Text is extracted once. When it does not fit the caller's buffer the shim keeps it under a
 * handle, and `mint_pdfkit_take` copies it into a buffer of the right size, so a large PDF is
 * never extracted twice.
 */
#import <Foundation/Foundation.h>
#import <PDFKit/PDFKit.h>
#include <stdint.h>
#include <string.h>

#if !__has_feature(objc_arc)
#error "sources/darwin/pdfkit_darwin.m must be compiled with -fobjc-arc"
#endif

#define MINT_PDFKIT_OK 0
#define MINT_PDFKIT_NOT_PDF (-1)
#define MINT_PDFKIT_LOCKED (-2)
#define MINT_PDFKIT_BUFFER_TOO_SMALL (-3)
#define MINT_PDFKIT_TOO_LARGE (-4)

/* Text waiting for `mint_pdfkit_take`, by handle. Handles are never reused, so a stale or forged
 * handle finds nothing instead of another caller's text. */
static NSMutableDictionary<NSNumber *, NSData *> *held_texts(void) {
    static NSMutableDictionary<NSNumber *, NSData *> *held;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        held = [NSMutableDictionary dictionary];
    });
    return held;
}

static uint64_t next_handle = 0;

/* Appends `text` unless that would take `acc` past `max_bytes`. Returns NO when over budget. */
static BOOL append_field(NSMutableData *acc, NSString *text, uint64_t max_bytes) {
    if (text == nil) {
        return YES;
    }
    NSString *clean = [[text stringByReplacingOccurrencesOfString:@"\f" withString:@"\n"]
        stringByReplacingOccurrencesOfString:@"\0" withString:@""];
    // Measured before converting, so an oversized page is refused without a copy of it.
    uint64_t size = (uint64_t)[clean lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
    if (size > max_bytes - (uint64_t)acc.length) {
        return NO;
    }
    NSData *bytes = [clean dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:YES];
    if (bytes == nil) {
        return YES;
    }
    if ((uint64_t)bytes.length > max_bytes - (uint64_t)acc.length) {
        return NO;
    }
    [acc appendData:bytes];
    return YES;
}

static BOOL append_byte(NSMutableData *acc, uint8_t byte, uint64_t max_bytes) {
    if ((uint64_t)acc.length >= max_bytes) {
        return NO;
    }
    [acc appendBytes:&byte length:1];
    return YES;
}

static NSString *string_attribute(PDFDocument *doc, PDFDocumentAttribute key) {
    id value = doc.documentAttributes[key];
    return [value isKindOfClass:[NSString class]] ? value : nil;
}

/* Extracts the document's text, at most `max_bytes` of it counting separators. On
 * `MINT_PDFKIT_OK` the text is in `out[0..*out_len]`. On `MINT_PDFKIT_BUFFER_TOO_SMALL` it is
 * held under `*out_handle`, `*out_len` bytes long, for `mint_pdfkit_take`. On
 * `MINT_PDFKIT_TOO_LARGE` extraction stopped at the budget and nothing is held. */
int32_t mint_pdfkit_read(
    const uint8_t *data, uint64_t len,
    uint64_t max_bytes,
    uint8_t *out, uint64_t cap,
    uint64_t *out_len,
    uint64_t *out_handle
) {
    if (out_len == NULL || out_handle == NULL) {
        return MINT_PDFKIT_NOT_PDF;
    }
    *out_len = 0;
    *out_handle = 0;
    if (data == NULL || len == 0 || len > (uint64_t)NSUIntegerMax) {
        return MINT_PDFKIT_NOT_PDF;
    }
    @autoreleasepool {
        NSData *bytes = [NSData dataWithBytesNoCopy:(void *)data length:(NSUInteger)len freeWhenDone:NO];
        PDFDocument *doc = [[PDFDocument alloc] initWithData:bytes];
        if (doc == nil) {
            return MINT_PDFKIT_NOT_PDF;
        }
        if (doc.isLocked) {
            return MINT_PDFKIT_LOCKED;
        }
        NSMutableData *acc = [NSMutableData data];
        const uint8_t nul = 0;
        const uint8_t page_end = 12;
        if (!append_field(acc, string_attribute(doc, PDFDocumentTitleAttribute), max_bytes)
            || !append_byte(acc, nul, max_bytes)
            || !append_field(acc, string_attribute(doc, PDFDocumentAuthorAttribute), max_bytes)
            || !append_byte(acc, nul, max_bytes)) {
            return MINT_PDFKIT_TOO_LARGE;
        }
        for (NSUInteger i = 0; i < doc.pageCount; i++) {
            BOOL fits;
            @autoreleasepool {
                fits = append_field(acc, [[doc pageAtIndex:i] string], max_bytes);
            }
            if (!fits || !append_byte(acc, page_end, max_bytes)) {
                return MINT_PDFKIT_TOO_LARGE;
            }
        }
        *out_len = (uint64_t)acc.length;
        if (out != NULL && (uint64_t)acc.length <= cap) {
            memcpy(out, acc.bytes, acc.length);
            return MINT_PDFKIT_OK;
        }
        NSMutableDictionary<NSNumber *, NSData *> *held = held_texts();
        @synchronized(held) {
            next_handle += 1;
            *out_handle = next_handle;
            held[@(next_handle)] = acc;
        }
        return MINT_PDFKIT_BUFFER_TOO_SMALL;
    }
}

/* Copies the text held under `handle` into `out` and forgets it, whether or not it fits. */
int32_t mint_pdfkit_take(uint64_t handle, uint8_t *out, uint64_t cap, uint64_t *out_len) {
    if (out_len == NULL) {
        return MINT_PDFKIT_NOT_PDF;
    }
    *out_len = 0;
    NSData *text = nil;
    NSMutableDictionary<NSNumber *, NSData *> *held = held_texts();
    @synchronized(held) {
        text = held[@(handle)];
        [held removeObjectForKey:@(handle)];
    }
    if (text == nil) {
        return MINT_PDFKIT_NOT_PDF;
    }
    *out_len = (uint64_t)text.length;
    if (out == NULL || (uint64_t)text.length > cap) {
        return MINT_PDFKIT_BUFFER_TOO_SMALL;
    }
    memcpy(out, text.bytes, text.length);
    return MINT_PDFKIT_OK;
}
