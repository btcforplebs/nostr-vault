"""nv_key_ui.py's screens, opened from a small window of their own with the real nv-signer, and used as a person would:
typed into, clicked, closed. Needs a display. Every key and password here is made up for the run.
  NV_SIGNER=<nv-signer> NV_STILLS=<out dir> python3 -I linux/native/test/key-screen-test.py      (key-test.sh runs it)
NV_KEYRING=yes|no|locked is the session's keyring, as in key-file-test.py. Each screen is saved as a picture. A shown key
is a throwaway."""
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.environ.get("NV_DESKTOP_SHARE") or os.path.join(HERE, "..", "desktop"))
sys.dont_write_bytecode = True
import nv_key_ui as ui  # noqa: E402
import nv_keys as k  # noqa: E402
from gi.repository import Atk, Gdk, GLib, Gtk, Pango  # noqa: E402

PW, RING = "a password for tests", os.environ.get("NV_KEYRING", "no")
STILLS = os.environ.get("NV_STILLS")
k.Keyring.WAIT_S = 3


def spin(until, wait=20):
    end = time.monotonic() + wait
    while not until():
        if time.monotonic() > end:
            raise AssertionError("waited too long")
        Gtk.main_iteration_do(False)
        time.sleep(0.002)


def rest(seconds):
    end = time.monotonic() + seconds
    spin(lambda: time.monotonic() > end, seconds + 5)


def inside(w, kind):
    out = [w] if isinstance(w, kind) else []
    for c in w.get_children() if isinstance(w, Gtk.Container) else []:
        out += inside(c, kind)
    return out


