/*
 * MusicImporter - Per-track metadata & artwork editor screen
 * Copyright (C) 2026 Katuneko
 * Licensed under the GNU General Public License v3.0 (see LICENSE).
 */

#import "MITrackEditorViewController.h"
#import "MIMediaBridge.h"
#import "MIIslandToast.h"
#import <PhotosUI/PhotosUI.h>
#import <AVFoundation/AVFoundation.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

@interface MITrackEditorViewController () <UITextFieldDelegate, PHPickerViewControllerDelegate, UIDocumentPickerDelegate, AVAudioPlayerDelegate>
@property (nonatomic, strong) AVAudioPlayer *player;
@property (nonatomic, strong) UIButton *previewButton;
@property (nonatomic, strong) UISlider *previewPosition;
@property (nonatomic, strong) UILabel *elapsedLabel;
@property (nonatomic, strong) NSTimer *previewTimer;
@property (nonatomic, copy) NSArray<MITrackMetadata *> *tracks;
@property (nonatomic, assign) BOOL batchEditing;
@property (nonatomic, copy) void (^onSave)(void);

@property (nonatomic, strong, nullable) NSData *editedArtworkJPEGData;
@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) UIImageView *artworkImageView;
@property (nonatomic, strong) UIImageView *placeholderIconView;
@property (nonatomic, strong) UIButton *artworkButton;
@property (nonatomic, strong) UIButton *removeArtworkButton;

@property (nonatomic, strong) UITextField *titleField;
@property (nonatomic, strong) UITextField *artistField;
@property (nonatomic, strong) UITextField *albumField;
@property (nonatomic, strong) UITextField *albumArtistField;
@property (nonatomic, strong) UITextField *genreField;
@property (nonatomic, strong) UITextField *composerField;
@property (nonatomic, strong) UITextField *yearField;
@property (nonatomic, strong) UITextField *trackNumberField;
@property (nonatomic, strong) UITextField *trackCountField;
@property (nonatomic, strong) UITextField *discNumberField;
@property (nonatomic, strong) UITextField *discCountField;
@end

@implementation MITrackEditorViewController

- (instancetype)initWithTrack:(MITrackMetadata *)track onSave:(void (^)(MITrackMetadata *))onSave {
    return [self initWithTracks:@[track] batchEditing:NO onSave:^{
        if (onSave) onSave(track);
    }];
}

- (instancetype)initWithTracks:(NSArray<MITrackMetadata *> *)tracks onSave:(void (^)(void))onSave {
    return [self initWithTracks:tracks batchEditing:YES onSave:onSave];
}

- (instancetype)initWithTracks:(NSArray<MITrackMetadata *> *)tracks batchEditing:(BOOL)batchEditing onSave:(void (^)(void))onSave {
    NSParameterAssert(tracks.count > 0);
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _tracks = [tracks copy];
        _onSave = [onSave copy];
        _batchEditing = batchEditing;
        if (!batchEditing) _editedArtworkJPEGData = tracks.firstObject.artworkJPEGData;
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = self.batchEditing
        ? [NSString stringWithFormat:@"%lu曲を一括編集", (unsigned long)self.tracks.count]
        : @"曲情報の編集";
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];

    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"キャンセル"
                                                                             style:UIBarButtonItemStylePlain
                                                                            target:self
                                                                            action:@selector(onTapCancel:)];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"保存"
                                                                              style:UIBarButtonItemStyleDone
                                                                             target:self
                                                                             action:@selector(onTapSave:)];

    [self buildFormUI];
    if (!self.batchEditing) [self populateFieldsFromTrack:self.tracks.firstObject];
    [self refreshArtworkPreview];
}

- (UIView *)makeCardContainer {
    UIView *card = [[UIView alloc] init];
    card.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    card.layer.cornerRadius = 18;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    return card;
}

