// Plays every video at the best rung its ladder carries.
//
// Facebook picks quality in sixteen places, read in the binary: a default
// selector, adaptive ones that climb with bandwidth, one a manual pick drives,
// and cache and prefetch ones. Forcing one leaves the rest to undo it. All are
// born with -initWithConfig:playlist:track: and ask that playlist for the
// rungs, so the ladder is shortened to its best video rung instead and
// whichever selector runs has nothing lower to fall to.
//
// Reporting is the other half. Facebook readies a reel long before it is
// reached, each on a playlist of its own, so a line written where the ladder is
// shortened is a line a reel PREPARED: thirty of them for one watched. What the
// answer was is kept against the rung's own id instead, and written when the
// player says that rung has started playing. One video, one line.

#import "FBPlus.h"
#import "FBPPrefs.h"
#import "FBPTrace.h"

#import <objc/runtime.h>
#import <os/lock.h>

@interface FBPDashRungProbe : NSObject
- (id)trackMetadata;
- (NSInteger)height;
- (NSInteger)bandwidth;
- (NSString *)qualityLabel;
- (NSString *)representationId;
@end

/// Zero where a rung has none, which keeps sound and subtitle rungs out.
static NSInteger FBPVideoRungHeight(id rung) {
    if (![rung respondsToSelector:@selector(trackMetadata)]) return 0;
    id metadata = [(FBPDashRungProbe *)rung trackMetadata];
    if (![metadata respondsToSelector:@selector(height)]) return 0;
    return [(FBPDashRungProbe *)metadata height];
}

static NSString *FBPVideoRungLabel(id rung) {
    return [rung respondsToSelector:@selector(qualityLabel)]
               ? [(FBPDashRungProbe *)rung qualityLabel] : nil;
}

static NSString *FBPVideoRungIdentifier(id rung) {
    return [rung respondsToSelector:@selector(representationId)]
               ? [(FBPDashRungProbe *)rung representationId] : nil;
}

/// How good a rung is, or zero where it does not say. The label is the only
/// number that tracks quality: on a portrait ladder read off the device, 1080p
/// and 2160p both report a metadata height of 1920, so ranking by height took
/// whichever came first and left 4K on the table.
static NSInteger FBPVideoRungRank(id rung) {
    NSString *label = FBPVideoRungLabel(rung);
    return [label hasSuffix:@"p"] ? label.integerValue : 0;
}

/// Separates two rungs carrying the same label.
static NSInteger FBPVideoRungBandwidth(id rung) {
    return [rung respondsToSelector:@selector(bandwidth)]
               ? [(FBPDashRungProbe *)rung bandwidth] : 0;
}

static NSString *FBPVideoRungDescription(id rung) {
    return [NSString stringWithFormat:@"%@/%ldk", FBPVideoRungLabel(rung) ?: @"(unnamed)",
                                      (long)(FBPVideoRungBandwidth(rung) / 1000)];
}

/// The whole ladder, lowest first, one entry per name: a ladder carries the
/// same quality twice where Facebook has it in two codecs, and only the fatter
/// of those is worth reading. A rung that does not say how tall it is goes
/// last, where the original belongs, rather than first as a rank of zero would.
static NSString *FBPVideoLadderDescription(NSArray *rungs) {
    NSMutableDictionary<NSString *, id> *best = [NSMutableDictionary dictionary];
    for (id rung in rungs) {
        if (FBPVideoRungHeight(rung) <= 0) continue;
        NSString *name = FBPVideoRungLabel(rung) ?: @"(unnamed)";
        id held = best[name];
        if (!held || FBPVideoRungBandwidth(rung) > FBPVideoRungBandwidth(held)) best[name] = rung;
    }

    NSArray *ordered = [best.allValues sortedArrayUsingComparator:^(id a, id b) {
        NSInteger left = FBPVideoRungRank(a) ?: NSIntegerMax;
        NSInteger right = FBPVideoRungRank(b) ?: NSIntegerMax;
        if (left != right) return left < right ? NSOrderedAscending : NSOrderedDescending;
        return NSOrderedSame;
    }];

    NSMutableArray<NSString *> *written = [NSMutableArray arrayWithCapacity:ordered.count];
    for (id rung in ordered) [written addObject:FBPVideoRungDescription(rung)];
    return [written componentsJoinedByString:@" "];
}

