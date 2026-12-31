// App chrome: settings entry points, tab-bar tracking, launch bootstrap.

#import "FBPlus.h"
#import "FBPPrefs.h"
#import "FBPHeaders.h"
#import "FBPTrace.h"
#import "FBPResources.h"
#import "FBPSettingsController.h"
#import "FBPGlassNavBar.h"
#import "FBPWelcomeController.h"
#import "FBPUpdateChecker.h"
#import "FBPCacheCleaner.h"
#import "FBPSheet.h"
#import "FBPToast.h"

#import <dlfcn.h>
#import <objc/message.h>
#import <objc/runtime.h>

#pragma mark - Settings gesture

@interface FBPSettingsGesture : UILongPressGestureRecognizer
@end
@implementation FBPSettingsGesture
@end

@interface FBPSettingsTarget : NSObject
@end

@implementation FBPSettingsTarget

+ (instancetype)shared {
    static FBPSettingsTarget *shared;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ shared = [[self alloc] init]; });
    return shared;
}

- (void)handleLongPress:(UILongPressGestureRecognizer *)recognizer {
    if (recognizer.state != UIGestureRecognizerStateBegan) return;

    UIImpactFeedbackGenerator *feedback = [[UIImpactFeedbackGenerator alloc]
        initWithStyle:UIImpactFeedbackStyleMedium];
    [feedback impactOccurred];

    [FBPSettingsController presentFromViewController:
        recognizer.view._viewControllerForAncestor];
}

@end

/// Long press on any tab opens settings — the tweak has no home screen icon, so
/// this is the only always-available entry point.
static void FBPAttachSettingsGesture(UIView *view) {
    if (!view) return;
    for (UIGestureRecognizer *recognizer in view.gestureRecognizers) {
        if ([recognizer isKindOfClass:FBPSettingsGesture.class]) return;
    }
    FBPSettingsGesture *gesture =
        [[FBPSettingsGesture alloc] initWithTarget:FBPSettingsTarget.shared
                                            action:@selector(handleLongPress:)];
    gesture.minimumPressDuration = 0.5;
    gesture.cancelsTouchesInView = NO;
    [view addGestureRecognizer:gesture];
}

#pragma mark - Tab bar

%group FBPTabBar

%hook FBTabBarContainerView

- (void)layoutSubviews {
    FBPTraceFire("chrome.FBTabBarContainerView.layoutSubviews");
    %orig;
    FBPAttachSettingsGesture(self);
}

%end

%hook FBTabBarItemDefaultView

- (void)layoutSubviews {
    FBPTraceFire("chrome.FBTabBarItemDefaultView.layoutSubviews");
    %orig;
    FBPAttachSettingsGesture(self);
}

%end

%end // FBPTabBar

#pragma mark - Liquid glass tab bar

// Facebook paints the floating bar's capsule on the view it wraps the bar in:
// that view carries the fill, the hairline border and the corner radius that
// clips whatever sits inside it, so the glass goes there and the capsule shape
// costs nothing. The selection pill behind it is Facebook's own, built when a
// flag of theirs is set, so it is asked for rather than drawn here.
static const NSInteger kFBPTabBarGlassTag = 0x46424C47;
static const NSInteger kFBPTabBarLensTag  = 0x46424C4C;
/// How near the two panes have to be before they melt into one shape.
static const CGFloat kFBPTabBarGlassSpacing = 12;
static const void *kFBPSavedBarFill   = &kFBPSavedBarFill;
static const void *kFBPSavedBarBorder = &kFBPSavedBarBorder;
static const void *kFBPSavedSelectionAlpha = &kFBPSavedSelectionAlpha;

/// Facebook's own selection capsule, which the lens takes the place of and
/// takes its frame from, so the lens follows Facebook's own move and timing
/// rather than a second animation of ours. Measured on device: it is a plain
/// subview of the bar, one item wide, held in an ivar of the bar's own. A bar
/// that stops carrying one keeps its capsule and gets no lens.
static UIView *FBPTabBarSelection(UIView *bar) {
    id found = nil;
    @try {
        found = [bar valueForKey:@"selectionIndicator"];
    } @catch (__unused NSException *exception) {
        return nil;
    }
    UIView *capsule = [found isKindOfClass:UIView.class] ? found : nil;
    return capsule.superview == bar ? capsule : nil;
}

/// How long Facebook takes to move its own capsule, so the lens travels with
/// it rather than on a guess. Its own default where the bar does not say.
static NSTimeInterval FBPTabBarSelectionDuration(UIView *bar) {
    SEL asked = NSSelectorFromString(@"selectionIndicatorAnimationDuration");
    if (![bar respondsToSelector:asked]) return 0.25;
    double given = ((double (*)(id, SEL))objc_msgSend)(bar, asked);
    return (given > 0 && given < 2) ? given : 0.25;
}

