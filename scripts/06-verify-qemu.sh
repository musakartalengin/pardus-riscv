#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# 06-verify-qemu.sh
# Boots the built Pardus 25 RISC-V UEFI disk image in headless QEMU, logs in via serial console,
# executes /usr/local/bin/pardus-riscv-verify inside the native riscv64 guest, and saves proof logs.
#
# Usage:
#   ./scripts/06-verify-qemu.sh [path/to/image.img]

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
IMG_PATH="${1:-${ROOT_DIR}/out/pardus25-riscv64-server-qemu-uefi.img}"
FW_DIR="${ROOT_DIR}/out/firmware"
PROOF_DIR="${ROOT_DIR}/out/proof"
TIMEOUT_SEC="${TIMEOUT_SEC:-420}"
USER_NAME="${DEFAULT_USER:-pardus}"
USER_PASS="${DEFAULT_PASS:-pardus}"

if [[ ! -f "${IMG_PATH}" ]]; then
  echo "ERROR: Image not found: ${IMG_PATH}" >&2
  exit 1
fi

command -v qemu-system-riscv64 >/dev/null 2>&1 || {
  echo "ERROR: qemu-system-riscv64 not installed." >&2
  exit 1
}
command -v python3 >/dev/null 2>&1 || {
  echo "ERROR: python3 not installed." >&2
  exit 1
}

CODE_FD="${FW_DIR}/RISCV_VIRT_CODE.fd"
VARS_SRC="${FW_DIR}/RISCV_VIRT_VARS.fd"
OPENSBI_BIN="${FW_DIR}/fw_jump.bin"

[[ -f "${CODE_FD}" ]] || CODE_FD="/usr/share/qemu-efi-riscv64/RISCV_VIRT_CODE.fd"
[[ -f "${VARS_SRC}" ]] || VARS_SRC="/usr/share/qemu-efi-riscv64/RISCV_VIRT_VARS.fd"
[[ -f "${OPENSBI_BIN}" ]] || OPENSBI_BIN="/usr/lib/riscv64-linux-gnu/opensbi/generic/fw_jump.bin"

mkdir -p "${PROOF_DIR}"
VARS_TMP="$(mktemp /tmp/pardus-riscv-vars.XXXXXX.fd)"
cp "${VARS_SRC}" "${VARS_TMP}"
truncate -s 32M "${VARS_TMP}"
trap 'rm -f "${VARS_TMP}"' EXIT

BOOT_LOG="${PROOF_DIR}/qemu-boot.log"
echo "[*] Starting automated QEMU UEFI verification for ${IMG_PATH} (timeout=${TIMEOUT_SEC}s)..."

python3 - "${IMG_PATH}" "${OPENSBI_BIN}" "${CODE_FD}" "${VARS_TMP}" "${BOOT_LOG}" "${TIMEOUT_SEC}" "${USER_NAME}" "${USER_PASS}" <<'PYEOF'
import os
import pty
import re
import select
import subprocess
import sys
import time

img, opensbi, code_fd, vars_fd, log_path, timeout_s, user, passwd = sys.argv[1:]
timeout_s = int(timeout_s)

cmd = [
    "qemu-system-riscv64",
    "-machine", "virt",
    "-cpu", "rv64",
    "-smp", "2",
    "-m", "2048",
    "-nographic",
    "-bios", opensbi,
    "-drive", f"if=pflash,format=raw,unit=0,file={code_fd},readonly=on",
    "-drive", f"if=pflash,format=raw,unit=1,file={vars_fd}",
    "-drive", f"file={img},format=raw,if=none,id=hd0,snapshot=on",
    "-device", "virtio-blk-device,drive=hd0",
    "-netdev", "user,id=net0",
    "-device", "virtio-net-device,netdev=net0",
]

master_fd, slave_fd = pty.openpty()
proc = subprocess.Popen(
    cmd,
    stdin=slave_fd,
    stdout=slave_fd,
    stderr=slave_fd,
    close_fds=True,
)
os.close(slave_fd)

buf = bytearray()
start = time.monotonic()

def wait_for(pattern: bytes, deadline: float) -> bool:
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
            if re.search(pattern, buf):
                return True
        if proc.poll() is not None:
            break
    return False

deadline = start + timeout_s
rc = 1
try:
    if not wait_for(rb"login:\s*$", deadline):
        print("\nERROR: Timed out waiting for serial login prompt.", file=sys.stderr)
    else:
        os.write(master_fd, (user + "\n").encode())
        if wait_for(rb"Password:\s*", deadline):
            os.write(master_fd, (passwd + "\n").encode())
            if wait_for(rb"[\$#]\s*$", deadline):
                marker = b"__PARDUS_VERIFY_DONE__"
                verify_cmd = (
                    f"echo '{passwd}' | sudo -S /usr/local/bin/pardus-riscv-verify; "
                    f"echo {marker.decode()}=$?\n"
                )
                os.write(master_fd, verify_cmd.encode())
                if wait_for(rb"__PARDUS_VERIFY_DONE__=(\d+)", deadline):
                    m = re.search(rb"__PARDUS_VERIFY_DONE__=(\d+)", buf)
                    rc = int(m.group(1))
                    os.write(master_fd, f"echo '{passwd}' | sudo -S poweroff\n".encode())
                    time.sleep(3)
finally:
    with open(log_path, "wb") as f:
        f.write(buf)
    proc.terminate()
    try:
        proc.wait(timeout=10)
    except subprocess.TimeoutExpired:
        proc.kill()
    os.close(master_fd)

print(f"\n[*] Boot & verify transcript saved to {log_path} (verify rc={rc})")
sys.exit(rc)
PYEOF

echo "[+] Automated QEMU UEFI boot and native RISC-V Pardus 25 verification PASSED!"
