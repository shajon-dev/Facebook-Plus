// Survey-prompt suppression for Reels, across three renderings. Returning early
// from FBShortsInlineSurveyInjectionManager's -maybeAddInlineSurveyComponents:
// leaves no empty cell, and the Swift FBShortsInlineSurveyHelper's class-method
// gates stop the survey loading at all. Each group installs only when its class
// and selector exist, so a rename degrades one surface rather than the tweak.
// Standalone survey feed units never reach this manager; they are dropped at
// the feed-model chokepoint in FBPFeedHooks.xm.

#import "FBPlus.h"
#import "FBPPrefs.h"
#import "FBPHeaders.h"
#import "FBPTrace.h"

#import <objc/runtime.h>

#pragma mark - Injection point

%group FBPReelsSurveyInjection

%hook FBShortsInlineSurveyInjectionManager

- (void)maybeAddInlineSurveyComponents:(id)arg1 {
    FBPTraceFire("reels.FBShortsInlineSurveyInjectionManager.maybeAddInlineSurveyComponents");
    if (FBPEnabled(FBPKeyNoSurveys)) return;
    %orig;
}

%end

%end // FBPReelsSurveyInjection

#pragma mark - Load gates

%group FBPReelsSurveyGates

%hook _TtC27FBShortsInlineSurveyHelpers26FBShortsInlineSurveyHelper

+ (BOOL)inlineSurveyLoadInjectionManagerEnabledWithSession:(id)session {
    FBPTraceFire("reels.FBShortsInlineSurveyHelper.inlineSurveyLoadInjectionManagerEnabled");
    if (FBPEnabled(FBPKeyNoSurveys)) return NO;
    return %orig;
}

+ (BOOL)inlineSurveyLoadEnabledWithSession:(id)session {
    FBPTraceFire("reels.FBShortsInlineSurveyHelper.inlineSurveyLoadEnabled");
    if (FBPEnabled(FBPKeyNoSurveys)) return NO;
    return %orig;
}

%end

%end // FBPReelsSurveyGates

#pragma mark - Modernized viewer cell

// A newer player builds the card from its own ComponentKit spec, past both the
// injection manager and the gates above. The card is one case of the viewer's
// per-cell model; nil from that case's factory drops the cell, as the feed
// drops a standalone survey unit.
%group FBPReelsSurveyModernized

%hook FBShortsViewerModelData

+ (id)inlineSurveyWithFragment:(id)fragment {
    FBPTraceFire("reels.FBShortsViewerModelData.inlineSurveyWithFragment");
    if (FBPEnabled(FBPKeyNoSurveys)) return nil;
    return %orig;
}

%end

%end // FBPReelsSurveyModernized

#pragma mark - Init

void FBPInitReelsSurveyHooks(void) {
    // FBShortsKit is lazily dlopen'd, so this is re-run from the dyld
    // image-load callback until the classes appear; FBP_ONCE keeps it to one.
    Class manager = objc_getClass("FBShortsInlineSurveyInjectionManager");
    if (manager &&
        [manager instancesRespondToSelector:@selector(maybeAddInlineSurveyComponents:)]) {
        FBP_ONCE(gReelsSurveyInjection) { %init(FBPReelsSurveyInjection); }
    }

    // Class methods, so the metaclass must respond.
    Class helper = objc_getClass("_TtC27FBShortsInlineSurveyHelpers26FBShortsInlineSurveyHelper");
    if (helper &&
        [helper respondsToSelector:@selector(inlineSurveyLoadEnabledWithSession:)] &&
        [helper respondsToSelector:@selector(inlineSurveyLoadInjectionManagerEnabledWithSession:)]) {
        FBP_ONCE(gReelsSurveyGates) { %init(FBPReelsSurveyGates); }
    }

    Class viewerModel = objc_getClass("FBShortsViewerModelData");
    if (viewerModel &&
        [viewerModel respondsToSelector:@selector(inlineSurveyWithFragment:)]) {
        FBP_ONCE(gReelsSurveyModernized) { %init(FBPReelsSurveyModernized); }
    }
}
