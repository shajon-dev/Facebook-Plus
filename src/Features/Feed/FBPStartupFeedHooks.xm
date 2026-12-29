// Opens the app on the tab that was chosen rather than on Facebook's own.
//
// Feeds is one of the choices and is not a tab of Facebook's: it is the page
// behind menu > Feeds, made by Facebook's own menu handler, so this gets
// whatever that menu row would have got. Home stays underneath it, so going
// back or tapping the Home tab leads to the usual feed. Every other choice is
// a real tab, switched to the way a tap on it switches.

#import "FBPlus.h"
#import "FBPFeedsPage.h"
#import "FBPPrefs.h"
#import "FBPTabOrder.h"
#import "FBPTrace.h"

#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>

/// The Home tab's FBMenuItem.bookmarkID, the server's number for the section.
static NSString *const kHomeTab = @"4748854339";
/// Make the page; the other value switches tabs to a page that already exists.
static const NSInteger kTabSwitchNone = 0;

static const NSInteger kStackTries = 10;
static const NSTimeInterval kStackWait = 0.2;

@interface FBPFeedsPageProbe : NSObject
- (instancetype)initWithSession:(id)session;
- (UIViewController *)viewControllerForMenuItem:(id)menuItem
                           viewportSizeEstimate:(CGSize)viewport
                               tabSwitchingType:(NSInteger)switching;
- (id)session;
- (NSString *)selectedTabID;
- (UIViewController *)contentViewController;
// Facebook's own way from a bookmark id to the button, and from the button to
// the switch a tap would make.
- (id)tabBarItemForBookmarkID:(NSString *)bookmarkID;
- (void)tabBar:(id)bar didSelectItem:(id)item;
- (NSArray *)items;
- (id)selectedItem;
- (void)setSelectedItem:(id)item;
- (NSString *)identifier;
@end

/// The app was opened to show something in particular, which goes first.
static BOOL gLaunchedForSomething = NO;

static void FBPNoteLaunch(NSNotification *note) {
    // A silent push starts the process with the same key a tapped one does, but
    // in the background, and what the user opens later is just the app.
    if (UIApplication.sharedApplication.applicationState == UIApplicationStateBackground) return;
    for (NSString *key in @[UIApplicationLaunchOptionsURLKey,
                            UIApplicationLaunchOptionsUserActivityDictionaryKey,
                            UIApplicationLaunchOptionsShortcutItemKey,
                            UIApplicationLaunchOptionsRemoteNotificationKey,
                            @"UIApplicationLaunchOptionsLocalNotificationKey"]) {
        if (note.userInfo[key]) gLaunchedForSomething = YES;
    }
}

/// The first navigation stack at or below @c controller. Facebook's own is not a
/// UINavigationController, so it is known by what it answers to.
static UIViewController *FBPNavigationStackIn(UIViewController *controller, int depth) {
    if (!controller || depth > 4) return nil;
    if ([controller respondsToSelector:@selector(pushViewController:animated:)] &&
        [controller respondsToSelector:@selector(viewControllers)]) return controller;
    for (UIViewController *child in controller.childViewControllers) {
        UIViewController *found = FBPNavigationStackIn(child, depth + 1);
        if (found) return found;
    }
    return nil;
}

/// Facebook's own handler for the Feeds row of the menu, asked for the page that
/// row would open. Building the page here instead was what put a chooser holding
/// one pill, and the empty band it reserves, above the posts: read in the binary,
/// this handler only reaches for that chooser where the account has more than one
/// feed to choose between, and hands back the plain page otherwise.
static UIViewController *FBPMakeFeedsPage(id session) {
    Class handler = objc_getClass("FBNewsFeedMostRecentMenuItemHandler");
    SEL make = @selector(viewControllerForMenuItem:viewportSizeEstimate:tabSwitchingType:);
    if (!session || ![handler instancesRespondToSelector:@selector(initWithSession:)] ||
        ![handler instancesRespondToSelector:make]) return nil;

    // shortcut: no menu item, which the handler reads only to ask the server
    // whether this account has the feeds chooser; without one it asks the
    // defaults already on the phone. Pass the real row if that ever diverges.
    UIViewController *made = [[(FBPFeedsPageProbe *)[handler alloc] initWithSession:session]
        viewControllerForMenuItem:nil
             viewportSizeEstimate:UIScreen.mainScreen.bounds.size
                 tabSwitchingType:kTabSwitchNone];
    return [made isKindOfClass:UIViewController.class] ? made : nil;
}

