"""The window's ties to the desktop around it: alerts, saved files, links from other apps, and the unread count.

  - alerts: WebKitGTK keeps a page's notification permission only as long as its WebContext, and each window makes a
    new one, so alerts turned themselves off whenever the window was opened again. allow_alerts() hands it back.
  - saved files: WebKitGTK writes a page's download without a word, over a file of the same name; in a Flatpak it
    wrote to a home folder that only exists inside the sandbox, so an exported backup was lost. Downloads picks a free
    name in the Downloads folder (a Flatpak asks where, through the desktop's own save dialog) and says how it went.
  - links: nostr: and nostrvault: links other apps open. The link is only handed to the web app as an address to show
    (web-vault/src/box/open-link.js turns it into a page): nothing here or there signs, posts, follows or joins.
  - the unread count the web app keeps in its page's title: in the window's title and beside the tray icon.
"""
import os
import re
import shutil
import tempfile
import time
import urllib.parse

from gi.repository import GLib  # GTK and WebKit only where used: the window imports this before it picks how to draw

TITLE = "Nostr Vault"
ROUTES = {  # the Mac app's tabs, as the web app's routes
    "feed": "#/feed",
    "messages": "#/messages",
    "profile": "#/profile",
    "wot": "#/wot",
    "vault": "#/vault",
    "devices": "#/devices",
    "settings": "#/settings",
    "compose": "#/compose",
}
LINK_ROUTE = "#/open?link="
LINK_MAX = 2048
NAME_MAX = 180  # bytes: a file name may have 255, and " (12)" and the copy's own suffix must fit


def route_hash(route, default=""):
    """The web app's address for a route name, or for a link (link_route)."""
    return route if (route or "").startswith(LINK_ROUTE) else ROUTES.get(route or "", default)


# ---- links from other apps

def link_route(args):
    """The first nostr: or nostrvault: link in a launch's arguments, as a route, or None. A link with a secret key in
    it is dropped here, so it never reaches the page's address."""
    for a in args:
        low = a.lower()
        if low.startswith(("nostr:", "nostrvault:")):
            if len(a) > LINK_MAX or not a.isascii() or not a.isprintable() or "nsec1" in low or "ncryptsec1" in low:
                return None
            return LINK_ROUTE + urllib.parse.quote(a, safe="")
    return None


# ---- alerts

def allow_alerts(ctx, origin):
    """The vault's own pages may show notifications from the start. The window allows them whenever the page asks
    (App.on_permission); the page's switch, kept in its own storage, says whether it shows any. `origin`: a function,
    asked when WebKit starts a web process, since setup can still change the port."""
    from gi.repository import WebKit2
    ctx.connect("initialize-notification-permissions", lambda c: c.initialize_notification_permissions(
        [WebKit2.SecurityOrigin.new_for_uri(origin())], []))


# ---- the unread count

def unread_of(title):
    """"(3) Nostr Vault" -> "3"; "" for any other title (web-vault's notify-watch.js titleWith)."""
    m = re.match(r"^\((\d{1,4}\+?)\) ", title or "")
    return m.group(1) if m else ""


def show_unread(app, title):
    n = unread_of(title)
    if app.window is not None:
        app.window.set_title(f"({n}) {TITLE}" if n else TITLE)
    if app.indicator is not None:
        app.indicator.set_label(n, "99+")
        app.indicator.set_title(f"{TITLE} ({n} new)" if n else TITLE)


# ---- the tray's status line

def status_line(env, state, mesh, flatpak, now=None):
    """The tray's status line. `state`: a function (systemctl, or the Flatpak's supervisor). `mesh`: nv-mesh's status."""
    if not env.get("NV_OWNER"):
        return "Not set up yet"
    s = state()
    if s != "active":
        return {"activating": "Vault starting…", "failed": "Vault stopped (failed)",
                "missing": "Vault not installed"}.get(s, "Vault stopped")
    if flatpak and not mesh:
        return "Vault running"  # the Flatpak has no mesh yet
    n, updated = mesh.get("devices"), mesh.get("updated")
    # nv-mesh writes its status every 5 s; an older one is from a mesh that stopped (as havend reads it).
    if not isinstance(updated, (int, float)) or abs((time.time() if now is None else now) - updated) > 30:
        return "Vault running · mesh not running"
    if mesh.get("error"):
        return "Vault running · mesh: " + str(mesh["error"])[:60]
    if isinstance(n, int):
        return f"Vault running · {n} device{'s' if n != 1 else ''} on the mesh"
    return "Vault running"


# ---- saved files

def safe_name(suggested):
    """The page's file name as one plain name: no folders, no control characters, not hidden, not too long."""
    name = "".join(c for c in (suggested or "").replace("\\", "/").rsplit("/", 1)[-1] if c.isprintable()).strip().lstrip(".")
    stem, ext = os.path.splitext(name)
    ext = ext if len(ext.encode()) <= 16 else ""
    stem = (stem if ext else name).encode()[:NAME_MAX - len(ext.encode())].decode("utf-8", "ignore")
    return stem + ext if stem else "download" + ext


