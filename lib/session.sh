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
LOA_USER='${LOA_USER:-loa}'
LOA_DISPLAY_CONFIGURED='${LOA_DISPLAY_CONFIGURED:-0}'
LOA_DRM_DEVICE='$DRM_DEVICE'
DENIAL_SHELL_PROFILE='${DENIAL_SHELL_PROFILE:-auto}'
LOA_TOUCH_DEVICE='$TOUCH_DEVICE_NAME'
TOUCH_CALIBRATION_MATRIX='${CALIBRATION_MATRIX:-}'
TOUCH_NAME='$TOUCH_DEVICE_NAME'
ENVEOF

    mkdir -p "$CHROOT_ROOT/usr/local/lib/loa" "$CHROOT_ROOT/usr/local/bin"
    cp "$SCRIPT_DIR/helpers/loa-login1.py" "$CHROOT_ROOT/usr/local/bin/loa-logind-backlight.py" || return 1
    cp "$SCRIPT_DIR/helpers/loa-udev.py" "$CHROOT_ROOT/usr/local/lib/loa/udev.py" || return 1
    cp "$SCRIPT_DIR/helpers/loa-display.py" "$CHROOT_ROOT/usr/local/lib/loa/display.py" || return 1
    cp "$SCRIPT_DIR/helpers/loa-auth.py" "$CHROOT_ROOT/usr/local/lib/loa/auth.py" || return 1
    cp "$SCRIPT_DIR/helpers/loa-sudo.py" "$CHROOT_ROOT/usr/local/lib/loa/sudo.py" || return 1
    cp "$SCRIPT_DIR/helpers/loa-steinerd.py" "$CHROOT_ROOT/usr/local/lib/loa/steinerd.py" || return 1
    cp "$SCRIPT_DIR/helpers/loa-drm-reset.py" "$CHROOT_ROOT/usr/local/lib/loa/drm-reset.py" || return 1
    cp "$SCRIPT_DIR/helpers/loa-audio.py" "$CHROOT_ROOT/usr/local/lib/loa/audio.py" || return 1
    cp "$SCRIPT_DIR/helpers/loa-exec.py" "$CHROOT_ROOT/usr/local/lib/loa/exec.py" || return 1
    chmod 0755 "$CHROOT_ROOT/usr/local/bin/loa-logind-backlight.py" "$CHROOT_ROOT/usr/local/lib/loa/sudo.py" "$CHROOT_ROOT/usr/local/lib/loa/steinerd.py" "$CHROOT_ROOT/usr/local/lib/loa/drm-reset.py" "$CHROOT_ROOT/usr/local/lib/loa/audio.py"
    rm -rf "$CHROOT_ROOT/tmp/loa-audio-xml"
    mkdir -p "$CHROOT_ROOT/tmp/loa-audio-xml"
    for xml in /vendor/etc/mixer_paths*.xml /vendor/etc/audio_route.xml /odm/etc/mixer_paths*.xml /system/etc/mixer_paths*.xml; do
        [ -f "$xml" ] && cp "$xml" "$CHROOT_ROOT/tmp/loa-audio-xml/" 2>/dev/null || true
    done
    mkdir -p "$CHROOT_ROOT/etc/dbus-1/system.d"
    cat > "$CHROOT_ROOT/etc/dbus-1/system.d/loa-steinerd.conf" << 'STEINERDBUS'
<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-BUS Bus Configuration 1.0//EN"
 "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
<busconfig>
  <policy user="root">
    <allow own="org.steinerd"/>
    <allow own="net.hadess.SensorProxy"/>
  </policy>
  <policy context="default">
    <allow send_destination="org.steinerd"/>
    <allow send_destination="net.hadess.SensorProxy"/>
  </policy>
</busconfig>
STEINERDBUS

    cat > "$CHROOT_ROOT/tmp/loa-session.sh" << 'CHROOTEOF'
. /tmp/loa-env.sh

