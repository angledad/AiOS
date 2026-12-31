#import "AiOSRemoteController.h"
#import "AiOSAccessibilityEngine.h"
#import "AiOSAppControl.h"
#import "AiOSConfig.h"
#import "AiOSHIDInput.h"
#import <CoreBluetooth/CoreBluetooth.h>
#import <CoreGraphics/CoreGraphics.h>
#import <math.h>
#import <notify.h>
#import <objc/message.h>
#import <objc/runtime.h>

static NSString *const kDouyinBundleId = @"com.ss.iphone.ugc.Aweme";
static NSString *const kAiOSAppBundleId = @"com.aios.controller";

static uint8_t const kKeyUp      = 0x03;
static uint8_t const kKeyDown    = 0x04;
static uint8_t const kKeyLeft    = 0x05;
static uint8_t const kKeyRight   = 0x06;
static uint8_t const kKeyOK      = 0x07;
static uint8_t const kKeyMute    = 0x08;
static uint8_t const kKeyBack    = 0x0B;
static uint8_t const kKeyVolUp   = 0x0C;
static uint8_t const kKeyVolDown = 0x0D;
static uint8_t const kKeyYouTube = 0x0E;

@interface AiOSRemoteController () <CBCentralManagerDelegate, CBPeripheralDelegate>
@property (nonatomic, strong) NSLock *stateLock;
@property (nonatomic, strong) dispatch_queue_t bleQueue;
@property (nonatomic, strong) dispatch_queue_t actionQueue;
@property (nonatomic, strong, nullable) CBCentralManager *centralManager;
@property (nonatomic, strong, nullable) CBPeripheral *remotePeripheral;
@property (nonatomic, strong, nullable) dispatch_source_t reconnectTimer;
@property (nonatomic, assign) int configNotifyToken;

// BLE status
@property (nonatomic, assign) BOOL started;
@property (nonatomic, assign) BOOL daemonBleConnected;
@property (nonatomic, assign) BOOL daemonBleBlocked;
@property (nonatomic, assign) NSTimeInterval bleInitTimestamp;
@property (nonatomic, copy) NSString *daemonBleState;
@property (nonatomic, copy) NSString *daemonStatusText;
@property (nonatomic, copy, nullable) NSString *daemonPeripheralName;

// Optional AiOS.app fallback BLE status
@property (nonatomic, assign) BOOL appFallbackActive;
@property (nonatomic, assign) BOOL appFallbackConnected;
@property (nonatomic, copy, nullable) NSString *appFallbackPeripheralName;
@property (nonatomic, copy, nullable) NSString *appFallbackStatusText;

// Foreground + Douyin comment state machine
@property (nonatomic, assign) NSTimeInterval lastKeyTimestamp;
@property (nonatomic, copy, nullable) NSString *lastForegroundBundleId;
@property (nonatomic, assign) NSTimeInterval lastForegroundCheckTs;
@property (nonatomic, assign) BOOL douyinInCommentMode;
@property (nonatomic, assign) NSTimeInterval lastCommentStateSyncTs;
@property (nonatomic, assign) CGFloat cachedDrawerTopY;
@property (nonatomic, assign) CGFloat cachedInputBarTopY;

// Volume mute memory
@property (nonatomic, assign) float volumeBeforeMute;

// Recent remote logs
@property (nonatomic, strong) NSMutableArray<NSDictionary *> *remoteLogs;
@end

@implementation AiOSRemoteController

+ (instancetype)sharedController {
    static AiOSRemoteController *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[self alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _stateLock = [[NSLock alloc] init];
        _bleQueue = dispatch_queue_create("com.aios.remote.ble", DISPATCH_QUEUE_SERIAL);
        dispatch_queue_attr_t actAttr = dispatch_queue_attr_make_with_qos_class(
            DISPATCH_QUEUE_SERIAL_WITH_AUTORELEASE_POOL, QOS_CLASS_USER_INTERACTIVE, 0);
        _actionQueue = dispatch_queue_create("com.aios.remote.actions", actAttr);
        _daemonBleState = @"idle";
        _daemonStatusText = @"初始化中…";
        _remoteLogs = [NSMutableArray array];
        _volumeBeforeMute = 0.30f;
        _cachedDrawerTopY = 330.0;
        _cachedInputBarTopY = 860.0;
        _configNotifyToken = -1;

        [[NSBundle bundleWithPath:@"/System/Library/PrivateFrameworks/MediaExperience.framework"] load];
        [[NSBundle bundleWithPath:@"/System/Library/PrivateFrameworks/Celestial.framework"] load];
    }
    return self;
}

#pragma mark - Lifecycle

- (void)start {
    [self.stateLock lock];
    if (self.started) {
        [self.stateLock unlock];
        return;
    }
    self.started = YES;
    [self.stateLock unlock];

    // Listen for live config changes posted by AiOS.app
    __weak typeof(self) weakSelf = self;
    notify_register_dispatch(kAiOSRemoteConfigDarwinName.UTF8String, &_configNotifyToken, self.bleQueue, ^(int token) {
        (void)token;
        [weakSelf reloadConfig];
    });

    [self reloadConfig];
}

- (void)stop {
    [self.stateLock lock];
    self.started = NO;
    [self.stateLock unlock];

    if (self.configNotifyToken >= 0) {
        notify_cancel(self.configNotifyToken);
        self.configNotifyToken = -1;
    }

    dispatch_async(self.bleQueue, ^{
        [self stopReconnectTimerLocked];
        if (self.remotePeripheral && self.centralManager) {
            [self.centralManager cancelPeripheralConnection:self.remotePeripheral];
        }
        self.remotePeripheral = nil;
        [self updateDaemonConnected:NO name:nil status:@"已停止"];
    });
}

