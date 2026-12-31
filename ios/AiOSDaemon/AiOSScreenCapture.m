#import "AiOSScreenCapture.h"
#import "AiOSPrivateAPIs.h"
#import <ImageIO/ImageIO.h>
#import <UIKit/UIKit.h>

@interface AiOSScreenCapture ()
@property (nonatomic, strong) NSLock *captureLock;
@property (nonatomic, assign) NSInteger pixelWidth;
@property (nonatomic, assign) NSInteger pixelHeight;
@property (nonatomic, assign) CGFloat displayScale;
@property (nonatomic, assign) AiOSIOSurfaceRef srcSurface;
@property (nonatomic, assign) AiOSIOSurfaceRef dstSurface;
@property (nonatomic, assign) AiOSIOSurfaceAcceleratorRef accelerator;
@end

@implementation AiOSScreenCapture

+ (instancetype)sharedCapture {
    static AiOSScreenCapture *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[self alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _captureLock = [[NSLock alloc] init];
        AiOSGetDisplayMetrics(&_pixelWidth, &_pixelHeight, &_displayScale);
        [self setupSurfaces];
    }
    return self;
}

- (void)dealloc {
    if (_srcSurface) CFRelease(_srcSurface);
    if (_dstSurface) CFRelease(_dstSurface);
    if (_accelerator) CFRelease(_accelerator);
}

- (void)setupSurfaces {
    const AiOSPrivateAPI *api = AiOSGetPrivateAPI();
    if (!api->IOSurfaceCreate || !api->IOSurfaceAlignProperty) {
        return;
    }

    size_t width = (size_t)self.pixelWidth;
    size_t height = (size_t)self.pixelHeight;
    size_t bytesPerElement = 4;
    size_t bytesPerRow = api->IOSurfaceAlignProperty(api->kIOSurfaceBytesPerRow, width * bytesPerElement);
    size_t allocSize = bytesPerRow * height;
    unsigned int pixelFormat = 0x42475241; // 'BGRA'

    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CFPropertyListRef csPlist = cs ? CGColorSpaceCopyPropertyList(cs) : NULL;
    if (cs) CGColorSpaceRelease(cs);

    NSMutableDictionary *props = [NSMutableDictionary dictionaryWithDictionary:@{
        (__bridge NSString *)api->kIOSurfaceWidth: @(width),
        (__bridge NSString *)api->kIOSurfaceHeight: @(height),
        (__bridge NSString *)api->kIOSurfaceBytesPerElement: @(bytesPerElement),
        (__bridge NSString *)api->kIOSurfaceBytesPerRow: @(bytesPerRow),
        (__bridge NSString *)api->kIOSurfacePixelFormat: @(pixelFormat),
        (__bridge NSString *)api->kIOSurfaceAllocSize: @(allocSize),
    }];
    if (csPlist) {
        props[(__bridge NSString *)api->kIOSurfaceColorSpace] = CFBridgingRelease(csPlist);
    }

    _srcSurface = api->IOSurfaceCreate((__bridge CFDictionaryRef)props);
    _dstSurface = api->IOSurfaceCreate((__bridge CFDictionaryRef)props);

    if (api->IOSurfaceAcceleratorCreate && _srcSurface && _dstSurface) {
        AiOSIOSurfaceAcceleratorRef acc = NULL;
        if (api->IOSurfaceAcceleratorCreate(kCFAllocatorDefault, NULL, &acc) == 0 && acc) {
            _accelerator = acc;
            if (api->IOSurfaceAcceleratorGetRunLoopSource) {
                CFRunLoopSourceRef rls = api->IOSurfaceAcceleratorGetRunLoopSource(acc);
                if (rls) {
                    CFRunLoopAddSource(CFRunLoopGetMain(), rls, kCFRunLoopDefaultMode);
                }
            }
        }
    }
}

