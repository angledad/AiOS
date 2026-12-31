#import "AiOSHIDInput.h"
#import "AiOSPrivateAPIs.h"
#import <UIKit/UIKit.h>
#import <mach/mach_time.h>

static uint64_t const kAiOSDefaultSenderID = 0x8000000817319371ULL;

// USB HID Usage Pages & Usages
static uint32_t const kHIDPageKeyboard = 0x07;
static uint32_t const kHIDPageConsumer = 0x0C;

@interface AiOSHIDInput ()
@property (nonatomic, strong) dispatch_queue_t hidQueue;
@property (nonatomic, assign) AiOSIOHIDEventSystemClientRef hidClient;
@property (nonatomic, assign) CGSize logicalSize;
@end

@implementation AiOSHIDInput

+ (instancetype)sharedInput {
    static AiOSHIDInput *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[self alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        dispatch_queue_attr_t attr = dispatch_queue_attr_make_with_qos_class(
            DISPATCH_QUEUE_SERIAL_WITH_AUTORELEASE_POOL, QOS_CLASS_USER_INTERACTIVE, 0);
        _hidQueue = dispatch_queue_create("com.aios.controller.hid", attr);

        NSInteger pxW = 0, pxH = 0;
        CGFloat scale = 3.0;
        AiOSGetDisplayMetrics(&pxW, &pxH, &scale);
        _logicalSize = CGSizeMake(pxW / scale, pxH / scale);

        const AiOSPrivateAPI *api = AiOSGetPrivateAPI();
        if (api->IOHIDEventSystemClientCreate) {
            _hidClient = api->IOHIDEventSystemClientCreate(kCFAllocatorDefault);
        }
    }
    return self;
}

- (CGSize)logicalScreenSize {
    return self.logicalSize;
}

- (CGPoint)resolvePointX:(double)x y:(double)y coordSpace:(nullable NSString *)coordSpace {
    if ([coordSpace isEqualToString:@"normalized"]) {
        double nx = fmin(1000.0, fmax(0.0, x)) / 1000.0;
        double ny = fmin(1000.0, fmax(0.0, y)) / 1000.0;
        return CGPointMake(nx * self.logicalSize.width, ny * self.logicalSize.height);
    }
    double lx = fmin(self.logicalSize.width, fmax(0.0, x));
    double ly = fmin(self.logicalSize.height, fmax(0.0, y));
    return CGPointMake(lx, ly);
}

- (void)dispatchEventSync:(AiOSIOHIDEventRef)event {
    const AiOSPrivateAPI *api = AiOSGetPrivateAPI();
    if (!event || !self.hidClient || !api->IOHIDEventSystemClientDispatchEvent) {
        return;
    }
    if (api->IOHIDEventSetSenderID) {
        api->IOHIDEventSetSenderID(event, kAiOSDefaultSenderID);
    }
    api->IOHIDEventSystemClientDispatchEvent(self.hidClient, event);
}

