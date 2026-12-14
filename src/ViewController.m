/*
 * MusicImporter - Main track queue UIKit controller
 * Copyright (C) 2026 Katuneko
 * Licensed under the GNU General Public License v3.0 (see LICENSE).
 */

#import "ViewController.h"
#import "MITypes.h"
#import "MIMediaBridge.h"
#import "MITrackEditorViewController.h"
#if MI_FILES_ONLY
#import "MIAudioExporter.h"
#import "MIFileHistoryViewController.h"
#else
#import "MILogger.h"
#import "MIHistoryViewController.h"
#import "MIAboutViewController.h"
#import "MISigningDetector.h"
#endif
#import "MIIslandToast.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#if MI_YOUTUBE_AUDIO
#import "MIYouTubeDownload.h"
#endif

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
        thumbBox.backgroundColor = [UIColor.systemIndigoColor colorWithAlphaComponent:0.10];
        thumbBox.layer.cornerRadius = 12.0;
        thumbBox.layer.cornerCurve = kCACornerCurveContinuous;
        thumbBox.clipsToBounds = YES;

        UIImageSymbolConfiguration *symCfg = [UIImageSymbolConfiguration configurationWithPointSize:20 weight:UIImageSymbolWeightMedium];
        _placeholderIcon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"music.note" withConfiguration:symCfg]];
        _placeholderIcon.translatesAutoresizingMaskIntoConstraints = NO;
        _placeholderIcon.tintColor = UIColor.systemIndigoColor;

        _artworkView = [[UIImageView alloc] init];
        _artworkView.translatesAutoresizingMaskIntoConstraints = NO;
        _artworkView.contentMode = UIViewContentModeScaleAspectFill;
        _artworkView.clipsToBounds = YES;

        [thumbBox addSubview:_placeholderIcon];
        [thumbBox addSubview:_artworkView];

        _titleLabel = [[UILabel alloc] init];
        _titleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
        _titleLabel.adjustsFontForContentSizeCategory = YES;
        _titleLabel.textColor = [UIColor labelColor];
        _titleLabel.numberOfLines = 2;

        _subtitleLabel = [[UILabel alloc] init];
        _subtitleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
        _subtitleLabel.adjustsFontForContentSizeCategory = YES;
        _subtitleLabel.textColor = [UIColor secondaryLabelColor];
        _subtitleLabel.numberOfLines = 1;

        _detailLabel = [[UILabel alloc] init];
        _detailLabel.font = [UIFont monospacedDigitSystemFontOfSize:12 weight:UIFontWeightRegular];
        _detailLabel.textColor = [UIColor secondaryLabelColor];
        _detailLabel.numberOfLines = 1;

        UIStackView *textStack = [[UIStackView alloc] initWithArrangedSubviews:@[
            _titleLabel, _subtitleLabel, _detailLabel
        ]];
        textStack.translatesAutoresizingMaskIntoConstraints = NO;
        textStack.axis = UILayoutConstraintAxisVertical;
        textStack.spacing = 4.0;

        [self.contentView addSubview:thumbBox];
        [self.contentView addSubview:textStack];

        [NSLayoutConstraint activateConstraints:@[
            [thumbBox.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:14.0],
            [thumbBox.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
            [thumbBox.widthAnchor constraintEqualToConstant:58.0],
            [thumbBox.heightAnchor constraintEqualToConstant:58.0],
            [thumbBox.topAnchor constraintGreaterThanOrEqualToAnchor:self.contentView.topAnchor constant:6.0],

            [_placeholderIcon.centerXAnchor constraintEqualToAnchor:thumbBox.centerXAnchor],
            [_placeholderIcon.centerYAnchor constraintEqualToAnchor:thumbBox.centerYAnchor],
            [_artworkView.topAnchor constraintEqualToAnchor:thumbBox.topAnchor],
            [_artworkView.bottomAnchor constraintEqualToAnchor:thumbBox.bottomAnchor],
            [_artworkView.leadingAnchor constraintEqualToAnchor:thumbBox.leadingAnchor],
            [_artworkView.trailingAnchor constraintEqualToAnchor:thumbBox.trailingAnchor],

            [textStack.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
            [textStack.topAnchor constraintGreaterThanOrEqualToAnchor:self.contentView.topAnchor constant:12.0],
            [textStack.bottomAnchor constraintLessThanOrEqualToAnchor:self.contentView.bottomAnchor constant:-12.0],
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
    NSMutableArray *tags = [NSMutableArray array];
    if (track.artist.length) [tags addObject:track.artist];
    if (track.album.length) [tags addObject:track.album];
    self.subtitleLabel.text = [tags componentsJoinedByString:@"  ·  "];
    self.subtitleLabel.hidden = !tags.count;

    NSString *durStr = @"--:--";
    if (track.durationSeconds > 0.0) {
        NSInteger totalSec = (NSInteger)llround(track.durationSeconds);
        durStr = [NSString stringWithFormat:@"%ld:%02ld", (long)(totalSec / 60), (long)(totalSec % 60)];
    }
    NSString *ext = track.sourcePath.pathExtension.uppercaseString;
    NSString *size = [NSByteCountFormatter stringFromByteCount:track.fileSize countStyle:NSByteCountFormatterCountStyleFile];
    self.detailLabel.text = [NSString stringWithFormat:@"%@  ·  %@  ·  %@", durStr, ext, size];
}

@end

@interface ViewController () <UITableViewDataSource, UITableViewDelegate, UIDocumentPickerDelegate>
@property (nonatomic, strong) dispatch_queue_t workQueue;
@property (nonatomic, strong) NSMutableArray<MITrackMetadata *> *queuedTracks;
#if MI_FILES_ONLY
@property (nonatomic, weak) UIDocumentPickerViewController *exportPicker;
#else
@property (nonatomic, strong) MILogger *logger;
@property (nonatomic, strong) MISigningInfo *signingInfo;
@property (nonatomic, assign) BOOL didCheckSigningAlert;
#endif

@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) UIView *emptyStateView;
@property (nonatomic, strong) UIView *bottomBarView;
@property (nonatomic, strong) UIButton *bottomPickButton;
@property (nonatomic, strong) UIButton *importAllButton;
@property (nonatomic, strong) UIButton *selectionButton;
@property (nonatomic, strong) UIButton *cancelSelectionButton;
@property (nonatomic, strong) UIButton *editSelectionButton;
@property (nonatomic, assign) BOOL selectingTracks;
#if MI_YOUTUBE_AUDIO
@property (nonatomic, strong) UIBarButtonItem *linkButton;
@property (nonatomic, strong) UIButton *cancelDownloadButton;
@property (nonatomic, strong) MIYouTubeDownload *download;
#endif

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
    self.navigationItem.title = @"MusicImporter";
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];

    self.queuedTracks = [NSMutableArray array];
    self.workQueue = dispatch_queue_create("com.katuneko.musicimporter.worker", DISPATCH_QUEUE_SERIAL);

    // Clear leftover staging files from previous app sessions
    [[NSFileManager defaultManager] removeItemAtPath:[MIMediaBridge stagingDirectory] error:nil];

#if !MI_FILES_ONLY
    NSString *logPath = [[MIMediaBridge documentsDirectory] stringByAppendingPathComponent:@"import-log.txt"];
    self.logger = [[MILogger alloc] initWithLogFilePath:logPath];
    [MIMediaBridge configureShimLoggingWithLogger:self.logger];
    [MIMediaBridge logIdentityAndAttributionWithLogger:self.logger];
    self.signingInfo = [MISigningDetector detectCurrentAppSigningWithLogger:self.logger];

    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"情報"
                                                                             style:UIBarButtonItemStylePlain
                                                                            target:self
                                                                            action:@selector(onTapAbout:)];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"インポート履歴"
                                                                              style:UIBarButtonItemStylePlain
                                                                             target:self
                                                                             action:@selector(onTapHistory:)];
