# Feed top bar UI test (iPhone)

Checks that the feed's top pills sit on the screen edges on every feed type,
open and folded (scrolled): the feed picker on the left, the filter pill (or
the lone layout circle, folded) on the right. Logen 2026-11-08: the right
pill landed about 3/4 across on some feeds while it lived in the system
navigation bar's trailing slot.

The app has no test bundle, so this is its own small project that drives the
installed app by bundle id.

```sh
# 1. Build the app for a simulator and install it (one sim, delete it after).
SIM=$(xcrun simctl create feed-topbar com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro com.apple.CoreSimulator.SimRuntime.iOS-27-0)
xcrun simctl boot $SIM
xcodebuild -project HavenApp/HavenApp.xcodeproj -scheme HavenApp-iOS \
  -destination "platform=iOS Simulator,id=$SIM" -derivedDataPath /tmp/topbar-dd build
xcrun simctl install $SIM /tmp/topbar-dd/Build/Products/Debug-iphonesimulator/HavenApp-iOS.app

# 2. Run the test (xcodegen makes the project from project.yml).
cd HavenApp/FeedTopBarUITests && xcodegen generate
xcodebuild test -project FeedTopBarUITests.xcodeproj -scheme UIT \
  -destination "platform=iOS Simulator,id=$SIM" -derivedDataPath /tmp/topbar-uit-dd

xcrun simctl delete $SIM
```

A fresh install is set up read-only with a public npub (no key: nothing can
be posted). Override it with `TEST_RUNNER_TOPBAR_NPUB`. Screenshots of each
state go to `TEST_RUNNER_TOPBAR_SHOTS` when set, and `TEST_RUNNER_TOPBAR_FEEDS`
(comma separated, e.g. `Following,Catch Up`) checks only those feeds.

## End-of-list footer (iPhone + Mac)

`FeedEndOfListTests` (iPhone, scheme `UIT`) checks the footer under the last
note of Popular and that it never draws on Home (Following). Popular can be
slow to fill on a fresh sim, so the test keeps reopening it for up to 15
minutes. (Not Underrated: it needs the trust graph and can stay empty on a
read-only sim, which correctly shows its empty state and no footer.) Run it alone with `-only-testing:UIT/FeedEndOfListTests`.

`FeedEndOfListMacTests` (scheme `UITMac`) is its Mac twin. It needs Automation
Mode (`automationmodetool`, asks for an admin password once) and a Mac app
already set up with a TEST account: a Mac app's data lives in its container,
so never run it on a Mac that holds a real account. Point it at another
build with `TEST_RUNNER_MAC_APP_BUNDLE_ID`.

```sh
xcodebuild test -project FeedTopBarUITests.xcodeproj -scheme UITMac \
  -destination 'platform=macOS' -derivedDataPath /tmp/feed-uit-mac-dd
```

## Sign-in QR (iPhone)

`SignInQRTests` (scheme `UIT`) needs a FRESH install: it taps "Bring an
account", "Use a signer app" and "Show a code for another device", and checks
the nostrconnect:// QR is on screen while the app stays in front (no jump to
Clave), then that Cancel goes back. Nothing is signed or posted. Run it alone
with `-only-testing:UIT/SignInQRTests`; `TEST_RUNNER_SIGNIN_SHOTS=<dir>` saves
a screenshot.

## Profile kind tabs (iPhone)

`ProfileTabsTests` (scheme `UIT`) opens your own profile and checks the kind
tabs: Notes, Media and Replies on the bar, a fourth "More" button that lists
the rest (Reposts, Tagged, …), and that picking one from the list puts it in
the fourth slot, selected. Pass a throwaway npub as `TEST_RUNNER_TOPBAR_NPUB`.
Run it alone with `-only-testing:UIT/ProfileTabsTests`.

## Lightning address from the wallet link (iPhone)

`WalletLightningAddressTests` (scheme `UIT`) checks the M10 offer on the
linked wallet card: "Receive zaps in this wallet?", Use it, and Not now. It
needs a THROWAWAY signing account set in `config.json` (launch once, quit, then set `ownerNsec`, `ownerNpub`,
`activeAccountNpub` and the `hasCompleted…`/`hasSeen…`/`hasAccepted…` flags) with every relay list pointed at `wss://127.0.0.1:1` and
`nwcURI` = `nostr+walletconnect://<random hex>?relay=wss://127.0.0.1:1&secret=<hex>&lud16=me@zeuspay.com`.
No relay answers, so Use it stops at "Couldn't load your current profile"
and nothing is published. Run with `TEST_RUNNER_TOPBAR_LUD16=1` and
`-only-testing:UIT/WalletLightningAddressTests`.

