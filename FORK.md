# alexjamesgodfrey/BookPlayer: what this fork changes

This is a personal fork of [TortugaPower/BookPlayer](https://github.com/TortugaPower/BookPlayer) (GPL-3.0).
Branch `abs-progress-readback` adds one feature on top of upstream `develop`: **BookPlayer reads your
listening position back from Audiobookshelf (ABS)**. Upstream only pushes progress to a media server and
never reads it back (upstream PR #1586, issue #1423). So after you read on another device, or a sync
service such as BookBridge writes your e-reader's position to ABS, BookPlayer still starts at its old spot.
This fork fixes that.

## What it does

For a book linked to an ABS server (imported with **Stream**, or any book whose chapters carry an ABS
link, with that server saved under Media Servers on this phone):

- **When you press play** (or autoplay moves to the next book), BookPlayer asks
  `GET /api/me/progress/<libraryItemId>` on the book's server. It sends the saved connection's bearer token
  and custom headers. This runs alongside upstream's own BookPlayer-cloud check, and both together wait at
  most 2 s. If the server's position is a newer play, BookPlayer seeks there before audio starts. If the
  BookPlayer cloud also has a newer play, the more recent of the two wins.
- **When a book loads without playing** (the last book at app launch, or a book opened paused) and **when
  the app comes back to the foreground with the book paused**, the same check runs in the background. A
  newer spot moves the paused player there, so the next play starts from it.

The decision (`ExternalProgressReadback.position` in `Shared/Integrations/MediaServerProgress.swift`):

| Server says | Result |
|---|---|
| `lastUpdate` newer than this device's last position change, and more than 5 s away from the current spot | seek to the server's `currentTime` |
| `lastUpdate` older, or within 1 s of this device's own last change (BookPlayer's own push read back) | stay |
| newer, but within 5 s of the current spot | stay |
| audio is playing on this device | never moves |
| `isFinished: true`, `currentTime` 0, or past this copy's end | stay |
| podcast episode entry, 404 (never listened), 401/403/5xx, timeout, non-JSON (proxy login page) | stay |

"This device's last position change" is tracked by `PlayerManager.localProgressDate`. It is set from the
book's saved `lastPlayDate` when the book loads, and updated only when playback or a seek actually moves the
position. Upstream stamps `lastPlayDate` on every time update, even one that doesn't move the position (a
paused player reporting the restored spot), and that would hide a newer spot from the server.

A move works like a seek: it leaves the usual "skip" bookmark at the spot it left, so you can jump back.
The new position is then pushed to ABS as normal. An answer that arrives after playback has started is
ignored.

## On by default: streaming without a BookPlayer account

A build signed with your own Apple team **can't sign in to the BookPlayer account or buy its
subscription**. Sign in with Apple and Google tokens are issued for your bundle ID, which BookPlayer's
backend doesn't accept, and passkeys are tied to `bookplayer.app`. Upstream allows streaming from media
servers only for signed-in, paying accounts (`AccountService.hasStreamingEnabled()`). Without it, an ABS
import is a plain download with **no link to the server**, so neither upstream's progress push nor this
fork's read-back ever runs.

So the fork adds a build setting, **`BP_FORK_STREAMING_WITHOUT_ACCOUNT`**, and turns it **on by default**
for Debug and Release: `YES` in `Debug.template.xcconfig` and `Release.xcconfig`, and as a project-level
default in `project.pbxproj`, so a `Debug.xcconfig` copied from an older template that lacks the key is
still on. With `YES`, your build streams from your own media servers without the account. It affects
nothing else: BookPlayer cloud sync and uploads are still checked by BookPlayer's server. Set it to `NO`
in your `Debug.xcconfig` / `Release.xcconfig` to require the account as upstream does.

## Files changed

- `Shared/Integrations/MediaServerProgress.swift` (new): `ExternalProgress`,
  `AudiobookShelfProgressReader` (HTTP, same pattern as `AudiobookShelfStreamLookup`) and
  `ExternalProgressReadback` (the decision).
- `Shared/Player/PlayerManager.swift`: the play-time check also asks the ABS server
  (`mediaServerPlay`, `NewerPlay`); `checkMediaServerProgress()` for paused books; `localProgressDate`.
