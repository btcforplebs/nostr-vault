"""The account key from the vault's own page, in the real window: who can reach it, what each request does, and what
happens when the page, the port or the person changes in between. key-window-test.sh runs it, with the vault set up and
answering. Every key and password is made up for the run.
  NV_STILLS=<out dir> python3 -I key-window-probe.py <path to nostr-vault-desktop>
Prints PASS / FAIL lines and "PROBE pass=… fail=…"."""
import importlib.machinery
import importlib.util
import json
import os
import re
import secrets
import signal
import sys
import time

loader = importlib.machinery.SourceFileLoader("nv_desktop", sys.argv[1])
m = importlib.util.module_from_spec(importlib.util.spec_from_loader("nv_desktop", loader))
sys.dont_write_bytecode = True
loader.exec_module(m)
from gi.repository import Gdk, GLib, Gtk, WebKit2  # noqa: E402

STILLS, PW = os.environ.get("NV_STILLS"), "a password for tests"
MARK = os.path.join(m.DATA, m.nv_bridge.CLEARED)
score = {"pass": 0, "fail": 0}


def check(what, good, saw=""):
    score["pass" if good else "fail"] += 1
    print(f"{'PASS' if good else 'FAIL'}: {what}" + ("" if good else f": {saw!r}"), flush=True)


def spin(until, wait=20):
    end = time.monotonic() + wait
    while True:
        v = until()
        if v or time.monotonic() > end:
            return v
        Gtk.main_iteration_do(False)
        time.sleep(0.002)


def rest(seconds):
    end = time.monotonic() + seconds
    spin(lambda: time.monotonic() > end, seconds + 5)


if m.fp:  # a Flatpak's window runs its own vault: set it up, with nowhere to post to
    folder = os.path.join(m.fp.data_dir(), "vault")
    os.makedirs(folder, exist_ok=True)
    with open(os.path.join(folder, "relays_blastr.json"), "w", encoding="ascii") as f:
        f.write("[]")
    print(*m.fp.setup(os.environ["NV_TEST_NPUB"], m.read_env()), flush=True)
app = m.App()
app.register(None)
app.indicator = type("Tray", (), {"set_label": lambda *_a: None, "set_title": lambda *_a: None})()  # so closing keeps the app
app.restart_as_tray = lambda: False
bridge = app.bridge
arrived = []  # what reached the app from any page
take = bridge.take
bridge.take = lambda text, back: (arrived.append(text), take(text, back))[1]


def js(code, wait=20):
    got = []

    def done(v, res, *_):
        try:
            got.append(v.run_javascript_finish(res).get_js_value().to_string())
        except GLib.Error as e:
            got.append("error: " + e.message)
    app.view.run_javascript(code, None, done, None)
    spin(lambda: got, wait)
    return got[0] if got else None


HEAR = """if (window === top) { window.__heard = []; addEventListener("nv-signer-answer", e => __heard.push(e.detail))
  window.__ask = (o, win = window) => win.dispatchEvent(new win.CustomEvent("nv-signer-ask", { detail: JSON.stringify(o) }))
  // The page's own Trusted Types policy for its worker, letting the test's worker through too.
  const make = trustedTypes.createPolicy
  trustedTypes.createPolicy = function (name, rules) {
    const p = make.call(this, name, name === "nv-sw" ? { ...rules, createScriptURL: u => u } : rules)
    if (name === "nv-sw") window.__sw_url = u => p.createScriptURL(u)
    return p
  } }"""


def open_window(route="feed"):
    fresh = app.window is None
    app.show(route)
    if fresh:
        app.view.get_user_content_manager().add_script(WebKit2.UserScript.new(
            HEAR, WebKit2.UserContentInjectedFrames.TOP_FRAME, WebKit2.UserScriptInjectionTime.START, None, None))
    return spin(lambda: app.page == "vault" and js("document.readyState + typeof window.__ask") == "completefunction", 40)


def close_window():
    app.close_window()
    rest(1)


def go(uri):
    app.view.load_uri(uri)
    rest(0.3)
    return spin(lambda: js("document.readyState") == "complete")


def ask(op, tapped=True, **fields):
    id_ = secrets.token_hex(16)
    js(f"__ask({json.dumps({'v': 1, 'id': id_, 'op': op, 'tapped': tapped, **fields})}); 1")
    return id_


def heard(id_=None):
    all_ = [json.loads(x) for x in json.loads(js("JSON.stringify(window.__heard ?? [])") or "[]")]
    return [a for a in all_ if id_ is None or a["id"] == id_]


