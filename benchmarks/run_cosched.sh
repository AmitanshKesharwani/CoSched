#!/bin/bash
# run_cosched.sh — run shared_array under CoSched and record metrics
#
# Run AFTER run_baseline.sh with the same parameters.
# Usage:  sudo bash run_cosched.sh
# Output: cosched_results.csv

set -euo pipefail

if [[ $EUID -ne 0 ]]; then
    echo "ERROR: run as root: sudo bash run_cosched.sh"
    exit 1
fi

BINARY=./shared_array
ARRAY_MB=256
DURATION=30
RUNS=5
OUT=cosched_results.csv
LOADER=../cosched

if [[ ! -x "$BINARY" ]]; then
    echo "ERROR: $BINARY not found. Run 'make bench' first."
    exit 1
fi

if [[ ! -x "$LOADER" ]]; then
    echo "ERROR: $LOADER not found. Run 'make' first."
    exit 1
fi

# Wait for sched_ext to reach a given state.
# Strategy: loader alive after attach window = success (sched_ext/state
# file only appears on some kernel configs; process liveness is reliable).
wait_for_attach() {
    local pid=$1 timeout=10 waited=0
    while [[ $waited -lt $timeout ]]; do
        # Primary check: debugfs state file
        if [[ -r /sys/kernel/debug/sched_ext/state ]] && \
           grep -q 'enabled' /sys/kernel/debug/sched_ext/state 2>/dev/null; then
            return 0
        fi
        # Fallback: if process died it failed; if alive assume attached
        if ! kill -0 "$pid" 2>/dev/null; then
            return 1   # died = failed to attach
        fi
        sleep 1; waited=$((waited+1))
    done
    # Timed out but process still alive → assume attached
    kill -0 "$pid" 2>/dev/null && return 0 || return 1
}

wait_for_detach() {
    local pid=$1 timeout=10 waited=0
    while [[ $waited -lt $timeout ]]; do
        if ! kill -0 "$pid" 2>/dev/null; then
            sleep 1; return 0   # process gone, give kernel 1s to restore CFS
        fi
        sleep 1; waited=$((waited+1))
    done
    return 0   # best-effort
}

echo 'scheduler,threads,run,ctx_switches,cpu_migrations,page_faults,wall_sec' > "$OUT"

for THREADS in 2 4 8 16; do
    for RUN in $(seq 1 "$RUNS"); do
        echo "CoSched | threads=$THREADS | run=$RUN"

        # Start CoSched loader (already root, no sudo needed)
        "$LOADER" > /tmp/cosched_loader.log 2>&1 &
        LOADER_PID=$!

        if ! wait_for_attach "$LOADER_PID"; then
            echo "ERROR: CoSched failed to attach. Loader output:"
            cat /tmp/cosched_loader.log
            echo "Kernel messages:"
            dmesg | tail -15
            kill "$LOADER_PID" 2>/dev/null || true
            exit 1
        fi
        echo "  [attached pid=$LOADER_PID]"

        sync
        echo 3 > /proc/sys/vm/drop_caches

        PERF_OUT=$(perf stat -x, \
            -e context-switches,cpu-migrations,page-faults \
            "$BINARY" "$THREADS" "$ARRAY_MB" "$DURATION" 2>&1)

        CTX_SW=$(echo "$PERF_OUT" | awk -F, '$3 == "context-switches" { print $1 }')
        MIGRATE=$(echo "$PERF_OUT" | awk -F, '$3 == "cpu-migrations"   { print $1 }')
        FAULTS=$(echo  "$PERF_OUT" | awk -F, '$3 == "page-faults"      { print $1 }')
        WALL=$(echo    "$PERF_OUT" | awk '/seconds time elapsed/        { print $1 }')

        CTX_SW=${CTX_SW:-0}
        MIGRATE=${MIGRATE:-0}
        FAULTS=${FAULTS:-0}
        WALL=${WALL:-0}

        echo "  ctx_switches=$CTX_SW  cpu_migrations=$MIGRATE  page_faults=$FAULTS  wall=${WALL}s"
        echo "CoSched,$THREADS,$RUN,$CTX_SW,$MIGRATE,$FAULTS,$WALL" >> "$OUT"

        # Stop CoSched, restore CFS
        kill "$LOADER_PID" 2>/dev/null || true
        wait_for_detach "$LOADER_PID"
        echo "  [detached, CFS restored]"
    done
done

echo ""
echo "CoSched experiments complete. Results in $OUT"
