#!/system/bin/sh
# ============================================================================
#  LOA (Linux on Android) - Autonomous Universal DRM/KMS Launcher
#  Launches a Denial WM (or Hyprland / KDE Plasma Mobile / Phosh) Wayland
#  session natively on rooted Android and AOSP-based devices via DRM/KMS.
# ============================================================================

umask 022
SCRIPT_PATH="$0"
if [ -L "$SCRIPT_PATH" ]; then
    SCRIPT_PATH="$(readlink -f "$SCRIPT_PATH")" || exit 1
fi
SCRIPT_DIR="$(cd "$(dirname "$SCRIPT_PATH")" && pwd)"
CONF_FILE="$SCRIPT_DIR/device.conf"
LIB_DIR="$SCRIPT_DIR/lib"
LOG_FILE="/data/local/tmp/loa.log"

if [ -f "$CONF_FILE" ]; then
    . "$CONF_FILE"
fi

for mod in hardware.sh android.sh session.sh; do
    if [ ! -r "$LIB_DIR/$mod" ]; then
        echo "ERROR: Missing LOA module $LIB_DIR/$mod" >&2
        exit 1
    fi
    . "$LIB_DIR/$mod"
done

loa_escalate_root "$@"

PROBE_ONLY=0
if [ "${1:-}" = "--probe" ] || [ "${1:-}" = "-p" ]; then
    PROBE_ONLY=1
fi

loa_resolve_chroot
loa_detect_all

if [ "$PROBE_ONLY" -eq 1 ]; then
    exit 0
fi

if loa_session_active; then
    echo "ERROR: A LOA session is already active (PID $session_pid)." >&2
    exit 1
fi
# Reclaim only empty locks whose recorded owner is no longer this session.
if [ -d "$SCRIPT_DIR/session.lock" ]; then
    rmdir "$SCRIPT_DIR/session.lock" || exit 1
fi
# An atomic directory lock closes the gap between concurrent launch requests.
if ! mkdir "$SCRIPT_DIR/session.lock" 2>/dev/null; then
    echo "ERROR: Session lock exists; inspect the current session before retrying." >&2
    exit 1
fi
echo "$$" > "$SCRIPT_DIR/session.pid"
printf '%s\n' "$CHROOT_ROOT" > "$SCRIPT_DIR/session.root"
cat /proc/sys/kernel/random/boot_id > "$SCRIPT_DIR/session.boot"
trap 'loa_cleanup; rmdir "$SCRIPT_DIR/session.lock" 2>/dev/null || true' EXIT
trap 'exit 0' INT TERM
loa_mount_chroot || exit 1
# Validate the Linux user and compositor before suspending the host.
chroot "$CHROOT_ROOT" /usr/bin/env PATH=/usr/bin:/bin /bin/sh -c '
    [ "$(id -u "$1")" -ne 0 ] || exit 1
    case "$2" in
        denial|auto) command -v denial-session ;;
        hyprland) command -v Hyprland ;;
        phosh) command -v phoc ;;
        plasma-mobile) command -v kwin_wayland ;;
        *) exit 1 ;;
    esac
' sh "${LOA_USER:-loa}" "$LOA_DESKTOP" >/dev/null || {
    echo "ERROR: Install the selected desktop and a normal Linux user before launch." >&2
    exit 1
}
loa_stop_android_stack || exit 1
loa_prepare_session || exit 1
loa_launch_chroot
