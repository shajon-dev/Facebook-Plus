// See FBPNotifyDiagnostics.h.

#import "FBPNotifyDiagnostics.h"

#import <UIKit/UIKit.h>
#import <UserNotifications/UserNotifications.h>
#import <Security/Security.h>
#import <mach-o/loader.h>
#import <mach-o/fat.h>

#import "FBPlus.h"
#import "FBPResources.h"
// fbpProcessHoldsAppGroup(), which already knows whether this process holds
// Facebook's own group or a re-signed stand-in.
#import "Header.h"

// SecTask is public API but is not in iOS's Security umbrella header, so the
// two calls used here are declared rather than imported.
typedef struct __SecTask *SecTaskRef;
extern "C" {
SecTaskRef _Nullable SecTaskCreateFromSelf(CFAllocatorRef _Nullable allocator);
CFTypeRef _Nullable SecTaskCopyValueForEntitlement(SecTaskRef task,
                                                   CFStringRef entitlement,
                                                   CFErrorRef _Nullable *_Nullable error);
}

/// Facebook's own app group. The service extension reads the signed-in session
/// out of it, so an app that does not hold it cannot hand the extension what it
/// needs however healthy everything else is.
static NSString *const kFBPNotifyAppGroup = @"group.com.facebook.Facebook";

@implementation FBPNotifyCheck
- (instancetype)initWithTitle:(NSString *)title
                        value:(NSString *)value
                        state:(FBPNotifyState)state
                       detail:(NSString *)detail
                     children:(NSArray<FBPNotifyCheck *> *)children {
    self = [super init];
    if (!self) return nil;
    _title = [title copy];
    _value = [value copy];
    _state = state;
    _detail = [detail copy];
    _children = [children copy];
    return self;
}
@end

/// A page's footer: what the check is, then what this particular result means.
/// The second half is composed per result, so a page never explains a state the
/// build is not in.
static NSString *FBPDetail(NSString *base, NSString *outcome) {
    if (!outcome.length) return base;
    return [NSString stringWithFormat:@"%@\n\n%@", base, outcome];
}

static FBPNotifyCheck *FBPCheck(NSString *title, NSString *value, FBPNotifyState state,
                                NSString *detail) {
    return [[FBPNotifyCheck alloc] initWithTitle:title value:value state:state
                                          detail:detail children:nil];
}

#pragma mark - Permission

// -getNotificationSettings: answers on its own queue, so the page reads the
// last answer rather than waiting for one. Refreshed at launch and whenever the
// page opens, which is as current as a settings screen needs to be.
static UNAuthorizationStatus gFBPNotifyAuthorization = UNAuthorizationStatusNotDetermined;
static BOOL gFBPNotifyAuthorizationKnown = NO;
static UNNotificationSetting gFBPNotifyAlertSetting = UNNotificationSettingNotSupported;

#pragma mark - The service extension

/// The notification service extension inside the installed app, or nil. Named
/// rather than searched for: it is the one extension that rewrites a push, and
/// a build that ships the others without it has exactly this problem.
static NSBundle *FBPNotifyServiceExtension(void) {
    NSURL *plugins = NSBundle.mainBundle.builtInPlugInsURL;
    if (!plugins) return nil;
    NSURL *appex = [plugins URLByAppendingPathComponent:@"NotificationServiceExtension.appex"];
    return [NSBundle bundleWithURL:appex];
}

