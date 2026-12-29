"""What the window needs from this computer around the vault: its log in a terminal, and whether its drive is missing.
(The .deb, .rpm and Arch packages only: a Flatpak's vault has a log file, and its data in the app's own folder.)"""
import os
import shutil
import subprocess

import nv_heal

MISSING = "/run/nostr-vault-drive-missing"  # /usr/lib/nostr-vault/drive writes it, and removes it once the drive is back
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
