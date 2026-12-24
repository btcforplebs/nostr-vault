"""A stand-in for the desktop's notifications, for alerts-probe.py: org.freedesktop.Notifications (what the .deb's
alerts use here) and the notification portal (a Flatpak's). Prints one JSON line per call, and clicks the second alert.
  python3 -I alerts-daemon.py        (on the test's own session bus, until killed)"""
import json

from gi.repository import Gio, GLib

XML = """<node>
<interface name="org.freedesktop.Notifications">
 <method name="Notify"><arg type="s" direction="in"/><arg type="u" direction="in"/><arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="as" direction="in"/><arg type="a{sv}" direction="in"/><arg type="i" direction="in"/><arg type="u" direction="out"/></method>
 <method name="CloseNotification"><arg type="u" direction="in"/></method>
 <method name="GetCapabilities"><arg type="as" direction="out"/></method>
 <method name="GetServerInformation"><arg type="s" direction="out"/><arg type="s" direction="out"/><arg type="s" direction="out"/><arg type="s" direction="out"/></method>
 <signal name="ActionInvoked"><arg type="u"/><arg type="s"/></signal>
</interface>
<interface name="org.freedesktop.portal.Notification">
 <method name="AddNotification"><arg type="s" direction="in"/><arg type="a{sv}" direction="in"/></method>
 <method name="RemoveNotification"><arg type="s" direction="in"/></method>
 <signal name="ActionInvoked"><arg type="s"/><arg type="s"/><arg type="av"/></signal>
</interface>
<interface name="org.freedesktop.portal.ProxyResolver">
 <method name="Lookup"><arg type="s" direction="in"/><arg type="as" direction="out"/></method>
</interface>
<interface name="org.freedesktop.portal.NetworkMonitor">
 <method name="GetStatus"><arg type="a{sv}" direction="out"/></method>
 <method name="GetAvailable"><arg type="b" direction="out"/></method>
 <method name="GetMetered"><arg type="b" direction="out"/></method>
 <method name="GetConnectivity"><arg type="u" direction="out"/></method>
 <method name="CanReach"><arg type="s" direction="in"/><arg type="u" direction="in"/><arg type="b" direction="out"/></method>
</interface>
</node>"""
fd, portal, proxy, network = Gio.DBusNodeInfo.new_for_xml(XML).interfaces
alerts = 0


def say(**what):
    print(json.dumps(what), flush=True)


def later(bus, path, iface, args):
    GLib.timeout_add(1500, lambda: (bus.emit_signal(None, path, iface, "ActionInvoked", args), False)[1])


def called(bus, _sender, path, iface, method, params, inv):
    global alerts
    a = params.unpack()
    if method == "Notify":
        alerts += 1
        say(alert=a[3], text=a[4], replaces=a[1] != 0)
        inv.return_value(GLib.Variant("(u)", (7,)))
        if alerts == 2:
            later(bus, path, iface, GLib.Variant("(us)", (7, "default")))
    elif method == "AddNotification":
        alerts += 1
        say(alert=a[1]["title"], text=a[1]["body"], replaces=alerts > 1)  # the portal replaces by ID
        inv.return_value(None)
        if alerts == 2:
            later(bus, path, iface, GLib.Variant("(ssav)", (a[0], a[1]["default-action"], [])))
    elif method in ("CloseNotification", "RemoveNotification"):
        say(withdrawn=True)
        inv.return_value(None)
    elif method == "Lookup":  # with a portal on the bus, a Flatpak's WebKit asks it before it loads anything
        inv.return_value(GLib.Variant("(as)", (["direct://"],)))
    elif method == "GetStatus":
        inv.return_value(GLib.Variant("(a{sv})", ({"available": GLib.Variant("b", True), "metered": GLib.Variant("b", False), "connectivity": GLib.Variant("u", 4)},)))
    elif method in ("GetAvailable", "CanReach", "GetMetered"):
        inv.return_value(GLib.Variant("(b)", (method != "GetMetered",)))
    elif method == "GetConnectivity":
        inv.return_value(GLib.Variant("(u)", (4,)))
    elif method == "GetCapabilities":
        inv.return_value(GLib.Variant("(as)", (["actions", "body"],)))
    else:
        inv.return_value(GLib.Variant("(ssss)", ("nv-test", "nv", "1", "1.2")))


bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
bus.register_object("/org/freedesktop/Notifications", fd, called, None, None)
for iface in (portal, proxy, network):
    bus.register_object("/org/freedesktop/portal/desktop", iface, called, None, None)
for name in ("org.freedesktop.Notifications", "org.freedesktop.portal.Desktop"):
    Gio.bus_own_name_on_connection(bus, name, Gio.BusNameOwnerFlags.REPLACE, None, None)
GLib.MainLoop().run()
