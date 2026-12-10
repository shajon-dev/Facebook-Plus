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

// Facebook's picture-in-picture is complete and working; it is held shut by a
// row of gatekeepers — rollout flags on FBUddConfig, an eligibility class, a
// per-session check, and the Reels tab's own entry gate. Each is a method that
// answers a constant, so each can answer ours instead. Opening them is the
// whole fix: Facebook then marks the playing reel as its own PIP candidate and
// starts it, with no player of ours involved anywhere.
//
// Every hook falls through to the original while the toggle is off, so the app
// behaves exactly as shipped for anyone who has not asked for this.
/// Is this implementation one of the runtime's forwarding trampolines?
///
/// A flag that Facebook resolves dynamically has no real implementation: its
/// Method carries _objc_msgForward, which only works when the runtime enters
/// it as part of a message send. Captured and called directly, as a swizzle's
/// "original" is, it faults inside objc_lookUpImpOrForward — which is what the
/// device reported, from the instruction after our call.
///
/// So a method like that is left alone entirely. Forcing its value would mean
/// never being able to answer the real one, and a flag we cannot read is not a
/// flag we should be writing.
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

    // Only where the method really answers a BOOL.
    //
    // These are read off a config object by name, and a name that looks like a
    // flag is not a promise. Where one of them answers an object instead,
    // replacing it with a BOOL hands the caller a small integer where a
    // pointer belongs — and the next retain of it trapped the app on a
    // background job queue, inside swift_unknownObjectRetain. A char is BOOL's
    // encoding; B is C99 _Bool; both are safe to answer.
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

    // No varargs. A block reached through imp_implementationWithBlock is
    // called with the method's own argument list, and on arm64 a variadic
    // block does not take its arguments the same way a non-variadic one does:
    // self lands in the wrong place and the value handed back is whatever was
    // left there. The device said so twice, in swift_unknownObjectRetain on a
    // job queue and in objc_lookUpImpOrForward during a ComponentKit mount.
    //
    // These selectors take no arguments, so self is the whole list.
    // Answers the forced value and never calls through.
    //
    // FBUddConfig is a Swift class — its name is mangled, _TtC11FBUddConfig…
    // — and these flags are Swift properties. Capturing such a method's
    // implementation and calling it as a plain C function is not something
    // Swift's calling convention promises will work, and on the device it did
    // not: the fault was inside the original, at the instruction after our
    // call, once in swift_unknownObjectRetain and once in
    // objc_lookUpImpOrForward.
    //
    // It went unseen for as long as PIP was on, because then the forced value
    // is answered and the original is never reached. A settings reset put the
    // preference back to its default, the call-through began to run, and the
    // app died on launch.
    //
    // So the gates are installed only while PIP is wanted — see
    // FBPPiPOpenGates — and once installed they simply answer. Turning PIP off
    // leaves them answering until the next launch, which is the honest cost of
    // not calling into Swift.
    IMP replacement = imp_implementationWithBlock(^BOOL(__unused id blockSelf) {
        return value;
    });
    method_setImplementation(method, replacement);
}

// pipSetupDwellMs answers an object, and Facebook waits that long before it
// sets PIP up. Nil means no wait.
static void FBPPiPForceNil(Class cls, const char *name) {
    if (!cls) return;
    SEL sel = sel_getUid(name);
    Method method = class_getInstanceMethod(cls, sel);
    if (!method) return;

    // The same check the other way round: answering nil is only safe where an
    // object was expected.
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

    // No varargs, for the reason spelled out in FBPPiPForceBool above.
    // Answers nil and never calls through, for the reason in FBPPiPForceBool.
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

    // This one has to call through: it is the method that actually turns PIP
    // on, so answering in its place would leave the feature dead.
    //
    // The manager is Swift too — FBVideoPictureInPicture is a Swift module,
    // which the mangled class name above says — so the original is not called
    // as a captured C function, the way FBUddConfig's flags were. It is parked
    // under a selector of its own on the same class and sent as an ordinary
    // message instead: objc_msgSend then enters it exactly as the runtime
    // would, which is the one entry an @objc thunk, or a forwarding
    // trampoline, is entitled to assume.
    //
    // Parking also makes a second install harmless: the selector is already
    // there, class_addMethod refuses, and the wrapper is not wrapped again.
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

// Retried until the classes are there — the video framework loads lazily — and
// latched once a pass has found them.
static void FBPPiPOpenGates(void) {
    static BOOL installed = NO;
    if (installed) return;

    // Only while PIP is wanted. The forced flags answer and never call
    // through, so installing them when the feature is off would hold Facebook
    // to values nobody asked for. Nothing is installed here until then, and
    // this is retried, so turning PIP on reaches it.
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
