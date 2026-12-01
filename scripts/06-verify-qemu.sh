#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# 06-verify-qemu.sh
# Boots the built Pardus 25 RISC-V UEFI disk image in QEMU, logs in via serial console,
# executes /usr/local/bin/pardus-riscv-verify, optionally runs the 6-layer deep test suite
# (/usr/local/bin/pardus-riscv-deep-test), and for XFCE captures a real QEMU virtio-gpu
# framebuffer screenshot (PPM -> PNG) via the QEMU monitor socket.
#
# Usage:
#   ./scripts/06-verify-qemu.sh <image.img> [--profile server|xfce] [--deep]

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
IMG_PATH="${1:-${ROOT_DIR}/out/pardus25-riscv64-server-qemu-uefi.img}"
shift || true

PROFILE="server"
RUN_DEEP="0"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --profile) PROFILE="${2:-server}"; shift 2 ;;
    --deep)    RUN_DEEP="1"; shift ;;
    *)         shift ;;
  esac
done

FW_DIR="${ROOT_DIR}/out/firmware"
PROOF_DIR="${ROOT_DIR}/out/proof"
TIMEOUT_SEC="${TIMEOUT_SEC:-1500}"
USER_NAME="${DEFAULT_USER:-pardus}"
USER_PASS="${DEFAULT_PASS:-pardus}"

if [[ ! -f "${IMG_PATH}" ]]; then
  echo "ERROR: Image not found: ${IMG_PATH}" >&2
  exit 1
fi

for tool in qemu-system-riscv64 python3; do
  command -v "${tool}" >/dev/null 2>&1 || {
    echo "ERROR: ${tool} not installed." >&2
    exit 1
  }
done

CODE_FD="${FW_DIR}/RISCV_VIRT_CODE.fd"
VARS_SRC="${FW_DIR}/RISCV_VIRT_VARS.fd"
[[ -f "${CODE_FD}" ]] || CODE_FD="/usr/share/qemu-efi-riscv64/RISCV_VIRT_CODE.fd"
[[ -f "${VARS_SRC}" ]] || VARS_SRC="/usr/share/qemu-efi-riscv64/RISCV_VIRT_VARS.fd"

mkdir -p "${PROOF_DIR}"
VARS_TMP="$(mktemp /tmp/pardus-riscv-vars.XXXXXX.fd)"
MON_SOCK="$(mktemp -u /tmp/pardus-qemu-mon.XXXXXX.sock)"
PPM_TMP="/tmp/pardus25-riscv64-${PROFILE}-fb.ppm"
cp "${VARS_SRC}" "${VARS_TMP}"
truncate -s 32M "${VARS_TMP}"
trap 'rm -f "${VARS_TMP}" "${MON_SOCK}" "${PPM_TMP}"' EXIT

BOOT_LOG="${PROOF_DIR}/qemu-boot-${PROFILE}.log"
echo "[*] Starting automated QEMU UEFI verification [profile=${PROFILE}, deep=${RUN_DEEP}, timeout=${TIMEOUT_SEC}s]..."

python3 - "${IMG_PATH}" "${CODE_FD}" "${VARS_TMP}" "${MON_SOCK}" "${PPM_TMP}" "${PROOF_DIR}" "${BOOT_LOG}" "${TIMEOUT_SEC}" "${USER_NAME}" "${USER_PASS}" "${PROFILE}" "${RUN_DEEP}" <<'PYEOF'
import base64
import os
import pathlib
import pty
import re
import select
import socket
import struct
import subprocess
import sys
import time
import zlib

(
    img, code_fd, vars_fd, mon_sock, ppm_tmp, proof_dir,
    log_path, timeout_s, user, passwd, profile, run_deep
) = sys.argv[1:]
timeout_s = int(timeout_s)
run_deep = run_deep == "1"
proof_dir = pathlib.Path(proof_dir)


