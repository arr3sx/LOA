#!/system/bin/sh
# ============================================================================
#  LOA - Chroot Session Generator & Desktop Launcher
# ============================================================================

loa_prepare_session() {
    if [ -n "$TOUCH_DEVICE_NAME" ] && [ -n "${CALIBRATION_MATRIX:-}" ]; then
        mkdir -p "$CHROOT_ROOT/etc/udev/hwdb.d"
        cat > "$CHROOT_ROOT/etc/udev/hwdb.d/91-touch-transform.hwdb" << HWDBEOF
evdev:name:${TOUCH_DEVICE_NAME}:*
 LIBINPUT_CALIBRATION_MATRIX=${CALIBRATION_MATRIX}
HWDBEOF
        HWDB_CMD="systemd-hwdb update"
    else
        if [ -f "$CHROOT_ROOT/etc/udev/hwdb.d/91-touch-transform.hwdb" ]; then
            rm -f "$CHROOT_ROOT/etc/udev/hwdb.d/91-touch-transform.hwdb"
            HWDB_CMD="systemd-hwdb update"
        else
            HWDB_CMD="true"
        fi
    fi

    PHOC_INI_HOST="$CHROOT_ROOT/tmp/loa-phoc.ini"
    cat > "$PHOC_INI_HOST" << PHOCEOF
[core]
xwayland=true
PHOCEOF
    if [ -n "$DRM_OUTPUT" ] && [ "$SCREEN_TRANSFORM" != "normal" ]; then
        cat >> "$PHOC_INI_HOST" << PHOCEOF

[output:${DRM_OUTPUT}]
rotate = ${SCREEN_TRANSFORM}
PHOCEOF
    fi
    PHOC_CFG_FLAG="-C /tmp/loa-phoc.ini"

    LOA_LOCK_ORIENTATION=0
    [ -n "$DRM_OUTPUT" ] && [ "$SCREEN_TRANSFORM" != "normal" ] && LOA_LOCK_ORIENTATION=1

    cat > "$CHROOT_ROOT/tmp/loa-env.sh" << ENVEOF
HWDB_CMD='$HWDB_CMD'
REQUESTED_RENDERER='$RESOLVED_RENDERER'
GPU_VENDOR='$GPU_VENDOR'
LOA_WIFI_HANDOFF='$LOA_WIFI_HANDOFF'
PHOC_CFG_FLAG='$PHOC_CFG_FLAG'
LOA_LOCK_ORIENTATION='$LOA_LOCK_ORIENTATION'
LOA_DRM_OUTPUT='$DRM_OUTPUT'
LOA_SCREEN_TRANSFORM='$SCREEN_TRANSFORM'
LOA_DESKTOP='$LOA_DESKTOP'
DENIAL_SHELL_PROFILE='${DENIAL_SHELL_PROFILE:-auto}'
LOA_TOUCH_DEVICE='$TOUCH_DEVICE_NAME'
TOUCH_CALIBRATION_MATRIX='${CALIBRATION_MATRIX:-}'
TOUCH_NAME='$TOUCH_DEVICE_NAME'
ENVEOF

    # Ensure login1 D-Bus backlight bridge exists for Denial Settings brightness control
    if [ ! -f "$CHROOT_ROOT/usr/local/bin/loa-logind-backlight.py" ] || ! grep -q "SetLockedHint" "$CHROOT_ROOT/usr/local/bin/loa-logind-backlight.py" 2>/dev/null; then
        mkdir -p "$CHROOT_ROOT/usr/local/bin"
        cat > "$CHROOT_ROOT/usr/local/bin/loa-logind-backlight.py" << 'PYEOF'
#!/usr/bin/env python3
import dbus, dbus.service, dbus.mainloop.glib
from gi.repository import GLib

dbus.mainloop.glib.DBusGMainLoop(set_as_default=True)
bus = dbus.SystemBus()
name = dbus.service.BusName("org.freedesktop.login1", bus)

class Manager(dbus.service.Object):
    @dbus.service.method("org.freedesktop.login1.Manager", in_signature="u", out_signature="o")
    def GetSessionByPID(self, pid):
        return dbus.ObjectPath("/org/freedesktop/login1/session/auto")

    @dbus.service.method("org.freedesktop.login1.Manager", in_signature="s", out_signature="o")
    def GetSession(self, sid):
        return dbus.ObjectPath("/org/freedesktop/login1/session/auto")

class Session(dbus.service.Object):
    @dbus.service.method("org.freedesktop.login1.Session", in_signature="ssu", out_signature="")
    def SetBrightness(self, subsystem, dev_name, brightness):
        path = f"/sys/class/{subsystem}/{dev_name}/brightness"
        with open(path, "w") as f:
            f.write(str(int(brightness)))

    @dbus.service.method("org.freedesktop.login1.Session", in_signature="b", out_signature="")
    def SetLockedHint(self, locked):
        pass

Manager(bus, "/org/freedesktop/login1")
Session(bus, "/org/freedesktop/login1/session/auto")
GLib.MainLoop().run()
PYEOF
        chmod +x "$CHROOT_ROOT/usr/local/bin/loa-logind-backlight.py" 2>/dev/null || true
    fi

    cat > "$CHROOT_ROOT/tmp/loa-session.sh" << 'CHROOTEOF'
. /tmp/loa-env.sh

chmod 666 /dev/null 2>/dev/null || true
export SYSTEMD_IN_CHROOT=0
export SYSTEMD_IGNORE_CHROOT=1
eval "$HWDB_CMD"
mkdir -p /run/udev /tmp/runtime /tmp/.X11-unix
chmod 700 /tmp/runtime
chmod 1777 /tmp/.X11-unix

udev_running=0
for p in /proc/[0-9]*; do
    [ -r "$p/comm" ] || continue
    case "$(cat "$p/comm" 2>/dev/null)" in
        systemd-udevd|udevd) udev_running=1; break ;;
    esac