#pragma mark - What to say, and when

static const NSUInteger kFBPQualityRemembered = 24;

/// Answers waiting for their rung to be played, and the ids already spoken for.
/// Both reached from the player's own threads, hence the lock.
static os_unfair_lock gFBPQualityLock = OS_UNFAIR_LOCK_INIT;
static NSMutableOrderedSet<NSString *> *gFBPQualityWaitingIDs = nil;
static NSMutableDictionary<NSString *, NSString *> *gFBPQualityWaiting = nil;
static NSMutableOrderedSet<NSString *> *gFBPQualitySaid = nil;

static void FBPQualityRemember(NSString *identifier, NSString *answer) {
    if (!identifier) return;
    os_unfair_lock_lock(&gFBPQualityLock);
    if (!gFBPQualityWaiting) {
        gFBPQualityWaiting = [NSMutableDictionary dictionary];
        gFBPQualityWaitingIDs = [NSMutableOrderedSet orderedSet];
    }
    if (!gFBPQualityWaiting[identifier]) [gFBPQualityWaitingIDs addObject:identifier];
    gFBPQualityWaiting[identifier] = answer;

    while (gFBPQualityWaitingIDs.count > kFBPQualityRemembered) {
        [gFBPQualityWaiting removeObjectForKey:gFBPQualityWaitingIDs.firstObject];
        [gFBPQualityWaitingIDs removeObjectAtIndex:0];
    }
    os_unfair_lock_unlock(&gFBPQualityLock);
}

/// The answer held for a rung now playing, the first time it is reported.
static NSString *FBPQualityAnswerToSay(NSString *identifier) {
    if (!identifier) return nil;
    os_unfair_lock_lock(&gFBPQualityLock);
    if (!gFBPQualitySaid) gFBPQualitySaid = [NSMutableOrderedSet orderedSet];

    NSString *answer = [gFBPQualitySaid containsObject:identifier] ? nil
                                                                  : gFBPQualityWaiting[identifier];
    if (answer) {
        [gFBPQualitySaid addObject:identifier];
        if (gFBPQualitySaid.count > kFBPQualityRemembered) {
            [gFBPQualitySaid removeObjectAtIndex:0];
        }
    }
    os_unfair_lock_unlock(&gFBPQualityLock);
    return answer;
}

/// Ours: the last answer a playlist gave, packed into one number. The cheap
/// gate, sparing the rest of this on a path the player walks once per chunk.
static const void *kFBPQualityLastAnswerKey = &kFBPQualityLastAnswerKey;

