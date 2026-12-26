//
//  LCFloatingMenu.m (Minimal Return-Only Edition)
//  Only keeps: draggable edge-snapping floating button, tap to return to LiveContainer,
//  and custom glass appearance / size / edge margin / opacity / idle opacity settings.
//  Removed: droplet style, multi-app switcher, drawer panel, PiPManager queries, haptics, auto-updater.
//

#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <math.h>
#import <stdlib.h>

#define FM_MENU_VERSION @"0.1.2"

#import "../LCOrbit/Core/LCOrbitCore.h"
#import "../LCOrbit/Core/LCOrbitHost.h"
#import "../LCOrbit/Core/LCOrbitGuestService.h"
#import "../LCOrbit/Core/LCOrbitHostSettings.h"
#import "../LCOrbit/Core/LCOrbitMultitask.h"
#import "../LCOrbit/Core/LCOrbitOverlayManager.h"
#import "../LCOrbit/Core/LCOrbitStorage.h"

typedef NS_ENUM(NSInteger, FMOrbStyle) {
    FMOrbStyleCapsule = 0,
    // 1 was the droplet style, removed; stored values read as capsule.
    FMOrbStyleCircle  = 2,
};

typedef NS_ENUM(NSInteger, FMAppearanceMode) {
    FMAppearanceSystem = 0,
    FMAppearanceLight  = 1,
    FMAppearanceDark   = 2,
};

#pragma mark - Preferences Helpers

static inline CGFloat FMClamp(CGFloat v, CGFloat lo, CGFloat hi) {
    return v < lo ? lo : (v > hi ? hi : v);
}

static NSString *FMPrefKey(NSString *key) {
    return [LCOrbitStorage key:key forModule:@"LCFloatingMenu"];
}

static LCOrbitPreferences *FMPrefs(void) {
    return [LCOrbitStorage preferences];
}

static CGFloat FMFloatPref(NSString *key, CGFloat fallback, CGFloat lo, CGFloat hi) {
    id val = [FMPrefs() objectForKey:FMPrefKey(key)];
    if ([val isKindOfClass:NSNumber.class]) {
        return FMClamp((CGFloat)[val doubleValue], lo, hi);
    }
    return fallback;
}

static NSInteger FMIntPref(NSString *key, NSInteger fallback, NSInteger lo, NSInteger hi) {
    id val = [FMPrefs() objectForKey:FMPrefKey(key)];
    if ([val isKindOfClass:NSNumber.class]) {
        NSInteger v = [val integerValue];
        return v < lo ? lo : (v > hi ? hi : v);
    }
    return fallback;
}

static void FMSetNumberPref(NSString *key, NSNumber *value) {
    [FMPrefs() setObject:value forKey:FMPrefKey(key)];
    [FMPrefs() synchronize];
}

static CGFloat FMOrbScale(void) {
    return FMFloatPref(@"orbScale", 1.0, 0.6, 1.8);
}

static CGFloat FMCapsuleWidthPref(void) {
    return round(FMFloatPref(@"orbCapsuleWidth", 22.0, 14.0, 40.0));
}

static CGFloat FMCapsuleHeightPref(void) {
    return round(FMFloatPref(@"orbCapsuleHeight", 66.0, 36.0, 110.0));
}

static FMOrbStyle FMOrbStylePref(void) {
    id val = [FMPrefs() objectForKey:FMPrefKey(@"orbHandleStyle")];
    return [val isKindOfClass:NSNumber.class] && [val integerValue] == FMOrbStyleCircle
        ? FMOrbStyleCircle : FMOrbStyleCapsule;
}

static CGFloat FMOrbOpacityPref(void) {
    return FMFloatPref(@"orbOpacity", 0.78, 0.25, 1.0);
}

static CGFloat FMOrbIdleOpacityPref(void) {
    return FMFloatPref(@"orbIdleOpacity", 0.35, 0.1, 1.0);
}

static CGFloat FMEffectiveEdgeMargin(FMOrbStyle style) {
    CGFloat fallback = (style == FMOrbStyleCapsule) ? 5.0 : 10.0;
    CGFloat stored = FMFloatPref(@"orbEdgeMargin", -1.0, -1.0, 20.0);
    return stored >= 0.0 ? round(stored) : fallback;
}

static FMAppearanceMode FMAppearancePref(void) {
    return (FMAppearanceMode)FMIntPref(@"appearanceMode", FMAppearanceSystem, FMAppearanceSystem, FMAppearanceDark);
}

static BOOL FMOrbRightSidePref(void) {
    id val = [FMPrefs() objectForKey:FMPrefKey(@"orbRightSide")];
    return [val isKindOfClass:NSNumber.class] ? [val boolValue] : YES;
}

static CGFloat FMOrbYRatioPref(void) {
    return FMFloatPref(@"orbYRatio", 0.48, 0.08, 0.92);
}

static CGSize FMOrbSizeForStyle(FMOrbStyle style, CGFloat scale, CGFloat capsuleWidth, CGFloat capsuleHeight) {
    if (style == FMOrbStyleCircle) {
        return CGSizeMake(round(46.0 * scale), round(46.0 * scale));
    }
    return CGSizeMake(round(FMClamp(capsuleWidth, 14.0, 40.0)),
                      round(FMClamp(capsuleHeight, 36.0, 110.0)));
}

static UIVisualEffect *FMCreateMaterialEffect(BOOL *outLiquidGlass) {
    if (outLiquidGlass) *outLiquidGlass = NO;
    if (@available(iOS 26.0, *)) {
        UIGlassEffect *glass =
            [UIGlassEffect effectWithStyle:UIGlassEffectStyleRegular];
        glass.interactive = YES;
        if (outLiquidGlass) *outLiquidGlass = YES;
        return glass;
    }
    return [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterial];
}

