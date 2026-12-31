#import "AppDelegate.h"
#import "AiOSConfig.h"
#import "AiOSDaemonLauncher.h"
#import "AiOSDashboardViewController.h"
#import <UserNotifications/UserNotifications.h>
#import <notify.h>

static NSString *const kAiOSNotifCategory = @"AIOS_CONTROL_CATEGORY";
static NSString *const kAiOSActionEmergencyStop = @"AIOS_EMERGENCY_STOP";

@interface AppDelegate () <UNUserNotificationCenterDelegate>
@property (nonatomic, assign) int darwinNotifyToken;
@property (nonatomic, strong, nullable) AiOSDashboardViewController *dashboard;
@end

@implementation AppDelegate

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    self.window = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    self.dashboard = [[AiOSDashboardViewController alloc] init];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:self.dashboard];
    self.window.rootViewController = nav;
    [self.window makeKeyAndVisible];

    [self setupNotifications];
    [self registerDaemonNotificationBridge];

    // Auto-ensure background daemon is running and matches current app version (auto-upgrades old daemon).
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        [[AiOSDaemonLauncher sharedLauncher] ensureLatestDaemonRunningWithError:nil];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(600 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
            [self.dashboard refreshState];
        });
    });

    return YES;
}

- (void)applicationWillEnterForeground:(UIApplication *)application {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        [[AiOSDaemonLauncher sharedLauncher] ensureLatestDaemonRunningWithError:nil];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(600 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
            [self.dashboard refreshState];
        });
    });
}

- (void)setupNotifications {
    UNUserNotificationCenter *center = [UNUserNotificationCenter currentNotificationCenter];
    center.delegate = self;

    UNNotificationAction *stopAction = [UNNotificationAction actionWithIdentifier:kAiOSActionEmergencyStop
                                                                            title:@"立即急停断开"
                                                                          options:UNNotificationActionOptionDestructive];
    UNNotificationCategory *category = [UNNotificationCategory categoryWithIdentifier:kAiOSNotifCategory
                                                                              actions:@[stopAction]
                                                                    intentIdentifiers:@[]
                                                                              options:UNNotificationCategoryOptionNone];
    [center setNotificationCategories:[NSSet setWithObject:category]];
    [center requestAuthorizationWithOptions:(UNAuthorizationOptionAlert | UNAuthorizationOptionSound)
                          completionHandler:^(BOOL granted, NSError * _Nullable error) {
        (void)granted;
        (void)error;
    }];
}

- (void)registerDaemonNotificationBridge {
    __weak typeof(self) weakSelf = self;
    notify_register_dispatch(kAiOSNotifyDarwinName.UTF8String, &_darwinNotifyToken, dispatch_get_main_queue(), ^(int token) {
        (void)token;
        [weakSelf deliverPendingDaemonNotification];
    });
}

- (void)deliverPendingDaemonNotification {
    NSData *data = [NSData dataWithContentsOfFile:kAiOSNotifyEventPath];
    if (!data) return;
    NSDictionary *payload = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![payload isKindOfClass:[NSDictionary class]]) return;

    UNMutableNotificationContent *content = [[UNMutableNotificationContent alloc] init];
    content.title = payload[@"title"] ?: @"AiOS";
    content.body = payload[@"body"] ?: @"";
    content.categoryIdentifier = kAiOSNotifCategory;

    UNNotificationRequest *req = [UNNotificationRequest requestWithIdentifier:[[NSUUID UUID] UUIDString]
                                                                      content:content
                                                                      trigger:nil];
    [[UNUserNotificationCenter currentNotificationCenter] addNotificationRequest:req withCompletionHandler:nil];
    [self.dashboard refreshState];
}

- (void)userNotificationCenter:(UNUserNotificationCenter *)center
       willPresentNotification:(UNNotification *)notification
         withCompletionHandler:(void (^)(UNNotificationPresentationOptions))completionHandler {
    completionHandler(UNNotificationPresentationOptionBanner | UNNotificationPresentationOptionList);
}

- (void)userNotificationCenter:(UNUserNotificationCenter *)center
didReceiveNotificationResponse:(UNNotificationResponse *)response
         withCompletionHandler:(void (^)(void))completionHandler {
    if ([response.actionIdentifier isEqualToString:kAiOSActionEmergencyStop]) {
        AiOSConfig *cfg = [AiOSConfig sharedConfig];
        [cfg reload];
        cfg.emergencyStopped = YES;
        [cfg save];
        [cfg recordAction:@"emergency_stop" detail:@"Triggered from notification action" status:@"ok"];
        [self.dashboard refreshState];
    }
    completionHandler();
}

@end