def answer(id_, wait=20):
    got = spin(lambda: heard(id_), wait)
    return got[0] if got else None


def code(a):
    return ((a or {}).get("error") or {}).get("code")


# ---- the app's own screens, used as a person would

def inside(w, kind):
    out = [w] if isinstance(w, kind) else []
    for c in w.get_children() if isinstance(w, Gtk.Container) else []:
        out += inside(c, kind)
    return out


def screen():
    return bridge.screens.current if bridge.screens else None


def titled(title, wait=20):
    return spin(lambda: screen() is not None and screen().get_title() == title, wait)


def fill(*texts):
    for e, t in zip([e for e in inside(screen(), Gtk.Entry) if e.get_visible()], texts):
        e.set_text(t)


def click(text):
    next(b for b in inside(screen(), Gtk.Button) if b.get_label() == text).clicked()


def tick():
    inside(screen(), Gtk.CheckButton)[0].set_active(True)


def still(name):
    if not STILLS:
        return
    rest(0.8)
    root = Gdk.get_default_root_window()
    if root is not None:
        pix = Gdk.pixbuf_get_from_window(root, 0, 0, root.get_width(), root.get_height())
        pix.savev(os.path.join(STILLS, name + ".png"), "png", [], [])


def note(text="hello", kind=1):
    return {"kind": kind, "created_at": int(time.time()), "tags": [], "content": text}


def finish():
    bridge.close()
    print(f"PROBE pass={score['pass']} fail={score['fail']}", flush=True)
    sys.stdout.flush()
    os._exit(1 if score["fail"] else 0)


GLib.timeout_add_seconds(int(os.environ.get("NV_PROBE_LIMIT", "240")), lambda: (check("in time", False), finish()))
ORIGIN = app.origin()

# ---- 1. A file left from before the update

POISON = f"{ORIGIN}/assets/nv-poison.js"  # not named like a build file, or the worker itself would tidy it away
check("the window shows the vault's page", open_window())
check("the first start clears the page's old offline copy", os.path.exists(MARK))
spin(lambda: js("typeof window.__sw_url") == "function")
js("navigator.serviceWorker.register(__sw_url('./sw.js')); 1")  # the page does this itself once someone is signed in
check("the page's service worker runs", spin(lambda: js("String(!!navigator.serviceWorker.controller)") == "true", 30))
js(f"""caches.open("nv-web-vault-v2").then(c => c.put({json.dumps(POISON)}, new Response("poisoned", {{ headers: {{ "Content-Type": "text/javascript" }} }})))
  .then(() => {{ localStorage.setItem("nv-probe", "kept"); window.__put = 1 }}); 1""")
spin(lambda: js("String(window.__put)") == "1")


def poisoned():
    js(f"window.__p = null; fetch({json.dumps(POISON)}).then(r => r.text()).then(t => {{ window.__p = t.slice(0, 20) }}, e => {{ window.__p = 'no: ' + e }}); 1")
    spin(lambda: js("String(window.__p)") != "null")
    return js("String(window.__p)")


close_window()
open_window()
saw = poisoned()
check("control: a poisoned file in the offline copy is served to the page, in a new window too", saw == "poisoned", saw)
close_window()
os.unlink(MARK)  # as after an update from a version that didn't hold the port
open_window()
saw = poisoned()
check("after the update it is gone", saw != "poisoned", saw)
check("sign-ins and the rest of the page's storage stay", js("localStorage.getItem('nv-probe')") == "kept")

# ---- 2. Who can ask

a = answer(ask("hello"))
check("the vault's page gets an answer, with no keys yet", a == {"v": 1, "id": a and a["id"], "ok": True, "keys": [], "made": []}, a)
check("the page can't see the app's handler", js("String(window.webkit?.messageHandlers?.nvSigner)") == "undefined")

FRAME_ID, MINI_ID, MINI_UP = (secrets.token_hex(16) for _ in range(3))
js(f"""(() => {{ const f = document.createElement("iframe"); f.id = "same"; f.src = "/"; document.body.append(f) }})(); 1""")
spin(lambda: js("String(document.getElementById('same').contentDocument?.readyState)") == "complete")
rest(1)
arrived.clear()
saw = js(f"""(() => {{ const w = document.getElementById("same").contentWindow; __ask({{ v: 1, id: "{FRAME_ID}", op: "hello" }}, w)
  return [w.location.origin, String(w.webkit?.messageHandlers?.nvSigner)].join() }})()""")