#endif
#if MI_YOUTUBE_AUDIO
    self.linkButton = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"link"]
                                                       style:UIBarButtonItemStylePlain
                                                      target:self action:@selector(onTapYouTube)];
    self.linkButton.accessibilityLabel = @"YouTube リンクから追加";
    UIBarButtonItem *history = self.navigationItem.rightBarButtonItem;
    self.navigationItem.rightBarButtonItems = history ? @[history, self.linkButton] : @[self.linkButton];
#endif

    [self buildUI];
    [self refreshUIState];
}

#if !MI_FILES_ONLY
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

#endif

- (void)buildUI {
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;

    // Track Queue Table
    self.tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
    self.tableView.translatesAutoresizingMaskIntoConstraints = NO;
    self.tableView.dataSource = self;
    self.tableView.delegate = self;
    self.tableView.allowsMultipleSelectionDuringEditing = YES;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 72.0;
    [self.tableView registerClass:[MIQueuedTrackCell class] forCellReuseIdentifier:@"QueuedTrackCell"];
    [self.view addSubview:self.tableView];

    // Bottom Action Bar (shown when tracks >= 1)
    self.bottomBarView = [[UIView alloc] init];
    self.bottomBarView.translatesAutoresizingMaskIntoConstraints = NO;
    UIButtonConfiguration *addCfg = [UIButtonConfiguration tintedButtonConfiguration];
    UIButtonConfiguration *impCfg = [UIButtonConfiguration filledButtonConfiguration];
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 260000
    if (@available(iOS 26.0, *)) {
        addCfg = [UIButtonConfiguration glassButtonConfiguration];
        impCfg = [UIButtonConfiguration prominentGlassButtonConfiguration];
    }
#endif
    for (UIButtonConfiguration *config in @[addCfg, impCfg]) {
        config.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
        config.imagePadding = 7;
        config.contentInsets = NSDirectionalEdgeInsetsMake(14, 10, 14, 10);
    }
    UIButtonConfiguration *cancelCfg = [addCfg copy];
    addCfg.title = @"ファイル追加";
    addCfg.image = [UIImage systemImageNamed:@"folder.badge.plus"];
    self.bottomPickButton = [UIButton buttonWithConfiguration:addCfg primaryAction:nil];
    self.bottomPickButton.titleLabel.adjustsFontSizeToFitWidth = YES;
    self.bottomPickButton.titleLabel.minimumScaleFactor = 0.75;
    [self.bottomPickButton addTarget:self action:@selector(onTapPickFiles:) forControlEvents:UIControlEventTouchUpInside];

#if MI_FILES_ONLY
    impCfg.title = @"ファイルに保存";
    impCfg.image = [UIImage systemImageNamed:@"square.and.arrow.down"];
#else
    impCfg.title = @"すべてインポート";
#endif
    self.importAllButton = [UIButton buttonWithConfiguration:impCfg primaryAction:nil];
    self.importAllButton.titleLabel.adjustsFontSizeToFitWidth = YES;
    self.importAllButton.titleLabel.minimumScaleFactor = 0.75;
    [self.importAllButton addTarget:self action:@selector(onTapImportAll:) forControlEvents:UIControlEventTouchUpInside];

    self.selectionButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.selectionButton addTarget:self action:@selector(onTapSelection) forControlEvents:UIControlEventTouchUpInside];

    cancelCfg.title = @"キャンセル";
    self.cancelSelectionButton = [UIButton buttonWithConfiguration:cancelCfg primaryAction:nil];
    [self.cancelSelectionButton addTarget:self action:@selector(endSelection) forControlEvents:UIControlEventTouchUpInside];
    UIButtonConfiguration *editCfg = [impCfg copy];
    editCfg.image = [UIImage systemImageNamed:@"pencil"];
    self.editSelectionButton = [UIButton buttonWithConfiguration:editCfg primaryAction:nil];
    [self.editSelectionButton addTarget:self action:@selector(editSelection) forControlEvents:UIControlEventTouchUpInside];

    UIStackView *barStack = [[UIStackView alloc] initWithArrangedSubviews:@[
        self.bottomPickButton, self.importAllButton, self.cancelSelectionButton, self.editSelectionButton
    ]];
    barStack.translatesAutoresizingMaskIntoConstraints = NO;
    barStack.axis = UILayoutConstraintAxisHorizontal;
    barStack.distribution = UIStackViewDistributionFillEqually;
    barStack.spacing = 12.0;
    [self.bottomBarView addSubview:barStack];
    [self.view addSubview:self.bottomBarView];

    // Empty State View
    UIScrollView *emptyScroll = [UIScrollView new];
    emptyScroll.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    self.emptyStateView = emptyScroll;
    self.emptyStateView.translatesAutoresizingMaskIntoConstraints = NO;

    UIImageView *heroIcon = [[UIImageView alloc] initWithImage:[UIImage imageNamed:@"Icon60x60"]];
    heroIcon.layer.cornerRadius = 22;
    heroIcon.layer.cornerCurve = kCACornerCurveContinuous;
    heroIcon.clipsToBounds = YES;
    [heroIcon.widthAnchor constraintEqualToConstant:96].active = YES;
    [heroIcon.heightAnchor constraintEqualToAnchor:heroIcon.widthAnchor].active = YES;
    heroIcon.contentMode = UIViewContentModeScaleAspectFit;

    UILabel *emptyTitle = [[UILabel alloc] init];
    emptyTitle.text = @"曲を追加";
    emptyTitle.font = [UIFont preferredFontForTextStyle:UIFontTextStyleTitle1];
    emptyTitle.adjustsFontForContentSizeCategory = YES;
    emptyTitle.textColor = [UIColor labelColor];
    emptyTitle.textAlignment = NSTextAlignmentCenter;

    UILabel *emptySub = [[UILabel alloc] init];
