"""What the window needs from this computer around the vault: its log in a terminal, whether its drive is missing or
full, and plain words for a setup or a start that didn't work. (A Flatpak uses only drive_full: its vault has a log
file, its data in the app's own folder, and no password to ask for.)"""
import os
import shlex
import shutil
import subprocess

import nv_drives
import nv_heal
import nv_port

MISSING = "/run/nostr-vault-drive-missing"  # /usr/lib/nostr-vault/drive writes it, and removes it once the drive is back
FULL = "/run/nostr-vault-drive-full"  # the place whose drive has no room, also after Move vault (the same writer)
ROOM = 50 * 1024 * 1024  # less than this and the vault can't start or save
PREFIX = "nostr-vault-setup: "
LOG = ["journalctl", "-fu", "nostr-vault", "-u", "nostr-vault-mesh"]
# Every terminal takes a program to run in its own way. The desktop's own choice first (Debian and Ubuntu have
# x-terminal-emulator; Fedora and Arch don't), then what GNOME, KDE and the others bring, then the rest.
TERMINALS = (
    ("xdg-terminal-exec",), ("x-terminal-emulator", "-e"),
    ("ptyxis", "--new-window", "--"), ("kgx", "--"), ("gnome-terminal", "--"), ("konsole", "-e"),
    ("xfce4-terminal", "-x"), ("mate-terminal", "-x"), ("cosmic-term", "--"), ("tilix", "-e"), ("terminator", "-x"),
    ("qterminal", "-e"), ("lxterminal", "-e"), ("foot",), ("kitty",), ("alacritty", "-e"), ("ghostty", "-e"),
    ("wezterm", "start", "--"), ("st", "-e"), ("urxvt", "-e"), ("xterm", "-e"),
)


def drive_missing(path=MISSING):
    """The sentence that says which drive is missing, or ''."""
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            return f.read(1000).strip()
    except OSError:
        return ""


def drive_full(data, path=FULL, stat=os.statvfs):
    """The folder whose drive has no room left for the vault, or ''. `data`: the vault's folder."""
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            noted = f.read(5000).strip()
    except OSError:
        noted = ""
    for place in (noted, data or ""):
        if not place.startswith("/"):
            continue
        at = place
        while at != "/" and not os.path.exists(at):
            at = os.path.dirname(at)
        try:
            st = stat(at)
        except OSError:
            continue
        if st.f_bavail * st.f_frsize < ROOM:  # looked at now: the note may be from before some room was made
            return place
    return ""


def why_waiting(env, port, service_state, flatpak):
    """What the waiting page says about a vault that doesn't answer. No widgets here: the window's tick runs it on a thread."""
    return {"port": port, "state": "taken" if nv_port.taken(port, flatpak) else service_state(),
            "drive": "" if flatpak else drive_missing(), "full": drive_full(env.get("NV_DATA_DIR", nv_drives.DEFAULT))}


def no_password(code, out, command):
    """Why pkexec didn't run the command, or '' when it did. `code`: its exit code, or None when it isn't there."""
    by_hand = "in a terminal: sudo " + shlex.join(command)
    if code == 126:
        return "The password window was closed, so nothing was changed."
    if code is None or (code == 127 and "authentication agent" in out):
        return "This desktop has no password window, so the app can't do this by itself. Run this " + by_hand
    if code == 127:
        return "The password wasn't accepted, or your account may not change this computer. Nothing was changed. " \
               "You can also run this " + by_hand
    return ""


def setup_failed(code, out, command):
    """What the setup page says when setup didn't work: about the password, else setup's own sentence."""
    said = no_password(code, out, command)
    if said:
        return said + (" Press Start my vault to try again." if code == 126 else "")
    lines = [line[len(PREFIX):] for line in out.splitlines() if line.startswith(PREFIX)]
    text = lines[-1].strip() if lines else ""
    return text[:1].upper() + text[1:] if text else \
        "Setup stopped before it was done. To see why, run this in a terminal: sudo " + shlex.join(command)


def start_failed(code, out, command):
    """The same for the waiting page's Start the vault."""
    return no_password(code, out, command) or "It stopped with an error. Show its log says why."


def terminal(argv, which=shutil.which):
    """The command that runs argv in a terminal this computer has, or None."""
    for name, *how in TERMINALS:
        if which(name):
            # These two want the whole command as one word (nothing in LOG needs quoting).
            return [name, *how, " ".join(argv)] if name in ("lxterminal", "tilix") else [name, *how, *argv]
    return None


def show_log(notify):
    cmd = terminal(LOG)
    if not cmd:
        notify("No terminal app found", "To see the vault's log, run this in a terminal: " + " ".join(LOG))
        return
    # Through sh's "&", so the terminal isn't this process's child: it can stay open for hours, past the window and
    # restart_as_tray's exec, after which nothing here would reap it.
    subprocess.run(["sh", "-c", '"$@" &', "sh", *cmd], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                   stderr=subprocess.DEVNULL, env=nv_heal.child_env(dict(os.environ)))  # not our variables (nv_heal.OWN_VARS)
