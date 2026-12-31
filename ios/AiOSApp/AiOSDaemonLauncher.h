#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface AiOSDaemonLauncher : NSObject

+ (instancetype)sharedLauncher;

/// Returns YES if aios-daemon is currently listening on localhost.
- (BOOL)isDaemonRunning;

/// Starts aios-daemon detached as a background system daemon.
- (BOOL)startDaemonWithError:(NSError *_Nullable *_Nullable)error;

/// Checks if running daemon matches current kAiOSVersion; if outdated, stops and restarts automatically.
- (BOOL)ensureLatestDaemonRunningWithError:(NSError *_Nullable *_Nullable)error;

/// Cleanly terminates the running aios-daemon process.
- (BOOL)stopDaemon;

/// Returns the device's current Wi-Fi IPv4 address (en0), or nil if unavailable.
- (nullable NSString *)wifiIPAddress;

@end

NS_ASSUME_NONNULL_END