#if MI_FILES_ONLY
    emptySub.text = @"曲名やアートワークを編集して\nM4A でまとめて保存できます。";
#else
    emptySub.text = @".mp3 / .m4a / .aac ファイルを複数選択して、\nタグやアートワークを編集してからまとめて追加できます。";
#endif
    emptySub.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCallout];
    emptySub.adjustsFontForContentSizeCategory = YES;
    emptySub.textColor = [UIColor secondaryLabelColor];
    emptySub.textAlignment = NSTextAlignmentCenter;
    emptySub.numberOfLines = 0;

    UIButtonConfiguration *heroBtnCfg = [UIButtonConfiguration tintedButtonConfiguration];
    heroBtnCfg.title = @"曲ファイルを選ぶ";
    heroBtnCfg.subtitle = @"MP3・M4A・AAC を複数選択";
    heroBtnCfg.image = [UIImage systemImageNamed:@"folder.fill"];
    heroBtnCfg.imagePadding = 14;
    heroBtnCfg.titlePadding = 4;
    heroBtnCfg.titleAlignment = UIButtonConfigurationTitleAlignmentLeading;
    heroBtnCfg.cornerStyle = UIButtonConfigurationCornerStyleLarge;
    heroBtnCfg.contentInsets = NSDirectionalEdgeInsetsMake(16, 18, 16, 18);
    UIButton *heroPickBtn = [UIButton buttonWithConfiguration:heroBtnCfg primaryAction:nil];
    heroPickBtn.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
    [heroPickBtn addTarget:self action:@selector(onTapPickFiles:) forControlEvents:UIControlEventTouchUpInside];

    UIStackView *emptyStack = [[UIStackView alloc] initWithArrangedSubviews:@[heroIcon, emptyTitle, emptySub]];
