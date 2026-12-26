// host.PdfKit.Live: PDF text read by PDFKit on whatever thread asks, which is a job's thread.
// Nothing here goes to the main thread. Each entry drains its own autorelease pool, because a
// job's thread has none and a page's text would otherwise live until the thread ends.
#import <PDFKit/PDFKit.h>
#import <os/lock.h>
#include <stdatomic.h>
#include "answer.h"

// A PDFDocument keeps what it built to read a page's text, about 440 KB a page, until the
// document is freed: 133 MB for 300 pages of plain text. So an open document is read through a
// fresh PDFDocument every RECYCLE pages, which holds that at about 12 MB and costs no time.
enum { RECYCLE = 25 };

@interface MintPdf : NSObject {
  @public
    NSURL *url;
    PDFDocument *doc;
    NSUInteger reads;
}
@end
@implementation MintPdf
@end

// Open documents by id. Ids are never reused, so a closed id finds nothing instead of a newer
// document. The lock guards only the table: a reader takes its own strong reference and lets
// go of the lock, so a close on another thread frees the document once that read ends.
static os_unfair_lock table_lock = OS_UNFAIR_LOCK_INIT;
static NSMutableDictionary<NSNumber *, MintPdf *> *table;
static _Atomic uint64_t last_id;

static MintPdf *find(uint64_t doc) {
    os_unfair_lock_lock(&table_lock);
    MintPdf *p = table[@(doc)];
    os_unfair_lock_unlock(&table_lock);
    return p;
}

// How many pages were read to find one with text, or 0 when none has any.
static NSUInteger pages_to_text(PDFDocument *d) {
    NSCharacterSet *blank = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    for (NSInteger i = 0; i < d.pageCount; i++) {
        @autoreleasepool {
            NSString *s = [d pageAtIndex:i].string;
            if ([s stringByTrimmingCharactersInSet:blank].length > 0) return (NSUInteger)i + 1;
        }
    }
    return 0;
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
        NSUInteger read = pages_to_text(d);
        if (read == 0) return -3;
        MintPdf *p = [MintPdf new];
        p->url = url;
        p->doc = d;
        p->reads = read;
        uint64_t id = atomic_fetch_add(&last_id, 1) + 1;
        os_unfair_lock_lock(&table_lock);
        if (table == nil) table = [NSMutableDictionary dictionary];
        table[@(id)] = p;
        os_unfair_lock_unlock(&table_lock);
        return (int64_t)id;
    }
}

uint64_t mint_host_pdf_page_count(uint64_t doc) {
    @autoreleasepool {
        MintPdf *p = find(doc);
        if (p == nil) return 0;
        @synchronized (p) { return (uint64_t)p->doc.pageCount; }
    }
}

// Pages count from 1; a page out of range, or of a closed document, has no text.
uint64_t mint_host_pdf_page_text(uint64_t doc, uint64_t page, uint8_t *buf, size_t cap) {
    @autoreleasepool {
        MintPdf *p = find(doc);
        NSString *s = nil;
        if (p != nil && page > 0) {
            // One reader per document at a time: PDFKit does not promise more.
            @synchronized (p) {
                if (p->reads >= RECYCLE) {
                    // A file that changed or went away since it opened keeps the old reader.
                    PDFDocument *fresh = [[PDFDocument alloc] initWithURL:p->url];
                    if (fresh != nil && !fresh.isLocked && fresh.pageCount == p->doc.pageCount) p->doc = fresh;
                    p->reads = 0;
                }
                if (page <= (uint64_t)p->doc.pageCount) {
                    s = [p->doc pageAtIndex:(NSUInteger)(page - 1)].string;
                    p->reads++;
                }
            }
        }
        return mint_host_answer(s, buf, cap);
    }
}

// field 0: Title, 1: Author. A missing entry, or one that is not text, is empty.
uint64_t mint_host_pdf_info(uint64_t doc, uint64_t field, uint8_t *buf, size_t cap) {
    @autoreleasepool {
        MintPdf *p = find(doc);
        NSString *s = nil;
        if (p != nil && field <= 1) {
            @synchronized (p) {
                id v = p->doc.documentAttributes[field == 0 ? PDFDocumentTitleAttribute : PDFDocumentAuthorAttribute];
                if ([v isKindOfClass:[NSString class]]) s = v;
            }
        }
        return mint_host_answer(s, buf, cap);
    }
}

void mint_host_pdf_close(uint64_t doc) {
    @autoreleasepool {
        os_unfair_lock_lock(&table_lock);
        MintPdf *p = table[@(doc)];
        [table removeObjectForKey:@(doc)];
        os_unfair_lock_unlock(&table_lock);
        // The document is freed here, outside the lock, unless a read on another thread
        // still holds it.
        p = nil;
    }
}

uint64_t mint_host_pdf_open_count(void) {
    os_unfair_lock_lock(&table_lock);
    uint64_t n = table.count;
    os_unfair_lock_unlock(&table_lock);
    return n;
}
