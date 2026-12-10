// See FBPReelsPiP.h.

#import "FBPReelsPiP.h"

#import <UIKit/UIKit.h>
#import <AVKit/AVKit.h>
#import <objc/message.h>
#import <objc/runtime.h>

#import "FBPlus.h"
#import "FBPPrefs.h"

#define FBPPiPDiag(fmt, ...) FBPLog(@"[pip] " fmt, ##__VA_ARGS__)

static BOOL FBPPiPWanted(void) {
    return [FBPPrefs.shared boolForKey:FBPKeyReelsPiPEnabled];
}

// Swift classes, so the name carries its module.
static NSString *const kFBPPiPUddConfig = @"_TtC11FBUddConfig11FBUddConfig";
static NSString *const kFBPPiPEligibility =
    @"_TtC23FBVideoPictureInPicture29FBPictureInPictureEligibility";
static NSString *const kFBPPiPManagerClass =
    @"_TtC23FBVideoPictureInPicture30FBVideoPictureInPictureManager";

static id FBPPiPManager(void) {
    Class cls = NSClassFromString(kFBPPiPManagerClass);
    if (!cls || ![cls respondsToSelector:@selector(shared)]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(cls, @selector(shared));
}

static BOOL FBPPiPAsk(id obj, SEL sel) {
    if (!obj || ![obj respondsToSelector:sel]) return NO;
    return ((BOOL (*)(id, SEL))objc_msgSend)(obj, sel);
}

#pragma mark - Opening Facebook's own gates

// Facebook's picture-in-picture works; it is held shut by a row of gatekeepers
// that each answer a constant, so each can answer ours instead. Nothing is
// installed while the toggle is off, so the app behaves as shipped.
/// Is this implementation one of the runtime's forwarding trampolines?
///
/// A dynamically resolved flag carries _objc_msgForward, which only works when
/// the runtime enters it as part of a message send; captured and called
/// directly it faults. Such a method is left alone: a flag we cannot read is
/// not a flag we should be writing.
static BOOL FBPPiPIsForwarding(IMP imp) {
    if (!imp) return YES;
    return imp == _objc_msgForward
#if !defined(__arm64__)
        || imp == (IMP)_objc_msgForward_stret
#endif
        ;
}

static void FBPPiPForceBool(Class cls, const char *name, BOOL value, BOOL classMethod) {
    if (!cls) return;
    Class target = classMethod ? object_getClass(cls) : cls;
    SEL sel = sel_getUid(name);
    Method method = class_getInstanceMethod(target, sel);
    if (!method) return;

    // Only where the method really answers a BOOL. These are reached by name,
    // and a name that looks like a flag is not a promise: where one answers an
    // object, a BOOL hands the caller an integer where a pointer belongs, and
    // the next retain of it traps. c is BOOL's encoding, B is C99 _Bool.
    char *returnType = method_copyReturnType(method);
    BOOL answersBool = returnType && (returnType[0] == 'c' || returnType[0] == 'B');
    free(returnType);
    if (!answersBool) {
        FBPLogOnce(@"pip: %s does not answer a BOOL on this build — left alone", name);
        return;
    }

    IMP original = method_getImplementation(method);
    if (FBPPiPIsForwarding(original)) {
        FBPLogOnce(@"pip: %s is resolved dynamically — left alone", name);
        return;
    }

    // Never variadic: on arm64 a variadic block does not take its arguments
    // where a method's caller leaves them, and self lands in the wrong place.
    // These selectors take none anyway.
    //
    // It answers and never calls through. FBUddConfig is Swift, as its mangled
    // name says, and calling a captured Swift implementation as a plain C
    // function faults inside the original. So the gates go in only while PIP is
    // wanted (see FBPPiPOpenGates); turning PIP off leaves them answering until
    // the next launch, which is the cost of not calling into Swift.
    IMP replacement = imp_implementationWithBlock(^BOOL(__unused id blockSelf) {
        return value;
    });
    method_setImplementation(method, replacement);
}

// pipSetupDwellMs is how long Facebook waits before setting PIP up; nil is no wait.
static void FBPPiPForceNil(Class cls, const char *name) {
    if (!cls) return;
    SEL sel = sel_getUid(name);
    Method method = class_getInstanceMethod(cls, sel);
    if (!method) return;

    // The same check the other way round: nil is only safe where an object was.
    char *returnType = method_copyReturnType(method);
    BOOL answersObject = returnType && (returnType[0] == '@');
    free(returnType);
    if (!answersObject) {
        FBPLogOnce(@"pip: %s does not answer an object on this build — left alone", name);
        return;
    }

    IMP original = method_getImplementation(method);
    if (FBPPiPIsForwarding(original)) {
        FBPLogOnce(@"pip: %s is resolved dynamically — left alone", name);
        return;
    }

    // Answers nil, never variadic, never calls through: see FBPPiPForceBool.
    IMP replacement = imp_implementationWithBlock(^id(__unused id blockSelf) {
        return nil;
    });
    method_setImplementation(method, replacement);
}

// Facebook turns its own PIP back off whenever something other than a person
// asks — which is what kept undoing the enable. A disable nobody chose is not a
// decision, so let it through as an enable instead.
static void FBPPiPHoldEnableOpen(Class cls) {
    SEL sel = @selector(enablePictureInPicture:isUserInitiated:);
    Method method = class_getInstanceMethod(cls, sel);
    if (!method) return;

    IMP original = method_getImplementation(method);
    if (FBPPiPIsForwarding(original)) {
        FBPLogOnce(@"pip: enablePictureInPicture: is resolved dynamically — left alone");
        return;
    }

    // This one must call through: it is what turns PIP on. The manager is
    // Swift as well, so the original is parked under a selector of its own and
    // sent, rather than captured and called: objc_msgSend is the one entry an
    // @objc thunk or a forwarding trampoline can assume. Parking also makes a
    // second install harmless, since class_addMethod refuses a repeat.
    SEL origSel = sel_getUid("fbp_orig_enablePictureInPicture:isUserInitiated:");
    if (!class_addMethod(cls, origSel, original, method_getTypeEncoding(method))) {
        FBPLogOnce(@"pip: enablePictureInPicture: original cannot be parked — left alone");
        return;
    }

    IMP replacement = imp_implementationWithBlock(^(id self, BOOL enable, BOOL userInitiated) {
        if (!enable && !userInitiated && FBPPiPWanted()) enable = YES;
        ((void (*)(id, SEL, BOOL, BOOL))objc_msgSend)(self, origSel, enable, userInitiated);
    });
    method_setImplementation(method, replacement);
}

// Retried until the lazily loaded video framework is there, then latched.
static void FBPPiPOpenGates(void) {
    static BOOL installed = NO;
    if (installed) return;

    // Only while PIP is wanted: the forced flags never call through, so
    // installing them with the feature off would hold Facebook to values
    // nobody asked for. This is retried, so turning PIP on still reaches it.
    if (!FBPPiPWanted()) return;

    Class udd = NSClassFromString(kFBPPiPUddConfig);
    Class manager = NSClassFromString(kFBPPiPManagerClass);
    if (!udd || !manager) return;

    // Rollout flags, all off in the shipped build. Among them is the fix for
    // the stuck placeholder: the floating window that comes up on its spinner
    // and stays there.
    FBPPiPForceBool(udd, "enablePictureInPicture", YES, NO);
    FBPPiPForceBool(udd, "pictureInPictureDefaultOff", NO, NO);
    FBPPiPForceBool(udd, "enableLongPressPipOption", YES, NO);
    FBPPiPForceBool(udd, "enablePiPSkipControls", YES, NO);
    FBPPiPForceBool(udd, "enablePipRestoreUserInterfaceDelegate", YES, NO);
    FBPPiPForceBool(udd, "enablePipAutoStartReArm", YES, NO);
    FBPPiPForceBool(udd, "enablePipBackgroundRecoveryLifecycleSafety", YES, NO);
    FBPPiPForceBool(udd, "enablePipStuckPlaceholderFix", YES, NO);
    FBPPiPForceBool(udd, "enablePipIndicatorLayerSweep", YES, NO);
    FBPPiPForceBool(udd, "enablePipInertWhenDisabled", NO, NO);
    FBPPiPForceBool(udd, "inAppPipSettingDecouplingKillswitch", YES, NO);
    FBPPiPForceBool(udd, "blockPipDuringAdBreak", NO, NO);
    FBPPiPForceNil(udd, "pipSetupDwellMs");

    // Whether this video is allowed PIP at all, and whether the setting shows.
    Class eligibility = NSClassFromString(kFBPPiPEligibility);
    FBPPiPForceBool(eligibility, "isEligible:", YES, YES);
    FBPPiPForceBool(eligibility, "isSettingVisible:", YES, YES);

    // The per-session check and the enabled flag itself. Answering these is
    // what makes the enable hold instead of drifting back off a moment later.
    FBPPiPForceBool(manager, "isPictureInPictureOnForSession:", YES, YES);
    FBPPiPForceBool(manager, "pictureInPictureEnabled", YES, NO);
    FBPPiPHoldEnableOpen(manager);

    // Reels renders through a layer that cannot feed PIP unless this is on.
    FBPPiPForceBool(NSClassFromString(@"FBVideoStatefulViewComponentContext"),
                    "enableAVSampleBufferDisplayLayer", YES, NO);

    // The Reels tab's own entry gates and renderer flags.
    Class surface = NSClassFromString(@"FNFExperimentSurfaceHelper");
    FBPPiPForceBool(surface, "enablePiPRenderingFixForLoggingProvider:adminMc:", YES, YES);
    FBPPiPForceBool(surface, "enableRecoveryFlushForLoggingProvider:adminMc:", YES, YES);
    FBPPiPForceBool(surface, "enableProactiveRecoveryFlushForLoggingProvider:adminMc:", YES, YES);
    FBPPiPForceBool(surface,
                    "enableReelsInboxPictureInPictureRendererForLoggingProvider:adminMc:entryModeProvider:",
                    YES, YES);
    FBPPiPForceBool(surface, "hasEnabledReelsInboxPictureInPictureEntryGateWithAdminMc:", YES, YES);
    FBPPiPForceBool(surface,
                    "enableReelsInboxPictureInPictureRendererForReelsTabWithAdminMc:entryModeProvider:",
                    YES, YES);

    installed = YES;
    FBPPiPDiag("gates opened (udd + eligibility + session + reels tab)");
}

@implementation FBPReelsPiP

+ (void)applyPreference {
    FBPPiPOpenGates();

    id manager = FBPPiPManager();
    if (!manager) return;

    // Arm it once the gates are open. Facebook marks the playing reel as its
    // own candidate from here on, so nothing else has to go looking for one.
    // Once a second is plenty: this runs from the Reels display link, and with
    // the gates open the flag no longer drifts.
    static NSTimeInterval lastArm = 0;
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (now - lastArm < 1.0) return;
    lastArm = now;

    SEL enable = @selector(enablePictureInPicture:isUserInitiated:);
    if ([manager respondsToSelector:enable]) {
        ((void (*)(id, SEL, BOOL, BOOL))objc_msgSend)(manager, enable, FBPPiPWanted(), YES);
    }
}

+ (BOOL)isActive {
    id manager = FBPPiPManager();
    if (!manager) return NO;
    return FBPPiPAsk(manager, @selector(isPictureInPictureActive)) ||
           FBPPiPAsk(manager, @selector(isPictureInPictureArmedOrCommitting)) ||
           FBPPiPAsk(manager, @selector(isPictureInPictureCommitting));
}

+ (BOOL)start {
    [self applyPreference];

    id manager = FBPPiPManager();
    if (!manager) { FBPPiPDiag("start: manager missing"); return NO; }

    if (![AVPictureInPictureController isPictureInPictureSupported] ||
        !FBPPiPAsk(manager, @selector(pictureInPictureSupported))) {
        FBPPiPDiag("start: unsupported");
        return NO;
    }

    if (FBPPiPAsk(manager, @selector(isPictureInPictureActive))) return YES;

    BOOL armed = FBPPiPAsk(manager, @selector(isPictureInPictureArmedOrCommitting)) ||
                 FBPPiPAsk(manager, @selector(isPictureInPictureCommitting));
    BOOL hasPlayer = NO;
    if ([manager respondsToSelector:@selector(videoPlayer)]) {
        hasPlayer = ((id (*)(id, SEL))objc_msgSend)(manager, @selector(videoPlayer)) != nil;
    }
    BOOL enabled = FBPPiPAsk(manager, @selector(pictureInPictureEnabled));
    FBPPiPDiag("start: enabled=%d armed=%d hasPlayer=%d", enabled, armed, hasPlayer);

    // Facebook's own gate: it needs a candidate of its own, or to be arming one.
    if (!enabled || !(hasPlayer || armed)) return NO;

    SEL inApp = @selector(startInAppPictureInPicture);
    SEL force = @selector(forceStartPictureInPicture);

    if ([manager respondsToSelector:inApp]) {
        ((void (*)(id, SEL))objc_msgSend)(manager, inApp);

        // It settles a moment later. If it has not taken by then, force it: the
        // in-app start declines quietly when its own checks are unhappy.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.30 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            id live = FBPPiPManager();
            if (!live) return;
            if (FBPPiPAsk(live, @selector(isPictureInPictureActive)) ||
                FBPPiPAsk(live, @selector(isPictureInPictureArmedOrCommitting))) {
                FBPPiPDiag("start: took on its own");
                return;
            }
            if ([live respondsToSelector:force]) {
                FBPPiPDiag("start: forcing");
                ((void (*)(id, SEL))objc_msgSend)(live, force);
            }
        });
        return YES;
    }

    if ([manager respondsToSelector:force]) {
        ((void (*)(id, SEL))objc_msgSend)(manager, force);
        return YES;
    }
    return NO;
}

@end
