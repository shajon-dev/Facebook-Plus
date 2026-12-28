#import "FBPGlass.h"
#import "FBPResources.h"

#import <objc/runtime.h>

/// The corner iOS 26 gives an inset-grouped section, which clips the rows drawn
/// over the pane.
static const CGFloat kSectionRadius = 26.0;

BOOL FBPGlassAvailable(void) {
    return NSClassFromString(@"UIGlassEffect") != nil;
}

BOOL FBPInstallGlass(UIView *host, UIColor *tint) {
    UIVisualEffect *effect = FBPGlassEffect(tint, NO);
    if (!effect) return NO;

    UIVisualEffectView *glass = [[UIVisualEffectView alloc] initWithEffect:effect];
    glass.userInteractionEnabled = NO;
    glass.translatesAutoresizingMaskIntoConstraints = NO;
    glass.layer.cornerRadius = host.layer.cornerRadius;
    glass.layer.cornerCurve = kCACornerCurveContinuous;
    glass.layer.maskedCorners = host.layer.maskedCorners;
    glass.clipsToBounds = YES;
    [host insertSubview:glass atIndex:0];
    [NSLayoutConstraint activateConstraints:@[
        [glass.topAnchor constraintEqualToAnchor:host.topAnchor],
        [glass.bottomAnchor constraintEqualToAnchor:host.bottomAnchor],
        [glass.leadingAnchor constraintEqualToAnchor:host.leadingAnchor],
        [glass.trailingAnchor constraintEqualToAnchor:host.trailingAnchor],
    ]];
    return YES;
}

UINavigationBarAppearance *FBPNavigationAppearance(CGFloat titleSize) {
    UINavigationBarAppearance *appearance = [[UINavigationBarAppearance alloc] init];
    if (FBPGlassAvailable()) {
        // No fill at all: iOS 26 fades the list out beneath a clear bar itself,
        // and any colour set here switches that off.
        [appearance configureWithTransparentBackground];
    } else {
        [appearance configureWithOpaqueBackground];
        appearance.backgroundColor = FBPPanelColor();
    }
    appearance.shadowColor = UIColor.clearColor;
    appearance.titleTextAttributes = @{
        NSForegroundColorAttributeName : FBPIconColor(),
        NSFontAttributeName : FBPFont(titleSize, UIFontWeightSemibold),
    };
    return appearance;
}

#pragma mark - Card tables

/// Glass over flat black has nothing to bend and reads as a grey card, so the
/// panel carries the welcome screen's deep blue fading to black. FBP-prefixed,
/// and its own layer class, so OLED leaves it alone.
@interface FBPGlassPanel : UIView
@end

@implementation FBPGlassPanel

+ (Class)layerClass { return CAGradientLayer.class; }

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        CAGradientLayer *gradient = (CAGradientLayer *)self.layer;
        gradient.colors = @[
            (id)[UIColor colorWithRed:0.09 green:0.15 blue:0.28 alpha:1.0].CGColor,
            (id)[UIColor colorWithRed:0.03 green:0.05 blue:0.10 alpha:1.0].CGColor,
            (id)UIColor.blackColor.CGColor,
        ];
        gradient.locations = @[@0.0, @0.55, @1.0];
    }
    return self;
}

@end

UIColor *FBPRowColor(void) {
    return FBPGlassAvailable() ? UIColor.clearColor : FBPCardColor();
}

void FBPInstallPanel(UITableView *table) {
    table.backgroundColor = FBPPanelColor();
    UIView *panel;
    if (FBPGlassAvailable()) {
        panel = [[FBPGlassPanel alloc] init];
        // UITableView files its cells at the back of its own subviews, so the
        // order here is held by depth instead: panel, panes, rows.
        panel.layer.zPosition = -2.0;
    } else {
        panel = [[UIView alloc] init];
        panel.backgroundColor = FBPPanelColor();
    }
    table.backgroundView = panel;
}

static const void *kFBPPanes = &kFBPPanes;

static UIVisualEffectView *FBPMakePane(UITableView *table) {
    UIVisualEffectView *pane =
        [[UIVisualEffectView alloc] initWithEffect:FBPGlassEffect(nil, NO)];
    pane.userInteractionEnabled = NO;
    pane.clipsToBounds = YES;
    pane.layer.cornerRadius = kSectionRadius;
    pane.layer.cornerCurve = kCACornerCurveContinuous;
    pane.layer.zPosition = -1.0;
    [table insertSubview:pane atIndex:0];
    return pane;
}

/// The rows of one section, without the header and footer around them.
static CGRect FBPSectionRowsRect(UITableView *table, NSInteger section, CGRect column) {
    NSInteger rows = [table numberOfRowsInSection:section];
    if (rows < 1) return CGRectNull;
    CGRect first = [table rectForRowAtIndexPath:
        [NSIndexPath indexPathForRow:0 inSection:section]];
    CGRect last = [table rectForRowAtIndexPath:
        [NSIndexPath indexPathForRow:rows - 1 inSection:section]];
    CGFloat top = CGRectGetMinY(first);
    return CGRectMake(CGRectGetMinX(column), top, CGRectGetWidth(column),
                      CGRectGetMaxY(last) - top);
}

void FBPLayoutGlassCards(UITableView *table) {
    if (!FBPGlassAvailable()) return;
    NSMutableArray<UIVisualEffectView *> *panes =
        objc_getAssociatedObject(table, kFBPPanes);
    if (!panes) {
        panes = [NSMutableArray array];
        objc_setAssociatedObject(table, kFBPPanes, panes,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    // A mounted cell is the one place the section inset can be read exactly.
    UITableViewCell *cell = table.visibleCells.firstObject;
    NSInteger sections = cell ? table.numberOfSections : 0;
    [UIView performWithoutAnimation:^{
        for (NSInteger section = 0; section < sections; section++) {
            CGRect rect = FBPSectionRowsRect(table, section, cell.frame);
            if ((NSUInteger)section == panes.count) [panes addObject:FBPMakePane(table)];
            UIVisualEffectView *pane = panes[(NSUInteger)section];
            pane.hidden = CGRectIsNull(rect);
            if (!pane.hidden && !CGRectEqualToRect(pane.frame, rect)) pane.frame = rect;
        }
        for (NSUInteger spare = (NSUInteger)sections; spare < panes.count; spare++) {
            panes[spare].hidden = YES;
        }
    }];
}

#pragma mark - Pinned bars

void FBPInsetUnderGlassBar(UIScrollView *scroll, UIView *bar) {
    if (!FBPGlassAvailable()) return;
    CGFloat covered = CGRectGetMaxY(scroll.frame) - CGRectGetMinY(bar.frame);
    UIEdgeInsets insets = UIEdgeInsetsMake(0, 0, MAX(covered, 0.0), 0);
    if (UIEdgeInsetsEqualToEdgeInsets(scroll.contentInset, insets)) return;
    scroll.contentInset = insets;
    scroll.verticalScrollIndicatorInsets = insets;
}