#if MI_YOUTUBE_AUDIO
    UIButtonConfiguration *linkConfig = [UIButtonConfiguration filledButtonConfiguration];
    linkConfig.title = @"YouTube リンクから追加";
    linkConfig.subtitle = @"音声・曲名・画像を自動取得";
    linkConfig.image = [UIImage systemImageNamed:@"play.rectangle.fill"];
    linkConfig.imagePadding = 14;
    linkConfig.titlePadding = 4;
    linkConfig.titleAlignment = UIButtonConfigurationTitleAlignmentLeading;
    linkConfig.cornerStyle = UIButtonConfigurationCornerStyleLarge;
    linkConfig.contentInsets = heroBtnCfg.contentInsets;
    UIButton *link = [UIButton buttonWithConfiguration:linkConfig primaryAction:nil];
    link.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
    [link addTarget:self action:@selector(onTapYouTube) forControlEvents:UIControlEventTouchUpInside];
    [emptyStack addArrangedSubview:link];
    [link.widthAnchor constraintEqualToAnchor:emptyStack.widthAnchor].active = YES;
#endif
    [emptyStack addArrangedSubview:heroPickBtn];
    [heroPickBtn.widthAnchor constraintEqualToAnchor:emptyStack.widthAnchor].active = YES;
    emptyStack.translatesAutoresizingMaskIntoConstraints = NO;
    emptyStack.axis = UILayoutConstraintAxisVertical;
    emptyStack.alignment = UIStackViewAlignmentCenter;
    emptyStack.spacing = 14.0;
    [emptyStack setCustomSpacing:6.0 afterView:emptyTitle];
    [emptyStack setCustomSpacing:28.0 afterView:emptySub];
    [self.emptyStateView addSubview:emptyStack];
    [self.view addSubview:self.emptyStateView];
    NSLayoutConstraint *center = [emptyStack.centerYAnchor constraintEqualToAnchor:emptyScroll.frameLayoutGuide.centerYAnchor];
    center.priority = UILayoutPriorityDefaultHigh;
    NSLayoutConstraint *width = [emptyStack.widthAnchor constraintEqualToConstant:440];
    width.priority = UILayoutPriorityDefaultHigh;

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
#if MI_YOUTUBE_AUDIO
    self.cancelDownloadButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.cancelDownloadButton setTitle:@"キャンセル" forState:UIControlStateNormal];
    [self.cancelDownloadButton addTarget:self action:@selector(cancelDownload) forControlEvents:UIControlEventTouchUpInside];
    self.cancelDownloadButton.hidden = YES;
    [pStack addArrangedSubview:self.cancelDownloadButton];
