// Definitions of the shared constants declared in FBPlus.h: notification
// names, preference keys, and Facebook accessibility identifiers.

#import "FBPlus.h"

#import <objc/runtime.h>
#import <os/lock.h>

// Read from the method lists, never resolved. An installer runs from a dyld
// initializer, before main, and -instancesRespondToSelector: or
// class_getInstanceMethod resolves through lookUpImpOrForward, which runs the
// class's +initialize. +[UIScreen initialize] waits on a UIKit dispatch_once
// that cannot complete until the app has started, so the launch parks there
// until the watchdog kills it at twenty seconds. Reported on iOS 16.3.1, and
// again on 17.1.1 from the telemetry installer.
BOOL FBPClassDefinesSelector(Class cls, SEL sel) {
    for (Class c = cls; c; c = class_getSuperclass(c)) {
        unsigned int count = 0;
        Method *methods = class_copyMethodList(c, &count);
        if (!methods) continue;
        BOOL found = NO;
        for (unsigned int i = 0; i < count; i++) {
            if (method_getName(methods[i]) == sel) { found = YES; break; }
        }
        free(methods);
        if (found) return YES;
    }
    return NO;
}

// Shared latch: a confirmation is on screen. Both confirmation paths read and
// set this so a second prompt never stacks on the first.
static BOOL gFBPConfirmPromptVisible = NO;
BOOL FBPConfirmPromptVisible(void) { return gFBPConfirmPromptVisible; }
void FBPSetConfirmPromptVisible(BOOL visible) { gFBPConfirmPromptVisible = visible; }

// Font-replacement self-exclusion guard (see FBPlus.h). Thread-local so building
// a replacement font on one thread never disables replacement on another.
static _Thread_local BOOL gFBPFontScopeActive = NO;
BOOL FBPFontScopeActive(void) { return gFBPFontScopeActive; }
void FBPSetFontScopeActive(BOOL active) { gFBPFontScopeActive = active; }

// Pando resolves a model's fields dynamically, so the only way to learn whether
// one answers a key is to ask, and a miss raises. The feed filter asks for every
// object the model graph materialises, thousands on one page, and almost none of
// them answer: unwinding that many exceptions is what the reader feels. Whether
// a class answers a key never changes, so a miss is remembered against the class
// and paid once rather than once per object.
static CFMutableDictionaryRef gFBPKeyMisses;  // Class (unretained) -> NSMutableSet
static os_unfair_lock gFBPKeyMissLock = OS_UNFAIR_LOCK_INIT;

id FBPMemoizedValueForKey(id object, NSString *key) {
    if (!object || !key) return nil;

    const void *cls = (__bridge const void *)object_getClass(object);

    os_unfair_lock_lock(&gFBPKeyMissLock);
    NSMutableSet *misses = gFBPKeyMisses
        ? (__bridge NSMutableSet *)CFDictionaryGetValue(gFBPKeyMisses, cls)
        : nil;
    BOOL known = [misses containsObject:key];
    os_unfair_lock_unlock(&gFBPKeyMissLock);
    if (known) return nil;

    @try {
        return [object valueForKey:key];
    } @catch (NSException *exception) {
        // Only the "this class has no such key" answer is remembered. Anything
        // else may depend on the instance, and caching it would switch a
        // feature off for a whole class on one bad object.
        if (![exception.name isEqualToString:NSUndefinedKeyException]) return nil;
    }

    os_unfair_lock_lock(&gFBPKeyMissLock);
    if (!gFBPKeyMisses) {
        // Classes are immortal, so the key needs no callbacks of its own.
        gFBPKeyMisses = CFDictionaryCreateMutable(NULL, 0, NULL,
                                                  &kCFTypeDictionaryValueCallBacks);
    }
    NSMutableSet *set = (__bridge NSMutableSet *)CFDictionaryGetValue(gFBPKeyMisses, cls);
    if (!set) {
        set = [NSMutableSet set];
        CFDictionarySetValue(gFBPKeyMisses, cls, (__bridge const void *)set);
    }
    [set addObject:key];
    os_unfair_lock_unlock(&gFBPKeyMissLock);
    return nil;
}

NSNotificationName const FBPSettingsDidChangeNotification =
    @"FBPlusSettingsDidChangeNotification";
NSNotificationName const FBPTabBarVisibilityDidChangeNotification =
    @"FBPlusTabBarVisibilityDidChangeNotification";
