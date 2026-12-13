#!/usr/bin/env python3
"""Analyze probed Android device capabilities and explain what will work under LOA."""
import argparse
import json
import sys


STATUS_LABELS = {
    "native": "NATIVE",
    "bridged": "BRIDGED",
    "partial": "PARTIAL",
    "software": "SOFTWARE",
    "limited": "LIMITED",
    "unsupported": "UNSUPPORTED",
}


def analyze_device(info):
    """Return a structured compatibility analysis and human-readable commentary."""
    rooted = bool(info.get("rooted"))
    arch = info.get("arch", "unknown")
    soc = info.get("soc_platform", "unknown")
    hardware = info.get("hardware", "unknown")
    kernel = info.get("kernel", "unknown")
    display = info.get("display_backend", "None")
    drm_driver = info.get("drm_driver", "")
    gpu = info.get("gpu_vendor", "Unknown")
    mali_ddk = info.get("mali_ddk", "")
    backlight = info.get("backlight", "None")
    touch = info.get("touch_device", "None detected")
    alsa = info.get("alsa", "none")
    audio_xml = info.get("audio_xml", "none")
    bt = info.get("bt", "hal-only")
    iio = info.get("iio", "hal-only")
    defex = bool(info.get("defex"))
    wifi_iface = info.get("wifi_iface", "")
    has_ion = bool(info.get("has_ion"))
    virgl = bool(info.get("virgl_installed"))
    libmali = bool(info.get("libmali_installed"))

    if not rooted:
        return {
            "tier": "BLOCKED",
            "summary": "Root access (uid=0) is required to quiesce Android and take over DRM/KMS.",
            "expected_experience": "Cannot launch LOA until the device is rooted and ADB root shell is available.",
            "recommended_renderer": "none",
            "subsystems": [
                {
                    "name": "Root / Privileged Control",
                    "status": "unsupported",
                    "how": "ADB shell does not have uid=0 access.",
                    "detail": "LOA must stop SurfaceFlinger/Zygote, bind kernel device nodes, and run chroot as root.",
                }
            ],
            "next_steps": [
                "Enable root access on the device and verify `adb shell su -c id` returns uid=0.",
                "Re-run `python3 loa.py --advisor` once root access is active.",
            ],
        }

    subsystems = []
    score = 0

    # 1. CPU Architecture
    if arch == "aarch64":
        score += 15
        subsystems.append({
            "name": "CPU Architecture",
            "status": "native",
            "how": "64-bit ARM64 (aarch64) — full Arch Linux ARM & Denial WM binary support.",
            "detail": f"SoC platform `{soc}` ({hardware}), kernel `{kernel}`.",
        })
    else:
        subsystems.append({
            "name": "CPU Architecture",
            "status": "limited",
            "how": f"Architecture `{arch}` detected; automated Denial WM provisioning targets aarch64.",
            "detail": "Manual chroot setup is required for non-ARM64 devices.",
        })

    # 2. Display / DRM/KMS
    has_drm = display.startswith("DRM/KMS")
    if has_drm:
        score += 25
        drv_note = f" (driver: {drm_driver})" if drm_driver else ""
        if "sprd" in drm_driver.lower() or "unisoc" in soc.lower() or "ums" in soc.lower():
            how = f"DRM/KMS active{drv_note} with LOA ION DMA-BUF + AFBC/CTM reset."
            detail = (
                "Unisoc sprd_drm lacks PRIME_HANDLE_TO_FD and retains Android AFBC/CTM plane state. "
                "LOA clears plane/CRTC properties via loa-drm-reset.py and uses /dev/ion DMA-BUF buffers."
            )
            st = "bridged"
        else:
            how = f"Native atomic DRM/KMS{drv_note} on {info.get('drm_output', 'DSI-1')}."
            detail = (
                "Denial WM drives the panel directly via KMS/seatd with full native resolution and "
                "high refresh rate support (60/90/120 Hz where panel supports it)."
            )
            st = "native"
        subsystems.append({"name": "Display (DRM/KMS)", "status": st, "how": how, "detail": detail})
    elif display.startswith("Framebuffer"):
        score += 5
        subsystems.append({
            "name": "Display (Framebuffer)",
            "status": "software",
            "how": "Legacy /dev/fb0 only — Denial WM requires DRM/KMS.",
            "detail": "Use Weston fbdev or nested Phosh fallback; hardware KMS compositing is unavailable.",
        })
    else:
        subsystems.append({
            "name": "Display",
            "status": "unsupported",
            "how": "Neither /dev/dri/card0 nor /dev/fb0 was found.",
            "detail": "Kernel does not expose a standard Linux display interface.",
        })

    # 3. GPU Acceleration
    recommended_renderer = "pixman"
    if has_drm and "Adreno" in gpu:
        score += 25
        recommended_renderer = "vulkan"
        subsystems.append({
            "name": "GPU Acceleration",
            "status": "native",
            "how": "Qualcomm Adreno (/dev/kgsl-3d0) via Mesa Turnip KGSL + Zink (GLES 3.2 / Vulkan 1.3).",
            "detail": (
                "Smooth hardware-accelerated Flutter Impeller shell and GPU-accelerated apps (Firefox/Chromium). "
                "Best overall LOA experience."
            ),
        })
    elif has_drm and "Mainline DRM" in gpu:
        score += 25
        recommended_renderer = "gles2"
        subsystems.append({
            "name": "GPU Acceleration",
            "status": "native",
            "how": "Mainline DRM render node (/dev/dri/renderD128) with upstream Mesa GBM/GLES.",
            "detail": "Direct zero-copy hardware acceleration via Mesa Panfrost/Freedreno/Lima.",
        })
    elif has_drm and "Mali" in gpu:
        ddk_label = mali_ddk or "unknown DDK"
        if libmali:
            score += 20
            recommended_renderer = "libmali"
            subsystems.append({
                "name": "GPU Acceleration",
                "status": "bridged",
                "how": f"ARM Mali (/dev/mali0, {ddk_label}) using installed libmali.so.",
                "detail": (
                    "Note: libmali.so MUST match the kernel Mali DDK ABI exactly (e.g. r34p0 vs g24p0); "
                    "an ABI mismatch falls back to virpipe or software rendering."
                ),
            })
        elif virgl:
            score += 15
            recommended_renderer = "virpipe"
            ion_note = " + /dev/ion scanout readback" if has_ion else ""
            subsystems.append({
                "name": "GPU Acceleration",
                "status": "bridged",
                "how": f"ARM Mali (/dev/mali0, {ddk_label}) via Android virgl_test_server (ANGLE/Vulkan) -> Mesa virpipe{ion_note}.",
                "detail": (
                    "Uses the device's own ABI-matched Android Mali Vulkan driver for Flutter shaders/rasterization "
                    "while copying finished frames into KMS scanout. Much faster than llvmpipe CPU rendering."
                ),
            })
        else:
            score += 5
            recommended_renderer = "pixman"
            subsystems.append({
                "name": "GPU Acceleration",
                "status": "software",
                "how": f"ARM Mali (/dev/mali0, {ddk_label}) — currently CPU software rendering (llvmpipe).",
                "detail": (
                    "Open-source Panfrost cannot run on downstream Android mali_kbase kernels. "
                    "Install loa-virgl (virpipe) or a DDK-matching glibc GBM libmali.so for GPU acceleration."
                ),
            })
    else:
        subsystems.append({
            "name": "GPU Acceleration",
            "status": "software",
            "how": "No supported GPU render device detected; CPU software rendering (pixman/llvmpipe).",
            "detail": "Usable for lightweight terminals and basic apps; animations will run at low FPS (~5-15 FPS).",
        })

    # 4. Audio / Real Speakers
    if alsa != "none":
        score += 10
        if audio_xml in ("qualcomm", "unisoc"):
            xml_desc = (
                "Qualcomm mixer_paths*.xml" if audio_xml == "qualcomm" else "Unisoc audio_route.xml"
            )
            subsystems.append({
                "name": "Audio (Speakers)",
                "status": "native",
                "how": f"ALSA card `{alsa}` + automatic speaker routing from {xml_desc} -> PipeWire `Device Speaker` sink.",
                "detail": "loa-audio.py parses the device's Android mixer XML, enables the SmartPA/codec speaker path, and exposes hw:0,0 in PipeWire.",
            })
        else:
            subsystems.append({
                "name": "Audio (Speakers)",
                "status": "partial",
                "how": f"ALSA card `{alsa}` exposed to PipeWire `Device Speaker` sink (generic mixer unmute).",
                "detail": "No Qualcomm/Unisoc mixer XML was found; speaker amplifier controls may need a device-specific amixer rule.",
            })
    else:
        subsystems.append({
            "name": "Audio (Speakers)",
            "status": "unsupported",
            "how": "No ALSA sound card detected in /proc/asound/cards.",
            "detail": "PipeWire will fall back to Dummy Output unless USB-C audio is attached.",
        })

    # 5. Wi-Fi & Networking
    if wifi_iface:
        score += 10
        subsystems.append({
            "name": "Wi-Fi & Networking",
            "status": "native",
            "how": f"Direct Linux NetworkManager + wpa_supplicant control on `{wifi_iface}`.",
            "detail": "LOA hands off Wi-Fi cleanly from Android wpa_supplicant and manages networks inside Denial Settings.",
        })
    else:
        score += 5
        subsystems.append({
            "name": "Wi-Fi & Networking",
            "status": "partial",
            "how": "Shared Android host network routing (no standalone wireless interface detected).",
            "detail": "Internet works via Android's active connection; native Linux Wi-Fi scanning requires an exposed cfg80211 interface.",
        })

    # 6. Backlight / Brightness
    if backlight and backlight != "None":
        score += 5
        subsystems.append({
            "name": "Screen Brightness",
            "status": "native",
            "how": f"Kernel backlight `{backlight}` controlled via Denial Settings & loa-login1.",
            "detail": "Full slider support in Denial WM with direct sysfs + D-Bus SetBrightness fallback.",
        })
    else:
        subsystems.append({
            "name": "Screen Brightness",
            "status": "limited",
            "how": "No /sys/class/backlight node exposed by the kernel.",
            "detail": "Brightness stays at the level set before launching LOA.",
        })

    # 7. Touchscreen
    if touch and touch != "None detected":
        score += 5
        subsystems.append({
            "name": "Touchscreen & Input",
            "status": "native",
            "how": f"Direct evdev/libinput multitouch on `{touch}` + volume/power keys.",
            "detail": "Use `python3 loa.py --configure-display` if rotation or touch orientation needs calibration.",
        })
    else:
        subsystems.append({
            "name": "Touchscreen & Input",
            "status": "limited",
            "how": "No touchscreen evdev node detected (USB/Bluetooth keyboard & mouse still work).",
            "detail": "Verify /dev/input/event* capabilities if the device has a built-in touch panel.",
        })

    # 8. Sensors / Auto-Rotation
    if iio in ("ready", "sprd-sensorhub"):
        score += 5
        src = "Unisoc sprd-sensorhub (/dev/iio:device0)" if iio == "sprd-sensorhub" else "Kernel IIO accelerometer/gyro"
        subsystems.append({
            "name": "Gyro & Auto-Rotation",
            "status": "native",
            "how": f"{src} -> loa-steinerd (org.steinerd + iio-sensor-proxy).",
            "detail": "Live hardware auto-rotation and ambient light readings work automatically in Denial WM.",
        })
    else:
        subsystems.append({
            "name": "Gyro & Auto-Rotation",
            "status": "limited",
            "how": "Sensors are locked behind Android Qualcomm ADSP / Sensor HAL (no kernel IIO).",
            "detail": "Auto-rotation is unavailable natively; fixed landscape/portrait rotation works via `--configure-display` or `/run/loa/orientation`.",
        })

    # 9. Bluetooth
    if bt == "hci":
        subsystems.append({
            "name": "Bluetooth",
            "status": "native",
            "how": "Kernel HCI adapter (/sys/class/bluetooth/hci*) ready for BlueZ.",
            "detail": "Denial Bluetooth settings work out of the box.",
        })
    elif bt == "hciuart":
        subsystems.append({
            "name": "Bluetooth",
            "status": "limited",
            "how": "Kernel HCI UART driver present, but stock Android BT HAL may conflict.",
            "detail": "Disabled by default for stability (`LOA_BT_HCIUART=1` to test); a USB-C Bluetooth adapter works reliably.",
        })
    else:
        subsystems.append({
            "name": "Bluetooth",
            "status": "unsupported",
            "how": "Android BT HIDL HAL only (kernel lacks CONFIG_BT_HCIUART and /dev/vhci).",
            "detail": "Built-in BT cannot be handed directly to BlueZ; plug in a USB-C Bluetooth dongle for native BlueZ.",
        })

    # 10. Sudo / Kernel Security
    if defex:
        subsystems.append({
            "name": "Sudo & Root Commands",
            "status": "bridged",
            "how": "Samsung DEFEX blocks setuid under /data -> LOA auto-activates PAM `loa-sudo` broker.",
            "detail": "`sudo` works normally inside the terminal with your user password via /run/loa/sudo.sock.",
        })
    else:
        subsystems.append({
            "name": "Sudo & Root Commands",
            "status": "native",
            "how": "Standard Linux setuid `sudo` supported natively.",
            "detail": "No kernel setuid restrictions detected.",
        })

    # Tier & summary
    if not has_drm:
        tier = "LIMITED (No DRM/KMS)"
        expected = "Denial WM requires DRM/KMS. Only framebuffer software desktops can run."
    elif score >= 85 and recommended_renderer in ("vulkan", "gles2"):
        tier = "EXCELLENT (Tier A — Full GPU Acceleration)"
        expected = (
            "Smooth 60-90 Hz hardware-accelerated Denial WM desktop/mobile experience with "
            "real speakers, Wi-Fi, brightness, and GPU-accelerated browser/apps."
        )
    elif score >= 65 and recommended_renderer in ("libmali", "virpipe"):
        tier = "GOOD (Tier B — Bridged GPU Acceleration)"
        expected = (
            "Hardware-accelerated Denial WM via bridged Mali GPU (virpipe/libmali) with "
            "speakers, Wi-Fi, brightness, and usable desktop/tablet responsiveness."
        )
    else:
        tier = "EXPERIMENTAL (Tier C — Software Rendering)"
        expected = (
            "Denial WM boots and renders on screen via CPU llvmpipe (~5-10 FPS); "
            "best suited for terminals, light apps, or testing until GPU acceleration is enabled."
        )

    serial = info.get("serial", "<serial>")
    chroots = info.get("chroots") or []
    next_steps = []
    if "archlinux" not in chroots:
        next_steps.append(f"Install Arch Linux + Denial WM: `python3 loa.py -s {serial} --install`")
    else:
        next_steps.append(f"Push latest runtime & launch: `python3 loa.py -s {serial} --push --launch`")
    if has_drm and "Mali" in gpu and not virgl and not libmali:
        next_steps.append("For GPU acceleration on Mali: deploy `loa-virgl` (virpipe) or a DDK-matching glibc `libmali.so`.")
    if iio == "hal-only":
        next_steps.append(f"Configure portrait/landscape rotation & touch: `python3 loa.py -s {serial} --configure-display`")
    next_steps.append(f"Check live session health (audio/Wi-Fi/battery/sudo): `python3 loa.py -s {serial} --status`")

    return {
        "tier": tier,
        "score": min(score, 100),
        "summary": expected,
        "expected_experience": expected,
        "recommended_renderer": recommended_renderer,
        "subsystems": subsystems,
        "next_steps": next_steps,
    }


