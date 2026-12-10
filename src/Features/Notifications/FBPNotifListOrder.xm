// The notifications page, unfolded.
//
// Facebook's list ends at a "See previous notifications" row, and everything
// below it is hidden. The fold is not a server decision and not a Bloks one:
// the rows below are already loaded and already in the array, they are simply
// not given components. Reversing 590 showed the whole mechanism hanging off
// one boolean.
//
//   -[FBNotificationPaginationManager shouldDisableTailLoadOnScroll]
//       returns [renderData hasSeeMoreButton]
//   -> -[FBNotificationsSectionComponentsAdapter shouldTriggerTailLoad]
//       returns the negation of it, its only input
//   -> the collection spec: if it may tail-load, the cut-off index is -1,
//      otherwise it scans for the row whose type is NotifPageNativeTemplateRow
//      and whose ntSubtype is SEE_MORE_BUTTON, and cuts there
//   -> the per-row component provider returns nil for any row past that index
//
// -1 is the "no cut-off" sentinel, and it is what the provider's only reader
// tests for. So returning NO here gives every loaded row a component, and it
// also puts scroll-driven tail loading back — the thing the fold suppresses —
// so the rest of the list keeps arriving as the user scrolls, with no fetch of
// ours to write.
//
// It is also the state Facebook's own -forceLoadMoreNotifs lands in when the
// row is tapped, so this is not a state the app has never been in.
//
// What this deliberately does NOT do: reorder anything. The order is the
// server's, there is no client sort, and the "New"/"Today"/"Earlier" captions
// are rows inside the same flat array — so sorting it would need to be done per
// run between those captions, and would mean handing back a substituted
// PNPandoPaginableList, which is the same object Facebook paginates on. That is
// a separate change with a real risk attached; this one has none.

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

// FBSharedFramework is not loaded when a constructor runs, so the class is not
// there to hook yet. The installer is re-run from the dyld image-load callback
// and latches once it arrives — the shape FBPAdsHooks uses for RCTNetworking,
// which Facebook dlopens on demand.
static void fbpInstallUnfold(void) {
	static BOOL installed = NO;
	if (installed) return;

	Class manager = objc_getClass("FBNotificationPaginationManager");
	if (!manager || !class_getInstanceMethod(manager, @selector(shouldDisableTailLoadOnScroll))) {
		return;
	}

	installed = YES;
	%init(FBPNotifUnfold);

	// Repeated on a delay: a constructor's lines are wiped by the log clear
	// that runs from FBPEntry, and the image-load callback can land before it.
	FBPDiag(@"notify", @"notif list: unfold installed");
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(8 * NSEC_PER_SEC)),
	               dispatch_get_main_queue(), ^{
		FBPDiag(@"notify", @"notif list: unfold installed (8s after launch)");
	});
}

static void fbpUnfoldImageLoaded(const struct mach_header *header, intptr_t slide) {
	// Facebook loads hundreds of images, and this runs for every one of them
	// until the class turns up. Looking at the name first keeps the cost to a
	// string compare on a launch path that is already tight.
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
