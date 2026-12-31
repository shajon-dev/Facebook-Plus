// Settings UI.
//
// A top-level menu of categories (each a row with a monochrome glyph, a title
// and a short summary) plus two info cards (app versions, developer / links).
// Tapping a category pushes a page holding only that category's switches: the
// iOS Settings pattern, short per screen rather than one long mixed list.
//
// The whole panel uses a fixed dark palette (FBPPanelColor / FBPCardColor),
// pinned regardless of the host app's OLED / dark / light setting.

#import "FBPSettingsController.h"
#import "FBPNotifyDiagnostics.h"
#import "FBPPrefs.h"
#import "FBPResources.h"
#import "FBPAlert.h"
#import "FBPSheet.h"
#import "FBPToast.h"
#import "FBPAppIconController.h"
#import "FBPContributorsController.h"
#import "FBPTabOrder.h"
#import "FBPTabOrderController.h"
#import "FBPDownloadManagerController.h"
#import "FBPDownloadStore.h"
#import "FBPFontController.h"
#import "FBPLanguageController.h"
#import "FBPWelcomeController.h"
#import "FBPUpdateChecker.h"
#import "FBPSearchBar.h"
#import "FBPCacheCleaner.h"
#import "FBPTrace.h"

#import <objc/runtime.h>
#import <Security/Security.h>
#import <Photos/Photos.h>

// The tweak's version is injected from the control file at build time
// (-DFBP_VERSION in the Makefile), so it is never hardcoded here.
#ifndef FBP_VERSION
#define FBP_VERSION @"?"
#endif

#pragma mark - Row / section model keys

static NSString *const kRowType    = @"type";
static NSString *const kRowKey     = @"key";     // pref key, action id, or link URL
static NSString *const kRowTitle   = @"title";
static NSString *const kRowDesc    = @"desc";
static NSString *const kRowIcon    = @"icon";
static NSString *const kRowValue   = @"value";   // trailing value text (info / action)
static NSString *const kRowLink    = @"link";    // tappable URL (info rows)
static NSString *const kRowDanger  = @"danger";
static NSString *const kRowCategory = @"category"; // detail sections for a menu row
static NSString *const kRowIconTint = @"iconTint";  // overrides the shared icon colour
static NSString *const kRowGlyph    = @"glyph";     // replaces the push chevron
static NSString *const kRowConfirm  = @"confirmOnEnable"; // {title,message,confirm} alert shown before a switch turns on
// Set on a row whose own switch is off upstream: it is drawn in a muted colour
// and stops responding to touch entirely, rather than offering a choice that
// changes nothing. See FBPPlusModeRow and FBPRowGatesOtherRows.
static NSString *const kRowDisabled = @"disabled";
static NSString *const kRowOwner    = @"owner";    // category a search result came from

// Defined with the row builders below, used by the switch handler above them.
static BOOL FBPRowGatesOtherRows(NSString *key);

// Associated-object key for a switch's confirm-on-enable payload. Its address is
// the key; the stored value is the kRowConfirm dictionary.
static const void *kFBPSwitchConfirmKey = &kFBPSwitchConfirmKey;
static const void *kFBPSliderValueLabelKey = &kFBPSliderValueLabelKey;

static NSString *const kTypeSwitch   = @"switch";
static NSString *const kTypeAction   = @"action";
static NSString *const kTypeInfo     = @"info";
static NSString *const kTypeCategory = @"catnav";
static NSString *const kTypeButton   = @"button";  // title with a trailing pill button
static NSString *const kTypeSlider   = @"slider";  // title + percentage badge + inline UISlider

static NSString *const kSecRows   = @"rows";
static NSString *const kSecFooter = @"footer";

static NSString *const kActionClearCache  = @"clearCache";
static NSString *const kActionCacheSchedule = @"cacheSchedule";
static NSString *const kActionAppIcon     = @"appIcon";
static NSString *const kActionTabOrder    = @"tabOrder";
static NSString *const kActionStartupTab  = @"startupTab";
static NSString *const kActionFonts       = @"fonts";
static NSString *const kActionWelcome     = @"welcome";
static NSString *const kActionReset       = @"reset";
static NSString *const kActionSuspend     = @"suspend";
static NSString *const kActionContributors = @"contributors";
static NSString *const kActionLanguage    = @"language";
static NSString *const kActionCheckUpdate = @"checkUpdate";
static NSString *const kActionDownloads   = @"downloads";
static NSString *const kActionLogExport  = @"logExport";
static NSString *const kActionNotifyExport = @"notifyExport";
static NSString *const kActionNotifyTest   = @"notifyTest";
static NSString *const kActionLogClear   = @"logClear";
static NSString *const kActionPlusMode   = @"plusMode";
static NSString *const kActionWordmarkText = @"wordmarkText";

static NSString *const kCellIdentifier = @"fbp.settings.row";
static NSString *const kTelegramURL    = @"https://t.me/ReFacebookPlus";

// The row follows contentView's own layout margins, the guide system cells lay
// out against, so it tracks whatever inset UIKit draws the card with. This is
// the hard floor for when those margins come back at zero.
static const CGFloat kContentFloor = 12.0;

#pragma mark - Icon loading

/// Monochrome bundled glyph by default; a few assets are solid brand / app logos
/// and are rendered in their own colours instead of flattened to white.
static UIImage *FBPSettingsIcon(NSString *name) {
    static NSSet *original;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ original = [NSSet setWithArray:@[@"facebook", @"logo", @"telegram"]]; });

    if ([original containsObject:name]) {
        UIImage *img = [UIImage imageNamed:name
                                  inBundle:NSBundle.fbp_resourceBundle
             compatibleWithTraitCollection:nil];
        return [img imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
    }
    UIImage *img = [UIImage fbp_imageNamed:name];
    if (!img) img = [UIImage fbp_symbolNamed:name size:20 weight:UIImageSymbolWeightRegular];
    return img;
}

#pragma mark - Cell

@interface FBPSettingsCell : UITableViewCell
@property (nonatomic, strong) UIView *iconTile;
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *descLabel;
@property (nonatomic, strong) UIStackView *labelStack;
@property (nonatomic, strong) UIView *accessoryContainer;
@property (nonatomic, strong) UISlider *slider;
@property (nonatomic, strong) NSLayoutConstraint *iconCenterYConstraint;
@property (nonatomic, strong) NSLayoutConstraint *iconTopSliderConstraint;
@property (nonatomic, strong) NSLayoutConstraint *labelCenterYConstraint;
@property (nonatomic, strong) NSLayoutConstraint *labelTopSliderConstraint;
@property (nonatomic, strong) NSLayoutConstraint *labelBottomRegularConstraint;
@property (nonatomic, strong) NSLayoutConstraint *accessoryCenterYRegularConstraint;
@property (nonatomic, strong) NSLayoutConstraint *accessoryCenterYSliderConstraint;
@property (nonatomic, strong) NSLayoutConstraint *sliderTopConstraint;
@property (nonatomic, strong) NSLayoutConstraint *sliderBottomConstraint;
- (void)setSliderMode:(BOOL)sliderMode;
@end

@implementation FBPSettingsCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style
              reuseIdentifier:(NSString *)reuseIdentifier {
    if ((self = [super initWithStyle:style reuseIdentifier:reuseIdentifier])) {
        self.backgroundColor = FBPCardColor();
        self.clipsToBounds = YES;
        self.contentView.clipsToBounds = NO;

        UIView *selected = [[UIView alloc] init];
        selected.backgroundColor = [UIColor colorWithWhite:1 alpha:0.06];
        self.selectedBackgroundView = selected;

        // Invisible slot that keeps the glyph aligned and the label indent
        // consistent; the glyph is monochrome, with no coloured tile.
        _iconTile = [[UIView alloc] init];
        _iconTile.backgroundColor = UIColor.clearColor;
        _iconTile.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_iconTile];

        _iconView = [[UIImageView alloc] init];
        _iconView.contentMode = UIViewContentModeScaleAspectFit;
        _iconView.tintColor = FBPIconColor();
        _iconView.translatesAutoresizingMaskIntoConstraints = NO;
        [_iconTile addSubview:_iconView];

        _titleLabel = [[UILabel alloc] init];
        _titleLabel.font = FBPFont(16, UIFontWeightRegular);
        _titleLabel.textColor = UIColor.labelColor;
        _titleLabel.numberOfLines = 0;
        _titleLabel.lineBreakMode = NSLineBreakByWordWrapping;
        _titleLabel.allowsDefaultTighteningForTruncation = YES;
        [_titleLabel setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                                     forAxis:UILayoutConstraintAxisHorizontal];
        [_titleLabel setContentHuggingPriority:UILayoutPriorityDefaultLow
                                       forAxis:UILayoutConstraintAxisHorizontal];

        _descLabel = [[UILabel alloc] init];
        _descLabel.font = FBPFont(12, UIFontWeightRegular);
        _descLabel.textColor = UIColor.secondaryLabelColor;
        _descLabel.numberOfLines = 0;
        _descLabel.lineBreakMode = NSLineBreakByWordWrapping;
        [_descLabel setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                                    forAxis:UILayoutConstraintAxisHorizontal];
        [_descLabel setContentHuggingPriority:UILayoutPriorityDefaultLow
                                      forAxis:UILayoutConstraintAxisHorizontal];

        _labelStack = [[UIStackView alloc] initWithArrangedSubviews:@[_titleLabel, _descLabel]];
        _labelStack.axis = UILayoutConstraintAxisVertical;
        // Fill, not Leading: a vertical stack aligned to its leading edge gives
        // each label its intrinsic width, which for a one-line-wide string is
        // the whole string and no wrap at all. Filling hands both labels the
        // stack's width, which is the width they must wrap inside. They still
        // read left-aligned, since that is a label's natural alignment.
        _labelStack.alignment = UIStackViewAlignmentFill;
        _labelStack.spacing = 1.5;
        _labelStack.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_labelStack];

        _accessoryContainer = [[UIView alloc] init];
        _accessoryContainer.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_accessoryContainer];

        _slider = [[UISlider alloc] init];
        _slider.translatesAutoresizingMaskIntoConstraints = NO;
        _slider.hidden = YES;
        [self.contentView addSubview:_slider];

        [_labelStack setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                                     forAxis:UILayoutConstraintAxisHorizontal];
        [_accessoryContainer setContentHuggingPriority:UILayoutPriorityRequired
                                               forAxis:UILayoutConstraintAxisHorizontal];
        [_accessoryContainer setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                             forAxis:UILayoutConstraintAxisHorizontal];

        _iconCenterYConstraint = [_iconTile.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor];
        _iconTopSliderConstraint = [_iconTile.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:12];

        _labelCenterYConstraint = [_labelStack.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor];
        _labelCenterYConstraint.priority = UILayoutPriorityDefaultHigh;
        _labelTopSliderConstraint = [_labelStack.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:11];
        _labelBottomRegularConstraint = [self.contentView.bottomAnchor constraintGreaterThanOrEqualToAnchor:_labelStack.bottomAnchor constant:9];

        _accessoryCenterYRegularConstraint = [_accessoryContainer.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor];
        _accessoryCenterYSliderConstraint = [_accessoryContainer.centerYAnchor constraintEqualToAnchor:_titleLabel.centerYAnchor];

        _sliderTopConstraint = [_slider.topAnchor constraintEqualToAnchor:_labelStack.bottomAnchor constant:8];
        _sliderBottomConstraint = [self.contentView.bottomAnchor constraintEqualToAnchor:_slider.bottomAnchor constant:12];
        _sliderBottomConstraint.priority = UILayoutPriorityDefaultHigh;

        NSLayoutConstraint *cvWidth = [self.contentView.widthAnchor constraintEqualToAnchor:self.widthAnchor];
        cvWidth.priority = UILayoutPriorityDefaultHigh;

        // Equal distances on both sides, from the same guide, so the icon and the
        // switch are always the same distance from the border as each other.
        // Breakable, so the floor below wins if the margins are ever zero.
        UILayoutGuide *margins = self.contentView.layoutMarginsGuide;
        NSLayoutConstraint *iconLeadingToMargin =
            [_iconTile.leadingAnchor constraintEqualToAnchor:margins.leadingAnchor];
        NSLayoutConstraint *accessoryTrailingToMargin =
            [_accessoryContainer.trailingAnchor constraintEqualToAnchor:margins.trailingAnchor];
        iconLeadingToMargin.priority = UILayoutPriorityDefaultHigh;
        accessoryTrailingToMargin.priority = UILayoutPriorityDefaultHigh;

        [NSLayoutConstraint activateConstraints:@[
            cvWidth,

            iconLeadingToMargin,
            [_iconTile.leadingAnchor constraintGreaterThanOrEqualToAnchor:self.leadingAnchor
                                                                constant:kContentFloor],
            _iconCenterYConstraint,
            [_iconTile.widthAnchor constraintEqualToConstant:29],
            [_iconTile.heightAnchor constraintEqualToConstant:29],

            [_iconView.centerXAnchor constraintEqualToAnchor:_iconTile.centerXAnchor],
            [_iconView.centerYAnchor constraintEqualToAnchor:_iconTile.centerYAnchor],
            [_iconView.widthAnchor constraintEqualToConstant:22],
            [_iconView.heightAnchor constraintEqualToConstant:22],

            [_labelStack.leadingAnchor constraintEqualToAnchor:_iconTile.trailingAnchor constant:12],
            _labelCenterYConstraint,
            [_labelStack.topAnchor constraintGreaterThanOrEqualToAnchor:self.contentView.topAnchor
                                                               constant:9],
            _labelBottomRegularConstraint,
            // Equal, not at-most. This is the constraint that decides where a
            // description wraps, and so how tall the row is. At-most left the
            // width undetermined, and the wrap had to be fed in by hand as
            // preferredMaxLayoutWidth from -layoutSubviews, after the table had
            // already asked how tall the cell wanted to be. Determined here,
            // the engine knows it while it measures.
            [_labelStack.trailingAnchor constraintEqualToAnchor:_accessoryContainer.leadingAnchor
                                                      constant:-10],

            accessoryTrailingToMargin,
            [_accessoryContainer.trailingAnchor constraintLessThanOrEqualToAnchor:self.trailingAnchor
                                                                        constant:-kContentFloor],
            _accessoryCenterYRegularConstraint,
            [_slider.leadingAnchor constraintEqualToAnchor:_labelStack.leadingAnchor],
            [_slider.trailingAnchor constraintEqualToAnchor:margins.trailingAnchor],
            [self.contentView.heightAnchor constraintGreaterThanOrEqualToConstant:52],
        ]];
    }
    return self;
}

