// Removes the affiliate / product-link banner that Facebook pins to the bottom
// of the comment sheet (https://github.com/shajon-dev/Facebook-Plus/issues/3).
//
// The CTA sits in the comment stream's sticky footer, not in the composer and
// not in the comment list, so the feed / Marketplace ad hooks never see it: its
// classes carry no "Ad"/"Sponsored" token.
//
// FBCommentStreamRootComponentModel carries the footer as two read-only
// properties, stickyFooterController and stickyFooterStory. The root component
// spec reads them to decide whether to build the sticky footer container at
// all, and a post with no attached link leaves them nil, rendering with no
// footer bar and no reserved gap, so returning nil from both getters puts the
// sheet into a state Facebook's own code already produces. The composer is a
// separate composerConfiguration / isComposerHidden pair and stays untouched.
//
// Every class, selector and struct in this file was checked against the
// Objective-C metadata of FBSharedFramework, which is linked at launch, on more
// than one release. Nothing here is written against a version number: each group
// installs only once the runtime confirms what it hooks, so a rename costs that
// one surface rather than the comment sheet.

#import "FBPlus.h"
#import "FBPPrefs.h"
#import "FBPHeaders.h"
#import "FBPTrace.h"

#import <objc/runtime.h>

#pragma mark - Comment composer quick reaction emoji bar

// FBStaticEmojiBannerController mounts a 52pt emoji strip ("static-emoji-banner")
// above the comment input row. Hiding that view leaves a 52pt blank slot, because
// the composer sizes its container to 104.3pt while a bannerProvidingBlock is
// live; withholding the block instead collapses it to 52pt with no gap, keeping
// the hairline border, text box, media button and '+'.
//
// Three selectors on the class are worth nothing to us: -hideBannerDueToPrimaryBanner
// and -showBannerIfValidWithComposerState: are a bare `ret`, folded onto the
// shared empty-function address, and -shouldHideComposerViewTopBorder already
// tail-calls a stub returning NO, so hooking it to return NO changes nothing.

%group FBPCommentEmojiBanner

%hook FBStaticEmojiBannerController

- (void)commentComposerComponentDidMount {
    if (FBPEnabled(FBPKeyNoCommentEmojiBar)) {
        FBPTraceFire("comments.FBStaticEmojiBannerController.didMount.suppressed");
        return;
    }
    %orig;
}

- (id)_bannerProvidingBlock {
    if (FBPEnabled(FBPKeyNoCommentEmojiBar)) {
        return nil;
    }
    return %orig;
}

%end

%end // FBPCommentEmojiBanner

#pragma mark - Comment-stream sticky footer (affiliate / product banner)

%group FBPCommentProductBanner

%hook FBCommentStreamRootComponentModel

- (id)stickyFooterController {
    FBPTraceFire("comments.FBCommentStreamRootComponentModel.stickyFooterController");
    // nil is the "no footer for this post" value Facebook already sets for a post
    // with no attached link, so the sheet renders exactly as it does there.
    if (FBPEnabled(FBPKeyNoCommentProductBanner)) return nil;
    return %orig;
}

- (id)stickyFooterStory {
    FBPTraceFire("comments.FBCommentStreamRootComponentModel.stickyFooterStory");
    if (FBPEnabled(FBPKeyNoCommentProductBanner)) return nil;
    return %orig;
}

%end

%end // FBPCommentProductBanner

#pragma mark - Reels creator-storefront product tag

// The same affiliate CTA also appears as an in-video product card ON a Reel. The
// Swift class FBShortsCreatorStorefrontProductTagResolver answers whether a Reel
// carries one through its @objc gate +hasAnyPayloadWithFragment:; NO is the state
// the app already renders for every untagged Reel, so the card is never built.
// Bound to the resolved Swift runtime class in %init, on the same toggle as the
// comment banner, since to the user both are "the product/affiliate banner".
%group FBPReelsProductTag

%hook FBPShortsProductTagResolver

