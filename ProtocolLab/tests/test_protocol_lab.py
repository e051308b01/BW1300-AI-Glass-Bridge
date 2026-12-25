import http.server
import json
import socketserver
import sys
import tempfile
import threading
import unittest
from pathlib import Path

PROTOCOL_LAB_DIR = Path(__file__).resolve().parents[1]
if str(PROTOCOL_LAB_DIR) not in sys.path:
    sys.path.insert(0, str(PROTOCOL_LAB_DIR))

import bw1300_audio_check as audio_check
import bw1300_novatek_probe as novatek_probe


class NovatekProbeTests(unittest.TestCase):
    def test_forbidden_commands_blocked(self):
        for dangerous in (3003, 3004, 3010, 3011, 3018, 3029, 4003, 4004):
            self.assertIn(dangerous, novatek_probe.FORBIDDEN_COMMANDS)
            with self.assertRaises(ValueError):
                novatek_probe.http_query_cmd("127.0.0.1", dangerous)

    def test_safe_whitelist_excludes_forbidden(self):
        safe_ids = {cmd_id for cmd_id, _ in novatek_probe.SAFE_READONLY_COMMANDS}
        self.assertTrue(safe_ids.isdisjoint(novatek_probe.FORBIDDEN_COMMANDS))
        self.assertIn(3015, safe_ids)

    def test_secret_xml_tags_redacted(self):
        raw = "<WiFi><SSID>DH-wI-b294</SSID><PASSPHRASE>SuperSecret123</PASSPHRASE><PWD>abc</PWD></WiFi>"
        redacted = novatek_probe.sanitize_xml_text(raw)
        self.assertNotIn("SuperSecret123", redacted)
        self.assertNotIn(">abc<", redacted)
        self.assertIn("[REDACTED]", redacted)
        self.assertIn("DH-wI-b294", redacted)

    def test_dtd_rejected(self):
        dtd_xml = b'<!DOCTYPE foo [<!ENTITY xxe SYSTEM "file:///etc/passwd">]><LIST/>'
        parsed = novatek_probe.parse_novatek_xml(dtd_xml)
        self.assertEqual(parsed.get("parse_error"), "REJECTED_DTD_OR_ENTITY")

    def test_parse_novatek_list_and_settings(self):
        list_xml = (
            b"<LIST><ALLFILE>"
            b"<FILE><NAME>IMAG0001.JPG</NAME><FPATH>A:/DCIM/100HUNTI/IMAG0001.JPG</FPATH>"
            b"<SIZE>12345</SIZE><TIME>2026/11/01 12:00:00</TIME></FILE>"
            b"</ALLFILE></LIST>"
        )
        parsed = novatek_probe.parse_novatek_xml(list_xml)
        self.assertEqual(parsed["root"], "LIST")
        self.assertEqual(parsed["file_count"], 1)
        self.assertEqual(parsed["sample_files"][0]["NAME"], "IMAG0001.JPG")

        settings_xml = (
            b"<Function>"
            b"<Cmd>1002</Cmd><Status>0</Status>"
            b"<Cmd>2002</Cmd><Status>2</Status>"
            b"</Function>"
        )
        parsed_settings = novatek_probe.parse_novatek_xml(settings_xml)
        self.assertEqual(parsed_settings["root"], "FUNCTION")
        self.assertEqual(len(parsed_settings["entries"]), 2)

    def test_parse_function_single_value(self):
        xml = b"<Function><Cmd>3012</Cmd><Status>0</Status><String>BW1300_FW_1.0</String></Function>"
        parsed = novatek_probe.parse_novatek_xml(xml)
        self.assertEqual(parsed["cmd"], "3012")
        self.assertEqual(parsed["status"], "0")
        self.assertEqual(parsed["string"], "BW1300_FW_1.0")


class AudioCheckTests(unittest.TestCase):
    def test_mask_mac(self):
        self.assertEqual(audio_check.mask_mac("AA:BB:CC:DD:EE:FF"), "XX:XX:XX:XX:EE:FF")
        self.assertEqual(audio_check.mask_mac("aa-bb-cc-dd-11-22"), "XX:XX:XX:XX:11-22")

    def test_extract_bt_and_audio_verdict(self):
        bt_fixture = {
            "SPBluetoothDataType": [{
                "device_connected": [{
                    "BW1300-0278": {
                        "device_address": "11:22:33:44:55:66",
                        "device_minorType": "Headphones",
                        "device_services": "Handsfree, Audio Sink (A2DP), AVRCP",
                    }
                }]
            }]
        }
        audio_fixture = {
            "SPAudioDataType": [{
                "_items": [
                    {
                        "_name": "BW1300-0278",
                        "coreaudio_device_transport": "coreaudio_device_type_bluetooth",
                        "coreaudio_device_input": 1,
                        "coreaudio_device_output": 2,
                        "coreaudio_device_srate": 16000,
                    },
                    {
                        "_name": "MacBook Pro Speakers",
                        "coreaudio_device_output": 2,
                    },
                ]
            }]
        }

        bt_matches = audio_check.extract_bt_matches(bt_fixture, "BW1300")
        self.assertEqual(len(bt_matches), 1)
        self.assertTrue(bt_matches[0]["connected"])
        self.assertTrue(bt_matches[0]["supports_hfp_or_headset"])
        self.assertTrue(bt_matches[0]["supports_a2dp"])
        self.assertEqual(bt_matches[0]["address_masked"], "XX:XX:XX:XX:55:66")

        audio_matches = audio_check.extract_audio_matches(audio_fixture, "BW1300")
        self.assertEqual(len(audio_matches), 1)

        verdict = audio_check.build_verdict(bt_matches, audio_matches)
        self.assertTrue(verdict["standard_voice_ai_ready"])
        self.assertIn("PASS", verdict["summary"])

        with tempfile.TemporaryDirectory() as tmp:
            bt_path = Path(tmp) / "bt.json"
            au_path = Path(tmp) / "au.json"
            out_path = Path(tmp) / "out.json"
            bt_path.write_text(json.dumps(bt_fixture), encoding="utf-8")
            au_path.write_text(json.dumps(audio_fixture), encoding="utf-8")
            old_argv = sys.argv
            try:
                sys.argv = [
                    "bw1300_audio_check.py",
                    "--bt-json", str(bt_path),
                    "--audio-json", str(au_path),
                    "--out", str(out_path),
                ]
                rc = audio_check.main()
            finally:
                sys.argv = old_argv
            self.assertEqual(rc, 0)
            saved = json.loads(out_path.read_text(encoding="utf-8"))
            self.assertTrue(saved["verdict"]["standard_voice_ai_ready"])


class BLESnifferStaticCheckTests(unittest.TestCase):
    def test_swift_sniffer_safety_invariants(self):
        src = (PROTOCOL_LAB_DIR / "bw1300_ble_sniffer.swift").read_text(encoding="utf-8")
        self.assertIn('CBUUID(string: "AA12")', src)
        self.assertIn('CBUUID(string: "AA13")', src)
        self.assertIn("discoverServices(nil)", src)
        self.assertIn("setNotifyValue(true, for: ch)", src)
        self.assertEqual(src.count("{"), src.count("}"))


if __name__ == "__main__":
    unittest.main()
