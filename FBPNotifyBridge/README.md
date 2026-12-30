# FBPNotifyBridge

A second, deliberately small dylib that `build.py` injects into
`NotificationServiceExtension.appex`, so Facebook's notification service
extension applies the same container and keychain redirects the main app already
does. Without it the extension runs on a re-signed build with no session, and
every notification it is handed comes back as it arrived.

This file documents the notification path end to end: what Facebook sends, what
the extension can do with it, what the tweak does with the rest, and what was
measured or read rather than assumed.

## Status

Notifications arrive with their text, in every application state, including with
the app closed.

| Install | Behaviour |
|---|---|
| Re-signed (sideloaded) | Detailed, from one of two places. Where the push carries sealed content Facebook's own extension opens it and delivers the real title and body. Where it carries only routing, the sentence is posted by the tweak out of text Facebook has already fetched. |
| Original entitlements (TrollStore, or the `.deb` on a jailbroken App Store Facebook) | Untouched. The redirects stand down where Facebook's own entitlements are intact. |

Facebook's own pipeline still sends a bare badge or a generic banner for a like
or a comment, and nothing a client sends changes that. What the tweak changes is
what the user ends up seeing.

To see how a particular install is doing, open **Settings → Notifications** in
the tweak. It runs eight checks against the running process and its signature,
explains each on its own page, posts a test notification, and exports the lot as
JSON. Nothing has to be installed to answer any of those questions.

---

## How a notification reaches the user

### Facebook sends more than one shape of push

```
A Messenger message or call     A silent badge update     A generic alert
---------------------------     ---------------------     ---------------
"aps": {                        "aps": {                  "aps": {
  "alert": { … real text … },     "content-available": 1,    "alert": {
  "mutable-content": 1,           "sound": "default",          "body": "You have
  "sound": "default"              "badge": 1                    a new
}                               }                               notification."
                                "pim": { "nt":                },
                                  "badge_update" }            "mutable-content": 1,
                                                              "content-available": 1,
                                                              "badge": 1
                                                            }
```

`mutable-content: 1` is what iOS requires before it will start a notification
service extension. The middle shape does not carry it, and `apsd` drops it
before any of this project's code exists:

```
Saving notification … NO [ hasAlertContent: NO, shouldPresentAlert: YES ]
Error saving notification … "Repository could not save notification.
                             No content that needs to alert."
NOT delivering user visible push notification
```

The third shape does start the extension, with this dylib inside it:

```
[NSE] notify bridge loaded into com.facebook.Facebook.NotificationServiceExtension
      (container=1, suite=1)
[NSE] NSE RAN for request 832A7D1D… — incoming title '' body 'You have a new notification.'
```

### Two content shapes, and only one of them can be expanded

Measured on 2026-12-27, with the extension running and this bridge inside it.
The same account receives both, and they behave nothing alike:

```
NSE RAN for request 10177134090980790 — incoming body 'You have a new notification.'
NSE payload keys: aps,ep,ki,pim,pnid
NSE RESULT after 0.48s: CONTENT REPLACED
  — title 'Official International Queen Fan Club'
    body  'You were mentioned in this comment: "…"'

NSE RAN for request 5FB68D99-3A3C-4B4E-88DC-2E17E6E8CE61 — incoming body 'You have a new notification.'
NSE payload keys: aps,is,p,pim,pnid
NSE RESULT after 0.02s: UNCHANGED (sealed content not opened)
```

`ep` is the content, sealed, and `ki` the id of the key it was sealed under.
Facebook's own `FBNotificationService` opens that one locally, and it opens it on
a re-signed build: 0.48 s is decryption, not a round trip.

The `is` + `p` shape carries no content at all. Two hundredths of a second is
Facebook's extension looking and finding nothing to open. **That is the
notification that stays generic**, and it is the one the tweak's own posting
exists for.

### What the tweak does with the shape that carries nothing

It asks Facebook's notifications list to refresh, reads the sentence off the new
row, and posts the banner itself. Confirmed on device on 2026-12-12 with the app
closed:

