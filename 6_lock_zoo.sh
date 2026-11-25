#!/usr/bin/env bash
set -euo pipefail

INC_DIR="rc/6/locks.h"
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
PERF_FILE="$RES_DIR/perf_results.txt"

mkdir -p "$BUILD_DIR" "$RES_DIR"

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
H=6
TWO_H=$((2 * H))
LOCKS=("TAS" "TTAS" "TTAS_BACKOFF" "TICKET" "MUTEX")
THREAD_COUNTS=(2 4 "$H" "$TWO_H")
F_TARGETS=("0.5" "0.1")
W_VALUES=("$W_05" "$W_01")

echo "Using fixed TOTAL_ITERS=$TOTAL_ITERS (from $ITERS_FILE), W(F=0.5)=$W_05, W(F=0.1)=$W_01 (from $W_FILE), H=$H"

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

    

    if ! out=$("$BIN_PAUSE" "$L" "$TOTAL_ITERS" "$W_05" "$H" --verify); then
        echo "Error: Correctness verification failed for lock $L. Aborting." >&2
        exit 1
    fi
    read -r elapsed exp_tot act_tot exp_hist act_hist max_score status <<< "$out"
    printf "%-14s %-16s %-16s %-20s %-20s %-22s %-10s\n" \
        "$L" "$exp_tot" "$act_tot" "$exp_hist" "$act_hist" "$max_score" "$status" | tee -a "$VERIFY_FILE"
done

### ==================  Main Benchmark (-DUSE_PAUSE)  ========================
echo ""
echo "=== Running Lock Zoo Benchmark (-DUSE_PAUSE, N = ${THREAD_COUNTS[*]}) ==="
{
    echo "TOTAL_ITERS=$TOTAL_ITERS"
    echo "W_F0.5=$W_05"
    echo "W_F0.1=$W_01"
    echo "FLAGS=-O2 -DUSE_PAUSE"
} > "$BENCH_FILE"

for idx in "${!F_TARGETS[@]}"; do
    TARGET_F="${F_TARGETS[$idx]}"
    W="${W_VALUES[$idx]}"

    {
        echo ""
        echo "--- Target_F=$TARGET_F | W=$W ---"
        printf "%-14s %-10s %-16s %-16s %-20s %-20s %-12s %-10s\n" \
            "Lock" "Threads" "Expected_total" "Actual_total" "Expected_hist_sum" "Actual_hist_sum" "Time_s" "Status"
    } | tee -a "$BENCH_FILE"

    for L in "${LOCKS[@]}"; do
        for N in "${THREAD_COUNTS[@]}"; do
            out=$("$BIN_PAUSE" "$L" "$TOTAL_ITERS" "$W" "$N" --bench)
            read -r elapsed exp_tot act_tot exp_hist act_hist max_score status <<< "$out"

            printf "%-14s %-10s %-16s %-16s %-20s %-20s %-12s %-10s\n" \
                "$L" "$N" "$exp_tot" "$act_tot" "$exp_hist" "$act_hist" "$elapsed" "$status" | tee -a "$BENCH_FILE"
        done
    done
done

### ==================  Step 27: TTAS SPIN_HINT Comparison (F=0.1, N=H, N=2H)  ========================
echo ""
echo "=== Step 27: TTAS SPIN_HINT Comparison (F=0.1, W=$W_01, N=$H and N=$TWO_H) ==="
{
    echo "LOCK=TTAS"
    echo "TARGET_F=0.1"
    echo "W=$W_01"
    echo "TOTAL_ITERS=$TOTAL_ITERS"
    echo ""
    printf "%-14s %-10s %-14s %-16s %-16s %-10s\n" \
        "Variant" "Threads" "Time_s" "Expected_total" "Actual_total" "Status"
} | tee "$PAUSE_CMP_FILE"

for N in "$H" "$TWO_H"; do
    out_pause=$("$BIN_PAUSE" "TTAS" "$TOTAL_ITERS" "$W_01" "$N" --bench)
    read -r el_p exp_p act_p _ _ _ st_p <<< "$out_pause"
    printf "%-14s %-10s %-14s %-16s %-16s %-10s\n" \
        "USE_PAUSE" "$N" "$el_p" "$exp_p" "$act_p" "$st_p" | tee -a "$PAUSE_CMP_FILE"

    out_nopause=$("$BIN_NOPAUSE" "TTAS" "$TOTAL_ITERS" "$W_01" "$N" --bench)
    read -r el_np exp_np act_np _ _ _ st_np <<< "$out_nopause"
    printf "%-14s %-10s %-14s %-16s %-16s %-10s\n" \
        "NO_PAUSE" "$N" "$el_np" "$exp_np" "$act_np" "$st_np" | tee -a "$PAUSE_CMP_FILE"
done

### ==================  perf stat Profiling (F=0.1, N=H)  ========================
echo ""
echo "=== Running perf stat across all 5 locks (F=0.1, W=$W_01, N=$H) ==="
{
    echo "PERF_TARGET_F=0.1"
    echo "W=$W_01"
    echo "THREADS=$H"
    echo "TOTAL_ITERS=$TOTAL_ITERS"
} > "$PERF_FILE"

if command -v perf >/dev/null 2>&1; then
    for L in "${LOCKS[@]}"; do
        echo "" | tee -a "$PERF_FILE"
        echo "--- perf stat: Lock=$L | Threads=$H | F=0.1 (W=$W_01) ---" | tee -a "$PERF_FILE"
        perf stat -e cycles,instructions,cache-references,cache-misses,context-switches,cpu-migrations \
            "$BIN_PAUSE" "$L" "$TOTAL_ITERS" "$W_01" "$H" --bench 2>&1 | tee -a "$PERF_FILE"
    done
else
    echo "Warning: 'perf' command not found; skipping perf stat." | tee -a "$PERF_FILE"
fi

echo ""
echo "Correctness results saved to $VERIFY_FILE"
echo "Benchmark results saved to $BENCH_FILE"
echo "SPIN_HINT comparison saved to $PAUSE_CMP_FILE"
echo "Perf results saved to $PERF_FILE"