- (void)reloadConfig {
    AiOSConfig *cfg = [AiOSConfig sharedConfig];
    [cfg reload];
    BOOL enabled = cfg.remoteEnabled;

    dispatch_async(self.bleQueue, ^{
        if (!enabled) {
            [self stopReconnectTimerLocked];
            if (self.remotePeripheral && self.centralManager) {
                [self.centralManager cancelPeripheralConnection:self.remotePeripheral];
            }
            self.remotePeripheral = nil;
            [self updateDaemonConnected:NO name:nil status:@"已在设置中关闭蓝牙遥控"];
            return;
        }

        if (!self.centralManager) {
            [self.stateLock lock];
            self.bleInitTimestamp = [[NSDate date] timeIntervalSince1970];
            self.daemonBleBlocked = NO;
            self.daemonBleState = @"initializing";
            self.daemonStatusText = @"正在初始化蓝牙常驻引擎…";
            [self.stateLock unlock];

            self.centralManager = [[CBCentralManager alloc]
                initWithDelegate:self
                           queue:self.bleQueue
                         options:@{ CBCentralManagerOptionShowPowerAlertKey: @NO }];

            // Watchdog: if iOS bluetoothd leaves root daemon stuck in Unknown state > 4s,
            // signal AiOS.app to take over via proven app-level BLE fallback.
            __weak typeof(self) weakSelf = self;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4 * NSEC_PER_SEC)), self.bleQueue, ^{
                __strong typeof(weakSelf) strongSelf = weakSelf;
                if (!strongSelf || !strongSelf.centralManager) return;
                if (strongSelf.centralManager.state == CBManagerStateUnknown) {
                    [strongSelf.stateLock lock];
                    strongSelf.daemonBleBlocked = YES;
                    strongSelf.daemonBleState = @"unknown_timeout";
                    strongSelf.daemonStatusText = @"守护进程蓝牙受限，自动切换 App 保活模式";
                    [strongSelf.stateLock unlock];
                }
            });
        } else if (self.centralManager.state == CBManagerStatePoweredOn) {
            [self startReconnectTimerLocked];
            [self attemptConnectPairedRemote];
        }
    });
}

- (void)triggerReconnect {
    dispatch_async(self.bleQueue, ^{
        AiOSConfig *cfg = [AiOSConfig sharedConfig];
        [cfg reload];
        if (!cfg.remoteEnabled) return;
        if (!self.centralManager) {
            [self reloadConfig];
            return;
        }
        if (self.centralManager.state == CBManagerStatePoweredOn) {
            [self attemptConnectPairedRemote];
        }
    });
}

#pragma mark - BLE Reconnect Timer

- (void)startReconnectTimerLocked {
    if (self.reconnectTimer) return;
    dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, self.bleQueue);
    dispatch_source_set_timer(timer,
                              dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC)),
                              (uint64_t)(4 * NSEC_PER_SEC),
                              (uint64_t)(500 * NSEC_PER_MSEC));
    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(timer, ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        AiOSConfig *cfg = [AiOSConfig sharedConfig];
        if (!cfg.remoteEnabled) return;
        if (strongSelf.daemonBleConnected) return;
        if (strongSelf.centralManager.state == CBManagerStatePoweredOn) {
            [strongSelf attemptConnectPairedRemote];
        }
    });
    self.reconnectTimer = timer;
    dispatch_resume(timer);
}

- (void)stopReconnectTimerLocked {
    if (self.reconnectTimer) {
        dispatch_source_cancel(self.reconnectTimer);
        self.reconnectTimer = nil;
    }
}

#pragma mark - CoreBluetooth (Chromecast Remote 1812 / 2A4D)

- (void)updateDaemonConnected:(BOOL)connected name:(nullable NSString *)name status:(NSString *)status {
    [self.stateLock lock];
    self.daemonBleConnected = connected;
    if (name.length > 0) {
        self.daemonPeripheralName = name;
    } else if (!connected) {
        self.daemonPeripheralName = nil;
    }
    self.daemonStatusText = status ?: @"";
    [self.stateLock unlock];
}

- (NSString *)stringForCBState:(CBManagerState)state {
    switch (state) {
        case CBManagerStatePoweredOn: return @"powered_on";
        case CBManagerStatePoweredOff: return @"powered_off";
        case CBManagerStateUnauthorized: return @"unauthorized";
        case CBManagerStateUnsupported: return @"unsupported";
        case CBManagerStateResetting: return @"resetting";
        case CBManagerStateUnknown:
        default: return @"unknown";
    }
}

- (void)centralManagerDidUpdateState:(CBCentralManager *)central {
    NSString *stateStr = [self stringForCBState:central.state];
    BOOL blocked = (central.state == CBManagerStateUnauthorized || central.state == CBManagerStateUnsupported);

    [self.stateLock lock];
    self.daemonBleState = stateStr;
    self.daemonBleBlocked = blocked;
    [self.stateLock unlock];

    AiOSConfig *cfg = [AiOSConfig sharedConfig];
    [cfg reload];
    if (!cfg.remoteEnabled) return;

    if (central.state == CBManagerStatePoweredOn) {
        [self updateDaemonConnected:NO name:nil status:@"等待谷歌遥控器连接…（拿起按键自动唤醒）"];
        [self startReconnectTimerLocked];
        [self attemptConnectPairedRemote];
    } else if (central.state == CBManagerStatePoweredOff) {
        [self updateDaemonConnected:NO name:nil status:@"手机蓝牙未开启"];
    } else if (blocked) {
        [self updateDaemonConnected:NO name:nil status:@"守护进程蓝牙受限，自动切换 App 保活模式"];
    }
}