+ (BOOL)hasAnyPayloadWithFragment:(id)fragment {
    if (FBPEnabled(FBPKeyNoCommentProductBanner)) {
        FBPTraceFire("reels.CreatorStorefrontProductTag.hasAnyPayload.suppressed");
        return NO;
    }
    return %orig;
}

%end

%end // FBPReelsProductTag

#pragma mark - Reels affiliate link card (Issue #12)

// The card above the author's name: a product, and the shop it is sold on. The
// plugin that draws it asks these two whether the Reel has one, the creator's
// own link first and then a product Facebook picked. NO is every other Reel.
%group FBPReelsAffiliateCard

%hook FBShortsAffiliateLinkAttachmentEligibilityHelper

+ (BOOL)isAffiliateCTARenderingWithSocketFragment:(id)fragment
                                          toolbox:(id)toolbox
                                     playerOrigin:(id)origin {
    BOOL shown = %orig;
    if (!shown || !FBPEnabled(FBPKeyNoCommentProductBanner)) return shown;
    FBPTraceFire("reels.AffiliateLinkAttachment.creatorLink.suppressed");
    return NO;
}

+ (BOOL)isRecPillRenderingWithSocketFragment:(id)fragment
                                   awareness:(id)awareness
                                     toolbox:(id)toolbox {
    BOOL shown = %orig;
    if (!shown || !FBPEnabled(FBPKeyNoCommentProductBanner)) return shown;
    FBPTraceFire("reels.AffiliateLinkAttachment.recommended.suppressed");
    return NO;
}

%end

%end // FBPReelsAffiliateCard

// Pausing the Reel brings its own surfaces, asked for separately: disassembled,
// the gate below the "Shop now" one calls neither method above, so hiding the
// card while the Reel plays leaves both standing. The two ...Enabled ones read a
// mobile config and nothing about the Reel, so NO there is the state of every
// account Facebook has not given the feature to, which is most of them.
%group FBPReelsAffiliatePause

%hook FBShortsAffiliateLinkAttachmentEligibilityHelper

+ (BOOL)isShopNowOnPauseEligibleWithSocketFragment:(id)fragment
                                           toolbox:(id)toolbox
                                      playerOrigin:(id)origin {
    BOOL shown = %orig;
    if (!shown || !FBPEnabled(FBPKeyNoCommentProductBanner)) return shown;
    FBPTraceFire("reels.AffiliateLinkAttachment.shopNowOnPause.suppressed");
    return NO;
}

+ (BOOL)isShopNowOnPauseEnabledWithToolbox:(id)toolbox {
    BOOL shown = %orig;
    if (!shown || !FBPEnabled(FBPKeyNoCommentProductBanner)) return shown;
    FBPTraceFire("reels.AffiliateLinkAttachment.shopNowOnPause.disabled");
    return NO;
}

+ (BOOL)isProductTagOnPauseEnabledWithToolbox:(id)toolbox {
    BOOL shown = %orig;
    if (!shown || !FBPEnabled(FBPKeyNoCommentProductBanner)) return shown;
    FBPTraceFire("reels.AffiliateLinkAttachment.productTagOnPause.disabled");
    return NO;
}

%end

%end // FBPReelsAffiliatePause

#pragma mark - Reels "Shop this reel" card

// Not an affiliate link: Facebook matches products to what is in the video, on
// any Reel, and asks none of the gates above. Long-pressing the card offers to
// hide it, and both layouts of the Reel read that choice before building any
// form of it, so YES is a state Facebook already draws, with no gap left behind.
%group FBPReelsShopCard

%hook FBVideoFeedShoppableVideoCustomization

- (BOOL)shouldHideShoppableVideoCTA {
    BOOL hidden = %orig;
    if (hidden || !FBPEnabled(FBPKeyNoCommentProductBanner)) return hidden;
    FBPTraceFire("reels.ShoppableVideo.feedLayout.suppressed");
    return YES;
}

%end

%end // FBPReelsShopCard

%group FBPReelsShopCardOverlay

%hook FBShortsOverlayLegacyMetadataPropsValues

