#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# 05-build-beaglev-ahead.sh
# Builds a flashable Pardus 25 (yirmibes) riscv64 deployment bundle for BeagleV-Ahead (T-Head TH1520):
#   - u-boot-with-spl.bin  (open-source beagleboard/beaglev-ahead-u-boot)
#   - fw_dynamic.bin       (open-source revyos/thead-opensbi)
#   - Image + th1520-beaglev-ahead.dtb + modules (mainline Linux 6.12 LTS)
#   - boot.ext4            (190 MiB boot partition with extlinux.conf + firmware)
#   - root.ext4            (Pardus 25 riscv64 root filesystem with TH1520 modules & fstab)
#
# Usage:
#   sudo ./scripts/05-build-beaglev-ahead.sh [server|xfce]

set -euo pipefail

if [[ ${EUID} -ne 0 ]]; then
  echo "ERROR: Run as root (sudo $0 [server|xfce])." >&2
  exit 1
fi

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROFILE="${1:-server}"
OUT_DIR="${ROOT_DIR}/out"
BSP_WORK="${ROOT_DIR}/build/beaglev-ahead"
DEPLOY_DIR="${OUT_DIR}/beaglev-ahead-${PROFILE}"
ROOTFS_TAR="${OUT_DIR}/pardus25-riscv64-${PROFILE}-rootfs.tar.gz"
JOBS="${JOBS:-$(nproc)}"
CROSS_COMPILE="${CROSS_COMPILE:-riscv64-linux-gnu-}"

OPENSBI_REPO="${OPENSBI_REPO:-https://github.com/revyos/thead-opensbi.git}"
OPENSBI_BRANCH="${OPENSBI_BRANCH:-lpi4a}"
UBOOT_REPO="${UBOOT_REPO:-https://github.com/beagleboard/beaglev-ahead-u-boot.git}"
UBOOT_BRANCH="${UBOOT_BRANCH:-beaglev-v2020.01-1.1.2-ubuntu}"
LINUX_REPO="${LINUX_REPO:-https://git.kernel.org/pub/scm/linux/kernel/git/stable/linux.git}"
LINUX_BRANCH="${LINUX_BRANCH:-linux-6.12.y}"
XUANTIE_BINS_BASE="https://raw.githubusercontent.com/beagleboard/xuantie-ubuntu/master/bins"

if [[ ! -f "${ROOTFS_TAR}" ]]; then
  echo "ERROR: Rootfs tarball not found: ${ROOTFS_TAR}. Run ./scripts/03-build-rootfs.sh ${PROFILE} first." >&2
  exit 1
fi

for tool in git make "${CROSS_COMPILE}gcc" mkfs.ext4 tar curl bc flex bison; do
  command -v "${tool}" >/dev/null 2>&1 || {
    echo "ERROR: Missing required build tool: ${tool}" >&2
    exit 1
  }
done

mkdir -p "${BSP_WORK}" "${DEPLOY_DIR}"

clone_or_update() {
  local repo="$1" branch="$2" dest="$3"
  if [[ ! -d "${dest}/.git" ]]; then
    git clone --depth=1 --branch "${branch}" "${repo}" "${dest}"
  else
    git -C "${dest}" fetch --depth=1 origin "${branch}"
    git -C "${dest}" checkout -f FETCH_HEAD
  fi
}

echo "[1/6] Building OpenSBI (${OPENSBI_BRANCH})..."
clone_or_update "${OPENSBI_REPO}" "${OPENSBI_BRANCH}" "${BSP_WORK}/opensbi"
make -C "${BSP_WORK}/opensbi" ARCH=riscv CROSS_COMPILE="${CROSS_COMPILE}" PLATFORM=generic clean
make -C "${BSP_WORK}/opensbi" -j"${JOBS}" ARCH=riscv CROSS_COMPILE="${CROSS_COMPILE}" PLATFORM=generic
cp -v "${BSP_WORK}/opensbi/build/platform/generic/firmware/fw_dynamic.bin" "${DEPLOY_DIR}/"

echo "[2/6] Building U-Boot + SPL (${UBOOT_BRANCH}, light_beagle_defconfig)..."
clone_or_update "${UBOOT_REPO}" "${UBOOT_BRANCH}" "${BSP_WORK}/u-boot"
make -C "${BSP_WORK}/u-boot" ARCH=riscv CROSS_COMPILE="${CROSS_COMPILE}" distclean
make -C "${BSP_WORK}/u-boot" ARCH=riscv CROSS_COMPILE="${CROSS_COMPILE}" light_beagle_defconfig
make -C "${BSP_WORK}/u-boot" -j"${JOBS}" ARCH=riscv CROSS_COMPILE="${CROSS_COMPILE}" all
cp -v "${BSP_WORK}/u-boot/u-boot-with-spl.bin" "${DEPLOY_DIR}/"