- (void)attemptConnectPairedRemote {
    if (!self.centralManager || self.centralManager.state != CBManagerStatePoweredOn) return;

    NSArray<CBUUID *> *uuids = @[
        [CBUUID UUIDWithString:@"1812"],
        [CBUUID UUIDWithString:@"180F"],
        [CBUUID UUIDWithString:@"180A"],
        [CBUUID UUIDWithString:@"FF12"],
    ];
    NSArray<CBPeripheral *> *connected = [self.centralManager retrieveConnectedPeripheralsWithServices:uuids];
    for (CBPeripheral *p in connected) {
        NSString *name = p.name ?: @"";
        if ([name rangeOfString:@"Chromecast" options:NSCaseInsensitiveSearch].location != NSNotFound ||
            [name rangeOfString:@"Remote" options:NSCaseInsensitiveSearch].location != NSNotFound) {
            if (self.remotePeripheral && [self.remotePeripheral.identifier isEqual:p.identifier] &&
                p.state == CBPeripheralStateConnected && self.daemonBleConnected) {
                return;
            }
            self.remotePeripheral = p;
            p.delegate = self;
            [self.centralManager connectPeripheral:p options:nil];
            return;
        }
    }

    if (!self.daemonBleConnected) {
        [self updateDaemonConnected:NO name:nil status:@"等待 Chromecast Remote 连接（请在系统蓝牙配对或按遥控器唤醒）"];
    }
}

- (void)centralManager:(CBCentralManager *)central didConnectPeripheral:(CBPeripheral *)peripheral {
    [self updateDaemonConnected:NO name:peripheral.name status:@"已连上遥控器，正在订阅按键通道…"];
    [peripheral discoverServices:@[[CBUUID UUIDWithString:@"1812"]]];
}

- (void)centralManager:(CBCentralManager *)central didFailToConnectPeripheral:(CBPeripheral *)peripheral error:(NSError *)error {
    (void)error;
    [self updateDaemonConnected:NO name:nil status:@"遥控器连接失败，等待自动重试…"];
}

- (void)centralManager:(CBCentralManager *)central didDisconnectPeripheral:(CBPeripheral *)peripheral error:(NSError *)error {
    (void)error;
    [self updateDaemonConnected:NO name:nil status:@"遥控器已休眠/断开，等待按键自动重连…"];
    AiOSConfig *cfg = [AiOSConfig sharedConfig];
    [cfg reload];
    if (cfg.remoteEnabled && peripheral) {
        [central connectPeripheral:peripheral options:nil];
    }
}

- (void)peripheral:(CBPeripheral *)peripheral didDiscoverServices:(NSError *)error {
    (void)error;
    for (CBService *s in peripheral.services) {
        [peripheral discoverCharacteristics:@[[CBUUID UUIDWithString:@"2A4D"]] forService:s];
    }
}

- (void)peripheral:(CBPeripheral *)peripheral didDiscoverCharacteristicsForService:(CBService *)service error:(NSError *)error {
    (void)error;
    for (CBCharacteristic *c in service.characteristics) {
        if ((c.properties & CBCharacteristicPropertyNotify) || (c.properties & CBCharacteristicPropertyIndicate)) {
            [peripheral setNotifyValue:YES forCharacteristic:c];
            NSString *pName = peripheral.name.length > 0 ? peripheral.name : @"Chromecast Remote";
            [self updateDaemonConnected:YES
                                   name:pName
                                 status:[NSString stringWithFormat:@"运行中 · %@ 已连接（守护进程直连）", pName]];
        }
    }
}

- (void)peripheral:(CBPeripheral *)peripheral didUpdateValueForCharacteristic:(CBCharacteristic *)characteristic error:(NSError *)error {
    (void)peripheral;
    (void)error;
    NSData *d = characteristic.value;
    if (!d || d.length == 0) return;
    uint8_t code = ((const uint8_t *)d.bytes)[0];
    if (code == 0x00) return; // Key release

    dispatch_async(self.actionQueue, ^{
        [self dispatchKeyCodeInternal:code source:@"daemon_ble"];
    });
}

#pragma mark - App Fallback Status

- (void)updateAppFallbackStatus:(BOOL)active
                      connected:(BOOL)connected
                 peripheralName:(nullable NSString *)name
                     statusText:(nullable NSString *)statusText {
    [self.stateLock lock];
    self.appFallbackActive = active;
    self.appFallbackConnected = connected;
    self.appFallbackPeripheralName = name;
    self.appFallbackStatusText = statusText;
    [self.stateLock unlock];
}

#pragma mark - Volume Control

- (nullable id)avSystemController {
    Class cls = objc_getClass("AVSystemController");
    if (!cls) return nil;
    SEL sharedSel = NSSelectorFromString(@"sharedAVSystemController");
    if ([cls respondsToSelector:sharedSel]) {
        return ((id (*)(id, SEL))objc_msgSend)(cls, sharedSel);
    }
    return nil;
}

- (BOOL)getMediaVolume:(float *)outVol {
    id ctrl = [self avSystemController];
    SEL getSel = NSSelectorFromString(@"getVolume:forCategory:");
    if (ctrl && [ctrl respondsToSelector:getSel]) {
        float vol = 0.0f;
        BOOL ok = ((BOOL (*)(id, SEL, float *, NSString *))objc_msgSend)(ctrl, getSel, &vol, @"Audio/Video");
        if (ok) {
            if (outVol) *outVol = vol;
            return YES;
        }
    }
    return NO;
}

