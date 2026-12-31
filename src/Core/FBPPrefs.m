// Preference store implementation. Registers default values at launch and posts
// a change notification on commit.

#import "FBPPrefs.h"

static NSString *const kSuiteName = @"com.shajon.fbplus";

@implementation FBPPrefs {
    NSUserDefaults *_defaults;
}

+ (FBPPrefs *)shared {
    static FBPPrefs *shared;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ shared = [[self alloc] init]; });
    return shared;
}

- (instancetype)init {
    if ((self = [super init])) {
        _defaults = [[NSUserDefaults alloc] initWithSuiteName:kSuiteName];
        [_defaults registerDefaults:[self.class defaultValues]];
    }
    return self;
}

+ (NSDictionary<NSString *, id> *)defaultValues {
    // Every feature ships enabled, so the tweak works out of the box; the user
    // turns off whatever they do not want. Only onboarding state starts off.
    return @{
        FBPKeyNoAds            : @YES,
        // On: it used to match bucket tokens, and now drops on the flag
        // Facebook's own hide-suggested-posts setting uses.
        FBPKeyNoRecs           : @YES,
        FBPKeyNoPYMK           : @YES,
        FBPKeyNoReels          : @YES,
        FBPKeyNoStories        : @YES,
        // Off: the tray is the one piece of feed clutter people often want,
        // so removing it is opt-in rather than something an update does.
        FBPKeyNoMainStories    : @NO,
        FBPKeyNoStoryPYMK      : @YES,
        FBPKeyNoThreads        : @YES,
        FBPKeyNoGroupSuggestions : @YES,
        FBPKeyNoSuggestedPages : @YES,
        FBPKeyNoSurveys        : @YES,
        FBPKeyNoAILabels       : @YES,
        FBPKeyKeepFeedPosition : @YES,
        FBPKeyStartupTab       : @"",
        // On at the owner's choice. Facebook's seen store is capped, so older
        // posts come back; a run cap keeps an all-seen page from rendering empty.
        FBPKeyNoSeenPosts      : @YES,
        FBPKeyNoAutoRefresh    : @YES,
        FBPKeyNoTelemetry      : @YES,
        FBPKeyNoWatchHistory   : @YES,
        FBPKeyNoOSUpdateNag    : @YES,
        FBPKeyNoCommentProductBanner : @YES,
        FBPKeyNoCommentEmojiBar : @YES,
        FBPKeyNoMessengerBar   : @YES,
        FBPKeyAllComments      : @YES,
        FBPKeyNoReelsRecommended : @YES,
        FBPKeyNoReelsSearchBar : @YES,
        FBPKeyNoReelsCards     : @YES,
        FBPKeyNoReelsFollow    : @YES,
        FBPKeyConfirmComment   : @NO,
        FBPKeyConfirmFriend    : @NO,
        FBPKeyConfirmShare     : @NO,
        FBPKeyConfirmFollow    : @NO,
        FBPKeyConfirmPost      : @NO,
        FBPKeyReelsDownloaderEnabled : @YES,
        FBPKeyStoryDownloaderEnabled : @YES,
        FBPKeyDownloadQualityPicker : @YES,
        FBPKeyReelsHideOverlay : @YES,
        FBPKeyReelsPiPEnabled  : @YES,
        FBPKeyReelsHideSeekBar : @YES,
        FBPKeyReelsCinema      : @YES,
        FBPKeyAnonymousStories : @YES,
        FBPKeyNoAutoNext       : @YES,
        FBPKeyFeedLike         : @YES,
        FBPKeyOLED             : @NO,
        FBPKeyOLEDDividers     : @YES,
        // On at the owner's choice. Each hides a whole left-menu section, and
        // a section whose run could not be bounded once took the menu with it.
        FBPKeyHideSidebarUpgrades     : @YES,
        FBPKeyHideSidebarAlsoFromMeta : @YES,
        FBPKeyGlassTabBar      : @YES,
        // Off: an update must not take a tab away from someone who uses it.
        FBPKeyHideReelsTab     : @NO,
        FBPKeyFeedsTab         : @NO,
        FBPKeyTabOrder         : @"",
        // Off: a bar Facebook has not finished rolling out, so it is asked for.
        FBPKeyCustomWordmark   : @YES,
        FBPKeyWordmarkText     : FBPDefaultWordmarkText,
        FBPKeyGlassNavBar      : @NO,
        // On: Facebook drives the display's EDR headroom for an HDR reel, so
        // the video is brighter in the app than in the picture-in-picture
        // window, and leaving and re-entering the app swings the brightness
        // back and forth. Standard range keeps it steady.
        FBPKeyDisableHDR       : @YES,
        // Off by default: this unlocks Facebook's paid subscriber UI (and the
        // Meta AI quotas) for preview, so it stays a deliberate opt-in rather
        // than something installing the tweak silently switches on.
        FBPKeyMetaPlus         : @NO,
        // "direct" forces the reveal gate outright; "trial" makes the app believe
        // an active Facebook Plus trial is running. Default direct — the most
        // reliable reveal.
        FBPKeyMetaPlusMode     : @"direct",
        FBPKeyAudioFocus       : @YES,
        FBPKeyLinksInSafari    : @YES,
        // The diagnostic log is kept across launches by default; everything the
        // tweak does is captured into it, so there are no per-feature log toggles.
        FBPKeyLogsKeep         : @YES,
        FBPKeyKeychainRebind   : @YES,
        FBPKeyNotifClientSync  : @YES,
        FBPKeyNotifFlatList    : @YES,
        FBPKeyNotifNewestFirst : @YES,
        FBPKeyLogFeedUnits     : @NO,
        FBPKeyLogKeychain      : @YES,
        FBPKeyNotifyUpdates    : @YES,
        // On at the owner's choice, cost accepted: sweeping on every launch
        // makes a cold start of every start. The schedule below is the cheaper
        // way back.
        FBPKeyAutoClearCache   : @YES,
        // "off", "12" or "24": the UTC clock times an automatic sweep runs at.
        // A day is enough to keep the caches from growing without throwing
        // away what the app just prefetched.
        FBPKeyCacheSchedule    : @"24",
        FBPKeyForceMaxQuality  : @YES,
        FBPKeyIntroduced       : @NO,
    };
}

