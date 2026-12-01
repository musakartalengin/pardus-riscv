#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# 07-generate-sbom-proof.sh
# Generates reproducible verification artifacts in out/proof/:
#   - SBOM-packages.json (full package inventory with arch & Pardus vs Debian origin)
#   - elf-audit.txt      (readelf -h proof of native RISC-V ELF64 binaries inside rootfs)
#   - SHA256SUMS         (checksums of all build outputs)

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROFILE="${1:-server}"
OUT_DIR="${ROOT_DIR}/out"
PROOF_DIR="${OUT_DIR}/proof"
WORK_ROOTFS="${ROOT_DIR}/build/rootfs-${PROFILE}"

mkdir -p "${PROOF_DIR}"

if [[ -f "${WORK_ROOTFS}/var/lib/dpkg/status" ]]; then
  echo "[*] Generating SBOM package inventory from ${WORK_ROOTFS}..."
  python3 - "${WORK_ROOTFS}/var/lib/dpkg/status" "${PROOF_DIR}/SBOM-packages.json" <<'PYEOF'
import json, pathlib, sys
from collections import Counter

status_text = pathlib.Path(sys.argv[1]).read_text(encoding="utf-8", errors="ignore")
pkgs = []
cur = {}
for line in status_text.splitlines():
    if not line.strip():
        if "Package" in cur and "installed" in cur.get("Status", ""):
            ver = cur.get("Version", "")
            maint = cur.get("Maintainer", "")
            origin = "Pardus" if ("pardus" in cur["Package"] or "pardus" in ver or "pardus.org.tr" in maint) else "Debian-Trixie"
            pkgs.append({
                "name": cur["Package"],
                "version": ver,
                "architecture": cur.get("Architecture", ""),
                "origin": origin,
                "maintainer": maint,
            })
        cur = {}
        continue
    if ":" in line and not line[0].isspace():
        k, v = line.split(":", 1)
        cur[k.strip()] = v.strip()

arch_counts = Counter(p["architecture"] for p in pkgs)
origin_counts = Counter(p["origin"] for p in pkgs)

sbom = {
    "format": "pardus-riscv-sbom-v1",
    "total_packages": len(pkgs),
    "architectures": dict(arch_counts),
    "origins": dict(origin_counts),
    "packages": sorted(pkgs, key=lambda x: x["name"]),
}
pathlib.Path(sys.argv[2]).write_text(json.dumps(sbom, indent=2) + "\n", encoding="utf-8")
print(f"  SBOM packages={len(pkgs)} | archs={dict(arch_counts)} | origins={dict(origin_counts)}")
PYEOF

  echo "[*] Auditing native RISC-V ELF headers inside rootfs..."
  {
    echo "# Native RISC-V ELF Binary Audit ($(date -u +%Y-%m-%dT%H:%M:%SZ))"
    for rel in usr/bin/bash usr/bin/python3 usr/bin/dpkg usr/bin/apt-get usr/bin/systemd usr/bin/pardus-pen; do
      target="${WORK_ROOTFS}/${rel}"
      if [[ -f "${target}" ]]; then
        echo ""
        echo "=== /${rel} ==="
        readelf -h "${target}" 2>/dev/null | grep -E 'Class:|Data:|Machine:|Flags:' || true
      fi
    done
  } > "${PROOF_DIR}/elf-audit.txt"
fi

echo "[*] Generating SHA256SUMS for generated release artifacts..."
pushd "${OUT_DIR}" >/dev/null
rm -f proof/SHA256SUMS
find . -maxdepth 2 -type f \( -name '*.img' -o -name '*.img.xz' -o -name '*.ext4' -o -name '*.tar.gz' -o -name '*.bin' -o -name '*.dtb' -o -name 'Image' \) \
  | sort | xargs -r sha256sum > proof/SHA256SUMS
popd >/dev/null

echo "[+] Proof artifacts generated in ${PROOF_DIR}:"
ls -lh "${PROOF_DIR}"
