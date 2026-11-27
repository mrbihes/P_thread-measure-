#!/usr/bin/env bash
set -euo pipefail

INC_DIR="src/6"
SRC_LOCKS="src/6/locks.c"
SRC_BENCH="src/6/benchmark_lock_zoo.c"

BUILD_DIR="build/6"
RES_DIR="res/6"

BIN_PAUSE="$BUILD_DIR/benchmark_lock_zoo"
BIN_NOPAUSE="$BUILD_DIR/benchmark_lock_zoo_nopause"

ITERS_FILE="res/1/calibrated_iterations.txt"
W_FILE="res/2/w_calibration.txt"

VERIFY_FILE="$RES_DIR/correctness_results.txt"
BENCH_FILE="$RES_DIR/lock_zoo_results.txt"
PAUSE_CMP_FILE="$RES_DIR/pause_comparison.txt"
PERF_DIR="$RES_DIR/perf"
RUN_OUT_DIR="$RES_DIR/runs"
PERF_FILE="$RES_DIR/perf_results.txt"
CSV_FILE="$RES_DIR/lock_zoo_runs.csv"

mkdir -p "$BUILD_DIR" "$RES_DIR" "$PERF_DIR" "$RUN_OUT_DIR"

# Clean previous outputs of this script
rm -f "$BIN_PAUSE" "$BIN_NOPAUSE" "$VERIFY_FILE" "$BENCH_FILE" "$PAUSE_CMP_FILE" "$PERF_FILE"

echo -e "called 6_lock_zoo.sh \n"

### ==================  Read Iteration & W  ========================
if [[ ! -f "$ITERS_FILE" ]]; then
    echo "Error: $ITERS_FILE not found. Run 1_benchmark.sh first." >&2
    exit 1
fi

if [[ ! -f "$W_FILE" ]]; then
    echo "Error: $W_FILE not found. Run 2_find_w.sh first." >&2
    exit 1
fi

TOTAL_ITERS=$(grep -oE 'TOTAL_ITERS=[0-9]+' "$ITERS_FILE" | tail -n 1 | cut -d'=' -f2)
if [[ ! "$TOTAL_ITERS" =~ ^[0-9]+$ ]]; then
    echo "Error: Could not parse TOTAL_ITERS from $ITERS_FILE" >&2
    exit 1
fi

W_05=$(awk '$1 == "0.5" { print $3; exit }' "$W_FILE")
if [[ ! "$W_05" =~ ^[0-9]+$ ]]; then
    echo "Error: Could not parse W (F=0.5) from $W_FILE" >&2
    exit 1
fi

W_01=$(awk '$1 == "0.1" { print $3; exit }' "$W_FILE")
if [[ ! "$W_01" =~ ^[0-9]+$ ]]; then
    echo "Error: Could not parse W (F=0.1) from $W_FILE" >&2
    exit 1
fi

RUN_TIMEOUT="60s"
REPS=3
H=6
TWO_H=$((2 * H))
LOCKS=("TAS" "TTAS" "TTAS_BACKOFF" "TICKET" "MUTEX")
THREAD_COUNTS=(2 4 "$H" "$TWO_H")
F_TARGETS=("0.5" "0.1")
W_VALUES=("$W_05" "$W_01")

echo "Using fixed TOTAL_ITERS=$TOTAL_ITERS (from $ITERS_FILE), W(F=0.5)=$W_05, W(F=0.1)=$W_01 (from $W_FILE), H=$H, TIMEOUT=$RUN_TIMEOUT"

### ==================  Compile  ========================
echo "=== Compiling Lock Zoo (with -DUSE_PAUSE and without USE_PAUSE) ==="
gcc -std=c11 -O2 -pthread -I"$INC_DIR" -DUSE_PAUSE -o "$BIN_PAUSE" "$SRC_BENCH" "$SRC_LOCKS"
gcc -std=c11 -O2 -pthread -I"$INC_DIR" -o "$BIN_NOPAUSE" "$SRC_BENCH" "$SRC_LOCKS"

