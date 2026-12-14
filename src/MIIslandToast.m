/*
 * MusicImporter - UIKit Dynamic Island / Notch / Banner toast presenter (iOS 16.0+, Objective-C)
 *
 * Inspired by and ported conceptually to pure UIKit from:
 * MAks10-10/Dynamic-Island-Toast (https://github.com/MAks10-10/Dynamic-Island-Toast)
 * Copyright (c) 2026 DynamicIslandToast contributors (MIT License).
 * Objective-C port adapted from PuniPuniClient/IslandToast.swift for MusicImporter.
 */

#import "MIIslandToast.h"
#import <QuartzCore/QuartzCore.h>
#include <math.h>
#include <stdint.h>

typedef NS_ENUM(NSInteger, MIIslandPresentationState) {
    MIIslandPresentationStateIdle = 0,
    MIIslandPresentationStatePendingInitialExpand,
    MIIslandPresentationStateExpanding,
    MIIslandPresentationStateVisible,
    MIIslandPresentationStateCollapsing
};

typedef NS_ENUM(NSInteger, MIIslandPresentationStyle) {
    MIIslandPresentationStyleDynamicIsland = 0,
    MIIslandPresentationStyleNotch,
    MIIslandPresentationStylePlain,
    MIIslandPresentationStyleIPad
};

static NSString *MIIslandIconNameForType(MIIslandToastType type) {
    switch (type) {
        case MIIslandToastTypeSuccess: return @"checkmark.circle.fill";
        case MIIslandToastTypeError:   return @"xmark.circle.fill";
        case MIIslandToastTypeInfo:    return @"info.circle.fill";
        case MIIslandToastTypeWarning: return @"exclamationmark.triangle.fill";
    }
}

static UIColor *MIIslandTintColorForType(MIIslandToastType type) {
    switch (type) {
        case MIIslandToastTypeSuccess: return [UIColor systemGreenColor];
        case MIIslandToastTypeError:   return [UIColor systemRedColor];
        case MIIslandToastTypeInfo:    return [UIColor systemBlueColor];
        case MIIslandToastTypeWarning: return [UIColor systemOrangeColor];
    }
}

static MIIslandPresentationStyle MIIslandResolveStyle(UIUserInterfaceIdiom idiom, CGFloat safeAreaTop) {
    if (idiom == UIUserInterfaceIdiomPad) {
        return MIIslandPresentationStyleIPad;
    }
    if (safeAreaTop >= 55.0) {
        return MIIslandPresentationStyleDynamicIsland;
    } else if (safeAreaTop >= 24.0) {
        return MIIslandPresentationStyleNotch;
    } else {
        return MIIslandPresentationStylePlain;
    }
}

@interface MIIslandToastPayload : NSObject
@property (nonatomic, assign) MIIslandToastType type;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *message;
@property (nonatomic, assign) NSTimeInterval duration;
@end

@implementation MIIslandToastPayload
@end

typedef struct {
    MIIslandPresentationStyle style;
    CGRect collapsedFrame;
    CGFloat collapsedCornerRadius;
    CGFloat collapsedAlpha;
    CGRect expandedFrame;
    CGFloat expandedCornerRadius;
    CGFloat horizontalPadding;
    CGFloat topPadding;
} MIIslandLayoutMetrics;

typedef struct {
    CGFloat textWidth;
    CGFloat titleHeight;
    CGFloat messageHeight;
    CGFloat gap;
    CGFloat textBlockHeight;
    CGFloat bodyHeight;
} MIIslandMeasuredLayout;

#pragma mark - MIIslandGradientView

@interface MIIslandGradientView : UIView
- (void)applyTint:(UIColor *)tintColor;
@end

@implementation MIIslandGradientView

+ (Class)layerClass {
    return [CAGradientLayer class];
}

- (CAGradientLayer *)gradientLayer {
    return (CAGradientLayer *)self.layer;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.userInteractionEnabled = NO;
        CAGradientLayer *gl = [self gradientLayer];
        gl.startPoint = CGPointMake(0.5, 0.0);
        gl.endPoint = CGPointMake(0.5, 1.0);
        gl.locations = @[ @0.0, @0.38, @1.0 ];
    }
    return self;
}

+ (UIColor *)blendedBottomColorForTint:(UIColor *)tint {
    UITraitCollection *darkTrait = [UITraitCollection traitCollectionWithUserInterfaceStyle:UIUserInterfaceStyleDark];
    UIColor *resolved = [tint resolvedColorWithTraitCollection:darkTrait];
    CGFloat r = 0, g = 0, b = 0, a = 0;
    if ([resolved getRed:&r green:&g blue:&b alpha:&a]) {
        CGFloat mix = 0.34;
        return [UIColor colorWithRed:r * mix green:g * mix blue:b * mix alpha:1.0];
    }
    return [resolved colorWithAlphaComponent:0.34];
}

