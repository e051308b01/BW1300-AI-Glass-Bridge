import sys, subprocess, re, http.client
import xml.etree.ElementTree as ET
import hashlib, tempfile, os, datetime, struct
from pathlib import Path
from urllib.parse import quote
HOST = "192.168.1.254"
MAX_XML = 65536
MAX_VIDEO = 512 * 1024 * 1024

def hold(code):
    print("RESULT=" + code, flush=True)
    raise SystemExit(2)

def command(*args):
    p = subprocess.run(args, capture_output=True, text=True, timeout=6)
    return p.stdout.strip()

def field(pattern, text):
    m = re.search(pattern, text, re.M)
    return m.group(1).strip() if m else "NONE"

def network_ok():
    ip = command("/usr/sbin/ipconfig", "getifaddr", "en0")
    dhcp = command("/usr/sbin/ipconfig", "getpacket", "en0")
    route = command("/sbin/route", "-n", "get", HOST)
    return (
        ip.startswith("192.168.1.") and ip != HOST
        and field(r"^yiaddr\s*=\s*(\S+)", dhcp) == ip
        and field(r"router \(ip_mult\):\s*\{([^}]+)\}", dhcp) == HOST
        and field(r"^\s*interface:\s*(\S+)", route) == "en0"
        and field(r"^\s*gateway:\s*(\S+)", route) == "NONE"
        and "GATEWAY" not in field(r"^\s*flags:\s*(.+)", route)
    )

def get(path):
    conn = http.client.HTTPConnection(HOST, timeout=15)
    try:
        conn.request("GET", path, headers={"Connection": "close"})
        return conn
    except Exception:
        conn.close()
        raise

def tag(e):
    return e.tag.rsplit("}", 1)[-1].upper()

def verify_mp4(p, length):
    names, offset = [], 0
    with p.open("rb") as f:
        while offset < length:
            f.seek(offset)
            header = f.read(8)
            if len(header) != 8:
                hold("HOLD_MP4_BOX_HEADER")
            size, raw_kind = struct.unpack(">I4s", header)
            header_len = 8
            if size == 1:
                buf = f.read(8)
                if len(buf) != 8: hold("HOLD_MP4_BOX_EXTENDED_HEADER")
                size = struct.unpack(">Q", buf)[0]
                header_len = 16
            elif size == 0:
                size = length - offset
            if size < header_len or size > length - offset:
                hold("HOLD_MP4_BOX_BOUNDS")
            names.append(raw_kind.decode("ascii", errors="replace"))
            if len(names) > 10000:
                hold("HOLD_MP4_BOX_COUNT")
            offset += size
    if offset != length or not {"ftyp", "mdat"}.issubset(set(names)):
        hold("HOLD_MP4_SIGNATURE")
    if not ({"moov", "moof"} & set(names)):
        hold("HOLD_MP4_METADATA")
    return names

def main():
    if len(sys.argv) != 3: hold("HOLD_ARGUMENTS")
    name = sys.argv[1]
    if not re.fullmatch(r"[A-Za-z0-9_.-]+\.mp4", name, re.I):
        hold("HOLD_NAME")
    try:
        expected = int(sys.argv[2])
    except ValueError:
        hold("HOLD_SIZE_ARGUMENT")
    if not (0 < expected <= MAX_VIDEO):
        hold("HOLD_VIDEO_SIZE_LIMIT")
    if not network_ok(): hold("HOLD_NETWORK_GATE")

    con = get("/?custom=1&cmd=3015")
    try:
        res = con.getresponse()
        body = res.read(MAX_XML + 1)
        if res.status != 200 or len(body) > MAX_XML:
            hold("HOLD_XML_HTTP_OR_LENGTH")
    finally:
        con.close()
    if b"<!DOCTYPE" in body.upper() or b"<!ENTITY" in body.upper():
        hold("HOLD_XML_DTD")
    root = ET.fromstring(body)
    if tag(root) != "LIST": hold("HOLD_XML_ROOT")
    matches = []
    for n in root.iter():
        if tag(n) == "FILE":
            fields = {tag(c): (c.text or "").strip() for c in n}
            if fields.get("NAME", "").upper() == name.upper():
                matches.append(fields)
    if len(matches) != 1: hold("HOLD_VIDEO_NOT_UNIQUE")
    item = matches[0]
    try:
        declared = int(item.get("SIZE", ""))
    except ValueError:
        hold("HOLD_SIZE_METADATA")
    if declared != expected: hold("HOLD_SIZE_CHANGED")
    raw_path = item.get("FPATH", "").replace("\\", "/")
    match = re.fullmatch(r"A:/(DCIM/.+)", raw_path, re.I)
    if not match: hold("HOLD_PATH_FORMAT")
    parts = match.group(1).split("/")
    if not all(re.fullmatch(r"[A-Za-z0-9_.-]+", p) and p not in (".", "..") for p in parts):
        hold("HOLD_PATH_VALIDATION")
    if parts[-1].upper() != name.upper(): hold("HOLD_NAME_PATH")
    path = "/" + "/".join(quote(p, safe="") for p in parts)
    if not network_ok(): hold("HOLD_NETWORK_CHANGED")

    con = get(path)
    stage = None
    try:
        res = con.getresponse()
        if res.status != 200: hold("HOLD_HTTP_VIDEO")
        mime = res.getheader("Content-Type", "").split(";", 1)[0].strip().lower()
        if mime not in ("application/octet-stream", "video/mp4", "application/mp4", "video/quicktime"):
            hold("HOLD_MIME")
        length = res.getheader("Content-Length")
        if not length or not length.isdecimal() or int(length) != declared:
            hold("HOLD_CONTENT_LENGTH")
        output = Path.home() / "Downloads/BW1300_Test_Downloads"
        output.mkdir(parents=True, exist_ok=True)
        fd, stage = tempfile.mkstemp(prefix=".bw1300_video_", suffix=".part", dir=output)
        total = 0
        sha = hashlib.sha256()
        with os.fdopen(fd, "wb") as f:
            while True:
                part = res.read(65536)
                if not part: break
                total += len(part)
                if total > declared: hold("HOLD_EXCESS_BYTES")
                sha.update(part)
                f.write(part)
            f.flush()
            os.fsync(f.fileno())
        if total != declared: hold("HOLD_INCOMPLETE_VIDEO")
        verify_mp4(Path(stage), total)
        if not network_ok(): hold("HOLD_NETWORK_CHANGED_AFTER_GET")
        stamp = datetime.datetime.now().strftime("%Y%m%d_%H%M%S_%f")
        final = output / ("BW1300_" + stamp + "_" + name)
        os.link(stage, final)
        os.unlink(stage)
        stage = None
        print("RESULT=PASS_SINGLE_MP4_DOWNLOAD")
        print("SAVED_FILE=" + str(final))
        print("DOWNLOADED_BYTES=" + str(total))
        print("SHA256=" + sha.hexdigest())
    finally:
        con.close()
        if stage is not None and os.path.exists(stage):
            os.unlink(stage)

try:
    main()
except SystemExit:
    raise
except Exception as exc:
    print("RESULT=HOLD_VIDEO_EXCEPTION")
    print("ERROR_TYPE=" + type(exc).__name__)
    print("ERROR_DETAIL=" + str(exc)[:160])
    raise SystemExit(2)
