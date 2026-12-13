#!/bin/bash
# ============================================================================
#  LOA (Linux on Android) - Debian + Phosh Provisioning Script
#  Run this script inside the Debian chroot environment.
# ============================================================================
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: Please run this script as root inside the Debian chroot." >&2
    exit 1
fi

export DEBIAN_FRONTEND=noninteractive

echo "[LOA] Updating APT package index..."
apt-get update

echo "[LOA] Installing Phosh desktop, Wayland compositor, seatd, and utilities..."
apt-get install -y --no-install-recommends \
    phosh \
    phoc \
    squeekboard \
    weston \
    xserver-xorg-core \
    xserver-xorg-video-fbdev \
    xserver-xorg-input-libinput \
    gnome-settings-daemon \
    gnome-settings-daemon-common \
    gnome-session-bin \
    gnome-session-common \
    seatd \
    udev \
    dbus \
    dbus-x11 \
    xwayland \
    wlr-randr \
    fonts-dejavu-core \
    librsvg2-common \
    mesa-vulkan-drivers \
    libgl1-mesa-dri \
    libegl-mesa0 \
    libgles2 \
    vulkan-tools \
    mesa-utils \
    evtest \
    lsof \
    libdrm-tests \
    wpasupplicant \
    iproute2 \
    rfkill \
    iw \
    sudo \
    ca-certificates \
    curl

# Install a terminal emulator and DHCP client (handling Debian release naming variations)
for pkg in gnome-console xfce4-terminal; do
    if apt-cache show "$pkg" >/dev/null 2>&1; then
        apt-get install -y --no-install-recommends "$pkg"
        break
    fi
done

for dhcp_pkg in dhcpcd-base isc-dhcp-client; do
    if apt-cache show "$dhcp_pkg" >/dev/null 2>&1; then
        apt-get install -y --no-install-recommends "$dhcp_pkg"
        break
    fi
done

# Ensure standard hardware access groups exist and create non-root 'loa' user
for grp in video input render audio netdev plugdev; do
    getent group "$grp" >/dev/null 2>&1 || groupadd -r "$grp" || true
done

if ! id -u loa >/dev/null 2>&1; then
    useradd -m -s /bin/bash -G video,input,render,audio,netdev,plugdev,sudo loa
    echo "loa:loa" | chpasswd
    echo "loa ALL=(ALL) NOPASSWD:ALL" > /etc/sudoers.d/90-loa
    chmod 0440 /etc/sudoers.d/90-loa
else
    usermod -aG video,input,render,audio,netdev,plugdev,sudo loa || true
fi

# Android kernels use paranoid networking (AID_INET=3003, AID_NET_RAW=3004)
# Add standard system/user accounts to inet groups if needed
getent group aid_inet >/dev/null 2>&1 || groupadd -g 3003 aid_inet || true
getent group aid_net_raw >/dev/null 2>&1 || groupadd -g 3004 aid_net_raw || true
usermod -aG aid_inet,aid_net_raw loa 2>/dev/null || true

# Install KGSL-capable Mesa Turnip + Zink drivers on Qualcomm Adreno devices
if [ -e /dev/kgsl-3d0 ]; then
    echo "[LOA] Qualcomm Adreno (/dev/kgsl-3d0) detected; installing Mesa Turnip KGSL driver..."
    TURNIP_URL="https://github.com/lfdevs/mesa-for-android-container/releases/download/mesa-27.0.0-devel-20261129-r1/mesa-for-android-container_27.0.0-devel-20261129-r1_debian_trixie_arm64.tar.gz"
    if curl -fsSL "$TURNIP_URL" -o /tmp/loa-mesa-turnip.tar.gz; then
        tar -xzf /tmp/loa-mesa-turnip.tar.gz -C /
        rm -f /tmp/loa-mesa-turnip.tar.gz
        ldconfig
        echo "[LOA] Mesa Turnip KGSL + Zink driver installed."
    else
        echo "[LOA] WARNING: Failed to download Mesa Turnip KGSL archive; software fallback will remain active."
    fi
fi

echo ""
echo "============================================================================"
echo " LOA Debian + Phosh setup complete."
echo "============================================================================"
echo "Installed Vulkan ICD manifests:"
ls -1 /usr/share/vulkan/icd.d/ 2>/dev/null || echo "  (none found)"
# Install KGSL-capable Mesa Turnip + Zink drivers on Qualcomm Adreno devices
if [ -e /dev/kgsl-3d0 ]; then
    echo "[LOA] Qualcomm Adreno (/dev/kgsl-3d0) detected; installing Mesa Turnip KGSL driver..."
    TURNIP_URL="https://github.com/lfdevs/mesa-for-android-container/releases/download/mesa-27.0.0-devel-20261129-r1/mesa-for-android-container_27.0.0-devel-20261129-r1_debian_trixie_arm64.tar.gz"
    if curl -fsSL "$TURNIP_URL" -o /tmp/loa-mesa-turnip.tar.gz; then
        tar -xzf /tmp/loa-mesa-turnip.tar.gz -C /
        rm -f /tmp/loa-mesa-turnip.tar.gz
        ldconfig
        echo "[LOA] Mesa Turnip KGSL + Zink driver installed."
    else
        echo "[LOA] WARNING: Failed to download Mesa Turnip KGSL archive; software fallback will remain active."
    fi
fi

echo ""
echo "Exit the chroot and start the graphical session from an Android/AOSP root shell:"
echo "  sh /data/local/tmp/loa.sh"
echo "============================================================================"
