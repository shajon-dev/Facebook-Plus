// The rest of the Reels chrome, for when the eye toggle is on.
//
// Hiding the per-reel overlay leaves Facebook's own player chrome up: the
// header and the seek bar are not in the reel at all but views the player
// controller holds itself, _headerContainerView and _persistentScrubberView
// among them. Both paths reach a view only through object_getIvar on that
// controller, so neither can reach a child of the window: the tweak's own
// buttons stay, and so do the centre playback controls, which are not ivars
// of it. The restore touches only what this file marked, so a pill Facebook
// meant to keep hidden stays hidden.
//
// ComponentKit re-mounts a hidden view at full alpha, which is the flicker, so
// nothing here keeps a list to re-hide: every layout pass re-reads the ivars in
// the same pass that mounted them. Each trigger traces under its own name, and
// a pass that caught something traces again, so the log tells a re-assert that
// never ran from one that found nothing to do.

#import "FBPlus.h"
#import "FBPPrefs.h"
#import "FBPHeaders.h"
#import "FBPTrace.h"

#import <objc/runtime.h>

// The live eye-toggle state, exported by FBPReelsDownloader.xm.
extern BOOL FBPReelsOverlayHiddenNow(void);

#pragma mark - The chrome

static NSArray<NSString *> *FBPReelsChromeIvarNames(void) {
    static NSArray<NSString *> *names = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        names = @[
            @"_headerContainerView",
            @"_persistentScrubberView",
            @"_scrubberTakeBackZoneView",
            @"_commentBarScrubberTakeBackZoneView",
            @"_ftbScrubberTakeBackZoneView",
            @"_ftbScrubberMountedBar",
            @"_dynamicFooterView",
            @"_commentContainerView",
            @"_unifiedPlayerDisclaimerView",
            @"_videoBadgingView",
            @"_liveNavigationPillView",
            @"_peekPillView",
            @"_playbackSpeedLockUpFooterView",
            @"_aiStylesReceiverBottomBarView",
        ];
    });
    return names;
}

// Set on each view this file hid, so untoggling restores what we hid and not
// what Facebook had hidden.
static const void *kFBPChromeHiddenByUsKey = &kFBPChromeHiddenByUsKey;

static UIView *FBPReelsChromePiece(UIViewController *player, NSString *name) {
    Ivar ivar = class_getInstanceVariable(object_getClass(player), name.UTF8String);
    if (!ivar)
        return nil;

    id value = object_getIvar(player, ivar);
    return [value isKindOfClass:UIView.class] ? (UIView *)value : nil;
}

/// Brings the chrome in line with @c stripped. Answers how many views it had to
/// change, which is non-zero only on the toggle itself or on a re-mount.
static NSUInteger FBPReelsChromeApply(UIViewController *player, BOOL stripped) {
    if (!player)
        return 0;

    NSUInteger changed = 0;
    for (NSString *name in FBPReelsChromeIvarNames()) {
        UIView *piece = FBPReelsChromePiece(player, name);
        if (!piece)
            continue;

        if (stripped) {
            if (piece.hidden)
                continue;
            piece.hidden = YES;
            objc_setAssociatedObject(piece, kFBPChromeHiddenByUsKey, @YES,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            changed++;
        } else if (objc_getAssociatedObject(piece, kFBPChromeHiddenByUsKey)) {
            piece.hidden = NO;
            objc_setAssociatedObject(piece, kFBPChromeHiddenByUsKey, nil,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            changed++;
        }
    }
    return changed;
}

static void FBPReelsChromeSyncPlayer(UIViewController *player, const char *trace) {
    if (!FBPEnabled(FBPKeyReelsHideOverlay))
        return;

    FBPTraceFire(trace);
    if (FBPReelsChromeApply(player, FBPReelsOverlayHiddenNow()) > 0) {
        // A pass that had work to do: the toggle, or chrome mounted again.
        FBPTraceFire("reels.chrome.changed");
    }
}

#pragma mark - Keeping it in step

%group FBPReelsChrome

%hook FBVideoHomeUnifiedPlayerViewController

- (void)viewDidLayoutSubviews {
    %orig;
    FBPReelsChromeSyncPlayer((UIViewController *)self, "reels.chrome.layoutPass");
}

// Fires when the seek bar asks to lay itself out again, which happens without a
// pass of the player's own.
- (void)persistentScrubberViewShouldUpdateLayout {
    %orig;
    FBPReelsChromeSyncPlayer((UIViewController *)self, "reels.chrome.scrubberPass");
}

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    FBPReelsChromeSyncPlayer((UIViewController *)self, "reels.chrome.appeared");
}

%end

%end // FBPReelsChrome

#pragma mark - Init

void FBPInitReelsChromeHooks(void) {
    Class player = objc_getClass("FBVideoHomeUnifiedPlayerViewController");
    if (player &&
        [player instancesRespondToSelector:@selector(viewDidLayoutSubviews)] &&
        class_getInstanceVariable(player, "_headerContainerView") &&
        class_getInstanceVariable(player, "_persistentScrubberView")) {
        FBP_ONCE(gReelsChrome) { %init(FBPReelsChrome); }
    } else {
        FBPLogOnce(@"Reels unified player chrome ivars not found — "
                   @"header and seek bar stay up with the overlay hidden");
    }
}
