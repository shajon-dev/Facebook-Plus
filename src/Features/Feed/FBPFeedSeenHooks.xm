// Hiding posts already seen, and not refetching the feed on return.
//
// FBFeedCSRSignalStore is Facebook's own seen store: every seen write funnels
// through -_markEdgeAsSeenInternal:..., _seenEdges is insertion-ordered and
// evicted against _maxSeenCapacity, and _persistSeenEdges writes it behind
// _enablePersistence. It exports no query selector, so the store is captured
// from its write and read back by KVC, with a mirror of the keys this session
// wrote in case _seenEdges holds edges rather than keys.
//
// Return-refresh: -shouldDoNetworkOnlyFetchWithEntrypoint:... decides whether
// coming back refetches instead of serving cache; decompiling it shows a config
// gate that already returns NO, which is the path taken here.

#import "FBPlus.h"
#import "FBPPrefs.h"
#import "FBPHeaders.h"
#import "FBPTrace.h"

#import <objc/runtime.h>
#import <os/lock.h>
#import <stdatomic.h>

#pragma mark - The captured store

static os_unfair_lock gSeenLock = OS_UNFAIR_LOCK_INIT;
static __weak id gSeenStore;
static NSMutableSet<NSString *> *gSeenMirror;

static void FBPRememberSeenKey(id store, NSString *key) {
    os_unfair_lock_lock(&gSeenLock);
    gSeenStore = store;
    if (!gSeenMirror) gSeenMirror = [NSMutableSet set];
    // Bounded like Facebook's own store, so a long session cannot grow it.
    if (gSeenMirror.count >= 4096) [gSeenMirror removeAllObjects];
    if (key) [gSeenMirror addObject:key];
    os_unfair_lock_unlock(&gSeenLock);
}

/// The field resolves off the Pando tree, so both spellings are tried by KVC.
static NSString *FBPDedupKey(id model) {
    for (NSString *key in @[ @"dedupKey", @"dedup_key" ]) {
        @try {
            id value = [model valueForKey:key];
            if ([value isKindOfClass:NSString.class]) return value;
        } @catch (__unused NSException *exception) {}
    }
    return nil;
}

static BOOL FBPKeyWasSeen(NSString *key) {
    os_unfair_lock_lock(&gSeenLock);
    BOOL mirrored = [gSeenMirror containsObject:key];
    id store = gSeenStore;
    os_unfair_lock_unlock(&gSeenLock);
    if (mirrored) return YES;

    @try {
        id edges = [store valueForKey:@"seenEdges"];
        if ([edges respondsToSelector:@selector(containsObject:)] &&
            [edges containsObject:key]) {
            return YES;
        }
    } @catch (__unused NSException *exception) {}
    return NO;
}

#pragma mark - The feed filter's predicate

static atomic_int gSeenRun = 0;

/// Called from FBPShouldFilterModel. Models arrive one at a time, so a batch
/// cannot be counted here.
/// shortcut: a run cap stands in for it — after eight consecutive drops one
/// seen post is let through, so a page of nothing but seen posts still renders
/// and keeps its pagination. Revisit if a batch-level hook ever appears.
BOOL FBPModelWasSeenBefore(id model) {
    if (!FBPEnabled(FBPKeyNoSeenPosts)) return NO;

    NSString *key = FBPDedupKey(model);
    if (!key) return NO;

    if (!FBPKeyWasSeen(key)) {
        atomic_store_explicit(&gSeenRun, 0, memory_order_relaxed);
        return NO;
    }
    if (atomic_fetch_add_explicit(&gSeenRun, 1, memory_order_relaxed) >= 8) {
        atomic_store_explicit(&gSeenRun, 0, memory_order_relaxed);
        return NO;
    }
    FBPTraceFire("feed.seenPosts.modelDropped");
    return YES;
}

#pragma mark - Seen store capture

%group FBPFeedSeenCapture

%hook FBFeedCSRSignalStore

// recordToCSR is a BOOL and the rest are objects, per the method's encoding.
- (void)_markEdgeAsSeenInternal:(id)edge
                     minGapType:(id)minGapType
                    recordToCSR:(BOOL)recordToCSR
                       feedName:(id)feedName {
    FBPTraceFire("feed.FBFeedCSRSignalStore.markEdgeAsSeenInternal");
    FBPRememberSeenKey(self, FBPDedupKey(edge));
    %orig;
}

%end

%end // FBPFeedSeenCapture

#pragma mark - Return without refetching

%group FBPFeedAutoRefreshGate

%hook FBFeedHeadLoadDecisionManager

- (BOOL)shouldDoNetworkOnlyFetchWithEntrypoint:(id)entrypoint
                 secondsSinceLastAppBackground:(double)seconds {
    FBPTraceFire("feed.FBFeedHeadLoadDecisionManager.networkOnlyFetch");
    if (FBPEnabled(FBPKeyNoAutoRefresh)) return NO;
    return %orig;
}

%end

%end // FBPFeedAutoRefreshGate

#pragma mark - Init

void FBPInitFeedSeenHooks(void) {
    Class store = objc_getClass("FBFeedCSRSignalStore");
    if (store && [store instancesRespondToSelector:
                      @selector(_markEdgeAsSeenInternal:minGapType:recordToCSR:feedName:)]) {
        FBP_ONCE(gSeenCapture) {
            %init(FBPFeedSeenCapture);
            FBPLogOnce(@"FBFeedCSRSignalStore seen writes captured — hiding "
                       @"seen posts active");
        }
    } else {
        FBPLogOnce(@"FBFeedCSRSignalStore -_markEdgeAsSeenInternal: not found — "
                   @"hiding seen posts inactive");
    }

    Class decision = objc_getClass("FBFeedHeadLoadDecisionManager");
    if (decision && [decision instancesRespondToSelector:
                         @selector(shouldDoNetworkOnlyFetchWithEntrypoint:secondsSinceLastAppBackground:)]) {
        FBP_ONCE(gAutoRefreshGate) {
            %init(FBPFeedAutoRefreshGate);
            FBPLogOnce(@"FBFeedHeadLoadDecisionManager network-only fetch gated "
                       @"— the feed is not refetched on return");
        }
    } else {
        FBPLogOnce(@"FBFeedHeadLoadDecisionManager network-only fetch decision "
                   @"not found — auto refresh off inactive");
    }
}
