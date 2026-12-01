#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# 03-build-rootfs.sh
# Builds a native Pardus 25 (yirmibes) riscv64 root filesystem tarball using mmdebstrap.
#
# Usage:
#   sudo ./scripts/03-build-rootfs.sh [server|xfce]

set -euo pipefail

if [[ ${EUID} -ne 0 ]]; then
  echo "ERROR: Run as root (sudo $0 [server|xfce])." >&2
  exit 1
fi

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROFILE="${1:-server}"
REPO_DIR="${ROOT_DIR}/out/repo"
OUT_DIR="${ROOT_DIR}/out"
WORK_ROOTFS="${ROOT_DIR}/build/rootfs-${PROFILE}"
OUT_TAR="${OUT_DIR}/pardus25-riscv64-${PROFILE}-rootfs.tar.gz"
HOSTNAME_VAL="${HOSTNAME_VAL:-pardus-riscv}"
DEFAULT_USER="${DEFAULT_USER:-pardus}"
DEFAULT_PASS="${DEFAULT_PASS:-pardus}"
PARDUS_REPO_PUBLIC_URI="${PARDUS_REPO_PUBLIC_URI:-file:///opt/pardus-riscv-repo}"

if [[ ! -f "${REPO_DIR}/dists/yirmibes-riscv64/InRelease" ]]; then
  echo "ERROR: Signed yirmibes-riscv64 repo not found at ${REPO_DIR}. Run ./scripts/02-build-apt-repo.sh first." >&2
  exit 1
fi

read_pkg_list() {
  grep -Ev '^\s*(#|$)' "$1" | paste -sd, -
}

SERVER_PKGS="$(read_pkg_list "${ROOT_DIR}/configs/packages/profile-server.list")"
EXTRA_PKGS=""
if [[ "${PROFILE}" == "xfce" ]]; then
  EXTRA_PKGS=",$(read_pkg_list "${ROOT_DIR}/configs/packages/profile-xfce.list")"
elif [[ "${PROFILE}" != "server" ]]; then
  echo "ERROR: Unknown profile '${PROFILE}'. Use 'server' or 'xfce'." >&2
  exit 1
fi

INCLUDE_PKGS="${SERVER_PKGS}${EXTRA_PKGS}"

# Auto-include locally rebuilt native riscv64 Pardus binaries if present in out/repo/
if command -v reprepro >/dev/null 2>&1; then
  REPO_PKGS="$(reprepro -b "${REPO_DIR}" list yirmibes-riscv64 2>/dev/null || true)"
  if grep -q ': ipwatchd ' <<< "${REPO_PKGS}"; then
    INCLUDE_PKGS="${INCLUDE_PKGS},ipwatchd"
  fi
  if [[ "${PROFILE}" == "xfce" ]] && grep -q ': pardus-pen ' <<< "${REPO_PKGS}"; then
    INCLUDE_PKGS="${INCLUDE_PKGS},pardus-pen"
  fi
fi

mkdir -p "${OUT_DIR}"
rm -rf "${WORK_ROOTFS}"

echo "[*] Bootstrapping Pardus 25 (yirmibes) riscv64 rootfs [profile=${PROFILE}]..."

mmdebstrap \
  --architectures=riscv64 \
  --variant=minbase \
  --components="main,contrib,non-free,non-free-firmware" \
  --aptopt='Acquire::Languages "none";' \
  --dpkgopt='force-confdef' \
  --dpkgopt='force-confold' \
  --setup-hook='mkdir -p "$1/etc/apt/preferences.d" "$1/usr/share/keyrings"' \
  --setup-hook="cp '${REPO_DIR}/pardus-riscv64-archive-keyring.gpg' \"\$1/usr/share/keyrings/pardus-riscv64-archive-keyring.gpg\"" \
  --setup-hook="cp '${ROOT_DIR}/configs/sources/pardus-riscv64.pref' \"\$1/etc/apt/preferences.d/99-pardus-riscv64.pref\"" \
  --include="${INCLUDE_PKGS}" \
  --customize-hook="install -m 0755 '${ROOT_DIR}/tests/verify-inside-guest.sh' \"\$1/usr/local/bin/pardus-riscv-verify\"" \
  --customize-hook="install -m 0755 '${ROOT_DIR}/tests/deep-test-suite.sh' \"\$1/usr/local/bin/pardus-riscv-deep-test\"" \
  trixie "${WORK_ROOTFS}" \
  "deb [signed-by=/usr/share/keyrings/debian-archive-keyring.gpg] http://deb.debian.org/debian trixie main contrib non-free non-free-firmware" \
  "deb [signed-by=/usr/share/keyrings/debian-archive-keyring.gpg] http://security.debian.org/debian-security trixie-security main contrib non-free non-free-firmware" \
  "deb [signed-by=${REPO_DIR}/pardus-riscv64-archive-keyring.gpg] copy://${REPO_DIR} yirmibes-riscv64 main contrib"

