// Bottom-bar tab item hider.
//
// Facebook renders each bottom-bar tab as an FBTabBarItemDefaultView (pre-iOS 26)
// or FBFloatingTabBarItemView (iOS 26+ liquid-glass). Both are subviews of the
// bar container that lays them out at equal widths.
//
// Strategy:
//   • Hook FBTabBarContainerView.layoutSubviews (classic) and
//     FBFloatingTabBar.layoutSubviews (iOS 26+). After %orig has placed items,
//     hide the views whose accessibility label / identifier matches a disabled
//     key and redistribute the remaining visible ones evenly across the bar width.
//   • Identification is by walking each item's subview tree for a UILabel or the
//     item view's own accessibilityLabel / accessibilityIdentifier, then matching
//     keywords case-insensitively. The keywords cover English and common
//     developer-string identifiers Facebook ships; a diagnostic one-shot log prints
//     what was found on the first layout so the exact strings can be verified on
//     device (see FBP_DIAG note in FBPChromeHooks.xm).

#import "FBPlus.h"
#import "FBPPrefs.h"
#import "FBPHeaders.h"
#import "FBPTrace.h"
#import "FBPToast.h"

#import <objc/runtime.h>

#pragma mark - Tab identification

static BOOL FBPStringContainsAny(NSString *s, NSArray<NSString *> *kws) {
    if (!s.length) return NO;
    NSString *lower = s.lowercaseString;
    for (NSString *kw in kws) {
        if ([lower containsString:kw]) return YES;
    }
    return NO;
}

// Return the first non-empty UILabel text found in a view's subview tree.
static NSString *FBPFirstLabelText(UIView *root) {
    NSMutableArray<UIView *> *q = [NSMutableArray arrayWithObject:root];
    NSInteger visited = 0;
    while (q.count && visited < 24) {
        UIView *v = q.firstObject; [q removeObjectAtIndex:0]; visited++;
        if ([v isKindOfClass:UILabel.class]) {
            NSString *t = ((UILabel *)v).text;
            if (t.length) return t;
        }
        [q addObjectsFromArray:v.subviews];
    }
    return nil;
}

// Map a tab item view to the pref key that controls its visibility.
// Returns nil when the view does not match any suppressible tab (e.g. Home).
static NSString *FBPKeyForTabItemView(UIView *v) {
    NSString *label = v.accessibilityLabel ?: @"";
    NSString *ident = v.accessibilityIdentifier ?: @"";
    NSString *text  = FBPFirstLabelText(v) ?: @"";

    // Watch / Video / Reels tab
    NSArray *watchKws = @[@"watch", @"video", @"reel"];
    if (FBPStringContainsAny(label, watchKws) ||
        FBPStringContainsAny(ident, watchKws) ||
        FBPStringContainsAny(text,  watchKws)) return FBPKeyHideTabWatch;

    // Marketplace
    NSArray *marketKws = @[@"market"];
    if (FBPStringContainsAny(label, marketKws) ||
        FBPStringContainsAny(ident, marketKws) ||
        FBPStringContainsAny(text,  marketKws)) return FBPKeyHideTabMarketplace;

    // Notifications
    NSArray *notifyKws = @[@"notif"];
    if (FBPStringContainsAny(label, notifyKws) ||
        FBPStringContainsAny(ident, notifyKws) ||
        FBPStringContainsAny(text,  notifyKws)) return FBPKeyHideTabNotify;

    // Menu / More  ("more" without leading space catches "tab-bar-item-more" and label text "More")
    NSArray *menuKws = @[@"menu", @"more"];
    if (FBPStringContainsAny(label, menuKws) ||
        FBPStringContainsAny(ident, menuKws) ||
        FBPStringContainsAny(text,  menuKws)) return FBPKeyHideTabMenu;

    return nil;
}

static BOOL FBPAnyTabHidden(void) {
    return FBPEnabled(FBPKeyHideTabWatch)       ||
           FBPEnabled(FBPKeyHideTabMarketplace) ||
           FBPEnabled(FBPKeyHideTabNotify)      ||
           FBPEnabled(FBPKeyHideTabMenu);
}

#pragma mark - Item redistribution

// Collect the bar's direct FBTabBarItemDefaultView (or FBFloatingTabBarItemView)
// children, hide the ones whose key is off, and spread the rest evenly.
static void FBPApplyTabHiding(UIView *bar, Class itemClass) {
    if (!FBPAnyTabHidden()) return;

    NSMutableArray<UIView *> *all     = [NSMutableArray array];
    NSMutableArray<UIView *> *visible = [NSMutableArray array];

    for (UIView *sub in bar.subviews) {
        if (![sub isKindOfClass:itemClass]) continue;
        [all addObject:sub];

        NSString *key = FBPKeyForTabItemView(sub);
        BOOL hide = key && FBPEnabled(key);
        sub.hidden = hide;
        if (!hide) [visible addObject:sub];
    }

    if (visible.count == all.count || visible.count == 0) return;

    // Redistribute visible items evenly; keep their height / y from %orig.
    CGFloat barWidth = bar.bounds.size.width;
    if (barWidth <= 0) return;
    CGFloat slotW = barWidth / visible.count;

    for (NSUInteger i = 0; i < visible.count; i++) {
        UIView *item = visible[i];
        CGRect f = item.frame;
        f.origin.x = i * slotW;
        f.size.width = slotW;
        item.frame = f;
    }

    FBPTraceLine(@"tabbar: %lu of %lu items visible after hiding",
                 (unsigned long)visible.count, (unsigned long)all.count);
}

#pragma mark - Classic (pre-iOS 26)

%group FBPTabBarHide

%hook FBTabBarContainerView

- (void)layoutSubviews {
    FBPTraceFire("chrome.FBTabBarContainerView.tabHide.layoutSubviews");
    %orig;
    Class cls = objc_getClass("FBTabBarItemDefaultView");
    if (!cls) return;
    FBPApplyTabHiding(self, cls);
}

%end

%end // FBPTabBarHide

#pragma mark - iOS 26+ (liquid-glass)

%group FBPFloatingTabBarHide

%hook FBFloatingTabBar

- (void)layoutSubviews {
    FBPTraceFire("chrome.FBFloatingTabBar.tabHide.layoutSubviews");
    %orig;
    // iOS 26+ uses FBFloatingTabBarItemView for each slot.
    Class cls = objc_getClass("FBFloatingTabBarItemView");
    if (!cls) return;
    FBPApplyTabHiding(self, cls);
}

%end

%end // FBPFloatingTabBarHide

#pragma mark - Init

// When settings change, nudge the bar to re-layout so hiding/unhiding takes
// effect without requiring an app restart.
static void FBPNudgeTabBarRelayout(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *window = [FBPToastWindow appKeyWindow];
        if (!window) return;
        NSMutableArray<UIView *> *q = [NSMutableArray arrayWithObject:window];
        while (q.count) {
            UIView *v = q.firstObject; [q removeObjectAtIndex:0];
            if ([v isKindOfClass:objc_getClass("FBTabBarContainerView")] ||
                [v isKindOfClass:objc_getClass("FBFloatingTabBar")]) {
                [v setNeedsLayout];
                [v layoutIfNeeded];
                break;
            }
            [q addObjectsFromArray:v.subviews];
        }
    });
}

void FBPInitTabBarItemHooks(void) {
    if (objc_getClass("FBTabBarContainerView")) {
        FBP_ONCE(gTabBarHide) { %init(FBPTabBarHide); }
    }

    if (objc_getClass("FBFloatingTabBar")) {
        FBP_ONCE(gFloatingTabBarHide) { %init(FBPFloatingTabBarHide); }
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
