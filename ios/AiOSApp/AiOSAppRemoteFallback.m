#import "AiOSAppRemoteFallback.h"
#import "AiOSConfig.h"
#import <AVFoundation/AVFoundation.h>
#import <CoreBluetooth/CoreBluetooth.h>

@interface AiOSAppRemoteFallback () <CBCentralManagerDelegate, CBPeripheralDelegate>
@property (nonatomic, readwrite) BOOL isFallbackActive;
@property (nonatomic, readwrite) BOOL isFallbackConnected;
@property (nonatomic, readwrite, copy) NSString *localStatusText;
@property (nonatomic, readwrite, copy) NSString *localPeripheralName;
@property (nonatomic, strong, nullable) CBCentralManager *centralManager;
@property (nonatomic, strong, nullable) CBPeripheral *remotePeripheral;
@property (nonatomic, strong, nullable) AVAudioPlayer *silentPlayer;
@property (nonatomic, strong, nullable) NSTimer *reconnectTimer;
@property (nonatomic, strong) NSURLSession *session;
@end

@implementation AiOSAppRemoteFallback

+ (instancetype)shared {
    static AiOSAppRemoteFallback *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[self alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        cfg.timeoutIntervalForRequest = 3.0;
        cfg.timeoutIntervalForResource = 5.0;
        cfg.waitsForConnectivity = NO;
        _session = [NSURLSession sessionWithConfiguration:cfg];
        _localStatusText = @"正在初始化蓝牙遥控…";
        _localPeripheralName = @"";

        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(handleAudioInterruption:)
                                                     name:AVAudioSessionInterruptionNotification
                                                   object:nil];
    }
    return self;
}

- (NSURL *)daemonURLForPath:(NSString *)path {
    AiOSConfig *cfg = [AiOSConfig sharedConfig];
    NSString *urlStr = [NSString stringWithFormat:@"http://127.0.0.1:%u%@", cfg.port ?: kAiOSDefaultPort, path];
    return [NSURL URLWithString:urlStr];
}

#pragma mark - Public Control

- (void)applyConfigEnabled:(BOOL)enabled {
    if (enabled) {
        [self startFallbackIfNeeded];
    } else {
        [self stopFallback];
    }
}

- (void)syncWithDaemonStatus:(nullable AiOSRemoteJSONCallback)completion {
    AiOSConfig *cfg = [AiOSConfig sharedConfig];
    [cfg reload];
    [self applyConfigEnabled:cfg.remoteEnabled];

    // Push latest BLE state to daemon so remote/status API always stays in sync
    if (self.isFallbackActive) {
        [self pushStatusToDaemon];
    }

    NSURL *url = [self daemonURLForPath:@"/api/v1/remote/status"];
    NSURLSessionDataTask *task = [self.session dataTaskWithURL:url completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        (void)resp;
        NSDictionary *json = nil;
        if (data && !err) {
            id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            if ([obj isKindOfClass:[NSDictionary class]]) {
                json = obj;
            }
        }
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(json);
            });
        }
    }];
    [task resume];
}

- (void)postDaemonPath:(NSString *)path
                  json:(nullable NSDictionary *)json
            completion:(nullable AiOSRemoteJSONCallback)completion {
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[self daemonURLForPath:path]];
    req.HTTPMethod = @"POST";
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    if (json) {
        req.HTTPBody = [NSJSONSerialization dataWithJSONObject:json options:0 error:nil];
    }
    NSURLSessionDataTask *task = [self.session dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        (void)resp;
        NSDictionary *res = nil;
        if (data && !err) {
            id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            if ([obj isKindOfClass:[NSDictionary class]]) {
                res = obj;
            }
        }
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(res);
            });
        }
    }];
    [task resume];
}

- (void)pushStatusToDaemon {
    NSMutableDictionary *payload = [@{
        @"active": @(self.isFallbackActive),
        @"connected": @(self.isFallbackConnected),
        @"statusText": self.localStatusText ?: @"",
    } mutableCopy];
    if (self.localPeripheralName.length > 0) {
        payload[@"peripheralName"] = self.localPeripheralName;
    }
    [self postDaemonPath:@"/api/v1/remote/app-state" json:payload completion:nil];
}