done
if [ "$udev_running" -eq 0 ]; then
    (/usr/lib/systemd/systemd-udevd --daemon || /lib/systemd/systemd-udevd --daemon || /sbin/udevd --daemon) 2>/dev/null || true
    sleep 1
fi
udevadm trigger --subsystem-match=drm --action=add 2>/dev/null || true
udevadm trigger --subsystem-match=input --action=add 2>/dev/null || true
udevadm settle 2>/dev/null || sleep 1

# Synthesize minimal udev database entries if systemd-udevd could not populate /run/udev/data
mkdir -p /run/udev/data
for drm_dev in /sys/class/drm/card[0-9]*; do
    [ -r "$drm_dev/dev" ] || continue
    case "$(basename "$drm_dev")" in *-*) continue ;; esac
    majmin=$(cat "$drm_dev/dev" 2>/dev/null)
    [ -n "$majmin" ] || continue
    if [ ! -f "/run/udev/data/c$majmin" ]; then
        printf 'E:ID_SEAT=seat0\nE:SUBSYSTEM=drm\nE:DEVNAME=/dev/dri/%s\nE:DEVTYPE=drm_minor\nG:seat\nG:uaccess\nQ:seat\nQ:uaccess\n' "$(basename "$drm_dev")" > "/run/udev/data/c$majmin"
    fi