- (void)applyTint:(UIColor *)tintColor {
    UIColor *bottom = [MIIslandGradientView blendedBottomColorForTint:tintColor];
    [self gradientLayer].colors = @[
        (__bridge id)[UIColor blackColor].CGColor,
        (__bridge id)[UIColor blackColor].CGColor,
        (__bridge id)bottom.CGColor
    ];
}

@end

#pragma mark - MIIslandToastCardView

@interface MIIslandToastCardView : UIView
@property (nonatomic, strong) MIIslandGradientView *gradientView;
@property (nonatomic, strong) UIView *contentContainer;
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *messageLabel;

@property (nonatomic, assign) CGFloat targetContentWidth;
@property (nonatomic, assign) CGFloat contentHorizontalPadding;
@property (nonatomic, assign) CGFloat contentTopPadding;

- (void)configureWithType:(MIIslandToastType)type title:(NSString *)title message:(NSString *)message;
- (CGFloat)requiredHeightForCardWidth:(CGFloat)cardWidth
                    horizontalPadding:(CGFloat)horizontalPadding
                           topPadding:(CGFloat)topPadding
                        bottomPadding:(CGFloat)bottomPadding;
@end

@implementation MIIslandToastCardView

static const CGFloat kMIIconSize = 34.0;
static const CGFloat kMIIconSpacing = 12.0;
static const CGFloat kMITitleMessageSpacing = 3.0;

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        _targetContentWidth = 320.0;
        _contentHorizontalPadding = 20.0;
        _contentTopPadding = 14.0;

        self.backgroundColor = [UIColor blackColor];
        self.clipsToBounds = YES;
        self.layer.cornerCurve = kCACornerCurveContinuous;

        _gradientView = [[MIIslandGradientView alloc] initWithFrame:self.bounds];
        _gradientView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [self addSubview:_gradientView];

        _contentContainer = [[UIView alloc] init];
        _contentContainer.userInteractionEnabled = NO;
        [self addSubview:_contentContainer];

        _iconView = [[UIImageView alloc] init];
        _iconView.contentMode = UIViewContentModeScaleAspectFit;
        _iconView.userInteractionEnabled = NO;
        [_contentContainer addSubview:_iconView];

        _titleLabel = [[UILabel alloc] init];
        _titleLabel.font = [UIFont systemFontOfSize:16.0 weight:UIFontWeightBold];
        _titleLabel.textColor = [UIColor whiteColor];
        _titleLabel.numberOfLines = 2;
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _titleLabel.userInteractionEnabled = NO;
        [_contentContainer addSubview:_titleLabel];

        _messageLabel = [[UILabel alloc] init];
        _messageLabel.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightRegular];
        _messageLabel.textColor = [UIColor colorWithWhite:0.90 alpha:1.0];
        _messageLabel.numberOfLines = 6;
        _messageLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _messageLabel.userInteractionEnabled = NO;
        [_contentContainer addSubview:_messageLabel];
    }
    return self;
}

- (void)configureWithType:(MIIslandToastType)type title:(NSString *)title message:(NSString *)message {
    UIColor *tint = MIIslandTintColorForType(type);
    NSString *iconName = MIIslandIconNameForType(type);

    UIImageSymbolConfiguration *baseCfg = [UIImageSymbolConfiguration configurationWithPointSize:28.0 weight:UIImageSymbolWeightSemibold];
    UIImageSymbolConfiguration *palCfg = [UIImageSymbolConfiguration configurationWithPaletteColors:@[ [UIColor whiteColor], tint ]];
    UIImageSymbolConfiguration *fullCfg = [baseCfg configurationByApplyingConfiguration:palCfg];
    self.iconView.image = [UIImage systemImageNamed:iconName withConfiguration:fullCfg];
    self.iconView.tintColor = tint;

    NSCharacterSet *ws = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSString *trimmedTitle = [title ?: @"" stringByTrimmingCharactersInSet:ws];
    NSString *trimmedMsg = [message ?: @"" stringByTrimmingCharactersInSet:ws];

    self.titleLabel.text = trimmedTitle;
    self.titleLabel.hidden = (trimmedTitle.length == 0);

    self.messageLabel.text = trimmedMsg;
    self.messageLabel.hidden = (trimmedMsg.length == 0);

    [self.gradientView applyTint:tint];
    [self setNeedsLayout];
}

