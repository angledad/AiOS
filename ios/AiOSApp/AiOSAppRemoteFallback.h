#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef void (^AiOSRemoteJSONCallback)(NSDictionary *_Nullable json);

/// App-level BLE + silent-audio keep-alive bridge.
/// Remains completely dormant whenever aios-daemon handles BLE natively, and activates
/// automatically ONLY if iOS bluetoothd restricts CoreBluetooth inside the root daemon.
@interface AiOSAppRemoteFallback : NSObject

+ (instancetype)shared;

@property (nonatomic, readonly) BOOL isFallbackActive;
@property (nonatomic, readonly) BOOL isFallbackConnected;

/// Polls aios-daemon /api/v1/remote/status and automatically enables or disables App BLE fallback.
- (void)syncWithDaemonStatus:(nullable AiOSRemoteJSONCallback)completion;

/// Posts JSON to a loopback daemon remote endpoint (e.g., "/api/v1/remote/config").
- (void)postDaemonPath:(NSString *)path
                  json:(nullable NSDictionary *)json
            completion:(nullable AiOSRemoteJSONCallback)completion;

/// Triggers reconnect if fallback mode is active.
- (void)triggerReconnectIfActive;

/// Explicitly stops fallback BLE and silent audio.
- (void)stopFallback;

@end

NS_ASSUME_NONNULL_END
