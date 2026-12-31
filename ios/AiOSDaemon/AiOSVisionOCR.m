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

- (nullable NSArray<VNRecognizedTextObservation *> *)runRequestOnImage:(CGImageRef)image
                                                              accurate:(BOOL)accurate
                                                               cpuOnly:(BOOL)cpuOnly
                                                              revision:(NSUInteger)revision
                                                                 error:(NSError **)outError {
    VNRecognizeTextRequest *request = [[VNRecognizeTextRequest alloc] init];
    request.recognitionLevel = accurate ? VNRequestTextRecognitionLevelAccurate : VNRequestTextRecognitionLevelFast;
    request.usesLanguageCorrection = YES;
    request.usesCPUOnly = cpuOnly;
    if (revision > 0) {
        request.revision = revision;
    }
    if (@available(iOS 16.0, *)) {
        if ([request respondsToSelector:@selector(setAutomaticallyDetectsLanguage:)]) {
            request.automaticallyDetectsLanguage = YES;
        }
    }
    request.recognitionLanguages = @[@"zh-Hans", @"zh-Hant", @"en-US"];

    VNImageRequestHandler *handler = [[VNImageRequestHandler alloc] initWithCGImage:image options:@{}];
    NSError *err = nil;
    BOOL ok = [handler performRequests:@[request] error:&err];
    if (!ok || err) {
        if (outError) *outError = err;
        return nil;
    }
    return request.results ?: @[];
}

- (NSArray<NSDictionary *> *)recognizeTextInImage:(CGImageRef)image
                                      logicalSize:(CGSize)logicalSize
                                         accurate:(BOOL)accurate {
    return [self recognizeTextInImage:image logicalSize:logicalSize accurate:accurate outError:NULL];
}

- (NSArray<NSDictionary *> *)recognizeTextInImage:(CGImageRef)image
                                      logicalSize:(CGSize)logicalSize
                                         accurate:(BOOL)accurate
                                         outError:(NSString *_Nullable *_Nullable)outError {
    if (!image || logicalSize.width <= 0 || logicalSize.height <= 0) {
        if (outError) *outError = @"invalid_image_or_size";
        return @[];
    }

    // Attempt cascade:
    // 1. Hardware-accelerated accurate (or requested mode)
    // 2. CPU-only accurate (bypasses Metal/AGX issues in root daemons)
    // 3. CPU-only Revision 2 accurate
    // 4. CPU-only fast fallback
    NSError *lastErr = nil;
    NSArray<VNRecognizedTextObservation *> *observations = nil;

    observations = [self runRequestOnImage:image accurate:accurate cpuOnly:NO revision:0 error:&lastErr];
    if (!observations || observations.count == 0) {
        NSError *err2 = nil;
        NSArray<VNRecognizedTextObservation *> *obs2 = [self runRequestOnImage:image accurate:accurate cpuOnly:YES revision:0 error:&err2];
        if (obs2.count > 0) {
            observations = obs2;
            lastErr = nil;
        } else if (err2) {
            lastErr = err2;
        }
    }
    if (!observations || observations.count == 0) {
        NSError *err3 = nil;
        NSArray<VNRecognizedTextObservation *> *obs3 = [self runRequestOnImage:image accurate:YES cpuOnly:YES revision:VNRecognizeTextRequestRevision2 error:&err3];
        if (obs3.count > 0) {
            observations = obs3;
            lastErr = nil;
        } else if (err3) {
            lastErr = err3;
        }
    }
    if (!observations || observations.count == 0) {
        NSError *err4 = nil;
        NSArray<VNRecognizedTextObservation *> *obs4 = [self runRequestOnImage:image accurate:NO cpuOnly:YES revision:VNRecognizeTextRequestRevision2 error:&err4];
        if (obs4.count > 0) {
            observations = obs4;
            lastErr = nil;
        } else if (err4) {
            lastErr = err4;
        }
    }

    if ((!observations || observations.count == 0) && lastErr && outError) {
        *outError = [NSString stringWithFormat:@"%@ (code %ld)", lastErr.localizedDescription ?: @"vision_error", (long)lastErr.code];
    }

    NSMutableArray<NSDictionary *> *results = [NSMutableArray array];
    for (VNRecognizedTextObservation *obs in observations) {
        VNRecognizedText *candidate = [[obs topCandidates:1] firstObject];
        if (!candidate || candidate.string.length == 0) continue;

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

    NSMutableArray<NSDictionary *> *indexed = [NSMutableArray arrayWithCapacity:results.count];
    for (NSUInteger i = 0; i < results.count; i++) {
        NSMutableDictionary *item = [results[i] mutableCopy];
        item[@"id"] = @(i + 1);
        [indexed addObject:item];
    }

    return indexed;
}

@end