/// Glass takes its shape from the corner configuration and ignores
/// layer.cornerRadius, so a glass view shaped the old way stays a rectangle.
static void FBPShapeAsCapsule(UIView *view) {
    Class corners = NSClassFromString(@"UICornerConfiguration");
    SEL capsule = NSSelectorFromString(@"capsuleConfiguration");
    SEL shape = NSSelectorFromString(@"setCornerConfiguration:");
    if (!corners || ![corners respondsToSelector:capsule] ||
        ![view respondsToSelector:shape]) {
        view.layer.cornerRadius = CGRectGetHeight(view.bounds) / 2;
        return;
    }
    id configuration = ((id (*)(id, SEL))objc_msgSend)(corners, capsule);
    ((void (*)(id, SEL, id))objc_msgSend)(view, shape, configuration);
}

/// The second pane: a lens where Facebook's flat capsule was, inside the same
/// container as the bar's own, so the two pull at each other as it moves.
static void FBPApplyTabBarLens(UIView *bar, UIVisualEffectView *glass) {
    UIView *selection = FBPTabBarSelection(bar);
    if (!selection) return;

    UIVisualEffectView *lens =
        (UIVisualEffectView *)[glass.contentView viewWithTag:kFBPTabBarLensTag];
    if (!lens) {
        UIVisualEffect *pane = FBPGlassLensEffect();
        if (!pane) return;
        lens = [[UIVisualEffectView alloc] initWithEffect:pane];
        lens.tag = kFBPTabBarLensTag;
        lens.userInteractionEnabled = NO;
        [glass.contentView addSubview:lens];
    }

    // Saved per capsule, not once: Facebook builds a new one when it rebuilds
    // the bar, and the old one's saved value would not put that one back.
    if (!objc_getAssociatedObject(selection, kFBPSavedSelectionAlpha)) {
        objc_setAssociatedObject(selection, kFBPSavedSelectionAlpha, @(selection.alpha),
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    // Facebook's own capsule gives the frame, so the lens is where the
    // selection already is and moves on Facebook's timing rather than ours.
    selection.alpha = 0;
    CGRect want = [glass.contentView convertRect:selection.bounds fromView:selection];
    if (CGRectEqualToRect(lens.frame, want)) return;

    // Glass that is flexible stretches while its shape is being animated, and
    // not at all when the shape is simply put somewhere else. Laying out once
    // per pass was therefore a lens that arrived without travelling. It is
    // animated across now, over the time Facebook gives its own capsule, which
    // is hidden anyway, so the two cannot be seen disagreeing.
    if (CGRectIsEmpty(lens.frame)) {
        lens.frame = want;
        FBPShapeAsCapsule(lens);
        return;
    }
    [UIView animateWithDuration:FBPTabBarSelectionDuration(bar)
                          delay:0
                        options:UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
        lens.frame = want;
        FBPShapeAsCapsule(lens);
    } completion:nil];
}

static void FBPApplyTabBarGlass(UIView *bar) {
    UIView *capsule = bar.superview;
    if (!capsule) return;
    UIVisualEffectView *glass =
        (UIVisualEffectView *)[capsule viewWithTag:kFBPTabBarGlassTag];

    if (!FBPEnabled(FBPKeyGlassTabBar)) {
        if (!glass) return;
        [glass removeFromSuperview];
        id fill = objc_getAssociatedObject(capsule, kFBPSavedBarFill);
        NSNumber *border = objc_getAssociatedObject(capsule, kFBPSavedBarBorder);
        capsule.backgroundColor = (fill == NSNull.null) ? nil : fill;
        capsule.layer.borderWidth = border.doubleValue;
        UIView *selection = FBPTabBarSelection(bar);
        NSNumber *shown = objc_getAssociatedObject(selection, kFBPSavedSelectionAlpha);
        if (shown) {
            selection.alpha = shown.doubleValue;
            objc_setAssociatedObject(selection, kFBPSavedSelectionAlpha, nil,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        objc_setAssociatedObject(capsule, kFBPSavedBarFill, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(capsule, kFBPSavedBarBorder, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }

    // iOS 26 and later only: below it there is no glass to ask for, and an
    // imitation would read worse than the bar Facebook already draws.
    Class glassClass = NSClassFromString(@"UIGlassEffect");
    if (!glassClass) return;

    SEL pillOnGlass = NSSelectorFromString(@"setUsesLiquidGlassBackground:");
    if ([bar respondsToSelector:pillOnGlass]) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(bar, pillOnGlass, YES);
    }

    if (!glass) {
        // The container is what the two panes merge inside; on its own, glass
        // only frosts. Spacing is the distance at which they melt together, and
        // without one they stack instead, which leaves the lens sampling glass
        // and drawing nothing.
        UIVisualEffect *container = FBPGlassContainerEffect(kFBPTabBarGlassSpacing);
        UIVisualEffect *pane = FBPGlassEffect(nil, YES);
        if (!container || !pane) return;

        objc_setAssociatedObject(capsule, kFBPSavedBarFill,
                                 capsule.backgroundColor ?: (id)NSNull.null,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(capsule, kFBPSavedBarBorder,
                                 @(capsule.layer.borderWidth),
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);

        glass = [[UIVisualEffectView alloc] initWithEffect:container];
        glass.tag = kFBPTabBarGlassTag;
        glass.userInteractionEnabled = NO;
        glass.autoresizingMask =
            UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;

        // The bar's own pane, the full width of the capsule. It is a child of
        // the container rather than the container itself, so the lens has
        // something to merge with.
        UIVisualEffectView *sheet = [[UIVisualEffectView alloc] initWithEffect:pane];
        sheet.autoresizingMask =
            UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [glass.contentView addSubview:sheet];

        [capsule insertSubview:glass atIndex:0];
    }
    glass.frame = capsule.bounds;
    UIView *sheet = glass.contentView.subviews.firstObject;
    sheet.frame = glass.contentView.bounds;
    FBPShapeAsCapsule(sheet);
    capsule.backgroundColor = UIColor.clearColor;
    capsule.layer.borderWidth = 0.0;

    FBPApplyTabBarLens(bar, glass);
}

// iOS 26+ liquid-glass tab bars. The classic FBTabBarContainerView /
// FBTabBarItemDefaultView hooks above still fire on older builds; these cover the
// new floating-pill and native-glass bars that replaced them, so long-press keeps
// working across iOS versions.
%group FBPLiquidTabBar

%hook FBFloatingTabBar

- (void)layoutSubviews {
    FBPTraceFire("chrome.FBFloatingTabBar.layoutSubviews");
    %orig;
    FBPAttachSettingsGesture(self);
    FBPApplyTabBarGlass(self);
}

%end

%hook FBNativeTabBar

- (void)layoutSubviews {
    FBPTraceFire("chrome.FBNativeTabBar.layoutSubviews");
    %orig;
    FBPAttachSettingsGesture(self);
}

%end

%end // FBPLiquidTabBar

#pragma mark - Liquid glass navigation bar

/// Facebook's answer to whether this process may draw glass: iOS 26 and an app
/// that has not opted out of the new design. Without it the capsules are solid.
static BOOL FBPFacebookDrawsGlass(void) {
    BOOL (*enabled)(void) =
        (BOOL (*)(void))dlsym(RTLD_DEFAULT, "METAIsLiquidGlassEnabled");
    return enabled && enabled();
}

@protocol FBPGlassTintable <NSObject>
- (UIColor *)tintColor;
- (void)setTintColor:(UIColor *)tintColor;
@end

/// Only the capsules in the floating nav bar: this view class is Facebook's
/// own and is free to be used, tinted as its owner wants, anywhere else.
static BOOL FBPInsideFloatingNavBar(UIView *view) {
    for (UIView *parent = view.superview; parent; parent = parent.superview) {
        if ([NSStringFromClass(parent.class) isEqualToString:@"FBFloatingNavBarView"]) {
            return YES;
        }
        if ([parent isKindOfClass:UIWindow.class]) break;
    }
    return NO;
}

// Facebook paints these capsules #0C1014 at 0.65 alpha, a black slab over a
// dark feed rather than glass; the tab bar below carries no tint at all, which
// is what Apple's material looks like. Setting the colour alone shows nothing:
// UIKit reads the effect when it is assigned, so it is assigned again.
static void FBPClearGlassTint(UIView *glass) {
    Class glassEffect = objc_getClass("UIGlassEffect");
    if (!glassEffect) return;
    for (UIView *sub in glass.subviews) {
        if (![sub isKindOfClass:UIVisualEffectView.class]) continue;
        UIVisualEffectView *effectView = (UIVisualEffectView *)sub;
        id<FBPGlassTintable> effect = (id<FBPGlassTintable>)effectView.effect;
        if (![effect isKindOfClass:glassEffect] || !effect.tintColor) continue;
        effect.tintColor = nil;
        effectView.effect = (UIVisualEffect *)effect;
        FBPTraceFire("chrome.FBLiquidGlassView.tintCleared");
    }
}

%group FBPGlassNavBar

%hook FBLiquidGlassView

// Re-asserted on layout because the capsules are rebuilt as the bar collapses
// and expands. Cleared only when a tint is there, so re-assigning the effect
// cannot lay out forever.
- (void)layoutSubviews {
    %orig;
    if (!FBPEnabled(FBPKeyGlassNavBar)) return;
    UIView *glass = (UIView *)self;
    if (!FBPInsideFloatingNavBar(glass)) return;
    FBPClearGlassTint(glass);
}

%end

%hook _TtC16FBFloatingNavBar22FBFloatingNavBarConfig

- (id)initWithSession:(id)session hostViewController:(id)host {
    FBPTraceFire("chrome.FBFloatingNavBarConfig.initWithSession");
    if (!session || !FBPEnabled(FBPKeyGlassNavBar) || !FBPFacebookDrawsGlass()) {
        return %orig;
    }
    id standIn = FBPGlassNavBarSession(session);
    id config = %orig(standIn, host);
    BOOL opened = config && FBPGlassNavBarOpen(config, standIn);
    FBPTraceLine(@"glass navigation bar %@ · %@", opened ? @"opened" : @"left shut",
                 NSStringFromClass([host class]));
    return config;
}

%end

%end // FBPGlassNavBar

// The tab bar slides away as the user scrolls; the toast stack follows it so a
// progress pill never sits over content or floats in empty space.
%group FBPTabBarOffset

%hook FBTabBarAndContentViewController

- (void)setTabBarViewOffsetFraction:(double)fraction animationKind:(NSUInteger)kind {
    FBPTraceFire("chrome.FBTabBarAndContentViewController.setTabBarViewOffsetFraction");
    %orig;
    [NSNotificationCenter.defaultCenter
        postNotificationName:FBPTabBarVisibilityDidChangeNotification
                      object:nil
                    userInfo:@{FBPTabBarFractionKey : @(fraction)}];
}

%end

%end // FBPTabBarOffset

#pragma mark - Facebook settings button

/// Facebook's own settings button also offers Facebook Plus settings, so the tweak is
/// reachable from where a user would look for settings anyway.
static void FBPInterceptSettingsButton(UIView *root) {
    UIView *button = nil;
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:root];
    NSInteger visited = 0;
    while (queue.count && visited < 400) {
        UIView *candidate = queue.firstObject;
        [queue removeObjectAtIndex:0];
        visited += 1;
        if ([candidate.accessibilityIdentifier isEqualToString:FBPAXNavSettingsButton]) {
            button = candidate;
            break;
        }
        [queue addObjectsFromArray:candidate.subviews];
    }
    if (button) FBPAttachSettingsGesture(button);
}

#pragma mark - Top "facebook" wordmark

/// Breadth-first search under @c root for the first view the block accepts,
/// bounded so a layout pass never walks an unbounded tree.
static UIView *FBPFirstViewWhere(UIView *root, NSInteger limit,
                                 BOOL (^test)(UIView *candidate)) {
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:root];
    NSInteger visited = 0;
    while (queue.count && visited < limit) {
        UIView *candidate = queue.firstObject;
        [queue removeObjectAtIndex:0];
        visited += 1;
        if (test(candidate)) return candidate;
        [queue addObjectsFromArray:candidate.subviews];
    }
    return nil;
}

/// Is this the top "facebook" wordmark? Two tests, because the bar differs by
/// OS: an accessibility identifier containing "wordmark" (the app ships both
/// "facebook-wordmark" and "fb-nav-header-wordmark", neither translated), or
/// else an image view labelled Facebook and shaped like the wordmark. Neither
/// test alone finds it on both the iOS 18 bar and the newer one.
static BOOL FBPIsWordmarkView(UIView *candidate) {
    NSString *identifier = candidate.accessibilityIdentifier;
    if (identifier.length &&
        [identifier.lowercaseString containsString:@"wordmark"]) {
        return YES;
    }
    if (![candidate isKindOfClass:UIImageView.class]) return NO;
    if (![candidate.accessibilityLabel isEqualToString:@"Facebook"]) return NO;
    CGSize size = candidate.bounds.size;
    return size.width > size.height && size.height > 0 && size.height <= 60;
}

/// What the top bar holds when the wordmark is not in it. Diagnostic builds
/// only, once per launch, for a phone that cannot be attached to.
static void FBPReportWordmarkMiss(UIView *bar) {
    static BOOL reported = NO;
    if (reported) return;
    reported = YES;

    UIView *root = bar.window ?: bar;
    FBPDiag(@"wordmark", @"not found · bar %@ frame=%@ hidden=%d · window=%d",
            NSStringFromClass(bar.class), NSStringFromCGRect(bar.frame),
            bar.hidden, bar.window != nil);

    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:root];
    NSInteger visited = 0;
    NSInteger printed = 0;
    while (queue.count && visited < 1200 && printed < 40) {
        UIView *candidate = queue.firstObject;
        [queue removeObjectAtIndex:0];
        visited += 1;
        [queue addObjectsFromArray:candidate.subviews];

        // Only what could plausibly be the wordmark: something named, or any
        // image view sitting in the top bar's band of the screen.
        BOOL named = candidate.accessibilityIdentifier.length > 0 ||
                     candidate.accessibilityLabel.length > 0;
        BOOL image = [candidate isKindOfClass:UIImageView.class];
        if (!named && !image) continue;
        CGRect inWindow = [candidate convertRect:candidate.bounds toView:nil];
        if (CGRectGetMinY(inWindow) > 160) continue;

        printed += 1;
        FBPDiag(@"wordmark", @"  %@ id=%@ label=%@ frame=%@",
                NSStringFromClass(candidate.class),
                candidate.accessibilityIdentifier ?: @"(nil)",
                candidate.accessibilityLabel ?: @"(nil)",
                NSStringFromCGRect(inWindow));
    }
}

/// Long press on the top "facebook" wordmark opens Facebook Plus settings.
///
/// The wordmark is a decorative @c UIImageView: userInteractionEnabled = NO, no
/// tap action, inside a ComponentKit top bar under FBNavigationBar and wrapped
/// by a plain UIView that does carry interaction. So the gesture goes on that
/// wrapper. The "…view selector" accessibility label older versions matched on
/// does not exist on current builds at all.
///
/// A miss inside the bar widens the search to the whole window rather than
/// giving up: on iOS 26+ the bar still lays out but the wordmark is mounted
/// elsewhere, and this long press is the tweak's main entry point.
///
/// Its own result keeps it off the layout path: while the attached view is
/// still in a window nothing is walked. Only a ComponentKit re-mount costs
/// another walk, and a bar with no wordmark in it is re-examined once a second
/// rather than on every layout pass.
static __weak UIView *gFBPWordmarkTarget = nil;
static __weak UIView *gFBPWordmarkLogo = nil;
static CFAbsoluteTime gFBPWordmarkSearchedAt = 0;

/// Facebook's wordmark is a template IMAGE of its logotype, so "plus" cannot be
/// appended to it, and a label set beside it never matches: two faces, two
/// sizes. Both words are drawn as ONE label instead, in the brand face
/// FBPWordmarkFont gives, with the image left underneath at zero alpha so the
/// bar keeps its layout. The label shrinks itself to the room the bar leaves,
/// which is what keeps it whole on a narrow screen.

static __weak UILabel *gFBPWordmarkLabel = nil;

static void FBPApplyWordmarkPlus(UIView *logo) {
    CGRect box = logo.bounds;
    if (!logo || !logo.superview || box.size.height <= 0) return;

    // Stood down: Facebook's own logotype is left as it is, and the label goes
    // rather than hides, so turning this back on builds a fresh one. The long
    // press belongs to the wrapper, so it is untouched either way.
    if (!FBPEnabled(FBPKeyCustomWordmark)) {
        [gFBPWordmarkLabel removeFromSuperview];
        gFBPWordmarkLabel = nil;
        if (logo.alpha < 1) logo.alpha = 1;
        return;
    }

    // Another tab's title takes this slot, and Facebook says so by hiding the
    // image. The label hangs from an ancestor, so it does not go with it, and
    // the title came out written across (issue #48). Alpha cannot carry this:
    // zeroing it is how the image is replaced.
    if (logo.hidden) {
        gFBPWordmarkLabel.hidden = YES;
        return;
    }
    gFBPWordmarkLabel.hidden = NO;

    // Kept by reference, not looked up under a host: the host it belongs in can
    // change from one pass to the next, and ComponentKit builds a new image
    // view whenever it rebuilds the bar.
    UILabel *mark = gFBPWordmarkLabel;
    if (!mark) {
        mark = [UILabel new];
        mark.userInteractionEnabled = YES;
        mark.adjustsFontSizeToFitWidth = YES;
        mark.minimumScaleFactor = 0.6;
        mark.isAccessibilityElement = YES;
        gFBPWordmarkLabel = mark;
    }

    // Read every pass rather than at creation: the words are the owner's to
    // change, and the label outlives the settings sheet.
    NSString *words = FBPWordmarkText();
    if (![mark.text isEqualToString:words]) {
        mark.text = words;
        mark.accessibilityLabel = words;
    }

    CGFloat high = MAX(24, box.size.height);
    // Fitted, not guessed: the size at which "facebook" alone comes out exactly
    // as wide as the image it covers, so the words keep the size they had.
    CGFloat size = high * 0.8;
    CGFloat drawn = [@"facebook" sizeWithAttributes:
                        @{ NSFontAttributeName: FBPWordmarkFont(size) }].width;
    if (drawn > 0) size = size * box.size.width / drawn;
    if (fabs(mark.font.pointSize - size) > 0.5) mark.font = FBPWordmarkFont(size);
    mark.textColor = logo.tintColor;
    CGFloat wide = ceil([mark sizeThatFits:CGSizeMake(CGFLOAT_MAX, high)].width) + 2;

    // Which way the second word grows. The image is only as wide as "facebook",
    // so the label always overhangs it; in a right-to-left bar the wordmark
    // sits against the trailing edge with the menu button beyond it, and
    // overhanging to the right wrote the words across that button.
    BOOL rightToLeft = logo.effectiveUserInterfaceLayoutDirection ==
                       UIUserInterfaceLayoutDirectionRightToLeft;

    // The view the image sits in is sized to the image, and a touch outside a
    // view never reaches its subviews however they are drawn, so a label hung
    // there answered a press on "facebook" and not on "plus". Hang it from the
    // first ancestor with room for the whole word instead.
    UIView *host = logo.superview;
    for (NSInteger step = 0; step < 5 && host.superview; step++) {
        CGRect at = [logo convertRect:box toView:host];
        BOOL room = rightToLeft ? CGRectGetMaxX(at) - wide >= 0
                                : CGRectGetMinX(at) + wide <= host.bounds.size.width;
        if (room) break;
        host = host.superview;
    }
    if (mark.superview != host) [host addSubview:mark];
    FBPAttachSettingsGesture(mark);
    logo.alpha = 0;

    CGRect at = [logo convertRect:box toView:host];
    CGFloat x = rightToLeft ? CGRectGetMaxX(at) - wide : CGRectGetMinX(at);
    CGRect want = CGRectMake(x, CGRectGetMidY(at) - high / 2, wide, high);
    if (!CGRectEqualToRect(mark.frame, want)) mark.frame = want;

    // Nothing between the label and the bar may clip, or the word is cut off.
    for (UIView *up = host; up && up.bounds.size.height < 90; up = up.superview) {
        if (up.clipsToBounds) up.clipsToBounds = NO;
    }
}

/// Everything the wordmark needs, from whichever path found it: the long press
/// that opens settings belongs to its wrapper, the words to the view itself.
/// Both are idempotent, so a caller never has to ask whether it is the first.
static void FBPAdoptWordmark(UIView *logo) {
    if (!logo) return;
    UIView *target = logo.superview ?: logo;
    target.userInteractionEnabled = YES;
    FBPAttachSettingsGesture(target);
    gFBPWordmarkTarget = target;
    gFBPWordmarkLogo = logo;
    FBPApplyWordmarkPlus(logo);
}

/// Asked on every pass: a tab whose title takes the slot may never reach
/// FBPApplyWordmarkPlus, and the label would stay up over that title.
static void FBPSyncWordmarkVisibility(void) {
    UILabel *mark = gFBPWordmarkLabel;
    if (!mark) return;
    UIView *logo = gFBPWordmarkLogo;
    BOOL show = logo && logo.window && !logo.hidden;
    if (mark.hidden == show) mark.hidden = !show;
}

static void FBPAttachWordmarkGesture(UIView *bar) {
    FBPSyncWordmarkVisibility();

    // Gated on the LOGO, not on the gesture's target: the wrapper outlives the
    // image view it holds, so watching the wrapper meant never looking again.
    UIView *known = gFBPWordmarkLogo;
    if (known && known.window) {
        FBPAdoptWordmark(known);
        return;
    }


    static CFAbsoluteTime first = 0;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (first == 0) first = now;
    // The bar is rebuilt over and over for the first seconds of a launch, so a
    // once-a-second search spends that whole time showing Facebook's own image.
    if (now - gFBPWordmarkSearchedAt < (now - first < 20 ? 0.1 : 1.0)) return;
    gFBPWordmarkSearchedAt = now;

    BOOL (^test)(UIView *) = ^BOOL(UIView *candidate) {
        return FBPIsWordmarkView(candidate);
    };

    BOOL inBar = YES;
    UIView *logo = FBPFirstViewWhere(bar, 600, test);
    if (!logo && bar.window) {
        inBar = NO;
        logo = FBPFirstViewWhere(bar.window, 1200, test);
    }
    if (!logo) {
        FBPReportWordmarkMiss(bar);
        return;
    }

    // The image view is non-interactive; its wrapper carries touches and is sized
    // to the wordmark. Fall back to the image view itself if it has no superview.
    FBPAdoptWordmark(logo);
    UIView *target = gFBPWordmarkTarget;

    static BOOL logged = NO;
    if (!logged) {
        logged = YES;
        FBPTraceLine(@"wordmark attached · %@ · id=%@ · %@",
                     NSStringFromClass(target.class),
                     logo.accessibilityIdentifier ?: @"(nil)",
                     inBar ? @"in bar" : @"elsewhere in window");
    }
}

// Caught the moment Facebook names it, rather than on the next layout pass:
// on iOS 27 the bar lays out before the wordmark is mounted and then not again
// for seconds, so a search driven by layout left the plain image up all that
// time. The name is the only thing the view has at birth; its shape is checked
// a runloop turn later, once it has a frame.
// A runloop turn later, when the view has a superview and a frame to judge.
static void FBPAdoptWordmarkSoon(UIView *view) {
    if (!NSThread.isMainThread) return;
    __weak UIView *weak = view;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIView *logo = weak;
        if (logo.superview && FBPIsWordmarkView(logo)) FBPAdoptWordmark(logo);
    });
}

