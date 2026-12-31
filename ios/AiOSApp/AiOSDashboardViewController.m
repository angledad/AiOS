#import "AiOSDashboardViewController.h"
#import "AiOSConfig.h"
#import "AiOSDaemonLauncher.h"

typedef NS_ENUM(NSInteger, AiOSSection) {
    AiOSSectionService = 0,
    AiOSSectionPairing,
    AiOSSectionSafety,
    AiOSSectionLogs,
    AiOSSectionCount
};

@interface AiOSDashboardViewController ()
@property (nonatomic, assign) BOOL daemonRunning;
@property (nonatomic, copy) NSString *wifiAddress;
@property (nonatomic, strong) NSArray<NSDictionary *> *recentActions;
@property (nonatomic, strong, nullable) NSTimer *pollTimer;
@end

@implementation AiOSDashboardViewController

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"AiOS 控机桥";
    self.navigationController.navigationBar.prefersLargeTitles = YES;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 52.0;

    UIRefreshControl *rc = [[UIRefreshControl alloc] init];
    [rc addTarget:self action:@selector(handlePullRefresh:) forControlEvents:UIControlEventValueChanged];
    self.refreshControl = rc;

    [self refreshState];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self refreshState];
    [self.pollTimer invalidate];
    self.pollTimer = [NSTimer scheduledTimerWithTimeInterval:2.5
                                                      target:self
                                                    selector:@selector(refreshState)
                                                    userInfo:nil
                                                     repeats:YES];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self.pollTimer invalidate];
    self.pollTimer = nil;
}

- (void)handlePullRefresh:(UIRefreshControl *)sender {
    [self refreshState];
    [sender endRefreshing];
}

- (void)refreshState {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        AiOSConfig *cfg = [AiOSConfig sharedConfig];
        [cfg reload];
        AiOSDaemonLauncher *launcher = [AiOSDaemonLauncher sharedLauncher];
        BOOL running = [launcher isDaemonRunning];
        NSString *ip = [launcher wifiIPAddress] ?: @"未连接 Wi-Fi（可走 USB）";
        NSArray *actions = [cfg recentActions];
        if (actions.count > 15) {
            actions = [actions subarrayWithRange:NSMakeRange(0, 15)];
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            self.daemonRunning = running;
            self.wifiAddress = ip;
            self.recentActions = actions;
            [self.tableView reloadData];
        });
    });
}

