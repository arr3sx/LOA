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
import shutil
import subprocess
import sys
import re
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
        "echo HAS_DRM=$([ -e /dev/dri/card0 ] && echo 1 || echo 0); "
        "echo HAS_RENDER=$([ -e /dev/dri/renderD128 ] && echo 1 || echo 0); "
        "echo HAS_FB=$([ -e /dev/fb0 -o -e /dev/graphics/fb0 ] && echo 1 || echo 0); "
        "echo HAS_KGSL=$([ -e /dev/kgsl-3d0 ] && echo 1 || echo 0); "
        "echo HAS_MALI=$([ -e /dev/mali0 ] && echo 1 || echo 0); "
        "echo CHROOTS=$(ls -1 /data/local/chroot 2>/dev/null | xargs); "
        "echo HAS_VIRGL=$([ -x /data/local/tmp/loa-virgl/libexec/virglrenderer/virgl_test_server ] && echo 1 || echo 0); "
        "echo HAS_LIBMALI=$([ -f /data/local/chroot/debian/usr/local/lib/loa-mali/libmali.so -o -f /data/local/chroot/archlinux/usr/local/lib/loa-mali/libmali.so ] && echo 1 || echo 0); "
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
    info["soc_platform"] = kv.get("PLAT", "unknown")

    flavor = (kv.get("FLAVOR", "") + " " + dev["product"] + " " + info["kernel"]).lower()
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

    chroots_raw = kv.get("CHROOTS", "")
    info["chroots"] = [c for c in chroots_raw.split() if c]
    info["virgl_installed"] = kv.get("HAS_VIRGL") == "1"
    info["libmali_installed"] = kv.get("HAS_LIBMALI") == "1"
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
        status = "SUPPORTED (Native DRM/KMS)"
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
    print("\nCompatible LXC Distributions for Denial WM (https://github.com/arr3sx/android_chroot):")
    for distro, release, note in DENIAL_COMPATIBLE_DISTROS:
        print(f"  - {distro:<10} ({release:<8}) : {note}")
    print("\nSoC / GPU Support Matrix:")
    print("  - Qualcomm Adreno (/dev/kgsl-3d0) : Supported — Turnip KGSL + Zink (GLES 3.2 / Vulkan 1.3)")
    print("  - ARM Mali (/dev/mali0)           : Supported — ARM libmali (matching DDK) / virpipe / software")
    print("  - Mainline DRM (/dev/dri/render*) : Supported — Mainline Mesa (Panfrost / Panthor / Freedreno)")
    print("  - PowerVR / Unaccelerated fbdev   : Software rendering fallback only (no Denial KMS GPU)\n")


def push_scripts(serial):
    adb_root_shell(
        serial,
        "rm -rf /data/local/tmp/loa /data/local/tmp/loa.sh && "
        "mkdir -p /data/local/tmp/loa/lib && "
        "chmod 777 /data/local/tmp/loa /data/local/tmp/loa/lib",
    )
    files = [
        ("loa.sh", "/data/local/tmp/loa/loa.sh"),
        ("lib/hardware.sh", "/data/local/tmp/loa/lib/hardware.sh"),
        ("lib/android.sh", "/data/local/tmp/loa/lib/android.sh"),
        ("lib/session.sh", "/data/local/tmp/loa/lib/session.sh"),
        ("setup-arch-denial.sh", "/data/local/tmp/loa/setup-arch-denial.sh"),
        ("setup-arch-hyprland.sh", "/data/local/tmp/loa/setup-arch-hyprland.sh"),
        ("setup-debian-phosh.sh", "/data/local/tmp/loa/setup-debian-phosh.sh"),
        ("setup-debian-plasma-mobile.sh", "/data/local/tmp/loa/setup-debian-plasma-mobile.sh"),
    ]
    for rel_path, remote_path in files:
        src = SCRIPT_DIR / rel_path
        if src.is_file():
            rc, _, err = run_adb(["push", str(src), remote_path], serial=serial)
            if rc != 0:
                print(f"ERROR pushing {rel_path}: {err}", file=sys.stderr)
                return False
            adb_root_shell(serial, f"chmod 0755 {remote_path}")
    # Maintain convenience symlink at legacy /data/local/tmp/loa.sh path
    adb_root_shell(serial, "ln -sf /data/local/tmp/loa/loa.sh /data/local/tmp/loa.sh")
    print("[LOA] Pushed modular LOA suite -> /data/local/tmp/loa/")
    return True


