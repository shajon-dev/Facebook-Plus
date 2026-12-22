// Hide Facebook's "AI info" / "Made with AI" transparency label.
//
// Every surface converges on one ObjC class: the feed, stories and Reels
// binding builders each message FBGenAITransparencyLabelCandidate, then hand
// the result to FBGenAITransparencySelectLabel, which answers the binding the
// label is drawn from. A nil candidate is Facebook's own state when a story
// carries no AI text, and the call arrives through objc_msgSend, so this
// works sideloaded where a hook on those C functions would not.

#import "FBPlus.h"
#import "FBPPrefs.h"
#import "FBPTrace.h"

#import <objc/runtime.h>

#pragma mark - Label candidate

%group FBPAILabelCandidate

%hook FBGenAITransparencyLabelCandidate

+ (id)organicCandidateWithText:(id)text
            accessibilityLabel:(id)accessibilityLabel
                       linkURL:(id)linkURL
                        postID:(id)postID {
    FBPTraceFire("ailabel.organicCandidate");
    if (FBPEnabled(FBPKeyNoAILabels)) return nil;
    return %orig;
}

/// identity is `q` in the encoding and the original compares it as an integer,
/// so it is a raw enum: typing it id would retain a small constant.
+ (id)adsCandidateWithIdentity:(long long)identity
                          text:(id)text
            accessibilityLabel:(id)accessibilityLabel
                       linkURL:(id)linkURL
                          adID:(id)adID
                  trackingData:(id)trackingData
             experienceContent:(id)experienceContent {
    FBPTraceFire("ailabel.adsCandidate");
    if (FBPEnabled(FBPKeyNoAILabels)) return nil;
    return %orig;
}

%end

%end // FBPAILabelCandidate

#pragma mark - Init

void FBPInitAILabelHooks(void) {
    // Both or neither: the organic factory alone leaves sponsored posts labelled.
    Class candidate = objc_getClass("FBGenAITransparencyLabelCandidate");
    if (candidate &&
        [candidate respondsToSelector:@selector(organicCandidateWithText:accessibilityLabel:linkURL:postID:)] &&
        [candidate respondsToSelector:@selector(adsCandidateWithIdentity:text:accessibilityLabel:linkURL:adID:trackingData:experienceContent:)]) {
        FBP_ONCE(gAILabelCandidate) { %init(FBPAILabelCandidate); }
    } else {
        FBPLogOnce(@"FBGenAITransparencyLabelCandidate factories not found — "
                   @"AI label hiding inactive");
    }
}
