"""nv_keys.py with the real nv-signer: a key that opens is never lost, whatever cuts a save short.
  NV_SIGNER=<nv-signer> python3 -I linux/native/test/key-file-test.py      (key-test.sh runs it in every setting)
  - the program killed, and the disk full, before and after each step of making a key, bringing one in, bringing one in
    over the file that is there, and moving the web page's old locked key
  - NV_SMALL_DISK=<an empty, tiny file system>: the same on a disk that is really full, a page at a time
  - NV_KEYRING=yes|no|locked: what the keyring in this session is, and what the app must make of it
Every key and password here is made up for the run."""
import builtins
import concurrent.futures
import errno
import json
import os
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import threading
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.environ.get("NV_DESKTOP_SHARE") or os.path.join(HERE, "..", "desktop"))
sys.dont_write_bytecode = True
import nv_keys as k  # noqa: E402

OLD, NEW = "the old password", "a new password"


class NoRing:
    """No keyring, without asking for one: these tests are about the file."""
    def get(self, *_):
        return None

    def set(self, *_):
        return False

    def forget(self, *_):
        return True


def keys(folder, ring=None):
    return k.Keys(folder, keyring=ring or NoRing())


# ---- one run cut short: `child <mode> <n> <job>` stops or fails at the nth step

class Steps:
    """Counts each thing nv_keys does to the disk or asks of nv-signer. kill: dies there. full: there, the disk is full
    for once. stays-full: from there on."""
    ON_DISK = ("makedirs", "open", "link", "rename", "unlink", "chmod", "fsync")

    def __init__(self, mode, n):
        self.mode, self.n, self.at = mode, n, 0
        for name in self.ON_DISK:
            setattr(os, name, self.wrap(getattr(os, name), disk=name in ("makedirs", "open", "link", "rename", "fsync")))
        k.Signer.call = self.wrap(k.Signer.call, disk=False)
        NoRing.set = self.wrap(NoRing.set, disk=False)
        fdopen, steps = os.fdopen, self

        def half(fd, mode="r", **kw):
            f = fdopen(fd, mode, **kw)
            write = f.write

            def torn(text):  # half of it reaches the disk
                write(text[:len(text) // 2])
                f.flush()
                steps.step(disk=True)
                write(text[len(text) // 2:])
            if "w" not in mode:
                return f
            shim = type("Shim", (), {"write": staticmethod(torn), "flush": f.flush, "fileno": f.fileno,
                                     "__enter__": lambda s: s, "__exit__": lambda s, *a: f.close()})
            return shim()
        os.fdopen = half

    def step(self, disk):
        self.at += 1
        hit = self.at == self.n or (self.mode == "stays-full" and self.at > self.n)
        if hit and self.mode == "kill":
            os.kill(os.getpid(), signal.SIGKILL)
        if hit and disk and self.mode != "kill":
            raise OSError(errno.ENOSPC, "No space left on device")

    def wrap(self, fn, disk):
        def run(*a, **kw):
            self.step(disk)
            out = fn(*a, **kw)
            self.step(False)
            return out
        return run


def child(mode, n, job):
    job = json.loads(job)
    ks = keys(job["folder"])
    steps = Steps(mode, int(n))
    try:
        if job["do"] == "make":
            saved = ks.make(NEW)
        else:
            saved = ks.bring(job["key"], job["password"], account=job.get("account"))
        print(json.dumps({"saved": saved.pubkey, "nsec": saved.nsec, "steps": steps.at}), flush=True)
    except k.Trouble as e:
        print(json.dumps({"trouble": e.code, "steps": steps.at}), flush=True)
    ks.end()


def run_child(mode, n, job):
    p = subprocess.run([sys.executable, "-I", os.path.abspath(__file__), "child", mode, str(n), json.dumps(job)],
                       capture_output=True, text=True, env=os.environ, timeout=60)
    if p.stderr:
        raise AssertionError(p.stderr[-600:])
    return json.loads(p.stdout) if p.stdout else {}


class Base(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.top = tempfile.mkdtemp()
        cls.addClassCleanup(shutil.rmtree, cls.top)
        # One account, locked with the old password and with the new one.
        ks = keys(os.path.join(cls.top, "first"))
        made = ks.make(OLD)
        cls.pubkey, cls.nsec = made.pubkey, made.nsec
        cls.locked_old = ks.files.read(cls.pubkey)
        ks.bring(cls.nsec, NEW)
        cls.locked_new = ks.files.read(cls.pubkey)
        ks.end()

    def folder(self):
        return os.path.join(tempfile.mkdtemp(dir=self.top), "keys")

    def opens_with(self, folder, pubkey, *passwords):
        """The first password that opens the account, as the app would after a restart."""
        ks = keys(folder)
        try:
            for pw in passwords:
                try:
                    ks.open(pubkey, pw)
                except k.Trouble:
                    continue
                left = [n for n in os.listdir(folder) if n.endswith((".new", ".old"))]
                self.assertEqual(left, [], "left behind after it opened")
                return pw
            return None
        finally:
            ks.end()


class NothingLost(Base):
    def jobs(self):
        return {
            "make": lambda f: {"do": "make", "folder": f},
            "bring": lambda f: {"do": "bring", "folder": f, "key": self.nsec, "password": NEW},
            "bring over": lambda f: {"do": "bring", "folder": f, "key": self.nsec, "password": NEW, "there": True},
            "move": lambda f: {"do": "bring", "folder": f, "key": self.locked_new, "password": NEW, "account": self.pubkey},
            "after a cut": lambda f: {"do": "bring", "folder": f, "key": self.nsec, "password": NEW, "there": True, "cut": True},
        }

    def prepare(self, job):
        if job.get("there"):
            os.makedirs(job["folder"], 0o700)
            for more, text in (("", self.locked_old),) + (((".old", "not a key"), (".new", "half")) if job.get("cut") else ()):
                with open(os.path.join(job["folder"], self.pubkey + ".ncryptsec" + more), "w") as f:
                    f.write(text + "\n")

    def check(self, job, out):
        accounts = k.KeyFiles(job["folder"]).accounts()
        if out.get("saved"):
            self.assertEqual(self.opens_with(job["folder"], out["saved"], NEW), NEW, "said saved, and doesn't open")
        elif job.get("there"):
            self.assertIn(self.pubkey, accounts, "the key that was there is gone")
            self.assertIsNotNone(self.opens_with(job["folder"], self.pubkey, OLD, NEW), "nothing opens")
            if out.get("trouble"):
                self.assertEqual(self.opens_with(job["folder"], self.pubkey, OLD), OLD, "said not saved, and the old one is gone")
        else:
            for pk in accounts:  # cut off before it said so: what is listed must open
                self.assertEqual(self.opens_with(job["folder"], pk, NEW), NEW, "a file that doesn't open")
            if out.get("trouble") and job["do"] == "make":
                self.assertEqual(accounts, [], "an account nobody was shown")

    def cut(self, mode):
        def one(name, make, n):
            job = make(self.folder())
            self.prepare(job)
            out = run_child(mode, n, job)
            try:
                self.check(job, out)
            except AssertionError as e:
                raise AssertionError(f"{name}, {mode} at step {n}: {e}") from None
            return out

        with concurrent.futures.ThreadPoolExecutor(os.cpu_count()) as pool:
            for name, make in self.jobs().items():
                steps = one(name, make, 10**6)["steps"]
                self.assertGreater(steps, 20)
                outs = [f.result() for f in [pool.submit(one, name, make, n) for n in range(1, steps + 1)]]
                cut = sum(not o.get("saved") for o in outs)
                self.assertGreater(cut, 5, f"{name}: {mode} never cut it short")
                print(f"  {name}: {mode} at each of {steps} steps, {cut} cut short", flush=True)

    def test_killed_at_each_step(self):
        self.cut("kill")

    def test_disk_full_at_each_step(self):
        self.cut("full")

    def test_disk_full_from_each_step_on(self):
        self.cut("stays-full")

    @unittest.skipUnless(os.environ.get("NV_SMALL_DISK"), "no small disk")
    def test_a_disk_that_is_full(self):
        small, saved, cut = os.environ["NV_SMALL_DISK"], 0, 0
        for name, make in self.jobs().items():
            for free in range(0, 9):
                for n in os.listdir(small):
                    p = os.path.join(small, n)
                    shutil.rmtree(p) if os.path.isdir(p) else os.unlink(p)
                job = make(os.path.join(small, "keys"))
                self.prepare(job)
                page = os.sysconf("SC_PAGE_SIZE")
                st = os.statvfs(small)
                with open(os.path.join(small, "filler"), "wb") as f:
                    f.write(b"x" * max(0, st.f_bavail * st.f_frsize - free * page))
                out = run_child("none", 10**6, job)
                saved, cut = saved + bool(out.get("saved")), cut + bool(out.get("trouble"))
                os.unlink(os.path.join(small, "filler"))
                try:
                    self.check(job, out)
                except AssertionError as e:
                    raise AssertionError(f"{name} with {free} pages free: {e}") from None
        self.assertTrue(saved and cut, f"{saved} saved, {cut} not: the disk wasn't full enough to tell")
        print(f"  really full: {saved} saved, {cut} refused", flush=True)


class Files(Base):
    def test_modes_and_contents(self):
        f = self.folder()
        os.makedirs(f, 0o755)
        ks = keys(f)
        ks.bring(self.nsec, NEW)
        self.assertEqual(stat.S_IMODE(os.stat(f).st_mode), 0o700)
        for n in os.listdir(f):
            self.assertEqual(stat.S_IMODE(os.stat(os.path.join(f, n)).st_mode), 0o600, n)
            with open(os.path.join(f, n), encoding="utf-8") as fh:
                text = fh.read()
            for secret in (self.nsec, NEW):
                self.assertNotIn(secret, text, n)
        ks.end()

    def test_the_child_shows_nothing(self):
        ks = keys(self.folder())
        ks.bring(self.nsec, NEW)
        pid = ks.signer.proc.pid
        with open(f"/proc/{pid}/cmdline", "rb") as f:
            line = f.read()
        self.assertNotIn(NEW.encode(), line)
        self.assertNotIn(self.nsec.encode(), line)
        ks.end()
        self.assertFalse(os.path.exists(f"/proc/{pid}"), "still there after end()")
        with self.assertRaises(k.Trouble):
            ks.open(self.pubkey, NEW)

    def test_wrong_things(self):
        ks = keys(self.folder())
        for call, code in ((lambda: ks.make("short"), "short_password"), (lambda: ks.bring(self.nsec, "short"), "short_password"),
                           (lambda: ks.bring("nsec1nope", NEW), "bad_key"), (lambda: ks.bring(self.locked_new, OLD), "wrong_password"),
                           (lambda: ks.bring(self.locked_new, NEW, account="0" * 64), "wrong_account"),
                           (lambda: ks.open(self.pubkey, NEW), "no_key"), (lambda: ks.files.path("../../x"), "bad_request")):
            with self.assertRaises(k.Trouble) as e:
                call()
            self.assertEqual(e.exception.code, code)
            for secret in (self.nsec, self.locked_new, NEW, OLD):
                self.assertNotIn(secret, str(e.exception))
        self.assertEqual(ks.accounts(), [])
        ks.end()

    def test_use_back_up_delete(self):
        ks = keys(self.folder())
        other = ks.make(OLD)
        self.assertTrue(other.nsec.startswith("nsec1"))
        ks.bring(self.locked_new, NEW, account=self.pubkey)
        self.assertEqual(ks.accounts(), sorted([other.pubkey, self.pubkey]))
        note = {"kind": 1, "created_at": 1, "tags": [], "content": "hi"}
        self.assertEqual(ks.page("sign", self.pubkey, event=note)["event"]["pubkey"], self.pubkey)
        for op in ("export", "open", "delete", "make", "import", "answer"):
            with self.assertRaises(k.Trouble):
                ks.page(op, self.pubkey)
        ask = ks.page("sign", self.pubkey, event=dict(note, kind=62))["ask"]
        self.assertIsNone(ks.answer(ask["token"], False))
        ask = ks.page("sign", self.pubkey, event=dict(note, kind=62))["ask"]
        self.assertEqual(ks.answer(ask["token"], True)["event"]["kind"], 62)
        self.assertEqual(ks.back_up(self.pubkey, NEW, "nsec"), self.nsec)
        self.assertEqual(ks.back_up(other.pubkey, OLD, "nsec"), other.nsec)  # one that isn't the open one
        with self.assertRaises(k.Trouble):
            ks.back_up(other.pubkey, NEW, "nsec")
        ks.delete(other.pubkey)
        ks.delete(self.pubkey)
        self.assertEqual(os.listdir(ks.files.folder), [])
        ks.end()

    def test_signer_that_dies(self):
        ks = keys(self.folder())
        ks.bring(self.nsec, NEW)
        ks.signer.proc.kill()
        ks.signer.proc.wait()
        with self.assertRaises(k.Trouble) as e:
            ks.page("sign", self.pubkey, event={"kind": 1, "created_at": 1, "tags": [], "content": "hi"})
        self.assertEqual(e.exception.code, "not_open")
        ks.open(self.pubkey, NEW)
        # Back up opens it again by itself, with the password just typed.
        for form, want in (("ncryptsec", ks.files.read(self.pubkey)), ("nsec", self.nsec)):
            ks.signer.proc.kill()
            ks.signer.proc.wait()
            with self.assertRaises(k.Trouble) as e:
                ks.back_up(self.pubkey, OLD, form)
            self.assertEqual(e.exception.code, "wrong_password")
            self.assertEqual(ks.back_up(self.pubkey, NEW, form), want)
        # Also when it stops while it is asked.
        real, stops = ks.signer.call, [1]

        def call(op, **fields):
            if op == "export" and stops:
                stops.pop()
                ks.signer.proc.kill()
                ks.signer.proc.wait()
                raise k.Trouble("signer_gone", "stopped")
            return real(op, **fields)
        ks.signer.call = call
        self.assertEqual(ks.back_up(self.pubkey, NEW, "nsec"), self.nsec)
        ks.end()
        ks = k.Keys(self.folder(), program="/nowhere", keyring=NoRing())
        with self.assertRaises(k.Trouble) as e:
            ks.make(NEW)
        self.assertEqual(e.exception.code, "signer_gone")

    def test_npub(self):
        self.assertEqual(k.npub("3bf0c63fcb93463407af97a5e5ee64fa883d107ef9e558472c4eb9aaaefa459d"),
                         "npub180cvv07tjdrrgpa0j7j7tmnyl2yr6yr7l8j4s3evf6u64th6gkwsyjh6w6")

    def test_errors_lose_their_text(self):
        got = []
        work = k.KeyWork(lambda fn: got.append(fn()))
        done = __import__("threading").Event()

        def bad():
            raise ValueError(NEW)
        work.do(bad, lambda r, t: (got.append((r, t.code, str(t))), done.set()))
        self.assertTrue(done.wait(5))
        self.assertNotIn(NEW, repr(got))
        work.stop()


def ring_wait(ring):
    end = time.monotonic() + 5
    while ring.pending and time.monotonic() < end:
        time.sleep(0.01)
    return ring.pending


@unittest.skipUnless(os.environ.get("NV_KEYRING"), "no keyring stage")
class TheKeyring(Base):
    def test_remembered(self):
        want = os.environ["NV_KEYRING"] == "yes"
        k.Keyring.WAIT_S = 4
        f = self.folder()
        before = self.owner() if want or os.environ["NV_KEYRING"] == "locked" else None
        ks = keys(f, k.Keyring())
        self.assertIsNotNone(ks.keyring.secret, "libsecret isn't installed here")
        saved = ks.bring(self.nsec, NEW)
        self.assertEqual(saved.remembered, want)
        ks.end()
        ks = keys(f, k.Keyring())
        self.assertEqual(ks.open_remembered(self.pubkey), want)
        ks.open(self.pubkey, NEW)  # typed: always works
        if want:
            ks.keyring.set(self.pubkey, "not it any more")
            self.assertFalse(ks.open_remembered(self.pubkey), "a wrong one means asking, not failing")
            self.assertIs(ks.delete(self.pubkey), True)
            self.assertIsNone(ks.keyring.get(self.pubkey))
        else:
            self.assertIs(ks.delete(self.pubkey), True, "there never was an entry")
        self.assertEqual(os.listdir(f), [])
        ks.end()
        if os.environ["NV_KEYRING"] != "no":
            self.assertEqual(self.owner(), before, "the keyring crashed or was replaced")

    def files_of(self, *names):
        """A data folder of its own, with a keyring's files in it or none."""
        data = tempfile.mkdtemp(dir=self.top)
        for n in names:
            os.makedirs(os.path.dirname(os.path.join(data, n)), exist_ok=True)
            open(os.path.join(data, n), "w").close()
        old = os.environ.get("XDG_DATA_HOME")
        self.addCleanup(lambda: os.environ.pop("XDG_DATA_HOME") if old is None else os.environ.update(XDG_DATA_HOME=old))
        os.environ["XDG_DATA_HOME"] = data

    @unittest.skipUnless(os.environ.get("NV_KEYRING") == "no", "needs no keyring on the bus")
    def test_a_keyring_that_is_off(self):
        """Its files are here, so the password may be too. With no files there never was one, and no warning."""
        ring = k.Keyring()
        for names, want in (((), True), (("kwalletd/kdewallet.kwl",), None), (("keyrings/login.keyring",), None),
                            (("kwalletd/kdewallet.salt", "keyrings/user.keystore"), True)):
            self.files_of(*names)
            self.assertIs(ring.forget(self.pubkey), want, names)

    @unittest.skipUnless(os.environ.get("NV_KEYRING") == "yes", "needs a keyring that takes a password")
    def test_another_keyring_answers(self):
        """KWallet is off and GNOME Keyring runs in its place."""
        ring = k.Keyring()
        self.files_of("keyrings/login.keyring")
        self.assertIs(ring.forget(self.pubkey), True)
        self.files_of("keyrings/login.keyring", "kwalletd/kdewallet.kwl")
        self.assertIs(ring.forget(self.pubkey), None, "it may be in KWallet")
        self.assertTrue(ring.set(self.pubkey, NEW))
        self.assertIs(ring.forget(self.pubkey), None, "it was in the one that runs, and may be in KWallet too")

    @unittest.skipUnless(os.environ.get("NV_KEYRING") == "yes", "needs a keyring that takes a password")
    def test_kwallet_off_and_gnome_never_used(self):
        """Asking starts GNOME Keyring, which has no files of its own yet: only KWallet's are here."""
        ring = k.Keyring()
        self.files_of("kwalletd/kdewallet.kwl")
        self.assertIs(ring.forget(self.pubkey), None, "said gone, and KWallet may have it")

    @unittest.skipUnless(os.environ.get("NV_KEYRING") == "yes", "needs a keyring that takes a password")
    def test_the_password_in_both(self):
        """As after moving from KDE to GNOME: it goes from the one that runs, and the app doesn't say it is gone."""
        ring = k.Keyring()
        self.files_of("keyrings/login.keyring", "kwalletd/kdewallet.kwl")
        self.assertTrue(ring.set(self.pubkey, NEW))
        self.assertIs(ring.forget(self.pubkey), None, "said gone, and KWallet may have it")
        self.assertIsNone(ring.get(self.pubkey), "still in the one that runs")
        self.files_of("keyrings/login.keyring")
        self.assertTrue(ring.set(self.pubkey, NEW))
        self.assertIs(ring.forget(self.pubkey), True, "a warning, and no other keyring was ever here")

    def wait_for(self, done, why):
        end = time.monotonic() + 10
        while not done():
            self.assertLess(time.monotonic(), end, why)
            time.sleep(0.05)

    @unittest.skipUnless(os.environ.get("NV_KEYRING") == "yes", "needs a keyring that takes a password")
    def test_the_keyring_starts_again(self):
        ring = k.Keyring()
        ring.WAIT_S = 10
        self.assertTrue(ring.set(self.pubkey, NEW))
        old = self.owner()
        os.kill(old, signal.SIGTERM)
        self.wait_for(lambda: not ring._running(), "it didn't end")
        subprocess.run(["gnome-keyring-daemon", "--unlock", "--components=secrets"], input=b"keyring", capture_output=True, check=True)
        self.wait_for(ring._running, "it didn't start again")
        self.assertEqual(ring.get(self.pubkey), NEW)
        self.assertTrue(ring.set(self.pubkey, OLD))
        self.assertIs(ring.forget(self.pubkey), True)

    def test_flatpak(self):
        """libsecret's own file, as in the Flatpak, with the portal's secret played by its test setting."""
        for case in ("sign out", "a secret that isn't kept"):
            with self.subTest(case):
                data = tempfile.mkdtemp(dir=self.top)
                os.mkdir(os.path.join(data, "keyrings"))
                env = dict(os.environ, XDG_DATA_HOME=data, SECRET_BACKEND="file", SECRET_FILE_TEST_PASSWORD="the portal's secret",
                           SECRET_FILE_TEST_PATH=os.path.join(data, "keyrings", "default.keyring"))
                p = subprocess.run([sys.executable, "-I", os.path.abspath(__file__), "flatpak", case], capture_output=True,
                                   text=True, timeout=60, env=env)
                self.assertEqual((p.returncode, p.stderr), (0, ""))

    @staticmethod
    def owner():
        from gi.repository import Gio, GLib
        return Gio.bus_get_sync(Gio.BusType.SESSION, None).call_sync(
            "org.freedesktop.DBus", "/", "org.freedesktop.DBus", "GetConnectionUnixProcessID",
            GLib.Variant("(s)", ("org.freedesktop.secrets",)), None, 0, 5000, None).unpack()[0]

    def test_waits_only_once(self):
        """A prompt nobody answers: one wait, then the app goes on, and what was asked meanwhile is done after it."""
        ring = k.Keyring()
        ring.WAIT_S = 0.5
        prompt, did = threading.Event(), []
        ring._lookup = lambda pk: (prompt.wait(20), did.append(pk), "pw")[2]
        ring._store = lambda pk, pw: did.append((pk, pw)) or True
        ring._would_prompt = lambda: False
        waiting = k.Waiting()
        threading.Timer(0.1, waiting.cancel).start()
        start = time.monotonic()
        self.assertIsNone(ring.get("a", waiting))
        self.assertLess(time.monotonic() - start, 0.4, "cancel() didn't end the wait")
        self.assertFalse(ring.set("b", "1"))
        ring.remember("c", "2")
        self.assertIsNone(ring.get("d"))
        self.assertLess(time.monotonic() - start, 0.4, "waited again")
        self.assertIsNone(ring.get("e", waiting))  # given up before it was asked
        prompt.set()
        self.assertEqual(ring_wait(ring), [])
        self.assertEqual(did, ["a", ("b", "1"), ("c", "2"), "d"])
        self.assertEqual(ring.get("f"), "pw", "waits again once the prompt is gone")

    def test_no_libsecret(self):
        real = builtins.__import__

        def without(name, *a, **kw):
            if name == "gi":
                raise ImportError(name)
            return real(name, *a, **kw)
        builtins.__import__ = without
        try:
            ring = k.Keyring()
        finally:
            builtins.__import__ = real
        self.assertEqual((ring.get("0" * 64), ring.set("0" * 64, "x"), ring.forget("0" * 64), ring.remember("0" * 64, "x")), (None, False, True, None))


@unittest.skipUnless(os.environ.get("NV_KEYRING") == "yes", "needs a keyring that takes a password")
class TheKeyringLocks(Base):
    """Runs last: nothing here can unlock the test's keyring again."""

    def test_delete_with_the_keyring_locked(self):
        """A locked keyring keeps the entry and gives no error, so the app must look."""
        from gi.repository import Secret
        k.Keyring.WAIT_S = 4
        ks = keys(self.folder(), k.Keyring())
        service = Secret.Service.get_sync(Secret.ServiceFlags.LOAD_COLLECTIONS, None)

        def entries():
            return len(service.search_sync(ks.keyring.schema, {"account": self.pubkey}, Secret.SearchFlags.ALL, None))
        before = TheKeyring.owner()
        self.assertTrue(ks.bring(self.nsec, NEW).remembered)
        self.assertEqual(entries(), 1)
        self.assertIs(ks.delete(self.pubkey), True)
        self.assertEqual(entries(), 0)
        self.assertTrue(ks.bring(self.nsec, NEW).remembered)
        collection = Secret.Collection.for_alias_sync(service, "default", 0, None)
        self.assertEqual(service.lock_sync([collection], None)[0], 1)
        start = time.monotonic()
        self.assertIs(ks.delete(self.pubkey), False, "said the password is gone")
        self.assertLess(time.monotonic() - start, 3, "it prompted")
        self.assertEqual(entries(), 1, "nothing was left, so this shows nothing")
        self.assertEqual(ks.accounts(), [], "the key itself goes either way")
        self.assertIs(ks.keyring.forget("0" * 64), True, "one that was never there")
        self.assertEqual(TheKeyring.owner(), before, "the keyring crashed or was replaced")
        ks.end()


def flatpak(case):
    """In a process of its own: libsecret reads where its file is when it starts."""
    k.Keyring.FLATPAK = True
    ring, me, folder = k.Keyring(), "a" * 64, os.path.join(os.environ["XDG_DATA_HOME"], "keyrings")
    if case == "sign out":
        assert ring.set(me, OLD) and ring.set(me, NEW) and ring.get(me) == NEW, "not remembered"
        assert ring.set("b" * 64, OLD), "not remembered"
        assert "default.keyring~" in os.listdir(folder), "libsecret keeps no old file now, so this shows nothing"
        assert ring.forget(me) is True, "not gone"
        assert os.listdir(folder) == ["default.keyring"], f"left: {os.listdir(folder)}"
        assert ring.get(me) is None and ring.get("b" * 64) == OLD, "the other account's went too"
    else:
        lib, real = ring.secret, ring.secret.password_store_sync

        def store(*a):
            real(*a)
            os.environ["SECRET_FILE_TEST_PASSWORD"] = "another secret"  # what the portal says the next time
        ring.secret = type("Secret", (), {"__getattr__": lambda s, n: store if n == "password_store_sync" else getattr(lib, n)})()
        assert ring.set(me, OLD) is False, "said it is remembered"
        assert not os.path.exists(os.path.join(folder, "default.keyring")), "a file nobody can open"
        broken, ring.secret = ring.secret, lib
        assert ring.set(me, OLD) and ring.get(me) == OLD, "the keyring works now, and it isn't used"
        os.environ["SECRET_FILE_TEST_PASSWORD"], ring.secret = "the portal's secret", broken
        assert ring.set("b" * 64, OLD) is False, "said it is remembered"
        ring.secret = lib
        assert ring.get(me) == OLD, "the older account's went too"
        with open(os.path.join(folder, "default.keyring"), "w") as f:
            f.write("not a keyring")
        assert ring.forget(me) is None, "said gone, and it couldn't look"
        os.unlink(f.name)
        ring.secret = type("Off", (), {"Service": lib.Service})()  # with no file it asks nobody
        assert ring.forget(me) is True, "a warning, and nothing was kept"


if __name__ == "__main__":
    if sys.argv[1:2] == ["child"]:
        child(*sys.argv[2:])
    elif sys.argv[1:2] == ["flatpak"]:
        flatpak(sys.argv[2])
    else:
        unittest.main(verbosity=1)
