// See FBPForce.h.

#import "FBPForce.h"

#import <objc/message.h>
#import <objc/runtime.h>

#import "FBPlus.h"

BOOL FBPIsForwardingIMP(IMP imp) {
    if (!imp) return YES;
    return imp == _objc_msgForward
#if !defined(__arm64__)
        || imp == (IMP)_objc_msgForward_stret
#endif
        ;
}

/// The method behind `name`, or NULL where it is not ours to write.
static Method FBPForceMethod(const char *tag, Class cls, const char *name,
                             BOOL classMethod, char wanted, const char *wantedName) {
    // Saying so matters: a gate that silently was not there reads exactly like
    // a gate that was opened, and the feature then fails with nothing to show.
    if (!cls) {
        FBPLogOnce(@"%s: no class for %s, left alone", tag, name);
        return NULL;
    }
    Class target = classMethod ? object_getClass(cls) : cls;
    Method method = class_getInstanceMethod(target, sel_getUid(name));
    if (!method) {
        FBPLogOnce(@"%s: %s is not on this build, left alone", tag, name);
        return NULL;
    }

    // A name that looks like a flag is not a promise. Where the method answers
    // an object, a BOOL hands the caller an integer where a pointer belongs,
    // and the next retain of it traps. c is BOOL's encoding, B is C99 _Bool.
    char *returnType = method_copyReturnType(method);
    BOOL answersWanted = returnType && (returnType[0] == wanted ||
                                        (wanted == 'c' && returnType[0] == 'B'));
    free(returnType);
    if (!answersWanted) {
        FBPLogOnce(@"%s: %s does not answer %s on this build, left alone",
                   tag, name, wantedName);
        return NULL;
    }

    if (FBPIsForwardingIMP(method_getImplementation(method))) {
        FBPLogOnce(@"%s: %s is resolved dynamically, left alone", tag, name);
        return NULL;
    }
    return method;
}

BOOL FBPForceBool(const char *tag, Class cls, const char *name,
                  BOOL value, BOOL classMethod) {
    Method method = FBPForceMethod(tag, cls, name, classMethod, 'c', "a BOOL");
    if (!method) return NO;

    // Never variadic: on arm64 a variadic block does not take its arguments
    // where a method's caller leaves them, and self lands in the wrong place.
    // These selectors take none anyway.
    method_setImplementation(method, imp_implementationWithBlock(^BOOL(__unused id blockSelf) {
        return value;
    }));
    return YES;
}

BOOL FBPForceNoOp(const char *tag, Class cls, const char *name) {
    Method method = FBPForceMethod(tag, cls, name, NO, 'v', "nothing");
    if (!method) return NO;

    // A block standing in for a method cannot be variadic, so the two shapes
    // are written out rather than taking the arguments as they come.
    unsigned count = method_getNumberOfArguments(method);
    if (count == 2) {
        method_setImplementation(method, imp_implementationWithBlock(^(__unused id blockSelf) {}));
    } else if (count == 3) {
        method_setImplementation(method,
            imp_implementationWithBlock(^(__unused id blockSelf, __unused id arg) {}));
    } else {
        FBPLogOnce(@"%s: %s takes %u arguments, left alone", tag, name, count - 2);
        return NO;
    }
    return YES;
}

BOOL FBPForceNil(const char *tag, Class cls, const char *name) {
    Method method = FBPForceMethod(tag, cls, name, NO, '@', "an object");
    if (!method) return NO;
    method_setImplementation(method, imp_implementationWithBlock(^id(__unused id blockSelf) {
        return nil;
    }));
    return YES;
}