- (nullable CGImageRef)copyScreenCGImage {
    const AiOSPrivateAPI *api = AiOSGetPrivateAPI();
    if (!api->CARenderServerRenderDisplay || !api->IOSurfaceLock || !api->IOSurfaceUnlock ||
        !api->IOSurfaceGetBaseAddress || !api->IOSurfaceGetBytesPerRow) {
        return NULL;
    }

    [self.captureLock lock];
    CGImageRef result = NULL;
    @try {
        if (!self.srcSurface) {
            [self setupSurfaces];
        }
        if (!self.srcSurface) {
            return NULL;
        }

        api->CARenderServerRenderDisplay(0, CFSTR("LCD"), self.srcSurface, 0, 0);

        AiOSIOSurfaceRef readSurface = self.srcSurface;
        if (self.accelerator && self.dstSurface && api->IOSurfaceAcceleratorTransferSurface) {
            int32_t xfer = api->IOSurfaceAcceleratorTransferSurface(
                self.accelerator, self.srcSurface, self.dstSurface, NULL, NULL, NULL, NULL);
            if (xfer == 0) {
                readSurface = self.dstSurface;
            }
        }

        if (api->IOSurfaceLock(readSurface, kAiOSIOSurfaceLockReadOnly, NULL) != 0) {
            return NULL;
        }

        void *base = api->IOSurfaceGetBaseAddress(readSurface);
        size_t bytesPerRow = api->IOSurfaceGetBytesPerRow(readSurface);
        size_t width = (size_t)self.pixelWidth;
        size_t height = (size_t)self.pixelHeight;
        size_t totalBytes = bytesPerRow * height;

        if (base && totalBytes > 0) {
            // Copy framebuffer into an owned NSData so IOSurface can be unlocked immediately.
            NSData *copied = [NSData dataWithBytes:base length:totalBytes];
            CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)copied);
            CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
            if (provider && cs) {
                result = CGImageCreate(
                    width,
                    height,
                    8,
                    32,
                    bytesPerRow,
                    cs,
                    kCGBitmapByteOrder32Little | kCGImageAlphaPremultipliedFirst,
                    provider,
                    NULL,
                    false,
                    kCGRenderingIntentDefault);
            }
            if (provider) CGDataProviderRelease(provider);
            if (cs) CGColorSpaceRelease(cs);
        }

        api->IOSurfaceUnlock(readSurface, kAiOSIOSurfaceLockReadOnly, NULL);
    } @finally {
        [self.captureLock unlock];
    }
    return result;
}

- (nullable NSData *)encodeCGImage:(CGImageRef)image quality:(CGFloat)quality {
    if (!image) return nil;
    CGFloat clampedQ = fmin(1.0, fmax(0.1, quality));
    NSMutableData *outData = [NSMutableData data];
    CGImageDestinationRef dest = CGImageDestinationCreateWithData(
        (__bridge CFMutableDataRef)outData, CFSTR("public.jpeg"), 1, NULL);
    if (!dest) return nil;

    NSDictionary *opts = @{
        (__bridge NSString *)kCGImageDestinationLossyCompressionQuality: @(clampedQ),
    };
    CGImageDestinationAddImage(dest, image, (__bridge CFDictionaryRef)opts);
    BOOL ok = CGImageDestinationFinalize(dest);
    CFRelease(dest);
    return ok ? outData : nil;
}

- (nullable CGImageRef)copyScaledImage:(CGImageRef)image scale:(CGFloat)scale CF_RETURNS_RETAINED {
    if (!image) return NULL;
    CGFloat clamped = fmin(1.0, fmax(0.1, scale));
    if (clamped >= 0.99) {
        return CGImageRetain(image);
    }

    size_t dstW = MAX((size_t)1, (size_t)llround(CGImageGetWidth(image) * clamped));
    size_t dstH = MAX((size_t)1, (size_t)llround(CGImageGetHeight(image) * clamped));
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef ctx = CGBitmapContextCreate(
        NULL, dstW, dstH, 8, 0, cs,
        kCGBitmapByteOrder32Little | kCGImageAlphaPremultipliedFirst);
    if (cs) CGColorSpaceRelease(cs);
    if (!ctx) return NULL;

    CGContextSetInterpolationQuality(ctx, kCGInterpolationMedium);
    CGContextDrawImage(ctx, CGRectMake(0, 0, dstW, dstH), image);
    CGImageRef scaled = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    return scaled;
}

- (nullable NSData *)encodeCGImage:(CGImageRef)image scale:(CGFloat)scale quality:(CGFloat)quality {
    if (!image) return nil;
    CGImageRef scaled = [self copyScaledImage:image scale:scale];
    if (!scaled) return nil;
    NSData *jpeg = [self encodeCGImage:scaled quality:quality];
    CGImageRelease(scaled);
    return jpeg;
}

