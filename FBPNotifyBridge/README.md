# FBPNotifyBridge — the notification-service session bridge

**Status: shipped, and half the job is done (last device capture 2026-11-21).**

| | On a re-signed build |
|---|---|
| Messenger messages and calls | **Detailed.** Confirmed on device: the extension runs and the text is already in the payload — `NSE RAN … body 'You missed a call from Zhai.'`, payload keys `aps,ep,ki,pim,pnid,t`. |
| Likes, comments, replies, tags, mentions, friend requests | **Still generic.** The push reaches the app, the fetch runs and succeeds, and comes back empty. See [What is still missing](#what-is-still-missing). |
| An original-entitlements install (TrollStore, or the `.deb` on a jailbroken App Store Facebook) | **Was broken by this layer and is fixed.** The redirects now stand down where Facebook's own entitlements are intact. |

> [!IMPORTANT]
> **It comes down to your signing certificate.** If your developer certificate
> supports push notifications — i.e. it grants at least one App Group — the
> bridge has somewhere to work and you can receive notifications. If it does
> not, you will not get them: the app only shows *"You have a new
> notification"*.

Everything this component was built to do, it does: the extension launches, the
bridge loads into it, and it resolves the *same* App-Group container and the
*same* keychain access group as the main app. The remaining failure is not in
this dylib — see [What is still missing](#what-is-still-missing).

A signing certificate carrying at least one registered App Group is **necessary
but not sufficient**: without one the bridge has nowhere to redirect and is inert
(see [Your signing certificate has to cooperate](#your-signing-certificate-has-to-cooperate)),
but a certificate that has five of them was used for the capture above and
Facebook notifications stayed broken anyway.

## The problem

Facebook does not put the notification text in the push payload. The payload is a
stub, and `NotificationServiceExtension.appex` (the **NSE**) is what expands it:
it resolves the logged-in session, fetches the real content, and rewrites the
notification before iOS shows it. If the NSE cannot find a session, iOS shows the
stub — *"You have a new notification"*.

On a re-signed (sideloaded) build the NSE cannot find the session, because the
session does not live anywhere a third-party signer can reach:

| What Facebook uses | Why a re-signed build loses it |
|---|---|
| App Groups `group.com.facebook.Facebook`, `group.com.facebook.family`, `group.com.facebook.msysstorage` | Apple will not authorize another team's group id. A third-party certificate can never claim `group.com.facebook.*`. |
| Keychain group `T84QZS65DQ.platformFamily` (the NSE's own `Info.plist` names it as `FBKeychainAccessGroup`) | Same — it is Meta's team prefix. |

The **main app** already works around both (`src/PluginsInject/`): App-Group and
group-suite `NSUserDefaults` containers are redirected into a container the
signer *does* own, and every `SecItem*` call is pinned to the keychain access
group the app actually got. The NSE never saw any of that, because
`FacebookPlus.dylib` is injected into the main binary only
(`INSTALL_TARGET_PROCESSES = Facebook`, and the filter plist scopes the
Substrate build to `com.facebook.Facebook`).

## What this is

`FBPNotifyBridge.dylib` — a second, deliberately tiny dylib that `build.py`
injects into `NotificationServiceExtension.appex`, so the extension applies the
*same* redirects the app already does.

It contains only:

- `FBPNotifyBridge.mm` — swizzles
  `-[NSFileManager containerURLForSecurityApplicationGroupIdentifier:]` and
  `-[NSUserDefaults _initWithSuiteName:container:]`;
- `src/PluginsInject/Paths.mm` — resolves the signer's real App-Group container
  from the live entitlements (shared with the main tweak);
- `src/PluginsInject/PluginsInject.mm`, `SecRebinds.xm`, `fishhook/fishhook.c` —
  the keychain access-group probe and the `SecItem*` rebinds (shared).

It links **Foundation, Security and MobileCoreServices only**: no UIKit, no
settings / toast / font / feature code, no Cydia Substrate. About **70 KB**.

### Why it is not just the whole tweak

`FacebookPlus.dylib`'s `%ctor` has no bundle-id gate — it registers preferences
and installs every feature hook unconditionally, and it links UIKit. An NSE runs
under a hard **~24 MB** memory limit and a short execution window. Getting killed
there makes notifications *worse*, not better: iOS falls back to the stub
payload. Hence a separate, slim dylib.

### Why the mapping has to be identical in both processes

Both the app and the extension build their redirected containers as
`<signer's App-Group container>/<requested group id>`. That is a single shared
directory *only* if both processes pick the same App-Group container, so
`Paths.mm` filters out Meta-owned ids, sorts the remainder with a
locale-independent comparison, and takes the first one that actually resolves —
rather than trusting `firstObject` and whatever order the entitlement array
happens to arrive in. The path construction in `FBPNotifyBridge.mm` is a
line-for-line match of `src/PluginsInject/SideloadFix.xm`, including the `group`
prefix check and the `Documents/<group id>` fallback. **Change one, change the
other.**

### Why the keychain rebinds are included

The container redirect alone cannot surface a session: Facebook's NSE asks the
keychain for access group `T84QZS65DQ.platformFamily`, which a re-signed
extension can never be granted, so the request fails before any container is
consulted. Rewriting that group is what makes it succeed, and it is the same
shared code the app uses, so the two processes converge on the same group.

**This is the half that was broken, and it is why the bridge only ever half
worked.** The rebind used to force `kSecAttrAccessGroup` on *every* `SecItem*`
call in the process; it was then narrowed to stop breaking system and auth
frameworks, and the narrowing passed `kSecUseDataProtectionKeychain` queries
through untouched — which in this binary is precisely Meta's own Swift keychain
stores asking for `T84QZS65DQ.platformFamily`. The extension got a null token, so
likes, comments and friend requests stayed generic while Messenger messages
(container-backed) kept working.

The evidence, from the 586.0.0 extension binary: `kSecAttrAccessControl` is not
imported at all, so half that rule was dead code; `kSecUseDataProtectionKeychain`
has exactly two load sites, both Swift global-accessor thunks, and at each of
their four call sites the `kSecAttrAccessGroup` thunk is called four
instructions earlier — i.e. both keys go into the same dictionary. That code
region is `MetaPushEncryptionKeyStore` / `MetaHPKEManager` and the push-notif
token store behind client sync.

Fixed 2026-11-08: `SecRebinds.xm` now decides per query with three outcomes
(`leave`, `pin`, `strip`) under one rule — *never leave a query asking for an
access group this process cannot possibly hold, and never move a query that
already asks for one it can.* `com.apple.*` groups stay untouched.

**Known concern that remains:** fishhook rebinds the symbol process-wide, so
these shims see every framework's keychain traffic, and in an NSE a crash costs
a notification. `com.apple.*` groups are left alone for that reason. If the
extension starts dying, this is still the first thing to suspect.

## Your signing certificate has to cooperate

The bridge is **inert** unless the certificate you sign with has at least one
**registered App Group**, because there is then no signer-owned container to
redirect into. (The extension's own `Documents/` is not a usable fallback: an app
extension gets its own data container, separate from the host app's.)

Two profiles were tested during development, and the difference between them is
the whole requirement:

| Profile | App Groups | Bridge works? |
|---|---|---|
| Paid certificate, several registered groups | `group.<yourTeam>.…` × 5 | **Yes.** There is a container to redirect into. |
| Paid certificate, none registered | `com.apple.security.application-groups` is an empty array | **No.** The bridge loads and does nothing. |

The user-facing way to check is
[**Check App Groups Support**](https://github.com/SHAJON-404/Facebook-Plus/wiki/Check-App-Groups-Support)
in the wiki — sign and open a small checker app, which answers it outright. To
read the profile directly instead, decode it and look at that key:

```bash
security cms -D -i YourCertificate.mobileprovision > profile.plist
/usr/libexec/PlistBuddy -c "Print :Entitlements:com.apple.security.application-groups" profile.plist
```

One or more `group.…` identifiers means the bridge has somewhere to work. An
empty array means it does not, and no change to this tweak can alter that — the
group has to be registered on the Apple Developer account the certificate
belongs to.

### Optional: Feather's "Merge Entitlements"

Facebook's notification extension also reads part of the session from the
**keychain**, under a group named after Meta's team. Keychain groups, unlike App
Groups, *can* legitimately be re-issued under another team: a provisioning
profile grants `<yourTeam>.*` as a wildcard, so `T84QZS65DQ.platformFamily` can
be rewritten to `<yourTeam>.platformFamily`. Feather's **Merge Entitlements**
option performs that rewrite.

**It is not required.** Messenger notifications have been confirmed detailed
without it, on a certificate that carries App Groups. Treat it as belt-and-braces
rather than a prerequisite: if your build of Feather offers the switch, turning
it on costs nothing; if it does not, a certificate with an App Group is enough
for everything this dylib can reach.

Two practical notes:

- The option is **not in any released build** of Feather as of v2.9.0. It exists
  only on the project's `main` branch, under **Settings → Features → Signing
  Options**, in its own section below "Delete After Signing".
- Where it does appear, it is disabled while a custom entitlements file is
  loaded — Feather will not merge on top of one you supplied yourself.

"Inject into app extensions" is **not** needed either: the released IPA already
carries the bridge inside the appex. Enabling it is harmless.

## What is still missing

Facebook expands a push along **two different paths**, and they fail for
different reasons. This is the whole of the remaining problem.

**Messenger messages and calls — these work.** The push carries real alert text
plus `mutable-content: 1`, which is exactly what iOS requires before it will
launch a notification service extension. The NSE then reads its content out of
the Msys store in `group.com.facebook.msysstorage`, which the container redirect
supplies.

**Likes, comments, replies, tags, mentions, friend requests — these do not.**
The push carries `content-available: 1`, a badge and a sound, but **no alert and
no `mutable-content`**. iOS answers

```
Saving notification … NO [ hasAlertContent: NO, shouldPresentAlert: YES ]
Error saving notification … "Repository could not save notification.
                             No content that needs to alert."
NOT delivering user visible push notification
```

and **never starts the extension at all**. It sets the badge and hands the push
to DUET, which wakes the app in the background instead. The app does wake, and
does read its keychain successfully — but it is suspended within about two
seconds, before Facebook's own client-sync fetch can finish, so nothing is ever
posted.

So for this half, no change inside this dylib can help: the code never runs.
The work moved to the main app, and a run of device captures on 2026-11-21
narrowed it to one question.

**The whole chain is now instrumented and three badge-update pushes were caught
end to end** (`src/Features/Notifications/FBPNotifClientSync.xm`):

```
[notify] push to app delegate: keys=aps,p,pim,pnid nt=badge_update badge-update=1
[diag]   client sync: badge-update push delivered to the app delegate
[diag]   client sync: trigger extra U1U660bbaf1264c1G…+1795210307243821
[diag]   client sync: holding background task 3
[diag]   client sync: running
[fire]   notif.FBPushNotifClientSyncQueryBuilder.builderWithCount
[diag]   client sync: SUCCEEDED
```

Every push reached the app, every sync ran under a background assertion, every
one reported **SUCCEEDED**, and `-evaluatePush:` was **not reached once**, with
no drop reason. The response carries nothing. So the suspended-too-early theory
is dead: the fetch completes, and comes back empty.

Two facts explain why, and both are new.

**The query pages backwards from a cursor.** The three runs used cursors
1795174192, 1795203110 and 1795203150 — Unix seconds — while the pnid the push
itself carried embeds 1795210307, later than all of them. That rules out the
reading where the query asks for notifications *after* the cursor, because the
new notification is newer than every cursor used and would have come back. What
remains is a page reaching backwards, which can never contain a notification
newer than its cursor — exactly an empty-but-successful result. The `pnids`
array is the "already have" list, which is consistent: adding the new pnid to it
was tried and changed nothing. `FBPNotifClientSync.xm` now moves the cursor past
*now*, for its own run only, and reports what it changed.

**Facebook's own observer never runs.**
`-[FBNotificationsPushNotifClientSyncBackgroundFetchObserver handleBackgroundFetchRequest:]`
did not fire for any of the three pushes — iOS hands a contentless push straight
to the app delegate. Decompiled (main binary `0x100950650`) that method is one
MobileConfig gate, `ios_moen_client_sync`, and its sibling counter is named
`bg_fetch_app_layer_silent_push_skipped_not_badge_update` — it *skips* what is
not a badge update, so on an App Store build it is meant to handle exactly these
pushes. A gate that is off explains both facts.

**And the text is read wherever it appears.**
`src/Features/Notifications/FBPLocalNotify.xm` stops waiting for Facebook's own
display pipeline and posts the banner itself, from
`-[FBNotificationsSQLiteManager saveObject:toTable:]` — the one chokepoint every
path that persists a notification goes through, whose schema is generic so the
model object arrives with its text still on it — and from `-evaluatePush:`, with
its own dedup and a hook on `-[UNUserNotificationCenter addNotificationRequest:]`
so it stands down if Facebook's pipeline ever starts working. Neither has fired
on device yet, which is itself the finding: see
[`.temp/Notification-todo.md`](../.temp/Notification-todo.md) for the two routes
left and the addresses not to re-derive.

One thing worth stating plainly, because it is asked often: **a push server of
our own is not an option.** APNs routes by `apns-topic`, which is the app's
bundle identifier `com.facebook.Facebook`; pushing to that topic requires an
APNs key belonging to the team that owns that App ID. A signing `.p12` is not an
APNs credential, and `NEAppPushProvider` needs an `app-push-provider`
entitlement that sideloading profiles do not grant.

**An original-entitlements install needs none of this — and used to be broken
by it.** A TrollStore install, and the `.deb` injected into an App Store
Facebook on a jailbroken device, keep Facebook's real App Groups, its keychain
group *and* the filtering entitlement, so the whole pipeline works natively.
Until 2026-11-21 this layer ran there anyway and destroyed it:
`getAppGroupPathIfExists` deliberately skips Meta-owned group ids when choosing
somewhere to redirect *into*, so on those installs it found no candidate,
returned nil, and the container hook fell through to its
`Documents/<group id>` fallback — the app wrote its session and its Msys store
into its own Documents while the extension, carrying no tweak at all on a
jailbroken install, read the real container. Reported from a device: notifications
broke on a jailbroken App Store Facebook purely by installing the `.deb`.

The redirects now ask a separate question first — *does this process actually
hold the entitlement it is asking about?* — rather than inferring it from
whether a redirect target exists. `fbpProcessHoldsAppGroup`,
`fbpProcessHoldsKeychainGroup` and `fbpProcessHasOriginalEntitlements` in
`Paths.mm` read the live entitlements through `LSBundleProxy`; a group the
signature holds is handed to the original implementation untouched, and
Facebook's own app group standing in the list stands the whole layer down. The
keychain rule gained the same correction: it compared a requested group against
the *one* group the probe resolved, so on an install holding several of Meta's
groups every one but the probed default was pinned away from a query that would
have succeeded — the stated rule ("never move a query that already asks for one
it can") now actually checks the entitlement. Keychain wildcards are expanded,
so `T84QZS65DQ.*` covers `T84QZS65DQ.platformFamily`.

## What has already been ruled out

Each of these was a live theory at some point, and each is closed with evidence
rather than reasoning. Worth reading before proposing any of them again.

| Suspect | Why it is not the cause |
|---|---|
| **The signing certificate** | `test/certificates/00008140-…` grants five App Groups, and that is the certificate the 2026-11-08 capture ran on (`from 5 candidates`, `resolved access group Y8BF277F4X.*`). The App-Group requirement is **met and still insufficient**. |
| **The container redirect, the keychain rebind, the access-group resolution** | All three resolved correctly in that capture, and *identically* in both processes. Every Facebook keychain service came back `OSStatus 0` in both. |
| **Extensions stripped at build time** | `build.py` passes cyan `-g` (`--remove-encrypted`), never `-e` (`--remove-extensions`), and the decrypted input IPA is `cryptid 0` throughout. The shipped IPA carries the appex with `FBPNotifyBridge.dylib` weak-linked — verified in the release artifact. |
| **Notifications being switched off** | The same capture read back `authorization=authorized alert=on lockScreen=on notificationCenter=on badge=on sound=on`. |
| **Running a push server of our own** | APNs routes by `apns-topic`, which is `com.facebook.Facebook`; pushing there needs an APNs key from the team owning that App ID. A signing `.p12` is not an APNs credential, and `NEAppPushProvider` needs an `app-push-provider` entitlement sideloading profiles do not grant. |
| **`com.apple.developer.usernotifications.filtering`** | Closed by Apple's own documentation, not by testing. The entitlement exists so an extension can **suppress a visible** push — ["only required to make the notification silent"](https://developer.apple.com/forums/thread/649172) — and does not cause a non-alerting push to launch one. It was this file's route 1 for weeks; it was never the mechanism. |
| **LiveContainer as a host** | It does not support app extensions at all, and allocates keychain access groups randomly per container, so the NSE can neither be registered nor share a group with its host. |
| **Explicit (non-wildcard) App IDs, and whether the extension launches at all** | Settled on device — see [below](#explicit-app-ids-and-whether-the-nse-launches--settled). |

One finding worth keeping in view, because it contradicts an earlier reading of
the capture: the string *"You have a new notification"* is **nowhere in the app
bundle** — a byte search in ASCII and UTF-16 across every binary, every
`.lproj` and `Localizable.json` finds nothing. It is therefore server-supplied
inside an `alert`, which means a push carrying it is *not* the contentless push
the capture analysed. Both shapes are in play.

## What happens next

The capture that used to be step one has been taken, three times, and it moved
the question — see [What is still missing](#what-is-still-missing). What is left,
in order:

1. **Settle the cursor.** `FBPNotifClientSync.xm` now moves the query's cursor
   past *now* for its own run and logs `cursor=… -> …`. If the next capture
   reaches `-evaluatePush:`, the backwards-paging reading is right and
   `FBPLocalNotify.xm` posts the banner from there with no further work. If it
   does not, the cursor is not the cause and the line in the log says so.
2. **Probe the `ios_moen_client_sync` gate**, cheapest first. `+[FBMobileConfigLifeCycleController
   getAddedParamsFilePath:]` is Objective-C and class-level, so one `%hook` and
   one log line say whether MobileConfig overrides are file-backed — and a file
   is something a sideloaded build can write, where `MSHookFunction` is not.
   Full sequence in [`.temp/Notification-todo.md`](../.temp/Notification-todo.md).
3. **Promote the text taps in `FBPLocalNotify.xm`.** They log and do not post,
   deliberately: `FBNotificationText` is built by the list UI as well, and a
   background fetch could construct dozens. Once a capture shows which one fires
   during a push-woken launch, that one becomes the post site.
4. **Adopt the main→appex defaults fan-out.** Not a notification fix — a
   correctness one. A `group.*` write in the app can sit in that process's
   cfprefsd cache where the extension never sees it, and the additive shape also
   keeps the app off the redirect path entirely. Details, and why it is worth
   doing anyway, are in the notes above.
5. **Wrap the content handler.** A once-only, exception- and expiry-safe wrapper
   around `didReceiveNotificationRequest:withContentHandler:` that always calls
   the handler exactly once, falling back to the original content. This does not
   make a notification detailed; it removes the separate failure class where a
   banner arrives ~30 s late or not at all. Other tweaks ship exactly this as a
   separate passthrough dylib, and it is the one thing they have that we do not.

## Where this stands — 2026-12-10

A day of device captures settled most of what the sections above left open, and
moved the problem somewhere else entirely. Read this before acting on the older
"what happens next" list: three of its five items are now answered, and two of
those answers are "that road is closed".

### The push never reaches an extension, and never will

Every like, comment and poke arrives as the same shape, read off the device:

```
alert=none  mutable-content=0  content-available=1  badge=1
"pim": { "nt": "badge_update" }
```

`mutable-content` is 0, so **iOS does not start the service extension at all**.
That decision is made in `apsd` before any of our code exists, from a payload
Facebook's servers send, so there is nothing to hook and nothing to force. Every
NSE-side idea in this file is irrelevant to this class of notification. The
bridge still matters for what it already does — the container and keychain
mapping — but it is not where this gets fixed.

### Facebook's own fetch does not run

`FBNotificationsPushNotifClientSyncBackgroundFetchObserver
-handleBackgroundFetchRequest:` fired **zero times** across every captured push,
while the networker and the query builder fired on every one. So Facebook's own
notification fetch is switched off on this install, and everything downstream of
it is ours. The `ios_moen_client_sync` gate is *not* the cause: it is read at the
top of that selector and it passed — the networker would not have been built
otherwise.

Two corrections to the notes above, both confirmed in the binary:

- `bg_fetch_app_layer_silent_push_skipped_not_badge_update` belongs to the
  **feed** prefetch app layer (`com.facebook.feed.bgfetch_app_layer`), not to the
  notifications observer. The Route-2 reasoning that rested on it is void.
- No native code anywhere compares a payload's `nt` against `badge_update`; the
  string does not exist as a standalone literal in any binary in the bundle.

### The client-sync query is answered, and the answer is empty

With the handler wrapped, every push now logs:

```
client-sync update accepted · cursor=…
client-sync answer: 0 push(es)
client-sync: SUCCEEDED
```

`update accepted` appearing once means the update passed the service-status
guard, so nothing is being discarded before it is read. The array handed to the
completion block is genuinely empty, and an empty array skips the whole per-push
loop and announces success — which is exactly the trace this file has been
puzzling over since the first capture.

Why it is empty is settled enough to act on: the response's `edges` are mapped
through a compactMap that casts each node to a push row and **silently drops
what will not cast**. The rows this account actually has are
`FBMemNotifPageNotificationRow` and `FBMemNotifPageNativeTemplateRow`, neither of
which is a push row. The returned `endCursor` also creeps forward a few hundred
seconds per call while staying hours behind the push, which is what a page of
real edges looks like — not an empty one.

**So the cursor question (item 1 above) is answered: it is not the cursor.** The
rewrite stays because it is harmless and correct, but it changes nothing here.

### The text is in the notifications list, and the list is reachable

Confirmed by calling the chain by hand on the device. **Corrected 2026-12-11:**
the node model that used to wrap each row is gone, so the chain is one hop
shorter than it was when this was first written.

```
FBNotificationsRenderData -notificationsRows
  -> FBMemNotifPageNotificationRow      (was wrapped in FBNotificationsPageAPIRowNodeModel,
                                         reached through -rowContent; that wrapper is gone)
  -> -notif   -> FBMemNotification
  -> -title   -> FBMemTextWithEntities
  -> -text    -> "James Ballard likes a photo you shared."
```

The page's own furniture rides in the same flat array as
`FBMemNotifPageNativeTemplateRow`, told apart by `-ntSubtype`: `BUCKET_HEADER`
for the "New" / "Today" / "Earlier" captions, `SEE_MORE_BUTTON` for the fold.
Neither answers `-notif`.

Nothing in the tweak writes that chain down any more. The row is asked what it
has, and the answer is kept per class, so the next time Facebook moves it the
page keeps working rather than going quiet. See `FBPNotifListSort.xm`.

`FBMemNotification` also carries `-notifId`, `-notifSentTime` (an **NSDate**, not
a number) and `-seenState`. The states seen are `UNSEEN_AND_UNREAD`,
`SEEN_BUT_UNREAD` and `SEEN_AND_READ`, so **seen is not the test** — a
notification can be seen in the list and still unread, and those are exactly the
ones worth announcing.

`FBNotificationsSQLiteManager` is a dead end and the claim in this file that
"every path that persists a notification goes through it" is wrong for 590. It
opens `FBPushNotifDebugInfo.sqlite`, its one table is `apns_events`, and nothing
in the app sends `-saveObject:toTable:` — confirmed by a selref scan and by
radare2 finding no xrefs at all. The hook stays because it costs nothing, but it
cannot fire.

### What is wired now

`FBPLocalNotify.xm` listens on `FBNotificationsSyncManager
-dataLoaderDidLoadNotificationsFromNetworkWithDataLoadInfo:` and
`-dataLoaderDidLoadNotificationsFromCache`, reads the rows, keeps the unread ones
sent in the last fifteen minutes, and posts them. `FBPNotifClientSync.xm` asks
the list to reload when a push arrives, by walking service → sync manager →
loader and calling `-refreshWithReason:loadSize:shouldClearCache:`, with the
loader reached by its declared ivar name rather than an offset.

In the foreground this works end to end: a load reports fourteen rows and two
worth showing, which is what had just arrived, and declines to post because the
app is in front.

### The list half is finished

The page is unfolded and ordered, and both halves survive a shape change:

- `FBPNotifListOrder.xm` answers NO to
  `-[FBNotificationPaginationManager shouldDisableTailLoadOnScroll]`, which
  clears the render spec's cut-off index to its -1 sentinel, gives every loaded
  row a component, and puts scroll-driven tail loading back. The
  "See previous notifications" row is gone and the whole list is reachable.
- `FBPNotifListSort.xm` reorders each run between two captions, newest first,
  by mutating the `_underlying` array of the `PNPandoPaginableList` in place so
  pagination keeps its identity.

The sort went quiet on 2026-12-11 when the row wrapper disappeared, silently,
because with no date on any row every comparison is equal and a stable sort
keeps what it was given. It now finds the date rather than knowing it: today's
pair first, then every plain getter on the row and on whatever those answer,
until one gives a value that reads like a sent time. An NSDate or a Unix
timestamp both count. A diagnostic build checks this against a shape Facebook
has not shipped and logs the result at launch.

### The one thing still in the way

**In the background the refresh comes back empty.** Same process, four minutes
apart:

| | rows |
|---|---|
| app in front | 16 |
| app in background, woken by a push | 0 |

`didLoadFromNetwork` fires, so the load completes; the manager and the loader
both report zero rows, and still zero two seconds later on a retry. The
notifications list itself is not harmed — it is intact when the app comes
forward — so this is the background process's state, not data loss.

`-[FBNotificationsSyncManager applicationDidEnterBackground]` exists and is the
obvious suspect: a data source torn down on backgrounding would explain a load
that completes with nothing.

The candidate not yet tried is Facebook's own background refresher,
`FBNotificationsBackgroundRequestObserver` — `-handleBackgroundFetchRequest:`,
`-backgroundRequestExecutor:finishedWithResult:`, and tellingly
`-foregroundAfterBackgroundFetch`. That last name says it is built for exactly
this situation. Whether an instance of it exists on this install, and what
`-handleBackgroundFetchRequest:` wants as its argument, are both unknown.

### In order, from here

1. **Find out whether `FBNotificationsBackgroundRequestObserver` is live**, and
   if so drive it instead of `-refreshWithReason:`. This is the whole remaining
   gap; everything on either side of it is proven.
2. If it is not live, find what `applicationDidEnterBackground` tears down and
   whether a load can be made to survive it.
3. Only then revisit the cosmetic half: the notification carries no image and its
   tap opens the app rather than the post.

Items 2, 4 and 5 of the older list are superseded: the gate is not the cause, the
defaults fan-out is a correctness matter unrelated to this, and the content-handler
wrapper — now shipped, and inert unless the extension empties its content — cannot
help a push that never starts an extension.

## Build and injection

Built separately from the root tweak, the same way the Safari web extension is:

```bash
make -C FBPNotifyBridge/src FINALPACKAGE=1
# -> FBPNotifyBridge/src/.theos/obj/FBPNotifyBridge.dylib
```

`build.py` copies that to **`packages/FBPNotifyBridge.dylib`** and injects from
there, so every build product sits in `packages/` together. That directory is
git-ignored, so the compiled dylib is never committed — the repository carries
only the sources in this folder and each build compiles them again.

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
left as `cyan` produced it rather than failing the build. Skip the whole step
with `NSE_BRIDGE=0 python3 build.py`.

`build.py`'s signer (`python3 build.py --install`) additionally passes
`-l … -w -P` to `zsign`, so the local device test exercises the
extension-injection path too.

## Explicit App IDs and whether the NSE launches — settled

Both certificates tested use an **explicit** App ID rather than a wildcard. An
app extension normally needs its own `application-identifier`
(`<team>.<host bundle id>.NotificationServiceExtension`), which an explicit App
ID does not cover — and `zsign` cannot help: it writes the provisioning
profile's `Entitlements` dictionary verbatim into every binary, nested `.appex`
bundles included, so the extension inherits the main bundle's identifier and
there is no way to give it a profile of its own.

That looked fatal while it was theory. It is not. Sideloading tools ship exactly
this behaviour and it works for their users; their own source notes that
per-extension provisioning is not something `zsign` can express, and registering
only the main bundle is accepted as sufficient.

The device run then settled it outright: the extension launches on a re-signed
build and produces real notification text. An earlier note recording
`nse_seen:0`, read at the time as the extension never starting, turned out to be
an artefact of how it was traced rather than a finding.

### Settled by the 2026-11-07 device run

1. The NSE launches on a re-signed install. ✅
2. No wildcard profile and no per-extension App IDs are needed. ✅
3. The redirected App-Group container carries what the NSE needs. ✅
4. Notification text becomes specific — **for Messenger messages and calls
   only.** Read as "the bridge works" at the time; the keychain half was in fact
   still broken, and Facebook notifications stayed generic. Corrected
   2026-11-08.

### Tracing it on a device

`FBP_DIAG=1` compiles an `os_log` trace into both this dylib and the main tweak
— the access group each process resolved and *how*, every container redirect, and
every `SecItem*` call with its requested group, the decision taken and the
`OSStatus`, plus the notification request and the content finally handed back:

```bash
make FBP_DIAG=1
make -C FBPNotifyBridge/src FBP_DIAG=1 FINALPACKAGE=1
FBP_DIAG=1 python3 build.py --install
idevicesyslog | grep FBPDIAG     # or Console.app, subsystem com.shajon.fbplus
```

A diagnostic build is ~90 KB instead of 70 KB. **Keep it out of releases** — the
lines name keychain services and container paths.

### Still unverified

- Whether the `SecItem*` rebind is comfortable inside an NSE's memory and time
  budget. **Settings → General → Keychain Compatibility** turns it off, but only
  for the main app: an appex has its own preferences domain, so the read there
  finds nothing and falls back to on.
- Behaviour on a certificate whose profile grants a *different* set of App
  Groups. The resolver sorts and picks the first that actually resolves, so both
  processes converge, but only one certificate has been tested — one granting
  five groups, on which the container and the access group resolved identically
  in both processes.
- **Whether the app and the extension converge on a device.** They at least run
  the same code now: the released IPA used to inject a vendored closed-source
  keychain patch into the **main app**, where this project's own `SecRebinds`
  stood down, so the two processes ran *different* keychain implementations.
  That dylib was reversed, found to do nothing for Facebook's own keychain
  traffic that `SecRebinds` does not, and removed — both processes share one
  implementation again. The convergence itself still wants a device run.
- Whether Facebook sends this build HPKE-encrypted payloads at all. The NSE has
  the machinery (`MetaPushEncryptionKeyStore`, `is_encrypted`), and its keychain
  queries were broken by the same rule and fixed by the same change, but nothing
  has shown it is on the path in practice.
