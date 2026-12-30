// The "Update your iPhone" screen Facebook puts in front of the app, and the
// softer "Security alert" version of it.
//
// The screen itself is drawn from the server: read off a phone that was
// showing one, it is a Bloks screen whose module is
// com.bloks.www.qp.nxx.ios_os_update, so nothing of its wording is in the app
// to match on. The decision to show it is Facebook's own, and the app carries
// a filter for it per surface, named after the mobile config keys behind it.
//
// Both roads are closed: the filters answer that this phone is not eligible,
// and a screen that names itself as that module is taken away where it is
// drawn, for a road the filters do not cover.

#import "FBPlus.h"
#import "FBPPrefs.h"
#import "FBPTrace.h"

#import <UIKit/UIKit.h>

static NSString *const kOSUpdateModule = @"com.bloks.www.qp.nxx.ios_os_update";

@interface FBPBloksScreenProbe : UIViewController
- (NSString *)analyticsModule;
@end

static BOOL FBPIsOSUpdateScreen(UIViewController *screen) {
    if (![screen respondsToSelector:@selector(analyticsModule)]) return NO;
    NSString *module = [(FBPBloksScreenProbe *)screen analyticsModule];
    return [module isKindOfClass:NSString.class] &&
           [module isEqualToString:kOSUpdateModule];
}

/// Facebook's own navigation stack is not a UINavigationController, so the one
/// holding the screen is known by what it answers to rather than by its class.
static UIViewController *FBPStackHolding(UIViewController *screen) {
    for (UIViewController *above = screen; above; above = above.parentViewController) {
        UIViewController *parent = above.parentViewController;
        if ([parent respondsToSelector:@selector(popViewControllerAnimated:)] &&
            [parent respondsToSelector:@selector(viewControllers)]) return parent;
    }
    return nil;
}

/// Pushed over something, it is popped; presented on its own, the presentation
/// goes; and where it arrived in a window of its own, which is how a screen
/// that blocks the whole app arrives, the window is hidden. Never animated:
/// the screen is not meant to be seen at all.
static void FBPCloseOSUpdateScreen(UIViewController *screen) {
    UINavigationController *stack = (UINavigationController *)FBPStackHolding(screen);
    if (stack.viewControllers.count > 1) {
        [stack popViewControllerAnimated:NO];
        return;
    }
    if (screen.presentingViewController) {
        [screen dismissViewControllerAnimated:NO completion:nil];
        return;
    }
    UIWindow *window = screen.viewIfLoaded.window;
    if (window && !window.hidden) window.hidden = YES;
}

/// YES where the screen was the nag and has been taken away, so the caller
/// knows to leave Facebook's own work undone.
static BOOL FBPCloseIfOSUpdate(UIViewController *screen) {
    if (!FBPEnabled(FBPKeyNoOSUpdateNag) || !FBPIsOSUpdateScreen(screen)) return NO;
    FBPTraceFire("update.osNag.screen.closed");
    FBPCloseOSUpdateScreen(screen);
    return YES;
}

%group FBPOSUpdateNagFilters

%hook FBQuickPromotionFBOSUpgradeInterstitialFilter

- (BOOL)passesFilterWithEligibilityContext:(id)eligibility
                            triggerContext:(id)trigger
                             withDebugInfo:(id *)debug
                              forPromotion:(id)promotion {
    if (!FBPEnabled(FBPKeyNoOSUpdateNag)) return %orig;
    FBPTraceFire("update.osNag.interstitial.refused");
    return NO;
}

%end

%hook FBQuickPromotionFBOSUpgradeMegaphoneFilter

- (BOOL)passesFilterWithEligibilityContext:(id)eligibility
                            triggerContext:(id)trigger
                             withDebugInfo:(id *)debug
                              forPromotion:(id)promotion {
    if (!FBPEnabled(FBPKeyNoOSUpdateNag)) return %orig;
    FBPTraceFire("update.osNag.megaphone.refused");
    return NO;
}

%end

%end // FBPOSUpdateNagFilters

// Both kinds of Bloks screen: one built from a query, one built from a screen
// id. Either can carry the nag, and each is asked twice, because a screen does
// not always name its module before its content has arrived.
%group FBPOSUpdateNagScreen

%hook FBBloksScreenQueryViewController

- (void)viewDidLoad {
    %orig;
    FBPCloseIfOSUpdate((UIViewController *)self);
}

// Nothing of Facebook's runs for a screen that is going: an impression it
// never showed is not one to count.
- (void)viewDidAppear:(BOOL)animated {
    if (FBPCloseIfOSUpdate((UIViewController *)self)) return;
    %orig;
}

%end

%hook FBBloksViewControllerImpl

- (void)viewDidLoad {
    %orig;
    FBPCloseIfOSUpdate((UIViewController *)self);
}

- (void)viewDidAppear:(BOOL)animated {
    if (FBPCloseIfOSUpdate((UIViewController *)self)) return;
    %orig;
}

%end

%end // FBPOSUpdateNagScreen

void FBPInitOSUpdateNagHooks(void) {
    SEL passes = @selector(passesFilterWithEligibilityContext:
                               triggerContext:withDebugInfo:forPromotion:);
    Class interstitial = objc_getClass("FBQuickPromotionFBOSUpgradeInterstitialFilter");
    Class megaphone = objc_getClass("FBQuickPromotionFBOSUpgradeMegaphoneFilter");
    if ([interstitial instancesRespondToSelector:passes] &&
        [megaphone instancesRespondToSelector:passes]) {
        FBP_ONCE(gOSUpdateNagFilters) { %init(FBPOSUpdateNagFilters); }
    } else {
        FBPLogOnce(@"os update nag: upgrade filters not found — promotion not refused");
    }

    Class screen = objc_getClass("FBBloksScreenQueryViewController");
    Class plain = objc_getClass("FBBloksViewControllerImpl");
    if ([screen instancesRespondToSelector:@selector(analyticsModule)] &&
        [plain instancesRespondToSelector:@selector(analyticsModule)]) {
        FBP_ONCE(gOSUpdateNagScreen) { %init(FBPOSUpdateNagScreen); }
    } else {
        FBPLogOnce(@"os update nag: bloks screen not found — screen not closed");
    }
}