- (BOOL)setMediaVolume:(float)targetVol {
    if (targetVol < 0.0f) targetVol = 0.0f;
    if (targetVol > 1.0f) targetVol = 1.0f;
    id ctrl = [self avSystemController];
    SEL setSel = NSSelectorFromString(@"setVolumeTo:forCategory:");
    if (ctrl && [ctrl respondsToSelector:setSel]) {
        return ((BOOL (*)(id, SEL, float, NSString *))objc_msgSend)(ctrl, setSel, targetVol, @"Audio/Video");
    }
    return NO;
}

- (NSString *)adjustVolumeByDelta:(float)delta {
    float cur = 0.0f;
    if ([self getMediaVolume:&cur]) {
        float next = roundf((cur + delta) * 100.0f) / 100.0f;
        if (next < 0.0f) next = 0.0f;
        if (next > 1.0f) next = 1.0f;
        if ([self setMediaVolume:next]) {
            return [NSString stringWithFormat:@"音量 %@ → %d%%", (delta > 0 ? @"+" : @"-"), (int)roundf(next * 100.0f)];
        }
    }
    // Hardware HID fallback guarantees volume always works even under uid 0
    [[AiOSHIDInput sharedInput] pressKey:(delta > 0 ? @"volume_up" : @"volume_down")];
    return (delta > 0) ? @"音量 +（硬件按键）" : @"音量 -（硬件按键）";
}

- (NSString *)toggleMuteVolume {
    float cur = 0.0f;
    if ([self getMediaVolume:&cur]) {
        if (cur > 0.01f) {
            self.volumeBeforeMute = cur;
            [self setMediaVolume:0.0f];
            return @"静音 → 已静音 (0%)";
        } else {
            float restore = (self.volumeBeforeMute > 0.01f) ? self.volumeBeforeMute : 0.30f;
            [self setMediaVolume:restore];
            return [NSString stringWithFormat:@"静音 → 已恢复 (%d%%)", (int)roundf(restore * 100.0f)];
        }
    }
    [[AiOSHIDInput sharedInput] pressKey:@"volume_down"];
    return @"静音 → 音量已调低";
}

#pragma mark - Douyin AX Inspection (Verified on iOS 16.3.1 Douyin)

