/*
 * MusicImporter - Per-track metadata & artwork editor screen
 * Copyright (C) 2026 Katuneko
 * Licensed under the GNU General Public License v3.0 (see LICENSE).
 */

#import "MITrackEditorViewController.h"
#import "MIMediaBridge.h"
#import <PhotosUI/PhotosUI.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

@interface MITrackEditorViewController () <UITextFieldDelegate, PHPickerViewControllerDelegate, UIDocumentPickerDelegate>
@property (nonatomic, strong) MITrackMetadata *track;
@property (nonatomic, copy) void (^onSave)(MITrackMetadata *updatedTrack);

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
@property (nonatomic, strong) UITextField *yearField;
@property (nonatomic, strong) UITextField *trackNumberField;
@property (nonatomic, strong) UITextField *trackCountField;
@property (nonatomic, strong) UITextField *discNumberField;
@property (nonatomic, strong) UITextField *discCountField;
@end

@implementation MITrackEditorViewController

- (instancetype)initWithTrack:(MITrackMetadata *)track onSave:(void (^)(MITrackMetadata *))onSave {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _track = track;
        _onSave = [onSave copy];
        _editedArtworkJPEGData = track.artworkJPEGData;
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"曲情報の編集";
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
    [self populateFieldsFromTrack];
}

