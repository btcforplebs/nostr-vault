# Nostr Vault debug build: steps for Guy

This is a **debug build**, not a release. It is the same app as 3.3.2 with three changes: the web app is not
minified and has source maps (stack traces show real function names and files), WebKit's inspector is on, and the
page's console is written to a file. Your vault's data is not touched.

## 1. Install

```sh
sha256sum -c @DEB@.sha256
sudo apt install ./@DEB@
```

Then quit the running copy, or your next start just wakes the old one: tray icon > **Quit window and tray**
(or `pkill -f nostr-vault-desktop`).

## 2. Start it from a terminal, with the window held open

The app normally gives up on a blank window after 45 s and restarts it in another drawing mode. This keeps it open
for 15 minutes so you can look at it:

```sh
rm -f ~/.config/nostr-vault-desktop/renderer.json   # forget "nothing worked last time", so the window opens
NV_PAINT_GIVE_UP_S=900 nostr-vault-desktop 2>&1 | tee ~/nv-debug-run1.txt
```

## 3. Find the function that spins (the JS stack)

1. As soon as the window opens, open **http://127.0.0.1:9222** in Firefox or Chromium on the same machine and
   click the Nostr Vault page. That is WebKit's inspector for the window (needs WebKitGTK 2.40 or newer).
2. **Sources** tab > the pause button. The **Call Stack** shows the looping function with its file and line from
   the source maps. Screenshot it, resume, pause again 2 or 3 times (a loop shows the same frames each time).
3. **Timelines** tab > record (JavaScript & Events) for about 10 s > stop > **Export**. Send the file.
4. **Console** tab: copy everything shown.

If the inspector page won't connect while it spins, try it again right after starting, before the spin begins,
then run `location.reload()` in its Console with Timelines recording.

Native stack instead (also useful): while it spins,

```sh
sudo apt install gdb
pid=$(pgrep -f WebKitWebProcess | head -1); top -H -b -n1 -p "$pid" | head -15
export DEBUGINFOD_URLS=https://debuginfod.ubuntu.com
sudo -E gdb -p "$pid" -batch -ex 'thread apply all bt 40' >~/nv-gdb.txt 2>&1
grep -o -m1 avx512f /proc/cpuinfo
```

## 4. Environment variables to try

One per run (quit the tray each time). Setting a drawing variable by hand stops the app's own drawing-mode
changes, so each run tests exactly one thing. Note whether the window draws and what `top` shows for
WebKitWebProcess.

```sh
JSC_useJIT=0 JSC_useRegExpJIT=0 NV_PAINT_GIVE_UP_S=900 nostr-vault-desktop      # JavaScript's JIT off
LP_NATIVE_VECTOR_WIDTH=256 NV_PAINT_GIVE_UP_S=900 nostr-vault-desktop          # software GPU without AVX-512
WEBKIT_DISABLE_COMPOSITING_MODE=1 NV_PAINT_GIVE_UP_S=900 nostr-vault-desktop   # no GPU compositing
WEBKIT_DISABLE_DMABUF_RENDERER=1 NV_PAINT_GIVE_UP_S=900 nostr-vault-desktop    # no DMA-BUF
```

## 5. What to send back

- `~/.cache/nostr-vault-desktop/window.log` (every drawing-mode step the app took, the spin check, and one
  "debug build" line per start with the WebKitGTK version and the variables set)
- `~/.cache/nostr-vault-desktop/console.log` (the page's console, when started from the menu) and the
  `~/nv-debug-run*.txt` files
- the inspector screenshots and Timeline export, `~/nv-gdb.txt`
- `dpkg -l | grep -E 'webkit2gtk|javascriptcore'`

## 6. Going back

Any normal Nostr Vault release newer than 3.3.2 installs over this one by itself. To go back now, install the
3.3.2 .deb from the releases page with `sudo apt install --allow-downgrades ./nostr-vault_3.3.2+8279_amd64.deb`.
