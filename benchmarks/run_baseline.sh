#!/bin/bash
# run_baseline.sh — run shared_array under vanilla CFS and record metrics
#
# Usage:  sudo bash run_baseline.sh
# Output: baseline_results.csv

set -euo pipefail

if [[ $EUID -ne 0 ]]; then
    echo "ERROR: run as root: sudo bash run_baseline.sh"
    exit 1
fi

BINARY=./shared_array
ARRAY_MB=256
DURATION=30
RUNS=5
OUT=baseline_results.csv

if [[ ! -x "$BINARY" ]]; then
    echo "ERROR: $BINARY not found. Run 'make bench' first."
    exit 1
fi

if [[ -r /sys/kernel/debug/sched_ext/state ]] && \
   grep -q 'enabled' /sys/kernel/debug/sched_ext/state 2>/dev/null; then
    echo "ERROR: a sched_ext scheduler is active. Stop it first."
    exit 1
fi

echo 'scheduler,threads,run,ctx_switches,cpu_migrations,page_faults,wall_sec' > "$OUT"

for THREADS in 2 4 8 16; do
    for RUN in $(seq 1 "$RUNS"); do
        echo "CFS | threads=$THREADS | run=$RUN"

        sync
        echo 3 > /proc/sys/vm/drop_caches

        # Run perf stat: -x, for CSV counters, capture full output including wall time
        PERF_OUT=$(perf stat -x, \
            -e context-switches,cpu-migrations,page-faults \
            "$BINARY" "$THREADS" "$ARRAY_MB" "$DURATION" 2>&1)

        # Field layout with -x,: value,unit,event,runtime_ns,pct,...
        CTX_SW=$(echo "$PERF_OUT" | awk -F, '$3 == "context-switches" { print $1 }')
        MIGRATE=$(echo "$PERF_OUT" | awk -F, '$3 == "cpu-migrations"   { print $1 }')
        FAULTS=$(echo  "$PERF_OUT" | awk -F, '$3 == "page-faults"      { print $1 }')

        # Wall time appears outside the CSV block: "X.XXXXXXXXX seconds time elapsed"
        WALL=$(echo "$PERF_OUT" | awk '/seconds time elapsed/ { print $1 }')

        CTX_SW=${CTX_SW:-0}
        MIGRATE=${MIGRATE:-0}
        FAULTS=${FAULTS:-0}
        WALL=${WALL:-0}

        echo "  ctx_switches=$CTX_SW  cpu_migrations=$MIGRATE  page_faults=$FAULTS  wall=${WALL}s"
        echo "CFS,$THREADS,$RUN,$CTX_SW,$MIGRATE,$FAULTS,$WALL" >> "$OUT"
    done
done

echo ""
echo "Baseline complete. Results in $OUT"