- (UITextField *)makeFieldRowInStack:(UIStackView *)stack
                             caption:(NSString *)caption
                         placeholder:(NSString *)placeholder
                        keyboardType:(UIKeyboardType)kbType
                        includeSepAfter:(BOOL)includeSep {
    UIView *row = [[UIView alloc] init];

    UILabel *lbl = [[UILabel alloc] init];
    lbl.translatesAutoresizingMaskIntoConstraints = NO;
    lbl.text = caption;
    lbl.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    lbl.adjustsFontForContentSizeCategory = YES;
    lbl.textColor = [UIColor secondaryLabelColor];

    UITextField *tf = [[UITextField alloc] init];
    tf.translatesAutoresizingMaskIntoConstraints = NO;
    tf.placeholder = self.batchEditing ? @"変更しない" : placeholder;
    tf.accessibilityLabel = caption;
    tf.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    tf.adjustsFontForContentSizeCategory = YES;
    tf.textColor = [UIColor labelColor];
    tf.clearButtonMode = UITextFieldViewModeWhileEditing;
    tf.keyboardType = kbType;
    tf.returnKeyType = UIReturnKeyNext;
    tf.delegate = self;

    [row addSubview:lbl];
    [row addSubview:tf];
    [NSLayoutConstraint activateConstraints:@[
        [lbl.topAnchor constraintEqualToAnchor:row.topAnchor constant:10.0],
        [lbl.leadingAnchor constraintEqualToAnchor:row.leadingAnchor constant:14.0],
        [lbl.trailingAnchor constraintEqualToAnchor:row.trailingAnchor constant:-14.0],

        [tf.topAnchor constraintEqualToAnchor:lbl.bottomAnchor constant:4.0],
        [tf.leadingAnchor constraintEqualToAnchor:row.leadingAnchor constant:14.0],
        [tf.trailingAnchor constraintEqualToAnchor:row.trailingAnchor constant:-14.0],
        [tf.bottomAnchor constraintEqualToAnchor:row.bottomAnchor constant:-10.0],
        [tf.heightAnchor constraintGreaterThanOrEqualToConstant:28.0]
    ]];
    [stack addArrangedSubview:row];

    if (includeSep) {
        UIView *sepWrap = [[UIView alloc] init];
        UIView *sep = [[UIView alloc] init];
        sep.translatesAutoresizingMaskIntoConstraints = NO;
        sep.backgroundColor = [UIColor separatorColor];
        [sepWrap addSubview:sep];
        [NSLayoutConstraint activateConstraints:@[
            [sep.topAnchor constraintEqualToAnchor:sepWrap.topAnchor],
            [sep.bottomAnchor constraintEqualToAnchor:sepWrap.bottomAnchor],
            [sep.leadingAnchor constraintEqualToAnchor:sepWrap.leadingAnchor constant:14.0],
            [sep.trailingAnchor constraintEqualToAnchor:sepWrap.trailingAnchor],
            [sep.heightAnchor constraintEqualToConstant:0.5]
        ]];
        [stack addArrangedSubview:sepWrap];
    }
    return tf;
}

- (UIView *)makeHalfNumberInputWithCaption:(NSString *)caption
                               placeholder:(NSString *)placeholder
                                  outField:(UITextField * __strong *)outField {
    UIView *box = [[UIView alloc] init];
    UILabel *lbl = [[UILabel alloc] init];
    lbl.translatesAutoresizingMaskIntoConstraints = NO;
    lbl.text = caption;
    lbl.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    lbl.adjustsFontForContentSizeCategory = YES;
    lbl.numberOfLines = 0;
    lbl.textColor = [UIColor secondaryLabelColor];

    UITextField *tf = [[UITextField alloc] init];
    tf.translatesAutoresizingMaskIntoConstraints = NO;
    tf.placeholder = placeholder;
    tf.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    tf.adjustsFontForContentSizeCategory = YES;
    tf.textColor = [UIColor labelColor];
    tf.keyboardType = UIKeyboardTypeNumberPad;
    tf.accessibilityLabel = caption;
    tf.clearButtonMode = UITextFieldViewModeWhileEditing;
    tf.returnKeyType = UIReturnKeyDone;
    tf.delegate = self;

    [box addSubview:lbl];
    [box addSubview:tf];
    [NSLayoutConstraint activateConstraints:@[
        [lbl.topAnchor constraintEqualToAnchor:box.topAnchor constant:10.0],
        [lbl.leadingAnchor constraintEqualToAnchor:box.leadingAnchor constant:14.0],
        [lbl.trailingAnchor constraintEqualToAnchor:box.trailingAnchor constant:-8.0],

        [tf.topAnchor constraintEqualToAnchor:lbl.bottomAnchor constant:4.0],
        [tf.leadingAnchor constraintEqualToAnchor:box.leadingAnchor constant:14.0],
        [tf.trailingAnchor constraintEqualToAnchor:box.trailingAnchor constant:-8.0],
        [tf.bottomAnchor constraintEqualToAnchor:box.bottomAnchor constant:-10.0],
        [tf.heightAnchor constraintGreaterThanOrEqualToConstant:28.0]
    ]];
    *outField = tf;
    return box;
}

