// The download button in the Video tab's player controls, which is where a
// finished live broadcast plays.
//
// That surface shares none of Reels' scaffolding. Read on device: no
// FBVideoHomeUnifiedPlayerViewController in its chain, so the Reels playback
// lookup gives up at its first step, and no ShortsViewerOverlay, so the Reels
// button is never placed. It does have a control row and a stateful view
// holding the playback controller outright, and a was-live item carries
// ordinary progressive URLs, so the engine needed nothing new: only a way in.

#import "FBPlus.h"
#import "FBPPrefs.h"
#import "FBPResources.h"
#import "FBPAlert.h"
#import "FBPToast.h"
#import "FBPTrace.h"

#import "FBPDownloadVariants.h"
#import "FBPReelsDownloader.h"

#import <objc/runtime.h>

#pragma mark - Geometry

/// Ours, so the row can be asked whether it already has one.
static const NSInteger kFBPPlayerDownloadTag = 0x4642504C;

/// Where the row holds one icon only, so there is no gap of its own to copy.
static const CGFloat kFBPControlStep = 50.0;

/// The tap target, matching the mute button: the others have extended areas.
static const CGFloat kFBPControlTapSize = 36.0;

/// Leaves the glyph at the 20pt the row's other icons are drawn at.
static const CGFloat kFBPControlIconInset = 8.0;

/// The leftmost of Facebook's own control icons, which ours lines up beside.
///
/// Matched on the identifiers Facebook sets, so a view group that is some other
/// row — a cell with no player, a layout this has not seen — yields nothing and
/// is left alone rather than being decorated on a guess.
static UIView *FBPControlRowAnchor(UIView *row) {
    UIView *leftmost = nil;

    for (UIView *view in row.subviews) {
        NSString *identifier = view.accessibilityIdentifier;
        if (identifier.length == 0) continue;
        if (![identifier isEqualToString:@"settings"] &&
            ![identifier isEqualToString:@"audio-mute-button"] &&
            ![identifier isEqualToString:@"rotate_landscape"]) {
            continue;
        }
        if (!leftmost || CGRectGetMinX(view.frame) < CGRectGetMinX(leftmost.frame)) {
            leftmost = view;
        }
    }

    return leftmost;
}

/// Whether a view beside the icons is one of them. A live broadcast carries a
/// Create Clip button with no identifier to match on, so the test is a picture.
/// Not being a control: the slash beside the elapsed time is an
/// FBRichTextComponentView, and FBRichTextView descends from UIControl.
static BOOL FBPIsControlIcon(UIView *view) {
    if (view.tag == kFBPPlayerDownloadTag) return NO;
    if (view.hidden || view.alpha < 0.01) return NO;
    if ([view isKindOfClass:UIImageView.class]) return YES;
    for (UIView *sub in view.subviews) {
        if ([sub isKindOfClass:UIImageView.class]) return YES;
    }
    return NO;
}

/// One gap left of the leftmost icon, both measured off the row: a broadcast
/// with a Create Clip button starts further left than one without, and the gap
/// it leaves is not the one the rest of the run uses. Icons come in pairs, a
/// picture and the tap area over it, so centres that meet count once.
static BOOL FBPPlayerDownloadSpot(UIView *row, UIView *known, CGPoint *spot) {
    CGFloat line = CGRectGetMidY(known.frame);
    CGFloat tolerance = CGRectGetHeight(known.frame);

    NSMutableArray<NSNumber *> *centres = [NSMutableArray array];
    for (UIView *view in row.subviews) {
        if (!FBPIsControlIcon(view)) continue;
        if (fabs(CGRectGetMidY(view.frame) - line) > tolerance) continue;
        CGFloat centre = CGRectGetMidX(view.frame);
        BOOL seen = NO;
        for (NSNumber *other in centres) {
            if (fabs(other.doubleValue - centre) < 1.0) { seen = YES; break; }
        }
        if (!seen) [centres addObject:@(centre)];
    }
    if (centres.count == 0) return NO;

    [centres sortUsingSelector:@selector(compare:)];
    CGFloat first = centres.firstObject.doubleValue;
    CGFloat step = kFBPControlStep;
    if (centres.count > 1) {
        CGFloat gap = centres[1].doubleValue - first;
        if (gap > 0) step = gap;
    }

    CGFloat x = first - step;
    if (x < kFBPControlTapSize / 2) return NO;

    *spot = CGPointMake(x, line);
    return YES;
}

