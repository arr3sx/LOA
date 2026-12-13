# LOA: Linux on Android

![A tablet running Linux natively via DRM/KMS](./media/20260704_000004.jpg.jpeg)

**LOA (Linux on Android)** is a modular, device-agnostic framework for running **[Denial WM](https://github.com/denialwm/denial)** (Flutter Impeller + Smithay Wayland compositor, with optional Hyprland / KDE Plasma Mobile / Phosh profiles) natively on rooted Android and AOSP-based devices via DRM/KMS, without wiping the host operating system or flashing device-specific builds.

## Modular Architecture

- `loa.py`: Cross-platform host analyzer, installer, and launcher (Linux/macOS/Windows, Python 3 stdlib only). Detects SoC, GPU, DRM/KMS output, touchscreen, backlight, and chroots; deploys rootfs environments using [android_chroot](https://github.com/arr3sx/android_chroot) (`--install`) and pushes the modular LOA runtime (`--push`).
- `loa.sh`: Modular device-side entry point sourcing:
  - `lib/hardware.sh`: Root + AID_INET (`3003`/`3004`) setup, chroot resolution (`archlinux`, `debian`, `ubuntu`, `fedora`, `alpine`), DRM/KMS, composer HAL, touch, backlight, and GPU detection.
  - `lib/android.sh`: Full Android/AOSP runtime suspension and restoration (`zygote`, `surfaceflinger`, composer HAL, plus audio/media services such as `audioserver`, `mediaserver`, `media.swcodec`, `cameraserver`, and `vendor.audio-hal*` so background Android audio cannot bleed into Linux).
  - `lib/session.sh`: Synthesizes `/run/udev/data` nodes (DRM, input + calibration matrix, backlight, `wlan0`), starts system D-Bus + `NetworkManager` + `org.freedesktop.login1` brightness bridge (`loa-logind-backlight.py`), starts `KEY_POWER` wake/sleep toggle, configures hardware GPU variables, and launches Denial WM (`mobile` or `desktop` profile).

## Compatible Distributions & Hardware

Chroot rootfs environments are deployed via **[android_chroot](https://github.com/arr3sx/android_chroot)** (`https://images.linuxcontainers.org`):

| Distribution | Release | Denial WM Support |
|---|---|---|
| Arch Linux (`archlinux`) | `current` | First-party `aarch64` repo (`packages.denialwm.org/arch/aarch64`) **[Recommended]** |
| Debian (`debian`) | `trixie` | Official APT repo (`packages.denialwm.org/apt`) |
| Ubuntu (`ubuntu`) | `noble` | Official APT repo (`packages.denialwm.org/apt`) |
| Fedora (`fedora`) | `43` | Official RPM repo (`packages.denialwm.org/rpm/fedora`) |
| Alpine Linux (`alpine`) | `edge` | Community / lightweight musl `arm64` chroot |

### SoC & GPU Acceleration Matrix

- **Qualcomm Adreno (`/dev/kgsl-3d0`):** Hardware-accelerated GLES 3.2 / Vulkan 1.3 via **Mesa Turnip KGSL + Zink** (tested on Snapdragon 695 Adreno 619 & Snapdragon 680 Adreno 610).
- **ARM Mali (`/dev/mali0`):** Native **ARM `libmali`** GBM/Wayland (when matching kernel `mali_kbase` DDK/GPU ID), **ANGLE Vulkan + `virpipe`**, or Denial WM `--software-rendering`.
- **Mainline DRM (`/dev/dri/renderD128`):** Native mainline Mesa (`Panfrost`, `Panthor`, `Freedreno`, `Lima`).

## Quick Start

1. **Inspect connected devices and compatibility:**
   ```bash
   python3 loa.py --compat
   python3 loa.py
   ```
2. **Deploy Arch Linux + Denial WM automatically** (requires sibling [`android_chroot`](https://github.com/arr3sx/android_chroot) repository):
   ```bash
   python3 loa.py --install --distro archlinux --release current
   ```
3. **Launch Denial WM (automatically selects `mobile` for portrait / `desktop` for landscape):**
   ```bash
   python3 loa.py --push --launch --desktop denial --profile mobile
   ```
   Or on the device directly:
   ```sh
   LOA_DISTRO=archlinux LOA_DESKTOP=denial sh /data/local/tmp/loa/loa.sh
   ```

> **Note on High-Refresh Qualcomm `msm_drm` Panels:** Denial WM upstream added the 90 Hz `vrefresh` fallback in [denialwm/denial#403](https://github.com/denialwm/denial/issues/403) (validated in CI build `49015609898`). Until a new tagged release is promoted to the main Arch repo, you can install the validated `dev` `aarch64` candidate package inside the chroot if your `msm_drm` panel reports 36/48 Hz instead of 90 Hz.

## Documentation

- [Installation Guide](./docs/Manual_Install_Guide.md)
- [Supported Environments](./docs/Supported_Things.md)
- [Tested Devices](./docs/Tested_Devices.md)
- [Untested Devices](./docs/Untested_Devices.md)
