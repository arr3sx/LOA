#!/usr/bin/env python3
"""Universal LOA sensor daemon exposing org.steinerd.Sensors1 (Denial WM) and net.hadess.SensorProxy."""
import math
import os
from pathlib import Path
import select
import struct
import threading

STEINERD_BUS = 'org.steinerd'
STEINERD_PATH = '/org/steinerd'
STEINERD_IFACE = 'org.steinerd.Sensors1'
PROPS_IFACE = 'org.freedesktop.DBus.Properties'

PROXY_BUS = 'net.hadess.SensorProxy'
PROXY_PATH = '/net/hadess/SensorProxy'
PROXY_IFACE = 'net.hadess.SensorProxy'

OVERRIDE_FILE = Path('/run/loa/orientation')
SPRD_HUB = Path('/sys/class/sprd_sensorhub/sensor_hub')
VALID_ORIENTATIONS = ('normal', 'bottom-up', 'left-up', 'right-up', 'undefined')


def _read_float(path):
    try:
        return float(Path(path).read_text().strip())
    except (OSError, ValueError):
        return None


class SprdSensorHubReader:
    """Read live accelerometer vectors from Unisoc sprd-sensorhub IIO character device."""

    def __init__(self, dev_path='/dev/iio:device0'):
        self.dev_path = dev_path
        self.lock = threading.Lock()
        self.latest = None
        self._running = False
        self._thread = None

    @staticmethod
    def available():
        return (SPRD_HUB / 'enable').exists() and Path('/dev/iio:device0').exists()

    def start(self):
        if self._running:
            return
        self._running = True
        try:
            (SPRD_HUB / 'enable').write_text('1 1\n')
            (SPRD_HUB / 'batch').write_text('1 0 100000000 0\n')
        except OSError:
            pass
        self._thread = threading.Thread(target=self._loop, daemon=True)
        self._thread.start()

    def _loop(self):
        fd = -1
        try:
            fd = os.open(self.dev_path, os.O_RDONLY | os.O_NONBLOCK)
            buf = bytearray()
            while self._running:
                r, _, _ = select.select([fd], [], [], 1.0)
                if not r:
                    continue
                chunk = os.read(fd, 512)
                if not chunk:
                    continue
                buf.extend(chunk)
                while len(buf) >= 40:
                    if buf[0] != 0x81:
                        idx = buf.find(b'\x81', 1)
                        if idx < 0:
                            buf.clear()
                            break
                        del buf[:idx]
                        continue
                    pkt_len = buf[1]
                    if pkt_len < 20 or pkt_len > 64:
                        del buf[0]
                        continue
                    if len(buf) < pkt_len:
                        break
                    pkt = bytes(buf[:pkt_len])
                    del buf[:pkt_len]
                    if pkt[2] == 1:  # Accelerometer sensor ID
                        ax, ay, az = struct.unpack('<3f', pkt[8:20])
                        if all(math.isfinite(v) and abs(v) < 100.0 for v in (ax, ay, az)):
                            with self.lock:
                                self.latest = (ax, ay, az)
        except OSError:
            pass
        finally:
            if fd >= 0:
                try:
                    os.close(fd)
                except OSError:
                    pass

    def read(self):
        with self.lock:
            return self.latest


def discover_iio_sensors():
    accel = None
    light = None
    iio_root = Path('/sys/bus/iio/devices')
    if not iio_root.is_dir():
        return accel, light
    for dev in sorted(iio_root.glob('iio:device*')):
        if accel is None and (dev / 'in_accel_x_raw').is_file() and (dev / 'in_accel_y_raw').is_file():
            scale = _read_float(dev / 'in_accel_scale') or 1.0
            accel = (dev, scale)
        if light is None and (dev / 'in_illuminance_raw').is_file():
            scale = _read_float(dev / 'in_illuminance_scale') or 1.0
            light = (dev, scale)
        elif light is None and (dev / 'in_illuminance_input').is_file():
            light = (dev, 1.0)
    return accel, light


