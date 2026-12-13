#!/system/bin/sh
# ============================================================================
#  LOA - Hardware, Chroot & GPU Profile Detection
# ============================================================================

loa_session_active() {
    [ -r "$SCRIPT_DIR/session.pid" ] || return 1
    session_pid=$(cat "$SCRIPT_DIR/session.pid")
    case "$session_pid" in ''|*[!0-9]*) return 1 ;; esac
    [ "$session_pid" -gt 1 ] || return 1
    if [ -r "$SCRIPT_DIR/session.boot" ]; then
        [ "$(cat "$SCRIPT_DIR/session.boot")" = "$(cat /proc/sys/kernel/random/boot_id)" ] || return 1
    fi
    kill -0 "$session_pid" 2>/dev/null || return 1
    tr '\000' ' ' < "/proc/$session_pid/cmdline" | grep -q 'loa[.]sh'
}

loa_escalate_root() {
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
}

loa_resolve_chroot() {
    CHROOT_ROOT="${CHROOT_ROOT:-${DEBIAN_ROOT:-}}"
    if [ -z "$CHROOT_ROOT" ] || [ "$CHROOT_ROOT" = "auto" ]; then
        if [ -n "${LOA_DISTRO:-}" ] && [ -d "/data/local/chroot/$LOA_DISTRO" ]; then
            CHROOT_ROOT="/data/local/chroot/$LOA_DISTRO"
        elif [ -n "${LOA_DISTRO:-}" ] && [ "$LOA_DISTRO" != "auto" ]; then
            echo "ERROR: Requested distribution is not installed: $LOA_DISTRO" >&2
            exit 1
        else
            for candidate in \
                /data/local/chroot/archlinux \
                /data/local/chroot/debian \
                /data/local/chroot/ubuntu \
                /data/local/chroot/fedora \
                /data/local/chroot/alpine \
                /data/local/debian; do
                if [ -d "$candidate/usr/bin" ] || [ -d "$candidate/bin" ]; then
                    CHROOT_ROOT="$candidate"
                    break
                fi
            done
        fi
        if [ -z "$CHROOT_ROOT" ]; then
            if [ "$PROBE_ONLY" -eq 1 ]; then
                CHROOT_ROOT="not installed"
            else
                echo "ERROR: No Linux chroot found under /data/local/chroot/." >&2
                exit 1
            fi
        fi
    fi

    # Keep DEBIAN_ROOT synchronized for backward compatibility
    DEBIAN_ROOT="$CHROOT_ROOT"

    if [ "$PROBE_ONLY" -eq 0 ] && [ ! -d "$CHROOT_ROOT/bin" ] && [ ! -d "$CHROOT_ROOT/usr/bin" ]; then
        echo "ERROR: Invalid chroot root at $CHROOT_ROOT" >&2
        exit 1
    fi
}

detect_composer_service() {
    if [ -n "${COMPOSER_SERVICE:-}" ] && [ "$COMPOSER_SERVICE" != "auto" ]; then
        return
    fi

    svc=""
    for line in $(getprop 2>/dev/null | grep -E '^\[init\.svc\..*(composer|hwcomposer).*\]: \[running\]'); do
        prop_name="${line#\[init.svc.}"
        prop_name="${prop_name%%\]:*}"
        if [ -n "$prop_name" ]; then
            svc="$prop_name"
            break
        fi
    done

    if [ -z "$svc" ]; then
        prop_line=$(getprop 2>/dev/null | grep -E '^\[init\.svc\..*(composer|hwcomposer).*\]:' | head -n 1)
        if [ -n "$prop_line" ]; then
            svc="${prop_line#\[init.svc.}"
            svc="${svc%%\]:*}"
        fi
    fi

    COMPOSER_SERVICE="${svc:-none}"
}

detect_drm_output() {
    if [ -n "${DRM_OUTPUT:-}" ] && [ "$DRM_OUTPUT" != "auto" ]; then
        return
    fi

    DRM_OUTPUT=""
    for status_file in /sys/class/drm/card*-*/status; do
        [ -r "$status_file" ] || continue
        if [ "$(cat "$status_file" 2>/dev/null)" = "connected" ]; then
            connector_dir="${status_file%/status}"
            connector_base="${connector_dir##*/}"
            DRM_OUTPUT="${connector_base#card*-}"
            break
        fi
    done
}

