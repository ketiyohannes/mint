/* PDF text through macOS PDFKit, for `PdfReader.Native` in `sources/pdf_reader.blood`.
 *
 * mint's own parser (`pkg/pdf`) cannot decode embedded, Type0 or Type3 fonts, which most
 * producers use. PDFKit maps them through their `ToUnicode` tables, as Preview does.
 *
 * Output layout in `out`, all UTF-8: title, NUL, author, NUL, then each page's text followed by
 * a form feed. NUL and form feed never appear inside a field.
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

static void append_field(NSMutableData *acc, NSString *text) {
    if (text == nil) {
        return;
    }
    NSString *clean = [[text stringByReplacingOccurrencesOfString:@"\f" withString:@"\n"]
        stringByReplacingOccurrencesOfString:@"\0" withString:@""];
    NSData *bytes = [clean dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:YES];
    if (bytes != nil) {
        [acc appendData:bytes];
    }
}

static NSString *string_attribute(PDFDocument *doc, PDFDocumentAttribute key) {
    id value = doc.documentAttributes[key];
    return [value isKindOfClass:[NSString class]] ? value : nil;
}

/* Writes the document's text into `out[0..cap]` and its length into `*out_len`. When the text
 * does not fit, returns `MINT_PDFKIT_BUFFER_TOO_SMALL` with `*out_len` set to the size needed. */
int32_t mint_pdfkit_read(
    const uint8_t *data, uint64_t len,
    uint8_t *out, uint64_t cap,
    uint64_t *out_len
) {
    if (out_len == NULL) {
        return MINT_PDFKIT_NOT_PDF;
    }
    *out_len = 0;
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
        append_field(acc, string_attribute(doc, PDFDocumentTitleAttribute));
        [acc appendBytes:&nul length:1];
        append_field(acc, string_attribute(doc, PDFDocumentAuthorAttribute));
        [acc appendBytes:&nul length:1];
        for (NSInteger i = 0; i < doc.pageCount; i++) {
            @autoreleasepool {
                append_field(acc, [[doc pageAtIndex:(NSUInteger)i] string]);
            }
            [acc appendBytes:&page_end length:1];
        }
        *out_len = (uint64_t)acc.length;
        if ((uint64_t)acc.length > cap || out == NULL) {
            return MINT_PDFKIT_BUFFER_TOO_SMALL;
        }
        memcpy(out, acc.bytes, acc.length);
        return MINT_PDFKIT_OK;
    }
}
