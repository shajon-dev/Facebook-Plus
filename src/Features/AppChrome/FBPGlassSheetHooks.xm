// Liquid glass behind Facebook's bottom sheets: comments, action sheets and
// every other sheet built on FBBottomSheetView. iOS 26 only.
//
// The glass is a sibling directly under the sheet's content, not inside it: the
// content is masked to its rounded corners, and a mask above a visual effect
// stops the effect from drawing. Facebook moves the content with animators of
// its own, so the glass reads the drawn position each frame and follows it.
//
// The content's own page-wide fills are then taken out so the glass shows. Only
// those: a card, a bubble, a photo or a header that the list scrolls under
// keeps its fill. A sheet with no such fill gets no glass at all.

#import "FBPlus.h"
#import "FBPPrefs.h"
#import "FBPResources.h"
#import "FBPGlass.h"
#import "FBPTrace.h"

#import <UIKit/UIKit.h>
#import <objc/runtime.h>

/// How far the glass runs past the screen's bottom, to keep its rim out of view.
static const CGFloat kBottomBleed = 40.0;
/// A walk stops here. Only full-width views are entered, so it is rarely near.
static const NSUInteger kWalkLimit = 600;
/// Frames between walks while nothing moves, for content that mounts late.
static const NSUInteger kRestingInterval = 6;

@interface FBBottomSheetView : UIView
- (UIView *)containedView;
- (id)delegate;
@end

#pragma mark - Reading the sheet

static UIView *FBPSheetSubview(UIView *sheet, const char *name) {
    Ivar ivar = class_getInstanceVariable(sheet.class, name);
    id value = ivar ? object_getIvar(sheet, ivar) : nil;
    return [value isKindOfClass:UIView.class] ? value : nil;
}

static CGFloat FBPSheetNumber(UIView *sheet, const char *name) {
    Ivar ivar = class_getInstanceVariable(sheet.class, name);
    const char *type = ivar ? ivar_getTypeEncoding(ivar) : NULL;
    if (!type || strcmp(type, @encode(double)) != 0) return 0.0;
    return *(double *)((uint8_t *)(__bridge void *)sheet + ivar_getOffset(ivar));
}

/// Where a view is drawn right now, which during an animation is not its frame.
static CGRect FBPDrawnFrame(UIView *view) {
    CALayer *drawn = view.layer.presentationLayer ?: view.layer;
    return drawn.frame;
}

#pragma mark - Which fills go

typedef NS_ENUM(NSInteger, FBPSurfaceKind) {
    FBPSurfaceKindPlain,    // its fill may go, and its subviews are looked at
    FBPSurfaceKindKept,     // left alone with everything in it
};

static Class FBPOwnClass(void);

/// Views that draw content of their own, or that pin themselves over a list.
static FBPSurfaceKind FBPKindOfClass(Class cls) {
    static NSMapTable<Class, NSNumber *> *kinds;
    if (!kinds) kinds = [NSMapTable strongToStrongObjectsMapTable];
    NSNumber *known = [kinds objectForKey:cls];
    if (known) return (FBPSurfaceKind)known.integerValue;

    NSString *name = NSStringFromClass(cls);
    // By image, not by prefix: Facebook has FBP classes of its own.
    BOOL kept = class_getImageName(cls) == class_getImageName(FBPOwnClass()) ||
        [cls isSubclassOfClass:UIImageView.class] ||
        [cls isSubclassOfClass:UILabel.class] ||
        [cls isSubclassOfClass:UIControl.class] ||
        [cls isSubclassOfClass:UIVisualEffectView.class] ||
        [cls isSubclassOfClass:UITableViewHeaderFooterView.class] ||
        ([cls isSubclassOfClass:UICollectionReusableView.class] &&
         ![cls isSubclassOfClass:UICollectionViewCell.class]);
    for (NSString *token in @[ @"WebView", @"RCT", @"Video", @"Camera", @"Map", @"Metal" ]) {
        kept = kept || [name containsString:token];
    }
    FBPSurfaceKind kind = kept ? FBPSurfaceKindKept : FBPSurfaceKindPlain;
    [kinds setObject:@(kind) forKey:cls];
    return kind;
}

/// Facebook's page fills: near-neutral, solid, and at the end of the scale its
/// appearance paints pages from.
static BOOL FBPIsPageFill(UIColor *color, UITraitCollection *traits) {
    CGFloat r = 0, g = 0, b = 0, a = 0;
    if (!color ||
        ![[color resolvedColorWithTraitCollection:traits] getRed:&r green:&g blue:&b alpha:&a]) {
        return NO;
    }
    if (a < 0.95 || MAX(r, MAX(g, b)) - MIN(r, MIN(g, b)) > 0.05) return NO;
    CGFloat luma = 0.299 * r + 0.587 * g + 0.114 * b;
    return traits.userInterfaceStyle == UIUserInterfaceStyleDark ? luma <= 0.30 : luma >= 0.90;
}

#pragma mark - One sheet's glass

@interface FBPSheetGlass : NSObject
- (instancetype)initWithSheet:(FBBottomSheetView *)sheet;
- (void)start;
@end