- (void)buildFormUI {
    self.scrollView = [[UIScrollView alloc] init];
    self.scrollView.translatesAutoresizingMaskIntoConstraints = NO;
    self.scrollView.alwaysBounceVertical = YES;
    self.scrollView.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;
    [self.view addSubview:self.scrollView];

    UIStackView *rootStack = [[UIStackView alloc] init];
    rootStack.translatesAutoresizingMaskIntoConstraints = NO;
    rootStack.axis = UILayoutConstraintAxisVertical;
    rootStack.spacing = 16.0;
    [self.scrollView addSubview:rootStack];

    if (self.batchEditing) {
        UILabel *hint = [[UILabel alloc] init];
        hint.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
        hint.adjustsFontForContentSizeCategory = YES;
        hint.textColor = [UIColor secondaryLabelColor];
        hint.numberOfLines = 0;
        hint.text = @"入力した項目と選んだ画像を、選択した曲すべてに適用します。空欄の項目は各曲の情報を保持します。";
        [rootStack addArrangedSubview:hint];
    }

    // Artwork section
    UIView *artCard = [self makeCardContainer];
    UIView *artPreviewBox = [[UIView alloc] init];
    artPreviewBox.translatesAutoresizingMaskIntoConstraints = NO;
    artPreviewBox.backgroundColor = [UIColor tertiarySystemFillColor];
    artPreviewBox.layer.cornerRadius = 14.0;
    artPreviewBox.clipsToBounds = YES;

    self.artworkImageView = [[UIImageView alloc] init];
    self.artworkImageView.translatesAutoresizingMaskIntoConstraints = NO;
    self.artworkImageView.contentMode = UIViewContentModeScaleAspectFill;
    self.artworkImageView.clipsToBounds = YES;

    UIImageSymbolConfiguration *symCfg = [UIImageSymbolConfiguration configurationWithPointSize:36 weight:UIImageSymbolWeightMedium];
    self.placeholderIconView = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"photo" withConfiguration:symCfg]];
    self.placeholderIconView.translatesAutoresizingMaskIntoConstraints = NO;
    self.placeholderIconView.tintColor = [UIColor secondaryLabelColor];

    [artPreviewBox addSubview:self.placeholderIconView];
    [artPreviewBox addSubview:self.artworkImageView];
    [NSLayoutConstraint activateConstraints:@[
        [self.placeholderIconView.centerXAnchor constraintEqualToAnchor:artPreviewBox.centerXAnchor],
        [self.placeholderIconView.centerYAnchor constraintEqualToAnchor:artPreviewBox.centerYAnchor],
        [self.artworkImageView.topAnchor constraintEqualToAnchor:artPreviewBox.topAnchor],
        [self.artworkImageView.bottomAnchor constraintEqualToAnchor:artPreviewBox.bottomAnchor],
        [self.artworkImageView.leadingAnchor constraintEqualToAnchor:artPreviewBox.leadingAnchor],
        [self.artworkImageView.trailingAnchor constraintEqualToAnchor:artPreviewBox.trailingAnchor],
        [artPreviewBox.widthAnchor constraintEqualToConstant:104.0],
        [artPreviewBox.heightAnchor constraintEqualToAnchor:artPreviewBox.widthAnchor]
    ]];
    UITapGestureRecognizer *artTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(onTapArtwork:)];
    [artPreviewBox addGestureRecognizer:artTap];
    artPreviewBox.userInteractionEnabled = YES;

    UIButtonConfiguration *pickCfg = [UIButtonConfiguration tintedButtonConfiguration];
    pickCfg.title = @"画像を選ぶ";
    pickCfg.image = [UIImage systemImageNamed:@"photo"];
    pickCfg.imagePadding = 6;
    pickCfg.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    self.artworkButton = [UIButton buttonWithConfiguration:pickCfg primaryAction:nil];
    [self.artworkButton addTarget:self action:@selector(onTapArtwork:) forControlEvents:UIControlEventTouchUpInside];

    UIButtonConfiguration *remCfg = [UIButtonConfiguration plainButtonConfiguration];
    remCfg.title = [self removeArtworkTitle];
    remCfg.baseForegroundColor = [UIColor systemRedColor];
    self.removeArtworkButton = [UIButton buttonWithConfiguration:remCfg primaryAction:nil];
    [self.removeArtworkButton addTarget:self action:@selector(onTapRemoveArtwork:) forControlEvents:UIControlEventTouchUpInside];

    UIStackView *actions = [[UIStackView alloc] initWithArrangedSubviews:@[self.artworkButton, self.removeArtworkButton]];
    actions.axis = UILayoutConstraintAxisVertical;
    actions.spacing = 6;
    if (!self.batchEditing) {
        self.previewButton = [UIButton buttonWithConfiguration:[UIButtonConfiguration tintedButtonConfiguration] primaryAction:nil];
        [self.previewButton addTarget:self action:@selector(togglePreview) forControlEvents:UIControlEventTouchUpInside];
        [self updatePreviewButton];
        [actions insertArrangedSubview:self.previewButton atIndex:0];
    }
    UIStackView *artStack = [[UIStackView alloc] initWithArrangedSubviews:@[artPreviewBox, actions]];
    artStack.translatesAutoresizingMaskIntoConstraints = NO;
    artStack.axis = UIContentSizeCategoryIsAccessibilityCategory(self.traitCollection.preferredContentSizeCategory)
        ? UILayoutConstraintAxisVertical : UILayoutConstraintAxisHorizontal;
    artStack.alignment = UIStackViewAlignmentCenter;
    artStack.spacing = 16;
    UIStackView *artContents = [[UIStackView alloc] initWithArrangedSubviews:@[artStack]];
    artContents.axis = UILayoutConstraintAxisVertical;
    artContents.spacing = 12;
    artContents.translatesAutoresizingMaskIntoConstraints = NO;
    if (!self.batchEditing) {
        self.previewPosition = [UISlider new];
        self.previewPosition.accessibilityLabel = @"試聴位置";
        self.previewPosition.maximumValue = self.tracks.firstObject.durationSeconds;
        self.previewPosition.enabled = self.previewPosition.maximumValue > 0;
        [self.previewPosition addTarget:self action:@selector(seekPreview) forControlEvents:UIControlEventValueChanged];
        self.elapsedLabel = [UILabel new];
        self.elapsedLabel.text = @"0:00";
        UILabel *length = [UILabel new];
        length.text = MIPlaybackTime(self.previewPosition.maximumValue);
        for (UILabel *label in @[self.elapsedLabel, length]) {
            label.font = [UIFont monospacedDigitSystemFontOfSize:13 weight:UIFontWeightMedium];
            label.textColor = UIColor.secondaryLabelColor;
            [label setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        }
        UIStackView *timeline = [[UIStackView alloc] initWithArrangedSubviews:@[self.elapsedLabel, self.previewPosition, length]];
        timeline.spacing = 12;
        timeline.alignment = UIStackViewAlignmentCenter;
        [artContents addArrangedSubview:timeline];
    }
    [artCard addSubview:artContents];
    [NSLayoutConstraint activateConstraints:@[
        [artContents.topAnchor constraintEqualToAnchor:artCard.topAnchor constant:16.0],
        [artContents.leadingAnchor constraintEqualToAnchor:artCard.leadingAnchor constant:16.0],
        [artContents.trailingAnchor constraintEqualToAnchor:artCard.trailingAnchor constant:-16.0],
        [artContents.bottomAnchor constraintEqualToAnchor:artCard.bottomAnchor constant:-14.0]
    ]];
    [rootStack addArrangedSubview:artCard];

    // Text metadata card
    UIView *metaCard = [self makeCardContainer];
    UIStackView *metaStack = [[UIStackView alloc] init];
    metaStack.translatesAutoresizingMaskIntoConstraints = NO;
    metaStack.axis = UILayoutConstraintAxisVertical;
    [metaCard addSubview:metaStack];
    [NSLayoutConstraint activateConstraints:@[
        [metaStack.topAnchor constraintEqualToAnchor:metaCard.topAnchor],
        [metaStack.leadingAnchor constraintEqualToAnchor:metaCard.leadingAnchor],
        [metaStack.trailingAnchor constraintEqualToAnchor:metaCard.trailingAnchor],
        [metaStack.bottomAnchor constraintEqualToAnchor:metaCard.bottomAnchor]
    ]];

    if (!self.batchEditing) {
        self.titleField = [self makeFieldRowInStack:metaStack caption:@"タイトル" placeholder:@"曲名（未入力時はファイル名）" keyboardType:UIKeyboardTypeDefault includeSepAfter:YES];
    }
    self.artistField = [self makeFieldRowInStack:metaStack caption:@"アーティスト" placeholder:@"アーティスト名" keyboardType:UIKeyboardTypeDefault includeSepAfter:YES];
    self.albumField = [self makeFieldRowInStack:metaStack caption:@"アルバム" placeholder:@"アルバム名" keyboardType:UIKeyboardTypeDefault includeSepAfter:YES];
    self.albumArtistField = [self makeFieldRowInStack:metaStack caption:@"アルバムアーティスト" placeholder:@"空欄時はアーティストと同じ" keyboardType:UIKeyboardTypeDefault includeSepAfter:YES];
    self.genreField = [self makeFieldRowInStack:metaStack caption:@"ジャンル" placeholder:@"例: ポップス" keyboardType:UIKeyboardTypeDefault includeSepAfter:YES];
    self.composerField = [self makeFieldRowInStack:metaStack caption:@"作曲者" placeholder:@"作曲者名" keyboardType:UIKeyboardTypeDefault includeSepAfter:YES];
    self.yearField = [self makeFieldRowInStack:metaStack caption:@"年" placeholder:@"例: 2026" keyboardType:UIKeyboardTypeNumberPad includeSepAfter:NO];
    [rootStack addArrangedSubview:metaCard];

    if (!self.batchEditing) [rootStack addArrangedSubview:[self makeNumbersCard]];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [self.scrollView.topAnchor constraintEqualToAnchor:safe.topAnchor],
        [self.scrollView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.scrollView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.scrollView.bottomAnchor constraintEqualToAnchor:self.view.keyboardLayoutGuide.topAnchor],

        [rootStack.topAnchor constraintEqualToAnchor:self.scrollView.contentLayoutGuide.topAnchor constant:16.0],
        [rootStack.leadingAnchor constraintEqualToAnchor:self.scrollView.frameLayoutGuide.leadingAnchor constant:16.0],
        [rootStack.trailingAnchor constraintEqualToAnchor:self.scrollView.frameLayoutGuide.trailingAnchor constant:-16.0],
        [rootStack.bottomAnchor constraintEqualToAnchor:self.scrollView.contentLayoutGuide.bottomAnchor constant:-24.0]
    ]];

    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(dismissKeyboard)];
    tap.cancelsTouchesInView = NO;
    [self.view addGestureRecognizer:tap];
}

