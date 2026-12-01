#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# verify-inside-guest.sh
# Runs INSIDE the booted Pardus 25 RISC-V target (QEMU or BeagleV-Ahead)
# to verify native riscv64 execution, Pardus 25 identity, ELF binaries, and systemd health.

set -euo pipefail
export LC_ALL=C

PROOF_FILE="${1:-/tmp/pardus-riscv-proof.txt}"
PASS=0
FAIL=0

record() {
  echo "$*" | tee -a "${PROOF_FILE}"
}

check_eq() {
  local label="$1" actual="$2" expected="$3"
  if [[ "${actual}" == "${expected}" ]]; then
    record "[PASS] ${label}: ${actual}"
    PASS=$((PASS + 1))
  else
    record "[FAIL] ${label}: got '${actual}', expected '${expected}'"
    FAIL=$((FAIL + 1))
  fi
}

check_grep() {
  local label="$1" pattern="$2" content="$3"
  if grep -Eq "${pattern}" <<< "${content}"; then
    record "[PASS] ${label}"
    PASS=$((PASS + 1))
  else
    record "[FAIL] ${label} (pattern '${pattern}' not matched)"
    FAIL=$((FAIL + 1))
  fi
}

: > "${PROOF_FILE}"
record "================================================================"
record "  PARDUS 25 (yirmibes) RISC-V (riscv64) NATIVE PROOF REPORT"
record "  Generated UTC: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
record "================================================================"

UNAME_M="$(uname -m)"
DPKG_ARCH="$(dpkg --print-architecture)"
FOREIGN_ARCH="$(dpkg --print-foreign-architectures | tr '\n' ' ' | xargs || true)"
OS_RELEASE="$(cat /etc/os-release)"
CPUINFO="$(cat /proc/cpuinfo)"

check_eq "Kernel architecture (uname -m)" "${UNAME_M}" "riscv64"
check_eq "DPKG native architecture" "${DPKG_ARCH}" "riscv64"
check_eq "DPKG foreign architectures (must be empty)" "${FOREIGN_ARCH}" ""
check_grep "OS ID is pardus (/etc/os-release)" '^ID=pardus$' "${OS_RELEASE}"
check_grep "OS codename is yirmibes (/etc/os-release)" '^VERSION_CODENAME=yirmibes$' "${OS_RELEASE}"
check_grep "CPU ISA reports rv64 (/proc/cpuinfo)" 'isa[[:space:]]*:[[:space:]]*rv64' "${CPUINFO}"
check_grep "CPU MMU reports sv39/sv48/sv57 (/proc/cpuinfo)" 'mmu[[:space:]]*:[[:space:]]*sv(39|48|57)' "${CPUINFO}"

# Verify native RISC-V ELF headers
for bin in /bin/bash /usr/bin/python3; do
  if [[ -x "${bin}" ]] && command -v readelf >/dev/null 2>&1; then
    hdr="$(readelf -h "${bin}")"
    check_grep "ELF Machine is RISC-V (${bin})" 'Machine:[[:space:]]+RISC-V' "${hdr}"
    check_grep "ELF Class is ELF64 (${bin})" 'Class:[[:space:]]+ELF64' "${hdr}"
  fi
done

# Verify python3-apt works natively on riscv64
if python3 -c "import apt_pkg; apt_pkg.init(); print('apt_pkg OK')" >/dev/null 2>&1; then
  record "[PASS] python3-apt native riscv64 module import"
  PASS=$((PASS + 1))
else
  record "[FAIL] python3-apt native riscv64 module import"
  FAIL=$((FAIL + 1))
fi

# Verify systemd health (non-fatal warning if degraded, check failed units)
if command -v systemctl >/dev/null 2>&1 && [[ -d /run/systemd/system ]]; then
  FAILED_UNITS="$(systemctl --failed --no-legend --plain | awk '{print $1}' | tr '\n' ' ' | xargs || true)"
  check_eq "Systemd failed units" "${FAILED_UNITS}" ""
fi

record ""
record "--- System Identity (/etc/os-release) ---"
record "${OS_RELEASE}"
record ""
record "--- Kernel & Uname ---"
record "$(uname -a)"
record ""
record "--- CPU Info (first 25 lines) ---"
record "$(head -n 25 /proc/cpuinfo)"
record ""
record "--- Package Architecture Distribution ---"
record "$(dpkg-query -W -f='${Architecture}\n' | sort | uniq -c | sort -rn)"
record ""
record "--- Installed Pardus Packages ---"
record "$(dpkg-query -W -f='${Package}\t${Version}\t${Architecture}\n' '*pardus*' 'base-files' 2>/dev/null || true)"
record ""
record "================================================================"
record "  SUMMARY: PASS=${PASS}  FAIL=${FAIL}"
record "================================================================"

if [[ ${FAIL} -ne 0 ]]; then
  exit 1
fi
exit 0
