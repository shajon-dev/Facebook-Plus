/// Keeping a video playing once the app is no longer in front.
///
/// Facebook ships this: the player has a play-in-background flag, the audio
/// session client has a background-audio flag, and a rollout guard switches
/// the audio off again whenever picture-in-picture has no window on screen,
/// which is exactly what pulling Control Center down or locking the phone
/// does. All three answer a constant in the shipped build, so this answers
/// them instead. Nothing here plays anything itself.
///
/// The app is already entitled: Facebook's own Info.plist lists the audio
/// background mode, so iOS keeps the process running while the session plays.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// C linkage: the .xm files compile as Objective-C++ and the rest as
// Objective-C, so otherwise the two halves disagree on the symbol names.
#ifdef __cplusplus
extern "C" {
#endif

/// Opens Facebook's own gates. Safe to call on every image load.
extern void FBPInitBackgroundPlay(void);

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