- (MIIslandMeasuredLayout)measureLayoutForInnerWidth:(CGFloat)innerWidth {
    CGFloat textWidth = MAX(60.0, innerWidth - kMIIconSize - kMIIconSpacing);
    CGFloat titleHeight = self.titleLabel.hidden
        ? 0.0
        : ceil([self.titleLabel sizeThatFits:CGSizeMake(textWidth, CGFLOAT_MAX)].height);
    CGFloat msgHeight = self.messageLabel.hidden
        ? 0.0
        : ceil([self.messageLabel sizeThatFits:CGSizeMake(textWidth, CGFLOAT_MAX)].height);
    CGFloat gap = (!self.titleLabel.hidden && !self.messageLabel.hidden) ? kMITitleMessageSpacing : 0.0;
    CGFloat textBlockHeight = titleHeight + gap + msgHeight;
    CGFloat bodyHeight = MAX(kMIIconSize, textBlockHeight);

    MIIslandMeasuredLayout m;
    m.textWidth = textWidth;
    m.titleHeight = titleHeight;
    m.messageHeight = msgHeight;
    m.gap = gap;
    m.textBlockHeight = textBlockHeight;
    m.bodyHeight = bodyHeight;
    return m;
}

- (CGFloat)requiredHeightForCardWidth:(CGFloat)cardWidth
                    horizontalPadding:(CGFloat)horizontalPadding
                           topPadding:(CGFloat)topPadding
                        bottomPadding:(CGFloat)bottomPadding {
    CGFloat innerWidth = MAX(120.0, cardWidth - horizontalPadding * 2.0);
    MIIslandMeasuredLayout m = [self measureLayoutForInnerWidth:innerWidth];
    return topPadding + m.bodyHeight + bottomPadding;
}

- (void)layoutSubviews {
    [super layoutSubviews];

    CGFloat innerWidth = MAX(120.0, self.targetContentWidth - self.contentHorizontalPadding * 2.0);
    CGFloat containerX = (self.bounds.size.width - innerWidth) / 2.0;
    MIIslandMeasuredLayout m = [self measureLayoutForInnerWidth:innerWidth];

    self.contentContainer.frame = CGRectMake(containerX, self.contentTopPadding, innerWidth, m.bodyHeight);

    CGFloat iconY = (m.textBlockHeight <= (kMIIconSize + 6.0))
        ? (m.bodyHeight - kMIIconSize) / 2.0
        : 1.0;
    self.iconView.frame = CGRectMake(0.0, iconY, kMIIconSize, kMIIconSize);

    CGFloat textX = kMIIconSize + kMIIconSpacing;
    CGFloat cursorY = (m.textBlockHeight < kMIIconSize)
        ? (kMIIconSize - m.textBlockHeight) / 2.0
        : 0.0;

    if (!self.titleLabel.hidden) {
        self.titleLabel.frame = CGRectMake(textX, cursorY, m.textWidth, m.titleHeight);
        cursorY += m.titleHeight + m.gap;
    } else {
        self.titleLabel.frame = CGRectZero;
    }

    if (!self.messageLabel.hidden) {
        self.messageLabel.frame = CGRectMake(textX, cursorY, m.textWidth, m.messageHeight);
    } else {
        self.messageLabel.frame = CGRectZero;
    }
}

@end

#pragma mark - MIIslandToastViewController

@interface MIIslandToastViewController : UIViewController
@property (nonatomic, strong) MIIslandToastCardView *cardView;
@property (nonatomic, assign) BOOL isCardInteractive;

@property (nonatomic, assign) MIIslandToastType currentType;
@property (nonatomic, assign) BOOL isExpandedLayoutActive;
@property (nonatomic, assign) BOOL isUserPanning;
@property (nonatomic, assign) CGSize lastLaidOutSize;
@property (nonatomic, assign) UIEdgeInsets lastLaidOutSafeArea;

@property (nonatomic, copy) void (^onSwipeBegan)(void);
@property (nonatomic, copy) void (^onSwipeCancelled)(void);
@property (nonatomic, copy) void (^onSwipeDismiss)(void);

- (instancetype)initWithOnSwipeBegan:(void (^)(void))onSwipeBegan
                    onSwipeCancelled:(void (^)(void))onSwipeCancelled
                      onSwipeDismiss:(void (^)(void))onSwipeDismiss;

- (void)prepareCollapsedWithType:(MIIslandToastType)type title:(NSString *)title message:(NSString *)message;
- (void)animateExpandWithCompletion:(void (^)(void))completion;
- (void)animateCollapseWithDuration:(NSTimeInterval)duration completion:(void (^)(void))completion;
@end

@implementation MIIslandToastViewController

static const CGFloat kMIPillWidth = 124.0;
static const CGFloat kMIPillHeight = 36.0;
static const CGFloat kMIPillCornerRadius = 18.0;
static const CGFloat kMIPillTopOffset = 11.0;
static const CGFloat kMIExpandedHorizontalMarginTotal = 40.0;
static const CGFloat kMIExpandedCornerRadius = 40.0;

- (instancetype)initWithOnSwipeBegan:(void (^)(void))onSwipeBegan
                    onSwipeCancelled:(void (^)(void))onSwipeCancelled
                      onSwipeDismiss:(void (^)(void))onSwipeDismiss {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _onSwipeBegan = [onSwipeBegan copy];
        _onSwipeCancelled = [onSwipeCancelled copy];
        _onSwipeDismiss = [onSwipeDismiss copy];
        _cardView = [[MIIslandToastCardView alloc] init];
        _currentType = MIIslandToastTypeInfo;
    }
    return self;
}

