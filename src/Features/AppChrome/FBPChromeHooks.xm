// App chrome: settings entry points, tab-bar tracking, launch bootstrap.

#import "FBPlus.h"
#import "FBPPrefs.h"
#import "FBPHeaders.h"
#import "FBPTrace.h"
#import "FBPResources.h"
#import "FBPSettingsController.h"
#import "FBPWelcomeController.h"
#import "FBPUpdateChecker.h"
#import "FBPCacheCleaner.h"
#import "FBPSheet.h"
#import "FBPToast.h"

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
static const void *kFBPSavedBarFill   = &kFBPSavedBarFill;
static const void *kFBPSavedBarBorder = &kFBPSavedBarBorder;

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
        UIVisualEffect *effect = [[glassClass alloc] init];
        if (![effect isKindOfClass:UIVisualEffect.class]) return;
        objc_setAssociatedObject(capsule, kFBPSavedBarFill,
                                 capsule.backgroundColor ?: (id)NSNull.null,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(capsule, kFBPSavedBarBorder,
                                 @(capsule.layer.borderWidth),
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        glass = [[UIVisualEffectView alloc] initWithEffect:effect];
        glass.tag = kFBPTabBarGlassTag;
        glass.userInteractionEnabled = NO;
        glass.autoresizingMask =
            UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [capsule insertSubview:glass atIndex:0];
    }
    glass.frame = capsule.bounds;
    capsule.backgroundColor = UIColor.clearColor;
    capsule.layer.borderWidth = 0.0;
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
#if FBP_DIAG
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
#endif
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
static CFAbsoluteTime gFBPWordmarkSearchedAt = 0;

static void FBPAttachWordmarkGesture(UIView *bar) {
    UIView *attached = gFBPWordmarkTarget;
    if (attached && attached.window) return;

    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (now - gFBPWordmarkSearchedAt < 1.0) return;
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
    UIView *target = logo.superview ?: logo;
    target.userInteractionEnabled = YES;
    FBPAttachSettingsGesture(target);
    gFBPWordmarkTarget = target;

    static BOOL logged = NO;
    if (!logged) {
        logged = YES;
        FBPTraceLine(@"wordmark attached · %@ · id=%@ · %@",
                     NSStringFromClass(target.class),
                     logo.accessibilityIdentifier ?: @"(nil)",
                     inBar ? @"in bar" : @"elsewhere in window");
    }
}

%group FBPNavLogo

%hook FBNavigationBar

- (void)layoutSubviews {
    FBPTraceFire("chrome.FBNavigationBar.layoutSubviews");
    %orig;
    // FBNavigationBar is not declared as a UIView subclass in the tweak's
    // headers, so cast to reach the view-tree helpers. The hook also runs for the
    // KVO subclass (NSKVONotifying_FBNavigationBar), the live instance on device.
    FBPAttachWordmarkGesture((UIView *)self);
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
}
