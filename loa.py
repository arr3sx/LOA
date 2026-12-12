#!/usr/bin/env python3
"""
LOA (Linux on Android) — Cross-Platform Host Diagnostic & Launcher Tool

Detects connected Android and AOSP-based devices over ADB, inspects root access,
kernel display backends (DRM/KMS or fbdev), GPU hardware, composer HAL services,
and input/backlight subsystems, and reports the supported Linux distribution,
desktop environment, and graphics acceleration methods for each device.

Works on Linux, macOS, and Windows using only the Python 3 standard library.
"""

import argparse
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path


SCRIPT_DIR = Path(__file__).resolve().parent


def run_adb(args, serial=None, timeout=15):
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


def adb_root_shell(serial, shell_cmd, timeout=15):
    rc, out, err = run_adb(["shell", f"su -c '{shell_cmd}'"], serial=serial, timeout=timeout)
    if rc == 0:
        return True, out
    rc2, out2, _ = run_adb(["shell", f"su 0 sh -c '{shell_cmd}'"], serial=serial, timeout=timeout)
    if rc2 == 0:
        return True, out2
    return False, err or out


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
        "display_backend": "none",
        "drm_output": "none",
        "composer": "none",
        "gpu_vendor": "unknown",
        "mali_ddk": "",
        "touch_device": "none",
        "backlight": "none",
        "chroot_installed": False,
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
        "echo BRAND=$(getprop ro.product.brand); "
        "echo FLAVOR=$(getprop ro.build.flavor); "
        "echo HAS_DRM=$([ -e /dev/dri/card0 ] && echo 1 || echo 0); "
        "echo HAS_RENDER=$([ -e /dev/dri/renderD128 ] && echo 1 || echo 0); "
        "echo HAS_FB=$([ -e /dev/fb0 -o -e /dev/graphics/fb0 ] && echo 1 || echo 0); "
        "echo HAS_KGSL=$([ -e /dev/kgsl-3d0 ] && echo 1 || echo 0); "
        "echo HAS_MALI=$([ -e /dev/mali0 ] && echo 1 || echo 0); "
        "echo HAS_CHROOT=$([ -d /data/local/chroot/debian/usr/bin ] && echo 1 || echo 0); "
        "echo HAS_VIRGL=$([ -x /data/local/tmp/loa-virgl/libexec/virglrenderer/virgl_test_server ] && echo 1 || echo 0); "
        "echo HAS_LIBMALI=$([ -f /data/local/chroot/debian/usr/local/lib/loa-mali/libmali.so ] && echo 1 || echo 0); "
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
        "grep -E \"^N: Name=\" /proc/bus/input/devices 2>/dev/null | grep -iE \"touch|fts|goodix|synaptics|novatek|chipone|himax|focaltech|ilitek\" | head -n 1 | sed \"s/^N: Name=/TOUCH=/\""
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

    flavor = (kv.get("FLAVOR", "") + " " + dev["product"]).lower()
    if any(tag in flavor for tag in ("lineage", "aosp", "gsi", "crdroid", "pixelos", "evolution")):
        info["os_type"] = "AOSP-based"
    else:
        info["os_type"] = "Android"

    if kv.get("HAS_DRM") == "1":
        info["display_backend"] = "DRM/KMS (/dev/dri/card0)"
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

    info["chroot_installed"] = kv.get("HAS_CHROOT") == "1"
    info["virgl_installed"] = kv.get("HAS_VIRGL") == "1"
    info["libmali_installed"] = kv.get("HAS_LIBMALI") == "1"
    return info


