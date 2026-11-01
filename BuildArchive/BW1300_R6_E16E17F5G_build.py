#!/usr/bin/env python3
"""BW1300 E17F5G: isolated, source-guarded metadata parser fix.

Clones the signed E17F5F app, patches only one bundled cache wrapper,
backs up the original helper and source, signs/verifies the cloned app.
No network operations, no cache reads/writes during build.
"""
from pathlib import Path
from datetime import datetime
import ast
import hashlib
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path.home() / 'Projects/AI-Glass-Bridge-R6'
BASE = ROOT / 'wifi-auto-home-r6e16e17f5f'
TARGET = ROOT / 'wifi-cache-metadata-r6e16e17f5g'
APP_NAME = 'BW1300 WiFi Diagnostic.app'
SOURCE = BASE / 'main.swift'
BASE_APP = BASE / APP_NAME
FROZEN = ROOT / 'wifi-layout-r6e16e15c/main.swift'
FROZEN_SHA = '449dcfd6e1efbf8a3d94e59a14e00c7b0984476130b60eef24cadcc4da23bd7b'
HELPER_REL = Path('Contents/Resources/bw1300_analysis_cache_reuse.py')
ORIGINAL_HELPER_SHA = 'dfd7674f03e730ba61ecd7857a923a07fc7abe1c91bab3584dea836f77707a35'

OLD = '''def live_metadata(name, expected):
    conn = http.client.HTTPConnection(GATEWAY, 80, timeout=8)
    try:
        conn.request('GET', '/?custom=1&cmd=3015')
        response = conn.getresponse()
        if response.status != 200:
            hold('HOLD_CACHE_LIST_HTTP_STATUS')
        if response.getheader('Content-Length'):
            length = response.getheader('Content-Length')
            if not length.isdecimal() or int(length) > 128 * 1024:
                hold('HOLD_CACHE_LIST_LENGTH')
        payload = response.read(128 * 1024 + 1)
    finally:
        conn.close()
    if len(payload) > 128 * 1024:
        hold('HOLD_CACHE_LIST_TOO_LARGE')
    try:
        root = ET.fromstring(payload)
    except ET.ParseError:
        hold('HOLD_CACHE_LIST_XML')
    if root.tag != 'LIST':
        hold('HOLD_CACHE_LIST_FORMAT')
    matches = []
    for item in root.findall('.//ALLFILE'):
        item_name = (item.findtext('NAME') or '').strip()
        if item_name.upper() != name.upper():
            continue
        size = (item.findtext('SIZE') or '').strip()
        if not size.isdecimal() or int(size) != expected:
            continue
        file_time = (item.findtext('TIME') or '').strip()
        remote_path = (item.findtext('FPATH') or '').strip()
        if not file_time or not remote_path or '..' in remote_path:
            continue
        matches.append({'device': DEVICE_KEY, 'name': item_name.upper(),
                        'size': expected, 'time': file_time,
                        'path': remote_path})
    if len(matches) != 1:
        hold('HOLD_CACHE_REMOTE_METADATA_AMBIGUOUS')
    return matches[0]
'''

