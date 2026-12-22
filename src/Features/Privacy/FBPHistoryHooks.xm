// Keep what we watched, and how we use the app, off Facebook's wire.
//
// Reels: FBShortsSeenStateMutator queues each watched id and -flush sends the
// batch as one mutation. The flush reads the queue, builds the input and hands
// it off with no empty-queue early return, so emptying the queue alone would
// still fire a mutation with no ids — the send itself has to go. The two mark
// methods go too, only so the queue stops growing across a session.
//
// Analytics: the conservative cut. -flush and -oneFabricFlush are the upload-now
// triggers; the capture paths stay, because what their BOOL means to the caller
// is unconfirmed, and -shouldSampleEvent:logEventMetadata: is an indirect struct
// return that a forced BOOL would corrupt. FBAnalyticsCoreLogger is not an
// exported class, so its shapes were read off the disassembly rather than off
// ObjC metadata — hence the respond checks below instead of an assumption.

#import "FBPlus.h"
#import "FBPPrefs.h"
#import "FBPHeaders.h"
#import "FBPTrace.h"

#import <objc/runtime.h>

#pragma mark - Reel watch history

%group FBPWatchHistory

%hook FBShortsSeenStateMutator

- (void)flush {
    FBPTraceFire("privacy.FBShortsSeenStateMutator.flush");
    if (FBPEnabled(FBPKeyNoWatchHistory)) return;
    %orig;
}

- (void)markVideoIDAsSeen:(id)arg1 {
    FBPTraceFire("privacy.FBShortsSeenStateMutator.markVideoIDAsSeen");
    if (FBPEnabled(FBPKeyNoWatchHistory)) return;
    %orig;
}

- (void)markPostIDAsSeen:(id)arg1 {
    FBPTraceFire("privacy.FBShortsSeenStateMutator.markPostIDAsSeen");
    if (FBPEnabled(FBPKeyNoWatchHistory)) return;
    %orig;
}

%end

%end // FBPWatchHistory

#pragma mark - Analytics uploads

%group FBPTelemetry

%hook FBAnalyticsCoreLogger

- (void)flush {
    FBPTraceFire("privacy.FBAnalyticsCoreLogger.flush");
    if (FBPEnabled(FBPKeyNoTelemetry)) return;
    %orig;
}

- (void)oneFabricFlush {
    FBPTraceFire("privacy.FBAnalyticsCoreLogger.oneFabricFlush");
    if (FBPEnabled(FBPKeyNoTelemetry)) return;
    %orig;
}

%end

%end // FBPTelemetry

#pragma mark - Init

void FBPInitHistoryHooks(void) {
    Class mutator = objc_getClass("FBShortsSeenStateMutator");
    if (mutator &&
        [mutator instancesRespondToSelector:@selector(flush)] &&
        [mutator instancesRespondToSelector:@selector(markVideoIDAsSeen:)] &&
        [mutator instancesRespondToSelector:@selector(markPostIDAsSeen:)]) {
        FBP_ONCE(gWatchHistory) { %init(FBPWatchHistory); }
    } else {
        FBPLogOnce(@"FBShortsSeenStateMutator seen-state batcher not found — "
                   @"reel watch-history hold-back inactive");
    }

    Class logger = objc_getClass("FBAnalyticsCoreLogger");
    if (logger &&
        [logger instancesRespondToSelector:@selector(flush)] &&
        [logger instancesRespondToSelector:@selector(oneFabricFlush)]) {
        FBP_ONCE(gTelemetry) { %init(FBPTelemetry); }
    } else {
        FBPLogOnce(@"FBAnalyticsCoreLogger upload flushes not found — "
                   @"analytics hold-back inactive");
    }
}