static void FMApplyButtonVisuals(UIView *container,
                                 UIView *shadowView,
                                 UIVisualEffectView *materialView,
                                 UIImageView *iconView,
                                 FMOrbStyle style,
                                 CGFloat scale,
                                 CGSize size,
                                 FMAppearanceMode mode,
                                 BOOL rightSide,
                                 CGFloat alpha,
                                 BOOL liquidGlass) {
    container.overrideUserInterfaceStyle =
        mode == FMAppearanceLight ? UIUserInterfaceStyleLight
        : mode == FMAppearanceDark ? UIUserInterfaceStyleDark
                                   : UIUserInterfaceStyleUnspecified;
    container.alpha = alpha;

    CGFloat cornerRadius = size.width * 0.5;
    CACornerMask all = kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner |
                       kCALayerMinXMaxYCorner | kCALayerMaxXMaxYCorner;
    materialView.layer.cornerCurve = kCACornerCurveContinuous;
    materialView.layer.cornerRadius = cornerRadius;
    materialView.layer.maskedCorners = all;
    // Liquid glass draws its own edge highlight; the hairline border
    // is only for the pre-iOS 26 material fallback.
    materialView.layer.borderWidth = liquidGlass ? 0.0 : 0.5;
    materialView.layer.borderColor = [UIColor.separatorColor colorWithAlphaComponent:0.6].CGColor;

    shadowView.layer.shadowPath =
        [UIBezierPath bezierPathWithRoundedRect:CGRectMake(0, 0, size.width, size.height)
                                   cornerRadius:cornerRadius].CGPath;

    CGFloat symbolPt = FMClamp((style == FMOrbStyleCircle ? 19.0 : 13.0) * scale, 10.0, 27.0);
    UIImageSymbolConfiguration *cfg =
        [UIImageSymbolConfiguration configurationWithPointSize:symbolPt
                                                        weight:UIImageSymbolWeightSemibold];
    NSString *symbolName = (style == FMOrbStyleCircle)
        ? @"house.fill"
        : (rightSide ? @"chevron.left" : @"chevron.right");
    iconView.image = [UIImage systemImageNamed:symbolName withConfiguration:cfg];
    iconView.tintColor = UIColor.labelColor;
}

static UIView *FMCreateShadowView(void) {
    UIView *shadow = [UIView new];
    shadow.backgroundColor = UIColor.clearColor;
    shadow.layer.shadowColor = UIColor.blackColor.CGColor;
    shadow.layer.shadowOpacity = 0.18f;
    shadow.layer.shadowRadius = 10.0;
    shadow.layer.shadowOffset = CGSizeMake(0, 3);
    shadow.userInteractionEnabled = NO;
    return shadow;
}

static UIVisualEffectView *FMCreateMaterialView(BOOL *outLiquidGlass) {
    BOOL liquidGlass = NO;
    UIVisualEffect *effect = FMCreateMaterialEffect(&liquidGlass);
    if (outLiquidGlass) *outLiquidGlass = liquidGlass;
    UIVisualEffectView *material = [[UIVisualEffectView alloc] initWithEffect:effect];
    material.clipsToBounds = YES;
    material.layer.cornerCurve = kCACornerCurveContinuous;
    material.layer.borderWidth = liquidGlass ? 0.0 : 0.5;
    material.userInteractionEnabled = NO;
    return material;
}

// Store only explicit exclusions so apps installed later are visible by default.
static NSSet<NSString *> *FMHiddenGuestAppIdentities(void) {
    id hidden = [FMPrefs() objectForKey:FMPrefKey(@"hiddenGuestApps")];
    if ([hidden isKindOfClass:NSArray.class]) return [NSSet setWithArray:hidden];

    // Migrate the earlier allow-list without changing the user's existing choices.
    id legacyVisible = [FMPrefs() objectForKey:FMPrefKey(@"visibleGuestApps")];
    if (![legacyVisible isKindOfClass:NSArray.class]) return [NSSet set];
    NSSet *visible = [NSSet setWithArray:legacyVisible];
    NSMutableSet *excluded = [NSMutableSet set];
    for (NSDictionary *app in [LCOrbitGuestService installedApps]) {
        NSString *identity = app[@"identity"];
        if (![app[@"builtin"] boolValue] && identity.length && ![visible containsObject:identity]) {
            [excluded addObject:identity];
        }
    }
    [FMPrefs() setObject:[[excluded allObjects] sortedArrayUsingSelector:@selector(compare:)]
                  forKey:FMPrefKey(@"hiddenGuestApps")];
    [FMPrefs() removeObjectForKey:FMPrefKey(@"visibleGuestApps")];
    [FMPrefs() synchronize];
    return [excluded copy];
}

#pragma mark - Overlay Pass-Through Container

@interface FMOverlayHostView : UIView
@property (nonatomic, copy) void (^onLayout)(void);
@end

@implementation FMOverlayHostView
- (void)layoutSubviews {
    [super layoutSubviews];
    if (self.onLayout) self.onLayout();
}

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    for (UIView *sub in [self.subviews reverseObjectEnumerator]) {
        if (sub.hidden || !sub.userInteractionEnabled || sub.alpha <= 0.01) continue;
        CGPoint converted = [self convertPoint:point toView:sub];
        UIView *hit = [sub hitTest:converted withEvent:event];
        if (hit) return hit;
    }
    return nil;
}
@end

@interface FMOrbButtonView : UIView
@property (nonatomic, assign) BOOL docksLeft;
- (void)setPressed:(BOOL)pressed;
@end

@implementation FMOrbButtonView
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    (void)event;
    // Match the original edge-docked hit target: preserve at least 44pt
    // inside the screen edge instead of wasting half of a symmetric target offscreen.
    CGFloat width = MAX(44.0, CGRectGetWidth(self.bounds));
    CGFloat height = MAX(44.0, CGRectGetHeight(self.bounds) + 20.0);
    CGFloat x = self.docksLeft ? 0.0 : CGRectGetWidth(self.bounds) - width;
    CGRect hit = CGRectMake(x, (CGRectGetHeight(self.bounds) - height) * 0.5, width, height);
    return CGRectContainsPoint(hit, point);
}

- (void)setPressed:(BOOL)pressed {
    [UIView animateWithDuration:0.16
                          delay:0
                        options:UIViewAnimationOptionAllowUserInteraction |
                                UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
                         self.transform = pressed
                             ? CGAffineTransformMakeScale(0.92, 0.92)
                             : CGAffineTransformIdentity;
                     }
                     completion:nil];
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesBegan:touches withEvent:event];
    [self setPressed:YES];
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesEnded:touches withEvent:event];
    [self setPressed:NO];
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesCancelled:touches withEvent:event];
    [self setPressed:NO];
}
@end

