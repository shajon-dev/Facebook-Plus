// Make Facebook fetch and show a notification that its server only hinted at.
//
// A real notification carries an alert and mutable-content:1, so iOS runs the
// service extension. A Facebook notification arrives as content-available:1
// with no alert and "pim":{"nt":"badge_update"}, which iOS refuses to present
// (UNErrorDomain 2002), so the extension never runs and only the badge moves.
// The text is meant to be fetched, but the background-fetch observer sees
// nt == badge_update, takes the badge-only branch, and never reaches
// FBPushNotifClientSyncManager, which would fetch by pnid and post through
// Facebook's own pipeline. So that sync is run afterwards with the session the
// observer already holds. Everything but the trigger is Facebook's own code,
// and a missing class, selector or ivar means no hook at all.

#import <objc/runtime.h>
#import <objc/message.h>
#import <UIKit/UIKit.h>

#import "FBPlus.h"
#import "FBPPrefs.h"
#import "FBPNotifyList.h"
#import <dlfcn.h>

#import "FBPTrace.h"
#import "Header.h"

@interface FBPClientSyncTrigger: NSObject
- (instancetype)initWithName:(NSString *)name withDelay:(NSInteger)delay andExtra:(NSString *)extra;
@end

@interface FBPClientSyncNetworker: NSObject
- (instancetype)initWithSession:(id)session;
@end

@interface FBPClientSyncManager: NSObject
- (instancetype)initWithNetworker:(id)networker;
- (void)runWithTrigger:(id)trigger;
- (void)addListener:(id)listener;
@end

@interface FBPUserSessionProbe: NSObject
- (BOOL)isValid;
- (BOOL)hasUser;
@end

// The manager fetches asynchronously on its own queue, so it must outlive this
// method. One live run at a time: the cursor is server-side and Facebook's own
// rate limiter sits behind it.
static id gInFlightManager;

// FBPushNotifClientSyncQueryBuilder is a *page* query, carrying pnids the
// client has already seen, so splicing the push's own pnid in changes nothing;
// the pnid-targeted query lives only in the service extension, the process iOS
// will not start for a contentless push. `count` is an OBJECT, not an
// NSInteger: the builder retains its first declared argument. All five are
// register arguments, so forwarding them is safe either way.

// YES while the sync WE started is in flight, so the query hook below never
// alters a fetch Facebook made for its own reasons.
static BOOL gOurSyncInFlight = NO;

// The FBUserSession the networker needs. No global accessor exists in the main
// binary, so it is taken from whichever of Facebook's objects gets one first.
static id gSession;

// A later valid session replaces an earlier placeholder: the first one a
// process builds is not always the logged-in one.
static BOOL fbpSessionIsUsable(id session) {
	if (!session) return NO;
	if ([session respondsToSelector:@selector(isValid)] && ![session isValid]) return NO;
	if ([session respondsToSelector:@selector(hasUser)] && ![session hasUser]) return NO;
	return YES;
}

static void fbpRememberSession(id session) {
	if (!fbpSessionIsUsable(session)) return;
	if (gSession == session) return;
	gSession = session;
	FBPDiag(@"notify", @"client sync: captured session %@", NSStringFromClass([session class]));
}

static BOOL fbpNotifySeenOnceHere(NSString *key) {
	static NSMutableSet<NSString *> *seen;
	static dispatch_once_t once;
	dispatch_once(&once, ^{ seen = [NSMutableSet set]; });
	@synchronized (seen) {
		if ([seen containsObject:key]) return NO;
		[seen addObject:key];
	}
	return YES;
}

static id fbpIvarValue(id object, const char *name) {
	Ivar ivar = class_getInstanceVariable(object_getClass(object), name);
	return ivar ? object_getIvar(object, ivar) : nil;
}


// What Facebook itself last asked its own list for, so a refresh of ours can
// repeat it rather than invent one. Type encoding v36@0:8q16Q24B32, read off
// -[FBNotificationsDataObservable refreshWithReason:loadSize:shouldClearCache:]
// in FBSharedFramework: the reason is an enum, not a string.
static NSInteger gRefreshReason = 0;
static NSUInteger gRefreshLoadSize = 0;
static BOOL gRefreshRecorded = NO;
static BOOL gRefreshAskable = NO;
// When the list was last asked for a refresh, by Facebook or by us.
static NSTimeInterval gRefreshSeenAt = 0;

// What Facebook asked for on 2026-12-12 at 03:14, used until it asks again in
// this process. Facebook only refreshes when the app is handled, so a session
// spent in the background records nothing and waiting for one waits forever.
static const NSInteger kRefreshReasonSeen = 1;
static const NSUInteger kRefreshLoadSizeSeen = 0;