- (void)setSliderMode:(BOOL)sliderMode {
    self.slider.hidden = !sliderMode;
    if (sliderMode) {
        self.iconCenterYConstraint.active = NO;
        self.labelCenterYConstraint.active = NO;
        self.labelBottomRegularConstraint.active = NO;
        self.accessoryCenterYRegularConstraint.active = NO;

        self.iconTopSliderConstraint.active = YES;
        self.labelTopSliderConstraint.active = YES;
        self.accessoryCenterYSliderConstraint.active = YES;
        self.sliderTopConstraint.active = YES;
        self.sliderBottomConstraint.active = YES;
    } else {
        self.iconTopSliderConstraint.active = NO;
        self.labelTopSliderConstraint.active = NO;
        self.accessoryCenterYSliderConstraint.active = NO;
        self.sliderTopConstraint.active = NO;
        self.sliderBottomConstraint.active = NO;

        self.iconCenterYConstraint.active = YES;
        self.labelCenterYConstraint.active = YES;
        self.labelBottomRegularConstraint.active = YES;
        self.accessoryCenterYRegularConstraint.active = YES;
    }
}

- (void)layoutSubviews {
    // No preferredMaxLayoutWidth here any more. It used to be worked out from
    // accessoryContainer.frame, and that frame was wrong exactly when it
    // mattered: zero on a cell being laid out for the first time, and on a
    // reused one the width of the *previous* row's accessory, which
    // prepareForReuse empties but cannot resize. A switch stood in at 51, the
    // width it had before iOS 26 widened it.
    //
    // So a long description was measured against one width and laid out
    // against another. It re-wrapped, the row came out a line short, and the
    // text under the title shifted. It showed on the first row of General,
    // "Keep Other Apps' Audio", which carries the longest description on the
    // page, and it moved again on every reloadData, a settings reset included,
    // because which recycled cell a row was handed decided which width it had
    // been measured by.
    //
    // The stack's trailing constraint says the width now, before the table
    // asks for a height, and the labels fill it.
    [super layoutSubviews];

    // The card is the cell's own background, so both gaps are measured against
    // the cell. The accessory's own subview is reported too: a switch can draw
    // itself wider than the box it was given.
    static NSInteger reported = 0;
    if (reported < 4 && self.window && self.bounds.size.width > 1) {
        reported++;
        CGRect icon = [self convertRect:self.iconTile.bounds fromView:self.iconTile];
        CGRect acc = [self convertRect:self.accessoryContainer.bounds
                              fromView:self.accessoryContainer];
        UIView *inner = self.accessoryContainer.subviews.firstObject;
        CGRect innerRect = inner ? [self convertRect:inner.bounds fromView:inner] : CGRectZero;
        UIEdgeInsets m = self.contentView.layoutMargins;
        UIEdgeInsets cm = self.layoutMargins;
        FBPDiag(@"settings",
                @"w=%.1f cv=%@ cvMargins=(%.1f,%.1f) cellMargins=(%.1f,%.1f) "
                @"icon=%@ acc=%@ inner=%@(%@) gapL=%.1f gapR=%.1f gapRInner=%.1f",
                self.bounds.size.width,
                NSStringFromCGRect(self.contentView.frame),
                m.left, m.right, cm.left, cm.right,
                NSStringFromCGRect(icon), NSStringFromCGRect(acc),
                NSStringFromCGRect(innerRect),
                inner ? NSStringFromClass(inner.class) : @"none",
                CGRectGetMinX(icon),
                self.bounds.size.width - CGRectGetMaxX(acc),
                inner ? self.bounds.size.width - CGRectGetMaxX(innerRect) : -1.0);
    }
}