- (UIStatusBarStyle)preferredStatusBarStyle {
    return UIStatusBarStyleLightContent;
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return ([UIDevice currentDevice].userInterfaceIdiom == UIUserInterfaceIdiomPad)
        ? UIInterfaceOrientationMaskAll
        : UIInterfaceOrientationMaskAllButUpsideDown;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.view.backgroundColor = [UIColor clearColor];

    self.cardView.alpha = 0.0;
    [self.view addSubview:self.cardView];

    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)];
    [self.cardView addGestureRecognizer:pan];
}

- (void)viewWillTransitionToSize:(CGSize)size withTransitionCoordinator:(id<UIViewControllerTransitionCoordinator>)coordinator {
    [super viewWillTransitionToSize:size withTransitionCoordinator:coordinator];
    __weak typeof(self) weakSelf = self;
    [coordinator animateAlongsideTransition:^(id<UIViewControllerTransitionCoordinatorContext> ctx) {
        (void)ctx;
        [weakSelf relayoutForBoundsChange];
    } completion:^(id<UIViewControllerTransitionCoordinatorContext> ctx) {
        (void)ctx;
        [weakSelf relayoutForBoundsChange];
    }];
}

- (void)viewSafeAreaInsetsDidChange {
    [super viewSafeAreaInsetsDidChange];
    [self relayoutForBoundsChange];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self relayoutForBoundsChange];
}

- (void)prepareCollapsedWithType:(MIIslandToastType)type title:(NSString *)title message:(NSString *)message {
    [self loadViewIfNeeded];
    self.currentType = type;
    self.isExpandedLayoutActive = NO;
    self.isCardInteractive = NO;
    self.isUserPanning = NO;

    [self.cardView configureWithType:type title:title message:message];
    MIIslandLayoutMetrics metrics = [self computeMetrics];

    [UIView performWithoutAnimation:^{
        [self applyGeometry:metrics.collapsedFrame cornerRadius:metrics.collapsedCornerRadius metrics:metrics];
        self.cardView.layer.borderWidth = 0.75;
        self.cardView.layer.borderColor = [UIColor clearColor].CGColor;
        self.cardView.alpha = metrics.collapsedAlpha;
        self.cardView.gradientView.alpha = 0.0;
        self.cardView.contentContainer.alpha = 0.0;
        [self.cardView layoutIfNeeded];
    }];
}

- (void)animateExpandWithCompletion:(void (^)(void))completion {
    MIIslandLayoutMetrics metrics = [self computeMetrics];
    self.isExpandedLayoutActive = YES;
    self.isCardInteractive = YES;
    self.lastLaidOutSize = self.view.bounds.size;
    self.lastLaidOutSafeArea = [self effectiveSafeAreaInsets];

    UIColor *tint = MIIslandTintColorForType(self.currentType);
    CGColorRef borderColor = [tint colorWithAlphaComponent:0.32].CGColor;

    [UIView animateWithDuration:0.45
                          delay:0.0
         usingSpringWithDamping:0.78
          initialSpringVelocity:0.55
                        options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                     animations:^{
        [self applyGeometry:metrics.expandedFrame cornerRadius:metrics.expandedCornerRadius metrics:metrics];
        self.cardView.layer.borderColor = borderColor;
        self.cardView.alpha = 1.0;
        self.cardView.gradientView.alpha = 1.0;
        self.cardView.contentContainer.alpha = 1.0;
        [self.cardView layoutIfNeeded];
    } completion:^(BOOL finished) {
        (void)finished;
        if (completion) completion();
    }];
}

- (void)animateCollapseWithDuration:(NSTimeInterval)duration completion:(void (^)(void))completion {
    self.isExpandedLayoutActive = NO;
    self.isCardInteractive = NO;
    self.isUserPanning = NO;

    MIIslandLayoutMetrics metrics = [self computeMetrics];
    [UIView animateWithDuration:duration
                          delay:0.0
         usingSpringWithDamping:0.92
          initialSpringVelocity:0.2
                        options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionCurveEaseIn
                     animations:^{
        [self applyGeometry:metrics.collapsedFrame cornerRadius:metrics.collapsedCornerRadius metrics:metrics];
        self.cardView.layer.borderColor = [UIColor clearColor].CGColor;
        self.cardView.alpha = metrics.collapsedAlpha;
        self.cardView.gradientView.alpha = 0.0;
        self.cardView.contentContainer.alpha = 0.0;
        [self.cardView layoutIfNeeded];
    } completion:^(BOOL finished) {
        (void)finished;
        if (completion) completion();
    }];
}

