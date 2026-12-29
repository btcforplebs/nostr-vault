#!/bin/sh
# Window test: opens the desktop window on a headless display and fails if it draws a flat colour (a blank window).
# Run it on a throwaway machine (a CI runner or a container) with the package installed:
#   window-test.sh <x11|wayland> <setup|vault> <out dir>
#     setup  the vault has no owner yet: the window must draw its setup page
#     vault  the vault is set up and answers on its port: the window must draw the web app, then, after its page's
#            web process is killed, the "stopped drawing" page (and a copy of the window without that handler must
#            draw nothing, which shows this check can tell a blank window from a drawn one); then a page that crashes
#            on every load: the window must stop after two web processes and draw its own GTK crash page (a copy with
#            CRASH_LOOP_S = 0 must keep starting new ones, the control)
#     desk   the vault is set up: signed in as the owner (desk-probe.py, a stub signer), the window's desktop layout must
#            draw the phone's own screens, not the napplets: the box build turns them off (NV_DESK_NAPPLETS, Logen
#            2026-11-20). NV_WT_OWNER: the owner's pubkey hex. NV_WT_DESK_EXPECT=napplets checks the other way.
#     narrow (x11 only) the window asked for 600x700, a half-width tile on a 1280 px screen (narrow-probe.py), must
#            be 600 px wide or less, or the tile clips it; a copy with the old 800x640 minimum must not be (the control).
#     close  the vault is set up: closing the window (as its close button does, with a tray) must end WebKit's web and
#            network processes, and opening it again must work with the web app's storage (its sign-in) intact
#            (close-probe.py); hiding it instead (what close did before 2026-11-25) must leave them running (the
#            control). Then the installed window, closed with its Ctrl+W action over D-Bus: the same process must
#            start over as the tray alone (--tray, much less memory) and open again from the launcher.
#     paste  (x11 only) Ctrl+V, pressed with xdotool, into a text field in the window's own web view
#            (paste-probe.py): with an empty clipboard the window must survive, and with text on the clipboard the
#            text must arrive. Where WebKitGTK has the empty-clipboard crash (2.54.0, 2.54.1), a copy of the window
#            without its paste guard must crash on the same empty paste (the control); elsewhere the guard is off.
#            Needs xdotool and xclip. (X11, not Wayland: on headless sway, wtype's letters typed but its Ctrl+V
#            never pasted, with or without the guard, so it couldn't test a paste.)
#     leave  (x11 only) closing or quitting asks before a filled-in form is lost, and a page that hangs never keeps the
#            window open (leave-probe.py, a page of its own at the vault's origin). Needs xdotool.
#     alerts (x11 only) the tray's "something new" while the window is closed (alerts-probe.py, alerts-daemon.py)
#     shell  (x11 only) the window's ties to the desktop (shell-probe.py, a page of its own at the vault's origin): alerts
#            stay allowed in a window opened again after a close, a second download of a name keeps the first, the
#            page's count reaches the title and the tray, and a launch with a nostr: link opens it in the running window.
#            A window that doesn't hand the alert permission back must lose it (the control).
# The setup stage also prints the user agent the window's web view gives its pages to <out dir>/<mode>-ua.txt
# (ua-probe.py), and fails unless it carries the NostrVaultLinux word the web app's client tag reads.
# x11 runs Xvfb; wayland runs sway on its headless backend (software rendering). Each check is one screenshot in the
# out dir. As root it runs the window as a throwaway user (nvwt); as anyone else, as that user (a Flatpak test).
# NV_WT_CMD is how to start the window (default: nostr-vault-desktop). With NV_WT_CONTROL=0 it skips the copy without
# the handler (a Flatpak can't run a copy of its own script). NV_WT_PY and NV_WT_BIN are the Python and the window's
# script the user-agent probe runs with (defaults: python3 -I and the script NV_WT_CMD runs; a Flatpak's are inside it).
# Needs Xvfb or sway + grim, ImageMagick, dbus-run-session.
set -u
MODE=${1:-}; STAGE=${2:-}; OUT=${3:-}
CMD=${NV_WT_CMD:-nostr-vault-desktop}
MIN_COLOURS=${NV_WT_MIN_COLOURS:-64} # a drawn page has hundreds (anti-aliased text); a blank window has 1 or 2
case "$MODE.$STAGE" in x11.setup|x11.vault|x11.fonts|x11.fontcache|x11.blank|wayland.blank|x11.spin|wayland.spin|x11.paste|x11.desk|x11.narrow|x11.shell|x11.leave|x11.alerts|x11.close|wayland.setup|wayland.vault|wayland.desk|wayland.close) ;; *) echo "usage: $0 <x11|wayland> <setup|vault> <out dir>  (or: x11 paste <out dir>)" >&2; exit 2 ;; esac
[ -n "$OUT" ] || { echo "no out dir" >&2; exit 2; }

