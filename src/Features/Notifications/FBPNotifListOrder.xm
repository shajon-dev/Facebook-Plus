// The notifications page, flattened and put in order.
//
// Facebook's list is not a list of notifications. It is a list of rows, and
// only some of them are notifications: the rest are server-driven Bloks
// templates that draw the "New"/"Today"/"Earlier" headers and the "See
// previous notifications" button that hides everything below it. Rows of the
// two kinds are told apart by -type, which reads NotifPageNotificationRow or
// NotifPageNativeTemplateRow.
//
// Within a group the order is Facebook's own ranking, not time, so a
// notification from an hour ago can sit above one from a minute ago. Both
// complaints — the hidden tail and the shuffled order — are answered at the
// same place, because the page draws what the data source hands it.
//
// Read off the device rather than reasoned about: the rows are
// FBNotificationsPageAPIRowNodeModel, their -rowContent answers -notif only
// for a real notification, and that FBMemNotification carries -notifSentTime
// as an NSDate.

#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <mach-o/dyld.h>

#import "FBPlus.h"
#import "FBPPrefs.h"
#import "FBPTrace.h"

/// Sends a no-argument selector the compiler has no declaration for.
static id fbpListSend(id target, SEL selector) {
	if (!target || ![target respondsToSelector:selector]) return nil;
	@try {
		return ((id (*)(id, SEL))objc_msgSend)(target, selector);
	} @catch (NSException *exception) {
		return nil;
	}
}

/// When this row was sent, or nil for a row that is not a notification.
static NSDate *fbpListSentTime(id row) {
	id content = fbpListSend(row, @selector(rowContent));
	id notification = fbpListSend(content, @selector(notif));
	id sent = fbpListSend(notification, @selector(notifSentTime));
	return [sent isKindOfClass:NSDate.class] ? sent : nil;
}

/// Is this one of Facebook's own template rows — a header, or the button that
/// folds the rest of the list away?
///
/// Decided by -type rather than by the content's class, because a template row
/// carrying a real notification should stay; the check below keeps any row
/// that can answer for a notification whatever its type says.
static BOOL fbpListIsTemplateRow(id row) {
	id type = fbpListSend(row, @selector(type));
	NSString *name = [type isKindOfClass:NSString.class] ? type : [type description];
	if (![name containsString:@"NativeTemplate"]) return NO;

	id content = fbpListSend(row, @selector(rowContent));
	return fbpListSend(content, @selector(notif)) == nil;
}

/// The flattened, newest-first version of a row list.
///
/// Hooked on both classes that answer -notificationRows: the data source holds
/// them while a load is in flight, the sync manager holds them once it has
/// taken them, and which one the page reads from is not fixed. Hooking both
/// costs one comparison on a list that is already in memory.
static NSArray *fbpListFlatten(NSArray *rows) {
	if (![rows isKindOfClass:NSArray.class] || rows.count < 2) return rows;
	if (!FBPEnabled(FBPKeyNotifFlatList)) return rows;

	NSMutableArray *kept = [NSMutableArray arrayWithCapacity:rows.count];
	NSUInteger dropped = 0;
	for (id row in rows) {
		if (fbpListIsTemplateRow(row)) {
			dropped++;
			continue;
		}
		[kept addObject:row];
	}

	// Newest first. A row whose time cannot be read keeps its place at the
	// end rather than being dropped: an unreadable date is not a reason to
	// hide a notification.
	[kept sortUsingComparator:^NSComparisonResult(id first, id second) {
		NSDate *left = fbpListSentTime(first);
		NSDate *right = fbpListSentTime(second);
		if (left && right) return [right compare:left];
		if (left) return NSOrderedAscending;
		if (right) return NSOrderedDescending;
		return NSOrderedSame;
	}];

	FBPTraceFire("notif.list.flattened");
	FBPDiag(@"notify", @"list order: %lu row(s) in, %lu out, %lu template(s) dropped",
	        (unsigned long)rows.count, (unsigned long)kept.count, (unsigned long)dropped);
	return kept;
}

%group FBPNotifListSource

%hook FBNotificationsDataFetchPageAPIDataSource
- (NSArray *)notificationRows {
	NSArray *rows = %orig;
	return fbpListFlatten(rows);
}
%end

%end  // group FBPNotifListSource

%group FBPNotifListManager

%hook FBNotificationsSyncManager
- (NSArray *)notificationRows {
	NSArray *rows = %orig;
	return fbpListFlatten(rows);
}
%end

%end  // group FBPNotifListManager

// The data source lives in FBSharedFramework, which is not loaded when a
// constructor runs, so the class is absent at the moment the hook would go in.
// The installer is re-run from the dyld image-load callback and latches once
// the class finally arrives — the same shape FBPAdsHooks uses for
// RCTNetworking, which Facebook dlopens on demand.
static void fbpInstallListOrder(void) {
	static BOOL installed = NO;
	if (installed) return;

	Class source = objc_getClass("FBNotificationsDataFetchPageAPIDataSource");
	Class manager = objc_getClass("FBNotificationsSyncManager");
	SEL rows = @selector(notificationRows);
	BOOL haveSource = source && class_getInstanceMethod(source, rows);
	BOOL haveManager = manager && class_getInstanceMethod(manager, rows);
	if (!haveSource && !haveManager) return;

	installed = YES;
	if (haveSource) {
		%init(FBPNotifListSource);
	}
	if (haveManager) {
		%init(FBPNotifListManager);
	}

	// Repeated on a delay: a constructor's lines are wiped by the log clear
	// that runs from FBPEntry, and the dyld callback can land before it too.
	NSString *line = [NSString stringWithFormat:@"list order installed · source=%d manager=%d",
	                           haveSource, haveManager];
	FBPDiag(@"notify", @"%@", line);
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(8 * NSEC_PER_SEC)),
	               dispatch_get_main_queue(), ^{
		FBPDiag(@"notify", @"%@ (8s after launch)", line);
	});
}

static void fbpListOrderImageLoaded(const struct mach_header *header, intptr_t slide) {
	fbpInstallListOrder();
}

%ctor {
	@autoreleasepool {
		fbpInstallListOrder();
		_dyld_register_func_for_add_image(&fbpListOrderImageLoaded);
	}
}