rest(1)
check("a frame from the vault's own address has no handler and its own events go nowhere",
      saw == f"{ORIGIN},undefined" and not any(FRAME_ID in t for t in arrived) and not heard(FRAME_ID), [saw, arrived])

MINI = """<script>
  const say = t => parent.postMessage("mini " + t, "*")
  const ask = (w, id) => w.dispatchEvent(new CustomEvent("nv-signer-ask", { detail: JSON.stringify({ v: 1, id, op: "hello" }) }))
  try { ask(window, "%s"); say("own sent") } catch (e) { say("own " + e.name) }
  try { ask(parent, "%s"); say("parent sent") } catch (e) { say("parent " + e.name) }
  say("handler " + String(window.webkit && webkit.messageHandlers && webkit.messageHandlers.nvSigner))
</script>""" % (MINI_ID, MINI_UP)
js(f"""window.__mini = []; addEventListener("message", e => {{
    if (e.data?.type === "nv-loader.ready" && e.source === document.getElementById("mini").contentWindow)
      e.source.postMessage({{ type: "nv-loader.write", html: {json.dumps(MINI)} }}, "*")
    if (typeof e.data === "string" && e.data.startsWith("mini ")) __mini.push(e.data) }})
  const f = document.createElement("iframe"); f.id = "mini"; f.setAttribute("sandbox", "allow-scripts"); f.src = "/napplet-frame.html"; document.body.append(f); 1""")
spin(lambda: js("String(__mini.length)") == "3", 10)
saw = json.loads(js("JSON.stringify(__mini)"))
check("a mini app runs, and can't reach the page, the handler or an answer",
      saw == ["mini own sent", "mini parent SecurityError", "mini handler undefined"] and not any(MINI_ID in t or MINI_UP in t for t in arrived), [saw, arrived])

js("""window.dispatchEvent(new CustomEvent("nv-signer-ask", { detail: { v: 1, id: "0".repeat(32), op: "hello" } }))
  window.dispatchEvent(new CustomEvent("nv-signer-ask", { detail: { toString() { return "x" } } })); window.dispatchEvent(new CustomEvent("nv-signer-ask")); 1""")
n = len(arrived)
for bad in ("[]", "null", "{", '{"v":1,"id":"x","op":"hello"}', '{"v":2,"id":"%s","op":"hello"}' % ("0" * 32)):
    js(f"window.dispatchEvent(new CustomEvent('nv-signer-ask', {{ detail: {json.dumps(bad)} }})); 1")
rest(0.5)
check("a detail that isn't a string never leaves the page", n == 0 or all(isinstance(t, str) and t for t in arrived[:n]) and n == 0, arrived)
check("and one that isn't a request gets no answer", len(arrived) == n + 5 and not heard("0" * 32), [arrived, heard()])

SW = os.environ.get("NV_PROBE_SW")  # a worker's script key-window-test.sh put in the vault's web folder
if SW:
    js(f"""window.__sw = null; navigator.serviceWorker.addEventListener("message", e => {{ if (e.data?.probe) window.__sw = JSON.stringify(e.data.probe) }})
      navigator.serviceWorker.register(__sw_url("/{SW}"), {{ scope: "/nv-probe/" }}).then(r => {{ const w = r.installing || r.waiting || r.active; w.postMessage("go") }}, e => {{ window.__sw = "no: " + e }}); 1""")
    spin(lambda: js("String(window.__sw)") != "null")
    saw = js("String(window.__sw)")
    rest(0.5)
    check("a service worker has no handler, and its events go nowhere", saw == '{"handler":"undefined","sent":true}' and not any("5e5e" in t for t in arrived), [saw, arrived])

arrived.clear()
go(ORIGIN + "/napplet-frame.html")
saw = js("""(() => { try { __ask({ v: 1, id: "a".repeat(32), op: "hello" }) } catch (e) { return String(e) } return location.pathname + String(window.webkit?.messageHandlers?.nvSigner) })()""")
rest(1)
check("napplet-frame.html on its own is told nothing", saw == "/napplet-frame.htmlundefined" and not arrived and heard() == [], [saw, arrived])
open_again = lambda: (go(ORIGIN + "/#/feed"), spin(lambda: js("typeof window.__ask") == "function"))  # noqa: E731
open_again()
rest(1)
arrived.clear()
js("location.href = URL.createObjectURL(new Blob(['<title>blob</title><p>blob'], { type: 'text/html' })); 1")
spin(lambda: js("document.title") == "blob")
saw = js("""(() => { const w = window; w.dispatchEvent(new CustomEvent("nv-signer-ask", { detail: JSON.stringify({ v: 1, id: "b".repeat(32), op: "hello" }) }))
  return [location.protocol, location.origin, String(w.webkit?.messageHandlers?.nvSigner)].join() })()""")