if [ "$(id -u)" = 0 ] && [ -z "${NV_WT_INNER:-}" ]; then
  id nvwt >/dev/null 2>&1 || useradd -m nvwt 2>/dev/null || adduser -D nvwt
  mkdir -p "$OUT" && chmod 777 "$OUT"
  cp "$0" /tmp/nvwt-window-test.sh && chmod 755 /tmp/nvwt-window-test.sh
  cp "$(dirname "$0")/ua-probe.py" /tmp/nvwt-ua-probe.py && chmod 644 /tmp/nvwt-ua-probe.py
  cp "$(dirname "$0")/paste-probe.py" /tmp/nvwt-paste-probe.py && chmod 644 /tmp/nvwt-paste-probe.py
  cp "$(dirname "$0")/desk-probe.py" /tmp/nvwt-desk-probe.py && chmod 644 /tmp/nvwt-desk-probe.py
  cp "$(dirname "$0")/narrow-probe.py" /tmp/nvwt-narrow-probe.py && chmod 644 /tmp/nvwt-narrow-probe.py
  cp "$(dirname "$0")/close-probe.py" /tmp/nvwt-close-probe.py && chmod 644 /tmp/nvwt-close-probe.py
  cp "$(dirname "$0")/shell-probe.py" /tmp/nvwt-shell-probe.py && chmod 644 /tmp/nvwt-shell-probe.py
  cp "$(dirname "$0")/leave-probe.py" /tmp/nvwt-leave-probe.py && chmod 644 /tmp/nvwt-leave-probe.py
  cp "$(dirname "$0")/alerts-probe.py" /tmp/nvwt-alerts-probe.py && cp "$(dirname "$0")/alerts-daemon.py" /tmp/nvwt-alerts-daemon.py && chmod 644 /tmp/nvwt-alerts-*.py
  cp "$(dirname "$0")/blank-stage.sh" /tmp/blank-stage.sh && chmod 644 /tmp/blank-stage.sh
  cp "$(dirname "$0")/spin-stage.sh" /tmp/spin-stage.sh && chmod 644 /tmp/spin-stage.sh
  cp "$(dirname "$0")/font-stage.sh" /tmp/font-stage.sh && chmod 644 /tmp/font-stage.sh
  cp "$(dirname "$0")/spin-server.py" /tmp/nvwt-spin-server.py && chmod 644 /tmp/nvwt-spin-server.py
  cp "$(dirname "$0")/safe-server.py" /tmp/nvwt-safe-server.py && chmod 644 /tmp/nvwt-safe-server.py
  if [ "$STAGE" = fontcache ]; then
    # font-stage.sh's bad shared cache: the throwaway user's own fontconfig cache (~/.cache/fontconfig) lists a huge
    # font set whose files are gone, its folder's time put back, so fontconfig still takes the cache as good: phantom
    # fonts, read from the cache alone (as Logen's corrupted cache files, 2026-12-06, which hung WebKit's page).
    FD=/usr/local/share/fonts/nv-wt-poison
    rm -rf "$FD"; python3 -I "$(dirname "$0")/huge-fonts.py" "$FD" "${NV_WT_FONTS:-4000}" "${NV_WT_FONT_NAMES:-120}" \
      || { echo "ABORT: couldn't write the font set"; exit 1; }
    touch -r "$FD" /tmp/nvwt-poison-ref; touch -r /usr/local/share/fonts /tmp/nvwt-poison-ref2
    rm -rf /home/nvwt/.cache/fontconfig
    runuser -u nvwt -- env HOME=/home/nvwt XDG_CACHE_HOME=/home/nvwt/.cache fc-cache -f >/dev/null 2>&1
    find "$FD" -name '*.ttf' -delete; touch -r /tmp/nvwt-poison-ref "$FD"; touch -r /tmp/nvwt-poison-ref2 /usr/local/share/fonts
    runuser -u nvwt -- env NV_WT_INNER=1 NV_WT_CMD="$CMD" NV_WT_CONTROL="${NV_WT_CONTROL:-1}" ${NV_DESKTOP_SHARE:+NV_DESKTOP_SHARE="$NV_DESKTOP_SHARE"} \
      NV_WT_MIN_COLOURS="$MIN_COLOURS" PATH="$PATH" HOME=/home/nvwt sh /tmp/nvwt-window-test.sh "$MODE" "$STAGE" "$OUT"; r=$?
    rm -rf "$FD" /home/nvwt/.cache/fontconfig /tmp/nvwt-poison-ref /tmp/nvwt-poison-ref2; fc-cache -f >/dev/null 2>&1 || true
    exit $r
  fi
  if [ "$STAGE" = fonts ]; then
    # font-stage.sh's huge font set, in the system's fonts for the stage only (a big one makes WebKit's font list spin).
    FD=/usr/local/share/fonts/nv-wt-huge
    python3 -I "$(dirname "$0")/huge-fonts.py" "$FD" "${NV_WT_FONTS:-4000}" "${NV_WT_FONT_NAMES:-120}" \
      || { echo "ABORT: couldn't write the huge font set"; exit 1; }
    fc-cache -f >/dev/null 2>&1 || true  # (without fc-cache, each process scans the fonts itself: slower, same list)
    runuser -u nvwt -- env NV_WT_INNER=1 NV_WT_CMD="$CMD" NV_WT_CONTROL="${NV_WT_CONTROL:-1}" ${NV_DESKTOP_SHARE:+NV_DESKTOP_SHARE="$NV_DESKTOP_SHARE"} \
      NV_WT_MIN_COLOURS="$MIN_COLOURS" PATH="$PATH" HOME=/home/nvwt sh /tmp/nvwt-window-test.sh "$MODE" "$STAGE" "$OUT"; r=$?
    rm -rf "$FD"; fc-cache -f >/dev/null 2>&1 || true
    exit $r
  fi
  if [ "$STAGE" = spin ]; then
    # spin-stage.sh's stand-in vault: vault.env names an owner and its port, put back as it was after (before setup).
    E=/etc/nostr-vault/vault.env; [ -e "$E" ] && cp -p "$E" /tmp/nvwt-vault.env.orig
    mkdir -p /etc/nostr-vault && printf 'NV_OWNER=npub1spinstagetest\nNV_PORT=%s\n' "${NV_WT_SPIN_PORT:-18471}" >"$E" && chmod 644 "$E"
    # The window takes a page only from a port root holds, of a vault that runs (nv_port.py): root opens it here and the
    # stand-in gets it as fd 9, and a systemctl of the stage's own says the vault is active.
    mkdir -p /tmp/nvwt-bin; printf '#!/bin/sh\n[ "$*" = "is-active nostr-vault.service" ] && { echo active; exit 0; }\nexec /usr/bin/systemctl "$@"\n' >/tmp/nvwt-bin/systemctl; chmod -R 755 /tmp/nvwt-bin
    python3 -I -c 'import os, socket, sys
