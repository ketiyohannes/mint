// Makes the PDFs in this folder that eigen.pdf cannot stand for: a locked one, one encrypted for
// its owner only, a scan, and five pages with a web link and a link to page 4 for the PDF view. CoreGraphics writes them, so the encryption is the kind macOS apps
// make. Run from this folder:
//   clang -fobjc-arc -framework AppKit -framework CoreText make.m -o /tmp/mint-make-pdfs && /tmp/mint-make-pdfs
#import <AppKit/AppKit.h>
#import <CoreText/CoreText.h>

static void lines(CGContextRef c, NSArray<NSString *> *text) {
    CTFontRef font = CTFontCreateWithName(CFSTR("Helvetica"), 12, NULL);
    CGFloat y = 720;
    for (NSString *s in text) {
        NSAttributedString *a = [[NSAttributedString alloc] initWithString:s attributes:@{(id)kCTFontAttributeName: (__bridge id)font}];
        CTLineRef line = CTLineCreateWithAttributedString((CFAttributedStringRef)a);
        CGContextSetTextPosition(c, 72, y);
        CTLineDraw(line, c);
        CFRelease(line);
        y -= 18;
    }
    CFRelease(font);
}

static void make(NSString *name, NSDictionary *info, void (^draw)(CGContextRef c)) {
    CGRect box = CGRectMake(0, 0, 612, 792);
    NSURL *url = [NSURL fileURLWithPath:name];
    CGContextRef c = CGPDFContextCreateWithURL((__bridge CFURLRef)url, &box, (__bridge CFDictionaryRef)info);
    CGPDFContextBeginPage(c, NULL);
    draw(c);
    CGPDFContextEndPage(c);
    CGPDFContextClose(c);
    CGContextRelease(c);
}

// Five pages of text. Page 1 links its second line to a web page and its third to page 4.
static void book(NSString *name) {
    CGRect box = CGRectMake(0, 0, 612, 792);
    CGContextRef c = CGPDFContextCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:name], &box, (__bridge CFDictionaryRef) @{(id)kCGPDFContextTitle: @"Five pages"});
    NSArray *words = @[@"one", @"two", @"three", @"four", @"five"];
    for (NSUInteger i = 0; i < words.count; i++) {
        CGPDFContextBeginPage(c, NULL);
        NSString *head = [NSString stringWithFormat:@"Page %@ of five.", words[i]];
        if (i == 0) {
            lines(c, @[head, @"Read the example site.", @"Go to page four."]);
            CGPDFContextSetURLForRect(c, (__bridge CFURLRef)[NSURL URLWithString:@"https://example.com/"], CGRectMake(72, 698, 200, 16));
            CGPDFContextSetDestinationForRect(c, CFSTR("four"), CGRectMake(72, 680, 200, 16));
        } else {
            lines(c, @[head, @"Nothing else is on this page."]);
        }
        if (i == 3) CGPDFContextAddDestinationAtPoint(c, CFSTR("four"), CGPointMake(72, 740));
        CGPDFContextEndPage(c);
    }
    CGPDFContextClose(c);
    CGContextRelease(c);
}

int main(void) {
    @autoreleasepool {
        make(@"locked.pdf", @{(id)kCGPDFContextUserPassword: @"mint", (id)kCGPDFContextOwnerPassword: @"owner"}, ^(CGContextRef c) {
            lines(c, @[@"This page needs a password to read."]);
        });
        make(@"owner-only.pdf", @{(id)kCGPDFContextOwnerPassword: @"owner", (id)kCGPDFContextAllowsCopying: @NO,
                                   (id)kCGPDFContextTitle: @"Owner only", (id)kCGPDFContextAuthor: @"A. Teacher"}, ^(CGContextRef c) {
            lines(c, @[@"Anyone may read this page.", @"Only its owner may change it."]);
        });
        make(@"scan.pdf", @{}, ^(CGContextRef c) {
            CGColorSpaceRef rgb = CGColorSpaceCreateDeviceRGB();
            CGContextRef bits = CGBitmapContextCreate(NULL, 64, 64, 8, 0, rgb, kCGImageAlphaPremultipliedLast);
            CGContextSetRGBFillColor(bits, 0.2, 0.2, 0.2, 1);
            for (int i = 0; i < 8; i++) CGContextFillRect(bits, CGRectMake(4, 4 + i * 7, 40 + (i % 3) * 6, 3));
            CGImageRef img = CGBitmapContextCreateImage(bits);
            CGContextDrawImage(c, CGRectMake(72, 400, 468, 320), img);
            CGImageRelease(img);
            CGContextRelease(bits);
            CGColorSpaceRelease(rgb);
        });
        book(@"book.pdf");
    }
    return 0;
}