- (void)updateStateConnected:(BOOL)connected name:(nullable NSString *)name status:(NSString *)status {
    self.isFallbackConnected = connected;
    if (name.length > 0) {
        self.localPeripheralName = name;
    } else if (!connected) {
        self.localPeripheralName = @"";
    }
    self.localStatusText = status ?: @"";
    [self pushStatusToDaemon];
    if (self.onLocalStateChanged) {
        dispatch_async(dispatch_get_main_queue(), self.onLocalStateChanged);
    }
}

#pragma mark - BLE + Silent Audio Keep-Alive (Proven TrollRemote Engine)

- (void)startFallbackIfNeeded {
    if (self.isFallbackActive) {
        if (!self.silentPlayer || !self.silentPlayer.isPlaying) {
            [self startSilentKeepAlive];
        }
        if (!self.isFallbackConnected && self.centralManager.state == CBManagerStatePoweredOn) {
            [self connectPairedChromecastRemote];
        }
        return;
    }

    self.isFallbackActive = YES;
    [self startSilentKeepAlive];
    [self updateStateConnected:NO name:nil status:@"正在连接谷歌遥控器…"];

    if (!self.centralManager) {
        self.centralManager = [[CBCentralManager alloc] initWithDelegate:self queue:dispatch_get_main_queue()];
    } else if (self.centralManager.state == CBManagerStatePoweredOn) {
        [self connectPairedChromecastRemote];
    } else {
        [self updateStateConnected:NO name:nil status:@"请先打开手机蓝牙"];
    }

    [self.reconnectTimer invalidate];
    self.reconnectTimer = [NSTimer scheduledTimerWithTimeInterval:4.0
                                                           target:self
                                                         selector:@selector(reconnectTimerFired)
                                                         userInfo:nil
                                                          repeats:YES];
}

- (void)stopFallback {
    if (!self.isFallbackActive && !self.silentPlayer) return;
    self.isFallbackActive = NO;
    self.isFallbackConnected = NO;

    [self.reconnectTimer invalidate];
    self.reconnectTimer = nil;

    if (self.remotePeripheral && self.centralManager) {
        [self.centralManager cancelPeripheralConnection:self.remotePeripheral];
    }
    self.remotePeripheral = nil;

    [self stopSilentKeepAlive];
    [self updateStateConnected:NO name:nil status:@"蓝牙遥控已关闭（省电模式）"];
}

- (void)triggerReconnectIfActive {
    if (!self.isFallbackActive) return;
    if (self.remotePeripheral && self.centralManager) {
        [self.centralManager cancelPeripheralConnection:self.remotePeripheral];
        self.remotePeripheral = nil;
    }
    self.isFallbackConnected = NO;
    [self updateStateConnected:NO name:nil status:@"正在重新扫描并订阅谷歌遥控器…"];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(300 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
        if (self.isFallbackActive && self.centralManager.state == CBManagerStatePoweredOn) {
            [self connectPairedChromecastRemote];
        }
    });
}

- (void)reconnectTimerFired {
    if (!self.isFallbackActive) return;
    if (!self.silentPlayer || !self.silentPlayer.isPlaying) {
        [self startSilentKeepAlive];
    }
    if (!self.isFallbackConnected && self.centralManager.state == CBManagerStatePoweredOn) {
        [self connectPairedChromecastRemote];
    }
}

- (void)startSilentKeepAlive {
    NSError *err = nil;
    AVAudioSession *session = [AVAudioSession sharedInstance];
    [session setCategory:AVAudioSessionCategoryPlayback
             withOptions:AVAudioSessionCategoryOptionMixWithOthers
                   error:&err];
    [session setActive:YES error:&err];

    if (!self.silentPlayer) {
        NSData *wav = [self makeSilentWavWithDuration:2.0 sampleRate:8000];
        AVAudioPlayer *player = [[AVAudioPlayer alloc] initWithData:wav error:&err];
        if (!player || err) return;
        player.numberOfLoops = -1;
        player.volume = 0.0f;
        [player prepareToPlay];
        self.silentPlayer = player;
    }
    if (!self.silentPlayer.isPlaying) {
        [self.silentPlayer play];
    }
}