NEW = '''def _xml_tag(tag):
    return str(tag).split('}')[-1].upper()


def _xml_field(node, key):
    # The device may expose metadata as child nodes, nested child nodes,
    # or attributes. Only read fields belonging to the same ALLFILE node.
    for child in node.iter():
        if _xml_tag(child.tag) == key:
            text = (child.text or '').strip()
            if text:
                return text
    for child in node.iter():
        for attr, value in child.attrib.items():
            if _xml_tag(attr) == key:
                return str(value).strip()
    return ''


def _match_remote_metadata(root, name, expected):
    if _xml_tag(root.tag) != 'LIST':
        hold('HOLD_CACHE_LIST_FORMAT')
    nodes = [node for node in root.iter() if _xml_tag(node.tag) == 'ALLFILE']
    name_matches = 0
    size_matches = 0
    valid_matches = []
    for item in nodes:
        item_name = _xml_field(item, 'NAME')
        if item_name.upper() != name.upper():
            continue
        name_matches += 1
        raw_size = _xml_field(item, 'SIZE')
        if not raw_size.isdecimal() or int(raw_size) != expected:
            continue
        size_matches += 1
        file_time = _xml_field(item, 'TIME')
        remote_path = _xml_field(item, 'FPATH')
        if not file_time or not remote_path or '..' in remote_path:
            continue
        valid_matches.append({
            'device': DEVICE_KEY, 'name': item_name.upper(),
            'size': expected, 'time': file_time,
            'path': remote_path
        })
    counts = (len(nodes), name_matches, size_matches, len(valid_matches))
    return valid_matches, counts


def live_metadata(name, expected):
    conn = http.client.HTTPConnection(GATEWAY, 80, timeout=8)
    try:
        conn.request('GET', '/?custom=1&cmd=3015')
        response = conn.getresponse()
        if response.status != 200:
            hold('HOLD_CACHE_LIST_HTTP_STATUS')
        length = response.getheader('Content-Length')
        if length is not None:
            if not length.isdecimal() or int(length) > 128 * 1024:
                hold('HOLD_CACHE_LIST_LENGTH')
        payload = response.read(128 * 1024 + 1)
    finally:
        conn.close()
    if len(payload) > 128 * 1024:
        hold('HOLD_CACHE_LIST_TOO_LARGE')
    try:
        root = ET.fromstring(payload)
    except ET.ParseError:
        hold('HOLD_CACHE_LIST_XML')
    matches, counts = _match_remote_metadata(root, name, expected)
    print('CACHE_XML_FILE_NODES=' + str(counts[0]), flush=True)
    print('CACHE_NAME_MATCHES=' + str(counts[1]), flush=True)
    print('CACHE_SIZE_MATCHES=' + str(counts[2]), flush=True)
    print('CACHE_VALID_MATCHES=' + str(counts[3]), flush=True)
    if len(matches) != 1:
        if counts[1] == 0:
            hold('HOLD_CACHE_REMOTE_NAME_MISMATCH')
        if counts[2] == 0:
            hold('HOLD_CACHE_REMOTE_SIZE_MISMATCH')
        if counts[3] == 0:
            hold('HOLD_CACHE_REMOTE_MISSING_TIME_OR_PATH')
        hold('HOLD_CACHE_REMOTE_DUPLICATE_MATCH')
    return matches[0]
'''

EXTRA_SELF_TEST = '''    # E17F5G: offline XML regression, never connects to device.
    fixture1 = ET.fromstring(
        '<LIST><ALLFILE><NAME>IMAG0008.JPG</NAME>'
        '<SIZE>1085151</SIZE><TIME>2026/11/01 19:08:06</TIME>'
        '<FPATH>A:/DCIM/100HUNTI</FPATH></ALLFILE></LIST>'
    )
    found, counts = _match_remote_metadata(fixture1, 'IMAG0008.JPG', 1085151)
    assert len(found) == 1 and counts == (1, 1, 1, 1)
    fixture2 = ET.fromstring(
        '<LIST xmlns="urn:camera"><ALLFILE>'
        '<META NAME="IMAG0008.JPG" SIZE="1085151" '
        'TIME="2026/11/01 19:08:06" '
        'FPATH="A:/DCIM/100HUNTI"/>'
        '</ALLFILE></LIST>'
    )
    found2, counts2 = _match_remote_metadata(fixture2, 'IMAG0008.JPG', 1085151)
    assert len(found2) == 1 and counts2 == (1, 1, 1, 1)
    invalid = ET.fromstring(
        '<LIST><ALLFILE><NAME>IMAG0008.JPG</NAME><SIZE>1085151</SIZE>'
        '<TIME>now</TIME><FPATH>../secret</FPATH></ALLFILE></LIST>'
    )
    found3, counts3 = _match_remote_metadata(invalid, 'IMAG0008.JPG', 1085151)
    assert len(found3) == 0 and counts3 == (1, 1, 1, 0)
    doubled = ET.fromstring(
        '<LIST>' + ET.tostring(fixture1[0], encoding='unicode') * 2 + '</LIST>'
    )
    found4, counts4 = _match_remote_metadata(doubled, 'IMAG0008.JPG', 1085151)
    assert len(found4) == 2 and counts4 == (2, 2, 2, 2)
    print('E17F5G_XML_REGRESSION=PASS')
'''


def digest(path):
    h = hashlib.sha256()
    with path.open('rb') as stream:
        for piece in iter(lambda: stream.read(1024 * 1024), b''):
            h.update(piece)
    return h.hexdigest()


def run(args, timeout=120):
    return subprocess.run(args, capture_output=True, text=True, timeout=timeout)


