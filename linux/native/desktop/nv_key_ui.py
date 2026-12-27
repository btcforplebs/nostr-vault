"""The key screens: make a key, bring one in, unlock, back up, sign out, and the questions nv-signer asks. Drawn by GTK,
never by the web page, so nothing in the page can read a key or a password or answer a question.

What the window calls (all of it on the main loop):

    nv_keys.no_crash_files()                             once, before anything else
    keys = nv_keys.Keys(<data>/nostr-vault-desktop/keys, box_npub)
    screens = KeyScreens(keys, lambda: window)

    screens.add(done)                    "Keep a key on this computer": make one or bring one in
    screens.make(done), screens.bring(done)
    screens.move(ncryptsec, pubkey, done)   the web page's old locked key. The page deletes its copy only on a Saved
        done(nv_keys.Saved or None)      saved, read back and open; None: cancelled, nothing changed. The account that
                                         was open before is closed after a Saved.
    screens.unlock(pubkey, done)         done(True or False). Opens by itself when the keyring has the password
    screens.back_up(pubkey, done)        done(None)
    screens.sign_out(pubkeys, done)      done(True or False). Only asks. On True the page stops, and then:
    screens.delete(pubkey, done)         done(Trouble or None), for each. When the keyring may have kept the password, a screen
                                         says so first, and done comes when it is closed: don't end the app before
    screens.page(op, done, pubkey=…, …)  sign, encrypt or decrypt for the page (nv_keys.Keys.page), questions included.
                                         done(answer or None, Trouble or None). code "not_open": call unlock, ask again
                                         With a deletion, deleted=[…]: the whole events it names by id
    screens.end()                        when the window closes, before restart_as_tray: ends nv-signer and waits

Every done is called once. One screen shows at a time; the rest wait their turn.
"""
import os
import tempfile
import time
import unicodedata

import gi

gi.require_version("Atk", "1.0")
gi.require_version("Gtk", "3.0")
gi.require_version("Gdk", "3.0")
from gi.repository import Atk, Gdk, GLib, Gtk, Pango  # noqa: E402

import nv_keys  # noqa: E402

CLEAR_S = 60  # a copied key leaves the clipboard after this long

# The web app's colours (web-vault/src/styles/tokens.css), as in setup.html. Sizes are relative, so the desktop's text
# size counts.
CSS = b"""
.nv-keys { background-color: #000; color: #fff; }
.nv-keys * { text-shadow: none; -gtk-icon-shadow: none; }
.nv-keys label { color: #fff; }
.nv-keys .heading { font-size: 1.7em; font-weight: 700; }
.nv-keys .lead, .nv-keys .note { color: rgba(255,255,255,0.66); }
.nv-keys .note { font-size: 0.92em; }
.nv-keys .field { color: rgba(255,255,255,0.66); font-weight: 600; font-size: 0.92em; }
.nv-keys .error { color: #ff6961; background: none; }
.nv-keys .mono { font-family: monospace; font-size: 0.95em; }
.nv-keys .card { background: #1c1c1e; border: 1px solid rgba(255,255,255,0.14); border-radius: 12px; padding: 12px 14px; }
.nv-keys entry { background: #1c1c1e; color: #fff; caret-color: #fff; border: 1px solid rgba(255,255,255,0.3);
  border-radius: 12px; padding: 10px 14px; min-height: 24px; box-shadow: none; }
.nv-keys entry:focus { border-color: #fa9447; box-shadow: inset 0 0 0 1px #fa9447; }
.nv-keys entry selection { background-color: #e67326; color: #fff; }
.nv-keys button { background: #2c2c2e; color: #fff; border: 0; border-radius: 12px; padding: 12px 16px; font-weight: 600;
  box-shadow: none; outline-color: #fff; outline-style: solid; outline-width: 0; outline-offset: -4px; }
.nv-keys button:focus { outline-width: 2px; }
.nv-keys button:hover { background: #3a3a3c; }
.nv-keys button.main { background: #e67326; }
.nv-keys button.main:hover { background: #f0803a; }
.nv-keys button.danger, .nv-keys button.danger label { color: #ff6961; }
.nv-keys button:disabled { opacity: 0.45; }
.nv-keys button.small { padding: 6px 12px; border-radius: 9px; }
.nv-keys checkbutton, .nv-keys radiobutton { outline: 0 solid #fff; }
.nv-keys checkbutton:focus, .nv-keys radiobutton:focus { outline-width: 2px; }
.nv-keys check, .nv-keys radio { background: #1c1c1e; border: 1px solid rgba(255,255,255,0.5); color: #fff; min-width: 18px; min-height: 18px; }
.nv-keys check:checked, .nv-keys radio:checked { background: #e67326; border-color: #e67326; }
"""


