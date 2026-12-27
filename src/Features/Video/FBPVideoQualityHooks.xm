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
- (CGSize)videoSize;
- (NSInteger)width;
- (NSInteger)height;
- (NSInteger)bandwidth;
- (NSString *)representationId;
@end

/// Zero where a rung has none, which keeps sound and subtitle rungs out.
static NSInteger FBPVideoRungHeight(id rung) {
    if (![rung respondsToSelector:@selector(trackMetadata)]) return 0;
    id metadata = [(FBPDashRungProbe *)rung trackMetadata];
    if (![metadata respondsToSelector:@selector(height)]) return 0;
    return [(FBPDashRungProbe *)metadata height];
}

static NSString *FBPVideoRungIdentifier(id rung) {
    return [rung respondsToSelector:@selector(representationId)]
               ? [(FBPDashRungProbe *)rung representationId] : nil;
}

/// Zero alongside the height, so the two always agree about what is a picture.
static NSInteger FBPVideoRungWidth(id rung) {
    if (![rung respondsToSelector:@selector(trackMetadata)]) return 0;
    id metadata = [(FBPDashRungProbe *)rung trackMetadata];
    if (![metadata respondsToSelector:@selector(width)]) return 0;
    return [(FBPDashRungProbe *)metadata width];
}

/// How good a rung is: the frame's shorter edge, which is what reaches the
/// screen. Not FBQualityLabel — that names the tier the upload was graded into,
/// so a ladder whose every stream is 1080x1920 still carries a rung called
/// "2160p", and a "1280p" rung is 720x1280 sitting under a 1080x1920 one.
/// Ranking by the label chose the smaller picture and called it the bigger.
static NSInteger FBPVideoRungRank(id rung) {
    NSInteger height = FBPVideoRungHeight(rung);
    NSInteger width = FBPVideoRungWidth(rung);
    return (width > 0 && height > 0) ? MIN(width, height) : height;
}

/// Separates two rungs of the same size.
static NSInteger FBPVideoRungBandwidth(id rung) {
    return [rung respondsToSelector:@selector(bandwidth)]
               ? [(FBPDashRungProbe *)rung bandwidth] : 0;
}

static NSString *FBPVideoRungDescription(id rung) {
    return [NSString stringWithFormat:@"%ldp/%ldk", (long)FBPVideoRungRank(rung),
                                      (long)(FBPVideoRungBandwidth(rung) / 1000)];
}

/// The whole ladder, lowest first, one entry per frame size. Facebook ships a
/// dozen rungs at one size, differing only in bitrate, and the fattest stands
/// for the rest rather than printing the same resolution a dozen times.
static NSString *FBPVideoLadderDescription(NSArray *rungs) {
    NSMutableDictionary<NSNumber *, id> *best = [NSMutableDictionary dictionary];
    for (id rung in rungs) {
        NSInteger rank = FBPVideoRungRank(rung);
        if (rank <= 0) continue;
        NSNumber *size = @(rank);
        id held = best[size];
        if (!held || FBPVideoRungBandwidth(rung) > FBPVideoRungBandwidth(held)) best[size] = rung;
    }

    NSArray *ordered = [best.allValues sortedArrayUsingComparator:^(id a, id b) {
        NSInteger left = FBPVideoRungRank(a);
        NSInteger right = FBPVideoRungRank(b);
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
    NSInteger bestRank = 0;
    NSInteger bestBandwidth = 0;
    NSInteger videoRungs = 0;
    for (id rung in rungs) {
        if (FBPVideoRungHeight(rung) <= 0) continue;
        videoRungs += 1;
        NSInteger bandwidth = FBPVideoRungBandwidth(rung);
        NSInteger rank = FBPVideoRungRank(rung);
        // The biggest frame, and of those the one carrying the most bits. The
        // rung Facebook named after the upload itself needs no case of its own:
        // it is the largest frame at the fattest bitrate, so it wins here.
        if (rank < bestRank || (rank == bestRank && bandwidth <= bestBandwidth)) continue;
        bestRank = rank;
        bestBandwidth = bandwidth;
        best = rung;
    }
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

    if (FBPQualityAnswerChanged(self, track, bestRank, bestBandwidth, videoRungs)) {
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

%group FBPVideoQualityName

%hook FNFDashRepresentationMetadata

/// What Facebook's own quality sheet prints. FBQualityLabel is a tier name, so
/// that sheet read "Auto · 2160p" over a stream this very object states is
/// 1080x1920. Renamed from the frame it carries, which is the same number the
/// download picker offers and the same one that lands in Photos.
///
/// Only while the switch is on: that is when the ladder holds a single picture
/// rung, so the sheet has one name to print and Facebook has nothing to match a
/// remembered choice against. Off, its own names are left alone.
- (NSString *)qualityLabel {
    if (!FBPEnabled(FBPKeyForceMaxQuality)) return %orig;
    CGSize frame = [(FBPDashRungProbe *)self videoSize];
    NSInteger shorter = (NSInteger)llround(MIN(frame.width, frame.height));
    if (shorter <= 0) return %orig;
    return [NSString stringWithFormat:@"%ldp", (long)shorter];
}

%end

%end // FBPVideoQualityName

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

    // Its own gate again, and a stricter one: the rename needs the frame, so a
    // build of Facebook that stopped stating it keeps its own names.
    Class metadata = objc_getClass("FNFDashRepresentationMetadata");
    if (!metadata || !class_getInstanceMethod(metadata, @selector(qualityLabel)) ||
        !class_getInstanceMethod(metadata, @selector(videoSize))) {
        FBPLogOnce(@"[quality] FNFDashRepresentationMetadata states no frame — its names stand");
        return;
    }
    FBP_ONCE(gVideoQualityName) { %init(FBPVideoQualityName); }
}