def require(value, label):
    if not value:
        raise RuntimeError('HOLD_' + label)


def main():
    print('===== BW1300 R6-E16E17F5G CACHE METADATA =====', flush=True)
    print('MODE=ISOLATED_ONE_HELPER_PATCH', flush=True)
    print('BASE_APP_FOUND=', BASE_APP.is_dir(), flush=True)
    print('SOURCE_FOUND=', SOURCE.is_file(), flush=True)
    print('FROZEN_FOUND=', FROZEN.is_file(), flush=True)
    require(SOURCE.is_file() and BASE_APP.is_dir() and FROZEN.is_file(), 'SOURCE_MISSING')
    require(not TARGET.exists(), 'TARGET_ALREADY_EXISTS')
    require(digest(FROZEN) == FROZEN_SHA, 'FROZEN_BASELINE')
    require((BASE_APP / HELPER_REL).is_file(), 'CACHE_HELPER_MISSING')
    require(digest(BASE_APP / HELPER_REL) == ORIGINAL_HELPER_SHA, 'CACHE_HELPER_BASELINE')
    source_bytes = SOURCE.read_bytes()
    src = source_bytes.decode('utf-8')
    require('HOME_SSID_AUTO_SAVED' in src, 'AUTO_HOME_FEATURE_MISSING')
    require('bw1300_analysis_cache_reuse' in src, 'CACHE_REUSE_MISSING')
    require('func returnHome()' in src, 'RETURN_HOME_MISSING')
    signature = run(['codesign', '--verify', '--deep', '--strict', str(BASE_APP)], 60)
    print('BASE_SIGNATURE_EXIT=', signature.returncode, flush=True)
    require(signature.returncode == 0, 'BASE_SIGNATURE')
    original = (BASE_APP / HELPER_REL).read_text(encoding='utf-8')
    print('METADATA_ANCHOR_MATCHES=', original.count(OLD), flush=True)
    require(original.count(OLD) == 1, 'METADATA_ANCHOR')
    print('SELFTEST_ANCHOR_MATCHES=', original.count("    print('CACHE_WRAPPER_SELF_TEST=PASS')"), flush=True)
    require(original.count("    print('CACHE_WRAPPER_SELF_TEST=PASS')") == 1, 'SELFTEST_ANCHOR')
    edited = original.replace(OLD, NEW, 1).replace(
        "    print('CACHE_WRAPPER_SELF_TEST=PASS')",
        EXTRA_SELF_TEST + "    print('CACHE_WRAPPER_SELF_TEST=PASS')",
        1
    )
    require(edited.replace(NEW, OLD, 1).replace(EXTRA_SELF_TEST, '', 1) == original,
            'STRICT_PATCH_SCOPE')
    ast.parse(edited)
    print('PYTHON_SYNTAX=PASS', flush=True)

    ids_out = run(['security', 'find-identity', '-v', '-p', 'codesigning'], 30)
    ids = []
    if ids_out.returncode == 0:
        for line in ids_out.stdout.splitlines():
            if 'Apple Development:' in line:
                hit = re.search(r'\b[0-9a-fA-F]{40}\b', line)
                if hit:
                    ids.append(hit.group())
    print('SIGNING_IDENTITIES=', len(ids), flush=True)
    require(bool(ids), 'SIGNING_IDENTITY')

    with tempfile.TemporaryDirectory(prefix='bw1300_e17f5g_') as temp:
        stage = Path(temp)
        changed_script = stage / 'bw1300_analysis_cache_reuse.py'
        changed_script.write_text(edited, encoding='utf-8')
        require(changed_script.read_text(encoding='utf-8') == edited, 'HELPER_READBACK')
        selftest = run([sys.executable, str(changed_script), '--self-test'], 30)
        print('CACHE_SELFTEST_EXIT=', selftest.returncode, flush=True)
        print(selftest.stdout[-2000:].strip(), flush=True)
        if selftest.returncode:
            print('SELFTEST_STDERR=', selftest.stderr[-1800:], flush=True)
        require(selftest.returncode == 0, 'CACHE_SELFTEST')
        staged_app = stage / APP_NAME
        shutil.copytree(BASE_APP, staged_app)
        shutil.copy2(changed_script, staged_app / HELPER_REL)
        require(digest(staged_app / HELPER_REL) == digest(changed_script), 'HELPER_STAGE_READBACK')
        # Maintain the known-good source, automatic home SSID and compiled binary.
        for rel in [Path('Contents/MacOS/BW1300WiFiDiagnostic'),
                    Path('Contents/MacOS/BW1300AIProbeGuided'),
                    Path('Contents/MacOS/BW1300OCRAccurateProbe'),
                    Path('Contents/MacOS/BW1300QAHelper'),
                    Path('Contents/Resources/bw1300_analysis_cache_safe.py'),
                    Path('Contents/Resources/bw1300_download_safe.py'),
                    Path('Contents/Resources/bw1300_video_safe.py')]:
            require((BASE_APP / rel).is_file(), 'BASE_BUNDLE_FILE_' + rel.name)
            require(digest(BASE_APP / rel) == digest(staged_app / rel),
                    'UNRELATED_FILE_CHANGED_' + rel.name)
        import plistlib
        info_file = staged_app / 'Contents/Info.plist'
        info = plistlib.loads(info_file.read_bytes())
        info['CFBundleIdentifier'] = 'local.bw1300.aiqa.cache.reuse.autohome.r6e16e17f5g'
        info['CFBundleDisplayName'] = 'BW1300 Cache Metadata Test'
        info_file.write_bytes(plistlib.dumps(info))
        signed = run(['codesign', '--force', '--sign', ids[0], str(staged_app)], 60)
        print('APP_SIGN_EXIT=', signed.returncode, flush=True)
        require(signed.returncode == 0, 'APP_SIGN')
        verified = run(['codesign', '--verify', '--deep', '--strict', str(staged_app)], 60)
        print('SIGN_VERIFY_EXIT=', verified.returncode, flush=True)
        require(verified.returncode == 0, 'SIGN_VERIFY')
        require(SOURCE.read_bytes() == source_bytes, 'ORIGINAL_SOURCE_CHANGED')
        require(digest(BASE_APP / HELPER_REL) == ORIGINAL_HELPER_SHA, 'BASE_HELPER_CHANGED')
        require(digest(FROZEN) == FROZEN_SHA, 'FROZEN_CHANGED')

        TARGET.mkdir(parents=True, exist_ok=False)
        backups = TARGET / 'backups'
        backups.mkdir()
        stamp = datetime.now().strftime('%Y%m%d_%H%M%S')
        shutil.copy2(SOURCE, backups / ('main.swift.before-E17F5G-' + stamp))
        shutil.copy2(BASE_APP / HELPER_REL,
                     backups / ('bw1300_analysis_cache_reuse.py.before-E17F5G-' + stamp))
        shutil.copy2(SOURCE, TARGET / 'main.swift')
        shutil.copytree(staged_app, TARGET / APP_NAME)

    print('\n===== FINAL =====', flush=True)
    print('RESULT=PASS_E17F5G_CACHE_METADATA_BUILD', flush=True)
    print('APP_PATH=', TARGET / APP_NAME, flush=True)
    print('CACHE_XML_PARSER=ROBUST_NODE_AND_ATTRIBUTE', flush=True)
    print('CACHE_INDEX=UNCHANGED_EXISTING', flush=True)
    print('CACHE_METADATA_DUPLICATES=BLOCKED', flush=True)
    print('CACHE_VALIDATION=SIZE_JPEG_SHA256_PRESERVED', flush=True)
    print('WIFI_AUTO_HOME=UNCHANGED', flush=True)
    print('SOURCE_BINARY=BYTE_IDENTICAL', flush=True)
    print('BASE_APP_UNCHANGED=YES', flush=True)
    print('FROZEN_SOURCE_UNCHANGED=YES', flush=True)
    print('HTTP_DURING_BUILD=NO', flush=True)
    print('BLE_DURING_BUILD=NO', flush=True)
    print('WIFI_CHANGED_DURING_BUILD=NO', flush=True)
    print('PHOTO_DOWNLOADED_DURING_BUILD=NO', flush=True)
    print('REMOTE_DELETE=NO', flush=True)
    print('E17F5G_BUILD_COMPLETE=YES', flush=True)


if __name__ == '__main__':
    try:
        main()
    except subprocess.TimeoutExpired:
        print('RESULT=HOLD_BUILD_TIMEOUT', flush=True)
        sys.exit(1)
    except Exception as exc:
        print('RESULT=' + str(exc), flush=True)
        sys.exit(1)
