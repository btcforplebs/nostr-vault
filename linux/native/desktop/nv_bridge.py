"""Between the vault's page and the key on this computer. The page asks (web-vault/src/signer/APP_SIGNER.md has every
message), this checks who asks, and nv_key_ui.py's screens and nv-signer do it. The page never gets the key, a password
or a word of the app's: only an answer or a code.

Only the vault's own page can ask:
  1. The handler is in a script world of its own (WORLD), so no page, frame or mini app has it. WebKitGTK 2.40+; on an
     older one this sign-in isn't offered.
  2. PAGE_SCRIPT, the only thing in that world, runs in the top page alone, at the vault's exact address and the path /.
     It passes requests from the page's events, and the answers back.
  3. Each request is checked here again: the window shows the vault, at that exact address.
  4. The vault's port is held by the one who should hold it (nv_port.py). If not, nv-signer ends and the window waits.
  5. A request belongs to the page load that asked. 3 and 4 are checked again before its answer goes out, and when the
     page goes, its requests, their boxes and its sign-out tokens go too: the next page hears nothing of them.
Code in the vault's own page can still ask, as the page itself does, and so can a frame from the vault's own address (it
can reach into the page around it): nv-signer and its questions are for that.

An earlier version loaded the page without 4, so a file served by someone else may still be in the page's offline copy.
That copy is thrown away once, before the first key is offered (forget_old_copy).
"""
import json
import os
import re
import secrets
import urllib.parse

from gi.repository import GLib

import nv_keys
import nv_port

WORLD = "nvSigner"
HANDLER = "nvSigner"
VERSION = 1
OPS = ("hello", "sign", "encrypt", "decrypt", "add", "move", "backup", "signout", "delete")
CODES = {"cancelled", "declined", "locked", "no_key", "signer_gone", "wrong_place", "secret_key", "mesh", "no_server",
         "unclear_login", "wrong_date", "bad_request", "not_saved"}
ID = re.compile(r"[0-9a-f]{32}")
TRIES = 3  # a key that opened and is closed again at once: another account's request got in between
CLEARED = "offline-copy-cleared"

# The pattern can't have a port (WebKit takes none), and also covers napplet-frame.html: the script checks both itself.
PATTERN = "http://127.0.0.1/*"
PAGE_SCRIPT = """(() => {
  const here = () => window === window.top && location.origin === %(origin)s && location.pathname === "/"
  if (!here()) return
  const app = window.webkit.messageHandlers.%(handler)s
  window.addEventListener("nv-signer-ask", e => {
    const ask = e.detail
    if (typeof ask !== "string" || !here()) return
    app.postMessage(ask).then(answer => {
      if (typeof answer === "string" && here()) window.dispatchEvent(new CustomEvent("nv-signer-answer", { detail: answer }))
    }, () => {})
  })
})()"""


def is_page(uri, origin):
    """Whether an address is the vault's page: exactly our origin and the path /. Never a prefix: another port, a user
    name or a longer host can start the same."""
    try:
        u, ours = urllib.parse.urlsplit(uri or ""), urllib.parse.urlsplit(origin)
    except ValueError:
        return False
    return (u.scheme, u.netloc, u.path) == (ours.scheme, ours.netloc, "/")


class Ask:
    """One request of the page. `over`: answered, or the page stopped waiting."""

    def __init__(self, id_, tapped, reply):
        self.id, self.tapped, self.reply, self.over = id_, tapped, reply, False


class Tagged:
    """A screen's done, with the request the screen is for (None: the unlock box, which many can wait for).
    `stays`: it tells the person something they have to read, so it outlives the request and its page."""

    def __init__(self, done, ask, stays=False):
        self.done, self.ask, self.stays = done, ask, stays

    def __call__(self, result):
        self.done(result)


