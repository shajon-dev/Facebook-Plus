// See FBPDashSegments.h.

#import "FBPDashSegments.h"

#import <errno.h>
#import <math.h>
#import <stdio.h>
#import <string.h>

/// Eleven hours of two-second segments. A bound on work, not on content.
static const NSUInteger kFBPDashMaxSegments = 20000;

/// One <S>: `repeat` more segments of the same length follow the first, and a
/// negative one means "until the next entry".
typedef struct {
    long long time;
    long long duration;
    long long repeat;
    BOOL hasTime;
} FBPDashTimelineEntry;

typedef void (^FBPDashSegmentVisitor)(long long number, long long time, long long duration);

/// Fills $Number$, $Time$, $RepresentationID$ and $Bandwidth$, with the optional
/// %0Nd width DASH allows on the numbers. $$ is a literal dollar sign.
static NSString *FBPDashFillTemplate(NSString *pattern, NSString *identifier,
                                     long long bandwidth, long long number,
                                     long long time) {
    NSArray<NSString *> *pieces = [pattern componentsSeparatedByString:@"$"];
    if (pieces.count < 3 || pieces.count % 2 == 0) return pattern;

    NSMutableString *filled = [NSMutableString stringWithCapacity:pattern.length + 16];
    for (NSUInteger index = 0; index < pieces.count; index++) {
        NSString *piece = pieces[index];
        if (index % 2 == 0) {
            [filled appendString:piece];
            continue;
        }

        NSRange percent = [piece rangeOfString:@"%0"];
        NSString *name = percent.location == NSNotFound
            ? piece : [piece substringToIndex:percent.location];
        NSInteger width = percent.location == NSNotFound
            ? 1 : [piece substringFromIndex:NSMaxRange(percent)].integerValue;
        width = MAX(1, MIN(width, 20));

        if (piece.length == 0) {
            [filled appendString:@"$"];
        } else if ([name isEqualToString:@"RepresentationID"]) {
            [filled appendString:identifier];
        } else if ([name isEqualToString:@"Number"]) {
            [filled appendFormat:@"%0*lld", (int)width, number];
        } else if ([name isEqualToString:@"Time"]) {
            [filled appendFormat:@"%0*lld", (int)width, time];
        } else if ([name isEqualToString:@"Bandwidth"]) {
            [filled appendFormat:@"%0*lld", (int)width, bandwidth];
        } else {
            [filled appendFormat:@"$%@$", piece];
        }
    }
    return filled;
}

@implementation FBPDashSegments {
    NSDictionary<NSString *, NSString *> *_attributes;
    NSMutableData *_timeline;
    NSMutableArray<NSString *> *_media;
    NSString *_header;
    BOOL _inheritedTimeline;

    long long _bandwidth;
    NSURL *_base;
    NSTimeInterval _duration;
}

- (instancetype)initWithAttributes:(NSDictionary<NSString *, NSString *> *)attributes
                             outer:(FBPDashSegments *)outer {
    if ((self = [super init])) {
        NSMutableDictionary *merged = [NSMutableDictionary dictionary];
        if (outer) [merged addEntriesFromDictionary:outer->_attributes];
        if (attributes) [merged addEntriesFromDictionary:attributes];
        _attributes = merged;
        _timeline = outer ? [outer->_timeline mutableCopy] : [NSMutableData data];
        _media = outer ? [outer->_media mutableCopy] : [NSMutableArray array];
        _header = outer ? outer->_header : nil;
        _inheritedTimeline = _timeline.length > 0;
    }
    return self;
}

- (void)addTimelineEntry:(NSDictionary<NSString *, NSString *> *)attributes {
    // A timeline of its own replaces the inherited one rather than extending it.
    if (_inheritedTimeline) {
        _timeline.length = 0;
        _inheritedTimeline = NO;
    }
    FBPDashTimelineEntry entry = {
        .time = attributes[@"t"].longLongValue,
        .duration = attributes[@"d"].longLongValue,
        .repeat = attributes[@"r"].longLongValue,
        .hasTime = attributes[@"t"].length > 0,
    };
    if (entry.duration <= 0 || entry.time < 0) return;
    [_timeline appendBytes:&entry length:sizeof(entry)];
}

- (void)addMedia:(NSString *)media {
    if (media.length > 0 && _media.count < kFBPDashMaxSegments) [_media addObject:media];
}

- (void)setHeader:(NSString *)sourceURL {
    if (sourceURL.length > 0) _header = [sourceURL copy];
}

- (FBPDashSegments *)segmentsForRepresentation:(NSString *)identifier
                                     bandwidth:(long long)bandwidth
                                          base:(NSURL *)base
                                      duration:(NSTimeInterval)duration {
    FBPDashSegments *bound = [[FBPDashSegments alloc] initWithAttributes:@{} outer:self];
    bound->_identifier = [identifier copy];
    bound->_bandwidth = bandwidth;
    bound->_base = [base copy];
    bound->_duration = duration;

    __block NSUInteger count = 0;
    __block long long ticks = 0;
    [bound visit:^(__unused long long number, __unused long long time, long long length) {
        count++;
        ticks += length;
    }];
    bound->_count = count;
    bound->_seconds = (NSTimeInterval)ticks / (NSTimeInterval)bound.timescale;

    // One header plus one segment is enough to prove every URL resolves: they
    // all come from the same pattern.
    return (count > 0 && [bound URLsUpTo:1].count == 2) ? bound : nil;
}

- (long long)timescale {
    long long value = _attributes[@"timescale"].longLongValue;
    return value > 0 ? value : 1;
}

