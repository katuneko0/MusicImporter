/*
 * MusicImporter - Main track queue UIKit controller
 * Copyright (C) 2026 Katuneko
 * Licensed under the GNU General Public License v3.0 (see LICENSE).
 */

#import "ViewController.h"
#import "MITypes.h"
#import "MILogger.h"
#import "MIMediaBridge.h"
#import "MITrackEditorViewController.h"
#import "MIHistoryViewController.h"
#import "MIAboutViewController.h"
#import "MISigningDetector.h"
#import "MIIslandToast.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

@interface MIQueuedTrackCell : UITableViewCell
@property (nonatomic, strong) UIImageView *artworkView;
@property (nonatomic, strong) UIImageView *placeholderIcon;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *subtitleLabel;
@property (nonatomic, strong) UILabel *detailLabel;
- (void)configureWithTrack:(MITrackMetadata *)track;
@end

@implementation MIQueuedTrackCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.accessoryType = UITableViewCellAccessoryDisclosureIndicator;

        UIView *thumbBox = [[UIView alloc] init];
        thumbBox.translatesAutoresizingMaskIntoConstraints = NO;
        thumbBox.backgroundColor = [UIColor tertiarySystemFillColor];
        thumbBox.layer.cornerRadius = 8.0;
        thumbBox.clipsToBounds = YES;

        UIImageSymbolConfiguration *symCfg = [UIImageSymbolConfiguration configurationWithPointSize:20 weight:UIImageSymbolWeightMedium];
        _placeholderIcon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"music.note" withConfiguration:symCfg]];
        _placeholderIcon.translatesAutoresizingMaskIntoConstraints = NO;
        _placeholderIcon.tintColor = [UIColor secondaryLabelColor];

        _artworkView = [[UIImageView alloc] init];
        _artworkView.translatesAutoresizingMaskIntoConstraints = NO;
        _artworkView.contentMode = UIViewContentModeScaleAspectFill;
        _artworkView.clipsToBounds = YES;

        [thumbBox addSubview:_placeholderIcon];
        [thumbBox addSubview:_artworkView];

        _titleLabel = [[UILabel alloc] init];
        _titleLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
        _titleLabel.textColor = [UIColor labelColor];
        _titleLabel.numberOfLines = 1;

        _subtitleLabel = [[UILabel alloc] init];
        _subtitleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightRegular];
        _subtitleLabel.textColor = [UIColor secondaryLabelColor];
        _subtitleLabel.numberOfLines = 1;

        _detailLabel = [[UILabel alloc] init];
        _detailLabel.font = [UIFont monospacedDigitSystemFontOfSize:12 weight:UIFontWeightRegular];
        _detailLabel.textColor = [UIColor tertiaryLabelColor];
        _detailLabel.numberOfLines = 1;

        UIStackView *textStack = [[UIStackView alloc] initWithArrangedSubviews:@[
            _titleLabel, _subtitleLabel, _detailLabel
        ]];
        textStack.translatesAutoresizingMaskIntoConstraints = NO;
        textStack.axis = UILayoutConstraintAxisVertical;
        textStack.spacing = 2.0;

        [self.contentView addSubview:thumbBox];
        [self.contentView addSubview:textStack];

        [NSLayoutConstraint activateConstraints:@[
            [thumbBox.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:14.0],
            [thumbBox.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
            [thumbBox.widthAnchor constraintEqualToConstant:52.0],
            [thumbBox.heightAnchor constraintEqualToConstant:52.0],

            [_placeholderIcon.centerXAnchor constraintEqualToAnchor:thumbBox.centerXAnchor],
            [_placeholderIcon.centerYAnchor constraintEqualToAnchor:thumbBox.centerYAnchor],
            [_artworkView.topAnchor constraintEqualToAnchor:thumbBox.topAnchor],
            [_artworkView.bottomAnchor constraintEqualToAnchor:thumbBox.bottomAnchor],
            [_artworkView.leadingAnchor constraintEqualToAnchor:thumbBox.leadingAnchor],
            [_artworkView.trailingAnchor constraintEqualToAnchor:thumbBox.trailingAnchor],

            [textStack.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:10.0],
            [textStack.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-10.0],
            [textStack.leadingAnchor constraintEqualToAnchor:thumbBox.trailingAnchor constant:12.0],
            [textStack.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-8.0]
        ]];
    }
    return self;
}