- (void)sendTouchNormalizedX:(double)nx y:(double)ny touching:(BOOL)touching moved:(BOOL)moved {
    const AiOSPrivateAPI *api = AiOSGetPrivateAPI();
    if (!api->IOHIDEventCreateDigitizerEvent || !api->IOHIDEventCreateDigitizerFingerEvent ||
        !api->IOHIDEventAppendEvent || !api->IOHIDEventSetIntegerValue) {
        return;
    }

    uint64_t now = mach_absolute_time();
    uint32_t handMask = moved ? kAiOSHIDDigitizerEventPosition : kAiOSHIDDigitizerEventTouch;
    uint32_t fingerMask = moved
        ? kAiOSHIDDigitizerEventPosition
        : (kAiOSHIDDigitizerEventTouch | kAiOSHIDDigitizerEventRange);

    AiOSIOHIDEventRef hand = api->IOHIDEventCreateDigitizerEvent(
        kCFAllocatorDefault, now,
        kAiOSHIDDigitizerTransducerTypeHand,
        0, 0,
        handMask, 0,
        0, 0, 0, 0, 0,
        false, touching ? true : false,
        kAiOSHIDEventOptionNone);
    if (!hand) return;

    api->IOHIDEventSetIntegerValue(hand, kAiOSHIDEventFieldIsBuiltIn, 1);
    api->IOHIDEventSetIntegerValue(hand, kAiOSHIDEventFieldDigitizerIsDisplayIntegrated, 1);

    AiOSIOHIDEventRef finger = api->IOHIDEventCreateDigitizerFingerEvent(
        kCFAllocatorDefault, now,
        1, 2,
        fingerMask,
        nx, ny, 0.0,
        touching ? 1.0 : 0.0,
        0.0,
        touching ? true : false,
        touching ? true : false,
        kAiOSHIDEventOptionNone);

    if (finger) {
        if (api->IOHIDEventSetFloatValue) {
            api->IOHIDEventSetFloatValue(finger, kAiOSHIDEventFieldDigitizerMajorRadius, 5.0);
            api->IOHIDEventSetFloatValue(finger, kAiOSHIDEventFieldDigitizerMinorRadius, 5.0);
        }
        api->IOHIDEventAppendEvent(hand, finger, 0);
        CFRelease(finger);
    }

    [self dispatchEventSync:hand];
    CFRelease(hand);
}

- (void)sendKeyPage:(uint32_t)page usage:(uint32_t)usage down:(BOOL)down {
    const AiOSPrivateAPI *api = AiOSGetPrivateAPI();
    if (!api->IOHIDEventCreateKeyboardEvent) return;

    AiOSIOHIDEventRef ev = api->IOHIDEventCreateKeyboardEvent(
        kCFAllocatorDefault, mach_absolute_time(),
        page, usage, down ? true : false, kAiOSHIDEventOptionNone);
    if (ev) {
        [self dispatchEventSync:ev];
        CFRelease(ev);
    }
}

- (void)sendComboModifier:(uint32_t)modUsage key:(uint32_t)keyUsage {
    [self sendKeyPage:kHIDPageKeyboard usage:modUsage down:YES];
    usleep(20000);
    [self sendKeyPage:kHIDPageKeyboard usage:keyUsage down:YES];
    usleep(25000);
    [self sendKeyPage:kHIDPageKeyboard usage:keyUsage down:NO];
    usleep(20000);
    [self sendKeyPage:kHIDPageKeyboard usage:modUsage down:NO];
}

- (BOOL)tapAtLogicalPoint:(CGPoint)point durationMs:(NSInteger)durationMs {
    if (!self.hidClient) return NO;
    double nx = fmin(1.0, fmax(0.0, point.x / MAX(1.0, self.logicalSize.width)));
    double ny = fmin(1.0, fmax(0.0, point.y / MAX(1.0, self.logicalSize.height)));
    NSInteger clampedMs = MAX(30, MIN(5000, durationMs));

    dispatch_sync(self.hidQueue, ^{
        [self sendTouchNormalizedX:nx y:ny touching:YES moved:NO];
        usleep((useconds_t)(clampedMs * 1000));
        [self sendTouchNormalizedX:nx y:ny touching:NO moved:NO];
    });
    return YES;
}

- (BOOL)doubleTapAtLogicalPoint:(CGPoint)point {
    if (!self.hidClient) return NO;
    double nx = fmin(1.0, fmax(0.0, point.x / MAX(1.0, self.logicalSize.width)));
    double ny = fmin(1.0, fmax(0.0, point.y / MAX(1.0, self.logicalSize.height)));

    dispatch_sync(self.hidQueue, ^{
        for (int i = 0; i < 2; i++) {
            [self sendTouchNormalizedX:nx y:ny touching:YES moved:NO];
            usleep(35000);
            [self sendTouchNormalizedX:nx y:ny touching:NO moved:NO];
            if (i == 0) usleep(75000);
        }
    });
    return YES;
}

- (BOOL)swipeFromLogical:(CGPoint)fromPoint toLogical:(CGPoint)toPoint durationMs:(NSInteger)durationMs {
    return [self swipeFromLogical:fromPoint toLogical:toPoint durationMs:durationMs stopMomentum:NO];
}

