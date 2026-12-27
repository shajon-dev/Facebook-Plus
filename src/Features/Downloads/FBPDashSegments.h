// The segment list of one DASH representation: a live video is a header plus a
// file every few seconds, named by <SegmentTemplate> or <SegmentList>, where an
// ordinary one is a single <BaseURL>. Foundation-only, like the manifest reader.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface FBPDashSegments : NSObject

/// @param outer The AdaptationSet's own list, whose values this one inherits.
- (instancetype)initWithAttributes:(NSDictionary<NSString *, NSString *> *)attributes
                             outer:(nullable FBPDashSegments *)outer;

// While parsing: the children of the element.
- (void)addTimelineEntry:(NSDictionary<NSString *, NSString *> *)attributes;
- (void)addMedia:(nullable NSString *)media;
- (void)setHeader:(nullable NSString *)sourceURL;

/// A copy tied to one representation, or nil when it does not name both a header
/// and at least one segment that can be fetched.
- (nullable FBPDashSegments *)segmentsForRepresentation:(NSString *)identifier
                                              bandwidth:(long long)bandwidth
                                                   base:(nullable NSURL *)base
                                               duration:(NSTimeInterval)duration;

@property (nonatomic, copy, readonly, nullable) NSString *identifier;
@property (nonatomic, assign, readonly) NSUInteger count;
@property (nonatomic, assign, readonly) NSTimeInterval seconds;

/// Set while the broadcast is still growing: fetch this again for the rest.
@property (nonatomic, copy, nullable) NSURL *manifestURL;

@property (nonatomic, copy, readonly, nullable) NSURL *headerURL;

/// The header, then every segment in playing order. Built on each call.
- (NSArray<NSURL *> *)URLs;

@end

#ifdef __cplusplus
extern "C" {
#endif

/// Adds one downloaded part to the end of @c file, less the boxes that describe
/// that part alone (an index covering one segment would misdescribe the whole).
extern BOOL FBPDashAppendSegment(NSURL *part, NSURL *file, NSError *_Nullable *_Nullable error);

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
