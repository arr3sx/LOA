#!/usr/bin/env python3
"""
LOA (Linux on Android) — Cross-Platform Host Diagnostic, Installer & Launcher

Detects connected Android and AOSP-based devices over ADB, inspects root access,
kernel display backends (DRM/KMS or fbdev), GPU hardware, composer HAL services,
and input/backlight subsystems, and reports compatible Linux distributions,
Denial WM profiles, and graphics acceleration methods for each SoC/GPU.

Deploys Linux rootfs environments via android_chroot
(https://github.com/arr3sx/android_chroot) and modular LOA scripts (/data/local/tmp/loa).
"""

import argparse
import json
import shutil
import subprocess
import sys
import re
import shlex
import hashlib
import tarfile
import tempfile
import time
import getpass
import json
from pathlib import Path


SCRIPT_DIR = Path(__file__).resolve().parent
ANDROID_CHROOT_PY = SCRIPT_DIR.parent / "android_chroot" / "android_chroot.py"

DENIAL_COMPATIBLE_DISTROS = [
    ("archlinux", "current", "First-party repo (packages.denialwm.org/arch/aarch64) [Recommended]"),
    ("debian", "trixie", "Official APT repository (packages.denialwm.org/apt) [arm64]"),
    ("ubuntu", "noble", "Official APT repository (packages.denialwm.org/apt) [arm64]"),
    ("fedora", "43", "Official RPM repository (packages.denialwm.org/rpm/fedora) [arm64]"),
    ("alpine", "edge", "Community / source lane (lightweight musl arm64 rootfs)"),
]


def run_adb(args, serial=None, timeout=15, input_text=None):
    cmd = ["adb"]
    if serial:
        cmd += ["-s", serial]
    cmd += args
    try:
        res = subprocess.run(
            cmd,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            timeout=timeout,
            encoding="utf-8",
            errors="replace",
            input=input_text,
            stdin=subprocess.DEVNULL if input_text is None else None,
        )
        return res.returncode, res.stdout.strip(), res.stderr.strip()
    except FileNotFoundError:
        print("ERROR: 'adb' was not found in PATH. Install Android Platform Tools first.", file=sys.stderr)
        sys.exit(1)
    except subprocess.TimeoutExpired:
        return 124, "", "ADB command timed out."


def list_devices():
    rc, out, err = run_adb(["devices", "-l"])
    if rc != 0:
        print(f"ERROR: Failed to query ADB devices: {err}", file=sys.stderr)
        sys.exit(1)

    devices = []
    for line in out.splitlines()[1:]:
        line = line.strip()
        if not line:
            continue
        parts = line.split()
        if len(parts) < 2:
            continue
        serial, state = parts[0], parts[1]
        meta = {}
        for token in parts[2:]:
            if ":" in token:
                k, v = token.split(":", 1)
                meta[k] = v
        devices.append(
            {
                "serial": serial,
                "state": state,
                "model": meta.get("model", "unknown"),
                "device": meta.get("device", "unknown"),
                "product": meta.get("product", "unknown"),
            }
        )
    return devices


def adb_root_shell(serial, shell_cmd, timeout=15, input_text=None):
    # Select the root invocation before running a potentially mutating command.
    # A failed installer must never be executed again as a privilege fallback.
    for prefix in ("su -G 3003 -G 3004 0 -c", "su -c", "su 0 sh -c"):
        rc, out, err = run_adb(["shell", f"{prefix} 'id -u'"], serial=serial)
        if rc == 0 and out.strip() == "0":
            rc, out, err = run_adb(
                ["shell", f"{prefix} {shlex.quote(shell_cmd)}"],
                serial=serial, timeout=timeout, input_text=input_text,
            )
            return rc == 0, "\n".join(part for part in (out, err) if part)
    rc, direct, _ = run_adb(["shell", "id -u"], serial=serial)
    if rc == 0 and direct.strip() == "0":
        rc, out, err = run_adb(["shell", shell_cmd], serial=serial, timeout=timeout, input_text=input_text)
        return rc == 0, "\n".join(part for part in (out, err) if part)
    return False, err or out or "Root access is unavailable."