#pragma mark - Manager Declaration

@interface FMReturnManager : NSObject
@property (nonatomic, strong) LCOrbitContext *orbitContext;
@property (nonatomic, weak) UIWindow *window;
@property (nonatomic, strong) FMOverlayHostView *hostView;
@property (nonatomic, strong) UIView *orbView;
@property (nonatomic, strong) UIView *shadowView;
@property (nonatomic, strong) UIVisualEffectView *blurView;
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, assign) BOOL usesLiquidGlass;
@property (nonatomic, strong) UIWindow *settingsWindow;
@property (nonatomic, weak) UIWindow *previousKeyWindow;
@property (nonatomic, assign) BOOL isDragging;
@property (nonatomic, strong) NSTimer *idleTimer;
@property (nonatomic, assign) BOOL idle;

+ (instancetype)shared;
- (void)installIfPossible;
- (void)refreshUI;
- (void)detachFromScene;
- (void)openSettingsInScene:(UIWindowScene *)scene;
- (void)closeSettings;
@end

#pragma mark - Appearance & Visibility Settings View Controller

@interface FMStyleSettingsViewController : UITableViewController
@property (nonatomic, copy) void (^onDone)(void);
@property (nonatomic, copy) void (^onChange)(void);
@property (nonatomic, strong) UIView *previewContainer;
@property (nonatomic, strong) UIView *previewShadow;
@property (nonatomic, strong) UIVisualEffectView *previewMaterial;
@property (nonatomic, strong) UIImageView *previewIcon;
@property (nonatomic, strong) NSLayoutConstraint *previewWidthConstraint;
@property (nonatomic, strong) NSLayoutConstraint *previewHeightConstraint;
@property (nonatomic, assign) BOOL previewLiquidGlass;
@property (nonatomic, strong) UISegmentedControl *styleControl;
@property (nonatomic, strong) UISegmentedControl *appearanceControl;
@property (nonatomic, strong) UISlider *capsuleWidthSlider;
@property (nonatomic, strong) UILabel *capsuleWidthLabel;
@property (nonatomic, strong) UISlider *capsuleHeightSlider;
@property (nonatomic, strong) UILabel *capsuleHeightLabel;
@property (nonatomic, strong) UISlider *scaleSlider;
@property (nonatomic, strong) UILabel *scaleValueLabel;
@property (nonatomic, strong) UISlider *edgeMarginSlider;
@property (nonatomic, strong) UILabel *edgeMarginLabel;
@property (nonatomic, strong) UISlider *opacitySlider;
@property (nonatomic, strong) UILabel *opacityValueLabel;
@property (nonatomic, strong) UISlider *idleOpacitySlider;
@property (nonatomic, strong) UILabel *idleOpacityLabel;
@property (nonatomic, copy) NSArray<NSDictionary *> *guestApps;
@property (nonatomic, strong) NSMutableSet<NSString *> *hiddenGuestIdentities;
@property (nonatomic, strong) UISwitch *showInHostSwitch;
@end

@implementation FMStyleSettingsViewController

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (UISlider *)makeSliderWithMin:(float)min max:(float)max value:(float)value action:(SEL)action {
    UISlider *slider = [UISlider new];
    slider.minimumValue = min;
    slider.maximumValue = max;
    slider.value = value;
    [slider addTarget:self action:action forControlEvents:UIControlEventValueChanged];
    return slider;
}

