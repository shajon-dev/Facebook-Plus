// Post the banner ourselves, out of text Facebook has already fetched.
//
// A like, comment, tag or friend request arrives in one of two shapes. One
// carries its content sealed, and Facebook's own extension opens it, so nothing
// here is needed. The other carries routing and nothing to open, and that is
// the one this file exists for: iOS wakes the app in the background, where
// FBPNotifClientSync.xm runs Facebook's own client sync.
//
// That sync reports SUCCEEDED and posts nothing. -evaluatePush: is never
// reached because the answer's rows are dropped before it: they are page rows,
// and the mapper casts each to a push row, which they are not. See
// FBPNotifyBridge/README.md for what was read out of the binaries.
//
// So the text is watched for instead. The chokepoint is Facebook's own store,
// -[FBNotificationsSQLiteManager saveObject:toTable:]: every path that persists
// a notification goes through it, and its schema is generic (id + data BLOB),
// so what it is handed is the model object with its text still on it. Hooking
// the write means no table name to hardcode, no archive format to parse and no
// fetch to drive. -[FBPushNotifClientSyncManager evaluatePush:] is hooked as
// the other end of the same question, before Facebook's own filters and dedup
// directory can drop a push.
//
// Neither object's class is documented and both may be renamed, so the text is
// found by probing candidate accessors with -respondsToSelector: and unwrapping
// whatever answers (NSString, or NSAttributedString / FBNotificationText
// through -string), so a release that renames some of them still works.
//
// A post is not a banner: in the foreground the app's own delegate decides, so
// FBPLocalNotifyPresent answers for ours rather than letting Facebook's silence it.
//
// The list carries more than the sentence: the names Facebook sets in bold, a
// picture and the link a tap follows. The banner takes its title, its image and
// its tap from those, each optional, so a rename costs only that one.
//
// It never posts while the app is foreground-active: FBPNotifClientSync asks the
// list again once the app is put down, and what was seen meanwhile stays quiet.
// It never posts the same notification twice (identifiers are claimed in a
// bounded persisted set, and -addNotificationRequest:withCompletionHandler: is
// hooked so an identifier Facebook posts itself is claimed too), and never
// requests authorization, which cannot be answered from a background wake. It
// shares the notifClientSync preference because the two halves are one promise.
//
// Logging goes through FBPDiag(@"notify", …), compiled into the release build,
// because this feature's failure mode is "nothing happened" — which an absent
// log cannot tell apart from "the hook never ran". The always-on lines carry
// structure and never content: class names, the table, which accessor
// answered, text *lengths*, the identifier and the decision.

#import <objc/runtime.h>
#import <UIKit/UIKit.h>
#import <UserNotifications/UserNotifications.h>

#import "FBPlus.h"
#import "FBPPrefs.h"
#import "FBPNotifyList.h"
#import <dlfcn.h>

#import "FBPTrace.h"
#import "Header.h"

@interface FBPNotifText: NSObject
- (NSString *)string;
@end

#pragma mark - Keeping the record readable

// Once per kind, not once per row. Unsynchronized on purpose: two threads
// racing log twice, where a lock on Facebook's save path would cost more.
static BOOL fbpNotifySeenOnce(NSString *key) {
	static NSMutableSet<NSString *> *seen;
	static dispatch_once_t onceToken;
	dispatch_once(&onceToken, ^{
		seen = [NSMutableSet set];
	});

	if (key.length == 0 || [seen containsObject:key]) {
		return NO;
	}
	if (seen.count < 256) {
		[seen addObject:key];
	}
	return YES;
}

// The object's declared property names, capped: what turns "no text found"
// into the next accessor to try, and names Facebook's API, not user data.
static NSString *fbpNotifyPropertyNames(id object) {
	Class cls = [object class];
	NSMutableArray<NSString *> *names = [NSMutableArray array];

	while (cls && cls != NSObject.class && names.count < 40) {
		unsigned int count = 0;
		objc_property_t *properties = class_copyPropertyList(cls, &count);
		if (properties) {
			for (unsigned int i = 0; i < count && names.count < 40; i++) {
				const char *name = property_getName(properties[i]);
				if (name) {
					[names addObject:@(name)];
				}
			}
			free(properties);
		}
		cls = class_getSuperclass(cls);
	}

	return names.count > 0 ? [names componentsJoinedByString:@","] : @"(none)";
}

#pragma mark - Which identifiers have already been shown

// Mirrors kSuiteName in src/Core/FBPPrefs.m, read directly because this
// persists an array, which that store does not carry — and a push-woken process
// is a fresh one, so an in-memory set forgets between pushes.
static NSString *const kFBPNotifySuite = @"com.shajon.fbplus";
static NSString *const kFBPNotifyPostedKey = @"localNotifyPostedIDs";

static const NSUInteger kFBPNotifyPostedLimit = 200;

static NSObject *fbpNotifyLock(void) {
	static NSObject *lock;
	static dispatch_once_t onceToken;
	dispatch_once(&onceToken, ^{
		lock = [NSObject new];
	});
	return lock;
}

// YES when this identifier was not shown before and is now claimed. Read, test
// and write are one critical section: the hooks run on Facebook's own queues.
static BOOL fbpNotifyClaim(NSString *identifier) {
	if (identifier.length == 0) {
		return NO;
	}

	@synchronized (fbpNotifyLock()) {
		NSUserDefaults *store = [[NSUserDefaults alloc] initWithSuiteName:kFBPNotifySuite];
		if (!store) {
			return NO;
		}

		id stored = [store objectForKey:kFBPNotifyPostedKey];
		NSArray *posted = [stored isKindOfClass:NSArray.class] ? (NSArray *)stored : @[];
		if ([posted containsObject:identifier]) {
			return NO;
		}

		NSMutableArray *updated = [posted mutableCopy];
		[updated addObject:identifier];
		if (updated.count > kFBPNotifyPostedLimit) {
			[updated removeObjectsInRange:NSMakeRange(0, updated.count - kFBPNotifyPostedLimit)];
		}
		[store setObject:[updated copy] forKey:kFBPNotifyPostedKey];
		return YES;
	}
}