- `BookPlayer/SceneDelegate.swift`: `sceneWillEnterForeground` calls `checkMediaServerProgress()`.
- `Shared/Integrations/MediaServerStreams.swift`: `AudiobookShelfStreamLookup.withTimeout` is now
  internal instead of private, so the reader can reuse it.
- `Shared/Services/Account/AccountService.swift`, `BookPlayer/Info.plist`,
  `BuildConfiguration/Debug.template.xcconfig`, `BuildConfiguration/Release.xcconfig`, and the
  project-level build settings in `project.pbxproj`: the flag above, on by default.
- `BookPlayer.xcodeproj/project.pbxproj`: the two new files. `MediaServerProgress.swift` is in both
  `BookPlayerKit` and `BookPlayerWatchKit`; the watch saves no media-server connections, so the check is a
  no-op there.
- Tests: `BookPlayerTests/MediaServerIntegration/MediaServerProgressTests.swift` (new: the decision table
  and the reader), and read-back scenarios in `BookPlayerTests/PlayerManagerCharacterizationTests.swift`.
  `PlayerManagerTests` streaming managers get a stub reader.
- `ci/build-and-test.yml`: upstream's CI, triggered for this branch and on demand. It sits outside
  `.github/workflows/` (see "CI" below).

Matching a book to a server reuses upstream's resolution (`ExternalStreamResolver` →
`IntegrationHostResolver`, by the resource's `hostId` = the server's canonical URL). The check only runs
for a book whose chapters got a `StreamLookup`, which means a saved connection matched its host.
Jellyfin isn't covered.

## Building and installing on your iPhone

You need a Mac with **Xcode 27.1** (upstream requires it: the code uses iOS 27.1 SDK APIs), an iPhone
on iOS 26 or later, and a **paid Apple Developer Program team**. A free Personal Team can't sign the
App Groups / iCloud / Siri / Sign in with Apple capabilities this app declares.

### 1. Get the code

```sh
git clone https://github.com/alexjamesgodfrey/BookPlayer.git
cd BookPlayer
git checkout abs-progress-readback
cp BuildConfiguration/Debug.template.xcconfig BuildConfiguration/Debug.xcconfig
```

`Debug.xcconfig` is gitignored, so your team ID stays out of git.

### 2. Edit `BuildConfiguration/Debug.xcconfig`

```
DEVELOPMENT_TEAM = ABCDE12345                  // your Team ID (developer.apple.com → Membership)
BP_ENTITLEMENTS = BookPlayer-NoCarPlay          // keep: the CarPlay variant needs Apple's approval
BP_BUNDLE_IDENTIFIER = com.alexgodfrey.bookplayer   // any reverse-DNS ID you own; NOT com.tortugapower.*
BP_PROVISIONING_MAIN =                          // leave all BP_PROVISIONING_* empty (automatic signing)
BP_SENTRY_DSN = replace.me                      // leave: no crash reporting to anyone
BP_REVENUECAT_KEY = replace.me                  // leave: purchases won't work, nothing else needs it
BP_API_SCHEME = http
BP_API_DOMAIN = replace.me                      // leave: BookPlayer cloud account/sync is unavailable
BP_FORK_STREAMING_WITHOUT_ACCOUNT = YES         // keep (the default): needed for ABS streaming, push and read-back
```

`BP_BUNDLE_IDENTIFIER` sets every identifier the build registers:

| Target | Bundle ID | Entitlements file |
|---|---|---|
| `BookPlayer` (app) | `<id>` | `BookPlayer/BookPlayer-NoCarPlay.entitlements` |
| `BookPlayerWidgetsPhone` | `<id>.BookPlayerWidgetUI` | `BookPlayerWidgets/BookPlayerWidgets.entitlements` |
| `BookPlayerShareExtension` | `<id>.BookPlayerShareExtension` | `BookPlayerShareExtension/BookPlayerShareExtension.entitlements` |
| `BookPlayerWatch` (watch app) | `<id>.watchkitapp` | `BookPlayerWatch/BookPlayerWatch.entitlements` |
| `BookPlayerWidgetsWatch` | `<id>.watchkitapp.widgets` | `BookPlayerWidgets/BookPlayerWidgets.entitlements` |