s = socket.create_server(("127.0.0.1", int(sys.argv[1])), backlog=128); os.dup2(s.fileno(), 9); os.execvp(sys.argv[2], sys.argv[2:])' "${NV_WT_SPIN_PORT:-18471}" \
      runuser -u nvwt -- env NV_WT_INNER=1 NV_WT_CMD="$CMD" NV_WT_CONTROL="${NV_WT_CONTROL:-1}" NV_WT_SPIN_SERVER=/tmp/nvwt-spin-server.py NV_WT_PORT_FD=9 \
      NV_WT_MIN_COLOURS="$MIN_COLOURS" PATH="/tmp/nvwt-bin:$PATH" HOME=/home/nvwt sh /tmp/nvwt-window-test.sh "$MODE" "$STAGE" "$OUT"; r=$?
    if [ -e /tmp/nvwt-vault.env.orig ]; then mv /tmp/nvwt-vault.env.orig "$E"; else rm -f "$E"; fi
    exit $r
  fi
  exec runuser -u nvwt -- env NV_WT_INNER=1 NV_WT_CMD="$CMD" NV_WT_CONTROL="${NV_WT_CONTROL:-1}" NV_WT_VAULT_URL="${NV_WT_VAULT_URL:-}" \
    NV_WT_PROBE=/tmp/nvwt-ua-probe.py NV_WT_PASTE_PROBE=/tmp/nvwt-paste-probe.py NV_WT_DESK_PROBE=/tmp/nvwt-desk-probe.py NV_WT_NARROW_PROBE=/tmp/nvwt-narrow-probe.py NV_WT_CLOSE_PROBE=/tmp/nvwt-close-probe.py NV_WT_SHELL_PROBE=/tmp/nvwt-shell-probe.py NV_WT_LEAVE_PROBE=/tmp/nvwt-leave-probe.py NV_WT_ALERTS_PROBE=/tmp/nvwt-alerts-probe.py NV_WT_ALERTS_DAEMON=/tmp/nvwt-alerts-daemon.py \
    NV_WT_OWNER="${NV_WT_OWNER:-}" NV_WT_DESK_EXPECT="${NV_WT_DESK_EXPECT:-classic}" NV_WT_PY="${NV_WT_PY:-}" NV_WT_BIN="${NV_WT_BIN:-}" \
    NV_WT_MIN_COLOURS="$MIN_COLOURS" PATH="$PATH" HOME=/home/nvwt sh /tmp/nvwt-window-test.sh "$MODE" "$STAGE" "$OUT"
fi
mkdir -p "$OUT"

pass=0; fail=0
ok() { echo "PASS: $*"; pass=$((pass+1)); }
no() { echo "FAIL: $*"; fail=$((fail+1)); }
abort() { echo "ABORT: $*"; echo "RESULT $MODE $STAGE pass=$pass fail=$fail (aborted)"; cleanup; exit 1; }
im() { if command -v magick >/dev/null; then magick "$@"; else "$@"; fi; } # ImageMagick 7 or 6

RUN=$(mktemp -d /tmp/nvwt-run.XXXXXX); chmod 700 "$RUN"
export XDG_RUNTIME_DIR="$RUN"
DPID=""; APID=""
cleanup() {
  [ -n "$APID" ] && kill "$APID" 2>/dev/null
  pkill -u "$(id -u)" -f WebKitWebProcess 2>/dev/null
  pkill -u "$(id -u)" -f nostr-vault-desktop 2>/dev/null
  [ -n "$DPID" ] && kill "$DPID" 2>/dev/null
  sleep 1
}
trap cleanup EXIT

# ---- the display
if [ "$MODE" = x11 ]; then
  command -v Xvfb >/dev/null || abort "no Xvfb"
  Xvfb :77 -screen 0 1400x1000x24 -nolisten tcp >"$OUT/$MODE-$STAGE-display.log" 2>&1 & DPID=$!
  export DISPLAY=:77 GDK_BACKEND=x11; unset WAYLAND_DISPLAY
  for i in $(seq 1 20); do [ -e /tmp/.X11-unix/X77 ] && break; sleep 0.5; done
  [ -e /tmp/.X11-unix/X77 ] || abort "Xvfb didn't start"
  shot() { im import -window root "$1" 2>/dev/null; }
else
  command -v sway >/dev/null && command -v grim >/dev/null || abort "no sway or grim"
  # No bar, no borders, a black background: a blank window is then one flat colour, as on X11.
  printf 'xwayland disable\noutput * resolution 1400x1000 bg #000000 solid_color\ndefault_border none\ndefault_floating_border none\n' >"$RUN/sway.cfg"
  WLR_BACKENDS=headless WLR_RENDERER=pixman WLR_LIBINPUT_NO_DEVICES=1 sway -c "$RUN/sway.cfg" >"$OUT/$MODE-$STAGE-display.log" 2>&1 & DPID=$!
  for i in $(seq 1 30); do s=$(ls "$RUN" | grep -E '^wayland-[0-9]+$' | head -1); [ -n "$s" ] && break; sleep 0.5; done
  [ -n "${s:-}" ] || { tail -20 "$OUT/$MODE-$STAGE-display.log"; abort "sway didn't start"; }
  export WAYLAND_DISPLAY=$s GDK_BACKEND=wayland; unset DISPLAY
  shot() { grim "$1" 2>/dev/null; }
fi
colours() { im identify -format '%k' "$1" 2>/dev/null || echo 0; }
pixels() { im convert "$1" rgba:- 2>/dev/null | cksum; } # the same pixels: the same picture

