#!/usr/bin/env python3
"""Safe on-demand BW1300 JPG cache reuse, E17F5B.

Protocol: receives NAME and declared SIZE, reads current live Novatek
media metadata (GET only), indexes newly verified fetches, and reuses
ONLY a prior indexed local JPEG after size/SHA/JPEG verification.
If cache is unindexed, it is not trusted; call the existing safe helper.
No remote deletes, firmware operations, Wi-Fi switches or BLE writes.
"""
from pathlib import Path
import datetime
import hashlib
import http.client
import json
import os
import re
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET

GATEWAY = '192.168.1.254'
CACHE_DIR = Path.home() / 'Library/Application Support/BW1300/AnalysisCache'
INDEX_PATH = CACHE_DIR / 'cache_index_e17f5b.json'
ORIGINAL_HELPER = Path(__file__).with_name('bw1300_analysis_cache_safe.py')
DEVICE_KEY = 'DH-wI-b294'


def hold(label):
    print('RESULT=' + label, flush=True)
    raise SystemExit(1)


def sha256(file):
    h = hashlib.sha256()
    with open(file, 'rb') as f:
        while True:
            block = f.read(1024 * 1024)
            if not block:
                break
            h.update(block)
    return h.hexdigest()


def check_local(file, name, expected, digest=None):
    try:
        if file.is_symlink() or not file.is_file():
            return False
        if file.parent.resolve() != CACHE_DIR.resolve():
            return False
        if not (file.name.upper() == name.upper()
                or file.name.upper().endswith('_' + name.upper())):
            return False
        if file.stat().st_size != expected or expected < 4:
            return False
        with open(file, 'rb') as f:
            beginning = f.read(2)
            f.seek(-2, os.SEEK_END)
            ending = f.read(2)
        if beginning != b'\xff\xd8' or ending != b'\xff\xd9':
            return False
        if digest is not None and sha256(file) != digest:
            return False
        return True
    except (OSError, ValueError):
        return False


def command(*args):
    try:
        result = subprocess.run(args, capture_output=True, text=True, timeout=4)
        return result.stdout if result.returncode == 0 else ''
    except (OSError, subprocess.TimeoutExpired):
        return ''


def network_ok():
    ip = command('/usr/sbin/ipconfig', 'getifaddr', 'en0').strip()
    if not ip.startswith('192.168.1.'):
        return False
    dhcp = command('/usr/sbin/ipconfig', 'getpacket', 'en0')
    match = re.search(r'router \(ip_mult\):\s*\{([^}]+)\}', dhcp)
    return bool(match and match.group(1).strip() == GATEWAY)


def _xml_tag(tag):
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


def key_for(metadata):
    packed = json.dumps(metadata, sort_keys=True,
                        ensure_ascii=True, separators=(',', ':'))
    return hashlib.sha256(packed.encode('utf-8')).hexdigest()


def load_index():
    if INDEX_PATH.is_symlink():
        hold('HOLD_CACHE_INDEX_SYMLINK')
    if not INDEX_PATH.exists():
        return {'version': 1, 'entries': {}}
    if INDEX_PATH.stat().st_size > 1024 * 1024:
        hold('HOLD_CACHE_INDEX_TOO_LARGE')
    try:
        data = json.loads(INDEX_PATH.read_text(encoding='utf-8'))
    except (OSError, UnicodeError, ValueError):
        hold('HOLD_CACHE_INDEX_INVALID')
    if (not isinstance(data, dict) or data.get('version') != 1
            or not isinstance(data.get('entries'), dict)):
        hold('HOLD_CACHE_INDEX_SCHEMA')
    return data


def save_index(data):
    CACHE_DIR.mkdir(parents=True, exist_ok=True)
    if INDEX_PATH.is_symlink():
        hold('HOLD_CACHE_INDEX_SYMLINK')
    encoded = json.dumps(data, ensure_ascii=False,
                         indent=2, sort_keys=True).encode('utf-8')
    if len(encoded) > 1024 * 1024:
        hold('HOLD_CACHE_INDEX_TOO_LARGE')
    fd, temp = tempfile.mkstemp(prefix='.bw1300_index_',
                                suffix='.part', dir=CACHE_DIR)
    try:
        with os.fdopen(fd, 'wb') as f:
            f.write(encoded)
            f.flush()
            os.fsync(f.fileno())
        os.replace(temp, INDEX_PATH)
    finally:
        if os.path.exists(temp):
            os.unlink(temp)


def emit_ok(file, size, digest, reuse):
    print('RESULT=PASS_SINGLE_JPG_DOWNLOAD')
    print('SAVED_FILE=' + str(file))
    print('DOWNLOADED_BYTES=' + str(size))
    print('SHA256=' + digest)
    print('CACHE_REUSE=' + reuse)
    print('REMOTE_JPEG_GET=' + ('NO' if reuse == 'HIT' else 'YES'))


