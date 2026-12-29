"""The first start in the real window, from the three choices to the feed. key-first-test.sh runs it with no vault set up
and no way out of the machine. Every key and password is made up for the run.
  NV_STILLS=<out dir> python3 -I key-first-probe.py <path to nostr-vault-desktop> <new|later|again>
    new     someone new: a key made here, the vault, the first steps, the feed
    later   the same, closed before the vault is set up: the key is offered again, and asks for its password once
    again   a key brought in that was once made here: never the first steps
Prints PASS / FAIL lines and "FIRST pass=… fail=…"."""
import importlib.machinery
import importlib.util
import json
import os
import re
import shlex
import sys
import tempfile
import time

loader = importlib.machinery.SourceFileLoader("nv_desktop", sys.argv[1])
m = importlib.util.module_from_spec(importlib.util.spec_from_loader("nv_desktop", loader))
sys.dont_write_bytecode = True
loader.exec_module(m)
from gi.repository import Gdk, GLib, Gtk, WebKit2  # noqa: E402

MODE, STILLS, PW = sys.argv[2], os.environ.get("NV_STILLS"), "a password for tests"
score = {"pass": 0, "fail": 0}


def check(what, good, saw=""):
    score["pass" if good else "fail"] += 1
    print(f"{'PASS' if good else 'FAIL'}: {what}" + ("" if good else f": {saw!r}"), flush=True)
    return good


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


def finish():
    app.bridge.close()
    if m.fp:
        m.SUPERVISOR.stop()
        spin(lambda: m.SUPERVISOR.proc is None, 10)
    print(f"FIRST {MODE} pass={score['pass']} fail={score['fail']}", flush=True)
    os._exit(1 if score["fail"] else 0)


def need(what, good, saw=""):
    """Nothing after this makes sense without it."""
    if not check(what, good, saw):
        still("failed")
        finish()


def js(code, wait=20):
    got = []

    def done(v, res, *_):
        try:
            got.append(v.run_javascript_finish(res).get_js_value().to_string())
        except GLib.Error as e:
            got.append("error: " + e.message)
    app.view.run_javascript(code, None, done, None)
    spin(lambda: got, wait)
    return got[0] if got else ""


def shows(selector, wait=20):
    """Something matching is on the page, and drawn."""
    return spin(lambda: js(f"String([...document.querySelectorAll({json.dumps(selector)})].some(e => e.offsetParent !== null))") == "true", wait)


def press(selector, text=None):
    return js(f"""(() => {{ const b = [...document.querySelectorAll({json.dumps(selector)})].find(e => e.offsetParent !== null && !e.disabled
      && ({json.dumps(text)} === null || e.textContent.includes({json.dumps(text)}))); b?.click(); return String(!!b) }})()""") == "true"


def inside(w, kind):
    out = [w] if isinstance(w, kind) else []
    for c in w.get_children() if isinstance(w, Gtk.Container) else []:
        out += inside(c, kind)
    return out


def screen():
    return app.bridge.screens.current if app.bridge.screens else None


def titled(title, wait=30):
    return spin(lambda: screen() is not None and screen().get_title() == title, wait)


def fill(*texts):
    for e, t in zip([e for e in inside(screen(), Gtk.Entry) if e.get_visible()], texts):
        e.set_text(t)


def click(text):
    next(b for b in inside(screen(), Gtk.Button) if b.get_label() == text).clicked()


def still(name):
    if not STILLS:
        return
    rest(1)
    root = Gdk.get_default_root_window()
    if root is not None:
        pix = Gdk.pixbuf_get_from_window(root, 0, 0, root.get_width(), root.get_height())
        pix.savev(os.path.join(STILLS, f"first-{MODE}-{name}.png"), "png", [], [])


HEAR = """if (window === top) { window.__signed = []; window.__onboard = false
  addEventListener("nv-signer-answer", e => { const a = JSON.parse(e.detail); if (a.event) __signed.push(a.event) })
  new MutationObserver(() => { if (document.querySelector(".onboard")) window.__onboard = true }).observe(document, { subtree: true, childList: true }) }"""