echo "[*] Configuring Pardus 25 system identity, locale, users, and APT sources..."

# Write clean DEB822 APT sources for the target system
rm -f "${WORK_ROOTFS}/etc/apt/sources.list"
sed "s|@PARDUS_RISCV_REPO_URI@|${PARDUS_REPO_PUBLIC_URI}|g" \
  "${ROOT_DIR}/configs/sources/pardus-riscv64.sources" \
  > "${WORK_ROOTFS}/etc/apt/sources.list.d/pardus-riscv64.sources"

# Hostname and hosts
echo "${HOSTNAME_VAL}" > "${WORK_ROOTFS}/etc/hostname"
cat > "${WORK_ROOTFS}/etc/hosts" <<EOF
127.0.0.1	localhost
127.0.1.1	${HOSTNAME_VAL}
::1		localhost ip6-localhost ip6-loopback
EOF

# Configure locale, timezone, user, SSH, and NetworkManager inside riscv64 chroot
chroot "${WORK_ROOTFS}" /bin/bash -euxo pipefail -c "
  export DEBIAN_FRONTEND=noninteractive
  # Ensure Turkish & English UTF-8 locales
  sed -i 's/^# *tr_TR.UTF-8 UTF-8/tr_TR.UTF-8 UTF-8/' /etc/locale.gen
  sed -i 's/^# *en_US.UTF-8 UTF-8/en_US.UTF-8 UTF-8/' /etc/locale.gen
  locale-gen
  update-locale LANG=tr_TR.UTF-8

  ln -sf /usr/share/zoneinfo/Europe/Istanbul /etc/localtime
  echo 'Europe/Istanbul' > /etc/timezone

  # Root and default Pardus user
  echo 'root:${DEFAULT_PASS}' | chpasswd
  if ! id -u '${DEFAULT_USER}' >/dev/null 2>&1; then
    useradd -m -s /bin/bash '${DEFAULT_USER}'
  fi
  for grp in sudo netdev audio video plugdev; do
    if getent group \"\${grp}\" >/dev/null 2>&1; then
      usermod -aG \"\${grp}\" '${DEFAULT_USER}'
    fi
  done
  echo '${DEFAULT_USER}:${DEFAULT_PASS}' | chpasswd

  # Enable networking & SSH
  systemctl enable NetworkManager.service || true
  systemctl enable ssh.service || true
  if [[ -f /usr/lib/systemd/system/ipwatchd.service ]]; then
    mkdir -p /etc/systemd/system/ipwatchd.service.d
    cat > /etc/systemd/system/ipwatchd.service.d/10-wait-network.conf <<'IPWEOF'
[Unit]
After=network-online.target NetworkManager-wait-online.service
Wants=network-online.target

[Service]
Restart=on-failure
RestartSec=5
IPWEOF
  fi
  if [[ '${PROFILE}' == 'xfce' ]]; then
    systemctl enable lightdm.service || true
  fi

  # Clean apt caches for deterministic smaller images
  apt-get clean
  rm -rf /var/lib/apt/lists/*
"

# Record build metadata for provenance
cat > "${WORK_ROOTFS}/etc/pardus-riscv-build-info" <<EOF
BUILD_DATE_UTC=$(date -u +%Y-%m-%dT%H:%M:%SZ)
PROFILE=${PROFILE}
TARGET_ARCH=riscv64
BASE_DISTRO=Debian 13 (trixie)
PARDUS_SUITE=yirmibes
EOF

echo "[*] Verifying /etc/os-release inside built rootfs:"
cat "${WORK_ROOTFS}/etc/os-release"

echo "[*] Packing rootfs tarball -> ${OUT_TAR}..."
tar --numeric-owner -czpf "${OUT_TAR}" -C "${WORK_ROOTFS}" .
ls -lh "${OUT_TAR}"