/// The Feeds page that is up, the bar it was opened from and the button that
/// was lit before it.
static __weak UIViewController *gFeedsPage;
static __weak id gFeedsBar;
static __weak id gTabBeforeFeeds;

static id FBPHostedTabBar(id tabBarController) {
    if (![tabBarController respondsToSelector:@selector(hostedTabBar)]) return nil;
    @try {
        return [tabBarController valueForKey:@"hostedTabBar"];
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

static NSString *FBPItemIdentifier(id item) {
    return [item respondsToSelector:@selector(identifier)]
               ? [(FBPFeedsPageProbe *)item identifier] : nil;
}

/// Lights the Feeds button for as long as its page is up. Facebook refuses to
/// select a section it has never heard of, and a refused selection never moves
/// the pill, so the bar is told which button is lit the way the startup choice
/// tells it: that is what the pill follows.
static void FBPLightFeedsTab(id tabBarController, UIViewController *page) {
    gFeedsPage = page;
    id bar = FBPHostedTabBar(tabBarController);
    id feeds = nil;
    for (id item in [(FBPFeedsPageProbe *)bar items]) {
        if ([FBPFeedsTabIdentifier isEqualToString:FBPItemIdentifier(item)]) {
            feeds = item;
            break;
        }
    }
    if (!feeds || ![bar respondsToSelector:@selector(setSelectedItem:)]) return;
    gFeedsBar = bar;
    gTabBeforeFeeds = [(FBPFeedsPageProbe *)bar selectedItem];
    [(FBPFeedsPageProbe *)bar setSelectedItem:feeds];
}

/// Puts the pill back where it was, unless a tab has been chosen in the
/// meantime: then the bar is already showing Facebook's own selection.
static void FBPUnlightFeedsTab(void) {
    id bar = gFeedsBar;
    id back = gTabBeforeFeeds;
    gFeedsBar = nil;
    gTabBeforeFeeds = nil;
    if (!bar || !back) return;
    id lit = [(FBPFeedsPageProbe *)bar selectedItem];
    if (![FBPFeedsTabIdentifier isEqualToString:FBPItemIdentifier(lit)]) return;
    [(FBPFeedsPageProbe *)bar setSelectedItem:back];
}

/// Whether the page is still in a navigation stack. Walked upwards because
/// Facebook may wrap a pushed page in a controller of its own, and it is the
/// wrapper that leaves the stack; its own stack is not a UINavigationController,
/// so it is known by what it answers to.
static BOOL FBPFeedsPageIsUp(UIViewController *page) {
    for (UIViewController *above = page; above; above = above.parentViewController) {
        UIViewController *parent = above.parentViewController;
        if ([parent respondsToSelector:@selector(pushViewController:animated:)] &&
            [parent respondsToSelector:@selector(viewControllers)]) return YES;
    }
    return NO;
}

/// Puts the page over Home, unless anything else has been opened in the meantime.
static void FBPOpenFeeds(__weak UIViewController *weakRoot, NSInteger triesLeft) {
    UIViewController *root = weakRoot;
    if (!root || gLaunchedForSomething) return;

    @try {
        id tabBar = [root valueForKey:@"_tabBarViewController"];
        id manager = [tabBar valueForKey:@"_appSectionManager"];
        UIViewController *stack =
            FBPNavigationStackIn([(FBPFeedsPageProbe *)root contentViewController], 0);
        NSArray *pages = [(UINavigationController *)stack viewControllers];
        if (!manager || pages.count == 0) {
            if (triesLeft <= 0) return;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kStackWait * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ FBPOpenFeeds(weakRoot, triesLeft - 1); });
            return;
        }
        if (![[manager selectedTabID] isEqualToString:kHomeTab]) return;
        if (pages.count > 1 || root.presentedViewController) return;

        UIViewController *feeds = FBPMakeFeedsPage([tabBar session]);
        if (feeds) {
            [(UINavigationController *)stack pushViewController:feeds animated:NO];
            FBPLightFeedsTab(tabBar, feeds);
        }
        FBPLog(@"startup feed: %@", feeds ? @"opened" : @"could not be made");
    } @catch (NSException *exception) {
        FBPLog(@"startup feed: %@", exception.name);
    }
}

