#!/usr/bin/env python3
"""Configure Android ASoC speaker ALSA routing and PipeWire hardware sink for LOA."""
import argparse
import os
from pathlib import Path
import re
import subprocess
import sys
import xml.etree.ElementTree as ET


def parse_asound_cards(text):
    cards = []
    for line in text.splitlines():
        match = re.match(r"^\s*(\d+)\s+\[([^\]]+)\]:\s*(.+)$", line)
        if match:
            cards.append((int(match.group(1)), match.group(2).strip(), match.group(3).strip()))
    return cards


def parse_asound_pcm(text):
    pcms = []
    for line in text.splitlines():
        match = re.match(r"^\s*(\d+)-(\d+):\s*(.+)$", line)
        if not match:
            continue
        card = int(match.group(1))
        dev = int(match.group(2))
        rest = match.group(3)
        name = rest.split(":", 1)[0].strip()
        has_playback = "playback" in rest.lower()
        pcms.append((card, dev, name, has_playback))
    return pcms


def select_playback_pcm(pcms, card=0):
    candidates = [p for p in pcms if p[0] == card and p[3]]
    if not candidates:
        return f"hw:{card},0"
    preferred_tokens = ("multimedia1", "fe_st_normal_ap01", "normal", "deep", "primary", "playback")
    for token in preferred_tokens:
        for c, d, name, _ in candidates:
            if token in name.lower():
                return f"hw:{c},{d}"
    c, d, _, _ = candidates[0]
    return f"hw:{c},{d}"


def select_mixer_xml(xml_dir, card_id="", card_name=""):
    xml_root = Path(xml_dir)
    if not xml_root.is_dir():
        return None, None
    audio_route = xml_root / "audio_route.xml"
    if audio_route.is_file() and ("sprd" in card_id.lower() or "sprd" in card_name.lower() or not list(xml_root.glob("mixer_paths*.xml"))):
        return "unisoc", audio_route

    card_text = f"{card_id} {card_name}".lower()
    card_tokens = [tok for tok in re.split(r"[^a-z0-9]+", card_text) if len(tok) >= 3 and tok not in ("snd", "card", "audio")]

    best = None
    best_score = -10_000
    for path in sorted(xml_root.glob("mixer_paths*.xml")):
        lname = path.name.lower()
        if "sound_trigger" in lname:
            continue
        stem = path.stem.lower().replace("mixer_paths", "").strip("_-")
        score = 0
        if not stem:
            score += 5
        else:
            stem_tokens = [tok for tok in re.split(r"[^a-z0-9]+", stem) if tok]
            for tok in stem_tokens:
                if tok in card_text:
                    score += 30 + len(tok)
                elif any(tok in ct or ct in tok for ct in card_tokens):
                    score += 15
                else:
                    score -= 10
            if "usbc" in stem and "usbc" not in card_text:
                score -= 40
            if "india" in stem and "india" not in card_text:
                score -= 20
        if score > best_score:
            best_score = score
            best = path

    if best is not None:
        return "qualcomm", best
    if audio_route.is_file():
        return "unisoc", audio_route
    return None, None


def _resolve_qualcomm_path(paths_map, name, visited=None):
    if visited is None:
        visited = set()
    if name in visited or name not in paths_map:
        return []
    visited.add(name)
    out = []
    for child in paths_map[name]:
        if child.tag == "path":
            ref = child.attrib.get("name", "")
            if ref:
                out.extend(_resolve_qualcomm_path(paths_map, ref, visited))
        elif child.tag == "ctl":
            ctl_name = child.attrib.get("name", "").strip()
            ctl_val = child.attrib.get("value", "").strip()
            if ctl_name and ctl_val != "":
                out.append((ctl_name, ctl_val))
    return out