def accel_to_orientation(ax, ay, az, threshold=4.5):
    """Map gravity vector (m/s^2 or normalized) to steinerd / iio-sensor-proxy orientation."""
    mag = math.sqrt(ax * ax + ay * ay + az * az)
    if mag < 1e-3:
        return 'undefined'
    # Normalize to ~9.81 m/s^2 so raw-count IIO devices without scale also work.
    factor = 9.81 / mag
    nx, ny = ax * factor, ay * factor
    if abs(nx) < threshold and abs(ny) < threshold:
        return 'undefined'
    if abs(ny) >= abs(nx):
        return 'normal' if ny >= 0 else 'bottom-up'
    return 'left-up' if nx > 0 else 'right-up'


def run_daemon():
    import dbus
    import dbus.mainloop.glib
    import dbus.service
    from gi.repository import GLib

    class SteinerdService(dbus.service.Object):
        def __init__(self, bus, accel, light, sprd=None):
            super().__init__(bus, STEINERD_PATH)
            self.accel = accel
            self.light = light
            self.sprd = sprd
            self.claims = {'orientation': 0, 'light': 0, 'proximity': 0}
            self.orientation = 'undefined'
            self.lux = 0.0
            self.has_orientation = accel is not None or sprd is not None or OVERRIDE_FILE.exists()
            self.has_light = light is not None
            self.proxy_obj = None

        def _props_dict(self):
            return dbus.Dictionary({
                'HasOrientation': dbus.Boolean(self.has_orientation),
                'Orientation': dbus.String(self.orientation),
                'HasLight': dbus.Boolean(self.has_light),
                'Light': dbus.Double(self.lux),
                'HasProximity': dbus.Boolean(False),
                'ProximityNear': dbus.Boolean(False),
            }, signature='sv')

        @dbus.service.method(STEINERD_IFACE, in_signature='s', out_signature='')
        def Claim(self, sensor):
            if sensor in self.claims:
                self.claims[sensor] += 1
                if sensor == 'orientation' and self.sprd is not None:
                    self.sprd.start()

        @dbus.service.method(STEINERD_IFACE, in_signature='s', out_signature='')
        def Release(self, sensor):
            if sensor in self.claims and self.claims[sensor] > 0:
                self.claims[sensor] -= 1

        @dbus.service.method(PROPS_IFACE, in_signature='ss', out_signature='v')
        def Get(self, interface, prop):
            if interface != STEINERD_IFACE:
                raise dbus.exceptions.DBusException(f'Unknown interface {interface}')
            props = self._props_dict()
            if prop not in props:
                raise dbus.exceptions.DBusException(f'Unknown property {prop}')
            return props[prop]

        @dbus.service.method(PROPS_IFACE, in_signature='s', out_signature='a{sv}')
        def GetAll(self, interface):
            if interface != STEINERD_IFACE:
                return dbus.Dictionary({}, signature='sv')
            return self._props_dict()

        @dbus.service.signal(PROPS_IFACE, signature='sa{sv}as')
        def PropertiesChanged(self, interface, changed, invalidated):
            pass

        def poll(self):
            changed = {}
            new_has_orient = self.accel is not None or self.sprd is not None or OVERRIDE_FILE.exists()
            if new_has_orient != self.has_orientation:
                self.has_orientation = new_has_orient
                changed['HasOrientation'] = dbus.Boolean(self.has_orientation)

            new_orient = None
            if OVERRIDE_FILE.exists():
                try:
                    val = OVERRIDE_FILE.read_text().strip()
                    if val in VALID_ORIENTATIONS:
                        new_orient = val
                except OSError:
                    pass
            elif self.sprd is not None and self.claims['orientation'] > 0:
                vec = self.sprd.read()
                if vec is not None:
                    cand = accel_to_orientation(*vec)
                    if cand != 'undefined':
                        new_orient = cand
            elif self.accel is not None and self.claims['orientation'] > 0:
                dev, scale = self.accel
                ax = _read_float(dev / 'in_accel_x_raw')
                ay = _read_float(dev / 'in_accel_y_raw')
                az = _read_float(dev / 'in_accel_z_raw') or 0.0
                if ax is not None and ay is not None:
                    cand = accel_to_orientation(ax * scale, ay * scale, az * scale)
                    if cand != 'undefined':
                        new_orient = cand

            if new_orient and new_orient != self.orientation:
                self.orientation = new_orient
                changed['Orientation'] = dbus.String(self.orientation)

            if self.light is not None and self.claims['light'] > 0:
                dev, scale = self.light
                raw = _read_float(dev / 'in_illuminance_input')
                if raw is None:
                    raw = _read_float(dev / 'in_illuminance_raw')
                if raw is not None:
                    val = round(max(0.0, raw * scale), 1)
                    if abs(val - self.lux) >= 2.0:
                        self.lux = val
                        changed['Light'] = dbus.Double(self.lux)

            if changed:
                self.PropertiesChanged(STEINERD_IFACE, dbus.Dictionary(changed, signature='sv'), dbus.Array([], signature='s'))
                if self.proxy_obj is not None:
                    self.proxy_obj.sync_from(self)
            return True

    class SensorProxyService(dbus.service.Object):
        def __init__(self, bus, backend):
            super().__init__(bus, PROXY_PATH)
            self.backend = backend

        def _props_dict(self):
            return dbus.Dictionary({
                'HasAccelerometer': dbus.Boolean(self.backend.has_orientation),
                'AccelerometerOrientation': dbus.String(self.backend.orientation),
                'HasAmbientLight': dbus.Boolean(self.backend.has_light),
                'LightLevelUnit': dbus.String('lux'),
                'LightLevel': dbus.Double(self.backend.lux),
            }, signature='sv')

        @dbus.service.method(PROXY_IFACE, in_signature='', out_signature='')
        def ClaimAccelerometer(self):
            self.backend.Claim('orientation')

        @dbus.service.method(PROXY_IFACE, in_signature='', out_signature='')
        def ReleaseAccelerometer(self):
            self.backend.Release('orientation')

        @dbus.service.method(PROXY_IFACE, in_signature='', out_signature='')
        def ClaimLight(self):
            self.backend.Claim('light')

        @dbus.service.method(PROXY_IFACE, in_signature='', out_signature='')
        def ReleaseLight(self):
            self.backend.Release('light')

        @dbus.service.method(PROPS_IFACE, in_signature='ss', out_signature='v')
        def Get(self, interface, prop):
            if interface != PROXY_IFACE:
                raise dbus.exceptions.DBusException(f'Unknown interface {interface}')
            return self._props_dict()[prop]

        @dbus.service.method(PROPS_IFACE, in_signature='s', out_signature='a{sv}')
        def GetAll(self, interface):
            if interface != PROXY_IFACE:
                return dbus.Dictionary({}, signature='sv')
            return self._props_dict()

        @dbus.service.signal(PROPS_IFACE, signature='sa{sv}as')
        def PropertiesChanged(self, interface, changed, invalidated):
            pass

        def sync_from(self, backend):
            self.PropertiesChanged(
                PROXY_IFACE,
                dbus.Dictionary({
                    'HasAccelerometer': dbus.Boolean(backend.has_orientation),
                    'AccelerometerOrientation': dbus.String(backend.orientation),
                    'HasAmbientLight': dbus.Boolean(backend.has_light),
                    'LightLevel': dbus.Double(backend.lux),
                }, signature='sv'),
                dbus.Array([], signature='s'),
            )

    dbus.mainloop.glib.DBusGMainLoop(set_as_default=True)
    bus = dbus.SystemBus()
    accel, light = discover_iio_sensors()
    sprd = SprdSensorHubReader() if SprdSensorHubReader.available() else None
    if sprd is not None:
        sprd.start()
    _steinerd_name = dbus.service.BusName(STEINERD_BUS, bus)
    steinerd = SteinerdService(bus, accel, light, sprd=sprd)
    try:
        _proxy_name = dbus.service.BusName(PROXY_BUS, bus)
        steinerd.proxy_obj = SensorProxyService(bus, steinerd)
    except dbus.exceptions.DBusException:
        pass
    GLib.timeout_add(350, steinerd.poll)
    GLib.MainLoop().run()


if __name__ == '__main__':
    run_daemon()