Plus App Group `group.<id>.files` (app, both widgets, share extension, watch app; the code builds the
same name from `BP_BUNDLE_IDENTIFIER`, so nothing else needs editing) and iCloud container `iCloud.<id>`
(app only). `BookPlayerKit`/`BookPlayerWatchKit` (`com.tortugapower.*`) are embedded frameworks: they are
re-signed when copied and need no App ID. Ignore the test bundles unless you run tests on a device.

The other keys (`BP_HARDCOVER_CLIENT_ID`, `BP_GOOGLE_CLIENT_ID`) can stay empty. Hardcover and Google
sign-in then fail, but the app still launches. With the RevenueCat and Sentry placeholders, the SDKs start
with invalid credentials and their requests fail. To be safe, also turn crash reports off in the app's
Settings (no build of this fork has been run on a device yet; it has run in the iOS Simulator, see "Verified").

### 3. Signing in Xcode

Open `BookPlayer.xcodeproj` and wait for Swift Package Manager to resolve. Every target is set to **manual**
signing with named provisioning profiles, so switch these five targets to automatic signing. For each:
select the project → target → **Signing & Capabilities** → **All** → check **Automatically manage signing**
→ **Team**: your team.

1. `BookPlayer`
2. `BookPlayerWidgetsPhone`
3. `BookPlayerShareExtension`
4. `BookPlayerWatch`
5. `BookPlayerWidgetsWatch`

Then check the capabilities Xcode shows on each:

- **App Groups**: `group.<id>.files` must be ticked (not red) on all five. If it's missing or red, click
  `+` and add exactly `group.<id>.files`, then the refresh button.
- **iCloud** (app): Documents with container `iCloud.<id>`. The code doesn't use iCloud. If it fails
  to provision, remove the capability (delete the `com.apple.developer.icloud-*` and `ubiquity-*` keys
  from `BookPlayer-NoCarPlay.entitlements`).
- **Siri** and **Sign in with Apple** (app, and Sign in with Apple on the watch): fine on a paid team.
  You can't use Sign in with Apple here anyway, so remove it if it gets in the way.

From the command line instead of the checkboxes (Xcode must be signed in to your Apple ID under
**Settings → Accounts**, and that session must be current; an expired one fails with "The login details
for account … were rejected" and Xcode falls back to the wildcard profile, which has none of these
capabilities):

```sh
xcodebuild -scheme BookPlayer -configuration Debug -destination "generic/platform=iOS" \
  -allowProvisioningUpdates CODE_SIGN_STYLE=Automatic build
```

No Apple Watch? You can leave the watch targets signed (step 3 covers them). Or drop them: `BookPlayer`
target → **Build Phases** → **Embed Watch Content** → remove `BookPlayerWatch.app`, and remove it from
**Target Dependencies**.

CarPlay: the CarPlay entitlement (`com.apple.developer.carplay-audio`) needs Apple's approval
(developer.apple.com/contact/carplay). Without it the app doesn't appear on the CarPlay screen. Audio over
Bluetooth or USB and the car's Now Playing controls still work. If Apple grants it, add
`com.apple.developer.carplay-audio` = YES to `BookPlayer-NoCarPlay.entitlements`. Don't switch to
`BookPlayer.entitlements`: it also carries `webcredentials:bookplayer.app` and the deprecated
`playable-content`.

### 4. Run on the phone

1. Plug in the iPhone (or pair it over Wi-Fi), trust the Mac, and turn on **Settings → Privacy & Security
   → Developer Mode** (the phone restarts).
2. Scheme **BookPlayer**, destination your iPhone, **Product → Run** (Debug configuration, which reads
   `Debug.xcconfig`). Xcode registers the device and IDs and installs the app.
3. A paid team's development profile lasts a year. Run again from Xcode before it expires.

It installs alongside the App Store BookPlayer as a separate app with its own library. Nothing carries
over. In the new app: **Library → Media Servers → Audiobookshelf**, add your server and sign in, then
import books with **Stream**. Streamed books are linked, so they push progress and now read it back.
Books you downloaded before linking are plain files without a server link, and don't sync.

## Verified (2026-12-13, Xcode 27.2, iOS 27.2 Simulator)