- (BOOL)swipeFromLogical:(CGPoint)fromPoint
               toLogical:(CGPoint)toPoint
              durationMs:(NSInteger)durationMs
            stopMomentum:(BOOL)stopMomentum {
    if (!self.hidClient) return NO;
    double x0 = fmin(1.0, fmax(0.0, fromPoint.x / MAX(1.0, self.logicalSize.width)));
    double y0 = fmin(1.0, fmax(0.0, fromPoint.y / MAX(1.0, self.logicalSize.height)));
    double x1 = fmin(1.0, fmax(0.0, toPoint.x / MAX(1.0, self.logicalSize.width)));
    double y1 = fmin(1.0, fmax(0.0, toPoint.y / MAX(1.0, self.logicalSize.height)));
    NSInteger clampedMs = MAX(80, MIN(4000, durationMs));
    NSInteger steps = MAX(8, clampedMs / 16);
    useconds_t stepUs = (useconds_t)((clampedMs * 1000) / steps);

    dispatch_sync(self.hidQueue, ^{
        [self sendTouchNormalizedX:x0 y:y0 touching:YES moved:NO];
        usleep(12000);
        for (NSInteger i = 1; i <= steps; i++) {
            double t = (double)i / (double)steps;
            // Smooth ease-in-out curve for natural iOS scroll momentum
            double ease = 0.5 - 0.5 * cos(t * M_PI);
            double cx = x0 + (x1 - x0) * ease;
            double cy = y0 + (y1 - y0) * ease;
            [self sendTouchNormalizedX:cx y:cy touching:YES moved:YES];
            usleep(stepUs);
        }
        if (stopMomentum) {
            // Brief settle hold at target prevents ballistic UIScrollView overshoot while reading comments.
            usleep(55000);
        }
        [self sendTouchNormalizedX:x1 y:y1 touching:NO moved:NO];
    });
    return YES;
}

