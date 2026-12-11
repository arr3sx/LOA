#!/system/bin/sh
# ============================================================================
#  LOA (Linux on Android) - Autonomous Universal DRM/KMS Launcher
#  Starts a Debian + Phosh Wayland session on rooted Android/AOSP devices
#  without device-specific builds or system modification.
# ============================================================================

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
CONF_FILE="$SCRIPT_DIR/device.conf"
LOG_FILE="/data/local/tmp/loa.log"

# ----------------------------------------------------------------------------
# 1. Load optional overrides (device.conf is strictly optional)
# ----------------------------------------------------------------------------
if [ -f "$CONF_FILE" ]; then
    . "$CONF_FILE"
fi

# ----------------------------------------------------------------------------
# 2. Verify root privileges
# ----------------------------------------------------------------------------
if [ "$(id -u 2>/dev/null)" -ne 0 ]; then
    echo "ERROR: Root access is required to run LOA." >&2
    exit 1
fi

case " $(id -G 2>/dev/null) " in
    *" 3003 "*) ;;
    *)
        if su -G 3003 -G 3004 0 -c "true" >/dev/null 2>&1; then
            exec su -G 3003 -G 3004 0 -c "exec \"$0\" $*"
        fi
        ;;
esac

# ----------------------------------------------------------------------------
# 3. Resolve Debian chroot root path
# ----------------------------------------------------------------------------
if [ -z "$DEBIAN_ROOT" ] || [ "$DEBIAN_ROOT" = "auto" ]; then
    if [ -d "/data/local/chroot/debian" ]; then
        DEBIAN_ROOT="/data/local/chroot/debian"
    elif [ -d "/data/local/debian" ]; then
        DEBIAN_ROOT="/data/local/debian"
    else
        echo "ERROR: Debian chroot not found at /data/local/chroot/debian or /data/local/debian." >&2
        exit 1
    fi
fi

if [ ! -d "$DEBIAN_ROOT/bin" ] && [ ! -d "$DEBIAN_ROOT/usr/bin" ]; then
    echo "ERROR: Invalid chroot root at $DEBIAN_ROOT" >&2
    exit 1
fi

# ----------------------------------------------------------------------------
# 4. Autonomous hardware and service detection
# ----------------------------------------------------------------------------
detect_composer_service() {
    if [ -n "$COMPOSER_SERVICE" ] && [ "$COMPOSER_SERVICE" != "auto" ]; then
        return
    fi

    svc=""
    # Prefer an actively running composer HAL service reported by init
    for line in $(getprop 2>/dev/null | grep -E '^\[init\.svc\..*(composer|hwcomposer).*\]: \[running\]'); do
        prop_name="${line#\[init.svc.}"
        prop_name="${prop_name%%\]:*}"
        if [ -n "$prop_name" ]; then
            svc="$prop_name"
            break
        fi
    done

    # Fallback: check stopped/restarting composer properties if not currently running
    if [ -z "$svc" ]; then
        prop_line=$(getprop 2>/dev/null | grep -E '^\[init\.svc\..*(composer|hwcomposer).*\]:' | head -n 1)
        if [ -n "$prop_line" ]; then
            svc="${prop_line#\[init.svc.}"
            svc="${svc%%\]:*}"
        fi
    fi

    if [ -n "$svc" ]; then
        COMPOSER_SERVICE="$svc"
    else
        COMPOSER_SERVICE="none"
    fi
}

detect_drm_output() {
    if [ -n "$DRM_OUTPUT" ] && [ "$DRM_OUTPUT" != "auto" ]; then
        return
    fi

    DRM_OUTPUT=""
    for status_file in /sys/class/drm/card*-*/status; do
        [ -r "$status_file" ] || continue
        state=$(cat "$status_file" 2>/dev/null)
        if [ "$state" = "connected" ]; then
            connector_dir="${status_file%/status}"
            connector_base="${connector_dir##*/}"
            # Strip cardN- prefix (e.g., card0-DSI-1 -> DSI-1)
            DRM_OUTPUT="${connector_base#card*-}"
            break
        fi
    done
}

