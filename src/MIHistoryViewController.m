/*
 * MusicImporter - Import history view controller
 * Copyright (C) 2026 Katuneko
 * Licensed under the GNU General Public License v3.0 (see LICENSE).
 */

#import "MIHistoryViewController.h"
#import "MIHistoryManager.h"
#import "MIMediaBridge.h"
#import "MIDiagnosticsViewController.h"
#import "MIIslandToast.h"

@interface MIHistoryViewController () <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, strong, nullable) MILogger *logger;
@property (nonatomic, strong) dispatch_queue_t workQueue;
@property (nonatomic, strong, nullable) MISigningInfo *signingInfo;
@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) UILabel *emptyLabel;
@property (nonatomic, strong) NSMutableArray<MIHistoryEntry *> *entries;
@property (nonatomic, strong) NSDateFormatter *dateFormatter;
@property (nonatomic, strong) UIView *busyOverlay;
@end

@implementation MIHistoryViewController

- (instancetype)initWithLogger:(MILogger *)logger workQueue:(dispatch_queue_t)workQueue {
    return [self initWithLogger:logger workQueue:workQueue signingInfo:nil];
}

- (instancetype)initWithLogger:(MILogger *)logger
                     workQueue:(dispatch_queue_t)workQueue
                   signingInfo:(MISigningInfo *)signingInfo {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _logger = logger;
        _workQueue = workQueue ?: dispatch_queue_create("com.katuneko.musicimporter.history", DISPATCH_QUEUE_SERIAL);
        _signingInfo = signingInfo;
        _entries = [NSMutableArray array];
        _dateFormatter = [[NSDateFormatter alloc] init];
        _dateFormatter.dateFormat = @"yyyy/MM/dd HH:mm";
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"インポート履歴";
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];

    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"自己診断"
                                                                              style:UIBarButtonItemStylePlain
                                                                             target:self
                                                                             action:@selector(onTapDiagnostics:)];

    self.tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
    self.tableView.translatesAutoresizingMaskIntoConstraints = NO;
    self.tableView.dataSource = self;
    self.tableView.delegate = self;
    [self.view addSubview:self.tableView];

    self.emptyLabel = [[UILabel alloc] init];
    self.emptyLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.emptyLabel.text = @"インポート履歴はありません";
    self.emptyLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
    self.emptyLabel.textColor = [UIColor secondaryLabelColor];
    self.emptyLabel.textAlignment = NSTextAlignmentCenter;
    [self.view addSubview:self.emptyLabel];

    self.busyOverlay = [[UIView alloc] init];
    self.busyOverlay.translatesAutoresizingMaskIntoConstraints = NO;
    self.busyOverlay.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.35];
    self.busyOverlay.hidden = YES;

    UIView *card = [[UIView alloc] init];
    card.translatesAutoresizingMaskIntoConstraints = NO;
    card.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    card.layer.cornerRadius = 14.0;
    UIActivityIndicatorView *sp = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleLarge];
    sp.translatesAutoresizingMaskIntoConstraints = NO;
    [sp startAnimating];
    UILabel *bl = [[UILabel alloc] init];
    bl.translatesAutoresizingMaskIntoConstraints = NO;
    bl.text = @"削除中...";
    bl.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
    bl.textColor = [UIColor labelColor];
    [card addSubview:sp];
    [card addSubview:bl];
    [self.busyOverlay addSubview:card];
    [self.view addSubview:self.busyOverlay];

    [NSLayoutConstraint activateConstraints:@[
        [self.tableView.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [self.tableView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.tableView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.tableView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],

        [self.emptyLabel.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [self.emptyLabel.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor],

        [self.busyOverlay.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [self.busyOverlay.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.busyOverlay.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.busyOverlay.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],

        [card.centerXAnchor constraintEqualToAnchor:self.busyOverlay.centerXAnchor],
        [card.centerYAnchor constraintEqualToAnchor:self.busyOverlay.centerYAnchor],
        [sp.topAnchor constraintEqualToAnchor:card.topAnchor constant:20.0],
        [sp.centerXAnchor constraintEqualToAnchor:card.centerXAnchor],
        [bl.topAnchor constraintEqualToAnchor:sp.bottomAnchor constant:12.0],
        [bl.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:24.0],
        [bl.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-24.0],
        [bl.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-18.0]
    ]];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self reloadHistory];
}

- (void)reloadHistory {
    NSArray<MIHistoryEntry *> *loaded = [MIHistoryManager loadEntriesFromPath:[MIHistoryManager defaultHistoryFilePath]];
    self.entries = [loaded mutableCopy];
    self.emptyLabel.hidden = (self.entries.count > 0);
    self.tableView.hidden = (self.entries.count == 0);
    [self.tableView reloadData];
}

- (void)onTapDiagnostics:(id)sender {
    (void)sender;
    MIDiagnosticsViewController *vc = [[MIDiagnosticsViewController alloc] initWithSigningInfo:self.signingInfo
                                                                                     workQueue:self.workQueue];
    [self.navigationController pushViewController:vc animated:YES];
}

#pragma mark - UITableViewDataSource & Delegate

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView;
    (void)section;
    return (NSInteger)self.entries.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *const kCellID = @"HistoryCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:kCellID];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:kCellID];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
    }
    MIHistoryEntry *e = self.entries[(NSUInteger)indexPath.row];
    cell.textLabel.text = e.title;
    cell.textLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
    cell.detailTextLabel.text = [NSString stringWithFormat:@"%@  •  %@",
                                 e.artist.length ? e.artist : @"不明なアーティスト",
                                 [self.dateFormatter stringFromDate:[e importedDate]]];
    cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    return cell;
}

- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView
trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView;
    MIHistoryEntry *entry = self.entries[(NSUInteger)indexPath.row];
    UIContextualAction *delAction = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleDestructive
                                                                            title:@"削除"
                                                                          handler:^(UIContextualAction *action, UIView *sourceView, void (^completionHandler)(BOOL)) {
        (void)action;
        (void)sourceView;
        NSString *msg = [NSString stringWithFormat:
                         @"「%@」をミュージックライブラリとストレージから削除しますか？\n（削除前にライブラリのバックアップを自動保存します）",
                         entry.title];
        UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"削除の確認"
                                                                    message:msg
                                                             preferredStyle:UIAlertControllerStyleAlert];
        [ac addAction:[UIAlertAction actionWithTitle:@"キャンセル" style:UIAlertActionStyleCancel handler:^(UIAlertAction *a) {
            (void)a;
            completionHandler(NO);
        }]];
        [ac addAction:[UIAlertAction actionWithTitle:@"削除" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
            (void)a;
            [self performDeleteForEntry:entry atIndexPath:indexPath completion:completionHandler];
        }]];
        [self presentViewController:ac animated:YES completion:nil];
    }];
    UISwipeActionsConfiguration *cfg = [UISwipeActionsConfiguration configurationWithActions:@[ delAction ]];
    cfg.performsFirstActionWithFullSwipe = NO;
    return cfg;
}

- (void)performDeleteForEntry:(MIHistoryEntry *)entry
                  atIndexPath:(NSIndexPath *)indexPath
                   completion:(void (^)(BOOL))completionHandler {
    self.busyOverlay.hidden = NO;
    self.navigationItem.hidesBackButton = YES;
    self.navigationItem.rightBarButtonItem.enabled = NO;

    dispatch_async(self.workQueue, ^{
        BOOL siriGuide = NO;
        NSError *err = nil;
        BOOL ok = [MIMediaBridge deleteHistoryEntry:entry
                                             logger:self.logger
                                    outSiriGuidance:&siriGuide
                                              error:&err];
        dispatch_async(dispatch_get_main_queue(), ^{
            self.busyOverlay.hidden = YES;
            self.navigationItem.hidesBackButton = NO;
            self.navigationItem.rightBarButtonItem.enabled = YES;

            if (ok) {
                completionHandler(YES);
                [self reloadHistory];
                [MIIslandToast showType:MIIslandToastTypeSuccess
                                  title:@"削除しました"
                                message:@"ミュージックアプリを開き直すと変更が反映されます。"];
            } else {
                completionHandler(NO);
                NSString *msg = siriGuide
                    ? @"設定でSiriをオンにしてからもう一度お試しください。\n改善しない場合は、しばらく待ってから再度お試しください。"
                    : (err.localizedDescription ?: @"削除に失敗しました。もう一度お試しください。");
                [MIIslandToast showType:MIIslandToastTypeError
                                  title:@"削除できませんでした"
                                message:msg];
                (void)indexPath;
            }
        });
    });
}

@end