- (void)relayoutForBoundsChange {
    if (!self.isExpandedLayoutActive || self.isUserPanning) return;
    UIEdgeInsets safeArea = [self effectiveSafeAreaInsets];
    CGSize currentSize = self.view.bounds.size;
    if (currentSize.width <= 0.0 || currentSize.height <= 0.0) return;
    if (CGSizeEqualToSize(currentSize, self.lastLaidOutSize) &&
        UIEdgeInsetsEqualToEdgeInsets(safeArea, self.lastLaidOutSafeArea)) {
        return;
    }

    self.lastLaidOutSize = currentSize;
    self.lastLaidOutSafeArea = safeArea;

    MIIslandLayoutMetrics metrics = [self computeMetrics];
    [self applyGeometry:metrics.expandedFrame cornerRadius:metrics.expandedCornerRadius metrics:metrics];
    [self.cardView layoutIfNeeded];
}

- (void)applyGeometry:(CGRect)rect cornerRadius:(CGFloat)cornerRadius metrics:(MIIslandLayoutMetrics)metrics {
    self.cardView.transform = CGAffineTransformIdentity;
    self.cardView.targetContentWidth = metrics.expandedFrame.size.width;
    self.cardView.contentHorizontalPadding = metrics.horizontalPadding;
    self.cardView.contentTopPadding = metrics.topPadding;
    self.cardView.bounds = CGRectMake(0.0, 0.0, rect.size.width, rect.size.height);
    self.cardView.center = CGPointMake(CGRectGetMidX(rect), CGRectGetMidY(rect));
    self.cardView.layer.cornerRadius = cornerRadius;
}

- (void)handlePan:(UIPanGestureRecognizer *)recognizer {
    if (!self.isCardInteractive) return;
    CGPoint translation = [recognizer translationInView:self.view];
    CGPoint velocity = [recognizer velocityInView:self.view];
    MIIslandLayoutMetrics metrics = [self computeMetrics];

    switch (recognizer.state) {
        case UIGestureRecognizerStateBegan:
            self.isUserPanning = YES;
            if (self.onSwipeBegan) self.onSwipeBegan();
            break;

        case UIGestureRecognizerStateChanged: {
            CGFloat upward = MAX(MIN(translation.y, 0.0), -100.0);
            if (metrics.style == MIIslandPresentationStyleDynamicIsland) {
                self.cardView.transform = CGAffineTransformMakeTranslation(0.0, upward * 0.25);
                CGFloat fade = 1.0 - MIN(fabs(upward) / 70.0, 0.55);
                self.cardView.contentContainer.alpha = fade;
            } else {
                self.cardView.transform = CGAffineTransformMakeTranslation(0.0, upward);
            }
            break;
        }

        case UIGestureRecognizerStateEnded:
        case UIGestureRecognizerStateCancelled:
        case UIGestureRecognizerStateFailed: {
            self.isUserPanning = NO;
            BOOL shouldDismiss = (recognizer.state == UIGestureRecognizerStateEnded) &&
                                 (translation.y < -32.0 || velocity.y < -350.0);
            if (shouldDismiss) {
                if (self.onSwipeDismiss) self.onSwipeDismiss();
            } else {
                [UIView animateWithDuration:0.30
                                      delay:0.0
                     usingSpringWithDamping:0.78
                      initialSpringVelocity:0.4
                                    options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                                 animations:^{
                    self.cardView.transform = CGAffineTransformIdentity;
                    self.cardView.contentContainer.alpha = 1.0;
                } completion:nil];
                if (self.onSwipeCancelled) self.onSwipeCancelled();
            }
            break;
        }

        default:
            break;
    }
}

- (UIEdgeInsets)effectiveSafeAreaInsets {
    UIEdgeInsets own = self.view.safeAreaInsets;
    if (!UIEdgeInsetsEqualToEdgeInsets(own, UIEdgeInsetsZero)) {
        return own;
    }
    if (self.view.window && !UIEdgeInsetsEqualToEdgeInsets(self.view.window.safeAreaInsets, UIEdgeInsetsZero)) {
        return self.view.window.safeAreaInsets;
    }
    for (UIWindow *w in self.view.window.windowScene.windows) {
        if (w != self.view.window && !w.hidden) {
            return w.safeAreaInsets;
        }
    }
    return own;
}

