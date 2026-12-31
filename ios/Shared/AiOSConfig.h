#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

static NSString *const kAiOSVersion = @"0.5.0";
static uint16_t const kAiOSDefaultPort = 8765;
static NSString *const kAiOSConfigPath = @"/var/mobile/Library/Preferences/com.aios.controller.json";
static NSString *const kAiOSDaemonPidPath = @"/var/mobile/Library/Caches/com.aios.daemon.pid";
static NSString *const kAiOSDaemonLogPath = @"/var/mobile/Library/Caches/com.aios.daemon.log";
static NSString *const kAiOSNotifyEventPath = @"/var/mobile/Library/Caches/com.aios.last_notify.json";
static NSString *const kAiOSNotifyDarwinName = @"com.aios.controller.notify";
static NSString *const kAiOSRemoteConfigDarwinName = @"com.aios.controller.remote_config";

@interface AiOSConfig : NSObject

@property (nonatomic, assign) uint16_t port;
@property (nonatomic, copy, nullable) NSString *pairedToken;
@property (nonatomic, copy, nullable) NSString *pairedClientName;
@property (nonatomic, copy, nullable) NSString *pairingPin;
@property (nonatomic, assign) NSTimeInterval pairingPinExpiresAt;
@property (nonatomic, assign) BOOL guardrailsEnabled;
@property (nonatomic, assign) BOOL emergencyStopped;
@property (nonatomic, assign) BOOL notificationsEnabled;
@property (nonatomic, strong) NSArray<NSString *> *sensitiveApps;
@property (nonatomic, strong) NSArray<NSString *> *highRiskKeywords;

// Bluetooth Remote (merged TrollRemote) preferences
@property (nonatomic, assign) BOOL remoteEnabled;
@property (nonatomic, assign) double remoteEdgeMargin;
@property (nonatomic, assign) double remoteSwipeDuration;
@property (nonatomic, assign) double remoteCommentScrollRatio;

+ (instancetype)sharedConfig;

- (void)reload;
- (BOOL)save;

/// Generates a fresh 6-digit pairing PIN valid for 5 minutes and persists it.
- (NSString *)generatePairingPin;

/// Validates a pairing PIN and, on match, mints a persistent 256-bit hex token.
- (nullable NSString *)exchangePairingPin:(NSString *)pin clientName:(nullable NSString *)clientName;

/// Revokes the paired token so PC clients must re-pair.
- (void)revokePairing;

/// Appends an action summary to the shared ring buffer (in-memory + persisted recent list).
- (void)recordAction:(NSString *)action detail:(NSString *)detail status:(NSString *)status;
- (NSArray<NSDictionary *> *)recentActions;

/// Checks if a bundle ID is classified as sensitive (payment/banking/settings).
- (BOOL)isSensitiveApp:(nullable NSString *)bundleId;

@end

NS_ASSUME_NONNULL_END
