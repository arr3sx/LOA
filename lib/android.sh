#!/system/bin/sh
# ============================================================================
#  LOA - Android Host Quiesce, Mounts & Restoration
# ============================================================================

ADDED_MAIN_RULE=0
WIFI_SVC=""
STOPPED_SERVICES=""
VIRGL_PID=""
CLEANED_UP=0

is_mounted() {
    grep -qs " $1 " /proc/mounts
}

loa_mount_chroot() {
    is_mounted "$CHROOT_ROOT" || mount --bind "$CHROOT_ROOT" "$CHROOT_ROOT"

    mkdir -p \
        "$CHROOT_ROOT/dev" \
        "$CHROOT_ROOT/proc" \
        "$CHROOT_ROOT/sys" \
        "$CHROOT_ROOT/tmp" \
        "$CHROOT_ROOT/run" \
        "$CHROOT_ROOT/etc"

    chmod 1777 "$CHROOT_ROOT/tmp" 2>/dev/null || true

    [ -e "$CHROOT_ROOT/proc/self" ] || mount -t proc proc "$CHROOT_ROOT/proc" || mount -o bind /proc "$CHROOT_ROOT/proc"
    [ -d "$CHROOT_ROOT/sys/class" ] || mount -t sysfs sysfs "$CHROOT_ROOT/sys" || mount -o bind /sys "$CHROOT_ROOT/sys"
    [ -c "$CHROOT_ROOT/dev/null" ] || mount -o bind /dev "$CHROOT_ROOT/dev"

    mkdir -p "$CHROOT_ROOT/dev/pts" "$CHROOT_ROOT/dev/shm"
    if ! is_mounted "$CHROOT_ROOT/dev/pts"; then
        mount -t devpts devpts "$CHROOT_ROOT/dev/pts" -o newinstance,gid=5,mode=620,ptmxmode=0666 2>/dev/null || \
        mount -t devpts devpts "$CHROOT_ROOT/dev/pts" -o gid=5,mode=620
    fi
    is_mounted "$CHROOT_ROOT/dev/shm" || mount -t tmpfs -o rw,nosuid,nodev,mode=1777 tmpfs "$CHROOT_ROOT/dev/shm"

    if [ -d /dev/dri ] && ! is_mounted "$CHROOT_ROOT/dev/dri"; then
        mkdir -p "$CHROOT_ROOT/dev/dri"
        mount -o bind /dev/dri "$CHROOT_ROOT/dev/dri"
    fi

    if [ -d /dev/input ] && ! is_mounted "$CHROOT_ROOT/dev/input"; then
        mkdir -p "$CHROOT_ROOT/dev/input"
        mount -o bind /dev/input "$CHROOT_ROOT/dev/input"
    fi

    if [ ! -e "$CHROOT_ROOT/dev/fb0" ] && [ -e /dev/graphics/fb0 ]; then
        ln -sf /dev/graphics/fb0 "$CHROOT_ROOT/dev/fb0" 2>/dev/null || true
    fi

    if [ -L "$CHROOT_ROOT/etc/hosts" ] || [ ! -s "$CHROOT_ROOT/etc/hosts" ]; then
        rm -f "$CHROOT_ROOT/etc/hosts"
        printf "127.0.0.1 localhost\n" > "$CHROOT_ROOT/etc/hosts"
    fi
    if [ -L "$CHROOT_ROOT/etc/resolv.conf" ] || [ ! -s "$CHROOT_ROOT/etc/resolv.conf" ]; then
        rm -f "$CHROOT_ROOT/etc/resolv.conf"
        printf "nameserver 1.1.1.1\nnameserver 8.8.8.8\n" > "$CHROOT_ROOT/etc/resolv.conf"
    fi
}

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
        echo "[LOA] Handing off Wi-Fi control from $WIFI_SVC to chroot NetworkManager/wpa_supplicant..."
        stop "$WIFI_SVC" 2>/dev/null || true
        sleep 1
    fi
}

loa_stop_service() {
    svc="$1"
    [ -n "$svc" ] || return 0
    if [ "$(getprop "init.svc.$svc" 2>/dev/null)" = "running" ]; then
        setprop "init.svc_debug.no_fatal.$svc" true 2>/dev/null || true
        stop "$svc" 2>/dev/null || true
        STOPPED_SERVICES="$STOPPED_SERVICES $svc"
    fi
}