static BOOL fbpNotifyIsClaimed(NSString *identifier) {
	@synchronized (fbpNotifyLock()) {
		NSUserDefaults *store = [[NSUserDefaults alloc] initWithSuiteName:kFBPNotifySuite];
		id stored = [store objectForKey:kFBPNotifyPostedKey];
		return [stored isKindOfClass:NSArray.class] && [stored containsObject:identifier];
	}
}

// For a post iOS refused: nothing was shown, so a later load may try again.
static void fbpNotifyUnclaim(NSString *identifier) {
	@synchronized (fbpNotifyLock()) {
		NSUserDefaults *store = [[NSUserDefaults alloc] initWithSuiteName:kFBPNotifySuite];
		id stored = [store objectForKey:kFBPNotifyPostedKey];
		if (![stored isKindOfClass:NSArray.class]) return;
		NSMutableArray *left = [stored mutableCopy];
		[left removeObject:identifier];
		[store setObject:[left copy] forKey:kFBPNotifyPostedKey];
	}
}

#pragma mark - Reading the text off an object whose class we do not own

static NSString *fbpNotifyUnwrap(id value) {
	if ([value isKindOfClass:NSString.class]) {
		NSString *text = (NSString *)value;
		return text.length > 0 ? text : nil;
	}
	if ([value isKindOfClass:NSAttributedString.class]) {
		NSString *text = ((NSAttributedString *)value).string;
		return text.length > 0 ? text : nil;
	}
	// By selector rather than class, so a rename costs nothing.
	if ([value respondsToSelector:@selector(string)]) {
		id text = [(FBPNotifText *)value string];
		if ([text isKindOfClass:NSString.class] && ((NSString *)text).length > 0) {
			return (NSString *)text;
		}
	}
	return nil;
}

// -respondsToSelector: first, so a missing key costs a lookup rather than an
// NSUndefinedKeyException; -valueForKey: still runs inside the caller's @try,
// because a synthesised accessor can raise.
static NSString *fbpNotifyFirstText(id object, NSArray<NSString *> *keys,
                                    NSString **matchedKey) {
	for (NSString *key in keys) {
		SEL selector = NSSelectorFromString(key);
		if (!selector || ![object respondsToSelector:selector]) {
			continue;
		}
		NSString *text = fbpNotifyUnwrap([object valueForKey:key]);
		if (text.length > 0) {
			if (matchedKey) {
				*matchedKey = key;
			}
			return text;
		}
	}
	return nil;
}

// A stable identifier, so the same notification down two paths shows once:
// Facebook's own push notif id, else the text's hash.
static NSString *fbpNotifyIdentifier(id object, NSString *title, NSString *body,
                                     NSString **matchedKey) {
	static NSArray<NSString *> *keys;
	static dispatch_once_t onceToken;
	dispatch_once(&onceToken, ^{
		keys = @[ @"pnid", @"pushNotifID", @"notifID", @"notificationID", @"objectID", @"identifier" ];
	});

	for (NSString *key in keys) {
		SEL selector = NSSelectorFromString(key);
		if (!selector || ![object respondsToSelector:selector]) {
			continue;
		}
		id value = [object valueForKey:key];
		if ([value isKindOfClass:NSString.class] && ((NSString *)value).length > 0) {
			if (matchedKey) {
				*matchedKey = key;
			}
			return (NSString *)value;
		}
		if ([value isKindOfClass:NSNumber.class]) {
			if (matchedKey) {
				*matchedKey = key;
			}
			return ((NSNumber *)value).stringValue;
		}
	}

	// A run where every notification lands on the hash means the id accessors
	// above need a new name, so the log says the fallback was taken.
	if (matchedKey) {
		*matchedKey = @"hash-fallback";
	}
	return [NSString stringWithFormat:@"fbp-%lu",
	                                  (unsigned long)[[NSString stringWithFormat:@"%@|%@",
	                                                                             title ?: @"",
	                                                                             body ?: @""] hash]];
}

#pragma mark - Posting

// Asking is not getting: the removal reports nothing back, and the first build
// that used it left the placeholder standing on the device. So it is asked for
// on the main queue, the way every other out-of-process call in this file is,
// then read back a second later and asked once more if it is still there.
static void fbpNotifyTakeDown(NSArray<NSString *> *stale, NSString *ours, BOOL again) {
	UNUserNotificationCenter *centre = UNUserNotificationCenter.currentNotificationCenter;
	dispatch_async(dispatch_get_main_queue(), ^{
		[centre removeDeliveredNotificationsWithIdentifiers:stale];
		FBPDiag(@"notify", @"placeholder takedown asked beside %@: %lu%@", ours,
		        (unsigned long)stale.count, again ? @" (second time)" : @"");
	});
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)NSEC_PER_SEC),
	               dispatch_get_main_queue(), ^{
		[centre getDeliveredNotificationsWithCompletionHandler:^(NSArray<UNNotification *> *left) {
			NSMutableArray<NSString *> *standing = [NSMutableArray array];
			for (UNNotification *shown in left) {
				NSString *identifier = shown.request.identifier;
				if (identifier && [stale containsObject:identifier]) {
					[standing addObject:identifier];
				}
			}
			FBPDiag(@"notify", @"a second on: %lu of %lu placeholder(s) still standing, "
			                   @"%lu notification(s) in the centre",
			        (unsigned long)standing.count, (unsigned long)stale.count,
			        (unsigned long)left.count);
			if (standing.count > 0 && !again) {
				fbpNotifyTakeDown(standing, ours, YES);
			}
		}];
	});
}

/// What the push calls itself, or nil.
static NSString *fbpNotifyKind(UNNotification *shown) {
	id meta = shown.request.content.userInfo[@"pim"];
	id kind = [meta isKindOfClass:NSDictionary.class] ? meta[@"nt"] : nil;
	return [kind isKindOfClass:NSString.class] ? kind : nil;
}

// Facebook delivers its own placeholder for the same event straight from APNs:
// pim.nt calls it a badge_update and the alert is the untranslated "You have a
// new notification". Title-less and self-declared contentless, both, so a real
// push is never taken for one.
static BOOL fbpNotifyIsPlaceholder(UNNotification *shown) {
	if ([shown.request.identifier hasPrefix:@"fbplus."]) return NO;
	return shown.request.content.title.length == 0 &&
	       [fbpNotifyKind(shown) isEqualToString:@"badge_update"];
}

