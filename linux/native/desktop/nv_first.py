"""The first start: whose vault is this. The setup page (setup.html) offers three ways, and never sees a key:

    Make my key         nv_key_ui's screens make one, and setup goes on with its npub
    I have a key        the same screens bring one in
    Use a signer app    an npub pasted into the page, as before: the key stays where it is

A key made or brought in here is saved before setup goes on. If setup is then cancelled or the window closed, the next
start offers that key again. Where the window can't keep a key (nv_bridge.py, offered), the page asks for the npub only.
"""
import nv_bridge
import nv_keys


class FirstStart:
    """`app`: the window's App (bridge, page, js)."""

    def __init__(self, app):
        self.app = app
        self.asking = False  # a key screen is up: a second press opens no second one

    def state(self):
        """What the setup page needs to know: whether keys can be kept here, and the npubs of those that are."""
        bridge = self.app.bridge
        if not bridge.offered:
            return {"canKeep": False, "keys": []}
        bridge.start()
        return {"canKeep": True, "keys": [nv_keys.npub(p) for p in bridge.screens.keys.accounts()]}

    def message(self, what):
        """The page's "makeKey" and "bringKey". The page hears back which npub, or null when it was cancelled."""
        bridge = self.app.bridge
        if what not in ("makeKey", "bringKey") or self.asking or not bridge.offered:
            return
        bridge.start()
        self.asking = True

        def done(saved):
            self.asking = False
            if self.app.page == "setup":
                self.app.js("nvSetupKey", nv_keys.npub(saved.pubkey) if saved else None)

        # A request of our own: no page load ends it, only the person or the window's end.
        screens, own = bridge.screens, nv_bridge.Ask("", True, lambda _answer: None)
        screens.under(own, screens.make if what == "makeKey" else screens.bring)(done)
