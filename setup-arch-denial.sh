#!/bin/sh
# ============================================================================
#  LOA (Linux on Android) - Arch Linux + Denial WM Provisioning Script
#  Run inside the Arch Linux ARM64 chroot deployed by android_chroot.
# ============================================================================

set -eu

export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: This script must be run as root inside the Arch Linux chroot." >&2
    exit 1
fi

# Ensure DNS works inside Android chroots (replace dangling systemd-resolved symlink)
if [ -L /etc/resolv.conf ] && [ ! -e /etc/resolv.conf ]; then
    rm -f /etc/resolv.conf
fi
if [ ! -f /etc/resolv.conf ] || ! grep -q nameserver /etc/resolv.conf 2>/dev/null; then
    printf 'nameserver 8.8.8.8\nnameserver 1.1.1.1\n' > /etc/resolv.conf
fi

# Disable pacman sandbox and CheckSpace in Android chroots
sed -i 's/^CheckSpace/#CheckSpace/' /etc/pacman.conf 2>/dev/null || true
if grep -q '^#DisableSandbox' /etc/pacman.conf 2>/dev/null; then
    sed -i 's/^#DisableSandbox/DisableSandbox/' /etc/pacman.conf
elif ! grep -q '^DisableSandbox' /etc/pacman.conf 2>/dev/null; then
    sed -i '/^\[options\]/a DisableSandbox' /etc/pacman.conf
fi

# Configure official Denial WM aarch64 repository
if ! grep -q '^\[denial\]' /etc/pacman.conf 2>/dev/null; then
    printf '\n[denial]\nSigLevel = Never\nServer = https://packages.denialwm.org/arch/aarch64\n' >> /etc/pacman.conf
fi

echo "[LOA] Initializing pacman keyring and updating Arch Linux packages..."
pacman-key --init 2>/dev/null || true
pacman-key --populate archlinuxarm 2>/dev/null || pacman-key --populate archlinux 2>/dev/null || true
pacman -Syu --noconfirm

echo "[LOA] Installing Denial WM, Flutter engine, seatd, Mesa, and system utilities..."
pacman -S --noconfirm --needed \
    denial \
    kitty \
    seatd \
    dbus \
    polkit \
    xorg-xwayland \
    mesa \
    mesa-utils \
    vulkan-tools \
    vulkan-freedreno \
    ttf-dejavu \
    noto-fonts \
    wpa_supplicant \
    networkmanager \
    python-dbus \
    python-gobject \
    dhcpcd \
    iproute2 \
    iw \
    sudo \
    curl

# Create default non-root user 'loa' and set default lockscreen PIN (1234)
echo "root:1234" | chpasswd
if ! id loa >/dev/null 2>&1; then
    echo "[LOA] Creating user 'loa'..."
    useradd -m -s /bin/bash -G wheel,video,input,render,audio loa 2>/dev/null || \
    useradd -m -s /bin/bash -G wheel,video,input loa
    echo "loa:1234" | chpasswd
    mkdir -p /etc/sudoers.d
    echo "loa ALL=(ALL) NOPASSWD:ALL" > /etc/sudoers.d/loa
    chmod 0440 /etc/sudoers.d/loa
fi

# Configure default Kitty shell inside chroot
mkdir -p /root/.config/kitty
cat > /root/.config/kitty/kitty.conf << 'KEOF'
shell /bin/bash
font_size 13.0
KEOF

echo ""
echo "============================================================================"
echo " LOA Arch Linux + Denial WM setup complete."
echo "============================================================================"
echo "Exit the chroot and start the graphical session from an Android/AOSP root shell:"
echo "  LOA_DISTRO=archlinux LOA_DESKTOP=denial sh /data/local/tmp/loa.sh"
echo "============================================================================"