// The flag, unlike the reason, is ours to choose, and it is the one that
// decides whether the answer may come from rows already held: the dispatched
// block at 0x1af1f38 in FBSharedFramework invalidates -_inMemoryRowCacheTokens
// only when the reason is 6, 7 or 8 or this is YES. See the bridge README.
static const BOOL kRefreshClearsCache = YES;

// Both of Facebook's own refresh entry points land here; the public one is a
// dispatch_async wrapper that nothing Facebook does reaches, so the worker is
// what has to be watched.
static void fbpRecordRefreshArguments(NSInteger reason, NSUInteger loadSize, NSString *where) {
	gRefreshReason = reason;
	gRefreshLoadSize = loadSize;
	gRefreshSeenAt = NSDate.timeIntervalSinceReferenceDate;
	if (gRefreshRecorded) return;
	gRefreshRecorded = YES;
	FBPDiag(@"notify", @"list refresh seen at %@: reason=%ld loadSize=%lu", where, (long)reason,
	        (unsigned long)loadSize);
}

// The least time between two asks. Under the half minute or so iOS lets a woken
// process run, so an ask put off to the end of it still happens.
static const NSTimeInterval kRefreshSpacing = 20;
// How long the process is then held for the answer, a network round trip, and
// for what is posted and taken down after it.
static const NSTimeInterval kRefreshAnswerTime = 8;
// How long a process woken without a list waits for Facebook to load one.
static const NSTimeInterval kEmptyListWait = 6;

static void fbpReadNotificationList(NSString *when);

void fbpStayAwake(NSTimeInterval seconds) {
	UIApplication *app = UIApplication.sharedApplication;
	__block UIBackgroundTaskIdentifier task = UIBackgroundTaskInvalid;
	void (^release)(void) = ^{
		if (task == UIBackgroundTaskInvalid) return;
		UIBackgroundTaskIdentifier held = task;
		task = UIBackgroundTaskInvalid;
		[app endBackgroundTask:held];
	};
	task = [app beginBackgroundTaskWithName:@"FBPlusNotificationTail" expirationHandler:release];
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)),
	               dispatch_get_main_queue(), release);
}

/// One more ask when the spacing allows it, on behalf of every push that landed
/// inside it: without it the end of a burst waits for the next push or for the
/// app to be opened. It goes back through the read, so every guard there is
/// checked again. If iOS suspends the process first the ask is late, not lost.
static void fbpAskAgainAfter(NSTimeInterval wait) {
	static BOOL pending = NO;
	if (pending) return;
	pending = YES;

	fbpStayAwake(wait + 1);
	FBPDiag(@"notify", @"list refresh: asking again in %.0fs", wait);

	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(wait * NSEC_PER_SEC)),
	               dispatch_get_main_queue(), ^{
		pending = NO;
		fbpReadNotificationList(@"for the pushes held off");
	});
}

/// Asks the notifications list for the refresh Facebook itself last asked for.
///
/// A refresh of our own invention was tried before and emptied the user's list,
/// so none is invented here: with no arguments recorded, nothing is asked. It
/// is guarded by a spacing between asks, since pushes arrive in bursts, and by
/// never clearing the cache. FBPNotifyBridge's README has the measurements.
///
/// The process is held for the answer here: nothing else does it, since the
/// client sync lets go of its own hold as soon as its own, shorter, trip ends.
static void fbpAskNotificationListToRefresh(id loader) {
	if (!gRefreshAskable) return;

	static NSTimeInterval lastAsk = 0;
	NSTimeInterval now = NSDate.timeIntervalSinceReferenceDate;
	if (lastAsk > 0 && now >= lastAsk && now - lastAsk < kRefreshSpacing) {
		FBPDiag(@"notify", @"list refresh: asked %.0fs ago, holding off", now - lastAsk);
		fbpAskAgainAfter(kRefreshSpacing - (now - lastAsk) + 0.5);
		return;
	}

	SEL refresh = @selector(refreshWithReason:loadSize:shouldClearCache:);
	id observable = ((id (*)(id, SEL))objc_msgSend)(loader,
	                                                @selector(notificationsDataObservable));
	if (![observable respondsToSelector:refresh]) {
		FBPDiagFail(@"notify", @"list refresh: the loader has no observable to ask");
		return;
	}

	lastAsk = now;
	fbpStayAwake(kRefreshAnswerTime);
	NSInteger reason = gRefreshRecorded ? gRefreshReason : kRefreshReasonSeen;
	NSUInteger loadSize = gRefreshRecorded ? gRefreshLoadSize : kRefreshLoadSizeSeen;
	FBPDiag(@"notify", @"list refresh: asking with reason=%ld loadSize=%lu clearCache=%d (%@)",
	        (long)reason, (unsigned long)loadSize,
	        kRefreshClearsCache, gRefreshRecorded ? @"recorded this launch" : @"last seen");
	((void (*)(id, SEL, NSInteger, NSUInteger, BOOL))objc_msgSend)(observable, refresh, reason,
	                                                               loadSize,
	                                                               kRefreshClearsCache);
}

