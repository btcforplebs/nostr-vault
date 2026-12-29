"""nv_key_ui.py's screens, opened from a small window of their own with the real nv-signer, and used as a person would:
typed into, clicked, closed. Needs a display. Every key and password here is made up for the run.
  NV_SIGNER=<nv-signer> NV_STILLS=<out dir> python3 -I linux/native/test/key-screen-test.py      (key-test.sh runs it)
NV_KEYRING=yes|no|locked is the session's keyring, as in key-file-test.py. Each screen is saved as a picture. A shown key
is a throwaway."""
import errno
import os
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest import mock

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


class Dialog:
    """Stands in for the desktop's save dialog."""

    def __init__(self, path):
        self.path = path

    def run(self):
        return Gtk.ResponseType.ACCEPT if self.path else Gtk.ResponseType.CANCEL

    def get_filename(self):
        return self.path

    def set_do_overwrite_confirmation(self, _):
        pass

    set_current_name = set_do_overwrite_confirmation

    def destroy(self):
        pass


class Screens(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.main = Gtk.Window(title="Test window", default_width=900, default_height=760)
        cls.page = Gtk.Entry(text="The app's window")
        cls.main.add(cls.page)
        cls.main.show_all()
        rest(0.3)

    def setUp(self):
        self.top = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.top)
        self.start()
        self.front(True)
        self.page.grab_focus()
        self.addCleanup(self.usable)
        self.addCleanup(lambda: self.screens.end())
        self.got = []

    def start(self):
        self.keys = k.Keys(os.path.join(self.top, "keys"))
        self.screens = ui.KeyScreens(self.keys, lambda: self.main)

    def done(self, *result):
        self.got.append(result[0] if len(result) == 1 else result)

    def usable(self):
        """After every test: what is in the app's window can be used again, from where it was."""
        self.assertTrue(self.page.is_sensitive(), "the app's window stayed dead")
        self.assertIs(self.main.get_focus(), self.page)

    # ---- a person's hands and eyes

    def front(self, ours):
        """Whether a window of ours has the keyboard, said here: there's no window manager, and the locked keyring's own
        prompt takes the keyboard."""
        fake = mock.patch.object(ui, "in_front", lambda: ours)
        fake.start()
        self.addCleanup(fake.stop)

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
        # A screen reader reads what has the focus, and nothing else: it has to have the page's explanations.
        read = focus.get_accessible().get_description() or ""
        explained = [w for w in inside(s, Gtk.Label) if w.get_style_context().has_class("lead") or
                     w.get_style_context().has_class("card") and not w.get_style_context().has_class("mono")]
        self.assertTrue(explained or s.heard, "explains nothing")
        for text in [w.get_text() for w in explained] + s.heard:
            self.assertIn(text, read)
        self.assertFalse([w for w in inside(s, Gtk.Label) if w.get_style_context().has_class("title")], "the desktop's own title style")
        # The app's window waits, and can still be closed (GTK drops the close of a window under a modal one).
        self.assertFalse(self.page.is_sensitive(), "the page can be used under a key screen")
        self.assertFalse(s.get_modal())

    def key(self, w, keyval):
        ev = Gdk.Event.new(Gdk.EventType.KEY_PRESS)
        ev.window, ev.keyval, ev.time = w.get_window(), keyval, 0
        ev.set_device(Gdk.Display.get_default().get_default_seat().get_keyboard())
        w.event(ev)

    # ---- the screens

    def test_one_at_a_time_and_the_page_comes_back(self):
        """However a screen is closed. The page can't open a second one meanwhile."""
        ways = {"Cancel": lambda: self.click("Cancel"), "Esc": lambda: self.key(self.s, Gdk.KEY_Escape),
                "the window's X": lambda: self.s.emit("delete-event", Gdk.Event.new(Gdk.EventType.DELETE)),
                "done": lambda: self.s.finish(None), "the app closes": lambda: self.screens.end()}
        for name, way in ways.items():
            with self.subTest(name):
                self.start()
                self.usable()
                self.screens.add(self.done)
                first = self.s
                self.screens.add(self.done)
                rest(0.1)
                self.assertIs(self.screens.current, first)
                self.assertEqual(len([w for w in Gtk.Window.list_toplevels() if isinstance(w, ui.Screen)]), 1)
                self.assertFalse(self.page.is_sensitive())
                with mock.patch.object(first, "present") as front:
                    self.main.emit("focus-in-event", Gdk.Event.new(Gdk.EventType.FOCUS_CHANGE))
                    front.assert_called_once()
                way()
                if name != "the app closes":
                    spin(lambda first=first: self.screens.current not in (None, first))
                    self.assertFalse(self.page.is_sensitive(), "usable under the next one")
                    self.click("Cancel")
                spin(lambda: len(self.got) == 2)
                self.got.clear()
                self.usable()
        # What is in the app's window was swapped for something else meanwhile (nv_paint.py).
        self.screens.add(self.done)
        self.main.remove(self.page)
        new = Gtk.Entry(sensitive=False)
        self.main.add(new)
        self.click("Cancel")
        self.assertIsNone(self.result())
        self.assertTrue(new.is_sensitive() and self.page.get_sensitive())
        new.destroy()
        self.main.add(self.page)
        self.page.grab_focus()
        # The app's window is gone before the screen is.
        gone = Gtk.Window()
        gone.add(Gtk.Entry())
        gone.show_all()
        self.screens.parent = lambda: gone
        self.screens.add(self.done)
        gone.destroy()
        self.click("Cancel")
        self.assertIsNone(self.result())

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
        with mock.patch.object(k.Keyring, "WAIT_S", 60):
            self.front(False)
            self.screens.unlock(made.pubkey, self.done)
            rest(3.5)
            self.assertIsNone(self.screens.current, "covers the keyring's prompt")
            self.front(True)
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
        self.fits()
        self.still("12-back-up-locked")
        for to in (None, os.path.join(self.top, "saved.txt")):  # the desktop's own dialog: cancelled, then a place chosen
            save = self.buttons()["Save it to a file…"]
            save.grab_focus()
            with mock.patch.object(Gtk.FileChooserNative, "new", lambda *_a, to=to: Dialog(to)):
                save.clicked()
            spin(lambda: not self.s.busy)
            self.assertIs(self.s.get_focus(), save, "lost the focus")
        self.assertIn("Saved as saved.txt.", self.words())
        self.assertIn(self.keys.files.read(made.pubkey), self.words())
        path = os.path.join(self.top, "copy.txt")
        ui.write_copy(path, "ncryptsec1test")
        self.assertEqual(os.stat(path).st_mode & 0o777, 0o600)
        for bad in ("/nowhere/copy.txt", "/dev/full", self.top):
            with self.assertRaises(k.Trouble):
                ui.write_copy(bad, "x")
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

    def test_saving_over_a_copy_never_loses_it(self):
        folder = os.path.join(self.top, "stick")
        os.mkdir(folder)
        path, good, new = os.path.join(folder, "copy.txt"), "ncryptsec1" + "q" * 150, "ncryptsec1" + "p" * 150

        def inside_it():
            with open(path, encoding="ascii") as f:
                return f.read().strip()
        ui.write_copy(path, good)
        real = {n: getattr(os, n) for n in ("open", "fsync", "replace")}
        fdopen = os.fdopen

        def full(*_a, **_kw):
            raise OSError(errno.ENOSPC, "No space left on device")

        def taken(p, flags, *a, **kw):
            """Another program takes the space the moment the old file gives it up."""
            fd = real["open"](p, flags, *a, **kw)
            if flags & (os.O_WRONLY | os.O_RDWR):
                os.fdopen = full
            return fd
        for name, fake in (("open", taken), ("fsync", full), ("replace", full)):
            setattr(os, name, fake)
            try:
                with self.assertRaises(k.Trouble, msg=name):
                    ui.write_copy(path, new)
            finally:
                setattr(os, name, real[name])
                os.fdopen = fdopen
            self.assertEqual(inside_it(), good, f"the older copy is gone: {name}")
            self.assertEqual(os.listdir(folder), ["copy.txt"], "left something behind")
        ui.write_copy(path, new)
        self.assertEqual(inside_it(), new)
        # A link stays a link.
        link = os.path.join(self.top, "link.txt")
        os.symlink(path, link)
        ui.write_copy(link, good)
        self.assertTrue(os.path.islink(link))
        self.assertEqual((inside_it(), os.listdir(folder)), (good, ["copy.txt"]))

    def test_keyring_answers_behind_another_screen(self):
        made = self.account()
        for answer in (PW, None):
            self.keys.end()
            self.start()
            go, other = threading.Event(), []
            self.addCleanup(go.set)
            self.keys.keyring._lookup = lambda _pk, go=go, answer=answer: go.wait(30) and answer
            self.screens.add(other.append)
            self.screens.unlock(made.pubkey, self.done)
            rest(1.8)  # the unlock screen is asked for, and waits its turn
            self.assertEqual(self.s.get_title(), "Keep a key on this computer")
            go.set()
            if answer:
                self.assertIs(self.result(), True)
                self.assertEqual(self.keys.opened, made.pubkey)
            else:
                rest(0.5)
                self.assertEqual(self.got, [])
            self.click("Cancel")
            spin(lambda other=other: other)
            rest(0.3)
            if answer:
                self.assertIsNone(self.screens.current, "asks for a key that is open")
            else:
                self.wait_title("Unlock your key")
                self.assertNotIn("Waiting", self.words(), "still says it waits for the keyring")
                self.fill(PW)
                self.click("Unlock")
                self.assertIs(self.result(), True)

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
        self.assertIn("Copied. Paste it, then come back here to clear it.", self.words())
        self.assertEqual(read("UTF8_STRING"), "", "whoever reads it at once (GNOME) gets it, and keeps it")
        rest(1.2)
        self.assertEqual(read("UTF8_STRING"), "", "read late, with our window in front: a clipboard history, or a slow moment")
        self.front(False)  # another app has the keyboard: a real paste
        self.assertEqual(read("UTF8_STRING"), made.nsec)
        self.assertEqual(read("x-kde-passwordManagerHint"), "secret")
        self.wait_words("Cleared from the clipboard.")
        self.click("Copy")
        rest(0.5)
        self.click("Done")
        self.result()
        self.assertEqual(read("UTF8_STRING"), made.nsec, "gone as soon as the screen closed")
        rest(2.5)
        self.assertEqual(read("UTF8_STRING"), "", "still there after its time")
        # Pasted in another app, and back.
        ui.CLEAR_S = 60
        self.screens.clipboard().copy(made.nsec)
        self.assertEqual(read("UTF8_STRING"), made.nsec)
        rest(1)
        self.assertEqual(read("UTF8_STRING"), made.nsec)
        self.front(True)
        rest(0.5)
        self.assertEqual(read("UTF8_STRING"), "", "still there after coming back")
        # Something copied since stays.
        ui.CLEAR_S = 2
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
        if RING == "locked":  # saving its password still sits at the keyring's prompt
            self.wait_title("Your password may still be in the keyring")
            self.click("OK")
        self.assertIsNone(self.result())
        self.assertEqual(self.keys.accounts(), [b.pubkey])

    def test_password_left_in_the_keyring(self):
        made = self.keys.make(PW)
        self.keys.keyring.forget = lambda _pk: None  # couldn't tell
        self.screens.delete(made.pubkey, self.done)
        self.wait_title("Your password may still be in the keyring")
        self.assertIn("couldn't check", self.words())
        self.fits()
        self.click("OK")
        self.assertIsNone(self.result())
        made = self.keys.make(PW)
        self.keys.keyring.forget = lambda _pk: False
        self.screens.delete(made.pubkey, self.done)
        self.wait_title("Your password is still in the keyring")
        self.assertEqual(self.got, [], "answered before the person could read it")
        self.assertEqual(self.keys.accounts(), [])
        for text in ("key is deleted", "Passwords and Keys", "KWalletManager", "Nostr Vault key password"):
            self.assertIn(text, self.words())
        self.fits()
        self.still("19-password-left")
        self.click("OK")
        self.assertIsNone(self.result())

    def test_vault_questions_in_plain_words(self):
        """What is approved is said, not only a route. Every route of the box that asks has its own words, or is named here."""
        def said(route, method="POST", host="127.0.0.1"):
            return ui.sentence({"code": "vault_admin", "kind": 27235, "detail": f"{host} {method} {route}"})
        plain = {"pair": "device", "pair/confirm": "device into", "devices/remove": "Remove a device", "backups/restore": "backup",
                 "accounts/code": "account", "accounts/join": "account", "accounts/add": "Add an account", "accounts/remove": "Remove an account",
                 "move": "Move", "sync/first": "Copy everything",
                 "well-known-relays": "well-known relays for your messages on or off"}
        for route, words in plain.items():
            self.assertIn(words, said(route))
            for bad in ("settings", "POST", "/", "127.0.0.1", "\u201c"):
                self.assertNotIn(bad, said(route), route)
        self.assertEqual(len({said(r) for r in plain}), len(plain), "two say the same")
        rest_of = {"update", "restart", "blocklist"}
        for route, method in [(r, "POST") for r in rest_of] + [("pair/confirm", "PUT"), ("", "POST"), ("pair/confirm x", "POST"), ("Pair", "POST")]:
            self.assertIn("vault's settings: \u201c127.0.0.1", said(route, method))
        # Another computer's vault is named.
        self.assertIn("\u201cbox.example\u201d", said("pair/confirm", host="box.example"))
        for here in ("localhost", "::1"):
            self.assertEqual(said("pair/confirm", host=here), said("pair/confirm"))
        box = os.path.join(HERE, "..", "..", "..", "haven-go")
        if not os.path.isdir(box):
            return
        quiet = set()
        with open(os.path.join(box, "cmd", "nv-signer", "logins.go"), encoding="utf-8") as f:
            quiet = set(re.findall(r'"([A-Z]+ [a-z/-]+)": true', f.read()))
        routes = set()
        for name in os.listdir(os.path.join(box, "internal", "box")):
            if name.endswith(".go") and not name.endswith("_test.go"):
                with open(os.path.join(box, "internal", "box", name), encoding="utf-8") as f:
                    routes |= set(re.findall(r'handle\("([A-Z]+) /api/box/([^"]*[^"/])"', f.read()))
        asks = {r for m, r in routes if m != "GET" and f"{m} {r}" not in quiet}
        self.assertGreater(len(quiet), 5)
        self.assertEqual(asks, set(plain) | rest_of, "a route that asks and has no words of its own: add it")

    def test_page_text_cant_pose_as_ours(self):
        for mark in "\u201c\u201d\u201e\u201f\u00ab\u00bb\"\uff02\u275d\u275e\u301d\u301e\u301f\u201a\u2033":
            for code in ("lightning_changed", "device_added", "app_data", "site_login", "media_action", "delete_unclear", "vault_admin"):
                got = ui.sentence({"code": code, "detail": f"me@x.y{mark}. Nothing else changes. {mark}z"})
                self.assertIn("\u201cme@x.y. Nothing else changes. z\u201d", got)
                self.assertEqual((got.count("\u201c"), got.count("\u201d"), got.count(mark)), (1, 1, 1 if mark in "\u201c\u201d" else 0))
        self.assertIn("\u201cit's me@x.y\u201d", ui.sentence({"code": "lightning_changed", "detail": "it's me@x.y"}))
        wallet = ui.sentence({"code": "wallet_changed", "kind": 30078})
        self.assertIn("new to this app", wallet)
        self.assertIn("say no", wallet)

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
        self.assertIn("Let a new device into your vault", self.words())
        self.still("20-question-device")
        self.key(self.s, Gdk.KEY_Escape)
        self.assertEqual(self.result()[1].code, "declined")
        for n, (route, words) in enumerate({"backups/restore": "Restore a backup", "accounts/add": "Add an account"}.items(), 21):
            sign(27235, [["u", f"http://127.0.0.1:8080/api/box/{route}"], ["method", "POST"]])
            self.assertIn(words, self.words())
            self.fits()
            self.still(f"{n}-question-{route.split('/')[0]}")
            self.click("No")
            self.result()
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
