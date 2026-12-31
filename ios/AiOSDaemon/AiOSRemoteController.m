#import "AiOSRemoteController.h"
#import "AiOSAccessibilityEngine.h"
#import "AiOSAppControl.h"
#import "AiOSConfig.h"
#import "AiOSHIDInput.h"
#import <CoreGraphics/CoreGraphics.h>
#import <math.h>
#import <objc/message.h>
#import <objc/runtime.h>

static NSString *const kDouyinBundleId = @"com.ss.iphone.ugc.Aweme";
static NSString *const kHongguoBundleId = @"com.phoenix.video";
static NSString *const kAiOSAppBundleId = @"com.aios.controller";

static uint8_t const kKeyUp      = 0x03;
static uint8_t const kKeyDown    = 0x04;
static uint8_t const kKeyLeft    = 0x05;
static uint8_t const kKeyRight   = 0x06;
static uint8_t const kKeyOK      = 0x07;
static uint8_t const kKeyMute    = 0x08;
static uint8_t const kKeyAux     = 0x0A;
static uint8_t const kKeyBack    = 0x0B;
static uint8_t const kKeyVolUp   = 0x0C;
static uint8_t const kKeyVolDown = 0x0D;
static uint8_t const kKeyYouTube = 0x0E;

@interface AiOSRemoteController ()
@property (nonatomic, strong) NSLock *stateLock;
@property (nonatomic, strong) dispatch_queue_t actionQueue;

// BLE status reported by AiOS.app's proven CoreBluetooth + silent-audio keep-alive bridge
@property (nonatomic, assign) BOOL appBleActive;
@property (nonatomic, assign) BOOL appBleConnected;
@property (nonatomic, copy, nullable) NSString *appBlePeripheralName;
@property (nonatomic, copy, nullable) NSString *appBleStatusText;

// Foreground + Douyin / Hongguo state machine
@property (nonatomic, assign) NSTimeInterval lastKeyTimestamp;
@property (nonatomic, copy, nullable) NSString *lastForegroundBundleId;
@property (nonatomic, assign) NSTimeInterval lastForegroundCheckTs;
@property (nonatomic, assign) BOOL douyinInCommentMode;
@property (nonatomic, assign) BOOL hongguoInSeriesMode;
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
        dispatch_queue_attr_t actAttr = dispatch_queue_attr_make_with_qos_class(
            DISPATCH_QUEUE_SERIAL_WITH_AUTORELEASE_POOL, QOS_CLASS_USER_INTERACTIVE, 0);
        _actionQueue = dispatch_queue_create("com.aios.remote.actions", actAttr);
        _appBleStatusText = @"请打开一次 AiOS 激活蓝牙遥控监听";
        _remoteLogs = [NSMutableArray array];
        _volumeBeforeMute = 0.30f;
        _cachedDrawerTopY = 330.0;
        _cachedInputBarTopY = 860.0;

        [[NSBundle bundleWithPath:@"/System/Library/PrivateFrameworks/MediaExperience.framework"] load];
        [[NSBundle bundleWithPath:@"/System/Library/PrivateFrameworks/Celestial.framework"] load];
    }
    return self;
}

#pragma mark - Lifecycle

- (void)start {
    // BLE ownership lives in AiOS.app (CoreBluetooth + mixWithOthers silent keep-alive)
    // to satisfy iOS 16 bluetoothd background HOGP delivery requirements without silent drops.
    // Daemon handles all AXRuntime Douyin comment logic, HID touch injection, and volume control.
}

- (void)stop {
}

- (void)reloadConfig {
    [[AiOSConfig sharedConfig] reload];
}

- (void)triggerReconnect {
    // Reconnect is executed directly in AiOS.app's AiOSAppRemoteFallback BLE owner.
}

#pragma mark - App BLE Status Sync