// A push arrived with the app in front, where nothing is posted for it.
static BOOL gPushWhileInFront = NO;

static void fbpReadList(NSString *when, BOOL secondLook);

/// Facebook fills an empty list by itself soon after a cold launch, so it is
/// given the time to. If it has not even asked by then, nothing else will.
static void fbpLookAgainLater(void) {
	static BOOL pending = NO;
	if (pending) return;
	pending = YES;

	// A few seconds back: on a cold launch its refresh can be on its way already.
	NSTimeInterval since = NSDate.timeIntervalSinceReferenceDate - 5;
	fbpStayAwake(kEmptyListWait + 1);
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kEmptyListWait * NSEC_PER_SEC)),
	               dispatch_get_main_queue(), ^{
		pending = NO;
		if (gRefreshSeenAt > since) {
			FBPDiag(@"notify", @"list read: refreshed meanwhile, nothing to ask");
			return;
		}
		fbpReadList(@"on a second look", YES);
	});
}

static void fbpReadNotificationList(NSString *when) {
	fbpReadList(when, NO);
}

/// Reads what the notifications list holds when a push wakes the app, and asks
/// for a refresh.
///
/// A process woken while it was already alive holds the rows it had and no new
/// ones, and no refresh of Facebook's own follows the push, so without the ask
/// nothing is posted until the app is next opened. With no rows or no session
/// yet it looks a second time, and by then there is nothing an ask could empty.
static void fbpReadList(NSString *when, BOOL secondLook) {
	// Background only, and Inactive counts as in front: a cold launch is
	// Inactive, not Active.
	UIApplicationState state = UIApplication.sharedApplication.applicationState;
	if (state != UIApplicationStateBackground) {
		gPushWhileInFront = YES;
		FBPDiag(@"notify", @"list read: app is not in the background (state=%ld), left for when "
		                   @"it is", (long)state);
		return;
	}

	id session = gSession;
	if (!fbpSessionIsUsable(session)) {
		FBPDiag(@"notify", @"list read: no usable session yet");
		if (!secondLook) fbpLookAgainLater();
		return;
	}

	static id (*serviceWithSession)(id);
	static id (*managerForService)(id);
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		serviceWithSession = (id (*)(id))dlsym(RTLD_DEFAULT, "FBNotificationsServiceWithSession");
		managerForService = (id (*)(id))
			dlsym(RTLD_DEFAULT, "FBNotificationsSyncManagerForNotificationsService");
	});
	if (!serviceWithSession || !managerForService) {
		if (fbpNotifySeenOnceHere(@"list-read-exports")) {
			FBPDiagFail(@"notify", @"list read: FBSharedFramework entry points not found");
		}
		return;
	}

	@try {
		id service = serviceWithSession(session);
		id manager = service ? managerForService(service) : nil;
		id loader = manager ? [manager valueForKey:@"_notificationsDataLoader"] : nil;
		NSArray *rows = ((id (*)(id, SEL))objc_msgSend)(loader, @selector(notificationRows));
		NSUInteger held = [rows isKindOfClass:NSArray.class] ? rows.count : 0;
		FBPDiag(@"notify", @"list read: %lu row(s) in hand %@",
		        (unsigned long)held, when);
		if (held > 0 || secondLook) {
			fbpAskNotificationListToRefresh(loader);
		} else {
			fbpLookAgainLater();
		}
	} @catch (NSException *exception) {
		FBPDiagFail(@"notify", @"list read: threw %@", exception.name);
	}
}

// Whether the last push has had its second ask.
static BOOL gAskedOnceMore = NO;

BOOL fbpAskListOnceMore(void) {
	if (gAskedOnceMore) return NO;
	gAskedOnceMore = YES;
	fbpReadNotificationList(@"for a placeholder still standing");
	return YES;
}