@implementation FBPSheetGlass {
    __weak FBBottomSheetView *_sheet;
    __weak UIView *_content;
    UIVisualEffectView *_glass;
    UIUserInterfaceStyle _style;
    CADisplayLink *_link;
    NSUInteger _frame;
    /// Each cleared view and the fill it had. Weak, because Facebook keeps the
    /// comment page alive and reuses it outside a sheet.
    NSMapTable<UIView *, UIColor *> *_cleared;

    // One walk's state.
    NSMutableArray<UIView *> *_surfaces;
    NSMutableArray<UIScrollView *> *_scrollViews;
    NSUInteger _visited;
}

- (instancetype)initWithSheet:(FBBottomSheetView *)sheet {
    if ((self = [super init])) {
        _sheet = sheet;
        _cleared = [NSMapTable weakToStrongObjectsMapTable];
        _surfaces = [NSMutableArray array];
        _scrollViews = [NSMutableArray array];
    }
    return self;
}

- (void)start {
    if (_link) return;
    // The link retains this object and is let go the frame after the sheet
    // leaves its window; the sheet itself is only held weakly.
    _link = [CADisplayLink displayLinkWithTarget:self selector:@selector(tick)];
    [_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    _frame = 0;
    [self tick];
}

- (void)stop {
    [_link invalidate];
    _link = nil;
    [_glass removeFromSuperview];
    _glass = nil;
    [_surfaces removeAllObjects];
    [_scrollViews removeAllObjects];
    for (UIView *view in _cleared.keyEnumerator.allObjects) [self restore:view];
}

- (void)tick {
    FBBottomSheetView *sheet = _sheet;
    UIView *content = sheet.window ? [sheet containedView] : nil;
    if (!content || content.superview != sheet || !FBPEnabled(FBPKeyGlassSheets)) {
        [self stop];
        return;
    }
    if (content != _content) {
        for (UIView *view in _cleared.keyEnumerator.allObjects) [self restore:view];
        _content = content;
    }
    BOOL moved = [self followContent:content inSheet:sheet];
    if (moved || _frame % kRestingInterval == 0 || [self isScrolling]) {
        [self clearSurfacesOf:content inSheet:sheet];
    }
    _frame++;
}

- (BOOL)isScrolling {
    for (UIScrollView *scroll in _scrollViews) {
        if (scroll.isTracking || scroll.isDecelerating) return YES;
    }
    return NO;
}

#pragma mark Glass

- (void)installOver:(UIView *)content inSheet:(UIView *)sheet {
    UIUserInterfaceStyle style = content.traitCollection.userInterfaceStyle;
    if (_glass && style == _style) return;
    _style = style;

    // Heavy, because Facebook's text sits straight on it.
    UIColor *tint = style == UIUserInterfaceStyleDark
        ? [UIColor colorWithWhite:0.10 alpha:0.62]
        : [UIColor colorWithWhite:1.0 alpha:0.72];
    if (!_glass) {
        _glass = [[UIVisualEffectView alloc] initWithEffect:nil];
        _glass.userInteractionEnabled = NO;
        _glass.clipsToBounds = YES;
        _glass.layer.cornerCurve = kCACornerCurveContinuous;
        FBPTraceFire("chrome.glassSheet.installed");
    }
    _glass.overrideUserInterfaceStyle = style;
    _glass.effect = FBPGlassEffect(tint, NO);
    [sheet insertSubview:_glass belowSubview:content];
    [self followContent:content inSheet:sheet];
}

/// Puts the glass where the content is drawn. YES when that moved it.
- (BOOL)followContent:(UIView *)content inSheet:(UIView *)sheet {
    if (!_glass) return NO;
    CGRect frame = FBPDrawnFrame(content);
    UIView *handle = FBPSheetSubview(sheet, "_handleBackgroundView");
    if ([_cleared objectForKey:handle] && handle.superview == sheet && !handle.hidden) {
        CGFloat top = MIN(CGRectGetMinY(frame), CGRectGetMinY(FBPDrawnFrame(handle)));
        frame.size.height += CGRectGetMinY(frame) - top;
        frame.origin.y = top;
    }

    CACornerMask corners = kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner;
    if (FBPSheetNumber(sheet, "_floatingBottomInset") > 0.0) {
        corners |= kCALayerMinXMaxYCorner | kCALayerMaxXMaxYCorner;
    } else {
        frame.size.height = MAX(CGRectGetMaxY(frame), CGRectGetHeight(sheet.bounds)) +
            kBottomBleed - CGRectGetMinY(frame);
    }
    CGFloat radius = MAX(content.layer.cornerRadius, FBPSheetNumber(sheet, "_cornerRadius"));
    if (_glass.layer.cornerRadius != radius) _glass.layer.cornerRadius = radius;
    if (_glass.layer.maskedCorners != corners) _glass.layer.maskedCorners = corners;
    if (_glass.hidden != content.hidden) _glass.hidden = content.hidden;
    if (_glass.alpha != content.alpha) _glass.alpha = content.alpha;
    if (CGRectEqualToRect(_glass.frame, frame)) return NO;

    [UIView performWithoutAnimation:^{ self->_glass.frame = frame; }];
    return YES;
}

#pragma mark Fills

- (void)clearSurfacesOf:(UIView *)content inSheet:(UIView *)sheet {
    // A view that has left the sheet gets its fill back before anything else
    // shows it.
    for (UIView *view in _cleared.keyEnumerator.allObjects) {
        if (![view isDescendantOfView:sheet]) [self restore:view];
    }

    [_surfaces removeAllObjects];
    [_scrollViews removeAllObjects];
    _visited = 0;
    [self collectFrom:content within:content];

    if (!_glass && ![self surfacesFill:content]) return;
    static const char *const around[] = { "_handleBackgroundView", "_shadowView" };
    for (const char *name : around) {
        UIView *view = FBPSheetSubview(sheet, name);
        if (view && FBPIsPageFill(view.backgroundColor, view.traitCollection)) {
            [_surfaces addObject:view];
        }
    }
    for (UIView *view in _surfaces) {
        [_cleared setObject:view.backgroundColor forKey:view];
        view.backgroundColor = UIColor.clearColor;
    }
    [self installOver:content inSheet:sheet];
}

/// Lists the page fills under @c view in the order they are painted. A view not
/// as wide as the page cannot hold one and is not entered.
- (void)collectFrom:(UIView *)view within:(UIView *)content {
    if (view.hidden || ++_visited > kWalkLimit) return;
    if (view != content &&
        CGRectGetWidth(view.bounds) < CGRectGetWidth(content.bounds) * 0.98) return;
    if (FBPKindOfClass(view.class) == FBPSurfaceKindKept) return;

    if (FBPIsPageFill(view.backgroundColor, view.traitCollection)) {
        if ([self coversList:view]) return;
        [_surfaces addObject:view];
    }
    if ([view isKindOfClass:UIScrollView.class]) [_scrollViews addObject:(UIScrollView *)view];
    for (UIView *subview in view.subviews) [self collectFrom:subview within:content];
}

/// A pinned header or the comment box: painted after a list it does not belong
/// to and lying over it. Without its fill the comments would show through it.
- (BOOL)coversList:(UIView *)view {
    if (view.layer.zPosition > 0.0) return YES;
    for (UIScrollView *scroll in _scrollViews) {
        if ([view isDescendantOfView:scroll]) continue;
        CGRect list = [scroll.superview convertRect:scroll.frame toView:view];
        CGRect shared = CGRectIntersection(list, view.bounds);
        if (!CGRectIsNull(shared) && CGRectGetHeight(shared) > 1.0) return YES;
    }
    return NO;
}

/// YES when the fills being taken out are what the sheet's page is made of. A
/// sheet of loose cards over nothing must not gain a pane it never had.
- (BOOL)surfacesFill:(UIView *)content {
    for (UIView *view in _surfaces) {
        if (CGRectGetHeight(view.bounds) >= CGRectGetHeight(content.bounds) * 0.6) return YES;
    }
    return NO;
}

- (void)restore:(UIView *)view {
    UIColor *fill = [_cleared objectForKey:view];
    [_cleared removeObjectForKey:view];
    // Facebook has painted it since: its colour is the newer one.
    if (!fill || CGColorGetAlpha(view.backgroundColor.CGColor) > 0.0) return;
    view.backgroundColor = fill;
}

@end

static Class FBPOwnClass(void) { return FBPSheetGlass.class; }

#pragma mark - Hook

static const void *kFBPSheetGlass = &kFBPSheetGlass;

%group FBPGlassSheets

%hook FBBottomSheetView

- (void)layoutSubviews {
    %orig;
    UIView *sheet = (UIView *)self;
    if (!sheet.window || !FBPEnabled(FBPKeyGlassSheets)) return;

    FBPSheetGlass *glass = objc_getAssociatedObject(sheet, kFBPSheetGlass);
    if (!glass) {
        // A Reel's comments open beside the video, with nothing behind them.
        id owner = [(FBBottomSheetView *)self delegate];
        if ([NSStringFromClass([owner class]) containsString:@"SplitScreen"]) return;
        // Chrome of its own means Facebook is drawing this sheet another way.
        if (FBPSheetSubview(sheet, "_chromeView")) return;
        glass = [[FBPSheetGlass alloc] initWithSheet:(FBBottomSheetView *)self];
        objc_setAssociatedObject(sheet, kFBPSheetGlass, glass,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    [glass start];
}

%end

%end // FBPGlassSheets

#pragma mark - Init

void FBPInitGlassSheetHooks(void) {
    if (!FBPGlassAvailable()) return;
    Class sheet = objc_getClass("FBBottomSheetView");
    if (!sheet) return;   // its framework may still be on the way
    if ([sheet instancesRespondToSelector:@selector(containedView)] &&
        [sheet instancesRespondToSelector:@selector(delegate)]) {
        FBP_ONCE(gGlassSheets) { %init(FBPGlassSheets); }
    } else {
        FBPLogOnce(@"FBBottomSheetView changed shape — its sheets stay solid");
    }
}