%group FBPWordmarkBirth

%hook UIView

- (void)setAccessibilityLabel:(NSString *)label {
    %orig;
    if (![label isEqualToString:@"Facebook"] || ![self isKindOfClass:UIImageView.class]) {
        return;
    }
    FBPAdoptWordmarkSoon(self);
}

- (void)setAccessibilityIdentifier:(NSString *)name {
    %orig;
    if (![name.lowercaseString containsString:@"wordmark"]) return;
    FBPAdoptWordmarkSoon(self);
}

%end

%end // FBPWordmarkBirth

#pragma mark - Feeds page title

@interface FBPRichTextProbe : UIView
@property(nonatomic, copy) NSString *text;
@property(nonatomic, strong) UIFont *font;
@end

/// How much bigger than Facebook's own the Feeds title is drawn.
static const CGFloat kFBPFeedsTitleGrowth = 1.2;

/// Held so the bar is not searched again while the same title is still up.
static __weak UIView *gFBPFeedsTitle = nil;

/// The size Facebook gave the title, kept from the first sighting: after one
/// pass its own font no longer says what that was. A re-mounted title is a new
/// object carrying no note, so it is read again.
static const void *kFBPFeedsTitleBaseKey = &kFBPFeedsTitleBaseKey;

static CGFloat FBPFeedsTitleBaseSize(UIView *title, UIFont *font) {
    NSNumber *base = objc_getAssociatedObject(title, kFBPFeedsTitleBaseKey);
    if (!base) {
        base = @(font.pointSize);
        objc_setAssociatedObject(title, kFBPFeedsTitleBaseKey, base,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return base.doubleValue;
}

/// Whether the page under this bar is the Feeds page, which is the only title
/// grown. Both ways in reach it through the same container.
static BOOL FBPBarShowsFeedsPage(UIView *bar) {
    Class feeds = objc_getClass("FBNewsFeedViewControllerContainer");
    UIResponder *responder = bar.nextResponder;
    while (responder && ![responder isKindOfClass:UIViewController.class]) {
        responder = responder.nextResponder;
    }
    if (!feeds || ![responder respondsToSelector:@selector(topViewController)]) return NO;

    UIViewController *top = [(UINavigationController *)responder topViewController];
    for (UIViewController *child in top.childViewControllers) {
        if ([child isKindOfClass:feeds]) return YES;
    }
    return NO;
}

/// ComponentKit gives this view exactly the room Facebook's own size needs, so a
/// bigger font alone leaves the words nowhere to go and the title draws nothing.
/// The box grows with the font, around the centre the bar put it on, which is
/// also what makes the pass safe to repeat.
static BOOL FBPGrowFeedsTitle(UIView *bar) {
    if (!FBPBarShowsFeedsPage(bar)) return NO;

    FBPRichTextProbe *title = (FBPRichTextProbe *)gFBPFeedsTitle;
    if (!title.superview || title.window != bar.window) {
        Class rich = objc_getClass("FBRichTextComponentView");
        title = (FBPRichTextProbe *)FBPFirstViewWhere(bar, 120, ^BOOL(UIView *candidate) {
            return rich && [candidate isKindOfClass:rich] &&
                   [(FBPRichTextProbe *)candidate text].length > 0;
        });
        gFBPFeedsTitle = title;
    }
    // Page up, title not mounted yet: worth asking again shortly.
    if (![title respondsToSelector:@selector(setFont:)] || !title.font) return YES;

    CGFloat size = FBPFeedsTitleBaseSize(title, title.font) * kFBPFeedsTitleGrowth;
    UIFont *grown = [title.font fontWithSize:size];
    CGSize need = [title.text sizeWithAttributes:@{ NSFontAttributeName: grown }];
    CGFloat wide = ceil(need.width) + 2;
    CGFloat high = ceil(need.height);

    CGRect box = title.frame;
    CGRect want = CGRectMake(CGRectGetMidX(box) - wide / 2,
                             CGRectGetMidY(box) - high / 2, wide, high);
    BOOL already = CGRectEqualToRect(box, want) && fabs(title.font.pointSize - size) <= 0.5;
    if (!already) {
        title.frame = want;
        title.font = grown;
    }
    return !already;
}

/// Found again each time: the page can arrive before the bar that carries it.
static UIView *FBPNavigationBarIn(UIWindow *window) {
    Class bar = objc_getClass("FBNavigationBar");
    if (!bar || !window) return nil;
    return FBPFirstViewWhere(window, 400, ^BOOL(UIView *candidate) {
        return [candidate isKindOfClass:bar];
    });
}

/// How long to keep asking, and how often.
static const NSTimeInterval kFBPFeedsTitleWait = 0.1;
static const NSInteger kFBPFeedsTitleTries = 30;

/// After the pass, never inside it: the title is mounted by a ComponentKit view
/// that is a SUBVIEW of the bar, so its own layout runs after the bar's and puts
/// back anything written from there. Then a short chain, because at launch the
/// bar lays out while Home is still up and does not lay out again for seconds,
/// which left the title at Facebook's size all that time. It stops as soon as a
/// pass finds the title already as asked, so it also confirms the change stuck.
static BOOL gFBPFeedsTitlePending = NO;

static void FBPGrowFeedsTitleStep(UIWindow *window, NSInteger triesLeft, BOOL wait) {
    if (gFBPFeedsTitlePending || !window || !NSThread.isMainThread) return;
    gFBPFeedsTitlePending = YES;

    __weak UIWindow *weakWindow = window;
    void (^attempt)(void) = ^{
        gFBPFeedsTitlePending = NO;
        UIWindow *live = weakWindow;
        UIView *bar = FBPNavigationBarIn(live);
        if (!bar || !FBPGrowFeedsTitle(bar) || triesLeft <= 0) return;
        FBPGrowFeedsTitleStep(live, triesLeft - 1, YES);
    };

    if (!wait) {
        dispatch_async(dispatch_get_main_queue(), attempt);
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kFBPFeedsTitleWait * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), attempt);
}

static void FBPGrowFeedsTitleSoon(UIWindow *window) {
    FBPGrowFeedsTitleStep(window, kFBPFeedsTitleTries, NO);
}

// What starts the work at launch: the bar's own layout runs before this page.
%group FBPFeedsTitle

%hook FBNewsFeedViewControllerContainer

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    FBPGrowFeedsTitleSoon(((UIViewController *)self).viewIfLoaded.window);
}