#endif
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

        [barStack.topAnchor constraintEqualToAnchor:self.bottomBarView.topAnchor constant:12.0],
        [barStack.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor],
        [barStack.widthAnchor constraintLessThanOrEqualToConstant:580.0],
        [barStack.widthAnchor constraintLessThanOrEqualToAnchor:safe.widthAnchor constant:-40.0],
        [barStack.heightAnchor constraintGreaterThanOrEqualToConstant:48.0],
        [barStack.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-12.0],

        [self.tableView.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [self.tableView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.tableView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.tableView.bottomAnchor constraintEqualToAnchor:self.bottomBarView.topAnchor],

        [self.emptyStateView.topAnchor constraintEqualToAnchor:safe.topAnchor],
        [self.emptyStateView.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
        [self.emptyStateView.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
        [self.emptyStateView.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor],

        center, width,
        [emptyScroll.contentLayoutGuide.widthAnchor constraintEqualToAnchor:emptyScroll.frameLayoutGuide.widthAnchor],
        [emptyStack.centerXAnchor constraintEqualToAnchor:emptyScroll.contentLayoutGuide.centerXAnchor],
        [emptyStack.topAnchor constraintGreaterThanOrEqualToAnchor:emptyScroll.contentLayoutGuide.topAnchor constant:24],
        [emptyStack.bottomAnchor constraintEqualToAnchor:emptyScroll.contentLayoutGuide.bottomAnchor constant:-24],
        [emptyStack.widthAnchor constraintLessThanOrEqualToAnchor:emptyScroll.frameLayoutGuide.widthAnchor constant:-40],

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
    NSLayoutConstraint *barWidth = [barStack.widthAnchor constraintEqualToAnchor:safe.widthAnchor constant:-40.0];
    barWidth.priority = UILayoutPriorityDefaultHigh;
    barWidth.active = YES;
}

- (void)refreshUIState {
    BOOL hasTracks = (self.queuedTracks.count > 0);
    BOOL reveal = self.bottomBarView.hidden && hasTracks && !UIAccessibilityIsReduceMotionEnabled();
    self.emptyStateView.hidden = hasTracks;
    self.tableView.hidden = !hasTracks;
    self.bottomBarView.hidden = !hasTracks;
    self.importAllButton.enabled = hasTracks;
    [self updateSelectionControls];
    [self.tableView reloadData];
    if (reveal) {
        self.bottomBarView.alpha = 0;
        self.bottomBarView.transform = CGAffineTransformMakeTranslation(0, 12);
        [UIView animateWithDuration:0.28 delay:0 options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionAllowUserInteraction animations:^{
            self.bottomBarView.alpha = 1;
            self.bottomBarView.transform = CGAffineTransformIdentity;
        } completion:nil];
    }
}

#pragma mark - Queue selection

- (void)updateSelectionControls {
    BOOL selecting = self.selectingTracks;
#if MI_YOUTUBE_AUDIO
    self.linkButton.enabled = !selecting && self.progressOverlay.hidden;
#endif
    NSUInteger count = self.tableView.indexPathsForSelectedRows.count;
    self.bottomPickButton.hidden = selecting;
    self.importAllButton.hidden = selecting;
    self.cancelSelectionButton.hidden = !selecting;
    self.editSelectionButton.hidden = !selecting;
    self.editSelectionButton.enabled = count > 0;
    UIButtonConfiguration *config = self.editSelectionButton.configuration;
    config.title = [NSString stringWithFormat:@"%lu曲を編集", (unsigned long)count];
    self.editSelectionButton.configuration = config;

    self.selectionButton.hidden = self.queuedTracks.count < 2;
    NSString *title = selecting ? (count == self.queuedTracks.count ? @"全解除" : @"全選択") : @"複数選択";
    [self.selectionButton setTitle:title forState:UIControlStateNormal];
}

- (void)onTapSelection {
    if (!self.selectingTracks) {
        self.selectingTracks = YES;
        [self.tableView setEditing:YES animated:YES];
    } else if (self.tableView.indexPathsForSelectedRows.count == self.queuedTracks.count) {
        for (NSIndexPath *path in self.tableView.indexPathsForSelectedRows) {
            [self.tableView deselectRowAtIndexPath:path animated:NO];
        }
    } else {
        for (NSUInteger i = 0; i < self.queuedTracks.count; i++) {
            NSIndexPath *path = [NSIndexPath indexPathForRow:(NSInteger)i inSection:0];
            [self.tableView selectRowAtIndexPath:path animated:NO scrollPosition:UITableViewScrollPositionNone];
        }
    }
    [self updateSelectionControls];
}

- (void)endSelection {
    self.selectingTracks = NO;
    [self.tableView setEditing:NO animated:YES];
    [self refreshUIState];
}

- (void)editSelection {
    NSMutableIndexSet *indices = [NSMutableIndexSet indexSet];
    for (NSIndexPath *path in self.tableView.indexPathsForSelectedRows) {
        [indices addIndex:(NSUInteger)path.row];
    }
    if (!indices.count) return;
    NSArray *tracks = [self.queuedTracks objectsAtIndexes:indices];
    __weak typeof(self) weakSelf = self;
    MITrackEditorViewController *editor = [[MITrackEditorViewController alloc] initWithTracks:tracks onSave:^{
        [weakSelf endSelection];
    }];
    editor.hidesBottomBarWhenPushed = YES;
    [self.navigationController pushViewController:editor animated:YES];
}

#pragma mark - Progress

- (void)showProgressWithHeader:(NSString *)header
                         count:(NSString *)countText
                         title:(NSString *)titleText
                      fraction:(float)fraction {
    self.progressHeaderLabel.text = header ?: @"処理中";
    self.progressCountLabel.text = countText ?: @"";
    self.progressCountLabel.hidden = (countText.length == 0);
    self.progressTitleLabel.text = titleText ?: @"";
    self.progressBar.hidden = (fraction < 0.0f);
    BOOL animate = !self.progressOverlay.hidden && fraction > self.progressBar.progress && !UIAccessibilityIsReduceMotionEnabled();
    [self.progressBar setProgress:MAX(0, fraction) animated:animate];
    [self.progressSpinner startAnimating];
    self.progressOverlay.hidden = NO;
    self.tabBarController.tabBar.userInteractionEnabled = NO;
#if MI_YOUTUBE_AUDIO
    self.linkButton.enabled = NO;
    self.cancelDownloadButton.hidden = self.download == nil;
#endif
}

- (void)hideProgressOverlay {
    [self.progressSpinner stopAnimating];
    self.progressOverlay.hidden = YES;
    self.tabBarController.tabBar.userInteractionEnabled = YES;
#if MI_YOUTUBE_AUDIO
    self.linkButton.enabled = !self.selectingTracks;
    self.cancelDownloadButton.hidden = YES;
#endif
}

- (void)showAlertTitle:(NSString *)title message:(NSString *)message {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:title
                                                                message:message
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

#if !MI_FILES_ONLY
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

#endif

#if MI_YOUTUBE_AUDIO
#pragma mark - YouTube audio

- (void)onTapYouTube {
    if (self.selectingTracks || !self.progressOverlay.hidden) return;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"YouTube リンクから追加"
                                                                  message:@"動画の音声を取り込みリストに追加します。"
                                                           preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.placeholder = @"https://youtu.be/…";
        field.keyboardType = UIKeyboardTypeURL;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    UITextField *field = alert.textFields.firstObject;
    [alert addAction:[UIAlertAction actionWithTitle:@"キャンセル" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"追加" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        (void)action;
        [self startDownload:field.text ?: @""];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)cancelDownload {
    [self.download cancel];
    self.download = nil;
    [self hideProgressOverlay];
}

- (void)startDownload:(NSString *)link {
    MIYouTubeDownload *download = [[MIYouTubeDownload alloc] init];
    self.download = download;
    [self showProgressWithHeader:@"YouTube" count:@"" title:@"動画情報を取得中…" fraction:-1];
    NSURL *directory = [NSURL fileURLWithPath:[MIMediaBridge stagingDirectory] isDirectory:YES];
    __weak typeof(self) weakSelf = self;
    __weak MIYouTubeDownload *current = download;
    [download startWithLink:link directory:directory progress:^(NSString *title, float fraction) {
        if (!current || weakSelf.download != current) return;
        NSString *count = fraction < 0 ? @"" : [NSString stringWithFormat:@"%.0f%%", fraction * 100];
        [weakSelf showProgressWithHeader:@"音声を取得中" count:count title:title fraction:fraction];
    } completion:^(NSURL *url, NSString *title, NSData *artwork, NSString *message) {
        if (!current || weakSelf.download != current) {
            if (url) [NSFileManager.defaultManager removeItemAtURL:url error:nil];
            return;
        }
        if (!url) {
            weakSelf.download = nil;
            [weakSelf hideProgressOverlay];
            [MIIslandToast showType:MIIslandToastTypeError title:@"追加できませんでした" message:message];
            return;
        }
        [weakSelf finishDownload:current url:url title:title artwork:artwork];
    }];
}

- (void)finishDownload:(MIYouTubeDownload *)download url:(NSURL *)url title:(NSString *)title artwork:(NSData *)artwork {
    [self showProgressWithHeader:@"曲情報を解析中" count:@"" title:title fraction:1];
    [MIMediaBridge readAudioMetadataAtURL:url completion:^(MITrackMetadata *track, NSString *warning, NSError *error) {
        (void)warning;
        if (track && !error) {
            track.title = title;
            track.artworkJPEGData = [MIMediaBridge normalizeArtworkImageData:artwork] ?: track.artworkJPEGData;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!track || error || self.download != download) {
                [NSFileManager.defaultManager removeItemAtURL:url error:nil];
                if (self.download != download) return;
                [MIIslandToast showType:MIIslandToastTypeError title:@"追加できませんでした" message:@"音声を読み込めませんでした。"];
            } else {
                [self.queuedTracks addObject:track];
                [self refreshUIState];
                NSString *size = [NSByteCountFormatter stringFromByteCount:track.fileSize countStyle:NSByteCountFormatterCountStyleFile];
                [MIIslandToast showType:MIIslandToastTypeSuccess title:@"音声のダウンロード完了"
                                message:[NSString stringWithFormat:@"%@  ·  %@", size, title]];
            }
            self.download = nil;
            [self hideProgressOverlay];
        });
    }];
}
#endif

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
#if MI_FILES_ONLY
    if (controller == self.exportPicker) {
        [self clearExports];
        if (!urls.count) return;
        NSError *error = nil;
        if (![MIFileHistoryViewController recordSavedTracks:self.queuedTracks error:&error]) {
            [MIIslandToast showType:MIIslandToastTypeWarning title:@"保存しましたが履歴を記録できませんでした"
                            message:error.localizedDescription];
        } else {
            [MIIslandToast showType:MIIslandToastTypeSuccess title:@"保存しました" message:@"「履歴」で確認できます。"];
        }
        return;
    }
#endif
    (void)controller;
    if (!urls.count) return;

    [self loadPickedURLs:urls atIndex:0 loadedTracks:[NSMutableArray array]];
}

// Start the next copy only after AVFoundation has finished with the previous file.
// The main queue owns the ordered results and all progress updates.
- (void)loadPickedURLs:(NSArray<NSURL *> *)urls
               atIndex:(NSUInteger)index
          loadedTracks:(NSMutableArray<MITrackMetadata *> *)tracks {
    if (index == urls.count) {
        [self.queuedTracks addObjectsFromArray:tracks];
        [self refreshUIState];
        [self hideProgressOverlay];
        NSUInteger failed = urls.count - tracks.count;
        if (failed) {
            NSString *message = [NSString stringWithFormat:@"%lu曲を追加しました。%lu件のファイルを読み込めませんでした。",
                                 (unsigned long)tracks.count, (unsigned long)failed];
            [MIIslandToast showType:tracks.count ? MIIslandToastTypeWarning : MIIslandToastTypeError
                              title:tracks.count ? @"一部のファイルをスキップしました" : @"曲を追加できませんでした"
                            message:message];
        }
        return;
    }

    NSURL *source = urls[index];
    [self showProgressWithHeader:@"読み込み中"
                           count:[NSString stringWithFormat:@"%lu / %lu", (unsigned long)(index + 1), (unsigned long)urls.count]
                           title:source.lastPathComponent
                        fraction:(float)index / (float)urls.count];

    dispatch_async(self.workQueue, ^{
        NSFileManager *fm = NSFileManager.defaultManager;
        NSString *directory = [[MIMediaBridge stagingDirectory] stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        NSURL *destination = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:source.lastPathComponent]];
        void (^finish)(MITrackMetadata *) = ^(MITrackMetadata *track) {
            if (!track) [fm removeItemAtPath:directory error:nil];
            dispatch_async(dispatch_get_main_queue(), ^{
                if (track) [tracks addObject:track];
                [self loadPickedURLs:urls atIndex:index + 1 loadedTracks:tracks];
            });
        };

        if (![fm createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:nil] ||
            ![fm copyItemAtURL:source toURL:destination error:nil]) {
            finish(nil);
            return;
        }
        [MIMediaBridge readAudioMetadataAtURL:destination completion:^(MITrackMetadata *meta, NSString *warning, NSError *error) {
            (void)warning;
            finish(error ? nil : meta);
        }];
    });
}

#if MI_FILES_ONLY
#pragma mark - Export to Files

- (NSURL *)exportDirectory {
    NSURL *staging = [NSURL fileURLWithPath:[MIMediaBridge stagingDirectory] isDirectory:YES];
    return [staging URLByAppendingPathComponent:@"Exports" isDirectory:YES];
}

- (void)clearExports {
    [NSFileManager.defaultManager removeItemAtURL:self.exportDirectory error:nil];
}

- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller {
    (void)controller;
    [self clearExports];
}

- (void)onTapImportAll:(id)sender {
    (void)sender;
    if (!self.queuedTracks.count || !self.progressOverlay.hidden) return;
    [self clearExports];
    [self exportTracks:self.queuedTracks.copy files:[NSMutableArray array]];
}

- (void)exportTracks:(NSArray<MITrackMetadata *> *)tracks files:(NSMutableArray<NSURL *> *)files {
    if (files.count == tracks.count) {
        [self hideProgressOverlay];
        UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc]
            initForExportingURLs:files asCopy:YES];
        self.exportPicker = picker;
        picker.delegate = self;
        picker.popoverPresentationController.sourceView = self.importAllButton;
        picker.popoverPresentationController.sourceRect = self.importAllButton.bounds;
        [self presentViewController:picker animated:YES completion:nil];
        return;
    }
    MITrackMetadata *track = tracks[files.count];
    NSString *count = [NSString stringWithFormat:@"%lu / %lu", (unsigned long)files.count + 1, (unsigned long)tracks.count];
    [self showProgressWithHeader:@"M4A に書き出し中" count:count title:track.title
                        fraction:(float)files.count / (float)tracks.count];
    NSURL *directory = self.exportDirectory;
    dispatch_async(self.workQueue, ^{
        [MIAudioExporter exportTrack:track directory:directory completion:^(NSURL *url, NSError *error) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (!url) {
                    [self clearExports];
                    [self hideProgressOverlay];
                    [self showAlertTitle:@"書き出しに失敗しました"
                                 message:[NSString stringWithFormat:@"%@\n%@", track.title, error.localizedDescription]];
                    return;
                }
                [files addObject:url];
                [self exportTracks:tracks files:files];
            });
        }];
    });
}
#else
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

