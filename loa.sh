#!/system/bin/sh
# ============================================================================
#  LOA (Linux on Android) - Autonomous Universal DRM/KMS Launcher
#  Launches a Denial WM (or Hyprland / KDE Plasma Mobile / Phosh) Wayland
#  session natively on rooted Android and AOSP-based devices via DRM/KMS.
# ============================================================================

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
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

if [ "$PROBE_ONLY" -eq 0 ] && command -v setenforce >/dev/null 2>&1; then
    setenforce 0 2>/dev/null || true
fi

loa_resolve_chroot
loa_detect_all

if [ "$PROBE_ONLY" -eq 1 ]; then
    exit 0
fi

loa_mount_chroot
trap loa_cleanup EXIT INT TERM
loa_stop_android_stack
loa_prepare_session
loa_launch_chroot
