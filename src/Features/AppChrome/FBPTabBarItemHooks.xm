// Bottom-bar tab hider — v588.
//
// Architecture:
//   FBAppSectionManager.tabs  → data layer (NSOrderedSet of id<FBMenuItem>)
//   FBFloatingTabBar          → bar container; creates one item view per tab
//
// Strategy: intercept -[FBFloatingTabBar setItems:animated:] (the method that
// creates/rebuilds the item views) and call %orig with a filtered list.
// Because FB creates item views from that call, the bar gets exactly N items
// with native chip widths — no view-hiding, no frame redistribution needed.
//
// Hot-reload: settings notification → call setItems:animated: on the bar with
// the full original 5-item list; this hook re-filters to the new N → bar
// rebuilds live with correct layout.
//
// Confirmed v588 bookmarkIDs (logged on first -tabs call):
//   Home=4748854339  Watch/Reels=2392950137  Marketplace=781638425287393
//   Notifications=1603421209951282  Menu/Profile=190055527696468

#import "FBPlus.h"
#import "FBPPrefs.h"
#import "FBPHeaders.h"
#import "FBPTrace.h"
#import "FBPToast.h"
#import <objc/runtime.h>

#pragma mark - Helpers

static NSArray<NSString *> *FBPBookmarkIDsToHide(void) {
    NSMutableArray<NSString *> *ids = [NSMutableArray array];
    if (FBPEnabled(FBPKeyHideTabWatch))       [ids addObject:@"2392950137"];
    if (FBPEnabled(FBPKeyHideTabMarketplace)) [ids addObject:@"781638425287393"];
    if (FBPEnabled(FBPKeyHideTabNotify))      [ids addObject:@"1603421209951282"];
    if (FBPEnabled(FBPKeyHideTabMenu))        [ids addObject:@"190055527696468"];
    return ids;
}

#pragma mark - State

// Ordered bookmarkIDs from the first -tabs call; index i maps to bar item i.
static NSArray<NSString *> *gOriginalBIDs = nil;
// Latest full 5-item set passed to setItems: — refreshed on every full call so
// hot-reload rebuilds from current items (e.g. the loaded profile avatar).
static NSArray *gOriginalBarItems = nil;
// Index of the selected tab within the filtered bar; restored after each rebuild.
static NSUInteger gSelectedFilteredIndex = 0;
// All 5-item sets ever passed to setItems:animated: (last 4 kept).
// Used to remap stale setSelectedItem: calls from FB's navigation system.
static NSMutableArray<NSArray *> *gKnownItemSets = nil;

// Accessor for gFloatingTabBar lives in FBPChromeHooks.xm:
extern UIView *FBPGetFloatingTabBar(void);

#pragma mark - Hooks

%group FBPTabBarHide

// Capture ordered bookmarkIDs; do NOT filter here — FB must pass all 5 items
// to setItems:animated: so gOriginalBarItems retains the complete set.
%hook FBAppSectionManager
- (id)tabs {
    id result = %orig;
    if (!gOriginalBIDs) {
        NSMutableArray *bids = [NSMutableArray array];
        for (id tab in result) {
            NSString *bid = [tab respondsToSelector:@selector(bookmarkID)]
                ? [tab bookmarkID] : @"?";
            [bids addObject:bid];
        }
        gOriginalBIDs = [bids copy];
        FBPTraceLine(@"tabbar: bookmarkIDs (%lu): [%@]",
                     (unsigned long)gOriginalBIDs.count,
                     [gOriginalBIDs componentsJoinedByString:@", "]);
    }
    return result;
}
%end

// Filter bar items by index-matched bookmarkID; called for both setItems: variants.
static NSArray *FBPFilteredBarItems(NSArray *items) {
    NSArray<NSString *> *hideIDs = FBPBookmarkIDsToHide();
    if (!hideIDs.count) return items;
    NSMutableArray *filtered = [NSMutableArray array];
    for (NSUInteger i = 0; i < items.count; i++) {
        NSString *bid = (gOriginalBIDs && i < gOriginalBIDs.count)
            ? gOriginalBIDs[i] : nil;
        if (!bid || ![hideIDs containsObject:bid]) [filtered addObject:items[i]];
    }
    return filtered;
}

%hook FBFloatingTabBar