#pragma mark - Table DataSource

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return AiOSSectionCount;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch (section) {
        case AiOSSectionService: return [NSString stringWithFormat:@"后台守护进程 (v%@)", kAiOSVersion];
        case AiOSSectionPairing: return @"Antigravity 配对";
        case AiOSSectionSafety: return @"安全护栏与通知";
        case AiOSSectionLogs: return @"最近操作记录";
        default: return nil;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == AiOSSectionService) {
        return @"守护进程启动后即使划掉 App 也会持续在后台运行；仅在手机彻底重启后需要打开一次 AiOS 重新拉起。";
    }
    if (section == AiOSSectionPairing) {
        return @"在电脑端运行配对命令或在 Web 监视台输入上方 6 位配对码即可完成绑定。";
    }
    return nil;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (section) {
        case AiOSSectionService: return 3;
        case AiOSSectionPairing: return 3;
        case AiOSSectionSafety: return 3;
        case AiOSSectionLogs: return MAX(1, (NSInteger)self.recentActions.count);
        default: return 0;
    }
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    AiOSConfig *cfg = [AiOSConfig sharedConfig];
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;

    if (indexPath.section == AiOSSectionService) {
        if (indexPath.row == 0) {
            cell.textLabel.text = @"守护进程状态";
            cell.detailTextLabel.text = self.daemonRunning ? @"● 运行中" : @"○ 已停止";
            cell.detailTextLabel.textColor = self.daemonRunning ? [UIColor systemGreenColor] : [UIColor systemOrangeColor];
        } else if (indexPath.row == 1) {
            cell.textLabel.text = @"本机地址";
            cell.detailTextLabel.text = [NSString stringWithFormat:@"%@:%u", self.wifiAddress ?: @"-", cfg.port];
        } else {
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            cell.textLabel.text = self.daemonRunning ? @"停止守护进程" : @"启动后台守护进程";
            cell.textLabel.textColor = self.daemonRunning ? [UIColor systemRedColor] : [UIColor systemBlueColor];
            cell.textLabel.textAlignment = NSTextAlignmentCenter;
        }
        return cell;
    }

    if (indexPath.section == AiOSSectionPairing) {
        if (indexPath.row == 0) {
            cell.textLabel.text = @"绑定状态";
            if (cfg.pairedToken.length > 0) {
                cell.detailTextLabel.text = [NSString stringWithFormat:@"已绑定 (%@)", cfg.pairedClientName ?: @"PC"];
                cell.detailTextLabel.textColor = [UIColor systemGreenColor];
            } else {
                cell.detailTextLabel.text = @"未配对";
                cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
            }
        } else if (indexPath.row == 1) {
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            NSTimeInterval remain = cfg.pairingPinExpiresAt - [[NSDate date] timeIntervalSince1970];
            if (cfg.pairingPin.length == 6 && remain > 0) {
                cell.textLabel.text = [NSString stringWithFormat:@"配对码: %@（剩余 %lds）", cfg.pairingPin, (long)remain];
                cell.textLabel.font = [UIFont monospacedSystemFontOfSize:17.0 weight:UIFontWeightSemibold];
                cell.detailTextLabel.text = @"刷新";
            } else {
                cell.textLabel.text = @"生成 6 位配对码";
                cell.textLabel.textColor = [UIColor systemBlueColor];
            }
        } else {
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            cell.textLabel.text = @"撤销当前配对（强制断开）";
            cell.textLabel.textColor = [UIColor systemRedColor];
        }
        return cell;
    }

    if (indexPath.section == AiOSSectionSafety) {
        UISwitch *sw = [[UISwitch alloc] init];
        sw.tag = indexPath.row;
        [sw addTarget:self action:@selector(handleSafetySwitch:) forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = sw;

        if (indexPath.row == 0) {
            cell.textLabel.text = @"紧急停止（熔断所有 AI 操作）";
            cell.textLabel.textColor = cfg.emergencyStopped ? [UIColor systemRedColor] : [UIColor labelColor];
            sw.onTintColor = [UIColor systemRedColor];
            sw.on = cfg.emergencyStopped;
        } else if (indexPath.row == 1) {
            cell.textLabel.text = @"分层智能安全护栏";
            sw.on = cfg.guardrailsEnabled;
        } else {
            cell.textLabel.text = @"控机状态本地通知";
            sw.on = cfg.notificationsEnabled;
        }
        return cell;
    }

    // Logs section
    UITableViewCell *logCell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    logCell.selectionStyle = UITableViewCellSelectionStyleNone;
    if (self.recentActions.count == 0) {
        logCell.textLabel.text = @"暂无操作记录";
        logCell.textLabel.textColor = [UIColor secondaryLabelColor];
        return logCell;
    }
    NSDictionary *entry = self.recentActions[(NSUInteger)indexPath.row];
    NSDate *dt = [NSDate dateWithTimeIntervalSince1970:[entry[@"timestamp"] doubleValue]];
    static NSDateFormatter *fmt = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        fmt = [[NSDateFormatter alloc] init];
        fmt.dateFormat = @"HH:mm:ss";
    });
    logCell.textLabel.text = [NSString stringWithFormat:@"[%@] %@", entry[@"action"] ?: @"", entry[@"detail"] ?: @""];
    logCell.textLabel.font = [UIFont monospacedSystemFontOfSize:13.0 weight:UIFontWeightMedium];
    logCell.detailTextLabel.text = [NSString stringWithFormat:@"%@ · %@", [fmt stringFromDate:dt], entry[@"status"] ?: @"ok"];
    logCell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    return logCell;
}

#pragma mark - Interactions

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    AiOSConfig *cfg = [AiOSConfig sharedConfig];
    AiOSDaemonLauncher *launcher = [AiOSDaemonLauncher sharedLauncher];

    if (indexPath.section == AiOSSectionService && indexPath.row == 2) {
        if (self.daemonRunning) {
            [launcher stopDaemon];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(400 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
                [self refreshState];
            });
        } else {
            NSError *err = nil;
            BOOL ok = [launcher startDaemonWithError:&err];
            if (!ok) {
                [self showAlertTitle:@"启动失败" message:err.localizedDescription ?: @"请确认应用已通过巨魔安装"];
            }
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(500 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
                [self refreshState];
            });
        }
        return;
    }

    if (indexPath.section == AiOSSectionPairing && indexPath.row == 1) {
        NSString *pin = [cfg generatePairingPin];
        if (!self.daemonRunning) {
            [launcher startDaemonWithError:nil];
        }
        [self refreshState];
        [self showAlertTitle:@"6 位配对码已生成"
                     message:[NSString stringWithFormat:@"配对码：%@\n有效时间 5 分钟，请在电脑端输入绑定。", pin]];
        return;
    }

    if (indexPath.section == AiOSSectionPairing && indexPath.row == 2) {
        [cfg revokePairing];
        [cfg recordAction:@"revoke_pairing" detail:@"Cleared by user in AiOS app" status:@"ok"];
        [self refreshState];
        return;
    }
}

- (void)handleSafetySwitch:(UISwitch *)sender {
    AiOSConfig *cfg = [AiOSConfig sharedConfig];
    [cfg reload];
    if (sender.tag == 0) {
        cfg.emergencyStopped = sender.isOn;
        [cfg recordAction:@"emergency_stop" detail:(sender.isOn ? @"Enabled on phone" : @"Cleared on phone") status:@"ok"];
    } else if (sender.tag == 1) {
        cfg.guardrailsEnabled = sender.isOn;
    } else if (sender.tag == 2) {
        cfg.notificationsEnabled = sender.isOn;
    }
    [cfg save];
    [self refreshState];
}

- (void)showAlertTitle:(NSString *)title message:(NSString *)message {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:title
                                                                message:message
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

@end