// Ours says the same thing with the text, so once ours is delivered the
// placeholder is a duplicate and comes down.
static void fbpNotifyClearPlaceholder(NSString *ours) {
	[UNUserNotificationCenter.currentNotificationCenter
	    getDeliveredNotificationsWithCompletionHandler:^(NSArray<UNNotification *> *delivered) {
		NSMutableArray<NSString *> *stale = [NSMutableArray array];
		for (UNNotification *shown in delivered) {
			NSString *identifier = shown.request.identifier ?: @"(nil)";
			if ([identifier hasPrefix:@"fbplus."]) continue;
			BOOL placeholder = fbpNotifyIsPlaceholder(shown);
			FBPDiag(@"notify", @"beside ours (%@): id=%@ title=%lu body=%lu nt=%@ placeholder=%d",
			        ours, identifier, (unsigned long)shown.request.content.title.length,
			        (unsigned long)shown.request.content.body.length,
			        fbpNotifyKind(shown) ?: @"(none)", placeholder);
			if (placeholder) {
				[stale addObject:identifier];
			}
		}
		if (stale.count > 0) {
			fbpNotifyTakeDown(stale, ours, NO);
		}
	}];
}

// Fifteen minutes covers a delayed background wake without announcing history.
static const NSTimeInterval kFBPNotifyWindow = 15 * 60;

// How far a placeholder's arrival may be from the time Facebook gives its event.
static const NSTimeInterval kFBPNotifySameEvent = 15;

/// A placeholder comes down with a delivery of ours, so one that no delivery
/// follows would stand for good. That happens when its banner went out first,
/// when it was read elsewhere, or when its row was not in the list yet. The
/// three look alike from here, so the list is asked once more for the last of
/// them, and only then is the placeholder of an event already dealt with taken
/// down. One that matches nothing stays: it is all the user has.
static void fbpNotifySettle(NSDictionary<NSString *, NSDate *> *unread,
                            NSArray<NSDate *> *read) {
	// Late enough for our own deliveries to have done their sweep.
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)),
	               dispatch_get_main_queue(), ^{
		if (UIApplication.sharedApplication.applicationState == UIApplicationStateActive) return;

		NSMutableArray<NSDate *> *dealtWith = [read mutableCopy];
		for (NSString *identifier in unread) {
			if (fbpNotifyIsClaimed(identifier)) [dealtWith addObject:unread[identifier]];
		}
		[UNUserNotificationCenter.currentNotificationCenter
		    getDeliveredNotificationsWithCompletionHandler:^(NSArray<UNNotification *> *delivered) {
			NSUInteger standing = 0;
			NSMutableArray<NSString *> *stale = [NSMutableArray array];
			for (UNNotification *shown in delivered) {
				NSString *identifier = shown.request.identifier;
				if (!identifier || !fbpNotifyIsPlaceholder(shown)) continue;
				if ([NSDate.date timeIntervalSinceDate:shown.date] > kFBPNotifyWindow) continue;
				standing++;
				for (NSDate *sent in dealtWith) {
					if (fabs([shown.date timeIntervalSinceDate:sent]) > kFBPNotifySameEvent) continue;
					[stale addObject:identifier];
					break;
				}
			}
			if (standing == 0) return;
			dispatch_async(dispatch_get_main_queue(), ^{
				BOOL asking = fbpAskListOnceMore();
				FBPDiag(@"notify", @"placeholder: %lu standing, %lu already dealt with%@",
				        (unsigned long)standing, (unsigned long)stale.count,
				        asking ? @", asking the list once more first" : @"");
				if (!asking && stale.count > 0) fbpNotifyTakeDown(stale, @"nothing", NO);
			});
		}];
	});
}

// Where our banner keeps the link its tap opens.
static NSString *const kFBPNotifyLinkKey = @"fbplus.link";

// How long a banner waits for its picture before it goes out without one.
static const NSTimeInterval kFBPNotifyPictureWait = 3;

/// iOS attaches a local file and nothing else, and only of a few formats, so
/// what came down is written out as a PNG. Readable while the phone is locked,
/// which is when most banners are posted.
static UNNotificationAttachment *fbpNotifyAttachment(NSData *data) {
	UIImage *image = data.length > 0 ? [UIImage imageWithData:data] : nil;
	NSData *png = image ? UIImagePNGRepresentation(image) : nil;
	if (!png) return nil;

	NSString *name = [NSString stringWithFormat:@"fbplus-%@.png", NSUUID.UUID.UUIDString];
	NSURL *file = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:name]];
	if (![png writeToURL:file
	             options:NSDataWritingFileProtectionCompleteUntilFirstUserAuthentication
	               error:NULL]) {
		return nil;
	}
	UNNotificationAttachment *attachment =
		[UNNotificationAttachment attachmentWithIdentifier:@"picture" URL:file options:nil error:NULL];
	if (!attachment) [NSFileManager.defaultManager removeItemAtURL:file error:NULL];
	return attachment;
}

/// Calls `done` once, on the main queue: with the picture, or with nil when it
/// failed or is taking too long.
static void fbpNotifyFetchPicture(NSURL *picture, void (^done)(UNNotificationAttachment *)) {
	__block BOOL answered = NO;
	void (^answer)(UNNotificationAttachment *) = ^(UNNotificationAttachment *attachment) {
		if (answered) return;
		answered = YES;
		done(attachment);
	};

	NSURLSessionDataTask *task = [NSURLSession.sharedSession
	      dataTaskWithURL:picture
	    completionHandler:^(NSData *data, __unused NSURLResponse *response, NSError *error) {
		UNNotificationAttachment *attachment = error ? nil : fbpNotifyAttachment(data);
		dispatch_async(dispatch_get_main_queue(), ^{ answer(attachment); });
	}];
	[task resume];

	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kFBPNotifyPictureWait * NSEC_PER_SEC)),
	               dispatch_get_main_queue(), ^{
		if (answered) return;
		[task cancel];
		answer(nil);
	});
}

