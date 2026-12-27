// Opens Facebook's own Feeds page, newest posts first, over Home at launch.
//
// It is the page behind menu > Feeds, made the way Facebook's own "most recent"
// link makes it: a session and an entry point. Home stays underneath, so going
// back or tapping the Home tab leads to the usual feed.

#import "FBPlus.h"
#import "FBPPrefs.h"
#import "FBPTrace.h"

#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>

/// The Home tab's FBMenuItem.bookmarkID, the server's number for the section.
static NSString *const kHomeTab = @"4748854339";
/// What Facebook passes when the page is opened from a link.
static const NSInteger kFeedsEntryPointLink = 2;

static const NSInteger kStackTries = 10;
static const NSTimeInterval kStackWait = 0.2;

@interface FBPFeedsPageProbe : NSObject
- (instancetype)initWithFeedsPillsEntryPoint:(NSInteger)entryPoint;
- (instancetype)initWithSession:(id)session configuration:(id)configuration;
- (id)session;
- (NSString *)selectedTabID;
- (UIViewController *)contentViewController;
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

static UIViewController *FBPMakeFeedsPage(id session) {
    Class configuration = objc_getClass("FBFeedsPillsContainerViewControllerConfiguration");
    Class page = objc_getClass("FBFeedsPillsContainerViewController");
    if (!session ||
        ![configuration instancesRespondToSelector:@selector(initWithFeedsPillsEntryPoint:)] ||
        ![page instancesRespondToSelector:@selector(initWithSession:configuration:)]) return nil;

    id entry = [(FBPFeedsPageProbe *)[configuration alloc]
        initWithFeedsPillsEntryPoint:kFeedsEntryPointLink];
    id made = [(FBPFeedsPageProbe *)[page alloc] initWithSession:session configuration:entry];
    return [made isKindOfClass:UIViewController.class] ? made : nil;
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
        if (feeds) [(UINavigationController *)stack pushViewController:feeds animated:NO];
        FBPLog(@"startup feed: %@", feeds ? @"opened" : @"could not be made");
    } @catch (NSException *exception) {
        FBPLog(@"startup feed: %@", exception.name);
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
    if (!FBPEnabled(FBPKeyStartupFeeds)) return;

    __weak UIViewController *weakRoot = (UIViewController *)self;
    dispatch_async(dispatch_get_main_queue(), ^{ FBPOpenFeeds(weakRoot, kStackTries); });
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
