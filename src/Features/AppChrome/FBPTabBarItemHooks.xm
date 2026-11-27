// Bottom-bar tab hider.
//
// Facebook manages its tab list through FBAppSectionManager, which is confirmed
// present in FBSharedFramework (framework_objc_symbols.txt). Hook point:
//
//   availableTabs — queried whenever the tab bar needs the current list.
//
// Tab objects conform to FBMenuItem, which declares -bookmarkID directly.
// The earlier approach of calling -tabBookmarkIDs (a parallel NSArray on the
// manager) was wrong for v588: it existed in the binary but returned a
// different count than -availableTabs, causing the filter to bail. Reading
// -bookmarkID off each tab object is simpler and works in all versions.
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

// A tab is matched by three keys, any of which is enough:
//   1. The numeric bookmarkID v588 ships (global constants, confirmed hardcoded
//      as cf_<id> strings in FBSharedFramework and compared with isEqualToString:).
//   2. The legacy string bookmarkID ("video" etc.) older builds used, for
//      forward/backward compatibility.
//   3. The localized displayName, as a resilient fallback (and the only key for
//      tabs whose numeric ID has not been catalogued yet, e.g. Menu).
static BOOL FBPTabMatches(NSString *bid, NSString *name,
                          NSArray<NSString *> *numericIDs,
                          NSArray<NSString *> *legacyIDs,
                          NSString *displayName) {
    if (bid.length) {
        for (NSString *n in numericIDs) if ([bid isEqualToString:n]) return YES;
        for (NSString *l in legacyIDs)  if ([bid isEqualToString:l]) return YES;
    }
    if (name.length && displayName &&
        [name caseInsensitiveCompare:displayName] == NSOrderedSame) return YES;
    return NO;
}

static BOOL FBPShouldHideTab(id<FBPMenuItem> tab) {
    NSString *bid  = tab.bookmarkID;
    NSString *name = [tab respondsToSelector:@selector(displayName)] ? tab.displayName : nil;

    if (FBPEnabled(FBPKeyHideTabWatch) &&
        FBPTabMatches(bid, name, @[ @"2392950137" ], @[ @"video" ], @"Reels")) return YES;
    if (FBPEnabled(FBPKeyHideTabMarketplace) &&
        FBPTabMatches(bid, name, @[ @"781638425287393" ], @[ @"marketplace" ], @"Marketplace")) return YES;
    if (FBPEnabled(FBPKeyHideTabNotify) &&
        FBPTabMatches(bid, name, @[ @"1603421209951282" ], @[ @"notifications" ], @"Notifications")) return YES;
    if (FBPEnabled(FBPKeyHideTabMenu) &&
        FBPTabMatches(bid, name, @[], @[ @"menu", @"more" ], @"Menu")) return YES;
    return NO;
}

#pragma mark - FBAppSectionManager hooks

%group FBPTabBarHide

%hook FBAppSectionManager

- (NSArray<id<FBPMenuItem>> *)availableTabs {
    FBPTraceFire("chrome.FBAppSectionManager.availableTabs");

    // Re-entrancy guard. Resolving a tab's -displayName (or -bookmarkID) inside
    // the filter loop below makes FBSharedFramework re-query -availableTabs on
    // the same thread (FBMenuItemDisplayName <-> availableTabs). Without this
    // guard the filter re-enters itself and recurses until the stack overflows —
    // an EXC_BAD_ACCESS at launch whenever a hide toggle is on. On re-entry we
    // hand back the unfiltered original list, which is what the display-name
    // resolution is asking for.
    static __thread BOOL FBPFiltering = NO;
    if (FBPFiltering) return %orig;

    NSArray<id<FBPMenuItem>> *tabs = %orig;
    if (!FBPAnyTabHidden() || !tabs.count) return tabs;

    // Each tab conforms to FBMenuItem. In v588 -bookmarkID is a numeric string,
    // so matching also uses -displayName; see FBPShouldHideTab.
    NSMutableArray *filtered = [NSMutableArray array];
    FBPFiltering = YES;
    @try {
        for (id<FBPMenuItem> tab in tabs) {
            if (!FBPShouldHideTab(tab)) [filtered addObject:tab];
        }
    } @finally {
        FBPFiltering = NO;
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
