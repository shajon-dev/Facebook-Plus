// The notifications page, newest first.
//
// Facebook draws the page from -[FBNotificationsRenderData notificationsRows]
// in the order the server sent, which within a group is its ranking rather
// than time, so an hour-old notification sits above a one-minute-old one.
//
// Two things make this more delicate than a sort. The "New", "Today" and
// "Earlier" captions are rows in the same flat array, not sections, so each
// run between two of them is sorted on its own. And the array is a
// PNPandoPaginableList, the very object Facebook calls
// -loadNextPageWithService: on, so it keeps its identity and only its backing
// array is reordered, reached by the ivar's name rather than an offset.
//
// Nothing about a row's own shape is written down. Facebook moves it without
// warning: the row was once wrapped in a node model behind -rowContent, and
// the day that wrapper went away the sort went quiet. So a row is asked what
// it has. Today's pair is tried first and costs nothing; once it stops
// answering, every plain getter on the row, and on whatever each of those
// answers, is tried until one gives a value that reads like a time. The answer
// is kept per class, so one row of each shape pays for the look around.

#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <string.h>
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

/// A date, however this build spells one: an NSDate, or a Unix timestamp in
/// seconds or milliseconds, as a number or a string. The range test is what
/// makes that safe, since an id or a count is not a plausible sent time.
static NSDate *fbpSortAsDate(id value) {
	if ([value isKindOfClass:NSDate.class]) return value;

	double seconds = 0;
	if ([value isKindOfClass:NSNumber.class]) {
		seconds = [(NSNumber *)value doubleValue];
	} else if ([value isKindOfClass:NSString.class] && [(NSString *)value length] >= 9) {
		seconds = [(NSString *)value doubleValue];
	} else {
		return nil;
	}

	if (seconds > 1.0e12) seconds /= 1000.0;             // milliseconds
	if (seconds < 1262304000.0) return nil;              // before 2010
	if (seconds > NSDate.date.timeIntervalSince1970 + 86400.0) return nil;
	return [NSDate dateWithTimeIntervalSince1970:seconds];
}

/// Does this selector name read as the moment a notification was sent?
///
/// Ranked, so the best name on the object wins rather than the first: a
/// "sent" beats a "created", and either beats a bare "time". 0 is no.
static int fbpSortTimeNameRank(const char *name) {
	if (!name || strstr(name, "Seen") || strstr(name, "seen")) return 0;
	if (strcasestr(name, "sent")) return 3;
	if (strcasestr(name, "creat") || strcasestr(name, "publish")) return 2;
	if (strcasestr(name, "time") || strcasestr(name, "stamp") || strcasestr(name, "date")) return 1;
	return 0;
}

/// Only a plain object-returning getter of no arguments: an "as…" fragment
/// cast hands back the same object under another face, and new, copy,
/// mutableCopy or init carry ownership that calling them blind gets wrong.
static BOOL fbpSortIsPlainGetter(Method method) {
	// By shape, not by the encoding string: that carries frame offsets, so
	// "@@:" is what a method is described as and never what it is written as.
	if (method_getNumberOfArguments(method) != 2) return NO;   // self and _cmd
	char *returnType = method_copyReturnType(method);
	BOOL answersObject = returnType && returnType[0] == '@';
	free(returnType);
	if (!answersObject) return NO;

	const char *name = sel_getName(method_getName(method));
	if (name[0] == '_') return NO;
	if (strncmp(name, "as", 2) == 0) return NO;
	if (strncmp(name, "new", 3) == 0 || strncmp(name, "copy", 4) == 0) return NO;
	if (strncmp(name, "mutableCopy", 11) == 0 || strncmp(name, "init", 4) == 0) return NO;
	return YES;
}

/// The best-named getter on this object that really answers a date.
static NSString *fbpSortDateGetter(id object) {
	if (!object) return nil;

	unsigned int count = 0;
	Method *methods = class_copyMethodList(object_getClass(object), &count);
	if (!methods) return nil;

	NSString *best = nil;
	int bestRank = 0;
	for (unsigned int i = 0; i < count; i++) {
		if (!fbpSortIsPlainGetter(methods[i])) continue;
		SEL selector = method_getName(methods[i]);
		int rank = fbpSortTimeNameRank(sel_getName(selector));
		if (rank <= bestRank) continue;
		if (!fbpSortAsDate(fbpSortSend(object, selector))) continue;
		best = NSStringFromSelector(selector);
		bestRank = rank;
	}
	free(methods);
	return best;
}

