/// Making one of Facebook's own gatekeepers answer us.
///
/// Several features ship complete and held shut by methods that each answer a
/// constant, so these replace the constant rather than the feature. Each
/// refuses a method whose return type is not the one it would write, and one
/// the runtime resolves dynamically, and each says whether it took.
///
/// None calls through: a captured Swift implementation faults when entered as
/// a plain C function, and these reach Swift classes. Install them only while
/// the feature is wanted; they answer until the next launch.

#import <Foundation/Foundation.h>
#import <objc/runtime.h>

NS_ASSUME_NONNULL_BEGIN

// C linkage: the .xm files compile as Objective-C++ and the rest as
// Objective-C, so otherwise the two halves disagree on the symbol names.
#ifdef __cplusplus
extern "C" {
#endif

/// A dynamically resolved method carries _objc_msgForward, which faults when
/// captured and called directly. One of those is left alone.
extern BOOL FBPIsForwardingIMP(IMP _Nullable imp);

/// Makes `name` answer `value`. `tag` names the caller in the log.
extern BOOL FBPForceBool(const char *tag, Class _Nullable cls, const char *name,
                         BOOL value, BOOL classMethod);

/// Makes `name` answer nil, where it answered an object.
extern BOOL FBPForceNil(const char *tag, Class _Nullable cls, const char *name);

/// Makes `name` do nothing, where it returned nothing: for a method whose whole
/// job is a side effect we do not want. Takes no argument or one.
extern BOOL FBPForceNoOp(const char *tag, Class _Nullable cls, const char *name);

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