- (NSDictionary *)inspectDouyinUIState {
    AiOSAccessibilityEngine *ax = [AiOSAccessibilityEngine sharedEngine];
    NSDictionary *tree = [ax captureUITreeWithMaxNodes:150 onlyInteractive:NO queryFilter:nil];
    CGSize logicalSize = [AiOSHIDInput sharedInput].logicalScreenSize;
    CGFloat logW = MAX(1.0, logicalSize.width);
    CGFloat logH = MAX(1.0, logicalSize.height);

    BOOL drawerOpen = NO;
    CGFloat drawerTopY = logH * 0.34;
    CGFloat inputBarTopY = logH * 0.90;
    BOOL foundDrawerTop = NO;
    BOOL foundInputTop = NO;

    BOOL hasCommentBtn = NO;
    CGPoint commentBtnCenter = CGPointMake(logW * 0.933, logH * 0.653);

    BOOL hasSmallCloseBtn = NO;
    CGPoint smallCloseCenter = CGPointZero;
    BOOL hasBackdropCloseBtn = NO;
    CGPoint backdropCloseCenter = CGPointMake(logW * 0.50, logH * 0.15);

    NSArray<NSDictionary *> *elems = [tree[@"elements"] isKindOfClass:[NSArray class]] ? tree[@"elements"] : @[];

    // Pass 1: detect drawer status, header/input bounds, video comment button, and close targets.
    for (NSDictionary *el in elems) {
        NSString *label = [el[@"label"] isKindOfClass:[NSString class]] ? el[@"label"] : @"";
        NSString *hint = [el[@"hint"] isKindOfClass:[NSString class]] ? el[@"hint"] : @"";
        NSString *role = [el[@"role"] isKindOfClass:[NSString class]] ? el[@"role"] : @"";
        NSDictionary *box = el[@"box"];
        NSDictionary *center = el[@"center"];
        CGFloat by = [box[@"y"] doubleValue];
        CGFloat bw = [box[@"w"] doubleValue];
        CGFloat bh = [box[@"h"] doubleValue];
        CGFloat cx = [center[@"x"] doubleValue];
        CGFloat cy = [center[@"y"] doubleValue];

        // Unique Douyin comment-sheet markers confirmed on-device:
        if ([label isEqualToString:@"放大评论区"] || [label isEqualToString:@"缩小评论区"]) {
            drawerOpen = YES;
            CGFloat bottom = by + bh;
            if (!foundDrawerTop || bottom > drawerTopY) {
                drawerTopY = bottom;
                foundDrawerTop = YES;
            }
        }
        if ([hint containsString:@"双击可回复"]) {
            drawerOpen = YES;
        }
        if ([label containsString:@"有爱评论"] || [label containsString:@"善语结善缘"] ||
            [label containsString:@"发条评论"] || [label containsString:@"说点儿好听的"]) {
            drawerOpen = YES;
            if (!foundInputTop || by < inputBarTopY) {
                inputBarTopY = by;
                foundInputTop = YES;
            }
        }
        if (by > logH * 0.80 && ([label isEqualToString:@"图片"] || [label isEqualToString:@"表情"] || [label isEqualToString:@"at"])) {
            if (!foundInputTop || by < inputBarTopY) {
                inputBarTopY = by;
                foundInputTop = YES;
            }
        }

        // Close buttons when comment drawer is open
        if ([role isEqualToString:@"button"] && [label isEqualToString:@"关闭"] && by < logH * 0.45) {
            if (bw <= 80.0 && bh <= 80.0) {
                hasSmallCloseBtn = YES;
                smallCloseCenter = CGPointMake(cx, cy);
                CGFloat bottom = by + bh;
                if (!foundDrawerTop || bottom > drawerTopY) {
                    drawerTopY = bottom;
                    foundDrawerTop = YES;
                }
            } else if (by <= 10.0 && bw >= logW * 0.65) {
                hasBackdropCloseBtn = YES;
                backdropCloseCenter = CGPointMake(cx, cy);
                CGFloat bottom = by + bh;
                if (!foundDrawerTop || bottom > drawerTopY) {
                    drawerTopY = bottom;
                    foundDrawerTop = YES;
                }
            }
        }

        // Right-rail Comment icon on Douyin video screen
        if ([role isEqualToString:@"button"] && [label isEqualToString:@"评论"] && cx > logW * 0.70 && cy > logH * 0.35 && cy < logH * 0.85) {
            hasCommentBtn = YES;
            commentBtnCenter = CGPointMake(cx, cy);
        }
    }

    // Secondary check: if top backdrop "关闭" + bottom input icon both exist, drawer is definitely open.
    if (!drawerOpen && (hasSmallCloseBtn || hasBackdropCloseBtn) && foundInputTop) {
        drawerOpen = YES;
    }

    // Pass 2: collect visible folded-reply buttons inside safe comment viewport
    NSMutableArray<NSDictionary *> *foldedButtons = [NSMutableArray array];
    if (drawerOpen) {
        CGFloat minY = drawerTopY + 4.0;
        CGFloat maxY = inputBarTopY - 4.0;
        for (NSDictionary *el in elems) {
            NSString *label = [el[@"label"] isKindOfClass:[NSString class]] ? el[@"label"] : @"";
            if (label.length == 0) continue;
            if ([label containsString:@"收起"]) continue;

            BOOL isExpandReply = ([label containsString:@"展开"] && ([label containsString:@"回复"] || [label containsString:@"更多"])) ||
                                 ([label containsString:@"查看"] && [label containsString:@"回复"]);
            if (!isExpandReply) continue;

            NSDictionary *box = el[@"box"];
            CGFloat by = [box[@"y"] doubleValue];
            CGFloat bh = [box[@"h"] doubleValue];
            CGFloat bw = [box[@"w"] doubleValue];
            if (bw < 20.0 || bh < 6.0) continue;
            if (by < minY || (by + bh) > maxY) continue;

            [foldedButtons addObject:el];
        }

        // Sort top-to-bottom so OK deterministically opens the topmost visible folded reply first.
        [foldedButtons sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
            double ya = [a[@"center"][@"y"] doubleValue];
            double yb = [b[@"center"][@"y"] doubleValue];
            if (ya < yb) return NSOrderedAscending;
            if (ya > yb) return NSOrderedDescending;
            return NSOrderedSame;
        }];
    }

    BOOL hasClose = hasSmallCloseBtn || hasBackdropCloseBtn;
    CGPoint closePt = hasSmallCloseBtn ? smallCloseCenter : backdropCloseCenter;

    return @{
        @"drawerOpen": @(drawerOpen),
        @"drawerTopY": @(drawerTopY),
        @"inputBarTopY": @(inputBarTopY),
        @"hasCommentBtn": @(hasCommentBtn),
        @"commentBtnX": @(commentBtnCenter.x),
        @"commentBtnY": @(commentBtnCenter.y),
        @"hasCloseBtn": @(hasClose),
        @"closeBtnX": @(closePt.x),
        @"closeBtnY": @(closePt.y),
        @"foldedButtons": foldedButtons,
        @"foregroundApp": tree[@"foregroundApp"] ?: @"",
    };
}

#pragma mark - Key Dispatch & App-Aware Routing

- (NSString *)resolveForegroundBundleIdForceRefresh:(BOOL)forceRefresh {
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (!forceRefresh && self.lastForegroundBundleId.length > 0 && (now - self.lastForegroundCheckTs) < 0.7) {
        return self.lastForegroundBundleId;
    }
    NSString *bid = [[AiOSAccessibilityEngine sharedEngine] currentForegroundBundleId];
    if (bid.length == 0) {
        bid = [[AiOSAppControl sharedControl] foregroundAppBundleId];
    }
    if (bid.length > 0) {
        if (![bid isEqualToString:kDouyinBundleId]) {
            self.douyinInCommentMode = NO;
        }
        self.lastForegroundBundleId = bid;
        self.lastForegroundCheckTs = now;
    }
    return self.lastForegroundBundleId ?: @"";
}

- (NSDictionary *)handleKeyCode:(uint8_t)keyCode source:(NSString *)source {
    __block NSDictionary *result = nil;
    dispatch_sync(self.actionQueue, ^{
        result = [self dispatchKeyCodeInternal:keyCode source:(source ?: @"api")];
    });
    return result ?: @{@"ok": @NO};
}