- (BOOL)shouldHideShoppableCTAForLongPressFeedback {
    BOOL hidden = %orig;
    if (hidden || !FBPEnabled(FBPKeyNoCommentProductBanner)) return hidden;
    FBPTraceFire("reels.ShoppableVideo.overlay.suppressed");
    return YES;
}

%end

%end // FBPReelsShopCardOverlay

#pragma mark - Page video post affiliate / product banner (Issue #13)

// Video posts on Pages marked "Commission eligible" show a product banner under
// the video, which opens an affiliate tracking link
// (https://github.com/shajon-dev/Facebook-Plus/issues/13). Two levels:
// 1. View: an FDSTouchStateComponentView labelled
//    "fig-card-content-landscape-attachment" with a video sibling is hidden and
//    tagged, and later setHidden:NO calls are dropped while it carries the tag,
//    so ComponentKit cannot un-hide it after mounting.
// 2. Layout: FDSTouchStateComponent gets an override of
//    -computeLayoutThatFits:restrictedToSize:relativeToParentSize:, whose arm64
//    trampoline preserves x8, calls the CKCompositeComponent IMP, and zeroes
//    size.height for a Bloks subtree with no video/media/photo/image/player in
//    it, collapsing the 56pt gap.

#define FBP_BANNER_LABEL "fig-card-content-landscape-attachment"
#define FBP_BANNER_TAG_MAGIC ((NSInteger)0x424B4E52L)

static BOOL FBPHasClass(id view, const char *name, int depth) {
    if (!view || depth > 16) return NO;
    if (strcmp(object_getClassName(view), name) == 0) return YES;
    if ([view respondsToSelector:@selector(subviews)]) {
        for (id sub in [view subviews]) {
            if (FBPHasClass(sub, name, depth + 1)) return YES;
        }
    }
    return NO;
}

static BOOL FBPIsVideoFooter(UIView *view) {
    UIView *sup = view.superview;
    if (!sup) return NO;
    for (UIView *sv in sup.subviews) {
        if (sv == view) continue;
        if (FBPHasClass(sv, "FBVideoPlaybackContainerView", 0) ||
            FBPHasClass(sv, "FBVideoPlayerComponentStatefulView", 0)) {
            return YES;
        }
    }
    return NO;
}

static void FBPProcessVideoBannerView(UIView *view) {
    if (!FBPEnabled(FBPKeyNoCommentProductBanner)) return;
    if (strcmp(object_getClassName(view), "FDSTouchStateComponentView") != 0) return;

    NSString *al = view.accessibilityLabel;
    NSString *ai = view.accessibilityIdentifier;
    BOOL isTarget = (al && [al isEqualToString:@FBP_BANNER_LABEL]) ||
                    (ai && [ai isEqualToString:@FBP_BANNER_LABEL]);
    BOOL want = isTarget && FBPIsVideoFooter(view);
    NSInteger tag = view.tag;

    if (want) {
        if (!view.isHidden) {
            view.hidden = YES;
            FBPTraceFire("comments.videoProductBanner.view.suppressed");
        }
        if (tag != FBP_BANNER_TAG_MAGIC) {
            view.tag = FBP_BANNER_TAG_MAGIC;
        }
    } else if (tag == FBP_BANNER_TAG_MAGIC) {
        view.tag = 0;
        view.hidden = NO;
    }
}

%group FBPVideoProductBanner

%hook FDSTouchStateComponentView

- (void)didMoveToWindow {
    %orig;
    FBPProcessVideoBannerView(self);
}

- (void)didMoveToSuperview {
    %orig;
    FBPProcessVideoBannerView(self);
}

- (void)layoutSubviews {
    %orig;
    FBPProcessVideoBannerView(self);
}

- (void)setHidden:(BOOL)hidden {
    if (!hidden && [(UIView *)self tag] == FBP_BANNER_TAG_MAGIC && FBPEnabled(FBPKeyNoCommentProductBanner)) {
        return;
    }
    %orig(hidden);
}

%end

%end // FBPVideoProductBanner

static int gFBPWalkFlags = 0;

