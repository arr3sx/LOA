# Live validation — 13 December 2026

These are physical-device results, not inferred support claims. Tests used newly downloaded `archlinux/current/arm64/default` LXC root filesystems (build `20261213_04:54`) and matching Denial candidate packages from [CI run 49015609898](https://github.com/denialwm/denial/actions/runs/49015609898).

The original root filesystems were preserved outside the installation path. Testing included an initial clean deployment, iterative runtime fixes, ordinary-user sessions, normal Android restoration, and a further clean installation through the host CLI. Deliberate device reboots were used to clear old shared mount state; no forced unmount or SIGKILL was used to recover those mounts.

## Devices and packages

| Item | Redmi Note 11 | Galaxy Tab A9+ |
| --- | --- | --- |
| Model | 2201117TG | SM-X210 |
| Host | AOSP-based LineageOS, SDK 37 | Android 15 One UI, SDK 35 |
| Kernel | 4.19.325-Lineage | 5.4.249-qgki |
| GPU | Adreno 610 / KGSL | Adreno 619 / KGSL |
| DRM connector | DSI-1 | DSI-1 |
| Denial | `0.2.1.r910.g76f56911-0` | Same |
| Flutter engine | `1:0.2.1.r910.g76f56911-0` | Same |
| Linux desktop user | loa, UID 60000 | loa, UID 60000 |

## Results

| Check | Redmi Note 11 | Galaxy Tab A9+ |
| --- | --- | --- |
| New rootfs extraction and package provisioning | Passed | Passed |
| Candidate bundle checksum verification | Passed | Passed |
| Ordinary-user compositor and Wayland socket | Passed | Passed |
| Inherited effective/permitted/ambient capabilities | Explicitly cleared; all zero | Same |
| PAM authentication and account checks as the desktop UID | Passed through scoped broker; interactive lock-screen unlock confirmed | Same |
| Password-authenticated sudo | Passed | Blocked by stock Samsung kernel (`CONFIG_SECURITY_DEFEX=y` prevents setuid root-group transition under `/data`) |
| Actual compositor output mode | 1080 × 2400 at 90.000 Hz | 1200 × 1920 at 90.000 Hz |
| Native Wayland gears under loa | 87.859–90.000 FPS in sampled intervals | 88.782–90.000 FPS in sampled intervals |
| Touch | User confirmed correct | User-guided calibration; user confirmed correct |
| Display transform | normal | 90, selected for landscape with charging port on the right |
| Wi-Fi scan and association | Passed | Passed |
| HTTPS from ordinary Linux user | Passed after DHCP route and scoped Android UID policy setup | Passed after scoped Android UID policy setup |
| login1 brightness bridge and invalid-path rejection | Passed | Passed |
| PipeWire control connection | Passed; audible output not established | Same |
| Android framework audio quiesce | audioserver stopped; vendor service retained | Same; no watchdog reboot during takeover |
| Power-key input ownership | Denial logged the event | Denial logged the event |
| Actual KMS screen-off | Failed: downstream driver `EINVAL` | Same |
| Normal Android service restoration | Verified repeatedly | Verified repeatedly; transient USB reconnection |
| Prior SELinux mode restoration | Enforcing restored | Enforcing restored |
| Scoped UID network-policy restoration | Prior background deny restored; snapshot removed | Same |

The gears figures are short samples, not sustained performance, battery-life, or thermal measurements. FPS alone does not establish every application's responsiveness.

## Fixes established during testing

- Detach the entire background launch group so ADB does not time out after a successful start.
- Provide a scoped local PAM broker for non-root screen-lock authentication, preserving the distro's PAM authentication/account checks instead of relaxing locked kernel securebits.
- Run the desktop as a normal Linux account, with a separate UID outside Android's system-account range and a user-chosen password. Explicitly clear inherited effective, permitted, inheritable, and ambient capabilities; some Android builds lock securebits that otherwise preserve capabilities across UID changes.
- Route power keys through capability-based udev keyboard metadata to Denial; remove LOA's independent listener.
- Derive touch orientation from explicit user taps, keeping imprecise taps from introducing scale or shear.
- Stop the framework network manager during Linux Wi-Fi ownership, and start Linux's dispatcher explicitly without depending on systemd activation.
- Supply missing DHCP routes through a NetworkManager dispatcher using the actual lease, only when the relevant routes are absent.
- Save and restore Android allowlist rules only for the dedicated Linux UID through Connectivity APIs; do not disable the global firewall.
- Enable standard setuid tools only on the private guest root bind mount, keeping Android's /data mount nosuid. The tested Samsung kernel still rejects sudo's root-group transition because of its locked securebits; that policy is not overridden.
- Make the guest root mount private and the guest /dev tree recursively slave so devpts/tmpfs mounts cannot propagate into Android.
- Restore Android services and prior security-property values on normal exit, without force-killing applications.

## Remaining limits

The tested Denial build's `Scanout::power_off()` calls Smithay's DRM surface clear. Both tested downstream Qualcomm drivers reject that transaction:

```text
power button requested compositor-owned display power toggle
Failed to commit on clear_state ... Invalid argument (os error 22)
```

This reproduces both from idle screen-off and from a power-key event. LOA does not hide the failure with a second power policy or a backlight-write listener. A compositor/driver fix is required for reliable native screen-off on this combination.

Full kernel suspend/resume, battery endurance, native speaker/microphone routing, Bluetooth, mobile data, cameras, and arbitrary USB peripherals were not fully validated. PipeWire startup does not prove audible output. The lightweight login1 compatibility service handles brightness/session hints; it is not a complete logind implementation.

Some chroot integrations emit systemd syscall/activation, RealtimeKit, scheduling, or document-portal/FUSE warnings. These are not classified as fully working merely because the desktop starts. This revision is suitable for continued device testing; it is not represented as universally ready for daily use.

Private Wi-Fi credentials, user passwords, raw device logs, and device serial numbers are intentionally excluded from this report.