/// Claims the identifier and hands the banner to iOS. Main queue.
static void fbpNotifyDeliver(NSString *identifier, UNMutableNotificationContent *content,
                             NSString *source) {
	if (!fbpNotifyClaim(identifier)) {
		FBPDiag(@"notify", @"%@: id=%@ already shown, skipping", source, identifier);
		return;
	}

	// nil trigger delivers immediately. The prefix only keeps the
	// identifier distinct; the claim above is what stops a duplicate.
	UNNotificationRequest *request =
		[UNNotificationRequest requestWithIdentifier:[@"fbplus." stringByAppendingString:identifier]
		                                    content:content
		                                    trigger:nil];

	FBPDiag(@"notify", @"%@: posting id=%@ title=%lu body=%lu picture=%lu link=%d", source, identifier,
	        (unsigned long)content.title.length, (unsigned long)content.body.length,
	        (unsigned long)content.attachments.count, content.userInfo[kFBPNotifyLinkKey] != nil);

	[UNUserNotificationCenter.currentNotificationCenter
	    addNotificationRequest:request
	     withCompletionHandler:^(NSError *error) {
		if (error) {
			fbpNotifyUnclaim(identifier);
			FBPDiagFail(@"notify", @"%@: post of id=%@ failed — %@", source, identifier,
			            error.localizedDescription ?: error);
		} else {
			FBPDiag(@"notify", @"%@: delivered id=%@", source, identifier);
			fbpNotifyClearPlaceholder(identifier);
		}
	}];
}

// Main queue: -applicationState is a main-thread read, and the hooks that lead
// here run on Facebook's own queues.
//
// `seen` only silences what was held back while the app was in use: that one was
// seen by the user in the list, so putting the phone down must not announce it.
static void fbpNotifyPost(NSString *identifier, NSString *title, NSString *body, NSURL *picture,
                          NSString *link, BOOL seen, NSString *source) {
	dispatch_async(dispatch_get_main_queue(), ^{
		UIApplication *application = UIApplication.sharedApplication;
		if (!application) {
			FBPDiagFail(@"notify", @"%@: no UIApplication, cannot post id=%@", source, identifier);
			return;
		}

		// Main queue only. In memory is enough: a new process held nothing back.
		static NSMutableOrderedSet<NSString *> *heldBack;
		if (!heldBack) heldBack = [NSMutableOrderedSet orderedSet];

		UIApplicationState state = application.applicationState;
		if (state == UIApplicationStateActive) {
			[heldBack addObject:identifier];
			if (heldBack.count > kFBPNotifyPostedLimit) [heldBack removeObjectAtIndex:0];
			FBPDiag(@"notify", @"%@: app active (state=%ld), skipping id=%@", source, (long)state,
			        identifier);
			return;
		}

		if (seen && [heldBack containsObject:identifier]) {
			fbpNotifyClaim(identifier);
			FBPDiag(@"notify", @"%@: id=%@ seen while the app was in use, skipping", source,
			        identifier);
			return;
		}

		UNMutableNotificationContent *content = [UNMutableNotificationContent new];
		if (title.length > 0) {
			content.title = title;
		}
		content.body = body;
		content.sound = UNNotificationSound.defaultSound;
		if (link.length > 0) {
			content.userInfo = @{kFBPNotifyLinkKey : link};
		}

		if (!picture || fbpNotifyIsClaimed(identifier)) {
			fbpNotifyDeliver(identifier, content, source);
			return;
		}

		// Claimed only once it is posted: a process that dies waiting for a
		// picture must not leave the notification marked as shown. Main queue only.
		static NSMutableSet<NSString *> *waiting;
		if (!waiting) waiting = [NSMutableSet set];
		if ([waiting containsObject:identifier]) return;
		[waiting addObject:identifier];
		fbpStayAwake(kFBPNotifyPictureWait + 1);
		fbpNotifyFetchPicture(picture, ^(UNNotificationAttachment *attachment) {
			[waiting removeObject:identifier];
			if (attachment) content.attachments = @[ attachment ];
			// Even if the app was opened meanwhile: it was due before that.
			fbpNotifyDeliver(identifier, content, source);
		});
	});
}

// Read-only and wrapped, so an object that is not a notification — and the
// store hook sees every kind — costs one failed probe and is dropped.
static void fbpNotifyConsider(id object, NSString *source, NSString *detail) {
	if (!object) {
		return;
	}
	if (!FBPEnabled(FBPKeyNotifClientSync)) {
		if (fbpNotifySeenOnce(@"disabled")) {
			FBPDiag(@"notify", @"disabled in settings — not posting anything this launch");
		}
		return;
	}

	static NSArray<NSString *> *titleKeys;
	static NSArray<NSString *> *bodyKeys;
	static dispatch_once_t onceToken;
	dispatch_once(&onceToken, ^{
		titleKeys = @[ @"title", @"titleText", @"headline", @"senderName", @"subtitle" ];
		bodyKeys = @[ @"body", @"bodyText", @"message", @"messageText", @"text",
		              @"alertBody", @"summary", @"shortSummary", @"notificationText" ];
	});

	NSString *className = NSStringFromClass([object class]) ?: @"(unknown)";

	@try {
		NSString *titleKey = nil;
		NSString *bodyKey = nil;
		NSString *title = fbpNotifyFirstText(object, titleKeys, &titleKey);
		NSString *body = fbpNotifyFirstText(object, bodyKeys, &bodyKey);

		// Better as the body than a bare title: iOS shows "Facebook" above it.
		if (body.length == 0) {
			body = title;
			bodyKey = titleKey;
			title = nil;
			titleKey = nil;
		}

		if (body.length == 0) {
			// Once per class-and-table, with the property names that say which
			// accessor to add next.
			NSString *once = [NSString stringWithFormat:@"notext.%@.%@", className, detail ?: @"-"];
			if (fbpNotifySeenOnce(once)) {
				FBPDiag(@"notify", @"%@: no text on %@ (%@) — properties: %@", source, className,
				        detail ?: @"no detail", fbpNotifyPropertyNames(object));
			}
			return;
		}

		NSString *idKey = nil;
		NSString *identifier = fbpNotifyIdentifier(object, title, body, &idKey);

		// Always logged: lengths and accessor names only, never the words.
		FBPDiag(@"notify", @"%@: text on %@ (%@) id=%@ via=%@ title=%@/%lu body=%@/%lu", source,
		        className, detail ?: @"no detail", identifier, idKey ?: @"-", titleKey ?: @"-",
		        (unsigned long)title.length, bodyKey ?: @"-", (unsigned long)body.length);
		FBPDiagLog(@"local notify: title=%@ body=%@", title ?: @"(none)", body);

		fbpNotifyPost(identifier, title, body, nil, nil, NO, source);
	} @catch (NSException *exception) {
		FBPDiagFail(@"notify", @"%@: probe of %@ threw %@ — %@", source, className, exception.name,
		            exception.reason ?: @"(no reason)");
	}
}

