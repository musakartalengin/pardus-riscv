#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# deep-test-suite.sh
# Runs multi-layer functional, security, kernel/RVWMO atomic, stress, benchmark,
# and Pardus desktop verification tests INSIDE a booted native riscv64 Pardus 25 guest.
#
# Usage:
#   sudo /usr/local/bin/pardus-riscv-deep-test [--mode server|xfce]

set -uo pipefail
export LC_ALL=C

MODE="server"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --mode) MODE="${2:-server}"; shift 2 ;;
    *) shift ;;
  esac
done

REPORT_TXT="/tmp/pardus-deep-test-report.txt"
REPORT_JSON="/tmp/pardus-deep-test-report.json"
: > "${REPORT_TXT}"

PASS=0
FAIL=0
WARN=0
RESULTS_LINES=()

log() {
  echo "$*" | tee -a "${REPORT_TXT}"
}

rec_pass() {
  PASS=$((PASS + 1))
  RESULTS_LINES+=("PASS|$1|$2")
  log "[PASS] $1 :: $2"
}

rec_fail() {
  FAIL=$((FAIL + 1))
  RESULTS_LINES+=("FAIL|$1|$2")
  log "[FAIL] $1 :: $2"
}

rec_warn() {
  WARN=$((WARN + 1))
  RESULTS_LINES+=("WARN|$1|$2")
  log "[WARN] $1 :: $2"
}

log "========================================================================"
log "  PARDUS 25 (yirmibes) RISC-V DEEP VERIFICATION & BENCHMARK SUITE"
log "  Mode: ${MODE} | UTC: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
log "========================================================================"

# ------------------------------------------------------------------------
# LAYER 1: Identity, Locale, Timezone, Boot Timing, Systemd Health
# ------------------------------------------------------------------------
log ""
log "--- [Layer 1] Identity, Locale, Timezone & Systemd ---"
if [[ "$(uname -m)" == "riscv64" && "$(dpkg --print-architecture)" == "riscv64" ]]; then
  rec_pass "L1.arch" "uname=$(uname -m), dpkg=$(dpkg --print-architecture)"
else
  rec_fail "L1.arch" "uname=$(uname -m), dpkg=$(dpkg --print-architecture)"
fi

if grep -q '^ID=pardus$' /etc/os-release && grep -q '^VERSION_CODENAME=yirmibes$' /etc/os-release; then
  rec_pass "L1.os-release" "$(grep '^PRETTY_NAME=' /etc/os-release)"
else
  rec_fail "L1.os-release" "Missing ID=pardus or VERSION_CODENAME=yirmibes"
fi

if locale -a 2>/dev/null | grep -qi 'tr_TR\.utf8'; then
  rec_pass "L1.locale-tr" "tr_TR.utf8 installed"
else
  rec_fail "L1.locale-tr" "tr_TR.utf8 missing"
fi

if [[ "$(cat /etc/timezone 2>/dev/null || true)" == "Europe/Istanbul" ]]; then
  rec_pass "L1.timezone" "Europe/Istanbul"
else
  rec_warn "L1.timezone" "got $(cat /etc/timezone 2>/dev/null || echo unknown)"
fi

FAILED_UNITS="$(systemctl --failed --no-legend --plain 2>/dev/null | awk '{print $1}' | tr '\n' ' ' | xargs || true)"
if [[ -z "${FAILED_UNITS}" ]]; then
  rec_pass "L1.systemd-failed" "0 failed units"
else
  rec_fail "L1.systemd-failed" "failed units: ${FAILED_UNITS}"
fi

BOOT_TIME="$(systemd-analyze 2>/dev/null | head -n 1 || echo 'unavailable')"
log "  Boot timing: ${BOOT_TIME}"

# ------------------------------------------------------------------------
# LAYER 2: Live Networking & APT Package Installation Test
# ------------------------------------------------------------------------
log ""
log "--- [Layer 2] Live Network & APT Ecosystem Test ---"
if apt-get -o Acquire::Retries=3 update >/tmp/apt-update.log 2>&1; then
  rec_pass "L2.apt-update" "Live Debian 13 Trixie riscv64 APT metadata refreshed"
else
  rec_warn "L2.apt-update" "apt-get update returned non-zero (check offline/local repo URI)"
  tail -n 10 /tmp/apt-update.log | tee -a "${REPORT_TXT}" || true
fi

