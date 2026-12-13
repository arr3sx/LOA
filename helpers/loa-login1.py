#!/usr/bin/env python3
import ctypes
import os
from pathlib import Path
import dbus, dbus.service, dbus.mainloop.glib
from gi.repository import GLib

LINUX_REBOOT_CMD_RESTART = 0x01234567
LINUX_REBOOT_CMD_POWER_OFF = 0x4321FEDC


def _trigger_reboot(cmd):
    os.sync()
    libc = ctypes.CDLL(None)
    libc.reboot.argtypes = (ctypes.c_int,)
    libc.reboot.restype = ctypes.c_int
    libc.reboot(cmd)
    return False


dbus.mainloop.glib.DBusGMainLoop(set_as_default=True)
bus = dbus.SystemBus()
name = dbus.service.BusName("org.freedesktop.login1", bus)

class Manager(dbus.service.Object):
    def __init__(self, bus, path):
        super().__init__(bus, path)
        self._inhibitors = []

    @dbus.service.method("org.freedesktop.login1.Manager", in_signature="u", out_signature="o")
    def GetSessionByPID(self, pid):
        return dbus.ObjectPath("/org/freedesktop/login1/session/auto")

    @dbus.service.method("org.freedesktop.login1.Manager", in_signature="s", out_signature="o")
    def GetSession(self, sid):
        return dbus.ObjectPath("/org/freedesktop/login1/session/auto")

    @dbus.service.method("org.freedesktop.login1.Manager", in_signature="ssss", out_signature="h")
    def Inhibit(self, what, who, why, mode):
        r_fd, w_fd = os.pipe()
        self._inhibitors.append(w_fd)
        try:
            return dbus.types.UnixFd(r_fd)
        finally:
            os.close(r_fd)

    @dbus.service.method("org.freedesktop.login1.Manager", in_signature="", out_signature="s")
    def CanPowerOff(self):
        return "yes"

    @dbus.service.method("org.freedesktop.login1.Manager", in_signature="", out_signature="s")
    def CanReboot(self):
        return "yes"

    @dbus.service.method("org.freedesktop.login1.Manager", in_signature="b", out_signature="")
    def PowerOff(self, interactive):
        GLib.timeout_add(300, _trigger_reboot, LINUX_REBOOT_CMD_POWER_OFF)

    @dbus.service.method("org.freedesktop.login1.Manager", in_signature="b", out_signature="")
    def Reboot(self, interactive):
        GLib.timeout_add(300, _trigger_reboot, LINUX_REBOOT_CMD_RESTART)

class Session(dbus.service.Object):
    @dbus.service.method("org.freedesktop.login1.Session", in_signature="ssu", out_signature="")
    def SetBrightness(self, subsystem, dev_name, brightness):
        if subsystem != "backlight" or not dev_name or Path(dev_name).name != dev_name or dev_name in (".", ".."):
            raise dbus.exceptions.DBusException("Invalid backlight device")
        device = Path("/sys/class/backlight") / dev_name
        maximum = int((device / "max_brightness").read_text())
        value = int(brightness)
        if not 0 <= value <= maximum:
            raise dbus.exceptions.DBusException("Brightness out of range")
        (device / "brightness").write_text(str(value))

    @dbus.service.method("org.freedesktop.login1.Session", in_signature="b", out_signature="")
    def SetLockedHint(self, locked):
        pass

Manager(bus, "/org/freedesktop/login1")
Session(bus, "/org/freedesktop/login1/session/auto")
GLib.MainLoop().run()
