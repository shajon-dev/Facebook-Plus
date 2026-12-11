// See FBPBackgroundPlay.h.

#import "FBPBackgroundPlay.h"

#import <objc/message.h>
#import <objc/runtime.h>
#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>

#import "FBPlus.h"
#import "FBPPrefs.h"
#import "FBPForce.h"

static NSString *const kFBPBGUddConfig = @"_TtC11FBUddConfig11FBUddConfig";


/// Letting Facebook decide not to tear the player down.
///
/// -[FNFSynchronousPlayer _handleApplicationWillResignActive] is what ends
/// playback, and it already has a branch that skips the teardown entirely:
///
///     if (!(config.enableBackgroundAudio && _enableClientBackgroundPlayback)
///      && !(config.enablePiPRenderingFix && _isPlayerFlushedForBackgrounded))
///             tear down
///
/// Both halves of the first pair ship off, and nothing in the app ever turns
/// the second one on: the only writer is -setEnableClientBackgroundPlayback:,
/// reached through -_updatePlayInBackground, which in turn is only sent from
/// -setAllowPlayInBackground: and -setPictureInPicturePlaybackActive:, and
/// neither of those has a caller anywhere in the app. So the branch is dead
/// code in the shipped build and the teardown always runs.
///
/// Setting both bytes and then calling through is the whole fix. Removing the
/// method instead, which is what this did at first, stopped the pause but
/// skipped the bookkeeping the rest of the player expects: video came back
/// stuttering and silent. Here the method still runs and Facebook takes its
/// own early return.
static ptrdiff_t gBGPlayerFlag = -1;     // _enableClientBackgroundPlayback
static ptrdiff_t gBGConfigAudio = -1;    // _playerConfig.enableBackgroundAudio

// shortcut: the field's offset inside the config struct is a constant, not read
// from the struct's type encoding, which would mean walking 346 nested fields at
// runtime. Upgrade to that walk if a Facebook release ever moves it; the guard
// below refuses to write where the byte is not already a BOOL, so a move shows
// up as the feature quietly not working rather than as a corrupted field.
static const ptrdiff_t kBGAudioInConfig = 0x62;

%group FBPBackgroundPlayPlayer

%hook FNFSynchronousPlayer

- (void)_handleApplicationWillResignActive {
    if (gBGPlayerFlag >= 0 && gBGConfigAudio >= 0) {
        uint8_t *bytes = (uint8_t *)(__bridge void *)self;
        if (bytes[gBGPlayerFlag] <= 1 && bytes[gBGConfigAudio] <= 1) {
            bytes[gBGPlayerFlag] = 1;
            bytes[gBGConfigAudio] = 1;
        }
    }
    %orig;
}

%end

%end // FBPBackgroundPlayPlayer

static void FBPBackgroundPlayHoldPlayerAwake(void) {
    static BOOL installed = NO;
    if (installed) return;
    Class sync = objc_getClass("FNFSynchronousPlayer");
    if (!sync) return;

    // Offsets from the runtime rather than from the build we read: an absolute
    // offset written into the wrong field would be far worse than not working.
    Ivar flag = class_getInstanceVariable(sync, "_enableClientBackgroundPlayback");
    Ivar config = class_getInstanceVariable(sync, "_playerConfig");
    if (!flag || !config) {
        FBPLogOnce(@"bgplay: the player's background fields are not on this build");
        installed = YES;
        return;
    }
    gBGPlayerFlag = ivar_getOffset(flag);
    gBGConfigAudio = ivar_getOffset(config) + kBGAudioInConfig;

    installed = YES;
    %init(FBPBackgroundPlayPlayer);
    FBPLog(@"[bgplay] the player will keep itself alive (flag +0x%lx, config +0x%lx)",
           (long)gBGPlayerFlag, (long)gBGConfigAudio);
}