#pragma mark - Finding the player

/// The player this row belongs to, searched for only inside the button's own
/// ComponentKit cell: a feed lays several videos out at once, and a wider
/// search would hand the user someone else's video.
static id FBPPlayerViewForButton(UIView *button) {
    UIView *cell = button.superview;
    while (cell && ![NSStringFromClass([cell class])
                        containsString:@"CollectionViewCell"]) {
        cell = cell.superview;
    }
    if (!cell) return nil;

    Class playerClass = NSClassFromString(@"FBVideoPlayerComponentStatefulView");
    if (!playerClass) return nil;

    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:cell];
    while (queue.count) {
        UIView *view = queue.firstObject;
        [queue removeObjectAtIndex:0];
        if ([view isKindOfClass:playerClass]) return view;
        [queue addObjectsFromArray:view.subviews];
    }

    return nil;
}

/// What this video is playing through, or nil where the view has let go of it.
static id FBPPlaybackControllerForButton(UIView *button) {
    return FBPDownloadSafeObjectGetter(FBPPlayerViewForButton(button),
                                       @"videoController");
}

/// The controller a sheet can be presented from: the innermost one holding this
/// view, then whatever it has already presented.
static UIViewController *FBPPresenterForView(UIView *view) {
    UIViewController *controller = nil;

    for (UIResponder *responder = view; responder; responder = responder.nextResponder) {
        if ([responder isKindOfClass:UIViewController.class]) {
            controller = (UIViewController *)responder;
            break;
        }
    }

    while (controller.presentedViewController) {
        controller = controller.presentedViewController;
    }

    return controller;
}

#pragma mark - Button handler

@interface FBPPlayerDownloadHandler : NSObject
@property (class, readonly) FBPPlayerDownloadHandler *shared;
@end

@implementation FBPPlayerDownloadHandler

+ (FBPPlayerDownloadHandler *)shared {
    static FBPPlayerDownloadHandler *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [[self alloc] init]; });
    return shared;
}

- (void)touchDown:(UIButton *)sender { sender.alpha = 0.45; }
- (void)touchFinished:(UIButton *)sender { sender.alpha = 1.0; }

- (void)downloadPressed:(UIButton *)sender {
    sender.alpha = 1.0;

    id controller = FBPPlaybackControllerForButton(sender);

    // Said rather than hidden. A broadcast ends while it is being watched, so a
    // button that came and went would appear mid-playback and read as a glitch;
    // and a button simply missing teaches the user nothing about why.
    if (FBPDownloadItemIsBroadcastingNow(
            FBPDownloadSafeObjectGetter(controller, @"currentVideoPlaybackItem"))) {
        // The tweak's own card, which keeps "Facebook Plus" centred above the
        // message on an iOS that lays a UIAlertController out leading.
        [FBPAlert showWithTitle:FBPL(@"download.appName")
                        message:FBPL(@"download.live.running")
                    cancelTitle:nil
                   confirmTitle:FBPL(@"common.ok")
                    destructive:NO
                      onConfirm:nil
                       onCancel:nil];
        FBPTraceFire("downloads.player.live.refused");
        return;
    }

    FBPDownloadSource *source = FBPDownloadSourceFromPlaybackController(controller);

    if (source.variants.count == 0) {
        [FBPToastManager.shared showMessage:FBPL(@"download.reel.noLink")
                                    success:NO];
        return;
    }

    FBPTraceFire("downloads.player.tap");

    NSString *videoID = [source.videoID copy];
    NSString *title = [source.mediaTitle copy];
    NSURL *thumbnailURL = [source.thumbnailURL copy];

    // Re-resolved on the pick, as the Reels sheet does: signed URLs carry a
    // short `oe=` expiry and the sheet can sit open. The guard is the same too —
    // a row now describing another video must not swap this download's URL.
    __weak UIButton *weakSender = sender;

    FBPDownloadPresentPicker(
        source.variants,
        FBPPresenterForView(sender),
        sender,
        ^NSArray<FBPDownloadVariant *> *{
            UIButton *sender = weakSender;
            if (!sender) return nil;

            FBPDownloadSource *again = FBPDownloadSourceFromPlaybackController(
                FBPPlaybackControllerForButton(sender));
            if (videoID && again.videoID &&
                ![again.videoID isEqualToString:videoID]) {
                return nil;
            }
            return again.variants;
        },
        ^(FBPDownloadVariant *variant) {
            FBPStartVideoDownload(variant, videoID, title, thumbnailURL);
        });
}