/// Every segment in order, from whichever of the three ways the manifest used:
/// a timeline, a plain list, or one fixed length over a known duration.
- (void)visit:(FBPDashSegmentVisitor)visitor {
    NSString *start = _attributes[@"startNumber"];
    long long number = start.length > 0 ? start.longLongValue : 1;
    long long fixed = MAX(_attributes[@"duration"].longLongValue, 0LL);
    long long end = (long long)llround(_duration * (double)self.timescale);
    NSUInteger visited = 0;

    const FBPDashTimelineEntry *entries = _timeline.bytes;
    NSUInteger entryCount = _timeline.length / sizeof(FBPDashTimelineEntry);
    long long time = 0;
    for (NSUInteger index = 0; index < entryCount; index++) {
        FBPDashTimelineEntry entry = entries[index];
        if (entry.hasTime) time = entry.time;

        long long repeat = entry.repeat;
        if (repeat < 0) {
            BOOL bounded = index + 1 < entryCount && entries[index + 1].hasTime;
            long long until = bounded ? entries[index + 1].time : end;
            repeat = until > time ? (until - time - 1) / entry.duration : 0;
        }
        for (long long pass = 0; pass <= repeat; pass++) {
            if (visited++ >= kFBPDashMaxSegments) return;
            visitor(number++, time, entry.duration);
            time += entry.duration;
        }
    }
    if (entryCount > 0) return;

    NSUInteger total = _media.count;
    if (total == 0 && fixed > 0 && end > 0) {
        total = (NSUInteger)MIN((end + fixed - 1) / fixed, (long long)kFBPDashMaxSegments);
    }
    for (NSUInteger index = 0; index < total; index++) {
        visitor(number++, (long long)index * fixed, fixed);
    }
}

- (NSURL *)URLForPattern:(NSString *)pattern number:(long long)number time:(long long)time {
    if (pattern.length == 0) return nil;
    NSString *filled =
        FBPDashFillTemplate(pattern, _identifier ?: @"", _bandwidth, number, time);
    NSURL *url = [NSURL URLWithString:filled relativeToURL:_base].absoluteURL;
    NSString *scheme = url.scheme.lowercaseString;
    return ([scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"]) ? url : nil;
}

- (NSArray<NSURL *> *)URLsUpTo:(NSUInteger)limit {
    NSURL *header = [self URLForPattern:_header ?: _attributes[@"initialization"]
                                 number:0 time:0];
    if (!header) return @[];

    NSMutableArray<NSURL *> *urls = [NSMutableArray arrayWithObject:header];
    NSArray<NSString *> *media = _media;
    NSString *pattern = _attributes[@"media"];
    __block NSUInteger index = 0;
    [self visit:^(long long number, long long time, __unused long long duration) {
        NSUInteger position = index++;
        if (position >= limit) return;
        NSString *name = media.count == 0 ? pattern
            : (position < media.count ? media[position] : nil);
        NSURL *url = [self URLForPattern:name number:number time:time];
        if (url) [urls addObject:url];
    }];
    return urls;
}

- (NSURL *)headerURL {
    return [self URLsUpTo:0].firstObject;
}

- (NSArray<NSURL *> *)URLs {
    return [self URLsUpTo:NSUIntegerMax];
}

@end

#pragma mark - Joining

/// YES for the top-level boxes that only make sense beside their own segment.
static BOOL FBPDashBoxIsPerSegment(const uint8_t *type) {
    static const char *const kTypes[] = {"styp", "sidx", "ssix", "emsg", "prft"};
    for (size_t index = 0; index < sizeof(kTypes) / sizeof(*kTypes); index++) {
        if (memcmp(type, kTypes[index], 4) == 0) return YES;
    }
    return NO;
}

/// The ranges of @c data worth keeping, or all of it when it is not a clean run
/// of MP4 boxes, since a file this cannot read is not one to edit.
static NSArray<NSValue *> *FBPDashRangesToKeep(NSData *data) {
    NSArray<NSValue *> *everything = @[[NSValue valueWithRange:NSMakeRange(0, data.length)]];
    NSMutableArray<NSValue *> *kept = [NSMutableArray array];
    const uint8_t *bytes = data.bytes;
    uint64_t length = data.length, offset = 0;

    while (offset < length) {
        uint64_t left = length - offset;
        if (left < 8) return everything;
        const uint8_t *box = bytes + offset;
        uint64_t size = ((uint64_t)box[0] << 24) | (box[1] << 16) | (box[2] << 8) | box[3];
        if (size == 0) {
            size = left;
        } else if (size == 1) {
            if (left < 16) return everything;
            size = 0;
            for (int index = 8; index < 16; index++) size = (size << 8) | box[index];
        }
        if (size < 8 || size > left) return everything;
        if (!FBPDashBoxIsPerSegment(box + 4)) {
            [kept addObject:[NSValue valueWithRange:NSMakeRange((NSUInteger)offset,
                                                                (NSUInteger)size)]];
        }
        offset += size;
    }
    return kept;
}

BOOL FBPDashAppendSegment(NSURL *part, NSURL *file, NSError **error) {
    NSData *data = [NSData dataWithContentsOfURL:part
                                         options:NSDataReadingMappedIfSafe
                                           error:error];
    if (!data) return NO;

    FILE *output = fopen(file.path.fileSystemRepresentation, "ab");
    BOOL written = output != NULL;
    if (output) {
        for (NSValue *value in FBPDashRangesToKeep(data)) {
            NSRange range = value.rangeValue;
            const uint8_t *start = (const uint8_t *)data.bytes + range.location;
            written = written && fwrite(start, 1, range.length, output) == range.length;
        }
        // Closing is what flushes, so a full disk can surface only here.
        written = (fclose(output) == 0) && written;
    }
    if (!written && error) {
        *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil];
    }
    return written;
}