def screens_for_the_page(keys, parent, wanted):
    """KeyScreens that know which request each screen is for, so a request the page gave up closes its own and no other.
    `wanted()`: whether anyone still waits for an unlock box. nv_key_ui loads here, not in a tray with no window."""
    import nv_key_ui

    class PageScreens(nv_key_ui.KeyScreens):
        ask = None

        def __init__(self):
            super().__init__(keys, parent)
            do = self.work.do
            self.work.do = lambda work, done: do(work, self.under(self.ask, done))

        def under(self, ask, fn):
            """fn, with the screens it opens being that request's."""
            def run(*args):
                was, self.ask = self.ask, ask
                try:
                    return fn(*args)
                finally:
                    self.ask = was
            return run

        def open(self, build, done, cancelled=None):  # noqa: A003
            if self.ask.over if self.ask else not wanted():
                done(cancelled)
                return None
            return super().open(build, Tagged(done, self.ask), cancelled)

        def tell(self, build, done):
            return super().open(build, Tagged(done, self.ask, stays=True))

        def telling(self):
            return any(e[1].stays for e in self.waiting) or (self.current is not None and getattr(self.current.done, "stays", False))

        def drop(self, ask):
            """Closes the request's screen, as Cancel would, but none that stays."""
            for entry in [e for e in self.waiting if e[1].ask is ask and not e[1].stays]:
                self.waiting.remove(entry)
                entry[1](entry[2])
            screen = self.current
            if screen is not None and isinstance(screen.done, Tagged) and screen.done.ask is ask and not screen.done.stays:
                screen.finish(screen.closes_as)

    return PageScreens()