- (void)prepareForReuse {
    [super prepareForReuse];
    [self setSliderMode:NO];
    [self.slider removeTarget:nil action:NULL forControlEvents:UIControlEventAllEvents];
    objc_setAssociatedObject(self.slider, @selector(tag), nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(self.slider, kFBPSliderValueLabelKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    for (UIView *subview in self.accessoryContainer.subviews) [subview removeFromSuperview];
    for (NSLayoutConstraint *c in self.accessoryContainer.constraints.copy) {
        [self.accessoryContainer removeConstraint:c];
    }
    self.titleLabel.text = nil;
    self.titleLabel.textColor = UIColor.labelColor;
    self.descLabel.text = nil;
    self.descLabel.hidden = YES;
    self.iconView.image = nil;
    self.iconView.tintColor = FBPIconColor();
    self.selectionStyle = UITableViewCellSelectionStyleNone;
}

@end

#pragma mark - Base table controller

@interface FBPTableController : UITableViewController
@end

// A footer that wraps. UIKit's own label sits three points under the card it
// explains, close enough to read as part of it, so this is the same text in a
// view of our own with room above it.
//
// The width matters more than it looks: an inset-grouped table insets its
// footer view again, beyond the table's own bounds, so a height worked out
// from the table width comes up short and the last line is cut off mid-word.
// The label is told its width here, where it is first known, and the table
// sizes the view from that.
static const CGFloat kFBPFooterInsetX = 32.0;
static const CGFloat kFBPFooterInsetTop = 16.0;
static const CGFloat kFBPFooterInsetBottom = 8.0;

@interface FBPFooterView : UIView
@property (nonatomic, strong) UILabel *label;
@end

@implementation FBPFooterView
- (void)layoutSubviews {
    self.label.preferredMaxLayoutWidth =
        CGRectGetWidth(self.bounds) - (kFBPFooterInsetX * 2);
    [super layoutSubviews];
}
@end

@implementation FBPTableController

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    // Pin a fixed dark appearance so the host app's theme can never shift it.
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.view.backgroundColor = FBPPanelColor();
    self.view.tintColor = FBPTintColor();

    // Turn off self-sizing for headers and footers. Left on, UIKit sizes a
    // footer from its own constraints before the container has a width, so the
    // label measures as one long line and the text is cut off; zero here makes
    // it ask the delegate instead, which measures the string against the real
    // table width.
    self.tableView.estimatedSectionHeaderHeight = 0;
    self.tableView.estimatedSectionFooterHeight = 44;

    // In a UITableViewController self.view *is* the table, so the panel colour has
    // to live on the table itself — setting it clear let the cards show for a
    // frame over whatever was behind during a push/present, which read as the
    // background arriving late and a janky slide. A backgroundView keeps the
    // surface solid through overscroll as well.
    self.tableView.backgroundColor = FBPPanelColor();
    UIView *panelBackground = [[UIView alloc] init];
    panelBackground.backgroundColor = FBPPanelColor();
    self.tableView.backgroundView = panelBackground;
    self.tableView.separatorInset = UIEdgeInsetsZero;      // full-width hairlines
    self.tableView.separatorColor = [UIColor colorWithWhite:1 alpha:0.08];
    if (@available(iOS 15.0, *)) self.tableView.sectionHeaderTopPadding = 0;
    [self.tableView registerClass:FBPSettingsCell.class forCellReuseIdentifier:kCellIdentifier];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 56;

    UINavigationBarAppearance *appearance = [[UINavigationBarAppearance alloc] init];
    [appearance configureWithOpaqueBackground];
    appearance.backgroundColor = FBPPanelColor();
    appearance.shadowColor = UIColor.clearColor;
    appearance.titleTextAttributes = @{
        NSForegroundColorAttributeName : UIColor.whiteColor,
        NSFontAttributeName : FBPFont(20, UIFontWeightSemibold),
    };
    self.navigationController.navigationBar.standardAppearance = appearance;
    self.navigationController.navigationBar.scrollEdgeAppearance = appearance;
    self.navigationController.navigationBar.compactAppearance = appearance;
    self.navigationController.navigationBar.tintColor = FBPTintColor();

    // The repository sits opposite the back button on every page, so it is
    // reachable from wherever the user happens to be.
    self.navigationItem.rightBarButtonItem =
        FBPRepositoryBarButtonItem(self, @selector(openRepository));
}

- (void)openRepository {
    NSURL *url = [NSURL URLWithString:[FBPUpdateChecker githubRepoURL]];
    if (url) [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
}

#pragma mark Spacing (even gaps between cards)

- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section {
    // Twelve points left two cards reading as one card with a seam. The first
    // section keeps a small inset because the navigation bar is already the
    // space above it.
    return section == 0 ? 4 : 22;
}
- (UIView *)tableView:(UITableView *)tableView viewForHeaderInSection:(NSInteger)section {
    return [[UIView alloc] init];
}
- (NSString *)fbp_footerTextInSection:(NSInteger)section tableView:(UITableView *)tableView {
    if (![self respondsToSelector:@selector(tableView:titleForFooterInSection:)]) return nil;
    return [(id<UITableViewDataSource>)self tableView:tableView
                              titleForFooterInSection:section];
}

- (CGFloat)tableView:(UITableView *)tableView heightForFooterInSection:(NSInteger)section {
    NSString *footer = [self fbp_footerTextInSection:section tableView:tableView];
    return footer.length ? UITableViewAutomaticDimension : CGFLOAT_MIN;
}

- (UIView *)tableView:(UITableView *)tableView viewForFooterInSection:(NSInteger)section {
    NSString *text = [self fbp_footerTextInSection:section tableView:tableView];
    if (!text.length) return nil;

    FBPFooterView *container = [[FBPFooterView alloc] init];
    UILabel *label = [[UILabel alloc] init];
    label.translatesAutoresizingMaskIntoConstraints = NO;
    label.numberOfLines = 0;
    label.font = FBPFont(13, UIFontWeightRegular);
    label.textColor = UIColor.secondaryLabelColor;
    label.text = text;
    // Tell the label its width before the table measures the view. Left to
    // layoutSubviews alone this arrives after the height is already fixed, and
    // the label is then squeezed a line short. The table's own layout margins
    // are the inset-grouped section inset, so this is the width the label will
    // actually get rather than a guess at it.
    label.preferredMaxLayoutWidth = CGRectGetWidth(tableView.bounds)
                                  - tableView.layoutMargins.left
                                  - tableView.layoutMargins.right
                                  - (kFBPFooterInsetX * 2);
    container.label = label;
    [container addSubview:label];
    [NSLayoutConstraint activateConstraints:@[
        [label.topAnchor constraintEqualToAnchor:container.topAnchor
                                        constant:kFBPFooterInsetTop],
        [label.bottomAnchor constraintEqualToAnchor:container.bottomAnchor
                                           constant:-kFBPFooterInsetBottom],
        [label.leadingAnchor constraintEqualToAnchor:container.leadingAnchor
                                            constant:kFBPFooterInsetX],
        [label.trailingAnchor constraintEqualToAnchor:container.trailingAnchor
                                             constant:-kFBPFooterInsetX],
    ]];
    return container;
}

#pragma mark Cell configuration (shared)

static CGFloat FBPTitleFontSize(NSString *text, CGFloat availableWidth) {
    CGFloat screenW = UIScreen.mainScreen.bounds.size.width;
    CGFloat baseSize = 16.0;
    if (screenW <= 320.0) {
        baseSize = 14.5;
    } else if (screenW <= 375.0) {
        baseSize = 15.5;
    }
    if (!text.length || availableWidth <= 0) return baseSize;

    UIFont *font = FBPFont(baseSize, UIFontWeightRegular);
    CGSize size = [text sizeWithAttributes:@{ NSFontAttributeName : font }];
    if (size.width <= availableWidth) {
        return baseSize;
    }

    // Attempt to scale down to fit on a single line
    CGFloat minSingleLineSize = screenW <= 320.0 ? 12.0 : 13.0;
    CGFloat scale = availableWidth / size.width;
    CGFloat target = baseSize * scale;
    if (target >= minSingleLineSize) {
        return floor(target * 2.0) / 2.0;
    }

    // If it cannot fit on 1 line even at minSingleLineSize, allow wrapping with a comfortable font size
    return screenW <= 320.0 ? 13.5 : 14.5;
}

- (void)configureCell:(FBPSettingsCell *)cell withRow:(NSDictionary *)row {
    BOOL disabled = [row[kRowDisabled] boolValue];

    CGFloat screenW = UIScreen.mainScreen.bounds.size.width;
    if (screenW <= 0) screenW = 375.0;
    // Estimated text width: screen width minus card insets (16*2), content insets (16*2), icon (29), spacing (12+10), accessory (51)
    CGFloat estimatedTextWidth = screenW - 32.0 - 134.0;
    if (estimatedTextWidth <= 0) estimatedTextWidth = 150.0;

    NSString *title = row[kRowTitle];
    cell.titleLabel.text = title;
    CGFloat titleSize = FBPTitleFontSize(title, estimatedTextWidth);
    cell.titleLabel.font = FBPFont(titleSize, UIFontWeightRegular);
    cell.titleLabel.textColor = disabled      ? UIColor.tertiaryLabelColor
                              : [row[kRowDanger] boolValue] ? UIColor.systemRedColor
                                                            : UIColor.labelColor;
    NSString *desc = row[kRowDesc];
    cell.descLabel.text = desc;
    cell.descLabel.hidden = (desc.length == 0);
    CGFloat descSize = screenW <= 320.0 ? 11.0 : (screenW <= 375.0 ? 11.5 : 12.0);
    cell.descLabel.font = FBPFont(descSize, UIFontWeightRegular);

    UIImage *icon = FBPSettingsIcon(row[kRowIcon]);
    cell.iconView.image = icon;
    // A status glyph carries its own colour: on this page the green or red is
    // the answer, so it must not take the shared icon tint.
    UIColor *iconTint = row[kRowIconTint];
    if (iconTint) {
        UIImage *status = [UIImage fbp_symbolNamed:row[kRowIcon]
                                              size:23
                                            weight:UIImageSymbolWeightSemibold];
        if (status) cell.iconView.image = status;
    }
    cell.iconView.tintColor = iconTint ?: FBPIconColor();

    NSString *type = row[kRowType];
    [cell setSliderMode:[type isEqualToString:kTypeSlider]];

    if ([type isEqualToString:kTypeSwitch]) {
        UISwitch *toggle = [[UISwitch alloc] init];
        toggle.onTintColor = FBPTintColor();
        toggle.on = FBPEnabled(row[kRowKey]);
        [toggle setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [toggle setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        objc_setAssociatedObject(toggle, @selector(tag), row[kRowKey],
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (row[kRowConfirm]) {
            objc_setAssociatedObject(toggle, kFBPSwitchConfirmKey, row[kRowConfirm],
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        [toggle addTarget:self action:@selector(fbpToggleSwitch:)
         forControlEvents:UIControlEventValueChanged];
        [self setAccessory:toggle inCell:cell];

    } else if ([type isEqualToString:kTypeInfo]) {
        NSString *link = row[kRowLink];
        UILabel *value = [[UILabel alloc] init];
        value.text = row[kRowValue];
        value.font = FBPFont(15, link.length ? UIFontWeightMedium : UIFontWeightRegular);
        value.textColor = link.length ? FBPTintColor() : UIColor.labelColor;
        value.textAlignment = NSTextAlignmentRight;
        [self setAccessory:value inCell:cell];
        cell.selectionStyle = link.length ? UITableViewCellSelectionStyleDefault
                                          : UITableViewCellSelectionStyleNone;

    } else if ([type isEqualToString:kTypeButton]) {
        // A trailing pill: "Request" to ask for Photos access, or a green
        // "Granted" once it is on. The button is the only control — the row
        // itself does not select. Status is read live, so a reloadData (after a
        // grant, or on the next -viewWillAppear) flips the pill with no stored
        // state.
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        BOOL granted = [self fbpPhotosAddAccessGranted];

        UIButton *pill = [UIButton buttonWithType:UIButtonTypeSystem];
        [pill setTitle:(granted ? FBPL(@"download.permission.granted")
                                 : FBPL(@"download.permission.request"))
              forState:UIControlStateNormal];
        [pill setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
        pill.titleLabel.font = FBPFont(14, UIFontWeightSemibold);
        pill.backgroundColor = granted ? UIColor.systemGreenColor : FBPTintColor();
        pill.layer.cornerRadius = 15.0;
        pill.layer.cornerCurve = kCACornerCurveContinuous;
        pill.contentEdgeInsets = UIEdgeInsetsMake(6, 16, 6, 16);
        [pill addTarget:self action:@selector(fbpPhotoPermissionTapped:)
       forControlEvents:UIControlEventTouchUpInside];
        [self setAccessory:pill inCell:cell];

    } else {   // action / category — value and/or chevron
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        NSMutableArray<UIView *> *pieces = [NSMutableArray array];
        NSString *value = row[kRowValue];
        if (value.length) {
            UILabel *valueLabel = [[UILabel alloc] init];
            valueLabel.font = FBPFont(15, UIFontWeightRegular);
            valueLabel.textColor = UIColor.secondaryLabelColor;
            valueLabel.text = value;
            // The stack is pinned to both sides of its container, so a label
            // in it is stretched rather than hugged. Left as it comes, the
            // words sat against the title with the gap after them.
            valueLabel.textAlignment = NSTextAlignmentRight;
            [pieces addObject:valueLabel];
        }
        // The unlock-method row opens an action sheet, so it gets the up/down
        // menu glyph rather than the push chevron the other rows use.
        BOOL isPicker = [row[kRowKey] isEqualToString:kActionPlusMode] ||
                        [row[kRowKey] isEqualToString:kActionCacheSchedule] ||
                        [row[kRowKey] isEqualToString:kActionStartupTab];
        BOOL showChevron = [type isEqualToString:kTypeCategory] ||
                           row[kRowCategory] != nil ||
                           isPicker ||
                           [row[kRowKey] isEqualToString:kActionAppIcon] ||
                           [row[kRowKey] isEqualToString:kActionTabOrder] ||
                           [row[kRowKey] isEqualToString:kActionFonts] ||
                           [row[kRowKey] isEqualToString:kActionLanguage] ||
                           [row[kRowKey] isEqualToString:kActionDownloads] ||
                           [row[kRowKey] isEqualToString:kActionWelcome];
        NSString *glyph = row[kRowGlyph];
        if (showChevron || glyph.length) {
            NSString *symbol = glyph.length ? glyph
                             : (isPicker ? @"chevron.up.chevron.down" : @"chevron.right");
            UIImageView *chevron = [[UIImageView alloc] initWithImage:
                [UIImage fbp_symbolNamed:symbol
                                    size:(glyph.length ? 18 : 13)
                                  weight:UIImageSymbolWeightSemibold]];
            // The info glyph is an invitation rather than a hint of depth, so
            // it takes the tint colour the rest of the panel uses for actions.
            chevron.tintColor = glyph.length ? FBPTintColor() : UIColor.tertiaryLabelColor;
            [chevron setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
            [chevron setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
            [pieces addObject:chevron];
        }
        if (pieces.count) {
            UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:pieces];
            stack.axis = UILayoutConstraintAxisHorizontal;
            stack.alignment = UIStackViewAlignmentCenter;
            stack.spacing = 7;
            [stack setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
            [stack setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
            [self setAccessory:stack inCell:cell];
        }
    }

    // Frozen, and it has to *look* frozen. Applied last so it covers whatever
    // the branches above put in the cell — the value label, the chevron, the
    // icon — rather than being undone by them. userInteractionEnabled is what
    // actually stops the touch; the colours are what stop the user reaching for
    // it in the first place. Cells are reused, so the enabled case resets every
    // one of these explicitly.
    cell.contentView.alpha = disabled ? 0.4 : 1.0;
    cell.userInteractionEnabled = !disabled;
    if (disabled) {
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.iconView.tintColor = UIColor.tertiaryLabelColor;
    }
}

- (void)setAccessory:(UIView *)view inCell:(FBPSettingsCell *)cell {
    view.translatesAutoresizingMaskIntoConstraints = NO;
    [cell.accessoryContainer addSubview:view];
    [NSLayoutConstraint activateConstraints:@[
        [view.leadingAnchor constraintEqualToAnchor:cell.accessoryContainer.leadingAnchor],
        [view.trailingAnchor constraintEqualToAnchor:cell.accessoryContainer.trailingAnchor],
        [view.centerYAnchor constraintEqualToAnchor:cell.accessoryContainer.centerYAnchor],
        [view.topAnchor constraintGreaterThanOrEqualToAnchor:cell.accessoryContainer.topAnchor],
        [view.bottomAnchor constraintLessThanOrEqualToAnchor:cell.accessoryContainer.bottomAnchor],
    ]];
    // The switch sizes the container, never a constant: iOS 26 made UISwitch
    // wider than the 51x31 it had been for years, so a fixed width is a
    // conflicting required constraint and the solver picks which one loses.
    if ([view isKindOfClass:UISwitch.class]) {
        [NSLayoutConstraint activateConstraints:@[
            [view.topAnchor constraintEqualToAnchor:cell.accessoryContainer.topAnchor],
            [view.bottomAnchor constraintEqualToAnchor:cell.accessoryContainer.bottomAnchor],
        ]];
    }
}

- (void)fbpToggleSwitch:(UISwitch *)sender {
    NSString *key = objc_getAssociatedObject(sender, @selector(tag));
    if (!key) return;

    NSDictionary *confirm = objc_getAssociatedObject(sender, kFBPSwitchConfirmKey);
    if (sender.isOn && confirm) {
        // Ask before turning this on. Snap the switch back to off first, so a
        // cancel (or a dismiss) leaves both the UI and the stored preference
        // exactly as they were; only the confirm action commits.
        [sender setOn:NO animated:NO];
        [FBPAlert showWithTitle:confirm[@"title"]
                        message:confirm[@"message"]
                    cancelTitle:FBPL(@"common.cancel")
                   confirmTitle:confirm[@"confirm"]
                    destructive:YES
                      onConfirm:^{
            [sender setOn:YES animated:YES];
            [FBPPrefs.shared setBool:YES forKey:key];
            [FBPPrefs.shared commit];
            if (FBPRowGatesOtherRows(key)) [self.tableView reloadData];
        }
                       onCancel:nil];
        return;
    }

    [FBPPrefs.shared setBool:sender.isOn forKey:key];
    [FBPPrefs.shared commit];

    // Rows this switch gates have to redraw now, not on the next time the page
    // is opened: turning Facebook Plus off has to grey the unlock-method row
    // while the user is looking at it.
    if (FBPRowGatesOtherRows(key)) [self.tableView reloadData];
}

#pragma mark Photos permission

/// Add-only is all a download save needs; a full-access grant covers it too.
- (BOOL)fbpPhotosAddAccessGranted {
    if (@available(iOS 14.0, *)) {
        PHAuthorizationStatus status =
            [PHPhotoLibrary authorizationStatusForAccessLevel:PHAccessLevelAddOnly];
        return (status == PHAuthorizationStatusAuthorized ||
                status == PHAuthorizationStatusLimited);
    }
    return YES;
}

- (void)fbpPhotoPermissionTapped:(UIButton *)sender {
    if (@available(iOS 14.0, *)) {
        PHAuthorizationStatus status =
            [PHPhotoLibrary authorizationStatusForAccessLevel:PHAccessLevelAddOnly];

        // Never asked yet: let iOS show its "Add Photos Only" prompt in place,
        // then reload so the pill flips to "Granted".
        if (status == PHAuthorizationStatusNotDetermined) {
            [PHPhotoLibrary requestAuthorizationForAccessLevel:PHAccessLevelAddOnly
                                                       handler:^(__unused PHAuthorizationStatus granted) {
                dispatch_async(dispatch_get_main_queue(), ^{ [self.tableView reloadData]; });
            }];
            return;
        }

        // Already granted: nothing to ask. The pill already reads "Granted".
        if (status == PHAuthorizationStatusAuthorized ||
            status == PHAuthorizationStatusLimited) {
            return;
        }
    }

    // Denied or restricted: iOS will not prompt again, so Settings is the only
    // way back on. -viewWillAppear reloads on return, flipping the pill if it
    // was changed there.
    NSURL *settings = [NSURL URLWithString:UIApplicationOpenSettingsURLString];
    if (settings && [UIApplication.sharedApplication canOpenURL:settings]) {
        [UIApplication.sharedApplication openURL:settings options:@{} completionHandler:nil];
    }
}

@end

#pragma mark - Row builders (shared helpers)

static NSDictionary *FBPSwitchRow(NSString *key, NSString *title, NSString *desc, NSString *icon) {
    NSMutableDictionary *row = [@{ kRowType : kTypeSwitch, kRowKey : key,
                                   kRowTitle : title, kRowIcon : icon } mutableCopy];
    if (desc.length) row[kRowDesc] = desc;
    return row;
}
// A switch that asks for confirmation the moment it is turned on. `alertTitle` /
// `alertMessage` / `confirmButton` are the alert's text; cancelling leaves the
// switch off and writes nothing (see fbpToggleSwitch:).
static NSDictionary *FBPSwitchRowConfirm(NSString *key, NSString *title, NSString *desc,
                                         NSString *icon, NSString *alertTitle,
                                         NSString *alertMessage, NSString *confirmButton) {
    NSMutableDictionary *row = [FBPSwitchRow(key, title, desc, icon) mutableCopy];
    row[kRowConfirm] = @{ @"title"   : alertTitle   ?: @"",
                          @"message" : alertMessage ?: @"",
                          @"confirm" : confirmButton ?: @"" };
    return row;
}
static NSDictionary *FBPActionRow(NSString *action, NSString *title, NSString *desc,
                                  NSString *icon, BOOL danger) {
    NSMutableDictionary *row = [@{ kRowType : kTypeAction, kRowKey : action,
                                   kRowTitle : title, kRowIcon : icon } mutableCopy];
    if (desc.length) row[kRowDesc] = desc;
    if (danger) row[kRowDanger] = @YES;
    return row;
}
static NSDictionary *FBPInfoRow(NSString *title, NSString *value, NSString *icon, NSString *link) {
    NSMutableDictionary *row = [@{ kRowType : kTypeInfo, kRowTitle : title,
                                   kRowValue : value, kRowIcon : icon } mutableCopy];
    if (link.length) row[kRowLink] = link;
    return row;
}
static NSDictionary *FBPSection(NSString *footer, NSArray *rows) {
    NSMutableDictionary *s = [@{ kSecRows : rows } mutableCopy];
    if (footer.length) s[kSecFooter] = footer;
    return s;
}

/// A check's own sub-checks as rows, or nil when it has none. Used for the
/// entitlement list, where the page is the breakdown rather than a repeat.
static NSArray *FBPNotifyCheckRows(FBPNotifyCheck *check) {
    if (!check.children.count) return nil;
    NSMutableArray *rows = [NSMutableArray array];
    for (FBPNotifyCheck *child in check.children) {
        NSString *icon = @"questionmark.circle.fill";
        UIColor *tint = UIColor.systemGrayColor;
        if (child.state == FBPNotifyStatePass) {
            icon = @"checkmark.seal.fill";
            tint = UIColor.systemGreenColor;
        } else if (child.state == FBPNotifyStateFail) {
            icon = @"xmark.seal.fill";
            tint = UIColor.systemRedColor;
        }
        NSMutableDictionary *row =
            [FBPInfoRow(child.title, child.value, icon, nil) mutableCopy];
        row[kRowIconTint] = tint;
        // The entitlement's own key, so the page names what it actually read.
        row[kRowDesc] = child.detail;
        [rows addObject:row];
    }
    return rows;
}

/// The notification diagnostics, one row per check. A tick or a cross for the
/// icon, so the row that is wrong is the one the eye lands on; a check that
/// could not be answered says so rather than showing either.
static NSArray *FBPNotifyDiagnosticSections(void) {
    NSArray<FBPNotifyCheck *> *checks = [FBPNotifyDiagnostics checks];
    NSMutableArray *rows = [NSMutableArray array];
    for (FBPNotifyCheck *check in checks) {
        NSString *icon = @"questionmark.circle.fill";
        UIColor *tint = UIColor.systemGrayColor;
        if (check.state == FBPNotifyStatePass) {
            icon = @"checkmark.seal.fill";
            tint = UIColor.systemGreenColor;
        } else if (check.state == FBPNotifyStateFail) {
            icon = @"xmark.seal.fill";
            tint = UIColor.systemRedColor;
        }
        // The same status, repeated at the top of its own page so the
        // explanation below it has something to be about.
        NSMutableDictionary *statusRow =
            [FBPInfoRow(check.title, check.value, icon, nil) mutableCopy];
        statusRow[kRowIconTint] = tint;

        // The value goes on the second line rather than in the accessory: a
        // group identifier is far too long to sit beside the title, and the
        // trailing space belongs to the info glyph.
        [rows addObject:@{
            kRowType : kTypeCategory,
            kRowTitle : check.title,
            kRowDesc : check.value,
            kRowIcon : icon,
            kRowIconTint : tint,
            kRowGlyph : @"info.circle.fill",
            kRowCategory : @[ FBPSection(check.detail,
                                         FBPNotifyCheckRows(check) ?: @[ statusRow ]) ],
        }];
    }
    // The card ends where the checks end. One footer carries the page, under
    // the export row, rather than a line of prose between every card.
    NSString *footer = [NSString stringWithFormat:@"%@\n\n%@",
                                 [FBPNotifyDiagnostics summaryOf:checks],
                                 FBPL(@"footer.notifyexport")];
    NSMutableArray *actions = [NSMutableArray arrayWithObject:
        FBPActionRow(kActionNotifyExport, FBPL(@"row.notifyexport.title"),
                     FBPL(@"row.notifyexport.desc"), @"square.and.arrow.up", NO)];
    // Deliberately not localized: a diagnostic build is ours, and a string
    // nobody outside this room reads does not belong in seventeen catalogs.
    [actions addObject:FBPActionRow(kActionNotifyTest, @"Send Test Notification",
                                    @"Posts one through the app's own notification centre.",
                                    @"bell.badge.fill", NO)];
    return @[
        FBPSection(nil, rows),
        FBPSection(footer, actions),
    ];
}

/// The "Request Permission" row: a title with a trailing pill that asks for (or
/// reports) add-only Photos access, so a save that Photos refused can be put
/// right from the Downloads page itself.
static NSDictionary *FBPPhotoPermissionRow(void) {
    return @{ kRowType : kTypeButton,
              kRowTitle : FBPL(@"download.permission.title"),
              kRowIcon : @"photo.badge.plus" };
}

/// The download manager row, with the number of running downloads as its
/// trailing value.
///
/// Built by its own function rather than inline because the count is read at
/// build time and the category list is rebuilt in -viewWillAppear, so walking
/// back into Settings from anywhere shows a current number.
static NSDictionary *FBPDownloadManagerRow(void) {
    NSMutableDictionary *row =
        [FBPActionRow(kActionDownloads, FBPL(@"download.manager.title"),
                      FBPL(@"download.manager.rowDesc"), @"arrow.down.circle", NO) mutableCopy];

    NSUInteger active = FBPDownloadStore.shared.activeCount;
    if (active > 0) {
        row[kRowValue] = [NSString stringWithFormat:FBPL(@"download.manager.activeCount"),
                                                    (long)active];
    }
    return row;
}

// The Facebook Plus unlock-method picker. Shows the current mode as its trailing
// value; tapping it opens an action sheet (see plusModeTapped).
static NSDictionary *FBPPlusModeRow(void) {
    NSMutableDictionary *row =
        [FBPActionRow(kActionPlusMode, FBPL(@"row.plusmode.title"),
                      nil, @"crown.fill", NO) mutableCopy];
    BOOL trial = [[FBPPrefs.shared stringForKey:FBPKeyMetaPlusMode] isEqualToString:@"trial"];
    row[kRowValue] = trial ? FBPL(@"row.plusmode.trial") : FBPL(@"row.plusmode.direct");
    // The method only means something while Facebook Plus is on: with the
    // toggle off, every gate in FBPPlusHooks.xm declines whichever mode is
    // stored. Offering the picker there invites a change that does nothing, so
    // it is frozen instead — muted, and not tappable.
    if (!FBPEnabled(FBPKeyMetaPlus)) row[kRowDisabled] = @YES;
    return row;
}

/// Which tab the app opens on, shown as the row's trailing value. The names
/// come from the bar itself, so a tab chosen before Facebook renamed it still
/// reads as whatever it is called now; an id the bar no longer offers reads as
/// Facebook's own, which is what will actually happen.
static NSDictionary *FBPStartupTabRow(void) {
    NSMutableDictionary *row =
        [FBPActionRow(kActionStartupTab, FBPL(@"row.startuptab.title"),
                      FBPL(@"row.startuptab.desc"), @"arrow.up.forward.app", NO) mutableCopy];

    NSString *chosen = [FBPPrefs.shared stringForKey:FBPKeyStartupTab];
    row[kRowValue] = FBPL(@"row.startuptab.default");
    if ([chosen isEqualToString:FBPFeedsTabIdentifier]) {
        row[kRowValue] = FBPL(@"tab.feeds");
    } else {
        for (NSDictionary *tab in FBPTabBarSeenTabs()) {
            if ([chosen isEqualToString:tab[FBPTabIdentifierKey]]) {
                row[kRowValue] = tab[FBPTabNameKey];
            }
        }
    }
    return row;
}

/// The words the wordmark draws, shown as the row's trailing value; tapping it
/// opens a field (see presentWordmarkTextEditor). With Facebook's own logotype
/// left in place there are no words of ours to edit, so the row is frozen
/// rather than hidden: muted, and not tappable.
static NSDictionary *FBPWordmarkTextRow(void) {
    NSMutableDictionary *row =
        [FBPActionRow(kActionWordmarkText, FBPL(@"row.wordmarktext.title"),
                      nil, @"character.cursor.ibeam", NO) mutableCopy];
    row[kRowValue] = FBPWordmarkText();
    row[kRowGlyph] = @"pencil";
    if (!FBPEnabled(FBPKeyCustomWordmark)) row[kRowDisabled] = @YES;
    return row;
}

// The automatic-sweep schedule. Shows the chosen setting as its trailing value;
// tapping it opens an action sheet (see presentCacheSchedulePicker).
static NSDictionary *FBPCacheScheduleRow(void) {
    NSMutableDictionary *row =
        [FBPActionRow(kActionCacheSchedule, FBPL(@"row.cacheschedule.title"),
                      FBPL(@"row.cacheschedule.desc"), @"clock.arrow.circlepath", NO) mutableCopy];

    NSString *choice = [FBPPrefs.shared stringForKey:FBPKeyCacheSchedule];
    if ([choice isEqualToString:@"12"]) {
        row[kRowValue] = FBPL(@"row.cacheschedule.12h");
    } else if ([choice isEqualToString:@"24"]) {
        row[kRowValue] = FBPL(@"row.cacheschedule.24h");
    } else {
        row[kRowValue] = FBPL(@"row.cacheschedule.off");
    }
    // With the launch switch on, every launch already sweeps and the schedule
    // never gets a turn. Offering it there invites a change that does nothing,
    // so it is frozen instead — muted, and not tappable.
    if (FBPEnabled(FBPKeyAutoClearCache)) row[kRowDisabled] = @YES;
    return row;
}

/// YES when turning this switch changes whether *other* rows are usable, so the
/// table has to be redrawn rather than just the switch moved.
static BOOL FBPRowGatesOtherRows(NSString *key) {
    return [key isEqualToString:FBPKeyMetaPlus] ||
           [key isEqualToString:FBPKeyAutoClearCache] ||
           [key isEqualToString:FBPKeyCustomWordmark];
}

#pragma mark - Category definitions

/// The categories as written: each has a title, summary, menu glyph, and the
/// grouped sections shown on its own page. Read through FBPCategories(), which
/// decides the order they are shown in.
static NSArray<NSDictionary *> *FBPCategoryCatalog(void) {
    return @[
        @{ kRowTitle : FBPL(@"cat.ads.title"), kRowDesc : FBPL(@"cat.ads.summary"),
           kRowIcon : @"ads", kRowCategory : @[
            FBPSection(nil, @[
                FBPSwitchRow(FBPKeyNoAds, FBPL(@"row.noads.title"), FBPL(@"row.noads.desc"), @"ads"),
            ]),
            FBPSection(nil, @[
                FBPSwitchRow(FBPKeyNoRecs, FBPL(@"row.norecs.title"), FBPL(@"row.norecs.desc"), @"magic"),
                FBPSwitchRow(FBPKeyNoThreads, FBPL(@"row.nothreads.title"), FBPL(@"row.nothreads.desc"), @"at"),
            ]),
            FBPSection(nil, @[
                FBPSwitchRow(FBPKeyNoPYMK, FBPL(@"row.nopymk.title"), nil, @"people"),
                FBPSwitchRow(FBPKeyNoGroupSuggestions, FBPL(@"row.nogroups.title"), nil, @"group"),
                FBPSwitchRow(FBPKeyNoSuggestedPages, FBPL(@"row.nosuggestedpages.title"), nil, @"group"),
                FBPSwitchRow(FBPKeyNoSurveys, FBPL(@"row.nosurveys.title"), FBPL(@"row.nosurveys.desc"), @"magic"),
                FBPSwitchRow(FBPKeyNoAILabels, FBPL(@"row.noailabels.title"), FBPL(@"row.noailabels.desc"), @"magic"),
                FBPSwitchRow(FBPKeyKeepFeedPosition, FBPL(@"row.keepfeedposition.title"), FBPL(@"row.keepfeedposition.desc"), @"eye"),
                FBPSwitchRow(FBPKeyNoAutoRefresh, FBPL(@"row.noautorefresh.title"), FBPL(@"row.noautorefresh.desc"), @"eye"),
                FBPSwitchRow(FBPKeyNoSeenPosts, FBPL(@"row.noseenposts.title"), FBPL(@"row.noseenposts.desc"), @"eye"),
                FBPSwitchRow(FBPKeyNoTelemetry, FBPL(@"row.notelemetry.title"), FBPL(@"row.notelemetry.desc"), @"eye"),
                FBPSwitchRow(FBPKeyNoWatchHistory, FBPL(@"row.nowatchhistory.title"), FBPL(@"row.nowatchhistory.desc"), @"reels"),
                FBPSwitchRow(FBPKeyNoCommentProductBanner, FBPL(@"row.nocommentbanner.title"), FBPL(@"row.nocommentbanner.desc"), @"ads"),
                FBPSwitchRow(FBPKeyNoCommentEmojiBar, FBPL(@"row.nocommentemojibar.title"), FBPL(@"row.nocommentemojibar.desc"), @"ads"),
                FBPSwitchRow(FBPKeyNoMessengerBar, FBPL(@"row.nomessengerbar.title"), FBPL(@"row.nomessengerbar.desc"), @"ads"),
                FBPSwitchRow(FBPKeyAllComments, FBPL(@"row.allcomments.title"), FBPL(@"row.allcomments.desc"), @"eye"),
            ]),
        ]},
        @{ kRowTitle : FBPL(@"cat.reels.title"), kRowDesc : FBPL(@"cat.reels.summary"),
           kRowIcon : @"reels", kRowCategory : @[
            FBPSection(nil, @[
                FBPSwitchRow(FBPKeyNoReels, FBPL(@"row.noreels.title"), nil, @"reels"),
                FBPSwitchRow(FBPKeyNoReelsRecommended, FBPL(@"row.noreelsrecommended.title"), FBPL(@"row.noreelsrecommended.desc"), @"reels"),
                FBPSwitchRow(FBPKeyNoReelsSearchBar, FBPL(@"row.noreelssearchbar.title"), FBPL(@"row.noreelssearchbar.desc"), @"reels"),
                FBPSwitchRow(FBPKeyNoReelsCards, FBPL(@"row.noreelscards.title"), FBPL(@"row.noreelscards.desc"), @"reels"),
                FBPSwitchRow(FBPKeyNoReelsFollow, FBPL(@"row.noreelsfollow.title"), FBPL(@"row.noreelsfollow.desc"), @"reels"),
            ]),
            FBPSection(nil, @[
                FBPSwitchRow(FBPKeyReelsPiPEnabled, FBPL(@"row.reelspip.title"), FBPL(@"row.reelspip.desc"), @"pip.enter"),
                FBPSwitchRow(FBPKeyReelsCinema, FBPL(@"row.reelscinema.title"), FBPL(@"row.reelscinema.desc"), @"reels"),
                FBPSwitchRow(FBPKeyReelsHideSeekBar, FBPL(@"row.reelshideseekbar.title"), FBPL(@"row.reelshideseekbar.desc"), @"reels"),
                FBPSwitchRow(FBPKeyForceMaxQuality, FBPL(@"row.forcemaxquality.title"), FBPL(@"row.forcemaxquality.desc"), @"4k.tv"),
            ]),
        ]},
        @{ kRowTitle : FBPL(@"cat.confirm.title"), kRowDesc : FBPL(@"cat.confirm.summary"),
           kRowIcon : @"alert", kRowCategory : @[
            FBPSection(FBPL(@"footer.confirm"), @[
                FBPSwitchRow(FBPKeyFeedLike, FBPL(@"row.feedlike.title"), FBPL(@"row.feedlike.desc"), @"alert"),
                FBPSwitchRow(FBPKeyConfirmComment, FBPL(@"row.confirmcomment.title"), FBPL(@"row.confirmcomment.desc"), @"alert"),
                FBPSwitchRow(FBPKeyConfirmShare, FBPL(@"row.confirmshare.title"), FBPL(@"row.confirmshare.desc"), @"alert"),
                FBPSwitchRow(FBPKeyConfirmPost, FBPL(@"row.confirmpost.title"), FBPL(@"row.confirmpost.desc"), @"alert"),
                FBPSwitchRow(FBPKeyConfirmFriend, FBPL(@"row.confirmfriend.title"), FBPL(@"row.confirmfriend.desc"), @"people"),
                FBPSwitchRow(FBPKeyConfirmFollow, FBPL(@"row.confirmfollow.title"), FBPL(@"row.confirmfollow.desc"), @"group"),
            ]),
        ]},
        @{ kRowTitle : FBPL(@"cat.stories.title"), kRowDesc : FBPL(@"cat.stories.summary"),
           kRowIcon : @"incognito", kRowCategory : @[
            FBPSection(nil, @[
                FBPSwitchRow(FBPKeyNoMainStories, FBPL(@"row.nomainstories.title"), FBPL(@"row.nomainstories.desc"), @"incognito"),
                FBPSwitchRow(FBPKeyNoStories, FBPL(@"row.nostories.title"), FBPL(@"row.nostories.desc"), @"incognito"),
            ]),
            FBPSection(nil, @[
                FBPSwitchRow(FBPKeyAnonymousStories, FBPL(@"row.anonstories.title"), FBPL(@"row.anonstories.desc"), @"incognito"),
                FBPSwitchRow(FBPKeyNoAutoNext, FBPL(@"row.noautonext.title"), nil, @"reels"),
                FBPSwitchRow(FBPKeyNoStoryPYMK, FBPL(@"row.nostorypymk.title"), FBPL(@"row.nostorypymk.desc"), @"people"),
            ]),
        ]},
        @{ kRowTitle : FBPL(@"cat.downloads.title"), kRowDesc : FBPL(@"cat.downloads.summary"),
           kRowIcon : @"download", kRowCategory : @[
            // The manager sits at the top of the category, above the switches
            // that decide whether downloads happen at all: it is the one row
            // here the user comes back to repeatedly rather than sets once.
            FBPSection(nil, @[
                FBPDownloadManagerRow(),
                FBPPhotoPermissionRow(),
            ]),
            FBPSection(nil, @[
                FBPSwitchRow(FBPKeyReelsDownloaderEnabled, FBPL(@"row.downloadreels.title"), FBPL(@"row.downloadreels.desc"), @"download"),
                FBPSwitchRow(FBPKeyStoryDownloaderEnabled, FBPL(@"row.downloadstories.title"), FBPL(@"row.downloadstories.desc"), @"download"),
                FBPSwitchRow(FBPKeyDownloadQualityPicker, FBPL(@"row.downloadquality.title"), FBPL(@"row.downloadquality.desc"), @"arrow.down.circle"),
            ]),
        ]},
        @{ kRowTitle : FBPL(@"cat.appearance.title"), kRowDesc : FBPL(@"cat.appearance.summary"),
           kRowIcon : @"magic", kRowCategory : @[
            FBPSection(nil, @[
                FBPSwitchRow(FBPKeyOLED, FBPL(@"row.oled.title"), FBPL(@"row.oled.desc"), @"moon.fill"),
                FBPSwitchRow(FBPKeyOLEDDividers, FBPL(@"row.oleddividers.title"), FBPL(@"row.oleddividers.desc"), @"rectangle.split.1x2"),
            ]),
            FBPSection(nil, @[
                FBPSwitchRow(FBPKeyGlassNavBar, FBPL(@"row.glassnavbar.title"), FBPL(@"row.glassnavbar.desc"), @"menubar.rectangle"),
                FBPSwitchRow(FBPKeyDisableHDR, FBPL(@"row.disablehdr.title"), FBPL(@"row.disablehdr.desc"), @"sun.max"),
            ]),
            FBPSection(nil, @[
                @{ kRowTitle : FBPL(@"cat.tabbar.title"), kRowDesc : FBPL(@"cat.tabbar.summary"),
                   kRowIcon : @"square.grid.2x2", kRowCategory : @[
                    FBPSection(nil, @[
                        FBPSwitchRow(FBPKeyGlassTabBar, FBPL(@"row.glasstabbar.title"), FBPL(@"row.glasstabbar.desc"), @"circle.hexagongrid"),
                    ]),
                    FBPSection(nil, @[
                        FBPSwitchRow(FBPKeyHideReelsTab, FBPL(@"row.hidereelstab.title"), FBPL(@"row.hidereelstab.desc"), @"reels"),
                        FBPSwitchRow(FBPKeyFeedsTab, FBPL(@"row.feedstab.title"), FBPL(@"row.feedstab.desc"), @"newspaper"),
                    ]),
                    FBPSection(nil, @[
                        FBPActionRow(kActionTabOrder, FBPL(@"row.taborder.title"), FBPL(@"row.taborder.desc"), @"arrow.up.arrow.down", NO),
                        FBPStartupTabRow(),
                    ]),
                ]},
            ]),
            FBPSection(nil, @[
                @{ kRowTitle : FBPL(@"cat.wordmark.title"), kRowDesc : FBPL(@"cat.wordmark.summary"),
                   kRowIcon : @"textformat", kRowCategory : @[
                    FBPSection(FBPL(@"footer.wordmark"), @[
                        FBPSwitchRow(FBPKeyCustomWordmark, FBPL(@"row.customwordmark.title"), nil, @"textformat"),
                    ]),
                    FBPSection(nil, @[
                        FBPWordmarkTextRow(),
                    ]),
                ]},
            ]),
            FBPSection(nil, @[
                FBPActionRow(kActionAppIcon, FBPL(@"row.appicon.title"), FBPL(@"row.appicon.desc"), @"app.badge.fill", NO),
                FBPActionRow(kActionFonts, FBPL(@"row.fonts.title"), FBPL(@"row.fonts.desc"), @"textformat", NO),
            ]),
        ]},
        @{ kRowTitle : FBPL(@"cat.sidebar.title"), kRowDesc : FBPL(@"cat.sidebar.summary"),
           kRowIcon : @"line.3.horizontal", kRowCategory : @[
            FBPSection(nil, @[
                FBPSwitchRow(FBPKeyHideSidebarUpgrades, FBPL(@"row.hidesidebarupgrades.title"), nil, @"line.3.horizontal"),
                FBPSwitchRow(FBPKeyHideSidebarAlsoFromMeta, FBPL(@"row.hidesidebaralsometa.title"), nil, @"line.3.horizontal"),
            ]),
        ]},
        @{ kRowTitle : FBPL(@"cat.plus.title"), kRowDesc : FBPL(@"cat.plus.summary"),
           kRowIcon : @"crown.fill", kRowCategory : @[
            FBPSection(FBPL(@"footer.metaplus"), @[
                FBPSwitchRowConfirm(FBPKeyMetaPlus, FBPL(@"row.metaplus.title"),
                                    nil, @"crown.fill",
                                    FBPL(@"alert.metaplus.title"),
                                    FBPL(@"alert.metaplus.message"),
                                    FBPL(@"alert.metaplus.confirm")),
            ]),
            FBPSection(FBPL(@"footer.plusmode"), @[
                FBPPlusModeRow(),
            ]),
        ]},
        @{ kRowTitle : FBPL(@"cat.general.title"), kRowDesc : FBPL(@"cat.general.summary"),
           kRowIcon : @"setting", kRowCategory : @[
            FBPSection(nil, @[
                FBPSwitchRow(FBPKeyAudioFocus, FBPL(@"row.audiofocus.title"), FBPL(@"row.audiofocus.desc"), @"speaker.wave.2.fill"),
                FBPSwitchRow(FBPKeyLinksInSafari, FBPL(@"row.linksinsafari.title"), FBPL(@"row.linksinsafari.desc"), @"safari.fill"),
                FBPActionRow(kActionLanguage, FBPL(@"row.language.title"), nil, @"globe", NO),
            ]),
            FBPSection(nil, @[
                FBPSwitchRow(FBPKeyAutoClearCache, FBPL(@"row.autoclear.title"), nil, @"arrow.triangle.2.circlepath"),
                FBPCacheScheduleRow(),
                FBPActionRow(kActionClearCache, FBPL(@"row.clearcache.title"), nil, @"trash.fill", NO),
                FBPSwitchRow(FBPKeyNoOSUpdateNag, FBPL(@"row.noosupdatenag.title"),
                             FBPL(@"row.noosupdatenag.desc"), @"exclamationmark.triangle.fill"),
                FBPActionRow(kActionCheckUpdate, FBPL(@"row.checkupdate.title"), FBPL(@"row.checkupdate.desc"), @"arrow.down.circle", NO),
            ]),
            FBPSection(nil, @[
                FBPActionRow(kActionWelcome, FBPL(@"row.welcome.title"), nil, @"hand.wave.fill", NO),
                FBPActionRow(kActionReset, FBPL(@"row.reset.title"), nil, @"arrow.counterclockwise", YES),
            ]),
        ]},
        @{ kRowTitle : FBPL(@"cat.notify.title"), kRowDesc : FBPL(@"cat.notify.summary"),
           kRowIcon : @"bell.badge.fill",
           kRowCategory : [@[
            FBPSection(nil, @[
                FBPSwitchRow(FBPKeyNotifFlatList, FBPL(@"row.notifunfold.title"),
                             FBPL(@"row.notifunfold.desc"), @"list.bullet"),
                FBPSwitchRow(FBPKeyNotifNewestFirst, FBPL(@"row.notifnewest.title"),
                             FBPL(@"row.notifnewest.desc"), @"arrow.up.arrow.down"),
            ]),
           ] arrayByAddingObjectsFromArray:FBPNotifyDiagnosticSections()] },
        @{ kRowTitle : FBPL(@"cat.logs.title"), kRowDesc : FBPL(@"cat.logs.summary"),
           kRowIcon : @"ladybug.fill", kRowCategory : @[
            FBPSection(nil, @[
                FBPInfoRow(FBPL(@"logs.recordedlines"),
                           [NSString stringWithFormat:@"%lu", (unsigned long)FBPLogLineCount()],
                           @"doc.text", nil),
                FBPSwitchRow(FBPKeyLogsKeep, FBPL(@"row.logskeep.title"),
                             FBPL(@"row.logskeep.desc"), @"tray.and.arrow.down.fill"),
                FBPSwitchRow(FBPKeyLogFeedUnits, FBPL(@"row.logfeedunits.title"),
                             FBPL(@"row.logfeedunits.desc"), @"ladybug.fill"),
                FBPSwitchRow(FBPKeyLogKeychain, FBPL(@"row.logkeychain.title"),
                             FBPL(@"row.logkeychain.desc"), @"ladybug.fill"),
            ]),
            FBPSection(nil, @[
                FBPActionRow(kActionLogExport, FBPL(@"row.logexport.title"),
                             FBPL(@"row.logexport.desc"), @"square.and.arrow.up", NO),
                FBPActionRow(kActionLogClear, FBPL(@"row.logclear.title"),
                             FBPL(@"row.logclear.desc"), @"trash.fill", NO),
            ]),
        ]},
    ];
}

/// The categories in the order the menu shows them: alphabetical by the title
/// the user is actually reading, rather than the order they happen to be
/// written in above.
///
/// Ordered here and not by reordering the catalog, because the catalog is
/// written in the order the features were built. The order below is the one
/// the page should read in: what the app shows you, then what it asks and
/// tells you, then what you keep, then how it looks, and the housekeeping
/// last. Alphabetical put Appearance above Ads and Logs in the middle, which
/// is an order nobody chose.
///
/// Keyed on the glyph rather than the title, because titles are translated and
/// a fixed order must not depend on the language. A category missing from the
/// list below sorts to the end rather than disappearing.
///
/// Nothing depends on the position: a pushed page is matched back to its
/// category by glyph (see -reloadCurrentCategory), never by index.
static NSArray<NSDictionary *> *FBPCategories(void) {
    static NSArray<NSString *> *order;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        order = @[
            @"ads",                  // what the feed shows you
            @"reels",
            @"incognito",            // stories
            @"alert",                // what it asks before acting
            @"bell.badge.fill",      // what it tells you
            @"download",             // what you keep
            @"magic",                // how it looks
            @"line.3.horizontal",    // sidebar
            @"crown.fill",           // the subscription preview
            @"setting",              // general
            @"ladybug.fill",         // diagnostics, last
        ];
    });

    return [FBPCategoryCatalog() sortedArrayUsingComparator:
        ^NSComparisonResult(NSDictionary *first, NSDictionary *second) {
        NSUInteger left = [order indexOfObject:first[kRowIcon]];
        NSUInteger right = [order indexOfObject:second[kRowIcon]];
        if (left == right) return NSOrderedSame;
        return left < right ? NSOrderedAscending : NSOrderedDescending;
    }];
}

#pragma mark - Category detail page

@interface FBPSettingsDetailController : FBPTableController
- (instancetype)initWithCategory:(NSDictionary *)category;
@end

@implementation FBPSettingsDetailController {
    NSDictionary *_category;
    NSArray<NSDictionary *> *_sections;
    // The cell a sheet was opened from, so it can point at it. Weak: the table
    // owns it and may reuse it while the sheet is up.
    __weak UIView *_sheetAnchor;
}

// On a phone an action sheet used to rise from the bottom edge and its source
// went unread, so every sheet here named the middle of the screen. iOS 26 draws
// one as a popover beside its source instead, which put them all in mid-air.
static void FBPAnchorSheet(UIViewController *sheet, UIView *anchor, UIViewController *host) {
    UIView *source = anchor.window ? anchor : host.view;
    sheet.popoverPresentationController.sourceView = source;
    sheet.popoverPresentationController.sourceRect =
        anchor.window ? source.bounds
                      : CGRectMake(CGRectGetMidX(source.bounds),
                                   CGRectGetMidY(source.bounds), 0, 0);
}

- (instancetype)initWithCategory:(NSDictionary *)category {
    if ((self = [super init])) {
        _category = category;
        _sections = category[kRowCategory];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = _category[kRowTitle];
}

- (NSArray<NSDictionary *> *)rowsInSection:(NSInteger)section {
    return _sections[section][kSecRows];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return (NSInteger)_sections.count; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)[self rowsInSection:section].count;
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return _sections[section][kSecFooter];
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    FBPSettingsCell *cell = [tableView dequeueReusableCellWithIdentifier:kCellIdentifier forIndexPath:indexPath];
    [self configureCell:cell withRow:[self rowsInSection:indexPath.section][indexPath.row]];
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSDictionary *row = [self rowsInSection:indexPath.section][indexPath.row];
    if (row[kRowCategory]) {
        [self.navigationController pushViewController:
            [[FBPSettingsDetailController alloc] initWithCategory:row] animated:YES];
        return;
    }
    if (![row[kRowType] isEqualToString:kTypeAction]) return;
    // A frozen row already refuses the touch through userInteractionEnabled;
    // this is the guard for anything that reaches the delegate another way,
    // such as a keyboard or accessibility activation.
    if ([row[kRowDisabled] boolValue]) return;
    _sheetAnchor = [tableView cellForRowAtIndexPath:indexPath];
    NSString *action = row[kRowKey];

    if ([action isEqualToString:kActionClearCache]) {
        [self clearCache];
    } else if ([action isEqualToString:kActionAppIcon]) {
        [self.navigationController pushViewController:[[FBPAppIconController alloc] init] animated:YES];
    } else if ([action isEqualToString:kActionTabOrder]) {
        [self.navigationController pushViewController:[[FBPTabOrderController alloc] init]
                                             animated:YES];
    } else if ([action isEqualToString:kActionFonts]) {
        [self.navigationController pushViewController:[[FBPFontController alloc] init] animated:YES];
    } else if ([action isEqualToString:kActionLanguage]) {
        [self.navigationController pushViewController:[[FBPLanguageController alloc] init] animated:YES];
    } else if ([action isEqualToString:kActionDownloads]) {
        [self.navigationController
            pushViewController:[[FBPDownloadManagerController alloc] init] animated:YES];
    } else if ([action isEqualToString:kActionCheckUpdate]) {
        [FBPUpdateChecker checkManuallyFromViewController:self];
    } else if ([action isEqualToString:kActionWelcome]) {
        [self dismissViewControllerAnimated:YES completion:^{ [FBPWelcomeController present]; }];
    } else if ([action isEqualToString:kActionReset]) {
        [self confirmReset];
    } else if ([action isEqualToString:kActionLogExport]) {
        [self exportLogs];
    } else if ([action isEqualToString:kActionNotifyExport]) {
        [self exportNotificationReport];
    } else if ([action isEqualToString:kActionNotifyTest]) {
        [FBPNotifyDiagnostics sendTestNotification:^(NSString *message, BOOL ok) {
            [FBPToastManager.shared showMessage:message success:ok];
        }];
    } else if ([action isEqualToString:kActionLogClear]) {
        FBPLogClear();
        // Rebuild the page so the "Recorded Lines" row drops to 0 at once, instead
        // of showing the pre-clear count until the user leaves and comes back.
        [self reloadCurrentCategory];
        [FBPToastManager.shared showMessage:FBPL(@"toast.logCleared") success:YES];
    } else if ([action isEqualToString:kActionPlusMode]) {
        [self presentPlusModePicker];
    } else if ([action isEqualToString:kActionCacheSchedule]) {
        [self presentCacheSchedulePicker];
    } else if ([action isEqualToString:kActionStartupTab]) {
        [self presentStartupTabPicker];
    } else if ([action isEqualToString:kActionWordmarkText]) {
        [self presentWordmarkTextEditor];
    }
}

// Action sheet to pick which tab the app opens on. The choices are the buttons
// the bar last built, so they are the ones this account actually has, named the
// way Facebook names them, plus ours where it is switched on.
- (void)presentStartupTabPicker {
    // No heading: the row it rises from already says what is being chosen, and
    // a title over a list of tab names only repeats it.
    UIAlertController *sheet = [UIAlertController
        alertControllerWithTitle:nil
                         message:nil
                  preferredStyle:UIAlertControllerStyleActionSheet];

    void (^choose)(NSString *) = ^(NSString *value) {
        [FBPPrefs.shared setString:value forKey:FBPKeyStartupTab];
        [FBPPrefs.shared commit];
        [self reloadCurrentCategory];
    };

    NSMutableArray<NSArray<NSString *> *> *choices =
        [NSMutableArray arrayWithObject:@[ @"", FBPL(@"row.startuptab.default") ]];
    for (NSDictionary *tab in FBPTabBarSeenTabs()) {
        [choices addObject:@[ tab[FBPTabIdentifierKey], tab[FBPTabNameKey] ]];
    }
    if (FBPEnabled(FBPKeyFeedsTab)) {
        [choices addObject:@[ FBPFeedsTabIdentifier, FBPL(@"tab.feeds") ]];
    }

    for (NSArray<NSString *> *choice in choices) {
        NSString *value = choice.firstObject;
        [sheet addAction:[UIAlertAction actionWithTitle:choice.lastObject
                                                  style:UIAlertActionStyleDefault
                                                handler:^(UIAlertAction *a) { choose(value); }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:FBPL(@"common.cancel")
                                              style:UIAlertActionStyleCancel handler:nil]];
    sheet.view.tintColor = UIColor.systemBlueColor;
    FBPAnchorSheet(sheet, _sheetAnchor, self);
    [self presentViewController:sheet animated:YES completion:nil];
}

// Action sheet to pick how often the caches are swept automatically.
// The words the wordmark draws. A field rather than a list: the point of the
// option is that they are the owner's own.
- (void)presentWordmarkTextEditor {
    UIAlertController *box = [UIAlertController
        alertControllerWithTitle:FBPL(@"row.wordmarktext.title")
                         message:FBPL(@"alert.wordmark.message")
                  preferredStyle:UIAlertControllerStyleAlert];

    [box addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.text = FBPWordmarkText();
        field.placeholder = FBPDefaultWordmarkText;
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
        field.returnKeyType = UIReturnKeyDone;
        [field addTarget:self
                      action:@selector(fbpWordmarkFieldChanged:)
            forControlEvents:UIControlEventEditingChanged];
    }];

    __weak UIAlertController *weakBox = box;
    [box addAction:[UIAlertAction actionWithTitle:FBPL(@"common.cancel")
                                            style:UIAlertActionStyleCancel
                                          handler:nil]];
    [box addAction:[UIAlertAction actionWithTitle:FBPL(@"common.ok")
                                            style:UIAlertActionStyleDefault
                                          handler:^(UIAlertAction *action) {
        // Written as typed; an empty field reads back as the default rather
        // than as a bar with no words in it.
        [FBPPrefs.shared setString:weakBox.textFields.firstObject.text
                            forKey:FBPKeyWordmarkText];
        [FBPPrefs.shared commit];
        [self reloadCurrentCategory];
    }]];
    box.view.tintColor = UIColor.systemBlueColor;
    [self presentViewController:box animated:YES completion:nil];
}

/// Held to the limit as the words are typed rather than when they are saved: a
/// field that takes letters and then drops them is the worse surprise.
- (void)fbpWordmarkFieldChanged:(UITextField *)field {
    NSString *typed = field.text;
    if (typed.length <= FBPWordmarkTextLimit) return;
    NSRange cut = [typed rangeOfComposedCharacterSequencesForRange:
                       NSMakeRange(0, FBPWordmarkTextLimit)];
    field.text = [typed substringWithRange:cut];
}

- (void)presentCacheSchedulePicker {
    UIAlertController *sheet = [UIAlertController
        alertControllerWithTitle:FBPL(@"row.cacheschedule.title")
                         message:nil
                  preferredStyle:UIAlertControllerStyleActionSheet];
    FBPCenterAlertText(sheet);

    void (^choose)(NSString *) = ^(NSString *value) {
        [FBPPrefs.shared setString:value forKey:FBPKeyCacheSchedule];
        [FBPPrefs.shared commit];
        [self reloadCurrentCategory];
    };
    NSArray<NSArray<NSString *> *> *choices = @[
        @[ @"24",  FBPL(@"row.cacheschedule.24h") ],
        @[ @"12",  FBPL(@"row.cacheschedule.12h") ],
        @[ @"off", FBPL(@"row.cacheschedule.off") ],
    ];
    for (NSArray<NSString *> *choice in choices) {
        NSString *value = choice.firstObject;
        [sheet addAction:[UIAlertAction actionWithTitle:choice.lastObject
                                                  style:UIAlertActionStyleDefault
                                                handler:^(UIAlertAction *a) { choose(value); }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:FBPL(@"common.cancel")
                                              style:UIAlertActionStyleCancel handler:nil]];
    sheet.view.tintColor = UIColor.systemBlueColor;

    // iPad: anchor the popover to the centre of the screen so it does not crash
    // for want of a source view.
    FBPAnchorSheet(sheet, _sheetAnchor, self);
    [self presentViewController:sheet animated:YES completion:nil];
}

// Action sheet to pick the Facebook Plus unlock method. "Direct" forces the
// reveal gate outright; "Trial" makes the app believe an active trial is running.
- (void)presentPlusModePicker {
    UIAlertController *sheet = [UIAlertController
        alertControllerWithTitle:FBPL(@"row.plusmode.title")
                         message:FBPL(@"row.plusmode.desc")
                  preferredStyle:UIAlertControllerStyleActionSheet];
    FBPCenterAlertText(sheet);

    void (^choose)(NSString *) = ^(NSString *mode) {
        [FBPPrefs.shared setString:mode forKey:FBPKeyMetaPlusMode];
        [FBPPrefs.shared commit];
        [self reloadCurrentCategory];
    };
    [sheet addAction:[UIAlertAction actionWithTitle:FBPL(@"row.plusmode.direct")
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *a) { choose(@"direct"); }]];
    [sheet addAction:[UIAlertAction actionWithTitle:FBPL(@"row.plusmode.trial")
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *a) { choose(@"trial"); }]];
    [sheet addAction:[UIAlertAction actionWithTitle:FBPL(@"common.cancel")
                                              style:UIAlertActionStyleCancel handler:nil]];
    sheet.view.tintColor = UIColor.systemBlueColor;

    // iPad: anchor the popover to the centre of the screen so it does not crash
    // for want of a source view.
    FBPAnchorSheet(sheet, _sheetAnchor, self);
    [self presentViewController:sheet animated:YES completion:nil];
}

// Re-reads the live category (FBPCategories rebuilds each call, so dynamic row
// values like the recorded-line count are recomputed) and reloads the table.
/// The page this screen is showing, found again in a freshly built tree so its
/// rows carry the values they have now. Pages inside pages are searched too:
/// the tab bar's is a row inside Appearance, and looking only at the top level
/// left it redrawing the dictionary it was built with, so a choice was saved
/// and never shown.
static NSDictionary *FBPCategoryWithIcon(NSArray<NSDictionary *> *categories, NSString *icon) {
    for (NSDictionary *category in categories) {
        if ([category[kRowIcon] isEqualToString:icon]) return category;

        NSMutableArray<NSDictionary *> *inside = [NSMutableArray array];
        for (NSDictionary *section in category[kRowCategory]) {
            for (NSDictionary *row in section[kSecRows]) {
                if (row[kRowCategory]) [inside addObject:row];
            }
        }
        NSDictionary *found = FBPCategoryWithIcon(inside, icon);
        if (found) return found;
    }
    return nil;
}

- (void)reloadCurrentCategory {
    NSDictionary *fresh = FBPCategoryWithIcon(FBPCategories(), _category[kRowIcon]);
    if (fresh) {
        _category = fresh;
        _sections = fresh[kRowCategory];
    }
    [self.tableView reloadData];
}

// Re-localize when returning from a pushed page (e.g. the language picker).
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    NSString *icon = _category[kRowIcon];
    for (NSDictionary *category in FBPCategories()) {
        if ([category[kRowIcon] isEqualToString:icon]) {
            _category = category;
            _sections = category[kRowCategory];
            break;
        }
    }
    self.title = _category[kRowTitle];
    [self.tableView reloadData];
}

#pragma mark Actions

// Write the in-memory diagnostic log to a text file and hand it to the share
// sheet, so a bug report can carry it.
- (void)exportLogs {
    if (FBPLogLineCount() == 0) {
        [FBPToastManager.shared showMessage:FBPL(@"toast.logEmpty") success:NO];
        return;
    }
    NSURL *file = FBPLogWriteExportFile();
    if (!file) {
        [FBPToastManager.shared showMessage:FBPL(@"toast.logEmpty") success:NO];
        return;
    }
    UIActivityViewController *share =
        [[UIActivityViewController alloc] initWithActivityItems:@[file] applicationActivities:nil];
    FBPAnchorSheet(share, _sheetAnchor, self);
    [self presentViewController:share animated:YES completion:nil];
}

// The same checks the page shows, as a file: a bug report is easier to read
// than a screenshot, and the JSON keeps the entitlement strings exact.
- (void)exportNotificationReport {
    NSURL *file = [FBPNotifyDiagnostics writeReportFile];
    if (!file) {
        [FBPToastManager.shared showMessage:FBPL(@"toast.notifyExportFailed") success:NO];
        return;
    }
    UIActivityViewController *share =
        [[UIActivityViewController alloc] initWithActivityItems:@[file] applicationActivities:nil];
    FBPAnchorSheet(share, _sheetAnchor, self);
    [self presentViewController:share animated:YES completion:nil];
}

- (void)confirmReset {
    UIAlertController *alert =
        [UIAlertController alertControllerWithTitle:FBPL(@"reset.title")
                                            message:FBPL(@"reset.message")
                                     preferredStyle:UIAlertControllerStyleAlert];
    FBPCenterAlertText(alert);
    [alert addAction:[UIAlertAction actionWithTitle:FBPL(@"common.cancel")
                                              style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:FBPL(@"reset.confirm")
                                              style:UIAlertActionStyleDestructive
                                            handler:^(UIAlertAction *action) {
        [FBPPrefs.shared resetToDefaults];
        [self.tableView reloadData];
        [FBPToastManager.shared showMessage:FBPL(@"toast.settingsReset") success:YES];
    }]];
    alert.view.tintColor = FBPTintColor();
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)clearCache {
    [FBPCacheCleaner clearAllCachesWithCompletion:^(unsigned long long bytesFreed) {
        NSString *msg = bytesFreed > 0
            ? [NSString stringWithFormat:@"%@ (%@)", FBPL(@"toast.cacheCleared"), [FBPCacheCleaner formattedByteSize:bytesFreed]]
            : FBPL(@"toast.cacheCleared");
        [FBPToastManager.shared showMessage:msg success:YES];
    }];
}

@end

#pragma mark - Top-level menu

@interface FBPSettingsMenuController : FBPTableController
@end

@implementation FBPSettingsMenuController {
    NSArray<NSDictionary *> *_categories;
    NSArray<NSArray<NSDictionary *> *> *_sections;  // menu sections of rows
    NSString *_query;                               // live search text, empty when idle
    FBPSearchBar *_search;                          // floats over the list, not inside it
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = FBPL(@"nav.settings");
    self.navigationItem.leftBarButtonItem =
        [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"chevron.left"]
                                         style:UIBarButtonItemStylePlain
                                        target:self action:@selector(dismissSettings)];
    self.navigationItem.leftBarButtonItem.tintColor = FBPTintColor();

    UIEdgeInsets insets = self.tableView.contentInset;
    insets.bottom += FBPSearchBar.reservedHeight;
    self.tableView.contentInset = insets;
    self.tableView.verticalScrollIndicatorInsets = insets;
    self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;

    [self rebuild];
}

/// The bar belongs to the navigation view, not to this screen: a table
/// controller's own view is the table, where a pinned subview is content and
/// scrolls away with it. Installed once the navigation stack exists.
- (void)installSearchBar {
    if (_search) return;
    UIView *host = self.navigationController.view ?: self.view;
    __weak __typeof(self) weakSelf = self;
    _search = [FBPSearchBar barInView:host placeholder:FBPL(@"search.placeholder")];
    _search.onChange = ^(NSString *query) { [weakSelf searchFor:query]; };
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    _search.hidden = YES;
}

- (void)dealloc {
    [_search removeFromSuperview];
}

- (void)searchFor:(NSString *)query {
    if ([query isEqualToString:_query ?: @""]) return;
    _query = query;
    [self rebuild];
    [self.tableView reloadData];
    if (self.tableView.numberOfSections) {
        [self.tableView scrollRectToVisible:CGRectMake(0, 0, 1, 1) animated:NO];
    }
}

/// Every row of every category whose title or description carries the query,
/// each tagged with the page it came from so a tap can land there.
- (void)rebuildSearchResults {
    NSStringCompareOptions options = NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch;
    NSMutableArray *results = [NSMutableArray array];

    for (NSDictionary *category in FBPCategories()) {
        NSString *name = category[kRowTitle];
        if (name.length &&
            [name rangeOfString:_query options:options].location != NSNotFound) {
            [results addObject:@{
                kRowType : kTypeCategory,
                kRowTitle : name,
                kRowDesc : category[kRowDesc] ?: @"",
                kRowIcon : category[kRowIcon] ?: @"gear",
                kRowCategory : category[kRowCategory],
            }];
        }
        for (NSDictionary *section in category[kRowCategory]) {
            for (NSDictionary *row in section[kSecRows]) {
                NSString *title = row[kRowTitle];
                NSString *desc = row[kRowDesc];
                BOOL hit = (title.length &&
                            [title rangeOfString:_query options:options].location != NSNotFound) ||
                           (desc.length &&
                            [desc rangeOfString:_query options:options].location != NSNotFound);
                if (!hit) continue;
                NSMutableDictionary *result = [row mutableCopy];
                result[kRowOwner] = category;
                [results addObject:result];
            }
        }
    }

    _sections = results.count
                    ? @[ results ]
                    : @[ @[ FBPInfoRow(FBPL(@"search.empty"), @"", @"magnifyingglass", nil) ] ];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self installSearchBar];
    _search.hidden = NO;
    [self rebuild];
    [self.tableView reloadData];
}

- (void)rebuild {
    if (_query.length) {
        [self rebuildSearchResults];
        return;
    }
    _categories = FBPCategories();

    NSMutableArray *categoryRows = [NSMutableArray array];
    for (NSDictionary *category in _categories) {
        [categoryRows addObject:@{
            kRowType : kTypeCategory,
            kRowTitle : category[kRowTitle],
            kRowDesc : category[kRowDesc],
            kRowIcon : category[kRowIcon],
            kRowCategory : category[kRowCategory],
        }];
    }

    // Both versions are auto-detected, never hardcoded: Facebook's from the host
    // app's Info.plist (its full FBAppVersion, falling back to the short version),
    // ours from the control file (via the FBP_VERSION macro).
    NSString *fbVersion =
        [NSBundle.mainBundle objectForInfoDictionaryKey:@"FBAppVersion"]
        ?: [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"]
        ?: FBPL(@"common.unknown");
    NSString *plusVersion = FBP_VERSION;

    // The system names itself: iOS, iPadOS, visionOS, tvOS. Taking the name
    // from the device rather than writing one in means the row is right on
    // every platform the app runs on, and the value stays just the number
    // instead of repeating the name beside it.
    NSString *osName = UIDevice.currentDevice.systemName ?: FBPL(@"common.unknown");
    NSString *osTitle = [NSString stringWithFormat:FBPL(@"info.osVersion"), osName];
    NSString *osVersion = UIDevice.currentDevice.systemVersion ?: @"";

    _sections = @[
        categoryRows,
        // One about card: who made it, where to reach it, and the versions and
        // device a bug report needs.
        @[
            FBPInfoRow(FBPL(@"info.developer"), @"S. SHAJON", @"person", nil),
            FBPInfoRow(FBPL(@"info.github"), [FBPUpdateChecker activeGitHubOwner], @"github",
                       [FBPUpdateChecker githubRepoURL]),
            FBPActionRow(kActionContributors, FBPL(@"info.contributors"), nil, @"people", NO),
            FBPInfoRow(FBPL(@"info.telegram"), @"@ReFacebookPlus", @"telegram", kTelegramURL),
            FBPInfoRow(FBPL(@"info.fbPlusVersion"), plusVersion, @"logo", nil),
            FBPInfoRow(FBPL(@"info.fbVersion"), fbVersion, @"facebook", nil),
            FBPInfoRow(osTitle, osVersion, @"gear", nil),
            FBPInfoRow(FBPL(@"info.deviceName"), FBPDeviceDisplayName(), @"iphone", nil),
        ],
        // Several options only take effect on a fresh launch, so this sits right
        // under the info cards as the one-tap way to force-close the app.
        @[
            FBPActionRow(kActionSuspend, FBPL(@"row.suspend.title"), FBPL(@"row.suspend.desc"),
                         @"power", NO),
        ],
    ];
}

- (void)dismissSettings {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return (NSInteger)_sections.count; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)_sections[section].count;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    FBPSettingsCell *cell = [tableView dequeueReusableCellWithIdentifier:kCellIdentifier forIndexPath:indexPath];
    [self configureCell:cell withRow:_sections[indexPath.section][indexPath.row]];
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSDictionary *row = _sections[indexPath.section][indexPath.row];

    if ([row[kRowType] isEqualToString:kTypeCategory]) {
        [self.navigationController pushViewController:
            [[FBPSettingsDetailController alloc] initWithCategory:row] animated:YES];
        return;
    }
    // A result that is not a switch is reached on its own page, where the rest
    // of its section gives it context.
    NSDictionary *owner = row[kRowOwner];
    if (owner && ![row[kRowType] isEqualToString:kTypeSwitch]) {
        [self.navigationController pushViewController:
            [[FBPSettingsDetailController alloc] initWithCategory:owner] animated:YES];
        return;
    }
    if ([row[kRowKey] isEqualToString:kActionSuspend]) {
        [self suspendApp];
        return;
    }
    if ([row[kRowKey] isEqualToString:kActionContributors]) {
        [self.navigationController pushViewController:[[FBPContributorsController alloc] init]
                                             animated:YES];
        return;
    }
    NSString *link = row[kRowLink];
    if (link.length) {
        NSURL *url = [NSURL URLWithString:link];
        if (url) [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
    }
}

/// Force-closes Facebook: suspends it to the background (so it animates away
/// like a normal home-button exit rather than vanishing), then terminates the
/// process. Reopening the app from the home screen gives a clean, fresh launch
/// that applies any options which only take effect at startup.
- (void)suspendApp {
    UIApplication *app = UIApplication.sharedApplication;
    if ([app respondsToSelector:@selector(suspend)]) {
        [app performSelector:@selector(suspend)];
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ exit(0); });
}

@end

#pragma mark - Public entry

@implementation FBPSettingsController

+ (void)presentFromViewController:(UIViewController *)viewController {
    UIViewController *host = viewController ?: [FBPSheetPresenter topViewController];
    while (host.presentedViewController) host = host.presentedViewController;
    if (!host) return;

    FBPSettingsMenuController *menu = [[FBPSettingsMenuController alloc] init];
    UINavigationController *navigation =
        [[UINavigationController alloc] initWithRootViewController:menu];
    navigation.modalPresentationStyle = UIModalPresentationFullScreen;
    navigation.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    // Paint the container black up front so the panel slides in already-dark —
    // otherwise the cards appear a frame before the background fills in.
    navigation.view.backgroundColor = FBPPanelColor();
    [host presentViewController:navigation animated:YES completion:nil];
}

@end