- (MIIslandLayoutMetrics)computeMetrics {
    CGRect bounds = self.view.bounds;
    if (bounds.size.width <= 0.0) {
        UIWindowScene *ws = self.view.window.windowScene;
        if (ws.coordinateSpace) {
            bounds = ws.coordinateSpace.bounds;
        } else {
            bounds = [UIScreen mainScreen].bounds;
        }
    }
    UIEdgeInsets safeArea = [self effectiveSafeAreaInsets];
    MIIslandPresentationStyle style = MIIslandResolveStyle([UIDevice currentDevice].userInterfaceIdiom, safeArea.top);

    switch (style) {
        case MIIslandPresentationStyleDynamicIsland: {
            CGFloat expandedWidth = MAX(220.0, bounds.size.width - kMIExpandedHorizontalMarginTotal);
            CGFloat hPad = 20.0;
            CGFloat tPad = 40.0;
            CGFloat bPad = 18.0;
            CGFloat required = [self.cardView requiredHeightForCardWidth:expandedWidth
                                                       horizontalPadding:hPad
                                                              topPadding:tPad
                                                           bottomPadding:bPad];
            CGFloat expandedHeight = MAX(84.0, required);
            MIIslandLayoutMetrics m;
            m.style = style;
            m.expandedFrame = CGRectMake((bounds.size.width - expandedWidth) / 2.0,
                                         kMIPillTopOffset,
                                         expandedWidth,
                                         expandedHeight);
            m.collapsedFrame = CGRectMake((bounds.size.width - kMIPillWidth) / 2.0,
                                          kMIPillTopOffset,
                                          kMIPillWidth,
                                          kMIPillHeight);
            m.collapsedCornerRadius = kMIPillCornerRadius;
            m.collapsedAlpha = 1.0;
            m.expandedCornerRadius = kMIExpandedCornerRadius;
            m.horizontalPadding = hPad;
            m.topPadding = tPad;
            return m;
        }

        case MIIslandPresentationStyleNotch: {
            CGFloat maxWidth = (bounds.size.width > bounds.size.height) ? 480.0 : (bounds.size.width - 32.0);
            return [self makeBannerMetricsWithStyle:style
                                             bounds:bounds
                                           safeArea:safeArea
                                           maxWidth:maxWidth
                                  horizontalPadding:16.0
                                          minHeight:62.0
                                          expandedY:safeArea.top + 4.0];
        }

        case MIIslandPresentationStylePlain: {
            CGFloat maxWidth = (bounds.size.width > bounds.size.height) ? 480.0 : (bounds.size.width - 32.0);
            CGFloat expandedY = (safeArea.top > 0.0) ? (safeArea.top + 6.0) : 12.0;
            return [self makeBannerMetricsWithStyle:style
                                             bounds:bounds
                                           safeArea:safeArea
                                           maxWidth:maxWidth
                                  horizontalPadding:16.0
                                          minHeight:62.0
                                          expandedY:expandedY];
        }

        case MIIslandPresentationStyleIPad: {
            CGFloat expandedY = ((safeArea.top > 0.0) ? safeArea.top : 20.0) + 8.0;
            return [self makeBannerMetricsWithStyle:style
                                             bounds:bounds
                                           safeArea:safeArea
                                           maxWidth:420.0
                                  horizontalPadding:18.0
                                          minHeight:64.0
                                          expandedY:expandedY];
        }
    }
}

- (MIIslandLayoutMetrics)makeBannerMetricsWithStyle:(MIIslandPresentationStyle)style
                                             bounds:(CGRect)bounds
                                           safeArea:(UIEdgeInsets)safeArea
                                           maxWidth:(CGFloat)maxWidth
                                  horizontalPadding:(CGFloat)horizontalPadding
                                          minHeight:(CGFloat)minHeight
                                          expandedY:(CGFloat)expandedY {
    CGFloat sideMargin = MAX(16.0, MAX(safeArea.left, safeArea.right) + 8.0);
    CGFloat expandedWidth = MIN(maxWidth, MAX(220.0, bounds.size.width - sideMargin * 2.0));
    CGFloat tPad = 14.0;
    CGFloat bPad = 14.0;
    CGFloat required = [self.cardView requiredHeightForCardWidth:expandedWidth
                                               horizontalPadding:horizontalPadding
                                                      topPadding:tPad
                                                   bottomPadding:bPad];
    CGFloat expandedHeight = MAX(minHeight, required);

    MIIslandLayoutMetrics m;
    m.style = style;
    m.expandedFrame = CGRectMake((bounds.size.width - expandedWidth) / 2.0,
                                 expandedY,
                                 expandedWidth,
                                 expandedHeight);
    m.collapsedFrame = CGRectMake(CGRectGetMinX(m.expandedFrame),
                                  -expandedHeight - 20.0,
                                  expandedWidth,
                                  expandedHeight);
    m.collapsedCornerRadius = 20.0;
    m.collapsedAlpha = 0.0;
    m.expandedCornerRadius = 20.0;
    m.horizontalPadding = horizontalPadding;
    m.topPadding = tPad;
    return m;
}

@end

#pragma mark - MIIslandPassthroughWindow

@interface MIIslandPassthroughWindow : UIWindow
@end

@implementation MIIslandPassthroughWindow

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hitView = [super hitTest:point withEvent:event];
    if (!hitView) return nil;
    if (![self.rootViewController isKindOfClass:[MIIslandToastViewController class]]) {
        return nil;
    }
    MIIslandToastViewController *toastVC = (MIIslandToastViewController *)self.rootViewController;
    if (!toastVC.isCardInteractive) {
        return nil;
    }
    if (hitView == toastVC.cardView || [hitView isDescendantOfView:toastVC.cardView]) {
        return hitView;
    }
    return nil;
}