- (void)updateAppFallbackStatus:(BOOL)active
                      connected:(BOOL)connected
                 peripheralName:(nullable NSString *)name
                     statusText:(nullable NSString *)statusText {
    [self.stateLock lock];
    self.appBleActive = active;
    self.appBleConnected = connected;
    self.appBlePeripheralName = name;
    self.appBleStatusText = statusText;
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

    BOOL hasNavBackBtn = NO;
    CGPoint navBackCenter = CGPointZero;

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

        if ([role isEqualToString:@"button"] && [label isEqualToString:@"评论"] && cx > logW * 0.70 && cy > logH * 0.35 && cy < logH * 0.85) {
            hasCommentBtn = YES;
            commentBtnCenter = CGPointMake(cx, cy);
        }

        // Top-left navigation back button on secondary pages (e.g., author profile, topic, photo detail)
        if (!hasNavBackBtn && [role isEqualToString:@"button"] && cx < logW * 0.25 && cy < logH * 0.16 &&
            ([label isEqualToString:@"返回"] || [label containsString:@"返回"] || [label isEqualToString:@"关闭"])) {
            hasNavBackBtn = YES;
            navBackCenter = CGPointMake(cx, cy);
        }
    }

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
        @"hasNavBackBtn": @(hasNavBackBtn),
        @"navBackX": @(navBackCenter.x),
        @"navBackY": @(navBackCenter.y),
        @"elementCount": @(elems.count),
        @"foldedButtons": foldedButtons,
        @"foregroundApp": tree[@"foregroundApp"] ?: @"",
    };
}

#pragma mark - Key Dispatch & App-Aware Routing

