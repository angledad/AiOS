#import "AiOSFlowRunner.h"
#import "AiOSAccessibilityEngine.h"
#import "AiOSAppControl.h"
#import "AiOSConfig.h"
#import "AiOSHIDInput.h"
#import "AiOSScreenCapture.h"
#import "AiOSVisionOCR.h"
#import <unistd.h>

@implementation AiOSFlowRunner

+ (instancetype)sharedRunner {
    static AiOSFlowRunner *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[self alloc] init];
    });
    return instance;
}

- (nullable NSDictionary *)pollAxForQuery:(NSString *)query
                                     role:(nullable NSString *)role
                                matchMode:(nullable NSString *)matchMode
                                    index:(NSInteger)index
                                     maxY:(double)maxY
                                timeoutMs:(NSInteger)timeoutMs
                                   pollMs:(NSInteger)pollMs {
    AiOSAccessibilityEngine *ax = [AiOSAccessibilityEngine sharedEngine];
    NSTimeInterval deadline = [[NSDate date] timeIntervalSince1970] + (MAX(100, MIN(15000, timeoutMs)) / 1000.0);
    useconds_t sleepUs = (useconds_t)(MAX(50, MIN(500, pollMs)) * 1000);

    while (YES) {
        AiOSConfig *cfg = [AiOSConfig sharedConfig];
        [cfg reload];
        if (cfg.emergencyStopped) return nil;

        NSDictionary *found = [ax findElementMatchingQuery:query
                                                      role:role
                                                 matchMode:matchMode
                                                     index:index
                                                      maxY:maxY
                                                   outElem:NULL];
        if (found) return found;

        if ([[NSDate date] timeIntervalSince1970] >= deadline) {
            return nil;
        }
        usleep(sleepUs);
    }
}

