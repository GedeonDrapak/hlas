"""Smoke-test Wayland shortcut edges on a private D-Bus without real devices.

Run with /usr/bin/python3 tests/linux_portal.py target/release/hlas.
Requires dbus-run-session, python3-dbus and python3-gi.
"""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

import dbus
import dbus.service
from dbus.mainloop.glib import DBusGMainLoop
from gi.repository import GLib

ROOT = "/org/freedesktop/portal/desktop"
SHORTCUTS = "org.freedesktop.portal.GlobalShortcuts"
REGISTRY = "org.freedesktop.host.portal.Registry"
KEY = "push-to-talk"


def handle(sender, category, token):
    client = sender[1:].replace(".", "_")
    return f"{ROOT}/{category}/{client}/{token}"


class Versioned(dbus.service.Object):
    @dbus.service.method("org.freedesktop.DBus.Properties", in_signature="s", out_signature="a{sv}")
    def GetAll(self, interface):
        return {"version": self.Get(interface, "version")}

    @dbus.service.method("org.freedesktop.DBus.Properties", in_signature="ss", out_signature="v")
    def Get(self, interface, name):
        return dbus.UInt32(2 if interface == SHORTCUTS else 1)


class Response(Versioned):
    @dbus.service.signal("org.freedesktop.portal.Request", signature="ua{sv}")
    def Response(self, status, result):
        pass


class Session(Versioned):
    @dbus.service.signal("org.freedesktop.portal.Session", signature="a{sv}")
    def Closed(self, details):
        pass


class Portal(Versioned):
    def __init__(self, bus):
        super().__init__(bus, ROOT)
        self.bus = bus
        self.handles = []
        self.registered = None
        self.bound = False

    @dbus.service.method(REGISTRY, in_signature="sa{sv}", out_signature="", sender_keyword="sender")
    def Register(self, app_id, options, sender=None):
        assert app_id == "dev.hlas.Hlas"
        self.registered = sender

    def reply(self, sender, options, data):
        path = handle(sender, "request", options["handle_token"])
        response = Response(self.bus, path)
        self.handles.append(response)
        GLib.timeout_add(25, response.Response, 0, data)
        return path

    @dbus.service.method(SHORTCUTS, in_signature="a{sv}", out_signature="o", sender_keyword="sender")
    def CreateSession(self, options, sender=None):
        assert self.registered == sender
        self.path = handle(sender, "session", options["session_handle_token"])
        self.session = Session(self.bus, self.path)
        return self.reply(sender, options, {"session_handle": dbus.String(self.path)})

    @dbus.service.method(SHORTCUTS, in_signature="oa{sv}", out_signature="o", sender_keyword="sender")
    def ListShortcuts(self, session, options, sender=None):
        assert session == self.path
        return self.reply(sender, options, {"shortcuts": dbus.Array([], signature="(sa{sv})")})

    @dbus.service.method(SHORTCUTS, in_signature="oa(sa{sv})sa{sv}", out_signature="o", sender_keyword="sender")
    def BindShortcuts(self, session, items, parent, options, sender=None):
        assert session == self.path and len(items) == 1 and items[0][0] == KEY
        assert "preferred_trigger" not in items[0][1]
        self.bound = True
        shortcuts = dbus.Array([(KEY, {"trigger_description": "F13"})], signature="(sa{sv})")
        return self.reply(sender, options, {"shortcuts": shortcuts})

    @dbus.service.signal(SHORTCUTS, signature="osta{sv}")
    def Activated(self, path, key, time, options):
        pass

    @dbus.service.signal(SHORTCUTS, signature="osta{sv}")
    def Deactivated(self, path, key, time, options):
        pass


def check(binary, base):
    DBusGMainLoop(set_as_default=True)
    bus = dbus.SessionBus()
    owner = dbus.service.BusName("org.freedesktop.portal.Desktop", bus, do_not_queue=True)
    portal = Portal(bus)
    loop = GLib.MainLoop()
    data = base / "Hlas"
    data.mkdir()
    (data / "config.json").write_text(json.dumps({
        "engine": "Groq", "has_onboarded": True, "history_enabled": False
    }))
    log = data / "debug.log"
    env = dict(os.environ, XDG_RUNTIME_DIR=str(base), XDG_DATA_HOME=str(base),
               XDG_CONFIG_HOME=str(base), HOME=str(base), XDG_SESSION_TYPE="wayland",
               HLAS_FAKE_AUDIO=str(Path(__file__).parent.resolve() / "fixtures/czech-48k.wav"))
    env.pop("DISPLAY", None)
    env.pop("WAYLAND_DISPLAY", None)
    proc = subprocess.Popen([binary], env=env)
    try:
        def events():
            if not portal.bound:
                return True
            GLib.timeout_add(150, portal.Activated, portal.path, "unrelated", 1, {})
            GLib.timeout_add(300, portal.Activated, portal.path, KEY, 2, {})
            GLib.timeout_add(500, portal.Activated, portal.path, KEY, 3, {})
            GLib.timeout_add(1250, portal.Deactivated, portal.path, KEY, 4, {})
            GLib.timeout_add(2800, portal.session.Closed, {})
            GLib.timeout_add(3700, loop.quit)
            return False

        GLib.timeout_add(80, events)
        GLib.timeout_add_seconds(16, loop.quit)
        loop.run()
        output = log.read_text()
        assert owner and portal.bound and "bound push-to-talk to F13" in output, output
        assert output.count("recording started") == 1, output
        assert output.count("transcription failed") == 1, output
        assert "session closed" in output and "use hlas --toggle" in output, output
        assert not (data / "history.json").exists()
        print("PASS: registration, hold, repeat, release, disconnect, private history")
    finally:
        proc.terminate()
        proc.wait(timeout=5)


if __name__ == "__main__":
    if len(sys.argv) == 2:
        with tempfile.TemporaryDirectory() as directory:
            subprocess.run(["dbus-run-session", "--", sys.executable, __file__,
                            str(Path(sys.argv[1]).resolve()), directory], check=True,
                           env=dict(os.environ, HOME=directory, XDG_DATA_HOME=directory,
                                    XDG_CONFIG_HOME=directory, XDG_RUNTIME_DIR=directory))
    else:
        check(sys.argv[1], Path(sys.argv[2]))