/// Does for those pushes, once the app is put down, what a push in the background
/// gets at once. The flag outlives the ask until the answer has had its time, so
/// coming straight back to the app leaves it standing for the next time.
static void fbpReadListWhenPutDown(void) {
	if (!gPushWhileInFront || !FBPEnabled(FBPKeyNotifClientSync)) return;

	fbpStayAwake(kRefreshAnswerTime);
	fbpReadNotificationList(@"as the app was put down");
	// A second short of that hold: suspended first, the flag would never clear.
	dispatch_after(
		dispatch_time(DISPATCH_TIME_NOW, (int64_t)((kRefreshAnswerTime - 1) * NSEC_PER_SEC)),
		dispatch_get_main_queue(), ^{
		if (UIApplication.sharedApplication.applicationState == UIApplicationStateBackground) {
			gPushWhileInFront = NO;
		}
	});
}

// A push-woken process is suspended within seconds and the sync is a network
// round trip, so without an assertion it is cut off before anything is posted.
static UIBackgroundTaskIdentifier gBackgroundTask = UIBackgroundTaskInvalid;

static void fbpEndBackgroundTask(void) {
	if (gBackgroundTask == UIBackgroundTaskInvalid) return;
	UIBackgroundTaskIdentifier task = gBackgroundTask;
	gBackgroundTask = UIBackgroundTaskInvalid;
	[UIApplication.sharedApplication endBackgroundTask:task];
}

static void fbpBeginBackgroundTask(void) {
	if (gBackgroundTask != UIBackgroundTaskInvalid) return;
	gBackgroundTask = [UIApplication.sharedApplication
	    beginBackgroundTaskWithName:@"FBPlusNotificationSync"
	              expirationHandler:^{
		FBPDiag(@"notify", @"client sync: background time expired");
		fbpEndBackgroundTask();
	}];
	FBPDiag(@"notify", @"client sync: holding background task %lu (remaining %.1fs)",
	           (unsigned long)gBackgroundTask,
	           UIApplication.sharedApplication.backgroundTimeRemaining);
}

// -addListener: takes anything; these two selectors are the whole protocol.
@interface FBPClientSyncListener: NSObject
@end

@implementation FBPClientSyncListener

- (void)pushNotifClientSyncManagerSucceeded {
	FBPDiag(@"notify", @"client-sync: SUCCEEDED");
	gOurSyncInFlight = NO;
	fbpEndBackgroundTask();
	gInFlightManager = nil;
}

- (void)pushNotifClientSyncManagerFailedWithError:(NSError *)error {
	FBPDiagFail(@"notify", @"client-sync: FAILED — %@", error.localizedDescription ?: error);
	gOurSyncInFlight = NO;
	fbpEndBackgroundTask();
	gInFlightManager = nil;
}

@end

static FBPClientSyncListener *gListener;

static void fbpRunClientSync(id observer, NSString *pnid) {
	FBPDiag(@"notify", @"client sync: driven by us (pnid %@)", pnid ?: @"(none)");
	if (!FBPEnabled(FBPKeyNotifClientSync)) {
		FBPDiag(@"notify", @"client sync: disabled in settings");
		return;
	}

	gAskedOnceMore = NO;
	fbpReadNotificationList(@"when the push arrived");

	Class networkerClass = objc_getClass("FBPushNotifClientSyncGraphQLNetworker");
	Class managerClass = objc_getClass("FBPushNotifClientSyncManager");
	Class triggerClass = objc_getClass("FBPushNotifClientSyncSimpleTrigger");
	if (!networkerClass || !managerClass || !triggerClass) {
		FBPDiag(@"notify", @"client sync: missing class (networker=%d manager=%d trigger=%d)",
		           networkerClass != nil, managerClass != nil, triggerClass != nil);
		return;
	}

	id session = observer ? fbpIvarValue(observer, "_session") : nil;
	if (session) fbpRememberSession(session);
	if (!session) session = gSession;
	if (!session) {
		FBPDiag(@"notify", @"client sync: no session yet — nothing to run with");
		return;
	}
	FBPDiag(@"notify", @"client sync: session %@", NSStringFromClass([session class]));

	@try {
		FBPClientSyncNetworker *networker = [[networkerClass alloc] initWithSession:session];
		if (!networker) return;

		FBPClientSyncManager *manager = [[managerClass alloc] initWithNetworker:networker];
		if (!manager) return;

		// Delay 0: the push has arrived. The extra is the pnid; without it the
		// sync asks for nothing in particular and returns succeeded-but-empty.
		FBPClientSyncTrigger *trigger =
			[[triggerClass alloc] initWithName:@"FBPlusBadgeUpdate" withDelay:0 andExtra:pnid];
		FBPDiag(@"notify", @"client sync: trigger extra %@", pnid ?: @"(none)");
		if (!trigger) return;

		if (!gListener) gListener = [[FBPClientSyncListener alloc] init];
		if ([manager respondsToSelector:@selector(addListener:)]) {
			[manager addListener:gListener];
		}

		gInFlightManager = manager;
		// Set before the run: the query is built asynchronously on Facebook's
		// own queue, so the flag must already be true when it gets there.
		gOurSyncInFlight = YES;
		fbpBeginBackgroundTask();
		FBPDiag(@"notify", @"client sync: running");
		[manager runWithTrigger:trigger];
		FBPDiag(@"notify", @"client sync: runWithTrigger returned");
	} @catch (NSException *exception) {
		gOurSyncInFlight = NO;
		FBPDiagFail(@"notify", @"client-sync: threw %@ — %@", exception.name, exception.reason);
		// A changed initialiser signature lands here, not in a crash.
		gInFlightManager = nil;
	}
}