%end

%end // FBPFeedsTitle

%group FBPNavLogo

%hook FBNavigationBar

- (void)layoutSubviews {
    FBPTraceFire("chrome.FBNavigationBar.layoutSubviews");
    %orig;
    // FBNavigationBar is not declared as a UIView subclass in the tweak's
    // headers, so cast to reach the view-tree helpers. The hook also runs for the
    // KVO subclass (NSKVONotifying_FBNavigationBar), the live instance on device.
    FBPAttachWordmarkGesture((UIView *)self);
    FBPGrowFeedsTitleSoon(((UIView *)self).window);
}

%end

%end // FBPNavLogo

// The app header on newer builds. FBNavigationBar still lays out there, but the
// header the user sees — and the one the wordmark is mounted under — is this
// view, so it drives the search too rather than relying on the other bar's
// layout happening to coincide.
%group FBPNavLogoMovable

%hook FBMovableNavigationBarView

- (void)layoutSubviews {
    FBPTraceFire("chrome.FBMovableNavigationBarView.layoutSubviews");
    %orig;
    FBPAttachWordmarkGesture(self);
}

%end

%end // FBPNavLogoMovable

#pragma mark - Launch bootstrap

%group FBPAppDelegate

%hook FBBaseAppDelegate

- (BOOL)application:(UIApplication *)application
    didFinishLaunchingWithOptions:(NSDictionary *)options {
    FBPTraceFire("chrome.FBBaseAppDelegate.application");

    // Before %orig, not after: the sweep has to finish before Facebook opens
    // its feed and session stores, or it deletes what they are already reading
    // and the feed fails a page or two in. It stages rather than unlinks, so
    // the wait here is a handful of renames, and it decides for itself whether
    // the user's schedule has one owed.
    [FBPCacheCleaner clearCachesAtLaunchIfDue];

    BOOL result = %orig;

    [FBPWelcomeController presentIfNeeded];

    // Check GitHub for a newer release a few seconds in, once the UI has settled
    // (silent unless a newer version the user hasn't seen is available).
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [FBPUpdateChecker checkOnLaunch];
    });

    // Facebook's chrome is not up yet at this point; give it a moment before
    // looking for the settings button.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        UIWindow *window = [FBPToastWindow appKeyWindow];
        if (window) FBPInterceptSettingsButton(window);
    });

    return result;
}

