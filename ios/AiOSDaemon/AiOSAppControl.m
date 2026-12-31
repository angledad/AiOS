#import "AiOSAppControl.h"
#import "AiOSConfig.h"
#import "AiOSPrivateAPIs.h"
#import <UIKit/UIKit.h>
#import <notify.h>
#import <objc/message.h>
#import <sys/stat.h>
#import <unistd.h>

@implementation AiOSAppControl

+ (instancetype)sharedControl {
    static AiOSAppControl *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[self alloc] init];
    });
    return instance;
}

- (nullable id)defaultWorkspace {
    Class cls = NSClassFromString(@"LSApplicationWorkspace");
    if (!cls) return nil;
    SEL sel = NSSelectorFromString(@"defaultWorkspace");
    if (![cls respondsToSelector:sel]) return nil;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
    return [cls performSelector:sel];
#pragma clang diagnostic pop
}

- (NSArray<NSDictionary *> *)listAppsWithTypeFilter:(nullable NSString *)typeFilter {
    id workspace = [self defaultWorkspace];
    if (!workspace) return @[];

    SEL allSel = NSSelectorFromString(@"allInstalledApplications");
    if (![workspace respondsToSelector:allSel]) return @[];

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
    NSArray *proxies = [workspace performSelector:allSel];
#pragma clang diagnostic pop
    if (![proxies isKindOfClass:[NSArray class]]) return @[];

    NSString *filter = typeFilter.length > 0 ? [typeFilter lowercaseString] : @"user";
    NSMutableArray<NSDictionary *> *result = [NSMutableArray array];

    for (id proxy in proxies) {
        @try {
            NSString *bundleId = [proxy valueForKey:@"applicationIdentifier"];
            if (![bundleId isKindOfClass:[NSString class]] || bundleId.length == 0) continue;

            NSString *appType = [proxy valueForKey:@"applicationType"];
            NSString *typeLower = [appType isKindOfClass:[NSString class]] ? [appType lowercaseString] : @"unknown";
            if ([filter isEqualToString:@"user"] && ![typeLower isEqualToString:@"user"]) {
                continue;
            }
            if ([filter isEqualToString:@"system"] && ![typeLower isEqualToString:@"system"]) {
                continue;
            }

            NSString *name = nil;
            SEL locNameSel = NSSelectorFromString(@"localizedName");
            if ([proxy respondsToSelector:locNameSel]) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
                name = [proxy performSelector:locNameSel];
#pragma clang diagnostic pop
            }
            if (![name isKindOfClass:[NSString class]] || name.length == 0) {
                name = bundleId;
            }

            NSString *version = [proxy valueForKey:@"shortVersionString"];
            if (![version isKindOfClass:[NSString class]]) {
                version = @"";
            }

            [result addObject:@{
                @"bundleId": bundleId,
                @"name": name,
                @"type": typeLower,
                @"version": version,
            }];
        } @catch (NSException *ignored) {
            continue;
        }
    }

    [result sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [a[@"name"] localizedCaseInsensitiveCompare:b[@"name"]];
    }];
    return result;
}

- (nullable NSString *)resolveBundleIdFromName:(NSString *)query {
    if (query.length == 0) return nil;
    NSArray<NSDictionary *> *allApps = [self listAppsWithTypeFilter:@"all"];
    NSString *lower = [query lowercaseString];

    // Exact display name or bundle ID match first
    for (NSDictionary *app in allApps) {
        NSString *name = [app[@"name"] lowercaseString];
        NSString *bid = [app[@"bundleId"] lowercaseString];
        if ([name isEqualToString:lower] || [bid isEqualToString:lower]) {
            return app[@"bundleId"];
        }
    }
    // Contains match fallback
    for (NSDictionary *app in allApps) {
        NSString *name = [app[@"name"] lowercaseString];
        NSString *bid = [app[@"bundleId"] lowercaseString];
        if ([name containsString:lower] || [bid containsString:lower]) {
            return app[@"bundleId"];
        }
    }
    return nil;
}

- (nullable NSString *)openAppWithBundleId:(nullable NSString *)bundleId
                                      name:(nullable NSString *)displayName
                                     error:(NSError *_Nullable *_Nullable)error {
    NSString *target = bundleId.length > 0 ? bundleId : [self resolveBundleIdFromName:displayName ?: @""];
    if (target.length == 0) {
        if (error) {
            *error = [NSError errorWithDomain:@"com.aios.controller"
                                         code:404
                                     userInfo:@{NSLocalizedDescriptionKey: @"Matching application not found"}];
        }
        return nil;
    }

    const AiOSPrivateAPI *api = AiOSGetPrivateAPI();
    if (api->SBSLaunchApplication) {
        int rc = api->SBSLaunchApplication((__bridge CFStringRef)target, NULL, NULL, NULL, false);
        if (rc == 0) {
            return target;
        }
    }

    id workspace = [self defaultWorkspace];
    SEL openSel = NSSelectorFromString(@"openApplicationWithBundleID:");
    if (workspace && [workspace respondsToSelector:openSel]) {
        BOOL (*msgSend)(id, SEL, NSString *) = (BOOL (*)(id, SEL, NSString *))objc_msgSend;
        if (msgSend(workspace, openSel, target)) {
            return target;
        }
    }

    if (error) {
        *error = [NSError errorWithDomain:@"com.aios.controller"
                                     code:500
                                 userInfo:@{NSLocalizedDescriptionKey: @"Failed to launch application"}];
    }
    return nil;
}