/// NO when the binary still carries Apple's FairPlay wrapper, which an
/// extension extracted from the App Store does until it is decrypted. Unknown
/// is reported separately by the caller: a file that cannot be read at all is a
/// different answer from one that is readable and encrypted.
static BOOL FBPNotifyBinaryIsDecrypted(NSString *path, BOOL *readable) {
    if (readable) *readable = NO;
    NSData *data = [NSData dataWithContentsOfFile:path
                                          options:NSDataReadingMappedIfSafe
                                            error:NULL];
    if (data.length < sizeof(struct mach_header_64)) return NO;
    if (readable) *readable = YES;

    const uint8_t *bytes = (const uint8_t *)data.bytes;
    NSUInteger length = data.length;

    // A fat binary holds the thin ones at offsets listed in its header; take
    // the first, since every slice of one build is encrypted or not together.
    uint32_t magic = *(const uint32_t *)bytes;
    NSUInteger sliceOffset = 0;
    if (magic == FAT_CIGAM || magic == FAT_CIGAM_64) {
        if (length < sizeof(struct fat_header) + sizeof(struct fat_arch)) return NO;
        const struct fat_arch *arch =
            (const struct fat_arch *)(bytes + sizeof(struct fat_header));
        sliceOffset = OSSwapBigToHostInt32(arch->offset);
        if (sliceOffset + sizeof(struct mach_header_64) > length) return NO;
    }

    const struct mach_header_64 *header =
        (const struct mach_header_64 *)(bytes + sliceOffset);
    if (header->magic != MH_MAGIC_64) return NO;

    const uint8_t *cursor = (const uint8_t *)(header + 1);
    for (uint32_t i = 0; i < header->ncmds; i++) {
        if ((NSUInteger)(cursor - bytes) + sizeof(struct load_command) > length) break;
        const struct load_command *command = (const struct load_command *)cursor;
        if (command->cmdsize < sizeof(struct load_command)) break;

        if (command->cmd == LC_ENCRYPTION_INFO_64 || command->cmd == LC_ENCRYPTION_INFO) {
            // cryptid 0 is what a decrypted binary carries; anything else means
            // the payload is still wrapped and the extension cannot run.
            uint32_t cryptid = (command->cmd == LC_ENCRYPTION_INFO_64)
                ? ((const struct encryption_info_command_64 *)command)->cryptid
                : ((const struct encryption_info_command *)command)->cryptid;
            return cryptid == 0;
        }
        cursor += command->cmdsize;
    }
    // No encryption command at all: never wrapped, so nothing to decrypt.
    return YES;
}

#pragma mark - Push entitlement

/// The aps-environment this build was signed with, or nil. Read off the running
/// process's own signature, so it describes the certificate actually used
/// rather than whichever one was meant to be.
static id FBPNotifyEntitlement(CFStringRef key) {
    SecTaskRef task = SecTaskCreateFromSelf(NULL);
    if (!task) return nil;
    CFTypeRef value = SecTaskCopyValueForEntitlement(task, key, NULL);
    CFRelease(task);
    if (!value) return nil;
    return (__bridge_transfer id)value;
}

static NSString *FBPNotifyPushEnvironment(void) {
    id value = FBPNotifyEntitlement(CFSTR("aps-environment"));
    NSString *environment = [value isKindOfClass:NSString.class] ? value : nil;
    return environment.length ? environment : nil;
}

#pragma mark - FBPNotifyDiagnostics

@implementation FBPNotifyDiagnostics

+ (void)refreshPermission {
    Class center = NSClassFromString(@"UNUserNotificationCenter");
    if (!center) return;
    [UNUserNotificationCenter.currentNotificationCenter
        getNotificationSettingsWithCompletionHandler:^(UNNotificationSettings *settings) {
        gFBPNotifyAuthorization = settings.authorizationStatus;
        gFBPNotifyAlertSetting = settings.alertSetting;
        gFBPNotifyAuthorizationKnown = YES;
    }];
}

+ (FBPNotifyCheck *)permissionCheck {
    NSString *title = FBPL(@"notifydiag.permission");
    NSString *base = FBPL(@"notifydiag.permission.detail");
    if (!gFBPNotifyAuthorizationKnown) {
        return FBPCheck(title, FBPL(@"notifydiag.checking"), FBPNotifyStateUnknown,
                        FBPDetail(base, FBPL(@"notifydiag.out.checking")));
    }
    switch (gFBPNotifyAuthorization) {
        case UNAuthorizationStatusAuthorized:
        case UNAuthorizationStatusEphemeral:
            // Allowed, but alerts can still be off on their own, and then
            // nothing is shown however well the rest of this works.
            if (gFBPNotifyAlertSetting == UNNotificationSettingDisabled) {
                return FBPCheck(title, FBPL(@"notifydiag.permission.noAlerts"),
                                FBPNotifyStateFail,
                                FBPDetail(base, FBPL(@"notifydiag.out.noAlerts")));
            }
            return FBPCheck(title, FBPL(@"notifydiag.permission.allowed"), FBPNotifyStatePass,
                            FBPDetail(base, FBPL(@"notifydiag.out.permissionOk")));
        case UNAuthorizationStatusProvisional:
            return FBPCheck(title, FBPL(@"notifydiag.permission.quiet"), FBPNotifyStateFail,
                            FBPDetail(base, FBPL(@"notifydiag.out.quiet")));
        case UNAuthorizationStatusDenied:
            return FBPCheck(title, FBPL(@"notifydiag.permission.denied"), FBPNotifyStateFail,
                            FBPDetail(base, FBPL(@"notifydiag.out.denied")));
        case UNAuthorizationStatusNotDetermined:
            return FBPCheck(title, FBPL(@"notifydiag.permission.notAsked"), FBPNotifyStateUnknown,
                            FBPDetail(base, FBPL(@"notifydiag.out.notAsked")));
    }
    return FBPCheck(title, FBPL(@"notifydiag.checking"), FBPNotifyStateUnknown,
                    FBPDetail(base, FBPL(@"notifydiag.out.checking")));
}

