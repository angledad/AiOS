#import "AiOSRemoteViewController.h"
#import "AiOSAppRemoteFallback.h"
#import "AiOSConfig.h"
#import <notify.h>

typedef NS_ENUM(NSInteger, AiOSRemoteSection) {
    AiOSRemoteSectionStatus = 0,
    AiOSRemoteSectionKeyMap,
    AiOSRemoteSectionTuning,
    AiOSRemoteSectionLogs,
    AiOSRemoteSectionCount
};

@interface AiOSRemoteViewController ()
@property (nonatomic, assign) BOOL remoteEnabled;
@property (nonatomic, assign) BOOL remoteConnected;
@property (nonatomic, copy) NSString *bleEngineMode;
@property (nonatomic, copy) NSString *statusText;
@property (nonatomic, copy) NSString *peripheralName;
@property (nonatomic, copy) NSString *foregroundApp;
@property (nonatomic, assign) BOOL douyinCommentMode;
@property (nonatomic, assign) BOOL hongguoSeriesMode;
@property (nonatomic, assign) double edgeMargin;
@property (nonatomic, assign) double swipeDuration;
@property (nonatomic, assign) double commentScrollRatio;
@property (nonatomic, strong) NSArray<NSDictionary *> *remoteLogs;
@property (nonatomic, strong) NSArray<NSDictionary<NSString *, NSString *> *> *keyMapRows;
@property (nonatomic, strong, nullable) NSTimer *pollTimer;
@end

@implementation AiOSRemoteViewController

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"蓝牙遥控";
    self.navigationController.navigationBar.prefersLargeTitles = YES;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 52.0;

    AiOSConfig *cfg = [AiOSConfig sharedConfig];
    [cfg reload];
    self.remoteEnabled = cfg.remoteEnabled;
    self.edgeMargin = cfg.remoteEdgeMargin;
    self.swipeDuration = cfg.remoteSwipeDuration;
    self.commentScrollRatio = cfg.remoteCommentScrollRatio;
    self.bleEngineMode = @"daemon";
    self.statusText = @"正在查询守护进程蓝牙状态…";
    self.peripheralName = @"";
    self.foregroundApp = @"";
    self.remoteLogs = @[];

    self.keyMapRows = @[
        @{@"key": @"抖音/红果 · ↑ / ↓",  @"desc": @"刷视频切集 / 评论态上下翻评论"},
        @{@"key": @"抖音 · ← / →",       @"desc": @"图文左右切图 / 评论态防误触"},
        @{@"key": @"红果 · → / ←",       @"desc": @"推荐流左滑进系列 / 剧集内退回推荐"},
        @{@"key": @"抖音/红果 · OK",     @"desc": @"视频态暂停 / 评论态展开折叠回复"},
        @{@"key": @"抖音/红果 · 返回",    @"desc": @"红果剧集先退推荐 / 开关评论区"},
        @{@"key": @"抖音/红果 · 0x0A",   @"desc": @"随时打开 / 关闭评论区"},
        @{@"key": @"抖音/红果 · YouTube",@"desc": @"备用双击点赞（评论态关评论区）"},
        @{@"key": @"小说/其他 · ← / →",  @"desc": @"上一页 / 下一页（自动切换）"},
        @{@"key": @"全局 · 音量 / 静音",  @"desc": @"系统媒体音量 ±5% / 一键静音恢复"},
    ];

    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithTitle:@"清空"
                                         style:UIBarButtonItemStylePlain
                                        target:self
                                        action:@selector(clearLogsTapped)];

    UIRefreshControl *rc = [[UIRefreshControl alloc] init];
    [rc addTarget:self action:@selector(handlePullRefresh:) forControlEvents:UIControlEventValueChanged];
    self.refreshControl = rc;

    __weak typeof(self) weakSelf = self;
    [AiOSAppRemoteFallback shared].onLocalStateChanged = ^{
        [weakSelf syncLocalBleStateAndReload];
    };

    [self refreshState];
}

