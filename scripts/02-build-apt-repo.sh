#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# 02-build-apt-repo.sh
# Creates a GPG-signed APT overlay repository (yirmibes-riscv64) combining:
#   1. All latest Architecture: all packages from official Pardus 25 (yirmibes/main + sticky)
#   2. All locally rebuilt *_riscv64.deb packages from build/debs/
#
# Output: out/repo/ (ready for local file:// mmdebstrap or free GitHub Pages hosting)

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REPO_DIR="${ROOT_DIR}/out/repo"
DL_DIR="${ROOT_DIR}/build/pardus-all-debs"
LOCAL_DEBS="${ROOT_DIR}/build/debs"
GNUPG_DIR="${ROOT_DIR}/build/gnupg"

for tool in reprepro gpg python3 curl; do
  command -v "${tool}" >/dev/null 2>&1 || {
    echo "ERROR: Missing required tool: ${tool}" >&2
    exit 1
  }
done

mkdir -p "${REPO_DIR}/conf" "${DL_DIR}" "${GNUPG_DIR}"
chmod 700 "${GNUPG_DIR}"

export GNUPGHOME="${GNUPG_DIR}"
cat > "${GNUPG_DIR}/gpg.conf" <<'EOF'
no-tty
batch
pinentry-mode loopback
EOF

# Generate a signing key if none exists (for CI/local builds; override via GPG_PRIVATE_KEY_B64 if desired)
if [[ -n "${GPG_PRIVATE_KEY_B64:-}" ]]; then
  echo "${GPG_PRIVATE_KEY_B64}" | base64 -d | gpg --batch --import
elif ! gpg --list-secret-keys --with-colons | grep -q '^sec:'; then
  echo "[*] Generating temporary GPG signing key for yirmibes-riscv64..."
  gpg --batch --passphrase '' --quick-generate-key \
    "Pardus 25 RISC-V Builder <pardus-riscv@localhost>" rsa4096 cert,sign 2y
fi

KEY_FPR="$(gpg --list-secret-keys --with-colons | awk -F: '/^fpr:/ {print $10; exit}')"
echo "[*] Using GPG signing key fingerprint: ${KEY_FPR}"

# Export public keyring in binary format for APT Signed-By
gpg --export "${KEY_FPR}" > "${REPO_DIR}/pardus-riscv64-archive-keyring.gpg"
gpg --armor --export "${KEY_FPR}" > "${REPO_DIR}/pardus-riscv64-archive-keyring.asc"

# Download latest Architecture: all packages from official Pardus 25 yirmibes repo
echo "[*] Syncing official Pardus 25 (yirmibes) Architecture: all packages..."
python3 - "${DL_DIR}" <<'PYEOF'
import gzip, hashlib, http.client, pathlib, re, sys, time, urllib.error, urllib.request

dl_dir = pathlib.Path(sys.argv[1])
BASE = "http://depo.pardus.org.tr/pardus"

def fetch_retry(url, timeout=30, retries=8):
    for attempt in range(1, retries + 1):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "pardus-riscv-sync/1.0"})
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                return resp.read()
        except (urllib.error.HTTPError, urllib.error.URLError, http.client.HTTPException, OSError) as err:
            if attempt == retries:
                raise
            wait = min(attempt * 5, 30)
            print(f"  [retry {attempt}/{retries}] {url} -> {err} (waiting {wait}s)", file=sys.stderr)
            time.sleep(wait)

def ver_key(v):
    return [int(t) if t.isdigit() else t for t in re.split(r"(\d+)", v)]

def fetch_latest_all(comp, only_pkgs=None):
    url = f"{BASE}/dists/yirmibes/{comp}/binary-amd64/Packages.gz"
    txt = gzip.decompress(fetch_retry(url)).decode("utf-8", "ignore")
    latest = {}
    arch_by_src = {}
    cur = {}
    last = None

    def record(stanza):
        if "Package" not in stanza:
            return
        name = stanza["Package"]
        arch = stanza.get("Architecture", "")
        src = stanza.get("Source", name).split()[0]
        arch_by_src.setdefault(src, set()).add(arch)
        if arch == "all":
            if only_pkgs is None or name in only_pkgs:
                if name not in latest or ver_key(stanza["Version"]) > ver_key(latest[name]["Version"]):
                    latest[name] = stanza

    for line in txt.splitlines():
        if not line.strip():
            record(cur)
            cur = {}
            last = None
            continue
        if line[0] in (" ", "\t") and last:
            cur[last] += " " + line.strip()
        elif ":" in line:
            k, v = line.split(":", 1)
            cur[k.strip()] = v.strip()
            last = k.strip()
    record(cur)

    # Guard against Debian multi-binary version skew (e.g. xfdesktop4 vs xfdesktop4-data):
    # Exclude upstream arch:all subpackages whose Source also builds arch:any binaries.
    # If that Source is rebuilt locally, build/debs/ supplies both _riscv64.deb and _all.deb together;
    # otherwise Debian Trixie riscv64 supplies matching versions of both.
    mixed_sources = {s for s, archs in arch_by_src.items() if "all" in archs and len(archs) > 1}
    filtered = {}
    skipped = []
    for name, meta in latest.items():
        src = meta.get("Source", name).split()[0]
        if src in mixed_sources:
            skipped.append(f"{name}(src={src})")
            continue
        filtered[name] = meta
    if skipped:
        print(f"  Skipped {len(skipped)} mixed-source arch:all pkgs to prevent version skew: {', '.join(sorted(skipped)[:10])}...")
    return filtered