ensure_backlight() {
    for bl in /sys/class/backlight/*; do
        [ -d "$bl" ] || continue
        [ -r "$bl/brightness" ] && [ -r "$bl/max_brightness" ] || continue
        cur=$(cat "$bl/brightness" 2>/dev/null)
        max=$(cat "$bl/max_brightness" 2>/dev/null)
        case "$cur:$max" in
            [0-9]*:[0-9]*)
                if [ "$cur" -eq 0 ] && [ "$max" -gt 0 ]; then
                    target=$((max / 2))
                    [ "$target" -lt 1 ] && target=1
                    echo "$target" > "$bl/brightness" 2>/dev/null || true
                fi
                ;;
        esac
    done
}

detect_touch_device() {
    if [ -n "$TOUCH_DEVICE_NAME" ] && [ "$TOUCH_DEVICE_NAME" != "auto" ]; then
        return
    fi

    TOUCH_DEVICE_NAME=""
    [ -r /proc/bus/input/devices ] || return

    # Look for an input device exposing ABS capabilities with multitouch/touchscreen hints
    current_name=""
    has_abs=0
    while IFS= read -r line; do
        case "$line" in
            N:\ Name=*)
                current_name="${line#N: Name=\"}"
                current_name="${current_name%\"}"
                has_abs=0
                ;;
            B:\ ABS=*)
                abs_mask="${line#B: ABS=}"
                if [ -n "$abs_mask" ] && [ "$abs_mask" != "0" ]; then
                    has_abs=1
                fi
                ;;
            "")
                if [ "$has_abs" -eq 1 ] && [ -n "$current_name" ]; then
                    case "$current_name" in
                        *touch*|*Touch*|*ts*|*fts*|*sec_touchscreen*|*goodix*|*synaptics*|*novatek*|*chipone*|*himax*|*focaltech*|*ilitek*)
                            TOUCH_DEVICE_NAME="$current_name"
                            break
                            ;;
                    esac
                fi
                current_name=""
                has_abs=0
                ;;
        esac
    done < /proc/bus/input/devices
}

detect_gpu_profile() {
    LOA_RENDERER="${LOA_RENDERER:-auto}"
    GPU_VENDOR="unknown"

    if [ -e /dev/kgsl-3d0 ]; then
        GPU_VENDOR="adreno"
    elif [ -e /dev/dri/renderD128 ]; then
        GPU_VENDOR="drm-render"
    elif [ -e /dev/mali0 ]; then
        GPU_VENDOR="mali"
    fi

    if [ "$LOA_RENDERER" != "auto" ]; then
        RESOLVED_RENDERER="$LOA_RENDERER"
        return
    fi

    case "$GPU_VENDOR" in
        adreno)
            # Prefer Vulkan (Turnip + Zink) when freedreno ICD is present; chroot validates ICD
            RESOLVED_RENDERER="vulkan"
            ;;
        drm-render)
            RESOLVED_RENDERER="gles2"
            ;;
        mali|*)
            # Stock Android Mali kernel drivers do not expose mainline DRM render nodes
            RESOLVED_RENDERER="pixman"
            ;;
    esac
}

detect_composer_service
detect_drm_output
detect_touch_device
detect_gpu_profile

SCREEN_TRANSFORM="${SCREEN_TRANSFORM:-normal}"
KILL_SYSTEM_SERVER="${KILL_SYSTEM_SERVER:-auto}"
LOA_WIFI_HANDOFF="${LOA_WIFI_HANDOFF:-0}"
ADDED_MAIN_RULE=0
WIFI_SVC=""

ensure_linux_network() {
    for iface in wlan0 eth0; do
        gw=$(ip route show table all 2>/dev/null | awk "/default via .* dev ${iface}/{print \$3; exit}")
        if [ -n "$gw" ]; then
            ip route replace default via "$gw" dev "$iface" onlink 2>/dev/null || \
            ip route replace default via "$gw" dev "$iface" 2>/dev/null || true
            break
        fi
    done

    if ! ip rule show 2>/dev/null | grep -q 'pref 9000:.*lookup main'; then
        if ip rule add pref 9000 from all lookup main 2>/dev/null; then
            ADDED_MAIN_RULE=1
        fi
    fi
}

setup_wifi_handoff() {
    [ "$LOA_WIFI_HANDOFF" = "1" ] || return
    for line in $(getprop 2>/dev/null | grep -E '^\[init\.svc\..*wpa_supplicant.*\]: \[running\]'); do
        WIFI_SVC="${line#\[init.svc.}"
        WIFI_SVC="${WIFI_SVC%%\]:*}"
        break
    done
    if [ -n "$WIFI_SVC" ]; then
        echo "[LOA] Handing off Wi-Fi control from $WIFI_SVC to chroot wpa_supplicant..."
        stop "$WIFI_SVC" 2>/dev/null || true
        sleep 1
    fi
}

echo "[LOA] Debian root     : $DEBIAN_ROOT"
echo "[LOA] Composer service: $COMPOSER_SERVICE"
echo "[LOA] DRM output      : ${DRM_OUTPUT:-auto/unspecified} (transform: $SCREEN_TRANSFORM)"
echo "[LOA] Touch device    : ${TOUCH_DEVICE_NAME:-auto/none}"
echo "[LOA] GPU profile     : $GPU_VENDOR -> renderer=$RESOLVED_RENDERER"

# ----------------------------------------------------------------------------
# 5. Mount required filesystems into the chroot
# ----------------------------------------------------------------------------
is_mounted() {
    grep -qs " $1 " /proc/mounts
}

is_mounted "$DEBIAN_ROOT" || mount --bind "$DEBIAN_ROOT" "$DEBIAN_ROOT"

mkdir -p \
    "$DEBIAN_ROOT/dev" \
    "$DEBIAN_ROOT/proc" \
    "$DEBIAN_ROOT/sys" \
    "$DEBIAN_ROOT/tmp" \
    "$DEBIAN_ROOT/run" \
    "$DEBIAN_ROOT/etc"

chmod 1777 "$DEBIAN_ROOT/tmp" 2>/dev/null || true

is_mounted "$DEBIAN_ROOT/proc" || mount -t proc proc "$DEBIAN_ROOT/proc"
is_mounted "$DEBIAN_ROOT/sys" || mount -t sysfs sysfs "$DEBIAN_ROOT/sys"
is_mounted "$DEBIAN_ROOT/dev" || mount -o bind /dev "$DEBIAN_ROOT/dev"

mkdir -p "$DEBIAN_ROOT/dev/pts" "$DEBIAN_ROOT/dev/shm"
if ! is_mounted "$DEBIAN_ROOT/dev/pts"; then
    mount -t devpts devpts "$DEBIAN_ROOT/dev/pts" -o newinstance,gid=5,mode=620,ptmxmode=0666 2>/dev/null || \
    mount -t devpts devpts "$DEBIAN_ROOT/dev/pts" -o gid=5,mode=620
fi
is_mounted "$DEBIAN_ROOT/dev/shm" || mount -t tmpfs -o rw,nosuid,nodev,mode=1777 tmpfs "$DEBIAN_ROOT/dev/shm"

if [ -d /dev/dri ] && ! is_mounted "$DEBIAN_ROOT/dev/dri"; then
    mkdir -p "$DEBIAN_ROOT/dev/dri"
    mount -o bind /dev/dri "$DEBIAN_ROOT/dev/dri"
fi

if [ -d /dev/input ] && ! is_mounted "$DEBIAN_ROOT/dev/input"; then
    mkdir -p "$DEBIAN_ROOT/dev/input"
    mount -o bind /dev/input "$DEBIAN_ROOT/dev/input"
fi

if [ ! -e "$DEBIAN_ROOT/dev/fb0" ] && [ -e /dev/graphics/fb0 ]; then
    ln -sf /dev/graphics/fb0 "$DEBIAN_ROOT/dev/fb0" 2>/dev/null || true
fi

if [ -L "$DEBIAN_ROOT/etc/hosts" ] || [ ! -s "$DEBIAN_ROOT/etc/hosts" ]; then
    rm -f "$DEBIAN_ROOT/etc/hosts"
    printf "127.0.0.1 localhost\n" > "$DEBIAN_ROOT/etc/hosts"
fi
if [ -L "$DEBIAN_ROOT/etc/resolv.conf" ] || [ ! -s "$DEBIAN_ROOT/etc/resolv.conf" ]; then
    rm -f "$DEBIAN_ROOT/etc/resolv.conf"
    printf "nameserver 1.1.1.1\nnameserver 8.8.8.8\n" > "$DEBIAN_ROOT/etc/resolv.conf"
fi

# ----------------------------------------------------------------------------
# 6. Android/AOSP graphics stack suspension & restoration trap
# ----------------------------------------------------------------------------
CLEANED_UP=0
cleanup() {
    [ "$CLEANED_UP" -eq 1 ] && return
    CLEANED_UP=1

    echo "[LOA] Cleaning up chroot session and restoring Android/AOSP display stack..."

    # Stop chroot display/session services so DRM master and input FDs are released
    for p in /proc/[0-9]*; do
        [ -r "$p/comm" ] || continue
        pname=$(cat "$p/comm" 2>/dev/null)
        case "$pname" in
            phosh|phoc|weston|Xorg|squeekboard|seatd|systemd-udevd|udevd|wpa_supplicant|dhcpcd)
                kill -TERM "${p##*/}" 2>/dev/null || true
                ;;
        esac
    done
    sleep 1
    for p in /proc/[0-9]*; do
        [ -r "$p/comm" ] || continue
        pname=$(cat "$p/comm" 2>/dev/null)
        case "$pname" in
            phosh|phoc|weston|Xorg|squeekboard|seatd|systemd-udevd|udevd|wpa_supplicant|dhcpcd)
                kill -KILL "${p##*/}" 2>/dev/null || true
                ;;
        esac
    done

    if [ "$ADDED_MAIN_RULE" -eq 1 ]; then
        ip rule del pref 9000 2>/dev/null || true
    fi

    if [ -n "$WIFI_SVC" ]; then
        start "$WIFI_SVC" 2>/dev/null || true
    fi

    # Restore fatal flags and bring Android/AOSP services back up
    setprop init.svc_debug.no_fatal.surfaceflinger false 2>/dev/null || true
    setprop init.svc_debug.no_fatal.zygote false 2>/dev/null || true
    setprop init.svc_debug.no_fatal.zygote_secondary false 2>/dev/null || true
    if [ "$COMPOSER_SERVICE" != "none" ]; then
        setprop "init.svc_debug.no_fatal.$COMPOSER_SERVICE" false 2>/dev/null || true
        start "$COMPOSER_SERVICE" 2>/dev/null || true
        sleep 2
    fi

    start surfaceflinger 2>/dev/null || true
    sleep 1
    start zygote 2>/dev/null || true
    start zygote_secondary 2>/dev/null || true
}

