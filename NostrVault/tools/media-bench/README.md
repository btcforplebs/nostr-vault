# Android media bench

Measures how many bytes of photos, avatars and video the Android app downloads, and how fast media appears, on four screens:

- the feed;
- your own profile;
- the profile's Media grid;
- a group chat with videos.

Run it before and after a media change; `compare.mjs` puts the results side by side. Plan and BEFORE findings: `RESEARCH/NV_MEDIA_ENGINE_ANDROID_PLAN_2026_12_12.md` in the agents' nest. Shared rules: `docs/media-engine-rules.md`.

Nothing is published anywhere:

- the account is a throwaway watch-only npub;
- all notes live in local relays;
- the media links are public files that are only read.

## Files

| File | What |
|---|---|
| `fixture.json` | Throwaway keys and a fixed content plan: 600 feed notes from 30 follows, 40 own notes, and a NIP-29 group with 30 messages. Made once by `gen-fixture.mjs`; don't regenerate it, or before/after stop being comparable. |
| `pool_*.txt` | Media links: 131 public Blossom/nostr.build photos, 46 avatars, and 4 samplelib MP4s (`moov` atom at the end, like most phone uploads). Notes carry imeta `url m size dim`. |
| `seed.mjs` | Signs the fixture fresh and loads it into a stand-in public relay (`nak serve` :10547), the phone's relay, and relay29 (:2929). |
| `proxy.mjs` | CONNECT proxy for the emulator (`-http-proxy`). It logs TLS SNI and bytes per connection. |
| `run.mjs` | One run: setup, then four scenarios from a cold media cache, then a per-phase summary. `--reanalyse <dir>` recomputes a saved run. |
| `compare.mjs` | Median and range of several runs, with before and after side by side. |
| `before/` | BEFORE runs on release/v3.5 bbc68a1af: three on Wi-Fi and three with Data Saver on (`compare.md`). |
| `after/` | AFTER runs on release/v3.5 abb5f4cd2 (media engine P1-P6), same AVD and fixture; `compare-wifi.md` and `compare-datasaver.md` put them beside BEFORE. |

## Run

```bash
B=/private/tmp/nv-media-bench; rm -rf $B; cp -R NostrVault/tools/media-bench $B
cd $B && npm i nostr-tools@2 ws

# relay29: in-memory NIP-29 relay. Widen its 60 s "too old" check so hour-old messages load.
git clone --depth 1 https://github.com/fiatjaf/relay29 /private/tmp/relay29-src
sed -i '' 's/PreventTimestampsInThePast(60\*time.Second)/PreventTimestampsInThePast(30*24*time.Hour)/' /private/tmp/relay29-src/examples/basic-khatru/main.go
(cd /private/tmp/relay29-src/examples/basic-khatru && GOFLAGS=-mod=mod go build -o $B/relay29 .)

# AVD: API 35 google_apis arm64, 1080x2400 at 420 dpi, 4 GB RAM, 6 GB data, audio off
node proxy.mjs 8877 $B/proxy.jsonl &
emulator -avd <avd> -no-audio -no-snapshot -http-proxy http://127.0.0.1:8877 -port 5580 &
adb -s emulator-5580 shell 'svc wifi enable; cmd wifi connect-network AndroidWifi open'
# Google Play pulls about 170 MB of updates on Wi-Fi, and the load makes the app ANR.
# Turn it off on the throwaway AVD after every boot (NV doesn't use Play services):
for p in com.android.vending com.google.android.gms com.google.android.googlequicksearchbox; do
  adb -s emulator-5580 shell pm disable-user --user 0 $p; done

# Debug APK, arm64 only, speed-compiled
./gradlew :app:assembleDebug -Pandroid.injected.build.abi=arm64-v8a
adb -s emulator-5580 install -t app/build/intermediates/apk/debug/app-arm64-v8a-debug.apk
adb -s emulator-5580 shell cmd package compile -m speed -f com.nostrvault.app
adb -s emulator-5580 shell monkey -p com.nostrvault.app -c android.intent.category.LAUNCHER 1   # creates its config once

for i in 1 2 3; do
  node run.mjs --label after-wifi      --net wifi              --proxy-log $B/proxy.jsonl --relay29 $B/relay29 --out $B/runs/after-wifi-$i
  node run.mjs --label after-datasaver --net wifi --data-saver --proxy-log $B/proxy.jsonl --relay29 $B/relay29 --out $B/runs/after-datasaver-$i
done
node compare.mjs before:before/before-wifi-1,before/before-wifi-2,before/before-wifi-3 \
                 after:runs/after-wifi-1,runs/after-wifi-2,runs/after-wifi-3
```

## Know before you trust a number

- **Taps use fixed coordinates** for this AVD (`UI` in `run.mjs`), because the app is never idle long enough for `uiautomator dump`. Look at the stills in each run folder. If `summary.md` lists an `anr` or `relaunch` and a scenario moved no media bytes after its tap, the tap missed: rerun that scenario with `--scenarios <name>`.
- **Follows' avatars never load.** The app asks only `wss://` relays for profiles, so the fixture's follows show fallback art. This is the same before and after.
- **Background jobs stop at 2 hours** under an agent harness. Restart the proxy and emulator before a long batch.
