#import "AiOSAppControl.h"
#import "AiOSAccessibilityEngine.h"
#import "AiOSConfig.h"
#import "AiOSPrivateAPIs.h"
#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <notify.h>
#import <objc/message.h>
#import <spawn.h>
#import <sys/stat.h>
#import <sys/sysctl.h>
#import <unistd.h>

@interface AiOSAppControl ()
@property (nonatomic, strong) NSLock *fgLock;
@property (nonatomic, copy, nullable) NSString *monitoredForegroundBundleId;
@property (nonatomic, strong, nullable) id layoutMonitor;
@end

@implementation AiOSAppControl

+ (instancetype)sharedControl {
    static AiOSAppControl *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[self alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _fgLock = [[NSLock alloc] init];
        [self startLayoutMonitor];
    }
    return self;
}

- (void)updateForegroundFromLayout:(id)layout {
    if (!layout) return;
    @try {
        NSArray *elements = [layout valueForKey:@"elements"];
        if (![elements isKindOfClass:[NSArray class]]) return;

        NSString *bestBundle = nil;
        NSInteger bestLevel = NSIntegerMin;

        for (id el in elements) {
            id bidObj = nil;
            @try { bidObj = [el valueForKey:@"bundleIdentifier"]; } @catch (NSException *ignored) {}
            if (![bidObj isKindOfClass:[NSString class]]) continue;
            NSString *bid = (NSString *)bidObj;
            if (bid.length == 0) continue;
            if ([bid isEqualToString:@"com.apple.springboard"]) continue;

            NSInteger level = 0;
            @try {
                id lvlObj = [el valueForKey:@"level"];
                if ([lvlObj isKindOfClass:[NSNumber class]]) {
                    level = [lvlObj integerValue];
                }
            } @catch (NSException *ignored) {}

            if (!bestBundle || level >= bestLevel) {
                bestBundle = bid;
                bestLevel = level;
            }
        }

        [self.fgLock lock];
        self.monitoredForegroundBundleId = bestBundle;
        [self.fgLock unlock];
    } @catch (NSException *ignored) {
    }
}

- (void)startLayoutMonitor {
    if (self.layoutMonitor) return;

    dlopen("/System/Library/PrivateFrameworks/FrontBoardServices.framework/FrontBoardServices", RTLD_NOW | RTLD_GLOBAL);
    Class monitorCls = NSClassFromString(@"FBSDisplayLayoutMonitor");
    Class configCls = NSClassFromString(@"FBSDisplayLayoutMonitorConfiguration");
    if (!monitorCls || !configCls) return;

    SEL cfgSel = NSSelectorFromString(@"configurationForDefaultMainDisplayMonitor");
    SEL setHandlerSel = NSSelectorFromString(@"setTransitionHandler:");
    SEL createSel = NSSelectorFromString(@"monitorWithConfiguration:");
    if (![configCls respondsToSelector:cfgSel] || ![monitorCls respondsToSelector:createSel]) {
        return;
    }

    @try {
        id (*msgSend0)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
        id cfg = msgSend0(configCls, cfgSel);
        if (!cfg) return;

        __weak typeof(self) weakSelf = self;
        void (^handler)(id, id, id) = ^(id monitor, id layout, id context) {
            (void)monitor;
            (void)context;
            [weakSelf updateForegroundFromLayout:layout];
        };

        if ([cfg respondsToSelector:setHandlerSel]) {
            void (*setBlock)(id, SEL, id) = (void (*)(id, SEL, id))objc_msgSend;
            setBlock(cfg, setHandlerSel, [handler copy]);
        }

        id (*createMonitor)(id, SEL, id) = (id (*)(id, SEL, id))objc_msgSend;
        self.layoutMonitor = createMonitor(monitorCls, createSel, cfg);

        SEL currentSel = NSSelectorFromString(@"currentLayout");
        if (self.layoutMonitor && [self.layoutMonitor respondsToSelector:currentSel]) {
            id layout = msgSend0(self.layoutMonitor, currentSel);
            [self updateForegroundFromLayout:layout];
        }
    } @catch (NSException *ignored) {
    }
}

- (nullable id)defaultWorkspace {
    Class cls = NSClassFromString(@"LSApplicationWorkspace");
    if (!cls) return nil;
    SEL sel = NSSelectorFromString(@"defaultWorkspace");
    if (![cls respondsToSelector:sel]) return nil;
    id (*msgSend0)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
    return msgSend0(cls, sel);
}