targets = [
    ("main", fetch_latest_all("main")),
    ("contrib", fetch_latest_all("contrib", only_pkgs={"sticky"})),
]

for comp, pkgs in targets:
    cdir = dl_dir / comp
    cdir.mkdir(parents=True, exist_ok=True)
    print(f"  Component {comp}: {len(pkgs)} arch:all packages")
    for name, meta in sorted(pkgs.items()):
        fname = meta["Filename"]
        sha256_exp = meta.get("SHA256", "")
        dest = cdir / pathlib.Path(fname).name
        if dest.exists() and sha256_exp:
            if hashlib.sha256(dest.read_bytes()).hexdigest() == sha256_exp:
                continue
        time.sleep(0.15)
        data = fetch_retry(f"{BASE}/{fname}")
        if sha256_exp and hashlib.sha256(data).hexdigest() != sha256_exp:
            raise RuntimeError(f"SHA256 mismatch for {fname}")
        dest.write_bytes(data)
PYEOF

# Configure reprepro
cat > "${REPO_DIR}/conf/distributions" <<EOF
Origin: Pardus-RISCV
Label: Pardus 25 Yirmibes RISC-V
Suite: yirmibes-riscv64
Codename: yirmibes-riscv64
Architectures: riscv64 source
Components: main contrib
Description: Community Pardus 25 (yirmibes) overlay repository for 64-bit RISC-V (riscv64)
SignWith: ${KEY_FPR}
EOF

# Reset reprepro db for deterministic clean publish
rm -rf "${REPO_DIR}/db" "${REPO_DIR}/dists" "${REPO_DIR}/pool"

# Determine which package names were rebuilt locally as riscv64 (e.g., base-files)
# so we do not duplicate/clash with arch:all versions of the same package name.
declare -A REBUILT_NAMES=()
if [[ -d "${LOCAL_DEBS}" ]]; then
  shopt -s nullglob
  for deb in "${LOCAL_DEBS}"/*.deb; do
    pname="$(dpkg-deb -f "${deb}" Package)"
    REBUILT_NAMES["${pname}"]=1
  done
  shopt -u nullglob
fi

echo "[*] Importing Pardus yirmibes/main Architecture: all packages..."
shopt -s nullglob
for deb in "${DL_DIR}/main"/*.deb; do
  pname="$(dpkg-deb -f "${deb}" Package)"
  if [[ -n "${REBUILT_NAMES[${pname}]:-}" ]]; then
    echo "  Skipping arch:all ${pname} (superseded by rebuilt riscv64 build)"
    continue
  fi
  reprepro -b "${REPO_DIR}" -C main includedeb yirmibes-riscv64 "${deb}" >/dev/null
done

echo "[*] Importing Pardus yirmibes/contrib Architecture: all packages..."
for deb in "${DL_DIR}/contrib"/*.deb; do
  reprepro -b "${REPO_DIR}" -C contrib includedeb yirmibes-riscv64 "${deb}" >/dev/null
done

if [[ -d "${LOCAL_DEBS}" ]]; then
  echo "[*] Importing locally rebuilt riscv64 packages from ${LOCAL_DEBS}..."
  for deb in "${LOCAL_DEBS}"/*.deb; do
    # Skip debug symbol packages to keep repo lightweight unless needed
    [[ "$(basename "${deb}")" == *-dbgsym_* ]] && continue
    echo "  + $(basename "${deb}")"
    reprepro -b "${REPO_DIR}" -C main includedeb yirmibes-riscv64 "${deb}" >/dev/null
  done
fi
shopt -u nullglob

echo "[+] GPG-signed yirmibes-riscv64 APT repository created at ${REPO_DIR}"
reprepro -b "${REPO_DIR}" list yirmibes-riscv64 | head -n 30
echo "    Total published packages: $(reprepro -b "${REPO_DIR}" list yirmibes-riscv64 | wc -l)"