def probe_device(dev):
    serial = dev["serial"]
    info = {
        "serial": serial,
        "model": dev["model"],
        "device": dev["device"],
        "product": dev["product"],
        "rooted": False,
        "os_type": "Android / AOSP-based",
        "sdk": "unknown",
        "arch": "unknown",
        "kernel": "unknown",
        "hardware": "unknown",
        "soc_platform": "unknown",
        "display_backend": "none",
        "drm_output": "none",
        "composer": "none",
        "gpu_vendor": "unknown",
        "mali_ddk": "",
        "touch_device": "none",
        "backlight": "none",
        "chroots": [],
        "virgl_installed": False,
        "libmali_installed": False,
    }

    ok, uid_out = adb_root_shell(serial, "id -u")
    if not ok or uid_out.strip() != "0":
        return info
    info["rooted"] = True

    probe_script = (
        "echo KERNEL=$(uname -r); "
        "echo ARCH=$(uname -m); "
        "echo SDK=$(getprop ro.build.version.sdk); "
        "echo HW=$(getprop ro.hardware); "
        "echo PLAT=$(getprop ro.board.platform); "
        "echo FLAVOR=\"$(getprop ro.build.flavor) $(getprop ro.lineage.version)\"; "
        "DRM_CARD=; for card in /dev/dri/card[0-9]*; do [ -c \"$card\" ] && DRM_CARD=$card && break; done; "
        "echo DRM_CARD=$DRM_CARD; echo HAS_DRM=$([ -n \"$DRM_CARD\" ] && echo 1 || echo 0); "
        "echo HAS_RENDER=$([ -e /dev/dri/renderD128 ] && echo 1 || echo 0); "
        "echo HAS_FB=$([ -e /dev/fb0 -o -e /dev/graphics/fb0 ] && echo 1 || echo 0); "
        "echo HAS_KGSL=$([ -e /dev/kgsl-3d0 ] && echo 1 || echo 0); "
        "echo HAS_MALI=$([ -e /dev/mali0 ] && echo 1 || echo 0); "
        "echo CHROOTS=$(ls -1 /data/local/chroot 2>/dev/null | xargs); "
        "echo HAS_VIRGL=$([ -x /data/local/tmp/loa-virgl/libexec/virglrenderer/virgl_test_server ] && echo 1 || echo 0); "
        "echo HAS_LIBMALI=$([ -f /data/local/chroot/archlinux/usr/local/lib/loa-mali/libmali.so ] && echo 1 || echo 0); "
        "for c in /sys/class/drm/card*-*/status; do "
        "  [ -r \"$c\" ] || continue; "
        "  if [ \"$(cat \"$c\" 2>/dev/null)\" = connected ]; then "
        "    b=\"${c%/status}\"; b=\"${b##*/}\"; echo DRM_OUT=\"${b#card*-}\"; break; "
        "  fi; "
        "done; "
        "COMP=$(getprop | grep -E \"^\\[init\\.svc\\..*(composer|hwcomposer).*\\]: \\[running\\]\" | head -n 1); "
        "echo COMP=$COMP; "
        "if [ -r /vendor/lib64/egl/libGLES_mali.so ] && command -v strings >/dev/null 2>&1; then "
        "  echo MALI_DDK=$(strings /vendor/lib64/egl/libGLES_mali.so 2>/dev/null | grep -oE \"r[0-9]+p[0-9]+-[0-9a-zA-Z]+\" | head -n 1); "
        "fi; "
        "for b in /sys/class/backlight/*; do [ -r \"$b/max_brightness\" ] && echo BL=\"${b##*/} (max=$(cat \"$b/max_brightness\"))\" && break; done; "
        "grep -E \"^N: Name=\" /proc/bus/input/devices 2>/dev/null | grep -iE \"touch|fts|goodix|synaptics|novatek|chipone|himax|focaltech|ilitek\" | head -n 1 | sed \"s/^N: Name=/TOUCH=/\"; "
        "if [ -r /proc/asound/cards ] && grep -q '^ *[0-9]' /proc/asound/cards; then echo ALSA=$(awk '/^ *[0-9]/{print $2; exit}' /proc/asound/cards); else echo ALSA=none; fi; "
        "if ls /sys/class/bluetooth/hci* >/dev/null 2>&1; then echo BT=hci; elif zcat /proc/config.gz 2>/dev/null | grep -q '^CONFIG_BT_HCIUART=y'; then echo BT=hciuart; else echo BT=hal-only; fi; "
        "if [ -e /sys/class/sprd_sensorhub/sensor_hub/enable ]; then echo IIO=sprd-sensorhub; elif ls /sys/bus/iio/devices/*/in_accel_x_raw /sys/bus/iio/devices/*/in_anglvel_x_raw >/dev/null 2>&1; then echo IIO=ready; else echo IIO=hal-only; fi; "
        "if zcat /proc/config.gz 2>/dev/null | grep -q '^CONFIG_SECURITY_DEFEX=y'; then echo DEFEX=1; else echo DEFEX=0; fi; "
        "DRM_DRV=$(basename \"$(readlink -f /sys/class/drm/card0/device/driver 2>/dev/null)\" 2>/dev/null); echo DRM_DRV=$DRM_DRV; "
        "echo HAS_ION=$([ -c /dev/ion -o -c /dev/dma_heap/system ] && echo 1 || echo 0); "
        "AUDIO_XML=none; if [ -f /vendor/etc/audio_route.xml ]; then AUDIO_XML=unisoc; else for f in /vendor/etc/mixer_paths*.xml /odm/etc/mixer_paths*.xml /system/etc/mixer_paths*.xml; do [ -f \"$f\" ] && AUDIO_XML=qualcomm && break; done; fi; echo AUDIO_XML=$AUDIO_XML; "
        "WIFI_IF=; if [ -d /sys/class/net/wlan0/wireless ]; then WIFI_IF=wlan0; else for w in /sys/class/net/*/wireless; do [ -d \"$w\" ] && WIFI_IF=\"${w%/wireless}\" && WIFI_IF=\"${WIFI_IF##*/}\" && break; done; fi; echo WIFI_IF=$WIFI_IF"
    )

    ok, raw = adb_root_shell(serial, probe_script, timeout=20)
    if not ok:
        return info

    kv = {}
    for line in raw.splitlines():
        if "=" in line:
            k, v = line.split("=", 1)
            kv[k.strip()] = v.strip()

    info["kernel"] = kv.get("KERNEL", "unknown")
    info["arch"] = kv.get("ARCH", "unknown")
    info["sdk"] = kv.get("SDK", "unknown")
    info["hardware"] = kv.get("HW", "unknown")
    info["soc_platform"] = kv.get("PLAT", "unknown")

    flavor = (kv.get("FLAVOR", "") + " " + dev["product"] + " " + info["kernel"]).lower()
    if any(tag in flavor for tag in ("lineage", "aosp", "gsi", "crdroid", "pixelos", "evolution")):
        info["os_type"] = "AOSP-based"
    else:
        info["os_type"] = "Android"

    if kv.get("HAS_DRM") == "1":
        info["display_backend"] = f"DRM/KMS ({kv.get('DRM_CARD', '/dev/dri/card0')})"
    elif kv.get("HAS_FB") == "1":
        info["display_backend"] = "Framebuffer (/dev/fb0)"
    else:
        info["display_backend"] = "None detected"

    info["drm_output"] = kv.get("DRM_OUT", "none")

    comp_raw = kv.get("COMP", "")
    m = re.search(r"\[init\.svc\.([^\]]+)\]", comp_raw)
    if m:
        info["composer"] = m.group(1)

    if kv.get("HAS_KGSL") == "1":
        info["gpu_vendor"] = "Qualcomm Adreno (/dev/kgsl-3d0)"
    elif kv.get("HAS_MALI") == "1":
        info["gpu_vendor"] = "ARM Mali (/dev/mali0)"
        info["mali_ddk"] = kv.get("MALI_DDK", "")
    elif kv.get("HAS_RENDER") == "1":
        info["gpu_vendor"] = "Mainline DRM Render Node (/dev/dri/renderD128)"

    touch = kv.get("TOUCH", "").strip('"')
    if touch:
        info["touch_device"] = touch
    if kv.get("BL"):
        info["backlight"] = kv["BL"]

    chroots_raw = kv.get("CHROOTS", "")
    info["chroots"] = [c for c in chroots_raw.split() if c]
    info["virgl_installed"] = kv.get("HAS_VIRGL") == "1"
    info["libmali_installed"] = kv.get("HAS_LIBMALI") == "1"
    info["alsa"] = kv.get("ALSA", "none")
    info["audio_xml"] = kv.get("AUDIO_XML", "none")
    info["drm_driver"] = kv.get("DRM_DRV", "")
    info["has_ion"] = kv.get("HAS_ION") == "1"
    info["wifi_iface"] = kv.get("WIFI_IF", "")
    info["bt"] = kv.get("BT", "hal-only")
    info["iio"] = kv.get("IIO", "hal-only")
    info["defex"] = kv.get("DEFEX") == "1"
    return info