```
list read: 15 row(s) in hand when the push arrived
list refresh: asking with reason=13 loadSize=16 (recorded this launch)
list load: count=16 result=0 isLoading=0 state=BACKGROUND
list/network: posting id=1797024702951754 state=2 title=0 body=43
list/network: delivered id=1797024702951754
```

Fifteen rows became sixteen and the banner went out at `state=2`. The banner
carries a title, a picture and a destination, all three read off the list row:
the title is the first name Facebook sets in bold in the sentence, the picture is
the one the row shows, and a tap follows the link the row follows.

### The generic banner is a duplicate, and it comes down

The third shape carries a visible alert and calls itself a badge update, so
Facebook shows a banner for an event whose own payload says it has no content,
and a moment later the tweak shows the same event with its text.

`fbpNotifyClearPlaceholder` takes the first one down from the completion of the
tweak's own delivery, so the placeholder only goes once something readable has
replaced it. It removes a delivered notification only when it has no title and
its `pim.nt` is `badge_update`. No text is matched, so no translation of the
placeholder is needed, and a Messenger push, which carries a title and a
different `nt`, can never be mistaken for one.

A delivery does not follow every placeholder: the banner may have gone out
already off an earlier push's refresh, the notification may have been read on
another device, or its row may not be in the list yet. `fbpNotifySettle` looks
again after each load, asks the list once more while a placeholder is standing,
and only then takes one down, and only if it arrived within fifteen seconds of an
event already announced or read.

There is no earlier place to do this. Suppressing a push before it is shown needs
`com.apple.developer.usernotifications.filtering`, which Apple grants per bundle
identifier and no third-party certificate carries, and
`-userNotificationCenter:willPresentNotification:` is consulted only while the
app is in the foreground. These arrive in the background.

### Why a posted banner was silently swallowed

A notification posted while the app is in the foreground is not drawn by iOS: the
app's own `UNUserNotificationCenterDelegate` is asked what to present, and
inactive counts as the foreground. Facebook's delegate is
`FBUNUserNotificationCenterDelegate`, and its answer was read out of the 588 main
binary at `0x100369f7c`:

```c
puVar11 = XPluginsGetDataForSocket(0x1ec31898);
if (*puVar11 == NULL) {
    (**(arg3 + 0x10))(arg3, 1);        // completionHandler(1)
} else {
    (*pcVar10)(arg2, uVar3, arg3);     // a Facebook plugin decides
}
```

`arg3` is the completion-handler block and `+0x10` is a block's `invoke` pointer,
so the fallback branch is literally `completionHandler(1)`.
`UNNotificationPresentationOptions` `1` is `Badge` alone: no banner, no sound, not
even a row in Notification Center. The other branch hands the notification to a
Facebook plugin that reads `pim` and `pnid`, which a notification of the tweak's
does not carry. Every banner this route posted was lost that way until
`%group FBPLocalNotifyPresent` in
[`FBPLocalNotify.xm`](../src/Features/Notifications/FBPLocalNotify.xm) began
answering `Banner | List | Sound` for a request carrying the `fbplus.` prefix and
passing everything else to `%orig`.

### Why a refresh of ours answered out of rows it already held

`-[FBNotificationsDataObservable refreshWithReason:loadSize:shouldClearCache:]`
dispatches a block, at `0x1af1f38` in `FBSharedFramework` 591.0.0:

```
0x01af1f54   ldr  x2, [x23, 0x28]    ; reason
0x01af1f58   sub  x8, x2, 6
0x01af1f5c   cmp  x8, 3
0x01af1f60   b.lo 0x01af1f6c         ; reason 6, 7 or 8 → clear
0x01af1f64   ldrb w8, [x23, 0x38]    ; shouldClearCache
0x01af1f68   tbz  w8, 0, 0x01af1fc0  ; NO → straight to the tail
…
0x01af1fb8   (the clear path walks -_inMemoryRowCacheTokens, invalidating each)
0x01af1fc0   ldr  x3, [x23, 0x30]    ; loadSize
0x01af1fcc   bl   …                  ; -_refreshWithReason:loadSize:isRetry:
```