static BOOL fbpIsBadgeUpdatePush(NSDictionary *userInfo) {
	if (![userInfo isKindOfClass:NSDictionary.class]) return NO;
	NSDictionary *pim = userInfo[@"pim"];
	if (![pim isKindOfClass:NSDictionary.class]) return NO;
	id type = pim[@"nt"];
	return [type isKindOfClass:NSString.class] && [type isEqualToString:@"badge_update"];
}


%group FBPClientSync

%hook FBNotificationsPushNotifClientSyncBackgroundFetchObserver

- (instancetype)initWithSession:(id)session {
	FBPTraceFire("notif.FBNotificationsPushNotifClientSyncBackgroundFetchObserver.initWithSession");
	fbpRememberSession(session);
	return %orig;
}

- (void)handleBackgroundFetchRequest:(id)request {
	FBPTraceFire("notif.FBNotificationsPushNotifClientSyncBackgroundFetchObserver.handleBackgroundFetchRequest");
	%orig;
	// Facebook's own observer. Across two captured pushes this never fired,
	// which is why the line names it: an absent one says the gate is off, and
	// that reads very differently from our own stand-in run.
	FBPDiag(@"notify", @"client-sync: Facebook's own background fetch observer ran");
	fbpRunClientSync(self, nil);
}

%end

%hook FBPushNotifClientSyncGraphQLNetworker

- (instancetype)initWithSession:(id)session {
	FBPTraceFire("notif.FBPushNotifClientSyncGraphQLNetworker.initWithSession");
	fbpRememberSession(session);
	return %orig;
}

%end

// iOS hands the content-available push straight to the app delegate, so this,
// not the observer above, is what fires.
%hook FBBaseAppDelegate

- (void)application:(id)application
    didReceiveRemoteNotification:(NSDictionary *)userInfo
          fetchCompletionHandler:(id)handler {
	FBPTraceFire("notif.FBBaseAppDelegate.didReceiveRemoteNotification");
	%orig;

	// EVERY push that reaches the app, not just the ones this hook acts on: the
	// useful finding here was the *absence* of this call, which is
	// indistinguishable from the hook not being installed. Structure only — the
	// payload carries the user's own notification text.
	NSDictionary *pim = [userInfo isKindOfClass:NSDictionary.class] ? userInfo[@"pim"] : nil;
	id notifType = [pim isKindOfClass:NSDictionary.class] ? pim[@"nt"] : nil;
	NSArray *keys = [userInfo isKindOfClass:NSDictionary.class]
	                    ? [userInfo.allKeys sortedArrayUsingSelector:@selector(compare:)]
	                    : nil;
	FBPDiag(@"notify", @"push to app delegate: keys=%@ nt=%@ badge-update=%d",
	        keys.count ? [keys componentsJoinedByString:@","] : @"(none)",
	        [notifType isKindOfClass:NSString.class] ? notifType : @"(none)",
	        fbpIsBadgeUpdatePush(userInfo));

	if (!fbpIsBadgeUpdatePush(userInfo)) return;

	id pnid = userInfo[@"pnid"];
	if (![pnid isKindOfClass:NSString.class]) {
		NSDictionary *p = userInfo[@"p"];
		pnid = [p isKindOfClass:NSDictionary.class] ? p[@"PushNotifID"] : nil;
	}

	FBPDiag(@"notify", @"client sync: badge-update push delivered to the app delegate");
	fbpRunClientSync(nil, [pnid isKindOfClass:NSString.class] ? pnid : nil);
}

%end

%hook FBPushNotifClientSyncQueryBuilder

