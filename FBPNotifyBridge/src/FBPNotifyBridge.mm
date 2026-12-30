// FBPNotifyBridge — the slim half of the sideload compatibility layer, loaded
// into Facebook's NotificationServiceExtension.appex instead of the full
// tweak, which registers every hook and links UIKit. An extension runs under
// a hard ~24 MB limit and a ~30 s window, and being killed there makes
// notifications worse, so it gets only the redirects and rebinds it needs.
//
// The path construction below is a line-for-line match of
// src/PluginsInject/SideloadFix.xm, including the "group" prefix check and the
// Documents fallback: an identical mapping in both processes is the entire
// point, so CHANGE ONE, CHANGE THE OTHER. The keychain half comes from the
// shared PluginsInject.mm and SecRebinds.xm, whose rebind is blanket — every
// SecItem call in the process — and is suspected of aggravating crashes.
// Hooks use plain objc swizzling rather than Logos so the dylib needs no
// injection framework, which lands in Facebook.app/Frameworks where an appex
// binary has no guaranteed rpath.

#import <Foundation/Foundation.h>
#import <UserNotifications/UserNotifications.h>
#import <Security/Security.h>
#import <objc/runtime.h>

#import "Header.h"

#pragma mark - App-Group container

@interface NSFileManager (FBPNotifyBridge)
- (NSURL *)fbp_containerURLForSecurityApplicationGroupIdentifier:(NSString *)groupIdentifier;
@end

@implementation NSFileManager (FBPNotifyBridge)

// Mirrors SideloadFix.xm. Never defers to the original, which returns nil.
- (NSURL *)fbp_containerURLForSecurityApplicationGroupIdentifier:(NSString *)groupIdentifier {
	// Mirrors the gate in SideloadFix.xm: where the original entitlements are
	// intact, redirecting would break the one thing this exists to fix.
	if (fbpShouldLeaveAppGroupAlone(groupIdentifier)) {
		FBPDiagLog(@"containerURL for %@ -> original (group is held)", groupIdentifier);
		return [self fbp_containerURLForSecurityApplicationGroupIdentifier:groupIdentifier];
	}

	if (NSURL *ourAppGroupURL = getAppGroupPathIfExists()) {
		NSURL *fakeAppGroupURL = [ourAppGroupURL URLByAppendingPathComponent:groupIdentifier];
		createDirectoryIfNotExists(fakeAppGroupURL.path);
		FBPDiagLog(@"containerURL for %@ -> %@", groupIdentifier, fakeAppGroupURL.path);
		return fakeAppGroupURL;
	}

	// Fallback to a stand-in path in Documents. Unlike in the main app this
	// shares nothing (an extension has its own data container); it is kept only
	// so the mapping stays identical and the call never returns nil.
	NSArray *paths = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
	NSString *fakePath = [[paths lastObject] stringByAppendingPathComponent:groupIdentifier];
	createDirectoryIfNotExists(fakePath);
	return [NSURL fileURLWithPath:fakePath];
}

@end

#pragma mark - group-suite NSUserDefaults

// The selector starts with "init" plus an uppercase letter, so ARC puts it in
// the init method family — the same ownership contract as the selector it is
// exchanged with. A raw IMP would not carry it and would mis-balance retains.
@interface NSUserDefaults (FBPNotifyBridge)
- (instancetype)initFBPWithSuiteName:(NSString *)suiteName container:(NSURL *)container;
@end

@implementation NSUserDefaults (FBPNotifyBridge)

