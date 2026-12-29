"""Copying a key on Wayland, where only a real click may set the clipboard: the key and its secret mark are both offered, it
is gone after its time, it can be copied again, and what someone else copied stays. key-test.sh copy runs it, inside a sway
that is itself a window on Xvfb, so xdotool can click. NV_OUTER is that Xvfb's display."""
import json
import os
import subprocess
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.environ.get("NV_DESKTOP_SHARE") or os.path.join(HERE, "..", "desktop"))
sys.dont_write_bytecode = True
import nv_key_ui as ui  # noqa: E402
import nv_keys as k  # noqa: E402
from gi.repository import Gdk, Gtk  # noqa: E402

ui.CLEAR_S = 5
k.Keyring.set = lambda *_: False  # its prompt would take the mouse


def rest(seconds):
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        Gtk.main_iteration_do(False)
        time.sleep(0.003)


def run(*command):
    p = subprocess.Popen(["timeout", "4", *command], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    while p.poll() is None:
        rest(0.02)
    return p.communicate()[0].decode()


def inside(w):
    yield w
    for c in w.get_children() if isinstance(w, Gtk.Container) else []:
        yield from inside(c)


def find(node, title):
    if node.get("name") == title and node.get("pid"):
        return node
    return next(filter(None, (find(n, title) for n in node.get("nodes", []) + node.get("floating_nodes", []))), None)


def check(what, ok):
    print(("PASS " if ok else "FAIL ") + what, flush=True)
    check.failed = getattr(check, "failed", 0) + (not ok)


def main():
    if "Wayland" not in type(Gdk.Display.get_default()).__name__:
        sys.exit("not on Wayland")
    window = Gtk.Window(title="Test window")
    window.show_all()
    with tempfile.TemporaryDirectory() as folder:
        keys = k.Keys(folder)
        made = keys.make("a password for tests")
        screens = ui.KeyScreens(keys, lambda: window)
        screens.open(lambda s: screens._backup(s, made.pubkey, "nsec", made.nsec, lambda: s.finish(None)), lambda _: None)
        rest(1.5)
        s = screens.current
        button = next(b for b in inside(s) if isinstance(b, Gtk.Button) and b.get_label() == "Copy")
        node = find(json.loads(run("swaymsg", "-t", "get_tree")), "Your secret key")
        x, y = button.translate_coordinates(s, button.get_allocated_width() // 2, button.get_allocated_height() // 2)
        outer = {**os.environ, "DISPLAY": os.environ["NV_OUTER"]}

        def mouse(*a):
            subprocess.run(["xdotool", *a], env=outer, check=True)
            rest(0.5)

        def offered():
            """-> (the key is there, it is marked)"""
            return run("wl-paste", "-n") == made.nsec, run("wl-paste", "-n", "-t", ui.SecretClipboard.HINT) == "secret"

        mouse("mousemove", str(node["rect"]["x"] + node["window_rect"]["x"] + x), str(node["rect"]["y"] + node["window_rect"]["y"] + y))
        mouse("mousemove_relative", "1", "1")
        mouse("click", "1")
        check("read at once, as GNOME does to keep it: only the mark", offered() == (False, True))
        rest(1.2)
        check("read later, still in front: the same", offered() == (False, True))
        ui.in_front = lambda: False  # wl-paste takes no keyboard, as an app someone pastes in would
        check("copied, and marked as a secret", offered() == (True, True))
        mouse("click", "1")
        rest(1)
        check("copied twice", offered() == (True, True))
        rest(ui.CLEAR_S)
        check("gone after its time", offered() == (False, False))
        mouse("click", "1")
        rest(1)
        check("copied again after that", offered() == (True, True))
        subprocess.run(["wl-copy", "mine"], check=True)
        rest(ui.CLEAR_S + 0.5)
        check("something copied since stays", run("wl-paste", "-n") == "mine")
        mouse("click", "1")
        rest(1)
        there = offered()
        screens.end()
        rest(0.3)
        check("gone when the app closes", there == (True, True) and offered() == (False, False))
    return 1 if check.failed else 0


if __name__ == "__main__":
    rc = main()
    print(f"key-copy-wayland-test rc={rc}", flush=True)
    sys.exit(rc)
