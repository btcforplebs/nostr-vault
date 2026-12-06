"""Nostr Vault for Linux: a page that spins before it draws because the computer has very many fonts.

WebKitGTK (2.46 and later) draws text with Skia. Skia's fontconfig font manager lists every font family name when a
web process first looks up a font (SkFontMgr_fontconfig's constructor, GetFamilyNames): for each font and each of its
family names, a linear strcmp over every name seen so far. That is quadratic in the number of distinct family names,
and it runs on the main thread during a page's first layout, about:blank included, before any of the web app's code.
With a few hundred thousand names (big font collections, each font named in many languages) the page never answers:
the web process at 100% CPU in FcPatternGetString / strcmp (Guy's Radeon 780M Zorin box, WebKitGTK 2.52.6, gdb,
2026-12-06). Our CSS can't avoid it: every page needs a font. Measured in a container (test/font-stage.sh's numbers,
WebKitGTK 2.54.3): 24,000 names 0.6 s, 120,000 names 10.6 s, 240,000 names 41.6 s.

So the window has a font step (nv_paint.Checker.failed): a page that never answers starts over with its own small
fontconfig, FONTCONFIG_FILE pointing at a fonts.conf this file writes:
  - Fonts: a few well-known files found under the system's font folders (DejaVu, Noto, Liberation, Cantarell, Ubuntu
    for text; Noto Color Emoji; Noto CJK or another fallback for Chinese, Japanese and Korean), linked into one
    folder. Only those: no /etc/fonts/conf.d (its 50-user.conf brings the user's own font folders back), no other
    folder. Generic names the web app asks for (sans-serif, system-ui, -apple-system, monospace, emoji...) map to them.
  - Its own cache folder, next to the conf, in ~/.cache/nostr-vault-desktop/fontconfig (nv_heal keeps it when it moves
    the cache aside). The web process reaches it through the WebContext's sandbox paths (expose(), the bubblewrap
    sandbox only binds ~/.cache/fontconfig and the system font folders; a Flatpak's web process sees nothing of the
    app's folders unless exposed).
  - Never when someone set FONTCONFIG_FILE themselves (their setting stays), and only once per start-over chain.
  - When the window draws with it, renderer.json's "fonts" keeps it on for that WebKitGTK version (an update tries the
    system's fonts again, as the JIT-off step). The browser page's "Try the window again" forgets it.
The window's own GTK parts (the title bar, its pages) use the same small set while it is on.

A fontconfig cache that is bad (Logen's box, 2026-12-06: corrupted cache files in ~/.cache/fontconfig hung WebKit's
page; deleting them, it drew) must never hang the window either. So from the first try on (use_own_cache, from
nv_paint.choose()), the window's fontconfig reads and writes only its own cache folder, own/cache next to the small
set's: FONTCONFIG_FILE points at own/fonts.conf, which lists the computer's own font folders (and the user's, and a
Flatpak's host fonts) and its rule files, and no <cachedir> but ours. The first start builds that cache once (the
web process and the window each scan the fonts: a few seconds on a big collection). The user's cache and the system's
are never read, written or deleted. A rule file that names a cache folder or includes other files (50-user.conf and
51-local.conf include the user's and the local config) is left out, and the user's own config files are taken in
directly when they don't name a cache folder or include anything (FOREIGN): so no other cache folder gets in.
"""
import glob
import os

FONTS = "NV_DESKTOP_FONTS"  # "1": this process's pages use the window's own small font set (apply)
OWN = "NV_DESKTOP_FONT_CACHE"  # "1": this process's fontconfig uses only the window's own cache (use_own_cache)
# The computer's font folders, as the system's fonts.conf lists them (the XDG ones by prefix), and a Flatpak's host
# fonts. A folder that doesn't exist is left out.
SYSTEM_DIRS = ("/usr/share/fonts", "/usr/local/share/fonts", "/usr/X11R6/lib/X11/fonts", "/run/host/fonts",
               "/run/host/user-fonts", "/run/host/local-fonts")
