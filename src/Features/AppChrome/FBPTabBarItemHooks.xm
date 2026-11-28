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

#pragma mark - FBAppSectionManager hooks

%group FBPTabBarHide

// Numeric v588 bookmarkIDs for the tabs to hide (toggle-driven).
static NSArray<NSString *> *FBPBookmarkIDsToHide(void) {
    NSMutableArray<NSString *> *ids = [NSMutableArray array];
    if (FBPEnabled(FBPKeyHideTabWatch))       [ids addObject:@"2392950137"];       // Reels
    if (FBPEnabled(FBPKeyHideTabMarketplace)) [ids addObject:@"781638425287393"];  // Marketplace
    if (FBPEnabled(FBPKeyHideTabNotify))      [ids addObject:@"1603421209951282"]; // Notifications
    return ids;
}

// Remove the toggled tabs from a tab collection by bookmarkID. -bookmarkID is a
// plain string read (unlike -displayName, which recurses into -availableTabs via
// FBMenuItemDisplayName), so this is safe; a thread-local guard is belt-and-
// braces. Returns a filtered collection of the same kind (NSOrderedSet/NSArray),
// or the original when nothing is removed.
static id FBPFilterTabs(id orig) {
    NSArray<NSString *> *ids = FBPBookmarkIDsToHide();
    if (!ids.count || ![orig respondsToSelector:@selector(count)] || [orig count] == 0)
        return orig;

    static __thread BOOL reentry = NO;
    if (reentry) return orig;
    reentry = YES;

    NSMutableArray *keep = [NSMutableArray array];
    @try {
        for (id<FBPMenuItem> item in orig) {
            NSString *bid = [item respondsToSelector:@selector(bookmarkID)] ? item.bookmarkID : nil;
            if (!(bid.length && [ids containsObject:bid])) [keep addObject:item];
        }
    } @finally {
        reentry = NO;
    }
    if (keep.count == [orig count]) return orig;  // nothing matched

    FBPTraceLine(@"tabbar: filtered %lu -> %lu", (unsigned long)[orig count],
                 (unsigned long)keep.count);
    if ([orig isKindOfClass:[NSOrderedSet class]])
        return [NSOrderedSet orderedSetWithArray:keep];
    return keep;
}

%hook FBAppSectionManager

// The visible bottom bar is built from -tabs (an NSOrderedSet backing store):
// when Facebook's own customiser hides a tab it drops out of -tabs and the bar
// follows (confirmed: hiding Marketplace natively took -tabs from 6 to 5).
// Filtering -availableTabs alone had no visual effect; filtering -tabs does. We
// drop the toggled tabs here — notably Reels, which Facebook's own customiser
// omits entirely.
- (id)tabs {
    return FBPFilterTabs(%orig);
}

- (id)availableTabs {
    return FBPFilterTabs(%orig);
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
            // The -tabs filter applies whenever the bar is next built, so a toggle
            // change currently takes full effect on the next app launch. This nudge
            // only re-lays-out the existing bar, which is not enough to add/remove
            // an item live. TODO(hot-reload): Facebook rebuilds the bar live by
            // calling -[FBAppSectionManager setTabs:switchToDefaultTab:] with the
            // new list (confirmed via call-stack capture); do the same here with
            // our filtered -tabs to apply changes without a relaunch.
            FBPNudgeTabBarRelayout();
        }];
    }
}
