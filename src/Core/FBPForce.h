/// Making one of Facebook's own gatekeepers answer us.
///
/// Several features are shipped complete and held shut by methods that each
/// answer a constant. Rather than reimplement the feature, these replace the
/// constant. Both refuse a method whose return type is not the one they would
/// write, and a method the runtime resolves dynamically, so a name that turns
/// out to mean something else on a later build is left alone instead of
/// handing its caller a value of the wrong kind.
///
/// Neither calls through. A captured implementation of a Swift method faults
/// when entered as a plain C function, and these reach Swift classes, so the
/// original is dropped rather than parked. Install them only while the feature
/// is wanted: they answer until the next launch.

#import <Foundation/Foundation.h>
#import <objc/runtime.h>

NS_ASSUME_NONNULL_BEGIN

// C linkage: the .xm files compile as Objective-C++ and the rest as
// Objective-C, so otherwise the two halves disagree on the symbol names.
#ifdef __cplusplus
extern "C" {
#endif

/// Is this implementation one of the runtime's forwarding trampolines?
///
/// A dynamically resolved method carries _objc_msgForward, which only works
/// when the runtime enters it as part of a message send; captured and called
/// directly it faults. One of those is left alone.
extern BOOL FBPIsForwardingIMP(IMP _Nullable imp);

/// Each answers whether it actually replaced anything, so a caller can say
/// what it did rather than what it meant to do.

/// Makes `name` answer `value`. `tag` names the caller in the log.
extern BOOL FBPForceBool(const char *tag, Class _Nullable cls, const char *name,
                         BOOL value, BOOL classMethod);

/// Makes `name` answer nil, where it answered an object.
extern BOOL FBPForceNil(const char *tag, Class _Nullable cls, const char *name);

/// Makes `name` do nothing, where it returned nothing. For a method whose
/// whole job is a side effect we do not want. Takes no argument or one.
extern BOOL FBPForceNoOp(const char *tag, Class _Nullable cls, const char *name);

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