# The check's own control: the empty display is a flat colour, and the check must say so.
shot "$OUT/$MODE-$STAGE-0-empty.png" || abort "can't take a screenshot"
c=$(colours "$OUT/$MODE-$STAGE-0-empty.png")
if [ "$c" -lt "$MIN_COLOURS" ]; then ok "control: the empty display is flat ($c colours)"; else abort "the empty display has $c colours: this check can't see a blank window"; fi

# start <name> <command…>: the window, in its own D-Bus session (so it is its own app, not a message to another one).
start() { n=$1; shift; dbus-run-session -- "$@" >"$OUT/$MODE-$STAGE-$n.log" 2>&1 9>&- & APID=$!; }
stop() { kill "$APID" 2>/dev/null; pkill -u "$(id -u)" -f WebKitWebProcess 2>/dev/null; pkill -u "$(id -u)" -f nostr-vault-desktop 2>/dev/null; [ -n "${RUN:-}" ] && pkill -u "$(id -u)" -f "python3 -I $RUN/" 2>/dev/null; APID=""; sleep 2; }
# (The last, only python3 -I $RUN/<copy> (sway's config is in $RUN too): a control copy that started itself over in another drawing mode is no longer a
# child of its dbus-run-session, and its name doesn't say nostr-vault-desktop: left, it opened windows in later stages.)
# drawn <png> <what> [<png before>]: up to 90 s (DRAWN_TRIES x 3 s) for the window to draw something that isn't flat (and, given a
# picture from before, isn't that picture: a dead view can keep showing its last frame).
drawn() {
  for i in $(seq 1 "${DRAWN_TRIES:-30}"); do
    sleep 3; shot "$1"; c=$(colours "$1")
    if [ "$c" -ge "$MIN_COLOURS" ] && { [ -z "${3:-}" ] || [ "$(pixels "$1")" != "$(pixels "$3")" ]; }; then
      ok "$2 ($c colours, after $((i*3)) s)"; return 0
    fi
  done
  no "$2: still flat or unchanged after $(( ${DRAWN_TRIES:-30} * 3 )) s ($c colours)"; return 1
}
webproc() { pgrep -u "$(id -u)" -f WebKitWebProcess | head -1; }
wenv() { [ -n "$1" ] && tr '\0' '\n' <"/proc/$1/environ" 2>/dev/null | sed -n "s/^$2=//p"; } # wenv <pid> <name>
# crashloop: for 15 s, kill every web process the window starts, as a GPU driver that kills each renderer would.
# Prints how many different web processes it saw.
crashloop() {
  seen=""; end=$(( $(date +%s) + 15 ))
  while [ "$(date +%s)" -lt "$end" ]; do
    for p in $(pgrep -u "$(id -u)" -f WebKitWebProcess); do
      case " $seen " in *" $p "*) ;; *) seen="$seen $p" ;; esac
      kill -KILL "$p" 2>/dev/null
    done
    sleep 0.2
  done
  echo $seen | wc -w | tr -d ' '
}
bin=${NV_WT_BIN:-$(command -v "$CMD" 2>/dev/null || true)}
# The page of the vault that is set up: the package's, or else the Flatpak's.
vault_url() {
  p=$(cat /etc/nostr-vault/vault.env "$HOME/.var/app/app.nostrvault.Desktop/config/nostr-vault/vault.env" 2>/dev/null | sed -n 's/^NV_PORT=//p' | head -1)
  echo "${NV_WT_VAULT_URL:-http://127.0.0.1:${p:-8080}/}"
}

if [ "$STAGE" = setup ]; then
  # The user agent the window's own web view gives its pages: the web app tags posts "on Linux" from it.
  probe=${NV_WT_PROBE:-$(dirname "$0")/ua-probe.py}
  ua=$(dbus-run-session -- ${NV_WT_PY:-python3 -I} - "$bin" <"$probe" 2>"$OUT/$MODE-ua-probe.log" | sed -n 's/^UA //p')
  printf '%s\n' "$ua" >"$OUT/$MODE-ua.txt"
  case " $ua" in
    *" NostrVaultLinux/"*) ok "$MODE: the window's pages see the Linux word in their user agent ($ua)" ;;
    *) no "$MODE: the window's user agent has no NostrVaultLinux/ word: '${ua}'"; tail -20 "$OUT/$MODE-ua-probe.log" ;;
  esac
fi

if [ "$STAGE" = narrow ]; then
  nprobe=${NV_WT_NARROW_PROBE:-$(dirname "$0")/narrow-probe.py}
  # width <script> <log name>: the window's width after it was asked for 600x700.
  width() { dbus-run-session -- ${NV_WT_PY:-python3 -I} - "$1" <"$nprobe" 2>"$OUT/$MODE-narrow-$2.log" | sed -n 's/^SIZE \([0-9]*\)x.*/\1/p'; }
  w=$(width "$bin" window)
  if [ -n "$w" ] && [ "$w" -le 600 ]; then ok "$MODE: asked for a 600 px tile, the window is $w px wide (not clipped)"
  else no "$MODE: asked for a 600 px tile, the window is '${w}' px wide"; tail -10 "$OUT/$MODE-narrow-window.log"; fi
  if [ "${NV_WT_CONTROL:-1}" = 1 ]; then
    # Control: the old 800x640 minimum must leave it wider than the tile, or the check above can't tell.
    sed 's/win.set_size_request([0-9]*, [0-9]*)/win.set_size_request(800, 640)/' "$bin" >"$RUN/old-min"
    if cmp -s "$bin" "$RUN/old-min"; then no "control: couldn't put the old minimum back in $bin"; else
      c=$(width "$RUN/old-min" control)
      if [ -n "$c" ] && [ "$c" -gt 600 ]; then ok "control: with the old 800x640 minimum the window stays $c px wide"
      else no "control: the old minimum gave '${c}' px, so the check above can't tell"; fi
    fi
  fi
  echo "RESULT $MODE $STAGE pass=$pass fail=$fail"
  [ "$fail" = 0 ]; exit