#pragma mark - Wider net: where else does the text appear?

// Log-only, deliberately: the three hooks below install and none has been seen
// to fire, so these two taps ask the device instead. They never post, because
// FBNotificationText is built by the list UI too and one fetch could make
// dozens. Once per distinct text, so a redraw does not fill the record.
static void fbpNotifyObserveText(NSString *text, NSString *where) {
	if (text.length == 0) {
		return;
	}
	NSString *once = [NSString stringWithFormat:@"text.%@.%lu", where, (unsigned long)text.hash];
	if (!fbpNotifySeenOnce(once)) {
		return;
	}

	UIApplication *application = UIApplication.sharedApplication;
	// -applicationState is main-thread only, and this runs on whichever queue
	// built the text, so say so rather than read it.
	NSString *state = NSThread.isMainThread && application
	                      ? [NSString stringWithFormat:@"%ld", (long)application.applicationState]
	                      : @"off-main";

	FBPDiag(@"notify", @"text seen via %@ len=%lu state=%@", where, (unsigned long)text.length,
	        state);
	FBPDiagLog(@"local notify: %@ text=%@", where, text);
}

#pragma mark - Hooks

%group FBPLocalNotifyStore

%hook FBNotificationsSQLiteManager

- (void)saveObject:(id)object toTable:(NSString *)table {
	FBPTraceFire("notif.FBNotificationsSQLiteManager.saveObject");
	%orig;

	// The table name is a parameter of Facebook's generic schema, so this line
	// is the only place it is learned.
	NSString *name = table ?: @"(nil)";
	if (fbpNotifySeenOnce([@"table." stringByAppendingString:name])) {
		FBPDiag(@"notify", @"store: table '%@' in use, first write was %@", name,
		        NSStringFromClass([object class]) ?: @"(unknown)");
	}

	fbpNotifyConsider(object, @"store", name);
}

- (id)fetchObjectsFromTable:(NSString *)table {
	id result = %orig;
	NSString *name = table ?: @"(nil)";
	if (fbpNotifySeenOnce([@"fetch." stringByAppendingString:name])) {
		NSUInteger count = [result isKindOfClass:NSArray.class] ? ((NSArray *)result).count : 0;
		FBPDiag(@"notify", @"store: read table '%@' -> %lu object(s)", name, (unsigned long)count);
	}
	return result;
}

%end

%end  // group FBPLocalNotifyStore

// Every notification's words are built through this, so if the store is the
// wrong chokepoint this is where they show up. Log-only.
%group FBPLocalNotifyText

%hook FBNotificationText

- (instancetype)initWithString:(NSString *)string {
	id result = %orig;
	fbpNotifyObserveText(string, @"FBNotificationText.initWithString:");
	return result;
}

- (instancetype)initWithString:(NSString *)string
                        tokens:(id)tokens
                   fontFoundry:(id)fontFoundry {
	id result = %orig;
	fbpNotifyObserveText(string, @"FBNotificationText.initWithString:tokens:");
	return result;
}

%end

%end  // group FBPLocalNotifyText

// A push the client sync did fetch, before Facebook's filters can drop it.
%group FBPLocalNotifySync

%hook FBPushNotifClientSyncManager

- (void)evaluatePush:(id)push {
	FBPTraceFire("notif.local.evaluatePush");
	// This call has never been observed, so each one is worth a line.
	FBPDiag(@"notify", @"client-sync: evaluatePush: reached with %@",
	        NSStringFromClass([push class]) ?: @"(unknown)");
	%orig;
	fbpNotifyConsider(push, @"client-sync", nil);
}

%end

%end  // group FBPLocalNotifySync

// Claim what Facebook posts itself, so if its pipeline starts working this
// stands down rather than showing a second banner.
#pragma mark - The notifications list, where the text actually lives

// The sentence is not in the store hooked above: FBNotificationsSQLiteManager
// opens FBPushNotifDebugInfo.sqlite, whose one table is apns_events, and
// nothing sends it -saveObject:toTable:, so that hook cannot fire.
//
// The notifications list carries it. Facebook's own in-app beeper reads it in
// four steps, and this listens at the same place: where the sync manager hands
// itself to its delegate after a load. The receiver IS the sync manager, so no
// session has to be found to get started.

/// Sends a no-argument selector that the compiler has no declaration for.
static id fbpNotifySend(id target, SEL selector) {
	if (!target || ![target respondsToSelector:selector]) return nil;
	@try {
		return ((id (*)(id, SEL))objc_msgSend)(target, selector);
	} @catch (NSException *exception) {
		return nil;
	}
}

/// The notification on a row, or nil when the row is not one.
///
/// The row answers -notif itself, giving an FBMemNotification that carries the
/// sentence, the id, the time and the seen state; a native-template row, which
/// is what a caption or the see-more button is, answers nothing. -rowContent is
/// tried after it, for a build that still wraps rows in node models.
static id fbpNotifyNotificationForRow(id row) {
	id notification = fbpNotifySend(row, @selector(notif));
	if (notification) return notification;
	return fbpNotifySend(fbpNotifySend(row, @selector(rowContent)), @selector(notif));
}

/// The sentence a notification would show. Its -title is an
/// FBMemTextWithEntities whose -text is the plain string.
static NSString *fbpNotifyNotificationText(id notification) {
	id title = fbpNotifySend(notification, @selector(title));
	if (!title) return nil;
	if ([title isKindOfClass:NSString.class]) return title;

	id text = fbpNotifySend(title, @selector(text));
	if ([text isKindOfClass:NSString.class] && [text length]) return text;

	static NSArray<NSString *> *keys;
	static dispatch_once_t once;
	dispatch_once(&once, ^{ keys = @[ @"text", @"string", @"title" ]; });
	return fbpNotifyFirstText(title, keys, NULL);
}