# ---- what nv-signer's reasons say (haven-go/cmd/nv-signer/README.md)

KINDS = {0: "your profile", 3: "your follow list", 10000: "your mute list", 10001: "your pinned notes", 10002: "your relay list",
         10003: "your bookmarks", 10004: "your communities", 10006: "your blocked relays", 10007: "your search relays",
         10009: "your groups list", 10015: "your interests", 10030: "your emoji list", 10050: "your message relays",
         10054: "your podcast list", 10063: "your media servers", 10064: "the list of podcasts you own",
         10154: "your podcast", 10164: "the list of podcasts you own", 30000: "a follow set", 30002: "a relay set",
         30003: "a bookmark set", 30030: "an emoji set", 30078: "an app's saved data"}


def count(n, one, many):
    return f"1 {one}" if n == 1 else f"{n:,} {many}"


# What a request to the vault does (haven-go/internal/box/routes_*.go). The rest shows the request itself.
VAULT = {"pair": "Start adding a device to your vault", "pair/confirm": "Let a new device into your vault",
         "devices/remove": "Remove a device from your vault",
         "backups/restore": "Restore a backup over what's in your vault now",
         "accounts/code": "Make a code that lets another account join your vault", "accounts/join": "Join a vault with this account",
         "accounts/add": "Add an account to your vault", "accounts/remove": "Remove an account from your vault",
         "move": "Move your vault to another folder", "sync/first": "Copy everything from another device into your vault",
         # The request says the route, not which of the two it is.
         "well-known-relays": "Turn checking the well-known relays for your messages on or off"}
HERE = ("127.0.0.1", "localhost", "::1")


def unquoted(text):
    """The page's text without quote marks, so it can't close ours and go on as if the app said it."""
    return "".join(c for c in text if c not in "\"\uff02\u201a\u201e\u2033\u275d\u275e\u301d\u301e\u301f" and unicodedata.category(c) not in ("Pi", "Pf"))


def vault_sentence(detail):
    """`detail`: "<host> <METHOD> <route>". Only exactly that gets words of its own."""
    host, _, asked = detail.partition(" ")
    method, _, route = asked.partition(" ")
    if method != "POST" or route not in VAULT:
        return f"Change your vault's settings: \u201c{detail}\u201d."
    return VAULT[route] + ("." if host in HERE else f", at \u201c{host}\u201d.")


def sentence(r):
    """One reason in words. `detail` comes from the page, so it is always in quotes."""
    kind, was, now, detail = r.get("kind", 0), r.get("was", 0), r.get("now", 0), unquoted(r.get("detail") or "")
    what, quoted = KINDS.get(kind, "a list"), f"\u201c{detail}\u201d"
    entries = count(now, "entry", "entries")
    return {
        "kind_not_listed": f"Sign something this app doesn't normally sign (kind {kind}).",
        "erase_account": "Ask relays to erase your whole account. This can't be undone.",
        "delete_account": "Delete this key from this computer.",
        "list_first": f"Save {what} for the first time on this computer, with {entries}. If you expect more, say no.",
        "list_emptied": f"Empty {what}. It had {count(was, 'entry', 'entries')}.",
        "list_shrank": f"Remove most of {what}: {now:,} of {was:,} entries would be left.",
        "profile_unclear": "Save a profile that isn't written the normal way.",
        "lightning_changed": f"Change where your zaps go: {quoted}.",
        "device_added": f"Let a device into your vault: {quoted}.",
        "delete_list": f"Delete {what}.",
        "delete_unclear": f"Delete something the app can't identify: {quoted}.",
        "many_deletions": f"Delete {now:,} things within 10 minutes.",
        "delete_media": "Delete a file from a media server.",
        "media_action": f"Do something unusual on a media server: {quoted}.",
        "vault_admin": vault_sentence(detail),
        "site_login": f"Log in to {quoted} to send it a request. After a yes, you won't be asked again for this site.",
        "wallet_changed": "Save a wallet connection that's new to this app to your account. If you didn't just connect or change "
                          "your wallet, say no.",
        "app_data": f"Overwrite an app's saved data: {quoted}.",
        "delete_backup": "Delete the backup of your wallet connection.",
    }.get(r.get("code"), "Do something this app doesn't normally do.")


