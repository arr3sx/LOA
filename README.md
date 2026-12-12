# LOA: Linux on Android

![A tablet running Debian natively via DRM/KMS](./media/20260704_000004.jpg.jpeg)

**LOA (Linux on Android)** is a universal, device-agnostic framework for running a full **Debian + KDE Plasma Mobile** (or **Phosh**) Wayland desktop natively on Android and AOSP-based devices via DRM/KMS, without removing the host operating system or requiring device-specific kernel or system builds.

## Core Architecture & Philosophy

- **Universal Compatibility:** Designed for any Android or AOSP-based device with kernel DRM/KMS support and root access.
- **Zero Host Modification:** Preserves the existing Android/AOSP installation without flashing custom kernels or modifying system partitions.
- **Autonomous Runtime Detection:** Automatically detects the composer HAL service, active DRM display output, panel backlight, touchscreen input device, and GPU acceleration capabilities at launch (`device.conf` is optional for overrides).
- **Hardware Acceleration:** Prioritizes official drivers — Mesa Turnip KGSL + Zink on Qualcomm Adreno, mainline Mesa GBM/GLES2 where available, or official ARM `libmali` — with automatic fallback to `virgl_test_server_android` (`virpipe`), software rendering (`pixman` / KWin `QPainter`), and standalone Weston DRM.
- **KDE Plasma Mobile & Phosh:** Defaults to **KDE Plasma Mobile** (`kwin_wayland` + `startplasma-mobile` + `maliit-keyboard`) when installed, with full support for **Phosh** (`phoc` + `phosh` + `squeekboard`) via `LOA_DESKTOP=phosh`.
- **Hardware Probe Mode:** Run `/data/local/tmp/loa.sh --probe` to inspect detected display backends, GPU profiles, and the selected rendering method without stopping Android/AOSP services.

## Quick Start

1. **Deploy the Debian chroot** using `android_chroot` from a host machine with ADB and root access on the target device:
   ```bash
   python3 ../android_chroot/android_chroot.py -d debian -r trixie
   ```
2. **Provision Debian + KDE Plasma Mobile inside the chroot** (or use `setup-debian-phosh.sh` for Phosh):
   ```bash
   adb push setup-debian-plasma-mobile.sh /data/local/tmp/setup-debian-plasma-mobile.sh
   adb shell "su -c 'cp /data/local/tmp/setup-debian-plasma-mobile.sh /data/local/chroot/debian/root/ && /data/local/bin/android_chroot_debian'"
   # Inside chroot:
   sh /root/setup-debian-plasma-mobile.sh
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
