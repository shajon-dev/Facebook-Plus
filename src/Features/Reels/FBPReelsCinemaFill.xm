// Closes the dark strip Full Screen Reels leaves where the tab bar was
// (https://github.com/shajon-dev/Facebook-Plus/issues/34).
//
// Three sizes decide a reel, and raising fewer than all three is what every
// earlier attempt got wrong. Each one was read off the Objective-C metadata of
// the shipped app, and all three answer with a CGSize or a CGFloat, so none of
// them needs anything but an ordinary hook.
//
// 1. The page. -_warionFeedHeight is the height the pager gives one reel, and
//    it comes back as the window less the tab bar strip.
// 2. The cell. FBVideoHomeDeepDiveAdvancedLayoutDelegate is the data source's
//    advanced layout delegate, and -sizeForCKCollectionComponentDataSourceItem:
//    rootLayoutSize: is what the collection asks for every item's size. The
//    root layout size it is handed is the container, so the cell can be told to
//    fill it without naming a number.
// 3. The video. FBShortsDeviceSize, a Swift class, sizes the video container
//    inside the cell. Leave this one alone and the cell grows while the video
//    does not, which turns a thin strip into a tall black band.
//
// Raising only the first two is what produced that band, so the three move
// together or not at all: the installer refuses unless it finds all of them.
//
// The video sizer is a class method that ComponentKit calls on its own
// generation queue, where there is no view to measure and UIKit must not be
// touched, so the page hook records the height it already has on the main
// thread and the video hook reads that.

#import "FBPlus.h"
#import "FBPPrefs.h"
#import "FBPHeaders.h"
#import "FBPTrace.h"

#import <objc/runtime.h>
#import <stdatomic.h>

/// Seeded from the screen at install, then kept exact by the page hook. Left at
/// zero it would let the first measure through at the short height and every
/// surface would be re-measured a moment later, which is seconds of black on a
/// reel that has to be laid out twice.
static _Atomic double gFBPCinemaFullHeight = 0;

/// ComponentKit asks for these sizes once per item per measure, on its own
/// queue, so the toggle is cached rather than read from the defaults on every
/// call.
static atomic_bool gFBPCinemaOn = false;

static inline BOOL FBPCinemaOn(void) {
    return atomic_load_explicit(&gFBPCinemaOn, memory_order_relaxed);
}

static CGSize FBPCinemaRaise(CGSize size, CGFloat full, const char *trace) {
    if (full > size.height) {
        size.height = full;
        FBPTraceFire(trace);
    }
    return size;
}

%group FBPReelsCinemaFill

%hook FBVideoHomeUnifiedPlayerViewController

- (CGFloat)_warionFeedHeight {
    CGFloat height = %orig;
    if (!FBPCinemaOn()) return height;
    CGFloat full = ((UIViewController *)self).view.bounds.size.height;
    atomic_store_explicit(&gFBPCinemaFullHeight, full, memory_order_relaxed);
    if (full > height) {
        FBPTraceFire("reels.cinema.page.raised");
        return full;
    }
    return height;
}

%end

%hook FBVideoHomeDeepDiveAdvancedLayoutDelegate

- (CGSize)sizeForCKCollectionComponentDataSourceItem:(id)item rootLayoutSize:(CGSize)rootLayoutSize {
    CGSize size = %orig;
    if (!FBPCinemaOn()) return size;
    // The container's own height, so this needs no screen and no constant.
    return FBPCinemaRaise(size, rootLayoutSize.height, "reels.cinema.cell.raised");
}

%end

%hook FBPShortsDeviceSize

+ (CGSize)videoContainerSizeWithSession:(id)session
                         renderLocation:(id)renderLocation
                         launchLocation:(NSUInteger)launchLocation
                        disableChaining:(BOOL)disableChaining {
    CGSize size = %orig;
    if (!FBPCinemaOn()) return size;
    return FBPCinemaRaise(size, atomic_load_explicit(&gFBPCinemaFullHeight, memory_order_relaxed),
                          "reels.cinema.video.raised");
}

+ (CGSize)videoContainerSizeWithSession:(id)session
                         renderLocation:(id)renderLocation
                         launchLocation:(NSUInteger)launchLocation
                        disableChaining:(BOOL)disableChaining
                  usesExpandedUDDLayout:(BOOL)usesExpandedUDDLayout {
    CGSize size = %orig;
    if (!FBPCinemaOn()) return size;
    return FBPCinemaRaise(size, atomic_load_explicit(&gFBPCinemaFullHeight, memory_order_relaxed),
                          "reels.cinema.video.raised");
}

%end

%end // FBPReelsCinemaFill

#pragma mark - Init

void FBPInitReelsCinemaFill(void) {
    Class player = objc_getClass("FBVideoHomeUnifiedPlayerViewController");
    Class layout = objc_getClass("FBVideoHomeDeepDiveAdvancedLayoutDelegate");
    Class sizer = NSClassFromString(@"_TtC18FBShortsDeviceSize18FBShortsDeviceSize")
                  ?: objc_getClass("FBShortsDeviceSize");
    SEL item = @selector(sizeForCKCollectionComponentDataSourceItem:rootLayoutSize:);
    SEL video = @selector(videoContainerSizeWithSession:renderLocation:launchLocation:disableChaining:);
    // launchLocation is an unsigned long, not an object. Taking it for one cost
    // a retain of the raw enum and a crash, so both shapes are checked whole: a
    // build that moves an argument loses the feature rather than the app.
    Method itemMethod = layout ? class_getInstanceMethod(layout, item) : NULL;
    Method videoMethod = sizer ? class_getClassMethod(sizer, video) : NULL;
    const char *itemShape = itemMethod ? method_getTypeEncoding(itemMethod) : NULL;
    const char *videoShape = videoMethod ? method_getTypeEncoding(videoMethod) : NULL;
    if (player && layout && sizer &&
        [player instancesRespondToSelector:@selector(_warionFeedHeight)] &&
        itemShape && strcmp(itemShape, "{CGSize=dd}40@0:8@16{CGSize=dd}24") == 0 &&
        videoShape && strcmp(videoShape, "{CGSize=dd}44@0:8@16@24Q32B40") == 0) {
        FBP_ONCE(gReelsCinemaFill) {
            %init(FBPReelsCinemaFill, FBPShortsDeviceSize = sizer);
            atomic_store_explicit(&gFBPCinemaFullHeight,
                                  UIScreen.mainScreen.bounds.size.height, memory_order_relaxed);
            atomic_store_explicit(&gFBPCinemaOn, FBPEnabled(FBPKeyReelsCinema), memory_order_relaxed);
            [NSNotificationCenter.defaultCenter
                addObserverForName:FBPSettingsDidChangeNotification
                            object:nil
                             queue:nil
                        usingBlock:^(__unused NSNotification *note) {
                atomic_store_explicit(&gFBPCinemaOn, FBPEnabled(FBPKeyReelsCinema), memory_order_relaxed);
            }];
            FBPLogOnce(@"reels: cinema full-height sizing installed");
        }
    } else {
        FBPLogOnce(@"reels: cinema sizing surfaces not all found — the tab bar strip stays dark");
    }
}
