#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
BUILD_DIR="${SCRIPT_DIR}/.build"
BLE_SRC="${SCRIPT_DIR}/bw1300_ble_sniffer.swift"
BLE_BIN="${BUILD_DIR}/bw1300_ble_sniffer"

usage() {
    cat <<'EOF'
Usage: ./ProtocolLab/run_probes.sh <command> [args...]

Commands:
  audio   [args...]   Check macOS Bluetooth (HFP/A2DP) & CoreAudio mic/speaker
  ble     [args...]   Compile (if needed) and run passive BLE GATT & AA14 sniffer
  novatek [args...]   Run safe read-only Novatek HTTP/RTSP prober on 192.168.1.254
  test                Run local unit tests for ProtocolLab Python tools

Examples:
  ./ProtocolLab/run_probes.sh audio
  ./ProtocolLab/run_probes.sh ble
  ./ProtocolLab/run_probes.sh ble --scan-only --all
  ./ProtocolLab/run_probes.sh novatek
  ./ProtocolLab/run_probes.sh novatek --test-shutter
EOF
}

cmd="${1:-}"
if [[ -z "${cmd}" || "${cmd}" == "-h" || "${cmd}" == "--help" ]]; then
    usage
    exit 0
fi
shift

cd "${REPO_ROOT}"

case "${cmd}" in
    audio)
        exec python3 "${SCRIPT_DIR}/bw1300_audio_check.py" "$@"
        ;;
    novatek)
        exec python3 "${SCRIPT_DIR}/bw1300_novatek_probe.py" "$@"
        ;;
    ble)
        if [[ "$(uname -s)" != "Darwin" ]]; then
            echo "[ERROR] BLE CoreBluetooth sniffer must be compiled and run on macOS." >&2
            exit 2
        fi
        mkdir -p "${BUILD_DIR}"
        if [[ ! -x "${BLE_BIN}" || "${BLE_SRC}" -nt "${BLE_BIN}" ]]; then
            echo "[BUILD] Compiling bw1300_ble_sniffer.swift with xcrun swiftc..."
            xcrun swiftc -swift-version 5 "${BLE_SRC}" \
                -framework Foundation -framework CoreBluetooth \
                -o "${BLE_BIN}"
        fi
        exec "${BLE_BIN}" "$@"
        ;;
    test)
        exec python3 -m unittest discover -s "${SCRIPT_DIR}/tests" -v
        ;;
    *)
        echo "[ERROR] Unknown command: ${cmd}" >&2
        usage
        exit 1
        ;;
esac
