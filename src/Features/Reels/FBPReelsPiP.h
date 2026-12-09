// Reels picture-in-picture: Facebook's own, switched on.
//
// The app already ships a complete PIP stack — FBVideoPictureInPictureManager,
// with its own candidate player, its own AVKit controller and its own
// auto-start-on-background — behind the `video_picture_in_picture_enabled`
// preference, which is off. All this does is turn it on and ask it to start.
//
// An earlier version of this file ran a second AVPlayer of our own. That cannot
// work: only one PIP controller may hold the system slot, and Facebook's holds
// it, so AVKit refused ours with AVKitErrorDomain -1001 and the floating window
// span forever on its placeholder. Backgrounding the app to force the issue only
// made it worse — the system pauses an app-owned AVPlayer the moment the app
// leaves the foreground, so there were no frames to show either.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface FBPReelsPiP : NSObject

/// Turn Facebook's own PIP on (or off, following the toggle) and switch on the
/// fixes its own rollout flags gate, including the one for the stuck placeholder.
/// Cheap and idempotent: call it whenever the toggle may have changed.
+ (void)applyPreference;

/// Ask Facebook to put the reel now playing into PIP. NO when its manager is
/// not there yet or has no eligible player — the caller then tells the user.
+ (BOOL)start;

/// Whether Facebook's PIP is on screen or on its way there. Anything that would
/// take the audio session away has to ask first: PIP is the one case where
/// backgrounding the app must leave playback running.
+ (BOOL)isActive;

@end

NS_ASSUME_NONNULL_END
