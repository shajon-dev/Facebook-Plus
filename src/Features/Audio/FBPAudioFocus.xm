%config(generator=internal);

// Audio focus. Passive feed autoplay must leave other apps' audio (music,
// podcasts, video) playing; a deliberate tap on a video, a Reel, or a Story may
// take exclusive focus. Leaving a video for the feed or backgrounding the app
// releases that focus, so nothing keeps playing after the video is gone.
//
// Facebook sets its session category through AVAudioSession. The four setters
// are all hooked: a Playback request that is not backed by a deliberate tap and
// would talk over other audio is rewritten to Ambient, which mixes.

#import "FBPlus.h"
#import "FBPPrefs.h"
#import "FBPReelsPiP.h"

#import <AVFoundation/AVFoundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

static const NSTimeInterval kTapRecency      = 0.85; // a content tap reads as intent this long
static const NSTimeInterval kFeedVideoWindow = 1.5;  // a re-tap on a video bypasses the guard
static const NSTimeInterval kReelsWindow     = 3.0;
static const NSTimeInterval kStoryWindow     = 5.0;
static const NSTimeInterval kReleaseGuard    = 3.0;  // passive autoplay may not re-grab this soon
static const NSTimeInterval kTapMaxDuration  = 0.45;
static const CGFloat        kTapMaxTravel    = 14.0;

static NSTimeInterval gLastContentTap = 0.0;
static NSTimeInterval gFeedVideoUntil = 0.0;
static NSTimeInterval gReelsUntil     = 0.0;
static NSTimeInterval gStoryUntil     = 0.0;
static NSTimeInterval gGuardUntil     = 0.0;
static BOOL           gExclusive      = NO; // Facebook currently holds focus we allowed

static NSMapTable<UITouch *, NSValue *>  *gTouchPoint; // touch -> began location
static NSMapTable<UITouch *, NSNumber *> *gTouchTime;  // touch -> began uptime

static inline NSTimeInterval FBPNow(void) { return NSProcessInfo.processInfo.systemUptime; }

static inline BOOL FBPIsPlayback(AVAudioSessionCategory category) {
    return [category isEqualToString:AVAudioSessionCategoryPlayback];
}

/// A deliberate playback is in progress or was just requested.
static BOOL FBPIntentActive(void) {
    NSTimeInterval now = FBPNow();
    return (gLastContentTap > 0.0 && now - gLastContentTap <= kTapRecency) ||
           gFeedVideoUntil > now || gReelsUntil > now || gStoryUntil > now;
}

/// YES: rewrite this Playback request to Ambient so other audio keeps playing.
static BOOL FBPShouldDowngrade(AVAudioSession *session, AVAudioSessionCategory category) {
    if (!FBPEnabled(FBPKeyAudioFocus)) return NO;
    if (!FBPIsPlayback(category)) return NO;
    // A floating window is the user watching on purpose, and Ambient would mute
    // it. Never downgrade the session PIP is playing through.
    if ([FBPReelsPiP isActive]) return NO;
    if (FBPIntentActive()) return NO;           // deliberate: allow it to take focus
    if (gGuardUntil > FBPNow()) return YES;      // just released: hold autoplay off briefly
    return session.isOtherAudioPlaying;          // passive: yield only to real audio
}

/// Force Ambient + deactivate, so audio stops and other apps are told to resume.
/// Re-enters the hooks through the Ambient branch, which forwards unchanged.
static void FBPRelease(BOOL armGuard) {
    if (!FBPEnabled(FBPKeyAudioFocus) || !gExclusive) return;
    // Deactivating the session is what the system reads as "this app has
    // stopped playing", and it closes picture-in-picture with it — so
    // backgrounding the app took the floating window down with it. While PIP
    // holds the audio there is nothing to release.
    if ([FBPReelsPiP isActive]) return;
    gExclusive = NO;
    if (armGuard) {
        gGuardUntil = FBPNow() + kReleaseGuard;
        gLastContentTap = gFeedVideoUntil = gReelsUntil = gStoryUntil = 0.0;
    }
    AVAudioSession *session = AVAudioSession.sharedInstance;
    [session setCategory:AVAudioSessionCategoryAmbient
             withOptions:AVAudioSessionCategoryOptionMixWithOthers
                   error:nil];
    [session setActive:NO
           withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation
                 error:nil];
}

/// Classify a finished tap. Only the video/story content surfaces grant intent;
/// a tab-bar or chrome tap resolves here with none. Everything else falls
/// through without arming anything, so passive scrolling never counts.
static void FBPClassifyTap(UIView *view) {
    for (UIView *cursor = view; cursor; cursor = cursor.superview) {
        NSString *name = NSStringFromClass(cursor.class);
        if ([name isEqualToString:@"FBVideoPlaybackContainerView"]) {
            gLastContentTap = FBPNow();
            gFeedVideoUntil = FBPNow() + kFeedVideoWindow;
            return;
        }
        if ([name isEqualToString:@"FDSStoriesTileInternalPressStateBackingView"]) {
            gLastContentTap = FBPNow();
            gStoryUntil = FBPNow() + kStoryWindow;
            return;
        }
        if ([name isEqualToString:@"FBTabBarItemDefaultView"] ||
            [name isEqualToString:@"FBFloatingTabBar.FBFloatingTabBarItemView"]) {
            NSString *label = cursor.accessibilityLabel ?: @"";
            if ([label localizedCaseInsensitiveContainsString:@"reel"] ||
                [label localizedCaseInsensitiveContainsString:@"video"]) {
                gLastContentTap = FBPNow();
                gReelsUntil = FBPNow() + kReelsWindow;
            }
            return;
        }
    }
}

#pragma mark - AVAudioSession

%group FBPAudioSession
%hook AVAudioSession