- (void)stopSilentKeepAlive {
    [self.silentPlayer stop];
    self.silentPlayer = nil;
    [[AVAudioSession sharedInstance] setActive:NO
                                   withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation
                                         error:nil];
}

- (void)handleAudioInterruption:(NSNotification *)note {
    if (!self.isFallbackActive) return;
    NSUInteger type = [note.userInfo[AVAudioSessionInterruptionTypeKey] unsignedIntegerValue];
    if (type == AVAudioSessionInterruptionTypeEnded) {
        [self startSilentKeepAlive];
    }
}

- (NSData *)makeSilentWavWithDuration:(double)durationSec sampleRate:(uint32_t)sampleRate {
    uint16_t numChannels = 1;
    uint16_t bitsPerSample = 16;
    uint32_t numSamples = (uint32_t)(durationSec * (double)sampleRate);
    uint32_t dataSize = numSamples * numChannels * (bitsPerSample / 8);
    uint32_t chunkSize = 36 + dataSize;
    uint32_t subchunk1Size = 16;
    uint16_t audioFormat = 1;
    uint32_t byteRate = sampleRate * numChannels * (bitsPerSample / 8);
    uint16_t blockAlign = numChannels * (bitsPerSample / 8);

    NSMutableData *data = [NSMutableData dataWithCapacity:44 + dataSize];
    [data appendBytes:"RIFF" length:4];
    [data appendBytes:&chunkSize length:4];
    [data appendBytes:"WAVE" length:4];
    [data appendBytes:"fmt " length:4];
    [data appendBytes:&subchunk1Size length:4];
    [data appendBytes:&audioFormat length:2];
    [data appendBytes:&numChannels length:2];
    [data appendBytes:&sampleRate length:4];
    [data appendBytes:&byteRate length:4];
    [data appendBytes:&blockAlign length:2];
    [data appendBytes:&bitsPerSample length:2];
    [data appendBytes:"data" length:4];
    [data appendBytes:&dataSize length:4];
    [data increaseLengthBy:dataSize];
    return data;
}

#pragma mark - CoreBluetooth Delegate

- (void)centralManagerDidUpdateState:(CBCentralManager *)central {
    if (!self.isFallbackActive) return;
    if (central.state == CBManagerStatePoweredOn) {
        [self connectPairedChromecastRemote];
    } else {
        [self updateStateConnected:NO name:nil status:@"请先打开手机蓝牙"];
    }
}

- (void)connectPairedChromecastRemote {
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
            self.remotePeripheral = p;
            p.delegate = self;
            [self.centralManager connectPeripheral:p options:nil];
            return;
        }
    }
    [self updateStateConnected:NO name:nil status:@"未检测到已连接的 Chromecast Remote（请在系统蓝牙里先连接或按遥控器唤醒）"];
}

- (void)centralManager:(CBCentralManager *)central didConnectPeripheral:(CBPeripheral *)peripheral {
    [self updateStateConnected:NO name:peripheral.name status:@"已连上遥控器，正在订阅按键通道…"];
    [peripheral discoverServices:@[[CBUUID UUIDWithString:@"1812"]]];
}

- (void)centralManager:(CBCentralManager *)central didDisconnectPeripheral:(CBPeripheral *)peripheral error:(NSError *)error {
    (void)error;
    if (!self.isFallbackActive) return;
    [self updateStateConnected:NO name:nil status:@"遥控器已断开，等待自动重连…"];
    [central connectPeripheral:peripheral options:nil];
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
            [self updateStateConnected:YES
                                  name:pName
                                status:[NSString stringWithFormat:@"运行中 · %@ 已连接，可直接切去抖音或小说（请勿划掉 AiOS 后台）", pName]];
        }
    }
}

- (void)peripheral:(CBPeripheral *)peripheral didUpdateValueForCharacteristic:(CBCharacteristic *)characteristic error:(NSError *)error {
    (void)peripheral;
    (void)error;
    if (!self.isFallbackActive) return;
    NSData *d = characteristic.value;
    if (!d || d.length == 0) return;
    uint8_t code = ((const uint8_t *)d.bytes)[0];
    if (code == 0x00) return; // Key release

    [self postDaemonPath:@"/api/v1/remote/key"
                    json:@{ @"keyCode": @(code), @"source": @"app_ble" }
              completion:nil];
}

@end