def build_recommendations(info):
    if not info["rooted"]:
        return {
            "status": "BLOCKED — Root access is required on the target device.",
            "distro": "Debian Trixie (arm64)",
            "gpu_method": "Unavailable without root access.",
            "desktops": [],
        }

    if info["display_backend"].startswith("DRM/KMS"):
        if "Adreno" in info["gpu_vendor"]:
            gpu_method = (
                "Official Mesa Turnip KGSL + Zink (OpenGL 4.6 / Vulkan 1.3 hardware acceleration "
                "directly over /dev/kgsl-3d0)."
            )
            desktops = [
                "Labwc + Waybar (Recommended for tablets: single-compositor, zero nesting, full Adreno GPU)",
                "Phosh (Single-compositor mobile shell, full Adreno GPU)",
                "Hyprland (Single-compositor tiling Wayland, full Adreno GPU)",
                "KDE Plasma Mobile (Supported via setup-debian-plasma-mobile.sh)",
            ]
        elif "Mali" in info["gpu_vendor"]:
            ddk = f" ({info['mali_ddk']})" if info["mali_ddk"] else ""
            if info["libmali_installed"]:
                gpu_method = f"Official ARM libmali GBM/Wayland{ddk} (native OpenGL ES 3.2 on /dev/mali0)."
            elif info["virgl_installed"]:
                gpu_method = (
                    f"Android Bionic virgl_test_server (ANGLE Vulkan) -> Mesa virpipe{ddk} "
                    "(or official ARM libmali GBM/Wayland if matching GPU ID/DDK is available)."
                )
            else:
                gpu_method = (
                    f"DRM/KMS software rendering (pixman) by default{ddk}; install official ARM libmali "
                    "(for matching Mali-G31/G52/G610) or loa-virgl (ANGLE Vulkan -> Mesa virpipe) for GPU acceleration."
                )
            desktops = [
                "KDE Plasma Mobile (Recommended: Weston DRM + KWin Wayland)",
                "Labwc + Waybar (Lightweight floating Wayland desktop)",
                "Phosh (Mobile shell)",
            ]
        elif "Mainline DRM" in info["gpu_vendor"]:
            gpu_method = "Official Mainline Mesa GBM/GLES2 (Panfrost / Panthor / Freedreno / Lima)."
            desktops = [
                "KDE Plasma Mobile",
                "Labwc + Waybar",
                "Phosh",
            ]
        else:
            gpu_method = "DRM/KMS software rendering (pixman)."
            desktops = ["Labwc + Waybar", "Phosh", "Weston"]
        status = "SUPPORTED (Native DRM/KMS)"
    elif info["display_backend"].startswith("Framebuffer"):
        gpu_method = "Framebuffer (fbdev) software rendering via Weston fbdev or Xorg fbdev fallback."
        desktops = ["Weston (fbdev)", "Phosh (nested over Weston/Xorg fbdev)"]
        status = "PARTIALLY SUPPORTED (Framebuffer fallback — no DRM/KMS)"
    else:
        gpu_method = "No supported kernel display interface (/dev/dri/card0 or /dev/fb0) detected."
        desktops = []
        status = "UNSUPPORTED (Missing DRM/KMS and fbdev)"

    return {
        "status": status,
        "distro": f"Debian Trixie ({'arm64' if 'aarch64' in info['arch'] else info['arch']})",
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
        print(f" Architecture    : {info['arch']}  |  Hardware: {info['hardware']}")
        print(f" Kernel          : {info['kernel']}")
        print(f" Display Backend : {info['display_backend']}  (Output: {info['drm_output']})")
        print(f" Composer HAL    : {info['composer']}")
        mali_tag = f" [DDK: {info['mali_ddk']}]" if info["mali_ddk"] else ""
        print(f" GPU Hardware    : {info['gpu_vendor']}{mali_tag}")
        print(f" Touchscreen     : {info['touch_device']}")
        print(f" Backlight       : {info['backlight']}")
        print(f" Debian Chroot   : {'Installed (/data/local/chroot/debian)' if info['chroot_installed'] else 'Not installed'}")
    print("-" * 74)
    print(f" LOA Status      : {rec['status']}")
    print(f" Target Distro   : {rec['distro']}")
    print(f" Graphics Method : {rec['gpu_method']}")
    if rec["desktops"]:
        print(" Desktop Options :")
        for d in rec["desktops"]:
            print(f"   - {d}")
    print("=" * 74)


def push_scripts(serial):
    files = ["loa.sh", "setup-debian-plasma-mobile.sh", "setup-debian-phosh.sh"]
    for fname in files:
        src = SCRIPT_DIR / fname
        if src.is_file():
            rc, out, err = run_adb(["push", str(src), f"/data/local/tmp/{fname}"], serial=serial)
            if rc != 0:
                print(f"ERROR pushing {fname}: {err}", file=sys.stderr)
                return False
            adb_root_shell(serial, f"chmod +x /data/local/tmp/{fname}")
            print(f"[LOA] Pushed {fname} -> /data/local/tmp/{fname}")
    return True


def launch_loa(serial):
    print(f"[LOA] Launching /data/local/tmp/loa.sh on {serial}...")
    ok, out = adb_root_shell(
        serial,
        "rm -f /data/local/tmp/loa.log /data/local/tmp/loa_stdout.log; "
        "(/data/local/tmp/loa.sh >/data/local/tmp/loa_stdout.log 2>&1 </dev/null &); sleep 1",
    )
    if ok:
        print(f"[LOA] Session launched on {serial}. Logs: /data/local/tmp/loa.log")
    else:
        print(f"ERROR launching LOA on {serial}: {out}", file=sys.stderr)


def main():
    parser = argparse.ArgumentParser(
        description="LOA (Linux on Android) — Cross-platform device analyzer and launcher."
    )
    parser.add_argument("-s", "--serial", help="Target a specific ADB device serial")
    parser.add_argument("--push", action="store_true", help="Push LOA scripts to /data/local/tmp/ on target device(s)")
    parser.add_argument("--launch", action="store_true", help="Launch /data/local/tmp/loa.sh on target device(s)")
    args = parser.parse_args()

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

    for dev in online:
        info = probe_device(dev)
        print_report(info)
        if args.push and info["rooted"]:
            push_scripts(dev["serial"])
        if args.launch and info["rooted"]:
            launch_loa(dev["serial"])


if __name__ == "__main__":
    main()