def build_recommendations(info):
    if not info["rooted"]:
        return {
            "status": "BLOCKED — Root access is required on the target device.",
            "distro": "Arch Linux (current / arm64)",
            "gpu_method": "Unavailable without root access.",
            "desktops": [],
        }

    if info["display_backend"].startswith("DRM/KMS"):
        if "Adreno" in info["gpu_vendor"]:
            gpu_method = (
                "Official Mesa Turnip KGSL + Zink (hardware-accelerated OpenGL ES 3.2 / Vulkan 1.3 "
                "for Denial WM Flutter Impeller directly over /dev/kgsl-3d0)."
            )
            desktops = [
                "Denial WM (Primary: Flutter Impeller mobile/desktop shell, hardware GLES 3.2)",
                "Hyprland (Alternative: single-compositor tiling Wayland)",
                "Phosh / KDE Plasma Mobile (Legacy fallback profiles)",
            ]
        elif "Mali" in info["gpu_vendor"]:
            ddk = f" ({info['mali_ddk']})" if info["mali_ddk"] else ""
            if info["libmali_installed"]:
                gpu_method = f"Official ARM libmali GBM/Wayland{ddk} (native OpenGL ES 3.2 on /dev/mali0)."
            elif info["virgl_installed"]:
                gpu_method = (
                    f"Android Bionic virgl_test_server (ANGLE Vulkan) -> Mesa virpipe{ddk} "
                    "or Denial WM --software-rendering fallback."
                )
            else:
                gpu_method = (
                    f"Denial WM software rendering (--software-rendering) or ARM libmali / loa-virgl{ddk}."
                )
            desktops = [
                "Denial WM (Primary: --software-rendering or libmali GLES 3.2)",
                "KDE Plasma Mobile / Phosh",
            ]
        elif "Mainline DRM" in info["gpu_vendor"]:
            gpu_method = "Official Mainline Mesa GBM/GLES2 (Panfrost / Panthor / Freedreno / Lima)."
            desktops = [
                "Denial WM (Primary: native mainline Mesa GLES 3.2)",
                "Hyprland / KDE Plasma Mobile / Phosh",
            ]
        else:
            gpu_method = "DRM/KMS software rendering (--software-rendering / pixman)."
            desktops = ["Denial WM (--software-rendering)", "Phosh / Weston"]
        status = "DRM/KMS DETECTED (live session validation required)"
    elif info["display_backend"].startswith("Framebuffer"):
        gpu_method = "Framebuffer (fbdev) software rendering via Weston fbdev or Xorg fbdev fallback."
        desktops = ["Weston (fbdev)", "Phosh (nested over Weston/Xorg fbdev)"]
        status = "PARTIALLY SUPPORTED (Framebuffer fallback — Denial requires DRM/KMS)"
    else:
        gpu_method = "No supported kernel display interface (/dev/dri/card0 or /dev/fb0) detected."
        desktops = []
        status = "UNSUPPORTED (Missing DRM/KMS and fbdev)"

    return {
        "status": status,
        "distro": f"Arch Linux (current / {'arm64' if 'aarch64' in info['arch'] else info['arch']})",
        "gpu_method": gpu_method,
        "desktops": desktops,
    }