RULE_DIRS = ("/etc/fonts/conf.d",)  # the system's rule files (aliases, hinting, which fonts to prefer)
FOREIGN = ("<cachedir", "<include")  # a config file with either is not taken in (see the top of this file)
FILE = "FONTCONFIG_FILE"
STATE = "fonts"  # renderer.json: the WebKitGTK version that drew with the small font set
ROOTS = ("/usr/share/fonts", "/usr/local/share/fonts", "/run/host/fonts")  # (/run/host/fonts: the host's, in a Flatpak)
MAX_WALK = 200000  # files looked at under ROOTS at most (a font folder can be huge: that's the trouble)
# Wanted files by name, in order of preference: the first found of each group gives its family to the aliases below.
WANT = {
    "sans": ("DejaVuSans.ttf", "DejaVuSans-Bold.ttf", "DejaVuSans-Oblique.ttf", "DejaVuSans-BoldOblique.ttf",
             "NotoSans-Regular.ttf", "NotoSans-Bold.ttf", "NotoSans-Italic.ttf", "NotoSans-BoldItalic.ttf",
             "NotoSans[wdth,wght].ttf", "NotoSans-Italic[wdth,wght].ttf",
             "LiberationSans-Regular.ttf", "LiberationSans-Bold.ttf", "LiberationSans-Italic.ttf",
             "Cantarell-VF.otf", "Cantarell-Regular.otf", "Cantarell-Bold.otf",
             "Ubuntu-R.ttf", "Ubuntu-B.ttf", "Ubuntu[wdth,wght].ttf"),
    "serif": ("DejaVuSerif.ttf", "DejaVuSerif-Bold.ttf", "NotoSerif-Regular.ttf", "NotoSerif-Bold.ttf",
              "NotoSerif[wdth,wght].ttf", "LiberationSerif-Regular.ttf", "LiberationSerif-Bold.ttf"),
    "mono": ("DejaVuSansMono.ttf", "DejaVuSansMono-Bold.ttf", "NotoSansMono-Regular.ttf", "NotoSansMono[wdth,wght].ttf",
             "LiberationMono-Regular.ttf", "LiberationMono-Bold.ttf", "UbuntuMono-R.ttf"),
    "emoji": ("NotoColorEmoji.ttf", "Noto-COLRv1.ttf", "TwemojiMozilla.ttf"),
    "cjk": ("NotoSansCJK-Regular.ttc", "NotoSansCJK-Bold.ttc", "NotoSansCJKsc-Regular.otf",
            "NotoSansCJK-VF.otf.ttc", "DroidSansFallbackFull.ttf", "DroidSansFallback.ttf", "wqy-microhei.ttc"),
}
SANS = ("DejaVu Sans", "Noto Sans", "Liberation Sans", "Cantarell", "Ubuntu")
SERIF = ("DejaVu Serif", "Noto Serif", "Liberation Serif")
MONO = ("DejaVu Sans Mono", "Noto Sans Mono", "Liberation Mono", "Ubuntu Mono")
EMOJI = ("Noto Color Emoji", "Twemoji Mozilla")
CJK = ("Noto Sans CJK SC", "Noto Sans CJK JP", "Droid Sans Fallback", "WenQuanYi Micro Hei")
# What the web app's CSS asks for (web-vault/src/styles/tokens.css --font, ui-monospace...), and the usual generics.
ALIASES = {
    "sans-serif": SANS, "system-ui": SANS, "-apple-system": SANS, "BlinkMacSystemFont": SANS, "Segoe UI": SANS,
    "Roboto": SANS, "Helvetica": SANS, "Arial": SANS, "ui-sans-serif": SANS,
    "serif": SERIF, "ui-serif": SERIF, "Times New Roman": SERIF,
    "monospace": MONO, "ui-monospace": MONO, "SFMono-Regular": MONO, "Menlo": MONO, "Courier New": MONO,
    "emoji": EMOJI, "Apple Color Emoji": EMOJI, "Segoe UI Emoji": EMOJI,
}


def home():
    """The small font set's folder: fonts.conf, fonts/ (links) and cache/."""
    base = os.environ.get("XDG_CACHE_HOME") or os.path.join(os.path.expanduser("~"), ".cache")
    return os.path.join(base, "nostr-vault-desktop", "fontconfig")


def conf_path():
    return os.path.join(home(), "fonts.conf")