+ (id)builderWithCount:(id)count
                cursor:(id)cursor
              deviceId:(id)deviceId
             extraData:(id)extraData
                 pnids:(id)pnids {
	FBPTraceFire("notif.FBPushNotifClientSyncQueryBuilder.builderWithCount");

	// The cursor is Unix seconds and the page reaches BACKWARDS from it, so for
	// our own run only it is moved past now.
	id effectiveCursor = cursor;
	if (gOurSyncInFlight && cursor) {
		NSTimeInterval ahead = NSDate.date.timeIntervalSince1970 + 60;
		if ([cursor isKindOfClass:NSString.class]) {
			effectiveCursor = [NSString stringWithFormat:@"%.0f", ahead];
		} else if ([cursor isKindOfClass:NSNumber.class]) {
			effectiveCursor = @((long long)ahead);
		}
	}

	// The count, not the hundreds of pnids: an array description spans lines.
	NSUInteger pnidCount =
		[pnids isKindOfClass:NSArray.class] ? ((NSArray *)pnids).count : 0;

	// Every answer has been "0 push(es)" and a cursor past now did not change it,
	// so the suspect is the device asked about: re-signing changes the vendor.
	// A length cannot tell one UUID from another, so it is compared with the
	// vendor's here. Never printed: it is the user's, and logs go public.
	NSString *device = @"(not a string)";
	if (!deviceId) {
		device = @"(nil)";
	} else if ([deviceId isKindOfClass:NSString.class]) {
		NSUInteger length = ((NSString *)deviceId).length;
		NSString *vendor = UIDevice.currentDevice.identifierForVendor.UUIDString;
		NSString *match = !vendor ? @"unknown"
		                  : [vendor caseInsensitiveCompare:deviceId] == NSOrderedSame ? @"yes" : @"no";
		device = length ? [NSString stringWithFormat:@"%lu chars, vendor's=%@",
		                                             (unsigned long)length, match]
		                : @"(empty)";
	}

	FBPDiag(@"notify", @"client-sync query: count=%@ cursor=%@%@ pnids=%lu deviceId=%@ ours=%d",
	        count ?: @"(nil)", cursor ?: @"(nil)",
	        effectiveCursor == cursor ? @"" : [NSString stringWithFormat:@" -> %@", effectiveCursor],
	        (unsigned long)pnidCount, device, gOurSyncInFlight);

	return %orig(count, effectiveCursor, deviceId, extraData, pnids);
}

%end

%hook FBPushNotifClientSyncManager

- (void)evaluatePush:(id)push {
	FBPTraceFire("notif.FBPushNotifClientSyncManager.evaluatePush");
	FBPDiag(@"notify", @"client sync: evaluating a fetched push");
	%orig;
}

%end

%hook FBPushNotifClientSyncLocalFilterResult

- (id)dropWithReason:(id)reason {
	FBPTraceFire("notif.FBPushNotifClientSyncLocalFilterResult.dropWithReason");
	FBPDiag(@"notify", @"client sync: dropped — %@", reason);
	return %orig;
}

%end

%end  // group FBPClientSync

// Widest net: a push-woken launch builds a session before the delegate gets
// the payload, which the narrower initWithSession: hooks miss.



/// One field of a push row, short enough to sit on a log line.
static NSString *fbpAnswerFieldValue(id owner, NSString *key) {
	id value = nil;
	@try {
		value = [owner valueForKey:key];
	} @catch (NSException *exception) {
		return @"(threw)";
	}
	if (!value) return @"nil";
	if ([value respondsToSelector:@selector(count)]) {
		return [NSString stringWithFormat:@"%@(%lu)", NSStringFromClass([value class]),
		                  (unsigned long)[value count]];
	}
	NSString *text = [value description] ?: @"";
	if (text.length > 80) text = [[text substringToIndex:80] stringByAppendingString:@"…"];
	return text;
}

/// A push the fetch returned, as its class and its own declared fields rather
/// than its description. These models resolve their fields off a Pando tree and
/// a full description runs to thousands of lines, so the properties are walked
/// up the superclass chain the way FBPLocalNotify probes a notification object.
static NSString *fbpDescribeResult(id value) {
	if (!value) return @"(nil)";

	NSMutableString *line =
		[NSMutableString stringWithString:NSStringFromClass([value class])];
	NSMutableArray<NSString *> *fields = [NSMutableArray array];
	Class cursor = [value class];
	while (cursor && cursor != NSObject.class && fields.count < 24) {
		unsigned int total = 0;
		objc_property_t *properties = class_copyPropertyList(cursor, &total);
		for (unsigned int i = 0; i < total && fields.count < 24; i++) {
			NSString *key = @(property_getName(properties[i]));
			[fields addObject:[NSString stringWithFormat:@"%@=%@", key,
			                            fbpAnswerFieldValue(value, key)]];
		}
		free(properties);
		cursor = class_getSuperclass(cursor);
	}

	if (fields.count) {
		[line appendFormat:@" · %@", [fields componentsJoinedByString:@" "]];
	} else {
		// A Pando-backed model declares no properties at all, so a prefix of
		// the description is better than reporting an object with no fields.
		NSString *text = [value description] ?: @"";
		if (text.length > 300) text = [[text substringToIndex:300] stringByAppendingString:@"…"];
		[line appendFormat:@" (no declared fields) %@", text];
	}
	return line;
}