- (UIView *)makeCardContainer {
    UIView *card = [[UIView alloc] init];
    card.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    card.layer.cornerRadius = 12.0;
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
    lbl.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    lbl.textColor = [UIColor secondaryLabelColor];

    UITextField *tf = [[UITextField alloc] init];
    tf.translatesAutoresizingMaskIntoConstraints = NO;
    tf.placeholder = placeholder;
    tf.font = [UIFont systemFontOfSize:16];
    tf.textColor = [UIColor labelColor];
    tf.clearButtonMode = UITextFieldViewModeWhileEditing;
    tf.keyboardType = kbType;
    tf.returnKeyType = UIReturnKeyDone;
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
    lbl.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    lbl.textColor = [UIColor secondaryLabelColor];

    UITextField *tf = [[UITextField alloc] init];
    tf.translatesAutoresizingMaskIntoConstraints = NO;
    tf.placeholder = placeholder;
    tf.font = [UIFont systemFontOfSize:16];
    tf.textColor = [UIColor labelColor];
    tf.keyboardType = UIKeyboardTypeNumberPad;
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
        [artPreviewBox.widthAnchor constraintEqualToConstant:136.0],
        [artPreviewBox.heightAnchor constraintEqualToConstant:136.0]
    ]];
    UITapGestureRecognizer *artTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(onTapArtwork:)];
    [artPreviewBox addGestureRecognizer:artTap];
    artPreviewBox.userInteractionEnabled = YES;

    UIButtonConfiguration *pickCfg = [UIButtonConfiguration tintedButtonConfiguration];
    pickCfg.title = @"アートワークを選択";
    pickCfg.cornerStyle = UIButtonConfigurationCornerStyleMedium;
    self.artworkButton = [UIButton buttonWithConfiguration:pickCfg primaryAction:nil];
    [self.artworkButton addTarget:self action:@selector(onTapArtwork:) forControlEvents:UIControlEventTouchUpInside];

    UIButtonConfiguration *remCfg = [UIButtonConfiguration plainButtonConfiguration];
    remCfg.title = @"アートワークを削除";
    remCfg.baseForegroundColor = [UIColor systemRedColor];
    self.removeArtworkButton = [UIButton buttonWithConfiguration:remCfg primaryAction:nil];
    [self.removeArtworkButton addTarget:self action:@selector(onTapRemoveArtwork:) forControlEvents:UIControlEventTouchUpInside];

    UIStackView *artStack = [[UIStackView alloc] initWithArrangedSubviews:@[
        artPreviewBox, self.artworkButton, self.removeArtworkButton
    ]];
    artStack.translatesAutoresizingMaskIntoConstraints = NO;
    artStack.axis = UILayoutConstraintAxisVertical;
    artStack.alignment = UIStackViewAlignmentCenter;
    artStack.spacing = 10.0;
    [artCard addSubview:artStack];
    [NSLayoutConstraint activateConstraints:@[
        [artStack.topAnchor constraintEqualToAnchor:artCard.topAnchor constant:16.0],
        [artStack.leadingAnchor constraintEqualToAnchor:artCard.leadingAnchor constant:16.0],
        [artStack.trailingAnchor constraintEqualToAnchor:artCard.trailingAnchor constant:-16.0],
        [artStack.bottomAnchor constraintEqualToAnchor:artCard.bottomAnchor constant:-14.0]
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

    self.titleField = [self makeFieldRowInStack:metaStack caption:@"タイトル" placeholder:@"曲名（未入力時はファイル名）" keyboardType:UIKeyboardTypeDefault includeSepAfter:YES];
    self.artistField = [self makeFieldRowInStack:metaStack caption:@"アーティスト" placeholder:@"アーティスト名" keyboardType:UIKeyboardTypeDefault includeSepAfter:YES];
    self.albumField = [self makeFieldRowInStack:metaStack caption:@"アルバム" placeholder:@"アルバム名" keyboardType:UIKeyboardTypeDefault includeSepAfter:YES];
    self.albumArtistField = [self makeFieldRowInStack:metaStack caption:@"アルバムアーティスト" placeholder:@"空欄時はアーティストと同じ" keyboardType:UIKeyboardTypeDefault includeSepAfter:YES];
    self.genreField = [self makeFieldRowInStack:metaStack caption:@"ジャンル" placeholder:@"例: ポップス" keyboardType:UIKeyboardTypeDefault includeSepAfter:YES];
    self.yearField = [self makeFieldRowInStack:metaStack caption:@"年" placeholder:@"例: 2026" keyboardType:UIKeyboardTypeNumberPad includeSepAfter:NO];
    [rootStack addArrangedSubview:metaCard];

    // Numbers card (Track number/count & Disc number/count)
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

    [rootStack addArrangedSubview:numCard];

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

- (void)populateFieldsFromTrack {
    self.titleField.text = self.track.title ?: @"";
    self.artistField.text = self.track.artist ?: @"";
    self.albumField.text = self.track.album ?: @"";
    self.albumArtistField.text = self.track.albumArtist ?: @"";
    self.genreField.text = self.track.genre ?: @"";
    self.yearField.text = (self.track.year > 0) ? [NSString stringWithFormat:@"%ld", (long)self.track.year] : @"";
    self.trackNumberField.text = (self.track.trackNumber > 0) ? [NSString stringWithFormat:@"%ld", (long)self.track.trackNumber] : @"";
    self.trackCountField.text = (self.track.trackCount > 0) ? [NSString stringWithFormat:@"%ld", (long)self.track.trackCount] : @"";
    self.discNumberField.text = (self.track.discNumber > 0) ? [NSString stringWithFormat:@"%ld", (long)self.track.discNumber] : @"";
    self.discCountField.text = (self.track.discCount > 0) ? [NSString stringWithFormat:@"%ld", (long)self.track.discCount] : @"";
    [self refreshArtworkPreview];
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
    [textField resignFirstResponder];
    return YES;
}

#pragma mark - Actions

- (void)onTapCancel:(id)sender {
    (void)sender;
    [self.navigationController popViewControllerAnimated:YES];
}

- (void)onTapSave:(id)sender {
    (void)sender;
    [self dismissKeyboard];
    NSCharacterSet *ws = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSString *titleTrim = [self.titleField.text stringByTrimmingCharactersInSet:ws];
    NSString *fallbackName = [[self.track.sourcePath.lastPathComponent stringByDeletingPathExtension] copy] ?: @"無題";

    self.track.title = titleTrim.length ? titleTrim : fallbackName;
    self.track.artist = [self.artistField.text stringByTrimmingCharactersInSet:ws];
    self.track.album = [self.albumField.text stringByTrimmingCharactersInSet:ws];
    self.track.albumArtist = [self.albumArtistField.text stringByTrimmingCharactersInSet:ws];
    self.track.genre = [self.genreField.text stringByTrimmingCharactersInSet:ws];

    NSInteger yr = [[self.yearField.text stringByTrimmingCharactersInSet:ws] integerValue];
    self.track.year = (yr > 0) ? yr : 0;

    NSInteger trkNum = [[self.trackNumberField.text stringByTrimmingCharactersInSet:ws] integerValue];
    self.track.trackNumber = (trkNum > 0) ? trkNum : 1;

    NSInteger trkCnt = [[self.trackCountField.text stringByTrimmingCharactersInSet:ws] integerValue];
    self.track.trackCount = (trkCnt > 0) ? trkCnt : 0;

    NSInteger dscNum = [[self.discNumberField.text stringByTrimmingCharactersInSet:ws] integerValue];
    self.track.discNumber = (dscNum > 0) ? dscNum : 1;

    NSInteger dscCnt = [[self.discCountField.text stringByTrimmingCharactersInSet:ws] integerValue];
    self.track.discCount = (dscCnt > 0) ? dscCnt : 0;

    self.track.artworkJPEGData = self.editedArtworkJPEGData;

    if (self.onSave) {
        self.onSave(self.track);
    }
    [self.navigationController popViewControllerAnimated:YES];
}

- (void)onTapRemoveArtwork:(id)sender {
    (void)sender;
    self.editedArtworkJPEGData = nil;
    [self refreshArtworkPreview];
}

- (void)onTapArtwork:(id)sender {
    (void)sender;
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
        [sheet addAction:[UIAlertAction actionWithTitle:@"アートワークを削除" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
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

#pragma mark - PHPickerViewControllerDelegate

- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results {
    [picker dismissViewControllerAnimated:YES completion:nil];
    PHPickerResult *first = results.firstObject;
    if (!first) return;
    NSItemProvider *provider = first.itemProvider;
    if ([provider canLoadObjectOfClass:[UIImage class]]) {
        [provider loadObjectOfClass:[UIImage class] completionHandler:^(__kindof id<NSItemProviderReading> object, NSError *error) {
            (void)error;
            UIImage *img = [object isKindOfClass:[UIImage class]] ? (UIImage *)object : nil;
            NSData *jpeg = [MIMediaBridge normalizeArtworkFromImage:img];
            dispatch_async(dispatch_get_main_queue(), ^{
                if (jpeg.length) {
                    self.editedArtworkJPEGData = jpeg;
                    [self refreshArtworkPreview];
                } else {
                    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"画像を読み込めませんでした"
                                                                                message:@"別の画像をお選びください。"
                                                                         preferredStyle:UIAlertControllerStyleAlert];
                    [ac addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
                    [self presentViewController:ac animated:YES completion:nil];
                }
            });
        }];
    } else if ([provider hasItemConformingToTypeIdentifier:UTTypeImage.identifier]) {
        [provider loadDataRepresentationForTypeIdentifier:UTTypeImage.identifier completionHandler:^(NSData *data, NSError *error) {
            (void)error;
            NSData *jpeg = [MIMediaBridge normalizeArtworkImageData:data];
            dispatch_async(dispatch_get_main_queue(), ^{
                if (jpeg.length) {
                    self.editedArtworkJPEGData = jpeg;
                    [self refreshArtworkPreview];
                }
            });
        }];
    }
}

#pragma mark - UIDocumentPickerDelegate (Image Files)

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    (void)controller;
    NSURL *url = urls.firstObject;
    if (!url) return;
    NSData *raw = [NSData dataWithContentsOfURL:url options:0 error:nil];
    NSData *jpeg = [MIMediaBridge normalizeArtworkImageData:raw];
    if (jpeg.length) {
        self.editedArtworkJPEGData = jpeg;
        [self refreshArtworkPreview];
    } else {
        UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"画像を読み込めませんでした"
                                                                    message:@"JPEG・PNG などの画像ファイルをお選びください。"
                                                             preferredStyle:UIAlertControllerStyleAlert];
        [ac addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:ac animated:YES completion:nil];
    }
}

@end