- (BOOL)setCategory:(AVAudioSessionCategory)category error:(NSError **)error {
    if (FBPShouldDowngrade(self, category)) return %orig(AVAudioSessionCategoryAmbient, error);
    if (FBPEnabled(FBPKeyAudioFocus) && FBPIsPlayback(category)) gExclusive = YES;
    return %orig;
}

- (BOOL)setCategory:(AVAudioSessionCategory)category
        withOptions:(AVAudioSessionCategoryOptions)options
              error:(NSError **)error {
    if (FBPShouldDowngrade(self, category))
        return %orig(AVAudioSessionCategoryAmbient,
                     options | AVAudioSessionCategoryOptionMixWithOthers, error);
    if (FBPEnabled(FBPKeyAudioFocus) && FBPIsPlayback(category)) {
        gExclusive = YES;
        if (FBPIntentActive()) options &= ~AVAudioSessionCategoryOptionMixWithOthers;
    }
    return %orig(category, options, error);
}

- (BOOL)setCategory:(AVAudioSessionCategory)category
               mode:(AVAudioSessionMode)mode
            options:(AVAudioSessionCategoryOptions)options
              error:(NSError **)error {
    if (FBPShouldDowngrade(self, category))
        return %orig(AVAudioSessionCategoryAmbient, mode,
                     options | AVAudioSessionCategoryOptionMixWithOthers, error);
    if (FBPEnabled(FBPKeyAudioFocus) && FBPIsPlayback(category)) {
        gExclusive = YES;
        if (FBPIntentActive()) options &= ~AVAudioSessionCategoryOptionMixWithOthers;
    }
    return %orig(category, mode, options, error);
}

- (BOOL)setCategory:(AVAudioSessionCategory)category
               mode:(AVAudioSessionMode)mode
 routeSharingPolicy:(AVAudioSessionRouteSharingPolicy)policy
            options:(AVAudioSessionCategoryOptions)options
              error:(NSError **)error {
    if (FBPShouldDowngrade(self, category))
        return %orig(AVAudioSessionCategoryAmbient, mode, policy,
                     options | AVAudioSessionCategoryOptionMixWithOthers, error);
    if (FBPEnabled(FBPKeyAudioFocus) && FBPIsPlayback(category)) {
        gExclusive = YES;
        if (FBPIntentActive()) options &= ~AVAudioSessionCategoryOptionMixWithOthers;
    }
    return %orig(category, mode, policy, options, error);
}

%end
%end // FBPAudioSession

#pragma mark - Tap intent

%group FBPAudioIntent
%hook UIApplication

- (void)sendEvent:(UIEvent *)event {
    %orig;
    if (!FBPEnabled(FBPKeyAudioFocus) || event.type != UIEventTypeTouches) return;
    for (UITouch *touch in event.allTouches) {
        if (touch.phase == UITouchPhaseBegan) {
            [gTouchPoint setObject:[NSValue valueWithCGPoint:[touch locationInView:nil]] forKey:touch];
            [gTouchTime setObject:@(FBPNow()) forKey:touch];
            continue;
        }
        if (touch.phase != UITouchPhaseEnded && touch.phase != UITouchPhaseCancelled) continue;

        NSValue *startValue = [gTouchPoint objectForKey:touch];
        NSNumber *startTime = [gTouchTime objectForKey:touch];
        [gTouchPoint removeObjectForKey:touch];
        [gTouchTime removeObjectForKey:touch];
        if (touch.phase != UITouchPhaseEnded || !startValue || !startTime) continue;

        CGPoint start = startValue.CGPointValue;
        CGPoint end = [touch locationInView:nil];
        CGFloat travel = hypot(end.x - start.x, end.y - start.y);
        if (FBPNow() - startTime.doubleValue > kTapMaxDuration || travel > kTapMaxTravel) continue;
        FBPClassifyTap(touch.view);
    }
}

%end
%end // FBPAudioIntent

#pragma mark - Release on feed return

%group FBPAudioFeedRelease
%hook FBNewsFeedViewController

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    FBPRelease(YES);
}

%end
%end // FBPAudioFeedRelease

#pragma mark - Story viewer lifecycle

%group FBPAudioStory
%hook FBSnacksViewerViewController

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    if (FBPEnabled(FBPKeyAudioFocus)) gStoryUntil = FBPNow() + kStoryWindow;
}

- (void)viewDidDisappear:(BOOL)animated {
    %orig;
    if (((UIViewController *)self).isBeingDismissed) FBPRelease(YES);
}

%end
%end // FBPAudioStory

#pragma mark - Init

void FBPInitAudioFocus(void) {
    FBP_ONCE(gAudioSession) {
        gTouchPoint = [NSMapTable weakToStrongObjectsMapTable];
        gTouchTime = [NSMapTable weakToStrongObjectsMapTable];
        %init(FBPAudioSession);
        %init(FBPAudioIntent);
        // Releasing when Facebook is backgrounded stops audio that would
        // otherwise keep playing after a video is left on screen.
        [NSNotificationCenter.defaultCenter
            addObserverForName:UIApplicationDidEnterBackgroundNotification
                        object:nil
                         queue:NSOperationQueue.mainQueue
                    usingBlock:^(NSNotification *note) { FBPRelease(NO); }];
    }

    if (objc_getClass("FBNewsFeedViewController")) {
        FBP_ONCE(gFeedRelease) { %init(FBPAudioFeedRelease); }
    } else {
        FBPLogOnce(@"audio: FBNewsFeedViewController not found — no feed-return release");
    }

    if (objc_getClass("FBSnacksViewerViewController")) {
        FBP_ONCE(gStoryLifecycle) { %init(FBPAudioStory); }
    } else {
        FBPLogOnce(@"audio: FBSnacksViewerViewController not found — no story release");
    }
}