### ==================  Step 28: Correctness Verification  ========================
echo "=== Step 28: Verifying all 5 locks against serial reference (N=$H, W=$W_05) ==="
{
    echo "TOTAL_ITERS=$TOTAL_ITERS"
    echo "W=$W_05"
    echo "THREADS=$H"
    echo ""
    printf "%-14s %-16s %-16s %-20s %-20s %-22s %-10s\n" \
        "Lock" "Expected_total" "Actual_total" "Expected_hist_sum" "Actual_hist_sum" "Max_score" "Status"
} | tee "$VERIFY_FILE"

for L in "${LOCKS[@]}"; do
    set +e
    out=$(timeout "$RUN_TIMEOUT" "$BIN_PAUSE" "$L" "$TOTAL_ITERS" "$W_05" "$H" --verify)
    rc=$?
    set -e

    if [[ "$rc" -eq 124 ]]; then
        printf "%-14s %-16s %-16s %-20s %-20s %-22s %-10s\n" \
            "$L" "$TOTAL_ITERS" "N/A" "$((TOTAL_ITERS * 64))" "N/A" "N/A" "time_out" | tee -a "$VERIFY_FILE"
        echo "Error: Correctness verification timed out (>=60s) for lock $L. Aborting." >&2
        exit 1
    elif [[ "$rc" -ne 0 ]]; then
        echo "Error: Correctness verification failed for lock $L. Aborting." >&2
        exit 1
    fi

    read -r elapsed exp_tot act_tot exp_hist act_hist max_score status <<< "$out"
    printf "%-14s %-16s %-16s %-20s %-20s %-22s %-10s\n" \
        "$L" "$exp_tot" "$act_tot" "$exp_hist" "$act_hist" "$max_score" "$status" | tee -a "$VERIFY_FILE"
done

### ================== Benchmark + perf together ========================
# Probe counters before measuring; use software counters if hardware is unavailable.
PERF_PREFIX=()
EVENTS="task-clock,context-switches"
USE_PERF=0
export LC_ALL=C
if command -v perf >/dev/null 2>&1; then
    if perf stat -e "$EVENTS" true >/dev/null 2>&1; then
        USE_PERF=1
    elif command -v sudo >/dev/null 2>&1 && sudo -v && sudo perf stat -e "$EVENTS" true >/dev/null 2>&1; then
        USE_PERF=1
        PERF_PREFIX=(sudo)
    fi
    if [[ "$USE_PERF" -eq 1 ]] && "${PERF_PREFIX[@]}" perf stat -e "$EVENTS,cycles,instructions,cache-misses" true >/dev/null 2>&1; then
        EVENTS="$EVENTS,cycles,instructions,cache-misses"
    fi
fi
printf 'USE_PERF=%s\nEVENTS=%s\n' "$USE_PERF" "$EVENTS" > "$PERF_FILE"
echo 'lock,N,F,run,variant,time_s,expected_total,actual_total,expected_hist_sum,actual_hist_sum,max_score,status,ok' > "$CSV_FILE"
printf 'TOTAL_ITERS=%s\nTIMEOUT=%s\n' "$TOTAL_ITERS" "$RUN_TIMEOUT" > "$BENCH_FILE"
printf 'TTAS F=0.1 | TOTAL_ITERS=%s\n' "$TOTAL_ITERS" > "$PAUSE_CMP_FILE"
printf '%-14s %-6s %-6s %-5s %-12s %-16s %-16s %-20s %-20s %-12s\n' Lock N F Run Time_s Expected_total Actual_total Expected_hist_sum Actual_hist_sum Status >> "$BENCH_FILE"
printf '%-14s %-6s %-5s %-12s %-16s %-16s %-12s\n' Variant N Run Time_s Expected_total Actual_total Status >> "$PAUSE_CMP_FILE"