- (NSArray<NSDictionary *> *)listAppsWithTypeFilter:(nullable NSString *)typeFilter {
    id workspace = [self defaultWorkspace];
    if (!workspace) return @[];

    SEL allSel = NSSelectorFromString(@"allInstalledApplications");
    if (![workspace respondsToSelector:allSel]) return @[];

    id (*msgSend0)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
    NSArray *proxies = msgSend0(workspace, allSel);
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
                name = msgSend0(proxy, locNameSel);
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

    for (NSDictionary *app in allApps) {
        NSString *name = [app[@"name"] lowercaseString];
        NSString *bid = [app[@"bundleId"] lowercaseString];
        if ([name isEqualToString:lower] || [bid isEqualToString:lower]) {
            return app[@"bundleId"];
        }
    }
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

- (BOOL)openURLString:(NSString *)urlString error:(NSError *_Nullable *_Nullable)error {
    if (urlString.length == 0) {
        if (error) {
            *error = [NSError errorWithDomain:@"com.aios.controller" code:400
                                     userInfo:@{NSLocalizedDescriptionKey: @"Empty URL"}];
        }
        return NO;
    }
    NSURL *url = [NSURL URLWithString:urlString];
    if (!url) {
        NSString *escaped = [urlString stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLFragmentAllowedCharacterSet]];
        url = escaped ? [NSURL URLWithString:escaped] : nil;
    }
    if (!url) {
        if (error) {
            *error = [NSError errorWithDomain:@"com.aios.controller" code:400
                                     userInfo:@{NSLocalizedDescriptionKey: @"Invalid URL format"}];
        }
        return NO;
    }

    id workspace = [self defaultWorkspace];
    if (workspace) {
        SEL sensSel = NSSelectorFromString(@"openSensitiveURL:withOptions:");
        if ([workspace respondsToSelector:sensSel]) {
            BOOL (*msgSend2)(id, SEL, NSURL *, NSDictionary *) = (BOOL (*)(id, SEL, NSURL *, NSDictionary *))objc_msgSend;
            if (msgSend2(workspace, sensSel, url, @{})) {
                return YES;
            }
        }
        SEL openSel = NSSelectorFromString(@"openURL:");
        if ([workspace respondsToSelector:openSel]) {
            BOOL (*msgSend1)(id, SEL, NSURL *) = (BOOL (*)(id, SEL, NSURL *))objc_msgSend;
            if (msgSend1(workspace, openSel, url)) {
                return YES;
            }
        }
    }

    if (error) {
        *error = [NSError errorWithDomain:@"com.aios.controller" code:500
                                 userInfo:@{NSLocalizedDescriptionKey: @"Failed to open URL via LaunchServices"}];
    }
    return NO;
}

- (BOOL)runShortcutNamed:(NSString *)name input:(nullable NSString *)input error:(NSError *_Nullable *_Nullable)error {
    if (name.length == 0) {
        if (error) {
            *error = [NSError errorWithDomain:@"com.aios.controller" code:400
                                     userInfo:@{NSLocalizedDescriptionKey: @"Shortcut name is required"}];
        }
        return NO;
    }
    NSMutableCharacterSet *allowed = [[NSCharacterSet URLQueryAllowedCharacterSet] mutableCopy];
    [allowed removeCharactersInString:@"&=?+#"];
    NSString *encodedName = [name stringByAddingPercentEncodingWithAllowedCharacters:allowed] ?: name;
    NSMutableString *urlStr = [NSMutableString stringWithFormat:@"shortcuts://run-shortcut?name=%@", encodedName];
    if (input.length > 0) {
        NSString *encodedInput = [input stringByAddingPercentEncodingWithAllowedCharacters:allowed] ?: input;
        [urlStr appendFormat:@"&input=text&text=%@", encodedInput];
    }
    return [self openURLString:urlStr error:error];
}

- (BOOL)triggerTrollStoreInstallFromURL:(NSString *)packageURL error:(NSError *_Nullable *_Nullable)error {
    if (packageURL.length == 0) {
        if (error) {
            *error = [NSError errorWithDomain:@"com.aios.controller" code:400
                                     userInfo:@{NSLocalizedDescriptionKey: @"Package URL is required"}];
        }
        return NO;
    }
    NSMutableCharacterSet *allowed = [[NSCharacterSet URLQueryAllowedCharacterSet] mutableCopy];
    [allowed removeCharactersInString:@"&=?+#"];
    NSString *encoded = [packageURL stringByAddingPercentEncodingWithAllowedCharacters:allowed] ?: packageURL;
    NSString *trollUrl = [NSString stringWithFormat:@"apple-magnifier://install?url=%@", encoded];
    return [self openURLString:trollUrl error:error];
}

