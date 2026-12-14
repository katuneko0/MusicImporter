/*
 * MusicImporter - Read-only self-diagnostics screen
 * Copyright (C) 2026 Katuneko
 * Licensed under the GNU General Public License v3.0 (see LICENSE).
 */

#import "MIDiagnosticsViewController.h"
#import "MIDiagnostics.h"
#import "MIMediaBridge.h"
#import "MIIslandToast.h"

@interface MIDiagnosticsViewController () <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, strong, nullable) MISigningInfo *signingInfo;
@property (nonatomic, strong) dispatch_queue_t workQueue;
@property (nonatomic, strong, nullable) MIDiagnosticsReport *report;
@property (nonatomic, strong) NSMutableSet<NSNumber *> *selectedCandidatePIDs;
@property (nonatomic, assign) BOOL isLoading;

@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) UIBarButtonItem *refreshButton;
@property (nonatomic, strong) UIView *bottomBarView;
@property (nonatomic, strong) UIButton *exportCopyButton;
@property (nonatomic, strong) UIButton *shareButton;
@end

@implementation MIDiagnosticsViewController

- (instancetype)init {
    return [self initWithSigningInfo:nil workQueue:nil];
}

- (instancetype)initWithSigningInfo:(MISigningInfo *)signingInfo
                          workQueue:(dispatch_queue_t)workQueue {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _signingInfo = signingInfo;
        _workQueue = workQueue ?: dispatch_queue_create("com.katuneko.musicimporter.diagnostics", DISPATCH_QUEUE_SERIAL);
        _selectedCandidatePIDs = [NSMutableSet set];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"自己診断";
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];

    self.refreshButton = [[UIBarButtonItem alloc] initWithTitle:@"再診断"
                                                          style:UIBarButtonItemStylePlain
                                                         target:self
                                                         action:@selector(onTapRefresh:)];
    self.navigationItem.rightBarButtonItem = self.refreshButton;

    self.tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
    self.tableView.translatesAutoresizingMaskIntoConstraints = NO;
    self.tableView.dataSource = self;
    self.tableView.delegate = self;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 56.0;
    [self.view addSubview:self.tableView];

    self.bottomBarView = [[UIView alloc] init];
    self.bottomBarView.translatesAutoresizingMaskIntoConstraints = NO;
    self.bottomBarView.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];

    UIView *topLine = [[UIView alloc] init];
    topLine.translatesAutoresizingMaskIntoConstraints = NO;
    topLine.backgroundColor = [UIColor separatorColor];
    [self.bottomBarView addSubview:topLine];

    UIButtonConfiguration *copyCfg = [UIButtonConfiguration tintedButtonConfiguration];
    copyCfg.title = @"コピー";
    copyCfg.cornerStyle = UIButtonConfigurationCornerStyleMedium;
    copyCfg.contentInsets = NSDirectionalEdgeInsetsMake(12, 12, 12, 12);
    self.exportCopyButton = [UIButton buttonWithConfiguration:copyCfg primaryAction:nil];
    [self.exportCopyButton addTarget:self action:@selector(onTapCopy:) forControlEvents:UIControlEventTouchUpInside];

    UIButtonConfiguration *shareCfg = [UIButtonConfiguration filledButtonConfiguration];
    shareCfg.title = @"共有";
    shareCfg.cornerStyle = UIButtonConfigurationCornerStyleMedium;
    shareCfg.contentInsets = NSDirectionalEdgeInsetsMake(12, 12, 12, 12);
    self.shareButton = [UIButton buttonWithConfiguration:shareCfg primaryAction:nil];
    [self.shareButton addTarget:self action:@selector(onTapShare:) forControlEvents:UIControlEventTouchUpInside];

    UIStackView *barStack = [[UIStackView alloc] initWithArrangedSubviews:@[ self.exportCopyButton, self.shareButton ]];
    barStack.translatesAutoresizingMaskIntoConstraints = NO;
    barStack.axis = UILayoutConstraintAxisHorizontal;
    barStack.spacing = 12.0;
    barStack.distribution = UIStackViewDistributionFillEqually;
    [self.bottomBarView addSubview:barStack];
    [self.view addSubview:self.bottomBarView];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [self.bottomBarView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.bottomBarView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.bottomBarView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],

        [topLine.topAnchor constraintEqualToAnchor:self.bottomBarView.topAnchor],
        [topLine.leadingAnchor constraintEqualToAnchor:self.bottomBarView.leadingAnchor],
        [topLine.trailingAnchor constraintEqualToAnchor:self.bottomBarView.trailingAnchor],
        [topLine.heightAnchor constraintEqualToConstant:0.5],

        [barStack.topAnchor constraintEqualToAnchor:self.bottomBarView.topAnchor constant:12.0],
        [barStack.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:16.0],
        [barStack.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-16.0],
        [barStack.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-10.0],

        [self.tableView.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [self.tableView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.tableView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.tableView.bottomAnchor constraintEqualToAnchor:self.bottomBarView.topAnchor]
    ]];

    [self runDiagnostics];
}

