"""The places the setup page offers for the vault. nostr-vault-setup makes the list (--places), so the window, the
terminal's --suggest and what setup then accepts can't differ."""
import os
import subprocess

SETUP = "/usr/bin/nostr-vault-setup"
DEFAULT = "/var/lib/nostr-vault"


def drive_choices(setup=SETUP):
    """Places the vault could live, most free space first."""
    try:
        text = subprocess.run([setup, "--places"], capture_output=True, text=True, errors="replace", timeout=10).stdout
    except (OSError, subprocess.SubprocessError):
        text = ""
    out = []
    for line in text.splitlines():
        cells = line.split("\t")
        if len(cells) == 3 and cells[0].isdigit() and cells[2].startswith("/"):
            out.append({"path": cells[2], "free": int(cells[0]) * 1024, "sd": cells[1] == "sd", "new": cells[2] != DEFAULT and not os.path.exists(cells[2])})
    return out