def extract_qualcomm_speaker_controls(xml_path):
    try:
        tree = ET.parse(xml_path)
    except (ET.ParseError, OSError):
        return []
    root = tree.getroot()
    defaults = {}
    paths_map = {}
    for child in root:
        if child.tag == "ctl":
            name = child.attrib.get("name", "").strip()
            val = child.attrib.get("value", "").strip()
            if name and val != "":
                defaults[name] = val
        elif child.tag == "path":
            pname = child.attrib.get("name", "").strip()
            if pname:
                paths_map[pname] = child

    playback_ctls = []
    for candidate in ("deep-buffer-playback", "low-latency-playback", "audio-playback"):
        if candidate in paths_map:
            playback_ctls = _resolve_qualcomm_path(paths_map, candidate)
            if playback_ctls:
                break

    speaker_ctls = []
    for candidate in ("speaker", "speaker-mono", "speaker-safe"):
        if candidate in paths_map:
            speaker_ctls = _resolve_qualcomm_path(paths_map, candidate)
            if speaker_ctls:
                break

    # Prepend DAI format/rate/channel defaults for any backend DAI referenced by playback.
    backend_prefixes = []
    for name, _ in playback_ctls:
        match = re.match(r"^([A-Z0-9_]+)\s+Audio Mixer\b", name)
        if match and match.group(1) not in backend_prefixes:
            backend_prefixes.append(match.group(1))

    ordered = []
    for prefix in backend_prefixes:
        for suffix in ("Format", "SampleRate", "Channels"):
            key = f"{prefix} {suffix}"
            if key in defaults:
                ordered.append((key, defaults[key]))

    ordered.extend(playback_ctls)
    ordered.extend(speaker_ctls)

    # Deduplicate keeping last value while preserving order.
    dedup = {}
    for name, val in ordered:
        dedup[name] = val
    return list(dedup.items())


def _device_list_has_speaker(attr_val):
    tokens = [tok.strip().lower() for tok in attr_val.split(",") if tok.strip()]
    return "0x2" in tokens


def extract_unisoc_speaker_controls(xml_path):
    try:
        tree = ET.parse(xml_path)
    except (ET.ParseError, OSError):
        return []
    root = tree.getroot()
    controls = []

    for section_name in ("be_switch", "vbc_iis_mux"):
        section = root.find(f".//{section_name}")
        if section is None:
            continue
        for child in section:
            dev0 = child.attrib.get("device00", "")
            dev1 = child.attrib.get("device01", "")
            if dev0 and not dev1 and _device_list_has_speaker(dev0):
                on_node = child.find("on")
                if on_node is not None:
                    for ctl in on_node.findall("ctl"):
                        name = ctl.attrib.get("name", "").strip()
                        val = ctl.attrib.get("val", ctl.attrib.get("value", "")).strip()
                        if name and val != "":
                            controls.append((name, val))
                break

    speaker = root.find(".//speaker[@device='0x2']")
    if speaker is None:
        speaker = root.find(".//speaker")
    if speaker is not None:
        on_node = speaker.find("on")
        if on_node is not None:
            for ctl in on_node.findall("ctl"):
                name = ctl.attrib.get("name", "").strip()
                val = ctl.attrib.get("val", ctl.attrib.get("value", "")).strip()
                if name and val != "":
                    controls.append((name, val))

    dedup = {}
    for name, val in controls:
        dedup[name] = val
    return list(dedup.items())


def discover_amixer_controls(card=0):
    try:
        res = subprocess.run(
            ["amixer", "-c", str(card), "controls"],
            capture_output=True,
            text=True,
            timeout=10,
            check=False,
        )
    except (OSError, subprocess.SubprocessError):
        return set()
    names = set()
    for line in res.stdout.splitlines():
        match = re.search(r"name='([^']+)'", line)
        if match:
            names.add(match.group(1))
    return names


def apply_speaker_controls(card, controls, available_controls, dry_run=False):
    applied = []
    # Add FourSemi SmartPA activation if the hardware exposes it (e.g. Galaxy Tab A9+).
    final_controls = list(controls)
    existing_names = {n for n, _ in final_controls}
    if "FSM_Module_Switch" in available_controls and "FSM_Module_Switch" not in existing_names:
        final_controls.append(("FSM_Module_Switch", "On"))
    if "FSM_Stop" in available_controls and "FSM_Stop" not in existing_names:
        final_controls.append(("FSM_Stop", "0"))

    for name, value in final_controls:
        if available_controls and name not in available_controls:
            continue
        applied.append((name, value))
        if dry_run:
            continue
        subprocess.run(
            ["amixer", "-c", str(card), "-q", "cset", f"name={name}", str(value)],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=5,
            check=False,
        )
    return applied