- (BOOL)pressKey:(NSString *)keyName {
    if (!self.hidClient || keyName.length == 0) return NO;
    NSString *k = [keyName lowercaseString];

    __block BOOL handled = YES;
    dispatch_sync(self.hidQueue, ^{
        if ([k isEqualToString:@"home"]) {
            [self sendKeyPage:kHIDPageConsumer usage:0x40 down:YES];
            usleep(60000);
            [self sendKeyPage:kHIDPageConsumer usage:0x40 down:NO];
        } else if ([k isEqualToString:@"lock"] || [k isEqualToString:@"power"]) {
            [self sendKeyPage:kHIDPageConsumer usage:0x30 down:YES];
            usleep(60000);
            [self sendKeyPage:kHIDPageConsumer usage:0x30 down:NO];
        } else if ([k isEqualToString:@"volume_up"]) {
            [self sendKeyPage:kHIDPageConsumer usage:0xE9 down:YES];
            usleep(60000);
            [self sendKeyPage:kHIDPageConsumer usage:0xE9 down:NO];
        } else if ([k isEqualToString:@"volume_down"]) {
            [self sendKeyPage:kHIDPageConsumer usage:0xEA down:YES];
            usleep(60000);
            [self sendKeyPage:kHIDPageConsumer usage:0xEA down:NO];
        } else if ([k isEqualToString:@"enter"] || [k isEqualToString:@"return"]) {
            [self sendKeyPage:kHIDPageKeyboard usage:0x28 down:YES];
            usleep(35000);
            [self sendKeyPage:kHIDPageKeyboard usage:0x28 down:NO];
        } else if ([k isEqualToString:@"backspace"] || [k isEqualToString:@"delete"]) {
            [self sendKeyPage:kHIDPageKeyboard usage:0x2A down:YES];
            usleep(35000);
            [self sendKeyPage:kHIDPageKeyboard usage:0x2A down:NO];
        } else if ([k isEqualToString:@"escape"] || [k isEqualToString:@"esc"]) {
            [self sendKeyPage:kHIDPageKeyboard usage:0x29 down:YES];
            usleep(35000);
            [self sendKeyPage:kHIDPageKeyboard usage:0x29 down:NO];
        } else if ([k isEqualToString:@"tab"]) {
            [self sendKeyPage:kHIDPageKeyboard usage:0x2B down:YES];
            usleep(35000);
            [self sendKeyPage:kHIDPageKeyboard usage:0x2B down:NO];
        } else if ([k isEqualToString:@"space"]) {
            [self sendKeyPage:kHIDPageKeyboard usage:0x2C down:YES];
            usleep(35000);
            [self sendKeyPage:kHIDPageKeyboard usage:0x2C down:NO];
        } else if ([k isEqualToString:@"right"]) {
            [self sendKeyPage:kHIDPageKeyboard usage:0x4F down:YES];
            usleep(35000);
            [self sendKeyPage:kHIDPageKeyboard usage:0x4F down:NO];
        } else if ([k isEqualToString:@"left"]) {
            [self sendKeyPage:kHIDPageKeyboard usage:0x50 down:YES];
            usleep(35000);
            [self sendKeyPage:kHIDPageKeyboard usage:0x50 down:NO];
        } else if ([k isEqualToString:@"down"]) {
            [self sendKeyPage:kHIDPageKeyboard usage:0x51 down:YES];
            usleep(35000);
            [self sendKeyPage:kHIDPageKeyboard usage:0x51 down:NO];
        } else if ([k isEqualToString:@"up"]) {
            [self sendKeyPage:kHIDPageKeyboard usage:0x52 down:YES];
            usleep(35000);
            [self sendKeyPage:kHIDPageKeyboard usage:0x52 down:NO];
        } else if ([k isEqualToString:@"cmd_a"]) {
            [self sendComboModifier:0xE3 key:0x04];
        } else if ([k isEqualToString:@"cmd_c"]) {
            [self sendComboModifier:0xE3 key:0x06];
        } else if ([k isEqualToString:@"cmd_v"]) {
            [self sendComboModifier:0xE3 key:0x19];
        } else if ([k isEqualToString:@"cmd_x"]) {
            [self sendComboModifier:0xE3 key:0x1B];
        } else if ([k isEqualToString:@"app_switcher"]) {
            // Double-tap Home button usage triggers App Switcher cleanly on iOS 16.
            [self sendKeyPage:kHIDPageConsumer usage:0x40 down:YES];
            usleep(45000);
            [self sendKeyPage:kHIDPageConsumer usage:0x40 down:NO];
            usleep(90000);
            [self sendKeyPage:kHIDPageConsumer usage:0x40 down:YES];
            usleep(45000);
            [self sendKeyPage:kHIDPageConsumer usage:0x40 down:NO];
        } else {
            handled = NO;
        }
    });
    return handled;
}

- (BOOL)typeText:(NSString *)text submit:(BOOL)submit clearFirst:(BOOL)clearFirst {
    if (!self.hidClient || !text) return NO;

    UIPasteboard *pb = [UIPasteboard generalPasteboard];
    NSString *previousText = pb.string ? [pb.string copy] : nil;

    dispatch_sync(self.hidQueue, ^{
        if (clearFirst) {
            [self sendComboModifier:0xE3 key:0x04]; // Cmd+A
            usleep(40000);
            [self sendKeyPage:kHIDPageKeyboard usage:0x2A down:YES]; // Backspace
            usleep(30000);
            [self sendKeyPage:kHIDPageKeyboard usage:0x2A down:NO];
            usleep(40000);
        }

        pb.string = text;
        usleep(45000);
        [self sendComboModifier:0xE3 key:0x19]; // Cmd+V

        if (submit) {
            usleep(70000);
            [self sendKeyPage:kHIDPageKeyboard usage:0x28 down:YES];
            usleep(35000);
            [self sendKeyPage:kHIDPageKeyboard usage:0x28 down:NO];
        }
    });

    if (previousText) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(300 * NSEC_PER_MSEC)),
                       dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            UIPasteboard *laterPb = [UIPasteboard generalPasteboard];
            if ([laterPb.string isEqualToString:text]) {
                laterPb.string = previousText;
            }
        });
    }
    return YES;
}

- (BOOL)wakeDisplay {
    return [self pressKey:@"home"];
}

@end