- (NSArray<NSDictionary *> *)listProcessesWithFilter:(nullable NSString *)filter limit:(NSUInteger)limit {
    int mib[4] = { CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0 };
    size_t size = 0;
    if (sysctl(mib, 4, NULL, &size, NULL, 0) != 0 || size == 0) {
        return @[];
    }
    size += size / 8;
    struct kinfo_proc *procs = malloc(size);
    if (!procs) return @[];

    if (sysctl(mib, 4, procs, &size, NULL, 0) != 0) {
        free(procs);
        return @[];
    }

    size_t count = size / sizeof(struct kinfo_proc);
    NSString *filterLower = filter.length > 0 ? [filter lowercaseString] : nil;
    NSUInteger maxCount = limit > 0 ? MIN(limit, (NSUInteger)1000) : 250;
    NSMutableArray<NSDictionary *> *result = [NSMutableArray array];

    for (size_t i = 0; i < count && result.count < maxCount; i++) {
        struct kinfo_proc *p = &procs[i];
        pid_t pid = p->kp_proc.p_pid;
        if (pid <= 0) continue;
        NSString *name = [NSString stringWithUTF8String:p->kp_proc.p_comm] ?: @"";
        if (filterLower && ![[name lowercaseString] containsString:filterLower]) {
            continue;
        }
        [result addObject:@{
            @"pid": @(pid),
            @"ppid": @(p->kp_eproc.e_ppid),
            @"uid": @(p->kp_eproc.e_ucred.cr_uid),
            @"name": name,
            @"startTime": @(p->kp_proc.p_starttime.tv_sec),
        }];
    }
    free(procs);

    [result sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [a[@"pid"] compare:b[@"pid"]];
    }];
    return result;
}

- (nullable NSString *)resolveInstalledDaemonPath {
    // Prefer LaunchServices lookup so after a TrollStore upgrade (which may relocate bundle UUID),
    // we spawn the freshly upgraded aios-daemon binary.
    Class proxyCls = NSClassFromString(@"LSApplicationProxy");
    SEL proxySel = NSSelectorFromString(@"applicationProxyForIdentifier:");
    if (proxyCls && [proxyCls respondsToSelector:proxySel]) {
        @try {
            id (*msgSend1)(id, SEL, NSString *) = (id (*)(id, SEL, NSString *))objc_msgSend;
            id proxy = msgSend1(proxyCls, proxySel, @"com.aios.controller");
            NSURL *bundleURL = [proxy valueForKey:@"bundleURL"];
            if ([bundleURL isKindOfClass:[NSURL class]] && bundleURL.path.length > 0) {
                NSString *candidate = [bundleURL.path stringByAppendingPathComponent:@"aios-daemon"];
                if ([[NSFileManager defaultManager] isExecutableFileAtPath:candidate]) {
                    return candidate;
                }
            }
        } @catch (NSException *ignored) {}
    }

    NSString *current = [[NSProcessInfo processInfo].arguments firstObject];
    if (current.length > 0 && [[NSFileManager defaultManager] isExecutableFileAtPath:current]) {
        return current;
    }
    return nil;
}

- (BOOL)scheduleDaemonRestart {
    NSString *binPath = [self resolveInstalledDaemonPath];
    if (!binPath) return NO;

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(450 * NSEC_PER_MSEC)),
                   dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        // Spawn new daemon with root persona + --replace-pid so it cleanly takes over after we exit.
        NSString *waitArg = [NSString stringWithFormat:@"--replace-pid=%d", getpid()];
        char *argv[] = {
            (char *)binPath.UTF8String,
            (char *)waitArg.UTF8String,
            NULL
        };
        posix_spawnattr_t attr;
        BOOL hasAttr = (posix_spawnattr_init(&attr) == 0);
        if (hasAttr) {
            const AiOSPrivateAPI *api = AiOSGetPrivateAPI();
            if (api->set_persona_np && api->set_persona_uid_np && api->set_persona_gid_np) {
                api->set_persona_np(&attr, 99, 1);
                api->set_persona_uid_np(&attr, 0);
                api->set_persona_gid_np(&attr, 0);
            }
        }
        extern char **environ;
        pid_t child = 0;
        int rc = posix_spawn(&child, binPath.UTF8String, NULL, hasAttr ? &attr : NULL, argv, environ);
        if (hasAttr) posix_spawnattr_destroy(&attr);
        if (rc != 0) {
            // Fallback: launch AiOS companion app which auto-upgrades the daemon on startup.
            [self openAppWithBundleId:@"com.aios.controller" name:nil error:nil];
        }
        usleep(120000);
        _exit(0);
    });
    return YES;
}

- (nullable NSString *)foregroundAppBundleId {
    [self.fgLock lock];
    NSString *monitored = self.monitoredForegroundBundleId;
    [self.fgLock unlock];

    if (monitored.length > 0) {
        return monitored;
    }

    NSString *axBundle = [[AiOSAccessibilityEngine sharedEngine] currentForegroundBundleId];
    if (axBundle.length > 0) {
        return axBundle;
    }

    const AiOSPrivateAPI *api = AiOSGetPrivateAPI();
    if (api->SBSCopyFrontmostApplicationDisplayIdentifier) {
        CFStringRef bid = api->SBSCopyFrontmostApplicationDisplayIdentifier();
        if (bid) {
            NSString *result = CFBridgingRelease(bid);
            if (result.length > 0) return result;
        }
    }
    return nil;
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
