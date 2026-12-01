#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# 04-build-qemu-image.sh
# Builds a standalone GPT UEFI bootable disk image for QEMU (qemu-system-riscv64)
# with OpenSBI + EDK2 UEFI + GRUB2 (grub-efi-riscv64) + Linux 6.12 + Pardus 25 rootfs.
#
# Usage:
#   sudo ./scripts/04-build-qemu-image.sh [server|xfce]

set -euo pipefail

if [[ ${EUID} -ne 0 ]]; then
  echo "ERROR: Run as root (sudo $0 [server|xfce])." >&2
  exit 1
fi

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROFILE="${1:-server}"
OUT_DIR="${ROOT_DIR}/out"
REPO_DIR="${OUT_DIR}/repo"
ROOTFS_TAR="${OUT_DIR}/pardus25-riscv64-${PROFILE}-rootfs.tar.gz"
IMG_PATH="${OUT_DIR}/pardus25-riscv64-${PROFILE}-qemu-uefi.img"
MNT_DIR="${ROOT_DIR}/build/mnt-qemu-${PROFILE}"
FW_DIR="${OUT_DIR}/firmware"

if [[ "${PROFILE}" == "xfce" ]]; then
  IMG_SIZE_MB="${IMG_SIZE_MB:-8192}"
else
  IMG_SIZE_MB="${IMG_SIZE_MB:-4096}"
fi

if [[ ! -f "${ROOTFS_TAR}" ]]; then
  echo "ERROR: Rootfs tarball not found: ${ROOTFS_TAR}. Run ./scripts/03-build-rootfs.sh ${PROFILE} first." >&2
  exit 1
fi

for tool in parted losetup mkfs.vfat mkfs.ext4 blkid tar; do
  command -v "${tool}" >/dev/null 2>&1 || {
    echo "ERROR: Missing required tool: ${tool}" >&2
    exit 1
  }
done

mkdir -p "${MNT_DIR}" "${FW_DIR}"
rm -f "${IMG_PATH}"

echo "[*] Creating ${IMG_SIZE_MB} MiB sparse GPT disk image: ${IMG_PATH}..."
truncate -s "${IMG_SIZE_MB}M" "${IMG_PATH}"

parted -s "${IMG_PATH}" \
  mklabel gpt \
  mkpart EFI fat32 1MiB 513MiB \
  set 1 esp on \
  mkpart rootfs ext4 513MiB 100%

LOOP_DEV="$(losetup --show --find --partscan "${IMG_PATH}")"
echo "[*] Attached loop device: ${LOOP_DEV}"

cleanup() {
  set +e
  umount -lf "${MNT_DIR}/dev/pts" 2>/dev/null
  umount -lf "${MNT_DIR}/dev"     2>/dev/null
  umount -lf "${MNT_DIR}/sys"     2>/dev/null
  umount -lf "${MNT_DIR}/proc"    2>/dev/null
  umount -lf "${MNT_DIR}/boot/efi" 2>/dev/null
  umount -lf "${MNT_DIR}/opt/pardus-riscv-repo" 2>/dev/null
  umount -lf "${MNT_DIR}"         2>/dev/null
  losetup -d "${LOOP_DEV}"        2>/dev/null
}
trap cleanup EXIT

partprobe "${LOOP_DEV}" || true
sleep 1

EFI_PART="${LOOP_DEV}p1"
ROOT_PART="${LOOP_DEV}p2"

mkfs.vfat -F 32 -n "PARDUS_EFI" "${EFI_PART}"
mkfs.ext4 -F -L "PARDUS_ROOT" "${ROOT_PART}"

mount "${ROOT_PART}" "${MNT_DIR}"
mkdir -p "${MNT_DIR}/boot/efi"
mount "${EFI_PART}" "${MNT_DIR}/boot/efi"

echo "[*] Extracting Pardus 25 riscv64 rootfs..."
tar --numeric-owner -xzpf "${ROOTFS_TAR}" -C "${MNT_DIR}"

EFI_UUID="$(blkid -s UUID -o value "${EFI_PART}")"
ROOT_UUID="$(blkid -s UUID -o value "${ROOT_PART}")"

cat > "${MNT_DIR}/etc/fstab" <<EOF
UUID=${ROOT_UUID}  /          ext4  errors=remount-ro  0  1
UUID=${EFI_UUID}   /boot/efi  vfat  umask=0077         0  2
EOF