/// Reels pauses on visibility, not on the app's lifecycle.
///
/// The device log settled this: every pause while leaving the app carries the
/// callsite fb_shorts_pause_video_on_exit_visible_range. ComponentKit tells the
/// viewer its component left the visible range, and the viewer stops the reel.
/// That is why holding off the resign-active handlers changed nothing: the
/// pause was never coming from them.
///
/// The same callback runs when a reel is simply scrolled past, and stopping
/// that would break the feed, so it is only skipped while the app itself is
/// going away. Scrolling happens with the app active; leaving does not.
%group FBPBackgroundPlayViewer

%hook FBShortsViewerVideoPlayerComponentController

- (void)componentExitedVisibleRange:(id)component {
    if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) {
        FBPLog(@"[bgplay] the reel left the screen with the app, keeping it playing");
        return;
    }
    %orig;
}

%end

%end // FBPBackgroundPlayViewer

static void FBPBackgroundPlayKeepVisible(void) {
    static BOOL installed = NO;
    if (installed) return;
    Class viewer = objc_getClass("FBShortsViewerVideoPlayerComponentController");
    if (!viewer) return;
    if (![viewer instancesRespondToSelector:@selector(componentExitedVisibleRange:)]) {
        FBPLogOnce(@"bgplay: the viewer has no visible-range callback on this build");
        installed = YES;
        return;
    }
    installed = YES;
    %init(FBPBackgroundPlayViewer);
    FBPLog(@"[bgplay] the reel will not be stopped for leaving the screen");
}

// Also what decides whether the lock screen gets its playback controls:
// -[FBVideoPlaybackController _applicationWillResignActive] connects to the
// remote command centre only when the player answers yes here, and disconnects
// otherwise. Forcing the answer rather than the ivar behind it also covers
// muted and audio-restricted videos, which the real getter refuses.
static void FBPBackgroundPlayClaimLockScreen(void) {
    static BOOL installed = NO;
    if (installed) return;
    Class controller = objc_getClass("FNFVideoPlaybackController");
    if (!controller) return;
    installed = FBPForceBool("bgplay", controller, "playInBackgroundEnabled", YES, NO);
}

void FBPInitBackgroundPlay(void) {
    // Keeps its own latches: these arrive with different images than the flags
    // below, and this is the half that actually decides whether playback ends.
    FBPBackgroundPlayHoldPlayerAwake();
    FBPBackgroundPlayClaimLockScreen();
    FBPBackgroundPlayKeepVisible();

    static BOOL installed = NO;
    if (installed) return;

    Class playback = objc_getClass("FBVideoPlaybackController");
    Class player = objc_getClass("FNFVideoPlaybackController");
    Class audioClient = objc_getClass("FBVideoPlayerAudioSessionClient");
    Class udd = NSClassFromString(kFBPBGUddConfig);
    if (!playback || !player || !audioClient || !udd) return;

    // The two players. FBVideoPlaybackController is what the surfaces talk to;
    // FNFVideoPlaybackController is the one actually holding the audio.
    FBPForceBool("bgplay", playback, "enablePlayInBackground", YES, NO);
    FBPForceBool("bgplay", playback, "allowPlayInBackground", YES, NO);
    FBPForceBool("bgplay", player, "allowPlayInBackground", YES, NO);
    FBPForceBool("bgplay", player, "playInBackgroundEnabled", YES, NO);

    // The audio session client's own switch, read when the session is set up.
    FBPForceBool("bgplay", audioClient, "enableBackgroundAudio", YES, NO);

    // The guard that ends background audio when picture-in-picture has no
    // window. Both rollouts are off here, which is what the manager asks
    // before it enforces anything, so the enforcement never runs.
    FBPForceBool("bgplay", udd, "enablePipNoWindowBackgroundAudioGuard", NO, NO);
    FBPForceBool("bgplay", udd, "enablePipNoWindowBackgroundAudioGuardV2", NO, NO);

    installed = YES;
    FBPLog(@"[bgplay] gates opened (players + audio session + no-window guard)");
}