@end

#pragma mark - MIIslandToast Singleton Presenter

@interface MIIslandToast ()
@property (nonatomic, strong, nullable) MIIslandPassthroughWindow *window;
@property (nonatomic, assign) MIIslandPresentationState state;
@property (nonatomic, assign) uint64_t generation;
@property (nonatomic, copy, nullable) dispatch_block_t autoDismissBlock;
@property (nonatomic, strong, nullable) NSDate *dismissDeadline;
@property (nonatomic, assign) NSTimeInterval pausedRemainingDuration;
@end

@implementation MIIslandToast

+ (instancetype)sharedPresenter {
    static MIIslandToast *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[MIIslandToast alloc] initPrivate];
    });
    return instance;
}

- (instancetype)initPrivate {
    self = [super init];
    if (self) {
        _state = MIIslandPresentationStateIdle;
        _generation = 0;
        _pausedRemainingDuration = 2.5;
    }
    return self;
}

+ (NSTimeInterval)effectiveDurationForMessage:(NSString *)message explicitDuration:(NSTimeInterval)explicitDuration {
    if (explicitDuration > 0.0) {
        return MAX(0.5, explicitDuration);
    }
    NSInteger msgLen = (NSInteger)(message.length);
    NSInteger extraChars = MAX((NSInteger)0, msgLen - 40);
    return MIN(6.0, 2.5 + (NSTimeInterval)extraChars * 0.04);
}

+ (void)showType:(MIIslandToastType)type title:(NSString *)title message:(NSString *)message {
    [self showType:type title:title message:message duration:-1.0];
}

+ (void)showType:(MIIslandToastType)type
           title:(NSString *)title
         message:(NSString *)message
        duration:(NSTimeInterval)duration {
    MIIslandToastPayload *payload = [[MIIslandToastPayload alloc] init];
    payload.type = type;
    payload.title = title ?: @"";
    payload.message = message ?: @"";
    payload.duration = [self effectiveDurationForMessage:payload.message explicitDuration:duration];

    if ([NSThread isMainThread]) {
        [[self sharedPresenter] presentPayload:payload];
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            [[self sharedPresenter] presentPayload:payload];
        });
    }
}

+ (void)dismiss {
    if ([NSThread isMainThread]) {
        [[self sharedPresenter] dismissCurrent];
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            [[self sharedPresenter] dismissCurrent];
        });
    }
}

- (void)presentPayload:(MIIslandToastPayload *)payload {
    self.generation += 1;
    uint64_t currentGen = self.generation;
    [self cancelAutoDismissTimer];

    MIIslandToastViewController *existingVC = [self.window.rootViewController isKindOfClass:[MIIslandToastViewController class]]
        ? (MIIslandToastViewController *)self.window.rootViewController
        : nil;
    BOOL isFreshWindow = (self.window == nil || existingVC == nil);

    MIIslandToastViewController *toastVC = nil;
    if (existingVC && !isFreshWindow) {
        toastVC = existingVC;
        self.window.hidden = NO;
    } else {
        [self tearDownWindow];
        toastVC = [self createWindowAndController];
        if (!toastVC) return;
    }

    __weak typeof(self) weakSelf = self;
    if (isFreshWindow ||
        self.state == MIIslandPresentationStateIdle ||
        self.state == MIIslandPresentationStatePendingInitialExpand) {
        self.state = MIIslandPresentationStatePendingInitialExpand;
        [toastVC prepareCollapsedWithType:payload.type title:payload.title message:payload.message];
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf || strongSelf.generation != currentGen) return;
            MIIslandToastViewController *vc = [strongSelf.window.rootViewController isKindOfClass:[MIIslandToastViewController class]]
                ? (MIIslandToastViewController *)strongSelf.window.rootViewController
                : nil;
            if (!vc) return;
            [strongSelf expandViewController:vc payload:payload generation:currentGen];
        });
    } else {
        self.state = MIIslandPresentationStateCollapsing;
        [toastVC animateCollapseWithDuration:0.22 completion:^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf || strongSelf.generation != currentGen) return;
            MIIslandToastViewController *vc = [strongSelf.window.rootViewController isKindOfClass:[MIIslandToastViewController class]]
                ? (MIIslandToastViewController *)strongSelf.window.rootViewController
                : nil;
            if (!vc) return;
            [vc prepareCollapsedWithType:payload.type title:payload.title message:payload.message];
            [strongSelf expandViewController:vc payload:payload generation:currentGen];
        }];
    }
}

- (void)expandViewController:(MIIslandToastViewController *)vc
                     payload:(MIIslandToastPayload *)payload
                  generation:(uint64_t)gen {
    if (self.generation != gen) return;
    self.state = MIIslandPresentationStateExpanding;
    __weak typeof(self) weakSelf = self;
    [vc animateExpandWithCompletion:^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || strongSelf.generation != gen) return;
        strongSelf.state = MIIslandPresentationStateVisible;
    }];
    [self scheduleAutoDismissAfter:payload.duration generation:gen];
}