trap cleanup EXIT INT TERM

setprop init.svc_debug.no_fatal.surfaceflinger true
setprop init.svc_debug.no_fatal.zygote true
setprop init.svc_debug.no_fatal.zygote_secondary true
[ "$COMPOSER_SERVICE" != "none" ] && setprop "init.svc_debug.no_fatal.$COMPOSER_SERVICE" true

stop zygote
stop zygote_secondary 2>/dev/null || true
stop zygote64 2>/dev/null || true
sleep 2

if [ "$KILL_SYSTEM_SERVER" = "1" ] || [ "$KILL_SYSTEM_SERVER" = "auto" ]; then
    killed_ss=0
    for p in /proc/[0-9]*; do
        [ -r "$p/comm" ] || continue
        if [ "$(cat "$p/comm" 2>/dev/null)" = "system_server" ]; then
            if [ "$killed_ss" -eq 0 ]; then
                echo "[LOA] Terminating residual system_server process to release input devices..."
                killed_ss=1
            fi
            kill -9 "${p##*/}" 2>/dev/null || true
        fi
    done
    [ "$killed_ss" -eq 1 ] && sleep 1
fi

stop bootanim 2>/dev/null || true
stop surfaceflinger
sleep 2
if [ "$COMPOSER_SERVICE" != "none" ]; then
    stop "$COMPOSER_SERVICE"
    sleep 2