/// The same page, for the tab bar's own Feeds button. The stack is found from
/// the topmost parent rather than from the window, so a Facebook presented over
/// something else still pushes into its own navigation.
BOOL FBPOpenFeedsPage(id tabBarController) {
    @try {
        if (![tabBarController respondsToSelector:@selector(session)]) return NO;
        UIViewController *feeds =
            FBPMakeFeedsPage([(FBPFeedsPageProbe *)tabBarController session]);
        if (!feeds) return NO;

        UIViewController *root = (UIViewController *)tabBarController;
        while (root.parentViewController) root = root.parentViewController;
        UIViewController *stack = FBPNavigationStackIn(root, 0);
        if (!stack) return NO;

        [(UINavigationController *)stack pushViewController:feeds animated:YES];
        FBPLightFeedsTab(tabBarController, feeds);
        return YES;
    } @catch (NSException *exception) {
        FBPLog(@"feeds tab: %@", exception.name);
        return NO;
    }
}

/// Switches to a tab of Facebook's own, through Facebook's own two steps: the
/// bookmark id names the button, and the delegate call is what a tap on it
/// does. Retried like the Feeds page, since the bar is built a beat after the
/// screen appears.
static void FBPSelectStartupTab(__weak UIViewController *weakRoot, NSString *wanted,
                                NSInteger triesLeft) {
    UIViewController *root = weakRoot;
    if (!root || gLaunchedForSomething) return;

    @try {
        id controller = [root valueForKey:@"_tabBarViewController"];
        id item = [controller respondsToSelector:@selector(tabBarItemForBookmarkID:)]
                      ? [(FBPFeedsPageProbe *)controller tabBarItemForBookmarkID:wanted] : nil;
        id bar = [controller respondsToSelector:@selector(hostedTabBar)]
                     ? [controller valueForKey:@"hostedTabBar"] : nil;
        if (!item || !bar) {
            if (triesLeft <= 0) return;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kStackWait * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                FBPSelectStartupTab(weakRoot, wanted, triesLeft - 1);
            });
            return;
        }
        // The pill as well as the page: the delegate call switches what is
        // shown, and the bar is told separately which button is lit.
        if ([bar respondsToSelector:@selector(setSelectedItem:)]) {
            [(FBPFeedsPageProbe *)bar setSelectedItem:item];
        }
        if ([controller respondsToSelector:@selector(tabBar:didSelectItem:)]) {
            [(FBPFeedsPageProbe *)controller tabBar:bar didSelectItem:item];
        }
        FBPLog(@"startup tab: opened %@", wanted);
    } @catch (NSException *exception) {
        FBPLog(@"startup tab: %@", exception.name);
    }
}

%group FBPStartupFeed

%hook FBTabBarAndContentViewController

- (void)viewDidAppear:(BOOL)animated {
    FBPTraceFire("feed.FBTabBarAndContentViewController.viewDidAppear");
    %orig;

    // Once per process: it appears again whenever something over it closes.
    static BOOL seen = NO;
    if (seen) return;
    seen = YES;
    NSString *wanted = [FBPPrefs.shared stringForKey:FBPKeyStartupTab];
    if (wanted.length == 0) return;

    __weak UIViewController *weakRoot = (UIViewController *)self;
    dispatch_async(dispatch_get_main_queue(), ^{
        if ([wanted isEqualToString:FBPFeedsTabIdentifier]) {
            FBPOpenFeeds(weakRoot, kStackTries);
        } else {
            FBPSelectStartupTab(weakRoot, wanted, kStackTries);
        }
    });
}

%end

%hook FBNewNavigationController

- (void)didShowViewController:(UIViewController *)shown animated:(BOOL)animated {
    %orig;
    UIViewController *page = gFeedsPage;
    if (!page || FBPFeedsPageIsUp(page)) return;
    gFeedsPage = nil;
    FBPUnlightFeedsTab();
}

%end

%end // FBPStartupFeed

void FBPInitStartupFeedHooks(void) {
    Class root = objc_getClass("FBTabBarAndContentViewController");
    if (!root || !class_getInstanceMethod(root, @selector(contentViewController))) return;

    FBP_ONCE(gStartupFeed) {
        %init(FBPStartupFeed);
        [NSNotificationCenter.defaultCenter
            addObserverForName:UIApplicationDidFinishLaunchingNotification
                        object:nil
                         queue:nil
                    usingBlock:^(NSNotification *note) { FBPNoteLaunch(note); }];
    }
}