Only the clear path invalidates the in-memory row cache tokens; the worker is
called either way with the same reason and load size. The tweak replayed
Facebook's own reason, which is 1 or 4 and never 6 to 8, and passed `NO`, the one
combination that lets the answer come back out of the rows already in hand. In
one capture three asks each returned the same seven rows, the newest hours old.
The ask passes `YES` now: the same build went from sixteen rows to seventeen with
the freshest eighteen seconds old. Nothing is deleted on that path. The tokens
are what send the next query to the network.

---

## Checking an install

**Settings → Notifications** is the whole answer. It reads the running process
and its signature, so what it reports is what this build actually has.

| Check | What it reports |
|---|---|
| Notification Permission | Whether iOS has authorization, and which of alert, sound, badge, lock screen and Notification Center are on |
| Bundle Identifier | Whether the host bundle is still `com.facebook.Facebook`, which APNs routes by |
| Signing Certificate | Distribution or development. A development signature registers the device with Apple's sandbox push gateway while Facebook's servers push to the production one, so the two never meet and nothing arrives |
| Service Extension | Whether the appex is present and its binary is decrypted. An App Store copy is encrypted and iOS opens it at load, so that reads as healthy only where the entitlements are Facebook's own |
| Push Entitlement | The signed `aps-environment`, shown rather than judged |
| Session Bridge | Whether this dylib is inside the appex, or whether the install keeps Facebook's own entitlements and needs none of it |
| Keychain Sharing | Whether the signature carries a group whose name matches the one the host app's `Info.plist` names in `FBKeychainAccessGroup`. A team wildcard satisfies it as fully as the name |
| Notification Entitlements | `aps-environment`, the communication entitlement and the time-sensitive one, each named and each reported from the signature |

Alongside them, **Send Test Notification** posts one through the app's own centre
and reports what came back, and **Export Report** writes every check and its
detail to JSON.

> [!NOTE]
> An App Group is not what the session depends on. Facebook's extension never
> mentions `group.com.facebook.Facebook`: it reads the session out of the
> keychain, under the group the host app names in `FBKeychainAccessGroup`, and a
> keychain group survives re-signing because the team prefix is rewritten while
> the name after it is kept. What a signer-owned App Group is needed for is the
> container redirect, which is how Messenger's own store is reached. The Session
> Bridge and Keychain Sharing rows report both, on the build in hand.

For the lines behind a decision, **Settings → Logs → Export**. The trace is
compiled into every build, release included, and what it records is chosen at
runtime by the switches on that screen. An extension gets no console of its own,
so a trace that exists only in a special build is a trace nobody has when it
matters. Over USB the same lines come from

```bash
idevicesyslog -u <udid> -m FBPDIAG     # or Console.app, subsystem com.shajon.fbplus
```

The extension writes into the app's own log file in the shared container, and its
lines are prefixed with the extension's name, so `[NotificationServiceExtension]`
tells them from the app's. A notification's title and body are named, and the
keys of its payload, never a payload value.

---

## What this dylib is

Facebook's extension resolves the logged-in session from two places a re-signed
build cannot reach:

| What Facebook uses | Why a re-signed build loses it |
|---|---|
| App Groups `group.com.facebook.Facebook`, `group.com.facebook.family`, `group.com.facebook.msysstorage` | Apple will not authorize another team's group id. A third-party certificate can never claim `group.com.facebook.*` |
| Keychain group `T84QZS65DQ.platformFamily`, which the extension's own `Info.plist` names as `FBKeychainAccessGroup` | Meta's team prefix. The name survives a re-sign; the prefix does not |

The main app already works around both, in `src/PluginsInject/`. The extension
never saw any of that, because `FacebookPlus.dylib` is injected into the main
binary only. This dylib carries the same code into the appex. It contains:

- `FBPNotifyBridge.mm`, which swizzles
  `-[NSFileManager containerURLForSecurityApplicationGroupIdentifier:]` and
  `-[NSUserDefaults _initWithSuiteName:container:]`;