// Kept in a group of its own because it is installed only when the selector
// exists. Logos creates a method it cannot find rather than failing, so a hook
// on a renamed selector would sit there never firing, and an absent log line
// would read as "the fetch did not happen" when it means "the hook did not
// take". The selector was last confirmed on Facebook 590.
%group FBPClientSyncAnswer

%hook FBPushNotifClientSyncGraphQLNetworker

// The fetch reports success and the store stays empty, so the one thing not
// yet seen is what the server actually answered. The handler is wrapped only
// when its signature says it is safe to: anything else is logged and passed
// through untouched, because calling a block with the wrong shape would crash
// the fetch this is trying to observe.
- (void)FBPushNotifClientSyncGraphQLNetworkRequestWithTrigger:(id)trigger
                                           completionHandler:(id)handler
                                                       queue:(id)queue {
	if (!handler) {
		%orig;
		return;
	}
	// The shape was verified at install from the method's own type encoding,
	// which is why this wraps without asking the block: the block descriptors
	// in this part of the binary all point their signature slot at the same
	// empty string, so the block cannot be asked.
	void (^original)(NSArray *, NSError *) = handler;
	%orig(trigger, ^(NSArray *pushes, NSError *error) {
		FBPDiag(@"notify", @"client-sync answer: %lu push(es)%@",
		        (unsigned long)pushes.count,
		        error ? [NSString stringWithFormat:@" error=%@", error] : @"");
		for (id push in pushes) {
			FBPDiag(@"notify", @"client-sync answer item: %@", fbpDescribeResult(push));
		}
		original(pushes, error);
	}, queue);
}

%end

// The response callback reads the page cursor out of the model and stores it
// immediately before it reads the edges, and it only gets that far when the
// update passed the service-status guard. So counting calls here counts the
// updates that were not discarded — which is what tells an empty answer apart
// from an answer that was thrown away before anyone looked at it.
//
// It is a class method on the helper, so it is reachable by name; the callback
// itself is a bare block with no selector and would need an address.
%hook FBPushNotifClientSyncGraphQLNetworkerHelper

+ (void)updateStoredPageCursor:(id)cursor {
	FBPDiag(@"notify", @"client-sync update accepted · cursor=%@", cursor ?: @"(nil)");
	%orig;
}

%end

%end  // group FBPClientSyncAnswer


%group FBPSessionCapture

%hook FBUserSession

- (instancetype)init {
	FBPTraceFire("notif.FBUserSession.init");
	id session = %orig;
	fbpRememberSession(session);
	return session;
}

- (instancetype)initWithApiSessionStore:(id)store {
	FBPTraceFire("notif.FBUserSession.initWithApiSessionStore");
	id session = %orig;
	fbpRememberSession(session);
	return session;
}

%end

%end  // group FBPSessionCapture

%group FBPNotifListRefresh

%hook FBNotificationsDataObservable

- (void)refreshWithReason:(NSInteger)reason
                 loadSize:(NSUInteger)loadSize
         shouldClearCache:(BOOL)shouldClearCache {
	fbpRecordRefreshArguments(reason, loadSize, @"wrapper");
	%orig;
}

%end

%end  // group FBPNotifListRefresh

%group FBPNotifListRefreshWorker

%hook FBNotificationsDataObservable

- (void)_refreshWithReason:(NSInteger)reason loadSize:(NSUInteger)loadSize isRetry:(BOOL)isRetry {
	// A retry carries the arguments of the attempt that failed, so it is read
	// but not recorded as the shape to repeat.
	if (!isRetry) fbpRecordRefreshArguments(reason, loadSize, @"worker");
	%orig;
}

%end

%end  // group FBPNotifListRefreshWorker

