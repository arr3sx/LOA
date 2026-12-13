# Recorded device results

Current Redmi Note 11 and Galaxy Tab A9+ clean-install results are in the [13 December live test report](Live_Test_Report.md). Earlier records below describe particular firmware and package combinations, not blanket device support.

| Device | Host / kernel | GPU | Recorded result |
| --- | --- | --- | --- |
| Redmi Note 11 (2201117TG) | AOSP-based LineageOS, SDK 37 / 4.19 | Adreno 610 | Arch + Denial development candidate: 90 Hz mode, native Wayland gears 84.133 FPS, touch, brightness, Wi-Fi, and framework audio quiesce verified. |
| Galaxy Tab A9+ (SM-X210) | Android 15 One UI / 5.4 | Adreno 619 | Arch + Denial development candidate: 90 Hz, gears 89.549 FPS, brightness, Wi-Fi, and both profiles verified. The framework-only audio changes were retested without a watchdog reboot; see the live report. |
| Galaxy Tab A8 (SM-X200) | AOSP-based LineageOS, SDK 37 / 4.14 | Mali-G52 | Earlier Debian native libmali GLES 3.2 rendering verified. Denial has not been tested. |
| Galaxy Note10 Lite (SM-N770F) | Android 16 / 4.9 custom kernel | Mali-G72 | Earlier Debian ANGLE/virpipe GLES 3.1 rendering verified. Denial has not been tested. |

## Qualcomm refresh-rate caveat

The recorded tests used development candidate `denial-0.2.1.r910.g76f56911-0` and its matching Flutter engine from CI run `49015609898`. Those records describe a downstream DRM timing issue where a 90 Hz panel appeared as 36/48 Hz. The issue reference is `denialwm/denial#403`.

The handoff recorded repository package `0.7.1-1` as lacking the fix at that time. The CI artifact was downloaded and installed during live testing. Repository package 0.7.1-1 was still offered during that run. Check upstream release notes before selecting packages; the installer uses the repository and does not automatically install a historical CI artifact.

Keep the compositor and Flutter engine packages matched. Do not assume Firefox frame rates match native Wayland performance; the recorded Adreno 610 browser result was lower.

## Earlier device reports

| Status Legend | Meaning |
| --- | --- |
| ✅ | Working |
| ❌ | Not working |

| Device & Model | Codename | ROM | Kernel | SoC | GPU | Screen | Touch |
| --- | --- | --- | --- | --- | --- | --- | --- |
| **Samsung Galaxy Tab A9+**<br>*(SM-X210)* | `gta9pwifi` | [Android 16 AOSP GSI](https://developer.android.com/about/versions/16/gsi-release-notes), [LineageOS 23.2 GSI (Unofficial)](https://sourceforge.net/projects/misterztr-gsi/files/LineageOS/Android%2016/LineageOS-23.2-20260524-VANILLA-EXT4-GSI.7z/download?use_mirror=netix&use_mirror=netix&r=https://github.com/) | 5.4 | Qualcomm Snapdragon 695 5G | Adreno 619 | ✅ | ✅ |
| **OnePlus 15**<br>*(CPH2745)* | `infiniti` | OxygenOS 16 | 6.12 | Qualcomm Snapdragon 8 Elite Gen 5 | Adreno 840 | ✅ | ❌ |
| **Samsung Galaxy S24 Ultra**<br>*(SM-S928B)* | `e3q` | OneUI 7.0 | 6.1 | Qualcomm Snapdragon 8 Gen 3 for Galaxy | Adreno 750 | ✅ | ❌ |
| **Nothing Phone 1**<br>*(A063)* | `spacewar` | NothingOS 3.2 | 5.4 | Qualcomm Snapdragon 778G+ 5G | Adreno 642L | ✅ | ✅ |
| **Redmi Note 9 Pro**<br>*(M2003J6B2G)* | `joyeuse` | [crDroid 11.7](https://sourceforge.net/projects/crdroid/files/miatoll/11.x/crDroidAndroid-15.0-20250723-miatoll-v11.7.zip/download) | 4.14 | Qualcomm Snapdragon 720G | Adreno 618 | ✅ | ✅ But with custom script |
| **Samsung Galaxy A24**<br>*(SM-A245F)* | `a24` | [Project NiNine v2.1.0](https://drive.google.com/file/d/1Z1MxOyFmigcON-oWqtuVhsrWjPBgNVtM/view) | 5.10 | MediaTek Helio G99 | Mali-G57 MP2 | ✅ But with custom script | ✅ But with custom script |
| **Poco X3 NFC**<br>*(M2007J20CG)* | `surya` | Miui 14 | 4.14 | Qualcomm Snapdragon 732G | Adreno 618 | ✅ | ✅ |
