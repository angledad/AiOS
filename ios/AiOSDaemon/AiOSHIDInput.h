#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface AiOSHIDInput : NSObject

+ (instancetype)sharedInput;

@property (nonatomic, readonly) CGSize logicalScreenSize;

/// Converts logical or normalized (0..1000) coordinates to logical points.
- (CGPoint)resolvePointX:(double)x y:(double)y coordSpace:(nullable NSString *)coordSpace;

/// Injects a single tap or long press at the given logical coordinate.
- (BOOL)tapAtLogicalPoint:(CGPoint)point durationMs:(NSInteger)durationMs;

/// Injects a natural double-tap at the given logical coordinate (e.g. Douyin like).
- (BOOL)doubleTapAtLogicalPoint:(CGPoint)point;

/// Injects a smooth interpolated swipe gesture between two logical coordinates.
- (BOOL)swipeFromLogical:(CGPoint)fromPoint toLogical:(CGPoint)toPoint durationMs:(NSInteger)durationMs;

/// Injects a swipe gesture with optional end-of-drag settle pause to prevent scroll momentum overshoot.
- (BOOL)swipeFromLogical:(CGPoint)fromPoint
               toLogical:(CGPoint)toPoint
              durationMs:(NSInteger)durationMs
            stopMomentum:(BOOL)stopMomentum;

/// Injects a named hardware or keyboard key (home, lock, volume_up, volume_down, enter, backspace, escape, tab, space, up, down, left, right, cmd_a, cmd_c, cmd_v, cmd_x).
- (BOOL)pressKey:(NSString *)keyName;

/// Types UTF-8 / Chinese text via system pasteboard + HID Cmd+V paste, optionally clearing first or pressing Enter.
- (BOOL)typeText:(NSString *)text submit:(BOOL)submit clearFirst:(BOOL)clearFirst;

/// Wakes the display with a short wake pulse.
- (BOOL)wakeDisplay;

@end

NS_ASSUME_NONNULL_END
