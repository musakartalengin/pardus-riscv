#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# run-qemu.sh - Boots Pardus 25 RISC-V UEFI image on Linux/WSL2 with QEMU.
# Usage: ./scripts/run-qemu.sh [image.img] [--graphic]

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
IMG_PATH="${1:-${ROOT_DIR}/out/pardus25-riscv64-server-qemu-uefi.img}"
MODE="${2:-}"
FW_DIR="${ROOT_DIR}/out/firmware"

CODE_FD="${FW_DIR}/RISCV_VIRT_CODE.fd"
VARS_SRC="${FW_DIR}/RISCV_VIRT_VARS.fd"
OPENSBI="${FW_DIR}/fw_jump.bin"
[[ -f "${CODE_FD}" ]] || CODE_FD="/usr/share/qemu-efi-riscv64/RISCV_VIRT_CODE.fd"
[[ -f "${VARS_SRC}" ]] || VARS_SRC="/usr/share/qemu-efi-riscv64/RISCV_VIRT_VARS.fd"
[[ -f "${OPENSBI}" ]] || OPENSBI="/usr/lib/riscv64-linux-gnu/opensbi/generic/fw_jump.bin"

VARS_WORK="/tmp/pardus25-riscv-vars.fd"
if [[ ! -f "${VARS_WORK}" ]]; then
  cp "${VARS_SRC}" "${VARS_WORK}"
  truncate -s 32M "${VARS_WORK}"
fi

EXTRA_ARGS=(-nographic)
if [[ "${MODE}" == "--graphic" ]]; then
  EXTRA_ARGS=(-device virtio-gpu-pci -device qemu-xhci -device usb-kbd -device usb-tablet -serial stdio)
fi

exec qemu-system-riscv64 \
  -machine virt \
  -cpu rv64 \
  -smp "${CPUS:-4}" \
  -m "${MEM_MB:-2048}" \
  -bios "${OPENSBI}" \
  -drive "if=pflash,format=raw,unit=0,file=${CODE_FD},readonly=on" \
  -drive "if=pflash,format=raw,unit=1,file=${VARS_WORK}" \
  -drive "file=${IMG_PATH},format=raw,if=none,id=hd0" \
  -device virtio-blk-device,drive=hd0 \
  -netdev "user,id=net0,hostfwd=tcp::${SSH_PORT:-2222}-:22" \
  -device virtio-net-device,netdev=net0 \
  "${EXTRA_ARGS[@]}"
