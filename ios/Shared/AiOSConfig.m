#import "AiOSConfig.h"
#import <Security/Security.h>
#import <sys/stat.h>

static NSString *const kAiOSActionsPath = @"/var/mobile/Library/Caches/com.aios.actions.json";
static NSUInteger const kAiOSMaxActions = 100;

@interface AiOSConfig ()
@property (nonatomic, strong) NSLock *lock;
@property (nonatomic, strong) NSMutableArray<NSDictionary *> *actionsBuffer;
@end

@implementation AiOSConfig

+ (instancetype)sharedConfig {
    static AiOSConfig *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[self alloc] init];
    });
    return instance;
}

+ (NSArray<NSString *> *)defaultSensitiveApps {
    return @[
        @"com.alipay.iphoneclient",
        @"com.apple.Passbook",
        @"com.icbc.iphoneclient",
        @"com.ccb.ccbHome",
        @"com.boc.BOCMBCI",
        @"com.abchina.ebank",
        @"com.cmbchina.MPB",
        @"com.unionpay.chsp",
    ];
}

+ (NSArray<NSString *> *)defaultHighRiskKeywords {
    return @[
        @"确认支付", @"立即支付", @"付款", @"转账", @"确认转账",
        @"删除", @"彻底删除", @"清空", @"卸载", @"注销",
        @"Confirm Payment", @"Pay Now", @"Transfer", @"Delete", @"Erase"
    ];
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _lock = [[NSLock alloc] init];
        _actionsBuffer = [NSMutableArray array];
        _port = kAiOSDefaultPort;
        _guardrailsEnabled = YES;
        _emergencyStopped = NO;
        _notificationsEnabled = YES;
        _sensitiveApps = [AiOSConfig defaultSensitiveApps];
        _highRiskKeywords = [AiOSConfig defaultHighRiskKeywords];
        _remoteEnabled = YES;
        _remoteEdgeMargin = 0.12;
        _remoteSwipeDuration = 0.16;
        _remoteCommentScrollRatio = 0.36;
        [self reload];
        [self loadActionsLocked];
    }
    return self;
}

- (void)ensureParentDirectoriesForPath:(NSString *)path {
    NSString *dir = [path stringByDeletingLastPathComponent];
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:dir]) {
        [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    }
}

- (void)relaxPermissionsForPath:(NSString *)path {
    // Allow both mobile (uid 501 UI app) and root (uid 0 daemon) to read/write config.
    chmod(path.UTF8String, 0666);
}