/// Facebook counts code points where NSString counts UTF-16 units, so a sentence
/// with an emoji in it would be cut in the wrong place.
static NSRange fbpNotifyCodePointRange(NSString *text, NSUInteger offset, NSUInteger length) {
	NSUInteger start = NSNotFound;
	for (NSUInteger point = 0, unit = 0; unit <= text.length; point++) {
		if (point == offset) start = unit;
		if (start != NSNotFound && point - offset == length) return NSMakeRange(start, unit - start);
		BOOL pair = unit + 1 < text.length && ([text characterAtIndex:unit] & 0xFC00) == 0xD800;
		unit += pair ? 2 : 1;
	}
	return NSMakeRange(NSNotFound, 0);
}

/// Who it is about: the first name Facebook sets in bold in that sentence.
static NSString *fbpNotifyName(id notification, NSString *sentence) {
	id ranges = fbpNotifySend(fbpNotifySend(notification, @selector(title)), @selector(ranges));
	if (![ranges isKindOfClass:NSArray.class]) return nil;

	NSRange first = NSMakeRange(NSNotFound, 0);
	for (id range in ranges) {
		@try {
			NSNumber *offset = [range valueForKey:@"offset"];
			NSNumber *length = [range valueForKey:@"length"];
			if (![offset isKindOfClass:NSNumber.class] || ![length isKindOfClass:NSNumber.class]) continue;
			NSRange found = fbpNotifyCodePointRange(sentence, offset.unsignedIntegerValue,
			                                        length.unsignedIntegerValue);
			if (found.length > 0 && found.location < first.location) first = found;
		} @catch (NSException *exception) {
		}
	}
	return first.length > 0 ? [sentence substringWithRange:first] : nil;
}

/// The picture the row shows, else the first of the people in it.
static NSURL *fbpNotifyPicture(id notification) {
	NSMutableArray *images = [NSMutableArray array];
	id image = fbpNotifySend(notification, @selector(notifImage74));
	if (image) [images addObject:image];
	id people = fbpNotifySend(notification, @selector(notifActorImages74));
	if ([people isKindOfClass:NSArray.class]) [images addObjectsFromArray:people];

	for (id candidate in images) {
		id uri = fbpNotifySend(candidate, @selector(uri));
		NSURL *url = [uri isKindOfClass:NSString.class] ? [NSURL URLWithString:uri] : nil;
		if ([url.scheme.lowercaseString isEqualToString:@"https"]) return url;
	}
	return nil;
}

/// Where Facebook's own tap on the row leads, as a link.
static NSString *fbpNotifyLink(id notification) {
	id endpoint = fbpNotifySend(fbpNotifySend(notification, @selector(navigationEndpoint)),
	                            @selector(asFBNotificationsNavigationEndpointFragment));
	id link = fbpNotifySend(endpoint, @selector(universalURLString));
	if ([link isKindOfClass:NSString.class] && [link length] > 0) return link;
	link = fbpNotifySend(endpoint, @selector(fallbackURLString));
	return [link isKindOfClass:NSString.class] && [link length] > 0 ? link : nil;
}

/// Opens it the way a link from outside arrives, so FBPLinkBridge sends a web
/// address to its exact page and an fb:// one goes to Facebook as it is.
static BOOL fbpNotifyOpen(id link) {
	NSURL *url = [link isKindOfClass:NSString.class] ? [NSURL URLWithString:link] : nil;
	UIApplication *application = UIApplication.sharedApplication;
	id<UIApplicationDelegate> delegate = application.delegate;
	if (!url || ![delegate respondsToSelector:@selector(application:openURL:options:)]) return NO;
	return [delegate application:application openURL:url options:@{}];
}

/// The state's name in capitals, or nil when the notification does not say.
static NSString *fbpNotifySeenState(id notification) {
	id state = fbpNotifySend(notification, @selector(seenState));
	if (!state) return nil;
	NSString *name = [state isKindOfClass:NSString.class] ? state : [state description];
	return name.uppercaseString;
}

/// Has the user already read this one?
///
/// The states seen on device are UNSEEN_AND_UNREAD, SEEN_BUT_UNREAD and
/// SEEN_AND_READ, so "seen" is not the test — a notification can be seen in
/// the list and still unread. Unread is what deserves a banner.
static BOOL fbpNotifyIsUnread(id notification) {
	NSString *state = fbpNotifySeenState(notification);
	if (!state) return YES;
	return [state containsString:@"UNREAD"] || [state containsString:@"UNSEEN"];
}

/// Has the list been opened over this one, read or not?
static BOOL fbpNotifyIsSeen(id notification) {
	NSString *state = fbpNotifySeenState(notification);
	return state && ![state containsString:@"UNSEEN"];
}

/// Posts whatever a list load brought in that is worth showing.
///
/// A load carries the whole page and most of it is old, so two conditions sit
/// in front of the duplicate claim: unread, and sent recently. Without the
/// second, the first load after an install would announce a page of history.
/// What a load brought back: the numbers that tell an answer that was empty
/// apart from one that was emptied.
///
/// Rows are only ever the observable's _latestResponse.notificationsRows, and
/// that is empty for one of two reasons: a refresh asking for a cleared cache,
/// or carrying a retry reason, blanks it to a loading placeholder before the
/// network is called; or the response carried no nodes. isLoading separates
/// them, YES being the one we caused.
static BOOL fbpNotifyAskBool(id target, SEL selector) {
	if (!target || ![target respondsToSelector:selector]) return NO;
	@try {
		return ((BOOL (*)(id, SEL))objc_msgSend)(target, selector);
	} @catch (NSException *exception) {
		return NO;
	}
}

static void fbpNotifyLogLoadShape(id syncManager, id info) {
	NSNumber *count = nil;
	NSNumber *result = nil;
	@try {
		count = [info valueForKey:@"loadCount"];
		result = [info valueForKey:@"loadResult"];
	} @catch (NSException *exception) {
	}

	id latest = nil;
	@try {
		id loader = [syncManager valueForKey:@"_notificationsDataLoader"];
		id observable = fbpNotifySend(loader, @selector(notificationsDataObservable));
		latest = observable ? [observable valueForKey:@"_latestResponse"] : nil;
	} @catch (NSException *exception) {
		latest = nil;
	}
	int loading = latest ? (int)fbpNotifyAskBool(latest, @selector(isLoading)) : -1;

	UIApplicationState state = UIApplication.sharedApplication.applicationState;
	FBPDiag(@"notify", @"list load: count=%@ result=%@ isLoading=%d state=%@",
	        count ?: @"(unread)", result ?: @"(unread)", loading,
	        state == UIApplicationStateBackground ? @"BACKGROUND"
	            : state == UIApplicationStateInactive ? @"inactive" : @"active");
}

