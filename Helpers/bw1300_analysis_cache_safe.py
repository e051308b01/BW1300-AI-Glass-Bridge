
import sys, subprocess, re, http.client
import xml.etree.ElementTree as ET
import hashlib, tempfile, os, datetime
from pathlib import Path
from urllib.parse import quote

HOST = "192.168.1.254"
LIMIT = 25 * 1024 * 1024

def hold(code):
    print("RESULT=" + code, flush=True)
    raise SystemExit(2)

def cmd(*args):
    p = subprocess.run(
        args, capture_output=True, text=True, timeout=5
    )
    return p.stdout.strip()

def field(pattern, text):
    m = re.search(pattern, text, re.M)
    return m.group(1).strip() if m else "NONE"

def network_ok():
    ip = cmd("/usr/sbin/ipconfig", "getifaddr", "en0")
    dhcp = cmd("/usr/sbin/ipconfig", "getpacket", "en0")
    route = cmd("/sbin/route", "-n", "get", HOST)

    return (
        ip.startswith("192.168.1.")
        and ip != HOST
        and field(r"^yiaddr\s*=\s*(\S+)", dhcp) == ip
        and field(
            r"router \(ip_mult\):\s*\{([^}]+)\}", dhcp
        ) == HOST
        and field(
            r"^\s*interface:\s*(\S+)", route
        ) == "en0"
        and field(
            r"^\s*gateway:\s*(\S+)", route
        ) == "NONE"
        and "GATEWAY" not in field(
            r"^\s*flags:\s*(.+)", route
        )
    )

def tag(element):
    return element.tag.rsplit("}", 1)[-1].upper()

def get(path):
    con = http.client.HTTPConnection(HOST, timeout=8)
    try:
        con.request(
            "GET", path,
            headers={"Connection": "close"}
        )
        return con
    except Exception:
        con.close()
        raise

def main():
    if len(sys.argv) != 3:
        hold("HOLD_ARGUMENTS")

    name = sys.argv[1]

    if not re.fullmatch(
        r"[A-Za-z0-9_.-]+\.jpe?g", name, re.I
    ):
        hold("HOLD_FILENAME")

    try:
        expected = int(sys.argv[2])
    except ValueError:
        hold("HOLD_EXPECTED_SIZE")

    if not 0 < expected <= LIMIT:
        hold("HOLD_EXPECTED_SIZE")

    if not network_ok():
        hold("HOLD_NETWORK_GATE")

    con = get("/?custom=1&cmd=3015")
    try:
        res = con.getresponse()
        body = res.read(65537)
        if res.status != 200 or len(body) > 65536:
            hold("HOLD_MEDIA_LIST")
    finally:
        con.close()

    if b"<!DOCTYPE" in body.upper():
        hold("HOLD_XML_DTD")

    root = ET.fromstring(body)

    if tag(root) != "LIST":
        hold("HOLD_XML_ROOT")

    matches = []

    for node in root.iter():
        if tag(node) != "FILE":
            continue

        fields = {
            tag(child): (child.text or "").strip()
            for child in node
        }

        if fields.get("NAME", "").upper() == name.upper():
            matches.append(fields)

    if len(matches) != 1:
        hold("HOLD_FILE_NOT_UNIQUE")

    item = matches[0]

    try:
        size = int(item.get("SIZE", "0"))
    except ValueError:
        hold("HOLD_FILE_SIZE")

    if size != expected:
        hold("HOLD_METADATA_CHANGED")

    raw = item.get("FPATH", "").replace("\\", "/")
    match = re.fullmatch(r"([A-Za-z]):/(.+)", raw)

    if not match or match.group(1).upper() != "A":
        hold("HOLD_FILE_PATH")

    parts = match.group(2).split("/")

    if not all(
        re.fullmatch(r"[A-Za-z0-9_.-]+", p)
        and p not in (".", "..")
        for p in parts
    ):
        hold("HOLD_PATH_VALIDATION")

    if parts[-1].upper() != name.upper():
        hold("HOLD_NAME_MISMATCH")

    path = "/" + "/".join(
        quote(p, safe="") for p in parts
    )

    if not network_ok():
        hold("HOLD_NETWORK_CHANGED")

    con = get(path)
    stage = None

    try:
        res = con.getresponse()

        if res.status != 200:
            hold("HOLD_IMAGE_HTTP")

        mime = res.getheader(
            "Content-Type", ""
        ).split(";")[0].strip().lower()

        if mime != "image/jpeg":
            hold("HOLD_IMAGE_MIME")

        length = res.getheader("Content-Length")

        if length is None or int(length) != size:
            hold("HOLD_CONTENT_LENGTH")

        folder = (
            Path.home()
            / "Library/Application Support/BW1300/AnalysisCache"
        )
        folder.mkdir(parents=True, exist_ok=True)

        fd, stage = tempfile.mkstemp(
            prefix=".bw1300_",
            suffix=".part",
            dir=folder
        )

        total = 0
        sha = hashlib.sha256()
        head = b""
        tail = b""

        with os.fdopen(fd, "wb") as output:
            while True:
                chunk = res.read(65536)
                if not chunk:
                    break

                total += len(chunk)
                if total > size:
                    hold("HOLD_EXCESS_DATA")

                if len(head) < 2:
                    head += chunk[:2]

                tail = (tail + chunk)[-2:]
                sha.update(chunk)
                output.write(chunk)

            output.flush()
            os.fsync(output.fileno())

        if total != size:
            hold("HOLD_INCOMPLETE_DOWNLOAD")

        if head[:2] != b"\xff\xd8" or tail != b"\xff\xd9":
            hold("HOLD_JPEG_STRUCTURE")

        if not network_ok():
            hold("HOLD_NETWORK_CHANGED_AFTER_GET")

        stamp = datetime.datetime.now().strftime(
            "%Y%m%d_%H%M%S_%f"
        )
        final = folder / (
            "BW1300_" + stamp + "_" + name
        )

        os.link(stage, final)
        os.unlink(stage)
        stage = None

        print("RESULT=PASS_SINGLE_JPG_DOWNLOAD")
        print("SAVED_FILE=" + str(final))
        print("DOWNLOADED_BYTES=" + str(total))
        print("SHA256=" + sha.hexdigest())

    finally:
        con.close()
        if stage and os.path.exists(stage):
            os.unlink(stage)

try:
    main()
except SystemExit:
    raise
except Exception as exc:
    print("RESULT=HOLD_DOWNLOAD_EXCEPTION")
    print("ERROR_TYPE=" + type(exc).__name__)
    print("ERROR_DETAIL=" + str(exc)[:160])
    raise SystemExit(2)
