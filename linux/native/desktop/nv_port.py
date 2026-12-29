"""Who holds the vault's port. Another user of this computer could serve a page of their own on it while the vault is
stopped, so the window looks before it loads the vault's page and before it does anything for that page.

  - .deb, .rpm, Arch: systemd holds the port from boot (nostr-vault-port.socket) and hands it to the vault. Linux names
    the user who opened a port, not the one who answers on it, so it must be root.
  - Flatpak: the window holds it (nv_flatpak.Supervisor), so it must be this user.
"""
import os
import pwd
import urllib.error
import urllib.request

TABLES = ("/proc/net/tcp", "/proc/net/tcp6")
LISTENING = "0A"
# The addresses whose listener a connection to 127.0.0.1 can reach: every address, and that one, in both tables.
REACHED = {"00000000", "0100007F", "0" * 32, "0000000000000000FFFF00000100007F"}


def holders(port, tables=TABLES):
    """The user ids that listen where http://127.0.0.1:<port> goes."""
    found = set()
    for table in tables:
        try:
            with open(table, encoding="ascii") as f:
                rows = f.read().splitlines()[1:]
        except OSError:
            continue  # no IPv6 here
        for row in rows:
            cells = row.split()
            address, _, number = cells[1].partition(":")
            if cells[3] == LISTENING and address in REACHED and int(number, 16) == port:
                found.add(int(cells[7]))
    return found


def held(port, flatpak):
    """Whether only the one who should hold the port does."""
    return holders(port) == {os.getuid() if flatpak else 0}


def taken(port, flatpak):
    """Whether someone else has it. Not the vault's own user: that is a vault from before systemd held the port, in the
    seconds an update takes."""
    ours = {os.getuid()} if flatpak else {0}
    try:
        ours.add(pwd.getpwnam("nvvault").pw_uid)
    except KeyError:
        pass
    return bool(holders(port) - ours)


def answers(port, flatpak, state):
    """Whether the vault is there: the port is held by the right one and the vault answers on it. A stopped vault isn't
    asked: with the port held, nothing takes the connections, and they would pile up. `state`: a function."""
    if not held(port, flatpak) or state() in ("inactive", "failed", "deactivating"):
        return False
    try:
        urllib.request.urlopen(f"http://127.0.0.1:{port}/", timeout=2).close()
        return True
    except urllib.error.HTTPError:
        return True  # anything answering HTTP is havend
    except Exception:  # noqa: BLE001 - refused, timeout: not up
        return False
