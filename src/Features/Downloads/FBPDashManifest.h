// Minimal DASH MPD reader. Each <BaseURL> is one complete MP4, so byte ranges
// are ignored; a live video has a list of segments instead. Never cache a parsed
// manifest: its signed URLs expire. The .m has the reasoning.

#import "FBPDashSegments.h"

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface FBPDashRepresentation : NSObject

@property (nonatomic, copy, readonly) NSURL *url;

/// Live videos only, and @c url is then just the header.
@property (nonatomic, strong, readonly, nullable) FBPDashSegments *segments;

@property (nonatomic, copy, readonly, nullable) NSString *qualityLabel;

@property (nonatomic, copy, readonly, nullable) NSString *codecs;

@property (nonatomic, assign, readonly) NSInteger width;
@property (nonatomic, assign, readonly) NSInteger height;
@property (nonatomic, assign, readonly) long long bandwidth;

@property (nonatomic, assign, readonly) double frameRate;

@property (nonatomic, assign, readonly) NSInteger qualityRank;

/// The dedupe key; @c qualityRank only orders. Meta ships CRFs per resolution.
@property (nonatomic, copy, readonly, nullable) NSString *displayLabel;

/// AV1 or VP9: re-encode, not copy. Only YES where this device can convert.
@property (nonatomic, assign, readonly) BOOL needsConversion;

@end

@interface FBPDashManifest : NSObject

@property (nonatomic, copy, readonly) NSArray<FBPDashRepresentation *> *videoRepresentations;

@property (nonatomic, strong, readonly, nullable) FBPDashRepresentation *audioRepresentation;

/// Advisory. Never a reason to withhold the video ladder.
@property (nonatomic, assign, readonly) BOOL audioIsNotAAC;

@property (nonatomic, assign, readonly) NSTimeInterval duration;

@property (nonatomic, copy, readonly) NSArray<NSString *> *droppedNotes;

/// @param manifestURL What a live document's segment names are relative to.
+ (nullable FBPDashManifest *)manifestFromXMLString:(nullable NSString *)xml
                                        manifestURL:(nullable NSURL *)manifestURL;

/// The same rung in this document, by its Representation@id.
- (nullable FBPDashSegments *)segmentsWithIdentifier:(nullable NSString *)identifier;

@end

#ifdef __cplusplus
extern "C" {
#endif

extern NSTimeInterval FBPDashParseISODuration(NSString *_Nullable text);

extern NSInteger FBPDashRankFromQualityLabel(NSString *_Nullable label);

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