fi

ensure_backlight
ensure_linux_network
setup_wifi_handoff

# ----------------------------------------------------------------------------
# 7. Prepare touch calibration and Phosh output configuration inside chroot
# ----------------------------------------------------------------------------
if [ -n "$TOUCH_DEVICE_NAME" ] && [ -n "$CALIBRATION_MATRIX" ]; then
    mkdir -p "$DEBIAN_ROOT/etc/udev/hwdb.d"
    cat > "$DEBIAN_ROOT/etc/udev/hwdb.d/91-touch-transform.hwdb" << HWDBEOF
evdev:name:${TOUCH_DEVICE_NAME}:*
 LIBINPUT_CALIBRATION_MATRIX=${CALIBRATION_MATRIX}
HWDBEOF
    HWDB_CMD="systemd-hwdb update"
else
    if [ -f "$DEBIAN_ROOT/etc/udev/hwdb.d/91-touch-transform.hwdb" ]; then
        rm -f "$DEBIAN_ROOT/etc/udev/hwdb.d/91-touch-transform.hwdb"
        HWDB_CMD="systemd-hwdb update"
    else
        HWDB_CMD="true"
    fi
fi

PHOC_INI_HOST="$DEBIAN_ROOT/tmp/loa-phoc.ini"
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

# ----------------------------------------------------------------------------
# 8. Enter Debian chroot and launch Phosh
# ----------------------------------------------------------------------------
LOA_LOCK_ORIENTATION=0
[ -n "$DRM_OUTPUT" ] && [ "$SCREEN_TRANSFORM" != "normal" ] && LOA_LOCK_ORIENTATION=1

