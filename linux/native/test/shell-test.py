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


unittest.main()
