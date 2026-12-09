// Take pieces out of the chrome over a reel: the Follow pill beside the
// author's name, and the search capsule under the description.
//
// Every lifecycle hook on them is a dead end. ComponentKit positions them by
// frame so they never lay out, UIKit sends -didMoveToWindow only to classes
// that already implemented it, and a hide at -initWithFrame: is undone on
// mount. The Shorts container's own layout runs after every mount.

#import "FBPlus.h"
#import "FBPPrefs.h"
#import "FBPHeaders.h"
#import "FBPTrace.h"

#import <objc/runtime.h>

#pragma mark - The two pieces

// Looked up until it answers, never cached as missing: the framework is loaded
// lazily, so an early lookup comes back empty and would stick.
static Class FBPFollowBorderClass(void) {
    static Class cls;
    if (!cls) {
        cls = objc_getClass("_TtC18FBShortsOwnerSwift29FBShortsOwnerFollowBorderView");
    }
    return cls;
}

// Out to the control that carries the tap. Bounded: an unbounded walk would
// reach the whole overlay if this corner is reshaped, and the fallback then
// hides the pill but leaves the tap, which is visibly wrong, not silently.
static UIView *FBPFollowPill(UIView *border) {
    UIView *view = border;
    for (NSInteger depth = 0; view && depth < 4; depth++) {
        if ([view isKindOfClass:UIControl.class]) return view;
        view = view.superview;
    }
    return border;
}

// The capsule is the one full-width control with a small glyph beside its
// text: the Follow pill is a quarter as wide, the description is no control.
static void FBPScanCapsule(UIView *node, NSInteger depth, BOOL *glyph, BOOL *text) {
    if (depth > 4 || (*glyph && *text)) return;
    for (UIView *sub in node.subviews) {
        if ([sub isKindOfClass:UIImageView.class] &&
            sub.bounds.size.width > 0.0 && sub.bounds.size.width <= 24.0) {
            *glyph = YES;
        } else if ([NSStringFromClass([sub class]) containsString:@"RichText"]) {
            *text = YES;
        }
        FBPScanCapsule(sub, depth + 1, glyph, text);
    }
}

static BOOL FBPIsSearchCapsule(UIView *view) {
    if (![view isKindOfClass:UIControl.class]) return NO;
    if (view.bounds.size.width < 240.0 || view.bounds.size.height > 60.0) return NO;

    BOOL glyph = NO;
    BOOL text = NO;
    FBPScanCapsule(view, 0, &glyph, &text);
    return glyph && text;
}

// Hidden and inert, so no reshuffle leaves a live tap under blank space. Set
// both ways: cells are recycled, and a toggle turned off must bring it back.
static NSHashTable<UIView *> *gFBPFollowPills = nil;
static NSHashTable<UIView *> *gFBPSearchCapsules = nil;

// Hiding the capsule leaves its row's height reserved, so the description ends a
// band short of the bottom. Slide the description block down to reclaim that
// band — but only when the capsule row really is the block's bottom element, and
// never further than the band itself. The previous version reclaimed on a fixed
// 120pt clamp, which on reels where the capsule was not the bottom row shoved the
// author name down behind the comment bar (issue #33). FLEX on a live reel put
// the block, the row and the ~28pt it leaves. A transform, not a frame, because
// ComponentKit rewrites frames on every mount and would undo it.
static void FBPCloseCapsuleGap(UIView *capsule, BOOL hidden) {
    UIView *slot = capsule;
    while (slot.superview && slot.superview.bounds.size.height <= 60.0) {
        slot = slot.superview;
    }

    UIView *block = slot.superview;
    if (!block) return;

    CGFloat shift = 0.0;
    if (hidden) {
        // The capsule must sit at the block's bottom for its slot to be the gap:
        // anything meaningful below it means sliding the block would move live
        // content, so leave it be.
        CGFloat trailing =
            block.bounds.size.height - CGRectGetMaxY(slot.frame);
        if (trailing >= -2.0 && trailing <= 24.0) {
            shift = block.bounds.size.height - CGRectGetMinY(slot.frame);
            if (shift < 0.0) shift = 0.0;
        }
    }

    CGAffineTransform wanted = CGAffineTransformMakeTranslation(0.0, shift);
    if (!CGAffineTransformEqualToTransform(block.transform, wanted)) {
        block.transform = wanted;
    }
}

static void FBPSetPieceHidden(UIView *view, BOOL hidden) {
    if (view.hidden != hidden) view.hidden = hidden;
    view.userInteractionEnabled = !hidden;
}

static void FBPRemember(NSHashTable<UIView *> *__strong *table, UIView *view) {
    if (!*table) *table = [NSHashTable weakObjectsHashTable];
    [*table addObject:view];
}