- (UILabel *)makeValueLabelWithText:(NSString *)text {
    UILabel *label = [UILabel new];
    label.font = [UIFont monospacedDigitSystemFontOfSize:13 weight:UIFontWeightMedium];
    label.textColor = UIColor.secondaryLabelColor;
    label.textAlignment = NSTextAlignmentRight;
    label.text = text;
    return label;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"悬浮返回按钮";
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
        initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                             target:self
                             action:@selector(doneTapped)];

    // Droplet (raw 1) was removed; persist migration to capsule.
    FMOrbStyle style = FMOrbStylePref();
    id storedRaw = [FMPrefs() objectForKey:FMPrefKey(@"orbHandleStyle")];
    if ([storedRaw isKindOfClass:NSNumber.class] && [storedRaw integerValue] != style) {
        FMSetNumberPref(@"orbHandleStyle", @(style));
    }

    self.previewContainer = [UIView new];
    self.previewContainer.backgroundColor = UIColor.clearColor;
    self.previewContainer.userInteractionEnabled = NO;
    self.previewContainer.translatesAutoresizingMaskIntoConstraints = NO;
    self.previewWidthConstraint = [self.previewContainer.widthAnchor constraintEqualToConstant:22.0];
    self.previewHeightConstraint = [self.previewContainer.heightAnchor constraintEqualToConstant:66.0];
    [NSLayoutConstraint activateConstraints:@[self.previewWidthConstraint, self.previewHeightConstraint]];
    self.previewShadow = FMCreateShadowView();
    [self.previewContainer addSubview:self.previewShadow];
    BOOL liquidGlass = NO;
    self.previewMaterial = FMCreateMaterialView(&liquidGlass);
    self.previewLiquidGlass = liquidGlass;
    [self.previewContainer addSubview:self.previewMaterial];
    self.previewIcon = [UIImageView new];
    self.previewIcon.contentMode = UIViewContentModeCenter;
    self.previewIcon.userInteractionEnabled = NO;
    [self.previewMaterial.contentView addSubview:self.previewIcon];

    self.styleControl = [[UISegmentedControl alloc] initWithItems:@[@"胶囊", @"圆球"]];
    self.styleControl.selectedSegmentIndex = (style == FMOrbStyleCircle) ? 1 : 0;
    [self.styleControl addTarget:self action:@selector(styleChanged:) forControlEvents:UIControlEventValueChanged];

    self.appearanceControl = [[UISegmentedControl alloc] initWithItems:@[@"跟随系统", @"浅色", @"深色"]];
    self.appearanceControl.selectedSegmentIndex = FMAppearancePref();
    [self.appearanceControl addTarget:self action:@selector(appearanceChanged:) forControlEvents:UIControlEventValueChanged];

    CGFloat cw = FMCapsuleWidthPref();
    self.capsuleWidthSlider = [self makeSliderWithMin:14.0f max:40.0f value:(float)cw action:@selector(capsuleWidthChanged:)];
    self.capsuleWidthLabel = [self makeValueLabelWithText:[NSString stringWithFormat:@"%d", (int)lround(cw)]];

    CGFloat ch = FMCapsuleHeightPref();
    self.capsuleHeightSlider = [self makeSliderWithMin:36.0f max:110.0f value:(float)ch action:@selector(capsuleHeightChanged:)];
    self.capsuleHeightLabel = [self makeValueLabelWithText:[NSString stringWithFormat:@"%d", (int)lround(ch)]];

    CGFloat sc = FMOrbScale();
    self.scaleSlider = [self makeSliderWithMin:0.6f max:1.8f value:(float)sc action:@selector(scaleChanged:)];
    self.scaleValueLabel = [self makeValueLabelWithText:[NSString stringWithFormat:@"%.2fx", sc]];

    CGFloat margin = FMEffectiveEdgeMargin(style);
    self.edgeMarginSlider = [self makeSliderWithMin:0.0f max:20.0f value:(float)margin action:@selector(edgeMarginChanged:)];
    self.edgeMarginLabel = [self makeValueLabelWithText:[NSString stringWithFormat:@"%d", (int)lround(margin)]];

    CGFloat op = FMOrbOpacityPref();
    self.opacitySlider = [self makeSliderWithMin:0.25f max:1.0f value:(float)op action:@selector(opacityChanged:)];
    self.opacityValueLabel = [self makeValueLabelWithText:[NSString stringWithFormat:@"%d%%", (int)lround(op * 100.0)]];

    CGFloat idleOp = FMOrbIdleOpacityPref();
    self.idleOpacitySlider = [self makeSliderWithMin:0.1f max:1.0f value:(float)idleOp action:@selector(idleOpacityChanged:)];
    self.idleOpacityLabel = [self makeValueLabelWithText:[NSString stringWithFormat:@"%d%%", (int)lround(idleOp * 100.0)]];

    NSMutableArray *apps = [NSMutableArray array];
    for (NSDictionary *app in [LCOrbitGuestService installedApps]) {
        if (![app[@"builtin"] boolValue] && [app[@"identity"] isKindOfClass:NSString.class]) {
            [apps addObject:app];
        }
    }
    self.guestApps = apps;
    self.showInHostSwitch = [UISwitch new];
    self.showInHostSwitch.on = [[FMPrefs() objectForKey:FMPrefKey(@"showInHostUI")] boolValue];
    [self.showInHostSwitch addTarget:self action:@selector(showInHostChanged:) forControlEvents:UIControlEventValueChanged];
    self.hiddenGuestIdentities = [FMHiddenGuestAppIdentities() mutableCopy];

    [self updatePreview];
}

- (void)updatePreview {
    FMOrbStyle style = FMOrbStylePref();
    CGFloat scale = FMOrbScale();
    CGFloat cw = FMCapsuleWidthPref();
    CGFloat ch = FMCapsuleHeightPref();
    CGSize size = FMOrbSizeForStyle(style, scale, cw, ch);
    self.previewWidthConstraint.constant = size.width;
    self.previewHeightConstraint.constant = size.height;
    CGRect bounds = CGRectMake(0, 0, size.width, size.height);
    self.previewShadow.frame = bounds;
    self.previewMaterial.frame = bounds;
    self.previewIcon.frame = self.previewMaterial.bounds;
    FMApplyButtonVisuals(self.previewContainer,
                         self.previewShadow,
                         self.previewMaterial,
                         self.previewIcon,
                         style,
                         scale,
                         size,
                         FMAppearancePref(),
                         FMOrbRightSidePref(),
                         FMOrbOpacityPref(),
                         self.previewLiquidGlass);
}

- (void)notifyChange {
    [self updatePreview];
    if (self.onChange) self.onChange();
}

- (void)doneTapped {
    if (self.onDone) self.onDone();
}

- (void)styleChanged:(UISegmentedControl *)sender {
    FMOrbStyle style = (sender.selectedSegmentIndex == 1) ? FMOrbStyleCircle : FMOrbStyleCapsule;
    FMSetNumberPref(@"orbHandleStyle", @(style));
    CGFloat margin = FMEffectiveEdgeMargin(style);
    self.edgeMarginSlider.value = (float)margin;
    self.edgeMarginLabel.text = [NSString stringWithFormat:@"%d", (int)lround(margin)];
    [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:1] withRowAnimation:UITableViewRowAnimationNone];
    [self notifyChange];
}

- (void)appearanceChanged:(UISegmentedControl *)sender {
    FMSetNumberPref(@"appearanceMode", @(sender.selectedSegmentIndex));
    [self notifyChange];
}

- (void)capsuleWidthChanged:(UISlider *)sender {
    CGFloat rounded = roundf(sender.value);
    sender.value = (float)rounded;
    self.capsuleWidthLabel.text = [NSString stringWithFormat:@"%d", (int)lround(rounded)];
    FMSetNumberPref(@"orbCapsuleWidth", @(rounded));
    [self notifyChange];
}

- (void)capsuleHeightChanged:(UISlider *)sender {
    CGFloat rounded = roundf(sender.value);
    sender.value = (float)rounded;
    self.capsuleHeightLabel.text = [NSString stringWithFormat:@"%d", (int)lround(rounded)];
    FMSetNumberPref(@"orbCapsuleHeight", @(rounded));
    [self notifyChange];
}

- (void)scaleChanged:(UISlider *)sender {
    self.scaleValueLabel.text = [NSString stringWithFormat:@"%.2fx", sender.value];
    FMSetNumberPref(@"orbScale", @(sender.value));
    [self notifyChange];
}

- (void)edgeMarginChanged:(UISlider *)sender {
    CGFloat rounded = roundf(sender.value);
    sender.value = (float)rounded;
    self.edgeMarginLabel.text = [NSString stringWithFormat:@"%d", (int)lround(rounded)];
    FMSetNumberPref(@"orbEdgeMargin", @(rounded));
    [self notifyChange];
}