- (void)reload {
    [self.lock lock];
    @try {
        NSData *data = [NSData dataWithContentsOfFile:kAiOSConfigPath];
        if (!data) {
            return;
        }
        NSDictionary *dict = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if (![dict isKindOfClass:[NSDictionary class]]) {
            return;
        }
        if ([dict[@"port"] isKindOfClass:[NSNumber class]]) {
            NSInteger p = [dict[@"port"] integerValue];
            if (p >= 1024 && p <= 65535) {
                _port = (uint16_t)p;
            }
        }
        _pairedToken = [dict[@"pairedToken"] isKindOfClass:[NSString class]] ? dict[@"pairedToken"] : nil;
        _pairedClientName = [dict[@"pairedClientName"] isKindOfClass:[NSString class]] ? dict[@"pairedClientName"] : nil;
        _pairingPin = [dict[@"pairingPin"] isKindOfClass:[NSString class]] ? dict[@"pairingPin"] : nil;
        if ([dict[@"pairingPinExpiresAt"] isKindOfClass:[NSNumber class]]) {
            _pairingPinExpiresAt = [dict[@"pairingPinExpiresAt"] doubleValue];
        } else {
            _pairingPinExpiresAt = 0;
        }
        if ([dict[@"guardrailsEnabled"] isKindOfClass:[NSNumber class]]) {
            _guardrailsEnabled = [dict[@"guardrailsEnabled"] boolValue];
        }
        if ([dict[@"emergencyStopped"] isKindOfClass:[NSNumber class]]) {
            _emergencyStopped = [dict[@"emergencyStopped"] boolValue];
        }
        if ([dict[@"notificationsEnabled"] isKindOfClass:[NSNumber class]]) {
            _notificationsEnabled = [dict[@"notificationsEnabled"] boolValue];
        }
        if ([dict[@"sensitiveApps"] isKindOfClass:[NSArray class]]) {
            _sensitiveApps = dict[@"sensitiveApps"];
        }
        if ([dict[@"highRiskKeywords"] isKindOfClass:[NSArray class]]) {
            _highRiskKeywords = dict[@"highRiskKeywords"];
        }
        if ([dict[@"remoteEnabled"] isKindOfClass:[NSNumber class]]) {
            _remoteEnabled = [dict[@"remoteEnabled"] boolValue];
        }
        if ([dict[@"remoteEdgeMargin"] isKindOfClass:[NSNumber class]]) {
            double v = [dict[@"remoteEdgeMargin"] doubleValue];
            if (v >= 0.05 && v <= 0.30) _remoteEdgeMargin = v;
        }
        if ([dict[@"remoteSwipeDuration"] isKindOfClass:[NSNumber class]]) {
            double v = [dict[@"remoteSwipeDuration"] doubleValue];
            if (v >= 0.08 && v <= 0.35) _remoteSwipeDuration = v;
        }
        if ([dict[@"remoteCommentScrollRatio"] isKindOfClass:[NSNumber class]]) {
            double v = [dict[@"remoteCommentScrollRatio"] doubleValue];
            if (v >= 0.20 && v <= 0.50) _remoteCommentScrollRatio = v;
        }
    } @finally {
        [self.lock unlock];
    }
}

- (BOOL)saveLocked {
    NSMutableDictionary *dict = [NSMutableDictionary dictionary];
    dict[@"port"] = @(self.port);
    if (self.pairedToken.length > 0) {
        dict[@"pairedToken"] = self.pairedToken;
    }
    if (self.pairedClientName.length > 0) {
        dict[@"pairedClientName"] = self.pairedClientName;
    }
    if (self.pairingPin.length > 0) {
        dict[@"pairingPin"] = self.pairingPin;
        dict[@"pairingPinExpiresAt"] = @(self.pairingPinExpiresAt);
    }
    dict[@"guardrailsEnabled"] = @(self.guardrailsEnabled);
    dict[@"emergencyStopped"] = @(self.emergencyStopped);
    dict[@"notificationsEnabled"] = @(self.notificationsEnabled);
    dict[@"sensitiveApps"] = self.sensitiveApps ?: [AiOSConfig defaultSensitiveApps];
    dict[@"highRiskKeywords"] = self.highRiskKeywords ?: [AiOSConfig defaultHighRiskKeywords];
    dict[@"remoteEnabled"] = @(self.remoteEnabled);
    dict[@"remoteEdgeMargin"] = @(self.remoteEdgeMargin);
    dict[@"remoteSwipeDuration"] = @(self.remoteSwipeDuration);
    dict[@"remoteCommentScrollRatio"] = @(self.remoteCommentScrollRatio);

    NSError *err = nil;
    NSData *json = [NSJSONSerialization dataWithJSONObject:dict options:NSJSONWritingPrettyPrinted error:&err];
    if (!json || err) {
        return NO;
    }
    [self ensureParentDirectoriesForPath:kAiOSConfigPath];
    BOOL ok = [json writeToFile:kAiOSConfigPath atomically:YES];
    if (ok) {
        [self relaxPermissionsForPath:kAiOSConfigPath];
    }
    return ok;
}

- (BOOL)save {
    [self.lock lock];
    BOOL ok = NO;
    @try {
        ok = [self saveLocked];
    } @finally {
        [self.lock unlock];
    }
    return ok;
}

