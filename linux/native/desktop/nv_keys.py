"""An account key kept on this computer: its file, the keyring that remembers its password, and nv-signer, the only
program that opens it (haven-go/cmd/nv-signer).

  - the key file: <data>/keys/<pubkey>.ncryptsec, the key locked with the person's password (NIP-49), 0600 in a 0700
    folder. Any Nostr app that takes an ncryptsec can open a copy.
  - the password: in the system keyring, one entry per account. With no keyring it is typed each time the app starts.
    It is never written to a file.

Nothing here draws or knows GTK: the screens are nv_key_ui.py's. Every call here can take a while (locking a key, a
keyring that waits for its own prompt), so the window makes them from KeyWork's thread. Nothing here logs, and a Trouble
never holds a key or a password: its text can be shown.
"""
import ctypes
import json
import os
import queue
import re
import resource
import subprocess
import sys
import threading

SIGNER = os.environ.get("NV_SIGNER", "/usr/lib/nostr-vault/nv-signer")
SCHEMA = "app.nostrvault.Desktop.Key"
END_S = 5  # nv-signer ends within 2 s of its stdin closing
PUBKEY = re.compile(r"[0-9a-f]{64}")
MIN_PASSWORD = 8


class Trouble(Exception):
    """Something didn't work. `code`: nv-signer's, or one of ours. str() is a sentence for the person."""

    def __init__(self, code, message):
        super().__init__(message)
        self.code = code


# ---- crash files

def no_crash_files():
    """The window sees a typed password for a moment, so a crash must not write its memory to disk. Call once when the
    app starts. What the window starts inherits it."""
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))


class Unreadable:
    """While a key screen is open, this process also can't be dumped or read by the user's other programs. A crash
    collector (systemd-coredump, apport) is a pipe, which the limit above doesn't stop. Not for good: a portal looks at
    the process that asks it for something, and can't see one in this state."""
    PR_SET_DUMPABLE = 4
    count = 0

    @classmethod
    def _set(cls, value):
        if sys.platform == "linux":
            ctypes.CDLL(None, use_errno=True).prctl(cls.PR_SET_DUMPABLE, value, 0, 0, 0)

    @classmethod
    def begin(cls):
        cls.count += 1
        cls._set(0)

    @classmethod
    def end(cls):
        cls.count = max(0, cls.count - 1)
        if cls.count == 0:
            cls._set(1)


# ---- nv-signer

class Signer:
    """nv-signer as a child, one JSON object per line each way. Started at the first call, and again if it has ended:
    then no account is open, and the caller opens one."""

    def __init__(self, state, program=SIGNER):
        self.state, self.program = state, program
        self.proc = None
        self.ended = False
        self.lock = threading.Lock()

    def call(self, op, **fields):
        """The answer as a dict. Raises Trouble when nothing was done."""
        line = json.dumps({"op": op, **fields}).encode() + b"\n"
        with self.lock:
            if self.ended:  # the app is closing: work still on the thread doesn't start it again
                raise Trouble("signer_gone", "The app is closing.")
            try:
                if self.proc is not None and self.proc.poll() is not None:
                    self._end()
                if self.proc is None:
                    self.proc = subprocess.Popen(
                        [self.program, "--state", self.state], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                        stderr=subprocess.DEVNULL, env={"PATH": "/usr/bin:/bin"}, cwd="/")
                self.proc.stdin.write(line)
                self.proc.stdin.flush()
                back = self.proc.stdout.readline()
                res = json.loads(back) if back.endswith(b"\n") else None
            except (OSError, ValueError):
                res = None
            if not isinstance(res, dict):
                self._end()
                raise Trouble("signer_gone", "The part of the app that holds your key stopped. Try again.") from None
        err = res.get("error")
        if err:
            raise Trouble(err.get("code"), err.get("message"))
        return res

    def end(self):
        """Ends it for good and waits. Before restart_as_tray, which waits for every child."""
        with self.lock:
            self.ended = True
            self._end()

    def _end(self):
        p, self.proc = self.proc, None
        if p is None:
            return
        for pipe in (p.stdin, p.stdout):
            try:
                pipe.close()
            except OSError:
                pass
        try:
            p.wait(END_S)
        except subprocess.TimeoutExpired:
            p.kill()
            p.wait()


