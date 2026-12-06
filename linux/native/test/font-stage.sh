# window-test.sh's "fonts" stage (sourced by it; uses its start, stop, shot, drawn, ok, no, webproc, wenv): a page
# that spins before it draws because the computer has a huge font set (Guy's Radeon 780M Zorin box, WebKitGTK 2.52.6,
# 2026-12-06: the web process's main thread in FcPatternGetString / strcmp during its first layout). WebKitGTK's Skia
# font manager lists every family name with a linear search per name (quadratic). The root half of window-test.sh
# writes huge-fonts.py's set (NV_WT_FONTS fonts x NV_WT_FONT_NAMES names) into the system's fonts and takes it out
# after. Before setup: the setup page is the window's page, and it spins like any other. nv_paint.py + nv_fonts.py must:
#   1. notice the spin, start over with the window's own small font set (FONTCONFIG_FILE in its web process), draw,
#      and remember it for this WebKitGTK version. A copy without the font step (the control: master's ladder) never
#      draws its page.
#   2. on the next start, use the small set from the first try, and draw without starting over.
# The "fontcache" stage (same file): a bad shared fontconfig cache in ~/.cache/fontconfig (Logen's box, 2026-12-06)
# must not hang the window: it draws on its first try on its own cache, and the user's cache is left as it was.
G=15
RJ=$HOME/.config/nostr-vault-desktop/renderer.json
CACHE=$HOME/.cache/nostr-vault-desktop
SHARE_DIR=${NV_DESKTOP_SHARE:-/usr/share/nostr-vault/desktop}
fresh() { rm -rf "$RJ" "$CACHE" "$CACHE".bak-* "$HOME/.local/share/nostr-vault-desktop"*; }
waitlog() { for i in $(seq 1 "$3"); do grep -q "$2" "$1" 2>/dev/null && return 0; sleep 1; done; return 1; }
secs() { echo $(( $(date +%s) - $1 )); }
fcsum() { find "$HOME/.cache/fontconfig" -type f -exec sha256sum {} + 2>/dev/null | sort | sha256sum | cut -c1-16; }

if [ "$STAGE" = fontcache ]; then
  # A bad shared cache: ~/.cache/fontconfig lists fonts that aren't there (the root half's phantom set). The window must
  # draw on its first try, its fontconfig on its own cache (nv_fonts.use_own_cache), and leave the user's cache as it
  # was. A copy that reads the shared caches (the control: master) hangs its page on it.
  ncache=$(ls "$HOME/.cache/fontconfig" 2>/dev/null | wc -l)
  names=$(fc-list : family 2>/dev/null | tr ',' '\n' | sort -u | wc -l)
  [ "$names" -gt 100000 ] && ok "control: the user's shared cache ($ncache files) makes fontconfig list $names family names, none of them on disk" \
    || no "control: the shared cache isn't bad: fontconfig lists $names family names ($ncache cache files)"
  if [ "${NV_WT_CONTROL:-1}" = 1 ]; then
    rm -rf "$RUN/share-sharedcache"; cp -r "$SHARE_DIR" "$RUN/share-sharedcache"
    sed -i 's/^    own_note = nv_fonts.use_own_cache() or ""/    own_note = ""/' "$RUN/share-sharedcache/nv_paint.py"
    if cmp -s "$SHARE_DIR/nv_paint.py" "$RUN/share-sharedcache/nv_paint.py"; then no "control: couldn't take the own cache out"; else
      fresh; t0=$(date +%s)
      start sharedcache env NV_DESKTOP_SHARE="$RUN/share-sharedcache" NV_PAINT_GIVE_UP_S=$G $CMD
      L="$OUT/$MODE-fontcache-sharedcache.log"
      if waitlog "$L" "starting over\|the window draws" $((G + 40)) && ! grep -q "the window draws" "$L"; then
        ok "control: on the shared cache (master) the first try never drew: $(grep -o 'busy [0-9]*% of a CPU' "$L" | head -1), started over after $(secs "$t0") s"
      else no "control: on the shared cache the first try drew, or never ended: this test can't tell"; tail -10 "$L"; fi
      stop
    fi
  fi
  before=$(fcsum)  # (after the control: master's window may write the shared cache itself)
  fresh; t0=$(date +%s)
  start owncache env NV_PAINT_GIVE_UP_S=$G $CMD
  L="$OUT/$MODE-fontcache-owncache.log"
  if waitlog "$L" "the window draws\|starting over" $((G + 40)) && grep -q "the window draws" "$L" && ! grep -q "starting over" "$L"; then
    ok "$MODE: with the bad shared cache the window draws on its first try, $(secs "$t0") s after it opened"
  else no "$MODE: the first try didn't draw"; grep -v "drawing check" "$L" | tail -10; fi
  grep -q "the window's own font cache" "$L" && ok "$MODE: $(grep -o "the window's own font cache ([^)]*)" "$L" | head -1)" \
    || no "$MODE: the log doesn't say it used its own font cache"
  drawn "$OUT/$MODE-fontcache-drawn.png" "$MODE: the window shows its page"
  f=$(wenv "$(webproc)" FONTCONFIG_FILE)
  [ "$f" = "$CACHE/fontconfig/own/fonts.conf" ] && ok "$MODE: its web process reads the window's own config ($f)" \
    || no "$MODE: its web process's FONTCONFIG_FILE is '$f'"
  grep -q "<cachedir>" "$CACHE/fontconfig/own/fonts.conf" && [ "$(grep -c "<cachedir>" "$CACHE/fontconfig/own/fonts.conf")" = 1 ] \
    && grep -q "<cachedir>$CACHE/fontconfig/own/cache</cachedir>" "$CACHE/fontconfig/own/fonts.conf" \
    && ok "$MODE: one cache folder in it, the window's own; $(ls "$CACHE/fontconfig/own/cache" | wc -l) cache files written there" \
    || no "$MODE: its config's cache folders: $(grep -o '<cachedir>[^<]*' "$CACHE/fontconfig/own/fonts.conf" | tr '\n' ' ')"
  stop
  [ "$(fcsum)" = "$before" ] && ok "$MODE: the user's own cache is untouched (~/.cache/fontconfig, $ncache files)" \
    || no "$MODE: the user's ~/.cache/fontconfig changed"