- (void)syncLocalBleStateAndReload {
    AiOSAppRemoteFallback *bridge = [AiOSAppRemoteFallback shared];
    self.remoteConnected = bridge.isFallbackConnected;
    if (bridge.localPeripheralName.length > 0) {
        self.peripheralName = bridge.localPeripheralName;
    }
    if (bridge.localStatusText.length > 0) {
        self.statusText = bridge.localStatusText;
    }
    [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:AiOSRemoteSectionStatus]
                  withRowAnimation:UITableViewRowAnimationNone];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self refreshState];
    [self.pollTimer invalidate];
    self.pollTimer = [NSTimer scheduledTimerWithTimeInterval:2.0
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
    __weak typeof(self) weakSelf = self;
    [[AiOSAppRemoteFallback shared] syncWithDaemonStatus:^(NSDictionary * _Nullable json) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        if (json) {
            AiOSAppRemoteFallback *bridge = [AiOSAppRemoteFallback shared];
            strongSelf.remoteEnabled = [json[@"enabled"] boolValue];
            strongSelf.remoteConnected = bridge.isFallbackConnected;
            strongSelf.bleEngineMode = [json[@"bleEngineMode"] isKindOfClass:[NSString class]] ? json[@"bleEngineMode"] : @"app_ble";
            strongSelf.statusText = bridge.localStatusText.length > 0
                ? bridge.localStatusText
                : ([json[@"statusText"] isKindOfClass:[NSString class]] ? json[@"statusText"] : @"");
            strongSelf.peripheralName = bridge.localPeripheralName.length > 0
                ? bridge.localPeripheralName
                : ([json[@"peripheralName"] isKindOfClass:[NSString class]] ? json[@"peripheralName"] : @"");
            strongSelf.foregroundApp = [json[@"foregroundApp"] isKindOfClass:[NSString class]] ? json[@"foregroundApp"] : @"";
            strongSelf.douyinCommentMode = [json[@"douyinCommentMode"] boolValue];
            strongSelf.hongguoSeriesMode = [json[@"hongguoSeriesMode"] boolValue];
            if ([json[@"edgeMargin"] isKindOfClass:[NSNumber class]]) {
                strongSelf.edgeMargin = [json[@"edgeMargin"] doubleValue];
            }
            if ([json[@"swipeDuration"] isKindOfClass:[NSNumber class]]) {
                strongSelf.swipeDuration = [json[@"swipeDuration"] doubleValue];
            }
            if ([json[@"commentScrollRatio"] isKindOfClass:[NSNumber class]]) {
                strongSelf.commentScrollRatio = [json[@"commentScrollRatio"] doubleValue];
            }
            if ([json[@"logs"] isKindOfClass:[NSArray class]]) {
                strongSelf.remoteLogs = json[@"logs"];
            }
        } else {
            strongSelf.remoteConnected = NO;
            strongSelf.statusText = @"守护进程未运行，请先在「控机桥」页启动后台守护进程";
        }
        [strongSelf.tableView reloadData];
    }];
}

#pragma mark - Controls

- (void)remoteSwitchChanged:(UISwitch *)sender {
    self.remoteEnabled = sender.isOn;
    AiOSConfig *cfg = [AiOSConfig sharedConfig];
    [cfg reload];
    cfg.remoteEnabled = sender.isOn;
    [cfg save];
    notify_post(kAiOSRemoteConfigDarwinName.UTF8String);

    [[AiOSAppRemoteFallback shared] applyConfigEnabled:sender.isOn];
    __weak typeof(self) weakSelf = self;
    [[AiOSAppRemoteFallback shared] postDaemonPath:@"/api/v1/remote/config"
                                              json:@{ @"enabled": @(sender.isOn) }
                                        completion:^(NSDictionary * _Nullable json) {
        (void)json;
        [weakSelf refreshState];
    }];
}

- (void)edgeSliderChanged:(UISlider *)slider {
    self.edgeMargin = (double)slider.value;
    UITableViewCell *cell = [self.tableView cellForRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:AiOSRemoteSectionTuning]];
    if (cell) {
        cell.textLabel.text = [NSString stringWithFormat:@"小说翻页距边缘：%d%%", (int)llround(self.edgeMargin * 100.0)];
    }
}

- (void)swipeSliderChanged:(UISlider *)slider {
    self.swipeDuration = (double)slider.value;
    UITableViewCell *cell = [self.tableView cellForRowAtIndexPath:[NSIndexPath indexPathForRow:1 inSection:AiOSRemoteSectionTuning]];
    if (cell) {
        cell.textLabel.text = [NSString stringWithFormat:@"抖音滑屏耗时：%.2fs", self.swipeDuration];
    }
}

- (void)commentSliderChanged:(UISlider *)slider {
    self.commentScrollRatio = (double)slider.value;
    UITableViewCell *cell = [self.tableView cellForRowAtIndexPath:[NSIndexPath indexPathForRow:2 inSection:AiOSRemoteSectionTuning]];
    if (cell) {
        cell.textLabel.text = [NSString stringWithFormat:@"评论翻页幅度：%d%%", (int)llround(self.commentScrollRatio * 100.0)];
    }
}