- (NSString *)resolveForegroundBundleIdForceRefresh:(BOOL)forceRefresh {
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    // Never serve a stale AiOS foreground cache so switching from AiOS -> Douyin responds on the very first press.
    BOOL canUseCache = !forceRefresh &&
                       self.lastForegroundBundleId.length > 0 &&
                       ![self.lastForegroundBundleId isEqualToString:kAiOSAppBundleId] &&
                       (now - self.lastForegroundCheckTs) < 0.40;
    if (canUseCache) {
        return self.lastForegroundBundleId;
    }

    NSString *bid = [[AiOSAccessibilityEngine sharedEngine] currentForegroundBundleId];
    if (bid.length == 0) {
        bid = [[AiOSAppControl sharedControl] foregroundAppBundleId];
    }
    if (bid.length > 0) {
        if (![bid isEqualToString:kDouyinBundleId] && ![bid isEqualToString:kHongguoBundleId]) {
            self.douyinInCommentMode = NO;
            self.hongguoInSeriesMode = NO;
        } else if (self.lastForegroundBundleId.length > 0 && ![bid isEqualToString:self.lastForegroundBundleId]) {
            self.douyinInCommentMode = NO;
            self.hongguoInSeriesMode = NO;
            self.lastCommentStateSyncTs = 0;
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

    // 1. Global Volume & Mute keys work everywhere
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

    // 2. Ignore touch injection while screen is locked
    if ([[AiOSAppControl sharedControl] isScreenLocked:NULL]) {
        NSString *msg = @"锁屏状态，已忽略触控";
        [self appendRemoteLogForKey:code action:msg app:@"LockScreen" commentMode:NO];
        return @{@"ok": @YES, @"ignored": @YES, @"action": msg};
    }

    // 3. Detect foreground app
    BOOL forceFgRefresh = (code == kKeyYouTube || code == kKeyBack || code == kKeyAux || code == kKeyOK);
    NSString *fgApp = [self resolveForegroundBundleIdForceRefresh:forceFgRefresh];

    // Inside AiOS itself: safe diagnostic mode
    if ([fgApp isEqualToString:kAiOSAppBundleId]) {
        NSString *msg = [NSString stringWithFormat:@"测试收到按键 0x%02X（AiOS 前台防误触）", code];
        [self appendRemoteLogForKey:code action:msg app:@"AiOS" commentMode:NO];
        return @{@"ok": @YES, @"ignored": @YES, @"action": msg};
    }

    // 4. Route by App Profile
    if ([fgApp isEqualToString:kDouyinBundleId]) {
        return [self handleDouyinKeyCode:code config:cfg];
    }
    if ([fgApp isEqualToString:kHongguoBundleId]) {
        return [self handleHongguoKeyCode:code config:cfg];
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

    // Left / Right (0x05 / 0x06): Photo-carousel swipe on Douyin feed; disabled in comment drawer to prevent misclicks
    if (code == kKeyLeft || code == kKeyRight) {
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
            msg = (code == kKeyLeft) ? @"左 ← → 评论区防误触已忽略" : @"右 → → 评论区防误触已忽略";
            [self appendRemoteLogForKey:code action:msg app:@"抖音" commentMode:YES];
            return @{@"ok": @YES, @"ignored": @YES, @"action": msg};
        }
        if (code == kKeyRight) {
            // Swipe finger right->left for next carousel photo
            [hid swipeFromLogical:CGPointMake(w * 0.82, h * 0.48)
                        toLogical:CGPointMake(w * 0.18, h * 0.48)
                       durationMs:190
                     stopMomentum:NO];
            msg = @"右 → → 图文下一张";
        } else {
            // Start at 0.18w (away from left system-back edge) to swipe previous photo cleanly
            [hid swipeFromLogical:CGPointMake(w * 0.18, h * 0.48)
                        toLogical:CGPointMake(w * 0.82, h * 0.48)
                       durationMs:190
                     stopMomentum:NO];
            msg = @"左 ← → 图文上一张";
        }
        self.lastCommentStateSyncTs = now;
        [self appendRemoteLogForKey:code action:msg app:@"抖音" commentMode:NO];
        return @{@"ok": @YES, @"action": msg, @"commentMode": @NO};
    }

    // Back (0x0B) & Thumb Aux (0x0A): Smart 3-state toggle
    // 1) Comment drawer open -> close comments
    // 2) Secondary page (e.g., author profile after accidental ->) -> return to video feed
    // 3) Main video/photo feed -> open comments
    if (code == kKeyBack || code == kKeyAux) {
        NSDictionary *st = [self inspectDouyinUIState];
        BOOL open = [st[@"drawerOpen"] boolValue];
        BOOL hasCommentBtn = [st[@"hasCommentBtn"] boolValue];
        BOOL hasNavBackBtn = [st[@"hasNavBackBtn"] boolValue];
        NSInteger elemCount = [st[@"elementCount"] integerValue];
        NSString *keyLabel = (code == kKeyBack) ? @"返回" : @"快捷键";
        self.lastCommentStateSyncTs = now;

        if (open) {
            CGPoint closePt = CGPointMake([st[@"closeBtnX"] doubleValue], [st[@"closeBtnY"] doubleValue]);
            [hid tapAtLogicalPoint:closePt durationMs:50];
            self.douyinInCommentMode = NO;
            msg = [NSString stringWithFormat:@"%@ → 关闭评论区", keyLabel];
        } else if (!hasCommentBtn && elemCount > 0) {
            self.douyinInCommentMode = NO;
            if (hasNavBackBtn) {
                CGPoint backPt = CGPointMake([st[@"navBackX"] doubleValue], [st[@"navBackY"] doubleValue]);
                [hid tapAtLogicalPoint:backPt durationMs:50];
                msg = [NSString stringWithFormat:@"%@ → 退回视频页（AX返回）", keyLabel];
            } else {
                [hid swipeFromLogical:CGPointMake(w * 0.03, h * 0.50)
                            toLogical:CGPointMake(w * 0.78, h * 0.50)
                           durationMs:220
                         stopMomentum:NO];
                msg = [NSString stringWithFormat:@"%@ → 侧滑退回视频页", keyLabel];
            }
        } else {
            CGPoint commentPt = CGPointMake([st[@"commentBtnX"] doubleValue], [st[@"commentBtnY"] doubleValue]);
            [hid tapAtLogicalPoint:commentPt durationMs:50];
            self.douyinInCommentMode = YES;
            msg = hasCommentBtn
                ? [NSString stringWithFormat:@"%@ → 打开评论区（AX定位）", keyLabel]
                : [NSString stringWithFormat:@"%@ → 打开评论区（坐标兜底）", keyLabel];
        }
        [self appendRemoteLogForKey:code action:msg app:@"抖音" commentMode:self.douyinInCommentMode];
        return @{@"ok": @YES, @"action": msg, @"commentMode": @(self.douyinInCommentMode)};
    }

    // YouTube key (0x0E): Far-reach backup Like on video feed (safely closes comments if drawer is open)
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
            self.douyinInCommentMode = NO;
            [hid doubleTapAtLogicalPoint:CGPointMake(w * 0.50, h * 0.48)];
            msg = @"YouTube → 备用双击点赞";
        }
        [self appendRemoteLogForKey:code action:msg app:@"抖音" commentMode:self.douyinInCommentMode];
        return @{@"ok": @YES, @"action": msg, @"commentMode": @(self.douyinInCommentMode)};
    }

    // OK key (0x07): Expand topmost visible folded reply in comments (no-op if none), or pause/play video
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

    // Up / Down (0x03 / 0x04)
    if (code == kKeyUp || code == kKeyDown) {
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
                CGFloat startY = fmax(topSafe + 24.0, midY - span * 0.45);
                CGFloat endY = fmin(bottomSafe, startY + span * 0.90);
                [hid swipeFromLogical:CGPointMake(w * 0.50, startY)
                            toLogical:CGPointMake(w * 0.50, endY)
                           durationMs:260
                         stopMomentum:YES];
                msg = @"上 ↑ → 评论区上翻";
            }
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

    msg = [NSString stringWithFormat:@"未映射按键 0x%02X", code];
    [self appendRemoteLogForKey:code action:msg app:@"抖音" commentMode:self.douyinInCommentMode];
    return @{@"ok": @YES, @"unmapped": @YES, @"action": msg};
}

