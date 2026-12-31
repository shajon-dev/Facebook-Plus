#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import "FBPTrace.h"

NS_ASSUME_NONNULL_BEGIN

#pragma mark - Logging

// Recorded to the exportable log in release as well as debug; DEBUG also prints.
#ifdef DEBUG
#define FBPLog(fmt, ...)                                                       \
    do {                                                                       \
        NSLog(@"[Facebook Plus] " fmt, ##__VA_ARGS__);                          \
        FBPTraceEmit([NSString stringWithFormat:(fmt), ##__VA_ARGS__]);         \
    } while (0)
#else
#define FBPLog(fmt, ...) FBPTraceEmit([NSString stringWithFormat:(fmt), ##__VA_ARGS__])
#endif

#pragma mark - Deferred hook installation

/// Installs a hook group once: FBPEntry re-runs the installers per dyld image.
#define FBP_ONCE(name) static BOOL name = NO; if (!name && (name = YES))

/// Used inside an FBPInit*, not FBPLog: installers re-run per dyld image.
#define FBPLogOnce(fmt, ...)                                                   \
    do {                                                                       \
        static BOOL _fbp_logged_once = NO;                                     \
        if (!_fbp_logged_once) {                                               \
            _fbp_logged_once = YES;                                            \
            FBPLog(fmt, ##__VA_ARGS__);                                        \
        }                                                                      \
    } while (0)

#pragma mark - Notifications

extern NSNotificationName const FBPSettingsDidChangeNotification;

/// userInfo carries @c FBPTabBarFractionKey, an NSNumber<double>, 0 = visible.
extern NSNotificationName const FBPTabBarVisibilityDidChangeNotification;
extern NSString *const FBPTabBarFractionKey;

#pragma mark - Preference keys

// Feed
extern NSString *const FBPKeyNoAds;             // Remove sponsored units
extern NSString *const FBPKeyNoRecs;            // Remove ENGAGEMENT recommendations
extern NSString *const FBPKeyNoPYMK;            // Remove "People you may know"
extern NSString *const FBPKeyNoReels;           // Remove Reels from the feed
extern NSString *const FBPKeyNoStories;         // Remove stories from the feed
extern NSString *const FBPKeyNoMainStories;     // Remove top Stories tray
extern NSString *const FBPKeyNoStoryPYMK;       // Remove PYMK from the story tray
extern NSString *const FBPKeyNoThreads;         // Remove the Threads promo unit
extern NSString *const FBPKeyNoGroupSuggestions;// Remove "groups you should join"
extern NSString *const FBPKeyNoSuggestedPages;  // Remove "suggested pages for you"
extern NSString *const FBPKeyNoSurveys;         // Remove "are you interested in this post?" surveys
extern NSString *const FBPKeyNoAILabels;        // Hide the "made with AI" badge
extern NSString *const FBPKeyKeepFeedPosition;  // Come back to the feed where you left it
extern NSString *const FBPKeyStartupTab;        // Bookmark id of the tab to open on; empty is Facebook's own
extern NSString *const FBPKeyNoSeenPosts;       // Keep posts already scrolled past out of the feed
extern NSString *const FBPKeyNoAutoRefresh;     // Serve the feed that was left, not a fresh one
extern NSString *const FBPKeyNoTelemetry;       // Hold back the background ad and usage reports
extern NSString *const FBPKeyNoWatchHistory;    // Stop reporting which Reels were watched
extern NSString *const FBPKeyNoOSUpdateNag;     // Remove Facebook's "Update your iPhone" screen
extern NSString *const FBPKeyNoCommentProductBanner; // Remove the affiliate/product link banner in the comment sheet
extern NSString *const FBPKeyNoCommentEmojiBar; // Remove the quick reaction emoji bar above the comment composer
extern NSString *const FBPKeyNoMessengerBar;    // Remove the bars, cards and links that open Messenger from a post or its comments
extern NSString *const FBPKeyAllComments;       // Open a post's comments on All comments rather than Most relevant
extern NSString *const FBPKeyNoReelsRecommended; // Remove the "Recommended" mid-card interstitial in Reels
extern NSString *const FBPKeyNoReelsSearchBar;  // Remove the search suggestion bar under a reel's description
extern NSString *const FBPKeyNoReelsCards;      // Remove the full-page cards wedged between reels
extern NSString *const FBPKeyNoReelsFollow;     // Remove the Follow pill beside a reel author's name

// Confirmations (opt-in: guard an action behind a prompt)
extern NSString *const FBPKeyConfirmComment;    // Confirm before posting a comment
extern NSString *const FBPKeyConfirmFriend;     // Confirm before a friend-request action
extern NSString *const FBPKeyConfirmShare;      // Confirm before sharing
extern NSString *const FBPKeyConfirmFollow;     // Confirm before following / joining
extern NSString *const FBPKeyConfirmPost;       // Confirm before publishing a post

// Downloads
extern NSString *const FBPKeyReelsDownloaderEnabled;
extern NSString *const FBPKeyStoryDownloaderEnabled;
extern NSString *const FBPKeyDownloadQualityPicker;

// Reels
extern NSString *const FBPKeyReelsHideOverlay;  // Strip the Reels overlay (always on; no toggle)
extern NSString *const FBPKeyReelsPiPEnabled;   // Show the Reels picture-in-picture button
extern NSString *const FBPKeyReelsHideSeekBar;  // Keep the Reels seek bar off the screen
extern NSString *const FBPKeyReelsCinema;       // Full-screen Reels: hide the tab bar and fill the gap

// Stories
extern NSString *const FBPKeyAnonymousStories;
extern NSString *const FBPKeyNoAutoNext;

extern NSString *const FBPKeyFeedLike;          // Confirm every like (feed + Reels)

// Appearance
extern NSString *const FBPKeyOLED;              // True-black background in dark mode
extern NSString *const FBPKeyOLEDDividers;      // Show the faint post separators in OLED mode (off = fully black feed)
extern NSString *const FBPKeyHideSidebarUpgrades;     // Hide the "Upgrades" row in the left menu
extern NSString *const FBPKeyHideSidebarAlsoFromMeta; // Hide the "Also from Meta" row in the left menu
extern NSString *const FBPKeyGlassTabBar;       // Liquid glass behind the floating tab bar (iOS 26+)
extern NSString *const FBPKeyHideReelsTab;      // Take the Reels / Video tab out of the tab bar
extern NSString *const FBPKeyFeedsTab;          // A Feeds button on the tab bar
extern NSString *const FBPKeyTabOrder;          // Bookmark ids, leftmost first; empty is Facebook's order
extern NSString *const FBPKeyCustomWordmark;   // Our own words in place of Facebook's logotype
extern NSString *const FBPKeyWordmarkText;     // The words to draw, at most 15 characters

/// What the wordmark starts out saying, and the most of it that is drawn.
/// Not localized: a wordmark is a name, not a sentence.
extern NSString *const FBPDefaultWordmarkText;
extern const NSUInteger FBPWordmarkTextLimit;
extern NSString *const FBPKeyGlassNavBar;       // Facebook's own floating glass navigation bar on the feed (iOS 26+)
extern NSString *const FBPKeyDisableHDR;        // Force SDR rendering (clamp HDR photos and video)
extern NSString *const FBPKeyFont;              // Chosen UI font family ("" / unset = original)
extern NSString *const FBPKeyFontScale;         // Text size multiplier, any font ("" / unset = 1.0)

// Facebook Plus
extern NSString *const FBPKeyMetaPlus;          // Unlock paid subscriber benefits for preview
extern NSString *const FBPKeyMetaPlusMode;      // Unlock method: "direct" (force gates) or "trial" (simulate an active trial)

// Audio
extern NSString *const FBPKeyAudioFocus;        // Leave other apps' audio alone during passive playback

// Links
extern NSString *const FBPKeyLinksInSafari;     // Open external links in the default browser

// Diagnostics
extern NSString *const FBPKeyLogsKeep;          // keep the diagnostic log across launches
// Sideload compatibility
/// Pins keychain calls to the probed access group. SecRebinds.xm cannot see
/// this header and reads the raw @c "keychainRebind" key: keep the two in step.
extern NSString *const FBPKeyKeychainRebind;

extern NSString *const FBPKeyNotifClientSync;

/// Flatten the notifications page: no header row, no "See previous" fold.
extern NSString *const FBPKeyNotifFlatList;

/// Put the notifications page newest-first within each of its groups.
extern NSString *const FBPKeyNotifNewestFirst;

/// Diagnostic only: probes every feed model, costs a launch, defaults off.
extern NSString *const FBPKeyLogFeedUnits;

/// Diagnostic builds only: log every SecItem call the process makes. These
/// shims see the whole app's keychain traffic, so it defaults off.
extern NSString *const FBPKeyLogKeychain;

extern NSString *const FBPKeyNotifyUpdates;
extern NSString *const FBPKeyAutoClearCache;    // Sweep the caches on every launch
extern NSString *const FBPKeyCacheSchedule;     // Sweep on a UTC schedule instead: "off", "12" or "24" hours
extern NSString *const FBPKeyForceMaxQuality;   // Play every video at the tallest rung its ladder carries
extern NSString *const FBPKeyLanguage;          // In-tweak UI language ("" = English/Base, "fr", …)

extern NSString *const FBPKeyIntroduced;        // Onboarding has been shown
extern NSString *const FBPKeyLastNotifiedVersion; // Latest release the user was told about
extern NSString *const FBPKeyResolvedGitHubOwner; // GitHub owner last found live (primary or mirror)
extern NSString *const FBPKeyLastCacheSweep;    // When the caches were last swept, as a Unix time

#pragma mark - Confirmations

/// One shared latch, so the two confirmation paths (the ComponentKit forwarder
/// and the method-swizzle commit hooks) never stack a second prompt on a first.
#ifdef __cplusplus
extern "C" {
#endif
BOOL FBPConfirmPromptVisible(void);
void FBPSetConfirmPromptVisible(BOOL visible);
#ifdef __cplusplus
}
#endif

#pragma mark - Fonts

/// Reentrancy guard: the tweak's own UI and the font hooks themselves build
/// UIFont objects, which must fall through instead of being replaced again.
#ifdef __cplusplus
extern "C" {
#endif
BOOL FBPFontScopeActive(void);
void FBPSetFontScopeActive(BOOL active);
#ifdef __cplusplus
}
#endif

#pragma mark - Ads

/// Defined in FBPAdsHooks.xm and called from the single FBMemModelObject filter
/// in FBPFeedHooks, so that model stays hooked exactly once.
#ifdef __cplusplus
extern "C" BOOL FBPModelIsBlockedAd(id model);
extern "C" BOOL FBPModelIsMessengerLink(id model);   // FBPFeedMessengerBarHooks.xm
#else
extern BOOL FBPModelIsBlockedAd(id model);
#endif

#pragma mark - Accessibility identifiers used to locate Facebook views
// Stable across app versions because Facebook's own UI tests depend on them.

extern NSString *const FBPAXFeedLikeButton;     // cell-ufi-like-button
extern NSString *const FBPAXReelsLikeButton;    // shorts-like-top-button
extern NSString *const FBPAXNavSettingsButton;  // nav-settings-button

#pragma mark - Pre-main selector probe

/// Does @c cls, or a class it inherits from, define @c sel? Read rather than
/// resolved, for the reason written beside the definition in FBPlus.m.
#ifdef __cplusplus
extern "C" BOOL FBPClassDefinesSelector(Class _Nullable cls, SEL sel);
#else
extern BOOL FBPClassDefinesSelector(Class _Nullable cls, SEL sel);
#endif

#pragma mark - Memoized KVC

/// -valueForKey:, with a miss remembered per class. See FBPlus.m.
#ifdef __cplusplus
extern "C" id _Nullable FBPMemoizedValueForKey(id object, NSString *key);
#else
extern id _Nullable FBPMemoizedValueForKey(id object, NSString *key);
#endif

#pragma mark - View tags
// Found again with -viewWithTag: rather than re-created, so repeated layout
// passes cannot stack duplicate buttons.

typedef NS_ENUM(NSInteger, FBPViewTag) {
    FBPViewTagStoryButton  = 0x7B902,
};

NS_ASSUME_NONNULL_END