- (void)dismissCurrent {
    if (self.state == MIIslandPresentationStateIdle || !self.window) return;
    self.generation += 1;
    uint64_t dismissGen = self.generation;
    [self performDismissGeneration:dismissGen];
}

- (void)performDismissGeneration:(uint64_t)dismissGen {
    if (self.generation != dismissGen) return;
    MIIslandToastViewController *vc = [self.window.rootViewController isKindOfClass:[MIIslandToastViewController class]]
        ? (MIIslandToastViewController *)self.window.rootViewController
        : nil;
    if (!vc) return;
    [self cancelAutoDismissTimer];
    self.state = MIIslandPresentationStateCollapsing;

    __weak typeof(self) weakSelf = self;
    [vc animateCollapseWithDuration:0.32 completion:^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || strongSelf.generation != dismissGen) return;
        [strongSelf tearDownWindow];
    }];
}

- (void)scheduleAutoDismissAfter:(NSTimeInterval)delay generation:(uint64_t)gen {
    [self cancelAutoDismissTimer];
    NSTimeInterval clampedDelay = MAX(0.3, delay);
    self.dismissDeadline = [NSDate dateWithTimeIntervalSinceNow:clampedDelay];
    self.pausedRemainingDuration = clampedDelay;

    __weak typeof(self) weakSelf = self;
    dispatch_block_t block = dispatch_block_create(0, ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || strongSelf.generation != gen) return;
        [strongSelf performDismissGeneration:gen];
    });
    self.autoDismissBlock = block;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(clampedDelay * NSEC_PER_SEC)), dispatch_get_main_queue(), block);
}

- (void)cancelAutoDismissTimer {
    if (self.autoDismissBlock) {
        dispatch_block_cancel(self.autoDismissBlock);
        self.autoDismissBlock = nil;
    }
}

- (void)handleSwipeBegan {
    if (self.dismissDeadline) {
        self.pausedRemainingDuration = MAX(1.0, [self.dismissDeadline timeIntervalSinceNow]);
    }
    [self cancelAutoDismissTimer];
}

- (void)handleSwipeCancelled {
    if (self.state != MIIslandPresentationStateExpanding && self.state != MIIslandPresentationStateVisible) {
        return;
    }
    uint64_t currentGen = self.generation;
    [self scheduleAutoDismissAfter:self.pausedRemainingDuration generation:currentGen];
}

- (void)handleSwipeDismiss {
    [self dismissCurrent];
}

- (UIWindowScene *)activeWindowScene {
    NSMutableArray<UIWindowScene *> *scenes = [NSMutableArray array];
    for (UIScene *s in [UIApplication sharedApplication].connectedScenes) {
        if ([s isKindOfClass:[UIWindowScene class]]) {
            [scenes addObject:(UIWindowScene *)s];
        }
    }
    for (UIWindowScene *ws in scenes) {
        if (ws.activationState == UISceneActivationStateForegroundActive) {
            for (UIWindow *w in ws.windows) {
                if (w.isKeyWindow) return ws;
            }
        }
    }
    for (UIWindowScene *ws in scenes) {
        if (ws.activationState == UISceneActivationStateForegroundActive) return ws;
    }
    for (UIWindowScene *ws in scenes) {
        if (ws.activationState == UISceneActivationStateForegroundInactive) return ws;
    }
    return scenes.firstObject;
}

- (MIIslandToastViewController *)createWindowAndController {
    __weak typeof(self) weakSelf = self;
    MIIslandToastViewController *controller = [[MIIslandToastViewController alloc] initWithOnSwipeBegan:^{
        [weakSelf handleSwipeBegan];
    } onSwipeCancelled:^{
        [weakSelf handleSwipeCancelled];
    } onSwipeDismiss:^{
        [weakSelf handleSwipeDismiss];
    }];

    UIWindowScene *scene = [self activeWindowScene];
    MIIslandPassthroughWindow *toastWindow = scene
        ? [[MIIslandPassthroughWindow alloc] initWithWindowScene:scene]
        : [[MIIslandPassthroughWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    toastWindow.windowLevel = UIWindowLevelAlert + 1.0;
    toastWindow.backgroundColor = [UIColor clearColor];
    toastWindow.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    toastWindow.rootViewController = controller;
    toastWindow.hidden = NO;
    [toastWindow layoutIfNeeded];

    self.window = toastWindow;
    return controller;
}

- (void)tearDownWindow {
    [self cancelAutoDismissTimer];
    self.dismissDeadline = nil;
    if (self.window) {
        self.window.hidden = YES;
        self.window.rootViewController = nil;
        self.window = nil;
    }
    self.state = MIIslandPresentationStateIdle;
}

@end
