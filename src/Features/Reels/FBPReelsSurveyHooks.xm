// Survey-prompt suppression for Reels, across four renderings. Returning early
// from FBShortsInlineSurveyInjectionManager's -maybeAddInlineSurveyComponents:
// leaves no empty cell, and the Swift FBShortsInlineSurveyHelper's class-method
// gates stop the survey loading at all. Each group installs only when its class
// and selector exist, so a rename degrades one surface rather than the tweak.
// Standalone survey feed units never reach this manager; they are dropped at
// the feed-model chokepoint in FBPFeedHooks.xm.
// The card the switch is named after is the fourth, and none of the three above
// touch it: Facebook files "Are you interested in this reel?" not under surveys
// but under SMSL, show more / show less, a subsystem with its own gates.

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

#pragma mark - Show more / show less bumper

// Two renderings, each gated by a class method answering a plain BOOL. The
// arguments are ComponentKit's own C++ structs, not objects: an id there would
// hand ARC a struct to retain.
%group FBPReelsSMSL

%hook FBShortsViewerOverlayConfigHelpers

+ (BOOL)shouldShowSMSLWithProps:(const void *)props state:(const void *)state {
    FBPTraceFire("reels.SMSL.shouldShow");
    if (FBPEnabled(FBPKeyNoSurveys)) return NO;
    return %orig;
}

%end

%hook FBShortsViewerOverlayUIStateHelpers

+ (BOOL)shouldShowModernizedSMSLWithProps:(const void *)props {
    FBPTraceFire("reels.SMSL.shouldShowModernized");
    if (FBPEnabled(FBPKeyNoSurveys)) return NO;
    return %orig;
}

%end

%end // FBPReelsSMSL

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

    // Both shapes are checked whole. The arguments are struct pointers, and a
    // build that turned one into an object would have ARC retain a struct.
    Class legacy = objc_getClass("FBShortsViewerOverlayConfigHelpers");
    Class modern = objc_getClass("FBShortsViewerOverlayUIStateHelpers");
    Method legacyGate = legacy ? class_getClassMethod(legacy, @selector(shouldShowSMSLWithProps:state:)) : NULL;
    Method modernGate = modern ? class_getClassMethod(modern, @selector(shouldShowModernizedSMSLWithProps:)) : NULL;
    const char *legacyShape = legacyGate ? method_getTypeEncoding(legacyGate) : NULL;
    const char *modernShape = modernGate ? method_getTypeEncoding(modernGate) : NULL;
    if (legacyShape && strcmp(legacyShape, "B32@0:8r^v16r^v24") == 0 &&
        modernShape && strcmp(modernShape, "B24@0:8r^v16") == 0) {
        FBP_ONCE(gReelsSMSL) {
            %init(FBPReelsSMSL);
            FBPLogOnce(@"reels: show more / show less bumper gated");
        }
    } else {
        FBPLogOnce(@"reels: SMSL gates changed shape — the interest prompt stays");
    }
}