def open_window():
    app.show(None)
    app.view.get_user_content_manager().add_script(WebKit2.UserScript.new(
        HEAR, WebKit2.UserContentInjectedFrames.TOP_FRAME, WebKit2.UserScriptInjectionTime.START, None, None))
    return spin(lambda: js("document.readyState + typeof window.nvSetupKey") == "completefunction")


app = m.App()
app.register(None)
app.indicator = type("Tray", (), {"set_label": lambda *_a: None, "set_title": lambda *_a: None})()  # so closing keeps the app
app.restart_as_tray = lambda: False
real_spawn, asked = app.spawn, []


def spawn(argv, done):
    """pkexec needs someone at a desktop to say yes, so the script outside, which is root, runs that one command."""
    if argv[0] != "pkexec":
        real_spawn(argv, done)
        return
    asked.append(argv)
    ask, answer = os.environ["NV_ROOT_ASK"], os.environ["NV_ROOT_ANSWER"]
    with open(ask + ".new", "w", encoding="ascii") as f:
        f.write(shlex.join(argv[1:]) + "\n")
    os.rename(ask + ".new", ask)

    def look():
        if not os.path.exists(answer):
            return True
        with open(answer, encoding="utf-8") as f:
            code, _, out = f.read().partition("\n")
        os.unlink(answer)
        done(code == "0", out, int(code))
        return False
    GLib.timeout_add(200, look)


app.spawn = spawn
GLib.timeout_add_seconds(int(os.environ.get("NV_PROBE_LIMIT", "240")), lambda: (check("in time", False), still("late"), finish()))


def keys():
    return app.bridge.screens.keys


need("the first start shows the setup page", open_window() and app.page == "setup", app.page)
check("three choices, and no npub box yet", js("[...document.querySelectorAll('#who button')].map(b => b.querySelector('b').textContent).join()")
      == "Make my key,I have a key,Use a signer app" and not shows("#owner", 0))
if MODE == "new":
    still("1-choices")
    press("#signer")
    check("a signer app: the npub box, with the cursor in it", shows("#owner") and js("document.activeElement.id") == "owner")
    still("2-signer")
    js("document.getElementById('owner').value = 'nsec1x'; 1")
    press("#go")
    check("what isn't an npub is refused there", "isn't an npub" in js("document.getElementById('err').textContent") and not asked)
    press("#back")
    check("and back", shows("#make"))

if MODE != "again":
    press("#make")
    need("Make my key opens the app's own window", titled("Make your key"))
if MODE == "new":
    js("webkit.messageHandlers.nv.postMessage('{\"do\":\"bringKey\"}'); 1")
    rest(0.5)
    check("one window at a time", screen().get_title() == "Make your key" and not app.bridge.screens.waiting)
    click("Cancel")
    check("cancelled: the choices again, and no key", spin(lambda: js("String(document.getElementById('make').disabled)") == "false") and shows("#make")
          and keys().accounts() == [])
    press("#make")
    titled("Make your key")
    still("3-password")
if MODE != "again":
    fill(PW, PW)
    click("Make my key")
    need("the key is made", titled("Save your secret key"))
    still("4-made")
    inside(screen(), Gtk.CheckButton)[0].set_active(True)
    click("Continue")
else:
    # Made here first, so it has the mark; then its owner brings it in, as they would after using it elsewhere.
    app.bridge.start()
    made = keys().make(PW)
    check("control: a key just made here counts as made", [k["pubkey"] for k in keys().made()] == [made.pubkey])
    press("#bring")
    need("I have a key opens the app's own window", titled("Bring in your key"))
    still("1-bring")
    fill(made.nsec, PW, PW)
    click("Keep it on this computer")
    spin(lambda: screen() is None or screen().get_title() == "Your key is on this computer", 30)
    if screen() is not None:
        click("Continue")
    del made