- (UIView *)makeNumbersCard {
    UIView *numCard = [self makeCardContainer];
    UIStackView *numStack = [[UIStackView alloc] init];
    numStack.translatesAutoresizingMaskIntoConstraints = NO;
    numStack.axis = UILayoutConstraintAxisVertical;
    [numCard addSubview:numStack];
    [NSLayoutConstraint activateConstraints:@[
        [numStack.topAnchor constraintEqualToAnchor:numCard.topAnchor],
        [numStack.leadingAnchor constraintEqualToAnchor:numCard.leadingAnchor],
        [numStack.trailingAnchor constraintEqualToAnchor:numCard.trailingAnchor],
        [numStack.bottomAnchor constraintEqualToAnchor:numCard.bottomAnchor]
    ]];

    UITextField *tfTrackNum = nil, *tfTrackCnt = nil, *tfDiscNum = nil, *tfDiscCnt = nil;
    UIView *trackNumBox = [self makeHalfNumberInputWithCaption:@"トラック番号" placeholder:@"1" outField:&tfTrackNum];
    UIView *trackCntBox = [self makeHalfNumberInputWithCaption:@"総トラック数" placeholder:@"任意" outField:&tfTrackCnt];
    self.trackNumberField = tfTrackNum;
    self.trackCountField = tfTrackCnt;

    UIStackView *trackRow = [[UIStackView alloc] initWithArrangedSubviews:@[ trackNumBox, trackCntBox ]];
    trackRow.axis = UILayoutConstraintAxisHorizontal;
    trackRow.distribution = UIStackViewDistributionFillEqually;
    [numStack addArrangedSubview:trackRow];

    UIView *midSep = [[UIView alloc] init];
    UIView *midLine = [[UIView alloc] init];
    midLine.translatesAutoresizingMaskIntoConstraints = NO;
    midLine.backgroundColor = [UIColor separatorColor];
    [midSep addSubview:midLine];
    [NSLayoutConstraint activateConstraints:@[
        [midLine.topAnchor constraintEqualToAnchor:midSep.topAnchor],
        [midLine.bottomAnchor constraintEqualToAnchor:midSep.bottomAnchor],
        [midLine.leadingAnchor constraintEqualToAnchor:midSep.leadingAnchor constant:14.0],
        [midLine.trailingAnchor constraintEqualToAnchor:midSep.trailingAnchor],
        [midLine.heightAnchor constraintEqualToConstant:0.5]
    ]];
    [numStack addArrangedSubview:midSep];

    UIView *discNumBox = [self makeHalfNumberInputWithCaption:@"ディスク番号" placeholder:@"1" outField:&tfDiscNum];
    UIView *discCntBox = [self makeHalfNumberInputWithCaption:@"総ディスク数" placeholder:@"任意" outField:&tfDiscCnt];
    self.discNumberField = tfDiscNum;
    self.discCountField = tfDiscCnt;

    UIStackView *discRow = [[UIStackView alloc] initWithArrangedSubviews:@[ discNumBox, discCntBox ]];
    discRow.axis = UILayoutConstraintAxisHorizontal;
    discRow.distribution = UIStackViewDistributionFillEqually;
    [numStack addArrangedSubview:discRow];

    return numCard;
}

