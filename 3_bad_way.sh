#!/usr/bin/env bash
set -euo pipefail

SRC_FILE="src/3/benchmark_0P.c"
BIN_FILE="build/3/benchmark_0P"
ITERS_FILE="res/1/calibrated_iterations.txt"
W_FILE="res/2/w_calibration.txt"
OUT_FILE="res/3/no_lock_results.txt"
STRUCT_FILE="res/3/struct_results.txt"

mkdir -p build/3 res/3

# Clean previous outputs of this script
rm -f "$BIN_FILE" "$OUT_FILE" "$STRUCT_FILE"

echo -e "called 3_bad_way.sh \n"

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

# Read W for Target_F = 0.5 and Target_F = 0.1 from w_calibration.txt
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

H=6
THREAD_COUNTS=(2 4 "$H")
F_TARGETS=("0.5" "0.1")
W_VALUES=("$W_05" "$W_01")

echo "Using fixed TOTAL_ITERS=$TOTAL_ITERS (from $ITERS_FILE), W(F=0.5)=$W_05, W(F=0.1)=$W_01 (from $W_FILE)"

### ==================  Compile  ========================
gcc -O2 -pthread -o "$BIN_FILE" "$SRC_FILE"

### ==================  Run No-Lock Experiment (Step 16)  ========================
echo "=== Running no-lock experiment (N = ${THREAD_COUNTS[*]}) for F=0.5 and F=0.1 ==="

{
    echo "TOTAL_ITERS=$TOTAL_ITERS"
    echo "W_F0.5=$W_05"
    echo "W_F0.1=$W_01"
} | tee "$OUT_FILE"

for idx in "${!F_TARGETS[@]}"; do
    TARGET_F="${F_TARGETS[$idx]}"
    W="${W_VALUES[$idx]}"

    {
        echo ""
        echo "--- Target_F=$TARGET_F | W=$W ---"
        printf "%-10s %-18s %-18s %-24s %-24s %-12s\n" \
            "Threads" "Expected_total" "Actual_total" "Expected_hist_sum" "Actual_hist_sum" "Time_s"
    } | tee -a "$OUT_FILE"

    for N in "${THREAD_COUNTS[@]}"; do
        out=$("$BIN_FILE" "$TOTAL_ITERS" "$W" "$N")
        read -r elapsed exp_tot act_tot exp_hist act_hist <<< "$(head -n 1 <<< "$out")"

        printf "%-10s %-18s %-18s %-24s %-24s %-12s\n" \
            "$N" "$exp_tot" "$act_tot" "$exp_hist" "$act_hist" "$elapsed" | tee -a "$OUT_FILE"

        {
            echo "=== Target_F=$TARGET_F | Threads=$N | W=$W | Time=${elapsed}s ==="
            tail -n +2 <<< "$out"
        } >> "$STRUCT_FILE"
    done
done

echo ""
echo "No-lock table saved to $OUT_FILE"
echo "Struct results saved to $STRUCT_FILE"