fi

if [ "$STAGE" = shell ]; then
  sprobe=${NV_WT_SHELL_PROBE:-$(dirname "$0")/shell-probe.py}
  # sh_probe <log name> [control]: one shell-probe run in its own D-Bus session; prints its json.
  sh_probe() { dbus-run-session -- ${NV_WT_PY:-python3 -I} - "$bin" ${2:-} <"$sprobe" 2>"$OUT/$MODE-shell-$1.log" | sed -n 's/^SHELL //p' | tee "$OUT/$MODE-shell-$1.json"; }
  j=$(sh_probe window)
  has() { case "$j" in *"$2"*) ok "$MODE: $1" ;; *) no "$MODE: $1: want $2 in '${j}'"; tail -10 "$OUT/$MODE-shell-window.log" ;; esac; }
  has "alerts stay allowed in the window opened again" '"alerts": ["granted", "granted"]'
  [ "${NV_WT_CONTROL:-1}" = 0 ] || has "a second download keeps the first" '"saved": {"nv-probe (1).zip": "two", "nv-probe.zip": "one"}'
  has "the unread count is in the title and the tray, and goes with the window" '"titles": [["(3) Nostr Vault", "3"], ["Nostr Vault", ""], ["closed", ""]]'
  has "a launch with a nostr: link opens it in the running window" '"link": "#/open?link=nostr%3Anpub1qqq'
  c=$(sh_probe control control)
  case "$c" in *'"alerts": ["granted", "default"]'*) ok "control: without the permission handed back, the window opened again lost it" ;;
    *) no "control: want the alerts lost, got '${c}', so the check above can't tell" ;; esac
  echo "RESULT $MODE $STAGE pass=$pass fail=$fail"
  [ "$fail" = 0 ]; exit
fi

if [ "$STAGE" = leave ]; then
  j=$(dbus-run-session -- ${NV_WT_PY:-python3 -I} - "$bin" <"${NV_WT_LEAVE_PROBE:-$(dirname "$0")/leave-probe.py}" 2>"$OUT/$MODE-leave.log" | sed -n 's/^LEAVE //p')
  case "$j" in *'"ok": true}'*) ok "$MODE: closing and quitting ask before a filled-in form is lost ($j)" ;;
    *) no "$MODE: closing with a filled-in form: got '${j}'"; tail -10 "$OUT/$MODE-leave.log" ;; esac
  echo "RESULT $MODE $STAGE pass=$pass fail=$fail"
  [ "$fail" = 0 ]; exit
fi

if [ "$STAGE" = alerts ]; then
  # alerts-daemon.py is the desktop's notifications; both print to one file, so the order says what was told when.
  export NV_AL_PROBE="${NV_WT_ALERTS_PROBE:-$(dirname "$0")/alerts-probe.py}" NV_AL_DAEMON="${NV_WT_ALERTS_DAEMON:-$(dirname "$0")/alerts-daemon.py}"
  export NV_AL_OUT="$OUT/$MODE-alerts.txt" NV_AL_BIN="$bin" NV_AL_PY="${NV_WT_PY:-python3 -I}"
  : >"$NV_AL_OUT"
  dbus-run-session -- sh -c '/usr/bin/python3 -I "$NV_AL_DAEMON" >>"$NV_AL_OUT" & d=$!; sleep 2; $NV_AL_PY - "$NV_AL_BIN" <"$NV_AL_PROBE" >>"$NV_AL_OUT"; kill $d' 2>"$OUT/$MODE-alerts.log"
  cat "$NV_AL_OUT"
  one='{"alert": "Something new in your vault", "text": "Open Nostr Vault to see it.", "replaces": '
  want="ALERTS open
ALERTS closed
${one}false}
ALERTS more
ALERTS later
${one}true}
{\"withdrawn\": true}
ALERTS clicked True
ALERTS off
ALERTS end"
  if [ "$(cat "$NV_AL_OUT")" = "$want" ]; then ok "$MODE: quiet while open, one alert per burst when closed, a click opens the window, off is off"
  else no "$MODE: the alerts differ from: $want"; tail -20 "$OUT/$MODE-alerts.log"; fi
  echo "RESULT $MODE $STAGE pass=$pass fail=$fail"
  [ "$fail" = 0 ]; exit
fi

if [ "$STAGE" = desk ]; then
  # The desktop layout's screens, signed in: FeedScreen and no napplet frame (or, NV_WT_DESK_EXPECT=napplets, the
  # other way round). desk-probe.py fails on its own if the desktop layout never draws, so a sign-in page can't pass.
  echo "${NV_WT_OWNER:-}" | grep -qE '^[0-9a-f]{64}$' || abort "NV_WT_OWNER isn't a pubkey hex"
  url=$(vault_url)
  for i in $(seq 1 60); do curl -fsS -o /dev/null "$url" 2>/dev/null && break; sleep 2; done
  dprobe=${NV_WT_DESK_PROBE:-$(dirname "$0")/desk-probe.py}
  d=$(dbus-run-session -- ${NV_WT_PY:-python3 -I} - "$bin" "$NV_WT_OWNER" <"$dprobe" 2>"$OUT/$MODE-desk-probe.log" | sed -n 's/^DESK //p')
  printf '%s\n' "$d" >"$OUT/$MODE-desk.json"
  shot "$OUT/$MODE-desk.png"
  case "${NV_WT_DESK_EXPECT:-classic}.$d" in
    classic.*'"desk": true'*'"napplets": 0,'*'"feed": true'*) ok "$MODE: the desktop layout draws the phone's own screens, no napplets ($d)" ;;
    napplets.*'"desk": true'*'"feed": false'*) case "$d" in *'"napplets": 0,'*) no "$MODE: no napplet frames ($d)" ;; *) ok "$MODE: the desktop layout draws the napplets ($d)" ;; esac ;;
    *) no "$MODE: want the ${NV_WT_DESK_EXPECT:-classic} desktop screens, the window drew: '${d}'"; tail -20 "$OUT/$MODE-desk-probe.log" ;;
  esac
  echo "RESULT $MODE $STAGE pass=$pass fail=$fail"
  [ "$fail" = 0 ]; exit