/// Which kind of certificate signed this build. It matters more than it looks:
/// a development signature registers the device with Apple's sandbox push
/// gateway, and Facebook's servers push to the production one, so the two never
/// meet and no notification arrives at all.
+ (FBPNotifyCheck *)signingCheck {
    NSString *title = FBPL(@"notifydiag.signing");
    NSString *base = FBPL(@"notifydiag.signing.detail");

    NSString *environment = FBPNotifyPushEnvironment();
    id taskAllow = FBPNotifyEntitlement(CFSTR("get-task-allow"));
    BOOL debuggable = [taskAllow isKindOfClass:NSNumber.class] && [taskAllow boolValue];

    if (!environment) {
        return FBPCheck(title, FBPL(@"notifydiag.signing.unsigned"), FBPNotifyStateFail,
                        FBPDetail(base, FBPL(@"notifydiag.out.signUnsigned")));
    }
    if ([environment isEqualToString:@"production"] && !debuggable) {
        return FBPCheck(title, FBPL(@"notifydiag.signing.distribution"), FBPNotifyStatePass,
                        FBPDetail(base, FBPL(@"notifydiag.out.signDistribution")));
    }
    return FBPCheck(title, FBPL(@"notifydiag.signing.development"), FBPNotifyStateFail,
                    FBPDetail(base, FBPL(@"notifydiag.out.signDevelopment")));
}

+ (FBPNotifyCheck *)extensionCheck {
    NSString *title = FBPL(@"notifydiag.extension");
    NSString *base = FBPL(@"notifydiag.extension.detail");
    NSBundle *appex = FBPNotifyServiceExtension();
    if (!appex) {
        return FBPCheck(title, FBPL(@"notifydiag.extension.missing"), FBPNotifyStateFail,
                        FBPDetail(base, FBPL(@"notifydiag.out.extMissing")));
    }
    NSString *binary = appex.executablePath;
    if (!binary) {
        return FBPCheck(title, FBPL(@"notifydiag.extension.missing"), FBPNotifyStateFail,
                        FBPDetail(base, FBPL(@"notifydiag.out.extMissing")));
    }

    BOOL readable = NO;
    BOOL decrypted = FBPNotifyBinaryIsDecrypted(binary, &readable);
    if (!readable) {
        return FBPCheck(title, FBPL(@"notifydiag.extension.unreadable"), FBPNotifyStateUnknown,
                        FBPDetail(base, FBPL(@"notifydiag.out.extUnreadable")));
    }
    return decrypted
        ? FBPCheck(title, FBPL(@"notifydiag.extension.decrypted"), FBPNotifyStatePass,
                   FBPDetail(base, FBPL(@"notifydiag.out.extOk")))
        : FBPCheck(title, FBPL(@"notifydiag.extension.encrypted"), FBPNotifyStateFail,
                   FBPDetail(base, FBPL(@"notifydiag.out.extEncrypted")));
}

