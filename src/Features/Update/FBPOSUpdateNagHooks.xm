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
//
// The filters only reach the screen a signed-in phone is shown. Facebook's
// promotion coordinator is only ever built with a session, so the screen that
// blocks the login itself is fetched without one and no filter is consulted;
// closing it where it is drawn is the only road left. It has more than one
// host, and a host that cannot name its module cannot be matched at all, so
// every module seen is written to the log once.

#import "FBPlus.h"
#import "FBPPrefs.h"
#import "FBPTrace.h"

#import <UIKit/UIKit.h>
#import <objc/message.h>

static NSString *const kOSUpdateModule = @"com.bloks.www.qp.nxx.ios_os_update";

@interface FBPBloksScreenProbe : UIViewController
- (NSString *)analyticsModule;
@end

static NSString *FBPScreenModule(UIViewController *screen) {
    if (![screen respondsToSelector:@selector(analyticsModule)]) return nil;
    NSString *module = [(FBPBloksScreenProbe *)screen analyticsModule];
    return [module isKindOfClass:NSString.class] && module.length ? module : nil;
}

/// The module names are the server's, not the app's, so the only way to learn
/// the one a new screen carries is to read it off a phone that is showing it.
/// One line per host and module, which is a few dozen lines in a long session.
static void FBPNoteBloksScreen(UIViewController *screen, NSString *module) {
    static NSMutableSet<NSString *> *seen;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ seen = [NSMutableSet set]; });

    NSString *line = [NSString stringWithFormat:@"%@ · %@",
                      NSStringFromClass(screen.class), module];
    @synchronized (seen) {
        if ([seen containsObject:line]) return;
        [seen addObject:line];
    }
    FBPDiag(@"osnag", @"bloks screen: %@", line);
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
    if (!FBPEnabled(FBPKeyNoOSUpdateNag)) return NO;
    NSString *module = FBPScreenModule(screen);
    if (!module) return NO;
    if (![module isEqualToString:kOSUpdateModule]) {
        FBPNoteBloksScreen(screen, module);
        return NO;
    }
    FBPTraceFire("update.osNag.screen.closed");
    FBPCloseOSUpdateScreen(screen);
    return YES;
}

/// Facebook asks its own override table about a filter before running it:
/// 0 is no override, 1 always passes, 2 always fails. Read out of the table
/// its own -overrideStringWithEnum: indexes.
static const int kFilterAlwaysFail = 2;

/// The keys of the two upgrade filters, asked of the filters themselves: the
/// strings live in a table Facebook builds, not in the code, so naming them
/// here would be writing down a guess.
static NSSet<NSString *> *FBPOSUpgradeFilterKeys(void) {
    static NSSet *keys;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableSet *found = [NSMutableSet set];
        for (NSString *name in @[ @"FBQuickPromotionFBOSUpgradeInterstitialFilter",
                                  @"FBQuickPromotionFBOSUpgradeMegaphoneFilter" ]) {
            Class filter = objc_getClass(name.UTF8String);
            if (![filter respondsToSelector:@selector(filterTypeKey)]) continue;
            id key = ((id (*)(id, SEL))objc_msgSend)(filter, @selector(filterTypeKey));
            if ([key isKindOfClass:NSString.class]) [found addObject:key];
        }
        keys = found;
    });
    return keys;
}

static BOOL FBPIsOSUpgradeFilterKey(id key) {
    return [key isKindOfClass:NSString.class] &&
           [FBPOSUpgradeFilterKeys() containsObject:key];
}

// The override is asked for before the filter is, and a promotion carrying
// the filter is refused without it running, on both the old path and the V2
// one, so neither has to be the one in use.
%group FBPOSUpdateNagOverrides

%hook FBQuickPromotionFiltersHelper

- (int)filterOverrideForFilterTypeKey:(id)key {
    if (!FBPEnabled(FBPKeyNoOSUpdateNag) || !FBPIsOSUpgradeFilterKey(key)) return %orig;
    FBPTraceFire("update.osNag.filterOverride.failed");
    return kFilterAlwaysFail;
}

%end

%hook QPContextualFilterHelperV2

- (int)filterOverrideForFilterTypeKey:(id)key {
    if (!FBPEnabled(FBPKeyNoOSUpdateNag) || !FBPIsOSUpgradeFilterKey(key)) return %orig;
    FBPTraceFire("update.osNag.filterOverrideV2.failed");
    return kFilterAlwaysFail;
}

%end

%end // FBPOSUpdateNagOverrides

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

// The other screen hosts that answer for their own module. Only the selectors
// each class implements are taken: a hook on an inherited one would add a
// method the class never had.

%hook BKScreenViewController

- (void)viewDidLoad {
    %orig;
    FBPCloseIfOSUpdate((UIViewController *)self);
}

- (void)viewDidAppear:(BOOL)animated {
    if (FBPCloseIfOSUpdate((UIViewController *)self)) return;
    %orig;
}

%end

%hook BKCdsScreenViewController

- (void)viewDidLoad {
    %orig;
    FBPCloseIfOSUpdate((UIViewController *)self);
}

- (void)viewDidAppear:(BOOL)animated {
    if (FBPCloseIfOSUpdate((UIViewController *)self)) return;
    %orig;
}

%end

%hook FBQuickPromotionInterstitialViewController

- (void)viewDidLoad {
    %orig;
    FBPCloseIfOSUpdate((UIViewController *)self);
}

- (void)viewDidAppear:(BOOL)animated {
    if (FBPCloseIfOSUpdate((UIViewController *)self)) return;
    %orig;
}

%end

%hook BKGenericScreenQueryController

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

    SEL override = @selector(filterOverrideForFilterTypeKey:);
    Class helper = objc_getClass("FBQuickPromotionFiltersHelper");
    Class helperV2 = objc_getClass("QPContextualFilterHelperV2");
    if ([helper instancesRespondToSelector:override] &&
        [helperV2 instancesRespondToSelector:override]) {
        FBP_ONCE(gOSUpdateNagOverrides) { %init(FBPOSUpdateNagOverrides); }
    } else {
        FBPLogOnce(@"os update nag: filter override not found — filters still run");
    }

    NSArray<NSString *> *hosts = @[ @"FBBloksScreenQueryViewController",
                                    @"FBBloksViewControllerImpl",
                                    @"BKScreenViewController",
                                    @"BKCdsScreenViewController",
                                    @"FBQuickPromotionInterstitialViewController",
                                    @"BKGenericScreenQueryController" ];
    NSMutableArray<NSString *> *missing = [NSMutableArray array];
    for (NSString *name in hosts) {
        Class host = objc_getClass(name.UTF8String);
        if (![host instancesRespondToSelector:@selector(analyticsModule)])
            [missing addObject:name];
    }
    if (missing.count < hosts.count) {
        FBP_ONCE(gOSUpdateNagScreen) { %init(FBPOSUpdateNagScreen); }
    }
    if (missing.count) {
        FBPLogOnce(@"os update nag: no screen host for %@",
                   [missing componentsJoinedByString:@", "]);
    }
}
