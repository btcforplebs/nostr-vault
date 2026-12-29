"""Who holds the port (nv_port.py) and whether an address is the vault's page (nv_bridge.is_page), on made-up tables and
addresses. python3 key-place-test.py [<the desktop folder>]"""
import os
import sys
import tempfile
import unittest

sys.dont_write_bytecode = True
sys.path.insert(0, sys.argv.pop(1) if len(sys.argv) > 1 else os.path.join(os.path.dirname(os.path.abspath(__file__)), "../desktop"))
import nv_bridge  # noqa: E402
import nv_port  # noqa: E402

HEAD = "  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode\n"
ANY6, LO6, MAPPED = "0" * 32, "0" * 24 + "01000000", "0000000000000000FFFF00000100007F"


def row(address, port, uid, state="0A"):
    return f"   0: {address}:{port:04X} {'0' * len(address)}:0000 {state} 00000000:00000000 00:00000000 00000000 {uid:5d}        0 1 1\n"


class Port(unittest.TestCase):
    def holders(self, four="", six=""):
        with tempfile.TemporaryDirectory() as d:
            for name, rows in (("4", four), ("6", six)):
                with open(os.path.join(d, name), "w", encoding="ascii") as f:
                    f.write(HEAD + rows)
            return nv_port.holders(8080, (d + "/4", d + "/6", d + "/missing"))

    def test_every_address_and_this_one(self):
        for four, six in ((row("00000000", 8080, 7), ""), (row("0100007F", 8080, 7), ""), ("", row(ANY6, 8080, 7)), ("", row(MAPPED, 8080, 7))):
            self.assertEqual(self.holders(four, six), {7})

    def test_not_ours(self):
        self.assertEqual(self.holders(row("0100007F", 8081, 7) + row("0100007F", 8080, 7, "01") + row("0A00000A", 8080, 7), row(LO6, 8080, 7)), set())

    def test_two_holders_are_never_right(self):
        self.assertEqual(self.holders(row("0100007F", 8080, 1000), row(ANY6, 8080, 0)), {0, 1000})
        was = nv_port.holders
        try:
            for who, package, flatpak in (({0}, True, False), ({0, 1000}, False, False), (set(), False, False), ({os.getuid() or 5}, False, bool(os.getuid()))):
                nv_port.holders = lambda _p, who=who: who
                self.assertEqual((nv_port.held(8080, False), nv_port.held(8080, True)), (package, flatpak) if os.getuid() else (package, package))
        finally:
            nv_port.holders = was


class Page(unittest.TestCase):
    def test_only_the_vaults_page(self):
        ours = "http://127.0.0.1:8080"
        for uri in ("/", "/#/feed", "/?a=1#x"):
            self.assertTrue(nv_bridge.is_page(ours + uri, ours), uri)
        for uri in (None, "", "about:blank", ours, ours + "/napplet-frame.html", ours + "0/", "http://127.0.0.1:8080@evil.example/", "http://u@127.0.0.1:8080/",
                    "https://127.0.0.1:8080/", "http://localhost:8080/", "http://127.0.0.1/", "blob:" + ours + "/x", "http://[::1"):
            self.assertFalse(nv_bridge.is_page(uri, ours), uri)


if __name__ == "__main__":
    unittest.main()
