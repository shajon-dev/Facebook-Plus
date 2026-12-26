/// Facebook's own floating navigation bar, opened for one controller at a time.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

#ifdef __cplusplus
extern "C" {
#endif

/// A session to build FBFloatingNavBarConfig with. It passes everything on to
/// `session`, and is where the config's own flag reads can be answered.
extern id FBPGlassNavBarSession(id session);

/// Opens the bar for a config built with that session. NO leaves the config
/// exactly as Facebook made it: the screen, the device or the build said no.
extern BOOL FBPGlassNavBarOpen(id config, id session);

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
