#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

// Liquid glass for the tweak's own screens. Below iOS 26 every call here leaves
// the older look exactly as it was.

#ifdef __cplusplus
extern "C" {
#endif

/// NO below iOS 26, where there is no glass to ask for.
extern BOOL FBPGlassAvailable(void);

/// Lays glass behind everything @c host draws and returns YES, or does nothing
/// and returns NO. The caller paints its older material on NO.
extern BOOL FBPInstallGlass(UIView *host, UIColor *_Nullable tint);

/// The tweak's bar: see-through over glass so the list scrolls under it, solid
/// panel black below iOS 26.
extern UINavigationBarAppearance *FBPNavigationAppearance(CGFloat titleSize);

#pragma mark - Card tables

/// A row's own fill: nothing where the card behind it is glass.
extern UIColor *FBPRowColor(void);

/// The panel behind a card table.
extern void FBPInstallPanel(UITableView *table);

/// One pane of glass per section, behind its rows. Call from the controller's
/// -viewDidLayoutSubviews, the pass in which a table settles its row heights.
extern void FBPLayoutGlassCards(UITableView *table);

#pragma mark - Pinned bars

/// Lets @c scroll run under @c bar, and insets it so its end still clears the
/// bar. Call from -viewDidLayoutSubviews; does nothing below iOS 26.
extern void FBPInsetUnderGlassBar(UIScrollView *scroll, UIView *bar);

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