- (void)setSelectedItem:(id)item {
    if (!item) { %orig; return; }
    NSArray *currentItems = [self items];
    NSUInteger foundIdx = NSNotFound;
    for (NSUInteger i = 0; i < currentItems.count; i++) {
        if (currentItems[i] == item) { foundIdx = i; break; }
    }

    if (foundIdx != NSNotFound) {
        // Item is in the filtered bar — normal path.
        FBPTraceLine(@"tabbar: setSelectedItem: inBar=YES/%lu barCount=%lu",
                     (unsigned long)foundIdx, (unsigned long)currentItems.count);
        %orig;
        gSelectedFilteredIndex = foundIdx;
        return;
    }

    // Stale item: not in the current filtered bar. Find its original position in
    // any item set we've seen, then map to the filtered bar's current items.
    NSUInteger origIdx = NSNotFound;
    for (NSArray *set in gKnownItemSets) {
        for (NSUInteger i = 0; i < set.count; i++) {
            if (set[i] == item) { origIdx = i; break; }
        }
        if (origIdx != NSNotFound) break;
    }

    if (origIdx != NSNotFound && gOriginalBIDs) {
        NSArray<NSString *> *hideIDs = FBPBookmarkIDsToHide();
        NSString *targetBID = origIdx < gOriginalBIDs.count ? gOriginalBIDs[origIdx] : nil;
        BOOL isHidden = targetBID && [hideIDs containsObject:targetBID];
        if (!isHidden) {
            NSUInteger filteredIdx = 0;
            for (NSUInteger i = 0; i < origIdx; i++) {
                NSString *bid = i < gOriginalBIDs.count ? gOriginalBIDs[i] : nil;
                if (!bid || ![hideIDs containsObject:bid]) filteredIdx++;
            }
            if (filteredIdx < currentItems.count) {
                FBPTraceLine(@"tabbar: setSelectedItem: stale→remap orig=%lu→filtered=%lu",
                             (unsigned long)origIdx, (unsigned long)filteredIdx);
                %orig(currentItems[filteredIdx]);
                gSelectedFilteredIndex = filteredIdx;
                return;
            }
        }
    }

    FBPTraceLine(@"tabbar: setSelectedItem: stale=%p blocked", (void *)item);
}

- (void)setItems:(NSArray *)items animated:(BOOL)animated {
    if (items.count == 5) gOriginalBarItems = items;
    if (!gKnownItemSets) gKnownItemSets = [NSMutableArray array];
    if (gKnownItemSets.count >= 4) [gKnownItemSets removeObjectAtIndex:0];
    [gKnownItemSets addObject:items];
    NSArray *filtered = FBPFilteredBarItems(items);
    FBPTraceLine(@"tabbar: setItems:animated: %lu→%lu",
                 (unsigned long)items.count, (unsigned long)filtered.count);
    NSUInteger restoreIdx = MIN(gSelectedFilteredIndex,
                                filtered.count > 0 ? filtered.count - 1 : 0);
    %orig(filtered, animated);
    if (filtered.count > 0) {
        FBFloatingTabBar *strongSelf = (FBFloatingTabBar *)self;
        dispatch_async(dispatch_get_main_queue(), ^{
            // Query bar's actual items at dispatch time — not the pre-orig filtered
            // list, which may differ from what the bar internally tracks.
            NSArray *barItems = [strongSelf items];
            NSUInteger idx = (barItems.count > 0)
                ? MIN(restoreIdx, barItems.count - 1) : 0;
            if (idx < barItems.count) [strongSelf setSelectedItem:barItems[idx]];
        });
    }
}

- (void)setItems:(NSArray *)items {
    if (items.count == 5) gOriginalBarItems = items;
    if (!gKnownItemSets) gKnownItemSets = [NSMutableArray array];
    if (gKnownItemSets.count >= 4) [gKnownItemSets removeObjectAtIndex:0];
    [gKnownItemSets addObject:items];
    NSArray *filtered = FBPFilteredBarItems(items);
    FBPTraceLine(@"tabbar: setItems: %lu→%lu",
                 (unsigned long)items.count, (unsigned long)filtered.count);
    NSUInteger restoreIdx = MIN(gSelectedFilteredIndex,
                                filtered.count > 0 ? filtered.count - 1 : 0);
    %orig(filtered);
    if (filtered.count > 0) {
        FBFloatingTabBar *strongSelf = (FBFloatingTabBar *)self;
        dispatch_async(dispatch_get_main_queue(), ^{
            NSArray *barItems = [strongSelf items];
            NSUInteger idx = (barItems.count > 0)
                ? MIN(restoreIdx, barItems.count - 1) : 0;
            if (idx < barItems.count) [strongSelf setSelectedItem:barItems[idx]];
        });
    }
}

%end

%end // FBPTabBarHide

#pragma mark - Hot-reload

static void FBPApplyTabBarHiding(void) {
    UIView *bar = FBPGetFloatingTabBar();
    if (!bar || !gOriginalBarItems) {
        FBPTraceLine(@"tabbar: hot-reload: bar=%s items=%s",
                     bar ? "y" : "n", gOriginalBarItems ? "y" : "n");
        return;
    }
    // Calling setItems:animated: with the full original list causes our hook
    // to re-filter with the current prefs and pass the new N to %orig, which
    // rebuilds the item views with correct chip widths.
    FBPTraceLine(@"tabbar: hot-reload: calling setItems: → bar will rebuild");
    [(FBFloatingTabBar *)bar setItems:gOriginalBarItems animated:YES];
}

#pragma mark - Init

void FBPInitTabBarItemHooks(void) {
    if (objc_getClass("FBAppSectionManager") &&
        objc_getClass("FBFloatingTabBar")) {
        FBP_ONCE(gTabBarHide) { %init(FBPTabBarHide); }
    }

    FBP_ONCE(gTabBarHideObserver) {
        [NSNotificationCenter.defaultCenter
            addObserverForName:FBPSettingsDidChangeNotification
                        object:nil
                         queue:NSOperationQueue.mainQueue
                    usingBlock:^(NSNotification *note) {
            dispatch_async(dispatch_get_main_queue(), ^{
                FBPApplyTabBarHiding();
            });
        }];
    }
}
