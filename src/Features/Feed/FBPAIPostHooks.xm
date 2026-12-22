// Drop the whole unit Facebook detected as AI, rather than hiding its badge.
//
// The flags are the ones Facebook's Android build reads too:
// was_detected_as_ai_generated under ai_generated_detected_info, and
// was_self_disclosed_as_ai_generated under ai_generated_self_disclosure_info.
// On iOS the same two info models hang off the feed story and off the Reels
// fragments alike — FBVideoHomeFeedStoryUtils_StoryFragment,
// FBShortsOwnerComponent and FBShortsAdsComponent each declare
// aiGeneratedDetectedInfo — so one reader serves the feed, Reels and Watch.
// Pando resolves all of it dynamically, hence KVC inside @try.

#import "FBPlus.h"
#import "FBPPrefs.h"
#import "FBPTrace.h"

#import <objc/runtime.h>
#import <stdatomic.h>

static atomic_bool gFBPAIPostArmed = false;

/// Containers whose removal takes the whole row with it: the feed edge, the
/// Reels item edge (FBMemFbShortsUnitEdge) and the Watch unit edges. A leaf is
/// never matched, since removing one risks a parent dereference.
static BOOL FBPClassIsAIDroppableEdge(NSString *className) {
    return [className hasSuffix:@"FeedEdge"] ||
           [className hasSuffix:@"FeedUnitEdge"] ||
           [className hasSuffix:@"FeedUnitsEdge"] ||
           [className hasSuffix:@"ShortsUnitEdge"];
}

/// Neither flag has a compiled encoding on the generated model, so both
/// spellings are asked and the trace says which one carried.
static BOOL FBPDetectedAsAI(id story) {
    id info = nil;
    @try {
        info = [story valueForKey:@"aiGeneratedDetectedInfo"];
    } @catch (__unused NSException *exception) {
        return NO;
    }
    if (!info) return NO;

    @try {
        id flag = [info valueForKey:@"wasDetectedAsAiGenerated"];
        if ([flag respondsToSelector:@selector(boolValue)]) {
            FBPTraceFire("feed.aiPost.detectedBareKeyAnswered");
            return [flag boolValue];
        }
    } @catch (__unused NSException *exception) {}

    @try {
        id flag = [info valueForKey:@"wasDetectedAsAiGeneratedValue"];
        if ([flag respondsToSelector:@selector(boolValue)]) {
            FBPTraceFire("feed.aiPost.detectedValueKeyAnswered");
            return [flag boolValue];
        }
    } @catch (__unused NSException *exception) {}

    return NO;
}

/// The creator's own label. Facebook shows the badge on this flag alone, so a
/// post carrying only this one is still an AI post.
static BOOL FBPSelfDisclosedAsAI(id story) {
    id info = nil;
    @try {
        info = [story valueForKey:@"aiGeneratedSelfDisclosureInfo"];
    } @catch (__unused NSException *exception) {
        return NO;
    }
    if (!info) return NO;

    @try {
        id flag = [info valueForKey:@"wasSelfDisclosedAsAiGenerated"];
        if ([flag respondsToSelector:@selector(boolValue)]) {
            FBPTraceFire("feed.aiPost.selfDisclosedBareKeyAnswered");
            return [flag boolValue];
        }
    } @catch (__unused NSException *exception) {}

    @try {
        id flag = [info valueForKey:@"wasSelfDisclosedAsAiGeneratedValue"];
        if ([flag respondsToSelector:@selector(boolValue)]) {
            FBPTraceFire("feed.aiPost.selfDisclosedValueKeyAnswered");
            return [flag boolValue];
        }
    } @catch (__unused NSException *exception) {}

    return NO;
}

static BOOL FBPStoryIsAIGenerated(id story) {
    if (!story) return NO;
    return FBPDetectedAsAI(story) || FBPSelfDisclosedAsAI(story);
}

/// The flags sit on the story, but the edge is what carries the row.
BOOL FBPModelIsAIGenerated(id model) {
    if (!atomic_load_explicit(&gFBPAIPostArmed, memory_order_relaxed)) return NO;
    // The class name is tested before the switch and before any KVC: this runs
    // for every object the Pando tree materialises.
    if (!FBPClassIsAIDroppableEdge(NSStringFromClass([model class]))) return NO;
    if (!FBPEnabled(FBPKeyNoAILabels)) return NO;

    id node = nil;
    @try {
        node = [model valueForKey:@"node"];
    } @catch (__unused NSException *exception) {}

    if (FBPStoryIsAIGenerated(node) || FBPStoryIsAIGenerated(model)) {
        FBPTraceFire("feed.aiPost.unitDropped");
        return YES;
    }
    return NO;
}

#pragma mark - Init

void FBPInitAIPostHooks(void) {
    // No hook of its own: the predicate runs from the feed filter. What has to
    // be present is the pair of generated models the flags hang under.
    if (objc_getClass("FBMemXFBAIGeneratedDetectedInfo") &&
        objc_getClass("FBMemXFBAIGeneratedSelfDisclosureInfo")) {
        atomic_store_explicit(&gFBPAIPostArmed, true, memory_order_relaxed);
        FBPLogOnce(@"AI-generated info models present — dropping AI posts active");
    } else {
        FBPLogOnce(@"FBMemXFBAIGenerated*Info models not found — "
                   @"dropping AI posts inactive");
    }
}
