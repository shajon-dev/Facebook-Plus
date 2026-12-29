// Facebook's own Feeds page, opened from somewhere other than launch.

#import "FBPlus.h"

NS_ASSUME_NONNULL_BEGIN

#ifdef __cplusplus
extern "C" {
#endif

/// Pushes the page the menu's Feeds row opens onto the stack the tab bar
/// controller is showing. NO where the page or the stack could not be had.
extern BOOL FBPOpenFeedsPage(id tabBarController);

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
