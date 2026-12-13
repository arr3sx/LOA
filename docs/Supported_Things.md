# Supported environments

## Recommended installation

The automated path is **Arch Linux ARM64 (`archlinux/current`) + Denial WM**. It requires root access and a usable DRM/KMS device. Kernel version, Android version, or GPU model alone cannot prove compatibility.

The host CLI uses Python's standard library on Linux, macOS, and Windows, plus an external `adb` executable. Root filesystem deployment is handled by the sibling android_chroot project.

## Other environments

Debian, Ubuntu, Fedora, and Alpine are listed as potential root filesystem environments by `--compat`; this is not an automated Denial installation guarantee. LOA rejects non-Arch `--install` requests rather than reporting an unprovisioned desktop as installed.

The `installers/` directory retains manual Arch/Hyprland and Debian/Phosh or Plasma Mobile provisioning scripts. These are advanced alternatives and do not have the same recorded Denial validation.

## Graphics

| Hardware path | Expected approach | Validation boundary |
| --- | --- | --- |
| Qualcomm KGSL | Turnip KGSL + Zink | Recorded Denial results on Adreno 610/619. |
| Mainline DRM render node | Matching Mesa driver | Depends on kernel and userspace support. |
| ARM Mali | Matching libmali, virpipe, or software | Prior Linux rendering results do not establish Denial compatibility. |
| Framebuffer only | Separate fbdev environment | Not supported by the recommended Denial DRM workflow. |

See [recorded device results](Tested_Devices.md) for actual session evidence. Android OEM firmware and AOSP-based builds can behave differently even on the same hardware.
