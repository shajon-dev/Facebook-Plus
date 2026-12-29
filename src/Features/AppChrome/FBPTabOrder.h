// What the tab bar hook and the order screen say to each other.

#import "FBPlus.h"

NS_ASSUME_NONNULL_BEGIN

#ifdef __cplusplus
extern "C" {
#endif

extern NSString *const FBPTabIdentifierKey;
extern NSString *const FBPTabNameKey;
extern NSString *const FBPFeedsTabIdentifier;

/// The tabs the bar last built, in Facebook's own order, each the bookmark id
/// and the name Facebook gives it. Empty until the bar has been built once.
extern NSArray<NSDictionary<NSString *, NSString *> *> *FBPTabBarSeenTabs(void);

/// Bookmark ids, leftmost first. Empty is Facebook's own order.
extern NSArray<NSString *> *FBPTabBarOrder(void);
extern void FBPTabBarSetOrder(NSArray<NSString *> *_Nullable identifiers);

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