loa_stop_android_stack() {
    setprop persist.sys.disable_rescue true 2>/dev/null || true

    setprop init.svc_debug.no_fatal.surfaceflinger true 2>/dev/null || true
    setprop init.svc_debug.no_fatal.zygote true 2>/dev/null || true
    setprop init.svc_debug.no_fatal.zygote_secondary true 2>/dev/null || true
    [ "$COMPOSER_SERVICE" != "none" ] && setprop "init.svc_debug.no_fatal.$COMPOSER_SERVICE" true 2>/dev/null || true

    # Suspend Android framework, media, audio, and background app stack cleanly
    stop zygote 2>/dev/null || true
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

    if [ "$LOA_QUIESCE_ANDROID" = "1" ]; then
        echo "[LOA] Suspending Android userspace audio/media services and background apps..."
        for svc in audioserver mediaserver media media.swcodec mediaextractor bootanim; do
            loa_stop_service "$svc"
        done
        # Silence any residual Android app processes not torn down by zygote stop
        for p in /proc/[0-9]*; do
            [ -r "$p/status" ] || continue
            pid="${p##*/}"
            [ "$pid" -le 300 ] 2>/dev/null && continue
            uid=$(awk '/^Uid:/{print $2; exit}' "$p/status" 2>/dev/null || echo 0)
            if [ "${uid:-0}" -ge 10000 ] 2>/dev/null; then
                kill -KILL "$pid" 2>/dev/null || true
            fi
        done
    else
        stop bootanim 2>/dev/null || true
    fi

    stop surfaceflinger 2>/dev/null || true
    sleep 2
    if [ "$COMPOSER_SERVICE" != "none" ]; then
        stop "$COMPOSER_SERVICE" 2>/dev/null || true
        sleep 2
    fi

    if [ "$RESOLVED_RENDERER" = "virpipe" ] && [ -n "$VIRGL_SERVER_BIN" ]; then
        rm -f "$CHROOT_ROOT/tmp/.virgl_test" 2>/dev/null || true
        echo "[LOA] Starting Android Bionic GPU server ($VIRGL_SERVER_BIN) for Mesa virpipe..."
        if [ -n "$VIRGL_LIB_DIR" ]; then
            LD_LIBRARY_PATH="$VIRGL_LIB_DIR" "$VIRGL_SERVER_BIN" --use-gles --use-egl-surfaceless --socket-path "$CHROOT_ROOT/tmp/.virgl_test" >/data/local/tmp/loa-virgl.log 2>&1 &
        else
            "$VIRGL_SERVER_BIN" --use-gles --use-egl-surfaceless --socket-path "$CHROOT_ROOT/tmp/.virgl_test" >/data/local/tmp/loa-virgl.log 2>&1 &
        fi
        VIRGL_PID=$!
        sleep 1
        chmod 666 "$CHROOT_ROOT/tmp/.virgl_test" 2>/dev/null || true
    fi

    ensure_backlight
    ensure_linux_network
    setup_wifi_handoff
}

loa_cleanup() {
    [ "$CLEANED_UP" -eq 1 ] && return
    CLEANED_UP=1

    echo "[LOA] Cleaning up chroot session and restoring Android/AOSP stack..."

    for sig in TERM KILL; do
        for p in /proc/[0-9]*; do
            [ -r "$p/comm" ] || continue
            pname=$(cat "$p/comm" 2>/dev/null)
            case "$pname" in
                deniald|denial-session|denial-settings|denial-portal|Hyprland|waybar|kitty|kwin_wayland|startplasmamobile|plasmashell|phosh|phoc|weston|Xorg|squeekboard|maliit-keyboard|seatd|systemd-udevd|udevd|NetworkManager|wpa_supplicant|dhcpcd|dbus-daemon)
                    kill "-$sig" "${p##*/}" 2>/dev/null || true
                    ;;
            esac
        done
        [ "$sig" = "TERM" ] && sleep 1
    done

    [ -n "$VIRGL_PID" ] && kill "$VIRGL_PID" 2>/dev/null || true
    rm -f "$CHROOT_ROOT/tmp/.virgl_test" 2>/dev/null || true

    [ "$ADDED_MAIN_RULE" -eq 1 ] && ip rule del pref 9000 2>/dev/null || true
    [ -n "$WIFI_SVC" ] && start "$WIFI_SVC" 2>/dev/null || true

    for svc in $STOPPED_SERVICES; do
        setprop "init.svc_debug.no_fatal.$svc" false 2>/dev/null || true
        start "$svc" 2>/dev/null || true
    done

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
