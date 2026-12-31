#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface AiOSAccessibilityEngine : NSObject

+ (instancetype)sharedEngine;

/// Enables iOS accessibility/automation IPC (invisible to user) and loads AXRuntime.framework.
- (BOOL)ensureInitialized;

/// Dynamically enables or disables iOS Accessibility/Automation IPC flags (e.g., turn off before gaming/banking).
- (NSDictionary *)setAccessibilityEnabled:(BOOL)enabled;

/// Returns current AXRuntime initialization & system flag status.
- (NSDictionary *)accessibilityStatus;

/// Returns the foreground application's bundle identifier via AXRuntime (or nil if unavailable).
- (nullable NSString *)currentForegroundBundleId;

/// Finds matching elements in the current foreground app UI tree without mutating refs.
- (nullable NSDictionary *)findElementMatchingQuery:(NSString *)query
                                               role:(nullable NSString *)role
                                          matchMode:(nullable NSString *)matchMode
                                              index:(NSInteger)index
                                               maxY:(double)maxY
                                            outElem:(id _Nullable *_Nullable)outElem;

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
                        submit:(BOOL)submit
                        useHid:(BOOL)useHid;

@end

NS_ASSUME_NONNULL_END
