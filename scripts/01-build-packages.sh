#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# 01-build-packages.sh
# Rebuilds Pardus 25 (yirmibes) arch-dependent source packages for riscv64
# inside a clean Debian 13 (trixie) riscv64 chroot using 100% open-source tools
# (mmdebstrap + qemu-user-static + dpkg-buildpackage).
#
# Usage:
#   sudo ./scripts/01-build-packages.sh [p0|p1-xfce|p1-gnome|p2-tools|all|<single-source-pkg>]

set -euo pipefail

if [[ ${EUID} -ne 0 ]]; then
  echo "ERROR: Run as root (sudo $0 ...)." >&2
  exit 1
fi

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TARGET="${1:-p0}"
WORK_DIR="${ROOT_DIR}/build/pkgbuild"
CHROOT_DIR="${WORK_DIR}/chroot-trixie-riscv64"
OUT_DEBS="${ROOT_DIR}/build/debs"
LOGS_DIR="${ROOT_DIR}/build/logs"
JOBS="${JOBS:-$(nproc)}"

mkdir -p "${WORK_DIR}" "${OUT_DEBS}" "${LOGS_DIR}"

check_cmd() {
  command -v "$1" >/dev/null 2>&1 || {
    echo "ERROR: Missing required open-source tool: $1" >&2
    exit 1
  }
}

check_cmd mmdebstrap
check_cmd qemu-riscv64-static

# Resolve list of source packages to build
resolve_sources() {
  local mode="$1"
  local files=()
  case "${mode}" in
    core-pardus) files=("${ROOT_DIR}/configs/packages/rebuild-core-pardus.list") ;;
    p0)          files=("${ROOT_DIR}/configs/packages/rebuild-p0.list") ;;
    p1-xfce)     files=("${ROOT_DIR}/configs/packages/rebuild-p1-xfce.list") ;;
    p1-gnome)    files=("${ROOT_DIR}/configs/packages/rebuild-p1-gnome.list") ;;
    p2-tools)    files=("${ROOT_DIR}/configs/packages/rebuild-p2-tools.list") ;;
    all)
      files=(
        "${ROOT_DIR}/configs/packages/rebuild-p0.list"
        "${ROOT_DIR}/configs/packages/rebuild-p1-xfce.list"
        "${ROOT_DIR}/configs/packages/rebuild-p1-gnome.list"
        "${ROOT_DIR}/configs/packages/rebuild-p2-tools.list"
      )
      ;;
    *)
      echo "${mode}"
      return 0
      ;;
  esac
  for f in "${files[@]}"; do
    grep -Ev '^\s*(#|$)' "${f}"
  done
}

# Create reusable Debian 13 (trixie) riscv64 build chroot
if [[ ! -f "${CHROOT_DIR}/etc/debian_version" ]]; then
  echo "[*] Bootstrapping Debian 13 (trixie) riscv64 build chroot..."
  rm -rf "${CHROOT_DIR}"
  mmdebstrap \
    --architectures=riscv64 \
    --variant=buildd \
    --include=ca-certificates,curl,gnupg,devscripts,distro-info-data,libdistro-info-perl,fakeroot,debhelper,dpkg-dev,quilt,patch,ccache \
    trixie "${CHROOT_DIR}" \
    "deb [signed-by=/usr/share/keyrings/debian-archive-keyring.gpg] http://deb.debian.org/debian trixie main contrib non-free non-free-firmware"

  # Import official Pardus 25 archive keyring inside chroot for deb-src verification
  echo "[*] Installing Pardus 25 archive keyring for deb-src verification..."
  mkdir -p "${CHROOT_DIR}/tmp/keyring"
  curl -fsSL --retry 5 --retry-delay 3 --retry-all-errors \
    "http://depo.pardus.org.tr/pardus/pool/main/p/pardus-archive-keyring/pardus-archive-keyring_2025.1_all.deb" \
    -o "${CHROOT_DIR}/tmp/keyring/pardus-archive-keyring.deb"
  chroot "${CHROOT_DIR}" dpkg -i /tmp/keyring/pardus-archive-keyring.deb
  rm -rf "${CHROOT_DIR}/tmp/keyring"

  cat > "${CHROOT_DIR}/etc/apt/apt.conf.d/99-pardus-retries" <<'EOF'
Acquire::Retries "5";
Acquire::http::Pipeline-Depth "0";
Acquire::https::Pipeline-Depth "0";
EOF

  cat > "${CHROOT_DIR}/etc/apt/sources.list.d/pardus-yirmibes-src.list" <<'EOF'
deb-src [signed-by=/usr/share/keyrings/pardus-archive-keyring.gpg] http://depo.pardus.org.tr/pardus yirmibes main contrib
EOF
fi