- `src/PluginsInject/Paths.mm`, which resolves the signer's real App-Group
  container from the live entitlements (shared with the main tweak);
- `src/PluginsInject/PluginsInject.mm`, `SecRebinds.xm` and `fishhook/fishhook.c`,
  the keychain access-group probe and the `SecItem*` rebinds (shared);
- `src/PluginsInject/GroupDefaultsMirror.xm`, the app's group defaults carried to
  the extension (shared), and the only file here with a logos `%hook`;
- `src/Core/FBPTrace.m`, the shared log (shared).

It links Foundation, Security and MobileCoreServices, no UIKit and none of the
settings, toast, font or feature code. About 130 KB.

### Why it is not the whole tweak

`FacebookPlus.dylib`'s `%ctor` has no bundle-id gate: it registers preferences
and installs every feature hook unconditionally, and it links UIKit. An extension
runs under a hard 24 MB memory limit and a short execution window, and being
killed there makes notifications worse rather than better, because iOS falls back
to the payload as it arrived.

### Why the mapping has to be identical in both processes

Both build their redirected containers as
`<signer's App-Group container>/<requested group id>`, which is one shared
directory only if both pick the same container. `Paths.mm` filters out
Meta-owned ids, sorts the remainder with a locale-independent comparison, and
takes the first that actually resolves, rather than trusting `firstObject` and
whatever order the entitlement array arrives in. The path construction in
`FBPNotifyBridge.mm` is a line-for-line match of
`src/PluginsInject/SideloadFix.xm`, including the `group` prefix check and the
`Documents/<group id>` fallback. **Change one, change the other.**

### Why the keychain rebinds are here

The container redirect alone cannot surface a session: the extension asks the
keychain for a group a re-signed build can never be granted, so the request fails
before any container is consulted. Rewriting the group is what makes it succeed.

That half was broken for weeks. The rebind once forced `kSecAttrAccessGroup` on
every `SecItem*` call; narrowing it to stop breaking system and auth frameworks
passed `kSecUseDataProtectionKeychain` queries through untouched, which in this
binary is precisely Meta's own Swift keychain stores. In the 586.0.0 extension
binary `kSecAttrAccessControl` is not imported at all, so half that rule was dead
code, and `kSecUseDataProtectionKeychain` has exactly two load sites, both Swift
global-accessor thunks, with the `kSecAttrAccessGroup` thunk called four
instructions earlier at each of their four call sites: both keys go into the same
dictionary. `SecRebinds.xm` now decides per query with three outcomes, `leave`,
`pin` and `strip`, under one rule. Never leave a query asking for an access group
this process cannot possibly hold, and never move a query that already asks for
one it can. `com.apple.*` groups stay untouched.

> [!IMPORTANT]
> fishhook rebinds the symbol process-wide, so these shims see every framework's
> keychain traffic, and in an extension a crash costs a notification. If the
> extension starts dying, this is the first thing to suspect.

### An original-entitlements install needs none of this

A TrollStore install, and the `.deb` injected into an App Store Facebook on a
jailbroken device, keep Facebook's real App Groups, its keychain group and the
filtering entitlement, so the pipeline works natively.

Until 2026-11-21 this layer ran there anyway and destroyed it. The redirect that
chooses somewhere to redirect into deliberately skips Meta-owned group ids, so on
those installs it found no candidate, returned nil, and the container hook fell
through to its `Documents/<group id>` fallback: the app wrote its session and its
Msys store into its own Documents while the extension, carrying no tweak at all,
read the real container. The redirects now ask a separate question first, whether
this process actually holds the entitlement it is asking about, rather than
inferring it from whether a redirect target exists. `fbpProcessHoldsAppGroup`,
`fbpProcessHoldsKeychainGroup` and `fbpProcessHasOriginalEntitlements` in
`Paths.mm` read the live entitlements through `LSBundleProxy`; a group the
signature holds is handed to the original implementation untouched, and
Facebook's own app group standing in the list stands the whole layer down.
Keychain wildcards are expanded, so `T84QZS65DQ.*` covers
`T84QZS65DQ.platformFamily`.