%ctor {
	Class delegate = objc_getClass("FBBaseAppDelegate");
	if (!delegate ||
	    !class_getInstanceMethod(
	        delegate,
	        @selector(application:didReceiveRemoteNotification:fetchCompletionHandler:))) {
		FBPDiag(@"notify", @"client sync: app delegate class or selector missing — hook not installed");
		return;
	}
	if (!objc_getClass("FBPushNotifClientSyncManager")) {
		FBPDiag(@"notify", @"client sync: no client-sync manager in this build — hook not installed");
		return;
	}
	FBPDiag(@"notify", @"client sync: hook installed");
	%init(FBPClientSync);
	[NSNotificationCenter.defaultCenter
	    addObserverForName:UIApplicationDidEnterBackgroundNotification
	                object:nil
	                 queue:nil
	            usingBlock:^(__unused NSNotification *note) {
		fbpReadListWhenPutDown();
	}];

	// Only where Facebook still declares it: see the group's own comment.
	SEL request =
		@selector(FBPushNotifClientSyncGraphQLNetworkRequestWithTrigger:completionHandler:queue:);
	Class networker = objc_getClass("FBPushNotifClientSyncGraphQLNetworker");
	Method requestMethod = networker ? class_getInstanceMethod(networker, request) : NULL;
	const char *encoding = requestMethod ? method_getTypeEncoding(requestMethod) : NULL;
	// The handler is (NSArray *, NSError *) — read three ways out of the
	// binary: the method's own type string in __TEXT, the success call site
	// passing (array, nil), and the failure one passing (empty array, error).
	//
	// The runtime hands back the stripped encoding, without the class names
	// the binary carries, so what is checked is the shape: three arguments
	// after self and _cmd, the middle one a block, at the offsets Facebook
	// compiled. A build that moves them leaves the wrapper out.
	BOOL shapeKnown = encoding && strncmp(encoding, "v40@0:8@16@?24@32", 17) == 0;
	Class helper = objc_getClass("FBPushNotifClientSyncGraphQLNetworkerHelper");
	BOOL helperKnown =
		helper && class_getClassMethod(helper, @selector(updateStoredPageCursor:));
	if (shapeKnown && helperKnown) {
		%init(FBPClientSyncAnswer);
		// Repeated on a delay for the same reason the summary in
		// FBPLocalNotify is: FBPLogClearIfDue() runs from FBPEntry's
		// constructor and wipes whatever the constructors wrote before it.
		NSString *installed =
			[NSString stringWithFormat:@"client-sync answer logging installed · %s", encoding];
		FBPDiag(@"notify", @"%@", installed);
		dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(8 * NSEC_PER_SEC)),
		               dispatch_get_main_queue(), ^{
			FBPDiag(@"notify", @"%@ (8s after launch)", installed);
		});
	} else if (shapeKnown) {
		FBPDiagFail(@"notify", @"client-sync answer logging off — no "
		                       @"FBPushNotifClientSyncGraphQLNetworkerHelper +updateStoredPageCursor:");
	} else {
		NSString *off =
			[NSString stringWithFormat:@"client-sync answer logging OFF — handler shape is %s",
			                           encoding ?: "(selector absent)"];
		FBPDiagFail(@"notify", @"%@", off);
		dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(8 * NSEC_PER_SEC)),
		               dispatch_get_main_queue(), ^{
			FBPDiagFail(@"notify", @"%@ (8s after launch)", off);
		});
	}

	// Both selectors take (NSInteger, NSUInteger, BOOL). Calling one that does
	// not would corrupt its arguments, so the encoding is compared rather than
	// trusted, and a build that changes it says so instead of misbehaving.
	static const char *const kRefreshTypes = "v36@0:8q16Q24B32";
	Class observable = objc_getClass("FBNotificationsDataObservable");
	struct { SEL selector; const char *name; BOOL ask; } refreshes[] = {
		{@selector(refreshWithReason:loadSize:shouldClearCache:), "wrapper", YES},
		{@selector(_refreshWithReason:loadSize:isRetry:), "worker", NO},
	};
	for (size_t i = 0; i < sizeof(refreshes) / sizeof(refreshes[0]); i++) {
		Method method = observable ? class_getInstanceMethod(observable, refreshes[i].selector)
		                           : NULL;
		const char *types = method ? method_getTypeEncoding(method) : NULL;
		if (types && strcmp(types, kRefreshTypes) == 0) {
			if (refreshes[i].ask) {
				%init(FBPNotifListRefresh);
				gRefreshAskable = YES;
			} else {
				%init(FBPNotifListRefreshWorker);
			}
			continue;
		}
		FBPDiagFail(@"notify", @"list refresh %s unusable: encoding %s, expected %s",
		            refreshes[i].name, types ?: "(absent)", kRefreshTypes);
	}
	if (!gRefreshAskable) {
		FBPDiagFail(@"notify", @"a push that wakes an already-running process will stay silent "
		                       @"until the app is opened");
	}

	Class userSession = objc_getClass("FBUserSession");
	if (userSession && class_getInstanceMethod(userSession, @selector(init))) {
		%init(FBPSessionCapture);
	} else {
		FBPDiag(@"notify", @"client sync: no FBUserSession class — session capture off");
	}
}
