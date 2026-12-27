// Takes chosen tabs out of the bottom tab bar.
//
// Whichever bar a launch gets (classic, floating or native) is built from
// FBTabBarViewController's copy of the tabs, so filtering that copy covers them
// all, at Facebook's own widths. FBAppSectionManager.tabs is left whole: links
// and notifications look a section up there, so a hidden one still opens.

#import "FBPlus.h"
#import "FBPPrefs.h"
#import "FBPTrace.h"

#import <objc/message.h>
#import <objc/runtime.h>

// FBMenuItem.bookmarkID, the server's own number for each section, so the match
// does not depend on the language.
static NSString *const kReelsTab = @"2392950137";
static NSString *const kMarketplaceTab = @"781638425287393";

@interface FBPTabItemProbe : NSObject
- (NSString *)bookmarkID;
@end

static __weak id gTabBarController = nil;
static NSSet<NSString *> *gAppliedHidden = nil;

static NSSet<NSString *> *FBPHiddenTabs(void) {
    NSMutableSet<NSString *> *hidden = [NSMutableSet set];
    if (FBPEnabled(FBPKeyHideReelsTab)) [hidden addObject:kReelsTab];
    if (FBPEnabled(FBPKeyHideMarketplaceTab)) [hidden addObject:kMarketplaceTab];
    return hidden;
}

%group FBPTabHide

%hook FBTabBarViewController

- (void)setMenuItems:(NSArray *)items {
    FBPTraceFire("chrome.FBTabBarViewController.setMenuItems");
    gTabBarController = self;
    NSSet<NSString *> *hidden = FBPHiddenTabs();
    gAppliedHidden = hidden;
    if (hidden.count == 0 || ![items isKindOfClass:NSArray.class]) return %orig;

    NSMutableArray *kept = [NSMutableArray arrayWithCapacity:items.count];
    for (id item in items) {
        NSString *identifier =
            [item respondsToSelector:@selector(bookmarkID)] ? [item bookmarkID] : nil;
        if (identifier && [hidden containsObject:identifier]) continue;
        [kept addObject:item];
    }
    // A bar with nothing in it is a way out of the app's own navigation.
    %orig(kept.count ? kept : items);
}

%end

%end // FBPTabHide

/// Rebuilds the live bar the way Facebook does when the server changes the tabs.
static void FBPApplyHiddenTabs(void) {
    id controller = gTabBarController;
    if (!controller || [gAppliedHidden isEqualToSet:FBPHiddenTabs()]) return;

    // Facebook's implementation takes the manager and never reads it.
    SEL rebuild = @selector(appSectionManagerDidUpdateEnabledTabs:);
    if (![controller respondsToSelector:rebuild]) return;
    ((void (*)(id, SEL, id))objc_msgSend)(controller, rebuild, nil);
}

void FBPInitTabHideHooks(void) {
    Class controller = objc_getClass("FBTabBarViewController");
    if (!controller || !class_getInstanceMethod(controller, @selector(setMenuItems:))) return;

    FBP_ONCE(gTabHide) {
        %init(FBPTabHide);
        [NSNotificationCenter.defaultCenter
            addObserverForName:FBPSettingsDidChangeNotification
                        object:nil
                         queue:NSOperationQueue.mainQueue
                    usingBlock:^(NSNotification *note) { FBPApplyHiddenTabs(); }];
    }
}
