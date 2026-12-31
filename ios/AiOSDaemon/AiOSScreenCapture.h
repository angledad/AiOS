#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface AiOSScreenCapture : NSObject

+ (instancetype)sharedCapture;

/// Captures the current display into a newly retained CGImageRef (caller must CGImageRelease).
- (nullable CGImageRef)copyScreenCGImage CF_RETURNS_RETAINED;

/// Captures and encodes the display as JPEG with optional downscale (0.1..1.0) and quality (0.1..1.0).
- (nullable NSData *)captureJPEGWithScale:(CGFloat)scale
                                  quality:(CGFloat)quality
                             outPixelSize:(nullable CGSize *)outPixelSize
                           outLogicalSize:(nullable CGSize *)outLogicalSize;

/// Scales and encodes an existing CGImageRef to JPEG without re-capturing the screen.
- (nullable NSData *)encodeCGImage:(CGImageRef)image scale:(CGFloat)scale quality:(CGFloat)quality;

/// Draws numbered Set-of-Mark bounding boxes over a base CGImage and encodes as JPEG.
- (nullable NSData *)annotateImage:(CGImageRef)baseImage
                      withOCRItems:(NSArray<NSDictionary *> *)ocrItems
                             scale:(CGFloat)scale
                           quality:(CGFloat)quality;

@end

NS_ASSUME_NONNULL_END
