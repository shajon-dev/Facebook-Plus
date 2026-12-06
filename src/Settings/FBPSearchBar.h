// The settings search field: a capsule that floats over the list, pinned to the
// bottom edge and lifted by the keyboard, the way the system's own apps carry
// search on iOS 26.

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface FBPSearchBar : UIView

/// Called on every edit with the trimmed query, empty when the field is clear.
@property (nonatomic, copy, nullable) void (^onChange)(NSString *query);

/// Pins the bar inside @c host above the keyboard, and returns it.
+ (instancetype)barInView:(UIView *)host placeholder:(NSString *)placeholder;

/// Height the list should keep clear at its bottom.
@property (class, readonly) CGFloat reservedHeight;

@end

NS_ASSUME_NONNULL_END
