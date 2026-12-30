<div align="center">
  <img src="resources/logo.png" width="90" alt="Facebook Plus logo">
  <h1>Facebook Plus</h1>

  <p>
    <strong>The ultimate privacy and enhancement tweak for the Facebook iOS app.</strong><br>
    <em>Quieten your feed, hold back the reports Facebook sends in the background, watch stories anonymously, download Reels &amp; Stories, keep a Reel playing in Picture in Picture, block incoming calls, confirm interactions, and customize the app's appearance and font.</em>
  </p>

  <p>
    <a href="LICENSE"><img alt="License" src="https://img.shields.io/badge/License-GPLv3-blue.svg?style=flat-square"></a>
    <img alt="Platform" src="https://img.shields.io/badge/Platform-iOS%2015.1%2B-lightgrey.svg?style=flat-square">
    <a href="https://github.com/shajon-dev/Facebook-Plus/releases/latest"><img alt="Latest release" src="https://img.shields.io/github/v/release/shajon-dev/Facebook-Plus?style=flat-square&label=Version&color=success"></a>
  </p>
</div>

---

## ✨ Features

<table>
  <thead>
    <tr>
      <th align="center">Category</th>
      <th align="center">Features</th>
    </tr>
  </thead>
  <tbody>
    <tr><td nowrap rowspan="5">🎨 <b>Appearance</b></td><td>OLED dark mode (true black) that follows your iOS Light / Dark setting, with an option to hide post dividers for a fully black feed</td></tr>
    <tr><td>Disable HDR: force SDR rendering across all EDR paths, tone-mapping video layers to SDR and disabling HDR image views. On by default, because Facebook drives the display's EDR headroom for an HDR reel, so leaving and re-entering the app swings the brightness back and forth</td></tr>
    <tr><td>Alternate app icons</td></tr>
    <tr><td>Custom fonts from a bundled or imported <code>.ttf</code>/<code>.otf</code>, and an adjustable text size for any font, Facebook's own included</td></tr>
    <tr><td>Liquid Glass navigation bar (off by default): Facebook's own floating glass buttons at the top of the feed once the full bar has scrolled away, on iOS 26 and phones without a home button</td></tr>
    <tr><td nowrap rowspan="5">🧭 <b>Tab Bar</b></td><td>Liquid Glass tab bar: the frosted material iOS 26 draws, in place of the solid pill, with the lit pill drawn as a lens that stretches between buttons (older versions keep the solid bar)</td></tr>
    <tr><td>Hide the Reels tab from the tab bar; links into Reels still open</td></tr>
    <tr><td>Reorder the buttons by dragging them into the order you want; the order is kept and applies to every tab Facebook offers</td></tr>
    <tr><td>Feeds button in the bar (off by default): Facebook's own Feeds page, newest posts first, one tap away, with the pill moving to it like any other tab</td></tr>
    <tr><td>Open On: choose which tab the app opens on, Feeds included, instead of always landing on Home</td></tr>
    <tr><td nowrap rowspan="2">🔊 <b>Audio</b></td><td>Keep Other Apps' Audio: passive feed videos stay muted so music or a podcast keeps playing, while a deliberate tap on a video, Reel or Story takes the sound</td></tr>
    <tr><td>A Reel carries on playing when you pull down Control Center or the notification panel, instead of stopping the moment the app is no longer in front, and without Facebook taking over the Dynamic Island as the now-playing app</td></tr>
    <tr><td nowrap>🧹 <b>Cache</b></td><td>Scheduled automatic cache cleanup (every 12h, 24h, or off) running safely at startup without breaking feed pagination or deleting user sessions</td></tr>
    <tr><td nowrap>📞 <b>Calls</b></td><td>Silently block incoming VoIP and Messenger calls</td></tr>
    <tr><td nowrap rowspan="2">✅ <b>Confirmations</b></td><td>Opt-in prompts that catch accidental taps, with Cancel to stop the action</td></tr>
    <tr><td>Covers Like, Comment, Share, Post, Friend request and Follow / Join</td></tr>
    <tr><td nowrap rowspan="4">🩺 <b>Diagnostics</b></td><td>Exportable in-app activity log for bug reports, written as each line happens: kept across launches, cleared every 12 hours and again at a ceiling of 10,000 lines</td></tr>
    <tr><td>Every build records, release as well as debug, and the Logs screen decides what: a log is most needed where a rebuild is least possible. The extensions write to the same file and each line names the one it came from</td></tr>
    <tr><td>About card with Facebook Plus and Facebook versions, the host app's bundle identifier, and the system and device — the identifier read from the running bundle, so a re-signed or rebranded build says so</td></tr>
    <tr><td>Contributor list: everyone who has landed a commit, with their name, picture and count, read from GitHub's public answers through a cached, token-free mirror and kept for six hours, so the page opens on what is already there</td></tr>
    <tr><td nowrap rowspan="5">⬇️ <b>Downloads</b></td><td>Choose a quality before saving: every rung the video actually offers, not just HD/SD</td></tr>
    <tr><td>Lossless merge of Facebook's separate video and audio streams</td></tr>
    <tr><td>AV1 and VP9 qualities re-encoded on-device so Photos accepts them (no shipped FFmpeg)</td></tr>
    <tr><td>Save with add-only Photos access, without full-library permission (iOS 17+)</td></tr>
    <tr><td>Download manager with progress, cancel and retry</td></tr>
    <tr><td nowrap>👑 <b>Facebook Plus</b></td><td>Preview Meta's paid subscriber features without subscribing (including the Story diamond/heart reaction); Direct or Trial unlock, off by default with a warning</td></tr>
    <tr><td nowrap rowspan="14">📰 <b>Feed</b></td><td>Remove ads &amp; sponsored posts across feed, video, Stories and Marketplace, and the pre-roll, mid-roll and pod breaks inside a video, which never reach a feed model at all. Also drops the ad posing as a comment that opens Messenger when tapped, and the extra one it adds to the comment count</td></tr>
    <tr><td>Hide "People you may know", Group and Page suggestions, including the ones Marketplace puts between its listings</td></tr>
    <tr><td>Hide Reels in the feed, Top Stories tray, Threads promo</td></tr>
    <tr><td>Remove the Stories row that rides inside the feed, which is a separate unit from the tray pinned at the top</td></tr>
    <tr><td>Remove survey prompts ("Are you interested in this post?"), in the feed, in the modernized Reels viewer, and the Reels card Facebook files under show more / show less rather than under surveys</td></tr>
    <tr><td>Remove the affiliate / product banner: under a video post, in the comment sheet and on the Reel itself</td></tr>
    <tr><td>Hide the quick reaction strip above the comment box, with no empty gap left behind</td></tr>
    <tr><td>Remove what opens Messenger from a post: the "Send message" bar under photos and albums, the message card inside comments, and the buttons on links and shares</td></tr>
    <tr><td>Open a post's comments on All comments rather than Most relevant, so the ones Facebook filters out are there too</td></tr>
    <tr><td>Remove Recommendations: drops a suggested post on the flag Facebook's own "hide suggested posts" setting drops it on, rather than on bucket tokens the app has renamed before</td></tr>
    <tr><td>Hide AI Posts: the whole post goes, not the badge on it — both what Facebook detected as AI and what the creator disclosed, in the feed and in Reels</td></tr>
    <tr><td>Keep Your Place: come back to the feed where you left it instead of the top</td></tr>
    <tr><td>Hide Posts You Have Seen: a post scrolled past does not come back later in the same session. Only the session counts, so the first page after a cold start always renders in full</td></tr>
    <tr><td>Do Not Refresh On Return: coming back serves the feed you left rather than fetching a new one. Pull to refresh still does</td></tr>
    <tr><td nowrap rowspan="2">🧭 <b>Links</b></td><td>Open external links in your default browser</td></tr>
    <tr><td>"Open in Facebook" Safari extension: reopens facebook.com links in the app, at the exact destination</td></tr>
    <tr><td nowrap rowspan="4">📬 <b>Notifications</b></td><td>⭐ <b>Real notification text on a sideloaded build.</b> Likes, comments, tags and mentions arrive with their own sentence — <i>"James Ballard mentioned you in a comment."</i> — instead of <i>"You have a new notification"</i>, with the person's name and picture, and a tap opens the post. It works with the app in the background or closed; what arrives while you are using the app is shown once you put it down. Facebook's servers send a sideloaded build no text to show, so the sentence is read from what the app has already fetched and the banner is posted by the tweak itself</td></tr>
    <tr><td>Newest first: order each group by when it arrived, reading the date off the row rather than assuming where Facebook keeps it</td></tr>
    <tr><td>Full list: show every notification, with no "See previous" row to unfold</td></tr>
    <tr><td>A page that checks why notifications arrive generic on a sideloaded build, with an exportable JSON report</td></tr>
    <tr><td nowrap rowspan="3">🔒 <b>Privacy</b></td><td>Block Telemetry: the ad-focus reports, the background ad prefetch and the screenshot-detection handlers are each held back behind their own gate</td></tr>
    <tr><td>Do Not Send Watch History: the queue of watched Reel and post ids is never flushed to the server. Reels you have seen may come back, which is the price</td></tr>
    <tr><td>Screenshot and screen-record detection cut where iOS hands the fact over: registration for both notifications is refused, so Swift observers are covered with the rest, and <code>-[UIScreen isCaptured]</code> answers no to anything that asks</td></tr>
    <tr><td nowrap rowspan="12">🎬 <b>Reels</b></td><td>Full Screen Reels: one tap hides the overlay and the tab bar, and the reel reaches the bottom of the window. Hiding the bar is not enough on its own, because its space stays reserved and the app's own background shows through it; the content is given that space back, which is also what lets the reel be measured at the full height</td></tr>
    <tr><td>A reel opened from a link, a notification or a search is full screen too: that route hangs a sticky "Add a comment" bar at the foot of the player, and the video is pushed up by exactly its height until the bar goes</td></tr>
    <tr><td>The same tap takes Facebook's own player chrome with it: the Reels header, the search glass, the overflow button and the seek bar. Play / pause, the five-second skips and the tweak's own download, hide and PiP buttons stay</td></tr>
    <tr><td>Hide Seek Bar: the progress bar stays off the screen on its own switch, with the eye untouched, and the strips that bring it back on a touch go with it</td></tr>
    <tr><td>Force Maximum Quality: every video is played at the tallest rung its own ladder carries, rather than whatever the player settles on. The ladder itself is shortened, so the adaptive selectors have nothing lower to fall back to</td></tr>
    <tr><td>Keep the Reels tab where it was left: returning serves the pooled reels instead of refetching. Pull to refresh and reselecting the tab still fetch</td></tr>
    <tr><td>Hide the full-screen "Recommended" card shown between Reels</td></tr>
    <tr><td>Remove the full-page cards wedged between Reels: friend requests, people you may know, Marketplace, games and trending searches</td></tr>
    <tr><td>Hide the search suggestion bar under a Reel's description, closing the gap it leaves behind</td></tr>
    <tr><td>Hide the Follow button beside the author's name, disabled as well as hidden so blank space cannot follow anyone</td></tr>
    <tr><td>Save Reels to Photos</td></tr>
    <tr><td>Picture in Picture: a button on a Reel keeps the video playing in a floating window, by driving Facebook's own PiP rather than a second player</td></tr>
    <tr><td nowrap rowspan="2">🗂️ <b>Sidebar</b></td><td>Clean up the left menu by hiding "Upgrades" and "Also from Meta"</td></tr>
    <tr><td>Quick-access Facebook Plus row at the top of the left navigation drawer, drawn in Facebook's own row shape</td></tr>
    <tr><td nowrap rowspan="4">📖 <b>Stories</b></td><td>Remove the top Stories carousel tray cleanly without leaving empty gaps or stalling feed pagination</td></tr>
    <tr><td>Ghost Mode: watch without being seen</td></tr>
    <tr><td>Disable auto-advance and hide Story suggestions</td></tr>
    <tr><td>Save Stories, video or photo, to Photos</td></tr>
    <tr><td nowrap rowspan="2">🔔 <b>Updates</b></td><td>In-app update checker with changelog and one-tap download</td></tr>
    <tr><td>Remove iPhone Update Alert: the screen asking you to update iOS, blocking at login and dismissible in the app, is refused where Facebook decides whether this phone is eligible for it, and taken away where it is drawn. The screen is server drawn, so it is matched by the name it gives itself rather than by its wording</td></tr>
  </tbody>