def own_dir():
    return os.path.join(home(), "own")


def own_conf_path():
    return os.path.join(own_dir(), "fonts.conf")


def on():
    return os.environ.get(FONTS) == "1"


def own_on():
    return os.environ.get(OWN) == "1"


def user_set():
    """Someone set FONTCONFIG_FILE themselves (not this window): it stays theirs."""
    return bool(os.environ.get(FILE)) and not on() and not own_on()


def may():
    """The font step may run in this chain: not yet ("1" on; "none": no known font; "tried": it didn't help), and
    FONTCONFIG_FILE is nobody's."""
    return not os.environ.get(FONTS) and not user_set()


def find(roots=ROOTS, want=WANT):
    """{group: [paths]} of the wanted files under roots, at most one per file name (the first found)."""
    names = {n: g for g, ns in want.items() for n in ns}
    found, seen, n = {}, set(), 0
    for root in roots:
        for d, dirs, files in os.walk(root):
            dirs.sort()
            for f in sorted(files):
                n += 1
                if f in names and f not in seen:
                    p = os.path.join(d, f)
                    if os.access(p, os.R_OK):
                        seen.add(f)
                        found.setdefault(names[f], []).append(p)
            if n >= MAX_WALK or len(seen) == len(names):
                return found
    return found


def _x(s):
    return s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;").replace('"', "&quot;")


def conf_text(fonts_dir, cache_dir):
    """The fonts.conf: one font folder, one cache folder, the aliases, and nothing included."""
    out = ['<?xml version="1.0"?>', '<!DOCTYPE fontconfig SYSTEM "urn:fontconfig:fonts.dtd">',
           "<!-- Nostr Vault's own small font set (nv_fonts.py): written by the app, safe to delete. -->",
           "<fontconfig>", f"  <dir>{_x(fonts_dir)}</dir>", f"  <cachedir>{_x(cache_dir)}</cachedir>"]
    for name, prefer in ALIASES.items():
        # Text families first, then emoji and CJK for the characters they lack (Skia asks fontconfig per character).
        fams = "".join(f"<family>{_x(f)}</family>" for f in (prefer if prefer is EMOJI else prefer + EMOJI + CJK))
        out.append(f"  <alias binding=\"same\"><family>{_x(name)}</family><prefer>{fams}</prefer></alias>")
    # A family that isn't here (any other name a page asks for) falls back to sans-serif, as 49-sansserif.conf does.
    out += ['  <match target="pattern"><test qual="all" name="family" compare="not_eq"><string>sans-serif</string>'
            '</test><test qual="all" name="family" compare="not_eq"><string>serif</string></test>'
            '<test qual="all" name="family" compare="not_eq"><string>monospace</string></test>'
            '<edit name="family" mode="append_last"><string>sans-serif</string></edit></match>',
            '  <match target="font"><edit name="antialias" mode="assign"><bool>true</bool></edit>'
            '<edit name="hinting" mode="assign"><bool>true</bool></edit>'
            '<edit name="hintstyle" mode="assign"><const>hintslight</const></edit>'
            '<edit name="rgba" mode="assign"><const>none</const></edit></match>',
            "</fontconfig>", ""]
    return "\n".join(out)


def _clean(path):
    """A config file fit to take in: readable, and naming no cache folder and including nothing (FOREIGN)."""
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            text = f.read(1 << 20)
    except OSError:
        return False
    return not any(w in text for w in FOREIGN)


