# LOA: Linux on Android

![A tablet running Debian natively via DRM/KMS](./media/20260704_000004.jpg.jpeg)

**LOA (Linux on Android)** is a universal, device-agnostic framework for running a full **Debian + Phosh** Wayland desktop natively on Android and AOSP-based devices via DRM/KMS, without removing the host operating system or requiring device-specific kernel or system builds.

## Core Architecture & Philosophy

- **Universal Compatibility:** Designed for any Android or AOSP-based device with kernel DRM/KMS support and root access.
- **Zero Host Modification:** Preserves the existing Android/AOSP installation without flashing custom kernels or modifying system partitions.
- **Autonomous Runtime Detection:** Automatically detects the composer HAL service, active DRM display output, panel backlight, touchscreen input device, and GPU acceleration capabilities at launch (`device.conf` is optional for overrides).
- **Hardware Acceleration:** Automatically configures Mesa Turnip + Zink (`vulkan`) on supported Qualcomm Adreno devices when Vulkan ICDs are installed, with safe fallback to software rendering (`pixman`) where kernel/userspace GPU drivers are unavailable.
- **Phosh Desktop Environment:** Uses `phoc` (wlroots-based Wayland compositor), `phosh`, and `squeekboard` for a mobile-first Linux desktop experience.

## Quick Start

1. **Deploy the Debian chroot** using `android_chroot` from a host machine with ADB and root access on the target device:
   ```bash
   python3 ../android_chroot/android_chroot.py -d debian -r trixie
   ```
2. **Provision Debian + Phosh inside the chroot:**
   ```bash
   adb push setup-debian-phosh.sh /data/local/chroot/debian/root/setup-debian-phosh.sh
   adb shell "su -c '/data/local/bin/android_chroot debian'"
   # Inside chroot:
   bash /root/setup-debian-phosh.sh
   ```
3. **Launch LOA from an Android/AOSP root shell:**
   ```bash
   adb push loa.sh /data/local/tmp/loa.sh
   adb shell "su -c 'chmod +x /data/local/tmp/loa.sh && /data/local/tmp/loa.sh'"
   ```

For full instructions, optional `device.conf` overrides, and troubleshooting, see the [Installation Guide](./docs/Manual_Install_Guide.md).

## Documentation

- [Installation Guide](./docs/Manual_Install_Guide.md)
- [Supported Environments](./docs/Supported_Things.md)
- [Tested Devices](./docs/Tested_Devices.md)
- [Untested Devices](./docs/Untested_Devices.md)
