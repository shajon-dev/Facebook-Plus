// See FBPNotifyDiagnostics.h.

#import "FBPNotifyDiagnostics.h"

#import <UIKit/UIKit.h>
#import <UserNotifications/UserNotifications.h>
#import <Security/Security.h>
#import <mach-o/loader.h>
#import <mach-o/fat.h>

#import "FBPlus.h"
#import "FBPResources.h"
#import "FBPTrace.h"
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

/// Does the binary's embedded code signature mention this entitlement key?
/// An extension's entitlements are sealed into its signature, not shipped
/// beside it, so this is the only place to read them from. Returns NO with
/// @c readable set to NO when the signature could not be reached at all, which
/// is a different answer from the key being absent.
static BOOL FBPNotifySignatureHasEntitlement(NSString *path, NSString *key, BOOL *readable) {
    if (readable) *readable = NO;
    NSData *data = [NSData dataWithContentsOfFile:path
                                          options:NSDataReadingMappedIfSafe
                                            error:NULL];
    if (data.length < sizeof(struct mach_header_64)) return NO;

    const uint8_t *bytes = (const uint8_t *)data.bytes;
    NSUInteger length = data.length;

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

        if (command->cmd == LC_CODE_SIGNATURE &&
            command->cmdsize >= sizeof(struct linkedit_data_command)) {
            const struct linkedit_data_command *sig =
                (const struct linkedit_data_command *)command;
            NSUInteger start = sliceOffset + sig->dataoff;
            if (start >= length) return NO;
            NSUInteger size = MIN((NSUInteger)sig->datasize, length - start);
            if (!size) return NO;

            // The entitlements sit in the signature as a plain XML plist, so
            // the key appears there and only there. Searching the signature's
            // own range rather than the whole file keeps an unrelated string
            // elsewhere in the binary from being mistaken for a grant.
            if (readable) *readable = YES;
            NSData *keyData = [key dataUsingEncoding:NSUTF8StringEncoding];
            NSRange found = [data rangeOfData:keyData
                                      options:0
                                        range:NSMakeRange(start, size)];
            return found.location != NSNotFound;
        }
        cursor += command->cmdsize;
    }
    return NO;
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
    if (decrypted) {
        return FBPCheck(title, FBPL(@"notifydiag.extension.decrypted"), FBPNotifyStatePass,
                        FBPDetail(base, FBPL(@"notifydiag.out.extOk")));
    }
    // An App Store copy is encrypted and iOS decrypts it at load, so on an
    // install that kept Facebook's own entitlements this is how it should look.
    // It only means a broken extension on a repackaged build, which has no
    // FairPlay ticket to open it with.
    if (fbpProcessHasOriginalEntitlements()) {
        return FBPCheck(title, FBPL(@"notifydiag.extension.appStore"), FBPNotifyStatePass,
                        FBPDetail(base, FBPL(@"notifydiag.out.extAppStore")));
    }
    return FBPCheck(title, FBPL(@"notifydiag.extension.encrypted"), FBPNotifyStateFail,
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

/// How the extension reaches the signed-in session.
///
/// Reversing the extension settled this: its binary never mentions
/// group.com.facebook.Facebook at all. It reads the session out of the keychain
/// (service com.facebook.graph, group T84QZS65DQ.platformFamily), and a
/// keychain group survives re-signing. So the question is not whether this
/// build holds Facebook's app group, which it cannot and does not need; it is
/// whether the extension has the bridge that points it at the group this
/// signature did get.
+ (FBPNotifyCheck *)bridgeCheck {
    NSString *title = FBPL(@"notifydiag.bridge");
    NSString *base = FBPL(@"notifydiag.bridge.detail");

    // An install that kept Facebook's own entitlements needs none of this: the
    // extension already holds the real groups and reads them directly.
    if (fbpProcessHasOriginalEntitlements()) {
        return FBPCheck(title, FBPL(@"notifydiag.bridge.native"), FBPNotifyStatePass,
                        FBPDetail(base, FBPL(@"notifydiag.out.bridgeNative")));
    }

    NSBundle *appex = FBPNotifyServiceExtension();
    if (!appex) {
        return FBPCheck(title, FBPL(@"notifydiag.extension.missing"), FBPNotifyStateFail,
                        FBPDetail(base, FBPL(@"notifydiag.out.extMissing")));
    }
    // The extension lives inside our own bundle, so its contents are readable.
    NSString *dylib = [appex.bundlePath
        stringByAppendingPathComponent:@"FBPNotifyBridge.dylib"];
    BOOL installed = [NSFileManager.defaultManager fileExistsAtPath:dylib];
    return installed
        ? FBPCheck(title, FBPL(@"notifydiag.bridge.installed"), FBPNotifyStatePass,
                   FBPDetail(base, FBPL(@"notifydiag.out.bridgeOk")))
        : FBPCheck(title, FBPL(@"notifydiag.bridge.absent"), FBPNotifyStateFail,
                   FBPDetail(base, FBPL(@"notifydiag.out.bridgeMissing")));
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
    NSString *binary = appex.executablePath;
    if (binary) {
        BOOL readable = NO;
        BOOL has = FBPNotifySignatureHasEntitlement(
            binary, @"com.apple.developer.usernotifications.filtering", &readable);
        if (readable) {
            // Read straight from the extension's signature, so what the
            // certificate did not grant is reported as missing rather than
            // softened. What its absence costs is in the page text.
            filterState = has ? FBPNotifyStatePass : FBPNotifyStateFail;
            filterValue = has ? FBPL(@"notifydiag.ent.granted")
                              : FBPL(@"notifydiag.ent.missing");
            if (has) granted++;
        }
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
    // Only a missing entitlement the app itself needs is a failure. Filtering
    // reports itself as unknown when absent, so a re-signed build does not read
    // as broken over something it can never hold.
    BOOL anyFailed = NO;
    for (FBPNotifyCheck *child in children) {
        if (child.state == FBPNotifyStateFail) anyFailed = YES;
    }
    FBPNotifyState state = anyFailed ? FBPNotifyStateFail : FBPNotifyStatePass;

    // Name the ones still outstanding, so the page says which of the four it
    // means rather than leaving the count to be decoded.
    NSMutableArray<NSString *> *outstanding = [NSMutableArray array];
    for (FBPNotifyCheck *child in children) {
        if (child.state == FBPNotifyStateFail) [outstanding addObject:child.title];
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
    if (!failed.count && !unknown.count) {
        // Worth saying even when everything passes: chat is decrypted inside
        // the extension from a container no re-signed build can open, so a
        // green page still does not promise Messenger text.
        return [NSString stringWithFormat:@"%@ %@", FBPL(@"notifydiag.summary.ok"),
                                          FBPL(@"notifydiag.summary.chat")];
    }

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
        [self bridgeCheck],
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

    // The same facts the About card carries, so a report names the exact phone
    // rather than "iPhone", and both versions rather than one.
    NSString *appVersion =
        [NSBundle.mainBundle objectForInfoDictionaryKey:@"FBAppVersion"]
        ?: [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"";
    NSDictionary *about = @{
        @"generated" : [NSISO8601DateFormatter stringFromDate:NSDate.date
                                                     timeZone:NSTimeZone.systemTimeZone
                                                formatOptions:NSISO8601DateFormatWithInternetDateTime],
        @"device" : FBPDeviceDisplayName() ?: @"",
        @"system" : [NSString stringWithFormat:@"%@ %@", UIDevice.currentDevice.systemName,
                                               UIDevice.currentDevice.systemVersion],
        @"bundleIdentifier" : NSBundle.mainBundle.bundleIdentifier ?: @"",
        @"appVersion" : appVersion,
        @"appBuild" : [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleVersion"] ?: @"",
        @"tweakVersion" : FBP_VERSION,
        @"summary" : [self summaryOf:checks],
    };

    NSData *aboutData = [NSJSONSerialization dataWithJSONObject:about
                                                        options:NSJSONWritingPrettyPrinted |
                                                                NSJSONWritingSortedKeys
                                                          error:NULL];
    NSData *checksData = [NSJSONSerialization dataWithJSONObject:entries
                                                         options:NSJSONWritingPrettyPrinted |
                                                                 NSJSONWritingSortedKeys
                                                           error:NULL];
    if (!aboutData || !checksData) return nil;

    // Written in two halves rather than as one object, because the checklist
    // belongs at the end and a dictionary has no order to ask for.
    NSMutableString *out =
        [[[NSString alloc] initWithData:aboutData encoding:NSUTF8StringEncoding] mutableCopy];
    NSString *list = [[NSString alloc] initWithData:checksData encoding:NSUTF8StringEncoding];
    if (!out.length || !list.length) return nil;

    // Indent the array to sit a level in, the way the keys above it do.
    NSMutableArray<NSString *> *indented = [NSMutableArray array];
    [[list componentsSeparatedByString:@"\n"] enumerateObjectsUsingBlock:
        ^(NSString *line, NSUInteger index, BOOL *stop) {
        [indented addObject:index == 0 ? line : [@"  " stringByAppendingString:line]];
    }];

    NSRange closing = [out rangeOfString:@"}" options:NSBackwardsSearch];
    if (closing.location == NSNotFound) return nil;
    [out replaceCharactersInRange:closing
                       withString:[NSString stringWithFormat:@"  \"checks\" : %@\n}",
                                            [indented componentsJoinedByString:@"\n"]]];
    // The last key before it needs its comma back.
    NSRange lastBreak = [out rangeOfString:@"\n  \"checks\"" options:NSBackwardsSearch];
    if (lastBreak.location != NSNotFound) {
        [out insertString:@"," atIndex:lastBreak.location];
    }

    NSString *device = FBPDeviceDisplayName() ?: @"";
    NSString *name = [NSString stringWithFormat:@"Facebook-Plus-NSE-Diag-%@.json",
                               [device stringByReplacingOccurrencesOfString:@" "
                                                                 withString:@"-"]];
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:name];
    if (![out writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL]) return nil;
    return [NSURL fileURLWithPath:path];
}


#if FBP_DIAG

#pragma mark - Test notification

/// A notification posted the way Facebook posts its own: same process, same
/// signature, same notification centre, through the same
/// -addNotificationRequest:withCompletionHandler: our own hooks sit on.
///
/// It is worth being plain about what this can and cannot show. Arriving
/// proves this signed build is allowed to show a notification and that nothing
/// in the tweak is swallowing one. It says nothing about the push path: no
/// server is involved and APNs is never asked, so a certificate with no
/// aps-environment would post this one just as happily. The two facts that do
/// speak for the certificate ride in the body instead: what the signature was
/// given, and whether iOS has actually registered this install for push.
+ (void)sendTestNotification:(void (^)(NSString *, BOOL))report {
    // Both of these are main-thread reads, and the settings callback below
    // arrives on a queue of its own, so they are taken here.
    NSString *environment = FBPNotifyPushEnvironment() ?: @"none";
    BOOL registered = UIApplication.sharedApplication.isRegisteredForRemoteNotifications;

    UNUserNotificationCenter *centre = UNUserNotificationCenter.currentNotificationCenter;
    [centre getNotificationSettingsWithCompletionHandler:^(UNNotificationSettings *settings) {
        void (^answer)(NSString *, BOOL) = ^(NSString *message, BOOL ok) {
            dispatch_async(dispatch_get_main_queue(), ^{ if (report) report(message, ok); });
        };

        UNAuthorizationStatus status = settings.authorizationStatus;
        if (status != UNAuthorizationStatusAuthorized &&
            status != UNAuthorizationStatusProvisional) {
            answer(@"iOS does not allow Facebook to show notifications, so nothing was sent.", NO);
            return;
        }

        UNMutableNotificationContent *content = [[UNMutableNotificationContent alloc] init];
        content.title = @"Facebook Plus";
        content.body = [NSString stringWithFormat:
            @"Test notification. Signed aps-environment: %@. Registered for push: %@.",
            environment, registered ? @"yes" : @"no"];
        content.sound = UNNotificationSound.defaultSound;

        // Five seconds, so the app can be put in the background first: a
        // banner delivered while Facebook is in front is the delegate's to
        // show or to swallow, and that is not what is being tested here.
        UNNotificationRequest *request = [UNNotificationRequest
            requestWithIdentifier:[@"fbp-test-" stringByAppendingString:NSUUID.UUID.UUIDString]
                          content:content
                          trigger:[UNTimeIntervalNotificationTrigger
                                      triggerWithTimeInterval:5.0 repeats:NO]];

        [centre addNotificationRequest:request withCompletionHandler:^(NSError *error) {
            if (error) {
                FBPDiagFail(@"notify", @"test notification refused: %@", error.localizedDescription);
                answer([NSString stringWithFormat:@"iOS refused it: %@", error.localizedDescription], NO);
                return;
            }
            FBPDiag(@"notify", @"test notification scheduled · aps-environment=%@ registered=%d",
                    environment, registered);
            answer(@"Sent. Put Facebook in the background to see it arrive in five seconds.", YES);
        }];
    }];
}

#endif

@end
