#!/system/bin/sh
# ============================================================================
#  LOA (Linux on Android) - Autonomous Universal DRM/KMS Launcher
#  Starts a Debian + KDE Plasma Mobile (or Phosh) Wayland session on rooted
#  Android/AOSP devices without device-specific builds or system modification.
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

PROBE_ONLY=0
if [ "$1" = "--probe" ] || [ "$1" = "-p" ]; then
    PROBE_ONLY=1
fi

if [ "$PROBE_ONLY" -eq 0 ] && command -v setenforce >/dev/null 2>&1; then
    setenforce 0 2>/dev/null || true
    # Prevent Android Rescue Party from rebooting the device when stopping zygote/surfaceflinger
    setprop persist.sys.disable_rescue true 2>/dev/null || true
fi

# ----------------------------------------------------------------------------
# 3. Resolve Linux chroot root path (Debian, Arch Linux, or custom)
# ----------------------------------------------------------------------------
if [ -z "$DEBIAN_ROOT" ] || [ "$DEBIAN_ROOT" = "auto" ]; then
    if [ -n "${LOA_DISTRO:-}" ] && [ -d "/data/local/chroot/$LOA_DISTRO" ]; then
        DEBIAN_ROOT="/data/local/chroot/$LOA_DISTRO"
    elif [ -d "/data/local/chroot/debian" ]; then
        DEBIAN_ROOT="/data/local/chroot/debian"
    elif [ -d "/data/local/chroot/archlinux" ]; then
        DEBIAN_ROOT="/data/local/chroot/archlinux"
    elif [ -d "/data/local/debian" ]; then
        DEBIAN_ROOT="/data/local/debian"
    elif [ "$PROBE_ONLY" -eq 1 ]; then
        DEBIAN_ROOT="not installed"
    else
        echo "ERROR: Debian chroot not found at /data/local/chroot/debian or /data/local/debian." >&2
        exit 1
    fi
fi

