#!/usr/bin/env python3
"""Check linux/archy/manifest.yml, then start an image exactly as the manifest says, the way Archy does.

  check.py                  the manifest's own rules only
  check.py --image REF      also run REF (in rootless podman's store) and check it; REF stands in for container.image

Archy runs apps in rootless podman: every capability dropped, then the manifest's added back. This does the same, and
turns off podman's automatic tmpfs mounts, so only what the manifest declares is writable.
"""
import argparse, http.client, json, re, secrets, subprocess, sys, tempfile, time, urllib.error, urllib.parse, urllib.request
from pathlib import Path
import yaml

HERE = Path(__file__).resolve().parent
OWNER = "npub1xtscya34g58tk0z605fvr788k263gsu6cy9x0mhnm87echrgufzsevkk5s"  # as linux/test/check.sh: a throwaway
NODE = "npub14gku5gr63f0cjxffz75rqnljsh5skue2harlyk9mlsgqmzckthwqc5vphr"  # stands in for the Archy node; its secret was never kept
NAME, SECRET = "nv-archy-check", "nv-archy-check-code"
failed = []


def check(ok, what):
    print(("ok    " if ok else "FAIL  ") + what, flush=True)
    if not ok:
        failed.append(what)


def sh(*args, stdin=None, must=True):
    r = subprocess.run(args, input=stdin, capture_output=True, text=True)
    if must and r.returncode:
        sys.exit(f"{' '.join(args)}\n{r.stdout}{r.stderr}")
    return r


def manifest_rules(app):
    """The package's own rules. Archy's parser allows more (added capabilities, host network), so it can't check them."""
    c, sec, port = app["container"], app["security"], app["ports"][0]
    env = dict(e.split("=", 1) for e in app["environment"])
    names = set(env) | {e["key"] for e in c.get("secret_env", []) + c.get("derived_env", [])}
    uid = str(sec["user"])
    check(uid != "0" and c["data_uid"] == f"{uid}:{uid}", "a non-root user, who owns /data")
    check(f"USER {uid}:{uid}" in (HERE.parent / "Dockerfile").read_text(), "the same user as the image's")
    check(sec["capabilities"] == [], "no capabilities")
    check(sec["readonly_root"] is True and sec["no_new_privileges"] is True, "read-only root, no new privileges")
    check(sec["network_policy"] == "isolated" and "network" not in c, "its own network, never the host's")
    check(re.search(r":\d[\w.-]*(@sha256:[0-9a-f]{64})?$", c["image"]) is not None, "a fixed image version, not latest")
    check("NV_OWNER" not in names, "NV_OWNER is never set")
    check(env.get("NV_MODE") == "archy" and "NV_SETUP_CODE" in names, "Archy mode, with the setup code")
    check(len(app["ports"]) == 1 and port["bind"] == "127.0.0.1" and port["auth"] == "open", "one port, behind Archy's gate")
    check(env.get("NV_PUBLIC_PORT") == str(port["host"]) == str(app["interfaces"]["main"]["port"]),
          "the QR and the launch button use the published port")


def run_args(app, image, data, extra=()):
    """podman run arguments for the manifest, as Archy's container/podman_client.rs builds them."""
    sec, port = app["security"], app["ports"][0]
    args = ["--cap-drop=ALL", *[f"--cap-add={c}" for c in sec["capabilities"]], f"--user={sec['user']}",
            f"--read-only={str(sec['readonly_root']).lower()}", "--read-only-tmpfs=false",
            f"--memory={app['resources']['memory_limit'].removesuffix('i').lower()}",
            f"--publish={port['bind']}:{port['host']}:{port['container']}"]
    if sec["no_new_privileges"]:
        args.append("--security-opt=no-new-privileges")
    for v in app["volumes"]:
        args.append(f"--tmpfs={v['target']}:{v['tmpfs_options']}" if v["type"] == "tmpfs"
                    else f"--volume={data}:{v['target']}")
    args += [f"--env={e}" for e in app["environment"]]
    args += [f"--secret={SECRET},type=env,target={e['key']}" for e in app["container"]["secret_env"]]
    return [*args, *extra, image]


def get(url, data=None, proto=None):
    """proto: what Archy's gate would say in X-Forwarded-Proto. None sends no such header."""
    headers = {"X-Forwarded-Proto": proto} if proto else {}
    try:
        with urllib.request.urlopen(urllib.request.Request(url, data=data, headers=headers), timeout=5) as r:
            return r.status, r.read().decode(errors="replace")
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode(errors="replace")
    except OSError as e:
        return 0, str(e)


def wait_state(base, want, seconds=60):
    status = body = None
    end = time.time() + seconds
    while time.time() < end and sh("podman", "inspect", "-f", "{{.State.Running}}", NAME).stdout.strip() == "true":
        status, body = get(base + "/health")
        if status == 200 and json.loads(body).get("state") == want:
            return True
        time.sleep(1)
    print(f"      /health last said {status}: {body}")
    return False


def https_only(base, port, form, code):
    """The setup code lasts as long as the app, so it must not cross the LAN over plain HTTP."""
    for proto in ("http", None):
        status, _ = get(base + "/setup", form(code), proto)
        _, health = get(base + "/health", proto=proto)
        check(status == 403 and '"setup"' in health, f"the right setup code over {proto or 'an unnamed scheme'} is refused ({status})")
    secure = f"https://archy.local:{port}/setup"
    for path, want in (("/", secure), ("/setup", secure), ("/health", None)):
        conn = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
        try:
            conn.request("GET", path, headers={"Host": f"archy.local:{port}", "X-Forwarded-Proto": "http"})
            res = conn.getresponse()
            to, status = res.getheader("Location"), res.status
        except (OSError, http.client.HTTPException) as e:
            to, status = repr(e), 0
        finally:
            conn.close()
        check(to == want and status == (302 if want else 200), f"GET {path} over HTTP: {status}, sent to {to}")