- (void)configureWithTrack:(MITrackMetadata *)track {
    UIImage *art = track.artworkJPEGData.length ? [UIImage imageWithData:track.artworkJPEGData] : nil;
    self.artworkView.image = art;
    self.placeholderIcon.hidden = (art != nil);

    self.titleLabel.text = track.title.length ? track.title : @"無題";
    NSString *artist = track.artist.length ? track.artist : @"不明なアーティスト";
    NSString *album = track.album.length ? track.album : @"不明なアルバム";
    self.subtitleLabel.text = [NSString stringWithFormat:@"%@  •  %@", artist, album];

    NSString *durStr = @"--:--";
    if (track.durationSeconds > 0.0) {
        NSInteger totalSec = (NSInteger)llround(track.durationSeconds);
        durStr = [NSString stringWithFormat:@"%ld:%02ld", (long)(totalSec / 60), (long)(totalSec % 60)];
    }
    NSString *ext = track.sourcePath.pathExtension.uppercaseString;
    self.detailLabel.text = ext.length
        ? [NSString stringWithFormat:@"%@  •  %@", durStr, ext]
        : durStr;
}

@end

@interface ViewController () <UITableViewDataSource, UITableViewDelegate, UIDocumentPickerDelegate>
@property (nonatomic, strong) MILogger *logger;
@property (nonatomic, strong) dispatch_queue_t workQueue;
@property (nonatomic, strong) NSMutableArray<MITrackMetadata *> *queuedTracks;
@property (nonatomic, assign) NSUInteger stagingBatchCounter;
@property (nonatomic, strong) MISigningInfo *signingInfo;
@property (nonatomic, assign) BOOL didCheckSigningAlert;

@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) UIView *emptyStateView;
@property (nonatomic, strong) UIView *bottomBarView;
@property (nonatomic, strong) UIButton *bottomPickButton;
@property (nonatomic, strong) UIButton *importAllButton;

@property (nonatomic, strong) UIView *progressOverlay;
@property (nonatomic, strong) UILabel *progressHeaderLabel;
@property (nonatomic, strong) UILabel *progressCountLabel;
@property (nonatomic, strong) UILabel *progressTitleLabel;
@property (nonatomic, strong) UIProgressView *progressBar;
@property (nonatomic, strong) UIActivityIndicatorView *progressSpinner;
@end

@implementation ViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"MusicImporter";
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];

    self.queuedTracks = [NSMutableArray array];
    self.workQueue = dispatch_queue_create("com.katuneko.musicimporter.worker", DISPATCH_QUEUE_SERIAL);

    NSString *logPath = [[MIMediaBridge documentsDirectory] stringByAppendingPathComponent:@"import-log.txt"];
    self.logger = [[MILogger alloc] initWithLogFilePath:logPath];
    [MIMediaBridge configureShimLoggingWithLogger:self.logger];
    [MIMediaBridge logIdentityAndAttributionWithLogger:self.logger];
    self.signingInfo = [MISigningDetector detectCurrentAppSigningWithLogger:self.logger];

    // Clear leftover staging files from previous app sessions
    [[NSFileManager defaultManager] removeItemAtPath:[MIMediaBridge stagingDirectory] error:nil];

    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"情報"
                                                                             style:UIBarButtonItemStylePlain
                                                                            target:self
                                                                            action:@selector(onTapAbout:)];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"インポート履歴"
                                                                              style:UIBarButtonItemStylePlain
                                                                             target:self
                                                                             action:@selector(onTapHistory:)];

    [self buildUI];
    [self refreshUIState];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (!self.didCheckSigningAlert) {
        self.didCheckSigningAlert = YES;
        if (self.signingInfo && self.signingInfo.signingType != MISigningTypeDevelopment) {
            [self showAlertTitle:@"署名の確認"
                         message:@"このアプリは開発署名（SideStore / AltStore など）でのインストールを想定しています。現在の署名では正常に動作しない可能性があります。"];
        }
    }
}