def self_test():
    with tempfile.TemporaryDirectory(prefix='bw1300_cache_test_') as temp:
        global CACHE_DIR
        CACHE_DIR = Path(temp)
        img = CACHE_DIR / 'TEST.JPG'
        img.write_bytes(b'\xff\xd8' + b'local test' + b'\xff\xd9')
        d = sha256(img)
        assert check_local(img, 'TEST.JPG', img.stat().st_size, d)
        assert not check_local(img, 'OTHER.JPG', img.stat().st_size, d)
        assert not check_local(img, 'TEST.JPG', img.stat().st_size, '0' * 64)
        metadata = {'device': DEVICE_KEY, 'name': 'TEST.JPG',
                    'size': img.stat().st_size, 'time': 'local_test',
                    'path': 'A:/TEST.JPG'}
        assert key_for(metadata) == key_for(dict(metadata))
    # E17F5G: offline XML regression, never connects to device.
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
    print('CACHE_WRAPPER_SELF_TEST=PASS')


def main():
    if sys.argv[1:] == ['--self-test']:
        self_test()
        return
    if len(sys.argv) != 3:
        hold('HOLD_CACHE_ARGUMENTS')
    name = sys.argv[1]
    if not re.fullmatch(r'[A-Za-z0-9_.-]+\.jpe?g', name, re.I):
        hold('HOLD_CACHE_FILENAME')
    try:
        expected = int(sys.argv[2])
    except ValueError:
        hold('HOLD_CACHE_SIZE')
    if expected <= 0 or expected > 100 * 1024 * 1024:
        hold('HOLD_CACHE_SIZE')
    if not network_ok():
        hold('HOLD_CACHE_NETWORK_GATE')
    meta = live_metadata(name, expected)
    key = key_for(meta)
    index = load_index()
    existing = index['entries'].get(key)
    if existing is not None:
        if not isinstance(existing, dict) or existing.get('source') != meta:
            hold('HOLD_CACHE_INDEX_ENTRY')
        filename = existing.get('filename')
        digest = existing.get('sha256')
        if (isinstance(filename, str) and os.path.basename(filename) == filename
                and isinstance(digest, str)
                and re.fullmatch('[0-9a-f]{64}', digest)):
            file = CACHE_DIR / filename
            if check_local(file, name, expected, digest):
                existing['hits'] = int(existing.get('hits', 0)) + 1
                existing['last_action'] = 'HIT'
                existing['last_checked'] = datetime.datetime.now().isoformat(timespec='seconds')
                save_index(index)
                emit_ok(file, expected, digest, 'HIT')
                return
    # Legacy files without a manifest are intentionally NOT trusted for cross-run reuse.
    if not ORIGINAL_HELPER.is_file():
        hold('HOLD_ORIGINAL_CACHE_HELPER_MISSING')
    try:
        fetched = subprocess.run([sys.executable, str(ORIGINAL_HELPER),
                                  name, str(expected)],
                                 capture_output=True, text=True, timeout=90)
    except subprocess.TimeoutExpired:
        hold('HOLD_CACHE_MISS_FETCH_TIMEOUT')
    if fetched.returncode != 0:
        print('ORIGINAL_HELPER_ERROR=' + fetched.stdout[-800:].replace('\n', ' | '))
        hold('HOLD_CACHE_MISS_FETCH')
    lines = fetched.stdout.splitlines()
    if 'RESULT=PASS_SINGLE_JPG_DOWNLOAD' not in lines:
        hold('HOLD_CACHE_MISS_NO_PASS')
    saved_lines = [line[len('SAVED_FILE='):] for line in lines
                   if line.startswith('SAVED_FILE=')]
    if len(saved_lines) != 1:
        hold('HOLD_CACHE_MISS_PATH')
    file = Path(saved_lines[0])
    if not check_local(file, name, expected):
        hold('HOLD_CACHE_MISS_INVALID_JPEG')
    digest = sha256(file)
    index['entries'][key] = {'source': meta, 'filename': file.name,
                             'sha256': digest, 'hits': 0,
                             'last_action': 'MISS_FETCHED',
                             'last_checked': datetime.datetime.now().isoformat(timespec='seconds')}
    save_index(index)
    emit_ok(file, expected, digest, 'MISS_FETCHED')


if __name__ == '__main__':
    try:
        main()
    except SystemExit:
        raise
    except Exception as exc:
        print('ERROR_TYPE=' + type(exc).__name__)
        print('RESULT=HOLD_CACHE_WRAPPER_EXCEPTION')
        raise SystemExit(1)
