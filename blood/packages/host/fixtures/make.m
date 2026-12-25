// Makes the PDFs in this folder that eigen.pdf cannot stand for: a locked one, one encrypted for
// its owner only, and a scan. CoreGraphics writes them, so the encryption is the kind macOS apps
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
    }
    return 0;
}