- (NSDictionary *)runSteps:(NSArray<NSDictionary *> *)steps
           returnFinalTree:(BOOL)returnFinalTree
                stopOnError:(BOOL)stopOnError {
    NSTimeInterval flowStart = [[NSDate date] timeIntervalSince1970];
    AiOSConfig *cfg = [AiOSConfig sharedConfig];
    AiOSAppControl *appCtrl = [AiOSAppControl sharedControl];
    AiOSHIDInput *hid = [AiOSHIDInput sharedInput];
    AiOSAccessibilityEngine *ax = [AiOSAccessibilityEngine sharedEngine];

    // Pre-check lock state so UI flows never tap blindly on the Lock Screen.
    if ([appCtrl isScreenLocked:NULL]) {
        [hid wakeDisplay];
        return @{
            @"ok": @NO,
            @"error": @"screen_locked",
            @"message": @"iPhone screen is currently locked. Woke display; please unlock via Face ID / passcode first.",
            @"completedSteps": @(0),
            @"totalSteps": @(steps.count),
            @"results": @[],
        };
    }

    NSMutableArray<NSDictionary *> *results = [NSMutableArray arrayWithCapacity:steps.count];
    BOOL allOk = YES;
    NSString *abortError = nil;

    for (NSUInteger i = 0; i < steps.count; i++) {
        // Re-check emergency stop before EVERY step for instant kill-switch response.
        [cfg reload];
        if (cfg.emergencyStopped) {
            allOk = NO;
            abortError = @"emergency_stopped";
            [results addObject:@{
                @"index": @(i),
                @"op": steps[i][@"op"] ?: @"",
                @"ok": @NO,
                @"error": @"emergency_stopped",
            }];
            break;
        }

        NSDictionary *step = steps[i];
        if (![step isKindOfClass:[NSDictionary class]]) continue;

        NSString *op = [step[@"op"] isKindOfClass:[NSString class]] ? [step[@"op"] lowercaseString] : @"";
        NSTimeInterval stepStart = [[NSDate date] timeIntervalSince1970];
        BOOL stepOk = NO;
        NSMutableDictionary *stepOut = [NSMutableDictionary dictionaryWithDictionary:@{
            @"index": @(i),
            @"op": op,
        }];

        if ([op isEqualToString:@"open_app"]) {
            NSError *err = nil;
            NSString *bid = [appCtrl openAppWithBundleId:step[@"bundleId"] name:step[@"name"] error:&err];
            stepOk = (bid.length > 0);
            if (bid) stepOut[@"bundleId"] = bid;
            if (err) stepOut[@"error"] = err.localizedDescription;
        } else if ([op isEqualToString:@"open_url"]) {
            NSError *err = nil;
            NSString *url = [step[@"url"] isKindOfClass:[NSString class]] ? step[@"url"] : @"";
            stepOk = [appCtrl openURLString:url error:&err];
            stepOut[@"url"] = url;
            if (err) stepOut[@"error"] = err.localizedDescription;
        } else if ([op isEqualToString:@"sleep"]) {
            NSInteger ms = MAX(10, MIN(10000, [step[@"ms"] integerValue]));
            usleep((useconds_t)(ms * 1000));
            stepOk = YES;
            stepOut[@"ms"] = @(ms);
        } else if ([op isEqualToString:@"wait_ax"] || [op isEqualToString:@"assert_ax"]) {
            NSString *q = [step[@"query"] isKindOfClass:[NSString class]] ? step[@"query"] : @"";
            NSString *role = [step[@"role"] isKindOfClass:[NSString class]] ? step[@"role"] : nil;
            NSString *mm = [step[@"matchMode"] isKindOfClass:[NSString class]] ? step[@"matchMode"] : @"contains";
            NSInteger idx = step[@"index"] ? [step[@"index"] integerValue] : 0;
            double maxY = step[@"maxY"] ? [step[@"maxY"] doubleValue] : 0;
            NSInteger timeoutMs = step[@"timeoutMs"] ? [step[@"timeoutMs"] integerValue] : 4000;
            NSInteger pollMs = step[@"pollMs"] ? [step[@"pollMs"] integerValue] : 80;

            NSDictionary *found = [self pollAxForQuery:q role:role matchMode:mm index:idx maxY:maxY timeoutMs:timeoutMs pollMs:pollMs];
            stepOk = (found != nil);
            if (found) {
                stepOut[@"matched"] = found;
            } else {
                stepOut[@"error"] = [NSString stringWithFormat:@"Element not found within %ldms: %@", (long)timeoutMs, q];
            }
        } else if ([op isEqualToString:@"wait_tap_ax"]) {
            NSString *q = [step[@"query"] isKindOfClass:[NSString class]] ? step[@"query"] : @"";
            NSString *role = [step[@"role"] isKindOfClass:[NSString class]] ? step[@"role"] : nil;
            NSString *mm = [step[@"matchMode"] isKindOfClass:[NSString class]] ? step[@"matchMode"] : @"contains";
            NSInteger idx = step[@"index"] ? [step[@"index"] integerValue] : 0;
            double maxY = step[@"maxY"] ? [step[@"maxY"] doubleValue] : 0;
            NSInteger timeoutMs = step[@"timeoutMs"] ? [step[@"timeoutMs"] integerValue] : 4500;
            NSInteger pollMs = step[@"pollMs"] ? [step[@"pollMs"] integerValue] : 80;
            BOOL useHid = step[@"useHid"] ? [step[@"useHid"] boolValue] : NO;

            NSDictionary *found = [self pollAxForQuery:q role:role matchMode:mm index:idx maxY:maxY timeoutMs:timeoutMs pollMs:pollMs];
            if (found) {
                NSDictionary *actRes = [ax performAction:@"press"
                                                   onRef:found[@"ref"]
                                                 orQuery:nil
                                                    text:nil
                                                  submit:NO
                                                  useHid:useHid];
                stepOk = [actRes[@"ok"] boolValue];
                stepOut[@"matched"] = found;
                if (actRes[@"method"]) stepOut[@"method"] = actRes[@"method"];
            } else {
                stepOk = NO;
                stepOut[@"error"] = [NSString stringWithFormat:@"Element not found within %ldms: %@", (long)timeoutMs, q];
            }
        } else if ([op isEqualToString:@"tap"]) {
            double x = [step[@"x"] doubleValue];
            double y = [step[@"y"] doubleValue];
            NSString *cs = [step[@"coordSpace"] isKindOfClass:[NSString class]] ? step[@"coordSpace"] : @"logical";
            NSInteger dur = step[@"durationMs"] ? [step[@"durationMs"] integerValue] : 55;
            CGPoint pt = [hid resolvePointX:x y:y coordSpace:cs];
            stepOk = [hid tapAtLogicalPoint:pt durationMs:dur];
            stepOut[@"x"] = @(pt.x);
            stepOut[@"y"] = @(pt.y);
        } else if ([op isEqualToString:@"tap_text"]) {
            NSString *q = [step[@"query"] isKindOfClass:[NSString class]] ? step[@"query"] : @"";
            NSString *mm = [step[@"matchMode"] isKindOfClass:[NSString class]] ? step[@"matchMode"] : @"contains";
            NSInteger timeoutMs = step[@"timeoutMs"] ? [step[@"timeoutMs"] integerValue] : 3000;
            NSTimeInterval deadline = [[NSDate date] timeIntervalSince1970] + (MAX(100, MIN(12000, timeoutMs)) / 1000.0);
            NSString *qLower = [q lowercaseString];
            NSDictionary *chosen = nil;

            while (YES) {
                CGImageRef img = [[AiOSScreenCapture sharedCapture] copyScreenCGImage];
                if (img) {
                    NSArray<NSDictionary *> *items = [[AiOSVisionOCR sharedOCR] recognizeTextInImage:img
                                                                                         logicalSize:hid.logicalScreenSize
                                                                                            accurate:YES];
                    CGImageRelease(img);
                    for (NSDictionary *it in items) {
                        NSString *t = [it[@"text"] lowercaseString] ?: @"";
                        BOOL hit = [mm isEqualToString:@"exact"] ? [t isEqualToString:qLower] : [t containsString:qLower];
                        if (hit) { chosen = it; break; }
                    }
                }
                if (chosen || [[NSDate date] timeIntervalSince1970] >= deadline) break;
                usleep(200000);
            }

            if (chosen) {
                CGPoint pt = CGPointMake([chosen[@"center"][@"x"] doubleValue], [chosen[@"center"][@"y"] doubleValue]);
                stepOk = [hid tapAtLogicalPoint:pt durationMs:55];
                stepOut[@"matched"] = chosen;
            } else {
                stepOk = NO;
                stepOut[@"error"] = [NSString stringWithFormat:@"OCR text not found: %@", q];
            }
        } else if ([op isEqualToString:@"swipe"]) {
            NSString *dir = [step[@"direction"] isKindOfClass:[NSString class]] ? [step[@"direction"] lowercaseString] : nil;
            NSString *cs = [step[@"coordSpace"] isKindOfClass:[NSString class]] ? step[@"coordSpace"] : @"normalized";
            double fx = [step[@"fromX"] doubleValue], fy = [step[@"fromY"] doubleValue];
            double tx = [step[@"toX"] doubleValue], ty = [step[@"toY"] doubleValue];
            if (dir) {
                cs = @"normalized";
                if ([dir isEqualToString:@"up"]) { fx = 500; fy = 760; tx = 500; ty = 240; }
                else if ([dir isEqualToString:@"down"]) { fx = 500; fy = 240; tx = 500; ty = 760; }
                else if ([dir isEqualToString:@"left"]) { fx = 820; fy = 500; tx = 180; ty = 500; }
                else if ([dir isEqualToString:@"right"]) { fx = 180; fy = 500; tx = 820; ty = 500; }
            }
            NSInteger dur = step[@"durationMs"] ? [step[@"durationMs"] integerValue] : 300;
            stepOk = [hid swipeFromLogical:[hid resolvePointX:fx y:fy coordSpace:cs]
                                 toLogical:[hid resolvePointX:tx y:ty coordSpace:cs]
                                durationMs:dur];
        } else if ([op isEqualToString:@"type"]) {
            NSString *text = [step[@"text"] isKindOfClass:[NSString class]] ? step[@"text"] : @"";
            BOOL submit = [step[@"submit"] boolValue];
            BOOL clearFirst = [step[@"clearFirst"] boolValue];
            stepOk = [hid typeText:text submit:submit clearFirst:clearFirst];
            stepOut[@"length"] = @(text.length);
        } else if ([op isEqualToString:@"key"]) {
            NSString *key = [step[@"key"] isKindOfClass:[NSString class]] ? step[@"key"] : @"";
            stepOk = [hid pressKey:key];
            stepOut[@"key"] = key;
        } else if ([op isEqualToString:@"ui_tree"]) {
            NSUInteger maxNodes = step[@"maxNodes"] ? (NSUInteger)[step[@"maxNodes"] integerValue] : 80;
            BOOL onlyInteractive = [step[@"onlyInteractive"] boolValue];
            NSDictionary *tree = [ax captureUITreeWithMaxNodes:maxNodes onlyInteractive:onlyInteractive queryFilter:step[@"query"]];
            stepOk = [tree[@"ok"] boolValue];
            stepOut[@"tree"] = tree;
        } else {
            stepOk = NO;
            stepOut[@"error"] = [NSString stringWithFormat:@"Unknown flow op: %@", op];
        }

        stepOut[@"ok"] = @(stepOk);
        stepOut[@"elapsedMs"] = @(round(([[NSDate date] timeIntervalSince1970] - stepStart) * 1000.0));
        [results addObject:stepOut];

        if (!stepOk) {
            allOk = NO;
            abortError = stepOut[@"error"] ?: @"step_failed";
            if (stopOnError) break;
        }

        // Optional post-step settle delay if explicitly requested (defaults to 0ms for max speed).
        if (step[@"delayAfterMs"]) {
            NSInteger d = MAX(0, MIN(5000, [step[@"delayAfterMs"] integerValue]));
            if (d > 0) usleep((useconds_t)(d * 1000));
        }
    }

    NSTimeInterval totalMs = round(([[NSDate date] timeIntervalSince1970] - flowStart) * 1000.0);
    NSMutableDictionary *response = [NSMutableDictionary dictionaryWithDictionary:@{
        @"ok": @(allOk),
        @"elapsedMs": @(totalMs),
        @"completedSteps": @(results.count),
        @"totalSteps": @(steps.count),
        @"results": results,
    }];
    if (abortError) {
        response[@"error"] = abortError;
    }
    if (returnFinalTree) {
        response[@"finalTree"] = [ax captureUITreeWithMaxNodes:80 onlyInteractive:NO queryFilter:nil];
    }
    return response;
}

@end
