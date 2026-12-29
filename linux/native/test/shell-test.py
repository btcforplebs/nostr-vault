"""nv_shell.py's rules, with no display: links from other apps, saved files' names, the tray's status line, the count.
  python3 -I linux/native/test/shell-test.py   (needs python3-gi)
The window itself (alerts after a reopen, a real download, a link launch) is shell-probe.py's."""
import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "desktop"))
sys.dont_write_bytecode = True
import nv_shell as s  # noqa: E402


class Links(unittest.TestCase):
    def test_link_becomes_one_encoded_address(self):
        self.assertEqual(s.link_route(["nostr:npub1abc"]), "#/open?link=nostr%3Anpub1abc")
        self.assertEqual(s.link_route(["--x", "NostrVault://group?ref=a&code=b#c"]), "#/open?link=NostrVault%3A%2F%2Fgroup%3Fref%3Da%26code%3Db%23c")
        self.assertEqual(s.route_hash(s.link_route(["nostrvault://feed"])), "#/open?link=nostrvault%3A%2F%2Ffeed")

    def test_not_links(self):
        for a in ([], ["https://example.com"], ["feed"], ["nostr"], ["nostr:nsec1abc"], ["nostr:NCRYPTSEC1abc"], ["nostr:a\nb"], ["nostr:é"], ["nostr:" + "a" * 3000]):
            self.assertIsNone(s.link_route(a), a)

    def test_routes(self):
        self.assertEqual(s.route_hash("devices"), "#/devices")
        self.assertEqual(s.route_hash("nope", "#/feed"), "#/feed")
        self.assertEqual(s.route_hash("#/compose?text=x", "#/feed"), "#/feed")
        self.assertEqual(s.route_hash(None), "")


class Files(unittest.TestCase):
    def test_names(self):
        for given, want in (("nostrvault-backup-2026-12-24.zip", None), ("../../.bashrc", "bashrc"), ("a\\b\\c.txt", "c.txt"),
                            ("", "download"), (None, "download"), ("..", "download"), ("a\x00\nb.txt", "ab.txt"), ("été.zip", None)):
            self.assertEqual(s.safe_name(given), want or given)
        long = s.safe_name("é" * 400 + ".zip")
        self.assertTrue(long.endswith(".zip") and len(long.encode()) <= s.NAME_MAX)

    def test_a_second_file_keeps_the_first(self):
        with tempfile.TemporaryDirectory() as d:
            self.assertEqual(s.free_path(d, "b.zip"), d + "/b.zip")
            open(d + "/b.zip", "w").close()
            self.assertEqual(s.free_path(d, "b.zip"), d + "/b (1).zip")
            os.symlink("/nowhere", d + "/b (1).zip")
            self.assertEqual(s.free_path(d, "b.zip"), d + "/b (2).zip")

    def test_a_folder_only_the_sandbox_has(self):
        with tempfile.TemporaryDirectory() as d:
            info = d + "/info"

            def given(text):
                with open(info, "w") as f:
                    f.write(text)
            given("[Context]\nshared=network;\n")
            self.assertTrue(s.leaves_sandbox("/run/user/1000/doc/ab12/b.zip", info, "/run/user/1000"))
            self.assertFalse(s.leaves_sandbox("/home/u/b.zip", info, "/run/user/1000"))
            given("[Context]\nfilesystems=!home;\n")
            self.assertFalse(s.leaves_sandbox("/home/u/b.zip", info, "/run/user/1000"))
            given("[Context]\nfilesystems=xdg-download;\n")
            self.assertTrue(s.leaves_sandbox("/home/u/Downloads/b.zip", info, "/run/user/1000"))


class Tray(unittest.TestCase):
    def line(self, mesh, flatpak, state="active", env=None):
        return s.status_line({"NV_OWNER": "npub1x"} if env is None else env, lambda: state, mesh, flatpak, now=1000)

    def test_status(self):
        self.assertEqual(self.line({}, True), "Vault running")  # it has no mesh, so nothing about one
        self.assertEqual(self.line({}, False), "Vault running · mesh not running")
        self.assertEqual(self.line({"devices": 1, "updated": 990}, False), "Vault running · 1 device on the mesh")
        self.assertEqual(self.line({"devices": 3, "updated": 900}, False), "Vault running · mesh not running")
        self.assertEqual(self.line({}, True, state="failed"), "Vault stopped (failed)")
        self.assertEqual(self.line({}, True, env={}), "Not set up yet")

    def test_count(self):
        for title, n in (("(3) Nostr Vault", "3"), ("(99+) Nostr Vault", "99+"), ("Nostr Vault", ""), (None, ""), ("(x) y", "")):
            self.assertEqual(s.unread_of(title), n)