measure() {
    local L="$1" N="$2" F="$3" W="$4" variant="$5" r="$6" bin="$7"
    local tag="${L}_N${N}_F${F}_${variant}_r${r}"
    local log="$PERF_DIR/perf_${tag}.log" output="$RUN_OUT_DIR/run_${tag}.txt"
    local rc elapsed exp_tot act_tot exp_hist act_hist max_score status ok=0
    # Redirect perf stderr separately from benchmark stdout. Both belong to the SAME invocation.
    if [[ "$USE_PERF" -eq 1 ]]; then
        if timeout --kill-after=5s "$RUN_TIMEOUT" "${PERF_PREFIX[@]}" perf stat -e "$EVENTS" \
            "$bin" "$L" "$TOTAL_ITERS" "$W" "$N" --bench > "$output" 2> "$log"; then rc=0; else rc=$?; fi
    else
        echo 'perf unavailable; wall-clock only' > "$log"
        if timeout --kill-after=5s "$RUN_TIMEOUT" "$bin" "$L" "$TOTAL_ITERS" "$W" "$N" --bench > "$output" 2>> "$log"; then rc=0; else rc=$?; fi
    fi
    if [[ "$rc" -eq 124 || "$rc" -eq 137 ]]; then
        elapsed=timeout; exp_tot="$TOTAL_ITERS"; act_tot=N/A
        exp_hist=$((TOTAL_ITERS * 64)); act_hist=N/A; max_score=N/A; status=time_out
    elif [[ "$rc" -eq 0 || "$rc" -eq 2 ]] && read -r elapsed exp_tot act_tot exp_hist act_hist max_score status < "$output" && [[ "$status" == OK || "$status" == MISMATCH ]]; then
        if [[ "$rc" -eq 0 && "$status" == OK ]]; then ok=1; fi
    else
        elapsed=N/A; exp_tot="$TOTAL_ITERS"; act_tot=N/A
        exp_hist=$((TOTAL_ITERS * 64)); act_hist=N/A; max_score=N/A; status="error_$rc"
    fi
    printf '\nStatus: %s (exit=%s)\n' "$status" "$rc" >> "$log"
    printf '%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s\n' "$L" "$N" "$F" "$r" "$variant" "$elapsed" "$exp_tot" "$act_tot" "$exp_hist" "$act_hist" "$max_score" "$status" "$ok" >> "$CSV_FILE"
    printf '%s %s\n' "$tag" "$log" >> "$PERF_FILE"
    if [[ "$variant" == USE_PAUSE ]]; then
        printf '%-14s %-6s %-6s %-5s %-12s %-16s %-16s %-20s %-20s %-12s\n' "$L" "$N" "$F" "$r" "$elapsed" "$exp_tot" "$act_tot" "$exp_hist" "$act_hist" "$status" | tee -a "$BENCH_FILE"
    fi
    if [[ "$L" == TTAS && "$F" == 0.1 && ( "$N" == "$H" || "$N" == "$TWO_H" ) ]]; then
        printf '%-14s %-6s %-5s %-12s %-16s %-16s %-12s\n' "$variant" "$N" "$r" "$elapsed" "$exp_tot" "$act_tot" "$status" >> "$PAUSE_CMP_FILE"
    fi
}

for idx in "${!F_TARGETS[@]}"; do
    TARGET_F="${F_TARGETS[$idx]}"
    W="${W_VALUES[$idx]}"
    for L in "${LOCKS[@]}"; do
        for N in "${THREAD_COUNTS[@]}"; do
            for ((r=1; r<=REPS; r++)); do
                measure "$L" "$N" "$TARGET_F" "$W" USE_PAUSE "$r" "$BIN_PAUSE"
                if [[ "$L" == TTAS && "$TARGET_F" == 0.1 && ( "$N" == "$H" || "$N" == "$TWO_H" ) ]]; then
                    measure "$L" "$N" "$TARGET_F" "$W" NO_PAUSE "$r" "$BIN_NOPAUSE"
                fi
            done
        done
    done
done

echo "Correctness results saved to $VERIFY_FILE"
echo "Benchmark results saved to $BENCH_FILE"
echo "SPIN_HINT comparison saved to $PAUSE_CMP_FILE"
echo "Raw CSV saved to $CSV_FILE"
echo "Raw benchmark outputs saved in $RUN_OUT_DIR"
echo "Perf logs saved in $PERF_DIR"