echo "[3/6] Building Mainline Linux 6.12 LTS (${LINUX_BRANCH}) for TH1520..."
clone_or_update "${LINUX_REPO}" "${LINUX_BRANCH}" "${BSP_WORK}/linux"
pushd "${BSP_WORK}/linux" >/dev/null
make ARCH=riscv CROSS_COMPILE="${CROSS_COMPILE}" defconfig
./scripts/kconfig/merge_config.sh -m .config "${ROOT_DIR}/configs/beaglev-ahead/kernel-th1520.fragment"
make ARCH=riscv CROSS_COMPILE="${CROSS_COMPILE}" olddefconfig
make -j"${JOBS}" ARCH=riscv CROSS_COMPILE="${CROSS_COMPILE}" Image dtbs modules
cp -v arch/riscv/boot/Image "${DEPLOY_DIR}/"
cp -v arch/riscv/boot/dts/thead/th1520-beaglev-ahead.dtb "${DEPLOY_DIR}/"

MOD_STAGE="${BSP_WORK}/modules-stage"
rm -rf "${MOD_STAGE}"
mkdir -p "${MOD_STAGE}"
make ARCH=riscv CROSS_COMPILE="${CROSS_COMPILE}" INSTALL_MOD_PATH="${MOD_STAGE}" modules_install
popd >/dev/null

echo "[4/6] Fetching TH1520 companion microcontroller firmware (AON E902 / Audio C906)..."
mkdir -p "${BSP_WORK}/bins"
for binfile in light_aon_fpga.bin light_c906_audio.bin; do
  if [[ ! -f "${BSP_WORK}/bins/${binfile}" ]]; then
    curl -fsSL "${XUANTIE_BINS_BASE}/${binfile}" -o "${BSP_WORK}/bins/${binfile}"
  fi
done

echo "[5/6] Assembling BeagleV-Ahead boot.ext4 (190 MiB)..."
BOOT_STAGE="${BSP_WORK}/boot-stage"
rm -rf "${BOOT_STAGE}"
mkdir -p "${BOOT_STAGE}/extlinux"
cp -v "${DEPLOY_DIR}/fw_dynamic.bin" "${BOOT_STAGE}/"
cp -v "${BSP_WORK}/bins/light_aon_fpga.bin" "${BOOT_STAGE}/"
cp -v "${BSP_WORK}/bins/light_c906_audio.bin" "${BOOT_STAGE}/"
cp -v "${DEPLOY_DIR}/Image" "${BOOT_STAGE}/"
cp -v "${DEPLOY_DIR}/th1520-beaglev-ahead.dtb" "${BOOT_STAGE}/"
cp -v "${ROOT_DIR}/configs/beaglev-ahead/extlinux.conf" "${BOOT_STAGE}/extlinux/extlinux.conf"

rm -f "${DEPLOY_DIR}/boot.ext4"
truncate -s 190M "${DEPLOY_DIR}/boot.ext4"
mkfs.ext4 -F -L "PARDUS_BOOT" -d "${BOOT_STAGE}" "${DEPLOY_DIR}/boot.ext4"

echo "[6/6] Assembling BeagleV-Ahead Pardus 25 root.ext4..."
ROOT_STAGE="${BSP_WORK}/root-stage-${PROFILE}"
rm -rf "${ROOT_STAGE}"
mkdir -p "${ROOT_STAGE}"
tar --numeric-owner -xzpf "${ROOTFS_TAR}" -C "${ROOT_STAGE}"

# Install TH1520 kernel modules (usr-merged /usr/lib/modules)
cp -a "${MOD_STAGE}/lib/modules" "${ROOT_STAGE}/usr/lib/"

mkdir -p "${ROOT_STAGE}/boot/firmware"
cat > "${ROOT_STAGE}/etc/fstab" <<'EOF'
/dev/mmcblk0p2  /boot/firmware  ext4  defaults           0  2
/dev/mmcblk0p3  /               ext4  errors=remount-ro  0  1
EOF

# Configure serial getty on ttyS0 (115200)
mkdir -p "${ROOT_STAGE}/etc/systemd/system/getty.target.wants"
ln -sf /usr/lib/systemd/system/serial-getty@.service \
  "${ROOT_STAGE}/etc/systemd/system/getty.target.wants/serial-getty@ttyS0.service"

if [[ "${PROFILE}" == "xfce" ]]; then
  ROOT_IMG_MB="${ROOT_IMG_MB:-6144}"
else
  ROOT_IMG_MB="${ROOT_IMG_MB:-3072}"
fi

rm -f "${DEPLOY_DIR}/root.ext4"
truncate -s "${ROOT_IMG_MB}M" "${DEPLOY_DIR}/root.ext4"
mkfs.ext4 -F -L "PARDUS_ROOT" -d "${ROOT_STAGE}" "${DEPLOY_DIR}/root.ext4"

# Generate Linux fastboot helper alongside Windows script
cat > "${DEPLOY_DIR}/fastboot_emmc.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
fastboot --version
fastboot flash ram ./u-boot-with-spl.bin
fastboot reboot
sleep 10
fastboot oem format
fastboot flash uboot ./u-boot-with-spl.bin
fastboot flash boot ./boot.ext4
fastboot flash root ./root.ext4
fastboot reboot
EOF
chmod +x "${DEPLOY_DIR}/fastboot_emmc.sh"

echo "[+] BeagleV-Ahead deployment bundle ready in ${DEPLOY_DIR}:"
ls -lh "${DEPLOY_DIR}"