fi

if [ "$STAGE" = close ]; then
  url=$(vault_url)
  for i in $(seq 1 60); do curl -fsS -o /dev/null "$url" 2>/dev/null && break; sleep 2; done
  cprobe=${NV_WT_CLOSE_PROBE:-$(dirname "$0")/close-probe.py}
  # probe <name> [hide]: one close-probe run in its own D-Bus session; sets cj (its CLOSE json).
  probe() { cj=$(dbus-run-session -- ${NV_WT_PY:-python3 -I} "$cprobe" "$bin" ${2:-} 2>"$OUT/$MODE-close-$1.log" | sed -n 's/^CLOSE //p'); printf '%s\n' "$cj" >"$OUT/$MODE-close-$1.json"; }
  field() { printf '%s' "$cj" | python3 -c "import json,sys; d=json.load(sys.stdin); print($1)" 2>/dev/null; }
  probe close
  if [ "$(field 'len(d["open"]) > 0 and d["closed"] == [] and len(d["reopened"]) > 0 and d["marker"] and d.get("restart_asked", False)')" = True ]; then
    ok "$MODE: closed, its WebKit processes end ($(field '", ".join("%s %d MB" % (k["name"], k["rss"] // 1024) for k in d["open"])')); open again, still signed in"
  else no "$MODE: close: '$cj'"; tail -15 "$OUT/$MODE-close-close.log"; fi
  if [ "${NV_WT_CONTROL:-1}" = 1 ]; then
    probe hide hide
    if [ "$(field 'len(d["open"]) > 0 and len(d["closed"]) == len(d["open"])')" = True ]; then
      ok "control: hiding the window leaves its WebKit processes running, so the check above can tell"
    else no "control: hiding the window: '$cj', so the check above can't tell"; fi
  fi
  # The installed window, from start to tray and back, in one D-Bus session (the launcher's second run reaches it).
  dbus-run-session -- sh -c '
    rss() { awk "/^VmRSS/{print \$2}" /proc/$1/status 2>/dev/null; }
    webkids() { n=0; for c in $(pgrep -P "$1"); do case $(cat /proc/$c/comm 2>/dev/null) in WebKit*) n=$((n+1)) ;; esac; done; echo $n; }
    $0 --open feed & p=$!
    for i in $(seq 1 30); do [ "$(webkids $p)" -ge 1 ] && break; sleep 2; done; sleep 5
    echo "OPEN pid=$p rss=$(rss $p) webkit=$(webkids $p)"
    gdbus call --session --dest app.nostrvault.Desktop --object-path /app/nostrvault/Desktop --method org.gtk.Actions.Activate close "[]" "{}" >/dev/null
    for i in $(seq 1 30); do sleep 2; case "$(tr "\0" " " </proc/$p/cmdline 2>/dev/null)" in *--tray*) [ "$(webkids $p)" = 0 ] && break ;; esac; done; sleep 3
    echo "CLOSED alive=$([ -d /proc/$p ] && echo 1 || echo 0) tray=$(tr "\0" " " </proc/$p/cmdline 2>/dev/null | grep -c -- --tray) rss=$(rss $p) webkit=$(webkids $p) zombies=$(ps -o stat= --ppid $p | grep -c Z) kids=$(ps -o stat=,comm= --ppid $p | tr -s " " | tr "\n" ",")"
    $0 --open feed
    for i in $(seq 1 30); do [ "$(webkids $p)" -ge 1 ] && break; sleep 2; done
    echo "REOPENED webkit=$(webkids $p)"
    kill $p' "$CMD" >"$OUT/$MODE-close-installed.log" 2>&1
  grep -E '^(OPEN|CLOSED|REOPENED)' "$OUT/$MODE-close-installed.log"
  o=$(sed -n 's/^OPEN .*rss=\([0-9]*\).*/\1/p' "$OUT/$MODE-close-installed.log")
  c=$(sed -n 's/^CLOSED .*rss=\([0-9]*\).*/\1/p' "$OUT/$MODE-close-installed.log")
  if grep -q '^CLOSED alive=1 tray=1 rss=[0-9]* webkit=0 zombies=0' "$OUT/$MODE-close-installed.log" && [ -n "$o" ] && [ "$c" -lt $((o * 2 / 3)) ]; then
    ok "$MODE: the installed window, closed, starts over as the tray alone ($((o / 1024)) MB -> $((c / 1024)) MB, no WebKit, no zombies)"
  else no "$MODE: the installed window, closed: $(grep '^CLOSED' "$OUT/$MODE-close-installed.log")"; tail -15 "$OUT/$MODE-close-installed.log"; fi
  grep -q '^REOPENED webkit=[1-9]' "$OUT/$MODE-close-installed.log" && ok "$MODE: the launcher opens it again from the tray" \
    || no "$MODE: the launcher didn't open the window again: $(grep '^REOPENED' "$OUT/$MODE-close-installed.log")"
  echo "RESULT $MODE $STAGE pass=$pass fail=$fail"
  [ "$fail" = 0 ]; exit
fi

if [ "$STAGE" = blank ]; then
  . "$(dirname "$0")/blank-stage.sh"
  echo "RESULT $MODE $STAGE pass=$pass fail=$fail"
  [ "$fail" = 0 ]; exit
fi

if [ "$STAGE" = fonts ] || [ "$STAGE" = fontcache ]; then
  . "$(dirname "$0")/font-stage.sh"
  echo "RESULT $MODE $STAGE pass=$pass fail=$fail"
  [ "$fail" = 0 ]; exit