def infer_speaker_channels(controls):
    """Return 4 when a Qualcomm TDM/DMA backend explicitly configures 4 speaker channels."""
    for name, value in controls:
        if name.endswith(" Channels") and str(value).strip().lower() in ("four", "4"):
            return 4
    return 2


def write_pipewire_sink_conf(conf_path, pcm_device, card_label="Device Speaker", channels=2):
    safe_label = card_label.replace('"', "").strip() or "Device Speaker"
    if channels == 4:
        pos_str = "[ FL FR RL RR ]"
        upmix_lines = (
            '            channelmix.upmix       = true\n'
            '            channelmix.upmix-method = "simple"\n'
        )
    else:
        channels = 2
        pos_str = "[ FL FR ]"
        upmix_lines = ""
    content = f"""# Generated automatically by LOA (loa-audio.py)
context.objects = [
    {{
        factory = adapter
        args = {{
            factory.name                    = api.alsa.pcm.sink
            node.name                       = "loa_speaker_sink"
            node.description                = "{safe_label}"
            media.class                     = "Audio/Sink"
            api.alsa.path                   = "{pcm_device}"
            api.alsa.disable-mmap           = true
            api.alsa.disable-batch          = true
            api.alsa.period-size            = 2048
            api.alsa.period-num             = 4
            api.alsa.headroom               = 2048
            audio.format                    = "S16LE"
            audio.rate                      = 48000
            audio.channels                  = {channels}
            audio.position                  = {pos_str}
{upmix_lines}            priority.driver                 = 2000
            priority.session                = 2000
            node.pause-on-idle              = false
            session.suspend-timeout-seconds = 0
        }}
    }}
]
"""
    target = Path(conf_path)
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text(content, encoding="utf-8")


def relax_snd_permissions():
    snd_dir = Path("/dev/snd")
    if not snd_dir.is_dir():
        return
    for entry in snd_dir.iterdir():
        try:
            os.chmod(entry, 0o666)
        except OSError:
            pass


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--xml-dir", default="/tmp/loa-audio-xml")
    parser.add_argument("--card", type=int, default=None)
    parser.add_argument(
        "--pipewire-conf",
        default="/etc/pipewire/pipewire.conf.d/99-loa-audio.conf",
    )
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()

    cards_path = Path("/proc/asound/cards")
    pcm_path = Path("/proc/asound/pcm")
    if not cards_path.is_file():
        print("[LOA-Audio] No /proc/asound/cards found; skipping audio routing.")
        return 0

    cards = parse_asound_cards(cards_path.read_text(encoding="utf-8", errors="ignore"))
    if not cards:
        print("[LOA-Audio] No ALSA sound cards detected.")
        return 0

    card_idx, card_id, card_name = cards[0]
    if args.card is not None:
        for c in cards:
            if c[0] == args.card:
                card_idx, card_id, card_name = c
                break

    pcms = parse_asound_pcm(pcm_path.read_text(encoding="utf-8", errors="ignore")) if pcm_path.is_file() else []
    pcm_device = select_playback_pcm(pcms, card=card_idx)

    if not args.dry_run:
        relax_snd_permissions()

    available = discover_amixer_controls(card_idx)
    kind, xml_path = select_mixer_xml(args.xml_dir, card_id=card_id, card_name=card_name)
    controls = []
    if kind == "qualcomm" and xml_path is not None:
        controls = extract_qualcomm_speaker_controls(xml_path)
    elif kind == "unisoc" and xml_path is not None:
        controls = extract_unisoc_speaker_controls(xml_path)

    applied = apply_speaker_controls(card_idx, controls, available, dry_run=args.dry_run)
    channels = infer_speaker_channels(controls)
    if not args.dry_run:
        write_pipewire_sink_conf(
            args.pipewire_conf,
            pcm_device,
            f"Device Speaker ({card_id})",
            channels=channels,
        )

    xml_label = xml_path.name if xml_path is not None else "none"
    print(
        f"[LOA-Audio] Card {card_idx} ({card_id}): pcm={pcm_device}, ch={channels}, "
        f"profile={kind or 'generic'} ({xml_label}), applied={len(applied)} mixer controls."
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