def own_conf_text(cache_dir, rule_dirs=RULE_DIRS, system_dirs=SYSTEM_DIRS):
    """own/fonts.conf: the computer's font folders and rules, the user's config, and only our cache folder."""
    home_dir = os.path.expanduser("~")
    cfg = os.environ.get("XDG_CONFIG_HOME") or os.path.join(home_dir, ".config")
    out = ['<?xml version="1.0"?>', '<!DOCTYPE fontconfig SYSTEM "urn:fontconfig:fonts.dtd">',
           "<!-- Nostr Vault's fontconfig with its own cache (nv_fonts.py): written by the app, safe to delete. -->",
           "<fontconfig>"]
    out += [f"  <dir>{_x(d)}</dir>" for d in system_dirs if os.path.isdir(d)]
    out += ['  <dir prefix="xdg">fonts</dir>', f"  <dir>{_x(os.path.join(home_dir, '.fonts'))}</dir>"]
    rules = [p for d in rule_dirs for p in sorted(glob.glob(os.path.join(d, "*.conf")))]
    mine = [os.path.join(cfg, "fontconfig", "fonts.conf")] + sorted(glob.glob(os.path.join(cfg, "fontconfig", "conf.d", "*.conf")))
    mine += ["/etc/fonts/local.conf"]
    left = []
    for p in rules + mine:
        if os.path.isfile(p):
            if _clean(p):
                out.append(f'  <include ignore_missing="yes">{_x(p)}</include>')
            else:
                left.append(p)
    out += [f"  <cachedir>{_x(cache_dir)}</cachedir>", "</fontconfig>", ""]
    return "\n".join(out), left


def use_own_cache():
    """Before WebKit loads, every start: this process's fontconfig (and its web processes') reads and writes only
    the window's own cache folder (own/) -> a line for the log, or None (FONTCONFIG_FILE set by hand, or the small
    set already on: it has its own cache too)."""
    if on() or user_set():
        return None
    cache = os.path.join(own_dir(), "cache")
    try:
        os.makedirs(cache, exist_ok=True)
        text, left = own_conf_text(cache)
        tmp = own_conf_path() + ".tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            f.write(text)
        os.replace(tmp, own_conf_path())
    except OSError as e:
        return "fonts: couldn't write the window's own fontconfig (" + repr(e) + "): the shared font cache is used"
    os.environ[OWN] = "1"
    os.environ[FILE] = own_conf_path()
    return ("fonts: the window's own font cache (" + cache + "), not the shared ones"
            + (f"; config files left out (they name a cache folder or include others): {', '.join(left)}" if left else ""))


def build(roots=ROOTS):
    """Writes the small font set (links to the found files, the conf) -> the number of fonts in it (0: none found,
    nothing written). An existing set is written again: the files may have moved since."""
    found = find(roots)
    files = [p for g in WANT for p in found.get(g, [])]
    if not files:
        return 0
    h = home()
    fonts, cache = os.path.join(h, "fonts"), os.path.join(h, "cache")
    os.makedirs(fonts, exist_ok=True)
    os.makedirs(cache, exist_ok=True)
    for old in os.listdir(fonts):
        try:
            os.unlink(os.path.join(fonts, old))
        except OSError:
            pass
    for i, p in enumerate(files):
        os.symlink(p, os.path.join(fonts, f"{i:02d}-{os.path.basename(p)}"))
    tmp = conf_path() + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        f.write(conf_text(fonts, cache))
    os.replace(tmp, conf_path())
    return len(files)


def apply(roots=ROOTS):
    """Before WebKit loads: the small font set for this process and its web processes -> a line for the log, or
    None when it can't (no known font found, or FONTCONFIG_FILE set by hand)."""
    if user_set():
        return None
    try:
        n = build(roots)
    except OSError:
        return None
    if not n:
        return None
    os.environ[FONTS] = "1"
    os.environ[FILE] = conf_path()
    return f"using the window's own small font set ({n} font files, {conf_path()})"


def drop():
    """The small set off: back to the window's own cache of the computer's fonts (or, without it, fontconfig's own)."""
    if os.environ.pop(FONTS, None) == "1":
        if own_on() and os.path.isfile(own_conf_path()):
            os.environ[FILE] = own_conf_path()
        else:
            os.environ.pop(FILE, None)
            os.environ.pop(OWN, None)


def expose(ctx):
    """The WebContext (before its first web process): lets the sandboxed web process read the conf and the links,
    and write the cache. No-op when neither the small set nor the own cache is on."""
    if not (on() or own_on()) or not hasattr(ctx, "add_path_to_sandbox"):
        return False
    ctx.add_path_to_sandbox(home(), False)
    return True


def own_vars():
    """The variables a process this window starts must not inherit (nv_heal.child_env): FONTCONFIG_FILE only when it
    is this window's."""
    return (FONTS, OWN, FILE) if on() or own_on() else (FONTS, OWN)
