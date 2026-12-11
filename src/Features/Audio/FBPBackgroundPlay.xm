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
/// -_handleApplicationWillResignActive ends playback unless
/// config.enableBackgroundAudio and _enableClientBackgroundPlayback are both
/// set. Nothing in the shipped app sets either: the only writer is reached
/// through -setAllowPlayInBackground:, which has no caller. Setting the two
/// bytes and calling through takes Facebook's own early return, and keeps the
/// bookkeeping that removing the method instead had cost.
static ptrdiff_t gBGPlayerFlag = -1;     // _enableClientBackgroundPlayback
static ptrdiff_t gBGConfigAudio = -1;    // _playerConfig.enableBackgroundAudio

// shortcut: the in-struct offset is a constant rather than walked out of the
// struct's 346-field type encoding. Upgrade to that walk if a release moves it;
// the BOOL guard below turns a move into the feature not working.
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

    // Offsets from the runtime: a stale absolute one would corrupt a field.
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

/// Reels pauses on visibility, not on the app's lifecycle: every pause while
/// leaving carries the callsite fb_shorts_pause_video_on_exit_visible_range.
/// The same callback runs when a reel is scrolled past, which must still stop
/// it, so this only skips while the app itself is going away.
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

// FBVideoPlaybackController connects to the remote command centre only when
// the player answers yes here, so this is also the lock screen's controls.
static void FBPBackgroundPlayClaimLockScreen(void) {
    static BOOL installed = NO;
    if (installed) return;
    Class controller = objc_getClass("FNFVideoPlaybackController");
    if (!controller) return;
    installed = FBPForceBool("bgplay", controller, "playInBackgroundEnabled", YES, NO);
}

void FBPInitBackgroundPlay(void) {
    // Own latches: these arrive with different images than the flags below.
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

    // Both players: the surfaces talk to one, the other holds the audio.
    FBPForceBool("bgplay", playback, "enablePlayInBackground", YES, NO);
    FBPForceBool("bgplay", playback, "allowPlayInBackground", YES, NO);
    FBPForceBool("bgplay", player, "allowPlayInBackground", YES, NO);
    FBPForceBool("bgplay", player, "playInBackgroundEnabled", YES, NO);

    // The audio session client's own switch, read when the session is set up.
    FBPForceBool("bgplay", audioClient, "enableBackgroundAudio", YES, NO);

    // The manager asks these before enforcing its no-window audio guard.
    FBPForceBool("bgplay", udd, "enablePipNoWindowBackgroundAudioGuard", NO, NO);
    FBPForceBool("bgplay", udd, "enablePipNoWindowBackgroundAudioGuardV2", NO, NO);

    installed = YES;
    FBPLogOnce(@"[bgplay] gates opened (players + audio session + no-window guard)");
}