- (NSDictionary *)dispatchKeyCodeInternal:(uint8_t)code source:(NSString *)source {
    AiOSConfig *cfg = [AiOSConfig sharedConfig];
    [cfg reload];
    if (!cfg.remoteEnabled && ![source isEqualToString:@"api"]) {
        return @{@"ok": @NO, @"ignored": @YES, @"reason": @"remote_disabled"};
    }

    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (now - self.lastKeyTimestamp < 0.10) {
        return @{@"ok": @YES, @"debounced": @YES};
    }
    self.lastKeyTimestamp = now;

    // 1. Global Volume & Mute keys work everywhere (even on lock screen or inside AiOS)
    if (code == kKeyVolUp) {
        NSString *msg = [self adjustVolumeByDelta:0.05f];
        [self appendRemoteLogForKey:code action:msg app:@"全局" commentMode:self.douyinInCommentMode];
        return @{@"ok": @YES, @"action": msg};
    }
    if (code == kKeyVolDown) {
        NSString *msg = [self adjustVolumeByDelta:-0.05f];
        [self appendRemoteLogForKey:code action:msg app:@"全局" commentMode:self.douyinInCommentMode];
        return @{@"ok": @YES, @"action": msg};
    }
    if (code == kKeyMute) {
        NSString *msg = [self toggleMuteVolume];
        [self appendRemoteLogForKey:code action:msg app:@"全局" commentMode:self.douyinInCommentMode];
        return @{@"ok": @YES, @"action": msg};
    }

    // 2. Safety check: ignore touch injection when screen is locked
    if ([[AiOSAppControl sharedControl] isScreenLocked:NULL]) {
        NSString *msg = @"锁屏状态，已忽略触控";
        [self appendRemoteLogForKey:code action:msg app:@"LockScreen" commentMode:NO];
        return @{@"ok": @YES, @"ignored": @YES, @"action": msg};
    }

    // 3. Detect foreground app (always refresh on state-changing keys; short cache on rapid Up/Down)
    BOOL forceFgRefresh = (code == kKeyYouTube || code == kKeyBack || code == kKeyOK);
    NSString *fgApp = [self resolveForegroundBundleIdForceRefresh:forceFgRefresh];

    // Inside AiOS itself: safe diagnostic mode (log raw key without tapping AiOS UI)
    if ([fgApp isEqualToString:kAiOSAppBundleId]) {
        NSString *msg = [NSString stringWithFormat:@"测试收到按键 0x%02X（AiOS 前台防误触）", code];
        [self appendRemoteLogForKey:code action:msg app:@"AiOS" commentMode:NO];
        return @{@"ok": @YES, @"ignored": @YES, @"action": msg};
    }

    // 4. Route by App Profile
    if ([fgApp isEqualToString:kDouyinBundleId]) {
        return [self handleDouyinKeyCode:code config:cfg];
    }
    return [self handleGeneralAppKeyCode:code foregroundApp:fgApp config:cfg];
}