rest(1)
check("a blob: page on its own is told nothing", saw == f"blob:,{ORIGIN},undefined" and not arrived, [saw, arrived])
open_again()

# ---- 3. The page's own way in: its button, the app's screens

js("location.hash = '#/feed'; 1")
BUTTON = "[...document.querySelectorAll('button')].find(b => b.textContent.trim() === 'Keep a key on this computer')"
there = spin(lambda: js(f"String(!!{BUTTON})") == "true", 15)
if not there:  # the sign-in choices are behind a button on some screens
    js("[...document.querySelectorAll('button, a')].find(b => /^(sign in|get started|add account)/i.test(b.textContent.trim()))?.click(); 1")
    there = spin(lambda: js(f"String(!!{BUTTON})") == "true", 10)
check("the page offers to keep a key on this computer", there, js("document.body.innerText.slice(0, 600)"))
still("1-sign-in")
if there:
    js(f"{BUTTON}.click(); 1")
else:
    ask("add")
check("its button opens the app's screen", titled("Keep a key on this computer"))
still("2-keep-a-key")
click("Make a new key")
fill(PW, PW)
click("Make my key")
made = titled("Save your secret key", 40)
check("a key is made", made, screen() and [w.get_text() for w in inside(screen(), Gtk.Label)])
still("3-save-your-key")
tick()
click("Continue")
a = answer(ask("hello"))
PK = (a or {}).get("keys", [""])[0] if (a or {}).get("keys") else ""
check("the page sees its account", bool(re.fullmatch("[0-9a-f]{64}", PK)), a)
if there:
    check("and is signed in with it", spin(lambda: PK in (js("JSON.stringify(localStorage)") or ""), 20), js("JSON.stringify(localStorage)")[:300])
    rest(4)
    still("4-signed-in")

# ---- 4. What it can ask for

a = answer(ask("sign", pubkey=PK, event=note()))
ev = (a or {}).get("event") or {}
check("a post is signed without a question", ev.get("pubkey") == PK and len(ev.get("sig", "")) == 128 and screen() is None, a)
OTHER = secrets.token_hex(32)
a = answer(ask("encrypt", pubkey=PK, scheme="nip44", peer=PK, text="to myself"))
b = answer(ask("decrypt", pubkey=PK, scheme="nip44", peer=PK, text=(a or {}).get("text", "")))
check("a message is locked and opened again", (b or {}).get("text") == "to myself", [a, b])
check("an account with no key here: no_key", code(answer(ask("sign", pubkey=OTHER, event=note()))) == "no_key")
check("nonsense: bad_request", [code(answer(ask(op, **f))) for op, f in (("sign", {"pubkey": PK, "event": "x"}), ("sign", {"pubkey": 5}), ("export", {}), ("signout", {"pubkeys": []}), ("move", {"pubkey": PK}))] == ["bad_request"] * 5)
a = answer(ask("sign", pubkey=PK, event={**note(kind=22242), "tags": [["relay", "ws://box.fips/"], ["challenge", "x"]]}))
check("a login to a mesh address is refused, with nv-signer's own reason", code(a) == "mesh", a)

odd = ask("sign", pubkey=PK, event=note(kind=4999))
check("an unusual kind asks", titled("Is this you?"))
still("5-question")
click("No")
check("a no is declined", code(answer(odd)) == "declined")
odd = ask("sign", pubkey=PK, event=note(kind=4999))
titled("Is this you?")
click("Yes, do it")
check("a yes signs it", ((answer(odd) or {}).get("event") or {}).get("kind") == 4999)

one, two = ask("sign", pubkey=PK, event=note("one", 4999)), ask("sign", pubkey=PK, event=note("two", 4999))
titled("Is this you?")
js(f"__ask({{ v: 1, id: '{secrets.token_hex(16)}', op: 'stop', stop: '{one}' }}); 1")
rest(1)
check("a request the page gave up closes its own question; the next one comes", titled("Is this you?") and not heard(one))
click("Yes, do it")
a = answer(two)
check("and that one is the other request's", ((a or {}).get("event") or {}).get("content") == "two" and not heard(one), a)

