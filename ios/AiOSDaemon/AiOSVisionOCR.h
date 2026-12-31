#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface AiOSVisionOCR : NSObject

+ (instancetype)sharedOCR;

/// Runs on-device Apple Vision OCR (zh-Hans + en-US) over a CGImage and returns sorted elements
/// with top-left logical coordinates and 0..1000 normalized centers.
- (NSArray<NSDictionary *> *)recognizeTextInImage:(CGImageRef)image
                                      logicalSize:(CGSize)logicalSize
                                          accurate:(BOOL)accurate;

@end

NS_ASSUME_NONNULL_END