done
for ev_dev in /sys/class/input/event*; do
    [ -r "$ev_dev/dev" ] || continue
    majmin=$(cat "$ev_dev/dev" 2>/dev/null)
    [ -n "$majmin" ] || continue
    if [ ! -f "/run/udev/data/c$majmin" ]; then
        ev_name=$(basename "$ev_dev")
        dev_phys_name=$(cat "$ev_dev/device/name" 2>/dev/null || true)
        printf 'E:ID_SEAT=seat0\nE:SUBSYSTEM=input\nE:DEVNAME=/dev/input/%s\nE:ID_INPUT=1\nE:ID_INPUT_TOUCHSCREEN=1\nE:ID_INPUT_KEY=1\nG:seat\nQ:seat\n' "$ev_name" > "/run/udev/data/c$majmin"
        if [ -n "${TOUCH_CALIBRATION_MATRIX:-}" ] && [ -n "${TOUCH_NAME:-}" ] && [ "$dev_phys_name" = "$TOUCH_NAME" ]; then
            printf 'E:LIBINPUT_CALIBRATION_MATRIX=%s\n' "$TOUCH_CALIBRATION_MATRIX" >> "/run/udev/data/c$majmin"
        fi
    fi
done
for bl_dev in /sys/class/backlight/*; do
    [ -d "$bl_dev" ] || continue
    bl_name=$(basename "$bl_dev")
    chmod 666 "$bl_dev/brightness" 2>/dev/null || true
    if [ ! -f "/run/udev/data/+backlight:$bl_name" ]; then
        printf 'E:SUBSYSTEM=backlight\nE:ID_SEAT=seat0\nG:seat\nG:uaccess\n' > "/run/udev/data/+backlight:$bl_name"
    fi
done
if [ -r /sys/class/net/wlan0/ifindex ]; then
    wlan_idx=$(cat /sys/class/net/wlan0/ifindex 2>/dev/null || true)
    if [ -n "$wlan_idx" ] && [ ! -f "/run/udev/data/n$wlan_idx" ]; then
        printf 'E:SUBSYSTEM=net\nE:INTERFACE=wlan0\nE:ID_NET_DRIVER=wlan\nE:NM_UNMANAGED=0\n' > "/run/udev/data/n$wlan_idx"
    fi
fi

# Start system D-Bus, login1 brightness bridge, and NetworkManager
if command -v dbus-daemon >/dev/null 2>&1; then
    [ -f /usr/share/dbus-1/system.conf ] && sed -i '/<user>/d' /usr/share/dbus-1/system.conf 2>/dev/null || true
    mkdir -p /run/dbus
    rm -f /run/dbus/pid
    dbus-daemon --system --fork 2>/dev/null || true
    if [ -x /usr/local/bin/loa-logind-backlight.py ] && command -v python3 >/dev/null 2>&1; then
        python3 /usr/local/bin/loa-logind-backlight.py >/dev/null 2>&1 &
    fi
    if command -v NetworkManager >/dev/null 2>&1; then
        mkdir -p /etc/NetworkManager/conf.d
        printf '[main]\nplugins=keyfile\n[keyfile]\nunmanaged-devices=none\n[device]\nwifi.scan-rand-mac-address=no\n' > /etc/NetworkManager/conf.d/99-loa-managed.conf
        if [ -f /usr/local/lib/libudev.so.1 ]; then
            LD_PRELOAD=/usr/local/lib/libudev.so.1 wpa_supplicant -u -s >/dev/null 2>&1 &
            LD_PRELOAD=/usr/local/lib/libudev.so.1 NetworkManager --no-daemon >/dev/null 2>&1 &
        else
            wpa_supplicant -u -s >/dev/null 2>&1 &
            NetworkManager --no-daemon >/dev/null 2>&1 &
        fi
    fi
fi

# Lightweight KEY_POWER hardware backlight toggle (sleep/wake without systemd-logind)
if command -v python3 >/dev/null 2>&1; then
    python3 -c '
import glob, os, struct, select
evs = []
for p in sorted(glob.glob("/dev/input/event*")):
    try:
        evs.append(os.open(p, os.O_RDONLY | os.O_NONBLOCK))
    except OSError:
        pass
bls = [b for b in glob.glob("/sys/class/backlight/*") if os.path.exists(b + "/brightness") and os.path.exists(b + "/max_brightness")]
saved = {}
while evs and bls:
    r, _, _ = select.select(evs, [], [], 5.0)
    for fd in r:
        try:
            data = os.read(fd, 24 * 16)
        except OSError:
            continue
        for i in range(0, len(data) - 23, 24):
            _, _, ev_type, ev_code, ev_val = struct.unpack("qqHHi", data[i:i+24])
            if ev_type == 1 and ev_code == 116 and ev_val == 1:
                for b in bls:
                    try:
                        cur = int(open(b + "/brightness").read().strip())
                        mx = int(open(b + "/max_brightness").read().strip())
                        if cur > 0:
                            saved[b] = cur
                            open(b + "/brightness", "w").write("0")
                        else:
                            open(b + "/brightness", "w").write(str(saved.get(b, max(1, mx * 75 // 100))))
                    except Exception:
                        pass
' >/dev/null 2>&1 &
    POWER_TOGGLE_PID=$!
fi

export XDG_RUNTIME_DIR=/tmp/runtime
export TMPDIR=/tmp
export HOME=/root
export LANG=C.UTF-8

# Graphics engine configuration
unset MESA_LOADER_DRIVER_OVERRIDE GALLIUM_DRIVER VK_ICD_FILENAMES LIBGL_ALWAYS_SOFTWARE TU_DEBUG

if [ "$REQUESTED_RENDERER" = 'vulkan' ] && [ "$GPU_VENDOR" = 'adreno' ]; then
    FREEDRENO_ICD=''
    for icd in /usr/local/share/vulkan/icd.d/freedreno_icd*.json /usr/share/vulkan/icd.d/freedreno_icd*.json /etc/vulkan/icd.d/freedreno_icd*.json; do
        if [ -f "$icd" ]; then
            icd_lib=$(sed -n 's/.*"library_path"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$icd" | head -n 1)
            if [ -n "$icd_lib" ] && [ -f "$icd_lib" ] && grep -q 'kgsl-3d0' "$icd_lib" 2>/dev/null; then
                FREEDRENO_ICD="$icd"
                break
            fi
        fi
    done
    if [ -n "$FREEDRENO_ICD" ]; then
        export VK_ICD_FILENAMES="$FREEDRENO_ICD"
        export VK_DRIVER_FILES="$FREEDRENO_ICD"
        export TU_DEBUG=noconform
        export GALLIUM_DRIVER=zink
        export MESA_LOADER_DRIVER_OVERRIDE=zink
        export MESA_VK_WSI_PRESENT_MODE=mailbox
        export WLR_DRM_NO_MODIFIERS=1
        export WLR_RENDERER=gles2
    else
        echo '[LOA] Adreno KGSL-capable Turnip ICD not found; falling back to software rendering.'
        export WLR_RENDERER=pixman
        export LIBGL_ALWAYS_SOFTWARE=1
    fi
elif [ "$REQUESTED_RENDERER" = 'libmali' ] && [ -f /usr/local/lib/loa-mali/libmali.so ]; then
    export LD_LIBRARY_PATH="/usr/local/lib/loa-mali${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
    export WLR_RENDERER=gles2
elif [ "$REQUESTED_RENDERER" = 'virpipe' ] && [ -S /tmp/.virgl_test ]; then
    export GALLIUM_DRIVER=virpipe
    export VTEST_SOCKET_NAME=/tmp/.virgl_test
    export WLR_RENDERER=pixman
elif [ "$REQUESTED_RENDERER" = 'gles2' ]; then
    export WLR_RENDERER=gles2
elif [ "$REQUESTED_RENDERER" = 'vulkan' ]; then
    export WLR_RENDERER=vulkan
else
    export WLR_RENDERER=pixman
    export LIBGL_ALWAYS_SOFTWARE=1
fi

export SEATD_VTBOUND=0
export LIBSEAT_BACKEND=seatd
[ -e /dev/dri/card0 ] && export WLR_DRM_DEVICES=/dev/dri/card0
seatd -g video -u root &
SEATD_PID=$!
sleep 1
export SEATD_SOCK=/run/seatd.sock

if [ "$LOA_WIFI_HANDOFF" = '1' ] && ! command -v NetworkManager >/dev/null 2>&1 && [ -f /etc/wpa_supplicant/wpa_supplicant.conf ] && command -v wpa_supplicant >/dev/null 2>&1; then
    ip addr flush dev wlan0 2>/dev/null || true
    ip link set wlan0 up 2>/dev/null || true
    wpa_supplicant -B -i wlan0 -c /etc/wpa_supplicant/wpa_supplicant.conf 2>/dev/null || true
    command -v dhcpcd >/dev/null 2>&1 && dhcpcd -b wlan0 2>/dev/null || true
fi

# Ensure root has default PIN 1234 if shadow password is unset/locked
if [ -r /etc/shadow ]; then
    root_hash=$(awk -F: '$1 == "root" {print $2; exit}' /etc/shadow 2>/dev/null)
    case "$root_hash" in
        ""|"!"|"*"|!*|[*]*)
            echo "root:1234" | chpasswd 2>/dev/null || true
            ;;
    esac
fi

launch_denial() {
    export SHELL=/bin/bash
    export XDG_CURRENT_DESKTOP=Denial
    export XDG_SESSION_TYPE=wayland
    export XDG_SESSION_DESKTOP=denial
    if [ -z "${DENIAL_SHELL_PROFILE:-}" ] || [ "${DENIAL_SHELL_PROFILE:-}" = 'auto' ]; then
        case "${LOA_SCREEN_TRANSFORM:-normal}" in
            90|270) export DENIAL_SHELL_PROFILE=desktop ;;
            *)      export DENIAL_SHELL_PROFILE=mobile ;;
        esac
    else
        export DENIAL_SHELL_PROFILE="$DENIAL_SHELL_PROFILE"
    fi
    if [ -f /usr/local/lib/libudev.so.1 ]; then
        export LD_PRELOAD="/usr/local/lib/libudev.so.1${LD_PRELOAD:+:$LD_PRELOAD}"
    fi
    EXTRA_DENIAL_ARGS=""
    if [ "$REQUESTED_RENDERER" = 'pixman' ] || [ "${LIBGL_ALWAYS_SOFTWARE:-0}" = '1' ]; then
        EXTRA_DENIAL_ARGS="--software-rendering"
    fi
    echo "[LOA] Launching Denial WM (profile=$DENIAL_SHELL_PROFILE) directly on DRM/KMS via seatd..."
    dbus-run-session -- denial-session --device /dev/dri/card0 --no-polkit-agent $EXTRA_DENIAL_ARGS
    return $?
}

launch_hyprland() {
    export SHELL=/bin/bash
    export XDG_CURRENT_DESKTOP=Hyprland
    export XDG_SESSION_TYPE=wayland
    export XDG_SESSION_DESKTOP=Hyprland
    export AQ_DRM_DEVICES="/dev/dri/card0"
    export AQ_NO_MODIFIERS=1
    if [ -f /usr/local/lib/libudev.so.1 ]; then
        export LD_PRELOAD="/usr/local/lib/libudev.so.1${LD_PRELOAD:+:$LD_PRELOAD}"
    fi
    if [ "${WLR_RENDERER:-}" = 'pixman' ] || [ "${LIBGL_ALWAYS_SOFTWARE:-0}" = '1' ]; then
        export WLR_RENDERER_ALLOW_SOFTWARE=1
    fi
    echo "[LOA] Launching Hyprland directly on DRM/KMS via seatd..."
    dbus-run-session -- Hyprland --i-am-really-stupid
    return $?
}

PHOSH_BIN='/usr/libexec/phosh'
[ -x "$PHOSH_BIN" ] || PHOSH_BIN=$(command -v phosh || echo '/usr/libexec/phosh')

launch_phosh() {
    dbus-run-session -- phoc -S $PHOC_CFG_FLAG -E "$PHOSH_BIN -U"
    return $?
}

launch_plasma_mobile() {
    command -v kwin_wayland >/dev/null 2>&1 || return 1
    command -v startplasmamobile >/dev/null 2>&1 || return 1
    export KWIN_DRM_DEVICES=/dev/dri/card0
    export QT_QPA_PLATFORM=wayland
    export XDG_SESSION_TYPE=wayland
    export XDG_CURRENT_DESKTOP=KDE
    export XDG_DATA_DIRS=/usr/local/share:/usr/share
    export PLASMA_USE_QT_SCALING=1
    export QT_IM_MODULE=maliit
    if [ "$WLR_RENDERER" = 'pixman' ] && [ "$REQUESTED_RENDERER" != 'virpipe' ]; then
        export KWIN_COMPOSE=Q
    else
        export KWIN_COMPOSE=O2ES
    fi
    dbus-run-session -- kwin_wayland --drm --xwayland --exit-with-session=startplasmamobile
    return $?
}

RESOLVED_DESKTOP="${LOA_DESKTOP:-auto}"
if [ "$RESOLVED_DESKTOP" = 'auto' ]; then
    if command -v denial-session >/dev/null 2>&1; then
        RESOLVED_DESKTOP='denial'
    elif command -v Hyprland >/dev/null 2>&1 && ! command -v startplasmamobile >/dev/null 2>&1 && ! command -v phosh >/dev/null 2>&1; then
        RESOLVED_DESKTOP='hyprland'
    elif command -v kwin_wayland >/dev/null 2>&1 && command -v startplasmamobile >/dev/null 2>&1; then
        RESOLVED_DESKTOP='plasma-mobile'
    else
        RESOLVED_DESKTOP='phosh'
    fi
fi

case "$RESOLVED_DESKTOP" in
    denial)        launch_denial ;;
    hyprland)      launch_hyprland ;;
    plasma-mobile) launch_plasma_mobile ;;
    *)             launch_phosh ;;
esac
RC=$?

if [ "$RC" -ne 0 ] && [ "$RC" -lt 128 ] && [ "$RESOLVED_DESKTOP" = 'denial' ] && [ "${LIBGL_ALWAYS_SOFTWARE:-0}" != '1' ]; then
    echo "[LOA] Hardware-accelerated Denial WM failed (code $RC); retrying with --software-rendering..."
    export LIBGL_ALWAYS_SOFTWARE=1
    launch_denial
    RC=$?
fi

kill "$SEATD_PID" 2>/dev/null || true
exit "$RC"
CHROOTEOF

    chmod 0755 "$CHROOT_ROOT/tmp/loa-session.sh"
}

loa_launch_chroot() {
    echo "[LOA] Launching session in $CHROOT_ROOT (logs: $LOG_FILE)..."
    TARGET_SHELL="/bin/sh"
    [ -x "$CHROOT_ROOT/bin/bash" ] && TARGET_SHELL="/bin/bash"

    if command -v setpriv >/dev/null 2>&1; then
        setpriv --reuid=0 --regid=0 --clear-groups --groups=0,3003,3004 \
            chroot "$CHROOT_ROOT" /usr/bin/env -i PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin TMPDIR=/tmp HOME=/root \
            "$TARGET_SHELL" -l /tmp/loa-session.sh > "$LOG_FILE" 2>&1
    elif command -v busybox >/dev/null 2>&1 && busybox chpst --help >/dev/null 2>&1; then
        busybox chpst -u 0:0:0,3003,3004 \
            chroot "$CHROOT_ROOT" /usr/bin/env -i PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin TMPDIR=/tmp HOME=/root \
            "$TARGET_SHELL" -l /tmp/loa-session.sh > "$LOG_FILE" 2>&1
    else
        chroot "$CHROOT_ROOT" /usr/bin/env -i PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin TMPDIR=/tmp HOME=/root \
            "$TARGET_SHELL" -l /tmp/loa-session.sh > "$LOG_FILE" 2>&1
    fi
}
