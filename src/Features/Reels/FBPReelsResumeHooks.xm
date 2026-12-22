// Keeping the Reels tab where the user left it when the app comes back.
//
// Reels has no saved-reel store to restore from: FBVideoHomeDeepDiveAdvanced-
// LayoutDelegate's -_reanchorToSavedReel only nudges a CGFloat content offset
// after a layout-mode change, and FBVideoHomeFeedSurfaceViewController's
// -_willEnterForeground only starts a UserFlow for logging. What actually
// throws the position away is the refetch: the fetching emitter answers
// -shouldRefreshData: / -isDataInvalid: and then fetches the head on
// foreground, and the cache invalidator arms a timer that drops the cached
// reels. Holding those three leaves the models in place, so the tab comes back
// on the reel it was on. The pull-to-refresh and tab-reselect timers are left
// alone — there the user asked for fresh reels.

#import "FBPlus.h"
#import "FBPPrefs.h"
#import "FBPHeaders.h"
#import "FBPTrace.h"

#import <objc/runtime.h>

#pragma mark - Reels feed refetch (CSR path)

%group FBPReelsHeadRefetch

// B24@0:8@16 on both answers, v16@0:8 on the fetch: no struct return here.
%hook FBVideoHomeFeedFetchingCSREmitter

- (BOOL)shouldRefreshData:(id)arg1 {
    FBPTraceFire("reels.FBVideoHomeFeedFetchingCSREmitter.shouldRefreshData");
    if (FBPEnabled(FBPKeyNoAutoRefresh)) return NO;
    return %orig;
}

- (BOOL)isDataInvalid:(id)arg1 {
    FBPTraceFire("reels.FBVideoHomeFeedFetchingCSREmitter.isDataInvalid");
    if (FBPEnabled(FBPKeyNoAutoRefresh)) return NO;
    return %orig;
}

- (void)_fetchHeadOnEnterForeground {
    FBPTraceFire("reels.FBVideoHomeFeedFetchingCSREmitter.fetchHeadOnEnterForeground");
    if (FBPEnabled(FBPKeyNoAutoRefresh)) return;
    %orig;
}

%end

%end // FBPReelsHeadRefetch

#pragma mark - Reels feed refetch (non-CSR path)

%group FBPReelsLegacyRefetch

%hook FBVideoHomeFeedFetchingEmitter

- (BOOL)shouldRefreshData:(id)arg1 {
    FBPTraceFire("reels.FBVideoHomeFeedFetchingEmitter.shouldRefreshData");
    if (FBPEnabled(FBPKeyNoAutoRefresh)) return NO;
    return %orig;
}

- (BOOL)isDataInvalid:(id)arg1 {
    FBPTraceFire("reels.FBVideoHomeFeedFetchingEmitter.isDataInvalid");
    if (FBPEnabled(FBPKeyNoAutoRefresh)) return NO;
    return %orig;
}

%end

%end // FBPReelsLegacyRefetch

#pragma mark - Cached reels

%group FBPReelsCacheHold

%hook FBVideoHomeCSRRefreshBasedCacheInvalidator

// Arms a dispatch_after that marks the pooled reels stale. Its siblings for
// pull-to-refresh and tab reselect keep running.
- (void)_startCacheInvalidationTimerDueToAutoRefresh {
    FBPTraceFire("reels.FBVideoHomeCSRRefreshBasedCacheInvalidator.autoRefreshTimer");
    if (FBPEnabled(FBPKeyNoAutoRefresh)) return;
    %orig;
}

%end

%end // FBPReelsCacheHold

#pragma mark - Init

void FBPInitReelsResumeHooks(void) {
    Class csr = objc_getClass("FBVideoHomeFeedFetchingCSREmitter");
    if (csr && [csr instancesRespondToSelector:@selector(shouldRefreshData:)] &&
        [csr instancesRespondToSelector:@selector(_fetchHeadOnEnterForeground)]) {
        FBP_ONCE(gReelsHeadRefetch) { %init(FBPReelsHeadRefetch); }
    } else {
        FBPLogOnce(@"Reels CSR fetching emitter not found — "
                   @"Reels head refetch still runs on foreground");
    }

    Class emitter = objc_getClass("FBVideoHomeFeedFetchingEmitter");
    if (emitter && [emitter instancesRespondToSelector:@selector(shouldRefreshData:)]) {
        FBP_ONCE(gReelsLegacyRefetch) { %init(FBPReelsLegacyRefetch); }
    } else {
        FBPLogOnce(@"Reels non-CSR fetching emitter not found — "
                   @"that path keeps refreshing");
    }

    Class invalidator = objc_getClass("FBVideoHomeCSRRefreshBasedCacheInvalidator");
    if (invalidator &&
        [invalidator instancesRespondToSelector:@selector(_startCacheInvalidationTimerDueToAutoRefresh)]) {
        FBP_ONCE(gReelsCacheHold) { %init(FBPReelsCacheHold); }
    } else {
        FBPLogOnce(@"Reels cache invalidator not found — "
                   @"cached reels can still go stale on their own");
    }
}