chmod 666 /dev/null 2>/dev/null || true
export SYSTEMD_IN_CHROOT=0
export SYSTEMD_IGNORE_CHROOT=1
eval "$HWDB_CMD"
mkdir -p /run/udev /tmp/runtime /tmp/.X11-unix
as_user() {
    python3 /usr/local/lib/loa/exec.py --user "$LOA_USER" -- "$@"
}
SESSION_UID=$(id -u "$LOA_USER") || exit 1
SESSION_HOME=$(getent passwd "$LOA_USER" | cut -d: -f6)
SESSION_RUNTIME="/run/user/$SESSION_UID"
mkdir -p "$SESSION_RUNTIME"
chown "$LOA_USER" "$SESSION_RUNTIME"
chmod 0700 "$SESSION_RUNTIME"
printf 'HOME=%s\nXDG_RUNTIME_DIR=%s\nUSER=%s\n' "$SESSION_HOME" "$SESSION_RUNTIME" "$LOA_USER" > /tmp/loa-user.env
if [ "$LOA_DISPLAY_CONFIGURED" = '1' ]; then
    python3 /usr/local/lib/loa/display.py save "$SESSION_HOME/.config/denial/outputs.conf" "$LOA_DRM_OUTPUT" "$LOA_SCREEN_TRANSFORM" || exit 1
    chown -R "$LOA_USER" "$SESSION_HOME/.config/denial"
fi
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
udevadm settle --timeout=5 2>/dev/null || sleep 1

# Populate only missing metadata from actual device capabilities.
python3 /usr/local/lib/loa/udev.py --touch-name "$TOUCH_NAME" --calibration "$TOUCH_CALIBRATION_MATRIX" || exit 1

# Start system D-Bus, login1 brightness bridge, and NetworkManager
for bl in /sys/class/backlight/*/brightness; do
    [ -e "$bl" ] && chmod 0666 "$bl" 2>/dev/null || true
done
if command -v dbus-daemon >/dev/null 2>&1; then
    [ -f /usr/share/dbus-1/system.conf ] && sed -i '/<user>/d' /usr/share/dbus-1/system.conf 2>/dev/null || true
    mkdir -p /run/dbus
    rm -f /run/dbus/pid /run/dbus/system_bus_socket
    dbus-daemon --system --fork 2>/dev/null || true
    dbus_wait=0
    while [ "$dbus_wait" -lt 30 ] && [ ! -S /run/dbus/system_bus_socket ]; do
        sleep 0.1
        dbus_wait=$((dbus_wait + 1))
    done
    if [ -x /usr/local/bin/loa-logind-backlight.py ] && command -v python3 >/dev/null 2>&1; then
        python3 /usr/local/bin/loa-logind-backlight.py >/tmp/loa-login1.log 2>&1 &
        sleep 0.3
    fi
    if [ "$LOA_WIFI_HANDOFF" = '1' ] && command -v NetworkManager >/dev/null 2>&1; then
        if [ -x /usr/lib/nm-dispatcher ]; then
            /usr/lib/nm-dispatcher --persist --debug >/tmp/loa-dispatcher.log 2>&1 &
        fi
        mkdir -p /etc/NetworkManager/conf.d
        printf '[main]\nauth-polkit=false\nplugins=keyfile\nhostname-mode=none\n[keyfile]\nunmanaged-devices=none\n[device]\nwifi.scan-rand-mac-address=no\n' > /etc/NetworkManager/conf.d/99-loa-managed.conf
        if [ -f /usr/local/lib/libudev.so.1 ]; then
            LD_PRELOAD=/usr/local/lib/libudev.so.1 wpa_supplicant -u -s >/tmp/loa-wpa.log 2>&1 &
            LD_PRELOAD=/usr/local/lib/libudev.so.1 NetworkManager --debug >/tmp/loa-networkmanager.log 2>&1 &
        else
            wpa_supplicant -u -s >/tmp/loa-wpa.log 2>&1 &
            NetworkManager --debug >/tmp/loa-networkmanager.log 2>&1 &
        fi
    fi
fi

# Input policy, including power keys, belongs exclusively to the compositor.

export XDG_RUNTIME_DIR="$SESSION_RUNTIME"
export TMPDIR=/tmp
export HOME="$SESSION_HOME"
export XDG_SESSION_ID=loa
export XDG_SEAT=seat0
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
    export WLR_RENDERER=gles2
elif [ "$REQUESTED_RENDERER" = 'gles2' ]; then
    export WLR_RENDERER=gles2
elif [ "$REQUESTED_RENDERER" = 'vulkan' ]; then
    export WLR_RENDERER=vulkan
else
    export WLR_RENDERER=pixman
    export LIBGL_ALWAYS_SOFTWARE=1
    export GBM_ALWAYS_SOFTWARE=1
    export MESA_LOADER_DRIVER_OVERRIDE=kms_swrast
fi

export SEATD_VTBOUND=0
export LIBSEAT_BACKEND=seatd
[ -e ${LOA_DRM_DEVICE} ] && export WLR_DRM_DEVICES=${LOA_DRM_DEVICE}
seatd -g video &
SEATD_PID=$!
sleep 1
export SEATD_SOCK=/run/seatd.sock

if [ "$LOA_WIFI_HANDOFF" = '1' ] && ! command -v NetworkManager >/dev/null 2>&1 && [ -f /etc/wpa_supplicant/wpa_supplicant.conf ]; then
    for wireless in /sys/class/net/*/wireless; do
        [ -d "$wireless" ] || continue
        iface="${wireless%/wireless}"
        iface="${iface##*/}"
        ip link set "$iface" up 2>/dev/null || continue
        wpa_supplicant -B -i "$iface" -c /etc/wpa_supplicant/wpa_supplicant.conf || continue
        command -v dhcpcd >/dev/null 2>&1 && dhcpcd -b "$iface"
    done