> [!IMPORTANT]
> The bridge links CydiaSubstrate, because `GroupDefaultsMirror.xm` carries a
> `%hook`, and theos writes that dependency as the absolute path
> `/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate`, which no
> sideloaded device has. Left that way, dyld kills the extension at launch
> before a line of this dylib runs, and `--weak` on the appex's load command
> does not help: weak covers a missing dylib, not a missing dependency of that
> dylib. `cyan` rewrites the path to `@rpath` for the tweaks it injects, which
> is why the main binary is fine; a dylib added afterwards with `insert_dylib`
> never passes through it. `build.py` does the same rewrite itself and warns if
> any absolute `/Library/` dependency survives. Check the copy inside the appex
> in the built IPA, not `packages/FBPNotifyBridge.dylib`, which is the
> pre-injection copy:
>
> ```bash
> otool -L .../PlugIns/NotificationServiceExtension.appex/FBPNotifyBridge.dylib
> # @rpath/CydiaSubstrate.framework/CydiaSubstrate     <- right
> # /Library/Frameworks/CydiaSubstrate.framework/...   <- the extension will not launch
> ```

---

## What the binaries say

### The sealed shape, and why a missing key is not the explanation

Read on 2026-12-31, out of the extension's own binary and `FBSharedFramework`
591.0.0.

The extension opens the sealed shape itself, with Apple's CryptoKit: it calls
`HPKE.Recipient.init(privateKey:ciphersuite:info:encapsulatedKey:)` and
`HPKE.Recipient.open(_:)` in process, over
DHKEM(Curve25519)/HKDF-SHA256/AES-GCM-256. Its payload model names the two fields
`encryptedPayload` and `keyId`; on the wire they arrive as `ep` and `ki`, which is
what the capture above shows. The private half is a Curve25519 key in a
generic-password store the app writes and the extension reads, chosen by key id.
The public half is registered with four fields and no more: `hpke_pubkey`,
`key_id`, `algorithm`, `request_id`.

App Attest is not in that path. It is a separate module with its own keychain
access group, its own network client and its own enrollment mutation, and the
latest key id the app caches belongs to DeviceCheck, a different id from the push
key's. Nothing in the registration input carries an attestation, an assertion or
a receipt.

So a re-signed build is not short of a key. The capture above opened a sealed
push in 0.48 s with nothing fetched. What is left to establish is narrower:
whether one event can arrive in both shapes, or whether the server picks a shape
per event type and the contentless ones never had content to send. Only a capture
answers that, and the probes in `FBPNotifyBridge.mm` are what will read it.

Two caveats. The decryption and registration were read statically and
spot-checked, and the keychain service, account and access-group literals were
not recovered, because the query dictionaries are built through outlined Swift
helpers. And none of it was re-checked on a device.

### Why the client-sync answer is empty

`+[FBNotificationsPageConnectionExtraData fieldsMetadataWithOutLength:]`
(`FBSharedFramework` `0x00931010`) writes `0x16` into its out length and returns a
table at `0x814fd08`: twenty-two fields, one of which is `lastPnidDirectlyAdded`,
referenced from `0x814fdb8` inside that table. So the page query can name a pnid,
through `-setPropertyValue:forKey:` on `FBGraphQLInput`.

It would still not fill the answer. The rows this account has are
`FBMemNotifPageNotificationRow` and `FBMemNotifPageNativeTemplateRow`; the only
push row class in either binary is `FBMemXFBNotifPagePushRow`, and
`-asFBNotifPagePushRow` answers nil for the two it has, so the rows are dropped
before the completion this project wraps is reached. That is why every answer has
been `0 push(es)` while the fetch reports success.

The cursor is not Unix seconds. `+getStoredPageCursor` (`0x100b3a600`) and
`+updateStoredPageCursor:` (`0x100b3a408`) both key off one pointer and pass the
value through untouched, and nothing gives it a format.

### Nothing this build sends could ask for content