- (void)opacityChanged:(UISlider *)sender {
    self.opacityValueLabel.text = [NSString stringWithFormat:@"%d%%", (int)lroundf(sender.value * 100.0f)];
    FMSetNumberPref(@"orbOpacity", @(sender.value));
    [self notifyChange];
}

- (void)idleOpacityChanged:(UISlider *)sender {
    self.idleOpacityLabel.text = [NSString stringWithFormat:@"%d%%", (int)lroundf(sender.value * 100.0f)];
    FMSetNumberPref(@"orbIdleOpacity", @(sender.value));
    [self notifyChange];
}

- (void)showInHostChanged:(UISwitch *)sender {
    [FMPrefs() setObject:@(sender.isOn) forKey:FMPrefKey(@"showInHostUI")];
    [FMPrefs() synchronize];
    if (self.onChange) self.onChange();
}

- (void)appVisibilityChanged:(UISwitch *)sender {
    NSString *identity = sender.accessibilityIdentifier;
    if (!identity.length) return;
    if (sender.isOn) [self.hiddenGuestIdentities removeObject:identity];
    else [self.hiddenGuestIdentities addObject:identity];
    NSArray *saved = [[self.hiddenGuestIdentities allObjects] sortedArrayUsingSelector:@selector(compare:)];
    [FMPrefs() setObject:saved forKey:FMPrefKey(@"hiddenGuestApps")];
    [FMPrefs() synchronize];
    if (self.onChange) self.onChange();
}

- (void)restoreDefaults {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"恢复默认设置？"
        message:@"将恢复悬浮按钮外观、尺寸、位置和 App 显示范围。"
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"恢复默认" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        (void)action;
        FMStyleSettingsViewController *strongSelf = weakSelf;
        if (!strongSelf) return;
        for (NSString *key in [[FMPrefs() dictionaryRepresentation] allKeys]) {
            if ([key hasPrefix:@"LCFloatingMenu."] || [key hasPrefix:@"LCOrbit.module.FloatingMenu."]) {
                [FMPrefs() removeObjectForKey:key];
            }
        }
        [FMPrefs() synchronize];
        strongSelf.styleControl.selectedSegmentIndex = 0;
        strongSelf.appearanceControl.selectedSegmentIndex = FMAppearanceSystem;
        strongSelf.capsuleWidthSlider.value = 22.0f;
        strongSelf.capsuleWidthLabel.text = @"22";
        strongSelf.capsuleHeightSlider.value = 66.0f;
        strongSelf.capsuleHeightLabel.text = @"66";
        strongSelf.scaleSlider.value = 1.0f;
        strongSelf.scaleValueLabel.text = @"1.00x";
        strongSelf.edgeMarginSlider.value = 5.0f;
        strongSelf.edgeMarginLabel.text = @"5";
        strongSelf.opacitySlider.value = 0.78f;
        strongSelf.opacityValueLabel.text = @"78%";
        strongSelf.idleOpacitySlider.value = 0.35f;
        strongSelf.idleOpacityLabel.text = @"35%";
        strongSelf.showInHostSwitch.on = NO;
        strongSelf.hiddenGuestIdentities = [NSMutableSet set];
        [strongSelf.tableView reloadData];
        [strongSelf notifyChange];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    (void)tableView;
    return 3;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView;
    if (section == 0) return 3;
    if (section == 1) return FMOrbStylePref() == FMOrbStyleCapsule ? 5 : 4;
    return self.guestApps.count + 2;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    (void)tableView;
    if (section == 0) return @"外观样式";
    if (section == 1) return @"尺寸与透明度";
    return @"在哪些 App 显示";
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    (void)tableView;
    if (section == 1) return @"仅在已打开且启用本插件的 Guest App 中显示。";
    if (section == 2) return @"LC 主界面开关默认关闭；下方可独立选择哪些 Guest App 显示。";
    return nil;
}

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0 && indexPath.row == 0) {
        return 132.0;
    }
    return UITableViewAutomaticDimension;
}

