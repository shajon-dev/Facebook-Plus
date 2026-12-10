// Carrying the app's group defaults across to its extension, through the
// keychain.
//
// A re-signed build cannot hold Facebook's App Groups, so SideloadFix.xm points
// every `group.*` suite at a container this signature does own. Both processes
// then open the same file, which ought to be enough and is not: each process
// gets its own cfprefsd representation of that file, and an extension that
// launches, reads once and dies within a second can be handed a view that
// predates what the app has just written. The symptom is an extension that
// reads the account as signed out and redacts the notification it was woken to
// write.
//
// A keychain group is the one thing re-signing keeps, so that is the channel.
// The app mirrors each `group.*` write into a keychain item; the extension, at
// load, reads those items back and fills in anything its own suite does not
// already answer. Additive in both directions: nothing is moved, nothing is
// overwritten, and with the mirror absent the build behaves exactly as before.
//
// Carrying a process's defaults to its extension is not a new idea, and it has
// been solved both of the obvious ways, through the keychain and through the
// container. The route is the keychain because this project already redirects
// the main app, and moving its state would be a migration. Every line below is
// this project's own.

#import <Foundation/Foundation.h>
#import <Security/Security.h>
#import <objc/runtime.h>

#import "Header.h"

@interface NSUserDefaults (FBPGroupMirror)
- (NSString *)_identifier;
@end

static NSString *const kMirrorService = @"com.shajon.fbplus.groupmirror";
static NSString *const kMirrorPrefix  = @"fkey:";

// A preference is a preference, not a payload. Anything past this is a cache or
// a blob that has no business in the keychain, and the extension does not need
// it to know who is signed in.
static const NSUInteger kMirrorValueCap = 16 * 1024;

/// Writing happens on Facebook's threads, including the main one. A SecItem
/// call can block on securityd, so the mirror never happens inline.
static dispatch_queue_t fbpMirrorQueue(void) {
	static dispatch_queue_t queue;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		queue = dispatch_queue_create("com.shajon.fbplus.groupmirror",
		                              DISPATCH_QUEUE_SERIAL);
	});
	return queue;
}

/// Where this layer stands down: an install holding Facebook's own entitlements
/// shares the real container already, and mirroring there would be noise at
/// best.
static BOOL fbpMirrorWanted(void) {
	static BOOL wanted = NO;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		wanted = !fbpProcessHasOriginalEntitlements();
	});
	return wanted;
}

static NSString *fbpMirrorAccount(NSString *suite, NSString *key) {
	return [NSString stringWithFormat:@"%@%@:%@", kMirrorPrefix, suite, key];
}

static NSMutableDictionary<NSString *, NSString *> *fbpMirrorQuery(NSString *account) {
	NSMutableDictionary *query = [NSMutableDictionary dictionaryWithDictionary:@{
		(__bridge NSString *)kSecClass       : (__bridge NSString *)kSecClassGenericPassword,
		(__bridge NSString *)kSecAttrService : kMirrorService,
	}];
	if (account) query[(__bridge NSString *)kSecAttrAccount] = account;
	NSString *group = fbpResolvedAccessGroup();
	if (group.length) query[(__bridge NSString *)kSecAttrAccessGroup] = group;
	return query;
}

#pragma mark - The app's side: mirror a write

/// Skips a value identical to the one already mirrored. Facebook rewrites the
/// same defaults constantly, and a keychain round trip for an unchanged value
/// is pure cost.
static BOOL fbpMirrorChanged(NSString *account, NSData *value) {
	static NSMutableDictionary<NSString *, NSNumber *> *seen;
	static dispatch_once_t once;
	dispatch_once(&once, ^{ seen = [NSMutableDictionary dictionary]; });

	NSNumber *hash = @(value ? value.hash : 0);
	@synchronized (seen) {
		if ([seen[account] isEqualToNumber:hash]) return NO;
		seen[account] = hash;
	}
	return YES;
}

/// The whole of the write side, answered once. -setObject:forKey: is one of the
/// hottest selectors in the app, and asking a defaults object for its suite
/// name on every call is a cost worth paying only where a mirror can happen at
/// all.
static BOOL fbpMirroring(void) {
	static BOOL mirroring = NO;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		mirroring = fbpMirrorWanted() && !fbpIsAppExtensionProcess();
	});
	return mirroring;
}