static void fbpNotifyConsiderRowsRetrying(id syncManager, NSString *source, BOOL retrying);

static void fbpNotifyConsiderRows(id syncManager, NSString *source) {
	fbpNotifyConsiderRowsRetrying(syncManager, source, NO);
}

static void fbpNotifyConsiderRowsRetrying(id syncManager, NSString *source, BOOL retrying) {
	if (!FBPEnabled(FBPKeyNotifClientSync)) return;

	// The manager publishes its rows after it tells its listeners, so on a
	// freshly woken process the callback can arrive before they are there.
	// The loader it reads them from has them first, so that is the fallback.
	NSArray *rows = fbpNotifySend(syncManager, @selector(notificationRows));
	if (!((NSArray *)rows).count) {
		id loader = nil;
		@try {
			loader = [syncManager valueForKey:@"_notificationsDataLoader"];
		} @catch (NSException *exception) {
			loader = nil;
		}
		NSArray *loaderRows = fbpNotifySend(loader, @selector(notificationRows));
		if ([loaderRows isKindOfClass:NSArray.class] && loaderRows.count) rows = loaderRows;
	}
	if (![rows isKindOfClass:NSArray.class]) {
		if (fbpNotifySeenOnce(@"list-rows")) {
			FBPDiagFail(@"notify", @"list: %@ gave no rows",
			            NSStringFromClass([syncManager class]));
		}
		return;
	}
	// Still nothing: a load that lands this early carries nothing yet, so ask
	// again once rather than concluding there is nothing to show. Once only,
	// and never from the retry itself, so a quiet list cannot spin.
	if (!rows.count && !retrying) {
		FBPDiag(@"notify", @"list: %@ · empty on arrival, asking again", source);
		dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)),
		               dispatch_get_main_queue(), ^{
			fbpNotifyConsiderRowsRetrying(syncManager, source, YES);
		});
		return;
	}

	NSTimeInterval now = NSDate.date.timeIntervalSince1970;
	NSUInteger considered = 0;
	NSMutableDictionary<NSString *, NSDate *> *unread = [NSMutableDictionary dictionary];
	NSMutableArray<NSDate *> *read = [NSMutableArray array];

	// Why each row was passed over, counted: every test below returns in
	// silence, so "none worth showing" read the same whether the page was
	// quiet or nothing on it could be read at all.
	NSUInteger unreadable = 0, stale = 0, alreadyRead = 0, textless = 0;

	// The freshest row in hand, which is what says whether an ask of ours reached
	// the network: a push has just landed, so seconds mean it did and hours mean
	// the answer came out of the rows already held.
	NSTimeInterval newest = 0;

	for (id row in rows) {
		id notification = fbpNotifyNotificationForRow(row);
		if (!notification) { unreadable++; continue; }

		id sent = fbpNotifySend(notification, @selector(notifSentTime));
		BOOL dated = [sent isKindOfClass:NSDate.class];
		if (dated && [sent timeIntervalSince1970] > newest) newest = [sent timeIntervalSince1970];
		if (dated && now - [sent timeIntervalSince1970] > kFBPNotifyWindow) { stale++; continue; }
		if (!fbpNotifyIsUnread(notification)) {
			alreadyRead++;
			if (dated) [read addObject:sent];
			continue;
		}

		NSString *sentence = fbpNotifyNotificationText(notification);
		if (!sentence.length) { textless++; continue; }

		id notifId = fbpNotifySend(notification, @selector(notifId));
		NSString *identifier = notifId ? [notifId description] : nil;
		if (!identifier.length) {
			identifier = fbpNotifyIdentifier(notification, nil, sentence, NULL);
		}

		considered++;
		if (dated) unread[identifier] = sent;
		fbpNotifyPost(identifier, fbpNotifyName(notification, sentence), sentence,
		              fbpNotifyPicture(notification), fbpNotifyLink(notification),
		              fbpNotifyIsSeen(notification), source);
	}

	fbpNotifySettle(unread, read);

	FBPDiag(@"notify", @"list: %@ · %lu row(s), %lu worth showing, newest %@ old "
	                   @"(unreadable %lu, older than the window %lu, already read %lu, "
	                   @"no text %lu)",
	        source, (unsigned long)rows.count, (unsigned long)considered,
	        newest > 0 ? [NSString stringWithFormat:@"%.0fs", now - newest] : @"(undated)",
	        (unsigned long)unreadable, (unsigned long)stale,
	        (unsigned long)alreadyRead, (unsigned long)textless);
}

%group FBPLocalNotifyList

%hook FBNotificationsSyncManager

- (void)dataLoaderDidLoadNotificationsFromNetworkWithDataLoadInfo:(id)info {
	%orig;
	FBPTraceFire("notif.FBNotificationsSyncManager.didLoadFromNetwork");
	fbpNotifyLogLoadShape(self, info);
	fbpNotifyConsiderRows(self, @"list/network");
}

- (void)dataLoaderDidLoadNotificationsFromCache {
	%orig;
	FBPTraceFire("notif.FBNotificationsSyncManager.didLoadFromCache");
	fbpNotifyConsiderRows(self, @"list/cache");
}

%end

%end  // group FBPLocalNotifyList

%group FBPLocalNotifyClaim

%hook UNUserNotificationCenter

- (void)addNotificationRequest:(UNNotificationRequest *)request
         withCompletionHandler:(void (^)(NSError *))completionHandler {
	NSString *identifier = request.identifier;
	// Our own posts arrive here too, already claimed; claiming twice is a no-op.
	if (identifier.length > 0 && ![identifier hasPrefix:@"fbplus."]) {
		// Facebook posting at all means its pipeline works, so log every one.
		FBPDiag(@"notify", @"facebook posted its own request id=%@ (claimed=%d)", identifier,
		        fbpNotifyClaim(identifier));
	}
	%orig;
}

%end

%end  // group FBPLocalNotifyClaim

%group FBPLocalNotifyPresent

// In the foreground — inactive included — iOS asks this delegate what to
// present, and Facebook's answers badge-only for anything it does not
// recognise, which silenced every banner we posted. See FBPNotifyBridge's
// README for the decompiled proof.
%hook FBUNUserNotificationCenterDelegate

