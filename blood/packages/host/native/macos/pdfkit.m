// host.PdfKit.Live: PDF text read by PDFKit on whatever thread asks, which is a job's thread.
// Nothing here goes to the main thread. Each entry drains its own autorelease pool, because a
// job's thread has none and a page's text would otherwise live until the thread ends.
#import <PDFKit/PDFKit.h>
#import <os/lock.h>
#include <stdatomic.h>
#include "answer.h"

// Open documents by id. Ids are never reused, so a closed id finds nothing instead of a newer
// document. The lock guards only the table: a reader takes its own strong reference and lets
// go of the lock, so a close on another thread frees the document once that read ends.
static os_unfair_lock table_lock = OS_UNFAIR_LOCK_INIT;
static NSMutableDictionary<NSNumber *, PDFDocument *> *table;
static _Atomic uint64_t last_id;

static PDFDocument *find(uint64_t doc) {
    os_unfair_lock_lock(&table_lock);
    PDFDocument *d = table[@(doc)];
    os_unfair_lock_unlock(&table_lock);
    return d;
}

static BOOL has_text(PDFDocument *d) {
    NSCharacterSet *blank = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    for (NSInteger i = 0; i < d.pageCount; i++) {
        @autoreleasepool {
            NSString *s = [d pageAtIndex:i].string;
            if ([s stringByTrimmingCharactersInSet:blank].length > 0) return YES;
        }
    }
    return NO;
}

// > 0: the document's id. -1: not a PDF, -2: needs a password, -3: no page has text.
int64_t mint_host_pdf_open(const uint8_t *path, size_t len) {
    @autoreleasepool {
        NSURL *url = [NSURL fileURLWithPath:mint_host_string(path, len)];
        PDFDocument *d = [[PDFDocument alloc] initWithURL:url];
        if (d == nil) return -1;
        // PDFKit already tried the empty password, as pdf.js does, so a file locked only
        // against changes opens and one that needs a password to read stays locked.
        if (d.isLocked) return -2;
        if (!has_text(d)) return -3;
        uint64_t id = atomic_fetch_add(&last_id, 1) + 1;
        os_unfair_lock_lock(&table_lock);
        if (table == nil) table = [NSMutableDictionary dictionary];
        table[@(id)] = d;
        os_unfair_lock_unlock(&table_lock);
        return (int64_t)id;
    }
}

uint64_t mint_host_pdf_page_count(uint64_t doc) {
    @autoreleasepool {
        PDFDocument *d = find(doc);
        if (d == nil) return 0;
        @synchronized (d) { return (uint64_t)d.pageCount; }
    }
}

// Pages count from 1; a page out of range, or of a closed document, has no text.
uint64_t mint_host_pdf_page_text(uint64_t doc, uint64_t page, uint8_t *buf, size_t cap) {
    @autoreleasepool {
        PDFDocument *d = find(doc);
        NSString *s = nil;
        if (d != nil && page > 0) {
            // One reader per document at a time: PDFKit does not promise more.
            @synchronized (d) {
                if (page <= (uint64_t)d.pageCount) s = [d pageAtIndex:(NSUInteger)(page - 1)].string;
            }
        }
        return mint_host_answer(s, buf, cap);
    }
}

// field 0: Title, 1: Author. A missing entry, or one that is not text, is empty.
uint64_t mint_host_pdf_info(uint64_t doc, uint64_t field, uint8_t *buf, size_t cap) {
    @autoreleasepool {
        PDFDocument *d = find(doc);
        NSString *s = nil;
        if (d != nil && field <= 1) {
            @synchronized (d) {
                id v = d.documentAttributes[field == 0 ? PDFDocumentTitleAttribute : PDFDocumentAuthorAttribute];
                if ([v isKindOfClass:[NSString class]]) s = v;
            }
        }
        return mint_host_answer(s, buf, cap);
    }
}

void mint_host_pdf_close(uint64_t doc) {
    @autoreleasepool {
        os_unfair_lock_lock(&table_lock);
        PDFDocument *d = table[@(doc)];
        [table removeObjectForKey:@(doc)];
        os_unfair_lock_unlock(&table_lock);
        // The document is freed here, outside the lock, unless a read on another thread
        // still holds it.
        d = nil;
    }
}

uint64_t mint_host_pdf_open_count(void) {
    os_unfair_lock_lock(&table_lock);
    uint64_t n = table.count;
    os_unfair_lock_unlock(&table_lock);
    return n;
}
