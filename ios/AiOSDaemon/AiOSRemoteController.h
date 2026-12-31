#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface AiOSRemoteController : NSObject

+ (instancetype)sharedController;

/// Starts monitoring configuration and (if remoteEnabled) connects to Chromecast Remote via CoreBluetooth.
- (void)start;

/// Stops Bluetooth listening and periodic reconnect timers.
- (void)stop;

/// Reloads remote preferences from AiOSConfig and applies enable/disable transitions immediately.
- (void)reloadConfig;

/// Forces an immediate scan/reconnect attempt for a paired Chromecast Remote.
- (void)triggerReconnect;

/// Handles a single Chromecast Remote GATT key code from daemon BLE, App fallback BLE, or HTTP test API.
/// Returns a summary dictionary describing the dispatched action.
- (NSDictionary *)handleKeyCode:(uint8_t)keyCode source:(NSString *)source;

/// Updates status reported by the optional AiOS.app BLE fallback bridge (used only if daemon BLE is blocked).
- (void)updateAppFallbackStatus:(BOOL)active connected:(BOOL)connected peripheralName:(nullable NSString *)name statusText:(nullable NSString *)statusText;

/// Clears the in-memory remote trigger log ring buffer.
- (void)clearLogs;

/// Returns full telemetry for AiOS.app Remote Tab and diagnostics API.
- (NSDictionary *)statusDictionary;

@end

NS_ASSUME_NONNULL_END