- (NSString *)generateRandomHexToken:(NSUInteger)byteLength {
    NSMutableData *buf = [NSMutableData dataWithLength:byteLength];
    int status = SecRandomCopyBytes(kSecRandomDefault, byteLength, buf.mutableBytes);
    if (status != errSecSuccess) {
        uint8_t *bytes = buf.mutableBytes;
        for (NSUInteger i = 0; i < byteLength; i++) {
            bytes[i] = (uint8_t)arc4random_uniform(256);
        }
    }
    const uint8_t *bytes = buf.bytes;
    NSMutableString *hex = [NSMutableString stringWithCapacity:byteLength * 2];
    for (NSUInteger i = 0; i < byteLength; i++) {
        [hex appendFormat:@"%02x", bytes[i]];
    }
    return [hex copy];
}

- (NSString *)generatePairingPin {
    [self.lock lock];
    NSString *pin = nil;
    @try {
        uint32_t value = arc4random_uniform(900000) + 100000;
        pin = [NSString stringWithFormat:@"%06u", value];
        self.pairingPin = pin;
        self.pairingPinExpiresAt = [[NSDate date] timeIntervalSince1970] + 300.0;
        [self saveLocked];
    } @finally {
        [self.lock unlock];
    }
    return pin;
}

- (nullable NSString *)exchangePairingPin:(NSString *)pin clientName:(nullable NSString *)clientName {
    [self reload];
    [self.lock lock];
    NSString *token = nil;
    @try {
        NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
        if (self.pairingPin.length == 6 &&
            now <= self.pairingPinExpiresAt &&
            [self.pairingPin isEqualToString:pin]) {
            token = [self generateRandomHexToken:32];
            self.pairedToken = token;
            self.pairedClientName = clientName.length > 0 ? clientName : @"Antigravity PC";
            self.pairingPin = nil;
            self.pairingPinExpiresAt = 0;
            self.emergencyStopped = NO;
            [self saveLocked];
        }
    } @finally {
        [self.lock unlock];
    }
    return token;
}

- (void)revokePairing {
    [self.lock lock];
    @try {
        self.pairedToken = nil;
        self.pairedClientName = nil;
        self.pairingPin = nil;
        self.pairingPinExpiresAt = 0;
        [self saveLocked];
    } @finally {
        [self.lock unlock];
    }
}

- (void)loadActionsLocked {
    NSData *data = [NSData dataWithContentsOfFile:kAiOSActionsPath];
    if (!data) return;
    NSArray *arr = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if ([arr isKindOfClass:[NSArray class]]) {
        [self.actionsBuffer removeAllObjects];
        [self.actionsBuffer addObjectsFromArray:arr];
    }
}

- (void)recordAction:(NSString *)action detail:(NSString *)detail status:(NSString *)status {
    [self.lock lock];
    @try {
        NSDictionary *entry = @{
            @"timestamp": @([[NSDate date] timeIntervalSince1970]),
            @"action": action ?: @"",
            @"detail": detail ?: @"",
            @"status": status ?: @"ok",
        };
        [self.actionsBuffer insertObject:entry atIndex:0];
        while (self.actionsBuffer.count > kAiOSMaxActions) {
            [self.actionsBuffer removeLastObject];
        }
        NSData *json = [NSJSONSerialization dataWithJSONObject:self.actionsBuffer options:0 error:nil];
        if (json) {
            [self ensureParentDirectoriesForPath:kAiOSActionsPath];
            [json writeToFile:kAiOSActionsPath atomically:YES];
            [self relaxPermissionsForPath:kAiOSActionsPath];
        }
    } @finally {
        [self.lock unlock];
    }
}

- (NSArray<NSDictionary *> *)recentActions {
    [self.lock lock];
    NSArray *copy = nil;
    @try {
        [self loadActionsLocked];
        copy = [self.actionsBuffer copy];
    } @finally {
        [self.lock unlock];
    }
    return copy ?: @[];
}

- (BOOL)isSensitiveApp:(nullable NSString *)bundleId {
    if (bundleId.length == 0) return NO;
    [self.lock lock];
    BOOL match = [self.sensitiveApps containsObject:bundleId];
    [self.lock unlock];
    return match;
}

@end