#endif

#pragma mark - UITableViewDataSource & Delegate

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView;
    (void)section;
    return (NSInteger)self.queuedTracks.count;
}

- (UIView *)tableView:(UITableView *)tableView viewForHeaderInSection:(NSInteger)section {
    (void)tableView;
    (void)section;
    if (!self.queuedTracks.count) return nil;
    UILabel *label = [[UILabel alloc] init];
    double total = 0;
    for (MITrackMetadata *track in self.queuedTracks) total += track.durationSeconds;
    NSInteger seconds = (NSInteger)llround(total);
    label.text = [NSString stringWithFormat:@"%lu曲  ·  %ld分%02ld秒", (unsigned long)self.queuedTracks.count,
                  (long)(seconds / 60), (long)(seconds % 60)];
    label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    label.textColor = [UIColor secondaryLabelColor];
    label.adjustsFontForContentSizeCategory = YES;
    label.numberOfLines = 0;
    UIStackView *header = [[UIStackView alloc] initWithArrangedSubviews:@[label, self.selectionButton]];
    header.spacing = 8.0;
    header.alignment = UIStackViewAlignmentCenter;
    [self.selectionButton setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [header.heightAnchor constraintGreaterThanOrEqualToConstant:44.0].active = YES;
    return header;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    MIQueuedTrackCell *cell = [tableView dequeueReusableCellWithIdentifier:@"QueuedTrackCell" forIndexPath:indexPath];
    MITrackMetadata *track = self.queuedTracks[(NSUInteger)indexPath.row];
    [cell configureWithTrack:track];
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    if (self.selectingTracks) {
        [self updateSelectionControls];
        return;
    }
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSUInteger idx = (NSUInteger)indexPath.row;
    MITrackMetadata *track = self.queuedTracks[idx];
    __weak typeof(self) weakSelf = self;
    MITrackEditorViewController *editor = [[MITrackEditorViewController alloc] initWithTrack:track onSave:^(MITrackMetadata *updatedTrack) {
        (void)updatedTrack;
        [weakSelf.tableView reconfigureRowsAtIndexPaths:@[indexPath]];
    }];
    editor.hidesBottomBarWhenPushed = YES;
    [self.navigationController pushViewController:editor animated:YES];
}

- (void)tableView:(UITableView *)tableView didDeselectRowAtIndexPath:(NSIndexPath *)indexPath {
    if (self.selectingTracks) [self updateSelectionControls];
}

- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView
trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView;
    if (self.selectingTracks) return nil;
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