fi

if [ -f /etc/pam.d/loa-denial ]; then
    python3 /usr/local/lib/loa/auth.py --user "$LOA_USER" >/tmp/loa-auth.log 2>&1 &
    AUTH_PID=$!
    for attempt in 1 2 3 4 5; do
        [ -S /run/loa/auth.sock ] && break
        kill -0 "$AUTH_PID" 2>/dev/null || exit 1
        sleep 1
    done
    [ -S /run/loa/auth.sock ] || exit 1
    export DENIAL_PAM_SERVICE=loa-denial
fi

# Start PAM-authenticated sudo broker only when host kernel blocks setuid (e.g. Samsung DEFEX).
if [ -x /usr/local/lib/loa/sudo.py ] && [ -x /usr/bin/sudo ]; then
    rm -f /run/loa/sudo.sock
    if su -s /bin/sh "$LOA_USER" -c '/usr/bin/sudo -n true' 2>&1 | grep -qiE 'Operation not permitted|effective uid is not 0|nosuid'; then
        ln -sf /usr/local/lib/loa/sudo.py /usr/local/bin/sudo
        python3 /usr/local/lib/loa/sudo.py --server --user "$LOA_USER" >/tmp/loa-sudo.log 2>&1 &
    else
        rm -f /usr/local/bin/sudo
    fi
fi

