/*
 * MusicImporter - About & License screen
 * Copyright (C) 2026 Katuneko
 * Licensed under the GNU General Public License v3.0 (see LICENSE).
 */

#import "MIAboutViewController.h"
#import "MIDiagnosticsViewController.h"

@interface MIAboutViewController ()
@property (nonatomic, strong) MISigningInfo *signingInfo;
@property (nonatomic, strong, nullable) dispatch_queue_t workQueue;
@end

@implementation MIAboutViewController

- (instancetype)init {
    return [self initWithSigningInfo:nil workQueue:nil];
}

- (instancetype)initWithSigningInfo:(MISigningInfo *)signingInfo {
    return [self initWithSigningInfo:signingInfo workQueue:nil];
}

- (instancetype)initWithSigningInfo:(MISigningInfo *)signingInfo
                          workQueue:(dispatch_queue_t)workQueue {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _signingInfo = signingInfo ?: [MISigningDetector detectCurrentAppSigningWithLogger:nil];
        _workQueue = workQueue;
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"このアプリについて";
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];

    UIScrollView *scroll = [[UIScrollView alloc] init];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    scroll.alwaysBounceVertical = YES;
    [self.view addSubview:scroll];

    UIStackView *stack = [[UIStackView alloc] init];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 16.0;
    [scroll addSubview:stack];

    NSString *ver = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"1.0.1";

    // App Header Card
    UIView *headerCard = [self makeCard];
    UILabel *appNameLbl = [[UILabel alloc] init];
    appNameLbl.text = @"MusicImporter";
    appNameLbl.font = [UIFont systemFontOfSize:24 weight:UIFontWeightBold];
    appNameLbl.textColor = [UIColor labelColor];

    UILabel *verLbl = [[UILabel alloc] init];
    verLbl.text = [NSString stringWithFormat:@"バージョン %@", ver];
    verLbl.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
    verLbl.textColor = [UIColor secondaryLabelColor];

    UILabel *authorLbl = [[UILabel alloc] init];
    authorLbl.text = @"Katuneko  |  hotd0g by lostfnm / Simon Münch (GPL-3.0)";
    authorLbl.font = [UIFont systemFontOfSize:13];
    authorLbl.textColor = [UIColor secondaryLabelColor];
    authorLbl.numberOfLines = 0;

    UIStackView *hdrStack = [[UIStackView alloc] initWithArrangedSubviews:@[ appNameLbl, verLbl, authorLbl ]];
    hdrStack.translatesAutoresizingMaskIntoConstraints = NO;
    hdrStack.axis = UILayoutConstraintAxisVertical;
    hdrStack.spacing = 4.0;
    [headerCard addSubview:hdrStack];
    [self pinEdge:hdrStack inView:headerCard inset:16.0];
    [stack addArrangedSubview:headerCard];

    // Signing Info Card
    UIView *signCard = [self makeCard];
    UILabel *signTitle = [[UILabel alloc] init];
    signTitle.text = @"署名情報";
    signTitle.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    signTitle.textColor = [UIColor labelColor];

    MISigningInfo *sInfo = self.signingInfo ?: [MISigningDetector detectCurrentAppSigningWithLogger:nil];
    NSString *expStr = @"なし";
    if (sInfo.expirationDate) {
        NSDateFormatter *df = [[NSDateFormatter alloc] init];
        df.dateFormat = @"yyyy/MM/dd HH:mm";
        expStr = [df stringFromDate:sInfo.expirationDate];
    }
    UILabel *signBody = [[UILabel alloc] init];
    signBody.text = [NSString stringWithFormat:@"署名タイプ: %@\nプロファイル有効期限: %@",
                     sInfo.signingLabel ?: @"その他",
                     expStr];
    signBody.font = [UIFont systemFontOfSize:14];
    signBody.textColor = [UIColor secondaryLabelColor];
    signBody.numberOfLines = 0;

    UIStackView *signStack = [[UIStackView alloc] initWithArrangedSubviews:@[ signTitle, signBody ]];
    signStack.translatesAutoresizingMaskIntoConstraints = NO;
    signStack.axis = UILayoutConstraintAxisVertical;
    signStack.spacing = 8.0;
    [signCard addSubview:signStack];
    [self pinEdge:signStack inView:signCard inset:16.0];
    [stack addArrangedSubview:signCard];

    // Read-only Self-Diagnostics Card
    UIView *diagCard = [self makeCard];
    UILabel *diagTitle = [[UILabel alloc] init];
    diagTitle.text = @"自己診断";
    diagTitle.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    diagTitle.textColor = [UIColor labelColor];

    UILabel *diagBody = [[UILabel alloc] init];
    diagBody.text = @"取り込み済み曲の DB 行・アートワーク状態や署名種別を読み取り専用で確認し、テキストとして書き出します（ライブラリ変更は行いません）。";
    diagBody.font = [UIFont systemFontOfSize:13];
    diagBody.textColor = [UIColor secondaryLabelColor];
    diagBody.numberOfLines = 0;

    UIButtonConfiguration *diagCfg = [UIButtonConfiguration tintedButtonConfiguration];
    diagCfg.title = @"自己診断を開く";
    diagCfg.cornerStyle = UIButtonConfigurationCornerStyleMedium;
    diagCfg.contentInsets = NSDirectionalEdgeInsetsMake(10, 14, 10, 14);
    UIButton *diagBtn = [UIButton buttonWithConfiguration:diagCfg primaryAction:nil];
    [diagBtn addTarget:self action:@selector(onTapDiagnostics:) forControlEvents:UIControlEventTouchUpInside];

    UIStackView *diagStack = [[UIStackView alloc] initWithArrangedSubviews:@[ diagTitle, diagBody, diagBtn ]];
    diagStack.translatesAutoresizingMaskIntoConstraints = NO;
    diagStack.axis = UILayoutConstraintAxisVertical;
    diagStack.spacing = 10.0;
    [diagCard addSubview:diagStack];
    [self pinEdge:diagStack inView:diagCard inset:16.0];
    [stack addArrangedSubview:diagCard];

    // Notes Card
    UIView *notesCard = [self makeCard];
    UILabel *notesTitle = [[UILabel alloc] init];
    notesTitle.text = @"ご注意";
    notesTitle.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    notesTitle.textColor = [UIColor labelColor];

    UILabel *notesBody = [[UILabel alloc] init];
    notesBody.text =
        @"・ご利用前に設定アプリで「Siri」をオンにしてください。\n"
        @"・「ライブラリを同期 (Sync Library)」がオンの場合、次回のクラウド照合時に取り込んだ楽曲が削除または非表示になる可能性があります。\n"
        @"・本アプリによるライブラリの変更は自己責任でご利用ください（取り込み・削除の前に自動バックアップが保存されます）。";
    notesBody.font = [UIFont systemFontOfSize:14];
    notesBody.textColor = [UIColor secondaryLabelColor];
    notesBody.numberOfLines = 0;

    UIStackView *notesStack = [[UIStackView alloc] initWithArrangedSubviews:@[ notesTitle, notesBody ]];
    notesStack.translatesAutoresizingMaskIntoConstraints = NO;
    notesStack.axis = UILayoutConstraintAxisVertical;
    notesStack.spacing = 8.0;
    [notesCard addSubview:notesStack];
    [self pinEdge:notesStack inView:notesCard inset:16.0];
    [stack addArrangedSubview:notesCard];

    // License Card
    UIView *licCard = [self makeCard];
    UILabel *licTitle = [[UILabel alloc] init];
    licTitle.text = @"ライセンス (GNU GPL v3.0)";
    licTitle.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    licTitle.textColor = [UIColor labelColor];

    NSString *licPath = [[NSBundle mainBundle] pathForResource:@"LICENSE" ofType:nil];
    NSString *licText = licPath ? [NSString stringWithContentsOfFile:licPath encoding:NSUTF8StringEncoding error:nil] : nil;
    if (!licText.length) {
        licText = @"GNU GENERAL PUBLIC LICENSE Version 3 (GPL-3.0).\nSee LICENSE file bundled with MusicImporter.";
    }

    UITextView *licView = [[UITextView alloc] init];
    licView.translatesAutoresizingMaskIntoConstraints = NO;
    licView.editable = NO;
    licView.selectable = YES;
    licView.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightRegular];
    licView.textColor = [UIColor secondaryLabelColor];
    licView.backgroundColor = [UIColor tertiarySystemFillColor];
    licView.layer.cornerRadius = 8.0;
    licView.textContainerInset = UIEdgeInsetsMake(10, 10, 10, 10);
    licView.text = licText;
    [licView.heightAnchor constraintEqualToConstant:280.0].active = YES;

    UIStackView *licStack = [[UIStackView alloc] initWithArrangedSubviews:@[ licTitle, licView ]];
    licStack.translatesAutoresizingMaskIntoConstraints = NO;
    licStack.axis = UILayoutConstraintAxisVertical;
    licStack.spacing = 10.0;
    [licCard addSubview:licStack];
    [self pinEdge:licStack inView:licCard inset:16.0];
    [stack addArrangedSubview:licCard];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:safe.topAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],

        [stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:16.0],
        [stack.leadingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.leadingAnchor constant:16.0],
        [stack.trailingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.trailingAnchor constant:-16.0],
        [stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-24.0]
    ]];
}

- (void)onTapDiagnostics:(id)sender {
    (void)sender;
    MIDiagnosticsViewController *vc = [[MIDiagnosticsViewController alloc] initWithSigningInfo:self.signingInfo
                                                                                     workQueue:self.workQueue];
    [self.navigationController pushViewController:vc animated:YES];
}

- (UIView *)makeCard {
    UIView *v = [[UIView alloc] init];
    v.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    v.layer.cornerRadius = 12.0;
    return v;
}

- (void)pinEdge:(UIView *)child inView:(UIView *)parent inset:(CGFloat)inset {
    [NSLayoutConstraint activateConstraints:@[
        [child.topAnchor constraintEqualToAnchor:parent.topAnchor constant:inset],
        [child.leadingAnchor constraintEqualToAnchor:parent.leadingAnchor constant:inset],
        [child.trailingAnchor constraintEqualToAnchor:parent.trailingAnchor constant:-inset],
        [child.bottomAnchor constraintEqualToAnchor:parent.bottomAnchor constant:-inset]
    ]];
}

@end
