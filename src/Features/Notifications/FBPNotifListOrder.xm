// The notifications page, unfolded.
//
// Facebook's list ends at a "See previous notifications" row and hides rows it
// has already loaded. One boolean decides it: the collection spec either cuts
// at that row or takes the -1 no-cut-off sentinel, and the component provider
// returns nil past the cut. NO gives every loaded row a component and puts
// scroll-driven tail loading back, the state -forceLoadMoreNotifs reaches when
// the row is tapped. Reordering is FBPNotifListSort's job, not this one's.

#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <objc/runtime.h>

#import "FBPlus.h"
#import "FBPPrefs.h"
#import "FBPTrace.h"

%group FBPNotifUnfold

%hook FBNotificationPaginationManager

- (BOOL)shouldDisableTailLoadOnScroll {
	if (!FBPEnabled(FBPKeyNotifFlatList)) {
		return %orig;
	}
	BOOL original = %orig;
	if (original) {
		FBPTraceFire("notif.list.unfolded");
		FBPDiag(@"notify", @"notif list: cut-off cleared, every loaded row gets a component");
	}
	return NO;
}

%end

%end  // group FBPNotifUnfold

// FBSharedFramework is not loaded when a constructor runs, so this is re-run
// from the dyld image-load callback and latches once the class arrives.
static void fbpInstallUnfold(void) {
	static BOOL installed = NO;
	if (installed) return;

	Class manager = objc_getClass("FBNotificationPaginationManager");
	if (!manager || !class_getInstanceMethod(manager, @selector(shouldDisableTailLoadOnScroll))) {
		return;
	}

	installed = YES;
	%init(FBPNotifUnfold);

	// Repeated on a delay: FBPEntry's log clear can wipe a constructor's lines.
	FBPDiag(@"notify", @"notif list: unfold installed");
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(8 * NSEC_PER_SEC)),
	               dispatch_get_main_queue(), ^{
		FBPDiag(@"notify", @"notif list: unfold installed (8s after launch)");
	});
}

static void fbpUnfoldImageLoaded(const struct mach_header *header, intptr_t slide) {
	// Runs for every image until the class turns up, so test the name first.
	Dl_info info;
	if (!dladdr(header, &info) || !info.dli_fname) return;
	if (!strstr(info.dli_fname, "FBSharedFramework")) return;
	fbpInstallUnfold();
}

%ctor {
	@autoreleasepool {
		fbpInstallUnfold();
		_dyld_register_func_for_add_image(&fbpUnfoldImageLoaded);
	}
}