- `build-for-testing` (scheme `BookPlayer`, Debug, iPhone 17 simulator) succeeds, and the `Unit Tests` plan
  (`-only-testing:BookPlayerTests`) passes: 1268 tests, 0 failures, none skipped, including
  `MediaServerProgressTests` (17) and the read-back cases in `PlayerManagerCharacterizationTests`.
- A Debug build for `generic/platform=iOS` (app, extensions, watch app) compiles and links with
  `CODE_SIGNING_ALLOWED=NO`. A signed device build hasn't been run yet.
- End to end in the simulator, against a real Audiobookshelf 2.39.0 server: sign in under Media Servers,
  import with **Stream**, then with the server's position changed through `PATCH /api/me/progress/<id>`:
  - pressing play on a never-played book started at the server's spot instead of 0:00
  - a paused book moved to a newer server spot when the app came back to the foreground
  - on a cold launch, the last book loaded paused at the newer server spot
  - pressing play on a book with local history moved to the newer server spot
  - an older server spot (`lastUpdate` an hour back) didn't move the book; neither did a newer one while
    audio was playing
  - BookPlayer's own pushes reached the server (`currentTime` matched the player after pause and seek)

**Audiobookshelf stores BookPlayer's `lastUpdate` shifted by the server's UTC offset** when its process
doesn't run in UTC (here `TZ=America/Los_Angeles`: 8 hours early). ABS writes a client-supplied
`lastUpdate` with a raw SQL `UPDATE` that serializes the date in local time, while its normal saves use
UTC (`server/models/MediaProgress.js`, `applyProgressUpdate`). Upstream BookPlayer sends `lastUpdate`
with every push. The read-back isn't affected: an entry that reads older is treated as this device's own.
But anything that compares ABS's `lastUpdate` across devices, such as a sync service deciding whether the
e-reader or the audiobook is newer, sees BookPlayer's listening as hours older than it was. Run ABS with
`TZ=UTC` (or `Etc/UTC`) to avoid it.

## CI

GitHub's CI hasn't run on the fork:

- GitHub turns off every inherited workflow on a new fork until its owner clicks **"I understand my
  workflows, go ahead and enable them"** on the fork's Actions tab. No REST API does this: the fork's
  workflow list is empty and `PUT /actions/workflows/ci.yml/enable` returns 404.
- Even once enabled, upstream's `ci.yml` runs only on pushes to `main`/`develop` and on pull requests
  into `develop`. It has no manual trigger.
- The `gh` token that pushed this branch has no `workflow` scope, so it couldn't push a workflow that
  runs on this branch.

`ci/build-and-test.yml` is upstream's CI (runner `xcode-27`, Xcode 27.1, build-for-testing then the
`Unit Tests` plan on an iPhone 17 simulator), set to run on pushes to this branch and on demand. To use
it:

1. Open https://github.com/alexjamesgodfrey/BookPlayer/actions and enable workflows.
2. Then:

```sh
gh auth refresh -s workflow
git mv ci/build-and-test.yml .github/workflows/fork-build-and-test.yml
git commit -m "ci: run the fork's build and tests" && git push   # the push starts a run
gh run watch                                                        # or: gh workflow run "Fork CI" --ref abs-progress-readback
```

Or build in Xcode on a Mac: **Product → Test** (⌘U) with the `BookPlayer` scheme runs the same unit tests.
From the command line (as verified above):

```sh
cp BuildConfiguration/Debug.template.xcconfig BuildConfiguration/Debug.xcconfig
xcodebuild -scheme BookPlayer -configuration Debug -destination "platform=iOS Simulator,name=iPhone 17" build-for-testing
xcodebuild -scheme BookPlayer -configuration Debug -testPlan "Unit Tests" -only-testing:BookPlayerTests \
  -destination "platform=iOS Simulator,name=iPhone 17" test-without-building
```

## Keeping up with upstream

```sh
git remote add upstream https://github.com/TortugaPower/BookPlayer.git
git fetch upstream
git rebase upstream/develop        # on abs-progress-readback
```

Conflicts are most likely in `PlayerManager.prepareForPlayback` / `moveToNewerPlay`, which upstream
touches often.
