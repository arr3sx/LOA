# LOA — Linux on Android

Run a Linux Wayland desktop on the built-in display of a rooted Android or AOSP-based device. **Denial WM is the primary desktop**, with mobile and desktop profiles. Linux renders directly through DRM/KMS while LOA temporarily hands over Android's display, input, framework audio, and optionally networking.

![Linux running on a tablet](media/20260704_000004.jpg.jpeg)

## Install and start

You need a rooted ARM64 device with usable DRM/KMS, USB debugging, internet access, and a computer with Git, Python 3.10 or newer, and Android Platform Tools (`adb`). Detection is not a guarantee of compatibility.

```bash
git clone https://github.com/arr3sx/android_chroot.git
git clone https://github.com/arr3sx/LOA.git
cd LOA
adb devices -l
python3 loa.py
```

Replace `DEVICE_SERIAL` with your ADB serial. Installation asks you to choose your Linux username (default: `loa`, or pass `--user NAME`) and password; there is **no shared default password**.

```bash
# 0. Analyze hardware compatibility and see what works on your device
python3 loa.py --advisor

# 1. First-time install (Arch Linux ARM64 + Denial WM)
python3 loa.py --serial DEVICE_SERIAL --install

# 2. Deploy runtime and launch Denial WM (mobile or desktop profile)
python3 loa.py --serial DEVICE_SERIAL --push --launch --profile mobile

# 3. Inspect live session health (audio, Wi-Fi, battery, sudo)
python3 loa.py --serial DEVICE_SERIAL --status

# 4. Stop Linux cleanly and restore Android
python3 loa.py --serial DEVICE_SERIAL --stop
```

On Windows, use `python` if `python3` is unavailable. If only one device is connected, `--serial DEVICE_SERIAL` can be omitted. `--install` provisions Arch Linux ARM64 + Denial and refuses to overwrite an existing rootfs. Use `--provision` to update an existing installation.

**[Read the installation guide](docs/Manual_Install_Guide.md)** for the tested 90 Hz candidate, display calibration, password changes, updates, and recovery.

## Designed around Linux

- The desktop runs as the ordinary `loa` user. Root handles mounts and service handover; Linux capabilities are explicitly cleared before starting the user session. Password-authenticated sudo depends on host-kernel support.
- Power keys, reboot, and power-off are handled by Denial via `org.freedesktop.login1` (`Inhibit`, `CanReboot`/`Reboot`, `CanPowerOff`/`PowerOff`). LOA has no separate power-key listener or backlight toggle.
- NetworkManager and wpa_supplicant manage Wi-Fi by default. Android network permissions for the dedicated Linux UID are saved, temporarily adjusted through Connectivity APIs, and restored on exit. Set `LOA_WIFI_HANDOFF=0` to retain Android network ownership.
- PipeWire and WirePlumber start with automatic Android mixer XML speaker routing (`helpers/loa-audio.py` parsing Qualcomm `mixer_paths*.xml` or Unisoc `audio_route.xml`) and expose a `Device Speaker` ALSA sink when an ALSA card is present.
- Hardware is discovered from kernel interfaces. No device serial, model-specific rotation, touchscreen matrix, or Wi-Fi credential is embedded in the runtime.
- An explicit setup wizard records the user's rotation and derives touch orientation from three corner taps.
- Hyprland, Plasma Mobile, and Phosh launchers remain available for manual installations.

## Current validation and limits

Clean Arch installations were exercised on Redmi Note 11 and Galaxy Tab A9+. The tested Denial development build reports **90 Hz** on both, with native Wayland gears around **88 FPS** and **90 FPS**, respectively, under the normal Linux user. Tab A9+ touch calibration was confirmed interactively by the user.

**This is still experimental, not a universal daily-use guarantee.** The tested Denial build receives power-button events but its KMS screen-off transaction fails with `EINVAL` on both tested downstream Qualcomm drivers. Full suspend, native audio playback, and all application/portal integrations are not established. See the [live test report](docs/Live_Test_Report.md) for precise results and limitations.

Normal exit restores services and the prior SELinux and Rescue Party settings. Abrupt process death or power loss can bypass cleanup. The Linux environment shares the host kernel and devices; it is not a security sandbox.

## Documentation

- [Installation and first launch](docs/Manual_Install_Guide.md)
- [Configuration and touch calibration](docs/Configuration.md)
- [Troubleshooting](docs/Troubleshooting.md)
- [Live test report](docs/Live_Test_Report.md)
- [Supported environments](docs/Supported_Things.md)
- [Recorded device results](docs/Tested_Devices.md)
- [Untested devices](docs/Untested_Devices.md)
- [Project structure and checks](docs/Development.md)

```text
loa.py                 Host diagnostics, installation, setup, launch, and stop
loa.sh                 Privileged device session supervisor
lib/                   Hardware discovery, Android handover, Linux session
helpers/               Linux user, udev, display, network, and login1 helpers
installers/            Distribution and desktop provisioning scripts
device.conf.example    Optional explicit device overrides
docs/                  User guides, architecture, and validation records
tests/                 Host-side regression checks
media/                 Project photographs
```

Deployment installs the complete runtime in `/data/local/tmp/loa/` and preserves its existing `device.conf`. Sending `loa.sh` alone is insufficient. See [LICENSE](LICENSE).
