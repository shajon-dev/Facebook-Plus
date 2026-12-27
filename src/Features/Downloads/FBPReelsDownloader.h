// The download engine's one way in from another surface.
//
// FBPReelDownloadTask itself stays private to FBPReelsDownloader.xm: it is the
// whole single-file, two-stream, mux and convert flow, and a second surface
// needs to start a download, not to know how one runs.

#import "FBPDownloadVariants.h"

NS_ASSUME_NONNULL_BEGIN

#ifdef __cplusplus
extern "C" {
#endif

/// Register a download with the store and start it.
///
/// @param title Names the saved file and the manager's row. Nil is fine: the
///   file falls back to its identifier name and the row to a plain label.
extern void FBPStartVideoDownload(FBPDownloadVariant *variant,
                                  NSString *_Nullable videoID,
                                  NSString *_Nullable title,
                                  NSURL *_Nullable thumbnailURL);

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