need("the key is kept, and setup goes on with it", shows("#keynpub"), js("document.body.innerText"))
PK = keys().accounts()[0]
NPUB = m.nv_keys.npub(PK)
check("its npub is filled in", js("document.getElementById('keynpub').textContent") == NPUB and not shows("#owner", 0))
check("no key is on the page", not re.search("(nsec|ncryptsec)1[a-z0-9]{20}", js("document.documentElement.outerHTML")))
still("5-where")
if MODE == "later":
    app.close_window()
    rest(1)
    need("closed before the vault is set up, and opened again", open_window())
    check("the key is offered", shows(f'[data-npub="{NPUB}"]'))
    still("6-continue")
    press(f'[data-npub="{NPUB}"]')
    check("and chosen", shows("#keynpub"))

press("#go")
need("setup runs, and the window opens the vault", spin(lambda: app.page == "vault" and js("document.readyState") == "complete", 90),
     js("document.getElementById('err')?.textContent"))
check("it is this account's vault", app.env.get("NV_OWNER") == NPUB and all(NPUB in a for a in asked), app.env.get("NV_OWNER"))
need("the sign-in page offers the key", spin(lambda: press("button.person-row", "Continue as"), 30), js("document.body.innerText"))
want = [PK] if MODE != "again" else []
check("the app tells the page " + ("it is new" if want else "nothing about it"), [k["pubkey"] for k in keys().made()] == want)

if MODE != "again":
    at = keys().made()[0]["at"]
    need("the new person's steps", shows(".onboard", 30), js("document.body.innerText"))
    still("7-profile")
    press(".onboard button", "Skip for Now")
    spin(lambda: "Fill Your Feed" in js("document.body.innerText"))
    still("8-follows")
    check("people to follow", press(".onboard button.onboard-main"))
    rest(0.5)
    check("relays", press(".onboard button.onboard-main", "Continue"))
    need("the last step", spin(lambda: press(".onboard button", "Start Exploring")), js("document.body.innerText"))
    if MODE == "later":  # closing the window ended nv-signer, and there's no keyring here
        need("the key asks for its password", titled("Unlock your key"))
        still("9-unlock")
        fill(PW)
        click("Unlock")
    need("then the feed", spin(lambda: js("String(!document.querySelector('.onboard') && !!document.querySelector('.feed-head'))") == "true", 60),
         js("document.body.innerText"))
    lists = {e["kind"]: e for e in json.loads(js("JSON.stringify(window.__signed)") or "[]") if e["kind"] in (0, 3, 10002)}
    check("the first follows and relays are signed, with no question", sorted(lists) == [3, 10002] and screen() is None, sorted(lists))
    check("dated before the key was made", all(e["created_at"] <= at - 86400 for e in lists.values()))
    check("and the key isn't new any more", keys().made() == [])
    rest(4)  # the feed's first drawing takes a few seconds without a graphics card
else:
    need("the feed", shows(".feed-head", 60), js("document.body.innerText"))
    rest(8)  # long enough for the page to have heard from the app, and changed its mind
    check("never a new person's step", js("String(window.__onboard)") == "false")
still("10-feed")

# The window's own reading of nv-signer's record, when it isn't as it should be.
with tempfile.TemporaryDirectory() as d:
    files = m.nv_keys.Keys(d, program="/bin/false", keyring=keys().keyring)
    wrong = []
    for text, new in (('{"madeAt":5,"lists":{}}', True), ('{"madeAt":5,"lists":null}', True), ('{"madeAt":5,"lists":{"10003":{}}}', True),
                      ('{"madeAt":5,"lists":{"3":null}}', False), ('{"lists":{}}', False), ('{"madeAt":true}', False), ('{"madeAt":5', False),
                      ("[]", False), ("", False)):
        for end, what in ((".ncryptsec", "x"), (".lists", text)):
            with open(os.path.join(d, PK + end), "w", encoding="ascii") as f:
                f.write(what)
        if files.made() != ([{"pubkey": PK, "at": 5}] if new else []):
            wrong.append(text)
    os.unlink(os.path.join(d, PK + ".lists"))
    check("a missing or damaged record: not made here", not wrong and files.made() == [], wrong)
finish()
