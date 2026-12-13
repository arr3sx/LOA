#!/bin/sh
# ============================================================================
#  LOA (Linux on Android) - Arch Linux + Denial WM Provisioning Script
#  Run inside the Arch Linux ARM64 chroot deployed by android_chroot.
# ============================================================================

set -eu
umask 022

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
DENIAL_PACKAGE=denial
if [ -d /root/loa-candidate ] && ls /root/loa-candidate/denial-[0-9]*-aarch64.pkg.tar.zst >/dev/null 2>&1; then
    DENIAL_PACKAGE=""
fi
pacman -S --noconfirm --needed $DENIAL_PACKAGE \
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
    curl \
    libarchive \
    libinput \
    wayland-utils \
    grim \
    pipewire \
    pipewire-pulse \
    wireplumber \
    alsa-utils \
    bluez \
    bluez-utils \
    upower

# Give D-Bus and networking a stable, installation-specific machine identity.
[ -s /etc/machine-id ] || rm -f /etc/machine-id
dbus-uuidgen --ensure=/etc/machine-id
if [ "$(cat /etc/hostname 2>/dev/null)" = "LXC_NAME" ]; then
    printf 'loa\n' > /etc/hostname
fi

python3 /root/loa-helpers/loa-mounts.py

if [ -z "$DENIAL_PACKAGE" ]; then
    pacman -U --noconfirm --needed /root/loa-candidate/*.pkg.tar.zst
    # Keep the explicitly selected engine/compositor pair together across updates.
    if ! grep -q '^IgnorePkg.*denial' /etc/pacman.conf; then
        sed -i '/^\[options\]/a IgnorePkg = denial denial-flutter-engine denial-plugin-manager' /etc/pacman.conf
    fi
fi

# The desktop is an ordinary Linux user; root is reserved for provisioning.
python3 /root/loa-helpers/loa-user.py
for group in wheel video input render audio; do
    getent group "$group" >/dev/null || groupadd --system "$group"
    usermod -aG "$group" loa
done
for gid in 3003 3004; do
    getent group "$gid" >/dev/null || groupadd -g "$gid" "android-$gid"
    group=$(getent group "$gid" | cut -d: -f1)
    usermod -aG "$group" loa
done
# Match device group IDs at runtime rather than naming a phone model or SoC.
for device in /dev/kgsl-3d0 /dev/mali0 /dev/dri/render* /dev/snd/controlC* /dev/input/event*; do
    [ -e "$device" ] || continue
    gid=$(stat -c %g "$device")
    [ "$gid" -ne 0 ] || continue
    getent group "$gid" >/dev/null || groupadd -g "$gid" "device-$gid"
    group=$(getent group "$gid" | cut -d: -f1)
    usermod -aG "$group" loa
done
# Regular password-authenticated sudo is available; no blanket NOPASSWD grant.
mkdir -p /etc/sudoers.d
printf 'loa ALL=(ALL:ALL) ALL\n' > /etc/sudoers.d/loa
chmod 0440 /etc/sudoers.d/loa
mkdir -p /home/loa/.config/kitty
if [ ! -f /home/loa/.config/kitty/kitty.conf ]; then
    printf 'shell /bin/bash\nfont_size 13.0\n' > /home/loa/.config/kitty/kitty.conf
fi
chown -R loa:loa /home/loa/.config
mkdir -p /etc/dbus-1/system.d
cat > /etc/dbus-1/system.d/loa.conf << 'DBUSEOF'
<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-BUS Bus Configuration 1.0//EN" "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
<busconfig>
  <policy user="loa">
    <allow send_destination="org.freedesktop.login1"/>
    <allow send_destination="org.freedesktop.NetworkManager"/>
    <allow send_destination="org.freedesktop.UPower"/>
  </policy>
</busconfig>
DBUSEOF
install -Dm755 /root/loa-helpers/loa-auth.py /usr/local/lib/loa/auth.py
cat > /etc/pam.d/loa-auth << 'PAMEOF'
auth include system-auth
account include system-auth
PAMEOF
cat > /etc/pam.d/loa-denial << 'PAMEOF'
auth required pam_exec.so expose_authtok quiet /usr/bin/python3 /usr/local/lib/loa/auth.py --client
account required pam_permit.so
PAMEOF
install -Dm755 /root/loa-helpers/loa-exec.py /usr/local/lib/loa/exec.py
install -Dm755 /root/loa-helpers/loa-display.py /usr/local/lib/loa/display.py
install -Dm755 /root/loa-helpers/loa-network.py /usr/local/lib/loa/network.py
mkdir -p /etc/NetworkManager/dispatcher.d
printf '#!/bin/sh\nexec /usr/bin/python3 /usr/local/lib/loa/network.py "$@"\n' > /etc/NetworkManager/dispatcher.d/90-loa-routes
chmod 0755 /etc/NetworkManager/dispatcher.d/90-loa-routes

# Install the shared login1 compatibility service used by the runtime.
install -Dm755 /root/loa-helpers/loa-login1.py /usr/local/bin/loa-logind-backlight.py
install -Dm755 /root/loa-helpers/loa-udev.py /usr/local/lib/loa/udev.py

# Allow system D-Bus to start inside Android chroot without dropping capabilities
[ -f /usr/share/dbus-1/system.conf ] && sed -i '/<user>/d' /usr/share/dbus-1/system.conf 2>/dev/null || true

# Stage compatible libudev.so.1 (avoids systemd 259 Protocol driver not attached on Android kernels)
mkdir -p /usr/local/lib /usr/local/share/vulkan/icd.d
if [ ! -f /usr/local/lib/libudev.so.1 ]; then
    echo "[LOA] Staging Android-compatible libudev.so.1..."
    mkdir -p /tmp/loa-udev
    curl -fsSL -o /tmp/loa-udev/Packages.gz https://deb.debian.org/debian/dists/trixie/main/binary-arm64/Packages.gz
    gzip -dc /tmp/loa-udev/Packages.gz > /tmp/loa-udev/Packages
    UDEV_DEB=$(awk '/^Package: libudev1$/{f=1} f && /^Filename:/{print $2; exit}' /tmp/loa-udev/Packages)
    if [ -n "$UDEV_DEB" ] && curl -fsSL -o /tmp/loa-udev/libudev1.deb "https://deb.debian.org/debian/${UDEV_DEB}"; then
        bsdtar -xf /tmp/loa-udev/libudev1.deb -C /tmp/loa-udev
        bsdtar -xf /tmp/loa-udev/data.tar.* -C /tmp/loa-udev
        cp -L /tmp/loa-udev/usr/lib/aarch64-linux-gnu/libudev.so.1 /usr/local/lib/libudev.so.1
    else
        echo "ERROR: Could not download compatible libudev." >&2
        exit 1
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
    else
        echo "ERROR: Could not download the Adreno KGSL driver." >&2
        exit 1
    fi
    rm -rf /tmp/loa-mesa
fi

# Android kernels typically disable SYSV IPC (CONFIG_SYSVIPC=n), breaking stock fakeroot
# during makepkg/AUR builds (paru/yay). Build fakeroot-tcp into /usr/local if needed.
if command -v fakeroot >/dev/null 2>&1 && ! /usr/local/bin/fakeroot true >/dev/null 2>&1; then
    if ! fakeroot true >/dev/null 2>&1; then
        echo "[LOA] Stock fakeroot failed (no SYSV IPC); building fakeroot-tcp into /usr/local..."
        pacman -S --needed --noconfirm base-devel autoconf automake libtool >/dev/null 2>&1 || true
        rm -rf /tmp/loa-fakeroot-tcp && mkdir -p /tmp/loa-fakeroot-tcp
        if curl -fsSL "https://salsa.debian.org/clint/fakeroot/-/archive/upstream/1.37.2/fakeroot-upstream-1.37.2.tar.gz" -o /tmp/loa-fakeroot-tcp/fakeroot.tar.gz; then
            (
                cd /tmp/loa-fakeroot-tcp
                tar xf fakeroot.tar.gz --strip-components=1
                TMPDIR=/tmp ./bootstrap >/dev/null 2>&1 || true
                TMPDIR=/tmp ./configure --prefix=/usr/local --libdir=/usr/local/lib/libfakeroot --with-ipc=tcp --disable-static >/dev/null
                make -j"$(nproc 2>/dev/null || echo 2)" >/dev/null
                make install-exec >/dev/null
            ) || echo "[LOA] Warning: fakeroot-tcp build failed; AUR makepkg may require manual fakeroot-tcp setup." >&2
        fi
        rm -rf /tmp/loa-fakeroot-tcp
    fi
fi

echo ""
echo "============================================================================"
command -v denial-session >/dev/null
[ -s /usr/local/lib/libudev.so.1 ]
echo " LOA Arch Linux + Denial WM setup complete."
echo "============================================================================"
echo "Exit the chroot and start the graphical session from an Android/AOSP root shell:"
echo "  LOA_DISTRO=archlinux LOA_DESKTOP=denial sh /data/local/tmp/loa/loa.sh"
echo "============================================================================"
