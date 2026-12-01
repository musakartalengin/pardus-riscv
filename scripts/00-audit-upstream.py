#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""
00-audit-upstream.py
Live audit of Pardus 25 (yirmibes) and Debian 13 (trixie) riscv64 repositories.
Verifies:
  1. Published architectures on depo.pardus.org.tr and deb.debian.org
  2. Availability of all rebuild-list source packages in Pardus deb-src
  3. 100% availability of every package listed in configs/packages/profile-*.list
     plus full transitive dependency closure of Pardus desktop metapackages.
"""

from __future__ import annotations

import gzip
import http.client
import json
import pathlib
import re
import sys
import time
import urllib.error
import urllib.request
from collections import defaultdict

ROOT = pathlib.Path(__file__).resolve().parent.parent
PKG_DIR = ROOT / "configs" / "packages"

PARDUS_BASE = "http://depo.pardus.org.tr/pardus/dists/yirmibes"
DEBIAN_BASE = "http://deb.debian.org/debian/dists/trixie"


def fetch(url: str, timeout: int = 30, retries: int = 6) -> bytes:
    last_err: Exception | None = None
    for attempt in range(1, retries + 1):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "pardus-riscv-audit/1.0"})
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                return resp.read()
        except (urllib.error.HTTPError, urllib.error.URLError, http.client.HTTPException, OSError) as err:
            last_err = err
            if attempt < retries:
                wait = attempt * 5
                print(f"  [retry {attempt}/{retries}] {url} -> {err} (waiting {wait}s)", file=sys.stderr)
                time.sleep(wait)
    raise RuntimeError(f"Failed to fetch {url} after {retries} attempts: {last_err}")


def ver_key(v: str) -> list:
    return [int(tok) if tok.isdigit() else tok for tok in re.split(r"(\d+)", v)]


def parse_packages(gz_bytes: bytes) -> dict[str, dict[str, str]]:
    text = gzip.decompress(gz_bytes).decode("utf-8", "ignore")
    pkgs: dict[str, dict[str, str]] = {}
    cur: dict[str, str] = {}
    last_key: str | None = None
    for line in text.splitlines():
        if not line.strip():
            if "Package" in cur:
                name = cur["Package"]
                if name not in pkgs or ver_key(cur.get("Version", "")) > ver_key(pkgs[name].get("Version", "")):
                    pkgs[name] = cur
            cur = {}
            last_key = None
            continue
        if line[0] in (" ", "\t") and last_key:
            cur[last_key] += " " + line.strip()
        elif ":" in line:
            k, v = line.split(":", 1)
            cur[k.strip()] = v.strip()
            last_key = k.strip()
    if "Package" in cur:
        name = cur["Package"]
        if name not in pkgs or ver_key(cur.get("Version", "")) > ver_key(pkgs[name].get("Version", "")):
            pkgs[name] = cur
    return pkgs


def read_list(path: pathlib.Path) -> list[str]:
    items = []
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if line and not line.startswith("#"):
            items.append(line)
    return items


def main() -> int:
    print("[1/5] Checking Release headers...")
    pardus_rel = fetch(f"{PARDUS_BASE}/Release").decode("utf-8", "ignore")
    debian_rel = fetch(f"{DEBIAN_BASE}/Release").decode("utf-8", "ignore")

    def extract(rel: str, key: str) -> str:
        for line in rel.splitlines():
            if line.startswith(f"{key}:"):
                return line.split(":", 1)[1].strip()
        return ""

    p_archs = extract(pardus_rel, "Architectures")
    d_archs = extract(debian_rel, "Architectures")
    d_ver = extract(debian_rel, "Version")
    print(f"  Pardus yirmibes Architectures : {p_archs}")
    print(f"  Debian trixie ({d_ver}) Architectures : {d_archs}")
    if "riscv64" not in d_archs.split():
        print("ERROR: riscv64 missing from upstream Debian trixie!", file=sys.stderr)
        return 1

    print("[2/5] Fetching Pardus yirmibes main/contrib indices and deb-src...")
    y_main = parse_packages(fetch(f"{PARDUS_BASE}/main/binary-amd64/Packages.gz"))
    y_contrib = parse_packages(fetch(f"{PARDUS_BASE}/contrib/binary-amd64/Packages.gz"))
    y_src_txt = gzip.decompress(fetch(f"{PARDUS_BASE}/main/source/Sources.gz")).decode("utf-8", "ignore")
    y_sources = set(re.findall(r"^Package:\s*(\S+)", y_src_txt, re.M))

    y_all = {k: v for k, v in y_main.items() if v.get("Architecture") == "all"}
    y_contrib_all = {k: v for k, v in y_contrib.items() if v.get("Architecture") == "all"}
    print(f"  yirmibes/main unique packages   : {len(y_main)} (arch:all={len(y_all)})")
    print(f"  yirmibes/main source packages   : {len(y_sources)}")

    print("[3/5] Fetching Debian Trixie riscv64 indices...")
    t_main = parse_packages(fetch(f"{DEBIAN_BASE}/main/binary-riscv64/Packages.gz"))
    t_contrib = parse_packages(fetch(f"{DEBIAN_BASE}/contrib/binary-riscv64/Packages.gz"))
    t_nf = parse_packages(fetch(f"{DEBIAN_BASE}/non-free/binary-riscv64/Packages.gz"))
    t_nff = parse_packages(fetch(f"{DEBIAN_BASE}/non-free-firmware/binary-riscv64/Packages.gz"))
    print(f"  Debian trixie main/riscv64 pkgs : {len(t_main)}")

    avail: dict[str, dict[str, str]] = {}
    provides: set[str] = set()
    for repo in (t_main, t_contrib, t_nf, t_nff, y_contrib_all, y_all):
        for name, meta in repo.items():
            avail[name] = meta
            if "Provides" in meta:
                for p in meta["Provides"].split(","):
                    provides.add(p.strip().split()[0].split(":")[0])

    print("[4/5] Verifying rebuild source package lists against Pardus deb-src...")
    failed = False
    for lst in sorted(PKG_DIR.glob("rebuild-*.list")):
        srcs = read_list(lst)
        missing = [s for s in srcs if s not in y_sources]
        status = "OK" if not missing else f"MISSING: {missing}"
        print(f"  {lst.name:22s} ({len(srcs):2d} sources): {status}")
        if missing:
            failed = True

    print("[5/5] Verifying profile package lists and transitive dependency closure...")
    for lst in sorted(PKG_DIR.glob("profile-*.list")):
        pkgs = read_list(lst)
        missing_direct = [p for p in pkgs if p not in avail and p not in provides]
        visited: set[str] = set()
        missing_trans: dict[str, list[str]] = defaultdict(list)
        queue = [p for p in pkgs if p in avail]
        while queue:
            pkg = queue.pop(0)
            if pkg in visited:
                continue
            visited.add(pkg)
            meta = avail[pkg]
            for field in ("Pre-Depends", "Depends"):
                val = meta.get(field, "")
                if not val:
                    continue
                for group in val.split(","):
                    alts = [a.strip().split()[0].split(":")[0] for a in group.split("|") if a.strip()]
                    hit = next((a for a in alts if a in avail or a in provides), None)
                    if hit:
                        if hit in avail and hit not in visited:
                            queue.append(hit)
                    else:
                        missing_trans[pkg].append(" | ".join(alts))
        print(
            f"  {lst.name:22s}: direct={len(pkgs)}, resolved={len(visited)}, "
            f"missing_direct={len(missing_direct)}, missing_transitive={len(missing_trans)}"
        )
        if missing_direct:
            print(f"    MISSING DIRECT: {missing_direct}")
            failed = True
        if missing_trans:
            for k, v in sorted(missing_trans.items()):
                print(f"    MISSING TRANSITIVE: {k} -> {v}")
            failed = True

    summary = {
        "pardus_architectures": p_archs.split(),
        "debian_trixie_version": d_ver,
        "debian_riscv64_main_packages": len(t_main),
        "pardus_yirmibes_main_arch_all": len(y_all),
        "pardus_yirmibes_main_sources": len(y_sources),
        "audit_passed": not failed,
    }
    out_dir = ROOT / "build"
    out_dir.mkdir(exist_ok=True)
    report_path = out_dir / "upstream-audit.json"
    report_path.write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
    print(f"\nAudit report written to {report_path}")
    return 1 if failed else 0


if __name__ == "__main__":
    raise SystemExit(main())