+ (FBPNotifyCheck *)pushEntitlementCheck {
    NSString *title = FBPL(@"notifydiag.push");
    NSString *base = FBPL(@"notifydiag.push.detail");
    NSString *environment = FBPNotifyPushEnvironment();
    if (!environment) {
        return FBPCheck(title, FBPL(@"notifydiag.push.missing"), FBPNotifyStateFail,
                        FBPDetail(base, FBPL(@"notifydiag.out.pushMissing")));
    }
    // The value is Apple's own word, "development" or "production"; either one
    // signs for push, so it is shown rather than judged.
    return FBPCheck(title, environment, FBPNotifyStatePass,
                    FBPDetail(base, [NSString stringWithFormat:FBPL(@"notifydiag.out.pushOk"),
                                                               environment]));
}

+ (FBPNotifyCheck *)sessionSharingCheck {
    NSString *title = FBPL(@"notifydiag.session");
    NSString *base = FBPL(@"notifydiag.session.detail");

    // Read the groups out of this process's own signature. The extension looks
    // in Facebook's group and nowhere else, so holding it is the whole test;
    // a re-signed build carries the signer's stand-in groups instead.
    id groups = FBPNotifyEntitlement(CFSTR("com.apple.security.application-groups"));
    if (![groups isKindOfClass:NSArray.class]) {
        return FBPCheck(title, FBPL(@"notifydiag.session.none"), FBPNotifyStateFail,
                        FBPDetail(base, FBPL(@"notifydiag.out.sessionNone")));
    }
    if ([groups containsObject:kFBPNotifyAppGroup] ||
        fbpProcessHoldsAppGroup(kFBPNotifyAppGroup)) {
        return FBPCheck(title, kFBPNotifyAppGroup, FBPNotifyStatePass,
                        FBPDetail(base, FBPL(@"notifydiag.out.sessionOk")));
    }
    // Name what it holds instead: on a re-signed build that string is the
    // signer's own group, and seeing it is what explains the generic text.
    NSString *first = [groups firstObject];
    NSString *outcome =
        [NSString stringWithFormat:FBPL(@"notifydiag.out.sessionRemapped"),
                                   first.length ? first : FBPL(@"notifydiag.session.none"),
                                   kFBPNotifyAppGroup];
    return FBPCheck(title, first.length ? first : FBPL(@"notifydiag.session.none"),
                    FBPNotifyStateFail, FBPDetail(base, outcome));
}

+ (FBPNotifyCheck *)keychainCheck {
    NSString *title = FBPL(@"notifydiag.keychain");
    NSString *base = FBPL(@"notifydiag.keychain.detail");

    // What the host app itself says it keeps the session under, read from its
    // own Info.plist rather than written down here: a rebranded build carries
    // a different value, and the extension follows the app's.
    NSString *expected =
        [NSBundle.mainBundle objectForInfoDictionaryKey:@"FBKeychainAccessGroup"];
    id groups = FBPNotifyEntitlement(CFSTR("keychain-access-groups"));
    if (!expected.length || ![groups isKindOfClass:NSArray.class]) {
        return FBPCheck(title, FBPL(@"notifydiag.keychain.none"), FBPNotifyStateFail,
                        FBPDetail(base, FBPL(@"notifydiag.out.keychainNone")));
    }

    // Unlike an app group, a keychain group survives re-signing: the team
    // prefix is rewritten but the name after it is kept, and the extension is
    // re-signed with the same one. So the name is what has to match, not the
    // whole string.
    NSRange dot = [expected rangeOfString:@"."];
    NSString *suffix =
        (dot.location == NSNotFound) ? expected : [expected substringFromIndex:dot.location];
    for (NSString *group in groups) {
        if (![group isKindOfClass:NSString.class]) continue;
        // "TEAMID.*" is a wildcard: it grants every group under that team, the
        // extension's included, so it satisfies this as fully as the name does.
        BOOL wildcard = [group hasSuffix:@".*"];
        if ([group hasSuffix:suffix] || wildcard) {
            NSString *outcome =
                [NSString stringWithFormat:FBPL(wildcard ? @"notifydiag.out.keychainWildcard"
                                                         : @"notifydiag.out.keychainOk"),
                                           group, expected];
            return FBPCheck(title, group, FBPNotifyStatePass, FBPDetail(base, outcome));
        }
    }
    NSString *first = [groups firstObject];
    NSString *outcome =
        [NSString stringWithFormat:FBPL(@"notifydiag.out.keychainMismatch"),
                                   first.length ? first : FBPL(@"notifydiag.keychain.none"),
                                   expected];
    return FBPCheck(title, first.length ? first : FBPL(@"notifydiag.keychain.none"),
                    FBPNotifyStateFail, FBPDetail(base, outcome));
}