`WalletLightningAddressCardTests` uses the same seed: the Lightning Address
field is on the Wallet screen (moved from Edit Profile, Logen 2026-12-14), a
bad address gets a hint and no Save, and Save stops at "Couldn't load your
current profile", so nothing is published.

## Open Zeus (iPhone)

`OpenZeusTests` (scheme `UIT`) pays a fake 1-sat invoice from Profile › Wallet ›
Send on a link tagged Zeus whose relay never answers, checks "Waiting for
Zeus…" with "Open Zeus" after 5 s, then leaves the app and comes back with the
pill still up. Use a THROWAWAY read-only npub (no key: nothing can be posted),
every relay list at `wss://127.0.0.1:1`, `nwcURI` =
`nostr+walletconnect://<wallet hex>?relay=ws://127.0.0.1:7787&secret=<hex>`
with a local relay on 7787 that answers OK/EOSE and never a 23195, and tag the
link Zeus: `xcrun simctl spawn $SIM defaults write com.havenapp.relay
nv.nwcWalletApp -dict wallet <wallet hex> app zeus`. The relay's log should
show the same 23194 id twice (sent, then re-sent on return). Run with
`TEST_RUNNER_TOPBAR_ZEUS=1` and `-only-testing:UIT/OpenZeusTests`.

## Clean taps (iPhone)

`FeedCleanTapTests` (scheme `UIT`) checks that a post opens only on a clean
tap (Logen 2026-12-13): a fling, then a finger that lands while the feed still
coasts (still or sliding 4pt) never opens a line, a 3-6pt slide on a still list
never opens one, and a still tap on a still list does. `TouchSynth.m` plays the
fling and the touch as one synthesized record (private XCTest
`XCSynthesizedEventRecord`), because XCUITest's own gestures wait for the list
to rest. `testThreadedLinkChipStillTaps` checks a threaded line's link chip
still opens its link, not the line. A Debug app logs every judged touch:

```sh
xcrun simctl spawn $SIM log show --last 5m --predicate 'category == "CleanTap"' --style compact
```

`down still=false` is a finger that landed on a moving list.

## Thread fold (iPhone)

`ThreadFoldTests` (scheme `UIT`) checks the threaded view's "Show fewer
replies": the folded card's first line stays on screen (it used to leave the
screen with the rows above it), and a reply opened in place that the fold
hides does not come back open on the next Show. It needs a live Following
feed with a thread of 6+ replies; the default read-only npub is a
well-followed one (override with `TEST_RUNNER_FOLD_NPUB`). With another Nostr
Vault sim running, give this one its own relay port first (set `relayPort` in
the app's `Application Support/Haven/config.json`; two sims can't share 3355).
`TEST_RUNNER_FOLD_SHOTS=<dir>` saves before/after screenshots. Run it alone
with `-only-testing:UIT/ThreadFoldTests`.

## Signer retry (iPhone)

`SignerRetryTests` (scheme `UIT`) checks that a post whose remote signer
missed the request is asked again quietly (Meshign thread e5c1199a step 3):
"Still trying your signer…" with Cancel, the post lands when the signer
answers late, and after Cancel a late answer is dropped (nothing posted).

Setup (one throwaway sim, local only):

1. `nak serve --hostname 127.0.0.1 --port 10561`, throwaway user and client
   keys, and a `config.json` with `signingMode: nip46`, the `nip46*` fields
   and `accountBunkerConfigs` (bunker relay `ws://127.0.0.1:10561`), copied to
   the app's `Library/Application Support/Haven/` before its first launch.
2. `python3 -I tools/signer_delay_proxy.py 10562 10561 45 /tmp/hold` and
   `nak bunker --sec <user> -k <client pub> ws://127.0.0.1:10562`: while
   `/tmp/hold` exists, the bunker gets each request at once but its answers
   reach the relay 45 s later, past the 30 s try deadline.
3. Relaunch the app (it logs in unheld), `touch /tmp/hold` once the composer
   is open (`composed.png` in the shots folder), then run with
   `TEST_RUNNER_SIGNRETRY_MODE=late` or `cancel`,
   `TEST_RUNNER_SIGNRETRY_TEXT=<unique>` and `TEST_RUNNER_SIGNRETRY_SHOTS=<dir>`.

Late: try 1's answer lands after try 2 went out; one note is posted (both
answers sign the same event id, the second is dropped). Cancel: the answer
arrives after Cancel; the composer keeps "Not Posted" and nothing is posted.
Count the bunker's `sign_event` answers and the notes on the profile.