- (void)runDiagnostics {
    [self runDiagnosticsWithCompletion:nil];
}

- (void)runDiagnosticsWithCompletion:(void (^ _Nullable)(void))completion {
    if (self.isLoading) return;
    self.isLoading = YES;
    [self.selectedCandidatePIDs removeAllObjects];
    [self updateActionStates];
    [self.tableView reloadData];

    MISigningInfo *signing = self.signingInfo;
    dispatch_async(self.workQueue, ^{
        MIDiagnosticsReport *rep = [MIMediaBridge runReadOnlyDiagnosticsWithSigningInfo:signing];
        dispatch_async(dispatch_get_main_queue(), ^{
            self.report = rep;
            self.isLoading = NO;
            [self updateActionStates];
            [self.tableView reloadData];
            if (completion) completion();
        });
    });
}

- (NSArray<MIDetectedCandidateItem *> *)selectedRestorableCandidates {
    if (!self.report || !self.report.detectedCandidates.count) return @[];
    NSMutableArray<MIDetectedCandidateItem *> *picked = [NSMutableArray array];
    for (MIDetectedCandidateItem *c in self.report.detectedCandidates) {
        if (!c.alreadyInHistory && [self.selectedCandidatePIDs containsObject:@(c.itemPID)]) {
            [picked addObject:c];
        }
    }
    return [picked copy];
}

- (void)onTapRestoreSelected:(id)sender {
    (void)sender;
    if (self.isLoading) return;
    NSArray<MIDetectedCandidateItem *> *picked = [self selectedRestorableCandidates];
    if (!picked.count) return;

    NSString *msg = [NSString stringWithFormat:
                     @"選択した %lu 曲をインポート履歴に復元しますか？\n"
                     @"（アプリ内の履歴のみを更新し、データベースには書き込みません。\n"
                     @"なお、履歴から削除するとライブラリDB行と音声ファイルも削除されます。）",
                     (unsigned long)picked.count];
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"履歴の復元"
                                                                message:msg
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"キャンセル" style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:@"復元する" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        (void)a;
        self.isLoading = YES;
        [self updateActionStates];
        dispatch_async(self.workQueue, ^{
            NSUInteger added = 0;
            NSError *err = nil;
            BOOL ok = [MIMediaBridge restoreDiagnosticCandidates:picked outAddedCount:&added error:&err];
            dispatch_async(dispatch_get_main_queue(), ^{
                self.isLoading = NO;
                if (!ok) {
                    [self updateActionStates];
                    [MIIslandToast showType:MIIslandToastTypeError
                                      title:@"復元に失敗しました"
                                    message:(err.localizedDescription ?: @"履歴ファイルの更新に失敗しました。")];
                    return;
                }
                [self runDiagnosticsWithCompletion:^{
                    [MIIslandToast showType:MIIslandToastTypeSuccess
                                      title:@"履歴に復元しました"
                                    message:[NSString stringWithFormat:@"%lu 曲をインポート履歴に復元しました。", (unsigned long)added]];
                }];
            });
        });
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)updateActionStates {
    BOOL ready = (!self.isLoading && self.report != nil);
    self.refreshButton.enabled = !self.isLoading;
    self.exportCopyButton.enabled = ready;
    self.shareButton.enabled = ready;
}

- (void)onTapRefresh:(id)sender {
    (void)sender;
    [self runDiagnostics];
}

- (void)onTapCopy:(id)sender {
    (void)sender;
    if (!self.report) return;
    [UIPasteboard generalPasteboard].string = [self.report formattedReportText];
    [MIIslandToast showType:MIIslandToastTypeSuccess
                      title:@"コピーしました"
                    message:@"診断結果をクリップボードにコピーしました。"];
}

- (void)onTapShare:(id)sender {
    if (!self.report) return;
    NSString *text = [self.report formattedReportText];
    UIActivityViewController *avc = [[UIActivityViewController alloc] initWithActivityItems:@[ text ]
                                                                       applicationActivities:nil];
    if (avc.popoverPresentationController) {
        UIView *anchor = [sender isKindOfClass:[UIView class]] ? (UIView *)sender : self.shareButton;
        avc.popoverPresentationController.sourceView = anchor;
        avc.popoverPresentationController.sourceRect = anchor.bounds;
    }
    [self presentViewController:avc animated:YES completion:nil];
}

