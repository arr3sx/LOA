#!/system/bin/sh
# ============================================================================
#  LOA - Android Host Quiesce, Mounts & Restoration
# ============================================================================

ADDED_MAIN_RULE=0
MAIN_RULE_PRIORITY=""
ADDED_DEFAULT=""
WIFI_SVC=""
STOPPED_SERVICES=""
VIRGL_PID=""
CLEANED_UP=0
SESSION_PID=""
ORIGINAL_RESCUE=""
ORIGINAL_SELINUX=""
HOST_SUSPENDED=0
GUARD_STATES=""

is_mounted() {
    grep -qs " $1 " /proc/mounts
}

loa_mount_chroot() {
    is_mounted "$CHROOT_ROOT" || mount --bind "$CHROOT_ROOT" "$CHROOT_ROOT" || return 1
    # Keep guest mounts private; never propagate devpts or tmpfs to Android.
    mount -o private none "$CHROOT_ROOT" || return 1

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
    [ -c "$CHROOT_ROOT/dev/null" ] || mount -o bind /dev "$CHROOT_ROOT/dev" || return 1
    mount -o rslave none "$CHROOT_ROOT/dev" || return 1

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

    cp "$SCRIPT_DIR/helpers/loa-mounts.py" "$CHROOT_ROOT/tmp/loa-mounts.py" || return 1
    chroot "$CHROOT_ROOT" /usr/bin/python3 /tmp/loa-mounts.py || return 1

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
    # Reuse any connected host interface; never replace an existing default route.
    if ! ip route show default 2>/dev/null | grep -q '^default'; then
        route=$(ip route show table all 2>/dev/null | awk '$1=="default" && $2=="via" {print "default via " $3 " dev " $5; exit}')
        if [ -n "$route" ] && ip route add $route 2>/dev/null; then
            ADDED_DEFAULT="$route"
        fi
    fi
    if ! ip rule show 2>/dev/null | grep -q '^[0-9]*:.*from all lookup main'; then
        MAIN_RULE_PRIORITY=9000
        while ip rule show | grep -q "^$MAIN_RULE_PRIORITY:"; do
            MAIN_RULE_PRIORITY=$((MAIN_RULE_PRIORITY + 1))
            [ "$MAIN_RULE_PRIORITY" -lt 9100 ] || return 1
        done
        if ip rule add pref "$MAIN_RULE_PRIORITY" from all lookup main 2>/dev/null; then
            ADDED_MAIN_RULE=1
        fi
    else
        # Android's default main-table rule may follow policy rules; add an early rule.
        if ! ip rule show | grep -q '^9000:.*from all lookup main'; then
            MAIN_RULE_PRIORITY=9000
            while ip rule show | grep -q "^$MAIN_RULE_PRIORITY:"; do
                MAIN_RULE_PRIORITY=$((MAIN_RULE_PRIORITY + 1))
                [ "$MAIN_RULE_PRIORITY" -lt 9100 ] || return 1
            done
            ip rule add pref "$MAIN_RULE_PRIORITY" from all lookup main && ADDED_MAIN_RULE=1
        fi
    fi
}

setup_wifi_handoff() {
    [ "$LOA_WIFI_HANDOFF" = "1" ] || return
    # A single manager owns network routes during Linux Wi-Fi handoff.
    loa_stop_service netd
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
    case "$svc" in
        vendor.audio*|*audioadsprpc*) echo "[LOA] Preserving vendor audio service $svc"; return 0 ;;
    esac
    if [ "$(getprop "init.svc.$svc" 2>/dev/null)" = "running" ]; then
        guard=$(getprop "init.svc_debug.no_fatal.$svc")
        GUARD_STATES="$svc:$guard $GUARD_STATES"
        setprop "init.svc_debug.no_fatal.$svc" true 2>/dev/null || true
        stop "$svc" 2>/dev/null || true
        STOPPED_SERVICES="$svc $STOPPED_SERVICES"
    fi
}

loa_network_policy() {
    policy_uid=$(chroot "$CHROOT_ROOT" /usr/bin/id -u "${LOA_USER:-loa}") || return 1
    timeout 12s env CLASSPATH="$SCRIPT_DIR/loa-network-policy.dex" \
        app_process /system/bin org.loa.NetworkPolicy "$policy_uid" "$1" "$SCRIPT_DIR/network-policy.state"
}