static BOOL FBPContainsCaseInsensitive(const char *s, const char *pat) {
    if (!s || !pat) return NO;
    for (; *s; s++) {
        const char *a = s, *b = pat;
        while (*a && *b && ((*a | 32) == (*b | 32))) { a++; b++; }
        if (!*b) return YES;
    }
    return NO;
}

static void FBPClassify(const char *cn) {
    if (!cn) return;
    if (FBPContainsCaseInsensitive(cn, "bloks")) gFBPWalkFlags |= 1;
    if (FBPContainsCaseInsensitive(cn, "video") ||
        FBPContainsCaseInsensitive(cn, "media") ||
        FBPContainsCaseInsensitive(cn, "photo") ||
        FBPContainsCaseInsensitive(cn, "image") ||
        FBPContainsCaseInsensitive(cn, "player")) {
        gFBPWalkFlags |= 2;
    }
}

static void FBPWalkComponents(id c, int depth) {
    if (!c || depth > 9) return;
    FBPClassify(object_getClassName(c));
    SEL selCount = @selector(numberOfChildren);
    SEL selChild = @selector(childAtIndex:);
    if (![c respondsToSelector:selCount] || ![c respondsToSelector:selChild]) return;

    typedef unsigned long (*FBPCountFn)(id, SEL);
    typedef id (*FBPChildFn)(id, SEL, unsigned long);

    FBPCountFn countFn = (FBPCountFn)[c methodForSelector:selCount];
    unsigned long n = countFn ? countFn(c, selCount) : 0;
    if (n > 8) n = 8;
    FBPChildFn childFn = (FBPChildFn)[c methodForSelector:selChild];
    if (childFn) {
        for (unsigned long i = 0; i < n; i++) {
            FBPWalkComponents(childFn(c, selChild, i), depth + 1);
        }
    }
}

static inline BOOL FBPPlausiblePtr(void *p) {
    uintptr_t u = (uintptr_t)p;
    return u > 0x100000000ULL && u < 0x800000000000ULL && !(u & 7);
}

static void FBPWalkLayout(char *l, int depth) {
    if (!l || depth > 10) return;
    void *compPtr = *(void **)l;
    if (FBPPlausiblePtr(compPtr)) {
        id comp = (__bridge id)compPtr;
        FBPClassify(object_getClassName(comp));
    }
    void *vec = *(void **)(l + 24);
    if (!FBPPlausiblePtr(vec)) return;
    char *b = *(char **)vec;
    char *e = *(char **)((char *)vec + 8);
    if (!FBPPlausiblePtr(b) || !FBPPlausiblePtr(e) || e < b) return;
    uintptr_t bytes = (uintptr_t)(e - b);
    if (bytes % 64 || bytes / 64 > 64) return;
    for (uintptr_t i = 0; i < bytes / 64; i++) {
        FBPWalkLayout(b + i * 64 + 16, depth + 1);
    }
}

#if defined(__arm64__) || defined(__aarch64__)
void *gFBPSuperLayoutIMP __attribute__((used)) = NULL;

// extern "C" is load-bearing: logos compiles every .xm as Objective-C++, and
// the assembly below calls plain `_FBPFdsDecide`. A file-scope variable keeps
// its unmangled symbol, so gFBPSuperLayoutIMP needs none.
extern "C" __attribute__((used)) int FBPFdsDecide(id self, char *sret) {
    if (!FBPEnabled(FBPKeyNoCommentProductBanner)) return 0;
    int f;
    gFBPWalkFlags = 0; FBPWalkComponents(self, 0); f = gFBPWalkFlags;
    gFBPWalkFlags = 0; FBPWalkLayout(sret, 0);     f |= gFBPWalkFlags;
    int shouldCollapse = (f & 1) && !(f & 2);
    if (shouldCollapse) {
        FBPTraceFire("comments.videoProductBanner.layout.collapsed");
    }
    return shouldCollapse;
}