def print_report(info):
    rec = build_recommendations(info)
    print("=" * 74)
    print(f" Device          : {info['model']} ({info['device']})  [Serial: {info['serial']}]")
    print("=" * 74)
    print(f" Host OS         : {info['os_type']} (API/SDK {info['sdk']})")
    print(f" Root Access     : {'Available (uid=0)' if info['rooted'] else 'NOT AVAILABLE (root access required)'}")
    if info["rooted"]:
        print(f" Architecture    : {info['arch']}  |  SoC/HW: {info['soc_platform']} ({info['hardware']})")
        print(f" Kernel          : {info['kernel']}")
        print(f" Display Backend : {info['display_backend']}  (Output: {info['drm_output']})")
        print(f" Composer HAL    : {info['composer']}")
        mali_tag = f" [DDK: {info['mali_ddk']}]" if info["mali_ddk"] else ""
        print(f" GPU Hardware    : {info['gpu_vendor']}{mali_tag}")
        print(f" Touchscreen     : {info['touch_device']}")
        print(f" Backlight       : {info['backlight']}")
        chroots_str = ", ".join(info["chroots"]) if info["chroots"] else "None"
        print(f" Chroots         : {chroots_str} (/data/local/chroot/)")
        alsa_str = f"ALSA card {info.get('alsa', 'none')} (mixer routing may be device-specific)" if info.get("alsa", "none") != "none" else "No ALSA card detected"
        bt_map = {
            "hci": "Kernel HCI ready (BlueZ supported)",
            "hciuart": "Kernel HCI UART enabled (experimental hciattach/BlueZ; USB BT supported)",
            "hal-only": "Android HAL only (no kernel HCI; USB BT adapter required)",
        }
        iio_map = {
            "ready": "Kernel IIO accel/gyro ready (loa-steinerd / SensorProxy)",
            "sprd-sensorhub": "Unisoc sprd-sensorhub IIO ready (loa-steinerd auto-rotation)",
            "hal-only": "Android HAL only (no kernel IIO accel/gyro)",
        }
        iio_str = iio_map.get(info.get("iio", "hal-only"), "Android HAL only")
        sudo_str = "Samsung DEFEX active (automatic PAM sudo broker fallback)" if info.get("defex") else "Native setuid supported"
        print(f" Audio           : {alsa_str}")
        print(f" Bluetooth       : {bt_map.get(info.get('bt', 'hal-only'), 'Unknown')}")
        print(f" Gyro / Sensors  : {iio_str}")
        print(f" Sudo / setuid   : {sudo_str}")
    print("-" * 74)
    print(f" LOA Status      : {rec['status']}")
    print(f" Target Distro   : {rec['distro']}")
    print(f" Graphics Method : {rec['gpu_method']}")
    if rec["desktops"]:
        print(" Desktop Options :")
        for d in rec["desktops"]:
            print(f"   - {d}")
    print("=" * 74)


def print_compat_matrix():
    print("\nRoot filesystem options (only Arch Linux has automatic Denial provisioning):")
    for distro, release, note in DENIAL_COMPATIBLE_DISTROS:
        print(f"  - {distro:<10} ({release:<8}) : {note}")
    print("\nSoC / GPU Support Matrix:")
    print("  - Qualcomm Adreno (/dev/kgsl-3d0) : Supported — Turnip KGSL + Zink (GLES 3.2 / Vulkan 1.3)")
    print("  - ARM Mali (/dev/mali0)           : Device-specific — matching libmali / virpipe / software")
    print("  - Mainline DRM (/dev/dri/render*) : Requires matching Mesa and kernel drivers")
    print("  - PowerVR / Unaccelerated fbdev   : Software rendering fallback only (no Denial KMS GPU)\n")


def push_scripts(serial):
    ok, output = adb_root_shell(
        serial,
        "mkdir -p /data/local/tmp/loa/lib /data/local/tmp/loa/helpers && "
        "chown 2000:2000 /data/local/tmp/loa /data/local/tmp/loa/lib /data/local/tmp/loa/helpers && "
        "chmod 0755 /data/local/tmp/loa /data/local/tmp/loa/lib /data/local/tmp/loa/helpers",
    )
    if not ok:
        print(f"ERROR preparing deployment directory: {output}", file=sys.stderr)
        return False
    files = [
        ("android/loa-network-policy.dex", "/data/local/tmp/loa/loa-network-policy.dex"),
        ("helpers/loa-auth.py", "/data/local/tmp/loa/helpers/loa-auth.py"),
        ("helpers/loa-sudo.py", "/data/local/tmp/loa/helpers/loa-sudo.py"),
        ("helpers/loa-steinerd.py", "/data/local/tmp/loa/helpers/loa-steinerd.py"),
        ("helpers/loa-drm-reset.py", "/data/local/tmp/loa/helpers/loa-drm-reset.py"),
        ("helpers/loa-audio.py", "/data/local/tmp/loa/helpers/loa-audio.py"),
        ("helpers/loa-exec.py", "/data/local/tmp/loa/helpers/loa-exec.py"),
        ("helpers/loa-mounts.py", "/data/local/tmp/loa/helpers/loa-mounts.py"),
        ("helpers/loa-user.py", "/data/local/tmp/loa/helpers/loa-user.py"),
        ("helpers/loa-display.py", "/data/local/tmp/loa/helpers/loa-display.py"),
        ("helpers/loa-network.py", "/data/local/tmp/loa/helpers/loa-network.py"),
        ("helpers/loa-login1.py", "/data/local/tmp/loa/helpers/loa-login1.py"),
        ("helpers/loa-udev.py", "/data/local/tmp/loa/helpers/loa-udev.py"),
        ("loa.sh", "/data/local/tmp/loa/loa.sh"),
        ("lib/hardware.sh", "/data/local/tmp/loa/lib/hardware.sh"),
        ("lib/android.sh", "/data/local/tmp/loa/lib/android.sh"),
        ("lib/session.sh", "/data/local/tmp/loa/lib/session.sh"),
        ("installers/setup-arch-denial.sh", "/data/local/tmp/loa/setup-arch-denial.sh"),
        ("installers/setup-arch-hyprland.sh", "/data/local/tmp/loa/setup-arch-hyprland.sh"),
        ("installers/setup-debian-phosh.sh", "/data/local/tmp/loa/setup-debian-phosh.sh"),
        ("installers/setup-debian-plasma-mobile.sh", "/data/local/tmp/loa/setup-debian-plasma-mobile.sh"),
    ]
    for rel_path, remote_path in files:
        src = SCRIPT_DIR / rel_path
        if not src.is_file():
            print(f"ERROR: Required runtime file missing: {src}", file=sys.stderr)
            return False
        rc, _, err = run_adb(["push", str(src), remote_path], serial=serial)
        if rc != 0:
            print(f"ERROR pushing {rel_path}: {err}", file=sys.stderr)
            return False
        mode = "0644" if rel_path.endswith(".dex") else "0755"
        ok, output = adb_root_shell(serial, f"chmod {mode} {remote_path}")
        if not ok:
            print(f"ERROR setting permissions: {output}", file=sys.stderr)
            return False
    # Maintain convenience symlink at legacy /data/local/tmp/loa.sh path
    ok, output = adb_root_shell(serial, "ln -sf /data/local/tmp/loa/loa.sh /data/local/tmp/loa.sh")
    if not ok:
        print(f"ERROR creating launcher link: {output}", file=sys.stderr)
        return False
    print("[LOA] Pushed modular LOA suite -> /data/local/tmp/loa/")
    return True