- (void)populateFieldsFromTrack:(MITrackMetadata *)track {
    self.titleField.text = track.title;
    self.artistField.text = track.artist;
    self.albumField.text = track.album;
    self.albumArtistField.text = track.albumArtist;
    self.genreField.text = track.genre;
    self.composerField.text = track.composer;
    self.yearField.text = track.year > 0 ? @(track.year).stringValue : @"";
    self.trackNumberField.text = track.trackNumber > 0 ? @(track.trackNumber).stringValue : @"";
    self.trackCountField.text = track.trackCount > 0 ? @(track.trackCount).stringValue : @"";
    self.discNumberField.text = track.discNumber > 0 ? @(track.discNumber).stringValue : @"";
    self.discCountField.text = track.discCount > 0 ? @(track.discCount).stringValue : @"";
}

- (NSString *)removeArtworkTitle {
    return self.batchEditing ? @"選択を取り消す" : @"画像を削除";
}

- (void)refreshArtworkPreview {
    UIImage *img = self.editedArtworkJPEGData.length ? [UIImage imageWithData:self.editedArtworkJPEGData] : nil;
    self.artworkImageView.image = img;
    self.placeholderIconView.hidden = (img != nil);
    self.removeArtworkButton.hidden = (img == nil);
}

- (void)dismissKeyboard {
    [self.view endEditing:YES];
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    NSArray *fields = @[self.titleField ?: NSNull.null, self.artistField, self.albumField, self.albumArtistField,
                        self.genreField, self.composerField, self.yearField];
    NSUInteger current = [fields indexOfObject:textField];
    if (current != NSNotFound && current + 1 < fields.count) {
        [fields[current + 1] becomeFirstResponder];
        return YES;
    }
    [textField resignFirstResponder];
    return YES;
}