- (UITableViewCell *)makeSliderCellWithTitle:(NSString *)titleText valueLabel:(UILabel *)valLabel slider:(UISlider *)slider {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;

    UILabel *title = [UILabel new];
    title.font = [UIFont systemFontOfSize:15 weight:UIFontWeightRegular];
    title.text = titleText;

    UIStackView *header = [[UIStackView alloc] initWithArrangedSubviews:@[title, valLabel]];
    header.axis = UILayoutConstraintAxisHorizontal;
    header.distribution = UIStackViewDistributionEqualSpacing;

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[header, slider]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 8;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [cell.contentView addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:12],
        [stack.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-12],
        [stack.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
        [stack.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
    ]];
    return cell;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView;
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;

    if (indexPath.section == 2) {
        if (indexPath.row == 0) {
            cell.textLabel.text = @"在 LC 主界面显示";
            cell.detailTextLabel.text = @"默认关闭";
            cell.accessoryView = self.showInHostSwitch;
            return cell;
        }
        if (indexPath.row == self.guestApps.count + 1) {
            cell.textLabel.text = @"恢复默认设置";
            cell.textLabel.textAlignment = NSTextAlignmentCenter;
            cell.textLabel.textColor = UIColor.systemRedColor;
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            return cell;
        }
        NSDictionary *app = self.guestApps[indexPath.row - 1];
        cell.textLabel.text = app[@"title"] ?: app[@"path"];
        cell.detailTextLabel.text = app[@"bundle"];
        UISwitch *toggle = [UISwitch new];
        toggle.accessibilityIdentifier = app[@"identity"];
        toggle.on = ![self.hiddenGuestIdentities containsObject:app[@"identity"]];
        [toggle addTarget:self action:@selector(appVisibilityChanged:) forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = toggle;
        return cell;
    }

    if (indexPath.section == 0) {
        if (indexPath.row == 0) {
            cell.backgroundColor = UIColor.clearColor;
            cell.contentView.backgroundColor = UIColor.clearColor;
            [self.previewContainer removeFromSuperview];
            [cell.contentView addSubview:self.previewContainer];
            [NSLayoutConstraint activateConstraints:@[
                [self.previewContainer.centerXAnchor constraintEqualToAnchor:cell.contentView.centerXAnchor],
                [self.previewContainer.centerYAnchor constraintEqualToAnchor:cell.contentView.centerYAnchor],
            ]];
            [self updatePreview];
            return cell;
        }
        UILabel *title = [UILabel new];
        title.font = [UIFont systemFontOfSize:15 weight:UIFontWeightRegular];
        title.text = indexPath.row == 1 ? @"形状样式" : @"主题配色";
        UISegmentedControl *seg = indexPath.row == 1 ? self.styleControl : self.appearanceControl;

        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[title, seg]];
        stack.axis = UILayoutConstraintAxisVertical;
        stack.spacing = 10;
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [cell.contentView addSubview:stack];
        [NSLayoutConstraint activateConstraints:@[
            [stack.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:12],
            [stack.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-12],
            [stack.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
            [stack.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
        ]];
        return cell;
    }

    if (FMOrbStylePref() == FMOrbStyleCapsule) {
        if (indexPath.row == 0) return [self makeSliderCellWithTitle:@"胶囊宽度" valueLabel:self.capsuleWidthLabel slider:self.capsuleWidthSlider];
        if (indexPath.row == 1) return [self makeSliderCellWithTitle:@"胶囊高度" valueLabel:self.capsuleHeightLabel slider:self.capsuleHeightSlider];
        if (indexPath.row == 2) return [self makeSliderCellWithTitle:@"贴边距离" valueLabel:self.edgeMarginLabel slider:self.edgeMarginSlider];
        if (indexPath.row == 3) return [self makeSliderCellWithTitle:@"透明度" valueLabel:self.opacityValueLabel slider:self.opacitySlider];
        return [self makeSliderCellWithTitle:@"闲置透明度" valueLabel:self.idleOpacityLabel slider:self.idleOpacitySlider];
    }

    if (indexPath.row == 0) return [self makeSliderCellWithTitle:@"按钮大小" valueLabel:self.scaleValueLabel slider:self.scaleSlider];
    if (indexPath.row == 1) return [self makeSliderCellWithTitle:@"贴边距离" valueLabel:self.edgeMarginLabel slider:self.edgeMarginSlider];
    if (indexPath.row == 2) return [self makeSliderCellWithTitle:@"透明度" valueLabel:self.opacityValueLabel slider:self.opacitySlider];
    return [self makeSliderCellWithTitle:@"闲置透明度" valueLabel:self.idleOpacityLabel slider:self.idleOpacitySlider];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 2 && indexPath.row == self.guestApps.count + 1) {
        [self restoreDefaults];
    }
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
}

@end

#pragma mark - Manager Implementation

@implementation FMReturnManager

+ (instancetype)shared {
    static FMReturnManager *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [FMReturnManager new];
    });
    return instance;
}

- (void)installIfPossible {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self installIfPossible]; });
        return;
    }
    if (!self.orbitContext) return;

    UIWindowScene *scene = [LCOrbitHost activeScene];
    if (!scene) return;

    UIView *container = [self.orbitContext.overlays mountModule:@"FloatingMenu" inScene:scene];
    if (!container) return;

    self.window = self.orbitContext.overlays.window;
    if (!self.hostView || self.hostView.superview != container) {
        [self.hostView removeFromSuperview];
        FMOverlayHostView *host = [[FMOverlayHostView alloc] initWithFrame:container.bounds];
        host.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        host.backgroundColor = UIColor.clearColor;
        __weak typeof(self) weakSelf = self;
        host.onLayout = ^{
            if (!weakSelf.isDragging) [weakSelf layoutOrbAnimated:NO];
        };
        [container addSubview:host];
        self.hostView = host;
        self.orbView = nil;
    }

    [self ensureOrbView];
    [self refreshUI];
}

- (void)ensureOrbView {
    if (self.orbView && self.orbView.superview == self.hostView) return;

    FMOrbButtonView *orb = [FMOrbButtonView new];
    orb.backgroundColor = UIColor.clearColor;
    orb.userInteractionEnabled = YES;

    // Soft shadow lives on its own view so the material can clip.
    UIView *shadow = FMCreateShadowView();
    [orb addSubview:shadow];

    BOOL liquidGlass = NO;
    UIVisualEffectView *blur = FMCreateMaterialView(&liquidGlass);
    [orb addSubview:blur];

    UIImageView *icon = [UIImageView new];
    icon.contentMode = UIViewContentModeCenter;
    icon.userInteractionEnabled = NO;
    [blur.contentView addSubview:icon];

    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleTap:)];
    UILongPressGestureRecognizer *hold = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleLongPress:)];
    hold.minimumPressDuration = 0.55;
    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)];
    [tap requireGestureRecognizerToFail:pan];
    [tap requireGestureRecognizerToFail:hold];
    [orb addGestureRecognizer:tap];
    [orb addGestureRecognizer:hold];
    [orb addGestureRecognizer:pan];

    [self.hostView addSubview:orb];
    self.orbView = orb;
    self.shadowView = shadow;
    self.blurView = blur;
    self.iconView = icon;
    self.usesLiquidGlass = liquidGlass;
}

- (BOOL)shouldShowOrb {
    if ([LCOrbitHost isHostUI]) {
        return [[FMPrefs() objectForKey:FMPrefKey(@"showInHostUI")] boolValue] &&
            [LCOrbitMultitask shouldShowFloatingMenu];
    }
    if (![LCOrbitHost guestInfo]) return NO;
    NSSet *hidden = FMHiddenGuestAppIdentities();
    for (NSDictionary *app in [LCOrbitGuestService installedApps]) {
        if ([LCOrbitGuestService isCurrentGuest:app]) {
            return ![hidden containsObject:app[@"identity"]];
        }
    }
    return NO;
}

