#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef void (^AiOSRemoteJSONCallback)(NSDictionary *_Nullable json);

/// Proven App-level CoreBluetooth + silent mixWithOthers audio keep-alive bridge.
/// Owns the Chromecast Remote 1812 / 2A4D subscription reliably in iOS 16 background
/// and forwards key codes over loopback (<1ms) to aios-daemon's AXRuntime Douyin engine.
@interface AiOSAppRemoteFallback : NSObject

+ (instancetype)shared;

@property (nonatomic, readonly) BOOL isFallbackActive;
@property (nonatomic, readonly) BOOL isFallbackConnected;
@property (nonatomic, readonly, copy) NSString *localStatusText;
@property (nonatomic, readonly, copy) NSString *localPeripheralName;
@property (nonatomic, copy, nullable) void (^onLocalStateChanged)(void);

/// Starts or stops App BLE + silent keep-alive according to AiOSConfig.remoteEnabled.
- (void)applyConfigEnabled:(BOOL)enabled;

/// Fetches logs/scene status from aios-daemon and ensures App BLE matches enabled state.
- (void)syncWithDaemonStatus:(nullable AiOSRemoteJSONCallback)completion;

/// Posts JSON to a loopback daemon remote endpoint (e.g., "/api/v1/remote/config").
- (void)postDaemonPath:(NSString *)path
                  json:(nullable NSDictionary *)json
            completion:(nullable AiOSRemoteJSONCallback)completion;

/// Forces a clean disconnect + reconnect + GATT 2A4D resubscription.
- (void)triggerReconnectIfActive;

/// Stops BLE listening and silent audio keep-alive.
- (void)stopFallback;

@end

NS_ASSUME_NONNULL_END