# ---- 5. The page goes while something is open

def gone(what, op, title, act, **fields):
    id_ = ask(op, **fields)
    up = titled(title)
    s = screen()
    app.view.reload() if act == "reload" else app.view.load_uri(ORIGIN + "/napplet-frame.html")
    rest(0.3)
    spin(lambda: js("document.readyState") == "complete")
    rest(1.5)
    check(what + ": its box closes and the next page hears nothing",
          up and s is not None and s.done is None and (screen() is None or screen() is not s) and heard(id_) == [], [up, screen(), heard()])
    if act != "reload":
        open_again()


gone("a question, and a reload", "sign", "Is this you?", "reload", pubkey=PK, event=note(kind=4999))
gone("a question, and another page", "sign", "Is this you?", "other", pubkey=PK, event=note(kind=4999))
gone("a backup, and a reload", "backup", "Back up your key", "reload", pubkey=PK)

# An answer that is ready only when the page has gone: nv-signer is held back until then.
hold, real = [], bridge.start() or bridge.screens.keys.page
bridge.screens.keys.page = lambda op, **f: (spin_thread(hold), real(op, **f))[1]


def spin_thread(flag):
    while not flag:
        time.sleep(0.01)


late = ask("decrypt", pubkey=PK, scheme="nip44", peer=PK, text=(answer(ask("hello")) and "x") or "x")
live = bridge.live.get(late)
app.view.reload()
rest(0.5)
spin(lambda: js("document.readyState") == "complete")
hold.append(1)
rest(1)
check("an answer that comes after the page went is dropped", live is not None and live.over and heard(late) == [], heard())
bridge.screens.keys.page = real

out = ask("signout", pubkeys=[PK])
check("signing out asks", titled("Have you saved your key?"))
still("6-sign-out")
click("Sign out and delete")
token = (answer(out) or {}).get("token")
check("a yes is a token of 128 bits or more", bool(token) and len(token) >= 32)
app.view.reload()
rest(0.5)
spin(lambda: js("document.readyState + typeof window.__ask") == "completefunction")
check("a sign-out token ends with its page", code(answer(ask("delete", pubkey=PK, token=token))) == "declined" and bridge.screens.keys.accounts() == [PK])

# ---- 6. A locked key: a new window starts nv-signer again

SIGNER = lambda: [p for p in m.children()[0] if "nv-signer" in open(f"/proc/{p}/comm").read()]  # noqa: E731
before = SIGNER()
close_window()
check("nv-signer is the window's child, and ends with it", len(before) == 1 and SIGNER() == [], [before, SIGNER()])
open_window()
rest(1)
if screen() is not None:  # the page, signed in, asks by itself: the same box
    pass
three = [ask("sign", tapped=False, pubkey=PK, event=note(f"n{i}")) for i in range(3)]
up = titled("Unlock your key")
check("a locked key: one box however many wait", up and not [e for e in bridge.screens.waiting], bridge.screens.waiting)
still("7-unlock")
click("Not now")
check("closed: everything waiting is locked", [code(answer(i)) for i in three] == ["locked"] * 3)
quiet = ask("sign", tapped=False, pubkey=PK, event=note())
check("and the page's own later requests are too, with no new box", code(answer(quiet)) == "locked" and screen() is None)
tapped = ask("sign", tapped=True, pubkey=PK, event=note("tapped"))
check("one the person started brings it back", titled("Unlock your key"))
fill("not the password")
click("Unlock")
rest(3)
check("a wrong password keeps the box", titled("Unlock your key") and not heard(tapped))
fill(PW)
click("Unlock")
check("the right one signs what waited", ((answer(tapped, 40) or {}).get("event") or {}).get("content") == "tapped")

# nv-signer ends by itself
os.kill(SIGNER()[0], 9)
again = ask("sign", pubkey=PK, event=note("again"))
check("nv-signer ended: it is started again and the key unlocked again", titled("Unlock your key", 30))
fill(PW)
click("Unlock")
check("and the request is done", ((answer(again, 40) or {}).get("event") or {}).get("content") == "again")

# Another account's key is the open one
second = bridge.screens.keys.make(PW).pubkey
a, b = ask("sign", pubkey=second, event=note("second")), ask("sign", pubkey=PK, event=note("first"))
check("two accounts: the open one signs", ((answer(a) or {}).get("event") or {}).get("pubkey") == second)
check("and the other is unlocked first", titled("Unlock your key"))
fill(PW)
click("Unlock")
check("then it signs", ((answer(b, 40) or {}).get("event") or {}).get("pubkey") == PK)
bridge.screens.keys.delete(second)