cat > "$DEBIAN_ROOT/tmp/loa-env.sh" << ENVEOF
HWDB_CMD='$HWDB_CMD'
REQUESTED_RENDERER='$RESOLVED_RENDERER'
GPU_VENDOR='$GPU_VENDOR'
LOA_WIFI_HANDOFF='$LOA_WIFI_HANDOFF'
PHOC_CFG_FLAG='$PHOC_CFG_FLAG'
LOA_LOCK_ORIENTATION='$LOA_LOCK_ORIENTATION'
LOA_DRM_OUTPUT='$DRM_OUTPUT'
LOA_SCREEN_TRANSFORM='$SCREEN_TRANSFORM'
ENVEOF

cat > "$DEBIAN_ROOT/tmp/loa-session.sh" << 'CHROOTEOF'
. /tmp/loa-env.sh

chmod 666 /dev/null 2>/dev/null || true
export SYSTEMD_IN_CHROOT=0
export SYSTEMD_IGNORE_CHROOT=1
eval "$HWDB_CMD"
mkdir -p /run/udev /tmp/runtime
chmod 700 /tmp/runtime

udev_running=0
for p in /proc/[0-9]*; do
    [ -r "$p/comm" ] || continue
    case "$(cat "$p/comm" 2>/dev/null)" in
        systemd-udevd|udevd) udev_running=1; break ;;
    esac
done
if [ "$udev_running" -eq 0 ]; then
    (/lib/systemd/systemd-udevd --daemon || /sbin/udevd --daemon) 2>/dev/null || true
    sleep 1
fi
udevadm trigger --subsystem-match=drm --action=add 2>/dev/null || true
udevadm trigger --subsystem-match=input --action=add 2>/dev/null || true
udevadm settle 2>/dev/null || sleep 1

export XDG_RUNTIME_DIR=/tmp/runtime
export TMPDIR=/tmp
export HOME=/root
export LANG=C.UTF-8

# Graphics engine configuration
unset MESA_LOADER_DRIVER_OVERRIDE
unset GALLIUM_DRIVER
unset VK_ICD_FILENAMES
unset LIBGL_ALWAYS_SOFTWARE
unset TU_DEBUG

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
        export MESA_VK_WSI_PRESENT_MODE=fifo
        export WLR_DRM_NO_MODIFIERS=1
        # wlroots Vulkan renderer requires matching DRM render node; GLES2 over Zink uses Turnip KGSL directly
        export WLR_RENDERER=gles2
    else
        echo '[LOA] Adreno KGSL-capable Turnip ICD not found; falling back to pixman.'
        export WLR_RENDERER=pixman
        export LIBGL_ALWAYS_SOFTWARE=1
    fi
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
seatd -g video -u root &
SEATD_PID=$!
sleep 1
export SEATD_SOCK=/run/seatd.sock