def free_path(folder, name):
    """folder/name, or folder/"name (1).ext" and so on when that is taken."""
    stem, ext = os.path.splitext(name)
    path, n = os.path.join(folder, name), 0
    while os.path.lexists(path):
        n += 1
        path = os.path.join(folder, f"{stem} ({n}){ext}")
    return path


def downloads_folder():
    d = GLib.get_user_special_dir(GLib.UserDirectory.DIRECTORY_DOWNLOAD)
    if d and os.path.isdir(d):
        return d
    home = GLib.get_home_dir()
    d = os.path.join(home, "Downloads")
    return d if os.path.isdir(d) else home


def leaves_sandbox(path, info="/.flatpak-info", runtime=None):
    """Can a file the save dialog named in a Flatpak be seen outside it? Yes in the document portal's folder, or when
    the Flatpak was given folders. With no portal running, GTK draws its own dialog over the sandbox's private home."""
    doc = os.path.join(runtime or GLib.get_user_runtime_dir(), "doc") + os.sep
    if path.startswith((doc, "/run/flatpak/doc/")):
        return True
    kf = GLib.KeyFile()
    try:
        kf.load_from_file(info, GLib.KeyFileFlags.NONE)
        return bool([f for f in kf.get_string_list("Context", "filesystems") if f and not f.startswith("!")])
    except GLib.Error:
        return False


class Downloads:
    """Every file a page saves. `app`: the window's App (notify, in_thread, window)."""

    def __init__(self, app, log, flatpak):
        self.app, self.log, self.flatpak = app, log, flatpak
        self.live = {}  # download -> where it is being written (kept: WebKit drops one nobody holds)
        self.dialogs = set()
        self.tmp = os.path.join(GLib.get_user_cache_dir(), "nostr-vault-desktop", "saving")
        self.cleaned = not flatpak

    def watch(self, ctx):
        if not self.cleaned:  # left by a run that ended with a save dialog open (only the first window's process is here)
            self.cleaned = True
            shutil.rmtree(self.tmp, ignore_errors=True)
        ctx.connect("download-started", self.started)

    def started(self, _ctx, d):
        self.live[d] = None
        d.connect("decide-destination", self.decide)
        d.connect("failed", self.failed)
        d.connect("finished", self.finished)

    def decide(self, d, suggested):
        name = safe_name(suggested)
        try:
            if self.flatpak:  # into the app's own cache first, then wherever the save dialog says
                os.makedirs(self.tmp, exist_ok=True)
                path = os.path.join(tempfile.mkdtemp(dir=self.tmp), name)
            else:
                path = free_path(downloads_folder(), name)
            self.live[d] = path
            d.set_destination(GLib.filename_to_uri(path, None))
        except (OSError, GLib.Error) as e:
            self.log("couldn't save a file: " + repr(e))
            d.cancel()
        return True

    def failed(self, d, err):
        path = self.live.pop(d, None)
        self.log(f"a download failed: {err}")
        self.tell_failed(path)
        self.forget(path)

    def finished(self, d):  # comes after failed too, which has already taken it out
        path = self.live.pop(d, None)
        if path is None:
            return
        if self.flatpak:
            self.ask_where(path)
        else:
            self.app.notify(f"Saved {os.path.basename(path)}", f"It's in {os.path.basename(os.path.dirname(path))}.")

    def ask_where(self, path):
        from gi.repository import Gtk
        dlg = Gtk.FileChooserNative.new("Save file", self.app.window, Gtk.FileChooserAction.SAVE, "Save", "Cancel")
        dlg.set_do_overwrite_confirmation(True)
        dlg.set_current_name(os.path.basename(path))
        dlg.connect("response", self.answered, path)
        self.dialogs.add(dlg)
        dlg.show()

    def answered(self, dlg, response, path):
        from gi.repository import Gtk
        to = dlg.get_filename() if response == Gtk.ResponseType.ACCEPT else None
        self.dialogs.discard(dlg)
        dlg.destroy()
        if response != Gtk.ResponseType.ACCEPT:
            self.app.notify(f"{os.path.basename(path)} wasn't saved", "Export it again to save it.")
            self.forget(path)
            return

        def work():
            if not to or not leaves_sandbox(to):
                self.log("the save dialog's folder isn't outside the sandbox: is a desktop portal running?")
                return False
            shutil.copyfile(path, to)
            return True

        def done(ok):
            if ok:
                self.app.notify(f"Saved {os.path.basename(to)}", "It's in the folder you picked.")
            else:
                self.tell_failed(path)
            self.forget(path)

        self.app.in_thread(work, done, False)

    def tell_failed(self, path):
        self.app.notify(f"Couldn't save {os.path.basename(path) if path else 'the file'}",
                        "Open Nostr Vault in your browser to save it there." if self.flatpak else "Check that your disk has room, then try again.")

    def forget(self, path):
        if self.flatpak and path:
            shutil.rmtree(os.path.dirname(path), ignore_errors=True)