- (void)userNotificationCenter:(UNUserNotificationCenter *)center
       willPresentNotification:(UNNotification *)notification
         withCompletionHandler:(void (^)(UNNotificationPresentationOptions))completionHandler {
	// The prefix is ours to set, in fbpNotifyPost, so recognition is certain.
	if ([notification.request.identifier hasPrefix:@"fbplus."]) {
		FBPDiag(@"notify", @"presenting our own id=%@, the app being in the foreground",
		        notification.request.identifier);
		if (completionHandler) {
			completionHandler(UNNotificationPresentationOptionBanner |
			                  UNNotificationPresentationOptionList |
			                  UNNotificationPresentationOptionSound);
		}
		return;
	}
	%orig;
}

%end

%end  // group FBPLocalNotifyPresent

%group FBPLocalNotifyTap

// Facebook finds a destination in its own push payload, which ours has none of,
// so a tap on ours only opened the app.
%hook FBUNUserNotificationCenterDelegate

- (void)userNotificationCenter:(UNUserNotificationCenter *)center
    didReceiveNotificationResponse:(UNNotificationResponse *)response
             withCompletionHandler:(void (^)(void))completionHandler {
	UNNotificationRequest *request = response.notification.request;
	if ([request.identifier hasPrefix:@"fbplus."] &&
	    [response.actionIdentifier isEqualToString:UNNotificationDefaultActionIdentifier]) {
		id link = request.content.userInfo[kFBPNotifyLinkKey];
		BOOL opened = fbpNotifyOpen(link);
		FBPDiag(@"notify", @"tap on our own id=%@ link=%d opened=%d", request.identifier, link != nil,
		        opened);
		if (opened) {
			if (completionHandler) completionHandler();
			return;
		}
	}
	%orig;
}

%end

%end  // group FBPLocalNotifyTap

%ctor {
	// Verify class and selector before installing, and keep each group
	// independent: the store hook must not be held back by a class that moved.


	BOOL storeHooked = NO;
	BOOL syncHooked = NO;
	BOOL claimHooked = NO;

	// Kept because it costs nothing and a later build may bring the writer
	// back, but on 590 nothing sends this selector and the database it opens
	// is FBPushNotifDebugInfo.sqlite — push diagnostics, not notifications. The
	// list hook below is where the text comes from now.
	Class store = objc_getClass("FBNotificationsSQLiteManager");
	if (store && class_getInstanceMethod(store, @selector(saveObject:toTable:))) {
		%init(FBPLocalNotifyStore);
		storeHooked = YES;
	} else {
		FBPDiagFail(@"notify", @"no FBNotificationsSQLiteManager -saveObject:toTable: in this "
		                       @"build — the main text source is gone");
	}

	Class text = objc_getClass("FBNotificationText");
	if (text && class_getInstanceMethod(text, @selector(initWithString:))) {
		%init(FBPLocalNotifyText);
	}

	Class sync = objc_getClass("FBPushNotifClientSyncManager");
	if (sync && class_getInstanceMethod(sync, @selector(evaluatePush:))) {
		%init(FBPLocalNotifySync);
		syncHooked = YES;
	} else {
		FBPDiagFail(@"notify", @"no FBPushNotifClientSyncManager -evaluatePush: — sync hook off");
	}

	BOOL listHooked = NO;
	Class syncList = objc_getClass("FBNotificationsSyncManager");
	if (syncList &&
	    class_getInstanceMethod(
	        syncList, @selector(dataLoaderDidLoadNotificationsFromNetworkWithDataLoadInfo:))) {
		%init(FBPLocalNotifyList);
		listHooked = YES;
	} else {
		FBPDiagFail(@"notify", @"no FBNotificationsSyncManager load callback — list route off");
	}

	BOOL presentHooked = NO;
	Class presenter = objc_getClass("FBUNUserNotificationCenterDelegate");
	if (presenter && class_getInstanceMethod(
	                     presenter,
	                     @selector(userNotificationCenter:
	                                   willPresentNotification:withCompletionHandler:))) {
		%init(FBPLocalNotifyPresent);
		presentHooked = YES;
	} else {
		FBPDiagFail(@"notify", @"no FBUNUserNotificationCenterDelegate willPresent — a banner "
		                       @"posted while the app is in the foreground stays hidden");
	}

	BOOL tapHooked = NO;
	if (presenter && class_getInstanceMethod(
	                     presenter,
	                     @selector(userNotificationCenter:
	                                   didReceiveNotificationResponse:withCompletionHandler:))) {
		%init(FBPLocalNotifyTap);
		tapHooked = YES;
	} else {
		FBPDiagFail(@"notify", @"no FBUNUserNotificationCenterDelegate didReceive — a tap on our "
		                       @"banner only opens the app");
	}

	Class center = objc_getClass("UNUserNotificationCenter");
	if (center &&
	    class_getInstanceMethod(center,
	                            @selector(addNotificationRequest:withCompletionHandler:))) {
		%init(FBPLocalNotifyClaim);
		claimHooked = YES;
	} else {
		FBPDiagFail(@"notify", @"no UNUserNotificationCenter -addNotificationRequest: — "
		                       @"duplicate guard off");
	}

	// How much of this feature is live, so a silent run can be told from one
	// that never installed. Emitted twice because FBPEntry's FBPLogClearIfDue()
	// can wipe the first; the delayed copy lands after the clear. The
	// entitlement mode decides what the notification path even is.
	NSString *summary =
		[NSString stringWithFormat:
		             @"installed: store=%d list=%d sync=%d claim=%d present=%d tap=%d, enabled=%d, "
		             @"entitlements=%s, process=%@",
		             storeHooked, listHooked, syncHooked, claimHooked, presentHooked, tapHooked,
		             FBPEnabled(FBPKeyNotifClientSync),
		             fbpProcessHasOriginalEntitlements() ? "ORIGINAL (redirects off)"
		                                                 : "re-signed (redirects on)",
		             NSBundle.mainBundle.bundleIdentifier ?: @"(unknown)"];
	FBPDiag(@"notify", @"%@", summary);
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(8 * NSEC_PER_SEC)),
	               dispatch_get_main_queue(), ^{
		FBPDiag(@"notify", @"%@ (8s after launch)", summary);
	});
}