#pragma mark - Hongguo Short Drama (com.phoenix.video) AX Inspection & Routing

- (NSDictionary *)inspectHongguoUIState {
    AiOSAccessibilityEngine *ax = [AiOSAccessibilityEngine sharedEngine];
    NSDictionary *tree = [ax captureUITreeWithMaxNodes:150 onlyInteractive:NO queryFilter:nil];
    CGSize logicalSize = [AiOSHIDInput sharedInput].logicalScreenSize;
    CGFloat logW = MAX(1.0, logicalSize.width);
    CGFloat logH = MAX(1.0, logicalSize.height);

    BOOL drawerOpen = NO;
    CGFloat drawerTopY = logH * 0.43;
    CGFloat inputBarTopY = logH * 0.90;
    BOOL foundDrawerTop = NO;
    BOOL foundInputTop = NO;

    BOOL hasDrawerCloseBtn = NO;
    CGPoint drawerCloseCenter = CGPointMake(logW * 0.065, logH * 0.425);

    BOOL hasSeriesMarker = NO;
    BOOL hasFeedMarker = NO;
    BOOL hasTopLeftBackBtn = NO;
    CGPoint topLeftBackCenter = CGPointMake(logW * 0.074, logH * 0.087); // (32, 81) on 430x932

    BOOL hasExplicitCommentBtn = NO;
    CGPoint explicitCommentCenter = CGPointZero;
    NSMutableArray<NSDictionary *> *rightRailBtns = [NSMutableArray array];

    NSArray<NSDictionary *> *elems = [tree[@"elements"] isKindOfClass:[NSArray class]] ? tree[@"elements"] : @[];

    for (NSDictionary *el in elems) {
        NSString *label = [el[@"label"] isKindOfClass:[NSString class]] ? el[@"label"] : @"";
        NSString *role = [el[@"role"] isKindOfClass:[NSString class]] ? el[@"role"] : @"";
        NSDictionary *box = el[@"box"];
        NSDictionary *center = el[@"center"];
        CGFloat by = [box[@"y"] doubleValue];
        CGFloat bw = [box[@"w"] doubleValue];
        CGFloat bh = [box[@"h"] doubleValue];
        CGFloat cx = [center[@"x"] doubleValue];
        CGFloat cy = [center[@"y"] doubleValue];

        // 1. Comment drawer markers verified on Hongguo 7.3.1
        if ([label isEqualToString:@"community short video close"]) {
            drawerOpen = YES;
            hasDrawerCloseBtn = YES;
            drawerCloseCenter = CGPointMake(cx, cy);
            CGFloat bottom = by + bh;
            if (!foundDrawerTop || bottom > drawerTopY) {
                drawerTopY = bottom;
                foundDrawerTop = YES;
            }
        }
        if ([label containsString:@"条评论"] && by > logH * 0.20 && by < logH * 0.55) {
            drawerOpen = YES;
            CGFloat bottom = by + bh;
            if (!foundDrawerTop || bottom > drawerTopY) {
                drawerTopY = bottom;
                foundDrawerTop = YES;
            }
        }
        if ([label containsString:@"有趣评论"] || [label containsString:@"不如你也来一条"] ||
            [label containsString:@"发条评论"] || [label containsString:@"说点什么"]) {
            drawerOpen = YES;
            if (!foundInputTop || by < inputBarTopY) {
                inputBarTopY = by;
                foundInputTop = YES;
            }
        }

        // 2. Series Player vs Recommend Feed markers
        if (([label isEqualToString:@"选集"] && by > logH * 0.78) ||
            ([label isEqualToString:@"倍速"] && by < logH * 0.16) ||
            ([label containsString:@"免费观看"] && by > logH * 0.78)) {
            hasSeriesMarker = YES;
        }
        if (([label containsString:@"观看完整短剧"] && by > logH * 0.72) ||
            (by > logH * 0.83 && ([label isEqualToString:@"剧场"] || [label isEqualToString:@"福利"] || [label isEqualToString:@"首页"]))) {
            hasFeedMarker = YES;
        }

        // Top-left back button in Series Player / secondary pages (often unlabeled 24x24 icon at (32, 81))
        if (!hasTopLeftBackBtn && [role isEqualToString:@"button"] &&
            cx < logW * 0.18 && cy > 40.0 && cy < logH * 0.15 && bw <= 64.0 && bh <= 64.0) {
            hasTopLeftBackBtn = YES;
            topLeftBackCenter = CGPointMake(cx, cy);
        }

        // Right-rail interaction buttons (Like, Comment, Collect)
        if ([role isEqualToString:@"button"] && cx > logW * 0.82 && cy > logH * 0.48 && cy < logH * 0.82 && bh <= 52.0 && bw <= 80.0) {
            if ([label isEqualToString:@"评论"] || [label containsString:@"评论"]) {
                hasExplicitCommentBtn = YES;
                explicitCommentCenter = CGPointMake(cx, cy);
            }
            [rightRailBtns addObject:el];
        }
    }

    BOOL inSeries = hasSeriesMarker || (hasTopLeftBackBtn && !hasFeedMarker);

    // Resolve comment button on right rail: explicit "评论" label first, else 2nd right-rail button (between Like & Collect)
    CGPoint commentBtnCenter = CGPointMake(logW * 0.923, inSeries ? (logH * 0.717) : (logH * 0.669));
    BOOL hasCommentBtn = NO;
    if (hasExplicitCommentBtn) {
        hasCommentBtn = YES;
        commentBtnCenter = explicitCommentCenter;
    } else if (rightRailBtns.count >= 2) {
        [rightRailBtns sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
            double ya = [a[@"center"][@"y"] doubleValue];
            double yb = [b[@"center"][@"y"] doubleValue];
            if (ya < yb) return NSOrderedAscending;
            if (ya > yb) return NSOrderedDescending;
            return NSOrderedSame;
        }];
        NSDictionary *midBtn = rightRailBtns[1];
        hasCommentBtn = YES;
        commentBtnCenter = CGPointMake([midBtn[@"center"][@"x"] doubleValue],
                                       [midBtn[@"center"][@"y"] doubleValue]);
    }

    // Collect folded replies when Hongguo comment drawer is open
    NSMutableArray<NSDictionary *> *foldedButtons = [NSMutableArray array];
    if (drawerOpen) {
        CGFloat minY = drawerTopY + 4.0;
        CGFloat maxY = inputBarTopY - 4.0;
        for (NSDictionary *el in elems) {
            NSString *label = [el[@"label"] isKindOfClass:[NSString class]] ? el[@"label"] : @"";
            if (label.length == 0 || [label containsString:@"收起"]) continue;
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
        [foldedButtons sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
            double ya = [a[@"center"][@"y"] doubleValue];
            double yb = [b[@"center"][@"y"] doubleValue];
            if (ya < yb) return NSOrderedAscending;
            if (ya > yb) return NSOrderedDescending;
            return NSOrderedSame;
        }];
    }

    return @{
        @"drawerOpen": @(drawerOpen),
        @"drawerTopY": @(drawerTopY),
        @"inputBarTopY": @(inputBarTopY),
        @"hasDrawerCloseBtn": @(hasDrawerCloseBtn),
        @"drawerCloseX": @(drawerCloseCenter.x),
        @"drawerCloseY": @(drawerCloseCenter.y),
        @"inSeries": @(inSeries),
        @"hasTopLeftBackBtn": @(hasTopLeftBackBtn),
        @"topLeftBackX": @(topLeftBackCenter.x),
        @"topLeftBackY": @(topLeftBackCenter.y),
        @"hasCommentBtn": @(hasCommentBtn),
        @"commentBtnX": @(commentBtnCenter.x),
        @"commentBtnY": @(commentBtnCenter.y),
        @"foldedButtons": foldedButtons,
    };
}