# Start BlueZ daemon only when an HCI adapter is already present or LOA_BLUETOOTH=1 is requested.
BLUETOOTHD_BIN="$(command -v bluetoothd 2>/dev/null || true)"
[ -z "$BLUETOOTHD_BIN" ] && [ -x /usr/lib/bluetooth/bluetoothd ] && BLUETOOTHD_BIN=/usr/lib/bluetooth/bluetoothd
if [ -n "$BLUETOOTHD_BIN" ]; then
    if [ "${LOA_BT_HCIUART:-0}" = "1" ] && ! ls /sys/class/bluetooth/hci* >/dev/null 2>&1 && command -v btattach >/dev/null 2>&1 && [ -c /dev/ttyHS0 ]; then
        for rf in /sys/class/rfkill/rfkill*; do
            [ -r "$rf/type" ] && [ "$(cat "$rf/type" 2>/dev/null)" = "bluetooth" ] && echo 1 > "$rf/state" 2>/dev/null || true
        done
        btattach -B /dev/ttyHS0 -P qca -S 3000000 >/tmp/loa-btattach.log 2>&1 &
        bt_wait=0
        while [ "$bt_wait" -lt 20 ] && ! ls /sys/class/bluetooth/hci* >/dev/null 2>&1; do
            sleep 0.15
            bt_wait=$((bt_wait + 1))
        done
    fi
    if ls /sys/class/bluetooth/hci* >/dev/null 2>&1 || [ "${LOA_BLUETOOTH:-0}" = "1" ]; then
        mkdir -p /var/lib/bluetooth
        "$BLUETOOTHD_BIN" >/tmp/loa-bluetoothd.log 2>&1 &
    fi
fi

# Start UPower daemon when installed so Denial can display battery percentage and charging state.
UPOWERD_BIN="$(command -v upowerd 2>/dev/null || true)"
[ -z "$UPOWERD_BIN" ] && [ -x /usr/lib/upowerd ] && UPOWERD_BIN=/usr/lib/upowerd
if [ -n "$UPOWERD_BIN" ]; then
    "$UPOWERD_BIN" >/tmp/loa-upowerd.log 2>&1 &
fi

# Clear Android-leftover DRM plane/CRTC state (e.g. AFBC header size, CTM) before compositor starts.
if [ -x /usr/local/lib/loa/drm-reset.py ] && [ -e "${LOA_DRM_DEVICE:-/dev/dri/card0}" ]; then
    python3 /usr/local/lib/loa/drm-reset.py "${LOA_DRM_DEVICE:-/dev/dri/card0}" || true
fi

# Start LOA sensor bridge (org.steinerd for Denial WM auto-rotation + net.hadess.SensorProxy).
if [ -x /usr/local/lib/loa/steinerd.py ]; then
    python3 /usr/local/lib/loa/steinerd.py >/tmp/loa-steinerd.log 2>&1 &
fi

# Linux owns audio policy where an ALSA device is exposed by the host kernel.
if [ -d /dev/snd ]; then
    if [ -x /usr/local/lib/loa/audio.py ] && command -v python3 >/dev/null 2>&1; then
        python3 /usr/local/lib/loa/audio.py --xml-dir /tmp/loa-audio-xml >/tmp/loa-audio.log 2>&1 || true
    fi
fi
if [ -d /dev/snd ] && command -v pipewire >/dev/null 2>&1; then
    rm -f "$XDG_RUNTIME_DIR/pipewire-0" "$XDG_RUNTIME_DIR/pipewire-0-manager"
    as_user pipewire >/tmp/loa-pipewire.log 2>&1 &
    pw_wait=0
    while [ "$pw_wait" -lt 25 ] && [ ! -S "$XDG_RUNTIME_DIR/pipewire-0" ]; do
        sleep 0.1
        pw_wait=$((pw_wait + 1))
    done
    command -v wireplumber >/dev/null 2>&1 && as_user wireplumber >/tmp/loa-wireplumber.log 2>&1 &
    command -v pipewire-pulse >/dev/null 2>&1 && as_user pipewire-pulse >/tmp/loa-pipewire-pulse.log 2>&1 &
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
    if [ "$REQUESTED_RENDERER" != 'virpipe' ] && { [ "$REQUESTED_RENDERER" = 'pixman' ] || [ "${LIBGL_ALWAYS_SOFTWARE:-0}" = '1' ]; }; then
        EXTRA_DENIAL_ARGS="--software-rendering"
    fi
    echo "[LOA] Launching Denial WM (profile=$DENIAL_SHELL_PROFILE) directly on DRM/KMS via seatd..."
    as_user dbus-run-session -- denial-session --device ${LOA_DRM_DEVICE} --no-polkit-agent $EXTRA_DENIAL_ARGS
    return $?
}