- (void)sliderDidFinishEditing:(UISlider *)slider {
    (void)slider;
    AiOSConfig *cfg = [AiOSConfig sharedConfig];
    [cfg reload];
    cfg.remoteEdgeMargin = self.edgeMargin;
    cfg.remoteSwipeDuration = self.swipeDuration;
    cfg.remoteCommentScrollRatio = self.commentScrollRatio;
    [cfg save];
    notify_post(kAiOSRemoteConfigDarwinName.UTF8String);

    [[AiOSAppRemoteFallback shared] postDaemonPath:@"/api/v1/remote/config"
                                              json:@{
                                                  @"edgeMargin": @(self.edgeMargin),
                                                  @"swipeDuration": @(self.swipeDuration),
                                                  @"commentScrollRatio": @(self.commentScrollRatio),
                                              }
                                        completion:nil];
}

- (void)clearLogsTapped {
    self.remoteLogs = @[];
    [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:AiOSRemoteSectionLogs]
                  withRowAnimation:UITableViewRowAnimationAutomatic];
    [[AiOSAppRemoteFallback shared] postDaemonPath:@"/api/v1/remote/clear-logs" json:@{} completion:nil];
}

#pragma mark - Table DataSource

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return AiOSRemoteSectionCount;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch (section) {
        case AiOSRemoteSectionStatus: return @"谷歌遥控器（常驻自动连接）";
        case AiOSRemoteSectionKeyMap: return @"按键映射（按前台 App 自动切换）";
        case AiOSRemoteSectionTuning: return @"手感微调";
        case AiOSRemoteSectionLogs: return @"最近遥控记录";
        default: return nil;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == AiOSRemoteSectionStatus) {
        return self.statusText;
    }
    return nil;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (section) {
        case AiOSRemoteSectionStatus: return 5;
        case AiOSRemoteSectionKeyMap: return (NSInteger)self.keyMapRows.count;
        case AiOSRemoteSectionTuning: return 3;
        case AiOSRemoteSectionLogs: return MAX(1, (NSInteger)self.remoteLogs.count);
        default: return 0;
    }
}

- (NSString *)friendlyEngineLabel {
    if (!self.remoteEnabled || [self.bleEngineMode isEqualToString:@"disabled"]) return @"已关闭";
    if ([self.bleEngineMode isEqualToString:@"app_ble"]) return @"App 静音保活 + 守护进程 AX";
    if ([self.bleEngineMode isEqualToString:@"waiting_app"]) return @"正在激活蓝牙监听…";
    return @"App 静音保活 + 守护进程 AX";
}