# Bind-mount local repo + pseudo-fs to install kernel and grub-efi-riscv64 cleanly
mkdir -p "${MNT_DIR}/opt/pardus-riscv-repo"
mount --bind "${REPO_DIR}" "${MNT_DIR}/opt/pardus-riscv-repo"
mount -t proc proc "${MNT_DIR}/proc"
mount -t sysfs sysfs "${MNT_DIR}/sys"
mount --bind /dev "${MNT_DIR}/dev"
mount --bind /dev/pts "${MNT_DIR}/dev/pts"
cp -f /etc/resolv.conf "${MNT_DIR}/etc/resolv.conf"

# Temporarily point APT source to bind-mounted local repo during image assembly
ORIG_SOURCES="${MNT_DIR}/etc/apt/sources.list.d/pardus-riscv64.sources"
cp -f "${ORIG_SOURCES}" "${ORIG_SOURCES}.bak"
sed "s|@PARDUS_RISCV_REPO_URI@|file:///opt/pardus-riscv-repo|g" \
  "${ROOT_DIR}/configs/sources/pardus-riscv64.sources" > "${ORIG_SOURCES}"

echo "[*] Installing Linux 6.12 kernel and GRUB2 EFI (riscv64) inside image..."
chroot "${MNT_DIR}" /bin/bash -euxo pipefail -c "
  export DEBIAN_FRONTEND=noninteractive
  apt-get update
  apt-get install -y --no-install-recommends \
    linux-image-riscv64 \
    initramfs-tools \
    grub-efi-riscv64 \
    dosfstools \
    efibootmgr

  # Ensure serial console output for headless QEMU and automated verification
  mkdir -p /etc/default/grub.d
  cat > /etc/default/grub.d/90-pardus-riscv.cfg <<'GRUBEOF'
GRUB_DISTRIBUTOR=\"Pardus 25 RISC-V\"
GRUB_TIMEOUT=3
GRUB_CMDLINE_LINUX_DEFAULT=\"\"
GRUB_CMDLINE_LINUX=\"console=ttyS0,115200 earlycon=sbi\"
GRUB_TERMINAL=\"console\"
GRUBEOF

  grub-install \
    --target=riscv64-efi \
    --efi-directory=/boot/efi \
    --bootloader-id=pardus \
    --removable \
    --no-nvram \
    --recheck

  update-grub
  # Guarantee root=UUID=... (never host /dev/loopXpY) in generated grub.cfg
  sed -i 's|root=/dev/loop[0-9a-zA-Z]*|root=UUID=${ROOT_UUID}|g' /boot/grub/grub.cfg
  grep -E 'menuentry|linux|initrd|search' /boot/grub/grub.cfg | head -n 30 || true
  apt-get clean
  rm -rf /var/lib/apt/lists/*
"

# Restore target APT source configuration
mv -f "${ORIG_SOURCES}.bak" "${ORIG_SOURCES}"

# If target APT points to local /opt/pardus-riscv-repo, embed a lightweight copy so live `apt update` works offline/online
if grep -q 'file:///opt/pardus-riscv-repo' "${ORIG_SOURCES}"; then
  umount -lf "${MNT_DIR}/opt/pardus-riscv-repo" 2>/dev/null || true
  rm -rf "${MNT_DIR}/opt/pardus-riscv-repo"
  mkdir -p "${MNT_DIR}/opt/pardus-riscv-repo"
  cp -a "${REPO_DIR}/dists" "${REPO_DIR}/pool" "${REPO_DIR}/pardus-riscv64-archive-keyring.gpg" "${MNT_DIR}/opt/pardus-riscv-repo/"
fi

# Copy open-source QEMU EDK2 UEFI firmware files alongside image for Windows/Linux users
for fw in \
  /usr/share/qemu-efi-riscv64/RISCV_VIRT_CODE.fd \
  /usr/share/qemu-efi-riscv64/RISCV_VIRT_VARS.fd; do
  if [[ -f "${fw}" ]]; then
    cp -v "${fw}" "${FW_DIR}/"
  fi
done

# Pad EDK2 pflash files to exact 32 MiB required by QEMU virt pflash
for fd in "${FW_DIR}/RISCV_VIRT_CODE.fd" "${FW_DIR}/RISCV_VIRT_VARS.fd"; do
  if [[ -f "${fd}" ]]; then
    truncate -s 32M "${fd}"
  fi
done

sync
echo "[+] QEMU UEFI image ready: ${IMG_PATH}"
ls -lh "${IMG_PATH}" "${FW_DIR}"