- (void)textFieldDidBeginEditing:(UITextField *)textField {
    CGRect rect = [textField convertRect:textField.bounds toView:self.scrollView];
    [self.scrollView scrollRectToVisible:CGRectInset(rect, 0, -36) animated:YES];
}

static NSString *MIPlaybackTime(double seconds) {
    long total = lround(seconds);
    return [NSString stringWithFormat:@"%ld:%02ld", total / 60, total % 60];
}

- (void)seekPreview {
    self.player.currentTime = self.previewPosition.value;
    self.elapsedLabel.text = MIPlaybackTime(self.previewPosition.value);
}

- (void)updatePlaybackPosition {
    if (self.previewPosition.tracking) return;
    self.previewPosition.value = self.player.currentTime;
    self.elapsedLabel.text = MIPlaybackTime(self.player.currentTime);
}

- (void)updatePreviewButton {
    UIButtonConfiguration *config = self.previewButton.configuration;
    config.image = [UIImage systemImageNamed:self.player.playing ? @"pause.fill" : @"play.fill"];
    config.title = self.player.playing ? @"一時停止" : @"試聴";
    config.imagePadding = 6;
    config.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    self.previewButton.configuration = config;
}

- (void)pausePreview {
    [self.previewTimer invalidate];
    self.previewTimer = nil;
    if (!self.player) return;
    [self.player pause];
    [self updatePlaybackPosition];
    [AVAudioSession.sharedInstance setActive:NO withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation error:nil];
    [self updatePreviewButton];
}

- (void)togglePreview {
    if (self.player.playing) {
        [self pausePreview];
        return;
    }
    NSError *error = nil;
    if (!self.player && self.tracks.firstObject.sourcePath.length) {
        NSURL *url = [NSURL fileURLWithPath:self.tracks.firstObject.sourcePath];
        self.player = [[AVAudioPlayer alloc] initWithContentsOfURL:url error:&error];
        self.player.delegate = self;
        self.player.currentTime = self.previewPosition.value;
    }
    if (self.player.currentTime >= self.player.duration) self.player.currentTime = 0;
    AVAudioSession *session = AVAudioSession.sharedInstance;
    if (!self.player || ![session setCategory:AVAudioSessionCategoryPlayback error:&error] ||
        ![session setActive:YES error:&error] || ![self.player play]) {
        [self pausePreview];
        [MIIslandToast showType:MIIslandToastTypeError title:@"再生できませんでした"
                        message:error.localizedDescription ?: @"音声出力先を確認してください。"];
        return;
    }
    if (session.outputVolume == 0) {
        [MIIslandToast showType:MIIslandToastTypeWarning title:@"再生音量がゼロです" message:@"音量を上げてください。"];
    }
    [self.previewTimer invalidate];
    __weak typeof(self) weakSelf = self;
    self.previewTimer = [NSTimer scheduledTimerWithTimeInterval:0.25 repeats:YES block:^(__unused NSTimer *timer) {
        if (weakSelf.player.playing) [weakSelf updatePlaybackPosition];
        else [weakSelf pausePreview];
    }];
    [self updatePreviewButton];
}

- (void)audioPlayerDidFinishPlaying:(AVAudioPlayer *)player successfully:(BOOL)flag {
    player.currentTime = 0;
    [self pausePreview];
    if (!flag) [MIIslandToast showType:MIIslandToastTypeError title:@"試聴が中断されました" message:@"音声を最後まで再生できませんでした。"];
}