if [ "$LOA_WIFI_HANDOFF" = '1' ] && [ -f /etc/wpa_supplicant/wpa_supplicant.conf ] && command -v wpa_supplicant >/dev/null 2>&1; then
    ip link set wlan0 up 2>/dev/null || true
    wpa_supplicant -B -i wlan0 -c /etc/wpa_supplicant/wpa_supplicant.conf 2>/dev/null || true
    if command -v dhcpcd >/dev/null 2>&1; then
        dhcpcd -b wlan0 2>/dev/null || true
    fi
fi

PHOSH_BIN='/usr/libexec/phosh'
[ -x "$PHOSH_BIN" ] || PHOSH_BIN=$(command -v phosh || echo '/usr/libexec/phosh')

export LOA_LOCK_ORIENTATION
export LOA_DRM_OUTPUT
export LOA_SCREEN_TRANSFORM
export LOA_PHOC_CFG_FLAG="$PHOC_CFG_FLAG"
export LOA_PHOSH_BIN="$PHOSH_BIN"

launch_phosh() {
    dbus-run-session -- /bin/sh -c '
        phoc -S $LOA_PHOC_CFG_FLAG -E "$LOA_PHOSH_BIN -U" &
        PHOC_PID=$!
        (
            sleep 3
            if command -v gsettings >/dev/null 2>&1; then
                gsettings set org.gnome.desktop.session idle-delay 0 2>/dev/null || true
                gsettings set org.gnome.desktop.screensaver lock-enabled false 2>/dev/null || true
                gsettings set org.gnome.desktop.screensaver idle-activation-enabled false 2>/dev/null || true
                gsettings set org.gnome.settings-daemon.plugins.power sleep-inactive-ac-type "nothing" 2>/dev/null || true
                gsettings set org.gnome.settings-daemon.plugins.power sleep-inactive-battery-type "nothing" 2>/dev/null || true
                gsettings set org.gnome.settings-daemon.plugins.power power-button-action "nothing" 2>/dev/null || true
                if [ "${LOA_LOCK_ORIENTATION:-0}" = "1" ]; then
                    gsettings set org.gnome.settings-daemon.peripherals.touchscreen orientation-lock true 2>/dev/null || true
                fi
            fi

            # Guard against accidental panel DPMS blanking (power key) and inverted landscape toggle
            if [ -n "${LOA_DRM_OUTPUT:-}" ] && command -v wlr-randr >/dev/null 2>&1; then
                export WAYLAND_DISPLAY="${WAYLAND_DISPLAY:-wayland-0}"
                while kill -0 "$PHOC_PID" 2>/dev/null; do
                    out_info=$(wlr-randr 2>/dev/null | awk -v out="$LOA_DRM_OUTPUT" "
                        \$1 == out { in_out = 1; next }
                        in_out && /^[^ ]/ { in_out = 0 }
                        in_out && /Enabled:/ { print \"en=\" \$2 }
                        in_out && /Transform:/ { print \"tr=\" \$2 }
                    ")
                    case "$out_info" in
                        *en=no*)
                            wlr-randr --output "$LOA_DRM_OUTPUT" --on --transform "${LOA_SCREEN_TRANSFORM:-normal}" 2>/dev/null || true
                            for bl in /sys/class/backlight/*; do
                                [ -r "$bl/brightness" ] && [ -r "$bl/max_brightness" ] || continue
                                cur=$(cat "$bl/brightness" 2>/dev/null)
                                max=$(cat "$bl/max_brightness" 2>/dev/null)
                                if [ "${cur:-0}" -eq 0 ] 2>/dev/null && [ "${max:-0}" -gt 0 ] 2>/dev/null; then
                                    echo "$((max / 2))" > "$bl/brightness" 2>/dev/null || true
                                fi
                            done
                            ;;
                    esac
                    if [ "${LOA_SCREEN_TRANSFORM:-normal}" = "270" ]; then
                        case "$out_info" in
                            *tr=90*)
                                wlr-randr --output "$LOA_DRM_OUTPUT" --transform 270 2>/dev/null || true
                                ;;
                        esac
                    fi
                    sleep 1
                done
            fi
        ) &
        GUARD_PID=$!
        wait "$PHOC_PID"
        rc=$?
        kill "$GUARD_PID" 2>/dev/null || true
        return "$rc"
    '
}

launch_weston_nested_phosh() {
    backend="$1"
    shift
    rm -f /tmp/runtime/wayland-* 2>/dev/null || true
    echo "[LOA] Starting Weston ($backend) as outer compositor for Phosh..."
    weston --backend="$backend" --use-pixman --shell=kiosk-shell.so "$@" &
    WESTON_PID=$!
    outer_display=''
    for _i in 1 2 3 4 5 6 7 8 9 10; do
        for sock in /tmp/runtime/wayland-*; do
            if [ -S "$sock" ] && [ "${sock%.lock}" = "$sock" ]; then
                outer_display="${sock##*/}"
                break 2
            fi
        done
        kill -0 "$WESTON_PID" 2>/dev/null || return 1
        sleep 1
    done
    if [ -z "$outer_display" ]; then
        kill "$WESTON_PID" 2>/dev/null || true
        return 1
    fi
    WAYLAND_DISPLAY="$outer_display" WLR_BACKENDS=wayland WLR_RENDERER=pixman LIBGL_ALWAYS_SOFTWARE=1 \
        dbus-run-session -- phoc -S $PHOC_CFG_FLAG -E "$PHOSH_BIN -U"
    rc=$?
    kill "$WESTON_PID" 2>/dev/null || true
    wait "$WESTON_PID" 2>/dev/null || true
    return "$rc"
}

launch_xorg_nested_phosh() {
    fb_dev='/dev/fb0'
    [ -e /dev/graphics/fb0 ] && fb_dev='/dev/graphics/fb0'
    [ -e "$fb_dev" ] || return 1
    command -v Xorg >/dev/null 2>&1 || return 1

    echo "[LOA] Starting Xorg fbdev ($fb_dev) as outer display server for Phosh..."
    cat > /tmp/loa-xorg.conf << XORGEOF
Section "Device"
    Identifier "LOA_FB"
    Driver "fbdev"
    Option "fbdev" "$fb_dev"
EndSection

Section "Screen"
    Identifier "LOA_Screen"
    Device "LOA_FB"
    DefaultDepth 24
    DefaultFbBpp 32
    SubSection "Display"
        Depth 24
    EndSubSection
EndSection
XORGEOF

    x11_mode=''
    if [ -r /sys/class/graphics/fb0/modes ]; then
        x11_mode=$(head -n 1 /sys/class/graphics/fb0/modes 2>/dev/null | sed -n 's/.*:\([0-9]*x[0-9]*\).*/\1/p')
    fi
    cp /tmp/loa-phoc.ini /tmp/loa-phoc-x11.ini 2>/dev/null || true
    if [ -n "$x11_mode" ]; then
        printf "\n[output:X11-1]\nmode = %s\nscale = 2\n" "$x11_mode" >> /tmp/loa-phoc-x11.ini
    fi

    rm -f /tmp/.X0-lock /tmp/.X11-unix/X0 2>/dev/null || true
    Xorg :0 -nolisten tcp -noreset -config /tmp/loa-xorg.conf &
    XORG_PID=$!
    for _i in 1 2 3 4 5 6 7 8 9 10; do
        if [ -S /tmp/.X11-unix/X0 ]; then
            break
        fi
        kill -0 "$XORG_PID" 2>/dev/null || return 1
        sleep 1
    done
    if [ ! -S /tmp/.X11-unix/X0 ]; then
        kill "$XORG_PID" 2>/dev/null || true
        return 1
    fi

    DISPLAY=:0 WLR_BACKENDS=x11 WLR_RENDERER=pixman LIBGL_ALWAYS_SOFTWARE=1 \
        dbus-run-session -- phoc -S -C /tmp/loa-phoc-x11.ini -E "$PHOSH_BIN -U"
    rc=$?
    kill "$XORG_PID" 2>/dev/null || true
    wait "$XORG_PID" 2>/dev/null || true
    return "$rc"
}

launch_phosh
RC=$?
if [ "$RC" -ne 0 ] && [ "$RC" -lt 128 ] && [ "$WLR_RENDERER" = 'vulkan' ] && [ -n "$FREEDRENO_ICD" ]; then
    echo "[LOA] Vulkan renderer failed (code $RC); retrying with GLES2 over Zink (Turnip KGSL)..."
    export WLR_RENDERER=gles2
    export GALLIUM_DRIVER=zink
    export MESA_LOADER_DRIVER_OVERRIDE=zink
    launch_phosh
    RC=$?
fi

if [ "$RC" -ne 0 ] && [ "$RC" -lt 128 ] && [ "$WLR_RENDERER" != 'pixman' ]; then
    echo "[LOA] Primary renderer ($WLR_RENDERER) exited with code $RC; retrying with pixman fallback..."
    unset VK_ICD_FILENAMES VK_DRIVER_FILES TU_DEBUG GALLIUM_DRIVER MESA_LOADER_DRIVER_OVERRIDE MESA_VK_WSI_PRESENT_MODE WLR_DRM_NO_MODIFIERS
    export WLR_RENDERER=pixman
    export LIBGL_ALWAYS_SOFTWARE=1
    launch_phosh
    RC=$?
fi

if [ "$RC" -ne 0 ] && [ "$RC" -lt 128 ] && command -v weston >/dev/null 2>&1; then
    echo "[LOA] Direct DRM wlroots backend failed (code $RC); attempting Weston nested fallback..."
    unset VK_ICD_FILENAMES VK_DRIVER_FILES TU_DEBUG GALLIUM_DRIVER MESA_LOADER_DRIVER_OVERRIDE MESA_VK_WSI_PRESENT_MODE WLR_DRM_NO_MODIFIERS
    export WLR_RENDERER=pixman
    export LIBGL_ALWAYS_SOFTWARE=1
    launch_weston_nested_phosh drm-backend.so
    RC=$?
fi

if [ "$RC" -ne 0 ] && [ "$RC" -lt 128 ]; then
    echo "[LOA] Attempting Xorg fbdev nested fallback..."
    unset VK_ICD_FILENAMES VK_DRIVER_FILES TU_DEBUG GALLIUM_DRIVER MESA_LOADER_DRIVER_OVERRIDE MESA_VK_WSI_PRESENT_MODE WLR_DRM_NO_MODIFIERS
    export WLR_RENDERER=pixman
    export LIBGL_ALWAYS_SOFTWARE=1
    launch_xorg_nested_phosh
    RC=$?
fi

kill "$SEATD_PID" 2>/dev/null || true
CHROOTEOF

chmod 0755 "$DEBIAN_ROOT/tmp/loa-session.sh"

echo "[LOA] Launching Debian Phosh session (logs: $LOG_FILE)..."
if command -v setpriv >/dev/null 2>&1; then
    setpriv --reuid=0 --regid=0 --clear-groups --groups=0,3003,3004 \
        chroot "$DEBIAN_ROOT" /usr/bin/env -i PATH=/bin:/usr/bin:/sbin:/usr/sbin TMPDIR=/tmp HOME=/root \
        /bin/bash -l /tmp/loa-session.sh > "$LOG_FILE" 2>&1
elif command -v busybox >/dev/null 2>&1 && busybox chpst --help >/dev/null 2>&1; then
    busybox chpst -u 0:0:0,3003,3004 \
        chroot "$DEBIAN_ROOT" /usr/bin/env -i PATH=/bin:/usr/bin:/sbin:/usr/sbin TMPDIR=/tmp HOME=/root \
        /bin/bash -l /tmp/loa-session.sh > "$LOG_FILE" 2>&1
else
    chroot "$DEBIAN_ROOT" /usr/bin/env -i PATH=/bin:/usr/bin:/sbin:/usr/sbin TMPDIR=/tmp HOME=/root \
        /bin/bash -l /tmp/loa-session.sh > "$LOG_FILE" 2>&1
fi