if [ "$PROBE_ONLY" -eq 0 ] && [ ! -d "$DEBIAN_ROOT/bin" ] && [ ! -d "$DEBIAN_ROOT/usr/bin" ]; then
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
    MALI_DDK_VER=""
    DISPLAY_BACKEND="none"

    if [ -e /dev/dri/card0 ]; then
        DISPLAY_BACKEND="drm-kms"
    elif [ -e /dev/fb0 ] || [ -e /dev/graphics/fb0 ]; then
        DISPLAY_BACKEND="fbdev"
    fi

    if [ -e /dev/kgsl-3d0 ]; then
        GPU_VENDOR="adreno"
    elif [ -e /dev/mali0 ]; then
        GPU_VENDOR="mali"
        if [ -r /vendor/lib64/egl/libGLES_mali.so ] && command -v strings >/dev/null 2>&1; then
            MALI_DDK_VER=$(strings /vendor/lib64/egl/libGLES_mali.so 2>/dev/null | grep -oE 'r[0-9]+p[0-9]+-[0-9a-zA-Z]+' | head -n 1)
        fi
    elif [ -e /dev/dri/renderD128 ]; then
        GPU_VENDOR="drm-render"
    fi

    VIRGL_SERVER_BIN=""
    VIRGL_LIB_DIR=""
    for vbin in \
        /data/local/tmp/loa-virgl/libexec/virglrenderer/virgl_test_server \
        /data/local/tmp/virgl_test_server_android \
        /data/local/bin/virgl_test_server_android \
        /data/data/com.termux/files/usr/bin/virgl_test_server_android; do
        if [ -x "$vbin" ]; then
            VIRGL_SERVER_BIN="$vbin"
            if [ "$vbin" = "/data/local/tmp/loa-virgl/libexec/virglrenderer/virgl_test_server" ]; then
                VIRGL_LIB_DIR="/data/local/tmp/loa-virgl/lib:/data/local/tmp/loa-virgl/libexec/virglrenderer:/data/local/tmp/loa-virgl/opt/angle-android/vulkan"
            fi
            break
        fi
    done

    HAS_LIBMALI=0
    if [ -n "$DEBIAN_ROOT" ] && [ -f "$DEBIAN_ROOT/usr/local/lib/loa-mali/libmali.so" ]; then
        HAS_LIBMALI=1
    fi

    if [ "$LOA_RENDERER" != "auto" ]; then
        RESOLVED_RENDERER="$LOA_RENDERER"
    else
        case "$GPU_VENDOR" in
            adreno)
                # Priority 1: Official Mesa Turnip KGSL + Zink (chroot validates KGSL ICD)
                RESOLVED_RENDERER="vulkan"
                ;;
            drm-render)
                # Priority 1: Official mainline Mesa GBM/GLES2 (Panfrost/Panthor/Freedreno/Lima)
                RESOLVED_RENDERER="gles2"
                ;;
            mali)
                if [ "$HAS_LIBMALI" -eq 1 ]; then
                    # Priority 2: Official ARM libmali (GBM/Wayland) matching kernel mali_kbase
                    RESOLVED_RENDERER="libmali"
                elif [ -n "$VIRGL_SERVER_BIN" ]; then
                    # Priority 3: Android Bionic virgl_test_server_android -> Mesa virpipe
                    RESOLVED_RENDERER="virpipe"
                else
                    # Priority 4: Software fallback
                    RESOLVED_RENDERER="pixman"
                fi
                ;;
            *)
                if [ -n "$VIRGL_SERVER_BIN" ]; then
                    RESOLVED_RENDERER="virpipe"
                else
                    RESOLVED_RENDERER="pixman"
                fi
                ;;
        esac
    fi

    case "$DISPLAY_BACKEND:$GPU_VENDOR:$RESOLVED_RENDERER" in
        drm-kms:adreno:vulkan|drm-kms:adreno:gles2)
            SELECTED_METHOD="DRM/KMS + Official Mesa Turnip KGSL + Zink (hardware accelerated)"
            ;;
        drm-kms:drm-render:gles2)
            SELECTED_METHOD="DRM/KMS + Official Mainline Mesa GBM/GLES2 (hardware accelerated)"
            ;;
        drm-kms:mali:libmali)
            SELECTED_METHOD="DRM/KMS + Official ARM libmali GBM/Wayland (Mali ${MALI_DDK_VER:-mali_kbase})"
            ;;
        drm-kms:*:virpipe)
            SELECTED_METHOD="DRM/KMS + virgl_test_server_android -> Mesa virpipe (Mali ${MALI_DDK_VER:-GPU} accelerated)"
            ;;
        drm-kms:mali:*)
            SELECTED_METHOD="DRM/KMS + pixman CPU rendering (Mali ${MALI_DDK_VER:-mali_kbase}; install virgl_test_server_android for virpipe)"
            ;;
        drm-kms:*)
            SELECTED_METHOD="DRM/KMS + $RESOLVED_RENDERER"
            ;;
        fbdev:*)
            SELECTED_METHOD="Framebuffer (fbdev) nested Weston/Xorg (no DRM/KMS detected)"
            ;;
        *)
            SELECTED_METHOD="Unsupported display backend (neither /dev/dri/card0 nor /dev/fb0 found)"
            ;;
    esac
}

detect_composer_service
detect_drm_output
detect_touch_device
detect_gpu_profile

SCREEN_TRANSFORM="${SCREEN_TRANSFORM:-normal}"
LOA_DESKTOP="${LOA_DESKTOP:-auto}"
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
echo "[LOA] Display backend : $DISPLAY_BACKEND"
echo "[LOA] Composer service: $COMPOSER_SERVICE"
echo "[LOA] DRM output      : ${DRM_OUTPUT:-auto/unspecified} (transform: $SCREEN_TRANSFORM)"
echo "[LOA] Touch device    : ${TOUCH_DEVICE_NAME:-auto/none}"
echo "[LOA] GPU profile     : $GPU_VENDOR -> renderer=$RESOLVED_RENDERER"
echo "[LOA] Desktop session : $LOA_DESKTOP"
echo "[LOA] Selected method : $SELECTED_METHOD"

if [ "$PROBE_ONLY" -eq 1 ]; then
    exit 0
fi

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

