#!/usr/bin/env python3
"""BW1300 Protocol Lab — macOS Bluetooth Audio (HFP/A2DP) & CoreAudio Checker.

Checks whether BW1300 exposes standard macOS microphone (HFP/SCO) and speaker
(A2DP) devices so voice-to-Gemini + TTS playback can work over standard OS audio
simultaneously with BLE AA12 control.

Redacts Bluetooth MAC addresses and serial numbers before printing/saving.
"""
from __future__ import annotations

import argparse
import datetime
import json
import re
import subprocess
import sys
from pathlib import Path
from typing import Any

_MAC_RE = re.compile(r"([0-9A-Fa-f]{2}[:-]){4}([0-9A-Fa-f]{2}[:-][0-9A-Fa-f]{2})")


def mask_mac(value: str) -> str:
    """Keep only the last 2 octets of a Bluetooth MAC address."""
    return _MAC_RE.sub(r"XX:XX:XX:XX:\2", value)


def _load_profiler(data_type: str, override_file: str | None) -> dict[str, Any]:
    if override_file:
        return json.loads(Path(override_file).read_text(encoding="utf-8"))
    if sys.platform != "darwin":
        raise RuntimeError("system_profiler is only available on macOS (or pass --bt-json / --audio-json).")
    p = subprocess.run(
        ["/usr/sbin/system_profiler", data_type, "-json"],
        capture_output=True,
        text=True,
        timeout=15,
    )
    if p.returncode != 0:
        raise RuntimeError(f"system_profiler {data_type} failed: {p.stderr.strip()}")
    return json.loads(p.stdout)


def extract_bt_matches(bt_json: dict[str, Any], target: str) -> list[dict[str, Any]]:
    """Extract matching Bluetooth devices from SPBluetoothDataType JSON."""
    target_lower = target.lower()
    matches: list[dict[str, Any]] = []
    for root in bt_json.get("SPBluetoothDataType", []):
        for section in ("device_connected", "device_not_connected"):
            items = root.get(section, [])
            if not isinstance(items, list):
                continue
            for entry in items:
                if not isinstance(entry, dict):
                    continue
                for dev_name, props in entry.items():
                    if target_lower not in dev_name.lower():
                        continue
                    if not isinstance(props, dict):
                        continue
                    services_raw = props.get("device_services", "")
                    addr = props.get("device_address", "")
                    matches.append({
                        "name": dev_name,
                        "connected": section == "device_connected",
                        "address_masked": mask_mac(str(addr)) if addr else "",
                        "minor_type": props.get("device_minorType", ""),
                        "services": services_raw,
                        "supports_hfp_or_headset": any(
                            k in str(services_raw).lower()
                            for k in ("handsfree", "headset", "hfp", "hsp")
                        ),
                        "supports_a2dp": any(
                            k in str(services_raw).lower()
                            for k in ("a2dp", "audio sink", "audiosink", "avrcp")
                        ),
                    })
    return matches


def extract_audio_matches(audio_json: dict[str, Any], target: str) -> list[dict[str, Any]]:
    """Extract matching CoreAudio devices from SPAudioDataType JSON."""
    target_lower = target.lower()
    matches: list[dict[str, Any]] = []
    for root in audio_json.get("SPAudioDataType", []):
        for dev in root.get("_items", []):
            if not isinstance(dev, dict):
                continue
            name = str(dev.get("_name", ""))
            if target_lower not in name.lower():
                continue
            matches.append({
                "name": name,
                "transport": dev.get("coreaudio_device_transport", ""),
                "input_channels": dev.get("coreaudio_device_input", 0),
                "output_channels": dev.get("coreaudio_device_output", 0),
                "sample_rate": dev.get("coreaudio_device_srate", 0),
                "default_input": dev.get("coreaudio_default_audio_input_device", ""),
                "default_output": dev.get("coreaudio_default_audio_output_device", ""),
            })
    return matches


def build_verdict(bt_matches: list[dict[str, Any]], audio_matches: list[dict[str, Any]]) -> dict[str, Any]:
    has_mic = any(int(a.get("input_channels") or 0) > 0 for a in audio_matches)
    has_speaker = any(int(a.get("output_channels") or 0) > 0 for a in audio_matches)
    bt_connected = any(b.get("connected") for b in bt_matches)
    return {
        "bt_device_found": bool(bt_matches),
        "bt_connected": bt_connected,
        "coreaudio_mic_ready": has_mic,
        "coreaudio_speaker_ready": has_speaker,
        "standard_voice_ai_ready": has_mic and has_speaker,
        "summary": (
            "PASS: Glasses expose both CoreAudio mic and speaker; voice-to-Gemini + TTS can use standard OS audio."
            if (has_mic and has_speaker)
            else "INCOMPLETE: Pair & connect BW1300 Bluetooth audio first, or verify HFP/A2DP profile support."
        ),
    }


def main() -> int:
    parser = argparse.ArgumentParser(description="Check BW1300 Bluetooth audio & CoreAudio availability on macOS")
    parser.add_argument("--target", default="BW1300", help="Device name substring (default: BW1300)")
    parser.add_argument("--bt-json", help="Optional SPBluetoothDataType JSON file (for offline testing)")
    parser.add_argument("--audio-json", help="Optional SPAudioDataType JSON file (for offline testing)")
    parser.add_argument("--out", help="Output JSON report path")
    args = parser.parse_args()

    print(f"=== BW1300 Bluetooth Audio & CoreAudio Check (target={args.target}) ===")
    try:
        bt_json = _load_profiler("SPBluetoothDataType", args.bt_json)
        audio_json = _load_profiler("SPAudioDataType", args.audio_json)
    except Exception as exc:
        print(f"[ERROR] {exc}")
        return 2

    bt_matches = extract_bt_matches(bt_json, args.target)
    audio_matches = extract_audio_matches(audio_json, args.target)
    verdict = build_verdict(bt_matches, audio_matches)

    print(f"\nBluetooth matches: {len(bt_matches)}")
    for b in bt_matches:
        print(
            f"  - {b['name']} | connected={b['connected']} | HFP={b['supports_hfp_or_headset']} "
            f"| A2DP={b['supports_a2dp']} | addr={b['address_masked']}"
        )

    print(f"\nCoreAudio matches: {len(audio_matches)}")
    for a in audio_matches:
        print(
            f"  - {a['name']} | in={a['input_channels']}ch | out={a['output_channels']}ch "
            f"| rate={a['sample_rate']}Hz | transport={a['transport']}"
        )

    print(f"\nVerdict: {verdict['summary']}")

    report = {
        "timestamp_utc": datetime.datetime.now(datetime.timezone.utc).isoformat(),
        "target": args.target,
        "bluetooth": bt_matches,
        "coreaudio": audio_matches,
        "verdict": verdict,
    }
    ts = datetime.datetime.now().strftime("%Y%m%d_%H%M%S")
    out_path = Path(args.out) if args.out else Path("ProtocolLab/logs") / f"audio_{ts}.json"
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(json.dumps(report, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    print(f"[DONE] Report saved to: {out_path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
