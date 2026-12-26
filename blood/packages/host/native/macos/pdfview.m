// host.Native.Live's PDF pages (live.blood): PDFKit's PDFView on a slot. slots.m places it like any
// native view and events.m carries what it reports. Every entry runs on the main thread inside an
// autorelease pool of its own, so a closed document is freed at once, not when the loop's pool
// drains (the embed spike found the same for web views).
//
// A PDF's links go nowhere by themselves: PDFView would open a web link in the browser and jump to
// an internal one, and mint decides both itself. The page being read is reported once each time it
// changes, counted from 1.
#import <PDFKit/PDFKit.h>
#include <unistd.h>
#include "answer.h"
#include "events.h"
#include "slots.h"

// What mint_host_pdfview_open answers instead of an id.
enum { PDF_SLOT_TAKEN = 0, PDF_NOT_A_PDF = -1, PDF_LOCKED = -2, PDF_MISSING = -3 };

@interface MintPdfView : PDFView
@property (nonatomic) uint64_t mintHost;
@end

@implementation MintPdfView
- (BOOL)performKeyEquivalent:(NSEvent *)e {
    if (mint_slots_forward_chord(self.mintHost, e)) return YES;
    return [super performKeyEquivalent:e];
}
- (void)keyDown:(NSEvent *)e {
    if (mint_slots_forward_chord(self.mintHost, e)) return;
    [super keyDown:e];
}
// Every action of a link or a form passes here when it is clicked.
- (void)performAction:(PDFAction *)action { (void)action; }
@end

@interface MintPdfPages : MintSlot <PDFViewDelegate>
@property (nonatomic, strong) MintPdfView *pv;
@property (nonatomic, strong) id observer;
@property (nonatomic) uint64_t reported;
@end

static NSMutableDictionary<NSNumber *, MintPdfPages *> *g_pdfs;

static MintPdfPages *pdf_of(uint64_t ident) { return ident ? g_pdfs[@(ident)] : nil; }

static void report_page(MintPdfPages *v) {
    PDFPage *p = v.pv.currentPage;
    if (!p || !v.pv.document) return;
    NSUInteger i = [v.pv.document indexForPage:p];
    if (i == NSNotFound) return;
    uint64_t page = (uint64_t)i + 1;
    v.clipper.mintPage = page;
    if (page == v.reported) return;
    v.reported = page;
    MintEvent *e = event_of(EV_PDF_PAGE, v.ident);
    e.page = page;
    queue_event(e);
}

@implementation MintPdfPages
- (NSView *)content { return self.pv; }
- (void)hostChanged { self.pv.mintHost = self.host; }
// A web link PDFKit would open in the browser.
- (void)PDFViewWillClickOnLink:(PDFView *)sender withURL:(NSURL *)url { (void)sender; (void)url; }
// A link to another file.
- (void)PDFViewOpenPDF:(PDFView *)sender forRemoteGoToAction:(PDFActionRemoteGoTo *)action { (void)sender; (void)action; }
@end

int64_t mint_host_pdfview_open(const uint8_t *path, size_t len, uint32_t slot, uint32_t slotted) {
    @autoreleasepool {
        if (slotted && mint_slots_taken(slot)) return PDF_SLOT_TAKEN;
        NSString *p = mint_host_string(path, len);
        if (!p.length || access(p.fileSystemRepresentation, R_OK) != 0) return PDF_MISSING;
        PDFDocument *d = [[PDFDocument alloc] initWithURL:[NSURL fileURLWithPath:p]];
        if (d == nil) return PDF_NOT_A_PDF;
        // PDFKit already tried the empty password, so only a file that needs one to read stays
        // locked, as for its text (pdfkit.m).
        if (d.isLocked) return PDF_LOCKED;
        if (!g_pdfs) g_pdfs = [NSMutableDictionary dictionary];
        MintPdfPages *v = [MintPdfPages new];
        v.ident = g_next_view++;
        v.slot = slot;
        v.slotted = slotted != 0;
        MintPdfView *pv = [[MintPdfView alloc] initWithFrame:NSMakeRect(0, 0, 100, 100)];
        pv.displayMode = kPDFDisplaySinglePageContinuous;
        pv.displaysPageBreaks = YES;
        pv.autoScales = YES;
        pv.delegate = v;
        pv.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        pv.document = d;
        v.pv = pv;
        uint64_t which = v.ident;
        v.observer = [[NSNotificationCenter defaultCenter] addObserverForName:PDFViewPageChangedNotification object:pv queue:nil usingBlock:^(NSNotification *n) {
            (void)n;
            MintPdfPages *still = pdf_of(which);
            if (still) report_page(still);
        }];
        mint_slots_frame(v, pv);
        g_pdfs[@(v.ident)] = v;
        mint_slots_add(v);
        report_page(v);
        return (int64_t)v.ident;
    }
}

// Pages count from 1; a page the document does not have is ignored.
void mint_host_pdfview_show_page(uint64_t ident, uint64_t page) {
    @autoreleasepool {
        MintPdfPages *v = pdf_of(ident);
        PDFDocument *d = v.pv.document;
        if (!v || page == 0 || page > (uint64_t)d.pageCount) return;
        [v.pv goToPage:[d pageAtIndex:(NSUInteger)(page - 1)]];
        report_page(v);
    }
}

void mint_host_pdfview_destroy(uint64_t ident) {
    @autoreleasepool {
        MintPdfPages *v = pdf_of(ident);
        if (!v) return;
        [g_pdfs removeObjectForKey:@(ident)];
        mint_slots_remove(v);
        if (v.observer) [[NSNotificationCenter defaultCenter] removeObserver:v.observer];
        v.observer = nil;
        v.pv.delegate = nil;
        v.pv.document = nil;
        [v.pv removeFromSuperview];
        [v.clipper removeFromSuperview];
        v.pv = nil;
        v.rounder = nil;
        v.clipper = nil;
    }
}

uint64_t mint_host_pdfview_open_count(void) { return g_pdfs.count; }