%end

%end // FBPAppDelegate

#pragma mark - Init

void FBPInitChromeHooks(void) {
    if (objc_getClass("FBTabBarContainerView") ||
        objc_getClass("FBTabBarItemDefaultView")) {
        FBP_ONCE(gTabBar) { %init(FBPTabBar); }
    }

    // iOS 26+ liquid-glass tab bars (present alongside or instead of the classic
    // ones depending on the OS version).
    if (objc_getClass("FBFloatingTabBar") || objc_getClass("FBNativeTabBar")) {
        FBP_ONCE(gLiquidTabBar) { %init(FBPLiquidTabBar); }
    }

    if (objc_getClass("_TtC16FBFloatingNavBar22FBFloatingNavBarConfig")) {
        FBP_ONCE(gGlassNavBar) { %init(FBPGlassNavBar); }
    }

    // The offset selector lives on the container controller, not FBTabBar.
    if (objc_getClass("FBTabBarAndContentViewController")) {
        FBP_ONCE(gTabBarOffset) { %init(FBPTabBarOffset); }
    }

    if (objc_getClass("FBBaseAppDelegate")) {
        FBP_ONCE(gAppDelegate) { %init(FBPAppDelegate); }
    }

    // Long-press the top "facebook" wordmark to open Facebook Plus settings. The
    // wordmark is a ComponentKit image view inside FBNavigationBar, so re-scan on
    // that bar's layout (it also fires for the NSKVONotifying_ KVO subclass).
    if (objc_getClass("FBNavigationBar")) {
        FBP_ONCE(gNavLogo) { %init(FBPNavLogo); }
    }

    if (objc_getClass("FBMovableNavigationBarView")) {
        FBP_ONCE(gNavLogoMovable) { %init(FBPNavLogoMovable); }
    }

    if (objc_getClass("FBNewsFeedViewControllerContainer")) {
        FBP_ONCE(gFeedsTitle) { %init(FBPFeedsTitle); }
    }

    // No class of Facebook's to gate on: the hook is on UIView, and the name it
    // watches for is the wordmark's own.
    FBP_ONCE(gWordmarkBirth) { %init(FBPWordmarkBirth); }

    // The bar does not always lay out again when the settings sheet goes, so
    // words changed there are drawn on the change itself.
    FBP_ONCE(gWordmarkWatch) {
        [NSNotificationCenter.defaultCenter
            addObserverForName:FBPSettingsDidChangeNotification
                        object:nil
                         queue:NSOperationQueue.mainQueue
                    usingBlock:^(NSNotification *note) {
                        UIView *logo = gFBPWordmarkLogo;
                        if (logo.window) FBPApplyWordmarkPlus(logo);
                    }];
    }
}
