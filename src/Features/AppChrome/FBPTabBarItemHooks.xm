// Bottom-bar tab hider.
//
// Facebook manages its tab list through FBAppSectionManager, which is confirmed
// present in FBSharedFramework (framework_objc_symbols.txt). Hook point:
//
//   availableTabs — queried whenever the tab bar needs the current list.
//
// The tab objects returned by -availableTabs are opaque (no tabBookmarkID
// property at the instance level in v588). Instead, -tabBookmarkIDs is a
// parallel method on the same manager that returns one NSString per tab, in
// the same order. We filter by index across both arrays.
//
// Confirmed bookmark IDs: home, homebase, video, marketplace, notifications,
// menu, more, groups, profile.

#import "FBPlus.h"
#import "FBPPrefs.h"
#import "FBPHeaders.h"
#import "FBPTrace.h"
#import "FBPToast.h"

#import <objc/runtime.h>

#pragma mark - Tab identification

static BOOL FBPAnyTabHidden(void) {
    return FBPEnabled(FBPKeyHideTabWatch)       ||
           FBPEnabled(FBPKeyHideTabMarketplace) ||
           FBPEnabled(FBPKeyHideTabNotify)      ||
           FBPEnabled(FBPKeyHideTabMenu);
}

static BOOL FBPShouldHideBookmarkID(NSString *bid) {
    if (!bid.length) return NO;
    return (FBPEnabled(FBPKeyHideTabWatch)       && [bid isEqualToString:@"video"])         ||
           (FBPEnabled(FBPKeyHideTabMarketplace) && [bid isEqualToString:@"marketplace"])   ||
           (FBPEnabled(FBPKeyHideTabNotify)      && [bid isEqualToString:@"notifications"]) ||
           (FBPEnabled(FBPKeyHideTabMenu)        && ([bid isEqualToString:@"menu"] ||
                                                     [bid isEqualToString:@"more"]));
}

#pragma mark - FBAppSectionManager hooks

%group FBPTabBarHide

%hook FBAppSectionManager

- (NSArray *)availableTabs {
    FBPTraceFire("chrome.FBAppSectionManager.availableTabs");
    NSArray *tabs = %orig;
    if (!FBPAnyTabHidden() || !tabs.count) return tabs;

    // -tabBookmarkIDs is parallel: same count and order as -availableTabs.
    NSArray<NSString *> *ids = [self tabBookmarkIDs];
    if (ids.count != tabs.count) {
        FBPTraceLine(@"tabbar: id/tab count mismatch (%lu vs %lu), skipping filter",
                     (unsigned long)ids.count, (unsigned long)tabs.count);
        return tabs;
    }
    NSMutableArray *filtered = [NSMutableArray array];
    for (NSUInteger i = 0; i < tabs.count; i++) {
        if (!FBPShouldHideBookmarkID(ids[i])) [filtered addObject:tabs[i]];
    }
    FBPTraceLine(@"tabbar: %lu of %lu tabs kept after filtering",
                 (unsigned long)filtered.count, (unsigned long)tabs.count);
    return [filtered copy];
}

%end

%end // FBPTabBarHide

#pragma mark - Live settings update

// Nudge the tab bar to re-layout on settings change, which causes availableTabs
// to be re-queried on the next draw cycle.
static void FBPNudgeTabBarRelayout(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *window = [FBPToastWindow appKeyWindow];
        if (!window) return;
        NSMutableArray<UIView *> *q = [NSMutableArray arrayWithObject:window];
        while (q.count) {
            UIView *v = q.firstObject; [q removeObjectAtIndex:0];
            if ([v isKindOfClass:objc_getClass("FBTabBarItemDefaultView")] ||
                [v isKindOfClass:objc_getClass("FBFloatingTabBar")]        ||
                [v isKindOfClass:objc_getClass("FBNativeTabBar")]) {
                UIView *bar = v.superview ?: v;
                [bar setNeedsLayout];
                [bar layoutIfNeeded];
                break;
            }
            [q addObjectsFromArray:v.subviews];
        }
    });
}

#pragma mark - Init

void FBPInitTabBarItemHooks(void) {
    if (objc_getClass("FBAppSectionManager")) {
        FBP_ONCE(gTabBarHide) { %init(FBPTabBarHide); }
    }

    FBP_ONCE(gTabBarHideObserver) {
        [NSNotificationCenter.defaultCenter
            addObserverForName:FBPSettingsDidChangeNotification
                        object:nil
                         queue:NSOperationQueue.mainQueue
                    usingBlock:^(NSNotification *note) {
            FBPNudgeTabBarRelayout();
        }];
    }
}