TEST_PKGS=(gcc libc6-dev stress-ng sysbench checksec zstd openssl)
MISSING_TOOLS=()
for p in "${TEST_PKGS[@]}"; do
  if ! dpkg-query -W -f='${Status}\n' "${p}" 2>/dev/null | grep -q "install ok installed"; then
    MISSING_TOOLS+=("${p}")
  fi
done
if [[ ${#MISSING_TOOLS[@]} -gt 0 ]]; then
  log "  Installing riscv64 test suite packages via live APT: ${MISSING_TOOLS[*]}"
  if DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "${MISSING_TOOLS[@]}" >/tmp/apt-install.log 2>&1; then
    rec_pass "L2.apt-install" "Installed ${#MISSING_TOOLS[@]} native riscv64 packages live"
  else
    rec_fail "L2.apt-install" "Failed installing test packages: ${MISSING_TOOLS[*]}"
    tail -n 15 /tmp/apt-install.log | tee -a "${REPORT_TXT}" || true
  fi
else
  rec_pass "L2.apt-install" "All test packages already present"
fi

# ------------------------------------------------------------------------
# LAYER 3: ELF Architecture & Binary Security Hardening (checksec)
# ------------------------------------------------------------------------
log ""
log "--- [Layer 3] ELF64 RISC-V & Binary Hardening Audit ---"
ELF_TARGETS=(/bin/bash /usr/bin/python3 /usr/sbin/sshd /usr/bin/dpkg)
[[ -x /usr/sbin/ipwatchd ]] && ELF_TARGETS+=(/usr/sbin/ipwatchd)
[[ -x /usr/bin/pardus-pen ]] && ELF_TARGETS+=(/usr/bin/pardus-pen)

ELF_OK=1
for bin in "${ELF_TARGETS[@]}"; do
  [[ -x "${bin}" ]] || continue
  hdr="$(readelf -h "${bin}" 2>/dev/null || true)"
  if ! grep -Eq 'Class:[[:space:]]+ELF64' <<< "${hdr}" || ! grep -Eq 'Machine:[[:space:]]+RISC-V' <<< "${hdr}"; then
    rec_fail "L3.elf-${bin}" "Not ELF64 RISC-V"
    ELF_OK=0
  fi
  if command -v checksec >/dev/null 2>&1; then
    cs="$(checksec --file="${bin}" 2>/dev/null | sed 's/\x1b\[[0-9;]*m//g' | grep -E 'RELRO|PIE|Canary|NX' | tail -n 1 | xargs || true)"
    log "  checksec ${bin}: ${cs}"
  fi
done
if [[ ${ELF_OK} -eq 1 ]]; then
  rec_pass "L3.elf-audit" "All ${#ELF_TARGETS[@]} inspected binaries are native ELF64 RISC-V"
fi

# ------------------------------------------------------------------------
# LAYER 4: Native C Compilation, RVWMO Atomics, IEEE-754 F/D, Sv39 MMU, IPC, Signals
# ------------------------------------------------------------------------
log ""
log "--- [Layer 4] Native RISC-V C Compilation, RVWMO Atomics, MMU, FP & IPC ---"
if command -v gcc >/dev/null 2>&1; then
  cat > /tmp/riscv_isa_test.c <<'CEOF'
#include <assert.h>
#include <math.h>
#include <pthread.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/wait.h>
#include <unistd.h>

#define THREADS 4
#define ITERS 200000
static atomic_uint_fast64_t g_counter = 0;
static volatile sig_atomic_t g_sig_seen = 0;

static void *worker(void *arg) {
    (void)arg;
    for (int i = 0; i < ITERS; i++) {
        atomic_fetch_add_explicit(&g_counter, 1, memory_order_acq_rel);
    }
    return NULL;
}

static void on_sigusr1(int sig) {
    (void)sig;
    g_sig_seen = 1;
}

int main(void) {
    /* 1. Architecture compile-time macro check */
#if !defined(__riscv) || (__riscv_xlen != 64)
#error "Expected 64-bit RISC-V compiler target!"
#endif

    /* 2. RVWMO multi-threaded atomic increment (A extension) */
    pthread_t th[THREADS];
    for (int i = 0; i < THREADS; i++) assert(pthread_create(&th[i], NULL, worker, NULL) == 0);
    for (int i = 0; i < THREADS; i++) assert(pthread_join(th[i], NULL) == 0);
    uint64_t got = atomic_load(&g_counter);
    assert(got == (uint64_t)THREADS * ITERS);

    /* 3. Double-precision IEEE-754 floating point (F/D extensions) */
    volatile double a = 3.14159265358979323846;
    volatile double b = sin(a / 6.0);
    assert(fabs(b - 0.5) < 1e-12);

    /* 4. MMU mmap + mprotect page protection (Sv39/Sv48) */
    long ps = sysconf(_SC_PAGESIZE);
    char *pg = mmap(NULL, (size_t)ps, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    assert(pg != MAP_FAILED);
    strcpy(pg, "PARDUS25-RISCV64-MMU-OK");
    assert(mprotect(pg, (size_t)ps, PROT_READ) == 0);
    assert(strcmp(pg, "PARDUS25-RISCV64-MMU-OK") == 0);
    assert(munmap(pg, (size_t)ps) == 0);

    /* 5. Signal delivery */
    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = on_sigusr1;
    assert(sigaction(SIGUSR1, &sa, NULL) == 0);
    assert(raise(SIGUSR1) == 0);
    assert(g_sig_seen == 1);

    /* 6. fork + pipe + waitpid IPC */
    int fds[2];
    assert(pipe(fds) == 0);
    pid_t pid = fork();
    assert(pid >= 0);
    if (pid == 0) {
        close(fds[0]);
        const char *msg = "IPC_OK";
        assert(write(fds[1], msg, 6) == 6);
        close(fds[1]);
        _exit(0);
    }
    close(fds[1]);
    char rbuf[16] = {0};
    assert(read(fds[0], rbuf, 6) == 6);
    close(fds[0]);
    int st = 0;
    assert(waitpid(pid, &st, 0) == pid && WIFEXITED(st) && WEXITSTATUS(st) == 0);
    assert(strcmp(rbuf, "IPC_OK") == 0);

    printf("RISCV_NATIVE_C_TESTS_OK atomics=%llu fp=%.12f page=%ld\n",
           (unsigned long long)got, b, ps);
    return 0;
}
CEOF
  if gcc -O2 -Wall -Wextra /tmp/riscv_isa_test.c -o /tmp/riscv_isa_test -pthread -lm >/tmp/gcc-test.log 2>&1; then
    out_c="$(/tmp/riscv_isa_test 2>&1 || true)"
    if grep -q 'RISCV_NATIVE_C_TESTS_OK' <<< "${out_c}"; then
      rec_pass "L4.native-c-isa" "${out_c}"
    else
      rec_fail "L4.native-c-isa" "Execution failed: ${out_c}"
    fi
  else
    rec_fail "L4.native-c-isa" "Native gcc compilation failed: $(cat /tmp/gcc-test.log)"
  fi
else
  rec_warn "L4.native-c-isa" "gcc unavailable"
fi

# ------------------------------------------------------------------------
# LAYER 5: Kernel Stress (stress-ng --verify) & Performance Benchmarks
# ------------------------------------------------------------------------
log ""
log "--- [Layer 5] Kernel Stress (stress-ng) & Performance Benchmarks ---"
if command -v stress-ng >/dev/null 2>&1; then
  if stress-ng --cpu 2 --vm 1 --vm-bytes 128M --atomic 2 --pipe 2 --fork 2 --verify --timeout 20s --metrics-brief >/tmp/stress-ng.log 2>&1; then
    rec_pass "L5.stress-ng" "20s verified CPU/VM/atomic/pipe/fork stress passed (0 errors)"
    tail -n 10 /tmp/stress-ng.log | tee -a "${REPORT_TXT}"
  else
    rec_fail "L5.stress-ng" "stress-ng exited non-zero"
    tail -n 15 /tmp/stress-ng.log | tee -a "${REPORT_TXT}" || true
  fi
else
  rec_warn "L5.stress-ng" "stress-ng unavailable"
fi

if command -v sysbench >/dev/null 2>&1; then
  sb_cpu="$(sysbench cpu --threads=2 --cpu-max-prime=5000 --time=5 run 2>/dev/null | grep 'events per second:' | xargs || true)"
  sb_mem="$(sysbench memory --threads=2 --memory-total-size=256M run 2>/dev/null | grep 'MiB/sec' | xargs || true)"
  rec_pass "L5.sysbench" "CPU(${sb_cpu:-n/a}) | MEM(${sb_mem:-n/a})"
fi

if command -v openssl >/dev/null 2>&1; then
  ossl="$(openssl speed -seconds 3 sha256 2>/dev/null | tail -n 2 | tr '\n' ' ' | xargs || true)"
  rec_pass "L5.openssl-sha256" "${ossl:-completed}"
fi

# ------------------------------------------------------------------------
# LAYER 6: XFCE 4.20 Desktop & Pardus Native Apps Verification
# ------------------------------------------------------------------------
if [[ "${MODE}" == "xfce" ]]; then
  log ""
  log "--- [Layer 6] Pardus 25 XFCE 4.20 Desktop & Native Apps ---"

  # Wait up to 45s for lightdm to settle
  for _ in $(seq 1 15); do
    if systemctl is-active --quiet lightdm.service; then
      break
    fi
    sleep 3
  done
  if systemctl is-active --quiet lightdm.service; then
    rec_pass "L6.lightdm" "lightdm.service is active (running)"
  else
    rec_fail "L6.lightdm" "lightdm.service state=$(systemctl is-active lightdm.service 2>/dev/null || true)"
  fi

  # Verify our RISC-V patch inside pardus-about ComputerManager
  pa_out="$(python3 -c "
import sys
sys.path.insert(0, '/usr/share/pardus/pardus-about/src')
from util.ComputerManager import ComputerManager
cm = ComputerManager()
info = cm.prepare_cpu_info()
assert info.get('name'), f'empty cpu name: {info}'
assert info.get('core_count', 0) >= 1, f'bad core_count: {info}'
assert info.get('thread_count', 0) >= 1, f'bad thread_count: {info}'
print(info)
" 2>&1 || true)"
  if grep -q "'vendor':" <<< "${pa_out}" && ! grep -qi 'Traceback' <<< "${pa_out}"; then
    rec_pass "L6.pardus-about-riscv" "${pa_out}"
  else
    rec_fail "L6.pardus-about-riscv" "${pa_out}"
  fi

  # Verify python-apt recognizes Pardus yirmibes templates
  pyapt_out="$(python3 -c "
import apt_pkg, aptsources.distro
apt_pkg.init()
d = aptsources.distro.get_distro()
print(f'id={d.id} codename={d.codename} release={d.release}')
assert d.id.lower() in ('pardus', 'debian'), d.id
" 2>&1 || true)"
  if grep -q 'id=' <<< "${pyapt_out}" && ! grep -qi 'Traceback' <<< "${pyapt_out}"; then
    rec_pass "L6.python3-apt-distro" "${pyapt_out}"
  else
    rec_fail "L6.python3-apt-distro" "${pyapt_out}"
  fi

  # Verify key Pardus GUI binaries & Firefox ESR exist and resolve shared libs cleanly
  for app in pardus-about pardus-software pardus-update pardus-xfce-tweaks pardus-package-installer firefox-esr; do
    if command -v "${app}" >/dev/null 2>&1; then
      rec_pass "L6.app-present-${app}" "$(command -v "${app}")"
    else
      rec_fail "L6.app-present-${app}" "command not found"
    fi
  done

  if command -v pardus-pen >/dev/null 2>&1; then
    missing_libs="$(ldd "$(command -v pardus-pen)" 2>&1 | grep 'not found' || true)"
    if [[ -z "${missing_libs}" ]]; then
      rec_pass "L6.pardus-pen-elf" "Native Qt6 riscv64 ELF links cleanly (0 missing libs)"
    else
      rec_fail "L6.pardus-pen-elf" "Missing shared libs: ${missing_libs}"
    fi
  fi

  ff_ver="$(firefox-esr --version 2>/dev/null || true)"
  if [[ -n "${ff_ver}" ]]; then
    rec_pass "L6.firefox-esr" "${ff_ver}"
  else
    rec_warn "L6.firefox-esr" "firefox-esr --version returned empty"
  fi
fi

# Emit machine-readable JSON summary
python3 - "${REPORT_JSON}" "${MODE}" "${PASS}" "${FAIL}" "${WARN}" "${BOOT_TIME}" "${RESULTS_LINES[@]}" <<'PYEOF'
import json, pathlib, platform, sys
out_path, mode, p, f, w, boot_time = sys.argv[1:7]
entries = []
for row in sys.argv[7:]:
    status, name, detail = row.split("|", 2)
    entries.append({"status": status, "test": name, "detail": detail})
payload = {
    "mode": mode,
    "arch": platform.machine(),
    "kernel": platform.release(),
    "boot_time": boot_time,
    "summary": {"pass": int(p), "fail": int(f), "warn": int(w)},
    "tests": entries,
}
pathlib.Path(out_path).write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")
PYEOF

log ""
log "========================================================================"
log "  DEEP SUITE SUMMARY: PASS=${PASS}  FAIL=${FAIL}  WARN=${WARN}"
log "========================================================================"

[[ ${FAIL} -eq 0 ]]