- (NSDictionary *)handleDouyinKeyCode:(uint8_t)code config:(AiOSConfig *)cfg {
    AiOSHIDInput *hid = [AiOSHIDInput sharedInput];
    CGSize sz = hid.logicalScreenSize;
    CGFloat w = sz.width;
    CGFloat h = sz.height;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    NSString *msg = nil;

    // Anti-misclick: Left / Right are strictly disabled in Douyin (both video & comment mode)
    if (code == kKeyLeft || code == kKeyRight) {
        msg = (code == kKeyLeft) ? @"左 ← → 抖音防误触已忽略" : @"右 → → 抖音防误触已忽略";
        [self appendRemoteLogForKey:code action:msg app:@"抖音" commentMode:self.douyinInCommentMode];
        return @{@"ok": @YES, @"ignored": @YES, @"action": msg};
    }

    // YouTube key (0x0E): Toggle Douyin comment drawer (AX-verified)
    if (code == kKeyYouTube) {
        NSDictionary *st = [self inspectDouyinUIState];
        BOOL open = [st[@"drawerOpen"] boolValue];
        self.lastCommentStateSyncTs = now;
        if (open) {
            CGPoint closePt = CGPointMake([st[@"closeBtnX"] doubleValue], [st[@"closeBtnY"] doubleValue]);
            [hid tapAtLogicalPoint:closePt durationMs:50];
            self.douyinInCommentMode = NO;
            msg = @"YouTube → 关闭评论区";
        } else {
            CGPoint commentPt = CGPointMake([st[@"commentBtnX"] doubleValue], [st[@"commentBtnY"] doubleValue]);
            [hid tapAtLogicalPoint:commentPt durationMs:50];
            self.douyinInCommentMode = YES;
            msg = [st[@"hasCommentBtn"] boolValue] ? @"YouTube → 打开评论区（AX定位）" : @"YouTube → 打开评论区（坐标兜底）";
        }
        [self appendRemoteLogForKey:code action:msg app:@"抖音" commentMode:self.douyinInCommentMode];
        return @{@"ok": @YES, @"action": msg, @"commentMode": @(self.douyinInCommentMode)};
    }

    // Back key (0x0B): If comment drawer open -> close comments; else -> double-tap like!
    if (code == kKeyBack) {
        NSDictionary *st = [self inspectDouyinUIState];
        BOOL open = [st[@"drawerOpen"] boolValue];
        self.lastCommentStateSyncTs = now;
        if (open) {
            CGPoint closePt = CGPointMake([st[@"closeBtnX"] doubleValue], [st[@"closeBtnY"] doubleValue]);
            [hid tapAtLogicalPoint:closePt durationMs:50];
            self.douyinInCommentMode = NO;
            msg = @"返回 → 关闭评论区";
        } else {
            self.douyinInCommentMode = NO;
            [hid doubleTapAtLogicalPoint:CGPointMake(w * 0.50, h * 0.48)];
            msg = @"返回 → 双击点赞";
        }
        [self appendRemoteLogForKey:code action:msg app:@"抖音" commentMode:self.douyinInCommentMode];
        return @{@"ok": @YES, @"action": msg, @"commentMode": @(self.douyinInCommentMode)};
    }

    // OK key (0x07): In comment mode -> expand topmost visible folded reply (no-op if none); in video mode -> pause/play
    if (code == kKeyOK) {
        NSDictionary *st = [self inspectDouyinUIState];
        BOOL open = [st[@"drawerOpen"] boolValue];
        self.lastCommentStateSyncTs = now;
        if (open) {
            self.douyinInCommentMode = YES;
            self.cachedDrawerTopY = [st[@"drawerTopY"] doubleValue];
            self.cachedInputBarTopY = [st[@"inputBarTopY"] doubleValue];
            NSArray<NSDictionary *> *folded = st[@"foldedButtons"];
            if (folded.count > 0) {
                NSDictionary *target = folded.firstObject;
                CGPoint pt = CGPointMake([target[@"center"][@"x"] doubleValue],
                                         [target[@"center"][@"y"] doubleValue]);
                [hid tapAtLogicalPoint:pt durationMs:50];
                msg = [NSString stringWithFormat:@"OK → 展开「%@」", target[@"label"] ?: @"回复"];
            } else {
                msg = @"OK → 当前屏无折叠回复（已忽略）";
            }
        } else {
            self.douyinInCommentMode = NO;
            [hid tapAtLogicalPoint:CGPointMake(w * 0.50, h * 0.50) durationMs:50];
            msg = @"OK → 暂停 / 播放";
        }
        [self appendRemoteLogForKey:code action:msg app:@"抖音" commentMode:self.douyinInCommentMode];
        return @{@"ok": @YES, @"action": msg, @"commentMode": @(self.douyinInCommentMode)};
    }

    // Up / Down (0x03 / 0x04): Rapid-path scroll in comments OR switch video
    if (code == kKeyUp || code == kKeyDown) {
        // Re-sync with manual screen gestures if idle > 1.8s since last check
        if (now - self.lastCommentStateSyncTs > 1.8) {
            NSDictionary *st = [self inspectDouyinUIState];
            self.douyinInCommentMode = [st[@"drawerOpen"] boolValue];
            if (self.douyinInCommentMode) {
                self.cachedDrawerTopY = [st[@"drawerTopY"] doubleValue];
                self.cachedInputBarTopY = [st[@"inputBarTopY"] doubleValue];
            }
            self.lastCommentStateSyncTs = now;
        }

        if (self.douyinInCommentMode) {
            CGFloat topSafe = fmax(self.cachedDrawerTopY + 34.0, h * 0.38);
            CGFloat bottomSafe = fmin(self.cachedInputBarTopY - 34.0, h * 0.85);
            if (bottomSafe - topSafe < 140.0) {
                topSafe = h * 0.40;
                bottomSafe = h * 0.82;
            }
            CGFloat span = fmin(bottomSafe - topSafe - 12.0, h * cfg.remoteCommentScrollRatio);
            CGFloat midY = (topSafe + bottomSafe) * 0.5;

            if (code == kKeyDown) {
                CGFloat startY = fmin(bottomSafe, midY + span * 0.5);
                CGFloat endY = fmax(topSafe, midY - span * 0.5);
                [hid swipeFromLogical:CGPointMake(w * 0.50, startY)
                            toLogical:CGPointMake(w * 0.50, endY)
                           durationMs:260
                         stopMomentum:YES];
                msg = @"下 ↓ → 评论区下翻";
            } else {
                // Keep Up-drag start point comfortably below drawer top handle to avoid accidental dismiss
                CGFloat startY = fmax(topSafe + 24.0, midY - span * 0.45);
                CGFloat endY = fmin(bottomSafe, startY + span * 0.90);
                [hid swipeFromLogical:CGPointMake(w * 0.50, startY)
                            toLogical:CGPointMake(w * 0.50, endY)
                           durationMs:260
                         stopMomentum:YES];
                msg = @"上 ↑ → 评论区上翻";
            }
            // Keep cache warm during continuous scrolling
            self.lastCommentStateSyncTs = now;
        } else {
            NSInteger durMs = (NSInteger)llround(cfg.remoteSwipeDuration * 1000.0);
            if (code == kKeyUp) {
                [hid swipeFromLogical:CGPointMake(w * 0.50, h * 0.24)
                            toLogical:CGPointMake(w * 0.50, h * 0.80)
                           durationMs:durMs
                         stopMomentum:NO];
                msg = @"上 ↑ → 抖音上一条";
            } else {
                [hid swipeFromLogical:CGPointMake(w * 0.50, h * 0.78)
                            toLogical:CGPointMake(w * 0.50, h * 0.22)
                           durationMs:durMs
                         stopMomentum:NO];
                msg = @"下 ↓ → 抖音下一条";
            }
            self.lastCommentStateSyncTs = now;
        }

        [self appendRemoteLogForKey:code action:msg app:@"抖音" commentMode:self.douyinInCommentMode];
        return @{@"ok": @YES, @"action": msg, @"commentMode": @(self.douyinInCommentMode)};
    }

    // Any other physical remote button (Netflix, Home, Voice, Input, etc.)
    msg = [NSString stringWithFormat:@"未映射按键 0x%02X", code];
    [self appendRemoteLogForKey:code action:msg app:@"抖音" commentMode:self.douyinInCommentMode];
    return @{@"ok": @YES, @"unmapped": @YES, @"action": msg};
}