def format_advisor_report(info, analysis):
    lines = []
    lines.append("=" * 78)
    lines.append(
        f" LOA DEVICE COMPATIBILITY ADVISOR — {info.get('model', 'Unknown')} "
        f"({info.get('device', 'unknown')}) [{info.get('serial', 'local')}]"
    )
    lines.append("=" * 78)
    score_str = f"  (Score: {analysis['score']}/100)" if "score" in analysis else ""
    lines.append(f" Verdict         : {analysis['tier']}{score_str}")
    lines.append(f" Renderer Plan   : {analysis['recommended_renderer']}")
    lines.append(f" Expected UX     : {analysis['expected_experience']}")
    lines.append("-" * 78)
    lines.append(" Subsystem Breakdown:")
    for item in analysis["subsystems"]:
        tag = STATUS_LABELS.get(item["status"], item["status"].upper())
        lines.append(f"  [{tag:<11}] {item['name']}: {item['how']}")
        lines.append(f"                -> {item['detail']}")
    lines.append("-" * 78)
    lines.append(" Recommended Next Steps:")
    for idx, step in enumerate(analysis["next_steps"], 1):
        lines.append(f"  {idx}. {step}")
    lines.append("=" * 78)
    return "\n".join(lines)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--input-json", help="Read probed device info JSON from file (or '-' for stdin)")
    parser.add_argument("--json", action="store_true", help="Emit analysis as JSON")
    args = parser.parse_args()

    if args.input_json == "-":
        info = json.load(sys.stdin)
    elif args.input_json:
        with open(args.input_json, "r", encoding="utf-8") as fh:
            info = json.load(fh)
    else:
        print("Usage: python3 loa.py --advisor  (or pass --input-json <file>)", file=sys.stderr)
        return 1

    analysis = analyze_device(info)
    if args.json:
        print(json.dumps(analysis, indent=2))
    else:
        print(format_advisor_report(info, analysis))
    return 0


if __name__ == "__main__":
    sys.exit(main())