class Setup(unittest.TestCase):
    """The setup page's helpers: the log's terminal, the missing drive, setup's list, and the Flatpak's port."""

    def test_log_in_the_terminal_this_computer_has(self):
        import nv_local as n
        for has, want in ((["x-terminal-emulator", "xterm"], ["x-terminal-emulator", "-e", "journalctl"]), (["ptyxis"], ["ptyxis", "--new-window", "--", "journalctl"]),
                          (["konsole"], ["konsole", "-e", "journalctl"]), (["kitty", "xterm"], ["kitty", "journalctl"]), (["foot"], ["foot", "journalctl"])):
            self.assertEqual(n.terminal(n.LOG, lambda name: name in has)[:len(want)], want)
        self.assertEqual(n.terminal(n.LOG, lambda name: name == "tilix"), ["tilix", "-e", " ".join(n.LOG)])
        self.assertIsNone(n.terminal(n.LOG, lambda name: False))
        said, n.terminal = [], lambda argv: None
        n.show_log(lambda *a: said.append(a))
        self.assertIn("journalctl -fu nostr-vault", said[0][1])

    def test_missing_drive(self):
        import nv_local as n
        with tempfile.TemporaryDirectory() as d:
            self.assertEqual(n.drive_missing(d + "/no"), "")
            with open(d + "/m", "w") as f:
                f.write("the drive\n")
            self.assertEqual(n.drive_missing(d + "/m"), "the drive")

    def test_full_drive(self):
        import types
        import nv_local as n

        def free(mb):
            return lambda _at: types.SimpleNamespace(f_bavail=mb, f_frsize=1024 * 1024)
        with tempfile.TemporaryDirectory() as d:
            self.assertEqual(n.drive_full(d, d + "/no", free(500)), "")
            self.assertEqual(n.drive_full(d + "/not/yet", d + "/no", free(3)), d + "/not/yet")
            with open(d + "/f", "w") as f:
                f.write("/\n")
            self.assertEqual(n.drive_full(d, d + "/f", free(3)), "/")
            self.assertEqual(n.drive_full(d, d + "/f", free(500)), "", "room was made since")
            self.assertEqual(n.drive_full(None, d + "/no", free(3)), "")

    def test_setup_that_did_not_work(self):
        import nv_local as n
        cmd = ["/usr/bin/nostr-vault-setup", "--owner", "npub1x", "--data", "/mnt/My Disk/nostr-vault"]
        by_hand = "sudo /usr/bin/nostr-vault-setup --owner npub1x --data '/mnt/My Disk/nostr-vault'"
        self.assertEqual(n.setup_failed(126, "Error executing command as another user: Request dismissed\n", cmd),
                         "The password window was closed, so nothing was changed. Press Start my vault to try again.")
        for code, out in ((None, "No such file"), (127, "Error creating textual authentication agent: /dev/tty\n")):
            said = n.setup_failed(code, out, cmd)
            self.assertTrue(said.startswith("This desktop has no password window") and said.endswith(by_hand), said)
        self.assertIn("wasn't accepted", n.setup_failed(127, "Error executing command as another user: Not authorized\n", cmd))
        self.assertEqual(n.setup_failed(1, "Jan 1 havend: x\nnostr-vault-setup: the vault didn't start: a. b\nodd\n", cmd), "The vault didn't start: a. b")
        self.assertIn(by_hand, n.setup_failed(1, "Job for x failed.\n", cmd))
        self.assertIn("log", n.start_failed(1, "Job for x failed", ["systemctl", "start", "nostr-vault.service"]))
        self.assertNotIn("Start my vault", n.start_failed(126, "", ["systemctl"]))

    def test_setups_list(self):
        import nv_drives as n
        with tempfile.TemporaryDirectory() as d:
            with open(d + "/s", "w") as f:
                f.write("#!/bin/sh\nprintf '5\\t-\\t/mnt/My Disk/nostr-vault\\nodd line\\n4\\tsd\\t/var/lib/nostr-vault\\n'\n")
            os.chmod(d + "/s", 0o755)
            self.assertEqual(n.drive_choices(d + "/s"), [{"path": "/mnt/My Disk/nostr-vault", "free": 5120, "sd": False, "new": True},
                                                         {"path": "/var/lib/nostr-vault", "free": 4096, "sd": True, "new": False}])
            self.assertEqual(n.drive_choices(d + "/none"), [])

    def test_flatpak_ports(self):
        import nv_flatpak as f
        busy, saved, npub = set(), {}, "npub1" + "q" * 58
        with tempfile.TemporaryDirectory() as d:
            f._free, f.write_env, f.data_dir = lambda p, _host: p not in busy, saved.update, lambda: d

            def ports(current, typed=""):
                saved.clear()
                ok, text = f.setup(npub, current, typed)
                return (saved["NV_PORT"], saved["NV_MESH_DOOR_PORT"]) if ok else text
            self.assertEqual(ports({}), ("23355", ""))
            busy.update((23356, 9001))
            self.assertEqual(ports({}), ("23357", ""))
            self.assertEqual(ports({}, " 9000 "), ("9000", "9002"))
            self.assertEqual(ports({"NV_PORT": "8080"}, "9000"), ("8080", ""), "a vault that is set up keeps its port")
            self.assertIn("already used", ports({}, "9001"))
            for bad in ("80", "x", "70000", "3355", "٩٠٠٠"):
                self.assertNotIsInstance(ports({}, bad), tuple, bad)


unittest.main()