def strangers_refused(port):
    """Archy's gate lets everyone through (auth: open), so the vault itself must turn away whoever didn't sign."""
    upgrade = {"Connection": "Upgrade", "Upgrade": "websocket", "Sec-WebSocket-Version": "13",
               "Sec-WebSocket-Key": "AAAAAAAAAAAAAAAAAAAAAA=="}
    for what, path, headers in (("file read", "/" + "0" * 64, {}), ("WebSocket", "/", upgrade)):
        conn = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
        try:
            conn.request("GET", path, headers=headers)
            status = conn.getresponse().status
        except (OSError, http.client.HTTPException) as e:
            status = repr(e)
        finally:
            conn.close()
        check(status == 401, f"an unsigned {what} is refused ({status})")


def confined(app):
    """What the running container is, seen from inside it."""
    uid = app["security"]["user"]
    inside = lambda script: sh("podman", "exec", NAME, "sh", "-c", script, must=False)
    procs = inside("for p in /proc/[0-9]*; do [ -r $p/cmdline ] || continue; "
                   "c=$(tr '\\0' ' ' < $p/cmdline); u=$(awk '/^Uid/{print $2}' $p/status); echo \"$u $c\"; done").stdout
    vault = [l for l in procs.splitlines() if "/havend" in l or "haven-engine" in l]
    check(any("/app/bin/havend" in l for l in vault), "havend is running")
    check(vault and all(l.startswith(f"{uid} ") for l in vault), f"as uid {uid}: {vault}")
    check("nv-mesh" not in procs and inside("test -e /app/bin/nv-mesh || test -e /app/web").returncode == 1,
          "no nv-mesh and no web app, running or in the image")
    status = inside("cat /proc/1/status").stdout
    check(re.search(r"CapBnd:\s+0+\n", status) and re.search(r"CapEff:\s+0+\n", status), "no capabilities in the kernel's view")
    check(re.search(r"NoNewPrivs:\s+1\n", status), "no new privileges in the kernel's view")
    check("Read-only file system" in inside("touch /app/x").stderr, "the root is read-only")
    check(inside("touch /data/x && rm /data/x").returncode == 0, "/data is writable")


def refuses(app, image, data, what, *extra):
    r = subprocess.run(["podman", "run", "--rm", *run_args(app, image, data, extra)], capture_output=True, text=True, timeout=30)
    check(r.returncode == 64 and "nostr-vault:" in r.stderr, f"refuses to start {what}: {r.stderr.strip()[-120:]}")


def run_image(app, image):
    base = f"http://127.0.0.1:{app['ports'][0]['host']}"
    code = secrets.token_hex(32)
    # A host folder, as Archy mounts: podman would hand an empty named volume to the container's user by itself.
    data = tempfile.mkdtemp(prefix="nv-archy-check-")
    try:
        sh("podman", "secret", "create", SECRET, "-", stdin=code)
        refuses(app, image, data, "when it can't write /data")
        sh("podman", "unshare", "chown", app["container"]["data_uid"], data)  # Archy's data_uid step
        refuses(app, image, data, "as root", "--user=0")
        refuses(app, image, data, "outside Archy mode", "--env=NV_MODE=")

        sh("podman", "run", "-d", f"--name={NAME}", *run_args(app, image, data))
        unclaimed = wait_state(base, "setup")
        check(unclaimed, "starts unclaimed, and /health says setup")
        if not unclaimed:
            return
        confined(app)
        form = lambda c: urllib.parse.urlencode({"npub": OWNER, "code": c, "node": NODE}).encode()
        https_only(base, app["ports"][0]["host"], form, code)
        check(get(base + "/setup", form("0" * 64), "https")[0] == 403, "a wrong setup code is refused")
        status, body = get(base + "/setup", form(code), "https")
        check(status == 200, f"the setup code claims it ({status})")
        check(wait_state(base, "ready"), "the vault starts for its owner, and /health says ready")
        strangers_refused(app["ports"][0]["host"])
        confined(app)
        owner = lambda: sh("podman", "exec", NAME, "cat", "/data/box/owner", must=False).stdout.strip()
        check(owner() == OWNER, "the owner is saved in /data")

        # An update replaces the container and keeps /data.
        sh("podman", "rm", "-f", "-t", "10", NAME)
        sh("podman", "run", "-d", f"--name={NAME}", *run_args(app, image, data))
        check(wait_state(base, "ready") and owner() == OWNER, "a new container on the same /data keeps the owner")
    finally:
        if failed:
            print(sh("podman", "logs", "--tail", "60", NAME, must=False).stderr)
        sh("podman", "rm", "-f", "-t", "10", NAME, must=False)
        sh("podman", "secret", "rm", SECRET, must=False)
        sh("podman", "unshare", "rm", "-rf", data, must=False)  # its files belong to the container's uid


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--image")
    a = p.parse_args()
    app = yaml.safe_load((HERE / "manifest.yml").read_text())["app"]
    manifest_rules(app)
    if a.image:
        run_image(app, a.image)
    sys.exit(f"{len(failed)} failed" if failed else 0)


if __name__ == "__main__":
    main()