/// How to reach a sent time from a row of this class: the getter that reaches
/// the notification, empty when the row answers itself, then the getter that
/// answers the date. nil when this class carries no date at all.
static NSArray<NSString *> *fbpSortDiscoverPath(id row) {
	// The shape as it stands. Tried first so a build that has not moved is
	// never probed.
	if (fbpSortAsDate(fbpSortSend(fbpSortSend(row, @selector(notif)),
	                              @selector(notifSentTime)))) {
		return @[@"notif", @"notifSentTime"];
	}

	NSString *onTheRow = fbpSortDateGetter(row);
	if (onTheRow) return @[@"", onTheRow];

	unsigned int count = 0;
	Method *methods = class_copyMethodList(object_getClass(row), &count);
	if (!methods) return nil;

	NSArray<NSString *> *found = nil;
	for (unsigned int i = 0; i < count && !found; i++) {
		if (!fbpSortIsPlainGetter(methods[i])) continue;
		SEL selector = method_getName(methods[i]);
		id child = fbpSortSend(row, selector);
		if (!child || child == row) continue;
		NSString *date = fbpSortDateGetter(child);
		if (date) found = @[NSStringFromSelector(selector), date];
	}
	free(methods);
	return found;
}

/// The path for a row class, worked out once and kept. A class that carries no
/// date is remembered too, so a caption is not re-probed for every page.
static NSArray<NSString *> *fbpSortPathForRow(id row) {
	static NSMutableDictionary<NSString *, NSArray *> *paths;
	static dispatch_once_t once;
	dispatch_once(&once, ^{ paths = [NSMutableDictionary dictionary]; });

	NSString *className = NSStringFromClass(object_getClass(row));
	@synchronized (paths) {
		NSArray *known = paths[className];
		if (known) return known.count ? known : nil;

		NSArray *found = fbpSortDiscoverPath(row) ?: @[];
		paths[className] = found;
		if (found.count) {
			NSString *route = [found[0] length]
				? [NSString stringWithFormat:@"-%@ -> -%@", found[0], found[1]]
				: [NSString stringWithFormat:@"-%@", found[1]];
			FBPDiag(@"notify", @"list sort: %@ dated through %@", className, route);
		}
		return found.count ? found : nil;
	}
}

/// When a row's notification was sent, or nil for anything that is not one.
static NSDate *fbpSortSentTime(id row) {
	// A native-template row is the page's own furniture: a bucket caption, the
	// see-more button. It is not a notification whatever it carries, so it is
	// never asked for a date and never moves.
	if (fbpSortSend(row, @selector(ntSubtype))) return nil;

	NSArray<NSString *> *path = fbpSortPathForRow(row);
	if (!path) return nil;

	id target = [path[0] length] ? fbpSortSend(row, NSSelectorFromString(path[0])) : row;
	return fbpSortAsDate(fbpSortSend(target, NSSelectorFromString(path[1])));
}

/// Newest first within each run of notifications.
///
/// A row with no sent time is a fence: it stays where it is and the rows on
/// either side sort apart. So nothing moves across its own caption, and a row
/// whose date cannot be read is left alone rather than swept to one end.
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

#if FBP_DIAG
// Stand-ins for a shape Facebook has not shipped: a row that keeps its
// notification under another name and dates it with a Unix number, and a piece
// of the page's furniture. If the look-around can date the first and still
// refuses to move the second, it will survive the next rename.
@interface FBPSortProbeNotif : NSObject
@end
@implementation FBPSortProbeNotif
- (id)createdTimestamp { return @(1796900000); }
@end

@interface FBPSortProbeRow : NSObject
@end
@implementation FBPSortProbeRow
- (id)activity { return [FBPSortProbeNotif new]; }
@end

@interface FBPSortProbeFurniture : NSObject
@end
@implementation FBPSortProbeFurniture
- (id)ntSubtype { return @"BUCKET_HEADER"; }
@end

static void fbpSortSelfCheck(void) {
	BOOL dated = fbpSortSentTime([FBPSortProbeRow new]) != nil;
	BOOL moved = fbpSortSentTime([FBPSortProbeFurniture new]) != nil;
	FBPDiag(@"notify", @"list sort self-check: renamed shape %@, furniture %@",
	        dated ? @"dated" : @"MISSED", moved ? @"MOVED" : @"left alone");
}
#endif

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

#if FBP_DIAG
	fbpSortSelfCheck();
#endif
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
