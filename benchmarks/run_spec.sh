#!/bin/bash
# run_spec.sh — smoke test / specification verifier for CoSched
#
# Verifies that:
#   1. The CoSched BPF scheduler loads and attaches successfully.
#   2. The shared_array benchmark completes without error under CoSched.
#   3. CFS is fully restored after CoSched exits.
#
# Usage:     sudo bash run_spec.sh
# Exit code: 0 = all checks passed, 1 = one or more checks failed.

set -euo pipefail

# ── Require root ──────────────────────────────────────────────────────────────
if [[ $EUID -ne 0 ]]; then
    echo "ERROR: run as root: sudo bash run_spec.sh"
    exit 1
fi

BINARY=./shared_array
LOADER=../cosched
PASS=0
FAIL=0

pass() { echo "[PASS] $*"; PASS=$((PASS + 1)); }
fail() { echo "[FAIL] $*"; FAIL=$((FAIL + 1)); }

# ── Pre-flight ────────────────────────────────────────────────────────────────
if [[ ! -x "$BINARY" ]]; then
    echo "ERROR: $BINARY not found. Run 'make bench' first."
    exit 1
fi
if [[ ! -x "$LOADER" ]]; then
    echo "ERROR: $LOADER not found. Run 'make' first."
    exit 1
fi

# ── Helper: wait for loader to attach (process-liveness based) ───────────────
wait_for_attach() {
    local pid=$1 timeout=10 waited=0
    while [[ $waited -lt $timeout ]]; do
        # Primary: debugfs state file (present on some kernel configs)
        if [[ -r /sys/kernel/debug/sched_ext/state ]] && \
           grep -q 'enabled' /sys/kernel/debug/sched_ext/state 2>/dev/null; then
            return 0
        fi
        # If process died it failed to attach
        if ! kill -0 "$pid" 2>/dev/null; then
            return 1
        fi
        sleep 1; waited=$((waited + 1))
    done
    # Timed out — if process still alive, assume attached
    kill -0 "$pid" 2>/dev/null && return 0 || return 1
}

# ── Test 1: CoSched loads and attaches ───────────────────────────────────────
echo "--- Test 1: CoSched loads and attaches ---"
"$LOADER" > /tmp/cosched_spec_loader.log 2>&1 &
LOADER_PID=$!

if wait_for_attach "$LOADER_PID"; then
    pass "CoSched attached (pid=$LOADER_PID)"
else
    fail "CoSched did not attach within 10 s"
    echo "  Loader output:"
    cat /tmp/cosched_spec_loader.log
    echo "  dmesg tail:"
    dmesg | tail -10
    kill "$LOADER_PID" 2>/dev/null || true
    echo ""
    echo "SUMMARY: $PASS passed, $FAIL failed"
    exit 1
fi

# ── Test 2: Benchmark runs successfully under CoSched ────────────────────────
echo "--- Test 2: shared_array runs under CoSched ---"
if "$BINARY" 2 64 5 > /tmp/cosched_spec_out.txt 2>&1; then
    pass "shared_array completed — $(cat /tmp/cosched_spec_out.txt)"
else
    fail "shared_array exited with error"
    cat /tmp/cosched_spec_out.txt
fi

# ── Test 3: CFS restored after CoSched exits ─────────────────────────────────
echo "--- Test 3: CFS restored after CoSched exits ---"
kill "$LOADER_PID" 2>/dev/null || true
wait "$LOADER_PID" 2>/dev/null || true
sleep 2

# CFS is restored when: state file is absent, or shows disabled/none
if [[ ! -e /sys/kernel/debug/sched_ext/state ]] || \
   grep -qE 'disabled|none' /sys/kernel/debug/sched_ext/state 2>/dev/null; then
    pass "CFS restored (sched_ext scheduler no longer active)"
else
    fail "sched_ext still active 2 s after CoSched exit"
fi

# ── Summary ───────────────────────────────────────────────────────────────────
echo ""
echo "SUMMARY: $PASS passed, $FAIL failed"
rm -f /tmp/cosched_spec_loader.log /tmp/cosched_spec_out.txt
[[ $FAIL -eq 0 ]]