def ppm_to_png(ppm_path: pathlib.Path, png_path: pathlib.Path) -> None:
    raw = ppm_path.read_bytes()
    if not raw.startswith(b"P6"):
        raise ValueError("Unsupported PPM format (expected P6)")
    idx = 2
    tokens = []
    while len(tokens) < 3:
        while idx < len(raw) and raw[idx] in b" \t\r\n":
            idx += 1
        if raw[idx:idx + 1] == b"#":
            idx = raw.index(b"\n", idx) + 1
            continue
        end = idx
        while end < len(raw) and raw[end] not in b" \t\r\n":
            end += 1
        tokens.append(raw[idx:end].decode("ascii"))
        idx = end
    idx += 1  # single whitespace byte after maxval
    width, height, maxval = int(tokens[0]), int(tokens[1]), int(tokens[2])
    if maxval != 255:
        raise ValueError(f"Unsupported PPM maxval: {maxval}")
    pixels = raw[idx:]
    stride = width * 3
    scanlines = b"".join(b"\x00" + pixels[y * stride:(y + 1) * stride] for y in range(height))

    def chunk(tag: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)

    ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(scanlines, 6)) + chunk(b"IEND", b"")
    png_path.write_bytes(png)


def capture_screendump(sock_path: str, ppm_file: str, png_out: pathlib.Path) -> bool:
    try:
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
            s.settimeout(10)
            s.connect(sock_path)
            time.sleep(0.3)
            try:
                s.recv(4096)
            except OSError:
                pass
            s.sendall(f"screendump {ppm_file}\n".encode())
            time.sleep(2.0)
        p = pathlib.Path(ppm_file)
        if p.exists() and p.stat().st_size > 100:
            ppm_to_png(p, png_out)
            print(f"[+] Captured QEMU virtio-gpu framebuffer screenshot -> {png_out} ({png_out.stat().st_size} bytes)")
            return True
    except Exception as exc:
        print(f"[!] Screendump warning: {exc}", file=sys.stderr)
    return False


mem_mb = "3072" if profile == "xfce" else "2048"
cmd = [
    "qemu-system-riscv64",
    "-machine", "virt,acpi=off",
    "-cpu", "rv64",
    "-smp", "4",
    "-m", mem_mb,
    "-drive", f"if=pflash,format=raw,unit=0,file={code_fd},readonly=on",
    "-drive", f"if=pflash,format=raw,unit=1,file={vars_fd}",
    "-drive", f"file={img},format=raw,if=none,id=hd0,snapshot=on",
    "-device", "virtio-blk-device,drive=hd0",
    "-netdev", "user,id=net0",
    "-device", "virtio-net-device,netdev=net0",
    "-monitor", f"unix:{mon_sock},server,nowait",
]

if profile == "xfce":
    cmd += [
        "-display", "none",
        "-serial", "stdio",
        "-device", "virtio-gpu-pci",
        "-device", "qemu-xhci",
        "-device", "usb-kbd",
        "-device", "usb-tablet",
    ]
else:
    cmd += ["-nographic"]

master_fd, slave_fd = pty.openpty()
proc = subprocess.Popen(cmd, stdin=slave_fd, stdout=slave_fd, stderr=slave_fd, close_fds=True)
os.close(slave_fd)

buf = bytearray()
start = time.monotonic()


def wait_for(pattern: bytes, deadline: float, start_pos: int = 0) -> re.Match | None:
    while time.monotonic() < deadline:
        r, _, _ = select.select([master_fd], [], [], 0.5)
        if r:
            try:
                chunk = os.read(master_fd, 4096)
            except OSError:
                break
            if not chunk:
                break
            buf.extend(chunk)
            sys.stdout.buffer.write(chunk)
            sys.stdout.buffer.flush()
            m = re.search(pattern, buf[start_pos:])
            if m:
                return m
        if proc.poll() is not None:
            break
    return None