- (NSString *)friendlySceneLabel {
    if ([self.foregroundApp isEqualToString:@"com.ss.iphone.ugc.Aweme"]) {
        return self.douyinCommentMode ? @"抖音 · 评论态" : @"抖音 · 视频态";
    }
    if ([self.foregroundApp isEqualToString:@"com.phoenix.video"]) {
        if (self.douyinCommentMode) return @"红果短剧 · 评论态";
        return self.hongguoSeriesMode ? @"红果短剧 · 系列剧集" : @"红果短剧 · 推荐流";
    }
    if (self.foregroundApp.length > 0) {
        return [NSString stringWithFormat:@"通用小说模式 (%@)", self.foregroundApp];
    }
    return @"待命中（切去抖音/红果/小说自动识别）";
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == AiOSRemoteSectionStatus) {
        if (indexPath.row == 0) {
            UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            cell.textLabel.text = @"启用蓝牙遥控";
            cell.textLabel.font = [UIFont boldSystemFontOfSize:16];
            UISwitch *sw = [[UISwitch alloc] init];
            sw.on = self.remoteEnabled;
            [sw addTarget:self action:@selector(remoteSwitchChanged:) forControlEvents:UIControlEventValueChanged];
            cell.accessoryView = sw;
            return cell;
        }
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        if (indexPath.row == 1) {
            cell.textLabel.text = @"连接状态";
            if (!self.remoteEnabled) {
                cell.detailTextLabel.text = @"○ 已关闭";
                cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
            } else if (self.remoteConnected) {
                NSString *name = self.peripheralName.length > 0 ? self.peripheralName : @"Chromecast Remote";
                cell.detailTextLabel.text = [NSString stringWithFormat:@"● %@", name];
                cell.detailTextLabel.textColor = [UIColor systemGreenColor];
            } else {
                cell.detailTextLabel.text = @"○ 等待连接";
                cell.detailTextLabel.textColor = [UIColor systemOrangeColor];
            }
        } else if (indexPath.row == 2) {
            cell.textLabel.text = @"运行引擎";
            cell.detailTextLabel.text = [self friendlyEngineLabel];
            cell.detailTextLabel.font = [UIFont systemFontOfSize:13];
        } else if (indexPath.row == 3) {
            cell.textLabel.text = @"当前场景";
            cell.detailTextLabel.text = [self friendlySceneLabel];
            cell.detailTextLabel.font = [UIFont systemFontOfSize:13];
        } else {
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            cell.textLabel.text = @"立即扫描重连遥控器";
            cell.textLabel.textColor = [UIColor systemBlueColor];
            cell.textLabel.textAlignment = NSTextAlignmentCenter;
        }
        return cell;
    }

    if (indexPath.section == AiOSRemoteSectionKeyMap) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        NSDictionary *item = self.keyMapRows[(NSUInteger)indexPath.row];
        cell.textLabel.text = item[@"key"];
        cell.textLabel.font = [UIFont boldSystemFontOfSize:14];
        cell.detailTextLabel.text = item[@"desc"];
        cell.detailTextLabel.font = [UIFont systemFontOfSize:12.5];
        cell.detailTextLabel.adjustsFontSizeToFitWidth = YES;
        return cell;
    }

    if (indexPath.section == AiOSRemoteSectionTuning) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.textLabel.font = [UIFont systemFontOfSize:14];
        UISlider *slider = [[UISlider alloc] initWithFrame:CGRectMake(0, 0, 132, 30)];
        [slider addTarget:self action:@selector(sliderDidFinishEditing:) forControlEvents:(UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel)];

        if (indexPath.row == 0) {
            cell.textLabel.text = [NSString stringWithFormat:@"小说翻页距边缘：%d%%", (int)llround(self.edgeMargin * 100.0)];
            slider.minimumValue = 0.05f;
            slider.maximumValue = 0.30f;
            slider.value = (float)self.edgeMargin;
            [slider addTarget:self action:@selector(edgeSliderChanged:) forControlEvents:UIControlEventValueChanged];
        } else if (indexPath.row == 1) {
            cell.textLabel.text = [NSString stringWithFormat:@"抖音滑屏耗时：%.2fs", self.swipeDuration];
            slider.minimumValue = 0.08f;
            slider.maximumValue = 0.35f;
            slider.value = (float)self.swipeDuration;
            [slider addTarget:self action:@selector(swipeSliderChanged:) forControlEvents:UIControlEventValueChanged];
        } else {
            cell.textLabel.text = [NSString stringWithFormat:@"评论翻页幅度：%d%%", (int)llround(self.commentScrollRatio * 100.0)];
            slider.minimumValue = 0.20f;
            slider.maximumValue = 0.50f;
            slider.value = (float)self.commentScrollRatio;
            [slider addTarget:self action:@selector(commentSliderChanged:) forControlEvents:UIControlEventValueChanged];
        }
        cell.accessoryView = slider;
        return cell;
    }

    // Logs section
    UITableViewCell *logCell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    logCell.selectionStyle = UITableViewCellSelectionStyleNone;
    if (self.remoteLogs.count == 0) {
        logCell.textLabel.text = @"暂无遥控触发记录（连上遥控器后按任意键可在此测试）";
        logCell.textLabel.textColor = [UIColor secondaryLabelColor];
        logCell.textLabel.font = [UIFont systemFontOfSize:13];
        logCell.textLabel.numberOfLines = 0;
        return logCell;
    }

    NSDictionary *entry = self.remoteLogs[(NSUInteger)indexPath.row];
    NSDate *dt = [NSDate dateWithTimeIntervalSince1970:[entry[@"timestamp"] doubleValue]];
    static NSDateFormatter *fmt = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        fmt = [[NSDateFormatter alloc] init];
        fmt.dateFormat = @"HH:mm:ss";
    });
    logCell.textLabel.text = [NSString stringWithFormat:@"[%@] %@", entry[@"keyHex"] ?: @"--", entry[@"action"] ?: @""];
    logCell.textLabel.font = [UIFont monospacedSystemFontOfSize:13.0 weight:UIFontWeightMedium];
    logCell.textLabel.numberOfLines = 0;
    NSString *modeTag = [entry[@"commentMode"] boolValue] ? @" · 评论态" : @"";
    logCell.detailTextLabel.text = [NSString stringWithFormat:@"%@ · %@%@", [fmt stringFromDate:dt], entry[@"app"] ?: @"", modeTag];
    logCell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    return logCell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == AiOSRemoteSectionStatus && indexPath.row == 4) {
        [[AiOSAppRemoteFallback shared] triggerReconnectIfActive];
        __weak typeof(self) weakSelf = self;
        [[AiOSAppRemoteFallback shared] postDaemonPath:@"/api/v1/remote/reconnect" json:@{} completion:^(NSDictionary * _Nullable json) {
            (void)json;
            [weakSelf refreshState];
        }];
    }
}

@end
