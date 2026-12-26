// Facebook ships a floating glass navigation bar for the feed and holds it shut
// with mobile config. Its config object reads each flag through Swift calls no
// hook reaches, but every read ends in [[session adminMc] getBool:]. So the
// config is given a session of ours, and no other reader of mobile config is
// touched.

#import "FBPGlassNavBar.h"

#import <objc/runtime.h>

@interface NSObject (FBPNavBarHost)
- (id)adminMc;
- (BOOL)getBool:(uint64_t)param;
- (int64_t)getInt64:(uint64_t)param;
- (BOOL)isEligible;
- (BOOL)isEnabled;
- (BOOL)isCapsulesEnabled;
- (NSInteger)containerStyle;
@end

/// Facebook's container styles 4 and 5 are the glass ones, 4 the regular kind.
static const int64_t kFBPGlassStyle = 4;

/// Which mobile config a parameter belongs to. The rest of the number is the
/// parameter's place in it and its type.
static uint64_t FBPConfigOf(uint64_t param) { return (param >> 32) & 0xFFFF; }

#pragma mark - Stand-ins

/// Passes every message to the object it stands for.
@interface FBPNavBarStandIn : NSProxy {
@public
    id _real;
}
@end

@implementation FBPNavBarStandIn
- (id)forwardingTargetForSelector:(SEL)selector { return _real; }
- (NSMethodSignature *)methodSignatureForSelector:(SEL)selector {
    return [_real methodSignatureForSelector:selector];
}
- (void)forwardInvocation:(NSInvocation *)invocation {
    [invocation invokeWithTarget:_real];
}
- (BOOL)respondsToSelector:(SEL)selector { return [_real respondsToSelector:selector]; }
- (BOOL)isEqual:(id)other { return other == self || [_real isEqual:other]; }
- (NSUInteger)hash { return [_real hash]; }
@end

@interface FBPNavBarFlags : FBPNavBarStandIn {
@public
    uint64_t _lastRead;
    uint64_t _enabled, _capsules, _style;   // 0 until the bar is opened
}
@end

@implementation FBPNavBarFlags
- (BOOL)getBool:(uint64_t)param {
    _lastRead = param;
    if (param && (param == _enabled || param == _capsules)) return YES;
    return [_real getBool:param];
}
- (int64_t)getInt64:(uint64_t)param {
    _lastRead = param;
    int64_t style = [_real getInt64:param];
    if (!param || param != _style) return style;
    return (style & ~1LL) == kFBPGlassStyle ? style : kFBPGlassStyle;
}
@end

@interface FBPNavBarSession : FBPNavBarStandIn {
@public
    FBPNavBarFlags *_flags;
}
@end

@implementation FBPNavBarSession
- (id)adminMc { return _flags ?: [_real adminMc]; }
@end

id FBPGlassNavBarSession(id session) {
    FBPNavBarSession *standIn = [FBPNavBarSession alloc];
    standIn->_real = session;
    id flags = [session adminMc];
    if (flags) {
        standIn->_flags = [FBPNavBarFlags alloc];
        standIn->_flags->_real = flags;
    }
    return standIn;
}

#pragma mark - Opening

BOOL FBPGlassNavBarOpen(id config, id session) {
    if (object_getClass(session) != FBPNavBarSession.class) return NO;
    FBPNavBarFlags *flags = ((FBPNavBarSession *)session)->_flags;
    Ivar ivar = class_getInstanceVariable(object_getClass(config), "isEligible");
    if (!flags || !ivar) return NO;

    // Building the config asks Facebook's own conditions first (this screen, a
    // phone with no home button, the independent tab bar) and the bar's switch
    // last, so a refusal that never got to the switch is one to respect.
    uint64_t gate = flags->_lastRead;
    BOOL *eligible = (BOOL *)((uint8_t *)(__bridge void *)config + ivar_getOffset(ivar));
    BOOL wasEligible = *eligible;

    // The numbers change with every Facebook build, so each is learned by asking
    // for its answer. A config that is not eligible answers without reading.
    *eligible = YES;
    flags->_lastRead = 0;
    (void)[config isEnabled];
    uint64_t enabled = flags->_lastRead;
    flags->_lastRead = 0;
    (void)[config isCapsulesEnabled];
    uint64_t capsules = flags->_lastRead;
    flags->_lastRead = 0;
    (void)[config containerStyle];
    uint64_t style = flags->_lastRead;

    uint64_t bar = FBPConfigOf(enabled);
    if (!bar || FBPConfigOf(capsules) != bar || FBPConfigOf(style) != bar ||
        FBPConfigOf(gate) != bar) {
        *eligible = wasEligible;
        return NO;
    }
    flags->_enabled = enabled;
    flags->_capsules = capsules;
    flags->_style = style;
    return YES;
}
