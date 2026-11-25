// Bottom-bar tab hider.
//
// Facebook manages its tab list through FBAppSectionManager, which is confirmed
// present in FBSharedFramework (framework_objc_symbols.txt). Two hook points:
//
//   setTabs:switchToDefaultTab: — called at app startup with the full tab list.
//     Filtering here prevents hidden tabs from ever being created.
//
//   availableTabs — queried whenever the tab bar needs the current list. Filtering
//     here too means a settings change takes effect on the next query without
//     requiring an app restart.
//
// Tab objects are identified via their tabBookmarkID property (NSString, confirmed
// in FBSharedFramework binary strings as T@"NSString",R,N,V_tabBookmarkID).
// Confirmed bookmark IDs: home, homebase, video, marketplace, notifications,
// menu, more, groups, profile.

#import "FBPlus.h"
#import "FBPPrefs.h"
#import "FBPHeaders.h"
#import "FBPTrace.h"
#import "FBPToast.h"

#import <objc/runtime.h>

#pragma mark - Tab identification

// Forward-declare only what we need; the actual class lives in FBSharedFramework.
@interface FBPTabSectionItem : NSObject
@property (nonatomic, readonly, copy) NSString *tabBookmarkID;
@end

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

static NSArray *FBPFilterTabArray(NSArray *tabs) {
    if (!FBPAnyTabHidden()) return tabs;
    NSMutableArray *filtered = [NSMutableArray array];
    SEL sel = @selector(tabBookmarkID);
    for (FBPTabSectionItem *tab in tabs) {
        NSString *bid = [tab respondsToSelector:sel] ? tab.tabBookmarkID : nil;
        if (!FBPShouldHideBookmarkID(bid)) [filtered addObject:tab];
    }
    FBPTraceLine(@"tabbar: %lu of %lu tabs kept after filtering",
                 (unsigned long)filtered.count, (unsigned long)tabs.count);
    return [filtered copy];
}

#pragma mark - FBAppSectionManager hooks

%group FBPTabBarHide

%hook FBAppSectionManager

- (void)setTabs:(NSArray *)tabs switchToDefaultTab:(BOOL)switchToDefault {
    FBPTraceFire("chrome.FBAppSectionManager.setTabs");
    %orig(FBPFilterTabArray(tabs), switchToDefault);
}

- (NSArray *)availableTabs {
    FBPTraceFire("chrome.FBAppSectionManager.availableTabs");
    return FBPFilterTabArray(%orig);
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