#pragma mark - UITableViewDataSource & Delegate

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    (void)tableView;
    return 4;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    (void)tableView;
    if (section == 0) return @"署名情報";
    if (section == 1) return @"ライブラリDB接続";
    if (section == 2) {
        NSUInteger count = self.report ? self.report.trackItems.count : 0;
        return self.report
            ? [NSString stringWithFormat:@"取り込み済み曲の状態 (%lu件)", (unsigned long)count]
            : @"取り込み済み曲の状態";
    }
    NSUInteger candCount = self.report ? self.report.detectedCandidates.count : 0;
    return (self.report && self.report.dbReachable)
        ? [NSString stringWithFormat:@"DBから検出した取り込み候補 (%lu件)", (unsigned long)candCount]
        : @"DBから検出した取り込み候補";
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    (void)tableView;
    if (section == 1) {
        return @"この診断は読み取り専用で実行されます。データベースの変更・修復やバックアップ作成は行いません。";
    }
    return nil;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView;
    if (section == 0) return 2;
    if (section == 1) {
        if (self.isLoading || !self.report) return 1;
        return (!self.report.dbReachable && self.report.dbErrorMessage.length) ? 2 : 1;
    }
    if (section == 2) {
        if (self.isLoading || !self.report) return 1;
        return (NSInteger)MAX((NSUInteger)1, self.report.trackItems.count);
    }
    // Section 3: DBから検出した取り込み候補
    if (self.isLoading || !self.report || !self.report.dbReachable || self.report.detectedCandidates.count == 0) {
        return 1;
    }
    // Row 0 = notice text, Rows 1..N = candidates, Row N+1 = restore button
    return (NSInteger)(self.report.detectedCandidates.count + 2);
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"DiagValueCell"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"DiagValueCell"];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
        }
        cell.textLabel.numberOfLines = 1;
        cell.detailTextLabel.numberOfLines = 0;

        if (indexPath.row == 0) {
            cell.textLabel.text = @"署名種別";
            cell.detailTextLabel.text = self.report
                ? self.report.signingDisplayLabel
                : @"確認中...";
        } else {
            cell.textLabel.text = @"プロファイル有効期限";
            cell.detailTextLabel.text = self.report
                ? self.report.expirationDisplayText
                : @"確認中...";
        }
        return cell;
    }

    if (indexPath.section == 1) {
        if (self.isLoading || !self.report) {
            UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            cell.textLabel.text = @"確認中...";
            cell.textLabel.textColor = [UIColor secondaryLabelColor];
            UIActivityIndicatorView *sp = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
            [sp startAnimating];
            cell.accessoryView = sp;
            return cell;
        }
        if (indexPath.row == 0) {
            UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            cell.textLabel.text = @"状態";
            cell.detailTextLabel.text = [self.report dbConnectionStatusText];
            cell.detailTextLabel.textColor = self.report.dbReachable
                ? [UIColor secondaryLabelColor]
                : [UIColor systemRedColor];
            return cell;
        } else {
            UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            cell.textLabel.numberOfLines = 0;
            cell.textLabel.font = [UIFont systemFontOfSize:13];
            cell.textLabel.textColor = [UIColor systemRedColor];
            cell.textLabel.text = [NSString stringWithFormat:@"エラー: %@", self.report.dbErrorMessage ?: @"不明なエラー"];
            return cell;
        }
    }

    if (indexPath.section == 2) {
        if (self.isLoading || !self.report) {
            UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            cell.textLabel.text = @"読み込み中...";
            cell.textLabel.textColor = [UIColor secondaryLabelColor];
            return cell;
        }

        if (self.report.trackItems.count == 0) {
            UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            cell.textLabel.text = @"取り込み履歴はありません";
            cell.textLabel.textColor = [UIColor secondaryLabelColor];
            return cell;
        }

        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"DiagTrackCell"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"DiagTrackCell"];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
        }
        MIDiagnosticTrackItem *item = self.report.trackItems[(NSUInteger)indexPath.row];
        NSString *title = item.title.length ? item.title : @"無題";
        NSString *artist = item.artist.length ? item.artist : @"不明なアーティスト";
        cell.textLabel.text = [NSString stringWithFormat:@"%@ / %@", title, artist];
        cell.textLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
        cell.textLabel.numberOfLines = 0;
        cell.textLabel.textColor = [UIColor labelColor];

        cell.detailTextLabel.text = [item statusSummaryLine];
        cell.detailTextLabel.font = [UIFont systemFontOfSize:13];
        cell.detailTextLabel.numberOfLines = 0;
        cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
        return cell;
    }

    // Section 3: DBから検出した取り込み候補
    if (self.isLoading || !self.report) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.textLabel.text = @"読み込み中...";
        cell.textLabel.textColor = [UIColor secondaryLabelColor];
        return cell;
    }
    if (!self.report.dbReachable) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.textLabel.text = @"DBに到達できないため検出できません";
        cell.textLabel.textColor = [UIColor secondaryLabelColor];
        cell.textLabel.numberOfLines = 0;
        return cell;
    }
    NSUInteger candCount = self.report.detectedCandidates.count;
    if (candCount == 0) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.textLabel.text = @"検出された候補はありません";
        cell.textLabel.textColor = [UIColor secondaryLabelColor];
        return cell;
    }

    if (indexPath.row == 0) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.imageView.image = [UIImage systemImageNamed:@"exclamationmark.triangle"];
        cell.imageView.tintColor = [UIColor systemOrangeColor];
        cell.textLabel.text = @"他の方法で同期した曲が含まれる場合があります。復元する曲を確認してください。";
        cell.textLabel.font = [UIFont systemFontOfSize:13];
        cell.textLabel.textColor = [UIColor secondaryLabelColor];
        cell.textLabel.numberOfLines = 0;
        return cell;
    }

    if ((NSUInteger)indexPath.row == candCount + 1) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        NSUInteger selCount = [self selectedRestorableCandidates].count;
        UIButtonConfiguration *cfg = [UIButtonConfiguration filledButtonConfiguration];
        cfg.title = selCount > 0
            ? [NSString stringWithFormat:@"選択した曲を履歴に復元 (%lu件)", (unsigned long)selCount]
            : @"選択した曲を履歴に復元";
        cfg.cornerStyle = UIButtonConfigurationCornerStyleMedium;
        cfg.contentInsets = NSDirectionalEdgeInsetsMake(10, 14, 10, 14);
        UIButton *btn = [UIButton buttonWithConfiguration:cfg primaryAction:nil];
        btn.translatesAutoresizingMaskIntoConstraints = NO;
        btn.enabled = (selCount > 0 && !self.isLoading);
        [btn addTarget:self action:@selector(onTapRestoreSelected:) forControlEvents:UIControlEventTouchUpInside];
        [cell.contentView addSubview:btn];
        [NSLayoutConstraint activateConstraints:@[
            [btn.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:8.0],
            [btn.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16.0],
            [btn.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16.0],
            [btn.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-8.0]
        ]];
        return cell;
    }

    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"DiagCandidateCell"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"DiagCandidateCell"];
    }
    MIDetectedCandidateItem *cand = self.report.detectedCandidates[(NSUInteger)(indexPath.row - 1)];
    if (cand.alreadyInHistory) {
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.imageView.image = [UIImage systemImageNamed:@"checkmark.seal.fill"];
        cell.imageView.tintColor = [UIColor secondaryLabelColor];
        cell.textLabel.text = [NSString stringWithFormat:@"%@  [履歴済み]", cand.title];
        cell.textLabel.textColor = [UIColor secondaryLabelColor];
    } else {
        BOOL selected = [self.selectedCandidatePIDs containsObject:@(cand.itemPID)];
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        cell.imageView.image = [UIImage systemImageNamed:(selected ? @"checkmark.circle.fill" : @"circle")];
        cell.imageView.tintColor = selected ? [UIColor systemBlueColor] : [UIColor tertiaryLabelColor];
        cell.textLabel.text = cand.title;
        cell.textLabel.textColor = [UIColor labelColor];
    }
    cell.textLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    cell.textLabel.numberOfLines = 0;

    cell.detailTextLabel.text = [cand candidateDetailSummary];
    cell.detailTextLabel.font = [UIFont systemFontOfSize:13];
    cell.detailTextLabel.numberOfLines = 0;
    cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section != 3 || self.isLoading || !self.report || !self.report.dbReachable) return;
    NSUInteger candCount = self.report.detectedCandidates.count;
    if (indexPath.row < 1 || (NSUInteger)indexPath.row > candCount) return;

    MIDetectedCandidateItem *cand = self.report.detectedCandidates[(NSUInteger)(indexPath.row - 1)];
    if (cand.alreadyInHistory) return;

    NSNumber *key = @(cand.itemPID);
    if ([self.selectedCandidatePIDs containsObject:key]) {
        [self.selectedCandidatePIDs removeObject:key];
    } else {
        [self.selectedCandidatePIDs addObject:key];
    }

    NSIndexPath *btnPath = [NSIndexPath indexPathForRow:(NSInteger)(candCount + 1) inSection:3];
    [tableView reloadRowsAtIndexPaths:@[ indexPath, btnPath ] withRowAnimation:UITableViewRowAnimationNone];
}

@end