def extract_b64_block(tag: str, dest: pathlib.Path) -> None:
    pat = rf"__B64_{tag}_START__\s+([A-Za-z0-9+/=\r\n]+?)\s+__B64_{tag}_END__".encode()
    m = re.search(pat, buf)
    if m:
        clean = re.sub(rb"\s+", b"", m.group(1))
        dest.write_bytes(base64.b64decode(clean))
        print(f"[+] Extracted guest report -> {dest} ({dest.stat().st_size} bytes)")


deadline = start + timeout_s
rc = 1
try:
    if not wait_for(rb"login:\s*", deadline):
        print("\nERROR: Timed out waiting for serial login prompt.", file=sys.stderr)
    else:
        pos = len(buf)
        os.write(master_fd, (user + "\n").encode())
        if wait_for(rb"(?i)(password|parola):\s*", deadline, pos):
            pos = len(buf)
            os.write(master_fd, (passwd + "\n").encode())
            if wait_for(rb"[\$#]\s*", deadline, pos):
                # 1. Core native RISC-V + Pardus 25 proof check
                pos = len(buf)
                os.write(
                    master_fd,
                    f"echo '{passwd}' | sudo -S /usr/local/bin/pardus-riscv-verify; echo __VERIFY_RC__=$?\n".encode(),
                )
                m = wait_for(rb"__VERIFY_RC__=(\d+)", deadline, pos)
                verify_rc = int(m.group(1)) if m else 1

                # 2. Optional 6-layer deep test suite (stress-ng, sysbench, checksec, native C RVWMO, XFCE apps)
                deep_rc = 0
                if run_deep and verify_rc == 0:
                    pos = len(buf)
                    os.write(
                        master_fd,
                        (
                            f"echo '{passwd}' | sudo -S /usr/local/bin/pardus-riscv-deep-test --mode {profile}; "
                            f"echo __DEEP_RC__=$?\n"
                        ).encode(),
                    )
                    m2 = wait_for(rb"__DEEP_RC__=(\d+)", deadline, pos)
                    deep_rc = int(m2.group(1)) if m2 else 1

                    # Transfer structured reports out of guest via base64 over serial
                    pos = len(buf)
                    os.write(
                        master_fd,
                        (
                            "echo __B64_TXT_START__; base64 /tmp/pardus-deep-test-report.txt; echo __B64_TXT_END__; "
                            "echo __B64_JSON_START__; base64 /tmp/pardus-deep-test-report.json; echo __B64_JSON_END__; "
                            "echo __XFER_DONE__\n"
                        ).encode(),
                    )
                    wait_for(rb"__XFER_DONE__", deadline, pos)
                    extract_b64_block("TXT", proof_dir / f"deep-test-report-{profile}.txt")
                    extract_b64_block("JSON", proof_dir / f"deep-test-report-{profile}.json")

                # 3. For XFCE profile, capture real virtio-gpu framebuffer screenshot of LightDM/XFCE
                if profile == "xfce":
                    time.sleep(5)
                    capture_screendump(mon_sock, ppm_tmp, proof_dir / "pardus25-riscv64-xfce-framebuffer.png")

                rc = 0 if (verify_rc == 0 and deep_rc == 0) else 1
                os.write(master_fd, f"echo '{passwd}' | sudo -S poweroff\n".encode())
                time.sleep(3)
finally:
    pathlib.Path(log_path).write_bytes(bytes(buf))
    # Also maintain default qemu-boot.log copy for compatibility
    pathlib.Path(proof_dir / "qemu-boot.log").write_bytes(bytes(buf))
    proc.terminate()
    try:
        proc.wait(timeout=10)
    except subprocess.TimeoutExpired:
        proc.kill()
    os.close(master_fd)

print(f"\n[*] Boot & verify transcript saved to {log_path} (final rc={rc})")
sys.exit(rc)
PYEOF

echo "[+] Automated QEMU UEFI verification [profile=${PROFILE}, deep=${RUN_DEEP}] PASSED!"