- (BOOL)terminateAppWithBundleId:(NSString *)bundleId {
    if (bundleId.length == 0) return NO;
    const AiOSPrivateAPI *api = AiOSGetPrivateAPI();
    if (!api->BKSTerminateApplication) return NO;
    api->BKSTerminateApplication((__bridge CFStringRef)bundleId, 1, false, CFSTR("Terminated by AiOS"));
    return YES;
}

- (nullable NSString *)foregroundAppBundleId {
    const AiOSPrivateAPI *api = AiOSGetPrivateAPI();
    if (!api->SBSCopyFrontmostApplicationDisplayIdentifier) return nil;
    CFStringRef bid = api->SBSCopyFrontmostApplicationDisplayIdentifier();
    if (!bid) return nil;
    NSString *result = CFBridgingRelease(bid);
    return result.length > 0 ? result : nil;
}

- (BOOL)isScreenLocked:(nullable BOOL *)outPasscodeEnabled {
    const AiOSPrivateAPI *api = AiOSGetPrivateAPI();
    if (!api->SBSSpringBoardServerPort || !api->SBGetScreenLockStatus) {
        if (outPasscodeEnabled) *outPasscodeEnabled = NO;
        return NO;
    }
    Boolean locked = false;
    Boolean passcode = false;
    api->SBGetScreenLockStatus(api->SBSSpringBoardServerPort(), &locked, &passcode);
    if (outPasscodeEnabled) *outPasscodeEnabled = passcode ? YES : NO;
    return locked ? YES : NO;
}

- (NSString *)clipboardString {
    NSString *text = [UIPasteboard generalPasteboard].string;
    return text ?: @"";
}

- (void)setClipboardString:(NSString *)text {
    [UIPasteboard generalPasteboard].string = text ?: @"";
}

- (NSDictionary *)deviceStatusWithStartTime:(NSTimeInterval)daemonStartTime {
    NSInteger pxW = 0, pxH = 0;
    CGFloat scale = 3.0;
    AiOSGetDisplayMetrics(&pxW, &pxH, &scale);

    BOOL passcodeEnabled = NO;
    BOOL locked = [self isScreenLocked:&passcodeEnabled];
    NSString *fgApp = [self foregroundAppBundleId] ?: @"";

    id deviceName = AiOSCopyGestaltValue(@"UserAssignedDeviceName");
    id productType = AiOSCopyGestaltValue(@"ProductType");
    id osVersion = AiOSCopyGestaltValue(@"ProductVersion");

    UIDevice *dev = [UIDevice currentDevice];
    dev.batteryMonitoringEnabled = YES;
    float battery = dev.batteryLevel;

    AiOSConfig *cfg = [AiOSConfig sharedConfig];
    [cfg reload];

    return @{
        @"version": kAiOSVersion,
        @"pid": @(getpid()),
        @"uptimeSeconds": @(llround([[NSDate date] timeIntervalSince1970] - daemonStartTime)),
        @"deviceName": [deviceName isKindOfClass:[NSString class]] ? deviceName : (dev.name ?: @"iPhone"),
        @"model": [productType isKindOfClass:[NSString class]] ? productType : (dev.model ?: @"iPhone"),
        @"iosVersion": [osVersion isKindOfClass:[NSString class]] ? osVersion : (dev.systemVersion ?: @"16.3.1"),
        @"screen": @{
            @"pixelWidth": @(pxW),
            @"pixelHeight": @(pxH),
            @"logicalWidth": @(round((pxW / scale) * 10.0) / 10.0),
            @"logicalHeight": @(round((pxH / scale) * 10.0) / 10.0),
            @"scale": @(scale),
        },
        @"batteryLevel": battery >= 0 ? @(round(battery * 100.0)) : @(-1),
        @"locked": @(locked),
        @"passcodeEnabled": @(passcodeEnabled),
        @"foregroundApp": fgApp,
        @"foregroundSensitive": @([cfg isSensitiveApp:fgApp]),
        @"paired": @(cfg.pairedToken.length > 0),
        @"pairedClientName": cfg.pairedClientName ?: @"",
        @"guardrailsEnabled": @(cfg.guardrailsEnabled),
        @"emergencyStopped": @(cfg.emergencyStopped),
    };
}

- (void)postNotificationTitle:(NSString *)title body:(NSString *)body {
    AiOSConfig *cfg = [AiOSConfig sharedConfig];
    if (!cfg.notificationsEnabled) return;

    NSDictionary *payload = @{
        @"title": title ?: @"AiOS",
        @"body": body ?: @"",
        @"timestamp": @([[NSDate date] timeIntervalSince1970]),
    };
    NSData *json = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
    if (json) {
        [json writeToFile:kAiOSNotifyEventPath atomically:YES];
        chmod(kAiOSNotifyEventPath.UTF8String, 0666);
        notify_post(kAiOSNotifyDarwinName.UTF8String);
    }
}

@end