The push-token registration schema was decoded field by field from the shipped
field-metadata table of `FBFBRegisterPushTokenInput` (26 GraphQL fields) and from
the exported `_FBPushRegistrationGraphAPIRequest` struct (18 more):

```
token, device_id, request_id, bundle_id, locale, url, transmitter_type_id,
ios_identifier_for_vendor, family_device_id, additional_profile_id,
client_reported_user_ids_list, encryption, hpke_params,
typed_os_settings{authorizationStatus}, extra_data_json{iphone_setting_mask}
```

Not one field describes an extension, its identifier, its presence or any
rich-notification capability. `extra_data_json` carries exactly one key, and every
bit of `iphone_setting_mask` is a `UNNotificationSettings` property. The setters
for the fields that go unsent do not exist in `__objc_methname` at all, so nothing
in the image could call them.

The app never looks at itself either: no `builtInPlugInsURL`, no `PlugIns` string,
no `NSExtensionPointIdentifier` lookup, and nothing reads entitlements or
provisioning data on the push path. `aps-environment` appears in no binary, so the
production-versus-sandbox gateway comes from an internal transmitter-type enum,
which a re-signed build reports correctly. The extension registers nothing of its
own: `FBRegisterPushTokenMutation`, `fbRegisterPushToken` and `me/push_tokens`
appear four times in `FBSharedFramework` and not once in the extension.

A re-signed build's registration is byte for byte a store build's: same bundle id,
same authorization status, same settings mask, same gateway.

`"p": {"pt_mc": "1"}` looked like a lever, Facebook's own metadata saying mutable
content while `aps` carried no such key. It is not one. `pt_mc` is a member of the
exported `FBPushKeys` struct; the main app reads 138 of that struct's members and
`pt_mc` is not among them, nor are `pne_cif`, `pne_cfa`, `pne_gcl`, `pt_flpnid`,
`kce`, `nsepw` or `nse`. The extension carries its own copies of exactly those
strings. The cluster is a server-to-extension hint. `mutable-content` itself is
only ever read, never written, at five sites across two binaries.

**What a push carries is decided by Facebook's servers.** Everything the client
controls has been walked to its end: session sharing works, the extension-side
fetch is not implemented in the app, the list cannot be made to fetch the row for
a push that has none, and the registration carries no capability to misreport.

---

## Reading a capture

`pim.nt` cannot sort the two shapes. Every contentless push captured so far calls
itself `badge_update`, whatever the event was, so a mention arriving both ways is
listed under two names and each name still looks as though it only ever arrives
one way. What does tell them apart is what became of each push. `NSE push kind`
and `NSE RESULT` carry the same request id:

| In the log | What it means |
|---|---|
| `ep=1`, then `CONTENT REPLACED` | Sealed, and opened. Nothing to fix |
| `ep=1`, then `UNCHANGED (sealed content not opened)` | Sealed, and this install could not open it. The one case that could be fixed here |
| `ep=0` on an install that gets `ep=1` in the same capture | The server holds a key for this install and left the content out |
| `ep=0` every time | No sealed content for this install at all |
| No `NSE` line, and `PUSH SHAPE` says `mutable-content=0` | iOS never started the extension. The push says nothing about keys |

To learn whether one type arrives both ways, the type has to come from outside the
push. From a second account, cause one event at a time, at least 30 seconds apart,
and write down what it was and when. Do each type three times or more. The
`pim=[…]` and `p=[…]` lists are names only, and are there in case a contentless
push names its event somewhere else.

### Accounts that cannot test this

One account in this project's own hands receives no notification content at all,
on every device it is signed in to, the App Store build included. Only the badge
moves. A jailbroken iPhone SE running Facebook with its own entitlements, this
layer standing down, logged it plainly:

```
[diag] entitlements: ORIGINAL — redirect layer standing down
PUSH SHAPE: alert=none mutable-content=0 content-available=1 badge=0 … (contentless push)
```