- (void)refreshUI {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self refreshUI]; });
        return;
    }
    if (!self.orbitContext || !self.hostView) return;

    BOOL visible = [self shouldShowOrb];
    [self.orbitContext.overlays setModule:@"FloatingMenu" visible:visible];
    [self.orbitContext.overlays updateFrame];
    self.orbView.hidden = !visible;
    if (!visible) {
        [self.idleTimer invalidate];
        self.idleTimer = nil;
        return;
    }

    [self applyOrbAppearance];
    if (!self.isDragging) {
        [self layoutOrbAnimated:NO];
    }
    if (!self.idleTimer) [self scheduleIdle];
}

- (CGSize)currentOrbSize {
    return FMOrbSizeForStyle(FMOrbStylePref(), FMOrbScale(), FMCapsuleWidthPref(), FMCapsuleHeightPref());
}

- (void)applyOrbAppearance {
    if (!self.orbView) return;

    FMOrbStyle style = FMOrbStylePref();
    CGFloat scale = FMOrbScale();
    FMAppearanceMode mode = FMAppearancePref();
    BOOL rightSide = FMOrbRightSidePref();
    CGFloat activeAlpha = FMOrbOpacityPref();
    CGFloat idleAlpha = MIN(activeAlpha, FMOrbIdleOpacityPref());
    CGFloat alpha = self.idle ? idleAlpha : activeAlpha;
    CGSize sz = FMOrbSizeForStyle(style, scale, FMCapsuleWidthPref(), FMCapsuleHeightPref());

    ((FMOrbButtonView *)self.orbView).docksLeft = !rightSide;
    FMApplyButtonVisuals(self.orbView,
                         self.shadowView,
                         self.blurView,
                         self.iconView,
                         style,
                         scale,
                         sz,
                         mode,
                         rightSide,
                         alpha,
                         self.usesLiquidGlass);
}

- (void)layoutOrbAnimated:(BOOL)animated {
    if (!self.orbView || !self.hostView) return;
    CGRect bounds = self.hostView.bounds;
    if (bounds.size.width <= 0 || bounds.size.height <= 0) return;

    FMOrbStyle style = FMOrbStylePref();
    CGSize sz = [self currentOrbSize];
    BOOL rightSide = FMOrbRightSidePref();
    UIEdgeInsets safe = self.hostView.safeAreaInsets;

    CGFloat margin = FMEffectiveEdgeMargin(style);
    CGFloat x = rightSide ? (bounds.size.width - sz.width - margin) : margin;

    CGFloat minY = safe.top + 12.0;
    CGFloat maxY = MAX(minY, bounds.size.height - safe.bottom - sz.height - 12.0);
    CGFloat y = FMClamp(bounds.size.height * FMOrbYRatioPref() - sz.height * 0.5, minY, maxY);

    CGRect target = CGRectMake(x, y, sz.width, sz.height);
    void (^applyFrame)(void) = ^{
        self.orbView.frame = target;
        self.shadowView.frame = self.orbView.bounds;
        self.blurView.frame = self.orbView.bounds;
        self.iconView.frame = self.blurView.bounds;
    };

    if (animated) {
        [UIView animateWithDuration:0.3
                              delay:0
             usingSpringWithDamping:0.82
              initialSpringVelocity:0.3
                            options:UIViewAnimationOptionAllowUserInteraction
                         animations:applyFrame
                         completion:nil];
    } else {
        applyFrame();
    }
}

#pragma mark - Idle Fade

- (void)scheduleIdle {
    [self.idleTimer invalidate];
    __weak typeof(self) weakSelf = self;
    self.idleTimer = [NSTimer scheduledTimerWithTimeInterval:3.0
                                                     repeats:NO
                                                       block:^(NSTimer *timer) {
        (void)timer;
        [weakSelf enterIdle];
    }];
}

- (void)enterIdle {
    self.idleTimer = nil;
    if (self.isDragging || self.settingsWindow) {
        [self scheduleIdle];
        return;
    }
    self.idle = YES;
    [UIView animateWithDuration:0.4 animations:^{ [self applyOrbAppearance]; }];
}

- (void)wakeFromIdle {
    [self.idleTimer invalidate];
    self.idleTimer = nil;
    if (self.idle) {
        self.idle = NO;
        [UIView animateWithDuration:0.2 animations:^{ [self applyOrbAppearance]; }];
    }
}

#pragma mark - Gestures (Drag + Tap to Return Only)

- (void)handlePan:(UIPanGestureRecognizer *)pan {
    if (!self.orbView || !self.hostView) return;
    CGRect bounds = self.hostView.bounds;
    if (bounds.size.width <= 0 || bounds.size.height <= 0) return;

    if (pan.state == UIGestureRecognizerStateBegan) {
        self.isDragging = YES;
        [(FMOrbButtonView *)self.orbView setPressed:NO];
        [self wakeFromIdle];
    } else if (pan.state == UIGestureRecognizerStateChanged) {
        CGPoint delta = [pan translationInView:self.hostView];
        [pan setTranslation:CGPointZero inView:self.hostView];
        CGPoint c = self.orbView.center;
        CGFloat halfW = self.orbView.bounds.size.width * 0.5;
        CGFloat halfH = self.orbView.bounds.size.height * 0.5;
        UIEdgeInsets safe = self.hostView.safeAreaInsets;
        c.x = FMClamp(c.x + delta.x, halfW, bounds.size.width - halfW);
        c.y = FMClamp(c.y + delta.y, safe.top + halfH, bounds.size.height - safe.bottom - halfH);
        self.orbView.center = c;
    } else if (pan.state == UIGestureRecognizerStateEnded || pan.state == UIGestureRecognizerStateCancelled) {
        self.isDragging = NO;
        BOOL rightSide = self.orbView.center.x >= bounds.size.width * 0.5;
        CGFloat ratio = FMClamp(self.orbView.center.y / bounds.size.height, 0.08, 0.92);
        FMSetNumberPref(@"orbRightSide", @(rightSide));
        FMSetNumberPref(@"orbYRatio", @(ratio));
        [self applyOrbAppearance];
        [self layoutOrbAnimated:YES];
        [self scheduleIdle];
    }
}

- (void)handleLongPress:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateBegan) return;
    [(FMOrbButtonView *)self.orbView setPressed:NO];
    [self wakeFromIdle];
    [self openSettingsInScene:self.window.windowScene ?: [LCOrbitHost activeScene]];
}

