#!/bin/sh
# ============================================================================
#  LOA (Linux on Android) - Arch Linux + Hyprland Provisioning Script
#  Run inside the Arch Linux ARM64 chroot deployed by android_chroot.
# ============================================================================

set -eu

export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: This script must be run as root inside the Arch Linux chroot." >&2
    exit 1
fi

# Ensure Android AID_INET (3003) DNS & pacman keyring work cleanly in chroot
if [ -L /etc/resolv.conf ] && [ ! -e /etc/resolv.conf ]; then
    rm -f /etc/resolv.conf
fi
if [ ! -f /etc/resolv.conf ] || ! grep -q nameserver /etc/resolv.conf 2>/dev/null; then
    printf 'nameserver 8.8.8.8\nnameserver 1.1.1.1\n' > /etc/resolv.conf
fi

# Disable pacman sandbox and CheckSpace in Android chroots (no /etc/mtab in chroot)
sed -i 's/^CheckSpace/#CheckSpace/' /etc/pacman.conf 2>/dev/null || true
if grep -q '^#DisableSandbox' /etc/pacman.conf 2>/dev/null; then
    sed -i 's/^#DisableSandbox/DisableSandbox/' /etc/pacman.conf
elif ! grep -q '^DisableSandbox' /etc/pacman.conf 2>/dev/null; then
    sed -i '/^\[options\]/a DisableSandbox' /etc/pacman.conf
fi

echo "[LOA] Initializing pacman keyring and updating Arch Linux packages..."
pacman-key --init 2>/dev/null || true
pacman-key --populate archlinuxarm 2>/dev/null || pacman-key --populate archlinux 2>/dev/null || true
pacman -Syu --noconfirm

echo "[LOA] Installing Hyprland, Waybar, Kitty, seatd, Mesa, and system utilities..."
pacman -S --noconfirm --needed \
    hyprland \
    waybar \
    kitty \
    wofi \
    seatd \
    dbus \
    polkit \
    xorg-xwayland \
    wlr-randr \
    mesa \
    mesa-utils \
    vulkan-tools \
    vulkan-freedreno \
    ttf-dejavu \
    noto-fonts \
    wpa_supplicant \
    dhcpcd \
    iproute2 \
    iw \
    sudo \
    curl \
    wget

# Create default non-root user 'loa' if it does not exist
if ! id loa >/dev/null 2>&1; then
    echo "[LOA] Creating user 'loa'..."
    useradd -m -s /bin/bash -G wheel,video,input,render,audio loa 2>/dev/null || \
    useradd -m -s /bin/bash -G wheel,video,input loa
    echo "loa:loa" | chpasswd
    mkdir -p /etc/sudoers.d
    echo "loa ALL=(ALL) NOPASSWD:ALL" > /etc/sudoers.d/loa
    chmod 0440 /etc/sudoers.d/loa
fi

# Configure Turnip KGSL + Zink hardware acceleration on Adreno devices
if [ -e /dev/kgsl-3d0 ]; then
    echo "[LOA] Adreno KGSL (/dev/kgsl-3d0) detected; checking Turnip KGSL Vulkan driver..."
    HAS_KGSL_ICD=0
    for icd in /usr/local/share/vulkan/icd.d/freedreno_icd*.json /usr/share/vulkan/icd.d/freedreno_icd*.json; do
        if [ -f "$icd" ]; then
            icd_lib=$(sed -n 's/.*"library_path"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$icd" | head -n 1)
            if [ -n "$icd_lib" ] && [ -f "$icd_lib" ] && grep -q 'kgsl-3d0' "$icd_lib" 2>/dev/null; then
                HAS_KGSL_ICD=1
                break
            fi
        fi
    done

    if [ "$HAS_KGSL_ICD" -eq 0 ]; then
        MESA_KGSL_URL="https://github.com/lfdevs/mesa-for-android-container/releases/download/mesa-27.0.0-devel-20261129-r1/mesa-for-android-container_27.0.0-devel-20261129-r1_archlinux_arm64.tar.gz"
        echo "[LOA] Installing Adreno Turnip KGSL + Zink runtime from mesa-for-android-container..."
        if curl -fsSL -o /tmp/mesa-kgsl.tar.gz "$MESA_KGSL_URL"; then
            tar -xzf /tmp/mesa-kgsl.tar.gz -C /
            rm -f /tmp/mesa-kgsl.tar.gz
            ldconfig 2>/dev/null || true
            echo "[LOA] Adreno Turnip KGSL + Zink installed."
        else
            echo "[LOA] Warning: Arch Turnip KGSL archive unavailable; keeping system Mesa."
        fi
    fi
fi

# Write a clean default Hyprland configuration for mobile/tablet displays
mkdir -p /root/.config/hypr
cat > /root/.config/hypr/hyprland.conf << 'HYPREOF'
monitor=,preferred,auto,1

exec-once = waybar
exec-once = kitty

general {
    gaps_in = 4
    gaps_out = 8
    border_size = 2
    col.active_border = rgba(33ccffee)
    col.inactive_border = rgba(595959aa)
    layout = dwindle
}

decoration {
    rounding = 6
    blur {
        enabled = false
    }
    shadow {
        enabled = false
    }
}

animations {
    enabled = false
}

misc {
    disable_hyprland_logo = true
    disable_splash_rendering = true
    vfr = true
}

input {
    touchdevice {
        enabled = true
    }
}

$mainMod = SUPER
bind = $mainMod, Return, exec, kitty
bind = $mainMod, Q, killactive,
bind = $mainMod, D, exec, wofi --show drun
HYPREOF

echo ""
echo "============================================================================"
echo " LOA Arch Linux + Hyprland setup complete."
echo "============================================================================"
echo "Exit the chroot and start the graphical session from an Android/AOSP root shell:"
echo "  LOA_DESKTOP=hyprland sh /data/local/tmp/loa.sh"
echo "============================================================================"