</table>

💡 **Dedicated Settings Page:** Access the full-screen tweak settings anytime by long-pressing any **tab bar item** (classic or modern liquid-glass bar), long-pressing the **"facebook plus" wordmark**, via the **left sidebar menu**, or through the **native Facebook settings entry**. Search the settings from the bar at the bottom of the page, and reach this repository from the button in the top right. Row titles automatically adjust font size and wrap cleanly across all screen sizes and Display Zoom levels.

---

## 🚀 Installation

> [!IMPORTANT]
> **This repository publishes no `.ipa`.** An injected IPA contains Facebook's own
> application, which is not ours to distribute. Our releases carry only the `.deb`
> packages, which hold nothing but this project's own code. See
> [RELEASE-POLICY.md](.github/RELEASE-POLICY.md).

Pick whichever matches your device:

- **Jailbroken** - install the `.deb` for your packaging scheme (`rootless`,
  `rootfull` or `roothide`) from the **[Releases](../../releases)** section with
  Sileo, Zebra or `dpkg -i`. Nothing else is needed.
- **TrollStore** - grab the **TrollFools** zip from Releases (the tweak dylib and
  its resource bundle, with no Facebook code) and inject it into your own installed
  Facebook with TrollFools.
- **Sideloading (Feather, Ksing, AltStore, SideStore, ...)** - build an injected
  IPA with the GitHub Actions workflow below using a direct download link to your
  own decrypted Facebook IPA. It takes about fifteen minutes and needs no Mac.