/// The entitlements Facebook's notification path depends on. Named here only as
/// keys to look up; every value reported is read from the signature this build
/// actually carries.
+ (FBPNotifyCheck *)entitlementsCheck {
    NSString *title = FBPL(@"notifydiag.entitlements");
    NSString *base = FBPL(@"notifydiag.entitlements.detail");

    NSArray<NSArray<NSString *> *> *wanted = @[
        @[ @"aps-environment", FBPL(@"notifydiag.ent.push") ],
        @[ @"com.apple.developer.usernotifications.communication",
           FBPL(@"notifydiag.ent.communication") ],
        @[ @"com.apple.developer.usernotifications.time-sensitive",
           FBPL(@"notifydiag.ent.timeSensitive") ],
    ];

    NSMutableArray<FBPNotifyCheck *> *children = [NSMutableArray array];
    NSUInteger granted = 0;
    for (NSArray<NSString *> *entry in wanted) {
        id value = FBPNotifyEntitlement((__bridge CFStringRef)entry[0]);
        BOOL has = (value != nil);
        if (has) granted++;
        [children addObject:[[FBPNotifyCheck alloc]
            initWithTitle:entry[1]
                    value:(has ? FBPL(@"notifydiag.ent.granted") : FBPL(@"notifydiag.ent.missing"))
                    state:(has ? FBPNotifyStatePass : FBPNotifyStateFail)
                   detail:entry[0]
                 children:nil]];
    }

    // The filtering entitlement belongs to the extension, not to us, so it
    // cannot be read with SecTask from this process. The profile the extension
    // was signed with is a file we can read, and the key appears in it only
    // when it was granted. Without a profile there is nothing to go on.
    FBPNotifyState filterState = FBPNotifyStateUnknown;
    NSString *filterValue = FBPL(@"notifydiag.ent.unknown");
    NSBundle *appex = FBPNotifyServiceExtension();
    NSString *profile = [appex pathForResource:@"embedded" ofType:@"mobileprovision"];
    NSData *profileData = profile ? [NSData dataWithContentsOfFile:profile
                                                           options:NSDataReadingMappedIfSafe
                                                             error:NULL]
                                  : nil;
    if (profileData.length) {
        NSData *key = [@"com.apple.developer.usernotifications.filtering"
                          dataUsingEncoding:NSUTF8StringEncoding];
        BOOL has = [profileData rangeOfData:key options:0
                                      range:NSMakeRange(0, profileData.length)].location != NSNotFound;
        filterState = has ? FBPNotifyStatePass : FBPNotifyStateFail;
        filterValue = has ? FBPL(@"notifydiag.ent.granted") : FBPL(@"notifydiag.ent.missing");
        if (has) granted++;
    }
    [children addObject:[[FBPNotifyCheck alloc]
        initWithTitle:FBPL(@"notifydiag.ent.filtering")
                value:filterValue
                state:filterState
               detail:@"com.apple.developer.usernotifications.filtering"
             children:nil]];

    NSString *value = [NSString stringWithFormat:FBPL(@"notifydiag.entitlements.count"),
                                                 (unsigned long)granted,
                                                 (unsigned long)children.count];
    FBPNotifyState state = (granted == children.count) ? FBPNotifyStatePass : FBPNotifyStateFail;

    // Name the ones still outstanding, so the page says which of the four it
    // means rather than leaving the count to be decoded.
    NSMutableArray<NSString *> *outstanding = [NSMutableArray array];
    for (FBPNotifyCheck *child in children) {
        if (child.state != FBPNotifyStatePass) [outstanding addObject:child.title];
    }
    NSString *outcome =
        outstanding.count
            ? [NSString stringWithFormat:FBPL(@"notifydiag.out.entMissing"),
                        [outstanding componentsJoinedByString:FBPL(@"notifydiag.summary.separator")]]
            : FBPL(@"notifydiag.out.entOk");

    return [[FBPNotifyCheck alloc] initWithTitle:title value:value state:state
                                          detail:FBPDetail(base, outcome) children:children];
}