fi

if [ "$STAGE" = spin ]; then
  . "$(dirname "$0")/spin-stage.sh"
  echo "RESULT $MODE $STAGE pass=$pass fail=$fail"
  [ "$fail" = 0 ]; exit
fi

if [ "$STAGE" = paste ]; then
  command -v xdotool >/dev/null && command -v xclip >/dev/null || abort "no xdotool or xclip"
  pprobe=${NV_WT_PASTE_PROBE:-$(dirname "$0")/paste-probe.py}
  # paste <name> <script> <expect>: one paste-probe run in its own D-Bus session; sets prc (its exit status: 139 is
  # SIGSEGV through sh) and pguard (1 if the window's paste guard is on).
  paste() {
    # The status comes from a shell inside the session: 139 when the probe dies of SIGSEGV.
    dbus-run-session -- sh -c '"$@"; echo "EXIT $?"' sh ${NV_WT_PY:-python3 -I} "$pprobe" "$2" "$3" >"$OUT/$MODE-paste-$1.log" 2>&1
    prc=$(sed -n 's/^EXIT //p' "$OUT/$MODE-paste-$1.log"); prc=${prc:-255}
    pguard=$(sed -n 's/^GUARD //p' "$OUT/$MODE-paste-$1.log")
    pkill -u "$(id -u)" -f WebKitWebProcess 2>/dev/null; sleep 1
  }
  # A new X server: nothing owns the clipboard.
  paste empty "$bin" ""
  wk=$(sed -n 's/^WEBKIT //p' "$OUT/$MODE-paste-empty.log"); echo "WebKitGTK $wk, paste guard ${pguard:-?}"
  if [ "$prc" = 0 ]; then ok "$MODE: Ctrl+V with an empty clipboard: the window survives, the field stays empty"
  else no "$MODE: Ctrl+V with an empty clipboard: the window ended with $prc"; tail -15 "$OUT/$MODE-paste-empty.log"; fi
  if [ "$pguard" = 1 ]; then
    grep -q "kept from WebKit" "$OUT/$MODE-paste-empty.log" && ok "$MODE: the guard kept that paste from WebKit" \
      || no "$MODE: the guard is on but didn't see the paste (no 'kept from WebKit' line)"
  fi
  # With text on the clipboard, the same keys paste it: the guard doesn't stop real pastes (and xdotool's Ctrl+V does
  # reach WebKit's paste, so the empty run above was a real paste).
  printf nv-paste-ok | xclip -quiet -selection clipboard & sleep 1 # owns the clipboard until killed (-quiet: no fork)
  paste text "$bin" "nv-paste-ok"
  pkill -u "$(id -u)" -x xclip; sleep 1
  if [ "$prc" = 0 ]; then ok "$MODE: Ctrl+V with text on the clipboard pastes it"
  else no "$MODE: Ctrl+V with text on the clipboard: exit $prc, field '$(sed -n 's/^VALUE //p' "$OUT/$MODE-paste-text.log")'"; tail -15 "$OUT/$MODE-paste-text.log"; fi
  # The owner leaves (Logen's sequence: copy in an app, quit it, paste): the window saw text on the clipboard, then
  # its owner is killed before Ctrl+V. The guard must have known there was text (HAD True, or this is the empty run
  # again), then know there isn't (AFTER False), and the window must survive the paste.
  printf nv-paste-gone | xclip -quiet -selection clipboard & sleep 1
  export NV_PP_OWNER_LEAVES=1; paste ownerleft "$bin" ""; unset NV_PP_OWNER_LEAVES
  pkill -u "$(id -u)" -x xclip; sleep 1
  had=$(sed -n 's/^HAD //p' "$OUT/$MODE-paste-ownerleft.log"); aft=$(sed -n 's/^AFTER //p' "$OUT/$MODE-paste-ownerleft.log")
  if [ "$pguard" = 1 ]; then
    if [ "$had" = True ] && [ "$aft" = False ] && [ "$prc" = 0 ]; then ok "$MODE: owner left: the guard saw text, then none, and the window survived the paste"
    else no "$MODE: owner left: before '$had', after '$aft' (want True, False), exit $prc"; tail -15 "$OUT/$MODE-paste-ownerleft.log"; fi
  elif [ "$prc" = 0 ]; then ok "$MODE: owner left: the window survived the paste (no guard on this WebKit)"
  else no "$MODE: owner left: exit $prc"; fi
  if [ "$pguard" = 1 ]; then
    # Control: this WebKit has the bug, so the window without its guard must crash on the same empty paste, or the
    # "survives" above proves nothing.
    sed 's/^PASTE_GUARD = .*/PASTE_GUARD = False/' "$bin" >"$RUN/no-guard"
    if cmp -s "$bin" "$RUN/no-guard"; then no "control: couldn't turn the paste guard off in $bin"; else
      pgrep -u "$(id -u)" -x xclip >/dev/null && abort "xclip still owns the clipboard: the control wouldn't be empty"
      paste control "$RUN/no-guard" ""
      if [ "$prc" -ge 128 ]; then ok "control: without the guard, WebKitGTK $wk crashes on that paste (exit $prc)"
      else no "control: without the guard the empty paste didn't crash (exit $prc), so the check above can't tell"; fi
    fi
  else
    case "$wk" in 2.54.0|2.54.1) no "$MODE: WebKitGTK $wk has the empty-clipboard crash but the guard is off" ;;
      *) echo "NOTE: WebKitGTK $wk doesn't have the empty-clipboard crash: the guard is off and there is no control" ;; esac
  fi
  grep -q '^KEY ' "$OUT/$MODE-paste-text.log" || echo "NOTE: the window got no key at all in the text run"
  echo "RESULT $MODE $STAGE pass=$pass fail=$fail"
  [ "$fail" = 0 ]; exit
fi

