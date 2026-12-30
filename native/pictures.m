// Colors from `#rrggbb`, and the pictures that the app draws itself: backgrounds and lines of text.
#import "agb.h"
#import <AppKit/AppKit.h>
#import <ImageIO/ImageIO.h>

static NSString *css_color(NSString *hex) {
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"^#[0-9a-fA-F]{6}$" options:0 error:nil];
    return [re numberOfMatchesInString:hex options:0 range:NSMakeRange(0, hex.length)] == 1 ? hex : nil;
}

NSColor *agb_color(NSString *hex, NSColor *fallback) {
    if (!css_color(hex)) return fallback;
    unsigned v = 0;
    [[NSScanner scannerWithString:[hex substringFromIndex:1]] scanHexInt:&v];
    return [NSColor colorWithSRGBRed:((v >> 16) & 255) / 255.0 green:((v >> 8) & 255) / 255.0 blue:(v & 255) / 255.0 alpha:1];
}

static const size_t kPictureSide = 3072;

static CGImageRef picture_of_text(NSString *text, NSColor *ink) CF_RETURNS_RETAINED {
    NSAttributedString *line = [[NSAttributedString alloc] initWithString:text attributes:@{
        NSFontAttributeName : [NSFont boldSystemFontOfSize:256], NSForegroundColorAttributeName : ink }];
    NSSize size = line.size;
    const CGFloat pad = 256 * 0.3;
    CGFloat scale = MIN(1, kPictureSide / MAX(size.width + 2 * pad, size.height + 2 * pad));
    size_t w = ceil((size.width + 2 * pad) * scale), h = ceil((size.height + 2 * pad) * scale);
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(NULL, w, h, 8, w * 4, space, (uint32_t)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(space);
    if (!c) return NULL;
    CGContextScaleCTM(c, scale, scale);
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithCGContext:c flipped:NO];
    [line drawAtPoint:NSMakePoint(pad, pad)];
    [NSGraphicsContext restoreGraphicsState];
    CGImageRef out = CGBitmapContextCreateImage(c);
    CGContextRelease(c);
    return out;
}

/// Decodes a file or draws a line of text in `color`, by `kind`, one of `NV_PIC_*`, and answers with its pixels. `out`
/// gets the pixels' width and height and the picture's own. With `tile`, a small picture is repeated an
/// odd number of times in one, which leaves the middle and every edge where they were.
uint64_t agb_picture_load(uint64_t kind, const uint8_t *source, size_t source_len, const uint8_t *color, size_t color_len,
                          uint64_t tile, uint64_t *out, size_t cap) {
    AGB_POOL;
    agb_answer(nil);
    if (cap < 4) return 0;
    CGImageRef image = NULL;
    size_t own_w = 0, own_h = 0;
    if (kind == NV_PIC_TEXT) {
        NSString *hex = str(color, color_len);
        if (![hex hasPrefix:@"#"]) hex = [@"#" stringByAppendingString:hex];
        image = picture_of_text(str(source, source_len), agb_color(hex, NSColor.whiteColor));
    } else {
        NSURL *url = [NSURL fileURLWithPath:str(source, source_len)];
        CGImageSourceRef from = CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL);
        if (!from) return 0;
        NSDictionary *props = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(from, 0, NULL));
        own_w = [props[(id)kCGImagePropertyPixelWidth] unsignedLongValue];
        own_h = [props[(id)kCGImagePropertyPixelHeight] unsignedLongValue];
        if ([props[(id)kCGImagePropertyOrientation] intValue] >= 5) { size_t t = own_w; own_w = own_h; own_h = t; }
        NSDictionary *how = @{ (id)kCGImageSourceCreateThumbnailFromImageAlways : @YES, (id)kCGImageSourceCreateThumbnailWithTransform : @YES,
                               (id)kCGImageSourceThumbnailMaxPixelSize : @(kPictureSide) };
        image = CGImageSourceCreateThumbnailAtIndex(from, 0, (__bridge CFDictionaryRef)how);
        CFRelease(from);
    }
    if (!image) return 0;
    size_t w = CGImageGetWidth(image), h = CGImageGetHeight(image);
    if (own_w == 0 || own_h == 0) { own_w = w; own_h = h; }
    size_t across = 1, down = 1;
    if (tile) {
        while (w * across < 256) across += 2;
        while (h * down < 256) down += 2;
    }
    size_t full_w = w * across, full_h = h * down;
    NSMutableData *pixels = [NSMutableData dataWithLength:full_w * full_h * 4];
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(pixels.mutableBytes, full_w, full_h, 8, full_w * 4, space, (uint32_t)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(space);
    if (!c) { CGImageRelease(image); return 0; }
    for (size_t y = 0; y < down; y++)
        for (size_t x = 0; x < across; x++) CGContextDrawImage(c, CGRectMake(x * w, y * h, w, h), image);
    CGContextRelease(c);
    CGImageRelease(image);
    uint8_t *p = pixels.mutableBytes;
    for (size_t i = 0; i < full_w * full_h; i++, p += 4) {
        unsigned a = p[3];
        if (a == 0 || a == 255) continue;
        for (int k = 0; k < 3; k++) p[k] = (uint8_t)MIN(255u, (p[k] * 255u + a / 2) / a);
    }
    out[0] = full_w; out[1] = full_h; out[2] = own_w * across; out[3] = own_h * down;
    return agb_answer(pixels);
}