- (void)buildUI {
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;

    // Track Queue Table
    self.tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
    self.tableView.translatesAutoresizingMaskIntoConstraints = NO;
    self.tableView.dataSource = self;
    self.tableView.delegate = self;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 72.0;
    [self.tableView registerClass:[MIQueuedTrackCell class] forCellReuseIdentifier:@"QueuedTrackCell"];
    [self.view addSubview:self.tableView];

    // Bottom Action Bar (shown when tracks >= 1)
    self.bottomBarView = [[UIView alloc] init];
    self.bottomBarView.translatesAutoresizingMaskIntoConstraints = NO;
    self.bottomBarView.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];

    UIView *topLine = [[UIView alloc] init];
    topLine.translatesAutoresizingMaskIntoConstraints = NO;
    topLine.backgroundColor = [UIColor separatorColor];
    [self.bottomBarView addSubview:topLine];

    UIButtonConfiguration *addCfg = [UIButtonConfiguration tintedButtonConfiguration];
    addCfg.title = @"曲ファイルを選ぶ";
    addCfg.cornerStyle = UIButtonConfigurationCornerStyleMedium;
    addCfg.contentInsets = NSDirectionalEdgeInsetsMake(12, 12, 12, 12);
    self.bottomPickButton = [UIButton buttonWithConfiguration:addCfg primaryAction:nil];
    self.bottomPickButton.titleLabel.adjustsFontSizeToFitWidth = YES;
    self.bottomPickButton.titleLabel.minimumScaleFactor = 0.75;
    [self.bottomPickButton addTarget:self action:@selector(onTapPickFiles:) forControlEvents:UIControlEventTouchUpInside];

    UIButtonConfiguration *impCfg = [UIButtonConfiguration filledButtonConfiguration];
    impCfg.title = @"すべてインポート";
    impCfg.cornerStyle = UIButtonConfigurationCornerStyleMedium;
    impCfg.contentInsets = NSDirectionalEdgeInsetsMake(12, 12, 12, 12);
    self.importAllButton = [UIButton buttonWithConfiguration:impCfg primaryAction:nil];
    self.importAllButton.titleLabel.adjustsFontSizeToFitWidth = YES;
    self.importAllButton.titleLabel.minimumScaleFactor = 0.75;
    [self.importAllButton addTarget:self action:@selector(onTapImportAll:) forControlEvents:UIControlEventTouchUpInside];

    UIStackView *barStack = [[UIStackView alloc] initWithArrangedSubviews:@[
        self.bottomPickButton, self.importAllButton
    ]];
    barStack.translatesAutoresizingMaskIntoConstraints = NO;
    barStack.axis = UILayoutConstraintAxisHorizontal;
    barStack.distribution = UIStackViewDistributionFillEqually;
    barStack.spacing = 10.0;
    [self.bottomBarView addSubview:barStack];
    [self.view addSubview:self.bottomBarView];

    // Empty State View
    self.emptyStateView = [[UIView alloc] init];
    self.emptyStateView.translatesAutoresizingMaskIntoConstraints = NO;

    UIImageSymbolConfiguration *heroCfg = [UIImageSymbolConfiguration configurationWithPointSize:54 weight:UIImageSymbolWeightMedium];
    UIImageView *heroIcon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"music.note.list" withConfiguration:heroCfg]];
    heroIcon.tintColor = [UIColor systemIndigoColor];
    heroIcon.contentMode = UIViewContentModeScaleAspectFit;

    UILabel *emptyTitle = [[UILabel alloc] init];
    emptyTitle.text = @"取り込む曲を選びましょう";
    emptyTitle.font = [UIFont systemFontOfSize:20 weight:UIFontWeightBold];
    emptyTitle.textColor = [UIColor labelColor];
    emptyTitle.textAlignment = NSTextAlignmentCenter;

    UILabel *emptySub = [[UILabel alloc] init];
    emptySub.text = @".mp3 / .m4a / .aac ファイルを複数選択して、\nタグやアートワークを編集してからまとめて追加できます。";
    emptySub.font = [UIFont systemFontOfSize:14];
    emptySub.textColor = [UIColor secondaryLabelColor];
    emptySub.textAlignment = NSTextAlignmentCenter;
    emptySub.numberOfLines = 0;

    UIButtonConfiguration *heroBtnCfg = [UIButtonConfiguration filledButtonConfiguration];
    heroBtnCfg.title = @"曲ファイルを選ぶ";
    heroBtnCfg.cornerStyle = UIButtonConfigurationCornerStyleLarge;
    heroBtnCfg.contentInsets = NSDirectionalEdgeInsetsMake(14, 28, 14, 28);
    UIButton *heroPickBtn = [UIButton buttonWithConfiguration:heroBtnCfg primaryAction:nil];
    [heroPickBtn addTarget:self action:@selector(onTapPickFiles:) forControlEvents:UIControlEventTouchUpInside];

    UIStackView *emptyStack = [[UIStackView alloc] initWithArrangedSubviews:@[
        heroIcon, emptyTitle, emptySub, heroPickBtn
    ]];
    emptyStack.translatesAutoresizingMaskIntoConstraints = NO;
    emptyStack.axis = UILayoutConstraintAxisVertical;
    emptyStack.alignment = UIStackViewAlignmentCenter;
    emptyStack.spacing = 14.0;
    [emptyStack setCustomSpacing:22.0 afterView:emptySub];
    [self.emptyStateView addSubview:emptyStack];
    [self.view addSubview:self.emptyStateView];

    // Progress Overlay
    self.progressOverlay = [[UIView alloc] init];
    self.progressOverlay.translatesAutoresizingMaskIntoConstraints = NO;
    self.progressOverlay.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.42];
    self.progressOverlay.hidden = YES;

    UIView *pCard = [[UIView alloc] init];
    pCard.translatesAutoresizingMaskIntoConstraints = NO;
    pCard.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    pCard.layer.cornerRadius = 16.0;

    self.progressSpinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    self.progressHeaderLabel = [[UILabel alloc] init];
    self.progressHeaderLabel.text = @"インポート中";
    self.progressHeaderLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightBold];
    self.progressHeaderLabel.textColor = [UIColor labelColor];

    UIStackView *pHead = [[UIStackView alloc] initWithArrangedSubviews:@[ self.progressSpinner, self.progressHeaderLabel ]];
    pHead.axis = UILayoutConstraintAxisHorizontal;
    pHead.spacing = 8.0;
    pHead.alignment = UIStackViewAlignmentCenter;

    self.progressCountLabel = [[UILabel alloc] init];
    self.progressCountLabel.font = [UIFont monospacedDigitSystemFontOfSize:14 weight:UIFontWeightSemibold];
    self.progressCountLabel.textColor = [UIColor systemBlueColor];

    self.progressTitleLabel = [[UILabel alloc] init];
    self.progressTitleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
    self.progressTitleLabel.textColor = [UIColor labelColor];
    self.progressTitleLabel.textAlignment = NSTextAlignmentCenter;
    self.progressTitleLabel.numberOfLines = 2;

    self.progressBar = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
    self.progressBar.translatesAutoresizingMaskIntoConstraints = NO;

    UILabel *pNote = [[UILabel alloc] init];
    pNote.text = @"アプリを閉じずにお待ちください";
    pNote.font = [UIFont systemFontOfSize:12];
    pNote.textColor = [UIColor secondaryLabelColor];

    UIStackView *pStack = [[UIStackView alloc] initWithArrangedSubviews:@[
        pHead, self.progressCountLabel, self.progressTitleLabel, self.progressBar, pNote
    ]];
    pStack.translatesAutoresizingMaskIntoConstraints = NO;
    pStack.axis = UILayoutConstraintAxisVertical;
    pStack.alignment = UIStackViewAlignmentCenter;
    pStack.spacing = 10.0;
    [pCard addSubview:pStack];
    [self.progressOverlay addSubview:pCard];
    [self.view addSubview:self.progressOverlay];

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
        [barStack.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-12.0],

        [self.tableView.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [self.tableView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.tableView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.tableView.bottomAnchor constraintEqualToAnchor:self.bottomBarView.topAnchor],

        [self.emptyStateView.topAnchor constraintEqualToAnchor:safe.topAnchor],
        [self.emptyStateView.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
        [self.emptyStateView.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
        [self.emptyStateView.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor],

        [emptyStack.centerXAnchor constraintEqualToAnchor:self.emptyStateView.centerXAnchor],
        [emptyStack.centerYAnchor constraintEqualToAnchor:self.emptyStateView.centerYAnchor],
        [emptyStack.leadingAnchor constraintGreaterThanOrEqualToAnchor:self.emptyStateView.leadingAnchor constant:28.0],
        [emptyStack.trailingAnchor constraintLessThanOrEqualToAnchor:self.emptyStateView.trailingAnchor constant:-28.0],

        [self.progressOverlay.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [self.progressOverlay.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.progressOverlay.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.progressOverlay.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],

        [pCard.centerXAnchor constraintEqualToAnchor:self.progressOverlay.centerXAnchor],
        [pCard.centerYAnchor constraintEqualToAnchor:self.progressOverlay.centerYAnchor],
        [pCard.widthAnchor constraintEqualToConstant:280.0],

        [pStack.topAnchor constraintEqualToAnchor:pCard.topAnchor constant:22.0],
        [pStack.leadingAnchor constraintEqualToAnchor:pCard.leadingAnchor constant:20.0],
        [pStack.trailingAnchor constraintEqualToAnchor:pCard.trailingAnchor constant:-20.0],
        [pStack.bottomAnchor constraintEqualToAnchor:pCard.bottomAnchor constant:-20.0],
        [self.progressBar.widthAnchor constraintEqualToAnchor:pStack.widthAnchor]
    ]];
}

- (void)refreshUIState {
    BOOL hasTracks = (self.queuedTracks.count > 0);
    self.emptyStateView.hidden = hasTracks;
    self.tableView.hidden = !hasTracks;
    self.bottomBarView.hidden = !hasTracks;
    self.importAllButton.enabled = hasTracks;
    [self.tableView reloadData];
}

- (void)showProgressWithHeader:(NSString *)header
                         count:(NSString *)countText
                         title:(NSString *)titleText
                      fraction:(float)fraction {
    self.progressHeaderLabel.text = header ?: @"処理中";
    self.progressCountLabel.text = countText ?: @"";
    self.progressCountLabel.hidden = (countText.length == 0);
    self.progressTitleLabel.text = titleText ?: @"";
    self.progressBar.hidden = (fraction < 0.0f);
    if (fraction >= 0.0f) {
        self.progressBar.progress = fraction;
    }
    [self.progressSpinner startAnimating];
    self.progressOverlay.hidden = NO;
}

- (void)hideProgressOverlay {
    [self.progressSpinner stopAnimating];
    self.progressOverlay.hidden = YES;
}

- (void)showAlertTitle:(NSString *)title message:(NSString *)message {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:title
                                                                message:message
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

#pragma mark - Navigation Actions

- (void)onTapAbout:(id)sender {
    (void)sender;
    MIAboutViewController *vc = [[MIAboutViewController alloc] initWithSigningInfo:self.signingInfo
                                                                         workQueue:self.workQueue];
    [self.navigationController pushViewController:vc animated:YES];
}

- (void)onTapHistory:(id)sender {
    (void)sender;
    MIHistoryViewController *vc = [[MIHistoryViewController alloc] initWithLogger:self.logger
                                                                        workQueue:self.workQueue
                                                                      signingInfo:self.signingInfo];
    [self.navigationController pushViewController:vc animated:YES];
}

#pragma mark - Pick & Metadata Load

- (void)onTapPickFiles:(id)sender {
    NSMutableArray<UTType *> *types = [NSMutableArray arrayWithObjects:UTTypeMP3, UTTypeMPEG4Audio, UTTypeAudio, nil];
    UTType *aacType = [UTType typeWithFilenameExtension:@"aac"];
    if (aacType && ![types containsObject:aacType]) {
        [types insertObject:aacType atIndex:2];
    }

    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:types asCopy:YES];
    picker.delegate = self;
    picker.allowsMultipleSelection = YES;
    if (picker.popoverPresentationController) {
        UIView *anchor = [sender isKindOfClass:[UIView class]] ? (UIView *)sender : self.view;
        picker.popoverPresentationController.sourceView = anchor;
        picker.popoverPresentationController.sourceRect = anchor.bounds;
    }
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    (void)controller;
    if (!urls.count) return;

    self.stagingBatchCounter++;
    NSString *batchDir = [[MIMediaBridge stagingDirectory]
                          stringByAppendingPathComponent:[NSString stringWithFormat:@"batch-%lu-%lld",
                                                          (unsigned long)self.stagingBatchCounter,
                                                          (long long)[[NSDate date] timeIntervalSince1970]]];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSError *dirErr = nil;
    if (![fm createDirectoryAtPath:batchDir withIntermediateDirectories:YES attributes:nil error:&dirErr]) {
        [MIIslandToast showType:MIIslandToastTypeError
                          title:@"ファイルを読み込めませんでした"
                        message:@"一時領域の作成に失敗しました。ストレージの空き容量をご確認ください。"];
        return;
    }

    [self showProgressWithHeader:@"読み込み中" count:@"" title:@"曲情報を解析しています..." fraction:-1.0f];

    NSMutableArray<id> *slots = [NSMutableArray arrayWithCapacity:urls.count];
    for (NSUInteger i = 0; i < urls.count; i++) {
        [slots addObject:[NSNull null]];
    }

    dispatch_group_t grp = dispatch_group_create();
    __block NSUInteger failReadCount = 0;
    NSLock *lock = [[NSLock alloc] init];

    for (NSUInteger i = 0; i < urls.count; i++) {
        NSURL *pickedURL = urls[i];
        NSString *subDir = [batchDir stringByAppendingPathComponent:[NSString stringWithFormat:@"%lu", (unsigned long)i]];
        [fm createDirectoryAtPath:subDir withIntermediateDirectories:YES attributes:nil error:nil];
        NSString *stagedPath = [subDir stringByAppendingPathComponent:pickedURL.lastPathComponent];

        NSError *copyErr = nil;
        if (![fm copyItemAtURL:pickedURL toURL:[NSURL fileURLWithPath:stagedPath] error:&copyErr]) {
            [lock lock];
            failReadCount++;
            [lock unlock];
            continue;
        }

        NSURL *stagedURL = [NSURL fileURLWithPath:stagedPath];
        dispatch_group_enter(grp);
        [MIMediaBridge readAudioMetadataAtURL:stagedURL completion:^(MITrackMetadata *meta, NSString *warning, NSError *error) {
            (void)warning;
            [lock lock];
            if (meta && !error) {
                slots[i] = meta;
            } else {
                failReadCount++;
            }
            [lock unlock];
            dispatch_group_leave(grp);
        }];
    }

    dispatch_group_notify(grp, dispatch_get_main_queue(), ^{
        [self hideProgressOverlay];
        NSUInteger addedCount = 0;
        for (id obj in slots) {
            if ([obj isKindOfClass:[MITrackMetadata class]]) {
                [self.queuedTracks addObject:(MITrackMetadata *)obj];
                addedCount++;
            }
        }
        [self refreshUIState];

        if (failReadCount > 0) {
            NSString *msg = (addedCount > 0)
                ? [NSString stringWithFormat:@"%lu曲を追加しましたが、%lu個のファイルは読み込めませんでした。",
                   (unsigned long)addedCount, (unsigned long)failReadCount]
                : @"選択されたファイルを読み込めませんでした。";
            [MIIslandToast showType:(addedCount > 0 ? MIIslandToastTypeWarning : MIIslandToastTypeError)
                              title:@"一部のファイルをスキップしました"
                            message:msg];
        }
    });
}

#pragma mark - Batch Import

- (void)onTapImportAll:(id)sender {
    (void)sender;
    if (!self.queuedTracks.count) return;

    NSArray<MITrackMetadata *> *batch = [self.queuedTracks copy];
    NSString *firstTitle = batch.firstObject.title ?: @"";
    [self showProgressWithHeader:@"インポート中"
                           count:[NSString stringWithFormat:@"1 / %lu", (unsigned long)batch.count]
                           title:firstTitle
                        fraction:0.0f];

    dispatch_async(self.workQueue, ^{
        NSDictionary *summary = [MIMediaBridge executeBatchImportWithTracks:batch
                                                                     logger:self.logger
                                                                   progress:^(NSUInteger current, NSUInteger total, MITrackMetadata *track) {
            float frac = (total > 0) ? ((float)current / (float)total) : 0.0f;
            [self showProgressWithHeader:@"インポート中"
                                   count:[NSString stringWithFormat:@"%lu / %lu", (unsigned long)current, (unsigned long)total]
                                   title:(track.title.length ? track.title : @"")
                                fraction:frac];
        }];

        dispatch_async(dispatch_get_main_queue(), ^{
            [self hideProgressOverlay];
            NSArray<NSDictionary *> *results = summary[@"results"];
            if (!results) {
                BOOL siriGuide = [summary[@"needsSiriGuidance"] boolValue];
                NSString *msg = siriGuide
                    ? @"設定でSiriをオンにしてからもう一度お試しください。\n改善しない場合は、しばらく待ってから再度お試しください。"
                    : (summary[@"error"] ?: @"取り込みを開始できませんでした。もう一度お試しください。");
                [MIIslandToast showType:MIIslandToastTypeError
                                  title:@"取り込みできませんでした"
                                message:msg];
                return;
            }

            // Keep only failed tracks in queue; clean up succeeded staged files
            NSMutableArray<MITrackMetadata *> *remaining = [NSMutableArray array];
            NSMutableArray<NSString *> *detailLines = [NSMutableArray array];
            NSFileManager *fm = [NSFileManager defaultManager];

            NSUInteger count = MIN(batch.count, results.count);
            for (NSUInteger i = 0; i < count; i++) {
                MITrackMetadata *t = batch[i];
                NSDictionary *r = results[i];
                BOOL ok = [r[@"ok"] boolValue];
                NSString *tName = r[@"title"] ?: (t.title ?: @"無題");
                if (ok) {
                    if (t.sourcePath.length) {
                        [fm removeItemAtPath:t.sourcePath error:nil];
                    }
                    if (detailLines.count < 3) {
                        [detailLines addObject:[NSString stringWithFormat:@"○ %@", tName]];
                    }
                } else {
                    [remaining addObject:t];
                    if (detailLines.count < 3) {
                        [detailLines addObject:[NSString stringWithFormat:@"✕ %@（%@）", tName, r[@"error"] ?: @"失敗"]];
                    }
                }
            }
            if (count > 3) {
                [detailLines addObject:[NSString stringWithFormat:@"…ほか %lu 曲", (unsigned long)(count - 3)]];
            }

            [self.queuedTracks removeAllObjects];
            [self.queuedTracks addObjectsFromArray:remaining];
            [self refreshUIState];

            NSUInteger okCount = [summary[@"successCount"] unsignedIntegerValue];
            NSUInteger failCount = [summary[@"failureCount"] unsignedIntegerValue];

            NSMutableString *msg = [NSMutableString string];
            if (failCount == 0) {
                [msg appendFormat:@"%lu曲の取り込みが完了しました。\n%@",
                 (unsigned long)okCount, [detailLines componentsJoinedByString:@"\n"]];
                [msg appendString:@"\nミュージックアプリを開き直すと表示されます。表示されない場合は端末を再起動してください。"];
                [MIIslandToast showType:MIIslandToastTypeSuccess
                                  title:@"インポート完了"
                                message:msg];
            } else if (okCount > 0) {
                [msg appendFormat:@"成功: %lu曲 / 失敗: %lu曲\n%@",
                 (unsigned long)okCount, (unsigned long)failCount, [detailLines componentsJoinedByString:@"\n"]];
                [msg appendString:@"\nミュージックアプリを開き直すと表示されます。表示されない場合は端末を再起動してください。"];
                [MIIslandToast showType:MIIslandToastTypeWarning
                                  title:@"一部の曲を取り込めませんでした"
                                message:msg];
            } else {
                [msg appendFormat:@"%lu曲を取り込めませんでした。\n%@",
                 (unsigned long)failCount, [detailLines componentsJoinedByString:@"\n"]];
                [MIIslandToast showType:MIIslandToastTypeError
                                  title:@"インポート失敗"
                                message:msg];
            }
        });
    });
}

#pragma mark - UITableViewDataSource & Delegate

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView;
    (void)section;
    return (NSInteger)self.queuedTracks.count;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    (void)tableView;
    (void)section;
    if (!self.queuedTracks.count) return nil;
    return [NSString stringWithFormat:@"選択中の曲（%lu曲・タップで編集）", (unsigned long)self.queuedTracks.count];
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    MIQueuedTrackCell *cell = [tableView dequeueReusableCellWithIdentifier:@"QueuedTrackCell" forIndexPath:indexPath];
    MITrackMetadata *track = self.queuedTracks[(NSUInteger)indexPath.row];
    [cell configureWithTrack:track];
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSUInteger idx = (NSUInteger)indexPath.row;
    MITrackMetadata *track = self.queuedTracks[idx];
    __weak typeof(self) weakSelf = self;
    MITrackEditorViewController *editor = [[MITrackEditorViewController alloc] initWithTrack:track onSave:^(MITrackMetadata *updatedTrack) {
        weakSelf.queuedTracks[idx] = updatedTrack;
        [weakSelf.tableView reloadData];
    }];
    [self.navigationController pushViewController:editor animated:YES];
}

- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView
trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView;
    UIContextualAction *removeAction = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleDestructive
                                                                               title:@"除外"
                                                                             handler:^(UIContextualAction *action, UIView *sourceView, void (^completionHandler)(BOOL)) {
        (void)action;
        (void)sourceView;
        NSUInteger idx = (NSUInteger)indexPath.row;
        if (idx < self.queuedTracks.count) {
            MITrackMetadata *t = self.queuedTracks[idx];
            if (t.sourcePath.length) {
                [[NSFileManager defaultManager] removeItemAtPath:t.sourcePath error:nil];
            }
            [self.queuedTracks removeObjectAtIndex:idx];
            [self refreshUIState];
        }
        completionHandler(YES);
    }];
    return [UISwipeActionsConfiguration configurationWithActions:@[ removeAction ]];
}

@end
