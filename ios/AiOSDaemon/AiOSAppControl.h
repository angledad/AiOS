#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface AiOSAppControl : NSObject

+ (instancetype)sharedControl;

/// Lists installed applications (filter: @"user", @"system", or @"all").
- (NSArray<NSDictionary *> *)listAppsWithTypeFilter:(nullable NSString *)typeFilter;

/// Opens an app by exact bundle ID or fuzzy display name. Returns matched bundle ID on success.
- (nullable NSString *)openAppWithBundleId:(nullable NSString *)bundleId
                                      name:(nullable NSString *)displayName
                                     error:(NSError *_Nullable *_Nullable)error;

/// Terminates a running app by bundle ID.
- (BOOL)terminateAppWithBundleId:(NSString *)bundleId;

/// Returns the bundle identifier of the current foreground application, or nil if on Home Screen.
- (nullable NSString *)foregroundAppBundleId;

/// Checks whether the device screen is currently locked.
- (BOOL)isScreenLocked:(nullable BOOL *)outPasscodeEnabled;

/// Clipboard helpers.
- (NSString *)clipboardString;
- (void)setClipboardString:(NSString *)text;

/// Returns rich telemetry about device, display, lock state, foreground app, and daemon status.
- (NSDictionary *)deviceStatusWithStartTime:(NSTimeInterval)daemonStartTime;

/// Sends a lightweight notification signal to the AiOS companion app via shared file + Darwin notify.
- (void)postNotificationTitle:(NSString *)title body:(NSString *)body;

@end

NS_ASSUME_NONNULL_END