// x8 holds the caller's struct-return buffer and x0 the component, and the
// superclass call clobbers both, so each is parked in a callee-saved register
// first; x1 to x3 and v0 to v1 carry the size arguments through untouched.
__asm__(
    ".text\n.align 2\n.globl _FBPLayoutTrampoline\n_FBPLayoutTrampoline:\n"
    "stp x29,x30,[sp,#-32]!\n"
    "stp x19,x20,[sp,#16]\n"
    "mov x29,sp\n"
    "mov x19,x8\n"
    "mov x20,x0\n"
    "adrp x9,_gFBPSuperLayoutIMP@PAGE\n"
    "ldr x9,[x9,_gFBPSuperLayoutIMP@PAGEOFF]\n"
    "blr x9\n"
    "mov x0,x20\n"
    "mov x1,x19\n"
    "bl _FBPFdsDecide\n"
    "cbz w0,1f\n"
    "str xzr,[x19,#16]\n"
    "1:\n"
    "ldp x19,x20,[sp,#16]\n"
    "ldp x29,x30,[sp],#32\n"
    "ret\n"
);
// Same reason: the assembly defines `_FBPLayoutTrampoline`, unmangled.
extern "C" void FBPLayoutTrampoline(void);
#endif

#pragma mark - All comments by default

/// The sort the picker lists as "All comments", beside RANKED_FILTERED_INTENT_V1
/// ("Most relevant") and REVERSE_CHRONOLOGICAL_UNFILTERED_INTENT_V1 ("Newest").
static NSString *const kFBPAllCommentsIntent = @"CHRONOLOGICAL_UNFILTERED_INTENT_V1";

/// The sort a stream opens on is read off this emitter, which the toolbox holds
/// and which is built once for the process, not once per stream: read on a
/// device, the same instance served two posts and each toolbox held it. So an
/// -init hook reaches it only when it is built after the hook is installed,
/// which it is not. Its accessors are objc_direct, absent from the method table
/// and unswizzlable, so the ivar is the only way in.
static NSString *const kFBPOrderingEmitterIvar = @"_selectedRenderingIntent";

static id fbpCommentOrderingEmitter(id toolbox) {
    Ivar slot = toolbox ? class_getInstanceVariable([toolbox class],
                                                    "_selectedOrderingEmitter")
                        : NULL;
    return slot ? object_getIvar(toolbox, slot) : nil;
}

static void fbpCommentSetOrdering(id emitter, NSString *intent) {
    Ivar slot = emitter ? class_getInstanceVariable([emitter class],
                                                    kFBPOrderingEmitterIvar.UTF8String)
                        : NULL;
    if (slot) object_setIvar(emitter, slot, intent);
}

/// _FBCommentsQueryOptions opens with two BOOLs and then selectedRenderingIntent,
/// so this prefix fixes that field's offset however many fields Facebook appends
/// behind it. The struct is never spelled out: it runs well over 16 bytes, so
/// AAPCS64 hands the initialiser a pointer to the caller's own copy, and filling
/// the field in place is what the caller would otherwise have done. Spelling it
/// out to hook the getter that returns it by value is the thing that cannot be
/// version-proof: one field short and the getter overruns its caller's buffer.
static const char *const kFBPQueryOptionsHead = "{_FBCommentsQueryOptions=BB@";
static const ptrdiff_t kFBPSelectedIntentOffset = 8;

%group FBPCommentOrdering

%hook FBCommentDataFetchUpdatingController

- (id)initWithFeedback:(id)feedback
    refreshTriggerAnnouncer:(id)announcer
                    toolbox:(id)toolbox
           focusedCommentID:(id)focusedCommentID
       focusedReplyAncestry:(id)focusedReplyAncestry
               queryOptions:(void *)queryOptions {
    // The sort the reader last picked by hand is deliberately not consulted:
    // the emitter outlives the stream, so a pick on one post would switch this
    // off for every post opened after it. A pick made in the stream below still
    // stands, through the sheet's own setter, which runs later and announces.
    if (FBPEnabled(FBPKeyAllComments)) {
        // Written before %orig because %orig is what reads it: it takes the
        // sort off the emitter, keeps it, and skips the fetch where it is empty.
        fbpCommentSetOrdering(fbpCommentOrderingEmitter(toolbox), kFBPAllCommentsIntent);
        if (queryOptions) {
            void **intent = (void **)((char *)queryOptions + kFBPSelectedIntentOffset);
            // __bridge, not a transfer: the constant string outlives every
            // stream. A sort already here is overwritten rather than released,
            // which costs one string where Facebook sent one of the two that
            // are not constants.
            *intent = (__bridge void *)kFBPAllCommentsIntent;
        }
        FBPTraceFire("comments.queryOptions.allComments");
    }
    return %orig;
}

