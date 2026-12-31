#import "AiOSVisionOCR.h"
#import <Vision/Vision.h>

@implementation AiOSVisionOCR

+ (instancetype)sharedOCR {
    static AiOSVisionOCR *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[self alloc] init];
    });
    return instance;
}

- (NSArray<NSDictionary *> *)recognizeTextInImage:(CGImageRef)image
                                      logicalSize:(CGSize)logicalSize
                                          accurate:(BOOL)accurate {
    if (!image || logicalSize.width <= 0 || logicalSize.height <= 0) {
        return @[];
    }

    NSMutableArray<NSDictionary *> *results = [NSMutableArray array];

    VNRecognizeTextRequest *request = [[VNRecognizeTextRequest alloc] init];
    request.recognitionLevel = accurate ? VNRequestTextRecognitionLevelAccurate : VNRequestTextRecognitionLevelFast;
    request.usesLanguageCorrection = YES;
    request.recognitionLanguages = @[@"zh-Hans", @"en-US"];

    VNImageRequestHandler *handler = [[VNImageRequestHandler alloc] initWithCGImage:image options:@{}];
    NSError *error = nil;
    BOOL ok = [handler performRequests:@[request] error:&error];
    if (!ok || error) {
        return @[];
    }

    NSArray<VNRecognizedTextObservation *> *observations = request.results;
    for (VNRecognizedTextObservation *obs in observations) {
        VNRecognizedText *candidate = [[obs topCandidates:1] firstObject];
        if (!candidate || candidate.string.length == 0) continue;

        // Vision boundingBox uses normalized bottom-left origin (0..1).
        CGRect bb = obs.boundingBox;
        CGFloat x = bb.origin.x * logicalSize.width;
        CGFloat y = (1.0 - bb.origin.y - bb.size.height) * logicalSize.height;
        CGFloat w = bb.size.width * logicalSize.width;
        CGFloat h = bb.size.height * logicalSize.height;
        CGFloat cx = x + w * 0.5;
        CGFloat cy = y + h * 0.5;

        [results addObject:@{
            @"text": candidate.string,
            @"confidence": @(round(candidate.confidence * 1000.0) / 1000.0),
            @"box": @{
                @"x": @(round(x * 10.0) / 10.0),
                @"y": @(round(y * 10.0) / 10.0),
                @"w": @(round(w * 10.0) / 10.0),
                @"h": @(round(h * 10.0) / 10.0),
            },
            @"center": @{
                @"x": @(round(cx * 10.0) / 10.0),
                @"y": @(round(cy * 10.0) / 10.0),
            },
            @"normCenter": @{
                @"x": @(llround((cx / logicalSize.width) * 1000.0)),
                @"y": @(llround((cy / logicalSize.height) * 1000.0)),
            },
        }];
    }

    // Sort top-to-bottom, then left-to-right (quantizing rows within 12pt for stable reading order).
    [results sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        double ay = [a[@"box"][@"y"] doubleValue];
        double by = [b[@"box"][@"y"] doubleValue];
        if (fabs(ay - by) > 12.0) {
            return ay < by ? NSOrderedAscending : NSOrderedDescending;
        }
        double ax = [a[@"box"][@"x"] doubleValue];
        double bx = [b[@"box"][@"x"] doubleValue];
        return ax < bx ? NSOrderedAscending : (ax > bx ? NSOrderedDescending : NSOrderedSame);
    }];

    // Assign 1-based Set-of-Mark IDs after sorting.
    NSMutableArray<NSDictionary *> *indexed = [NSMutableArray arrayWithCapacity:results.count];
    for (NSUInteger i = 0; i < results.count; i++) {
        NSMutableDictionary *item = [results[i] mutableCopy];
        item[@"id"] = @(i + 1);
        [indexed addObject:item];
    }

    return indexed;
}

@end