// ComponentKit puts the chrome back on every re-mount, so hiding on mount
// alone lasts a moment. The Reels display link calls this each frame: it
// touches the views already found, never the tree.
void FBPReelsOverlayReassert(void) {
    BOOL hideFollow = FBPEnabled(FBPKeyNoReelsFollow);
    for (UIView *pill in gFBPFollowPills.allObjects) {
        if (pill.window) FBPSetPieceHidden(pill, hideFollow);
    }

    BOOL hideSearch = FBPEnabled(FBPKeyNoReelsSearchBar);
    for (UIView *capsule in gFBPSearchCapsules.allObjects) {
        if (!capsule.window) continue;
        FBPSetPieceHidden(capsule, hideSearch);
        FBPCloseCapsuleGap(capsule, hideSearch);
    }
}

// The pill sits about twenty views below the cell — the overlay nests several
// passthrough layers — so the limit is only here to stop a cycle, not to stop
// the walk early. A shallower one silently finds nothing.
static BOOL FBPApplyReelsOverlayIn(UIView *view, NSInteger depth) {
    if (!view || depth > 40) return NO;

    Class border = FBPFollowBorderClass();
    if (border && [view isKindOfClass:border]) {
        FBPTraceFire("reels.overlay.followPillFound");
        UIView *pill = FBPFollowPill(view);
        FBPRemember(&gFBPFollowPills, pill);
        FBPSetPieceHidden(pill, FBPEnabled(FBPKeyNoReelsFollow));
        return YES;
    }

    if (FBPIsSearchCapsule(view)) {
        FBPTraceFire("reels.overlay.searchCapsuleFound");
        FBPRemember(&gFBPSearchCapsules, view);
        BOOL hide = FBPEnabled(FBPKeyNoReelsSearchBar);
        FBPSetPieceHidden(view, hide);
        FBPCloseCapsuleGap(view, hide);
        return YES;
    }

    BOOL found = NO;
    for (UIView *sub in view.subviews) {
        if (FBPApplyReelsOverlayIn(sub, depth + 1)) found = YES;
    }
    return found;
}

// Used to refuse the showing rather than undo it: hiding after the fact is
// what the eye reads as a blink.
static BOOL FBPPieceStaysHidden(UIView *view) {
    if ([gFBPFollowPills containsObject:view]) {
        return FBPEnabled(FBPKeyNoReelsFollow);
    }
    if ([gFBPSearchCapsules containsObject:view]) {
        return FBPEnabled(FBPKeyNoReelsSearchBar);
    }
    return NO;
}

// From the display link when the reel changes: a reel swiped in mounts its
// chrome after the container last laid out.
void FBPReelsOverlayApply(UIView *root) {
    if (!root) return;
    if (!FBPEnabled(FBPKeyNoReelsFollow) && !FBPEnabled(FBPKeyNoReelsSearchBar)) return;
    FBPApplyReelsOverlayIn(root, 0);
}

#pragma mark - Mount point

%group FBPReelsOverlay

%hook FBShortsCustomHitTestView

// Re-laid-out whenever a reel is mounted, in the same pass that re-shows the
// chrome. The cell one level up lays out before the mount and is never asked
// again.
- (void)layoutSubviews {
    %orig;

    if (!FBPEnabled(FBPKeyNoReelsFollow) && !FBPEnabled(FBPKeyNoReelsSearchBar))
        return;

    FBPTraceFire("reels.overlay.hitTestLayoutSubviews");
    UIView *container = (UIView *)self;
    if (FBPApplyReelsOverlayIn(container, 0)) return;

    // The capsule arrives a beat later, with its suggestion. Scheduled only
    // when the first pass found nothing, so a mounted reel costs one walk.
    dispatch_async(dispatch_get_main_queue(), ^{
        FBPTraceFire("reels.overlay.deferredWalk");
        FBPApplyReelsOverlayIn(container, 0);
    });
}

%end

// Both pieces are this control, and so is half the chrome in the app: the test
// is a pointer lookup in a table holding only what was already found.
%hook FDSTouchStateAnnouncingControl

- (void)setHidden:(BOOL)hidden {
    if (!hidden && FBPPieceStaysHidden((UIView *)self)) {
        FBPTraceFire("reels.overlay.showRefused");
        return;
    }
    %orig;
}

%end

%end // FBPReelsOverlay

#pragma mark - Init

void FBPInitReelsOverlayHooks(void) {
    Class container = objc_getClass("FBShortsCustomHitTestView");
    if (container && [container instancesRespondToSelector:@selector(layoutSubviews)]) {
        FBP_ONCE(gReelsOverlay) { %init(FBPReelsOverlay); }
    } else {
        FBPLogOnce(@"Reels overlay container not found — overlay hiding inactive");
    }
}