ensure_backlight() {
    for bl in /sys/class/backlight/*; do
        [ -d "$bl" ] || continue
        chmod 666 "$bl/brightness" 2>/dev/null || true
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
    if [ -n "${TOUCH_DEVICE_NAME:-}" ] && [ "$TOUCH_DEVICE_NAME" != "auto" ]; then
        return
    fi

    TOUCH_DEVICE_NAME=""
    [ -r /proc/bus/input/devices ] || return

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
                [ -n "$abs_mask" ] && [ "$abs_mask" != "0" ] && has_abs=1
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

    if [ -e "${DRM_DEVICE:-/dev/dri/card0}" ]; then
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
    if [ -n "$CHROOT_ROOT" ] && [ -f "$CHROOT_ROOT/usr/local/lib/loa-mali/libmali.so" ]; then
        HAS_LIBMALI=1
    fi

    if [ "$LOA_RENDERER" != "auto" ]; then
        RESOLVED_RENDERER="$LOA_RENDERER"
    else
        case "$GPU_VENDOR" in
            adreno)
                RESOLVED_RENDERER="vulkan"
                ;;
            drm-render)
                RESOLVED_RENDERER="gles2"
                ;;
            mali)
                if [ "$HAS_LIBMALI" -eq 1 ]; then
                    RESOLVED_RENDERER="libmali"
                elif [ -n "$VIRGL_SERVER_BIN" ]; then
                    RESOLVED_RENDERER="virpipe"
                else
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
            SELECTED_METHOD="DRM/KMS + software rendering (Mali ${MALI_DDK_VER:-mali_kbase}; install libmali or loa-virgl for acceleration)"
            ;;
        drm-kms:*)
            SELECTED_METHOD="DRM/KMS + $RESOLVED_RENDERER"
            ;;
        fbdev:*)
            SELECTED_METHOD="Framebuffer (fbdev) fallback (no DRM/KMS detected)"
            ;;
        *)
            SELECTED_METHOD="Unsupported display backend (neither /dev/dri/card0 nor /dev/fb0 found)"
            ;;
    esac
}

loa_detect_all() {
    detect_composer_service
    detect_drm_output
    DRM_DEVICE="${DRM_DEVICE:-auto}"
    if [ "$DRM_DEVICE" = "auto" ]; then
        DRM_DEVICE=""
        for status in /sys/class/drm/card*-*/status; do
            [ -r "$status" ] || continue
            [ "$(cat "$status")" = "connected" ] || continue
            card="${status#/sys/class/drm/}"
            DRM_DEVICE="/dev/dri/${card%%-*}"
            break
        done
        [ -n "$DRM_DEVICE" ] || DRM_DEVICE=/dev/dri/card0
    fi
    detect_touch_device
    detect_gpu_profile

    SCREEN_TRANSFORM="${SCREEN_TRANSFORM:-normal}"
    LOA_DESKTOP="${LOA_DESKTOP:-denial}"
    LOA_WIFI_HANDOFF="${LOA_WIFI_HANDOFF:-1}"
    LOA_QUIESCE_ANDROID="${LOA_QUIESCE_ANDROID:-1}"

    echo "[LOA] Chroot root     : $CHROOT_ROOT"
    echo "[LOA] Display backend : $DISPLAY_BACKEND"
    echo "[LOA] Composer service: $COMPOSER_SERVICE"
    echo "[LOA] DRM output      : ${DRM_OUTPUT:-auto/unspecified} (transform: $SCREEN_TRANSFORM)"
    echo "[LOA] Touch device    : ${TOUCH_DEVICE_NAME:-auto/none}"
    echo "[LOA] GPU profile     : $GPU_VENDOR -> renderer=$RESOLVED_RENDERER"
    echo "[LOA] Desktop session : $LOA_DESKTOP"
    echo "[LOA] Selected method : $SELECTED_METHOD"
}