// Mirrors SideloadFix.xm; after the exchange this selector IS the original.
- (instancetype)initFBPWithSuiteName:(NSString *)suiteName container:(NSURL *)container {
	PILog(@"hooking NSUserDefaults init...");

	// Mirrors the gate in SideloadFix.xm — see the container method above.
	if (fbpShouldLeaveAppGroupAlone(suiteName)) {
		FBPDiagLog(@"defaults suite %@ -> original (group is held)", suiteName);
		return [self initFBPWithSuiteName:suiteName container:container];
	}

	NSURL *appGroupURL = getAppGroupPathIfExists();
	if (!appGroupURL) {
		PILog(@"no valid app group available, defaulting to original container");
		return [self initFBPWithSuiteName:suiteName container:container];
	}
	PILog(@"app group URL: %@", appGroupURL);

	if (![suiteName hasPrefix:@"group"]) {
		PILog(@"suite name '%@' does not start with 'group', defaulting to original container", suiteName);
		return [self initFBPWithSuiteName:suiteName container:container];
	}

	if (NSURL *customContainerURL = [appGroupURL URLByAppendingPathComponent:suiteName]) {
		// Without Library/Preferences underneath it the suite reads empty and
		// never persists — see prepareDefaultsContainer in Paths.mm.
		if (!prepareDefaultsContainer(customContainerURL)) {
			PILog(@"could not prepare '%@' for defaults, defaulting to original container", suiteName);
			FBPDiagLog(@"could not prepare defaults container for suite %@", suiteName);
			return [self initFBPWithSuiteName:suiteName container:container];
		}
		PILog(@"using custom container URL: %@", customContainerURL);
		FBPDiagLog(@"defaults suite %@ -> %@", suiteName, customContainerURL.path);
		return [self initFBPWithSuiteName:suiteName container:customContainerURL];
	}

	PILog(@"failed to construct valid URL for suite '%@' in app group container", suiteName);
	return [self initFBPWithSuiteName:suiteName container:container];
}

@end

#pragma mark - Suppression, which this build has to do for itself

// Set when Facebook posts a notification of its own while handling a push.
// Emptied content then means "I have replaced this one", and the push's own
// text is a duplicate worth taking down. Emptied content with nothing posted
// means the opposite, and removing anything would leave the user with no
// notification at all.
static BOOL gFBPPostedOwnNotification = NO;

@interface UNUserNotificationCenter (FBPNotifyBridge)
- (void)fbp_addNotificationRequest:(UNNotificationRequest *)request
             withCompletionHandler:(void (^)(NSError *))completionHandler;
@end

@implementation UNUserNotificationCenter (FBPNotifyBridge)

// After the exchange this selector is the original implementation.
- (void)fbp_addNotificationRequest:(UNNotificationRequest *)request
             withCompletionHandler:(void (^)(NSError *))completionHandler {
	gFBPPostedOwnNotification = YES;
	[self fbp_addNotificationRequest:request withCompletionHandler:completionHandler];
}

@end

@interface FBPBridgeNotificationService: NSObject
- (void)fbp_bridgeDidReceiveNotificationRequest:(UNNotificationRequest *)request
                             withContentHandler:(void (^)(UNNotificationContent *))handler;
@end

@implementation FBPBridgeNotificationService

// After the exchange this selector is Facebook's own implementation.
- (void)fbp_bridgeDidReceiveNotificationRequest:(UNNotificationRequest *)request
                             withContentHandler:(void (^)(UNNotificationContent *))handler {
	gFBPPostedOwnNotification = NO;
	UNUserNotificationCenter *center = UNUserNotificationCenter.currentNotificationCenter;
	NSString *identifier = request.identifier;
	UNNotificationContent *incoming = request.content;

	[self fbp_bridgeDidReceiveNotificationRequest:request
	                           withContentHandler:^(UNNotificationContent *finalContent) {
		BOOL emptied = !finalContent.title.length &&
		               !finalContent.subtitle.length &&
		               !finalContent.body.length;
		// Anything with text in it is what the user should see.
		if (!emptied) {
			if (handler) handler(finalContent);
			return;
		}
		// Emptied, and Facebook posted nothing to replace it: hand back what
		// the push arrived with, so there is still a notification. Generic
		// text is poor, but silence is worse.
		if (!gFBPPostedOwnNotification) {
			if (handler) handler(incoming);
			return;
		}
		// Emptied after Facebook posted its own: this one is the duplicate it
		// expected iOS to drop. Deliver it quietly and take it down.
		UNMutableNotificationContent *quiet = [incoming mutableCopy];
		quiet.sound = nil;
		if (@available(iOS 15.0, *)) {
			quiet.interruptionLevel = UNNotificationInterruptionLevelPassive;
		}
		if (handler) handler(quiet);
		// Delivery is asynchronous: the first attempt keeps the flash short,
		// the later ones catch a slow one.
		for (NSNumber *delay in @[ @0.1, @0.3, @1.0, @3.0 ]) {
			dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
			                             (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
			               dispatch_get_main_queue(), ^{
				[center removeDeliveredNotificationsWithIdentifiers:@[ identifier ]];
			});
		}
	}];
}

@end