static void fbpMirrorWrite(NSString *suite, NSString *key, id value) {
	if (![suite hasPrefix:@"group"] || !key.length) return;

	NSData *encoded = nil;
	if (value) {
		@try {
			encoded = [NSKeyedArchiver archivedDataWithRootObject:value
			                               requiringSecureCoding:NO
			                                               error:NULL];
		} @catch (NSException *exception) {
			encoded = nil;
		}
		if (!encoded || encoded.length > kMirrorValueCap) return;
	}

	NSString *account = fbpMirrorAccount(suite, key);
	if (!fbpMirrorChanged(account, encoded)) return;

	dispatch_async(fbpMirrorQueue(), ^{
		NSMutableDictionary *query = fbpMirrorQuery(account);
		if (!encoded) {
			SecItemDelete((__bridge CFDictionaryRef)query);
			return;
		}
		NSDictionary *update = @{ (__bridge NSString *)kSecValueData : encoded };
		OSStatus status = SecItemUpdate((__bridge CFDictionaryRef)query,
		                                (__bridge CFDictionaryRef)update);
		if (status == errSecItemNotFound) {
			NSMutableDictionary *item = [query mutableCopy];
			item[(__bridge NSString *)kSecValueData] = encoded;
			// The extension runs on the lock screen, so a WhenUnlocked item
			// would be unreadable exactly when it is needed.
			item[(__bridge NSString *)kSecAttrAccessible] =
				(__bridge NSString *)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly;
			status = SecItemAdd((__bridge CFDictionaryRef)item, NULL);
		}
		if (status != errSecSuccess) {
			// The key, never the value: a mirrored default can be a token.
			FBPDiagLog(@"group mirror: %@ failed with %d", account, (int)status);
		}
	});
}

static NSString *fbpMirrorSuiteOf(NSUserDefaults *defaults) {
	if (![defaults respondsToSelector:@selector(_identifier)]) return nil;
	id identifier = [defaults _identifier];
	return [identifier isKindOfClass:NSString.class] ? identifier : nil;
}

%group FBPGroupDefaultsMirror

%hook NSUserDefaults

- (void)setObject:(id)value forKey:(NSString *)key {
	%orig;
	if (fbpMirroring()) fbpMirrorWrite(fbpMirrorSuiteOf(self), key, value);
}

- (void)removeObjectForKey:(NSString *)key {
	%orig;
	if (fbpMirroring()) fbpMirrorWrite(fbpMirrorSuiteOf(self), key, nil);
}

%end

%end  // group FBPGroupDefaultsMirror

#pragma mark - The extension's side: fill in what its own suite cannot answer

/// One query at load, then nothing. An extension has a few seconds and 24 MB,
/// so this never reads the keychain per lookup: it takes everything the app
/// mirrored in a single pass and writes back only what is missing.
static void fbpMirrorRecover(void) {
	NSMutableDictionary *query = fbpMirrorQuery(nil);
	query[(__bridge NSString *)kSecMatchLimit] = (__bridge NSString *)kSecMatchLimitAll;
	query[(__bridge NSString *)kSecReturnAttributes] = @YES;
	query[(__bridge NSString *)kSecReturnData] = @YES;

	CFTypeRef found = NULL;
	OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &found);
	NSArray *items = (status == errSecSuccess) ? (__bridge_transfer NSArray *)found : nil;
	if (!items.count) {
		if (found) CFRelease(found);
		FBPDiagLog(@"group mirror: nothing to recover (status %d)", (int)status);
		return;
	}

	NSMutableDictionary<NSString *, NSUserDefaults *> *suites = [NSMutableDictionary dictionary];
	NSUInteger recovered = 0;
	for (NSDictionary *item in items) {
		NSString *account = item[(__bridge NSString *)kSecAttrAccount];
		NSData *encoded = item[(__bridge NSString *)kSecValueData];
		if (![account hasPrefix:kMirrorPrefix] || !encoded.length) continue;

		NSString *rest = [account substringFromIndex:kMirrorPrefix.length];
		NSRange split = [rest rangeOfString:@":"];
		if (split.location == NSNotFound) continue;
		NSString *suite = [rest substringToIndex:split.location];
		NSString *key = [rest substringFromIndex:NSMaxRange(split)];
		if (!suite.length || !key.length) continue;

		NSUserDefaults *defaults = suites[suite];
		if (!defaults) {
			defaults = [[NSUserDefaults alloc] initWithSuiteName:suite];
			if (!defaults) continue;
			suites[suite] = defaults;
		}
		// Additive: whatever the extension can already see wins.
		if ([defaults objectForKey:key] != nil) continue;

		id value = nil;
		@try {
			value = [NSKeyedUnarchiver unarchivedObjectOfClasses:
			            [NSSet setWithObjects:NSString.class, NSNumber.class, NSData.class,
			                                  NSDate.class, NSArray.class, NSDictionary.class, nil]
			                                            fromData:encoded
			                                               error:NULL];
		} @catch (NSException *exception) {
			value = nil;
		}
		if (!value) continue;

		[defaults setObject:value forKey:key];
		recovered++;
	}
	FBPDiagLog(@"group mirror: %lu of %lu mirrored key(s) recovered",
	           (unsigned long)recovered, (unsigned long)items.count);
}

void fbpInstallGroupDefaultsMirror(void) {
	if (!fbpMirrorWanted()) {
		FBPDiagLog(@"group mirror: entitlements are original, standing down");
		return;
	}
	if (fbpIsAppExtensionProcess()) {
		fbpMirrorRecover();
		return;
	}
	%init(FBPGroupDefaultsMirror);
	FBPDiagLog(@"group mirror: installed");
}
