// Takes chosen tabs out of the bottom tab bar, and puts the rest in the order
// the user asked for.
//
// Whichever bar a launch gets (classic, floating or native) is built from
// FBTabBarViewController's copy of the tabs, so filtering that copy covers them
// all, at Facebook's own widths. FBAppSectionManager.tabs is left whole: links
// and notifications look a section up there, so a hidden one still opens.

#import "FBPlus.h"
#import "FBPPrefs.h"
#import "FBPTabOrder.h"
#import "FBPTrace.h"

#import <objc/message.h>
#import <objc/runtime.h>

// The server's own number for the section, read off the live bar where the item
// is an FBNativeMenuItem, so the match does not depend on the language. Asked
// for by selector rather than by class, since the item class differs by build.
static NSString *const kReelsTab = @"2392950137";

@interface FBPTabItemProbe : NSObject
- (NSString *)bookmarkID;
- (NSString *)displayName;
@end

static __weak id gTabBarController = nil;
static NSSet<NSString *> *gAppliedHidden = nil;
static NSArray<NSString *> *gAppliedOrder = nil;

NSString *const FBPTabIdentifierKey = @"id";
NSString *const FBPTabNameKey = @"name";

static NSArray<NSDictionary<NSString *, NSString *> *> *gSeenTabs = nil;

static NSString *FBPTabIdentifier(id item) {
    return [item respondsToSelector:@selector(bookmarkID)]
               ? [(FBPTabItemProbe *)item bookmarkID] : nil;
}

NSArray<NSDictionary<NSString *, NSString *> *> *FBPTabBarSeenTabs(void) {
    return gSeenTabs ?: @[];
}

/// One string rather than an array: the store keeps strings, and an order is a
/// handful of digit runs, so a comma holds them with nothing to escape.
NSArray<NSString *> *FBPTabBarOrder(void) {
    NSString *saved = [FBPPrefs.shared stringForKey:FBPKeyTabOrder];
    if (saved.length == 0) return @[];
    NSMutableArray<NSString *> *order = [NSMutableArray array];
    for (NSString *part in [saved componentsSeparatedByString:@","]) {
        NSString *identifier =
            [part stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (identifier.length > 0) [order addObject:identifier];
    }
    return order;
}

void FBPTabBarSetOrder(NSArray<NSString *> *identifiers) {
    [FBPPrefs.shared setString:[identifiers componentsJoinedByString:@","]
                        forKey:FBPKeyTabOrder];
    [FBPPrefs.shared commit];
}

/// Facebook's order, rearranged. A tab the saved order does not name keeps its
/// place at the end rather than being dropped, so a tab Facebook adds later
/// appears instead of vanishing.
static NSArray *FBPTabsInOrder(NSArray *items) {
    NSArray<NSString *> *order = FBPTabBarOrder();
    if (order.count == 0) return items;

    NSMutableArray *left = [items mutableCopy];
    NSMutableArray *sorted = [NSMutableArray arrayWithCapacity:items.count];
    for (NSString *identifier in order) {
        for (id item in left) {
            if (![identifier isEqualToString:FBPTabIdentifier(item)]) continue;
            [sorted addObject:item];
            [left removeObject:item];
            break;
        }
    }
    [sorted addObjectsFromArray:left];
    return sorted;
}

/// Kept for the order screen, which has no other way to know what the bar holds
/// or what Facebook calls each one in the reader's language.
static void FBPRememberTabs(NSArray *items) {
    NSMutableArray<NSDictionary<NSString *, NSString *> *> *seen = [NSMutableArray array];
    for (id item in items) {
        NSString *identifier = FBPTabIdentifier(item);
        if (identifier.length == 0) continue;
        NSString *name = [item respondsToSelector:@selector(displayName)]
                             ? [(FBPTabItemProbe *)item displayName] : nil;
        [seen addObject:@{ FBPTabIdentifierKey : identifier,
                           FBPTabNameKey : name.length ? name : identifier }];
    }
    gSeenTabs = [seen copy];
}

static NSSet<NSString *> *FBPHiddenTabs(void) {
    NSMutableSet<NSString *> *hidden = [NSMutableSet set];
    if (FBPEnabled(FBPKeyHideReelsTab)) [hidden addObject:kReelsTab];
    return hidden;
}

%group FBPTabHide

%hook FBTabBarViewController

- (void)setMenuItems:(NSArray *)items {
    FBPTraceFire("chrome.FBTabBarViewController.setMenuItems");
    gTabBarController = self;
    NSSet<NSString *> *hidden = FBPHiddenTabs();
    gAppliedHidden = hidden;
    gAppliedOrder = FBPTabBarOrder();
    if (![items isKindOfClass:NSArray.class]) return %orig;

    // Remembered before anything is taken away, so the order screen offers a
    // hidden tab too: hiding one and moving it are separate choices.
    FBPRememberTabs(items);

    NSMutableArray *kept = [NSMutableArray arrayWithCapacity:items.count];
    for (id item in FBPTabsInOrder(items)) {
        NSString *identifier = FBPTabIdentifier(item);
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
    BOOL same = [gAppliedHidden isEqualToSet:FBPHiddenTabs()] &&
                [gAppliedOrder isEqualToArray:FBPTabBarOrder()];
    if (!controller || same) return;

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
