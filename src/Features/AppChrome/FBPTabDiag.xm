// Passive tab-bar diagnostics (observation only — no behaviour change).
//
// v588 builds the visible bottom bar from a server-driven floating tab bar
// (METANoCodingTabBarController / Swift FBFloatingTabBar*), NOT from
// -[FBAppSectionManager availableTabs]. Filtering availableTabs has no visual
// effect and setTabs:switchToDefaultTab: is not called on a cached launch.
//
// This file logs, without altering anything:
//   * at launch: the real ObjC class names + method/ivar surface of the tab
//     machinery (so the actual Swift setItems/build method can be found);
//   * live, as the user interacts: FB's own hide path (-hideTab:,
//     FBTabHidingUserOption) and tab-controller view-controller changes.
//
// Remove this file (and its Makefile entry + FBPEntry call) once the hide
// mechanism is implemented.

#import "FBPlus.h"
#import "FBPTrace.h"
#import "FBPHeaders.h"   // full @interface FBAppSectionManager : NSObject

#import <objc/runtime.h>
#import <UIKit/UIKit.h>

#pragma mark - Launch-time class discovery

static void FBPDiagDumpMethods(Class c, const char *label, BOOL withTypes) {
    if (!c) { FBPTraceLine(@"[tabdiag] %s: class NOT FOUND", label); return; }
    unsigned int n = 0;
    Method *methods = class_copyMethodList(c, &n);
    NSMutableArray *sels = [NSMutableArray array];
    for (unsigned int i = 0; i < n; i++) {
        SEL s = method_getName(methods[i]);
        if (withTypes) {
            const char *t = method_getTypeEncoding(methods[i]) ?: "?";
            [sels addObject:[NSString stringWithFormat:@"%@ %s", NSStringFromSelector(s), t]];
        } else {
            [sels addObject:NSStringFromSelector(s)];
        }
    }
    if (methods) free(methods);
    FBPTraceLine(@"[tabdiag] %s methods(%u): %@", label, n,
                 [sels componentsJoinedByString:@" | "]);

    unsigned int ni = 0;
    Ivar *ivars = class_copyIvarList(c, &ni);
    NSMutableArray *names = [NSMutableArray array];
    for (unsigned int i = 0; i < ni; i++) {
        const char *iv = ivar_getName(ivars[i]);
        if (iv) [names addObject:@(iv)];
    }
    if (ivars) free(ivars);
    if (ni) FBPTraceLine(@"[tabdiag] %s ivars(%u): %@", label, ni,
                         [names componentsJoinedByString:@", "]);
}

static void FBPDiagDiscover(void) {
    // 1. Every registered class whose name hints at the tab bar — reveals the
    //    real (possibly Swift-mangled) METANoCoding / floating-bar class names.
    unsigned int total = 0;
    Class *all = objc_copyClassList(&total);
    NSMutableArray *hits = [NSMutableArray array];
    for (unsigned int i = 0; i < total; i++) {
        const char *cn = class_getName(all[i]);
        if (!cn) continue;
        if (strcasestr(cn, "TabBar") || strcasestr(cn, "NoCodingTab") ||
            strcasestr(cn, "FloatingTab") || strcasestr(cn, "AppSection") ||
            strcasestr(cn, "TabHiding")) {
            [hits addObject:@(cn)];
        }
    }
    if (all) free(all);
    [hits sortUsingSelector:@selector(caseInsensitiveCompare:)];
    FBPTraceLine(@"[tabdiag] tab-related classes (%lu): %@",
                 (unsigned long)hits.count, [hits componentsJoinedByString:@", "]);

    // 2. Full method/ivar surface for the known data-layer classes (with type
    //    encodings, so e.g. -hideTab:'s argument type is recovered).
    FBPDiagDumpMethods(objc_getClass("FBAppSectionManager"), "FBAppSectionManager", YES);
    FBPDiagDumpMethods(objc_getClass("FBTabHidingUserOption"), "FBTabHidingUserOption", YES);
    FBPDiagDumpMethods(objc_getClass("METANoCodingTabBarController"), "METANoCodingTabBarController", NO);
    FBPDiagDumpMethods(objc_getClass("FBTabBarViewController"), "FBTabBarViewController", NO);
}

#pragma mark - Live hooks (log only)

%group FBPTabDiag

%hook FBAppSectionManager

- (void)setTabs:(NSArray *)tabs switchToDefaultTab:(BOOL)d {
    FBPTraceLine(@"[tabdiag] FBAppSectionManager setTabs: count=%lu switchToDefault=%d",
                 (unsigned long)tabs.count, (int)d);
    %orig;
}

- (void)hideTab:(id)tab {
    NSMethodSignature *sig = [self methodSignatureForSelector:_cmd];
    const char *t = (sig && sig.numberOfArguments > 2) ? [sig getArgumentTypeAtIndex:2] : "?";
    if (t && t[0] == '@') {
        FBPTraceLine(@"[tabdiag] FBAppSectionManager hideTab:(obj) class=%@ value=%@",
                     [tab class], tab);
    } else {
        FBPTraceLine(@"[tabdiag] FBAppSectionManager hideTab:(%s) raw=%ld",
                     t ?: "?", (long)(uintptr_t)tab);
    }
    %orig;
}

%end

// Tab-controller view-controller changes: on v588 the visible bar is a
// UITabBarController subclass (METANoCodingTabBarController). Logging when its
// view controllers are set shows, live, when/how the bar's contents change —
// e.g. when the user hides a tab through Facebook's own customiser.
%hook UITabBarController

- (void)setViewControllers:(NSArray *)vcs animated:(BOOL)animated {
    NSString *cls = NSStringFromClass([self class]);
    if ([cls containsString:@"NoCoding"] || [cls containsString:@"FBTabBar"]) {
        FBPTraceLine(@"[tabdiag] %@ setViewControllers:animated: count=%lu",
                     cls, (unsigned long)vcs.count);
    }
    %orig;
}

- (void)setViewControllers:(NSArray *)vcs {
    NSString *cls = NSStringFromClass([self class]);
    if ([cls containsString:@"NoCoding"] || [cls containsString:@"FBTabBar"]) {
        FBPTraceLine(@"[tabdiag] %@ setViewControllers: count=%lu",
                     cls, (unsigned long)vcs.count);
    }
    %orig;
}

%end

%end // FBPTabDiag

#pragma mark - Init

void FBPInitTabDiag(void) {
    // FBPDiagDiscover() (runtime class/method enumeration) is disabled: it risked
    // a launch crash. Only the behaviour-neutral live hooks above are installed,
    // to observe how Facebook's own settings-menu tab toggle changes the bar.
    (void)FBPDiagDiscover;  // keep the symbol referenced; not called
    %init(FBPTabDiag);
}