def in_front():
    """Whether a window of ours has the keyboard."""
    return any(w.is_active() for w in Gtk.Window.list_toplevels())


# ---- the clipboard

class SecretClipboard:
    """Copies a key marked as a secret: clipboard histories (Klipper, CopyQ, wl-clipboard's watchers) skip what carries
    KDE's x-kde-passwordManagerHint. Gtk.Clipboard can't add that from Python, so a widget nobody sees owns the clipboard
    itself. Cleared once the person has been in another app and is back, and after CLEAR_S in any case, unless something
    else was copied since.

    GNOME's desktop reads whatever is copied, the moment it is copied, and puts it back when the owner clears it or ends.
    So a text request gets nothing while our own window is in front: whoever pastes is in another app."""
    TEXT = ("UTF8_STRING", "text/plain;charset=utf-8", "text/plain", "STRING")
    HINT = "x-kde-passwordManagerHint"

    def __init__(self):
        self.text, self.copied, self.away, self.timer, self.cleared = None, 0, 0, 0, None
        self.owner = Gtk.Invisible()
        self.owner.realize()
        self.owner.connect("selection-get", self._give)
        self.owner.connect("selection-clear-event", self._lost)

    def copy(self, text, cleared=lambda: None):
        self.text, self.copied, self.away, self.cleared = text.encode(), time.monotonic(), 0, cleared
        if not Gtk.selection_owner_set(self.owner, Gdk.SELECTION_CLIPBOARD, Gtk.get_current_event_time()):
            self.text = None
            return False
        # After every selection_owner_set, not once: on Wayland the offer goes with the copy, and only the mark was left.
        Gtk.selection_clear_targets(self.owner, Gdk.SELECTION_CLIPBOARD)
        Gtk.selection_add_targets(self.owner, Gdk.SELECTION_CLIPBOARD,
                                  [Gtk.TargetEntry.new(t, 0, 0) for t in self.TEXT] + [Gtk.TargetEntry.new(self.HINT, 0, 1)])
        self.timer = self.timer or GLib.timeout_add(250, self._look)
        return True

    def _look(self):
        away, self.away = self.away, 0 if in_front() else self.away + 1
        # Less than 3 looks isn't away: one of our windows closed, and the next one has the keyboard in a moment.
        if away > 2 and not self.away or time.monotonic() - self.copied >= CLEAR_S:
            self.clear()
        if self.text is None:
            self.timer = 0
        return self.text is not None

    def _give(self, _w, data, info, _time):
        if self.text is not None and (info or not in_front()):
            data.set(data.get_target(), 8, b"secret" if info else self.text)

    def _lost(self, *_):
        self.text = None
        return False

    def clear(self):
        if self.text is not None:
            Gtk.selection_owner_set(None, Gdk.SELECTION_CLIPBOARD, Gdk.CURRENT_TIME)
            self.text = None
            self.cleared()


# ---- one window, its pages

def label(text, *classes, **props):
    w = Gtk.Label(label=text, xalign=0, wrap=True, wrap_mode=Pango.WrapMode.WORD_CHAR, max_width_chars=48, **props)
    for c in classes:
        w.get_style_context().add_class(c)
    if "mono" in classes:  # a key: Pango would put a hyphen where it wraps, and someone would write it down
        plain = Pango.AttrList()
        plain.insert(Pango.attr_insert_hyphens_new(False))
        w.set_attributes(plain)
        w.set_line_wrap_mode(Pango.WrapMode.CHAR)
    return w