def stage_denial_bundle(serial, bundle):
    """Extract only checksummed ARM64 pacman packages; never extract arbitrary paths."""
    try:
        with tarfile.open(bundle) as archive, tempfile.TemporaryDirectory(prefix="loa-candidate-") as temp:
            members = {m.name.removeprefix("./"): m for m in archive.getmembers() if m.isfile()}
            checksum = members.get("packages/SHA256SUMS")
            if checksum is None:
                raise ValueError("Candidate is missing packages/SHA256SUMS")
            hashes = {}
            for line in archive.extractfile(checksum).read().decode().splitlines():
                digest, name = line.split(maxsplit=1)
                hashes[Path(name.lstrip("*")).name] = digest
            selected = []
            for name, member in members.items():
                if not re.fullmatch(r"packages/denial(?:-flutter-engine|-plugin-manager)?-[A-Za-z0-9_.:+-]+-aarch64\.pkg\.tar\.zst", name):
                    continue
                original_name = Path(name).name
                target = Path(temp) / original_name.replace(":", "_")
                with archive.extractfile(member) as source, target.open("wb") as dest:
                    shutil.copyfileobj(source, dest)
                if hashlib.sha256(target.read_bytes()).hexdigest() != hashes.get(original_name):
                    raise ValueError(f"Checksum mismatch: {target.name}")
                selected.append(target)
            if not any(p.name.startswith("denial-flutter-engine-") for p in selected) or not any(re.match(r"denial-\d", p.name) for p in selected):
                raise ValueError("Candidate requires matching Denial and Flutter engine packages")
            remote = "/data/local/tmp/loa/candidate"
            ok, output = adb_root_shell(serial, f"mkdir -p {remote} && chown 2000:2000 {remote} && rm -f {remote}/*.pkg.tar.zst")
            if not ok:
                raise ValueError(output)
            for package in selected:
                rc, _, err = run_adb(["push", str(package), f"{remote}/{package.name}"], serial, timeout=120)
                if rc:
                    raise ValueError(err)
            return True
    except (OSError, ValueError, tarfile.TarError) as error:
        print(f"ERROR: Invalid Denial bundle: {error}", file=sys.stderr)
        return False


def install_denial_env(serial, distro="archlinux", release="current", provision_only=False, bundle=None):
    if distro != "archlinux":
        print("ERROR: Automatic Denial provisioning currently supports Arch Linux only.", file=sys.stderr)
        return False
    if not provision_only:
        if not ANDROID_CHROOT_PY.is_file():
            print(f"ERROR: android_chroot deployer not found at {ANDROID_CHROOT_PY}", file=sys.stderr)
            return False
        ok, output = adb_root_shell(serial, "test ! -e /data/local/chroot/archlinux")
        if not ok:
            print("ERROR: Arch rootfs already exists or cannot be checked. Use --provision for an existing installation; --install never replaces it.", file=sys.stderr)
            return False
        print(f"[LOA] Deploying {distro}/{release} onto {serial}...", flush=True)
        rc = subprocess.call([sys.executable, str(ANDROID_CHROOT_PY), "-d", distro, "-r", release, "-s", serial])
        if rc:
            return False
    if not push_scripts(serial):
        return False
    if bundle and not stage_denial_bundle(serial, bundle):
        return False
    candidate = ""
    if bundle:
        candidate = "mkdir -p /data/local/chroot/archlinux/root/loa-candidate && rm -f /data/local/chroot/archlinux/root/loa-candidate/*.pkg.tar.zst && cp /data/local/tmp/loa/candidate/*.pkg.tar.zst /data/local/chroot/archlinux/root/loa-candidate/ && "
    print(f"[LOA] Provisioning Arch Linux + Denial WM on {serial}; this can take several minutes...", flush=True)
    ok, output = adb_root_shell(
        serial,
        "test -x /data/local/chroot/archlinux/bin/sh && "
        "cp /data/local/tmp/loa/setup-arch-denial.sh /data/local/chroot/archlinux/root/setup-arch-denial.sh && "
        "mkdir -p /data/local/chroot/archlinux/root/loa-helpers && "
        "cp /data/local/tmp/loa/helpers/*.py /data/local/chroot/archlinux/root/loa-helpers/ && "
        + candidate + ". /data/local/tmp/loa/lib/android.sh; "
        "ensure_linux_network || exit 1; "
        "trap '[ \"$ADDED_MAIN_RULE\" -ne 1 ] || ip rule del pref \"$MAIN_RULE_PRIORITY\"; "
        "[ -z \"$ADDED_DEFAULT\" ] || ip route del $ADDED_DEFAULT' EXIT; "
        "/data/local/bin/android_chroot_archlinux sh /root/setup-arch-denial.sh",
        timeout=3600,
    )
    if output:
        print(output)
    if not ok:
        print("ERROR: Provisioning failed or timed out; inspect the device before retrying.", file=sys.stderr)
    return ok