mount_chroot() {
  mountpoint -q "${CHROOT_DIR}/proc" || mount -t proc proc "${CHROOT_DIR}/proc"
  mountpoint -q "${CHROOT_DIR}/sys"  || mount -t sysfs sysfs "${CHROOT_DIR}/sys"
  mountpoint -q "${CHROOT_DIR}/dev"  || mount --bind /dev "${CHROOT_DIR}/dev"
  mountpoint -q "${CHROOT_DIR}/dev/pts" || mount --bind /dev/pts "${CHROOT_DIR}/dev/pts"
}

umount_chroot() {
  umount -lf "${CHROOT_DIR}/dev/pts" 2>/dev/null || true
  umount -lf "${CHROOT_DIR}/dev"     2>/dev/null || true
  umount -lf "${CHROOT_DIR}/sys"     2>/dev/null || true
  umount -lf "${CHROOT_DIR}/proc"    2>/dev/null || true
}

trap umount_chroot EXIT
mount_chroot

cp -f /etc/resolv.conf "${CHROOT_DIR}/etc/resolv.conf"
for attempt in 1 2 3 4 5; do
  if chroot "${CHROOT_DIR}" apt-get update; then
    break
  fi
  echo "[!] apt-get update retry ${attempt}/5..." >&2
  sleep $((attempt * 5))
  [[ "${attempt}" -eq 5 ]] && exit 1
done

mapfile -t SOURCES < <(resolve_sources "${TARGET}")
echo "[*] Packages queued for riscv64 rebuild (${#SOURCES[@]}): ${SOURCES[*]}"

for src in "${SOURCES[@]}"; do
  echo "============================================================"
  echo "[*] Building source package: ${src} (riscv64)"
  echo "============================================================"
  BUILD_SUB="/build/${src}"
  rm -rf "${CHROOT_DIR}${BUILD_SUB}"
  mkdir -p "${CHROOT_DIR}${BUILD_SUB}/patches"

  # Stage any matching RISC-V compatibility patches from patches/<src>-*.patch
  shopt -s nullglob
  for pfile in "${ROOT_DIR}/patches/${src}"-*.patch; do
    cp -v "${pfile}" "${CHROOT_DIR}${BUILD_SUB}/patches/"
  done
  shopt -u nullglob

  chroot "${CHROOT_DIR}" /bin/bash -euxo pipefail -c "
    export DEBIAN_FRONTEND=noninteractive
    export DEB_BUILD_OPTIONS='nocheck parallel=${JOBS}'
    export DEBFULLNAME='Pardus RISC-V Builder'
    export DEBEMAIL='pardus-riscv@localhost'
    cd '${BUILD_SUB}'
    for attempt in 1 2 3 4 5; do
      find . -mindepth 1 -maxdepth 1 ! -name patches -exec rm -rf {} +
      if apt-get source '${src}'; then
        break
      fi
      echo \"[!] apt-get source '${src}' retry \${attempt}/5...\" >&2
      sleep \$((attempt * 5))
      [[ \${attempt} -eq 5 ]] && exit 1
    done
    SRC_DIR=\$(find . -maxdepth 1 -mindepth 1 -type d ! -name patches | head -n 1)
    cd \"\${SRC_DIR}\"

    PATCHED=0
    # Special handling for base-files:
    # Pardus marks base-files as Architecture: all (inheriting amd64 /lib64).
    # Restoring Architecture: any lets debian/rules apply native riscv64 usr-merge layout.
    if [[ '${src}' == 'base-files' ]]; then
      sed -i 's/^Architecture: all/Architecture: any/' debian/control
      PATCHED=1
    fi

    # Apply project RISC-V compatibility patches if staged
    shopt -s nullglob
    for p in '${BUILD_SUB}/patches'/*.patch; do
      echo \"[*] Applying RISC-V patch: \${p}\"
      patch -p1 < \"\${p}\"
      PATCHED=1
    done
    shopt -u nullglob

    if [[ \${PATCHED} -eq 1 ]]; then
      dch --force-distribution --local '+riscv64' --distribution 'yirmibes-riscv64' 'Rebuild ${src} for riscv64 with RISC-V compatibility fixes.'
    fi

    apt-get -y build-dep .
    dpkg-buildpackage -b -us -uc
  " 2>&1 | tee "${LOGS_DIR}/build-${src}.log"

  # Collect produced .deb artifacts
  shopt -s nullglob
  for deb in "${CHROOT_DIR}${BUILD_SUB}"/*.deb; do
    cp -v "${deb}" "${OUT_DEBS}/"
  done
  shopt -u nullglob
done

echo "[+] Done! Produced .deb packages in ${OUT_DEBS}:"
ls -lh "${OUT_DEBS}"