- (NSDictionary *)handleHongguoKeyCode:(uint8_t)code config:(AiOSConfig *)cfg {
    AiOSHIDInput *hid = [AiOSHIDInput sharedInput];
    CGSize sz = hid.logicalScreenSize;
    CGFloat w = sz.width;
    CGFloat h = sz.height;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    NSString *msg = nil;

    // Right key (0x06): On Recommend Feed -> left-swipe into full drama series; disabled in series/comments
    if (code == kKeyRight) {
        NSDictionary *st = [self inspectHongguoUIState];
        BOOL open = [st[@"drawerOpen"] boolValue];
        BOOL inSeries = [st[@"inSeries"] boolValue];
        self.douyinInCommentMode = open;
        self.hongguoInSeriesMode = inSeries;
        self.lastCommentStateSyncTs = now;

        if (open) {
            msg = @"右 → → 评论区防误触已忽略";
            [self appendRemoteLogForKey:code action:msg app:@"红果短剧" commentMode:YES];
            return @{@"ok": @YES, @"ignored": @YES, @"action": msg};
        }
        if (inSeries) {
            msg = @"右 → → 已在系列播放中（防误触）";
            [self appendRemoteLogForKey:code action:msg app:@"红果短剧" commentMode:NO];
            return @{@"ok": @YES, @"ignored": @YES, @"action": msg};
        }
        // Left-swipe enters full drama series cleanly (verified on Hongguo 7.3.1)
        [hid swipeFromLogical:CGPointMake(w * 0.82, h * 0.48)
                    toLogical:CGPointMake(w * 0.18, h * 0.48)
                   durationMs:200
                 stopMomentum:NO];
        self.hongguoInSeriesMode = YES;
        msg = @"右 → → 左滑进入完整系列";
        [self appendRemoteLogForKey:code action:msg app:@"红果短剧" commentMode:NO];
        return @{@"ok": @YES, @"action": msg, @"inSeries": @YES};
    }

    // Left key (0x05): Inside Series Player -> tap top-left back button to exit back to Recommend Feed; disabled elsewhere
    if (code == kKeyLeft) {
        NSDictionary *st = [self inspectHongguoUIState];
        BOOL open = [st[@"drawerOpen"] boolValue];
        BOOL inSeries = [st[@"inSeries"] boolValue];
        self.douyinInCommentMode = open;
        self.hongguoInSeriesMode = inSeries;
        self.lastCommentStateSyncTs = now;

        if (open) {
            msg = @"左 ← → 评论区防误触已忽略";
            [self appendRemoteLogForKey:code action:msg app:@"红果短剧" commentMode:YES];
            return @{@"ok": @YES, @"ignored": @YES, @"action": msg};
        }
        if (inSeries || [st[@"hasTopLeftBackBtn"] boolValue]) {
            CGPoint backPt = CGPointMake([st[@"topLeftBackX"] doubleValue], [st[@"topLeftBackY"] doubleValue]);
            [hid tapAtLogicalPoint:backPt durationMs:50];
            self.hongguoInSeriesMode = NO;
            msg = @"左 ← → 点左上角退出系列";
            [self appendRemoteLogForKey:code action:msg app:@"红果短剧" commentMode:NO];
            return @{@"ok": @YES, @"action": msg, @"inSeries": @NO};
        }
        msg = @"左 ← → 推荐流防误触已忽略";
        [self appendRemoteLogForKey:code action:msg app:@"红果短剧" commentMode:NO];
        return @{@"ok": @YES, @"ignored": @YES, @"action": msg};
    }

    // Back key (0x0B): Layered exit/toggle
    // 1) Comment drawer open -> close comments
    // 2) Inside Series Player (or any subpage with top-left back) -> tap top-left back to exit to Recommend Feed
    // 3) Recommend Feed -> open comments
    if (code == kKeyBack) {
        NSDictionary *st = [self inspectHongguoUIState];
        BOOL open = [st[@"drawerOpen"] boolValue];
        BOOL inSeries = [st[@"inSeries"] boolValue];
        self.lastCommentStateSyncTs = now;

        if (open) {
            CGPoint closePt = [st[@"hasDrawerCloseBtn"] boolValue]
                ? CGPointMake([st[@"drawerCloseX"] doubleValue], [st[@"drawerCloseY"] doubleValue])
                : CGPointMake(w * 0.50, h * 0.18);
            [hid tapAtLogicalPoint:closePt durationMs:50];
            self.douyinInCommentMode = NO;
            msg = @"返回 → 关闭评论区";
        } else if (inSeries || [st[@"hasTopLeftBackBtn"] boolValue]) {
            CGPoint backPt = CGPointMake([st[@"topLeftBackX"] doubleValue], [st[@"topLeftBackY"] doubleValue]);
            [hid tapAtLogicalPoint:backPt durationMs:50];
            self.hongguoInSeriesMode = NO;
            self.douyinInCommentMode = NO;
            msg = @"返回 → 点左上角退出系列";
        } else {
            CGPoint commentPt = CGPointMake([st[@"commentBtnX"] doubleValue], [st[@"commentBtnY"] doubleValue]);
            [hid tapAtLogicalPoint:commentPt durationMs:50];
            self.douyinInCommentMode = YES;
            msg = @"返回 → 打开评论区";
        }
        [self appendRemoteLogForKey:code action:msg app:@"红果短剧" commentMode:self.douyinInCommentMode];
        return @{@"ok": @YES, @"action": msg, @"commentMode": @(self.douyinInCommentMode), @"inSeries": @(self.hongguoInSeriesMode)};
    }

    // Aux key (0x0A): Always toggle comments cleanly (both on Recommend Feed and inside Series Player!)
    if (code == kKeyAux) {
        NSDictionary *st = [self inspectHongguoUIState];
        BOOL open = [st[@"drawerOpen"] boolValue];
        self.hongguoInSeriesMode = [st[@"inSeries"] boolValue];
        self.lastCommentStateSyncTs = now;

        if (open) {
            CGPoint closePt = [st[@"hasDrawerCloseBtn"] boolValue]
                ? CGPointMake([st[@"drawerCloseX"] doubleValue], [st[@"drawerCloseY"] doubleValue])
                : CGPointMake(w * 0.50, h * 0.18);
            [hid tapAtLogicalPoint:closePt durationMs:50];
            self.douyinInCommentMode = NO;
            msg = @"快捷键 → 关闭评论区";
        } else {
            CGPoint commentPt = CGPointMake([st[@"commentBtnX"] doubleValue], [st[@"commentBtnY"] doubleValue]);
            [hid tapAtLogicalPoint:commentPt durationMs:50];
            self.douyinInCommentMode = YES;
            msg = @"快捷键 → 打开评论区";
        }
        [self appendRemoteLogForKey:code action:msg app:@"红果短剧" commentMode:self.douyinInCommentMode];
        return @{@"ok": @YES, @"action": msg, @"commentMode": @(self.douyinInCommentMode)};
    }

    // YouTube key (0x0E): Far-reach backup Like (closes comments if open)
    if (code == kKeyYouTube) {
        NSDictionary *st = [self inspectHongguoUIState];
        BOOL open = [st[@"drawerOpen"] boolValue];
        self.lastCommentStateSyncTs = now;
        if (open) {
            CGPoint closePt = [st[@"hasDrawerCloseBtn"] boolValue]
                ? CGPointMake([st[@"drawerCloseX"] doubleValue], [st[@"drawerCloseY"] doubleValue])
                : CGPointMake(w * 0.50, h * 0.18);
            [hid tapAtLogicalPoint:closePt durationMs:50];
            self.douyinInCommentMode = NO;
            msg = @"YouTube → 关闭评论区";
        } else {
            [hid doubleTapAtLogicalPoint:CGPointMake(w * 0.50, h * 0.48)];
            msg = @"YouTube → 备用双击点赞";
        }
        [self appendRemoteLogForKey:code action:msg app:@"红果短剧" commentMode:self.douyinInCommentMode];
        return @{@"ok": @YES, @"action": msg};
    }

    // OK key (0x07): Expand topmost folded reply in comments (no-op if none); pause/play otherwise
    if (code == kKeyOK) {
        NSDictionary *st = [self inspectHongguoUIState];
        BOOL open = [st[@"drawerOpen"] boolValue];
        self.hongguoInSeriesMode = [st[@"inSeries"] boolValue];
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
        [self appendRemoteLogForKey:code action:msg app:@"红果短剧" commentMode:self.douyinInCommentMode];
        return @{@"ok": @YES, @"action": msg, @"commentMode": @(self.douyinInCommentMode)};
    }

    // Up / Down (0x03 / 0x04): Scroll comments OR switch drama/episode
    if (code == kKeyUp || code == kKeyDown) {
        if (now - self.lastCommentStateSyncTs > 1.8) {
            NSDictionary *st = [self inspectHongguoUIState];
            self.douyinInCommentMode = [st[@"drawerOpen"] boolValue];
            self.hongguoInSeriesMode = [st[@"inSeries"] boolValue];
            if (self.douyinInCommentMode) {
                self.cachedDrawerTopY = [st[@"drawerTopY"] doubleValue];
                self.cachedInputBarTopY = [st[@"inputBarTopY"] doubleValue];
            }
            self.lastCommentStateSyncTs = now;
        }

        if (self.douyinInCommentMode) {
            CGFloat topSafe = fmax(self.cachedDrawerTopY + 30.0, h * 0.46);
            CGFloat bottomSafe = fmin(self.cachedInputBarTopY - 30.0, h * 0.86);
            if (bottomSafe - topSafe < 140.0) {
                topSafe = h * 0.46;
                bottomSafe = h * 0.83;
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
                CGFloat startY = fmax(topSafe + 24.0, midY - span * 0.45);
                CGFloat endY = fmin(bottomSafe, startY + span * 0.90);
                [hid swipeFromLogical:CGPointMake(w * 0.50, startY)
                            toLogical:CGPointMake(w * 0.50, endY)
                           durationMs:260
                         stopMomentum:YES];
                msg = @"上 ↑ → 评论区上翻";
            }
            self.lastCommentStateSyncTs = now;
        } else {
            NSInteger durMs = (NSInteger)llround(cfg.remoteSwipeDuration * 1000.0);
            if (code == kKeyUp) {
                [hid swipeFromLogical:CGPointMake(w * 0.50, h * 0.24)
                            toLogical:CGPointMake(w * 0.50, h * 0.80)
                           durationMs:durMs
                         stopMomentum:NO];
                msg = self.hongguoInSeriesMode ? @"上 ↑ → 上一集" : @"上 ↑ → 上一部短剧";
            } else {
                [hid swipeFromLogical:CGPointMake(w * 0.50, h * 0.78)
                            toLogical:CGPointMake(w * 0.50, h * 0.22)
                           durationMs:durMs
                         stopMomentum:NO];
                msg = self.hongguoInSeriesMode ? @"下 ↓ → 下一集" : @"下 ↓ → 下一部短剧";
            }
            self.lastCommentStateSyncTs = now;
        }

        [self appendRemoteLogForKey:code action:msg app:@"红果短剧" commentMode:self.douyinInCommentMode];
        return @{@"ok": @YES, @"action": msg, @"commentMode": @(self.douyinInCommentMode), @"inSeries": @(self.hongguoInSeriesMode)};
    }

    msg = [NSString stringWithFormat:@"未映射按键 0x%02X", code];
    [self appendRemoteLogForKey:code action:msg app:@"红果短剧" commentMode:self.douyinInCommentMode];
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
    BOOL aActive = self.appBleActive;
    BOOL aConn = self.appBleConnected;
    NSString *aName = [self.appBlePeripheralName copy] ?: @"";
    NSString *aStatus = [self.appBleStatusText copy] ?: @"";
    NSString *fg = [self.lastForegroundBundleId copy] ?: @"";
    BOOL cMode = self.douyinInCommentMode;
    NSArray *logsCopy = [self.remoteLogs copy];
    [self.stateLock unlock];

    NSString *engineMode = cfg.remoteEnabled ? (aActive ? @"app_ble" : @"waiting_app") : @"disabled";
    NSString *statusText = cfg.remoteEnabled ? aStatus : @"蓝牙遥控已关闭";

    return @{
        @"ok": @YES,
        @"enabled": @(cfg.remoteEnabled),
        @"connected": @(cfg.remoteEnabled && aConn),
        @"bleEngineMode": engineMode,
        @"peripheralName": aName,
        @"statusText": statusText,
        @"foregroundApp": fg,
        @"douyinCommentMode": @(cMode),
        @"hongguoSeriesMode": @(self.hongguoInSeriesMode),
        @"edgeMargin": @(cfg.remoteEdgeMargin),
        @"swipeDuration": @(cfg.remoteSwipeDuration),
        @"commentScrollRatio": @(cfg.remoteCommentScrollRatio),
        @"logs": logsCopy ?: @[],
    };
}

@end