class Screen(Gtk.Window):
    """A window over the app's, one page at a time. `finish(result)` closes it and answers, once. What is in the app's
    window can't be used meanwhile. The window isn't modal: GTK then drops the app's own close, and a logout waits for it."""

    def __init__(self, screens, done, cancelled=None):
        super().__init__(title="Nostr Vault", resizable=False, default_width=460,
                         window_position=Gtk.WindowPosition.CENTER_ON_PARENT, type_hint=Gdk.WindowTypeHint.DIALOG)
        self.screens, self.keys, self.done = screens, screens.keys, done
        self.closes_as = cancelled  # what closing the window answers
        self.busy = False
        parent = screens.parent()
        self.under = None
        if parent is not None:
            self.set_transient_for(parent)
            # The keyboard comes back here when the app's window is clicked: nothing in it takes any.
            self.under = parent, parent.get_child(), parent.get_focus(), parent.connect(
                "focus-in-event", lambda *_: self.get_visible() and self.present())
            if parent.get_child() is not None:
                parent.get_child().set_sensitive(False)
        self.get_style_context().add_class("nv-keys")
        self.scroll = Gtk.ScrolledWindow(hscrollbar_policy=Gtk.PolicyType.NEVER, propagate_natural_height=True)
        area = self.get_screen().get_display().get_monitor(0)
        self.scroll.set_max_content_height(max(320, area.get_workarea().height - 80) if area else 640)
        self.add(self.scroll)
        self.connect("delete-event", self._close)
        self.connect("key-press-event", self._key)
        nv_keys.Unreadable.begin()

    def _key(self, _w, event):
        if event.keyval == Gdk.KEY_Escape:
            self._close()
            return True
        return False

    def _close(self, *_):
        if not self.busy:
            self.finish(self.closes_as)
        return True

    def finish(self, result):
        done, self.done = self.done, None
        if done is None:
            return
        self.error = None
        self.destroy()
        self._give_back()
        nv_keys.Unreadable.end()
        self.screens.finished()
        done(result)

    def _give_back(self):
        """The app's window can be used again, from where it was. What is in it may be another widget by now (nv_paint.py)."""
        if self.under is None or self.under[0].in_destruction():
            return
        parent, child, focus, handler = self.under
        parent.disconnect(handler)
        for w in {child, parent.get_child()} - {None}:
            w.set_sensitive(True)
        if focus is not None and focus.get_toplevel() is parent:
            focus.grab_focus()

    def page(self, title, lead):
        """Starts a page; the old one and what was typed in it are gone."""
        self.error = None
        old = self.scroll.get_child()
        if old is not None:
            old.destroy()
        self.box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8, margin=28)
        self.scroll.add(self.box)
        heading = label(title, "heading")
        heading.get_accessible().set_role(Atk.Role.HEADING)
        self.box.add(heading)
        self.heard = []
        if lead:
            self.text(lead, "lead", margin_bottom=12)
        self.locked = []
        self.set_title(title)
        self.get_accessible().set_description(lead or "")

    def text(self, text, *classes, **props):
        """Words that explain the page. A screen reader stops only at what can have the focus, so show() has it read them there."""
        self.box.add(label(text, *classes, **props))
        self.heard.append(text)

    def field(self, name, secret=True, note=None):
        head = label(name, "field", margin_top=6)
        entry = Gtk.Entry(visibility=not secret, activates_default=True, hexpand=True,
                          input_purpose=Gtk.InputPurpose.PASSWORD if secret else Gtk.InputPurpose.FREE_FORM)
        head.set_mnemonic_widget(entry)
        if secret:
            entry.set_input_hints(Gtk.InputHints.NO_SPELLCHECK)
            entry.set_property("caps-lock-warning", True)
        self.box.add(head)
        self.box.add(entry)
        if note:
            self.box.add(label(note, "note"))
            entry.get_accessible().set_description(note)
        self.locked.append(entry)
        entry.head = head
        return entry

    def status(self):
        """The line that says what went wrong, or what is going on. Read out when it changes."""
        self.error = label("", "note", margin_top=6)
        self.error.get_accessible().set_role(Atk.Role.ALERT)
        self.error.set_no_show_all(True)
        self.box.add(self.error)

    def say(self, text, bad=False, focus=None):
        style = self.error.get_style_context()
        (style.add_class if bad else style.remove_class)("error")
        self.error.set_text(text)
        self.error.set_visible(bool(text))
        self.error.get_accessible().set_name(text)
        if focus is not None:
            focus.grab_focus()

    def button(self, text, act, *classes, default=False, into=None):
        b = Gtk.Button(label=text)
        for c in classes:
            b.get_style_context().add_class(c)
        b.connect("clicked", lambda *_: act())
        (into or self.box).add(b)
        if into is None:
            self.locked.append(b)
        if default:
            b.set_can_default(True)
            self.set_default(b)
        return b

    def cancel_button(self, text="Cancel"):
        return self.button(text, self._close)

    def show(self, focus=None):  # noqa: A003
        self.show_all()
        self.resize(460, 1)
        if focus is not None:
            a = focus.get_accessible()
            a.set_description(" ".join([*self.heard, a.get_description() or ""]).strip())
            focus.grab_focus()
        self.present()

    def work(self, work, done, doing="Working… Your computer may ask to unlock its keyring.", focus=None):
        """Runs it on the keys' thread with the page held still. A Trouble is said on the page."""
        self.busy = True
        had = self.get_focus()  # a control that can't be used loses it
        for w in self.locked:
            w.set_sensitive(False)
        self.say(doing)

        def back(result, trouble):
            self.busy = False
            if self.done is None:
                return
            for w in self.locked:
                w.set_sensitive(True)
            if had is not None and self.get_focus() is None:
                had.grab_focus()
            if trouble is not None:
                self.say(str(trouble), bad=True, focus=focus)
            else:
                self.say("")
                done(result)

        self.screens.work.do(work, back)

    # ---- pages used by more than one screen

    def new_password(self):
        one = self.field("Password", note=f"{nv_keys.MIN_PASSWORD} characters or more. It locks your key on this computer. "
                                          "Nobody can reset it.")
        return one, self.field("Password again")

    def passwords_match(self, one, two):
        try:
            nv_keys.check_new_password(one.get_text())
        except nv_keys.Trouble as e:
            self.say(str(e), bad=True, focus=one)
            return False
        if one.get_text() != two.get_text():
            self.say("The two passwords aren't the same.", bad=True, focus=two)
            return False
        return True

    def secret(self, name, value, hidden=False):
        """A key with Copy, and Show when it starts hidden. It can't be selected with the mouse: a selection goes to
        the middle-click clipboard, which nothing clears."""
        self.box.add(label(name, "field", margin_top=6))
        card = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=10)
        card.get_style_context().add_class("card")
        dots = "\u2022" * 24
        text = label(dots if hidden else value, "mono")
        text.get_accessible().set_name(f"{name}, hidden" if hidden else f"{name}: {value}")
        card.add(text)
        row = Gtk.Box(spacing=8)

        def show_it():
            hide = text.get_text() == value
            text.set_text(dots if hide else value)
            text.get_accessible().set_name(f"{name}, hidden" if hide else f"{name}: {value}")
            eye.set_label("Show" if hide else "Hide")
            eye.get_accessible().set_name(("Show " if hide else "Hide ") + name)

        def copy_it():
            line, said = self.error, "Copied. Paste it, then come back here to clear it."

            def cleared():
                if self.error is line and line.get_text() == said:
                    self.say("Cleared from the clipboard.")

            ok = self.screens.clipboard().copy(value, cleared)
            self.say(said if ok else "It couldn't be copied.", bad=not ok)

        if hidden:
            eye = self.button("Show", show_it, "small", into=row)
            eye.get_accessible().set_name("Show " + name)
        self.button("Copy", copy_it, "small", into=row).get_accessible().set_name("Copy " + name)
        card.add(row)
        self.box.add(card)


