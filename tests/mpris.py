"""Run only under dbus-run-session, with a freshly built demo."""
import os
import subprocess as sp
import time
import xml.etree.ElementTree as ET

import dbus
from dbus.mainloop.glib import DBusGMainLoop
from gi.repository import GLib

DBusGMainLoop(set_as_default=True)

root = "org.mpris.MediaPlayer2"
player = root + ".Player"
path = "/org/mpris/MediaPlayer2"
name = root + ".blood_demo"
bus = dbus.SessionBus()
processes = []


def launch(suffix="blood_demo"):
    child = sp.Popen(["build/demo"], env=dict(os.environ, MEDIA_ID=suffix))
    processes.append(child)
    return child


def wait_for(service):
    sp.run(["gdbus", "wait", "--session", "--timeout", "5", service], check=True)
    return bus.get_object(service, path)


def rejected(call, errors=("NotSupported", "InvalidArgs")):
    try:
        call()
    except dbus.DBusException as error:
        assert error.get_dbus_name().split(".")[-1] in errors
        return
    raise AssertionError("invalid request succeeded")


try:
    first = launch()
    obj = wait_for(name)
    assert launch().wait(timeout=6) != 0
    second = launch("second")
    other = wait_for(root + ".second")
    p = dbus.Interface(obj, player)
    props = dbus.Interface(obj, dbus.PROPERTIES_IFACE)
    get = lambda key: props.Get(player, key)
    xml = ET.fromstring(obj.Introspect(dbus_interface=dbus.INTROSPECTABLE_IFACE))
    assert xml.find(f"interface[@name='{player}']/signal[@name='Seeked']/arg").get("type") == "x"
    assert props.GetAll(root)["Identity"] == "Blood Demo"
    assert get("PlaybackStatus") == "Stopped"
    changes, jumps = [], []
    obj.connect_to_signal("PropertiesChanged", lambda iface, values, invalid:
                          changes.append(dict(values)), dbus_interface=dbus.PROPERTIES_IFACE)
    obj.connect_to_signal("Seeked", jumps.append, dbus_interface=player)
    assert not str(get("Metadata")["mpris:trackid"]).startswith("/org/mpris")

    meta = get("Metadata")
    assert meta["xesam:artist"] == ["Blood"] and meta["mpris:length"] == 180000000
    sp.run(["playerctl", "-p", "blood_demo", "play"], check=True)
    assert get("PlaybackStatus") == "Playing"
    time.sleep(0.03)
    assert get("Position") > 0
    p.PlayPause()
    assert get("PlaybackStatus") == "Paused"
    p.SetPosition(meta["mpris:trackid"], 5000000)
    p.Seek(-1000000)
    assert get("Position") == 4000000
    p.Next()
    p.SetPosition(meta["mpris:trackid"], 300)
    assert get("Position") == 0
    assert get("Metadata")["xesam:title"] == "After Dark"
    for key, value in [("Volume", -1.0), ("Shuffle", True), ("LoopStatus", "Track"), ("Rate", 1.5)]:
        props.Set(player, key, value)
        assert get(key) == (0 if key == "Volume" else value)
    rejected(lambda: props.Set(player, "Position", dbus.Int64(0)), ("PropertyReadOnly",))
    rejected(lambda: props.Set(player, "Unknown", True), ("UnknownProperty",))
    rejected(lambda: props.Set("org.example.Unknown", "Shuffle", True), ("UnknownInterface",))
    rejected(lambda: props.Set(player, "Rate", 3.0))
    rejected(lambda: props.Set(player, "Volume", float("nan")))
    rejected(lambda: props.Set(player, "Shuffle", "true"))
    rejected(lambda: p.OpenUri("file:///tmp/x"))
    rejected(lambda: obj.Raise(dbus_interface=root))
    assert get("Rate") == 1.5
    context = GLib.MainContext.default()
    deadline = time.monotonic() + 2
    while time.monotonic() < deadline:
        while context.pending():
            context.iteration(False)
        if any(c.get("Rate") == 1.5 for c in changes):
            break
        time.sleep(0.01)
    assert jumps == [5000000, 4000000], jumps
    assert any(c.get("PlaybackStatus") == "Paused" for c in changes)
    assert all("Position" not in c for c in changes)
    assert any(c.get("Rate") == 1.5 for c in changes)
    assert any("Metadata" in c and c.get("CanGoPrevious") for c in changes)

    assert other.Get(player, "Volume", dbus_interface=dbus.PROPERTIES_IFACE) == 1.0
    for target, child in [(other, second), (obj, first)]:
        target.Quit(dbus_interface=root)
        assert child.wait(timeout=3) == 0
    assert not bus.name_has_owner(name)
    sp.run(["build/demo"], env=dict(os.environ, MEDIA_SMOKE="1"), check=True, timeout=5)
finally:
    for child in processes:
        if child.poll() is None:
            child.kill()
        child.wait()

with sp.Popen(["build/reactor"]) as reactor:
    target = wait_for(root + ".reactor")
    methods = dbus.Interface(target, player)
    assert target.Get(player, "CanSeek", dbus_interface=dbus.PROPERTIES_IFACE) == False
    rejected(lambda: methods.Next())
    methods.Play()
    # The reactor deliberately ignores Play. Acknowledgement cannot change state.
    assert target.Get(player, "PlaybackStatus", dbus_interface=dbus.PROPERTIES_IFACE) == "Stopped"
    methods.Stop()
    assert reactor.wait(timeout=2) == 0