- (void)audioPlayerDecodeErrorDidOccur:(AVAudioPlayer *)player error:(NSError *)error {
    if (player != self.player) return;
    [self pausePreview];
    self.player = nil;
    [MIIslandToast showType:MIIslandToastTypeError title:@"音声を読み取れませんでした" message:error.localizedDescription ?: @"もう一度取得してください。"];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self pausePreview];
}

#pragma mark - Actions

- (void)onTapCancel:(id)sender {
    (void)sender;
    [self.navigationController popViewControllerAnimated:YES];
}

- (BOOL)showError:(NSString *)message forField:(UITextField *)field {
    [field becomeFirstResponder];
    [MIIslandToast showType:MIIslandToastTypeError title:@"入力内容をご確認ください" message:message];
    return NO;
}

- (BOOL)readNumber:(UITextField *)field maximum:(NSInteger)maximum value:(NSInteger *)value {
    NSString *text = [field.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!text.length) {
        *value = 0;
        return YES;
    }
    text = [text stringByFoldingWithOptions:NSWidthInsensitiveSearch locale:nil];
    NSCharacterSet *digits = [NSCharacterSet characterSetWithCharactersInString:@"0123456789"];
    NSInteger number = text.integerValue;
    if ([text rangeOfCharacterFromSet:digits.invertedSet].location != NSNotFound || number < 1 || number > maximum) {
        NSString *message = [NSString stringWithFormat:@"%@は1〜%ldの整数で入力してください。", field.accessibilityLabel, (long)maximum];
        return [self showError:message forField:field];
    }
    *value = number;
    return YES;
}

- (void)onTapSave:(id)sender {
    (void)sender;
    [self dismissKeyboard];
    BOOL batch = self.batchEditing;
    NSCharacterSet *ws = NSCharacterSet.whitespaceAndNewlineCharacterSet;
    NSString *artist = [self.artistField.text stringByTrimmingCharactersInSet:ws];
    NSString *album = [self.albumField.text stringByTrimmingCharactersInSet:ws];
    NSString *albumArtist = [self.albumArtistField.text stringByTrimmingCharactersInSet:ws];
    NSString *genre = [self.genreField.text stringByTrimmingCharactersInSet:ws];
    NSString *composer = [self.composerField.text stringByTrimmingCharactersInSet:ws];
    NSInteger year;
    if (![self readNumber:self.yearField maximum:9999 value:&year]) return;

    if (batch) {
        if (!artist.length && !album.length && !albumArtist.length && !genre.length &&
            !composer.length && !year && !self.editedArtworkJPEGData.length) {
            [MIIslandToast showType:MIIslandToastTypeInfo title:@"変更する項目がありません"
                            message:@"タグを入力するか、画像を選んでください。"];
            return;
        }
    } else {
        NSInteger trackNumber, trackCount, discNumber, discCount;
        if (![self readNumber:self.trackNumberField maximum:UINT16_MAX value:&trackNumber] ||
            ![self readNumber:self.trackCountField maximum:UINT16_MAX value:&trackCount] ||
            ![self readNumber:self.discNumberField maximum:UINT16_MAX value:&discNumber] ||
            ![self readNumber:self.discCountField maximum:UINT16_MAX value:&discCount]) return;
        MITrackMetadata *track = self.tracks.firstObject;
        // Preserve inconsistent embedded pairs when only unrelated tags were edited.
        BOOL changedTrack = trackNumber != track.trackNumber || trackCount != track.trackCount;
        BOOL changedDisc = discNumber != track.discNumber || discCount != track.discCount;
        if (changedTrack && trackCount && trackNumber > trackCount) {
            [self showError:@"トラック番号が総トラック数を超えています。" forField:self.trackNumberField];
            return;
        }
        if (changedDisc && discCount && discNumber > discCount) {
            [self showError:@"ディスク番号が総ディスク数を超えています。" forField:self.discNumberField];
            return;
        }
        NSString *title = [self.titleField.text stringByTrimmingCharactersInSet:ws];
        if (!title.length) title = track.sourcePath.lastPathComponent.stringByDeletingPathExtension;
        track.title = title.length ? title : @"無題";
        track.trackNumber = trackNumber ?: 1;
        track.trackCount = trackCount;
        track.discNumber = discNumber ?: 1;
        track.discCount = discCount;
    }

    for (MITrackMetadata *track in self.tracks) {
        if (!batch || artist.length) track.artist = artist;
        if (!batch || album.length) track.album = album;
        if (!batch || albumArtist.length) track.albumArtist = albumArtist;
        if (!batch || genre.length) track.genre = genre;
        if (!batch || composer.length) track.composer = composer;
        if (!batch || year) track.year = year;
        if (!batch || self.editedArtworkJPEGData.length) track.artworkJPEGData = self.editedArtworkJPEGData;
    }
    if (self.onSave) self.onSave();
    [self.navigationController popViewControllerAnimated:YES];
}

