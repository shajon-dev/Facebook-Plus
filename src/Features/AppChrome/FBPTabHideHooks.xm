// Takes chosen tabs out of the bottom tab bar, and puts the rest in the order
// the user asked for.
//
// Whichever bar a launch gets (classic, floating or native) is built from
// FBTabBarViewController's copy of the tabs, so filtering that copy covers them
// all, at Facebook's own widths. FBAppSectionManager.tabs is left whole: links
// and notifications look a section up there, so a hidden one still opens.

#import "FBPlus.h"
#import "FBPFeedsPage.h"
#import "FBPPrefs.h"
#import "FBPResources.h"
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
// FBTabBarItem, which is what the bar itself holds: the identifier is the same
// bookmark id the menu item carries, read off the live bar.
- (NSString *)identifier;
- (void)setIdentifier:(NSString *)identifier;
- (void)setDisableBadgeNumber:(BOOL)disable;
- (void)setDisableSwipeActivation:(BOOL)disable;
- (instancetype)initWithTitle:(NSString *)title imageProvider:(UIImage *(^)(void))provider;
@end

static __weak id gTabBarController = nil;
static NSSet<NSString *> *gAppliedHidden = nil;
static NSArray<NSString *> *gAppliedOrder = nil;
static BOOL gAppliedFeeds = NO;

NSString *const FBPTabIdentifierKey = @"id";
NSString *const FBPTabNameKey = @"name";
/// Ours, and shaped so Facebook can never mint the same one: its own are the
/// server's numbers for a section.
NSString *const FBPFeedsTabIdentifier = @"fbplus.feeds";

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

/// Our own button, built the way the bar builds its own: a title and a block
/// that hands back the picture. Read off the running class, the block takes
/// nothing and returns the image, which FBTabBarItem then tints for the theme,
/// so a template image is what it wants.
///
/// One for the process: the bar is handed the same object every time it is
/// rebuilt, so nothing accumulates and the item keeps its state.
static id FBPFeedsTabItem(void) {
    static id item = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Class itemClass = objc_getClass("FBTabBarItem");
        if (![itemClass instancesRespondToSelector:@selector(initWithTitle:imageProvider:)]) return;

        UIImage *(^picture)(void) = ^UIImage *{
            UIImage *drawn = [UIImage systemImageNamed:@"newspaper"];
            return [drawn imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
        };
        id made = [[(FBPTabItemProbe *)[itemClass alloc] initWithTitle:FBPL(@"tab.feeds")
                                                         imageProvider:picture] self];
        if (![made respondsToSelector:@selector(setIdentifier:)]) return;
        [(FBPTabItemProbe *)made setIdentifier:FBPFeedsTabIdentifier];
        // Nothing counts here and the page is pushed rather than switched to,
        // so neither a badge nor a swipe has anything to act on.
        if ([made respondsToSelector:@selector(setDisableBadgeNumber:)]) {
            [(FBPTabItemProbe *)made setDisableBadgeNumber:YES];
        }
        if ([made respondsToSelector:@selector(setDisableSwipeActivation:)]) {
            [(FBPTabItemProbe *)made setDisableSwipeActivation:YES];
        }
        item = made;
    });
    return item;
}

/// What the bar is given: Facebook's own buttons, ours where the switch is on,
/// and all of them in the order that was asked for. Done here rather than on
/// the menu items because ours is not one, and this is the one list that holds
/// both. The three bars are siblings, not a class and its subclasses, so each
/// carries its own copy of the pair and each has to be asked.
static NSArray *FBPBarItems(NSArray *items) {
    if (![items isKindOfClass:NSArray.class]) return items;

    NSMutableArray *all = [items mutableCopy];
    id feeds = FBPEnabled(FBPKeyFeedsTab) ? FBPFeedsTabItem() : nil;
    if (feeds && ![all containsObject:feeds]) [all addObject:feeds];

    NSArray<NSString *> *order = FBPTabBarOrder();
    if (order.count == 0) return all;

    NSMutableArray *sorted = [NSMutableArray arrayWithCapacity:all.count];
    for (NSString *identifier in order) {
        for (id item in all) {
            if (![item respondsToSelector:@selector(identifier)]) continue;
            if (![identifier isEqualToString:[(FBPTabItemProbe *)item identifier]]) continue;
            [sorted addObject:item];
            [all removeObject:item];
            break;
        }
    }
    [sorted addObjectsFromArray:all];
    return sorted;
}

%group FBPTabHide

%hook FBTabBarViewController

- (void)setMenuItems:(NSArray *)items {
    FBPTraceFire("chrome.FBTabBarViewController.setMenuItems");
    gTabBarController = self;
    NSSet<NSString *> *hidden = FBPHiddenTabs();
    gAppliedHidden = hidden;
    gAppliedOrder = FBPTabBarOrder();
    gAppliedFeeds = FBPEnabled(FBPKeyFeedsTab);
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

- (BOOL)tabBar:(id)bar shouldSelectItem:(id)item {
    FBPTraceFire("chrome.FBTabBarViewController.shouldSelectItem");
    NSString *identifier = [item respondsToSelector:@selector(identifier)]
                               ? [(FBPTabItemProbe *)item identifier] : nil;
    if (![FBPFeedsTabIdentifier isEqualToString:identifier]) return %orig;

    // Refused rather than selected: the page is pushed over whichever tab is
    // showing, the way the menu's own Feeds row opens it, so Facebook is never
    // asked to switch to a section it has never heard of.
    FBPOpenFeedsPage(self);
    return NO;
}

%end

%hook FBFloatingTabBar

- (void)setItems:(NSArray *)items {
    %orig(FBPBarItems(items));
}

- (void)setItems:(NSArray *)items animated:(BOOL)animated {
    %orig(FBPBarItems(items), animated);
}

%end

%hook FBTabBar

- (void)setItems:(NSArray *)items {
    %orig(FBPBarItems(items));
}

- (void)setItems:(NSArray *)items animated:(BOOL)animated {
    %orig(FBPBarItems(items), animated);
}

%end

%hook FBNativeTabBar

- (void)setItems:(NSArray *)items {
    %orig(FBPBarItems(items));
}

- (void)setItems:(NSArray *)items animated:(BOOL)animated {
    %orig(FBPBarItems(items), animated);
}

%end

%end // FBPTabHide

/// Rebuilds the live bar the way Facebook does when the server changes the tabs.
static void FBPApplyHiddenTabs(void) {
    id controller = gTabBarController;
    BOOL same = [gAppliedHidden isEqualToSet:FBPHiddenTabs()] &&
                [gAppliedOrder isEqualToArray:FBPTabBarOrder()] &&
                gAppliedFeeds == FBPEnabled(FBPKeyFeedsTab);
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