NSString *const FBPTabBarFractionKey = @"fraction";
NSString *const FBPKeyNoAds            = @"noAds";
NSString *const FBPKeyNoRecs           = @"noRecs";
NSString *const FBPKeyNoPYMK           = @"noPYMK";
NSString *const FBPKeyNoReels          = @"noReels";
NSString *const FBPKeyNoStories        = @"noStories";
NSString *const FBPKeyNoMainStories    = @"noMainStories";
NSString *const FBPKeyNoStoryPYMK      = @"noStoryPYMK";
NSString *const FBPKeyNoThreads        = @"noThreads";
NSString *const FBPKeyNoGroupSuggestions = @"noGroupSuggestions";
NSString *const FBPKeyNoSuggestedPages = @"noSuggestedPages";
NSString *const FBPKeyNoSurveys        = @"noSurveys";
NSString *const FBPKeyNoAILabels       = @"noAILabels";
NSString *const FBPKeyKeepFeedPosition = @"keepFeedPosition";
NSString *const FBPKeyStartupTab      = @"startupTab";
NSString *const FBPKeyNoSeenPosts      = @"noSeenPosts";
NSString *const FBPKeyNoAutoRefresh    = @"noAutoRefresh";
NSString *const FBPKeyNoTelemetry      = @"noTelemetry";
NSString *const FBPKeyNoWatchHistory   = @"noWatchHistory";
NSString *const FBPKeyNoOSUpdateNag     = @"noOSUpdateNag";
NSString *const FBPKeyNoCommentProductBanner = @"noCommentProductBanner";
NSString *const FBPKeyNoReelsRecommended = @"noReelsRecommended";
NSString *const FBPKeyNoReelsSearchBar = @"noReelsSearchBar";
NSString *const FBPKeyNoReelsCards = @"noReelsCards";
NSString *const FBPKeyNoReelsFollow = @"noReelsFollow";
NSString *const FBPKeyConfirmComment   = @"confirmComment";
NSString *const FBPKeyConfirmFriend    = @"confirmFriend";
NSString *const FBPKeyConfirmShare     = @"confirmShare";
NSString *const FBPKeyConfirmFollow    = @"confirmFollow";
NSString *const FBPKeyConfirmPost      = @"confirmPost";
NSString *const FBPKeyReelsDownloaderEnabled = @"reelsDownloaderEnabled";
NSString *const FBPKeyStoryDownloaderEnabled = @"storyDownloaderEnabled";
NSString *const FBPKeyDownloadQualityPicker = @"downloadQualityPicker";
NSString *const FBPKeyReelsHideOverlay = @"reelsHideOverlay";
NSString *const FBPKeyReelsPiPEnabled = @"reelsPiPEnabled";
NSString *const FBPKeyReelsHideSeekBar = @"reelsHideSeekBar";
NSString *const FBPKeyReelsCinema     = @"reelsCinema";
NSString *const FBPKeyAnonymousStories = @"anonymousStories";
NSString *const FBPKeyNoCommentEmojiBar = @"noCommentEmojiBar";
NSString *const FBPKeyNoMessengerBar   = @"noMessengerBar";
NSString *const FBPKeyAllComments = @"allComments";
NSString *const FBPKeyNoAutoNext       = @"noAutoNext";
NSString *const FBPKeyFeedLike         = @"feedLike";
NSString *const FBPKeyOLED             = @"oledMode";
NSString *const FBPKeyOLEDDividers     = @"oledDividers";
NSString *const FBPKeyHideSidebarUpgrades     = @"hideSidebarUpgrades";
NSString *const FBPKeyHideSidebarAlsoFromMeta = @"hideSidebarAlsoFromMeta";
NSString *const FBPKeyGlassTabBar      = @"glassTabBar";
NSString *const FBPKeyHideReelsTab     = @"hideReelsTab";
NSString *const FBPKeyFeedsTab         = @"feedsTab";
NSString *const FBPKeyTabOrder         = @"tabOrder";
NSString *const FBPKeyCustomWordmark  = @"customWordmark";
NSString *const FBPKeyWordmarkText    = @"wordmarkText";

NSString *const FBPDefaultWordmarkText = @"facebook plus";
const NSUInteger FBPWordmarkTextLimit = 15;
NSString *const FBPKeyGlassNavBar      = @"glassNavBar";
NSString *const FBPKeyDisableHDR       = @"disableHDR";
NSString *const FBPKeyFont             = @"uiFont";
NSString *const FBPKeyFontScale        = @"uiFontScale";
NSString *const FBPKeyMetaPlus         = @"metaFacebookPlus";
NSString *const FBPKeyMetaPlusMode     = @"metaFacebookPlusMode";
NSString *const FBPKeyAudioFocus       = @"audioFocus";
NSString *const FBPKeyLinksInSafari    = @"linksInSafari";
NSString *const FBPKeyLogsKeep         = @"logsKeep";
NSString *const FBPKeyKeychainRebind   = @"keychainRebind";
NSString *const FBPKeyNotifClientSync  = @"notifClientSync";
NSString *const FBPKeyNotifFlatList    = @"notifFlatList";
NSString *const FBPKeyNotifNewestFirst = @"notifNewestFirst";
NSString *const FBPKeyLogFeedUnits     = @"logFeedUnits";
NSString *const FBPKeyLogKeychain      = @"logKeychain";
NSString *const FBPKeyNotifyUpdates    = @"notifyUpdates";
NSString *const FBPKeyAutoClearCache   = @"autoClearCache";
NSString *const FBPKeyCacheSchedule    = @"cacheSchedule";
NSString *const FBPKeyForceMaxQuality  = @"forceMaxQuality";
NSString *const FBPKeyLanguage         = @"uiLanguage";
NSString *const FBPKeyIntroduced       = @"introduced";
NSString *const FBPKeyLastNotifiedVersion = @"lastNotifiedVersion";
NSString *const FBPKeyResolvedGitHubOwner = @"resolvedGitHubOwner";
NSString *const FBPKeyLastCacheSweep   = @"lastCacheSweep";
NSString *const FBPAXFeedLikeButton    = @"cell-ufi-like-button";
NSString *const FBPAXReelsLikeButton   = @"shorts-like-top-button";
NSString *const FBPAXNavSettingsButton = @"nav-settings-button";
