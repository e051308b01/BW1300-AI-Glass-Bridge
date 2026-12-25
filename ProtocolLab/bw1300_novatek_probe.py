#!/usr/bin/env python3
"""BW1300 Protocol Lab — Safe Read-Only Novatek HTTP/RTSP Prober.

Probes well-known Novatek NT966xx/NT985xx read-only query commands on
192.168.1.254 plus passive live-stream port checks (RTSP 554, MJPEG 8192,
push-event socket 3333).

Safety guarantees:
- Strictly whitelisted read-only CGI commands by default.
- Hard-blocks destructive commands (format, delete, factory reset, Wi-Fi
  credential changes, firmware update).
- Automatically redacts any password/passphrase/key XML fields before output.
- Remote shutter test (cmd=1001) ONLY runs if --test-shutter is explicitly passed.
"""
from __future__ import annotations

import argparse
import datetime
import http.client
import json
import re
import socket
import subprocess
import sys
import time
import xml.etree.ElementTree as ET
from pathlib import Path
from typing import Any

DEFAULT_HOST = "192.168.1.254"
MAX_BODY_BYTES = 128 * 1024

# Hard-blocked destructive or credential-mutating Novatek CGI command IDs.
FORBIDDEN_COMMANDS = frozenset({
    3003,  # set Wi-Fi SSID
    3004,  # set Wi-Fi passphrase
    3007,  # auto power off / write setting
    3009,  # write setting
    3010,  # format storage
    3011,  # factory reset
    3018,  # firmware upgrade
    3029,  # read/dump Wi-Fi SSID + passphrase (excluded to avoid secret exposure)
    4003,  # delete single file
    4004,  # delete all files
})

# Safe read-only status/capability query commands commonly implemented by Novatek.
SAFE_READONLY_COMMANDS: list[tuple[int, str]] = [
    (3012, "firmware_version"),
    (3014, "current_status_and_settings"),
    (3015, "media_file_list"),
    (3016, "current_mode_status"),
    (3017, "storage_free_space"),
    (3019, "battery_level"),
    (3020, "heartbeat_status"),
    (3022, "device_model_info"),
    (3024, "storage_card_status"),
    (3027, "device_capabilities"),
    (1003, "remaining_photo_count"),
    (2016, "remaining_video_seconds"),
    (3002, "menu_capabilities"),
]

_SECRET_TAG_RE = re.compile(
    r"(?P<open><(?P<tag>[A-Za-z0-9_:-]*(?:PASS|PWD|PSK|SECRET|TOKEN|WIFI_KEY)[A-Za-z0-9_:-]*)"
    r"[^>]*>).*?(?P<close></(?P=tag)>)",
    re.IGNORECASE | re.DOTALL,
)


def sanitize_xml_text(raw: str) -> str:
    """Redact any password/passphrase-like XML tag contents."""
    return _SECRET_TAG_RE.sub(r"\g<open>[REDACTED]\g<close>", raw)


def _xml_tag(tag: str) -> str:
    return tag.rsplit("}", 1)[-1].upper()


def parse_novatek_xml(raw_bytes: bytes) -> dict[str, Any]:
    """Safely parse Novatek XML response, rejecting DTD/entities."""
    upper = raw_bytes[:512].upper()
    if b"<!DOCTYPE" in upper or b"<!ENTITY" in upper:
        return {"parse_error": "REJECTED_DTD_OR_ENTITY"}

    text = sanitize_xml_text(raw_bytes.decode("utf-8", errors="replace"))
    try:
        root = ET.fromstring(text)
    except ET.ParseError as exc:
        return {
            "parse_error": f"XML_PARSE_ERROR: {exc}",
            "raw_preview": text[:400],
        }

    root_tag = _xml_tag(root.tag)
    result: dict[str, Any] = {"root": root_tag}

    if root_tag == "LIST":
        files = [n for n in root.iter() if _xml_tag(n.tag) == "FILE"]
        result["file_count"] = len(files)
        sample = []
        for node in files[:5]:
            entry = {_xml_tag(c.tag): (c.text or "").strip() for c in node}
            sample.append(entry)
        result["sample_files"] = sample
        return result

    cmd_val = root.findtext("Cmd") or root.findtext("CMD")
    status_val = root.findtext("Status") or root.findtext("STATUS")
    value_val = root.findtext("Value") or root.findtext("VALUE")
    string_val = root.findtext("String") or root.findtext("STRING")
    if cmd_val is not None:
        result["cmd"] = cmd_val.strip()
    if status_val is not None:
        result["status"] = status_val.strip()
    if value_val is not None:
        result["value"] = value_val.strip()
    if string_val is not None:
        result["string"] = string_val.strip()

    # For settings dumps (like cmd=3014), collect compact Cmd->Status pairs.
    pairs: list[dict[str, str]] = []
    children = list(root)
    idx = 0
    while idx + 1 < len(children):
        t1 = _xml_tag(children[idx].tag)
        t2 = _xml_tag(children[idx + 1].tag)
        if t1 == "CMD" and t2 in ("STATUS", "VALUE", "STRING"):
            pairs.append({
                "cmd": (children[idx].text or "").strip(),
                t2.lower(): (children[idx + 1].text or "").strip(),
            })
            idx += 2
            continue
        idx += 1
    if len(pairs) > 1:
        result["entries"] = pairs
    elif len(text) <= 1200:
        result["xml"] = text.strip()
    else:
        result["xml_preview"] = text[:1200].strip() + "...[truncated]"
    return result