def status_loa(serial):
    ok, out = adb_root_shell(serial, (
        "echo SESSION_ACTIVE=$([ -f /data/local/tmp/loa/session.root ] && echo 1 || echo 0); "
        "for svc in deniald pipewire wireplumber bluetoothd upowerd steinerd.py; do "
        "  if pidof \"$svc\" >/dev/null 2>&1 || ps -Af 2>/dev/null | grep -v grep | grep -q \"$svc\"; then echo SVC_$svc=running; else echo SVC_$svc=stopped; fi; "
        "done; "
        "if ls /data/local/chroot/*/run/user/*/wayland-* >/dev/null 2>&1; then echo WAYLAND=ready; else echo WAYLAND=none; fi; "
        "if ls /data/local/chroot/*/run/loa/sudo.sock >/dev/null 2>&1; then echo SUDO_BROKER=active; else echo SUDO_BROKER=native; fi; "
        "if ls /sys/class/bluetooth/hci* >/dev/null 2>&1; then echo BT_HCI=up; else echo BT_HCI=none; fi"
    ))
    if not ok:
        print(f"ERROR reading session status on {serial}: {out}", file=sys.stderr)
        return False
    kv = dict(line.split("=", 1) for line in out.splitlines() if "=" in line)
    print(f"--- Live LOA Session Status ({serial}) ---")
    print(f"  Session      : {'ACTIVE' if kv.get('SESSION_ACTIVE') == '1' else 'STOPPED'}")
    print(f"  Wayland      : {kv.get('WAYLAND', 'none')}")
    print(f"  Compositor   : deniald={kv.get('SVC_deniald', 'stopped')}")
    print(f"  Audio        : pipewire={kv.get('SVC_pipewire', 'stopped')}, wireplumber={kv.get('SVC_wireplumber', 'stopped')}")
    print(f"  Bluetooth    : hci={kv.get('BT_HCI', 'none')}, bluetoothd={kv.get('SVC_bluetoothd', 'stopped')}")
    print(f"  Battery      : upowerd={kv.get('SVC_upowerd', 'stopped')}")
    print(f"  Sensors      : steinerd={kv.get('SVC_steinerd.py', 'stopped')}")
    print(f"  Sudo mode    : {kv.get('SUDO_BROKER', 'native')}")
    return True


def stop_loa(serial):
    command = (
        "SCRIPT_DIR=/data/local/tmp/loa; . \"$SCRIPT_DIR/lib/hardware.sh\"; "
        "loa_session_active || exit 0; kill -TERM \"$session_pid\""
    )
    ok, output = adb_root_shell(serial, command)
    print(output or ("[LOA] Normal session exit requested." if ok else "ERROR: Could not request session exit."))
    if not ok:
        return False
    for _ in range(45):
        rc, _, _ = run_adb(["shell", "test ! -e /data/local/tmp/loa/session.pid"], serial, timeout=3)
        if rc == 0:
            print("[LOA] Session cleanup completed.")
            return True
        time.sleep(1)
    print("ERROR: Cleanup has not completed. Inspect the log; no forced termination was used.", file=sys.stderr)
    return False


def launch_loa(serial, distro="auto", desktop="denial", profile="auto"):
    print(f"[LOA] Launching modular LOA ({desktop}, distro={distro}, profile={profile}) on {serial}...")
    ok, output = adb_root_shell(serial,
        "SCRIPT_DIR=/data/local/tmp/loa; . \"$SCRIPT_DIR/lib/hardware.sh\"; "
        "if loa_session_active; then echo 'Session already running'; exit 1; fi")
    if not ok:
        print(f"ERROR: Cannot launch: {output}", file=sys.stderr)
        return False
    inner = (
        "if [ -f /data/local/tmp/loa.log ]; then mv /data/local/tmp/loa.log /data/local/tmp/loa.previous.log; fi; "
        f"( LOA_DISTRO={shlex.quote(distro)} LOA_DESKTOP={shlex.quote(desktop)} DENIAL_SHELL_PROFILE={shlex.quote(profile)} "
        "setsid sh /data/local/tmp/loa/loa.sh ) >/data/local/tmp/loa.log 2>&1 </dev/null &"
    )
    ok, output = adb_root_shell(serial, inner)
    if not ok:
        print(f"ERROR dispatching session: {output}", file=sys.stderr)
        return False
    for _ in range(45):
        time.sleep(1)
        ok, output = adb_root_shell(serial,
            "test -r /data/local/tmp/loa/session.pid && "
            "kill -0 $(cat /data/local/tmp/loa/session.pid) && "
            "root=$(cat /data/local/tmp/loa/session.root) && "
            "for socket in \"$root\"/run/user/*/wayland-*; do [ ! -S \"$socket\" ] || exit 0; done; exit 1")
        if ok:
            print(f"[LOA] Linux session is running on {serial}; Wayland socket is ready.")
            return True
    print("ERROR: Session did not become ready. Read /data/local/tmp/loa.log.", file=sys.stderr)
    return False


