// Two repairs to Facebook's own Feeds page. Measured on device it arrives with
// neither a title nor a title view, and its row of content pills holds one,
// "Posts", a chooser with nothing to choose.

#import "FBPlus.h"
#import "FBPResources.h"
#import "FBPTrace.h"

#import <UIKit/UIKit.h>
#import <objc/runtime.h>

/// The size of the native title it stands in for, measured on this bar.
static const CGFloat kFBPFeedsTitleSize = 17.0;

/// Left in English like the wordmark: brand lettering, not running text.
static NSString *const kFBPFeedsTitle = @"Feeds";

#pragma mark - Title

/// Ours, so a bar already carrying one is left alone.
static const void *kFBPFeedsTitleKey = &kFBPFeedsTitleKey;

/// A title view, since -title would take the system face. A title of
/// Facebook's own, if it ever gains one, wins and this does nothing.
static void FBPApplyFeedsTitle(UIViewController *page) {
    UINavigationItem *item = page.navigationController.navigationBar.topItem;
    if (!item || item.title.length > 0) return;

    UILabel *existing = objc_getAssociatedObject(item, kFBPFeedsTitleKey);
    if (existing && item.titleView == existing) return;
    if (item.titleView && item.titleView != existing) return;

    UILabel *label = [[UILabel alloc] init];
    label.text = kFBPFeedsTitle;
    label.font = FBPWordmarkFont(kFBPFeedsTitleSize);
    label.textColor = UIColor.labelColor;
    label.textAlignment = NSTextAlignmentCenter;
    [label sizeToFit];

    item.titleView = label;
    objc_setAssociatedObject(item, kFBPFeedsTitleKey, label, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    FBPTraceFire("feed.feedspage.title");
}

#pragma mark - The lone pill

/// The pill band: the subview at the top that stops short of the bottom, the
/// feed being the other and full height.
static UIView *FBPFeedsPillBand(UIView *container) {
    for (UIView *view in container.subviews) {
        if (CGRectGetHeight(view.frame) <= 0.0) continue;
        if (CGRectGetHeight(view.frame) > CGRectGetHeight(container.bounds) / 2.0) continue;
        if (CGRectGetMinY(view.frame) > 1.0) continue;
        return view;
    }
    return nil;
}

/// Breadth-first: both the band and the feed are several wrappers deep.
static id FBPFeedsFirstOfClass(UIView *root, Class wanted) {
    if (!root || !wanted) return nil;

    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:root];
    while (queue.count) {
        UIView *view = queue.firstObject;
        [queue removeObjectAtIndex:0];
        if ([view isKindOfClass:wanted]) return view;
        [queue addObjectsFromArray:view.subviews];
    }
    return nil;
}

/// How many pills the band is offering, counted off the view tree.
///
/// Not -numberOfItemsInSection:, which aborts the app when the collection has
/// no sections yet, as it often has not here. Counting cells can only be early,
/// never fatal, and early reads as zero, which this does not act on.
static NSInteger FBPFeedsPillCount(UIView *band) {
    UICollectionView *pills = FBPFeedsFirstOfClass(band, UICollectionView.class);
    if (!pills) return -1;

    NSInteger count = 0;
    for (UIView *view in pills.subviews) {
        if ([view isKindOfClass:UICollectionViewCell.class]) count++;
    }
    return count;
}

/// The height this band has taken out of the feed above its first post.
static const void *kFBPFeedsTrimmedKey = &kFBPFeedsTrimmedKey;

/// Hiding the band leaves its space behind: the feed reserves the room and the
/// band merely sits in it, so the same height comes off the feed's top inset.
/// Facebook writes that inset again, so only a number that is not ours is cut.
static void FBPTrimFeedTop(UIScrollView *feed, CGFloat height) {
    if (!feed || height <= 0.0) return;

    NSNumber *ours = objc_getAssociatedObject(feed, kFBPFeedsTrimmedKey);
    UIEdgeInsets insets = feed.contentInset;
    if (ours && fabs(insets.top - ours.doubleValue) < 0.5) return;
    if (insets.top < height) return;

    insets.top -= height;
    feed.contentInset = insets;
    objc_setAssociatedObject(feed, kFBPFeedsTrimmedKey, @(insets.top),
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    FBPTraceFire("feed.feedspage.trimmed");
}

/// Two pills or more is a real chooser and is left alone: taking a control away
/// would be worse than a wasted row.
/// @return NO while the answer is still to come, so the caller tries again.
static BOOL FBPHideLonePill(UIView *container) {
    UIView *band = FBPFeedsPillBand(container);
    if (!band) return NO;

    NSInteger pills = FBPFeedsPillCount(band);
    if (pills == 0) return NO;   // laid out, not filled: ask again shortly.
    if (pills != 1) return YES;  // a real chooser, left alone.

    CGFloat height = CGRectGetHeight(band.frame);
    if (!band.hidden) {
        band.hidden = YES;
        FBPTraceFire("feed.feedspage.pillHidden");
    }

    for (UIView *view in container.subviews) {
        if (view == band) continue;
        UIScrollView *feed = FBPFeedsFirstOfClass(view, UIScrollView.class);
        if (feed) { FBPTrimFeedTop(feed, height); return YES; }
    }
    return YES;
}

#pragma mark - Hook

/// One pass in flight at a time; layout runs many times a second.
static BOOL gFeedsPassScheduled = NO;

/// The page is laid out before its pills are filled in, and then sits still, so
/// a pass that found nothing asks again itself a few times.
static const NSInteger kFeedsTries = 10;
static const NSTimeInterval kFeedsWait = 0.2;

static void FBPFeedsPass(__weak UIViewController *weakPage, NSInteger triesLeft) {
    UIViewController *page = weakPage;
    if (!page.viewIfLoaded.window) return;

    FBPApplyFeedsTitle(page);
    if (FBPHideLonePill(page.viewIfLoaded) || triesLeft <= 0) return;

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kFeedsWait * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ FBPFeedsPass(weakPage, triesLeft - 1); });
}


%group FBPFeedsPage

%hook FBFeedsPillsContainerViewController

- (void)viewDidLayoutSubviews {
    %orig;

    // After the pass, not inside it: writing the feed's inset from here drives
    // the bar's own layout straight back into this method.
    if (gFeedsPassScheduled) return;
    gFeedsPassScheduled = YES;

    __weak UIViewController *weakPage = (UIViewController *)self;
    dispatch_async(dispatch_get_main_queue(), ^{
        gFeedsPassScheduled = NO;
        FBPFeedsPass(weakPage, kFeedsTries);
    });
}

%end

%end

void FBPInitFeedsPageHooks(void) {
    if (!objc_getClass("FBFeedsPillsContainerViewController")) return;
    FBP_ONCE(gFeedsPage) { %init(FBPFeedsPage); }
}