class KeyScreens:
    """`parent()`: the app's window, or None. See the top of this file."""

    def __init__(self, keys, parent=lambda: None):
        self.keys, self.parent = keys, parent
        self.work = nv_keys.KeyWork(GLib.idle_add)
        self.waiting, self.current = [], None
        self._clipboard = None
        css = Gtk.CssProvider()
        css.load_from_data(CSS)
        Gtk.StyleContext.add_provider_for_screen(Gdk.Screen.get_default(), css, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION + 1)

    def clipboard(self):
        self._clipboard = self._clipboard or SecretClipboard()
        return self._clipboard

    def open(self, build, done, cancelled=None):
        entry = (build, done, cancelled)
        self.waiting.append(entry)
        self._next()
        return entry

    def tell(self, build, done):
        """A screen with something the person has to read: only they close it (nv_bridge.py)."""
        return self.open(build, done)

    def _next(self):
        if self.current is None and self.waiting:
            build, done, cancelled = self.waiting.pop(0)
            self.current = Screen(self, done, cancelled)
            build(self.current)

    def finished(self):
        self.current = None
        GLib.idle_add(lambda: self._next() and False)

    def end(self):
        """Closes what is open (as Cancel would), ends nv-signer and waits for it."""
        waiting, self.waiting = self.waiting, []
        if self.current is not None:
            self.current.finish(self.current.closes_as)
        for _build, done, cancelled in waiting:
            done(cancelled)
        if self._clipboard is not None:
            self._clipboard.clear()
        self.work.stop()
        self.keys.end()

    # ---- a key for this computer

    def add(self, done):
        def build(s):
            s.page("Keep a key on this computer", "The app signs with it here. The web page never sees it.")
            first = s.button("Make a new key", lambda: self._make(s), "main", default=True)
            s.button("I have a key", lambda: self._bring(s))
            s.cancel_button()
            s.show(first)
        self.open(build, done)

    def make(self, done):
        self.open(self._make, done)

    def _make(self, s):
        s.page("Make your key", "First choose a password for it. Then you'll see your new key.")
        one, two = s.new_password()
        s.status()

        def go():
            if s.passwords_match(one, two):
                password = one.get_text()
                s.work(lambda: self.keys.make(password), lambda saved: self._made(s, saved), focus=one)

        s.button("Make my key", go, "main", default=True)
        s.cancel_button()
        s.show(one)

    def _made(self, s, saved):
        s.closes_as = saved  # it is on the disk: closing the window doesn't undo that
        s.page("Save your secret key", "It's your account. If this computer breaks, it's the only way back in, and nobody can "
                                       "replace it. Keep it somewhere safe and don't share it.")
        s.secret("Your secret key", saved.nsec, hidden=True)
        s.secret("Your public name (npub)", nv_keys.npub(saved.pubkey))
        self._keyring_note(s, saved)
        s.status()
        tick = Gtk.CheckButton(label="I saved my secret key", margin_top=8)
        s.box.add(tick)
        ready = s.button("Continue", lambda: s.finish(saved), "main", default=True)
        ready.set_sensitive(False)
        tick.connect("toggled", lambda *_: ready.set_sensitive(tick.get_active()))
        s.show(tick)
        saved.nsec = None  # this page has it, until it closes

    @staticmethod
    def _keyring_note(s, saved):
        if not saved.remembered:
            s.text("This computer's keyring didn't take the password, so you'll type it each time you open the app.",
                   "note", margin_top=6)

    def bring(self, done):
        self.open(self._bring, done)

    def _bring(self, s):
        s.page("Bring in your key", "Paste your secret key (nsec) or a locked key (ncryptsec).")
        key = s.field("Your key")
        note = "The password this locked key was made with."
        one, two = s.new_password()
        fresh = one.get_accessible().get_description()
        one_note = s.box.get_children()[s.box.get_children().index(one) + 1]
        s.status()

        def changed(*_):
            s.say("")
            locked = key.get_text().strip().lower().startswith("ncryptsec1")
            for w in (two, two.head):
                w.set_visible(not locked)
            one_note.set_text(note if locked else fresh)
            one.get_accessible().set_description(note if locked else fresh)

        def go():
            text, password = key.get_text(), one.get_text()
            if not text.strip().lower().startswith(("nsec1", "ncryptsec1")):
                s.say("A secret key starts with nsec1, a locked one with ncryptsec1.", bad=True, focus=key)
            elif not two.get_visible() or s.passwords_match(one, two):
                s.work(lambda: self.keys.bring(text, password), lambda saved: self._brought(s, saved), focus=one)

        key.connect("changed", changed)
        s.button("Keep it on this computer", go, "main", default=True)
        s.cancel_button()
        s.show(key)

    def _brought(self, s, saved):
        if saved.remembered:
            s.finish(saved)
            return
        s.closes_as = saved
        s.page("Your key is on this computer", None)
        self._keyring_note(s, saved)
        s.show(s.button("Continue", lambda: s.finish(saved), "main", default=True))

    def move(self, ncryptsec, pubkey, done):
        def build(s):
            s.page("Move your key into the app", "Type the password you chose when this key was locked. The copy in the "
                                                 "browser part goes away once the app has it.")
            self._account(s, pubkey)
            one = s.field("Password")
            s.status()

            def go():
                password = one.get_text()
                s.work(lambda: self.keys.bring(ncryptsec, password, account=pubkey), lambda saved: self._brought(s, saved), focus=one)

            s.button("Move it", go, "main", default=True)
            s.cancel_button()
            s.show(one)
        self.open(build, done)

    @staticmethod
    def _account(s, pubkey):
        s.box.add(label(nv_keys.npub(pubkey), "mono", "card"))

    # ---- unlock

    def unlock(self, pubkey, done):
        """The keyring is asked first, and only shows its own prompt. The screen comes when it has no answer, or has
        kept us waiting and its prompt isn't in front (we'd cover it): its password box works either way."""
        waiting = nv_keys.Waiting()
        # entry: the screen is asked for, maybe behind another one. screen: it is up. text, bad: what it says first.
        state = {"over": False, "asked": True, "entry": None, "screen": None, "text": "", "bad": False}

        def answered(ok, trouble):
            if state["over"]:
                return
            state["asked"] = False
            s, text, bad = state["screen"], str(trouble) if trouble else "", bool(trouble)
            if ok:
                state["over"] = True
                if s is not None:
                    s.finish(True)
                    return
                if state["entry"] is not None:  # its turn hasn't come, and it isn't needed any more
                    self.waiting.remove(state["entry"])
                done(True)
            elif s is None:
                show(text, bad)
            elif not s.busy:
                s.say(text, bad)

        def late():
            if not state["over"] and state["entry"] is None and state["asked"]:
                if self.parent() is not None and not in_front():
                    return True
                show("Waiting for this computer's keyring. You can type the password instead.")
            return False

        def finished(ok):
            state["over"] = True
            waiting.cancel()
            done(ok)

        def show(text, bad=False):
            state.update(text=text, bad=bad)
            if state["entry"] is None:
                state["entry"] = True  # open() can build it at once
                state["entry"] = self.open(build, finished, cancelled=False)

        def build(s):
            state["screen"] = s
            s.page("Unlock your key", "Type the password that locks your key on this computer.")
            self._account(s, pubkey)
            one = s.field("Password")
            s.status()

            def go():
                password = one.get_text()
                waiting.cancel()  # the keyring's turn is over: ours is next on the thread

                def opened(_):
                    self.keys.keyring.remember(pubkey, password)
                    s.finish(True)

                s.work(lambda: self.keys.open(pubkey, password), opened, doing="Unlocking…", focus=one)

            s.button("Unlock", go, "main", default=True)
            s.cancel_button("Not now")
            s.show(one)
            s.say(state["text"], state["bad"])

        self.work.do(lambda: self.keys.open_remembered(pubkey, waiting), answered)
        GLib.timeout_add(1500, late)

    # ---- back up, sign out

    def back_up(self, pubkey, done):
        self.open(lambda s: self._back_up(s, pubkey, lambda: s.finish(None)), done)

    def _back_up(self, s, pubkey, after):
        s.page("Back up your key", "Keep a copy somewhere other than this computer.")
        self._account(s, pubkey)
        locked = Gtk.RadioButton(label="Locked key (ncryptsec). Safest: it needs your password", margin_top=8)
        plain = Gtk.RadioButton(label="Secret key (nsec). Anyone who sees it has your account", group=locked)
        for r in (locked, plain):
            r.get_child().set_line_wrap(True)
            s.box.add(r)
            s.locked.append(r)
        one = s.field("Password", note="Typed again here, so nobody else at this computer can do it.")
        s.status()

        def go():
            form, password = "nsec" if plain.get_active() else "ncryptsec", one.get_text()
            s.work(lambda: self.keys.back_up(pubkey, password, form), lambda key: self._backup(s, pubkey, form, key, after),
                   doing="Working…", focus=one)

        s.button("Continue", go, "main", default=True)
        s.button("Cancel", after)
        s.show(one)

    def _backup(self, s, pubkey, form, key, after):
        if form == "nsec":
            s.page("Your secret key", "Anyone who sees it can post as you and read your messages. Don't paste it into a "
                                      "website or a chat.")
            s.secret("Secret key", key, hidden=True)
        else:
            s.page("Your locked key", "It opens with the password you just typed, in this app or another Nostr app that takes "
                                      "an ncryptsec.")
            s.secret("Locked key", key)
            s.button("Save it to a file…", lambda: self._save_file(s, pubkey, key))
        s.status()
        s.show(s.button("Done", after, "main", default=True))

    def _save_file(self, s, pubkey, key):
        ask = Gtk.FileChooserNative.new("Save your locked key", s, Gtk.FileChooserAction.SAVE, "Save", "Cancel")
        ask.set_do_overwrite_confirmation(True)
        ask.set_current_name(f"nostr-key-{nv_keys.npub(pubkey)[:12]}.txt")
        path = ask.get_filename() if ask.run() == Gtk.ResponseType.ACCEPT else None
        ask.destroy()
        if path and s.done is not None:
            s.work(lambda: write_copy(path, key), lambda _: s.say(f"Saved as {os.path.basename(path)}."), doing="Saving…")

    def sign_out(self, pubkeys, done):
        def build(s):
            one = len(pubkeys) == 1
            s.page("Have you saved your key?" if one else "Have you saved your keys?",
                   "Signing out deletes it from this computer. Without a copy, the account is gone for good." if one else
                   f"This deletes {len(pubkeys)} keys from this computer. Without copies, the accounts are gone for good.")
            for pk in pubkeys:
                self._account(s, pk)

            def back_up(left=tuple(pubkeys)):
                if left:
                    self._back_up(s, left[0], lambda: back_up(left[1:]))
                else:
                    build(s)

            first = s.button("Back up first", back_up, "main", default=True)
            s.button("Sign out and delete", lambda: s.finish(True), "danger")
            s.cancel_button()
            s.show(first)
        self.open(build, done, cancelled=False)

    def delete(self, pubkey, done):
        def deleted(gone, trouble):
            if trouble is not None or gone:
                done(trouble)
            else:
                self.tell(lambda s: self._password_left(s, seen=gone is False), done)
        self.work.do(lambda: self.keys.delete(pubkey), deleted)

    @staticmethod
    def _password_left(s, seen):
        s.page("Your password is still in the keyring" if seen else "Your password may still be in the keyring",
               "Your key is deleted from this computer, but the app couldn't "
               + ("remove its password from" if seen else "check that its password is gone from") + " this computer's keyring.")
        s.text("To remove it, open \u201cPasswords and Keys\u201d (on KDE, \u201cKWalletManager\u201d), unlock the "
               "keyring and delete \u201cNostr Vault key password\u201d.", "card")
        s.show(s.button("OK", lambda: s.finish(None), "main", default=True))

    # ---- what the page asks for

    def page(self, op, done, **fields):
        def back(res, trouble):
            ask = (res or {}).get("ask")
            if not ask:
                done(res, trouble)
                return
            self.open(lambda s: self._question(s, ask.get("why") or [{}]),
                      lambda yes: self.work.do(lambda: self.keys.answer(ask["token"], yes),
                                               lambda r, t: done(r, t or (None if r else nv_keys.Trouble("declined", "You said no, so nothing was done.")))),
                      cancelled=False)
        self.work.do(lambda: self.keys.page(op, **fields), back)

    def _question(self, s, why):
        s.page("Is this you?", "Nostr Vault wants to:")
        for r in why:
            s.text(sentence(r), "card")
        s.text("If you didn't just do this, say no.", "note", margin_top=6)
        no = s.button("No", lambda: s.finish(False), "main", default=True)
        s.button("Yes, do it", lambda: s.finish(True))
        s.show(no)


def write_copy(path, key):
    """A copy of the locked key where the person chose, on the disk before we say so. An older copy there stays whole
    until the new one is written and read back."""
    new = None
    try:
        path = os.path.realpath(path)  # a link stays a link
        if os.path.exists(path) and not os.path.isfile(path):
            raise OSError
        fd, new = tempfile.mkstemp(prefix=".nostr-key-", dir=os.path.dirname(path))  # 0600
        with os.fdopen(fd, "w", encoding="ascii") as f:
            f.write(key + "\n")
            f.flush()
            os.fsync(f.fileno())
        with open(new, encoding="ascii") as f:
            if f.read().strip() != key:
                raise OSError
        os.replace(new, path)
    except (OSError, ValueError):
        if new:
            try:
                os.unlink(new)
            except OSError:
                pass
        raise nv_keys.Trouble("not_saved", "The file couldn't be saved there. Try another place.") from None
    try:
        fd = os.open(os.path.dirname(path), os.O_RDONLY | os.O_DIRECTORY)
        try:
            os.fsync(fd)
        finally:
            os.close(fd)
    except OSError:
        pass  # some USB sticks and shared folders can't; the file itself is written