[ -e "$DEBIAN_ROOT/proc/self" ] || mount -t proc proc "$DEBIAN_ROOT/proc" || mount -o bind /proc "$DEBIAN_ROOT/proc"
[ -d "$DEBIAN_ROOT/sys/class" ] || mount -t sysfs sysfs "$DEBIAN_ROOT/sys" || mount -o bind /sys "$DEBIAN_ROOT/sys"
[ -c "$DEBIAN_ROOT/dev/null" ] || mount -o bind /dev "$DEBIAN_ROOT/dev"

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
            deniald|denial-session|Hyprland|waybar|kitty|kwin_wayland|startplasmamobile|plasmashell|phosh|phoc|weston|Xorg|squeekboard|maliit-keyboard|seatd|systemd-udevd|udevd|wpa_supplicant|dhcpcd)
                kill -TERM "${p##*/}" 2>/dev/null || true
                ;;
        esac
    done
    sleep 1
    for p in /proc/[0-9]*; do
        [ -r "$p/comm" ] || continue
        pname=$(cat "$p/comm" 2>/dev/null)
        case "$pname" in
            deniald|denial-session|Hyprland|waybar|kitty|kwin_wayland|startplasmamobile|plasmashell|phosh|phoc|weston|Xorg|squeekboard|maliit-keyboard|seatd|systemd-udevd|udevd|wpa_supplicant|dhcpcd)
                kill -KILL "${p##*/}" 2>/dev/null || true
                ;;
        esac
    done

    if [ -n "${VIRGL_PID:-}" ]; then
        kill "$VIRGL_PID" 2>/dev/null || true
    fi
    rm -f "$DEBIAN_ROOT/tmp/.virgl_test" 2>/dev/null || true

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

VIRGL_PID=""
if [ "$RESOLVED_RENDERER" = "virpipe" ] && [ -n "$VIRGL_SERVER_BIN" ]; then
    rm -f "$DEBIAN_ROOT/tmp/.virgl_test" 2>/dev/null || true
    echo "[LOA] Starting Android Bionic GPU server ($VIRGL_SERVER_BIN) for Mesa virpipe..."
    if [ -n "$VIRGL_LIB_DIR" ]; then
        LD_LIBRARY_PATH="$VIRGL_LIB_DIR" "$VIRGL_SERVER_BIN" --use-gles --use-egl-surfaceless --socket-path "$DEBIAN_ROOT/tmp/.virgl_test" >/data/local/tmp/loa-virgl.log 2>&1 &
    else
        "$VIRGL_SERVER_BIN" --use-gles --use-egl-surfaceless --socket-path "$DEBIAN_ROOT/tmp/.virgl_test" >/data/local/tmp/loa-virgl.log 2>&1 &
    fi
    VIRGL_PID=$!
    sleep 1
    chmod 666 "$DEBIAN_ROOT/tmp/.virgl_test" 2>/dev/null || true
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
LOA_DESKTOP='$LOA_DESKTOP'
DENIAL_SHELL_PROFILE='${DENIAL_SHELL_PROFILE:-desktop}'
LOA_TOUCH_DEVICE='$TOUCH_DEVICE_NAME'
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

# Start system D-Bus + NetworkManager (for Denial Settings Wi-Fi & desktop portals)
if command -v dbus-daemon >/dev/null 2>&1; then
    [ -f /usr/share/dbus-1/system.conf ] && sed -i '/<user>/d' /usr/share/dbus-1/system.conf 2>/dev/null || true
    mkdir -p /run/dbus
    rm -f /run/dbus/pid
    dbus-daemon --system --fork 2>/dev/null || true
    if [ -x /usr/local/bin/loa-logind-backlight.py ]; then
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
        export MESA_VK_WSI_PRESENT_MODE=mailbox
        export WLR_DRM_NO_MODIFIERS=1
        # wlroots Vulkan renderer requires matching DRM render node; GLES2 over Zink uses Turnip KGSL directly
        export WLR_RENDERER=gles2
    else
        echo '[LOA] Adreno KGSL-capable Turnip ICD not found; falling back to pixman.'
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

if [ "$LOA_WIFI_HANDOFF" = '1' ] && [ -f /etc/wpa_supplicant/wpa_supplicant.conf ] && command -v wpa_supplicant >/dev/null 2>&1; then
    ip addr flush dev wlan0 2>/dev/null || true
    ip link set wlan0 up 2>/dev/null || true
    wpa_supplicant -B -i wlan0 -c /etc/wpa_supplicant/wpa_supplicant.conf 2>/dev/null || true
    if command -v dhcpcd >/dev/null 2>&1; then
        dhcpcd -b wlan0 2>/dev/null || true
    fi
fi