def configure_display(serial):
    print("Hold the device in the position you want to use. This wizard saves choices only for this installation.")
    rotation = input("Display rotation [normal/90/180/270] (normal): ").strip() or "normal"
    if rotation not in ("normal", "90", "180", "270"):
        print("ERROR: Invalid rotation.", file=sys.stderr)
        return False
    ok, output = adb_root_shell(serial,
        "for device in /sys/class/input/event*; do "
        "name=$(cat \"$device/device/name\"); "
        "case $(cat \"$device/device/capabilities/abs\") in ''|0) continue;; esac; "
        "echo \"${device##*/}|$name\"; done")
    if not ok:
        return False
    devices = [line.split("|", 1) for line in output.splitlines() if "|" in line]
    for index, (event, name) in enumerate(devices, 1):
        print(f"  {index}: {name} ({event})")
    choice = input("Select the touchscreen number: ").strip()
    if not choice.isdigit() or not 1 <= int(choice) <= len(devices):
        return False
    event, name = devices[int(choice)-1]
    base = "chroot /data/local/chroot/archlinux /usr/bin/python3 /usr/local/lib/loa/display.py "
    samples = []
    for corner in ("UPPER LEFT", "UPPER RIGHT", "LOWER LEFT"):
        print(f"Tap and release the physical {corner} corner now (60 second timeout).", flush=True)
        ok, output = adb_root_shell(serial, base + "capture /dev/input/" + event, timeout=65)
        if not ok:
            print(output, file=sys.stderr)
            return False
        samples.append(json.loads(output))
    ok, matrix = adb_root_shell(serial, base + "solve " + rotation + " " + shlex.quote(json.dumps(samples)))
    if not ok:
        print(matrix, file=sys.stderr)
        return False
    print(f"Computed calibration: {matrix}")
    if input("Save this display and touch configuration? [y/N] ").strip().lower() != "y":
        return False
    settings = {"SCREEN_TRANSFORM": rotation, "TOUCH_DEVICE_NAME": name,
                "CALIBRATION_MATRIX": matrix, "LOA_DISPLAY_CONFIGURED": "1"}
    command = "cp /data/local/tmp/loa/device.conf /data/local/tmp/loa/device.conf.previous 2>/dev/null || true; "
    for key, value in settings.items():
        command += f"sed -i '/^{key}=/d' /data/local/tmp/loa/device.conf 2>/dev/null; "
        line = key + "=" + shlex.quote(value)
        command += "printf '%s\\n' " + shlex.quote(line) + " >> /data/local/tmp/loa/device.conf; "
    ok, output = adb_root_shell(serial, command)
    if not ok:
        print(output, file=sys.stderr)
        return False
    ok, connector = adb_root_shell(serial,
        "for status in /sys/class/drm/card*-*/status; do "
        "[ -r \"$status\" ] || continue; [ \"$(cat \"$status\")\" = connected ] || continue; "
        "name=${status%/status}; name=${name##*/}; echo \"${name#card*-}\"; break; done")
    if not ok or not connector:
        return False
    ok, output = adb_root_shell(serial, base + "save /home/loa/.config/denial/outputs.conf "
                               + shlex.quote(connector) + " " + rotation +
                               " && chroot /data/local/chroot/archlinux /usr/bin/chown -R loa:loa /home/loa/.config/denial")
    print(output or "Configuration saved. Restart the session to apply it.")
    return ok