- **On a Mac, from source** - see [Building from Source](#️-building-from-source--automated-injection).
  `python3 build.py` writes the injected IPA straight to `packages/`.

## ⚡ Build your own IPA with GitHub Actions

No Mac required. The **Build Facebook Plus (.ipa)** workflow builds the tweak from
source and injects it into a decrypted Facebook IPA from a direct download link you provide, then
publishes the result as a **draft** release on your fork. A draft is visible only
to you, which is the point: the IPA it holds is your own copy of Facebook, so keep
it that way and do not publish it.

> [!IMPORTANT]
> You must supply a direct download URL to your own **decrypted** Facebook `.ipa`. We cannot distribute one
> for legal reasons.

**First time only:**

1. **Fork** this repository (top-right **Fork** button).
2. On your fork, open the **Actions** tab and click **I understand my workflows, go ahead and enable them**.

**To build:**

1. If your fork is behind, click **Sync fork -> Update branch**.
2. Go to **Actions -> Build Facebook Plus (.ipa)**.
3. Click **Run workflow** on the right.
4. In the **Direct download URL to the decrypted Facebook IPA** field, paste the **direct download link** to your decrypted `.ipa` file (for example, upload your file to [**filebin.net**](https://filebin.net) or any direct file host and copy the direct file link). A link to a *web page* instead of the direct file URL will fail validation.
5. Click **Run workflow** and wait for it to finish (about 10-15 min).
6. Download the IPA from your fork's **Releases** section. The release is created as
   a **draft**, so only you can see it: open it and download the assets. (If you
   don't see Releases, append `/releases` to your fork's URL, e.g.
   `github.com/<you>/Facebook-Plus/releases`.) Leave it as a draft; publishing an
   IPA is what this project does not do, and why.

The workflow reuses [`build.py`](build.py) in the cloud to inject the tweak, custom
app-icons, and the bundled **Open in Facebook** Safari extension, all fakesigned for sideloading.

## 🛠️ Building from Source & Automated Injection

This project requires [Theos](https://theos.dev) to build. Ensure you have it installed and configured.

1. **Clone the repository** (including submodules):
   ```bash
   git clone --recursive https://github.com/shajon-dev/Facebook-Plus.git
   cd Facebook-Plus
   ```

2. **Set up Python Environment**:
   Create a virtual environment and install the required tools:
   ```bash
   python3 -m venv venv && source venv/bin/activate && pip install -r requirements.txt && pipx install --force https://github.com/asdfzxcvbn/pyzule-rw/archive/main.zip && pipx inject --force cyan lief
   ```

3. **Automated Pipeline (`build.py`)**:
   - Run `python3 build.py` to build **every variant**, or narrow it with
     `--rootless` / `--rootfull` / `--roothide` / `--trollfools`. See
     `python3 build.py --help` for the full set of flags (`--ipa`, `--install`,
     `--ssh`, `--both`, `--clean`, ...).
   - The activity trace is compiled into **every** build, the tweak and both
     extension shims alike, and what it records is chosen at runtime on the
     settings page's **Logs** screen. There is no separate diagnostic build:
     a log is most needed where a rebuild is least possible, on someone else's
     phone and inside an extension that has no console.
   - Two of those switches cost real time on a hot path, so they are off by
     default and should be turned back off once read: **Log Feed Units**, which
     names every unit the model layer materialises, and **Log Keychain**.
   - `--debug` adds only the on-device inspector to the injected `.ipa`, so a
     sideloaded phone can be read while it runs. The inspector is kept in
     `test/` at whatever its latest release names and is fetched when that copy
     is missing, so a debug build may reach the network; `FLEX_DEB=<path>` pins
     a different one. No release build carries it.
   - To also produce an injected `.ipa`, place a decrypted Facebook `.ipa` at
     `test/com.facebook.Facebook.ipa` before running (optional: set `BUNDLE_ID=com.example.id`
     to install alongside the stock app; the tweak is bundle-id-agnostic).

   **What `build.py` does:**
   - Builds each variant into `packages/`:

     | Variant | Output |
     |---|---|
     | `rootless` | `Facebook-Plus-v<version>-rootless.deb` |
     | `rootfull` | `Facebook-Plus-v<version>-rootfull.deb` |
     | `roothide` | `Facebook-Plus-v<version>-roothide.deb` (jbroot-relative paths, arm64e) |
     | `trollfools` | `Facebook-Plus-v<version>-TrollFools.zip` (dylib + bundle) |

     A `--debug` build appends `-Debug` to every one of those names, and to the
     injected `.ipa`, so a build carrying the inspector cannot be handed out as
     a release by mistake. `FBPNotifyBridge.dylib` and `FBPShareBridge.dylib`
     keep their plain names in both: each extension loads its own by that name.

   - If a decrypted `.ipa` is present, injects the **rootless** build into it with
     `cyan` and writes `packages/Facebook-Plus-v<facebook-version>-rootless.ipa`.
     The same `cyan` run also:
     - builds every Safari web extension under `OpenInFacebookSafariExtension/`
       from source and injects the resulting `.appex` into the app's `PlugIns/`;
     - merges any custom app icons (`fbplus_*.png` in `resources/logo/`) into
       `CFBundleAlternateIcons`, preserving Facebook's native icons;
     - fakesigns every injected binary for sideloading;
     - builds `FBPNotifyBridge/src` and adds the resulting dylib to the app's
       `NotificationServiceExtension.appex` (see
       [below](#-notifications-on-sideloaded-builds)), and `FBPShareBridge/src`
       into `ShareExtension.appex`, without which the share sheet closes itself
       when Facebook is picked in it
       ([`FBPShareBridge/README.md`](FBPShareBridge/README.md));
       skip both with `NSE_BRIDGE=0 python3 build.py`.


<details>
<summary><b>Code Editor Setup</b></summary>

Theos does not emit a compilation database by default, causing editors to fail at finding the iOS SDK. Generate one with [`bear`](https://github.com/rizsotto/Bear):

```bash
make compile-commands
```

This writes a per-machine `.clangd` (with your theos path and SDK baked in) and a `compile_commands.json`. The database is produced with `bear parse-sh` from theos's own dry-run (`make -n`) rather than by intercepting the build, because macOS strips the interception mechanism (`DYLD_INSERT_LIBRARIES`) from the Xcode toolchain's Apple-signed clang, leaving a plain `bear -- make` empty. Re-run it after adding new source files. Note: Logos `.xm` files cannot be fully parsed by clang, so `.clangd` suppresses false diagnostics while ensuring they compile correctly.

</details>

---

## 🔔 Notifications on sideloaded builds

Facebook sends a sideloaded build a bare badge or a generic
*"You have a new notification"* for a like or a comment, and no client can change
what it sends. The tweak reads the text Facebook has already fetched and posts
the banner itself, so the real sentence arrives anyway, with the app in the
background or closed. What arrives while you are using the app is shown once you
put it down, unless you have already seen it in the notifications list.

Messenger messages and calls are a different path: those carry their text in the
push, and whether the extension can read them depends on your signing
certificate. How both work, what is confirmed on device, and what is still rough
is in **[`FBPNotifyBridge/README.md`](FBPNotifyBridge/README.md)**.

The **Notifications** page in the tweak's own settings runs the same checks on the
build you are holding: it names each entitlement the extension depends on, says which
ones are missing, and exports the result as JSON for a bug report.

---

## 🏗️ Project Architecture

```text
├── FBPNotifyBridge                # Slim dylib injected into NotificationServiceExtension.appex (session bridge)
├── FBPShareBridge                 # Slim dylib injected into ShareExtension.appex: the container and keychain
│                                  # redirects the share sheet needs, with no Substrate dependency (README inside)
├── Localizations                  # Translations (ar, bn, de, es, fr, hi, id, it, ja, ko, pl, pt-BR, ru, tr, vi, zh-Hans, zh-Hant)
├── OpenInFacebookSafariExtension  # Safari web extension built into PlugIns ("Open in Facebook")
├── resources                      # Assets (App icons, SVGs, and asset bundles)
│   ├── bundle                     # Compiled UI images and tweak resources
│   ├── fonts                      # Bundled custom fonts offered by the Fonts picker
│   ├── logo                       # Custom app-icons drop folder for build.py injection
│   └── svg                        # Source vector graphics
├── scripts                        # doctor.py: typecheck, link, prefs, lint, hook checks, and every locale
│                                  # held to Base, with the untranslated count said out loud
├── src                            # Tweak source code
│   ├── Core                       # Constructor, preferences, logging/diagnostics, fishhook submodule
│   ├── Features                   # All hooks & feature implementations:
│   │   ├── Ads                    # Feed, video, story & Marketplace ad removal (feed chokepoint + RN/GraphQL)
│   │   ├── AppChrome              # UI settings gesture (TabBar, Wordmark long-press & Settings Button)
│   │   ├── AppIcons               # Custom app-icon picker logic
│   │   ├── Audio                  # Audio-focus manager: passive playback leaves other apps' sound alone
│   │   ├── Cache                  # Scheduled automatic cache cleaner and manual cache sweep
│   │   ├── Calls                  # Incoming Call Blocker (PushKit & CallKit interceptors)
│   │   ├── Comments               # Affiliate/product banner, quick reaction strip, and the sort a post opens on
│   │   ├── Confirmation           # Opt-in confirmations for like/share/follow/friend (CK forwarder) & comment/post (swizzle)
│   │   ├── Downloads              # Quality picker, DASH manifest reader, two-stream fetch, lossless
│   │   │                          # mux, AV1/VP9->HEVC conversion, add-only Photos save, download manager
│   │   ├── FacebookPlus           # Preview paid subscriber benefits (client-side gate override)
│   │   ├── Feed                   # Feed-related hooks (suggestions, Reels, Stories removal, AI posts,
│   │   │                          # seen posts, and coming back where you left off)
│   │   ├── Fonts                  # Custom UI font replacement (Core Text registration + picker)
│   │   ├── HDR                    # Force SDR rendering app-wide (comprehensive EDR and headroom clamp)
│   │   ├── Language               # UI language override hooks
│   │   ├── Links                  # Open external links in default browser & inbound link bridge
│   │   ├── Marketplace            # Group & Page suggestion units cleared from Marketplace's Relay responses
│   │   ├── Notifications          # Newest-first sort that finds the date itself, full list, posting from the
│   │   │                          # list on a push, and the page that checks why push arrives generic
│   │   ├── OLED                   # True black dark mode that follows the iOS system appearance
│   │   ├── Privacy                # Telemetry gates, watch-history flush, and screenshot/screen-record
│   │   │                          # detection cut at the notification handover
│   │   ├── Onboarding             # Welcome screen controller
│   │   ├── Reels                  # Full Screen Reels (overlay, player chrome and tab bar, cinema fill),
│   │   │                          # picture-in-picture through Facebook's own controller, hide Recommended
│   │   │                          # card, keep the tab where it was left & Reels download
│   │   ├── Sidebar                # Left menu cleaner (hide Upgrades / Also from Meta, add tweak entry)
│   │   ├── Stories                # Story-related hooks (Ghost mode, auto-advance block, remove top stories tray)
│   │   └── Update                 # In-app update checker + update screen (GitHub Releases)
│   ├── PluginsInject              # Sideload compatibility layer (Keychain / App-Group / CloudKit), and a
│   │                              # mirror that carries the app's group defaults to its extension
│   ├── Settings                   # Dedicated full-screen Facebook Plus settings UI
│   └── UI                         # Shared UI components
│       ├── Alert                  # The tweak's own confirmation card (centred text, side-by-side buttons)
│       ├── Sheet                  # Detent & Presentation controllers
│       └── Toast                  # HUD / Progress pills (app-logo toast)
└── test                           # Decrypted input IPA and signing certificates
```

**Resilient Hooking:** Each hook dynamically verifies that its target class and selector exist before installation. If a Facebook update changes a specific class, only that single feature degrades safely without crashing the entire tweak. The settings gesture, for example, hooks both the classic tab bar and the new iOS 26 liquid-glass bars so long-press keeps working across iOS versions.

---

## 🗺️ Roadmap & Credits

Planned features and fixes are tracked in the **[issues](../../issues)**. The project's
provenance, third-party attributions, and credits are documented in
**[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)**. Contributions and
suggestions are welcome: open an issue or a pull request.

## 🔒 Security & Disclaimer

Please read **[SECURITY.md](SECURITY.md)** for our security policy, account safety guidelines, and disclaimer of warranty/liability. Use Facebook Plus at your own risk.

## ⚖️ License

This project is open-source and distributed under the terms of the **[GNU General Public License v3.0 (GPL-3.0)](LICENSE)**.
Please refer to the `LICENSE` file for more details.

---
<p align="center">
  <b>Copyright &copy; 2026 S. SHAJON</b>
</p>