else
names=$(fc-list : family 2>/dev/null | tr ',' '\n' | sort -u | wc -l)
echo "fonts stage: $names distinct font family names on this system"

# 0. The control first (master's ladder: the font step taken out), so its numbers are the "before".
if [ "${NV_WT_CONTROL:-1}" = 1 ]; then
  rm -rf "$RUN/share-nofonts"; cp -r "$SHARE_DIR" "$RUN/share-nofonts"
  sed -i 's/^        if not nv_fonts.may():$/        if True:/' "$RUN/share-nofonts/nv_paint.py"
  if cmp -s "$SHARE_DIR/nv_paint.py" "$RUN/share-nofonts/nv_paint.py"; then no "control: couldn't take the font step out"; else
    fresh; t0=$(date +%s)
    start nofonts env NV_DESKTOP_SHARE="$RUN/share-nofonts" NV_PAINT_GIVE_UP_S=$G $CMD
    L="$OUT/$MODE-fonts-nofonts.log"
    waitlog "$L" "showing the browser page\|the window draws" $((G * 6 + 90))
    if grep -q "the window draws" "$L"; then
      no "control: without the font step the page drew after $(secs "$t0") s: this test can't tell"
    elif grep -q "showing the browser page" "$L"; then
      ok "control: without the font step (master) the page never drew; after $(secs "$t0") s and $(grep -c "starting over" "$L") new tries ($(grep -o "starting over with [^,(]*" "$L" | sort -u | tr '\n' ';')) it gave up to the browser page"
    else no "control: without the font step the window neither drew nor gave up in $(secs "$t0") s"; tail -15 "$L"; fi
    grep -q "the page spins" "$L" && ok "control: the spin was seen (web process busy without answering)" \
      || no "control: the spin was never seen: $(grep -o 'web process cpu=[0-9]*%' "$L" | tail -3 | tr '\n' ' ')"
    stop
  fi
fi

# 1. The font step: the small font set, the same drawing mode, and it draws.
fresh; t0=$(date +%s)
start fonts env NV_PAINT_GIVE_UP_S=$G $CMD
L="$OUT/$MODE-fonts-fonts.log"
if waitlog "$L" "starting over with its own small font set" $((G + 40)); then
  ok "$MODE: a page that spins in the font list is noticed after $(secs "$t0") s: $(grep -o 'busy [0-9]*% of a CPU' "$L" | head -1)"
else no "$MODE: the window never started over with its own small font set"; tail -20 "$L"; fi
if waitlog "$L" "it draws with the window's own small font set" $((G + 30)); then
  ok "$MODE: then its page answers and draws, $(secs "$t0") s after the window opened"
else no "$MODE: the page never drew with the small font set"; tail -20 "$L"; fi
drawn "$OUT/$MODE-fonts-1-drawn.png" "$MODE: the window shows its page"
w=$(webproc); f=$(wenv "$w" FONTCONFIG_FILE)
[ "$f" = "$CACHE/fontconfig/fonts.conf" ] && ok "$MODE: its web process reads the small set ($f)" \
  || no "$MODE: its web process's FONTCONFIG_FILE is '$f'"
n=$(ls "$CACHE/fontconfig/fonts" 2>/dev/null | wc -l)
[ "$n" -gt 0 ] && ok "$MODE: the small set has $n font files: $(ls "$CACHE/fontconfig/fonts" | sed 's/^[0-9]*-//' | head -5 | tr '\n' ' ')" \
  || no "$MODE: the small set has no fonts"
grep -q "trying the window again with mode\|moved WebKit's cache aside" "$L" && no "$MODE: it went down the ladder too" \
  || ok "$MODE: nothing else moved: same drawing mode, cache kept"
grep -q '"fonts"' "$RJ" 2>/dev/null && grep -q "remembered: the small font set stays on" "$L" \
  && ok "$MODE: remembered for this WebKitGTK version ($(grep -o '"fonts": "[^"]*"' "$RJ"))" || no "$MODE: not remembered: $(cat "$RJ" 2>/dev/null)"
stop

# 2. The next start: the small set from the first try.
t0=$(date +%s)
start fonts2 env NV_PAINT_GIVE_UP_S=$G $CMD
L="$OUT/$MODE-fonts-fonts2.log"
if waitlog "$L" "the window draws" $((G + 10)); then
  ok "$MODE: next start draws at once with the small set ($(secs "$t0") s)"
else no "$MODE: next start didn't draw within $((G + 10)) s"; tail -20 "$L"; fi
grep -q "starting over" "$L" && no "$MODE: next start started over: $(grep "starting over" "$L" | head -1)" \
  || ok "$MODE: next start didn't need to start over"
stop; fresh
fi