def check_local_route(host: str) -> tuple[bool, str]:
    """Verify host is on direct local glasses Wi-Fi subnet when on macOS."""
    if sys.platform != "darwin":
        return True, "non-macOS route check skipped"
    try:
        p = subprocess.run(
            ["/sbin/route", "-n", "get", host],
            capture_output=True,
            text=True,
            timeout=5,
        )
        out = p.stdout.strip()
        if p.returncode != 0:
            return False, f"route query failed: {p.stderr.strip()}"
        if "gateway:" in out:
            return False, f"host {host} is routed via a gateway instead of direct glasses AP"
        return True, out
    except OSError as exc:
        return False, str(exc)


def http_query_cmd(host: str, cmd_id: int, timeout: float = 5.0) -> dict[str, Any]:
    if cmd_id in FORBIDDEN_COMMANDS:
        raise ValueError(f"Command {cmd_id} is explicitly forbidden for safety.")

    path = f"/?custom=1&cmd={cmd_id}"
    conn = http.client.HTTPConnection(host, 80, timeout=timeout)
    t0 = time.monotonic()
    try:
        conn.request("GET", path, headers={"Connection": "close"})
        resp = conn.getresponse()
        body = resp.read(MAX_BODY_BYTES + 1)
        elapsed_ms = int((time.monotonic() - t0) * 1000)
        truncated = len(body) > MAX_BODY_BYTES
        if truncated:
            body = body[:MAX_BODY_BYTES]
        parsed = parse_novatek_xml(body)
        return {
            "cmd_id": cmd_id,
            "http_status": resp.status,
            "elapsed_ms": elapsed_ms,
            "bytes": len(body),
            "truncated": truncated,
            "parsed": parsed,
        }
    except Exception as exc:
        return {
            "cmd_id": cmd_id,
            "error": f"{type(exc).__name__}: {exc}",
        }
    finally:
        conn.close()


def probe_rtsp(host: str, timeout: float = 3.0) -> dict[str, Any]:
    """Send read-only RTSP OPTIONS to detect Novatek live preview stream."""
    url = f"rtsp://{host}/xxx.mov"
    req = f"OPTIONS {url} RTSP/1.0\r\nCSeq: 1\r\nUser-Agent: BW1300Probe\r\n\r\n"
    try:
        with socket.create_connection((host, 554), timeout=timeout) as sock:
            sock.settimeout(timeout)
            sock.sendall(req.encode("ascii"))
            data = sock.recv(2048).decode("utf-8", errors="replace")
            return {"reachable": True, "url": url, "response_preview": data[:500].strip()}
    except Exception as exc:
        return {"reachable": False, "url": url, "error": f"{type(exc).__name__}: {exc}"}


def probe_mjpeg(host: str, timeout: float = 3.0) -> dict[str, Any]:
    """Send read-only HEAD/GET header peek on port 8192 for Novatek MJPEG."""
    try:
        with socket.create_connection((host, 8192), timeout=timeout) as sock:
            sock.settimeout(timeout)
            sock.sendall(b"HEAD / HTTP/1.0\r\nHost: 192.168.1.254\r\n\r\n")
            data = sock.recv(512).decode("utf-8", errors="replace")
            return {"reachable": True, "port": 8192, "response_preview": data[:300].strip()}
    except Exception as exc:
        return {"reachable": False, "port": 8192, "error": f"{type(exc).__name__}: {exc}"}