launch_hyprland() {
    export SHELL=/bin/bash
    export XDG_CURRENT_DESKTOP=Hyprland
    export XDG_SESSION_TYPE=wayland
    export XDG_SESSION_DESKTOP=Hyprland
    export AQ_DRM_DEVICES="${LOA_DRM_DEVICE}"
    export AQ_NO_MODIFIERS=1
    if [ -f /usr/local/lib/libudev.so.1 ]; then
        export LD_PRELOAD="/usr/local/lib/libudev.so.1${LD_PRELOAD:+:$LD_PRELOAD}"
    fi
    if [ "${WLR_RENDERER:-}" = 'pixman' ] || [ "${LIBGL_ALWAYS_SOFTWARE:-0}" = '1' ]; then
        export WLR_RENDERER_ALLOW_SOFTWARE=1
    fi
    echo "[LOA] Launching Hyprland directly on DRM/KMS via seatd..."
    as_user dbus-run-session -- Hyprland
    return $?
}

PHOSH_BIN='/usr/libexec/phosh'
[ -x "$PHOSH_BIN" ] || PHOSH_BIN=$(command -v phosh || echo '/usr/libexec/phosh')

launch_phosh() {
    as_user dbus-run-session -- phoc -S $PHOC_CFG_FLAG -E "$PHOSH_BIN -U"
    return $?
}

launch_plasma_mobile() {
    command -v kwin_wayland >/dev/null 2>&1 || return 1
    command -v startplasmamobile >/dev/null 2>&1 || return 1
    export KWIN_DRM_DEVICES=${LOA_DRM_DEVICE}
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
    as_user dbus-run-session -- kwin_wayland --drm --xwayland --exit-with-session=startplasmamobile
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
    phosh)         launch_phosh ;;
    *)             echo "ERROR: Unknown desktop: $RESOLVED_DESKTOP" >&2; exit 1 ;;
esac
RC=$?

if [ "$RC" -ne 0 ] && [ "$RC" -ne 130 ] && [ "$RC" -ne 143 ] && [ "$RESOLVED_DESKTOP" = 'denial' ] && [ "${LIBGL_ALWAYS_SOFTWARE:-0}" != '1' ]; then
    echo "[LOA] Hardware-accelerated Denial WM failed (code $RC); retrying with --software-rendering..."
    unset GALLIUM_DRIVER VTEST_SOCKET_NAME
    export LIBGL_ALWAYS_SOFTWARE=1
    export GBM_ALWAYS_SOFTWARE=1
    export MESA_LOADER_DRIVER_OVERRIDE=kms_swrast
    if [ -x /usr/local/lib/loa/drm-reset.py ] && [ -e "${LOA_DRM_DEVICE:-/dev/dri/card0}" ]; then
        python3 /usr/local/lib/loa/drm-reset.py "${LOA_DRM_DEVICE:-/dev/dri/card0}" || true
    fi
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
            "$TARGET_SHELL" -l /tmp/loa-session.sh &
        SESSION_PID=$!
        wait "$SESSION_PID"
    elif command -v busybox >/dev/null 2>&1 && busybox chpst --help >/dev/null 2>&1; then
        busybox chpst -u 0:0:0,3003,3004 \
            chroot "$CHROOT_ROOT" /usr/bin/env -i PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin TMPDIR=/tmp HOME=/root \
            "$TARGET_SHELL" -l /tmp/loa-session.sh &
        SESSION_PID=$!
        wait "$SESSION_PID"
    else
        chroot "$CHROOT_ROOT" /usr/bin/env -i PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin TMPDIR=/tmp HOME=/root \
            "$TARGET_SHELL" -l /tmp/loa-session.sh &
        SESSION_PID=$!
        wait "$SESSION_PID"
    fi
}