%end

%end

#pragma mark - Init

void FBPInitCommentHooks(void) {
    // FBSharedFramework is linked at launch, so this normally latches on the
    // first pass; the installer is still re-run from the dyld image-load
    // callback (see FBPEntry.xm) and FBP_ONCE keeps it to a single install.
    Class model = objc_getClass("FBCommentStreamRootComponentModel");
    if (model &&
        [model instancesRespondToSelector:@selector(stickyFooterController)] &&
        [model instancesRespondToSelector:@selector(stickyFooterStory)]) {
        FBP_ONCE(gCommentProductBanner) { %init(FBPCommentProductBanner); }
    } else {
        FBPLogOnce(@"FBCommentStreamRootComponentModel sticky-footer getters not found — comment product banner not hidden");
    }

    // The same affiliate card ON a Reel is a separate, Swift-backed surface.
    Class resolver =
        objc_getClass("_TtC43FBShortsCreatorStorefrontProductTagResolver43FBShortsCreatorStorefrontProductTagResolver")
        ?: objc_getClass("FBShortsCreatorStorefrontProductTagResolver");
    if (resolver && [resolver respondsToSelector:@selector(hasAnyPayloadWithFragment:)]) {
        FBP_ONCE(gReelsProductTag) { %init(FBPReelsProductTag, FBPShortsProductTagResolver = resolver); }
        FBPLogOnce(@"reels: creator-storefront product-tag gate installed");
    } else {
        FBPLogOnce(@"reels: FBShortsCreatorStorefrontProductTagResolver not found");
    }

    Class affiliate = objc_getClass("FBShortsAffiliateLinkAttachmentEligibilityHelper");
    if ([affiliate respondsToSelector:@selector(isAffiliateCTARenderingWithSocketFragment:toolbox:playerOrigin:)] &&
        [affiliate respondsToSelector:@selector(isRecPillRenderingWithSocketFragment:awareness:toolbox:)]) {
        FBP_ONCE(gReelsAffiliateCard) { %init(FBPReelsAffiliateCard); }
        FBPLogOnce(@"reels: affiliate link card gate installed");
    } else {
        FBPLogOnce(@"reels: FBShortsAffiliateLinkAttachmentEligibilityHelper not found — affiliate card not hidden");
    }

    // Gated apart from the card above, so a renamed selector here cannot take
    // that fix down with it.
    if ([affiliate respondsToSelector:@selector(isShopNowOnPauseEligibleWithSocketFragment:toolbox:playerOrigin:)] &&
        [affiliate respondsToSelector:@selector(isShopNowOnPauseEnabledWithToolbox:)] &&
        [affiliate respondsToSelector:@selector(isProductTagOnPauseEnabledWithToolbox:)]) {
        FBP_ONCE(gReelsAffiliatePause) { %init(FBPReelsAffiliatePause); }
        FBPLogOnce(@"reels: affiliate pause card gate installed");
    } else {
        FBPLogOnce(@"reels: affiliate pause selectors not found — pause card not hidden");
    }

    // One gate per layout, so a rename in one leaves the other covered.
    Class shopFeed = objc_getClass("FBVideoFeedShoppableVideoCustomization");
    if ([shopFeed instancesRespondToSelector:@selector(shouldHideShoppableVideoCTA)]) {
        FBP_ONCE(gReelsShopCard) { %init(FBPReelsShopCard); }
        FBPLogOnce(@"reels: shop card gate installed (feed layout)");
    } else {
        FBPLogOnce(@"reels: shouldHideShoppableVideoCTA not found — shop card not hidden (feed layout)");
    }

    Class shopOverlay = objc_getClass("FBShortsOverlayLegacyMetadataPropsValues");
    if ([shopOverlay instancesRespondToSelector:@selector(shouldHideShoppableCTAForLongPressFeedback)]) {
        FBP_ONCE(gReelsShopCardOverlay) { %init(FBPReelsShopCardOverlay); }
        FBPLogOnce(@"reels: shop card gate installed (overlay)");
    } else {
        FBPLogOnce(@"reels: shouldHideShoppableCTAForLongPressFeedback not found — shop card not hidden (overlay)");
    }

    // Video post affiliate/product banner layout collapse (Issue #13).
#if defined(__arm64__) || defined(__aarch64__)
    static BOOL gVideoProductLayoutInstalled = NO;
    if (!gVideoProductLayoutInstalled) {
        Class comp = objc_getClass("FDSTouchStateComponent");
        if (comp) {
            Class sup = class_getSuperclass(comp);
            SEL ls = @selector(computeLayoutThatFits:restrictedToSize:relativeToParentSize:);
            Method sm = sup ? class_getInstanceMethod(sup, ls) : NULL;
            if (sm) {
                gFBPSuperLayoutIMP = (void *)method_getImplementation(sm);
                if (class_addMethod(comp, ls, (IMP)FBPLayoutTrampoline, method_getTypeEncoding(sm))) {
                    gVideoProductLayoutInstalled = YES;
                    FBPLogOnce(@"comments: FDSTouchStateComponent layout collapse installed");
                }
            }
        }
    }
#endif

    // Video post affiliate/product banner view hiding (Issue #13).
    Class touchView = objc_getClass("FDSTouchStateComponentView");
    if (touchView) {
        FBP_ONCE(gVideoProductBanner) {
            %init(FBPVideoProductBanner, FDSTouchStateComponentView = touchView);
            FBPLogOnce(@"comments: FDSTouchStateComponentView banner killer installed");
        }
    }

    // Opening a post's comments on All comments rather than Most relevant.
    Class fetcher = objc_getClass("FBCommentDataFetchUpdatingController");
    Method starter = fetcher ? class_getInstanceMethod(fetcher, @selector(initWithFeedback:refreshTriggerAnnouncer:toolbox:focusedCommentID:focusedReplyAncestry:queryOptions:)) : NULL;
    const char *shape = starter ? method_getTypeEncoding(starter) : NULL;
    Class emitter = objc_getClass("FBCommentSelectedOrderingEmitter");
    BOOL emitterKnown = emitter && class_getInstanceVariable(emitter, "_selectedRenderingIntent");
    // The encoding is the check: no two leading BOOLs and an object behind them,
    // no install, so the offset below is never written on a struct that moved it.
    if (shape && strstr(shape, kFBPQueryOptionsHead) && emitterKnown) {
        FBP_ONCE(gCommentOrdering) {
            %init(FBPCommentOrdering);
            FBPLogOnce(@"comments: all-comments default installed");
        }
    } else {
        FBPLogOnce(@"comments: comment query options changed shape — comments open on Facebook's own sort");
    }

    // Comment composer quick-reaction emoji bar suppression.
    Class emojiCtrl = objc_getClass("FBStaticEmojiBannerController");
    if (emojiCtrl &&
        [emojiCtrl instancesRespondToSelector:@selector(_bannerProvidingBlock)] &&
        [emojiCtrl instancesRespondToSelector:@selector(commentComposerComponentDidMount)]) {
        FBP_ONCE(gCommentEmojiBanner) {
            %init(FBPCommentEmojiBanner);
            FBPLogOnce(@"comments: FBStaticEmojiBannerController quick-emoji blocker installed");
        }
    } else {
        FBPLogOnce(@"comments: FBStaticEmojiBannerController not found — quick emoji bar not hidden");
    }
}