start window $CMD
if [ "$STAGE" = setup ]; then
  drawn "$OUT/$MODE-$STAGE-1-setup.png" "$MODE: the window draws the setup page"
else
  # The vault must answer first (a Flatpak's window starts its own), then the window leaves its waiting page for the
  # web app on its next 5 s check.
  url=$(vault_url)
  for i in $(seq 1 60); do curl -fsS -o /dev/null "$url" 2>/dev/null && break; sleep 2; done
  curl -fsS -o /dev/null "$url" 2>/dev/null || no "the vault never answered on $url"
  sleep 8
  drawn "$OUT/$MODE-$STAGE-1-vault.png" "$MODE: the window draws the vault's web app"
  # The web process draws in the mode the window chose (nv_paint.py): DMA-BUF off only in the no-dmabuf and
  # no-compositing modes (first on the NVIDIA driver), and that mode remembered once the window drew.
  wp=$(webproc); wm=$(wenv "$wp" NV_DESKTOP_RENDERER); wd=$(wenv "$wp" WEBKIT_DISABLE_DMABUF_RENDERER)
  case "$wm.$wd" in
    dmabuf.|no-dmabuf.1|no-compositing.1) ok "$MODE: the page's web process draws in mode $wm (DMA-BUF switch '${wd}')" ;;
    *) no "$MODE: the page's web process (${wp:-none}) has mode '${wm}' and DMA-BUF switch '${wd}'" ;;
  esac
  grep -q "remembered drawing mode $wm\|the window draws (mode $wm)" "$OUT/$MODE-$STAGE-window.log" \
    && ok "$MODE: the window checked that it draws (mode $wm)" || no "$MODE: no 'the window draws (mode $wm)' line"
  pkill -KILL -u "$(id -u)" -f WebKitWebProcess
  drawn "$OUT/$MODE-$STAGE-2-crashed.png" "$MODE: after its web process is killed, the window says it stopped drawing" "$OUT/$MODE-$STAGE-1-vault.png"
  stop
  if [ "${NV_WT_CONTROL:-1}" = 1 ]; then
    # Control: the same window without the handler. Its killed page must leave a flat window, or "not flat" above
    # proves nothing.
    bin=$(command -v "$CMD")
    sed '/"web-process-terminated"/d' "$bin" >"$RUN/no-handler"
    if cmp -s "$bin" "$RUN/no-handler"; then no "control: couldn't remove the handler from $bin"; else
      start control python3 -I "$RUN/no-handler"
      drawn "$OUT/$MODE-$STAGE-3-control-vault.png" "control: the copy draws the web app" >/dev/null || true
      pkill -KILL -u "$(id -u)" -f WebKitWebProcess
      k="$OUT/$MODE-$STAGE-3-control-killed.png"; sleep 12; shot "$k"; c=$(colours "$k")
      if [ "$c" -lt "$MIN_COLOURS" ]; then ok "control: without the handler a killed page leaves a flat window ($c colours)"
      elif [ "$(pixels "$k")" = "$(pixels "$OUT/$MODE-$STAGE-3-control-vault.png")" ]; then
        ok "control: without the handler a killed page leaves its last frame, unchanged"
      else no "control: without the handler the window changed after the kill ($c colours), so the check above can't tell"; fi
    fi
    stop
  fi
  # A page that crashes on every load: the window must give up after the crash page's own web process dies, not
  # start one after another, and must still draw something (its GTK crash page, which needs no web process).
  start loop $CMD
  sleep 8
  drawn "$OUT/$MODE-$STAGE-4-loop-vault.png" "$MODE: the window draws the web app again" >/dev/null || true
  n=$(crashloop)
  if [ "$n" -ge 1 ] && [ "$n" -le 3 ]; then ok "$MODE: a page that crashes every time stops after $n web processes"
  else no "$MODE: a page that crashes every time started $n web processes in 15 s (want 1 to 3)"; fi
  sleep 6
  w=$(webproc)
  if [ -z "$w" ]; then ok "$MODE: after it stops, no web process is started again"; else no "$MODE: a web process ($w) started after the stop"; ps -o pid=,ppid=,stat=,etimes=,args= -p "$w" 2>/dev/null | cut -c1-200; fi
  drawn "$OUT/$MODE-$STAGE-5-loop-stopped.png" "$MODE: the window draws its own crash page" "$OUT/$MODE-$STAGE-4-loop-vault.png"
  grep -q "not loading another page" "$OUT/$MODE-$STAGE-loop.log" && ok "$MODE: the window says why it stopped" \
    || no "$MODE: no 'not loading another page' line in the window's log"
  stop
  if [ "${NV_WT_CONTROL:-1}" = 1 ]; then
    # Control: the same window with no backoff (CRASH_LOOP_S = 0) keeps starting web processes under the same
    # killing, or "stops after n" above proves nothing.
    sed 's/^CRASH_LOOP_S = 5$/CRASH_LOOP_S = 0/' "$bin" >"$RUN/no-backoff"
    if cmp -s "$bin" "$RUN/no-backoff"; then no "control: couldn't turn the backoff off in $bin"; else
      start control-loop python3 -I "$RUN/no-backoff"
      sleep 8
      drawn "$OUT/$MODE-$STAGE-6-control-loop-vault.png" "control: the no-backoff copy draws the web app" >/dev/null || true
      n=$(crashloop)
      if [ "$n" -ge 5 ]; then ok "control: with no backoff the same killing saw $n web processes in 15 s"
      else no "control: with no backoff only $n web processes in 15 s, so the backoff check can't tell"; fi
    fi
  fi
fi
stop
if [ "$fail" != 0 ]; then echo "-- window log:"; tail -40 "$OUT/$MODE-$STAGE-window.log" 2>/dev/null; fi
echo "RESULT $MODE $STAGE pass=$pass fail=$fail"
[ "$fail" = 0 ]