# ---- the key files

class KeyFiles:
    """<folder>/<pubkey>.ncryptsec. Beside it, only while one is being saved: .new, not in place yet, and .old, the file
    it replaced, kept until the new one has been read back and opened."""

    def __init__(self, folder):
        self.folder = folder

    def path(self, pubkey, more=""):
        if not PUBKEY.fullmatch(pubkey or ""):
            raise Trouble("bad_request", "That isn't an account.")
        return os.path.join(self.folder, pubkey + ".ncryptsec" + more)

    def accounts(self):
        """The accounts with a key here, one with only its .old left (a save cut off) included."""
        try:
            names = os.listdir(self.folder)
        except OSError:
            return []
        return sorted({n[:64] for n in names if PUBKEY.fullmatch(n[:64]) and n[64:] in (".ncryptsec", ".ncryptsec.old")})

    def read(self, pubkey, more=""):
        """The locked key, or None when there is no such file."""
        try:
            with open(self.path(pubkey, more), encoding="ascii") as f:
                return f.read(400).strip()
        except FileNotFoundError:
            return None
        except (OSError, ValueError):
            raise Trouble("not_read", "The key file couldn't be read.") from None

    def clean(self):
        """Removes what a save that was cut off before its file went in place left. For the app's start: no save is
        going on then."""
        try:
            for n in os.listdir(self.folder):
                if PUBKEY.fullmatch(n[:64]) and n[64:] == ".ncryptsec.new":
                    os.unlink(os.path.join(self.folder, n))
        except OSError:
            pass

    def _sync(self):
        fd = os.open(self.folder, os.O_RDONLY | os.O_DIRECTORY)
        try:
            os.fsync(fd)
        finally:
            os.close(fd)

    def _remove(self, pubkey, more):
        try:
            os.unlink(self.path(pubkey, more))
        except FileNotFoundError:
            pass

    def save(self, pubkey, ncryptsec, opens):
        """Puts a locked key in place, or raises and leaves the one that was there. `opens(ncryptsec)`: raises when it
        doesn't open as this account; it is only ever given what was read back from the file."""
        path, new, old = self.path(pubkey), self.path(pubkey, ".new"), self.path(pubkey, ".old")
        kept = False  # .old is the file this save replaces, not one an earlier save left
        try:
            os.makedirs(self.folder, mode=0o700, exist_ok=True)
            os.chmod(self.folder, 0o700)
            self._remove(pubkey, ".new")
            fd = os.open(new, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
            with os.fdopen(fd, "w", encoding="ascii") as f:
                f.write(ncryptsec + "\n")
                f.flush()
                os.fsync(f.fileno())
            opens(self._back(pubkey, ".new", ncryptsec))
            if os.path.exists(path):
                # A .old left by a save that was cut off: the file in place was checked before it went there, so it
                # is the newer one.
                self._remove(pubkey, ".old")
                os.link(path, old, follow_symlinks=False)
                kept = True
                self._sync()
            os.rename(new, path)
            self._sync()
            opens(self._back(pubkey, "", ncryptsec))
        except (OSError, Trouble) as e:
            self._undo(pubkey, kept)
            if isinstance(e, Trouble):
                raise
            raise Trouble("not_saved", "The key couldn't be saved. Is the disk full?") from None
        self.settle(pubkey)

    def _back(self, pubkey, more, want):
        got = self.read(pubkey, more)
        if got != want:
            raise Trouble("not_saved", "The key couldn't be saved: the file came back different.")
        return got

    def _undo(self, pubkey, kept):
        try:
            self._remove(pubkey, ".new")
            if kept:
                os.rename(self.path(pubkey, ".old"), self.path(pubkey))
                self._remove(pubkey, ".old")  # still there when both names are the same file
            self._sync()
        except OSError:
            pass  # .old stays, and open looks there too

    def settle(self, pubkey):
        """The file in place opened: what it replaced can go."""
        try:
            self._remove(pubkey, ".old")
            self._remove(pubkey, ".new")
            self._sync()
        except OSError:
            pass  # the next open tries again

    def keep_old(self, pubkey):
        """The replaced file is the one that opens: put it back."""
        os.rename(self.path(pubkey, ".old"), self.path(pubkey))
        self._sync()

    def delete(self, pubkey):
        try:
            for more in (".new", ".old", ""):
                self._remove(pubkey, more)
            if os.path.isdir(self.folder):
                self._sync()
        except OSError:
            raise Trouble("not_deleted", "The key file couldn't be deleted.") from None


# ---- the keyring

class Waiting:
    """One wait for the keyring. `cancel()`, from any thread, ends the wait and nothing else."""

    def __init__(self):
        self.over, self.given_up, self.answer = threading.Event(), False, None

    def cancel(self):
        self.given_up = True
        self.over.set()


class Keyring:
    """The system keyring through libsecret: GNOME Keyring or KWallet, and in a Flatpak libsecret's own file. Every
    failure (none installed, none running, locked and dismissed) is the same to the app: it asks for the password.

    A call can sit behind the keyring's own prompt for as long as the person leaves it open. It must not be cancelled:
    GNOME Keyring (48.0) crashes when its prompt is, and every other app loses its passwords until it runs again. So the
    calls have a thread of their own, one after the other, and we only stop waiting."""
    WAIT_S = 60
    FLATPAK = os.path.exists("/.flatpak-info")

    def __init__(self):
        self.secret = self.schema = None
        try:
            import gi
            gi.require_version("Secret", "1")
            from gi.repository import Secret
        except (ImportError, ValueError):
            return
        self.secret = Secret
        self.schema = Secret.Schema.new(SCHEMA, Secret.SchemaFlags.NONE, {"account": Secret.SchemaAttributeType.STRING})
        self.jobs, self.lock, self.pending = queue.Queue(), threading.Lock(), []
        threading.Thread(target=self._run, daemon=True, name="keyring").start()

    def _run(self):
        while True:
            work, wait = self.jobs.get()
            try:
                self._fresh()
                wait.answer = work()
            except Exception:  # noqa: BLE001  (GLib.Error, whose text is the keyring's own)
                pass
            with self.lock:
                self.pending.remove(wait)
            wait.over.set()
            work = wait = None  # they hold a password

    def _put(self, work, wait):
        """-> whether it is behind a call nobody waits for any more, which may be at its prompt for good."""
        with self.lock:
            behind = any(w.given_up for w in self.pending)
            self.pending.append(wait)
            self.jobs.put((work, wait))
        return behind

    def _ask(self, work, wait=None):
        """What work() said, or None: it failed, or had no answer in time. It may still be done later."""
        wait = wait or Waiting()
        if not self.secret or wait.given_up:
            return None
        if self._put(work, wait) or not wait.over.wait(self.WAIT_S):
            wait.cancel()
        return None if wait.given_up else wait.answer

    def _fresh(self):
        """The next call finds the keyring that runs now. libsecret keeps to the one it first met, even after that one
        has ended and another has taken its place."""
        self.secret.Service.disconnect()

    def _lookup(self, pubkey):
        return self.secret.password_lookup_sync(self.schema, {"account": pubkey}, None)

    def _store(self, pubkey, password):
        first = self.FLATPAK and not os.path.exists(self._flatpak_file())
        self.secret.password_store_sync(self.schema, {"account": pubkey}, self.secret.COLLECTION_DEFAULT,
                                        "Nostr Vault key password", password, None)
        if not self.FLATPAK:
            return self._lookup(pubkey) == password
        # The file is locked with a secret the portal gives, and KWallet 6.13's can give one it doesn't keep. So ask for
        # the secret again, as the next start does. A new file that it doesn't open holds nothing for anyone.
        self._fresh()
        kept = False
        try:
            kept = self._lookup(pubkey) == password
        finally:
            if first and not kept:
                os.unlink(self._flatpak_file())
        return kept

    @staticmethod
    def _running():
        from gi.repository import Gio, GLib
        return Gio.bus_get_sync(Gio.BusType.SESSION, None).call_sync(
            "org.freedesktop.DBus", "/", "org.freedesktop.DBus", "NameHasOwner", GLib.Variant("(s)", ("org.freedesktop.secrets",)),
            None, Gio.DBusCallFlags.NONE, 5000, None).unpack()[0]

    @staticmethod
    def _data():
        return os.environ.get("XDG_DATA_HOME") or os.path.expanduser("~/.local/share")

    def _flatpak_file(self):
        """libsecret's own, for this app alone: a Flatpak doesn't reach the keyring itself."""
        return os.path.join(self._data(), "keyrings", "default.keyring")

    def _kept_here(self):
        """Which keyrings have files on this computer. One that is off or has ended still holds our entry, and nothing
        on the bus says so."""
        kinds = (("kwalletd", ".kwl"), ("keyrings", ".keyring"))  # KWallet, GNOME Keyring
        folders = [(os.path.join(self._data(), folder), end) for folder, end in kinds]
        return [f for f, end in folders if os.path.isdir(f) and any(n.endswith(end) for n in os.listdir(f))]

    def _elsewhere(self):
        """Which of those isn't the one that answers now: our entry may be in it, even when this one had it too."""
        from gi.repository import Gio, GLib
        pid = Gio.bus_get_sync(Gio.BusType.SESSION, None).call_sync(
            "org.freedesktop.DBus", "/", "org.freedesktop.DBus", "GetConnectionUnixProcessID",
            GLib.Variant("(s)", ("org.freedesktop.secrets",)), None, Gio.DBusCallFlags.NONE, 5000, None).unpack()[0]
        with open(f"/proc/{pid}/comm", encoding="utf-8") as f:
            name = f.read()
        own = "keyrings" if name.startswith("gnome-keyring") else "kwalletd" if name.startswith(("kwalletd", "ksecretd")) else ""
        return [f for f in self._kept_here() if os.path.basename(f) != own]

    def _would_prompt(self):
        s = self.secret
        if not self._running():
            return False  # nothing with a prompt: a Flatpak's own file, or no keyring
        service = s.Service.get_sync(s.ServiceFlags.LOAD_COLLECTIONS, None)
        ring = s.Collection.for_alias_sync(service, s.COLLECTION_DEFAULT, s.CollectionFlags.NONE, None)
        return ring is None or ring.get_locked()

    def get(self, pubkey, waiting=None):
        """The password, or None. Waits while the keyring asks to be unlocked; `waiting` is a Waiting to end that."""
        return self._ask(lambda: self._lookup(pubkey), waiting) or None

    def set(self, pubkey, password):
        """Whether it is remembered, read back to be sure."""
        return bool(self._ask(lambda: self._store(pubkey, password)))

    def remember(self, pubkey, password):
        """The same without waiting, and without a prompt: a locked keyring was just asked and had no answer."""
        if self.secret:
            self._put(lambda: self._would_prompt() or self._store(pubkey, password), Waiting())

    def forget(self, pubkey):
        """Whether its entry is gone. True as well when there never was a keyring. A locked keyring keeps the entry and
        gives no error, so this looks again, locked entries too; neither call prompts, but a Flatpak's portal can. None:
        it couldn't tell, as when the keyring is off, or another call still sits at its prompt."""
        if not self.secret:
            return True

        def clear():
            s, entry = self.secret, {"account": pubkey}
            if self.FLATPAK and not os.path.exists(self._flatpak_file()):
                return True  # nothing was ever kept, and asking can bring up a prompt
            try:
                s.password_clear_sync(self.schema, entry, None)
                if s.password_search_sync(self.schema, entry, s.SearchFlags.ALL, None):
                    return False
            except Exception:  # noqa: BLE001  (GLib.Error)
                # Asking starts the keyring where there is one.
                return None if self._running() or self._kept_here() else True
            if self.FLATPAK:
                try:  # libsecret keeps its file as it was before, the entry still in it
                    os.unlink(self._flatpak_file() + "~")
                except FileNotFoundError:
                    pass
                return True
            return None if self._elsewhere() else True  # it may be in one that isn't running
        return self._ask(clear)


# ---- all of it together

class Saved:
    """A key that is on the disk and open. `remembered`: the keyring has its password. `nsec`: only for a key just made,
    to show once."""

    def __init__(self, pubkey, remembered, nsec=None):
        self.pubkey, self.remembered, self.nsec = pubkey, remembered, nsec


class Keys:
    """`folder`: <data>/keys. `box_npub()`: the vault's mesh npub now, or "": nv-signer refuses to log in to it."""

    def __init__(self, folder, box_npub=lambda: "", program=SIGNER, keyring=None):
        self.files = KeyFiles(folder)
        self.files.clean()
        self.signer = Signer(folder, program)
        self.keyring = keyring or Keyring()
        self.box_npub = box_npub
        self.opened = None  # the account open now
        self.box = ""  # the mesh npub nv-signer has for it

    def accounts(self):
        return self.files.accounts()

    def made(self):
        """The keys made here that haven't signed a profile, a follow list or a relay list yet, and when, from
        nv-signer's own record (copies.go, inMade). A record that is missing or can't be read: not made here."""
        out = []
        for pubkey in self.accounts():
            try:
                with open(os.path.join(self.files.folder, pubkey + ".lists"), encoding="utf-8") as f:
                    kept = json.load(f)
                at, lists = kept.get("madeAt"), kept.get("lists") or {}
            except (OSError, ValueError, AttributeError):
                continue
            if type(at) is int and at > 0 and not any(kind in lists for kind in ("0", "3", "10002")):
                out.append({"pubkey": pubkey, "at": at})
        return out

    def end(self):
        self.opened = None
        self.signer.end()

    def _open(self, pubkey, ncryptsec, password):
        box = self.box_npub() or ""
        res = self.signer.call("open", pubkey=pubkey, ncryptsec=ncryptsec, password=password, boxNpub=box)
        self.opened, self.box = res["pubkey"], box

    def _save(self, pubkey, ncryptsec, password):
        """The order that loses no key: file, read back, open, and only then the keyring."""
        def opens(locked):
            if self.signer.call("import", ncryptsec=locked, password=password, check=True)["pubkey"] != pubkey:
                raise Trouble("wrong_account", "That key is for another account.")

        self.files.save(pubkey, ncryptsec, opens)
        self._open(pubkey, ncryptsec, password)
        return self.keyring.set(pubkey, password)

    def make(self, password):
        """A new key. Nothing is shown until it is saved: a key someone wrote down must also be here."""
        check_new_password(password)
        made = self.signer.call("make", password=password)
        try:
            remembered = self._save(made["pubkey"], made["ncryptsec"], password)
        except Trouble:
            try:
                self.files.delete(made["pubkey"])  # nobody has seen this key: don't leave an account nobody made
            except Trouble:
                pass
            raise
        return Saved(made["pubkey"], remembered, made["nsec"])

    def bring(self, key, password, account=None):
        """An nsec with a new password for it, or an ncryptsec with its own. `account`: the pubkey it must be for (the
        page's old locked key: the page deletes its copy only after this returns)."""
        key = key.strip()
        if key.lower().startswith("ncryptsec1"):
            got = self.signer.call("import", ncryptsec=key, password=password)
        else:
            check_new_password(password)
            got = self.signer.call("import", nsec=key, password=password)
        if account and got["pubkey"] != account:
            raise Trouble("wrong_account", "That key is for another account.")
        return Saved(got["pubkey"], self._save(got["pubkey"], got["ncryptsec"], password))

    def open(self, pubkey, password):
        """Opens the account's key."""
        first = None
        for more in ("", ".old"):  # .old: a save was cut off after it put the new file in place
            locked = self.files.read(pubkey, more)
            if locked is None:
                continue
            try:
                self._open(pubkey, locked, password)
            except Trouble as e:
                if e.code == "signer_gone":
                    raise
                first = first or e
                continue
            if more:
                try:
                    self.files.keep_old(pubkey)
                except OSError:
                    pass
            else:
                self.files.settle(pubkey)
            return
        raise first or Trouble("no_key", "There's no key for this account on this computer.")

    def open_remembered(self, pubkey, waiting=None):
        """Opens it with the keyring's password. False: the person has to type it."""
        if pubkey not in self.accounts():
            raise Trouble("no_key", "There's no key for this account on this computer.")
        password = self.keyring.get(pubkey, waiting)
        if not password:
            return False
        try:
            self.open(pubkey, password)
        except Trouble as e:
            if e.code == "wrong_password":
                return False
            raise
        return True

    def back_up(self, pubkey, password, form):
        """The key as "ncryptsec" or "nsec". The password is the one just typed, never the keyring's."""
        def export():
            if self.opened != pubkey:
                self.open(pubkey, password)
            return self.signer.call("export", pubkey=pubkey, password=password, **{"as": form})[form]
        try:
            return export()
        except Trouble as e:
            if e.code not in ("not_open", "signer_gone"):
                raise
        self.opened = None  # nv-signer had ended, and a new one has no account open
        return export()

    def delete(self, pubkey):
        """Deletes the key here. The person has said yes. -> whether the keyring's entry is gone
        too (Keyring.forget: True, False or None)."""
        asked = self.signer.call("delete", pubkey=pubkey)
        self.signer.call("answer", token=asked["ask"]["token"], yes=True)
        if self.opened == pubkey:
            self.opened = None
        self.files.delete(pubkey)
        return self.keyring.forget(pubkey)

    def page(self, op, pubkey, event=None, deleted=None, scheme=None, peer=None, text=None):
        """What the web page may ask for, and nothing else. -> the answer, or one with "ask" for nv_key_ui's Question."""
        box = self.box_npub() or ""
        if box and box != self.box and pubkey == self.opened:  # made during setup, before the box had its mesh key
            self.signer.call("box", pubkey=pubkey, boxNpub=box)
            self.box = box
        if op == "sign":
            more = {} if deleted is None else {"deleted": deleted}  # the whole events a deletion names by id
            return self.signer.call("sign", pubkey=pubkey, event=event, **more)
        if op in ("encrypt", "decrypt"):
            return self.signer.call(op, pubkey=pubkey, scheme=scheme, peer=peer, text=text)
        raise Trouble("bad_request", "Unknown request.")

    def answer(self, token, yes):
        """The person's answer to a question. A no is said too, so the question doesn't stay open."""
        try:
            return self.signer.call("answer", token=token, yes=bool(yes))
        except Trouble as e:
            if not yes and e.code in ("declined", "no_question"):
                return None
            raise


def check_new_password(password):
    if len(password) < MIN_PASSWORD:
        raise Trouble("short_password", f"Use {MIN_PASSWORD} characters or more.")


class KeyWork:
    """One thread for everything above, in the order asked. The window's in_thread writes errors to window.log; this
    hands them back instead, and one that isn't a Trouble loses its text."""

    def __init__(self, to_main):
        """`to_main(fn)`: runs fn on the main loop (GLib.idle_add)."""
        self.to_main = to_main
        self.jobs = queue.Queue()
        threading.Thread(target=self._run, daemon=True, name="keys").start()

    def do(self, work, done):
        """work() on the thread, then done(result, trouble) on the main loop; one of the two is None."""
        self.jobs.put((work, done))

    def stop(self):
        self.jobs.put(None)

    def _run(self):
        while True:
            job = self.jobs.get()
            if job is None:
                return
            work, done = job
            result = trouble = None
            try:
                result = work()
            except Trouble as e:
                trouble = e.with_traceback(None)
            except Exception:  # noqa: BLE001
                trouble = Trouble("internal", "Something went wrong, so nothing was done.")
            self.to_main(lambda d=done, r=result, t=trouble: d(r, t) and False)
            job = work = done = result = trouble = None  # the closures hold what was typed


# ---- showing an account

def npub(pubkey):
    """The npub of a hex pubkey (bech32, BIP-173)."""
    chars = "qpzry9x8gf2tvdw0s3jn54khce6mua7l"
    bits = int(pubkey, 16) << 4  # 256 bits as 52 groups of 5
    data = [(bits >> (5 * (51 - i))) & 31 for i in range(52)]
    chk = 1
    for v in [3] * 4 + [0] + [ord(c) & 31 for c in "npub"] + data + [0] * 6:
        top, chk = chk >> 25, (chk & 0x1FFFFFF) << 5 ^ v
        for i, g in enumerate((0x3B6A57B2, 0x26508E6D, 0x1EA119FA, 0x3D4233DD, 0x2A1462B3)):
            chk ^= g if (top >> i) & 1 else 0
    chk ^= 1
    return "npub1" + "".join(chars[d] for d in data + [(chk >> 5 * (5 - i)) & 31 for i in range(6)])