- (void)onTapRemoveArtwork:(id)sender {
    (void)sender;
    self.editedArtworkJPEGData = nil;
    [self refreshArtworkPreview];
}

- (void)onTapArtwork:(id)sender {
    (void)sender;
    if (!self.artworkButton.enabled) return;
    [self dismissKeyboard];
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"アートワーク"
                                                                   message:nil
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    [sheet addAction:[UIAlertAction actionWithTitle:@"写真から選ぶ" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        (void)action;
        PHPickerConfiguration *cfg = [[PHPickerConfiguration alloc] init];
        cfg.filter = [PHPickerFilter imagesFilter];
        cfg.selectionLimit = 1;
        PHPickerViewController *picker = [[PHPickerViewController alloc] initWithConfiguration:cfg];
        picker.delegate = self;
        [self presentViewController:picker animated:YES completion:nil];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"ファイルから選ぶ" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        (void)action;
        UIDocumentPickerViewController *docPicker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[ UTTypeImage ] asCopy:YES];
        docPicker.delegate = self;
        docPicker.allowsMultipleSelection = NO;
        if (docPicker.popoverPresentationController) {
            docPicker.popoverPresentationController.sourceView = self.artworkButton;
            docPicker.popoverPresentationController.sourceRect = self.artworkButton.bounds;
        }
        [self presentViewController:docPicker animated:YES completion:nil];
    }]];
    if (self.editedArtworkJPEGData.length > 0) {
        [sheet addAction:[UIAlertAction actionWithTitle:[self removeArtworkTitle] style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
            (void)action;
            self.editedArtworkJPEGData = nil;
            [self refreshArtworkPreview];
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:@"キャンセル" style:UIAlertActionStyleCancel handler:nil]];

    if (sheet.popoverPresentationController) {
        sheet.popoverPresentationController.sourceView = self.artworkButton;
        sheet.popoverPresentationController.sourceRect = self.artworkButton.bounds;
    }
    [self presentViewController:sheet animated:YES completion:nil];
}

#pragma mark - Artwork loading

- (void)setArtworkLoading:(BOOL)loading {
    self.navigationItem.rightBarButtonItem.enabled = !loading;
    self.artworkButton.enabled = !loading;
    self.removeArtworkButton.enabled = !loading;
    UIButtonConfiguration *config = self.artworkButton.configuration;
    config.showsActivityIndicator = loading;
    self.artworkButton.configuration = config;
}

- (void)finishLoadingArtwork:(NSData *)jpeg {
    dispatch_async(dispatch_get_main_queue(), ^{
        [self setArtworkLoading:NO];
        if (jpeg.length) {
            self.editedArtworkJPEGData = jpeg;
            [self refreshArtworkPreview];
        } else if (self.viewIfLoaded.window) {
            [MIIslandToast showType:MIIslandToastTypeError
                              title:@"画像を読み込めませんでした"
                            message:@"別の画像をお選びください。"];
        }
    });
}

- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results {
    [picker dismissViewControllerAnimated:YES completion:nil];
    PHPickerResult *first = results.firstObject;
    if (!first) return;
    [self setArtworkLoading:YES];
    NSItemProvider *provider = first.itemProvider;
    if ([provider canLoadObjectOfClass:[UIImage class]]) {
        [provider loadObjectOfClass:[UIImage class] completionHandler:^(__kindof id<NSItemProviderReading> object, NSError *error) {
            (void)error;
            UIImage *img = [object isKindOfClass:[UIImage class]] ? (UIImage *)object : nil;
            [self finishLoadingArtwork:[MIMediaBridge normalizeArtworkFromImage:img]];
        }];
    } else if ([provider hasItemConformingToTypeIdentifier:UTTypeImage.identifier]) {
        [provider loadDataRepresentationForTypeIdentifier:UTTypeImage.identifier completionHandler:^(NSData *data, NSError *error) {
            (void)error;
            [self finishLoadingArtwork:[MIMediaBridge normalizeArtworkImageData:data]];
        }];
    } else {
        [self finishLoadingArtwork:nil];
    }
}

#pragma mark - UIDocumentPickerDelegate (Image Files)

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    (void)controller;
    NSURL *url = urls.firstObject;
    if (!url) return;
    [self setArtworkLoading:YES];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSData *raw = [NSData dataWithContentsOfURL:url];
        [self finishLoadingArtwork:[MIMediaBridge normalizeArtworkImageData:raw]];
    });
}

@end
