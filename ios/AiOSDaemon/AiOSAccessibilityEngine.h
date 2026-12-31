#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface AiOSAccessibilityEngine : NSObject

+ (instancetype)sharedEngine;

/// Enables iOS accessibility/automation IPC (invisible to user) and loads AXRuntime.framework.
- (BOOL)ensureInitialized;

/// Returns the foreground application's bundle identifier via AXRuntime (or nil if unavailable).
- (nullable NSString *)currentForegroundBundleId;

/// Captures a structured semantic UI element snapshot from the foreground application via AXRuntime.
/// Assigns short handles ("e1", "e2", ...) cached for subsequent axAction calls.
- (NSDictionary *)captureUITreeWithMaxNodes:(NSUInteger)maxNodes
                            onlyInteractive:(BOOL)onlyInteractive
                                 queryFilter:(nullable NSString *)queryFilter;

/// Returns the accessibility element at a given logical screen coordinate.
- (NSDictionary *)elementAtLogicalPoint:(CGPoint)point;

/// Performs a semantic action ("press", "long_press", "type", "focus", "scroll_to_visible", "increment", "decrement")
/// on a cached element ref ("e5") or by matching label/identifier.
- (NSDictionary *)performAction:(NSString *)action
                          onRef:(nullable NSString *)ref
                       orQuery:(nullable NSString *)query
                          text:(nullable NSString *)text
                        submit:(BOOL)submit;

@end

NS_ASSUME_NONNULL_END
