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

# Install org.freedesktop.login1 D-Bus brightness bridge for Denial Settings
mkdir -p /usr/local/bin
cat > /usr/local/bin/loa-logind-backlight.py << 'PYEOF'
#!/usr/bin/env python3
import dbus, dbus.service, dbus.mainloop.glib
from gi.repository import GLib

dbus.mainloop.glib.DBusGMainLoop(set_as_default=True)
bus = dbus.SystemBus()
name = dbus.service.BusName("org.freedesktop.login1", bus)

class Manager(dbus.service.Object):
    @dbus.service.method("org.freedesktop.login1.Manager", in_signature="u", out_signature="o")
    def GetSessionByPID(self, pid):
        return dbus.ObjectPath("/org/freedesktop/login1/session/auto")

    @dbus.service.method("org.freedesktop.login1.Manager", in_signature="s", out_signature="o")
    def GetSession(self, sid):
        return dbus.ObjectPath("/org/freedesktop/login1/session/auto")

class Session(dbus.service.Object):
    @dbus.service.method("org.freedesktop.login1.Session", in_signature="ssu", out_signature="")
    def SetBrightness(self, subsystem, dev_name, brightness):
        path = f"/sys/class/{subsystem}/{dev_name}/brightness"
        with open(path, "w") as f:
            f.write(str(int(brightness)))

    @dbus.service.method("org.freedesktop.login1.Session", in_signature="b", out_signature="")
    def SetLockedHint(self, locked):
        pass

Manager(bus, "/org/freedesktop/login1")
Session(bus, "/org/freedesktop/login1/session/auto")
GLib.MainLoop().run()
PYEOF
chmod +x /usr/local/bin/loa-logind-backlight.py

# Allow system D-Bus to start inside Android chroot without dropping capabilities
[ -f /usr/share/dbus-1/system.conf ] && sed -i '/<user>/d' /usr/share/dbus-1/system.conf 2>/dev/null || true

# Stage compatible libudev.so.1 (avoids systemd 259 Protocol driver not attached on Android kernels)
mkdir -p /usr/local/lib /usr/local/share/vulkan/icd.d
if [ ! -f /usr/local/lib/libudev.so.1 ]; then
    echo "[LOA] Staging Android-compatible libudev.so.1..."
    mkdir -p /tmp/loa-udev
    UDEV_DEB=$(curl -fsSL https://deb.debian.org/debian/dists/trixie/main/binary-arm64/Packages.gz | gzip -dc | awk '/^Package: libudev1$/{f=1} f && /^Filename:/{print $2; exit}')
    if [ -n "$UDEV_DEB" ] && curl -fsSL -o /tmp/loa-udev/libudev1.deb "https://deb.debian.org/debian/${UDEV_DEB}"; then
        bsdtar -xf /tmp/loa-udev/libudev1.deb -C /tmp/loa-udev
        bsdtar -xf /tmp/loa-udev/data.tar.* -C /tmp/loa-udev
        cp -L /tmp/loa-udev/usr/lib/aarch64-linux-gnu/libudev.so.1 /usr/local/lib/libudev.so.1 2>/dev/null || true
    fi
    rm -rf /tmp/loa-udev
fi

# Install Adreno Turnip KGSL ICD for Qualcomm Adreno devices
if [ -e /dev/kgsl-3d0 ] && [ ! -f /usr/local/lib/libvulkan_freedreno.so ]; then
    echo "[LOA] Adreno KGSL (/dev/kgsl-3d0) detected; installing Turnip KGSL Vulkan driver..."
    MESA_KGSL_URL="https://github.com/lfdevs/mesa-for-android-container/releases/download/mesa-27.0.0-devel-20261129-r1/mesa-for-android-container_27.0.0-devel-20261129-r1_debian_trixie_arm64.tar.gz"
    mkdir -p /tmp/loa-mesa
    if curl -fsSL -o /tmp/loa-mesa/mesa.tar.gz "$MESA_KGSL_URL"; then
        tar -xzf /tmp/loa-mesa/mesa.tar.gz -C /tmp/loa-mesa
        cp /tmp/loa-mesa/usr/lib/aarch64-linux-gnu/libvulkan_freedreno.so /usr/local/lib/libvulkan_freedreno.so
        cat > /usr/local/share/vulkan/icd.d/freedreno_icd.aarch64.json << 'ICDEOF'
{
    "ICD": {
        "api_version": "1.4.305",
        "library_path": "/usr/local/lib/libvulkan_freedreno.so"
    },
    "file_format_version": "1.0.0"
}
ICDEOF
    fi
    rm -rf /tmp/loa-mesa
fi

echo ""
echo "============================================================================"
echo " LOA Arch Linux + Denial WM setup complete."
echo "============================================================================"
echo "Exit the chroot and start the graphical session from an Android/AOSP root shell:"
echo "  LOA_DISTRO=archlinux LOA_DESKTOP=denial sh /data/local/tmp/loa/loa.sh"
echo "============================================================================"