- (NSDictionary *)handleGeneralAppKeyCode:(uint8_t)code foregroundApp:(NSString *)fgApp config:(AiOSConfig *)cfg {
    AiOSHIDInput *hid = [AiOSHIDInput sharedInput];
    CGSize sz = hid.logicalScreenSize;
    CGFloat w = sz.width;
    CGFloat h = sz.height;
    NSString *appTag = fgApp.length > 0 ? fgApp : @"通用";
    NSString *msg = nil;

    switch (code) {
        case kKeyLeft:
            [hid tapAtLogicalPoint:CGPointMake(w * cfg.remoteEdgeMargin, h * 0.50) durationMs:45];
            msg = @"左 ← → 小说上一页";
            break;
        case kKeyRight:
            [hid tapAtLogicalPoint:CGPointMake(w * (1.0 - cfg.remoteEdgeMargin), h * 0.50) durationMs:45];
            msg = @"右 → → 小说下一页";
            break;
        case kKeyUp:
            [hid swipeFromLogical:CGPointMake(w * 0.50, h * 0.24)
                        toLogical:CGPointMake(w * 0.50, h * 0.80)
                       durationMs:(NSInteger)llround(cfg.remoteSwipeDuration * 1000.0)
                     stopMomentum:NO];
            msg = @"上 ↑ → 向上滑屏";
            break;
        case kKeyDown:
            [hid swipeFromLogical:CGPointMake(w * 0.50, h * 0.78)
                        toLogical:CGPointMake(w * 0.50, h * 0.22)
                       durationMs:(NSInteger)llround(cfg.remoteSwipeDuration * 1000.0)
                     stopMomentum:NO];
            msg = @"下 ↓ → 向下滑屏";
            break;
        case kKeyOK:
            [hid tapAtLogicalPoint:CGPointMake(w * 0.50, h * 0.50) durationMs:45];
            msg = @"确认 OK → 点中央 / 阅读菜单";
            break;
        case kKeyBack:
        case kKeyYouTube:
            [hid doubleTapAtLogicalPoint:CGPointMake(w * 0.50, h * 0.48)];
            msg = (code == kKeyBack) ? @"返回 → 双击中央" : @"YouTube → 双击中央";
            break;
        default:
            msg = [NSString stringWithFormat:@"未映射按键 0x%02X", code];
            break;
    }

    [self appendRemoteLogForKey:code action:msg app:appTag commentMode:NO];
    return @{@"ok": @YES, @"action": msg, @"foregroundApp": appTag};
}

#pragma mark - Logs & Telemetry

- (void)appendRemoteLogForKey:(uint8_t)code action:(NSString *)action app:(NSString *)app commentMode:(BOOL)commentMode {
    NSDictionary *entry = @{
        @"timestamp": @([[NSDate date] timeIntervalSince1970]),
        @"keyHex": [NSString stringWithFormat:@"0x%02X", code],
        @"action": action ?: @"",
        @"app": app ?: @"",
        @"commentMode": @(commentMode),
    };
    [self.stateLock lock];
    [self.remoteLogs insertObject:entry atIndex:0];
    if (self.remoteLogs.count > 30) {
        [self.remoteLogs removeLastObject];
    }
    [self.stateLock unlock];
}

- (void)clearLogs {
    [self.stateLock lock];
    [self.remoteLogs removeAllObjects];
    [self.stateLock unlock];
}

- (NSDictionary *)statusDictionary {
    AiOSConfig *cfg = [AiOSConfig sharedConfig];
    [cfg reload];

    [self.stateLock lock];
    BOOL dConn = self.daemonBleConnected;
    BOOL dBlocked = self.daemonBleBlocked;
    NSString *dState = [self.daemonBleState copy] ?: @"unknown";
    NSString *dStatus = [self.daemonStatusText copy] ?: @"";
    NSString *dName = [self.daemonPeripheralName copy];
    BOOL aActive = self.appFallbackActive;
    BOOL aConn = self.appFallbackConnected;
    NSString *aName = [self.appFallbackPeripheralName copy];
    NSString *aStatus = [self.appFallbackStatusText copy];
    NSString *fg = [self.lastForegroundBundleId copy] ?: @"";
    BOOL cMode = self.douyinInCommentMode;
    NSArray *logsCopy = [self.remoteLogs copy];
    [self.stateLock unlock];

    NSString *engineMode = @"daemon";
    BOOL connected = dConn;
    NSString *statusText = dStatus;
    NSString *peripheralName = dName ?: @"";

    if (!cfg.remoteEnabled) {
        engineMode = @"disabled";
        connected = NO;
        statusText = @"蓝牙遥控已关闭";
    } else if (dBlocked) {
        engineMode = aActive ? @"app_fallback" : @"app_fallback_needed";
        connected = aConn;
        if (aStatus.length > 0) statusText = aStatus;
        if (aName.length > 0) peripheralName = aName;
    }

    return @{
        @"ok": @YES,
        @"enabled": @(cfg.remoteEnabled),
        @"connected": @(connected),
        @"bleEngineMode": engineMode,
        @"daemonBleState": dState,
        @"daemonBleBlocked": @(dBlocked),
        @"peripheralName": peripheralName,
        @"statusText": statusText,
        @"foregroundApp": fg,
        @"douyinCommentMode": @(cMode),
        @"edgeMargin": @(cfg.remoteEdgeMargin),
        @"swipeDuration": @(cfg.remoteSwipeDuration),
        @"commentScrollRatio": @(cfg.remoteCommentScrollRatio),
        @"logs": logsCopy ?: @[],
    };
}

@end