Sixteen of the nineteen pushes in that log arrived that way, every one
`nt=badge_update`. That is a property of the account, not of sideloading, and it
makes the account useless as a test subject: it would show no banner on a stock
install too. Note also that a jailbroken log carries no `[NSE]` lines, because
this dylib is not inside the extension there. Absence of those lines is not
absence of the extension.

---

## What was ruled out

Each of these was a live theory, and each is closed with evidence rather than
reasoning.

| Suspect | Why it is not the cause |
|---|---|
| The container redirect, the keychain rebind, the access-group resolution | All three resolve correctly, and identically in both processes. Every Facebook keychain service returns `OSStatus 0` in both. `group mirror: 0 of 817 mirrored key(s) recovered` reads like a failure and is the opposite: the loop is additive and skips every key the extension can already see, so nought out of 817 means it could already read all of them |
| The app being suspended before the fetch finishes | The fetch completes. Every captured push reported `client sync: SUCCEEDED` under a background assertion |
| The client-sync query's cursor and device id | Neither. The rows are dropped by the push-row cast, and the cursor has no format to get wrong |
| `ios_moen_client_sync`, the MobileConfig gate | Read at the top of the observer's selector, and it passed: the networker would not have been built otherwise |
| `bg_fetch_app_layer_silent_push_skipped_not_badge_update` | Belongs to the feed prefetch app layer, `com.facebook.feed.bgfetch_app_layer`, not to the notifications observer |
| `FBNotificationsSQLiteManager` | It opens `FBPushNotifDebugInfo.sqlite`, its one table is `apns_events`, and nothing in the app sends it `-saveObject:toTable:`, confirmed by a selref scan and by radare2 finding no xrefs. The hook stays because it costs nothing, but it cannot fire |
| `com.apple.developer.usernotifications.filtering` | Apple grants it per bundle identifier, so no certificate a third party can obtain carries it, and it would not help if one did: the entitlement exists so an extension can suppress a visible push, [not to launch one for a non-alerting payload](https://developer.apple.com/forums/thread/649172) |
| Extensions stripped at build time | `build.py` passes cyan `-g` (`--remove-encrypted`), never `-e` (`--remove-extensions`), and the decrypted input IPA is `cryptid 0` throughout |
| Notifications being switched off | Read back from the device: `authorization=authorized alert=on lockScreen=on notificationCenter=on badge=on sound=on` |
| Running a push server of our own | APNs routes by `apns-topic`, which is `com.facebook.Facebook`; pushing there needs an APNs key from the team owning that App ID. A signing `.p12` is not an APNs credential, and `NEAppPushProvider` needs an entitlement sideloading profiles do not grant |
| A container-style host app | Those hosts do not support app extensions at all, and allocate keychain access groups randomly per container, so the extension can neither be registered nor share a group with its host |
| Explicit, non-wildcard App IDs | Settled on device on 2026-11-07: the extension launches on a re-signed build and produces real text. An app extension normally needs its own `application-identifier`, which an explicit App ID does not cover, and `zsign` writes the profile's entitlements verbatim into every nested bundle. Registering only the main bundle is accepted as sufficient |
| Needing TrollStore to run a dylib in the extension | A weak load command plus a re-sign is enough, provided the extension is started at all |

The string *"You have a new notification"* is nowhere in the app bundle: a byte
search in ASCII and UTF-16 across every binary, every `.lproj` and
`Localizable.json` finds nothing. It is server-supplied inside an `alert`, which
means a push carrying it is not the contentless push, and both shapes are in play.

---

## What is still rough

None of these stops a notification arriving, and they are being taken one at a
time.

| | What happens | Where |
|---|---|---|
| Two readable banners when the extension succeeds | Where the push carries `ep` + `ki`, Facebook's extension delivers the real title and body, and the tweak then posts the same event from the list. Neither is a placeholder, so nothing takes either down. No key ties them: Facebook delivers under a numeric id of its own, `-notifId` on the row is a different number, and the row's graph id came back empty on device. The route left is the bridge recording its own successful expansions in the shared container for the app to read before it posts | `fbpNotifyClearPlaceholder`, `FBPNotifyBridge.mm` |
| Nothing is posted while the app is in use | Deliberate. A push arriving then is remembered, and the list is asked again when the app is put down, so the banner comes a moment later. What was already seen in the list stays quiet, and anything older than fifteen minutes by then is not announced | `fbpReadListWhenPutDown`, `fbpNotifyPost` |
| The end of a burst can be up to 20 seconds late | The refresh is asked for at most once every 20 seconds, since every ask is a network round trip. A push landing inside that window is covered by one more ask at the end of it, with the process held awake until then. If iOS suspends the process anyway, that ask runs at the next wake. Not measured on a device | `fbpAskAgainAfter` |
| A wake with no list yet is up to 6 seconds late | With no rows or no session in hand, Facebook is given six seconds to load the list itself, which it does on a cold launch. If it has not asked by then the tweak does. Not measured on a device | `fbpLookAgainLater` |
| The placeholder can still stand | When the push brings no row at all the list is asked twice and the placeholder is then left, since it is all there is. The same when iOS does not wake the app, which is what Low Power Mode, Background App Refresh being off, or closing the app from the app switcher do | `fbpNotifySettle` |
| A banner can come without its title, picture or link | A sentence that names nobody has no title, a picture that takes over three seconds is left out rather than holding the banner back, and a tap with no link opens the app. All three were read out of the 591 binary and worked on a sideloaded 591.0.0 on 2026-12-27 | `fbpNotifyName`, `fbpNotifyPicture`, `fbpNotifyLink` |
| None of it is tested on a jailbroken install | The redirect layer stands down there and that device has been off the network for every build since this work started | |
| The registration diff was never run | Hooking `-[FBFBRegisterPushTokenInput setBundleId:]`, `setExtraDataJson:`, `setTypedOsSettings:`, `setTransmitterTypeId:` and `setUrlString:` on a store build and a re-signed build and diffing the input is still the only test that would explain Facebook's own behaviour rather than work around it. It is not what the user's experience waits on | |

### Still unverified

- Whether the `SecItem*` rebind is comfortable inside an extension's memory and
  time budget. **Settings → General → Keychain Compatibility** turns it off, but
  only for the main app: an appex has its own preferences domain, so the read
  there finds nothing and falls back to on.
- Behaviour on a certificate whose profile grants a different set of App Groups.
  The resolver sorts and picks the first that resolves, so both processes
  converge, but only one certificate has been tested.
- Whether the probes print what they are meant to. They have not run on a device
  once.
- The Rust payload parser's use of `aps.mutable-content` disappears into outlined
  helpers, so it is read but not proven to be logging-only.
- Server-side allowlisting is invisible from any binary and always will be.

---

## Build and injection

Built separately from the root tweak, the same way the Safari web extension is:

```bash
make -C FBPNotifyBridge/src FINALPACKAGE=1
# -> FBPNotifyBridge/src/.theos/obj/FBPNotifyBridge.dylib
```

`build.py` copies that to `packages/FBPNotifyBridge.dylib` and injects from
there, so every build product sits in `packages/` together. That directory is
git-ignored, so the compiled dylib is never committed.

It is deliberately not a target of the root `Makefile`. A second target there
would be packaged into the `.deb`, and `cyan` would then inject this dylib into
the main binary as well, installing the `NSFileManager` and `NSUserDefaults`
redirects twice.

After the `cyan` run, `build.py` unpacks the output IPA, copies the dylib into
the appex, adds a weak load command with `cyan`'s own bundled `insert_dylib`,
resolved at runtime from the `cyan` entry point since it is not on `PATH`, at
`@executable_path/FBPNotifyBridge.dylib`, re-fakesigns the appex binary with
`ldid` preserving its original entitlements, which TrollStore depends on, and
repacks. Every failure in that step is a warning: the IPA is left as `cyan`
produced it rather than failing the build. Skip the step with
`NSE_BRIDGE=0 python3 build.py`. The signer, `python3 build.py --install`,
additionally passes `-l … -w -P` to `zsign`, so a local device test exercises the
extension-injection path too.
