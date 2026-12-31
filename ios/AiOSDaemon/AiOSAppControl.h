#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface AiOSAppControl : NSObject

+ (instancetype)sharedControl;

/// Starts FrontBoardServices FBSDisplayLayoutMonitor for real-time foreground app tracking on iOS 16.
- (void)startLayoutMonitor;

/// Lists installed applications (filter: @"user", @"system", or @"all").
- (NSArray<NSDictionary *> *)listAppsWithTypeFilter:(nullable NSString *)typeFilter;

/// Opens an app by exact bundle ID or fuzzy display name. Returns matched bundle ID on success.
- (nullable NSString *)openAppWithBundleId:(nullable NSString *)bundleId
                                      name:(nullable NSString *)displayName
                                     error:(NSError *_Nullable *_Nullable)error;

/// Terminates a running app by bundle ID.
- (BOOL)terminateAppWithBundleId:(NSString *)bundleId;

/// Opens any URL or URL scheme (including shortcuts:// and apple-magnifier://) via LaunchServices.
- (BOOL)openURLString:(NSString *)urlString error:(NSError *_Nullable *_Nullable)error;

/// Triggers an Apple Shortcut by name with optional text input.
- (BOOL)runShortcutNamed:(NSString *)name input:(nullable NSString *)input error:(NSError *_Nullable *_Nullable)error;

/// Triggers TrollStore native install/upgrade sheet via apple-magnifier://install?url=...
- (BOOL)triggerTrollStoreInstallFromURL:(NSString *)packageURL error:(NSError *_Nullable *_Nullable)error;

/// Enumerates running Darwin processes via sysctl.
- (NSArray<NSDictionary *> *)listProcessesWithFilter:(nullable NSString *)filter limit:(NSUInteger)limit;

/// Schedules a clean in-place restart of aios-daemon (resolves updated AiOS.app bundle path after upgrade).
- (BOOL)scheduleDaemonRestart;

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
