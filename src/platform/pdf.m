// Writing and printing contact sheets and single prints as PDF.
#import <AppKit/AppKit.h>
#import <CoreText/CoreText.h>
#import <PDFKit/PDFKit.h>
#import "platform.h"
#import "view.h"

static CGImageRef pdfImage(const FcPdfImage *m, CGColorSpaceRef grey, CGColorSpaceRef rgb) {
    const size_t channels = m->channels == 3 ? 3 : 1;
    const size_t length = (size_t)m->width * m->height * channels * 2;
    CGDataProviderRef provider = CGDataProviderCreateWithData(NULL, m->pixels, length, NULL);
    const CGBitmapInfo info = (CGBitmapInfo)kCGImageAlphaNone | kCGBitmapByteOrder16Little;
    CGImageRef image = CGImageCreate(m->width, m->height, 16, 16 * channels, m->width * channels * 2, channels == 3 ? rgb : grey,
                                     info, provider, NULL, true, kCGRenderingIntentDefault);
    CGDataProviderRelease(provider);
    return image;
}

static void pdfText(CGContextRef pdf, const FcPdfText *t, float height) {
    CTFontRef font = CTFontCreateUIFontForLanguage(kCTFontUIFontSystem, t->size, NULL);
    CGColorRef color = CGColorCreateGenericGray(t->grey, 1);
    NSDictionary *attributes = @{(id)kCTFontAttributeName : (__bridge id)font, (id)kCTForegroundColorAttributeName : (__bridge id)color};
    NSAttributedString *text = [[NSAttributedString alloc] initWithString:@(t->text) attributes:attributes];
    CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)text);
    if (t->width > 0 && CTLineGetTypographicBounds(line, NULL, NULL, NULL) > t->width) {
        NSAttributedString *dots = [[NSAttributedString alloc] initWithString:@"…" attributes:attributes];
        CTLineRef token = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)dots);
        CTLineRef shorter = CTLineCreateTruncatedLine(line, t->width, kCTLineTruncationMiddle, token);
        CFRelease(token);
        if (shorter) {
            CFRelease(line);
            line = shorter;
        }
    }
    const double w = CTLineGetTypographicBounds(line, NULL, NULL, NULL);
    const double x = t->x - (t->alignment == 1 ? w / 2 : t->alignment == 2 ? w : 0);
    CGContextSetTextMatrix(pdf, CGAffineTransformIdentity);
    CGContextSetTextPosition(pdf, x, height - t->y);
    CTLineDraw(line, pdf);
    CFRelease(line);
    CGColorRelease(color);
    CFRelease(font);
}

bool fc_write_pdf(const char *path, float width, float height, const FcPdfPage *pages, size_t count,
                  const uint8_t *grey_icc, size_t grey_len, const uint8_t *rgb_icc, size_t rgb_len, const char *title) {
    @autoreleasepool {
        CGRect media = CGRectMake(0, 0, width, height);
        NSURL *url = [NSURL fileURLWithFileSystemRepresentation:path isDirectory:NO relativeToURL:nil];
        NSDictionary *info = @{(id)kCGPDFContextTitle : @(title), (id)kCGPDFContextCreator : @"Fotochema Monochrome"};
        CGContextRef pdf = CGPDFContextCreateWithURL((__bridge CFURLRef)url, &media, (__bridge CFDictionaryRef)info);
        if (!pdf) return false;
        CGColorSpaceRef grey = CGColorSpaceCreateWithICCData((__bridge CFDataRef)[NSData dataWithBytes:grey_icc length:grey_len]);
        CGColorSpaceRef rgb = CGColorSpaceCreateWithICCData((__bridge CFDataRef)[NSData dataWithBytes:rgb_icc length:rgb_len]);
        bool ok = grey && rgb;
        for (size_t p = 0; ok && p < count; p++) {
            CGPDFContextBeginPage(pdf, NULL);
            CGContextSetInterpolationQuality(pdf, kCGInterpolationHigh);
            for (size_t i = 0; i < pages[p].image_count; i++) {
                const FcPdfImage *m = &pages[p].images[i];
                CGImageRef image = pdfImage(m, grey, rgb);
                if (!image) {
                    ok = false;
                    continue;
                }
                CGRect at = CGRectMake(m->rect[0], height - m->rect[3], m->rect[2] - m->rect[0], m->rect[3] - m->rect[1]);
                CGContextDrawImage(pdf, at, image);
                CGImageRelease(image);
                if (m->keyline > 0) {
                    // Just outside the picture, so none of it is covered.
                    CGContextSetGrayStrokeColor(pdf, 0, 1);
                    CGContextSetLineWidth(pdf, m->keyline);
                    CGContextStrokeRect(pdf, CGRectInset(at, -m->keyline / 2, -m->keyline / 2));
                }
            }
            for (size_t i = 0; i < pages[p].text_count; i++) pdfText(pdf, &pages[p].texts[i], height);
            CGPDFContextEndPage(pdf);
        }
        CGPDFContextClose(pdf);
        CGContextRelease(pdf);
        CGColorSpaceRelease(grey);
        CGColorSpaceRelease(rgb);
        if (!ok) unlink(path);
        return ok;
    }
}

void fc_print_pdf(const char *path, const char *title, float width, float height) {
    if (!view) {
        printf("Would print %s on paper of %.0f by %.0f points\n", path, width, height);
        return;
    }
    NSString *file = @(path), *name = @(title);
    dispatch_async(dispatch_get_main_queue(), ^{
        PDFDocument *document = [[PDFDocument alloc] initWithURL:[NSURL fileURLWithPath:file]];
        if (!document) return;
        NSPrintInfo *info = [NSPrintInfo.sharedPrintInfo copy];
        info.orientation = width > height ? NSPaperOrientationLandscape : NSPaperOrientationPortrait;
        info.paperSize = NSMakeSize(width, height);
        info.topMargin = info.bottomMargin = info.leftMargin = info.rightMargin = 0;
        info.horizontallyCentered = info.verticallyCentered = NO;
        NSPrintOperation *operation = [document printOperationForPrintInfo:info scalingMode:kPDFPrintPageScaleNone autoRotate:NO];
        operation.jobTitle = name;
        operation.showsPrintPanel = YES;
        operation.showsProgressPanel = YES;
        [operation runOperationModalForWindow:front() delegate:nil didRunSelector:NULL contextInfo:NULL];
    });
}