class Bridge:
    """`app`: the window's App (window, view, page, env, origin, load_waiting). `port()`: the vault's port.
    `box_npub()`: the vault's mesh npub, or "". `data`: the window's data folder. `program`: nv-signer."""

    def __init__(self, app, log, flatpak, port, box_npub, data, program):
        self.app, self.log, self.flatpak, self.port, self.box_npub = app, log, flatpak, port, box_npub
        self.data, self.program = data, program
        self.keyring = None  # one for all windows: it has a thread
        self.offered = False  # this window has the hidden handler
        self._forget()

    def _forget(self):
        self.screens = None
        self.live = {}  # id -> Ask
        self.unlocks = {}  # pubkey -> [(Ask, what to do again)], behind one password box
        self.refused = set()  # pubkeys whose box was closed: no new one until the person does something
        self.agreed = {}  # token -> (the pubkeys it was asked for, those with a key here then)

    # ---- the window's side

    def watch(self, ucm):
        """A window opens: the hidden handler. Its script comes with the page (load)."""
        self.offered = hasattr(ucm, "register_script_message_handler_with_reply") and os.access(self.program, os.X_OK)
        self.ucm, self.script = ucm, None
        if not self.offered:
            return
        ucm.register_script_message_handler_with_reply(HANDLER, WORLD)
        ucm.connect("script-message-with-reply-received::" + HANDLER, self.received)

    def follow(self, win, view):
        """A new page has none of the old one's requests. The window's end is nv-signer's, whatever closes it: closing
        starts the app over (App.restart_as_tray, nv_paint's restart), and that waits for every child."""
        from gi.repository import WebKit2
        # COMMITTED: the old page is gone, and the new one's script hasn't run yet.
        view.connect("load-changed", lambda _v, e: e == WebKit2.LoadEvent.COMMITTED and self.page_gone())
        view.connect("web-process-terminated", lambda *_: self.page_gone())
        win.connect("destroy", lambda *_: self.close())

    def close(self):
        screens = self.screens
        for ask in self.live.values():
            ask.over = True
        self._forget()
        if screens is not None:
            screens.end()

    def telling(self):
        """The person still has something to read: the app doesn't start over now (nv_paint.Checker.restart)."""
        return self.screens is not None and self.screens.telling()

    def port_held(self):
        return nv_port.held(self.port(), self.flatpak)

    def may_load(self, uri):
        """Before the window goes to an address: False when it is the vault's and someone else may be answering there.
        The window then waits, without nv-signer."""
        if not (uri + "/").startswith(self.app.origin() + "/") or self.port_held():
            return True
        self.leave()
        return False

    def leave(self):
        self.log("the vault's port isn't held by the vault: not loading its page")
        self.close()
        GLib.idle_add(lambda: self.app.window is not None and self.app.page == "vault" and self.app.load_waiting(None) and False)

    def load(self, view, uri):
        """Loads the vault's page, unless the window goes elsewhere first."""
        from gi.repository import WebKit2

        def go():
            if self.app.view is view and self.app.page == "vault":
                view.load_uri(uri)

        if self.offered:
            if self.script is not None:  # the port may be new: setup picks it
                self.ucm.remove_script(self.script)
            self.script = WebKit2.UserScript.new_for_world(
                PAGE_SCRIPT % {"origin": json.dumps(self.app.origin()), "handler": HANDLER},
                WebKit2.UserContentInjectedFrames.TOP_FRAME, WebKit2.UserScriptInjectionTime.START, WORLD, [PATTERN], None)
            self.ucm.add_script(self.script)
        self.forget_old_copy(view.get_context(), go)

    def forget_old_copy(self, ctx, then):
        """Throws away the page's service worker and the files it and WebKit keep, once ever, then then(). Sign-ins and
        everything else the page stores stay."""
        mark = os.path.join(self.data, CLEARED)
        if os.path.exists(mark):
            then()
            return
        from gi.repository import WebKit2
        t = WebKit2.WebsiteDataTypes
        kinds = t.SERVICE_WORKER_REGISTRATIONS | t.DOM_CACHE | t.DISK_CACHE | t.MEMORY_CACHE

        def cleared(manager, res):
            try:
                manager.clear_finish(res)
                os.makedirs(self.data, exist_ok=True)
                with open(mark, "w", encoding="ascii") as f:
                    f.write("1\n")
            except (GLib.Error, OSError) as e:
                self.offered = False  # the next window tries again; until then no key is offered
                self.log("couldn't clear the page's old offline copy: " + repr(e))
            then()

        ctx.get_website_data_manager().clear(kinds, 0, None, cleared)

    # ---- the page's side

    def received(self, _ucm, value, reply):
        from gi.repository import JavaScriptCore
        ctx = value.get_context()

        def back(answer):
            reply.return_value(JavaScriptCore.Value.new_null(ctx) if answer is None
                               else JavaScriptCore.Value.new_string(ctx, json.dumps(answer)))

        self.take(value.to_string() if value.is_string() else "", back)
        return True

    def take(self, text, back):
        """One message of the page. Nothing here logs what is in it."""
        try:
            q = json.loads(text)
        except ValueError:
            q = None
        id_ = q.get("id") if isinstance(q, dict) else None
        if not isinstance(id_, str) or not ID.fullmatch(id_) or q.get("v") != VERSION or id_ in self.live:
            back(None)
            return
        if q.get("op") == "stop":
            self.stop(self.live.get(q.get("stop")) if isinstance(q.get("stop"), str) else None)
            back(None)
            return
        ask = self.live[id_] = Ask(id_, q.get("tapped") is True, back)
        if not self.offered or not self.on_page():
            self.fail(ask, "wrong_place")
        elif not self.port_held():
            for other in list(self.live.values()):
                self.fail(other, "wrong_place")
            self.leave()
        elif q.get("op") not in OPS:
            self.fail(ask, "bad_request")
        else:
            self.start()
            try:
                self.screens.under(ask, getattr(self, "_" + q["op"]))(ask, q)
            except nv_keys.Trouble as e:
                self.fail(ask, e.code)
            except Exception:  # noqa: BLE001 - not logged: it may quote the request
                self.fail(ask, "internal")

    def on_page(self):
        app = self.app
        return app.page == "vault" and app.view is not None and is_page(app.view.get_uri(), app.origin())

    def start(self):
        if self.screens is None:
            self.keyring = self.keyring or nv_keys.Keyring()
            keys = nv_keys.Keys(os.path.join(self.data, "keys"), self.box_npub, self.program, self.keyring)
            self.screens = screens_for_the_page(keys, lambda: self.app.window, self.box_wanted)

    def reply(self, ask, answer):
        if ask.over:
            return
        ask.over = True
        self.live.pop(ask.id, None)
        ask.reply({"v": VERSION, "id": ask.id, **answer})

    def answer(self, ask, **fields):
        """Only to the page that asked, where it asked: a question can stand for minutes."""
        if self.on_page() and self.port_held():
            self.reply(ask, {"ok": True, **fields})
        else:
            self.fail(ask, "wrong_place")

    def fail(self, ask, code):
        self.reply(ask, {"error": {"code": code if code in CODES else "internal"}})

    def stop(self, ask):
        """The page doesn't wait for this one any more: its question is a no."""
        if ask is None or ask.over:
            return
        ask.over = True
        self.live.pop(ask.id, None)
        if self.screens is not None:
            self.screens.drop(ask)
            if not self.box_wanted():
                self.screens.drop(None)

    def page_gone(self):
        for ask in list(self.live.values()):
            self.stop(ask)
        self.agreed.clear()

    # ---- what it can ask for

    def here(self, pubkey):
        """The account, when its key is on this computer."""
        if not isinstance(pubkey, str) or not nv_keys.PUBKEY.fullmatch(pubkey):
            raise nv_keys.Trouble("bad_request", "")
        if pubkey not in self.screens.keys.accounts():
            raise nv_keys.Trouble("no_key", "")
        return pubkey

    def _hello(self, ask, _q):
        keys = self.screens.keys
        self.answer(ask, keys=keys.accounts(), made=keys.made())

    def _sign(self, ask, q):
        if not isinstance(q.get("event"), dict):
            raise nv_keys.Trouble("bad_request", "")
        more = {"deleted": q["deleted"]} if isinstance(q.get("deleted"), list) else {}
        self.use(ask, "sign", "event", self.here(q.get("pubkey")), event=q["event"], **more)

    def _encrypt(self, ask, q):
        fields = {k: q.get(k) for k in ("scheme", "peer", "text")}
        if not all(isinstance(v, str) for v in fields.values()):
            raise nv_keys.Trouble("bad_request", "")
        self.use(ask, q["op"], "text", self.here(q.get("pubkey")), **fields)

    _decrypt = _encrypt

    def use(self, ask, op, wants, pubkey, tries=1, **fields):
        """nv-signer does it. When the key isn't open (none is, or another account's), it is unlocked and asked again.
        nv-signer that ended starts again with none open."""
        shut = ("not_open", "wrong_account")

        def done(res, trouble):
            if ask.over:
                return
            if trouble is None:
                self.answer(ask, **{wants: res[wants]})
            elif trouble.code in shut + ("signer_gone",) and tries < TRIES:
                again = self.screens.under(ask, lambda: self.use(ask, op, wants, pubkey, tries + 1, **fields))
                if trouble.code in shut:
                    self.unlock(ask, pubkey, again)
                else:
                    again()
            else:
                self.fail(ask, "locked" if trouble.code in shut else trouble.code)

        self.screens.page(op, done, pubkey=pubkey, **fields)

    def box_wanted(self):
        return any(not ask.over for waiting in self.unlocks.values() for ask, _again in waiting)

    def unlock(self, ask, pubkey, again):
        """One box however many wait. Closed by the person, it stays closed until they do something: the page also asks
        by itself (relay logins, new messages), and a box that keeps coming back can't be dismissed."""
        if pubkey in self.unlocks:
            self.unlocks[pubkey].append((ask, again))
            return
        if pubkey in self.refused and not ask.tapped:
            self.fail(ask, "locked")
            return
        self.unlocks[pubkey] = [(ask, again)]

        def done(ok):
            waiting = [(a, f) for a, f in self.unlocks.pop(pubkey, []) if not a.over]
            if ok:
                self.refused.discard(pubkey)
            elif waiting:
                self.refused.add(pubkey)
            for one, retry in waiting:
                if ok:
                    retry()
                else:
                    self.fail(one, "locked")

        self.screens.under(None, self.screens.unlock)(pubkey, done)

    def _saved(self, ask):
        return lambda saved: self.fail(ask, "cancelled") if saved is None else self.answer(ask, pubkey=saved.pubkey)

    def _add(self, ask, _q):
        self.screens.add(self._saved(ask))

    def _move(self, ask, q):
        locked, pubkey = q.get("ncryptsec"), q.get("pubkey")
        if not isinstance(locked, str) or not isinstance(pubkey, str) or not nv_keys.PUBKEY.fullmatch(pubkey):
            raise nv_keys.Trouble("bad_request", "")
        self.screens.move(locked, pubkey, self._saved(ask))

    def _backup(self, ask, q):
        self.screens.back_up(self.here(q.get("pubkey")), lambda _none: self.answer(ask))

    def _signout(self, ask, q):
        pubkeys = q.get("pubkeys")
        if not isinstance(pubkeys, list) or not pubkeys or not all(
                isinstance(p, str) and nv_keys.PUBKEY.fullmatch(p) for p in pubkeys):
            raise nv_keys.Trouble("bad_request", "")
        with_key = [p for p in self.screens.keys.accounts() if p in pubkeys]

        def done(yes):
            if not yes:
                self.fail(ask, "cancelled")
                return
            token = secrets.token_hex(16)
            self.agreed[token] = (set(pubkeys), set(with_key))
            self.answer(ask, token=token)

        if with_key:
            self.screens.sign_out(with_key, done)
        else:
            done(True)  # nothing here to lose, and the token deletes nothing

    def _delete(self, ask, q):
        token, pubkey = q.get("token"), q.get("pubkey")
        asked, with_key = self.agreed.get(token, ((), ())) if isinstance(token, str) else ((), ())
        if not isinstance(pubkey, str) or pubkey not in asked:
            raise nv_keys.Trouble("declined", "")
        if pubkey not in self.screens.keys.accounts():
            self.answer(ask)  # gone already: the page tries again after a failure
            return
        if pubkey not in with_key:
            raise nv_keys.Trouble("declined", "")  # it came here after the question

        def done(trouble):
            if trouble is not None:
                self.fail(ask, trouble.code)
                return
            with_key.discard(pubkey)
            self.answer(ask)

        self.screens.delete(pubkey, done)
