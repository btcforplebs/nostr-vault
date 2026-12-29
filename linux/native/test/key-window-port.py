"""key-window-flatpak.sh's "port": the Flatpak's window runs its vault, whose havend is killed again and again.
  python3 -I key-window-port.py <path to nostr-vault-desktop>
Says "PORT <port>" once the vault answers, then PASS or FAIL."""
import importlib.machinery
import importlib.util
import os
import sys
import time

loader = importlib.machinery.SourceFileLoader("nv_desktop", sys.argv[1])
m = importlib.util.module_from_spec(importlib.util.spec_from_loader("nv_desktop", loader))
sys.dont_write_bytecode = True
loader.exec_module(m)
from gi.repository import Gtk  # noqa: E402

m.fp.setup(os.environ["NV_TEST_NPUB"], m.read_env())
app = m.App()
app.register(None)
port = m.vault_port(app.env)


def spin(until, wait=40):
    end = time.monotonic() + wait
    while not until() and time.monotonic() < end:
        Gtk.main_iteration_do(False)
        time.sleep(0.005)
    return until()


def havend():
    return [p for p in m.children()[0] if open(f"/proc/{p}/comm").read().strip() == "havend"]


up = spin(lambda: m.answers(port))
print("PORT", port, flush=True)
print("PASS: the vault answers on the port the window holds" if up else "FAIL: the vault never answered", flush=True)
kills, end = 0, time.monotonic() + 17
while time.monotonic() < end:
    m.SUPERVISOR.wait_s = 1
    for p in havend():
        os.kill(p, 9)
        kills += 1
    spin(lambda: False, 0.7)
print(f"{'PASS' if kills > 5 else 'FAIL'}: havend was killed {kills} times", flush=True)
print("PASS: and it answers again" if spin(lambda: m.answers(port)) else "FAIL: it doesn't answer again", flush=True)
app.bridge.close()
m.SUPERVISOR.stop()
spin(lambda: not havend(), 15)
os._exit(0)