- (BOOL)boolForKey:(NSString *)key {
    return [_defaults boolForKey:key];
}

- (void)setBool:(BOOL)value forKey:(NSString *)key {
    [_defaults setBool:value forKey:key];
}

- (double)doubleForKey:(NSString *)key {
    return [_defaults doubleForKey:key];
}

- (void)setDouble:(double)value forKey:(NSString *)key {
    [_defaults setDouble:value forKey:key];
}

- (NSString *)stringForKey:(NSString *)key {
    id value = [_defaults objectForKey:key];
    return [value isKindOfClass:NSString.class] ? value : nil;
}

- (void)setString:(NSString *)value forKey:(NSString *)key {
    if (value) {
        [_defaults setObject:value forKey:key];
    } else {
        [_defaults removeObjectForKey:key];
    }
}

- (void)commit {
    [_defaults synchronize];
    [NSNotificationCenter.defaultCenter
        postNotificationName:FBPSettingsDidChangeNotification
                      object:nil];
}

- (void)resetToDefaults {
    BOOL introduced = [self boolForKey:FBPKeyIntroduced];
    [_defaults removePersistentDomainForName:kSuiteName];
    [_defaults registerDefaults:[self.class defaultValues]];
    [_defaults setBool:introduced forKey:FBPKeyIntroduced];
    [self commit];
}

@end

NSString *FBPWordmarkText(void) {
    NSString *stored = [FBPPrefs.shared stringForKey:FBPKeyWordmarkText];
    NSString *words = [stored stringByTrimmingCharactersInSet:
                           NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!words.length) return FBPDefaultWordmarkText;
    // Cut by composed characters: an emoji or an accented letter is one of
    // them and several units, and half of one is not a character at all.
    if (words.length > FBPWordmarkTextLimit) {
        NSRange cut = [words rangeOfComposedCharacterSequencesForRange:
                           NSMakeRange(0, FBPWordmarkTextLimit)];
        words = [words substringWithRange:cut];
    }
    return words;
}