def probe_push_socket(host: str, wait_seconds: float = 2.0) -> dict[str, Any]:
    """Passively connect to Novatek port 3333 XML push socket (0 bytes sent)."""
    try:
        with socket.create_connection((host, 3333), timeout=3.0) as sock:
            sock.settimeout(wait_seconds)
            try:
                data = sock.recv(2048)
                preview = sanitize_xml_text(data.decode("utf-8", errors="replace"))[:500]
                return {"reachable": True, "port": 3333, "initial_bytes": len(data), "preview": preview}
            except socket.timeout:
                return {"reachable": True, "port": 3333, "initial_bytes": 0, "note": "connected; no immediate push"}
    except Exception as exc:
        return {"reachable": False, "port": 3333, "error": f"{type(exc).__name__}: {exc}"}


def run_shutter_test(host: str) -> dict[str, Any]:
    """Explicit opt-in remote photo capture check via cmd=1001."""
    before = http_query_cmd(host, 3015)
    before_count = before.get("parsed", {}).get("file_count")
    shutter = http_query_cmd(host, 1001)
    time.sleep(2.5)
    after = http_query_cmd(host, 3015)
    after_count = after.get("parsed", {}).get("file_count")
    return {
        "before_file_count": before_count,
        "shutter_response": shutter,
        "after_file_count": after_count,
        "new_file_detected": (
            isinstance(before_count, int)
            and isinstance(after_count, int)
            and after_count > before_count
        ),
    }


def main() -> int:
    parser = argparse.ArgumentParser(description="Safe read-only Novatek HTTP/RTSP prober for BW1300")
    parser.add_argument("--host", default=DEFAULT_HOST, help=f"Glasses Wi-Fi gateway IP (default: {DEFAULT_HOST})")
    parser.add_argument("--skip-route-check", action="store_true", help="Skip macOS direct-route verification")
    parser.add_argument(
        "--test-shutter",
        action="store_true",
        help="OPT-IN: send a single cmd=1001 remote shutter request and compare file count before/after",
    )
    parser.add_argument("--out", help="Output JSON report path")
    args = parser.parse_args()

    print(f"=== BW1300 Novatek Safe Prober ({args.host}) ===")
    if not args.skip_route_check:
        ok, info = check_local_route(args.host)
        if not ok:
            print(f"[HOLD] Network safety check failed: {info}")
            print("       Connect to the glasses Wi-Fi AP first, or pass --skip-route-check if testing locally.")
            return 2

    report: dict[str, Any] = {
        "timestamp_utc": datetime.datetime.now(datetime.timezone.utc).isoformat(),
        "host": args.host,
        "mode": "read_only_plus_shutter" if args.test_shutter else "read_only",
        "cgi_probes": {},
        "stream_probes": {},
    }

    print("\n[1/3] Probing whitelisted read-only Novatek CGI commands...")
    for cmd_id, label in SAFE_READONLY_COMMANDS:
        res = http_query_cmd(args.host, cmd_id)
        report["cgi_probes"][f"{cmd_id}_{label}"] = res
        if "error" in res:
            print(f"  cmd={cmd_id:<4} ({label:<27}) -> ERROR: {res['error']}")
        else:
            parsed = res.get("parsed", {})
            status = parsed.get("status", parsed.get("file_count", parsed.get("root", "?")))
            val = parsed.get("value") or parsed.get("string") or ""
            extra = f" val={val}" if val else ""
            print(f"  cmd={cmd_id:<4} ({label:<27}) -> HTTP {res['http_status']} ({res['elapsed_ms']}ms) status={status}{extra}")

    print("\n[2/3] Probing live-stream & event-push ports (read-only)...")
    rtsp = probe_rtsp(args.host)
    mjpeg = probe_mjpeg(args.host)
    push = probe_push_socket(args.host)
    report["stream_probes"] = {"rtsp_554": rtsp, "mjpeg_8192": mjpeg, "push_3333": push}
    print(f"  RTSP  :554  -> reachable={rtsp['reachable']}")
    print(f"  MJPEG :8192 -> reachable={mjpeg['reachable']}")
    print(f"  PUSH  :3333 -> reachable={push['reachable']}")

    if args.test_shutter:
        print("\n[3/3] Running opt-in single remote shutter test (cmd=1001)...")
        shutter_res = run_shutter_test(args.host)
        report["shutter_test"] = shutter_res
        print(
            f"  before={shutter_res['before_file_count']} -> after={shutter_res['after_file_count']} "
            f"new_file_detected={shutter_res['new_file_detected']}"
        )
    else:
        print("\n[3/3] Shutter test skipped (pass --test-shutter to test remote capture cmd=1001).")

    ts = datetime.datetime.now().strftime("%Y%m%d_%H%M%S")
    out_path = Path(args.out) if args.out else Path("ProtocolLab/logs") / f"novatek_{ts}.json"
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(json.dumps(report, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    print(f"\n[DONE] Sanitized report saved to: {out_path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