def install_denial_env(serial, distro="archlinux", release="current"):
    if not ANDROID_CHROOT_PY.is_file():
        print(f"ERROR: android_chroot deployer not found at {ANDROID_CHROOT_PY}", file=sys.stderr)
        print("Clone it from: https://github.com/arr3sx/android_chroot", file=sys.stderr)
        return False

    print(f"[LOA] Deploying {distro}/{release} via android_chroot onto {serial}...")
    rc = subprocess.call(
        [sys.executable, str(ANDROID_CHROOT_PY), "-d", distro, "-r", release, "-s", serial]
    )
    if rc != 0:
        print(f"ERROR: android_chroot deployment failed with code {rc}.", file=sys.stderr)
        return False

    if not push_scripts(serial):
        return False

    if distro == "archlinux":
        print(f"[LOA] Provisioning Arch Linux + Denial WM on {serial}...")
        adb_root_shell(
            serial,
            "cp /data/local/tmp/loa/setup-arch-denial.sh /data/local/chroot/archlinux/root/setup-arch-denial.sh && "
            "/data/local/bin/android_chroot_archlinux sh /root/setup-arch-denial.sh",
            timeout=300,
        )
    return True


def launch_loa(serial, distro="auto", desktop="denial", profile="auto"):
    print(f"[LOA] Launching modular LOA ({desktop}, distro={distro}, profile={profile}) on {serial}...")
    inner = (
        f"rm -f /data/local/tmp/loa.log && "
        f"LOA_DISTRO={distro} LOA_DESKTOP={desktop} DENIAL_SHELL_PROFILE={profile} "
        f"setsid sh /data/local/tmp/loa/loa.sh >/data/local/tmp/loa.log 2>&1 </dev/null &"
    )
    proc = subprocess.Popen(
        ["adb", "-s", serial, "shell", f"su -c '{inner}'"],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        start_new_session=True,
    )
    try:
        proc.wait(timeout=3)
    except subprocess.TimeoutExpired:
        proc.terminate()
    print(f"[LOA] Session launched on {serial}. Logs: /data/local/tmp/loa.log")


def main():
    parser = argparse.ArgumentParser(
        description="LOA (Linux on Android) — Denial-first cross-platform device analyzer, installer, and launcher."
    )
    parser.add_argument("-s", "--serial", help="Target a specific ADB device serial")
    parser.add_argument("--compat", action="store_true", help="Show Denial WM distro & SoC/GPU compatibility matrix and exit")
    parser.add_argument("--install", action="store_true", help="Deploy chroot via android_chroot and install Denial WM")
    parser.add_argument("--distro", default="archlinux", help="Target distro for --install or --launch (default: archlinux)")
    parser.add_argument("--release", default="current", help="Target release for --install (default: current)")
    parser.add_argument("--desktop", default="denial", help="Desktop session for --launch (default: denial)")
    parser.add_argument("--profile", default="auto", help="Denial shell profile: auto, mobile, desktop (default: auto)")
    parser.add_argument("--push", action="store_true", help="Push modular LOA scripts to /data/local/tmp/loa/ on target device(s)")
    parser.add_argument("--launch", action="store_true", help="Launch LOA session on target device(s)")
    args = parser.parse_args()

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

    for dev in online:
        info = probe_device(dev)
        print_report(info)
        if not info["rooted"]:
            continue
        if args.install:
            install_denial_env(dev["serial"], distro=args.distro, release=args.release)
        elif args.push:
            push_scripts(dev["serial"])
        if args.launch:
            launch_loa(dev["serial"], distro=args.distro, desktop=args.desktop, profile=args.profile)


if __name__ == "__main__":
    main()