- (void)handleTap:(UITapGestureRecognizer *)tap {
    if (tap.state != UIGestureRecognizerStateEnded) return;
    [self wakeFromIdle];
    [self returnToLiveContainer];
    [self scheduleIdle];
}

- (void)returnToLiveContainer {
    // Multitask / Host UI mode: natively return to LiveContainer home without touching PiP or audio.
    if ([LCOrbitHost isHostUI]) {
        [LCOrbitMultitask showHome];
        return;
    }

    NSError *error = nil;
    if (![LCOrbitGuestService launchGuestPath:@"ui" uuid:nil error:&error]) {
        NSLog(@"[LCFloatingMenu] Return to LiveContainer failed: %@", error.localizedDescription);
    }
}

#pragma mark - Settings Window (Invoked from LC Host Settings)

- (void)openSettingsInScene:(UIWindowScene *)scene {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self openSettingsInScene:scene]; });
        return;
    }
    if (!scene) scene = [LCOrbitHost activeScene];
    if (!scene || self.settingsWindow) return;

    [self wakeFromIdle];

    for (UIWindow *candidate in scene.windows) {
        if (candidate.isKeyWindow && candidate != self.window) {
            self.previousKeyWindow = candidate;
            break;
        }
    }

    FMStyleSettingsViewController *vc = [FMStyleSettingsViewController new];
    __weak typeof(self) weakSelf = self;
    vc.onDone = ^{ [weakSelf closeSettings]; };
    vc.onChange = ^{
        [weakSelf wakeFromIdle];
        [weakSelf applyOrbAppearance];
        [weakSelf layoutOrbAnimated:NO];
        [weakSelf refreshUI];
    };

    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    UIWindow *win = [[UIWindow alloc] initWithWindowScene:scene];
    win.frame = scene.coordinateSpace.bounds;
    win.windowLevel = UIWindowLevelNormal + 70;
    win.rootViewController = nav;
    self.settingsWindow = win;
    [win makeKeyAndVisible];
}

- (void)closeSettings {
    UIWindow *old = self.settingsWindow;
    self.settingsWindow = nil;
    old.hidden = YES;
    old.rootViewController = nil;

    UIWindow *prior = self.previousKeyWindow;
    self.previousKeyWindow = nil;
    if (prior && prior != old && !prior.hidden) {
        [prior makeKeyWindow];
    }
    [self refreshUI];
    [self scheduleIdle];
}

- (void)detachFromScene {
    [self.idleTimer invalidate];
    self.idleTimer = nil;
    self.idle = NO;
    [self closeSettings];
    [self.hostView removeFromSuperview];
    self.hostView = nil;
    self.orbView = nil;
    self.shadowView = nil;
    self.blurView = nil;
    self.iconView = nil;
    self.window = nil;
    [self.orbitContext.overlays unmountModule:@"FloatingMenu"];
}

@end

#pragma mark - LCOrbit Module Registration

@interface LCFloatingMenuModule : NSObject <LCOrbitModule>
@property (nonatomic, strong) id configurationObserver;
@end

@implementation LCFloatingMenuModule

- (NSString *)moduleIdentifier {
    return @"FloatingMenu";
}

- (void)orbitDidStartWithContext:(LCOrbitContext *)context {
    FMReturnManager *manager = [FMReturnManager shared];
    manager.orbitContext = context;

    if ([LCOrbitHost isHostUI]) {
        if ([LCOrbitMultitask isEnabled]) {
            NSError *error = nil;
            if (![LCOrbitMultitask setEnabled:YES error:&error]) {
                [LCOrbitMultitask setEnabled:NO error:nil];
            }
        }
        __weak FMReturnManager *weakManager = manager;
        self.configurationObserver = [NSNotificationCenter.defaultCenter
            addObserverForName:LCOrbitMultitaskConfigurationChangedNotification
                        object:nil
                         queue:NSOperationQueue.mainQueue
                    usingBlock:^(NSNotification *note) {
                        (void)note;
                        [weakManager refreshUI];
                    }];
    }

    [manager installIfPossible];
}

- (void)orbitDidReceiveLifecycleEvent:(NSString *)event scene:(UIWindowScene *)scene {
    FMReturnManager *manager = [FMReturnManager shared];
    if ([event isEqualToString:UISceneDidDisconnectNotification]) {
        if (scene && (scene == manager.window.windowScene || scene == manager.settingsWindow.windowScene)) {
            [manager detachFromScene];
        }
        return;
    }
    if ([event isEqualToString:UIApplicationDidReceiveMemoryWarningNotification] ||
        [event isEqualToString:UIApplicationDidEnterBackgroundNotification] ||
        [event isEqualToString:UIApplicationWillResignActiveNotification] ||
        [event isEqualToString:UISceneWillDeactivateNotification]) {
        return;
    }
    if ([LCOrbitHost isHostUI] &&
        ([event isEqualToString:UIApplicationDidBecomeActiveNotification] ||
         [event isEqualToString:@"orbit.retry"])) {
        [LCOrbitStorage reloadWithError:nil];
        if ([LCOrbitMultitask isEnabled]) {
            [LCOrbitMultitask installHooksWithError:nil];
        }
        [LCOrbitMultitask refreshPresentation];
        [manager refreshUI];
    }
    [manager installIfPossible];
}

- (void)orbitWillStop {
    if (self.configurationObserver) {
        [NSNotificationCenter.defaultCenter removeObserver:self.configurationObserver];
        self.configurationObserver = nil;
    }
    if ([LCOrbitHost isHostUI]) {
        [LCOrbitMultitask refreshPresentation];
        [LCOrbitMultitask forgetWindow:nil];
    }
    FMReturnManager *manager = [FMReturnManager shared];
    [manager detachFromScene];
    manager.orbitContext = nil;
}

@end

void LCFloatingMenuRegisterWithOrbit(LCOrbitCore *core) {
    [core registerModule:[LCFloatingMenuModule new]];
    [LCOrbitHostSettings installWithOpenSettings:^(UIWindowScene *scene) {
        [[FMReturnManager shared] openSettingsInScene:scene];
    }];
}
