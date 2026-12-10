// The notifications page, newest first.
//
// Facebook draws the page from -[FBNotificationsRenderData notificationsRows]
// in the order the server sent, and there is no client sort anywhere in the
// render path. Within a group that order is Facebook's ranking rather than
// time, so an hour-old notification sits above a one-minute-old one.
//
// Two things make this more delicate than a sort:
//
// The "New", "Today" and "Earlier" captions are not sections. They are rows
// inside the same flat array, of type NotifPageBucketHeaderRow. Sorting the
// array as a whole would move notifications across their own captions, so each
// run between two captions is sorted on its own and the captions stay where
// they are.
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

/// Is this one of the captions the page groups by?
static BOOL fbpSortIsBucketHeader(id row) {
	id type = fbpSortSend(row, @selector(type));
	if (![type isKindOfClass:NSString.class]) return NO;
	return [(NSString *)type isEqualToString:@"NotifPageBucketHeaderRow"];
}

/// When a row's notification was sent, or nil for anything that is not one.
static NSDate *fbpSortSentTime(id row) {
	id content = fbpSortSend(row, @selector(rowContent));
	id notification = fbpSortSend(content, @selector(notif));
	id sent = fbpSortSend(notification, @selector(notifSentTime));
	return [sent isKindOfClass:NSDate.class] ? sent : nil;
}

/// Newest first within each run, captions left where they are.
///
/// A row whose time cannot be read keeps its position relative to the others
/// that cannot either, and sorts after those that can: an unreadable date is
/// not a reason to move a row to the top.
static NSArray *fbpSortRows(NSArray *rows) {
	NSMutableArray *out = [NSMutableArray arrayWithCapacity:rows.count];
	NSMutableArray *run = [NSMutableArray array];
	__block BOOL changed = NO;

	void (^flush)(void) = ^{
		if (run.count < 2) {
			[out addObjectsFromArray:run];
			[run removeAllObjects];
			return;
		}
		NSArray *sorted = [run sortedArrayWithOptions:NSSortStable
		                              usingComparator:^NSComparisonResult(id a, id b) {
			NSDate *left = fbpSortSentTime(a);
			NSDate *right = fbpSortSentTime(b);
			if (left && right) return [right compare:left];
			if (left) return NSOrderedAscending;
			if (right) return NSOrderedDescending;
			return NSOrderedSame;
		}];
		if (![sorted isEqualToArray:run]) changed = YES;
		[out addObjectsFromArray:sorted];
		[run removeAllObjects];
	};

	for (id row in rows) {
		if (fbpSortIsBucketHeader(row)) {
			flush();
			[out addObject:row];
			continue;
		}
		[run addObject:row];
	}
	flush();

	return changed ? out : nil;
}

%group FBPNotifSort

%hook FBNotificationsRenderData

- (id)notificationsRows {
	id list = %orig;

	// Said once, before every test below, because each of those returns
	// silently and an absent line was read as "the hook never ran" when it
	// could as easily have meant "it ran and bailed". Those are opposite
	// conclusions and the log could not tell them apart.
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		id first = [list isKindOfClass:NSArray.class] && [list count] ? list[0] : nil;
		id content = fbpSortSend(first, @selector(rowContent));
		FBPDiag(@"notify", @"list sort: reached · list=%@ count=%lu first=%@ type=%@ "
		                   @"content=%@ notif=%d",
		        NSStringFromClass([list class]),
		        [list isKindOfClass:NSArray.class] ? (unsigned long)[list count] : 0,
		        first ? NSStringFromClass([first class]) : @"(none)",
		        fbpSortSend(first, @selector(type)) ?: @"(none)",
		        content ? NSStringFromClass([content class]) : @"(none)",
		        content && [content respondsToSelector:@selector(notif)]);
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
