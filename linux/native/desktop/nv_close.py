"""Closing the window (its close button, Ctrl+W) or quitting (Ctrl+Q, the tray) asks before it loses a filled-in form.

The page knows what would be lost: it answers the browser's "beforeunload" (web-vault/src/net/leave-guard.js and
unsent.js), as it does when a browser tab closes. So the window asks WebKit to close the page (try_close) and goes only
once the page lets it, or the person says so here. A page that doesn't answer never keeps the window open.
"""
from gi.repository import GLib  # GTK and WebKit only where used: the window imports this before it picks how to draw

NO_ANSWER_S = 3  # WebKit gives up on a hung page sooner by itself; this is for one that never says anything


class Closer:
    def __init__(self, app, log):
        self.app, self.log = app, log
        self.go = None  # what to do once the page lets the window go; None: nobody asked
        self.box = None  # the question, while it shows
        self.timer = 0

    def watch(self, view):
        view.connect("close", lambda v: v is self.app.view and self.leave())
        view.connect("script-dialog", self.on_dialog)

    def ask(self, go):
        """go() now when there is nothing to lose, else once the person agrees."""
        app = self.app
        if app.window is None or app.view is None or app.page != "vault":
            self.done()
            go()  # the setup, waiting and crash pages
            return
        asked, self.go = self.go is not None, go  # asked twice: the later one counts (Quit after Close)
        if self.box is not None:
            self.box.present()
        elif not asked:
            self.wait()
            app.view.try_close()

    def wait(self):
        self.stop_timer()
        self.timer = GLib.timeout_add_seconds(NO_ANSWER_S, self.no_answer)

    def stop_timer(self):
        if self.timer:
            GLib.source_remove(self.timer)
            self.timer = 0

    def no_answer(self):
        self.timer = 0
        self.log("the page didn't answer whether it can close: closing it")
        self.leave()
        return False

    def done(self):
        self.stop_timer()
        self.go = None
        if self.box is not None:
            box, self.box = self.box, None
            box.destroy()

    def leave(self):
        go = self.go
        self.done()
        if go is not None:  # else a page's own window.close(): it has no say
            GLib.idle_add(lambda: go() and False)  # not from inside the view's own signal: go() destroys it

    def on_dialog(self, view, dialog):
        from gi.repository import Gtk, WebKit2
        if self.go is None or view is not self.app.view \
                or dialog.get_dialog_type() != WebKit2.ScriptDialogType.BEFORE_UNLOAD_CONFIRM:
            return False  # WebKit's own: Ctrl+R, and the page's alerts and questions
        self.stop_timer()
        dialog = dialog.ref()  # answered later: the window stays awake meanwhile
        self.app.window.present()  # Quit from the tray, with the window behind others
        box = self.box = Gtk.MessageDialog(transient_for=self.app.window, modal=True, destroy_with_parent=True,
                                           message_type=Gtk.MessageType.QUESTION, text="Discard your changes?",
                                           secondary_text="What you filled in here hasn't been saved or sent. "
                                                          "It's lost if you close now.")
        box.add_button("Discard and Close", Gtk.ResponseType.YES)
        box.add_button("Keep Editing", Gtk.ResponseType.CANCEL)
        box.set_default_response(Gtk.ResponseType.CANCEL)

        def answered(_box, response):
            yes = response == Gtk.ResponseType.YES
            dialog.confirm_set_confirmed(yes)
            if yes:
                self.box = None
                self.wait()  # for the page's "close"
            else:
                self.go = None
            dialog.close()
            if yes:
                box.destroy()
            else:
                self.done()
        box.connect("response", answered)
        box.show_all()
        return True