static BOOL FBPQualityAnswerChanged(id playlist, NSInteger track, NSInteger rank,
                                    NSInteger bandwidth, NSUInteger rungs) {
    NSUInteger packed = ((NSUInteger)track << 56) ^ ((NSUInteger)rank << 40) ^
                        (rungs << 32) ^ (NSUInteger)bandwidth;
    NSNumber *last = objc_getAssociatedObject(playlist, kFBPQualityLastAnswerKey);
    if (last && last.unsignedIntegerValue == packed) return NO;

    objc_setAssociatedObject(playlist, kFBPQualityLastAnswerKey, @(packed),
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return YES;
}

#pragma mark - Hooks

%group FBPVideoQualityLadder

%hook FNFDashPlaylist

- (NSArray *)representationsForTrack:(NSInteger)track {
    NSArray *rungs = %orig;
    FBPTraceFire("video.quality.representationsAsked");
    if (!FBPEnabled(FBPKeyForceMaxQuality) || rungs.count < 2) return rungs;

    id best = nil;
    id unnamedBest = nil;
    NSInteger bestRank = 0;
    NSInteger bestBandwidth = 0;
    NSInteger unnamedBandwidth = 0;
    NSInteger videoRungs = 0;
    for (id rung in rungs) {
        if (FBPVideoRungHeight(rung) <= 0) continue;
        videoRungs += 1;
        NSInteger bandwidth = FBPVideoRungBandwidth(rung);
        NSInteger rank = FBPVideoRungRank(rung);
        if (rank == 0) {
            // It does not say how tall it is. Facebook's own name for the file
            // as it was uploaded is one of these, and that is the best there is.
            if (bandwidth > unnamedBandwidth) { unnamedBandwidth = bandwidth; unnamedBest = rung; }
            continue;
        }
        if (rank < bestRank || (rank == bestRank && bandwidth <= bestBandwidth)) continue;
        bestRank = rank;
        bestBandwidth = bandwidth;
        best = rung;
    }
    // Taken over a named rung only when it carries more than the best of them,
    // which is what the original does and what another kind of rung would not.
    BOOL unnamed = unnamedBest && unnamedBandwidth > bestBandwidth;
    if (unnamed) best = unnamedBest;
    // Sound and subtitle ladders come through here too: nothing to choose
    // between, so they pass without a word.
    if (!best || videoRungs < 2) return rungs;

    // The sound and subtitle rungs stay, in Facebook's own order; of the picture
    // rungs only the best does, so no selector has anything lower to fall to.
    NSMutableArray *kept = [NSMutableArray arrayWithCapacity:rungs.count];
    for (id rung in rungs) {
        NSInteger height = FBPVideoRungHeight(rung);
        if (height <= 0 || rung == best) [kept addObject:rung];
    }

    NSInteger chosenBandwidth = unnamed ? unnamedBandwidth : bestBandwidth;
    if (FBPQualityAnswerChanged(self, track, bestRank, chosenBandwidth, videoRungs)) {
        FBPQualityRemember(FBPVideoRungIdentifier(best),
                           [NSString stringWithFormat:@"%@ of %ld rungs (%@)",
                                                      FBPVideoRungDescription(best),
                                                      (long)videoRungs,
                                                      FBPVideoLadderDescription(rungs)]);
    }
    FBPTraceFire("video.quality.forcedToTallest");
    return kept;
}

%end

%end // FBPVideoQualityLadder

%group FBPVideoQualityPlaying

%hook FBVideoPlaybackController

- (void)videoRepresentationIdChanged:(id)identifier
                               codec:(id)codec
                         encodingTag:(id)encodingTag
                   audioRoleMetadata:(id)audioRoleMetadata {
    %orig;
    FBPTraceFire("video.quality.representationPlaying");
    if (![identifier isKindOfClass:NSString.class]) return;

    NSString *answer = FBPQualityAnswerToSay(identifier);
    if (answer) FBPLog(@"[quality] playing %@", answer);
}

%end

%end // FBPVideoQualityPlaying

void FBPInitVideoQualityHooks(void) {
    Class playlist = objc_getClass("FNFDashPlaylist");
    if (!playlist || !class_getInstanceMethod(playlist, @selector(representationsForTrack:))) {
        FBPLogOnce(@"[quality] no FNFDashPlaylist ladder to shorten — quality is left alone");
        return;
    }
    FBP_ONCE(gVideoQualityLadder) {
        %init(FBPVideoQualityLadder);
        FBPLogOnce(@"[quality] ladder hook installed on FNFDashPlaylist");
    }

    // Its own gate: without it the quality is still forced, only unreported.
    Class player = objc_getClass("FBVideoPlaybackController");
    SEL changed = @selector(videoRepresentationIdChanged:codec:encodingTag:audioRoleMetadata:);
    if (!player || !class_getInstanceMethod(player, changed)) {
        FBPLogOnce(@"[quality] FBVideoPlaybackController does not report its rung — not reporting");
        return;
    }
    FBP_ONCE(gVideoQualityPlaying) { %init(FBPVideoQualityPlaying); }
}