def main():
    parser = argparse.ArgumentParser(
        description="LOA (Linux on Android) — Denial-first cross-platform device analyzer, installer, and launcher."
    )
    parser.add_argument("-s", "--serial", help="Target a specific ADB device serial")
    parser.add_argument("--compat", action="store_true", help="Show Denial WM distro & SoC/GPU compatibility matrix and exit")
    parser.add_argument("--install", action="store_true", help="Deploy chroot via android_chroot and install Denial WM")
    parser.add_argument("--distro", default="archlinux", help="Target distro for --install or --launch (default: archlinux)")
    parser.add_argument("--release", default="current", help="Target release for --install (default: current)")
    parser.add_argument("--desktop", choices=["denial", "hyprland", "plasma-mobile", "phosh", "auto"], default="denial", help="Desktop session for --launch (default: denial)")
    parser.add_argument("--profile", choices=["auto", "mobile", "desktop"], default="auto", help="Denial shell profile: auto, mobile, desktop (default: auto)")
    parser.add_argument("--push", action="store_true", help="Push modular LOA scripts to /data/local/tmp/loa/ on target device(s)")
    parser.add_argument("--launch", action="store_true", help="Launch LOA session on target device(s)")
    parser.add_argument("--provision", action="store_true", help="Install/update Denial in an existing Arch rootfs")
    parser.add_argument("--denial-bundle", type=Path, help="Checksummed upstream ARM64 candidate tar bundle (with --install/--provision)")
    parser.add_argument("--configure-display", action="store_true", help="Guide rotation selection and three-point touch calibration")
    parser.add_argument("--user", help="Linux username to create or update (prompted on interactive --install, default: loa)")
    parser.add_argument("--set-password", action="store_true", help="Set the Linux user's password securely")
    parser.add_argument("--password-stdin", action="store_true", help="Read the Linux user password from stdin instead of an interactive prompt")
    parser.add_argument("--stop", action="store_true", help="Request normal session exit and Android restoration")
    parser.add_argument("--status", action="store_true", help="Show live LOA session, audio, Bluetooth, battery, and sudo status")
    parser.add_argument("--advisor", action="store_true", help="Analyze hardware features and explain how each subsystem will work under LOA")
    parser.add_argument("--json", action="store_true", help="Output --advisor report as JSON")
    args = parser.parse_args()
    if args.password_stdin and not (args.install or args.provision or args.set_password):
        parser.error("--password-stdin requires --install, --provision, or --set-password.")
    if args.configure_display and (args.install or args.provision or args.push or args.launch or args.stop or args.set_password):
        parser.error("Run --configure-display separately from other actions.")
    if (args.install or args.provision or args.set_password or args.configure_display) and args.distro != "archlinux":
        parser.error("Automated provisioning and setup currently support Arch Linux only.")
    username = args.user
    if args.install and not username and not args.password_stdin and sys.stdin.isatty():
        username = input("Choose the Linux username [loa]: ").strip() or "loa"
    username = username or "loa"
    if username == "root" or not re.fullmatch(r"[a-z_][a-z0-9_-]{0,31}", username):
        parser.error("Invalid Linux username. Use lowercase letters, digits, '_' or '-', and not 'root'.")
    supplied_password = None
    if args.install or args.set_password or args.password_stdin:
        if args.password_stdin:
            supplied_password = sys.stdin.readline().rstrip("\r\n")
        elif not sys.stdin.isatty():
            parser.error("Password setup needs an interactive terminal or --password-stdin.")
        else:
            supplied_password = getpass.getpass(f"Choose the password for '{username}': ")
            if supplied_password != getpass.getpass("Confirm password: "):
                parser.error("Passwords do not match.")
        if len(supplied_password) < 8 or any(c in supplied_password for c in "\n\r\x00:"):
            parser.error("Use at least 8 characters without colons or newlines.")
    if args.install and args.provision:
        parser.error("Choose --install for a new rootfs or --provision for an existing one.")
    if args.stop and (args.install or args.provision or args.push or args.launch):
        parser.error("Use --stop separately from installation or launch.")
    if args.denial_bundle and not (args.install or args.provision):
        parser.error("--denial-bundle requires --install or --provision")

    if args.compat:
        print_compat_matrix()
        sys.exit(0)

    if not shutil.which("adb"):
        print("ERROR: 'adb' not found in PATH.", file=sys.stderr)
        sys.exit(1)

    devices = list_devices()
    if args.serial:
        devices = [d for d in devices if d["serial"] == args.serial]

    online = [d for d in devices if d["state"] == "device"]
    if not online:
        print("No online ADB devices detected. Connect a device with USB debugging enabled.")
        sys.exit(1)

    mutating = args.install or args.provision or args.push or args.launch or args.stop or args.set_password or args.configure_display
    if mutating and len(online) > 1 and not args.serial:
        parser.error("Multiple devices connected. Use --serial to select one device.")
    if not re.fullmatch(r"[a-z0-9][a-z0-9_-]*", args.distro):
        parser.error("Invalid distro identifier.")
    failed = False
    advisor_mod = None
    if args.advisor:
        import importlib.util
        spec = importlib.util.spec_from_file_location("loa_advisor", SCRIPT_DIR / "helpers" / "loa-advisor.py")
        advisor_mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(advisor_mod)
    for dev in online:
        info = probe_device(dev)
        if args.advisor:
            analysis = advisor_mod.analyze_device(info)
            if args.json:
                print(json.dumps({"device": info, "analysis": analysis}, indent=2))
            else:
                print(advisor_mod.format_advisor_report(info, analysis))
            continue
        print_report(info)
        if not info["rooted"]:
            failed = failed or mutating
            continue
        if args.configure_display:
            failed = not configure_display(dev["serial"]) or failed
            continue
        if args.stop:
            failed = not stop_loa(dev["serial"]) or failed
            continue
        if args.status:
            failed = not status_loa(dev["serial"]) or failed
            continue
        if args.install or args.provision:
            if info.get("arch") != "aarch64":
                print("ERROR: Automatic Denial installation requires an ARM64 device.", file=sys.stderr)
                failed = True
                continue
            if not install_denial_env(dev["serial"], distro=args.distro, release=args.release,
                                      provision_only=args.provision, bundle=args.denial_bundle):
                failed = True
                continue
        elif args.push:
            if not push_scripts(dev["serial"]):
                failed = True
                continue
        if args.install or args.set_password or args.password_stdin:
            if args.install or args.user:
                user_cmd = (
                    "mkdir -p /data/local/tmp/loa /data/local/chroot/archlinux/usr/local/lib/loa && "
                    "cp /data/local/tmp/loa/helpers/loa-user.py /data/local/chroot/archlinux/usr/local/lib/loa/user.py && "
                    "sed -i '/^LOA_USER=/d' /data/local/tmp/loa/device.conf 2>/dev/null; "
                    f"printf 'LOA_USER=%s\\n' {shlex.quote(username)} >> /data/local/tmp/loa/device.conf && "
                    f"chroot /data/local/chroot/archlinux /usr/bin/python3 /usr/local/lib/loa/user.py --user {shlex.quote(username)}"
                )
                ok, output = adb_root_shell(dev["serial"], user_cmd)
                if not ok:
                    print(f"ERROR: Linux user setup failed: {output}", file=sys.stderr)
                    failed = True
                    continue
            password = supplied_password
            ok, output = adb_root_shell(dev["serial"], "chroot /data/local/chroot/archlinux /usr/sbin/chpasswd", input_text=f"{username}:{password}\n")
            password = None
            supplied_password = None
            if not ok:
                print(f"ERROR: Password update failed: {output}", file=sys.stderr)
                failed = True
                continue
        if args.install and not args.password_stdin and sys.stdin.isatty():
            if input("Set up display orientation and touch now? [Y/n] ").strip().lower() != "n":
                if not configure_display(dev["serial"]):
                    print("[LOA] Display setup was not saved. Run --configure-display later.")
        if args.launch:
            if not launch_loa(dev["serial"], distro=args.distro, desktop=args.desktop, profile=args.profile):
                failed = True
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
