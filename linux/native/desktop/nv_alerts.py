"""The tray's "something new" alert, while the window is closed (while it is open, the web app raises its own).

What it knows, and how:
  - when something came: the vault keeps a small file on this machine with the time the owner last got a mention, a
    reply and a message (haven-go box_news.go). Times only, so an alert can name nobody and quote nothing. The tray holds
    no key and asks the vault nothing. Blocked and muted people, and the owner's own posts, never move those times.
  - what the user wants: the web app tells the window what Settings > Notifications says (web-vault's notify-window.js),
    kept in alerts.json for when the window is gone. Until it says "on", or once signed out, there are no alerts.
  - what is new: newer than the last moment the window was open, so what a sync brings from before then is quiet.
One alert per burst: it is told once, then at most every GAP_S, each in the last one's place.
"""
import json
import os
import time

from gi.repository import Gio, GLib

TYPES = ("mentions", "replies", "dms")
POLL_S = 5
GAP_S = 300
SEEN_SAVE_S = 60  # how stale "last open" may be after a crash or a power cut
FILE_MAX = 4096
TITLE, BODY = "Something new in your vault", "Open Nostr Vault to see it."
ID = "news"
PORTAL = ("org.freedesktop.portal.Desktop", "/org/freedesktop/portal/desktop", "org.freedesktop.portal.Notification")


def news_file(env, flatpak):
    """Where the vault writes: /run on the .deb (nostr-vault.service), the app's own data in a Flatpak (nv_flatpak.py)."""
    return os.path.join(env.get("NV_DATA_DIR") or "/nonexistent", "news.json") if flatpak else "/run/nv-news/news.json"


def state_file():
    return os.path.join(GLib.get_user_config_dir(), "nostr-vault-desktop", "alerts.json")


def read_json(path):
    try:
        with open(path, encoding="utf-8") as f:
            v = json.loads(f.read(FILE_MAX))
            return v if isinstance(v, dict) else {}
    except (OSError, ValueError):
        return {}


def when(v, now):
    """A time from a file: whole seconds, never ahead of now (a wrong one mustn't silence what comes later)."""
    return min(v, now) if isinstance(v, int) and not isinstance(v, bool) and v > 0 else 0


def choice(msg):
    """The page's message as what is kept: each switch, on only when it says exactly true."""
    return {k: msg.get(k) is True for k in ("on",) + TYPES}


def due(news, state, now):
    """The time of the news to tell about now, or 0. `state`: alerts.json."""
    if state.get("on") is not True:
        return 0
    newest = max(when(news.get(t), now) if state.get(t) is True else 0 for t in TYPES)
    if newest <= max(when(state.get("seen"), now), when(state.get("told"), now)):
        return 0
    if now - when(state.get("alerted"), now) < GAP_S:
        return 0  # part of a burst already told; if the window stays closed, told again once GAP_S is over
    return newest


class Alerts:
    """`app`: the window's App (window, page, origin, show, in_thread, env)."""

    def __init__(self, app, log, flatpak):
        self.app, self.log, self.flatpak = app, log, flatpak
        self.path = state_file()
        self.state = read_json(self.path)
        self.busy = self.shown = False
        self.saved = 0

    def start(self):
        act = Gio.SimpleAction.new("alert", None)
        act.connect("activate", lambda *_: self.app.show(None))
        self.app.add_action(act)
        if self.flatpak:
            self.listen()
        GLib.timeout_add_seconds(POLL_S, self.poll)

    # ---- the window's side

    def watch(self, ucm):
        """A window opens: hear the web app's choice, and take back an alert still on the screen."""
        ucm.register_script_message_handler("nvAlerts")
        ucm.connect("script-message-received::nvAlerts", self.told)
        self.withdraw()
        self.open_now()

    def told(self, _ucm, result):
        if self.app.view is None or self.app.page != "vault" or not (self.app.view.get_uri() or "").startswith(self.app.origin() + "/"):
            return
        try:
            value = result.get_js_value() if hasattr(result, "get_js_value") else result
            msg = json.loads(value.to_string())
        except (ValueError, AttributeError):
            return
        want = choice(msg) if isinstance(msg, dict) else {}
        if any(self.state.get(k) is not v for k, v in want.items()):
            self.state.update(want)
            self.save()

    def open_now(self):
        """The window is open at this moment, or was until now (close_window)."""
        self.state["seen"] = int(time.time())
        self.save()

    def save(self):
        self.saved = time.monotonic()
        tmp = self.path + ".tmp"
        try:
            os.makedirs(os.path.dirname(self.path), exist_ok=True)
            with open(tmp, "w", encoding="utf-8") as f:
                json.dump(self.state, f)
            os.replace(tmp, self.path)
        except OSError as e:
            self.log("couldn't save the alert settings: " + repr(e))

    # ---- the tray's side

    def poll(self):
        if self.app.window is not None:
            if time.monotonic() - self.saved >= SEEN_SAVE_S:
                self.open_now()
        elif self.state.get("on") is True and not self.busy and not self.app.restart_timer:
            # (Not in the seconds before the tray starts over, App.restart_as_tray: a click on that alert would find
            # nobody. The time stays in the file, so the new tray tells it.)
            self.busy = True
            path = news_file(self.app.env, self.flatpak)
            self.app.in_thread(lambda: read_json(path), self.got, {})
        return True

    def got(self, news):
        self.busy = False
        now = int(time.time())
        at = due(news, self.state, now) if self.app.window is None else 0
        if at:
            self.state.update(told=at, alerted=now)
            self.save()  # first: the tray starting over mustn't tell it twice
            self.tell()

    def tell(self):
        self.shown = True
        if self.flatpak:
            self.portal("AddNotification", GLib.Variant("(sa{sv})", (ID, {
                "title": GLib.Variant("s", TITLE), "body": GLib.Variant("s", BODY), "default-action": GLib.Variant("s", "open")})))
            return
        n = Gio.Notification.new(TITLE)
        n.set_body(BODY)
        n.set_default_action("app.alert")
        self.app.send_notification(ID, n)

    def withdraw(self):
        if not self.shown:
            return
        self.shown = False
        if self.flatpak:
            self.portal("RemoveNotification", GLib.Variant("(s)", (ID,)))
        else:
            self.app.withdraw_notification(ID)

    # ---- a Flatpak's alerts, straight through the portal: GApplication's clicks come back to the bus name the app ID
    # says, and the window's is another one (nv_flatpak.BUS_NAME), so a click would open nothing.

    def listen(self):
        bus = self.app.get_dbus_connection()
        if bus is not None:
            bus.signal_subscribe(PORTAL[0], PORTAL[2], "ActionInvoked", PORTAL[1], None, Gio.DBusSignalFlags.NONE, self.clicked)

    def clicked(self, _c, _s, _p, _i, _sig, params):
        if params.unpack()[:2] == (ID, "open"):
            self.app.show(None)

    def portal(self, method, args):
        def sent(bus, res):
            try:
                bus.call_finish(res)
            except GLib.Error as e:
                self.log(f"the desktop's {method} failed: {e.message}")
        bus = self.app.get_dbus_connection()
        if bus is not None:
            bus.call(*PORTAL, method, args, None, Gio.DBusCallFlags.NONE, -1, None, sent)