# Ensure root has a default unlock PIN (1234) if its shadow password is locked
if [ -r /etc/shadow ]; then
    root_hash=$(awk -F: '$1 == "root" {print $2; exit}' /etc/shadow 2>/dev/null)
    case "$root_hash" in
        ""|"!"|"*"|!*|[*]*)
            echo "root:1234" | chpasswd 2>/dev/null || true
            ;;
    esac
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
        rm -f /tmp/loa-phoc-stuck 2>/dev/null || true
        phoc -S $LOA_PHOC_CFG_FLAG -E "$LOA_PHOSH_BIN -U" &
        PHOC_PID=$!
        (
            sleep 4
            # Watchdog: if wlroots/phoc is stuck in a swapchain/PRIME loop (e.g. sprd-drm), fall back to Weston
            if command -v wlr-randr >/dev/null 2>&1; then
                export WAYLAND_DISPLAY="${WAYLAND_DISPLAY:-wayland-0}"
                if ! timeout 3 wlr-randr >/dev/null 2>&1; then
                    echo "[LOA] phoc Wayland output unresponsive (DRM dumb/PRIME unsupported); switching to Weston DRM fallback..."
                    touch /tmp/loa-phoc-stuck
                    kill -TERM "$PHOC_PID" 2>/dev/null || true
                    exit 0
                fi
            fi
            if command -v gsettings >/dev/null 2>&1; then
                gsettings set org.gnome.desktop.session idle-delay 0 2>/dev/null || true
                gsettings set org.gnome.desktop.screensaver lock-enabled false 2>/dev/null || true
                gsettings set org.gnome.desktop.screensaver idle-activation-enabled false 2>/dev/null || true
                gsettings set org.gnome.settings-daemon.plugins.power sleep-inactive-ac-type "nothing" 2>/dev/null || true
                gsettings set org.gnome.settings-daemon.plugins.power sleep-inactive-battery-type "nothing" 2>/dev/null || true
                if [ "${LOA_LOCK_ORIENTATION:-0}" = "1" ]; then
                    gsettings set org.gnome.settings-daemon.peripherals.touchscreen orientation-lock true 2>/dev/null || true
                fi
            fi

            # Expose backlight control to Linux and ensure display is not stuck dim (e.g. 1/365)
            for bl in /sys/class/backlight/*; do
                [ -r "$bl/brightness" ] && [ -r "$bl/max_brightness" ] || continue
                chmod 666 "$bl/brightness" 2>/dev/null || true
                cur=$(cat "$bl/brightness" 2>/dev/null)
                max=$(cat "$bl/max_brightness" 2>/dev/null)
                if [ "${max:-0}" -gt 0 ] 2>/dev/null && [ "${cur:-0}" -lt "$((max / 5))" ] 2>/dev/null; then
                    echo "$((max / 2))" > "$bl/brightness" 2>/dev/null || true
                fi
            done

            # Apply configured transform once after startup so saved dconf state cannot flip it
            if [ -n "${LOA_DRM_OUTPUT:-}" ] && [ "${LOA_SCREEN_TRANSFORM:-normal}" != "normal" ] && command -v wlr-randr >/dev/null 2>&1; then
                export WAYLAND_DISPLAY="${WAYLAND_DISPLAY:-wayland-0}"
                wlr-randr --output "$LOA_DRM_OUTPUT" --transform "$LOA_SCREEN_TRANSFORM" 2>/dev/null || true
            fi

            # Power-key wake listener: wakes panel on KEY_POWER when display is off (no logind needed)
            if [ -n "${LOA_DRM_OUTPUT:-}" ] && command -v evtest >/dev/null 2>&1 && command -v wlr-randr >/dev/null 2>&1; then
                export WAYLAND_DISPLAY="${WAYLAND_DISPLAY:-wayland-0}"
                pwr_devs=$(awk "
                    /^N: Name=/ { match_pwr = (\$0 ~ /qpnp_pon|pm8941_pwrkey|gpio-keys|gpio_keys|pwrkey|power/) }
                    /^H: Handlers=/ && match_pwr {
                        for (i=1; i<=NF; i++) if (\$i ~ /^event[0-9]+$/) print \"/dev/input/\" \$i
                        match_pwr = 0
                    }
                " /proc/bus/input/devices 2>/dev/null)
                for pdev in $pwr_devs; do
                    [ -r "$pdev" ] || continue
                    (
                        evtest "$pdev" 2>/dev/null | while IFS= read -r evline; do
                            case "$evline" in
                                *"(KEY_POWER), value 1"*)
                                    sleep 0.4
                                    en_state=$(wlr-randr 2>/dev/null | awk -v out="$LOA_DRM_OUTPUT" "
                                        \$1 == out { in_out = 1; next }
                                        in_out && /^[^ ]/ { in_out = 0 }
                                        in_out && /Enabled:/ { print \$2; exit }
                                    ")
                                    if [ "$en_state" = "no" ]; then
                                        wlr-randr --output "$LOA_DRM_OUTPUT" --on --transform "${LOA_SCREEN_TRANSFORM:-normal}" 2>/dev/null || true
                                        for bl in /sys/class/backlight/*; do
                                            [ -r "$bl/brightness" ] && [ -r "$bl/max_brightness" ] || continue
                                            cur=$(cat "$bl/brightness" 2>/dev/null)
                                            max=$(cat "$bl/max_brightness" 2>/dev/null)
                                            if [ "${max:-0}" -gt 0 ] 2>/dev/null && [ "${cur:-0}" -lt "$((max / 5))" ] 2>/dev/null; then
                                                echo "$((max / 2))" > "$bl/brightness" 2>/dev/null || true
                                            fi
                                        done
                                    fi
                                    ;;
                            esac
                        done
                    ) &
                done
            fi

            # Correct inverted landscape when Phosh top-bar toggle picks opposite 90/270 (only while enabled)
            if [ -n "${LOA_DRM_OUTPUT:-}" ] && command -v wlr-randr >/dev/null 2>&1; then
                export WAYLAND_DISPLAY="${WAYLAND_DISPLAY:-wayland-0}"
                wrong_tr=""
                [ "${LOA_SCREEN_TRANSFORM:-normal}" = "90" ] && wrong_tr="270"
                [ "${LOA_SCREEN_TRANSFORM:-normal}" = "270" ] && wrong_tr="90"
                if [ -n "$wrong_tr" ]; then
                    while kill -0 "$PHOC_PID" 2>/dev/null; do
                        out_info=$(wlr-randr 2>/dev/null | awk -v out="$LOA_DRM_OUTPUT" "
                            \$1 == out { in_out = 1; next }
                            in_out && /^[^ ]/ { in_out = 0 }
                            in_out && /Enabled:/ { print \"en=\" \$2 }
                            in_out && /Transform:/ { print \"tr=\" \$2 }
                        ")
                        case "$out_info" in
                            *en=yes*tr=${wrong_tr}*|*tr=${wrong_tr}*en=yes*)
                                wlr-randr --output "$LOA_DRM_OUTPUT" --transform "$LOA_SCREEN_TRANSFORM" 2>/dev/null || true
                                ;;
                        esac
                        sleep 1
                    done
                else
                    wait
                fi
            else
                wait
            fi
        ) &
        GUARD_PID=$!
        wait "$PHOC_PID"
        rc=$?
        kill "$GUARD_PID" 2>/dev/null || true
        pkill -P "$GUARD_PID" 2>/dev/null || true
        if [ -f /tmp/loa-phoc-stuck ]; then
            rm -f /tmp/loa-phoc-stuck
            return 1
        fi
        return "$rc"
    '
}

launch_weston_nested_phosh() {
    backend="$1"
    shift
    rm -f /tmp/runtime/wayland-* /tmp/runtime/weston-* 2>/dev/null || true
    echo "[LOA] Starting Weston ($backend) as outer compositor for Phosh..."
    weston --backend="$backend" --use-pixman --socket=weston-0 --shell=kiosk-shell.so "$@" &
    WESTON_PID=$!
    outer_display=''
    for _i in 1 2 3 4 5 6 7 8 9 10; do
        if [ -S /tmp/runtime/weston-0 ]; then
            outer_display='weston-0'
            break
        fi
        kill -0 "$WESTON_PID" 2>/dev/null || return 1
        sleep 1
    done
    if [ -z "$outer_display" ]; then
        kill "$WESTON_PID" 2>/dev/null || true
        return 1
    fi
    t_start=$(date +%s 2>/dev/null || echo 0)
    WAYLAND_DISPLAY="$outer_display" WLR_BACKENDS=wayland WLR_RENDERER=pixman LIBGL_ALWAYS_SOFTWARE=1 \
        dbus-run-session -- phoc -E "$PHOSH_BIN -U"
    rc=$?
    t_end=$(date +%s 2>/dev/null || echo 0)
    kill "$WESTON_PID" 2>/dev/null || true
    wait "$WESTON_PID" 2>/dev/null || true
    if [ "$rc" -eq 0 ] && [ "$((t_end - t_start))" -lt 5 ]; then
        rc=1
    fi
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

launch_plasma_mobile() {
    command -v kwin_wayland >/dev/null 2>&1 || return 1
    command -v startplasmamobile >/dev/null 2>&1 || return 1

    # Expose backlight control to Linux and ensure display is not stuck dim
    for bl in /sys/class/backlight/*; do
        [ -r "$bl/brightness" ] && [ -r "$bl/max_brightness" ] || continue
        chmod 666 "$bl/brightness" 2>/dev/null || true
        cur=$(cat "$bl/brightness" 2>/dev/null)
        max=$(cat "$bl/max_brightness" 2>/dev/null)
        if [ "${max:-0}" -gt 0 ] 2>/dev/null && [ "${cur:-0}" -lt "$((max / 5))" ] 2>/dev/null; then
            echo "$((max / 2))" > "$bl/brightness" 2>/dev/null || true
        fi
    done

    export KWIN_DRM_DEVICES=/dev/dri/card0
    export QT_QPA_PLATFORM=wayland
    export XDG_SESSION_TYPE=wayland
    export XDG_CURRENT_DESKTOP=KDE
    export XDG_DATA_DIRS=/usr/local/share:/usr/share
    export PLASMA_USE_QT_SCALING=1
    export QT_IM_MODULE=maliit

    # Override /usr/lib/pam.d/kde (which blocks root via "user != root") using Debian @include syntax
    cat > /etc/pam.d/kde << 'PAMEOF'
#%PAM-1.0
@include common-auth
@include common-account
@include common-session
PAMEOF

    # Disable ksplashqml (can stall waiting for systemd-user D-Bus signal in chroot)
    mkdir -p /root/.config
    cat > /root/.config/ksplashrc << 'KSPLEOF'
[KSplash]
Engine=none
Theme=None
KSPLEOF

    # Configure Breeze icon theme and Maliit virtual keyboard for KWin Wayland
    if ! grep -q '^Theme=' /root/.config/kdeglobals 2>/dev/null; then
        cat >> /root/.config/kdeglobals << 'ICONEOF'

[Icons]
Theme=breeze
ICONEOF
    fi
    if command -v maliit-keyboard >/dev/null 2>&1; then
        cat > /usr/share/applications/com.github.maliit.keyboard.desktop << 'MDEOF'
[Desktop Entry]
Type=Application
Name=Maliit Keyboard
Exec=env -u GALLIUM_DRIVER -u VTEST_SOCKET_NAME QT_QUICK_BACKEND=software /usr/bin/maliit-keyboard
NoDisplay=true
MDEOF
        if ! grep -q '^InputMethod=' /root/.config/kwinrc 2>/dev/null; then
            cat >> /root/.config/kwinrc << 'KBDEOF'

[Wayland]
InputMethod=/usr/share/applications/com.github.maliit.keyboard.desktop
VirtualKeyboardEnabled=true
KBDEOF
        fi
    fi
    if [ ! -e /etc/xdg/menus/applications.menu ]; then
        mkdir -p /etc/xdg/menus
        if [ -f /etc/xdg/menus/plasma-applications.menu ]; then
            ln -sf /etc/xdg/menus/plasma-applications.menu /etc/xdg/menus/applications.menu
        else
            cat > /etc/xdg/menus/applications.menu << 'MENUEOF'
<!DOCTYPE Menu PUBLIC "-//freedesktop//DTD Menu 1.0//EN"
 "http://www.freedesktop.org/standards/menu-spec/1.0/menu.dtd">
<Menu>
  <Name>Applications</Name>
  <DefaultAppDirs/>
  <DefaultDirectoryDirs/>
  <Include><All/></Include>
</Menu>
MENUEOF
        fi
    fi
    command -v kbuildsycoca6 >/dev/null 2>&1 && XDG_DATA_DIRS=/usr/local/share:/usr/share kbuildsycoca6 --noincremental >/dev/null 2>&1 || true

    if [ "$WLR_RENDERER" = 'pixman' ] && [ "$REQUESTED_RENDERER" != 'virpipe' ]; then
        export KWIN_COMPOSE=Q
    else
        export KWIN_COMPOSE=O2ES
    fi
    if [ "$REQUESTED_RENDERER" = 'virpipe' ]; then
        export QT_QUICK_BACKEND=software
    fi

    echo "[LOA] Starting KDE Plasma Mobile (KWin Wayland DRM, KWIN_COMPOSE=$KWIN_COMPOSE)..."
    dbus-run-session -- kwin_wayland --drm --xwayland --exit-with-session=startplasmamobile
    rc=$?
    if [ "$rc" -ne 0 ] && [ "$rc" -lt 128 ] && command -v weston >/dev/null 2>&1; then
        echo "[LOA] Direct KWin DRM failed (code $rc; logind unavailable); launching KWin + Plasma Mobile inside Weston DRM (KWIN_COMPOSE=$KWIN_COMPOSE)..."
        rm -f /tmp/runtime/wayland-* /tmp/runtime/weston-* /tmp/loa-weston.ini 2>/dev/null || true
        weston_cfg_flag=""
        if [ -n "${LOA_DRM_OUTPUT:-}" ] && [ "${LOA_SCREEN_TRANSFORM:-normal}" != "normal" ]; then
            cat > /tmp/loa-weston.ini << WCFGEOF
[output]
name=${LOA_DRM_OUTPUT}
transform=rotate-${LOA_SCREEN_TRANSFORM}
WCFGEOF
            weston_cfg_flag="--config=/tmp/loa-weston.ini"
        fi
        if [ "$GPU_VENDOR" = 'adreno' ]; then
            weston $weston_cfg_flag --backend=drm-backend.so --use-pixman --socket=weston-0 --shell=kiosk-shell.so &
        else
            WESTON_DISABLE_ATOMIC=1 weston $weston_cfg_flag --backend=drm-backend.so --use-pixman --socket=weston-0 --shell=kiosk-shell.so &
        fi
        WPID=$!
        for _i in 1 2 3 4 5 6 7 8 9 10; do
            [ -S /tmp/runtime/weston-0 ] && break
            kill -0 "$WPID" 2>/dev/null || break
            sleep 1
        done
        if [ -S /tmp/runtime/weston-0 ]; then
            WAYLAND_DISPLAY=weston-0 dbus-run-session -- /bin/sh -c '
                startplasmamobile &
                SP_PID=$!
                (
                    for _w in 1 2 3 4 5 6 7 8 9 10 11 12; do
                        [ -S /tmp/runtime/wayland-0 ] && break
                        sleep 1
                    done
                    sleep 2
                    if ! pgrep -x plasmashell >/dev/null 2>&1; then
                        [ -x /usr/lib/aarch64-linux-gnu/libexec/kactivitymanagerd ] && \
                            /usr/lib/aarch64-linux-gnu/libexec/kactivitymanagerd >/tmp/kamd.log 2>&1 &
                        sleep 1
                        env -u GALLIUM_DRIVER -u VTEST_SOCKET_NAME WAYLAND_DISPLAY=wayland-0 QT_QUICK_BACKEND=software PLASMA_PLATFORM=phone:handset QT_QUICK_CONTROLS_MOBILE=true \
                            plasmashell -p org.kde.plasma.mobileshell >/tmp/plasmashell.log 2>&1 &
                    fi
                ) &
                wait "$SP_PID"
            '
            rc=$?
            if [ "$rc" -ne 0 ] && [ "$rc" -lt 128 ] && [ "$KWIN_COMPOSE" != 'Q' ]; then
                echo "[LOA] KWin OpenGL ES failed (code $rc); retrying with QPainter (KWIN_COMPOSE=Q)..."
                export KWIN_COMPOSE=Q
                WAYLAND_DISPLAY=weston-0 dbus-run-session -- /bin/sh -c '
                    startplasmamobile &
                    SP_PID=$!
                    (
                        for _w in 1 2 3 4 5 6 7 8 9 10 11 12; do
                            [ -S /tmp/runtime/wayland-0 ] && break
                            sleep 1
                        done
                        sleep 2
                        if ! pgrep -x plasmashell >/dev/null 2>&1; then
                            WAYLAND_DISPLAY=wayland-0 PLASMA_PLATFORM=phone:handset QT_QUICK_CONTROLS_MOBILE=true \
                                plasmashell -p org.kde.plasma.mobileshell >/tmp/plasmashell.log 2>&1 &
                        fi
                    ) &
                    wait "$SP_PID"
                '
                rc=$?
            fi
            kill "$WPID" 2>/dev/null || true
            wait "$WPID" 2>/dev/null || true
        else
            kill "$WPID" 2>/dev/null || true
            wait "$WPID" 2>/dev/null || true
            if command -v labwc >/dev/null 2>&1; then
                echo "[LOA] Weston DRM unavailable; running single-compositor labwc + KDE Plasma Mobile shell..."
                mkdir -p /root/.config/labwc
                cat > /root/.config/labwc/rc.xml << LABRCEOF
<?xml version="1.0"?>
<labwc_config>
  <touch deviceName="${LOA_TOUCH_DEVICE:-}" mapToOutput="${LOA_DRM_OUTPUT:-DSI-1}" mouseEmulation="yes"/>
</labwc_config>
LABRCEOF
                dbus-run-session -- labwc -s "/bin/sh -c '[ -n \"${LOA_DRM_OUTPUT:-}\" ] && [ \"${LOA_SCREEN_TRANSFORM:-normal}\" != \"normal\" ] && wlr-randr --output \"$LOA_DRM_OUTPUT\" --transform \"$LOA_SCREEN_TRANSFORM\" 2>/dev/null || true; [ -x /usr/lib/aarch64-linux-gnu/libexec/kactivitymanagerd ] && /usr/lib/aarch64-linux-gnu/libexec/kactivitymanagerd >/tmp/kamd.log 2>&1 & sleep 1; PLASMA_PLATFORM=phone:handset QT_QUICK_CONTROLS_MOBILE=true plasmashell -p org.kde.plasma.mobileshell >/tmp/plasmashell.log 2>&1'"
                rc=$?
            fi
        fi
    fi
    return "$rc"
}

launch_denial() {
    export SHELL=/bin/bash
    export XDG_CURRENT_DESKTOP=Denial
    export XDG_SESSION_TYPE=wayland
    export XDG_SESSION_DESKTOP=denial
    if [ -z "${DENIAL_SHELL_PROFILE:-}" ] || [ "${DENIAL_SHELL_PROFILE:-}" = 'auto' ]; then
        case "${SCREEN_TRANSFORM:-normal}" in
            90|270) export DENIAL_SHELL_PROFILE=desktop ;;
            *)      export DENIAL_SHELL_PROFILE=mobile ;;
        esac
    else
        export DENIAL_SHELL_PROFILE="$DENIAL_SHELL_PROFILE"
    fi
    if [ -f /usr/local/lib/libudev.so.1 ]; then
        export LD_PRELOAD="/usr/local/lib/libudev.so.1${LD_PRELOAD:+:$LD_PRELOAD}"
    fi
    if [ -f /usr/local/lib/loa-drm-hz.so ]; then
        export LD_PRELOAD="/usr/local/lib/loa-drm-hz.so${LD_PRELOAD:+:$LD_PRELOAD}"
    fi
    echo "[LOA] Launching Denial WM (profile=$DENIAL_SHELL_PROFILE) directly on DRM/KMS via seatd..."
    dbus-run-session -- denial-session --device /dev/dri/card0 --no-polkit-agent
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
    if [ -f /usr/local/lib/loa-drm-hz.so ]; then
        export LD_PRELOAD="/usr/local/lib/loa-drm-hz.so${LD_PRELOAD:+:$LD_PRELOAD}"
    fi
    if [ "${WLR_RENDERER:-}" = 'pixman' ] || [ "${LIBGL_ALWAYS_SOFTWARE:-0}" = '1' ]; then
        export WLR_RENDERER_ALLOW_SOFTWARE=1
    fi
    echo "[LOA] Launching Hyprland directly on DRM/KMS via seatd..."
    dbus-run-session -- Hyprland --i-am-really-stupid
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

if [ "$RESOLVED_DESKTOP" = 'denial' ]; then
    launch_denial
    RC=$?
elif [ "$RESOLVED_DESKTOP" = 'hyprland' ]; then
    launch_hyprland
    RC=$?
elif [ "$RESOLVED_DESKTOP" = 'plasma-mobile' ]; then
    launch_plasma_mobile
    RC=$?
else
    launch_phosh
    RC=$?
fi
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
    if [ "$RC" -ne 0 ] && [ "$RC" -lt 128 ]; then
        echo "[LOA] Nested Phosh failed on Weston (code $RC); launching standalone Weston DRM desktop..."
        for bl in /sys/class/backlight/*; do
            [ -r "$bl/brightness" ] && [ -r "$bl/max_brightness" ] || continue
            chmod 666 "$bl/brightness" 2>/dev/null || true
            cur=$(cat "$bl/brightness" 2>/dev/null)
            max=$(cat "$bl/max_brightness" 2>/dev/null)
            if [ "${max:-0}" -gt 0 ] 2>/dev/null && [ "${cur:-0}" -lt "$((max / 5))" ] 2>/dev/null; then
                echo "$((max / 2))" > "$bl/brightness" 2>/dev/null || true
            fi
        done
        WESTON_DISABLE_ATOMIC=1 dbus-run-session -- weston --backend=drm-backend.so --use-pixman
        RC=$?
    fi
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
