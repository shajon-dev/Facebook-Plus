// The notifications page, newest first.
//
// Facebook draws the page from -[FBNotificationsRenderData notificationsRows]
// in the order the server sent, and there is no client sort anywhere in the
// render path. Within a group that order is Facebook's ranking rather than
// time, so an hour-old notification sits above a one-minute-old one.
//
// Two things make this more delicate than a sort:
//
// The "New", "Today" and "Earlier" captions are not sections but rows in the
// same flat array, so sorting the whole array would move notifications across
// their own captions. Each run between two of them is sorted on its own.
//
// The array is a PNPandoPaginableList, and that same object is what Facebook
// calls -loadNextPageWithService: on, so handing back a different one risks
// the page never loading again. Instead the list keeps its identity and only
// its backing array is reordered, reached by the ivar's name rather than by an
// offset. Everything pagination depends on — the key, the schema, the next
// page UUID — is untouched.

#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <objc/message.h>
#import <objc/runtime.h>

#import "FBPlus.h"
#import "FBPPrefs.h"
#import "FBPTrace.h"

static id fbpSortSend(id target, SEL selector) {
	if (!target || ![target respondsToSelector:selector]) return nil;
	@try {
		return ((id (*)(id, SEL))objc_msgSend)(target, selector);
	} @catch (NSException *exception) {
		return nil;
	}
}

/// When a row's notification was sent, or nil for anything that is not one.
///
/// The row answers -notif itself: -notificationsRows hands back the content
/// rows, not the node models that used to wrap them. -rowContent is tried
/// after it so a build that still wraps them keeps working.
static NSDate *fbpSortSentTime(id row) {
	id notification = fbpSortSend(row, @selector(notif));
	if (!notification) {
		notification = fbpSortSend(fbpSortSend(row, @selector(rowContent)), @selector(notif));
	}
	id sent = fbpSortSend(notification, @selector(notifSentTime));
	return [sent isKindOfClass:NSDate.class] ? sent : nil;
}

/// Newest first within each run of notifications.
///
/// A row with no sent time is a fence: a bucket caption, the see-more button,
/// anything else the page keeps in the same flat array. It stays exactly where
/// it is and the rows on either side are sorted apart, so nothing can move
/// across its own caption, and a row whose date cannot be read is left alone
/// rather than swept to one end.
static NSArray *fbpSortRows(NSArray *rows) {
	NSMutableArray *out = [NSMutableArray arrayWithCapacity:rows.count];
	NSMutableArray<NSArray *> *run = [NSMutableArray array];
	__block BOOL changed = NO;

	void (^flush)(void) = ^{
		NSArray *ordered = run;
		if (run.count > 1) {
			ordered = [run sortedArrayWithOptions:NSSortStable
			                      usingComparator:^NSComparisonResult(NSArray *a, NSArray *b) {
				return [b[1] compare:a[1]];
			}];
			// By identity: these are model objects, and -isEqual: on one of them
			// answers by value, which would read a real reorder as no change.
			for (NSUInteger i = 0; i < ordered.count; i++) {
				if (ordered[i] != run[i]) { changed = YES; break; }
			}
		}
		for (NSArray *pair in ordered) [out addObject:pair[0]];
		[run removeAllObjects];
	};

	for (id row in rows) {
		NSDate *sent = fbpSortSentTime(row);
		if (!sent) {
			flush();
			[out addObject:row];
			continue;
		}
		[run addObject:@[row, sent]];
	}
	flush();

	return changed ? out : nil;
}

%group FBPNotifSort

%hook FBNotificationsRenderData

- (id)notificationsRows {
	id list = %orig;

	// Said once, before every test below: each of those returns silently, so an
	// absent line cannot tell "never ran" from "ran and bailed".
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		NSUInteger count = [list isKindOfClass:NSArray.class] ? [list count] : 0;
		NSUInteger dated = 0;
		for (NSUInteger i = 0; i < count; i++) {
			if (fbpSortSentTime([list objectAtIndex:i])) dated++;
		}
		// How many rows a time could be read from is the whole question: a page
		// whose shape has moved reads zero, and every other test here is silent.
		FBPDiag(@"notify", @"list sort: reached · list=%@ count=%lu dated=%lu first=%@",
		        NSStringFromClass([list class]), (unsigned long)count,
		        (unsigned long)dated,
		        count ? NSStringFromClass([[list objectAtIndex:0] class]) : @"(none)");
	});

	if (!FBPEnabled(FBPKeyNotifNewestFirst)) return list;
	if (![list isKindOfClass:NSArray.class] || [list count] < 2) return list;

	// The backing array, by name. Without it there is nothing safe to do:
	// returning a plain array in place of the list would take the pagination
	// cursor with it.
	Ivar backing = class_getInstanceVariable(object_getClass(list), "_underlying");
	if (!backing) {
		static dispatch_once_t once;
		dispatch_once(&once, ^{
			FBPDiagFail(@"notify", @"list sort: %@ has no _underlying — order left alone",
			            NSStringFromClass([list class]));
		});
		return list;
	}

	id current = object_getIvar(list, backing);
	if (![current isKindOfClass:NSArray.class]) return list;

	NSArray *sorted = fbpSortRows(current);
	if (!sorted) return list;

	object_setIvar(list, backing, sorted);
	FBPTraceFire("notif.list.sorted");
	FBPDiag(@"notify", @"list sort: %lu row(s) put newest first",
	        (unsigned long)[sorted count]);
	return list;
}

%end

%end  // group FBPNotifSort

static void fbpInstallSort(void) {
	static BOOL installed = NO;
	if (installed) return;

	Class render = objc_getClass("FBNotificationsRenderData");
	if (!render || !class_getInstanceMethod(render, @selector(notificationsRows))) return;

	installed = YES;
	%init(FBPNotifSort);
	FBPDiag(@"notify", @"list sort installed");
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(8 * NSEC_PER_SEC)),
	               dispatch_get_main_queue(), ^{
		FBPDiag(@"notify", @"list sort installed (8s after launch)");
	});
}

static void fbpSortImageLoaded(const struct mach_header *header, intptr_t slide) {
	Dl_info info;
	if (!dladdr(header, &info) || !info.dli_fname) return;
	if (!strstr(info.dli_fname, "FBSharedFramework")) return;
	fbpInstallSort();
}

%ctor {
	@autoreleasepool {
		fbpInstallSort();
		_dyld_register_func_for_add_image(&fbpSortImageLoaded);
	}
}
