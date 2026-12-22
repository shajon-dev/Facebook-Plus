// Keep the user's place in the feed.
//
// FBFeedRestoreManager decides, on the refresh trigger, whether to put the feed
// back where it was or send it to the top. Decompiling
// -_shouldSkipRestoreForMetadata: settles the direction: two branches each
// return YES after comparing the elapsed interval against a seconds threshold,
// and the fall-through returns NO. YES is "you were away too long, jump to the
// top", so NO is Facebook's own keep-my-place path with the limit removed. Its
// restore sits behind a server flag, so the trace says whether this runs.

#import "FBPlus.h"
#import "FBPPrefs.h"
#import "FBPHeaders.h"
#import "FBPTrace.h"

#import <objc/runtime.h>

#pragma mark - Restore decision

%group FBPFeedRestoreGate

%hook FBFeedRestoreManager

- (BOOL)_shouldSkipRestoreForMetadata:(id)metadata {
    FBPTraceFire("feed.FBFeedRestoreManager._shouldSkipRestoreForMetadata");
    if (FBPEnabled(FBPKeyKeepFeedPosition)) return NO;
    return %orig;
}

%end

%end // FBPFeedRestoreGate

#pragma mark - Init

void FBPInitFeedRestoreHooks(void) {
    Class restore = objc_getClass("FBFeedRestoreManager");
    if (restore && [restore instancesRespondToSelector:
                        @selector(_shouldSkipRestoreForMetadata:)]) {
        FBP_ONCE(gFeedRestoreGate) {
            %init(FBPFeedRestoreGate);
            FBPLogOnce(@"FBFeedRestoreManager restore gate hooked — the feed's "
                       @"place is kept with no time limit");
        }
    } else {
        FBPLogOnce(@"FBFeedRestoreManager -_shouldSkipRestoreForMetadata: not "
                   @"found — keeping the feed's place inactive");
    }
}