class Screens(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.main = Gtk.Window(title="Test window", default_width=900, default_height=760)
        cls.main.add(Gtk.Label(label="The app's window"))
        cls.main.show_all()
        rest(0.3)

    def setUp(self):
        self.top = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.top)
        self.start()
        self.addCleanup(lambda: self.screens.end())
        self.got = []

    def start(self):
        self.keys = k.Keys(os.path.join(self.top, "keys"))
        self.screens = ui.KeyScreens(self.keys, lambda: self.main)

    def done(self, *result):
        self.got.append(result[0] if len(result) == 1 else result)

    # ---- a person's hands and eyes

    @property
    def s(self):
        spin(lambda: self.screens.current is not None)
        return self.screens.current

    def fields(self):
        return [e for e in inside(self.s, Gtk.Entry) if e.get_visible()]

    def fill(self, *texts):
        for e, t in zip(self.fields(), texts, strict=True):
            e.set_text(t)

    def buttons(self):
        return {b.get_label(): b for b in inside(self.s, Gtk.Button)}

    def click(self, text):
        b = self.buttons()[text]
        self.assertTrue(b.is_sensitive(), text)
        b.clicked()

    def words(self):
        return "\n".join(w.get_text() for w in inside(self.s, Gtk.Label) if w.get_visible())

    def wait_title(self, title):
        spin(lambda: self.screens.current is not None and self.screens.current.get_title() == title)

    def wait_words(self, text):
        spin(lambda: self.screens.current is not None and text in self.words())

    def result(self):
        spin(lambda: self.got)
        rest(0.05)
        self.assertEqual(len(self.got), 1, "answered more than once")
        return self.got.pop()

    def still(self, name):
        if not STILLS:
            return
        rest(0.4)
        path = os.path.join(STILLS, f"{name}.png")
        win = self.s.get_window()
        pix = Gdk.pixbuf_get_from_window(win, 0, 0, win.get_width(), win.get_height())
        pix.savev(path, "png", [], [])
        self.assertGreater(len(set(pix.get_pixels()[i:i + 3] for i in range(0, len(pix.get_pixels()) - 3, 300))), 5, f"{name} is blank")

    def fits(self):
        """Every screen: its words fit, each control has a name for a screen reader, and Tab reaches every button."""
        s = self.s
        rest(0.1)
        self.assertLessEqual(s.get_size()[0], 480, "wider than its place")
        for w in inside(s, Gtk.Widget):
            if isinstance(w, (Gtk.Button, Gtk.Entry)) and w.get_mapped() and w.is_sensitive():
                a = w.get_accessible()
                named = a.get_name() or a.ref_relation_set().contains(Atk.RelationType.LABELLED_BY)
                self.assertTrue(named, f"no name: {w}")
                self.assertTrue(w.get_can_focus(), f"Tab can't reach {a.get_name()}")
        for w in inside(s, Gtk.Label):  # a key that wraps shows no hyphen of its own
            if w.get_style_context().has_class("mono"):
                self.assertFalse([a for a in w.get_attributes().get_attributes() if a.klass.type != Pango.AttrType.INSERT_HYPHENS])
                self.assertEqual(len(w.get_attributes().get_attributes()), 1)
        focus = s.get_focus()
        self.assertIsNotNone(focus, "nothing has the focus")

    def key(self, w, keyval):
        ev = Gdk.Event.new(Gdk.EventType.KEY_PRESS)
        ev.window, ev.keyval, ev.time = w.get_window(), keyval, 0
        ev.set_device(Gdk.Display.get_default().get_default_seat().get_keyboard())
        w.event(ev)

    # ---- the screens

    def test_make(self):
        self.screens.add(self.done)
        self.fits()
        self.still("1-add")
        self.click("Make a new key")
        self.fits()
        self.still("2-make")
        for one, two, says in (("short", "short", "8 characters or more"), (PW, PW + "x", "aren't the same"), ("", "", "8 characters")):
            self.fill(one, two)
            self.click("Make my key")
            self.assertIn(says, self.words())
        self.still("3-make-error")
        self.assertEqual(self.keys.accounts(), [])
        self.fill(PW, PW)
        self.click("Make my key")
        self.assertFalse(self.buttons()["Make my key"].is_sensitive(), "can be pressed twice")
        self.key(self.s, Gdk.KEY_Escape)
        self.assertEqual(self.got, [], "closed while a key was being saved")
        self.wait_title("Save your secret key")
        self.assertEqual(len(self.keys.accounts()), 1, "shown before it was saved")
        self.assertNotIn("nsec1", self.words())
        self.assertEqual("type this" in self.words() or "you'll type it" in self.words(), RING != "yes")
        self.assertFalse(self.buttons()["Continue"].is_sensitive())
        self.fits()
        self.still("4-made")
        self.click("Show")
        self.assertIn("nsec1", self.words())
        self.still("5-made-shown")
        self.click("Hide")
        self.assertNotIn("nsec1", self.words())
        inside(self.s, Gtk.CheckButton)[0].set_active(True)
        self.click("Continue")
        saved = self.result()
        self.assertEqual(saved.pubkey, self.keys.accounts()[0])
        self.assertEqual(saved.remembered, RING == "yes")
        self.assertEqual(self.keys.opened, saved.pubkey)

    def test_closing_after_it_is_made_keeps_it(self):
        self.screens.make(self.done)
        self.fill(PW, PW)
        self.click("Make my key")
        self.wait_title("Save your secret key")
        self.key(self.s, Gdk.KEY_Escape)
        self.assertEqual(self.result().pubkey, self.keys.accounts()[0])

    def account(self):
        made = self.keys.make(PW)
        self.keys.end()
        self.start()
        return made

    def test_bring(self):
        made = self.account()
        locked = self.keys.files.read(made.pubkey)
        self.keys.delete(made.pubkey)
        self.screens.bring(self.done)
        self.fits()
        self.still("6-bring")
        self.fill("npub1abc", PW, PW)
        self.click("Keep it on this computer")
        self.assertIn("starts with nsec1", self.words())
        self.fields()[0].set_text(f"  {locked} ")
        self.assertEqual(len(self.fields()), 2, "a locked key has one password")
        self.fits()
        self.still("7-bring-locked")
        self.fields()[1].set_text("not it")
        self.click("Keep it on this computer")
        self.wait_words("doesn't open this key")
        self.fields()[0].set_text(made.nsec)
        self.fill(made.nsec, PW, PW)
        self.click("Keep it on this computer")
        if RING != "yes":
            self.wait_title("Your key is on this computer")
            self.fits()
            self.click("Continue")
        self.assertEqual(self.result().pubkey, made.pubkey)

    def test_move(self):
        made = self.account()
        locked = self.keys.files.read(made.pubkey)
        self.keys.delete(made.pubkey)
        self.screens.move(locked, made.pubkey, self.done)
        self.fits()
        self.still("8-move")
        self.key(self.s, Gdk.KEY_Escape)
        self.assertIsNone(self.result())
        self.assertEqual(self.keys.accounts(), [])
        self.screens.move(locked, "0" * 63 + "1", self.done)
        self.fill(PW)
        self.click("Move it")
        self.wait_words("another account")
        self.click("Cancel")
        self.assertIsNone(self.result())
        self.assertEqual(self.keys.accounts(), [])
        self.screens.move(locked, made.pubkey, self.done)
        self.fill(PW)
        self.click("Move it")
        if RING != "yes":
            self.wait_title("Your key is on this computer")
            self.click("Continue")
        self.assertEqual(self.result().pubkey, made.pubkey)
        self.assertEqual(self.keys.files.read(made.pubkey), locked)

    def test_unlock(self):
        made = self.account()
        self.screens.unlock(made.pubkey, self.done)
        if RING == "yes":
            self.assertIs(self.result(), True)
            self.assertIsNone(self.screens.current, "asked although the keyring knew")
            self.keys.keyring.forget(made.pubkey)
            self.keys.end()
            self.start()
            self.screens.unlock(made.pubkey, self.done)
        self.wait_title("Unlock your key")
        self.fits()
        self.still(f"9-unlock-{RING}")
        self.fill("not it")
        self.click("Unlock")
        self.wait_words("doesn't open this key")
        self.still("10-unlock-wrong")
        self.fill(PW)
        start = time.monotonic()
        self.fields()[0].activate()  # Enter
        self.assertIs(self.result(), True)
        self.assertLess(time.monotonic() - start, 3, "the keyring held it up")
        self.assertEqual(self.keys.opened, made.pubkey)
        self.screens.unlock("0" * 64, self.done)
        self.wait_words("no key for this account")
        self.click("Not now")
        self.assertIs(self.result(), False)

    def test_keyring_that_keeps_waiting(self):
        """Its prompt is open and nobody answers: the screen comes anyway, and signing isn't held up afterwards."""
        made = self.account()
        prompt = threading.Event()
        self.addCleanup(prompt.set)
        self.keys.keyring._lookup = lambda _pk: prompt.wait(30) and None
        self.screens.unlock(made.pubkey, self.done)
        self.wait_words("Waiting for this computer's keyring")
        self.fits()
        self.still("17-unlock-waiting")
        self.fill(PW)
        start = time.monotonic()
        self.click("Unlock")
        self.assertIs(self.result(), True)
        self.screens.page("sign", self.done, pubkey=made.pubkey, event={"kind": 1, "created_at": 1, "tags": [], "content": "hi"})
        self.assertEqual(self.result()[0]["event"]["kind"], 1)
        self.assertLess(time.monotonic() - start, 3, "the keyring held it up")

    def test_back_up(self):
        made = self.account()
        self.screens.back_up(made.pubkey, self.done)
        self.fits()
        self.still("11-back-up")
        self.click("Continue")
        self.wait_words("doesn't open this key")
        self.fill(PW)
        self.click("Continue")
        self.wait_title("Your locked key")
        self.assertIn(self.keys.files.read(made.pubkey), self.words())
        self.fits()
        self.still("12-back-up-locked")
        path = os.path.join(self.top, "copy.txt")
        ui.write_copy(path, "ncryptsec1test")
        self.assertEqual(os.stat(path).st_mode & 0o777, 0o600)
        with self.assertRaises(k.Trouble):
            ui.write_copy("/nowhere/copy.txt", "x")
        self.click("Done")
        self.assertIsNone(self.result())
        self.screens.back_up(made.pubkey, self.done)
        inside(self.s, Gtk.RadioButton)[1].set_active(True)
        self.fill(PW)
        self.click("Continue")
        self.wait_title("Your secret key")
        self.assertNotIn("nsec1", self.words())
        self.fits()
        self.still("13-back-up-secret")
        self.click("Show")
        self.assertIn(made.nsec, self.words())
        self.click("Done")
        self.assertIsNone(self.result())

    @unittest.skipUnless(shutil.which("xclip") and os.environ.get("DISPLAY") and not os.environ.get("WAYLAND_DISPLAY"), "X11 only")
    def test_copy_is_marked_secret(self):
        made = self.account()

        def read(target):
            p = subprocess.Popen(["timeout", "3", "xclip", "-o", "-selection", "clipboard", "-t", target], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
            spin(lambda: p.poll() is not None)
            return p.communicate()[0].decode()

        ui.CLEAR_S = 2
        self.screens.back_up(made.pubkey, self.done)
        inside(self.s, Gtk.RadioButton)[1].set_active(True)
        self.fill(PW)
        self.click("Continue")
        self.wait_title("Your secret key")
        self.click("Copy")
        self.assertIn("Copied", self.words())
        self.assertEqual(read("UTF8_STRING"), made.nsec)
        self.assertEqual(read("x-kde-passwordManagerHint"), "secret")
        self.click("Done")
        self.result()
        self.assertEqual(read("UTF8_STRING"), made.nsec, "gone as soon as the screen closed")
        rest(2.5)
        self.assertEqual(read("UTF8_STRING"), "", "still there after its time")
        # Something copied since stays.
        self.screens.clipboard().copy("x")
        other = subprocess.Popen(["xclip", "-selection", "clipboard", "-quiet"], stdin=subprocess.PIPE, stderr=subprocess.DEVNULL)
        other.stdin.write(b"mine")
        other.stdin.close()
        rest(2.5)
        self.assertEqual(read("UTF8_STRING"), "mine")
        other.kill()
        other.wait()

    def test_sign_out(self):
        a, b = self.keys.make(PW), self.keys.make(PW)
        self.screens.sign_out([a.pubkey], self.done)
        self.fits()
        self.assertEqual(self.s.get_focus().get_label(), "Back up first")
        self.still("14-sign-out")
        self.click("Cancel")
        self.assertIs(self.result(), False)
        self.assertEqual(len(self.keys.accounts()), 2)
        self.screens.sign_out([a.pubkey, b.pubkey], self.done)
        self.click("Back up first")
        for _ in range(2):
            self.wait_title("Back up your key")
            self.fill(PW)
            self.click("Continue")
            self.wait_title("Your locked key")
            self.click("Done")
        self.wait_title("Have you saved your keys?")
        self.still("15-sign-out-two")
        self.click("Sign out and delete")
        self.assertIs(self.result(), True)
        self.assertEqual(len(self.keys.accounts()), 2, "deleted before the page stopped")
        self.screens.delete(a.pubkey, self.done)
        self.assertIsNone(self.result())
        self.assertEqual(self.keys.accounts(), [b.pubkey])

    def test_questions(self):
        made = self.keys.make(PW)
        people = [["p", f"{i:064x}"] for i in range(200)]

        def sign(kind, tags, content="", **more):
            event = {"kind": kind, "created_at": int(time.time()), "tags": tags, "content": content}
            self.screens.page("sign", self.done, pubkey=made.pubkey, event=event, **more)

        sign(1, [], "hi")
        res, trouble = self.result()
        self.assertEqual((res["event"]["kind"], trouble), (1, None))
        sign(3, people)
        self.assertEqual(self.result()[0]["event"]["kind"], 3)
        sign(3, people[:4])
        self.fits()
        self.assertIn("4 of 200 entries", self.words())
        self.assertEqual(self.s.get_focus().get_label(), "No")
        self.still("16-question")
        self.click("No")
        res, trouble = self.result()
        self.assertEqual((res, trouble.code), (None, "declined"))
        sign(3, people[:4])
        self.click("Yes, do it")
        self.assertEqual(len(self.result()[0]["event"]["tags"]), 4)
        sign(27235, [["u", "http://127.0.0.1:8080/api/box/pair/confirm"], ["method", "POST"]])
        self.assertIn("\u201c127.0.0.1 POST pair/confirm\u201d", self.words())
        self.key(self.s, Gdk.KEY_Escape)
        self.assertEqual(self.result()[1].code, "declined")
        # Undoing a like: silent when the page sends the like along, a question when it doesn't.
        sign(7, [["e", "1" * 64], ["p", "2" * 64]], "+")
        like = self.result()[0]["event"]
        sign(5, [["e", like["id"]]], deleted=[like])
        self.assertEqual(self.result()[0]["event"]["kind"], 5)
        sign(5, [["e", like["id"]]])
        self.assertIn("can't identify", self.words())
        self.click("No")
        self.result()
        # Another website: asked once, and after a yes never again.
        login = 27235, [["u", "https://site.example/invite"], ["method", "POST"]]
        sign(*login)
        self.assertIn("Log in to \u201chttps://site.example\u201d", self.words())
        self.still("18-question-site")
        self.click("Yes, do it")
        self.assertEqual(self.result()[0]["event"]["kind"], 27235)
        sign(*login)
        self.assertEqual(self.result()[0]["event"]["kind"], 27235)
        # Two at once: one after the other.
        sign(62, [])
        sign(62, [["x", "<b>"]])
        self.click("No")
        spin(lambda: len(self.got) == 1)
        self.click("No")
        spin(lambda: len(self.got) == 2)
        self.got.clear()

    def test_every_reason_has_words(self):
        readme = os.path.join(HERE, "..", "..", "..", "haven-go", "cmd", "nv-signer", "README.md")
        if not os.path.exists(readme):
            self.skipTest("no source beside this test")
        with open(readme, encoding="utf-8") as f:
            rows = [line.split("|")[1] for line in f.read().split("## Questions")[1].split("## Always refused")[0].splitlines()
                    if line.startswith("| `")]
        codes = [c for row in rows for c in row.replace("`", "").replace(" ", "").split(",") if c != "code"]
        self.assertGreater(len(codes), 15)
        for c in codes:
            self.assertNotEqual(ui.sentence({"code": c}), ui.sentence({"code": "?"}), c)

    def test_end_closes_everything(self):
        self.keys.make(PW)
        pid = self.keys.signer.proc.pid
        self.screens.add(self.done)
        self.s  # noqa: B018
        self.screens.sign_out([self.keys.accounts()[0]], self.done)
        self.screens.end()
        self.assertEqual(self.got, [None, False])
        self.assertFalse(os.path.exists(f"/proc/{pid}"))

    def test_unreadable_only_while_a_screen_is_open(self):
        def root_owned():
            return os.stat("/proc/self/mem").st_uid == 0
        self.assertFalse(root_owned())
        self.screens.make(self.done)
        self.s  # noqa: B018
        self.assertTrue(root_owned())
        self.click("Cancel")
        self.result()
        self.assertFalse(root_owned())


if __name__ == "__main__":
    if not Gtk.init_check()[0]:
        sys.exit("no display")
    unittest.main(verbosity=2)
