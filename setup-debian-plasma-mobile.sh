#!/bin/sh
# ============================================================================
#  LOA (Linux on Android) - Debian + KDE Plasma Mobile Provisioning Script
#  Run inside the Debian chroot deployed by android_chroot.
# ============================================================================

set -eu

export DEBIAN_FRONTEND=noninteractive
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: This script must be run as root inside the Debian chroot." >&2
    exit 1
fi

# Prevent APT sandbox privilege drop from losing Android AID_INET (3003) group
mkdir -p /etc/apt/apt.conf.d
cat > /etc/apt/apt.conf.d/99-loa-android << 'APTEOF'
APT::Sandbox::User "root";
APTEOF

echo "[LOA] Updating APT package index..."
apt-get update

echo "[LOA] Installing KDE Plasma Mobile, KWin Wayland, seatd, and system utilities..."
apt-get install -y --no-install-recommends \
    plasma-mobile \
    plasma-mobile-core \
    plasma-mobile-tweaks \
    qml6-module-org-kde-kirigamiaddons-formcard \
    kwin-wayland \
    maliit-keyboard \
    konsole \
    powerdevil \
    seatd \
    udev \
    dbus \
    dbus-x11 \
    xwayland \
    weston \
    wlr-randr \
    fonts-dejavu-core \
    librsvg2-common \
    qt6-svg-plugins \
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
    dhcpcd-base \
    iproute2 \
    rfkill \
    iw \
    sudo \
    ca-certificates \
    curl

# Create default non-root user 'loa' if it does not exist
if ! id loa >/dev/null 2>&1; then
    echo "[LOA] Creating user 'loa'..."
    useradd -m -s /bin/bash -G sudo,video,input,render,audio loa 2>/dev/null || \
    useradd -m -s /bin/bash -G sudo,video,input loa
    echo "loa:loa" | chpasswd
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
        MESA_KGSL_URL="https://github.com/lfdevs/mesa-for-android-container/releases/download/mesa-27.0.0-devel-20261129-r1/mesa-for-android-container_27.0.0-devel-20261129-r1_debian_trixie_arm64.tar.gz"
        echo "[LOA] Installing Adreno Turnip KGSL + Zink runtime from mesa-for-android-container..."
        if curl -fsSL -o /tmp/mesa-kgsl.tar.gz "$MESA_KGSL_URL"; then
            tar -xzf /tmp/mesa-kgsl.tar.gz -C /
            rm -f /tmp/mesa-kgsl.tar.gz
            ldconfig 2>/dev/null || true
            echo "[LOA] Adreno Turnip KGSL + Zink installed."
        else
            echo "[LOA] Warning: Failed to download Turnip KGSL runtime; falling back to default Mesa."
        fi
    fi
fi

echo ""
echo "============================================================================"
echo " LOA Debian + KDE Plasma Mobile setup complete."
echo "============================================================================"
echo "Exit the chroot and start the graphical session from an Android/AOSP root shell:"
echo "  sh /data/local/tmp/loa.sh"
echo "============================================================================"