- (nullable NSData *)captureJPEGWithScale:(CGFloat)scale
                                  quality:(CGFloat)quality
                             outPixelSize:(nullable CGSize *)outPixelSize
                           outLogicalSize:(nullable CGSize *)outLogicalSize {
    if (outPixelSize) *outPixelSize = CGSizeMake(self.pixelWidth, self.pixelHeight);
    if (outLogicalSize) {
        *outLogicalSize = CGSizeMake(self.pixelWidth / self.displayScale, self.pixelHeight / self.displayScale);
    }

    CGImageRef raw = [self copyScreenCGImage];
    if (!raw) return nil;

    CGImageRef scaled = [self copyScaledImage:raw scale:scale];
    CGImageRelease(raw);
    if (!scaled) return nil;

    NSData *jpeg = [self encodeCGImage:scaled quality:quality];
    CGImageRelease(scaled);
    return jpeg;
}

- (nullable NSData *)annotateImage:(CGImageRef)baseImage
                      withOCRItems:(NSArray<NSDictionary *> *)ocrItems
                             scale:(CGFloat)scale
                           quality:(CGFloat)quality {
    if (!baseImage) return nil;
    CGFloat clamped = fmin(1.0, fmax(0.1, scale));
    CGFloat dstW = MAX(1.0, round(CGImageGetWidth(baseImage) * clamped));
    CGFloat dstH = MAX(1.0, round(CGImageGetHeight(baseImage) * clamped));
    CGFloat logicalW = self.pixelWidth / self.displayScale;
    CGFloat logicalH = self.pixelHeight / self.displayScale;

    UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat defaultFormat];
    fmt.scale = 1.0;
    fmt.opaque = YES;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(dstW, dstH) format:fmt];

    UIImage *rendered = [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        UIImage *uiBase = [UIImage imageWithCGImage:baseImage];
        [uiBase drawInRect:CGRectMake(0, 0, dstW, dstH)];

        CGFloat sx = dstW / MAX(1.0, logicalW);
        CGFloat sy = dstH / MAX(1.0, logicalH);

        UIFont *badgeFont = [UIFont boldSystemFontOfSize:MAX(10.0, round(dstW * 0.022))];
        NSDictionary *textAttrs = @{
            NSFontAttributeName: badgeFont,
            NSForegroundColorAttributeName: [UIColor whiteColor],
        };

        for (NSDictionary *item in ocrItems) {
            NSDictionary *box = item[@"box"];
            NSNumber *itemId = item[@"id"];
            if (![box isKindOfClass:[NSDictionary class]] || !itemId) continue;

            CGRect rect = CGRectMake(
                [box[@"x"] doubleValue] * sx,
                [box[@"y"] doubleValue] * sy,
                [box[@"w"] doubleValue] * sx,
                [box[@"h"] doubleValue] * sy);

            [[UIColor colorWithRed:0.0 green:0.84 blue:0.98 alpha:0.85] setStroke];
            UIBezierPath *border = [UIBezierPath bezierPathWithRoundedRect:rect cornerRadius:3.0];
            border.lineWidth = 1.5;
            [border stroke];

            NSString *label = [NSString stringWithFormat:@"%@", itemId];
            CGSize labelSize = [label sizeWithAttributes:textAttrs];
            CGFloat padX = 4.0;
            CGFloat padY = 1.5;
            CGRect badgeRect = CGRectMake(
                rect.origin.x,
                MAX(0.0, rect.origin.y - labelSize.height - padY * 2.0),
                labelSize.width + padX * 2.0,
                labelSize.height + padY * 2.0);

            [[UIColor colorWithRed:0.04 green:0.52 blue:0.78 alpha:0.92] setFill];
            UIBezierPath *badgePath = [UIBezierPath bezierPathWithRoundedRect:badgeRect cornerRadius:3.0];
            [badgePath fill];
            [label drawAtPoint:CGPointMake(badgeRect.origin.x + padX, badgeRect.origin.y + padY) withAttributes:textAttrs];
        }
    }];

    return [self encodeCGImage:rendered.CGImage quality:quality];
}

@end