# ---- 7. Someone else on the port

real_holders = m.nv_port.holders
m.nv_port.holders = lambda *_a: {12345}
stolen = ask("sign", pubkey=PK, event=note())
rest(1.5)
check("someone else on the port: nv-signer ends, and the window waits", SIGNER() == [] and app.page == "waiting", [SIGNER(), app.page])
words = js("document.body.innerText")
check("and says so", "Another program" in (words or ""), words)
still("8-port-taken")
app.load_vault(None)
rest(1)
check("the vault's page isn't loaded from there", app.page == "waiting" and (app.view.get_uri() or "").startswith("nv-desktop:"), app.view.get_uri())
m.nv_port.holders = real_holders
check("the port is right again: the window opens the vault by itself", spin(lambda: app.page == "vault" and js("typeof window.__ask") == "function", 15))

# ---- 8. Signing out

if titled("Unlock your key", 6):  # the page is signed in, and asks by itself
    fill(PW)
    click("Unlock")
    spin(lambda: screen() is None)
out = ask("signout", pubkeys=[PK, OTHER])
titled("Have you saved your key?")
click("Cancel")
check("cancel changes nothing", code(answer(out)) == "cancelled" and bridge.screens.keys.accounts() == [PK])
out = ask("signout", pubkeys=[PK])
titled("Have you saved your key?")
click("Sign out and delete")
token = (answer(out) or {}).get("token")
check("a wrong token deletes nothing", code(answer(ask("delete", pubkey=PK, token="0" * 32))) == "declined" and bridge.screens.keys.accounts() == [PK])
gone_ = ask("delete", pubkey=PK, token=token)
spin(lambda: heard(gone_) or screen() is not None)
if screen() is not None:  # the keyring may still have the password: the app says so
    click("OK")
check("the right one deletes the key", (answer(gone_) or {}).get("ok") is True and bridge.screens.keys.accounts() == [])
check("deleting it again is fine", (answer(ask("delete", pubkey=PK, token=token)) or {}).get("ok") is True)

# The keyring kept the password: that screen is the person's to close, whatever happens to the page or the app.
LEFT = "Your password is still in the keyring"
real_delete, slow = bridge.screens.keys.delete, []


def kept(pubkey):
    while slow and not slow[0]:
        time.sleep(0.01)
    real_delete(pubkey)
    return False


def sign_out_left():
    """A new key, signed out and being deleted. -> the delete's id"""
    bridge.start()
    bridge.screens.keys.delete = kept
    pk = bridge.screens.keys.make(PW).pubkey
    out = ask("signout", pubkeys=[pk])
    titled("Have you saved your key?")
    click("Sign out and delete")
    return ask("delete", pubkey=pk, token=(answer(out) or {}).get("token"))


def left_and_read(what):
    s = screen()
    rest(3)
    check(what, s is not None and s.get_title() == LEFT and screen() is s, screen() and screen().get_title())
    if screen() is not None:
        click("OK")
        rest(0.5)


wait_ = sign_out_left()
check("a password the keyring kept: the app says so, and the page waits", titled(LEFT) and not heard(wait_))
still("9-password-left")
js("location.reload(); 1")
left_and_read("the page reloads: the screen stays")
spin(lambda: js("document.readyState + typeof window.__ask") == "completefunction")
slow.append(False)
sign_out_left()
rest(0.5)
go(ORIGIN + "/#/feed")
js("location.reload(); 1")
rest(1)
slow[0] = True
titled(LEFT)
left_and_read("the page reloads while the key is still being deleted: the screen comes all the same")
spin(lambda: js("document.readyState + typeof window.__ask") == "completefunction")
sign_out_left()
titled(LEFT)
again, restart = [], m.nv_paint.Checker.restart
m.nv_paint.Checker.restart = lambda self, *a, **k: restart(self, *a, **k) if bridge.telling() else again.append(a)
os.kill(os.getpid(), signal.SIGUSR2)  # as the package's update does
left_and_read("an update waits for it")
check("and starts the app over once it is closed", spin(lambda: again, 5))
again.clear()
sign_out_left()
titled(LEFT)
app.view.terminate_web_process()
left_and_read("the page crashes: the screen stays")
finish()
