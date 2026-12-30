# FBPNotifyBridge — the notification-service session bridge

**Status: notifications arrive with their text, in every application state,
including with the app closed.** Facebook's own pipeline still sends a bare
badge or a generic banner for a like or a comment, and nothing a client does
changes that; the sentence the user reads is posted by the tweak instead, out of
text Facebook has already fetched. Confirmed on device in the 04:24 capture of
2026-12-12.

What is left is a handful of rough edges rather than a wall, listed under
[What is still rough](#what-is-still-rough). They are being taken one at a
time.

| | On a re-signed (sideloaded) build |
|---|---|
| Messenger messages and calls | **Detailed.** The extension launches, this bridge gives it the session, and the text appears: `NSE RAN … body 'You missed a call from Zhai.'` |
| Likes, comments, replies, tags, mentions, friend requests | **Detailed in every application state, from one of two places.** Where the push carries the content encrypted (`ep` + `ki` keys) Facebook's own extension decrypts it and delivers the real title and body itself — measured on 2026-12-27, 0.48 s, `CONTENT REPLACED`. Where it carries only routing (`is` + `p`), nothing can be expanded and the sentence the user reads comes from `FBPLocalNotify.xm` instead, out of text Facebook has already fetched. See [Two content shapes, not one](#two-content-shapes-not-one). |
| An original-entitlements install (TrollStore, or the `.deb` on a jailbroken App Store Facebook) | **Untouched.** The redirects stand down where Facebook's own entitlements are intact. |

> [!IMPORTANT]
> **It comes down to your signing certificate.** If your certificate grants at
> least one App Group, this bridge has somewhere to work and Messenger
> notifications arrive with their text. If it grants none, the bridge is inert.
> See [Your signing certificate has to cooperate](#your-signing-certificate-has-to-cooperate).

---

## Why Facebook's own delivery is still generic

This was the question the whole file existed to answer, and the answer is why
the tweak posts the banner itself. Everything below it is the evidence; none of
it has stopped being true, and all of it is worth reading before proposing that
Facebook's own pipeline be made to carry the text.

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
before any of our code exists:

```
Saving notification … NO [ hasAlertContent: NO, shouldPresentAlert: YES ]
Error saving notification … "Repository could not save notification.
                             No content that needs to alert."
NOT delivering user visible push notification
```

### The third shape is the one that matters, and it does start the extension

This file previously said the second shape was all a like or a comment ever
got, and therefore that no extension is ever started. **That is wrong**, and a
device log from a second installation settled it. Our own diagnostic, which
reads the payload as it arrives:

```
PUSH SHAPE: alert=dict(title=0 body=1 loc-key=0) mutable-content=1
            content-available=1 badge=1 sound=default category=default
            → NSE WILL RUN
```

and it did run, with this dylib inside it:

```
[NSE] notify bridge loaded into com.facebook.Facebook.NotificationServiceExtension
      (container=1, suite=1)
[NSE] NSE RAN for request 832A7D1D… — incoming title '' body 'You have a new notification.'
[NSE] NSE RESULT for 832A7D1D… after 0.04s: UNCHANGED (expansion failed)
```

So the wall is not where this file said it was. The extension starts, our code
is inside it, and **Facebook's own `FBNotificationService` runs and returns the
body unchanged**. The `expansion failed` wording is this file's own: we call
Facebook's implementation through and compare the body before and after.

Nought point nought four seconds is the other half of the finding. Nothing was
fetched in that time. Facebook's extension decided locally that there was
nothing to expand, which fits what the payload carries: `pim` holds routing
metadata and no ciphertext.

### The generic banner is a duplicate, and it comes down

The third shape carries a visible alert *and* calls itself a badge update:

```
"pim": { "nt": "badge_update", … },
"aps": { "alert": { "body": "You have a new notification." }, … },
"is" : true
```

So Facebook shows a banner for an event whose own payload says it has no
content — and a moment later the tweak shows the same event with its text. Two
banners for one notification, which is what users were reporting.

`fbpNotifyClearPlaceholder` takes the first one down, from the completion of
our own delivery, so the placeholder only ever goes when something readable has
replaced it. It removes a delivered notification only when it has **no title**
and its `pim.nt` is **`badge_update`** — a push that declares itself
contentless. No text is matched, so no translation of the placeholder is
needed, and a Messenger push, which carries a title and a different `nt`, can
never be mistaken for one.

A delivery of ours does not follow every placeholder, though: its banner may
have gone out first, off the refresh an earlier push asked for; it may have been
read on another device; or its row may not be in the list yet. `fbpNotifySettle`
looks two seconds after each load. If a placeholder is still standing the list is
asked once more, for a late row, and after that a placeholder comes down only if
it arrived within fifteen seconds of an event already announced or read.

There is no earlier place to do this. Suppressing a push before it is shown
needs `com.apple.developer.usernotifications.filtering`, which no certificate
available to this project grants, and
`-userNotificationCenter:willPresentNotification:` is only consulted while the
app is in the foreground. These arrive in the background.

### Two content shapes, not one

Measured on 2026-12-27, with the extension running and this bridge inside it.
The same account receives both of these, and they behave nothing alike:

```
NSE RAN for request 10177134090980790 — incoming body 'You have a new notification.'
NSE payload keys: aps,ep,ki,pim,pnid
NSE RESULT after 0.48s: CONTENT REPLACED
  — title 'Official International Queen Fan Club'
    body  'You were mentioned in this comment: "…"'

NSE RAN for request 5FB68D99-3A3C-4B4E-88DC-2E17E6E8CE61 — incoming body 'You have a new notification.'
NSE payload keys: aps,is,p,pim,pnid
NSE RESULT after 0.02s: UNCHANGED (expansion failed)
```

`ep` is the content, encrypted, and `ki` the key it was encrypted under. That
one Facebook's own `FBNotificationService` opens locally, and it opens it on a
re-signed build, because this bridge has already given the extension the
keychain and the App Group it needs. Nothing else is required and nothing is
fetched: 0.48 s is decryption, not a round trip.

The `is` + `p` shape carries no content at all. Nought point nought two seconds
is Facebook's extension looking and finding nothing to open. **This is the
notification that stays generic**, and it is the one the tweak's own posting
exists for. Both arrive for the same event when the event has content; only the
second arrives when it does not.

So the earlier conclusion in this file — that Facebook's delivery is generic
because the extension never gets a session — is wrong twice over. The extension
gets its session, and for one of the two shapes that is enough.

### What the binaries say about the sealed shape

Read on 2026-12-31, out of the extension's own binary and `FBSharedFramework`
591.0.0. It confirms the mechanism behind the capture above and closes the
question the probes were built to ask.

The extension opens the sealed shape itself, with Apple's CryptoKit: it calls
`HPKE.Recipient.init(privateKey:ciphersuite:info:encapsulatedKey:)` and
`HPKE.Recipient.open(_:)` in process, over
DHKEM(Curve25519)/HKDF-SHA256/AES-GCM-256. Its payload model names the two
fields `encryptedPayload` and `keyId`; on the wire they arrive as `ep` and `ki`,
which is what the capture shows. The private half is a Curve25519 key in a
generic-password store the app writes and the extension reads, chosen by key id.
The public half is registered with four fields and no more: `hpke_pubkey`,
`key_id`, `algorithm`, `request_id`.

**App Attest is not in that path.** It is a separate module with its own
keychain access group, its own network client and its own enrollment mutation,
and the "latest key id" the app caches belongs to DeviceCheck, a different id
from the push key's. Nothing in the registration input carries an attestation,
an assertion or a receipt.

So the explanation that a re-signed build lacks a key is **dead**. It does not
lack one: the capture above opened a sealed push in 0.48 s with nothing fetched.
What is left to establish is narrower, and only a capture can do it — whether
one event can arrive in both shapes, or whether the server picks a shape per
event type and the contentless ones never had content to send.

Two caveats, stated plainly. The decryption and registration were read
statically, by a delegated pass, and spot-checked here; the keychain service,
account and access-group literals were **not** recovered, because the query
dictionaries are built through outlined Swift helpers. And no part of it was
re-checked on a device today.

### Why the client-sync answer is empty, settled

`+[FBNotificationsPageConnectionExtraData fieldsMetadataWithOutLength:]`
(`FBSharedFramework` `0x00931010`) writes `0x16` into its out length and returns
a table at `0x814fd08`: twenty-two fields, one of which is
`lastPnidDirectlyAdded`, referenced from `0x814fdb8` inside that table. So the
page query **can** name a pnid, through `-setPropertyValue:forKey:` on
`FBGraphQLInput`, and the earlier note here that splicing a pnid in changes
nothing was wrong about the reason.

It would still not fill the answer. The rows this account has are
`FBMemNotifPageNotificationRow` and `FBMemNotifPageNativeTemplateRow`; the only
push row class in either binary is `FBMemXFBNotifPagePushRow`, and
`-asFBNotifPagePushRow` answers nil for the two it has. The rows are dropped
before the completion this project wraps is reached, which is why every answer
has been `0 push(es)` while the fetch reports success.

The cursor is **not** Unix seconds. `+getStoredPageCursor` (`0x100b3a600`) and
`+updateStoredPageCursor:` (`0x100b3a408`) both key off one pointer and pass the
value through untouched, and nothing was found that gives it a format. The code
that moved it past now is removed; it rested on that reading and changed nothing
when it ran.

### Reading a capture of the two shapes

`pim.nt` cannot sort them. Every contentless push captured so far calls itself
`badge_update`, whatever the event was, so a mention that arrives both ways is
listed under two names and each name still looks as if it only ever arrives one
way. If sealed pushes turn out to use `badge_update` as well, that one name shows
both every time. Either way the answer is the same whatever the cause is.

What does tell them apart is what became of each push. `NSE push kind` and
`NSE RESULT` carry the same request id:

| In the log | What it means |
|---|---|
| `ep=1`, then `CONTENT REPLACED` | Sealed, and opened. Nothing to fix. |
| `ep=1`, then `UNCHANGED (sealed content not opened)` | Sealed, and this install could not open it. **This is the one that can be fixed here.** |
| `ep=0` on an install that gets `ep=1` in the same capture | The server holds a key for this install and left the content out, so a missing key is not the reason. |
| `ep=0` every time | No sealed content for this install at all. Its key registration is the next thing to look at. |
| No `NSE` line, and `PUSH SHAPE` says `mutable-content=0` | iOS never started the extension. The push says nothing about keys. |

To learn whether one type arrives both ways, the type has to come from outside
the push. From a second account, cause one event at a time, at least 30 seconds
apart, and write down what it was and when. Do each type three times or more. The
`pim=[…]` and `p=[…]` lists are names only, and are there in case a contentless
push names its event somewhere else.

`UNCHANGED (expansion failed)` in the older captures above is the same line from
before the two cases were told apart.

### Why a refresh of ours brought back the same rows

The tweak's answer to an `is` + `p` push is to ask the notifications list to
refresh and then read the text off the new row. In the 12:27 capture that ask
ran three times and each time the list came back with the same seven rows, the
newest of them hours old, so nothing was posted and the generic banner stood.

That capture was taken on the v1.1.5 build, which is before the burst-tail fix
but already carries the cache flag described below unchanged — and no ask in it
was ever held off, so every push did get its own refresh. Holding off the end of
a burst is therefore not what left those three banners generic.

The reason is the cache flag, and it was ours. `-[FBNotificationsDataObservable
refreshWithReason:loadSize:shouldClearCache:]` dispatches a block, at
`0x1af1f38` in `FBSharedFramework`:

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
then called either way, with the same reason and load size. The tweak replayed
Facebook's own reason — 1 or 4, never 6 to 8 — and passed `NO`, which is the one
combination that lets the answer come back out of the rows already held.
Nothing is deleted on the clear path: the tokens are what send the next query
to the network. The ask now passes `YES`.

### What is not the problem

Every part this project controls was measured on that same run and is healthy:

```
app : access group at launch 7PDQ3UCV44.*
NSE : access group at launch 7PDQ3UCV44.*          ← the same
both resolved the same App Group container
[NSE] SecItem rebinds installed (result 0), rebind enabled
[NSE] group mirror: 0 of 817 mirrored key(s) recovered
```

That last line reads like a failure and is the opposite. The recovery loop is
additive and skips every key the extension can already see for itself:

```objc
// Additive: whatever the extension can already see wins.
if ([defaults objectForKey:key] != nil) continue;
```

Nought recovered out of 817 means the extension could already read all 817 of
them. The redirect layer, the keychain rebinds and the shared container all
work. Session sharing is not what is missing.

### So the only remaining hope was to fetch the text once awake. That is closed too

Three things were measured on 2026-12-11, each of which had been a live theory.

**1. The background list is empty, and asking it to load returns nothing.**

> [!NOTE]
> **Half of this was overturned on 2026-12-12.** A background load is *not*
> empty by nature: on a process the push had just launched, Facebook's own
> refresh answered with eleven rows while the app was in `state=BACKGROUND`,
> one of them postable, and the tweak posted it. What stands is the narrower
> claim — a load the *tweak* asked for, with arguments of its own, came back
> with no nodes. That is why `fbpAskNotificationListToRefresh` now repeats the
> arguments Facebook's own call used rather than inventing any. The rest of
> this section is the original measurement, kept because the cost it records is
> real.

```
push to app delegate: keys=aps,p,pim,pnid nt=badge_update badge-update=1
list load: count=0 result=0 isLoading=0 state=BACKGROUND
list: list/network · 0 row(s), 0 worth showing
      (unreadable 0, older than the window 0, already read 0, no text 0)
```

`isLoading=0` rules out our own doing: the only way the tweak could blank the
response is a cleared cache or a retry reason, and it passes neither. The
breakdown being all zeroes rules out rows we failed to read — there were none to
read. The response genuinely carried no nodes.

**2. Facebook's own background route does not fetch notifications either.**
`FBNotificationsBackgroundRequestObserver` was the last named candidate. Read in
`FBSharedFramework`:

- its executor's only live branch prefetches **Story media**, nothing else;
- the class that would have refreshed the notifications list,
  `FBNotificationsBackgroundNotificationListRefresher`, **is not in the bundle at
  all** — only the protocol name and an orphan type encoding survive, so the
  delegate callback that does exist can never fire;
- `-foregroundAfterBackgroundFetch`, whose name promised everything, sets one
  counter to zero: it resets the per-foreground fetch budget.

`-[FBNotificationsSyncManager applicationDidEnterBackground]`, the other suspect,
is innocent. Its entire body is
`[[loader notificationsDataObservable] setUseLightQuery:NO]`, and that flag is
read only on a retry, which a tweak-initiated refresh never is. The load path
consults application state **nowhere**: every call site of `applicationState`,
`sharedApplication`, `backgroundTimeRemaining` and `isAppInBackground` in the
framework was checked against the sixteen functions between
`-refreshWithReason:loadSize:shouldClearCache:` and the did-load callback. None
is on it.

**3. Nothing this build tells Facebook could make it send `mutable-content`.**

The push-token registration schema was decoded field by field from the shipped
field-metadata table of `FBFBRegisterPushTokenInput` (26 GraphQL fields) and from
the exported `_FBPushRegistrationGraphAPIRequest` struct (18 more):

```
token, device_id, request_id, bundle_id, locale, url, transmitter_type_id,
ios_identifier_for_vendor, family_device_id, additional_profile_id,
client_reported_user_ids_list, encryption, hpke_params,
typed_os_settings{authorizationStatus}, extra_data_json{iphone_setting_mask}
```

**Not one field describes an extension**, its identifier, its presence, or any
rich-notification capability. `extra_data_json` carries exactly one key, and
every bit of `iphone_setting_mask` is a `UNNotificationSettings` property —
sound, badge, alert, lock screen, time-sensitive. None of them is about an
extension. The setters for the fields that go unsent **do not exist in
`__objc_methname` at all**, so nothing in the image could call them.

The app never looks at itself either: no `builtInPlugInsURL`, no `PlugIns`
string, no `NSExtensionPointIdentifier` lookup, and nothing reads entitlements or
provisioning data on the push path. `aps-environment` appears in no binary — the
production-versus-sandbox gateway comes from an internal transmitter-type enum,
which a re-signed build reports correctly.

And the extension registers nothing of its own:

```
FBRegisterPushTokenMutation / fbRegisterPushToken / me/push_tokens
  in FBSharedFramework           4
  in NotificationServiceExtension 0
```

So a re-signed build's registration is byte-for-byte a store build's: same bundle
id, same authorization status, same settings mask, same gateway.

### What `pt_mc` turned out to be

The payload's `"p": {"pt_mc": "1"}` looked like a lever — Facebook's own metadata
saying "mutable content" while `aps` carried no such key. It is not one.

`pt_mc` is a member of the exported `FBPushKeys` struct. The main app reads 138
of that struct's members and **`pt_mc` is not among them**, nor are `pne_cif`,
`pne_cfa`, `pne_gcl`, `pt_flpnid`, `kce`, `nsepw` or `nse`. The service extension
carries its own copies of exactly those strings. The whole cluster is a
**server-to-extension** hint, read by the one process iOS refuses to start.

`mutable-content` itself is only ever **read**, never written — five sites across
two binaries, driving extension prewarm, background-launch and foreground
presentation, plus a `mutable_content_flag` field in the `push_notif_arrived`
analytics event. There is no write anywhere, not even on a local notification
path.

### The conclusion, stated plainly

**What a push carries is decided by Facebook's servers, and nothing this build
sends can influence it.** That still holds, but the sentence this file used to
end on, that the extension cannot be started, does not: it starts, it carries
our dylib, and it still hands back the generic body. What the client controls
has been walked to its end: session sharing works, the extension-side fetch is
not implemented in the app, the list cannot be made to fetch, and the
registration carries no capability to misreport.

A second, independent reverse of a different re-signed build of the same app —
one that handles notifications well — reached the same wall: it improves only the
pushes that already arrive with `mutable-content`, and changes nothing about
registration. Two unrelated efforts stopping at the same place is worth more than
either one alone.

One useful thing came out of that comparison: **running a dylib inside the
service extension does not require TrollStore.** A weak load command plus a
re-sign is enough, provided the extension is started at all. That settles a worry
this file carried since issue #12.

---

## Who you can test this on, and who you cannot

One account in this project's own hands receives **no notification content at
all**, on every device it is signed in to, the App Store build included. Only
the badge moves. A jailbroken iPhone SE running Facebook with its own
entitlements, this redirect layer standing down, logged it plainly:

```
[diag] entitlements: ORIGINAL — redirect layer standing down
PUSH SHAPE: alert=none mutable-content=0 content-available=1 badge=0 … (contentless push)
```

Sixteen of the nineteen pushes in that log arrived that way, every one of them
`nt=badge_update`. That is a property of the account, not of sideloading, and it
makes that account **useless as a test subject**: it would show "no banner" on a
stock install too, and reading that as proof about re-signing would be wrong.

Everyone else sees the shape this file is actually about: a sideloaded build
gives *"You have a new notification"*, and the App Store build on the same
account gives the real text. **That difference is real, it is local, and it is
what there is left to explain.**

Note also that the jailbroken log carries no `[NSE]` lines at all, only
`process=com.facebook.Facebook`: on a jailbroken install this dylib is not
inside the extension, so that log says nothing about what the extension did
there. Absence of those lines is not absence of the extension.

## The one test left, and it is not a code change

The comparison to run is **App Store build against sideloaded build, on an
account that receives notifications normally**. Hook
`-[FBFBRegisterPushTokenInput setBundleId:]`, `setExtraDataJson:`,
`setTypedOsSettings:`, `setTransmitterTypeId:` and `setUrlString:` on each and
diff the mutation input. What the sideloaded build tells Facebook about itself
at registration is the only thing on the client that differs and that the server
could be keying on.

The log that corrected this file narrows what that test has to explain. It is
no longer "why does the extension never run" but "why does Facebook's own
extension return in 0.04s with nothing to say", on an install where everything
this project provides is demonstrably in place. A jailbroken device that
expands the same notification would make that difference local and findable; one
that does not would show it is the server's decision for this account, and the
right move is still to stop.

That sentence read "until that is answered, nothing else here is worth
building", and it was wrong. Two things were built afterwards and both work:
the tweak posts the banner itself, and it is presented rather than swallowed.
The registration diff is still the test that would explain Facebook's own
behaviour — it is no longer what the user's experience waits on.

---

## What does work, and is worth keeping

### Messenger messages and calls

The push carries real alert text and `mutable-content: 1`, so iOS launches the
extension. The extension then reads its content out of the Msys store in
`group.com.facebook.msysstorage`, which this bridge's container redirect
supplies, and its session out of the keychain, which the rebinds supply. That is
the whole job of this dylib and it does it.

### Reading a notification's text, once the app is in front

Proven end to end on 2026-12-11, after three real notifications arrived:

```
list: list/network · 4 row(s), 3 worth showing
      (unreadable 1, older than the window 0, already read 0, no text 0)
list/network: app active (state=0), skipping id=…   × 3
```

All three were found, their sentences read, their unread state understood, their
identifiers deduped, and all three correctly held back because the app was in
front. The one unreadable row is the "Today" caption, which carries no
notification.

So nothing downstream is missing. `src/Features/Notifications/FBPLocalNotify.xm`
can read and post, and on 2026-12-12 it did both in the background: a push
launched the process, Facebook's own refresh filled the list, and the banner
went out at `state=2` with the app closed and the sentence intact.

A push that wakes a process which was already alive brings no refresh of
Facebook's own with it, so the rows in hand are the old ones and nothing could
be posted until the app was next opened — which is what the device showed on 11
December: one notification on the first push, silence for a long stretch in the
background, then the rest arriving together the moment the app came to the
front. `fbpAskNotificationListToRefresh` in
[`FBPNotifClientSync.xm`](../src/Features/Notifications/FBPNotifClientSync.xm)
closes that, and the 04:24 capture of 12 December confirms it on device:

```
list read: 15 row(s) in hand when the push arrived
list refresh: asking with reason=13 loadSize=16 (recorded this launch)
list load: count=16 result=0 isLoading=0 state=BACKGROUND
list/network: posting id=1797024702951754 state=2 title=0 body=43
list/network: delivered id=1797024702951754
```

Fifteen rows became sixteen, and the banner went out at `state=2` with the app
closed. Three asks were made in that capture: two brought a row that was not
there before and posted it, and the third found nothing new, correctly. A
second shape of arguments, `reason=1 loadSize=0`, worked the same way, so the
call does not depend on one recorded value.

The cost the earlier attempt had did not return. No load in that capture came
back empty, and the list was never left shorter than it was found.

### Posting a notification ourselves

Confirmed on device with the app closed and the phone locked. The diagnostic
build's **Send Test Notification** row on the notifications page posts one
through the app's own centre and reports the signed `aps-environment` and whether
iOS has registered this install for push. On the test device both read
`production` and `yes`.

### Why a posted banner still did not appear, and what fixed it

A notification posted while the app is in the foreground is not drawn by iOS.
The app's own `UNUserNotificationCenterDelegate` is asked what to present, and
**inactive counts as the foreground** — the app used a moment ago, or Control
Center pulled down over it.

Facebook's delegate is `FBUNUserNotificationCenterDelegate`, and its answer was
read out of the 588 main binary at `0x100369f7c`:

```c
puVar11 = XPluginsGetDataForSocket(0x1ec31898);
if (*puVar11 == NULL) {
    (**(arg3 + 0x10))(arg3, 1);        // completionHandler(1)
} else {
    (*pcVar10)(arg2, uVar3, arg3);     // a Facebook plugin decides
}
```

`arg3` is the completion-handler block and `+0x10` is a block's `invoke`
pointer, so the fallback branch is literally `completionHandler(1)`.
`UNNotificationPresentationOptions` `1` is `Badge` on its own: no banner, no
sound, and not even a row in Notification Center. The other branch hands the
notification to a Facebook plugin that reads the payload keys `pim` and `pnid`,
which a notification of ours does not carry.

That is why the device log of 2026-12-12 reads

```
list/network: posting id=1797011531054935 state=1 title=0 body=41
addNotificationRequest id=fbplus.1797011531054935 … body=James Ballard mentioned you in a comment.
addNotificationRequest fbplus.1797011531054935 -> accepted
list/network: delivered id=1797011531054935
```

and nothing appeared on the phone. `state=1` is `UIApplicationStateInactive`,
so the decision went to Facebook's delegate, which silenced it. `accepted` only
means the request was taken; it is not a promise to present. **Every banner this
route ever posted was lost this way.**

The fix is `%group FBPLocalNotifyPresent` in
[`src/Features/Notifications/FBPLocalNotify.xm`](../src/Features/Notifications/FBPLocalNotify.xm):
the delegate's `willPresent` is hooked, a request whose identifier carries our
own `fbplus.` prefix is answered with `Banner | List | Sound`, and everything
else goes to `%orig` untouched.

---

## What was ruled out, and why

Each of these was a live theory. Each is closed with evidence rather than
reasoning. Worth reading before proposing any of them again.

| Suspect | Why it is not the cause |
|---|---|
| **The signing certificate** | The certificate used for the captures grants five App Groups (`from 5 candidates`, `resolved access group Y8BF277F4X.*`). The App-Group requirement is **met and still insufficient**. |
| **The container redirect, the keychain rebind, the access-group resolution** | All three resolve correctly, and *identically* in both processes. Every Facebook keychain service returns `OSStatus 0` in both. |
| **The app being suspended before the fetch finishes** | The fetch completes. Every captured push reported `client sync: SUCCEEDED` under a background assertion, and the response was empty. |
| **The client-sync query's cursor** | The cursor was rewritten past *now* and nothing changed. The response's edges fail the cast to a push row — the rows this account has are `FBMemNotifPageNotificationRow` and `FBMemNotifPageNativeTemplateRow`, neither of which is one. |
| **`ios_moen_client_sync`, the MobileConfig gate** | It is read at the top of the observer's selector and it **passed** — the networker would not have been built otherwise. The observer firing zero times has another cause. |
| **`bg_fetch_app_layer_silent_push_skipped_not_badge_update`** | Belongs to the **feed** prefetch app layer (`com.facebook.feed.bgfetch_app_layer`), not to the notifications observer. The reasoning that rested on it is void. |
| **`FBNotificationsSQLiteManager`** | A dead end. It opens `FBPushNotifDebugInfo.sqlite`, its one table is `apns_events`, and nothing in the app sends it `-saveObject:toTable:` — confirmed by a selref scan and by radare2 finding no xrefs at all. The hook stays because it costs nothing, but it cannot fire. |
| **`com.apple.developer.usernotifications.filtering`** | Closed, and no longer looked for anywhere in this project. Apple grants it per bundle identifier, so no certificate a third party can obtain carries it, and it would not help if one did: the entitlement exists so an extension can **suppress a visible** push — ["only required to make the notification silent"](https://developer.apple.com/forums/thread/649172) — and does not cause a non-alerting push to launch one. The bridge compensates for its absence unconditionally now, and the diagnostics page no longer reports a row nobody can ever pass. |
| **Extensions stripped at build time** | `build.py` passes cyan `-g` (`--remove-encrypted`), never `-e` (`--remove-extensions`), and the decrypted input IPA is `cryptid 0` throughout. The shipped IPA carries the appex with this dylib weak-linked. |
| **Notifications being switched off** | Read back from the device: `authorization=authorized alert=on lockScreen=on notificationCenter=on badge=on sound=on`. |
| **Running a push server of our own** | APNs routes by `apns-topic`, which is `com.facebook.Facebook`; pushing there needs an APNs key from the team owning that App ID. A signing `.p12` is not an APNs credential, and `NEAppPushProvider` needs an `app-push-provider` entitlement sideloading profiles do not grant. |
| **LiveContainer as a host** | It does not support app extensions at all, and allocates keychain access groups randomly per container, so the extension can neither be registered nor share a group with its host. |
| **Explicit (non-wildcard) App IDs** | Settled on device: the extension launches on a re-signed build and produces real text. See [Explicit App IDs](#explicit-app-ids-and-whether-the-extension-launches--settled). |

One finding worth keeping in view: the string *"You have a new notification"* is
**nowhere in the app bundle** — a byte search in ASCII and UTF-16 across every
binary, every `.lproj` and `Localizable.json` finds nothing. It is therefore
server-supplied inside an `alert`, which means a push carrying it is *not* the
contentless push analysed above. Both shapes are in play.

---

## What this dylib is

`FBPNotifyBridge.dylib` — a second, deliberately tiny dylib that `build.py`
injects into `NotificationServiceExtension.appex`, so the extension applies the
*same* redirects the main app already does.

Facebook's extension resolves the logged-in session from two places a re-signed
build cannot reach:

| What Facebook uses | Why a re-signed build loses it |
|---|---|
| App Groups `group.com.facebook.Facebook`, `group.com.facebook.family`, `group.com.facebook.msysstorage` | Apple will not authorize another team's group id. A third-party certificate can never claim `group.com.facebook.*`. |
| Keychain group `T84QZS65DQ.platformFamily` (the extension's own `Info.plist` names it as `FBKeychainAccessGroup`) | Same — it is Meta's team prefix. |

The main app already works around both (`src/PluginsInject/`). The extension
never saw any of that, because `FacebookPlus.dylib` is injected into the main
binary only. This dylib carries the same code into the appex.

It contains only:

- `FBPNotifyBridge.mm` — swizzles
  `-[NSFileManager containerURLForSecurityApplicationGroupIdentifier:]` and
  `-[NSUserDefaults _initWithSuiteName:container:]`;
- `src/PluginsInject/Paths.mm` — resolves the signer's real App-Group container
  from the live entitlements (shared with the main tweak);
- `src/PluginsInject/PluginsInject.mm`, `SecRebinds.xm`, `fishhook/fishhook.c` —
  the keychain access-group probe and the `SecItem*` rebinds (shared);
- `src/PluginsInject/GroupDefaultsMirror.xm` — the app's group defaults carried
  to the extension (shared), and the only file here with a logos `%hook`;
- `src/Core/FBPTrace.m` — the shared log, in every build (shared).

It links **Foundation, Security and MobileCoreServices**, no UIKit and none of
the settings, toast, font or feature code. About **130 KB**.

> [!IMPORTANT]
> It also links **CydiaSubstrate**, because `GroupDefaultsMirror.xm` carries a
> `%hook`. theos writes that dependency as the ABSOLUTE path
> `/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate`, which no
> sideloaded device has, and an `LC_RPATH` cannot rescue an absolute path.
> Left that way, dyld kills the whole extension at launch —
> `termination.namespace "DYLD"`, `indicator "Library missing"` — before a line
> of this dylib runs, and `--weak` on the appex's load command does not help,
> since weak covers a missing dylib and not a missing dependency OF that dylib.
> `cyan` already rewrites the path to `@rpath` for the tweaks **it** injects,
> which is why the main binary is fine; a dylib added afterwards with
> `insert_dylib` never passes through it. `build.py` now does the same rewrite
> itself (`ExtensionBridge._point_substrate_at_the_bundle`) and warns if any
> absolute `/Library/` dependency survives. Check it on the copy **inside the
> appex in the built IPA**, not on `packages/FBPNotifyBridge.dylib`, which is
> the pre-injection copy:
>
> ```bash
> otool -L .../PlugIns/NotificationServiceExtension.appex/FBPNotifyBridge.dylib
> # @rpath/CydiaSubstrate.framework/CydiaSubstrate     <- right
> # /Library/Frameworks/CydiaSubstrate.framework/...   <- the extension will not launch
> ```

### Why it is not just the whole tweak

`FacebookPlus.dylib`'s `%ctor` has no bundle-id gate — it registers preferences
and installs every feature hook unconditionally, and it links UIKit. An extension
runs under a hard **~24 MB** memory limit and a short execution window. Getting
killed there makes notifications *worse*, not better: iOS falls back to the stub
payload. Hence a separate, slim dylib.

### Why the mapping has to be identical in both processes

Both processes build their redirected containers as
`<signer's App-Group container>/<requested group id>`. That is a single shared
directory *only* if both pick the same App-Group container, so `Paths.mm` filters
out Meta-owned ids, sorts the remainder with a locale-independent comparison, and
takes the first that actually resolves — rather than trusting `firstObject` and
whatever order the entitlement array arrives in. The path construction in
`FBPNotifyBridge.mm` is a line-for-line match of
`src/PluginsInject/SideloadFix.xm`, including the `group` prefix check and the
`Documents/<group id>` fallback. **Change one, change the other.**

### Why the keychain rebinds are included

The container redirect alone cannot surface a session: Facebook's extension asks
the keychain for access group `T84QZS65DQ.platformFamily`, which a re-signed
extension can never be granted, so the request fails before any container is
consulted. Rewriting that group is what makes it succeed.

This was the half that was broken for weeks. The rebind used to force
`kSecAttrAccessGroup` on *every* `SecItem*` call; it was narrowed to stop
breaking system and auth frameworks, and the narrowing passed
`kSecUseDataProtectionKeychain` queries through untouched — which in this binary
is precisely Meta's own Swift keychain stores asking for
`T84QZS65DQ.platformFamily`. The extension got a null token, so Facebook
notifications stayed generic while Messenger messages kept working.

The evidence, from the 586.0.0 extension binary: `kSecAttrAccessControl` is not
imported at all, so half that rule was dead code; `kSecUseDataProtectionKeychain`
has exactly two load sites, both Swift global-accessor thunks, and at each of
their four call sites the `kSecAttrAccessGroup` thunk is called four instructions
earlier — both keys go into the same dictionary. That region is
`MetaPushEncryptionKeyStore` / `MetaHPKEManager` and the push-notif token store
behind client sync.

Fixed 2026-11-08: `SecRebinds.xm` decides per query with three outcomes (`leave`,
`pin`, `strip`) under one rule — *never leave a query asking for an access group
this process cannot possibly hold, and never move a query that already asks for
one it can.* `com.apple.*` groups stay untouched.

**Known concern that remains:** fishhook rebinds the symbol process-wide, so
these shims see every framework's keychain traffic, and in an extension a crash
costs a notification. `com.apple.*` groups are left alone for that reason. If the
extension starts dying, this is the first thing to suspect.

### An original-entitlements install needs none of this

A TrollStore install, and the `.deb` injected into an App Store Facebook on a
jailbroken device, keep Facebook's real App Groups, its keychain group *and* the
filtering entitlement, so the whole pipeline works natively.

Until 2026-11-21 this layer ran there anyway and destroyed it:
`getAppGroupPathIfExists` deliberately skips Meta-owned group ids when choosing
somewhere to redirect *into*, so on those installs it found no candidate, returned
nil, and the container hook fell through to its `Documents/<group id>` fallback —
the app wrote its session and its Msys store into its own Documents while the
extension, carrying no tweak at all on a jailbroken install, read the real
container. Reported from a device: notifications broke on a jailbroken App Store
Facebook purely by installing the `.deb`.

The redirects now ask a separate question first — *does this process actually hold
the entitlement it is asking about?* — rather than inferring it from whether a
redirect target exists. `fbpProcessHoldsAppGroup`, `fbpProcessHoldsKeychainGroup`
and `fbpProcessHasOriginalEntitlements` in `Paths.mm` read the live entitlements
through `LSBundleProxy`; a group the signature holds is handed to the original
implementation untouched, and Facebook's own app group standing in the list
stands the whole layer down. Keychain wildcards are expanded, so `T84QZS65DQ.*`
covers `T84QZS65DQ.platformFamily`.

---

## Your signing certificate has to cooperate

The bridge is **inert** unless the certificate you sign with has at least one
**registered App Group**, because there is then no signer-owned container to
redirect into. (The extension's own `Documents/` is not a usable fallback: an app
extension gets its own data container, separate from the host app's.)

| Profile | App Groups | Bridge works? |
|---|---|---|
| Paid certificate, several registered groups | `group.<yourTeam>.…` × 5 | **Yes.** There is a container to redirect into. |
| Paid certificate, none registered | `com.apple.security.application-groups` is an empty array | **No.** The bridge loads and does nothing. |

The user-facing way to check is
[**Check App Groups Support**](https://github.com/SHAJON-404/Facebook-Plus/wiki/Check-App-Groups-Support)
in the wiki. To read the profile directly instead:

```bash
security cms -D -i YourCertificate.mobileprovision > profile.plist
/usr/libexec/PlistBuddy -c "Print :Entitlements:com.apple.security.application-groups" profile.plist
```

One or more `group.…` identifiers means the bridge has somewhere to work. An
empty array means it does not, and no change to this tweak can alter that — the
group has to be registered on the Apple Developer account the certificate belongs
to.

The tweak reports all of this itself: **Settings → Notifications** runs seven
checks against the running process and its signature, explains each on its own
page, and exports the lot as JSON.

### Optional: Feather's "Merge Entitlements"

Keychain groups, unlike App Groups, *can* legitimately be re-issued under another
team: a provisioning profile grants `<yourTeam>.*` as a wildcard, so
`T84QZS65DQ.platformFamily` can be rewritten to `<yourTeam>.platformFamily`.
Feather's **Merge Entitlements** option performs that rewrite.

**It is not required.** Messenger notifications have been confirmed detailed
without it, on a certificate that carries App Groups. Two practical notes:

- The option is **not in any released build** of Feather as of v2.9.0. It exists
  only on the project's `main` branch, under **Settings → Features → Signing
  Options**.
- Where it does appear, it is disabled while a custom entitlements file is
  loaded.

"Inject into app extensions" is **not** needed either: the released IPA already
carries the bridge inside the appex.

---

## Explicit App IDs and whether the extension launches — settled

Both certificates tested use an **explicit** App ID rather than a wildcard. An
app extension normally needs its own `application-identifier`
(`<team>.<host bundle id>.NotificationServiceExtension`), which an explicit App ID
does not cover — and `zsign` cannot help: it writes the provisioning profile's
`Entitlements` dictionary verbatim into every binary, nested `.appex` bundles
included, so the extension inherits the main bundle's identifier and there is no
way to give it a profile of its own.

That looked fatal while it was theory. It is not. Sideloading tools ship exactly
this behaviour and it works for their users; registering only the main bundle is
accepted as sufficient.

The device run settled it outright: **the extension launches on a re-signed build
and produces real notification text.** An earlier note recording `nse_seen:0`,
read at the time as the extension never starting, turned out to be an artefact of
how it was traced.

Settled by the 2026-11-07 device run:

1. The extension launches on a re-signed install. ✅
2. No wildcard profile and no per-extension App IDs are needed. ✅
3. The redirected App-Group container carries what the extension needs. ✅
4. Notification text becomes specific — **for Messenger messages and calls
   only.** The keychain half was still broken at the time and Facebook
   notifications stayed generic; corrected 2026-11-08.

---

## Build and injection

Built separately from the root tweak, the same way the Safari web extension is:

```bash
make -C FBPNotifyBridge/src FINALPACKAGE=1
# -> FBPNotifyBridge/src/.theos/obj/FBPNotifyBridge.dylib
```

`build.py` copies that to **`packages/FBPNotifyBridge.dylib`** and injects from
there, so every build product sits in `packages/` together. That directory is
git-ignored, so the compiled dylib is never committed.

It is **deliberately not a target of the root `Makefile`.** A second target there
would be packaged into the `.deb`, and `cyan` would then inject this dylib into
the *main* binary as well — installing the `NSFileManager` / `NSUserDefaults`
redirects twice.

`build.py` builds it, and after the `cyan` run unpacks the output IPA, copies the
dylib into the appex, adds a weak load command with `cyan`'s own bundled
`insert_dylib` (resolved at runtime from the `cyan` entry point — it is not on
`PATH`) at `@executable_path/FBPNotifyBridge.dylib`, re-fakesigns the appex binary
with `ldid` **preserving its original entitlements** (TrollStore depends on them)
plus the dylib, and repacks. Every failure in that step is a warning: the IPA is
left as `cyan` produced it rather than failing the build. Skip the whole step with
`NSE_BRIDGE=0 python3 build.py`.

`build.py`'s signer (`python3 build.py --install`) additionally passes `-l … -w -P`
to `zsign`, so the local device test exercises the extension-injection path too.

### Tracing it on a device

**Everything traces now, release builds included.** There is no diagnostic
build left to forget: the trace is compiled unconditionally across the tweak
and both extension shims, and what it records is chosen at runtime by the
switches on the settings page's Logs screen. An extension gets no console of
its own and cannot be attached to from that page, so a trace that exists only
in a diagnostic build is a trace nobody has when it matters.

What it records: the access group this process resolved and *how*, every
container redirect, every `SecItem*` call with its requested group and
`OSStatus`, the notification request and the content finally handed back.
A notification's own title and body are named, and the **keys** of its payload,
never a payload value.

```bash
idevicesyslog -u <udid> -m FBPDIAG     # or Console.app, subsystem com.shajon.fbplus
```

Easier still, and the same lines: **Settings → Logs → Export**. The extension
writes into the app's own log file in the shared App-Group container, and its
lines are prefixed with the extension's name, so
`[NotificationServiceExtension]` tells them from the app's.

---

## What is still rough

Each of these is known, none of them stops a notification arriving, and they are
being fixed one at a time rather than in one sweep.

| | What happens | Where it is |
|---|---|---|
| **Two readable banners when the extension succeeds** | Where the push carries `ep` + `ki`, Facebook's own extension decrypts the content and delivers the real title and body itself, and the tweak then posts the same event from the list. Neither of the two is a placeholder, so nothing takes either down, and now that ours carries a title and the actor's picture the pair read alike. No key ties them: Facebook delivers under a numeric id of its own, `-notifId` on the row is a different number, and the row's graph id came back empty on device. The route left is the bridge recording its own successful expansions in the shared container for the app to read before it posts. | `fbpNotifyClearPlaceholder`, `FBPNotifyBridge.mm` |
| **Nothing is posted while the app is in use** | Deliberate. A push that arrives then is remembered, and the list is asked again when the app is put down, so the banner comes a moment after. What was already seen in the notifications list stays quiet, and anything older than fifteen minutes by then is not announced. | `fbpReadListWhenPutDown`, `fbpNotifyPost` |
| **The end of a burst can be up to 20 seconds late** | The refresh is asked for at most once every 20 seconds, since every ask is a network round trip. A push that lands inside that window is covered by one more ask at the end of it, with the process held awake until then. If iOS suspends the process anyway, that ask runs the next time it wakes. The held ask has not been measured on a device. | `fbpAskAgainAfter` |
| **A wake with no list yet is up to 6 seconds late** | With no rows or no session in hand, Facebook is given six seconds to load the list by itself, which it does on a cold launch. If it has not asked by then the tweak does. Not measured on a device. | `fbpLookAgainLater` |
| **"You have a new notification" can still stand** | When the push brings no row at all: the list is asked twice and the placeholder is then left, since it is all there is. The same when iOS does not wake the app, which is what Low Power Mode, Background App Refresh being off, or closing the app from the app switcher do. | `fbpNotifySettle` |
| **A banner can come without its title, picture or link** | The title is the first name Facebook sets in bold in the sentence, the picture is the one its row shows, and the tap follows the link its row follows. A sentence that names nobody has no title, a picture that takes over three seconds is left out rather than holding the banner back, and a tap with no link opens the app. All three were read out of the 591 binary, and worked on a sideloaded 591.0.0 on 27 December 2026. | `fbpNotifyName`, `fbpNotifyPicture`, `fbpNotifyLink` |
| **None of it is tested on a jailbroken install** | The redirect layer stands down there and the device has been off the network for every build since this work started, so the whole chain is unmeasured on original entitlements. | — |
| **The registration diff was never run** | Still the only test that would explain Facebook's own behaviour rather than work around it. Not what the user's experience waits on any more. | [The one test left](#the-one-test-left-and-it-is-not-a-code-change) |

## Still unverified

- Whether the `SecItem*` rebind is comfortable inside an extension's memory and
  time budget. **Settings → General → Keychain Compatibility** turns it off, but
  only for the main app: an appex has its own preferences domain, so the read
  there finds nothing and falls back to on.
- Behaviour on a certificate whose profile grants a *different* set of App
  Groups. The resolver sorts and picks the first that actually resolves, so both
  processes converge, but only one certificate has been tested.
- Whether Facebook sends this build HPKE-encrypted payloads at all. The extension
  has the machinery (`MetaPushEncryptionKeyStore`, `is_encrypted`), and its
  keychain queries were broken by the same rule and fixed by the same change, but
  nothing has shown it is on the path in practice.
- The Rust payload parser's use of `aps.mutable-content` disappears into outlined
  helpers, so it is read but not proven to be logging-only.
- Server-side allowlisting is invisible from any binary and always will be.
