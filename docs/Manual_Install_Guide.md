# LOA Installation Guide

This guide describes how to deploy a **Debian + Phosh** desktop environment alongside an existing Android or AOSP-based system using **`android_chroot`**, **`setup-debian-phosh.sh`**, and the autonomous **`loa.sh`** launcher.

LOA renders directly to the device's internal display via kernel **DRM/KMS** and suspends the host Android/AOSP graphics stack only for the duration of the Linux session. No device-specific compilation or system partition modification is required.

---

## 1. Prerequisites

- **Target Device:** An Android or AOSP-based device with **DRM/KMS** kernel support and **root access**.
- **Host Machine:** Python 3 and [Android Platform Tools (`adb`)](https://developer.android.com/tools/releases/platform-tools) with USB debugging enabled on the device.

---

## 2. Deploy the Debian Chroot (`android_chroot`)

From the host machine, deploy a Debian root filesystem to `/data/local/chroot/debian` using `android_chroot.py`:

```bash
python3 ../android_chroot/android_chroot.py -d debian -r trixie
```

Once deployment completes, `/data/local/bin/android_chroot` and `/data/local/chroot/debian` are ready on the device.

---

## 3. Provision Debian + Phosh

Push `setup-debian-phosh.sh` into the chroot and execute it inside the Debian environment:

```bash
adb push setup-debian-phosh.sh /data/local/tmp/setup-debian-phosh.sh
adb shell "su -c 'cp /data/local/tmp/setup-debian-phosh.sh /data/local/chroot/debian/root/setup-debian-phosh.sh && chmod +x /data/local/chroot/debian/root/setup-debian-phosh.sh'"
adb shell "su -c '/data/local/bin/android_chroot debian'"
```

Inside the Debian chroot shell:

```bash
bash /root/setup-debian-phosh.sh
exit
```

`setup-debian-phosh.sh` installs `phosh`, `phoc`, `squeekboard`, `seatd`, `udev`, `dbus`, `xwayland`, `wlr-randr`, Mesa/Vulkan drivers (`mesa-vulkan-drivers`, `libgl1-mesa-dri`, `libegl-mesa0`, `libgles2-mesa`), and diagnostic utilities (`vulkan-tools`, `mesa-utils`, `evtest`, `lsof`).

---

## 4. Launch LOA (`loa.sh`)

Push `loa.sh` (and optionally `script.sh` for legacy invocation compatibility) to the device:

```bash
adb push loa.sh /data/local/tmp/loa.sh
adb shell "su -c 'chmod +x /data/local/tmp/loa.sh'"
```

Start the graphical Debian + Phosh session:

```bash
adb shell "su -c '/data/local/tmp/loa.sh'"
```

At launch, `loa.sh` automatically:
1. Locates the Debian root filesystem (`/data/local/chroot/debian` or `/data/local/debian`).
2. Detects the active composer HAL service (`COMPOSER_SERVICE`) or sets `none` for passthrough implementations.
3. Detects the connected DRM display connector (`DRM_OUTPUT`) and ensures panel backlight is non-zero.
4. Detects multitouch input devices via `/proc/bus/input/devices`.
5. Selects the optimal renderer (`vulkan` via Turnip + Zink on Qualcomm Adreno when ICDs are present, `gles2` on DRM render-node GPUs, or `pixman` fallback).
6. Suspends the Android/AOSP display stack (`zygote`, residual `system_server` if needed, `surfaceflinger`, and composer HAL), mounts chroot filesystems, and starts `phoc` + `phosh`.
7. Restores the Android/AOSP display stack on exit via its cleanup trap.

Session logs are written to `/data/local/tmp/loa.log` on the device.

---

## 5. Optional Overrides (`device.conf`)

For most devices, no manual configuration is required. If a specific device needs manual overrides (for example, screen rotation or touchscreen calibration), copy `device.conf.example` to `device.conf` in the same directory as `loa.sh`:

```ini
DEBIAN_ROOT="/data/local/chroot/debian"
COMPOSER_SERVICE="auto"
KILL_SYSTEM_SERVER="auto"
TOUCH_DEVICE_NAME="auto"
CALIBRATION_MATRIX=""
DRM_OUTPUT="auto"
SCREEN_TRANSFORM="normal"
LOA_RENDERER="auto"
```

### Touchscreen Calibration Matrices (When Rotating the Display)

If `SCREEN_TRANSFORM` is changed from `normal` (e.g., `90`, `180`, or `270`), touch coordinates may need a libinput transformation matrix depending on the physical digitizer orientation:

| Observed Touch Behavior | `CALIBRATION_MATRIX` |
|---|---|
| Both axes inverted (180°) | `-1 0 1 0 -1 1` |
| Right maps to Up, Down maps to Right | `0 -1 1 1 0 0` |
| Left maps to Down, Up maps to Left | `0 1 0 -1 0 1` |
| Orientation already matches display | Leave empty (`""`) |

Push `device.conf` next to `loa.sh`:

```bash
adb push device.conf /data/local/tmp/device.conf
```

---

## 6. Returning to Android / AOSP

When the Phosh session exits (or receives `INT`/`TERM`), `loa.sh` terminates chroot compositor/session processes, clears `init.svc_debug.no_fatal.*` flags, and restarts the composer HAL, `surfaceflinger`, and `zygote`. If the host system fails to resume cleanly on a specific firmware, reboot the device (`adb reboot`).

---

## 7. Troubleshooting

| Symptom | Likely Cause | Resolution |
|---|---|---|
| `Could not make device fd drm master` in `/data/local/tmp/loa.log` | Host composer HAL did not release DRM master. | Inspect `getprop \| grep composer` on the device and set `COMPOSER_SERVICE` explicitly in `device.conf`. |
| Display renders, but touch input does not respond | Host process still holds `/dev/input/event*` open, or digitizer requires calibration. | Verify with `lsof /dev/input/event*`; set `KILL_SYSTEM_SERVER=1` or specify `TOUCH_DEVICE_NAME` in `device.conf`. |
| Display is visible but extremely dim | Backlight sysfs node reports low brightness from the host session. | Inspect `/sys/class/backlight/*/brightness` and write a higher value up to `max_brightness`. |
| Adreno device falls back to `pixman` | Freedreno/Turnip Vulkan ICD is missing in the chroot. | Ensure `mesa-vulkan-drivers` is installed via `setup-debian-phosh.sh` and `/usr/share/vulkan/icd.d/freedreno_icd.*.json` exists. |
| Rotation applied but touch is misaligned | Digitizer axes differ from `SCREEN_TRANSFORM`. | Set `TOUCH_DEVICE_NAME` and test values from the `CALIBRATION_MATRIX` table above in `device.conf`. |