loa_stop_android_stack() {
    ORIGINAL_RESCUE=$(getprop persist.sys.disable_rescue)
    HOST_SUSPENDED=1
    ORIGINAL_SELINUX=$(getenforce 2>/dev/null || true)
    if [ "$ORIGINAL_SELINUX" = "Enforcing" ]; then
        setenforce 0 || return 1
    fi
    setprop persist.sys.disable_rescue true 2>/dev/null || true

    if [ "${LOA_ANDROID_NETWORK_ACCESS:-1}" = "1" ]; then
        if [ -f "$SCRIPT_DIR/network-policy.state" ]; then
            loa_network_policy restore || return 1
        fi
        loa_network_policy grant || {
            echo "ERROR: Could not prepare the Linux UID's Android network policy. Host services remain available." >&2
            return 1
        }
    fi

    # Use Android init service lifecycle; never stop vendor audio/ADSP services.
    for svc in zygote zygote_secondary zygote64; do
        loa_stop_service "$svc"
    done
    sleep 2
    if [ "$LOA_QUIESCE_ANDROID" = "1" ]; then
        for svc in audioserver mediaserver media media.swcodec mediaextractor bootanim; do
            loa_stop_service "$svc"
        done
    fi
    # Release Unisoc sensorhub IIO device to Linux loa-steinerd when present (restored on exit).
    if [ -e /sys/class/sprd_sensorhub/sensor_hub/enable ]; then
        loa_stop_service vendor.sensors-hal-1-0
    fi
    loa_stop_service surfaceflinger
    sleep 1
    if [ "$COMPOSER_SERVICE" != "none" ]; then
        loa_stop_service "$COMPOSER_SERVICE"
        sleep 1
    fi

    if [ "$RESOLVED_RENDERER" = "virpipe" ] && [ -n "$VIRGL_SERVER_BIN" ]; then
        rm -f "$CHROOT_ROOT/tmp/.virgl_test" 2>/dev/null || true
        if [ -f /data/local/tmp/loa-virgl/lib/libEGL.so.1 ] && [ ! -e /data/data/com.termux/files/usr/lib/libEGL.so.1 ]; then
            mkdir -p /data/data/com.termux/files/usr/lib 2>/dev/null || true
            ln -sf /data/local/tmp/loa-virgl/lib/libEGL.so.1 /data/data/com.termux/files/usr/lib/libEGL.so.1 2>/dev/null || true
            ln -sf /data/local/tmp/loa-virgl/lib/libGLESv2.so.2 /data/data/com.termux/files/usr/lib/libGLESv2.so.2 2>/dev/null || true
        fi
        echo "[LOA] Starting Android Bionic GPU server ($VIRGL_SERVER_BIN) for Mesa virpipe..."
        if [ -n "$VIRGL_LIB_DIR" ]; then
            LD_LIBRARY_PATH="$VIRGL_LIB_DIR" "$VIRGL_SERVER_BIN" --multi-clients --use-gles --use-egl-surfaceless --socket-path "$CHROOT_ROOT/tmp/.virgl_test" >/data/local/tmp/loa-virgl.log 2>&1 &
        else
            "$VIRGL_SERVER_BIN" --multi-clients --use-gles --use-egl-surfaceless --socket-path "$CHROOT_ROOT/tmp/.virgl_test" >/data/local/tmp/loa-virgl.log 2>&1 &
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

    # Ask Linux processes to exit normally; never force-kill host or guest apps.
    cleanup_pids=""
    for p in /proc/[0-9]*; do
        [ "${p##*/}" != "$$" ] || continue
        [ "$(readlink "$p/root" 2>/dev/null)" = "$CHROOT_ROOT" ] || continue
        kill -TERM "${p##*/}" 2>/dev/null || true
        cleanup_pids="$cleanup_pids ${p##*/}"
    done
    for attempt in 1 2 3 4 5; do
        remaining=0
        for pid in $cleanup_pids; do
            kill -0 "$pid" 2>/dev/null && remaining=1
        done
        [ "$remaining" -eq 0 ] && break
        sleep 1
    done
    [ "${remaining:-0}" -eq 0 ] || echo "[LOA] Some Linux processes are still exiting; no forced termination was used."

    [ -n "$VIRGL_PID" ] && kill "$VIRGL_PID" 2>/dev/null || true
    rm -f "$CHROOT_ROOT/tmp/.virgl_test" 2>/dev/null || true

    [ "$ADDED_MAIN_RULE" -eq 1 ] && ip rule del pref "$MAIN_RULE_PRIORITY" 2>/dev/null || true
    [ -z "$ADDED_DEFAULT" ] || ip route del $ADDED_DEFAULT 2>/dev/null || true
    [ -n "$WIFI_SVC" ] && start "$WIFI_SVC" 2>/dev/null || true

    # Restore only services which were running at takeover, in reverse order.
    for svc in $STOPPED_SERVICES; do
        start "$svc" 2>/dev/null || true
    done
    if [ -f "$SCRIPT_DIR/network-policy.state" ]; then
        for attempt in 1 2 3 4 5; do
            loa_network_policy restore && break
            sleep 2
        done
        [ ! -f "$SCRIPT_DIR/network-policy.state" ] || echo "[LOA] Network policy restoration is pending; snapshot retained for the next launch."
    fi
    for entry in $GUARD_STATES; do
        setprop "init.svc_debug.no_fatal.${entry%%:*}" "${entry#*:}" 2>/dev/null || true
    done
    if [ "$HOST_SUSPENDED" -eq 1 ]; then
    if [ -n "$ORIGINAL_RESCUE" ]; then
        setprop persist.sys.disable_rescue "$ORIGINAL_RESCUE" 2>/dev/null || true
    else
        setprop persist.sys.disable_rescue "" 2>/dev/null || true
    fi
    [ "$ORIGINAL_SELINUX" != "Enforcing" ] || setenforce 1 2>/dev/null || true
    fi
    rm -f "$SCRIPT_DIR/session.pid" "$SCRIPT_DIR/session.root" "$SCRIPT_DIR/session.boot"
}
