"""The places the setup page offers for the vault: this computer's drives."""
import shutil


def drive_choices():
    """Places the vault could live: real drives, most free space first."""
    seen, out = set(), []
    try:
        with open("/proc/mounts", encoding="utf-8") as f:
            mounts = [line.split() for line in f]
    except OSError:
        mounts = []
    skip = ("/boot", "/snap", "/run", "/dev", "/sys", "/proc", "/tmp", "/etc", "/var/lib/docker")
    for m in mounts:
        dev, mnt = m[0], m[1].replace("\\040", " ")
        fstype, opts = (m[2], m[3].split(",")) if len(m) > 3 else ("", [])
        if "ro" in opts or fstype in ("iso9660", "squashfs", "udf"):
            continue  # a CD, a snap or anything read-only can't hold a vault
        if not dev.startswith("/dev/") or any(mnt == s or mnt.startswith(s + "/") for s in skip) or dev in seen:
            continue
        seen.add(dev)
        try:
            du = shutil.disk_usage(mnt)
        except OSError:
            continue
        path = "/var/lib/nostr-vault" if mnt in ("/", "/var") else mnt.rstrip("/") + "/nostr-vault"
        out.append({"path": path, "free": du.free, "sd": dev.startswith("/dev/mmcblk")})
    out.sort(key=lambda d: -d["free"])
    return out