#pragma mark - Diagnostics: what the extension was handed, and what it produced

// In EVERY build: without a Mac on the cable these lines are the only account
// of what this process was handed and what it gave back. They name a
// notification's title and body, and payload KEYS, never a payload value.
@interface FBPDiagNotificationService: NSObject
- (void)fbp_didReceiveNotificationRequest:(id)request withContentHandler:(void (^)(id))contentHandler;
- (void)fbp_serviceExtensionTimeWillExpire;
@end

// The names in a nested part of the payload, never what they hold.
static NSString *fbpKeysOf(id part) {
	if (![part isKindOfClass:NSDictionary.class]) return @"(none)";
	NSArray *names = [[(NSDictionary *)part allKeys] valueForKey:@"description"];
	return [[names sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@","];
}

@implementation FBPDiagNotificationService

- (void)fbp_didReceiveNotificationRequest:(id)request withContentHandler:(void (^)(id))contentHandler {
	id content = [request valueForKey:@"content"];
	NSDictionary *userInfo = [content valueForKey:@"userInfo"];
	NSString *identifier = [request valueForKey:@"identifier"] ?: @"(none)";

	// The identifier ties this line to SpringBoard's own delivery line.
	NSString *incomingTitle = [content valueForKey:@"title"] ?: @"";
	NSString *incomingBody  = [content valueForKey:@"body"] ?: @"";
	FBPDiagLog(@"NSE RAN for request %@ — incoming title '%@' body '%@'",
	           identifier, incomingTitle, incomingBody);
	FBPDiagLog(@"NSE payload keys: %@",
	           [[userInfo.allKeys sortedArrayUsingSelector:@selector(compare:)]
	               componentsJoinedByString:@","] ?: @"(none)");

	// ep is the content under HPKE, ki the key it was sealed with. pim.nt is not
	// the event's name on a contentless push, which calls itself badge_update
	// whatever happened, so the key names are here to show if anything else is.
	id meta = userInfo[@"pim"];
	id kind = [meta isKindOfClass:NSDictionary.class] ? meta[@"nt"] : nil;
	id sealed = userInfo[@"ki"];
	BOOL hasSealed = userInfo[@"ep"] != nil;
	FBPDiagLog(@"NSE push kind: request=%@ nt=%@ ep=%d ki=%@ pim=[%@] p=[%@]", identifier,
	           [kind isKindOfClass:NSString.class] ? kind : @"(none)", hasSealed,
	           [sealed isKindOfClass:NSString.class]
	               ? [NSString stringWithFormat:@"%lu chars", (unsigned long)((NSString *)sealed).length]
	               : (sealed ? @"(not a string)" : @"(none)"),
	           fbpKeysOf(meta), fbpKeysOf(userInfo[@"p"]));

	NSDate *start = NSDate.date;
	[self fbp_didReceiveNotificationRequest:request
	                    withContentHandler:^(id finalContent) {
		NSString *finalTitle = [finalContent valueForKey:@"title"] ?: @"";
		NSString *finalBody  = [finalContent valueForKey:@"body"] ?: @"";

		// Sealed and still unchanged is the one case worth looking at. It is
		// not the ordinary one: a re-signed build opens the sealed shape, so
		// nothing says a key is missing. Without any, there was nothing to open.
		BOOL changed = ![finalBody isEqualToString:incomingBody] ||
		               ![finalTitle isEqualToString:incomingTitle];
		FBPDiagLog(@"NSE RESULT for %@ after %.2fs: %@ — title '%@' body '%@'",
		           identifier, -start.timeIntervalSinceNow,
		           changed ? @"CONTENT REPLACED"
		                   : hasSealed ? @"UNCHANGED (sealed content not opened)"
		                               : @"UNCHANGED (no sealed content)",
		           finalTitle, finalBody);
		if (contentHandler) contentHandler(finalContent);
	}];
}

// Silent unless Facebook missed the content handler, so a line here is itself
// the finding.
- (void)fbp_serviceExtensionTimeWillExpire {
	FBPDiagLog(@"NSE TIME EXPIRED — Facebook never called the content handler; "
	           @"iOS will deliver the original payload");
	[self fbp_serviceExtensionTimeWillExpire];
}

@end

#pragma mark - Install

// Swaps two instance methods only when both really exist, so a Foundation
// that drops the private initialiser costs the redirect, not the extension.
static BOOL fbpExchange(Class cls, SEL original, SEL replacement) {
	if (!cls) {
		return NO;
	}

	Method originalMethod = class_getInstanceMethod(cls, original);
	Method replacementMethod = class_getInstanceMethod(cls, replacement);
	if (!originalMethod || !replacementMethod) {
		PILog(@"missing method for %@ on %@ — skipping", NSStringFromSelector(original), cls);
		return NO;
	}

	method_exchangeImplementations(originalMethod, replacementMethod);
	return YES;
}

__attribute__((constructor)) static void FBPNotifyBridgeInit() {
	@autoreleasepool {
		// Loaded twice in the extension (see PluginsInject.mm): exchanging the
		// same two methods a second time would undo the first.
		if (!fbpClaimProcessOnce("FBPNotifyBridgeInstalled")) {
			FBPDiagLog(@"notify bridge constructor ran again — ignoring the duplicate");
			return;
		}

		// The notification service alone: no other appex wants a push hook.
		if (!fbpIsExtensionPoint(@"com.apple.usernotifications.service")) {
			return;
		}

		__attribute__((unused)) BOOL container =
			fbpExchange([NSFileManager class],
						@selector(containerURLForSecurityApplicationGroupIdentifier:),
						@selector(fbp_containerURLForSecurityApplicationGroupIdentifier:));
		__attribute__((unused)) BOOL suite =
			fbpExchange([NSUserDefaults class],
						@selector(_initWithSuiteName:container:),
						@selector(initFBPWithSuiteName:container:));

		// From the extension's own Info.plist, since a Facebook update is free
		// to rename the class; the fallback is for an unreadable plist.
		NSDictionary *extension = NSBundle.mainBundle.infoDictionary[@"NSExtension"];
		NSString *principal = [extension isKindOfClass:NSDictionary.class]
		                          ? extension[@"NSExtensionPrincipalClass"]
		                          : nil;
		Class service = principal.length ? NSClassFromString(principal) : Nil;
		if (!service) service = objc_getClass("FBNotificationService");

		FBPDiagLog(@"notification service class: %@ (from %@)",
		           service ? NSStringFromClass(service) : @"(not found)",
		           principal.length ? @"Info.plist" : @"fallback name");

		// Noticing Facebook's own posts is what tells an emptied content apart
		// from a replaced one, so it is installed before the service hook.
		fbpExchange([UNUserNotificationCenter class],
		            @selector(addNotificationRequest:withCompletionHandler:),
		            @selector(fbp_addNotificationRequest:withCompletionHandler:));

		if (service) {
			Method donor = class_getInstanceMethod(
				[FBPBridgeNotificationService class],
				@selector(fbp_bridgeDidReceiveNotificationRequest:withContentHandler:));
			if (donor) {
				class_addMethod(service,
				                @selector(fbp_bridgeDidReceiveNotificationRequest:withContentHandler:),
				                method_getImplementation(donor),
				                method_getTypeEncoding(donor));
				fbpExchange(service,
				            @selector(didReceiveNotificationRequest:withContentHandler:),
				            @selector(fbp_bridgeDidReceiveNotificationRequest:withContentHandler:));
			}
		}

		// Grafted on first: fbpExchange needs both methods on the same class.
		if (service) {
			SEL replacements[2] = {
				@selector(fbp_didReceiveNotificationRequest:withContentHandler:),
				@selector(fbp_serviceExtensionTimeWillExpire),
			};
			SEL originals[2] = {
				@selector(didReceiveNotificationRequest:withContentHandler:),
				@selector(serviceExtensionTimeWillExpire),
			};
			for (size_t i = 0; i < 2; i++) {
				Method donor = class_getInstanceMethod([FBPDiagNotificationService class],
				                                       replacements[i]);
				if (!donor) continue;
				class_addMethod(service, replacements[i], method_getImplementation(donor),
				                method_getTypeEncoding(donor));
				fbpExchange(service, originals[i], replacements[i]);
			}
		}

		PILog(@"notify bridge loaded into %@ (container=%d, suite=%d)",
			  NSBundle.mainBundle.bundleIdentifier, container, suite);
		FBPDiagLog(@"notify bridge loaded into %@ (container=%d, suite=%d)",
				   NSBundle.mainBundle.bundleIdentifier ?: @"(unknown)", container, suite);
	}
}