+ (NSString *)summaryOf:(NSArray<FBPNotifyCheck *> *)checks {
    NSMutableArray<NSString *> *failed = [NSMutableArray array];
    NSMutableArray<NSString *> *unknown = [NSMutableArray array];
    for (FBPNotifyCheck *check in checks) {
        if (check.state == FBPNotifyStateFail) [failed addObject:check.title];
        if (check.state == FBPNotifyStateUnknown) [unknown addObject:check.title];
    }
    if (!failed.count && !unknown.count) return FBPL(@"notifydiag.summary.ok");

    NSString *separator = FBPL(@"notifydiag.summary.separator");
    if (!failed.count) {
        return [NSString stringWithFormat:FBPL(@"notifydiag.summary.unknown"),
                                          [unknown componentsJoinedByString:separator]];
    }
    // Naming the failures is the whole point of the line, so the generic-text
    // warning only follows when something actually failed.
    return [NSString stringWithFormat:FBPL(@"notifydiag.summary.failed"),
                                      [failed componentsJoinedByString:separator]];
}

+ (NSArray<FBPNotifyCheck *> *)checks {
    // Asked for again on every build of the page: the permission is the one a
    // user leaves to change in Settings and comes straight back from.
    [self refreshPermission];
    return @[
        [self permissionCheck],
        [self signingCheck],
        [self extensionCheck],
        [self pushEntitlementCheck],
        [self sessionSharingCheck],
        [self keychainCheck],
        [self entitlementsCheck],
    ];
}

#pragma mark - Export

+ (NSDictionary *)dictionaryForCheck:(FBPNotifyCheck *)check {
    NSString *state = @"unknown";
    if (check.state == FBPNotifyStatePass) state = @"pass";
    if (check.state == FBPNotifyStateFail) state = @"fail";

    NSMutableDictionary *entry = [@{ @"check" : check.title,
                                     @"result" : check.value,
                                     @"state" : state } mutableCopy];
    if (check.children.count) {
        NSMutableArray *children = [NSMutableArray array];
        for (FBPNotifyCheck *child in check.children) {
            [children addObject:[self dictionaryForCheck:child]];
        }
        entry[@"entries"] = children;
    } else if (check.detail.length) {
        // A leaf's detail is the entitlement key it read; the parents' is page
        // prose, which a report does not need.
        entry[@"key"] = check.detail;
    }
    return entry;
}

+ (NSURL *)writeReportFile {
    NSArray<FBPNotifyCheck *> *checks = [self checks];
    NSMutableArray *entries = [NSMutableArray array];
    for (FBPNotifyCheck *check in checks) {
        NSMutableDictionary *entry = [[self dictionaryForCheck:check] mutableCopy];
        [entry removeObjectForKey:@"key"];
        [entries addObject:entry];
    }

    NSDictionary *report = @{
        @"generated" : [NSISO8601DateFormatter stringFromDate:NSDate.date
                                                     timeZone:NSTimeZone.systemTimeZone
                                                formatOptions:NSISO8601DateFormatWithInternetDateTime],
        @"tweakVersion" : FBP_VERSION,
        @"bundleIdentifier" : NSBundle.mainBundle.bundleIdentifier ?: @"",
        @"appVersion" :
            [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"",
        @"system" : [NSString stringWithFormat:@"%@ %@", UIDevice.currentDevice.systemName,
                                               UIDevice.currentDevice.systemVersion],
        @"device" : UIDevice.currentDevice.model ?: @"",
        @"summary" : [self summaryOf:checks],
        @"checks" : entries,
    };

    NSError *error = nil;
    NSData *json = [NSJSONSerialization dataWithJSONObject:report
                                                   options:NSJSONWritingPrettyPrinted |
                                                           NSJSONWritingSortedKeys
                                                     error:&error];
    if (!json) return nil;

    NSString *path = [NSTemporaryDirectory()
        stringByAppendingPathComponent:@"facebook-plus-notifications.json"];
    if (![json writeToFile:path atomically:YES]) return nil;
    return [NSURL fileURLWithPath:path];
}

@end