@end

#pragma mark - Placing the button

static UIButton *FBPMakePlayerDownloadButton(void) {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
    button.tag = kFBPPlayerDownloadTag;
    button.backgroundColor = UIColor.clearColor;
    button.accessibilityLabel = FBPL(@"download.video.a11y");
    button.imageView.contentMode = UIViewContentModeScaleAspectFit;
    button.contentEdgeInsets = UIEdgeInsetsMake(kFBPControlIconInset,
                                                kFBPControlIconInset,
                                                kFBPControlIconInset,
                                                kFBPControlIconInset);
    [button setImage:[UIImage fbp_imageNamed:@"download"]
            forState:UIControlStateNormal];

    FBPPlayerDownloadHandler *handler = FBPPlayerDownloadHandler.shared;
    [button addTarget:handler
               action:@selector(touchDown:)
     forControlEvents:UIControlEventTouchDown];
    [button addTarget:handler
               action:@selector(touchFinished:)
     forControlEvents:UIControlEventTouchCancel |
                      UIControlEventTouchDragExit |
                      UIControlEventTouchUpOutside];
    [button addTarget:handler
               action:@selector(downloadPressed:)
     forControlEvents:UIControlEventTouchUpInside];

    return button;
}

/// Put our button in the row, or take it out when the feature is off. It goes
/// in the container Facebook itself hides and shows, so the button comes and
/// goes with the controls without this having to watch anything.
static void FBPEnsurePlayerDownloadButton(UIView *row) {
    if (!row) return;

    UIView *existing = [row viewWithTag:kFBPPlayerDownloadTag];

    if (![FBPPrefs.shared boolForKey:FBPKeyReelsDownloaderEnabled]) {
        [existing removeFromSuperview];
        return;
    }

    // The named icons only say this is a player's control row.
    UIView *anchor = FBPControlRowAnchor(row);
    if (!anchor) return;

    CGPoint spot;
    if (!FBPPlayerDownloadSpot(row, anchor, &spot)) return;

    UIButton *button = [existing isKindOfClass:UIButton.class]
                           ? (UIButton *)existing
                           : nil;
    if (!button) {
        button = FBPMakePlayerDownloadButton();
        [row addSubview:button];
        FBPTraceFire("downloads.player.button.placed");
    }

    // Centres, not frames: the row mixes 20pt glyphs with 36pt tap areas, and
    // only their centres share a line.
    button.bounds = CGRectMake(0, 0, kFBPControlTapSize, kFBPControlTapSize);
    button.center = spot;
    [row bringSubviewToFront:button];
}

#pragma mark - Hook

// Declared so -superview can be read off self: logos forward-declares a hooked
// class, which leaves even UIView's own properties unreachable on it.
@interface FBVideoScrubberExpandedView : UIView
@end

%group FBPVideoPlayerDownload

// The scrubber is the one view in this row with a class of its own, and it is
// laid out whenever the row is: a recycled cell re-lays it out, so the button
// is re-placed against that video's controls rather than left on the old one.
%hook FBVideoScrubberExpandedView

- (void)layoutSubviews {
    %orig;
    FBPEnsurePlayerDownloadButton(self.superview);
}

%end

%end

void FBPInitVideoPlayerDownloader(void) {
    if (!objc_getClass("FBVideoScrubberExpandedView")) return;
    // Latched: this runs from dyld's load notification, once per image, and a
    // group installed twice makes %orig call the previous hook rather than the
    // original method.
    FBP_ONCE(gPlayerDownload) { %init(FBPVideoPlayerDownload); }
}
