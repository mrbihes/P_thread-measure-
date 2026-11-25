#!/usr/bin/env bash
set -euo pipefail

SRC_DIR="src/5"
BUILD_DIR="build/5"
RES_DIR="res/5"

ITERS_FILE="res/1/calibrated_iterations.txt"
W_FILE="res/2/w_calibration.txt"

SRC_PLAIN="$SRC_DIR/peterson_plain.c"
SRC_VOLATILE="$SRC_DIR/peterson_volatile.c"
SRC_ATOMIC="$SRC_DIR/peterson_atomic.c"

BIN_PLAIN="$BUILD_DIR/peterson_plain"
BIN_VOLATILE="$BUILD_DIR/peterson_volatile"
BIN_ATOMIC="$BUILD_DIR/peterson_atomic"

RUNS_FILE="$RES_DIR/peterson_runs.txt"
SUMMARY_FILE="$RES_DIR/peterson_summary.txt"

mkdir -p "$BUILD_DIR" "$RES_DIR"

# Clean previous outputs of this script
rm -f "$BIN_PLAIN" "$BIN_VOLATILE" "$BIN_ATOMIC" "$RUNS_FILE" "$SUMMARY_FILE"

echo -e "called 5_paterson.sh \n"

### ==================  Read Iteration & W (F=0.5)  ========================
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

# Read W for Target_F = 0.5 (W=1) from w_calibration.txt
W=$(awk '$1 == "0.5" { print $3; exit }' "$W_FILE")
if [[ ! "$W" =~ ^[0-9]+$ ]]; then
    echo "Error: Could not parse W (F=0.5) from $W_FILE" >&2
    exit 1
fi

REPS=10
HANG_TIMEOUT="60s"

echo "Using fixed TOTAL_ITERS=$TOTAL_ITERS (from $ITERS_FILE), W=$W (F=0.5 from $W_FILE), REPS=$REPS, TIMEOUT=$HANG_TIMEOUT"

### ==================  Compile  ========================
echo "=== Compiling Peterson versions (Plain, Volatile, Atomic) ==="
gcc -std=c11 -O2 -pthread -o "$BIN_PLAIN" "$SRC_PLAIN"
gcc -std=c11 -O2 -pthread -o "$BIN_VOLATILE" "$SRC_VOLATILE"
gcc -std=c11 -O2 -pthread -o "$BIN_ATOMIC" "$SRC_ATOMIC"

### ==================  Run Stress Tests (Steps 18-20)  ========================
{
    echo "TOTAL_ITERS=$TOTAL_ITERS"
    echo "W_F0.5=$W"
    echo "REPS=$REPS"
    echo "TIMEOUT=$HANG_TIMEOUT"
} > "$RUNS_FILE"

{
    echo "TOTAL_ITERS=$TOTAL_ITERS"
    echo "W_F0.5=$W"
    echo ""
    printf "%-12s %-18s %-18s %-12s\n" "Version" "Repetition_count" "Correct_results" "Hangs"
} | tee "$SUMMARY_FILE"

run_version() {
    local label="$1"
    local bin="$2"
    local correct_count=0
    local hang_count=0

    echo "" | tee -a "$RUNS_FILE"
    echo "=== Version: $label (TOTAL_ITERS=$TOTAL_ITERS, W=$W) ===" | tee -a "$RUNS_FILE"
    printf "%-6s %-16s %-16s %-20s %-20s %-14s %-12s\n" \
        "Rep" "Expected_total" "Actual_total" "Expected_hist_sum" "Actual_hist_sum" "Status" "Time_s" | tee -a "$RUNS_FILE"

    for rep in $(seq 1 "$REPS"); do
        set +e
        out=$(timeout "$HANG_TIMEOUT" "$bin" "$TOTAL_ITERS" "$W" 2>/dev/null)
        rc=$?
        set -e

        if [[ "$rc" -eq 124 ]]; then
            hang_count=$((hang_count + 1))
            printf "%-6s %-16s %-16s %-20s %-20s %-14s %-12s\n" \
                "$rep" "$TOTAL_ITERS" "N/A" "$((TOTAL_ITERS * 64))" "N/A" "HANG" ">${HANG_TIMEOUT}" | tee -a "$RUNS_FILE"
        elif [[ "$rc" -ne 0 ]]; then
            printf "%-6s %-16s %-16s %-20s %-20s %-14s %-12s\n" \
                "$rep" "$TOTAL_ITERS" "ERR($rc)" "$((TOTAL_ITERS * 64))" "ERR($rc)" "ERROR" "N/A" | tee -a "$RUNS_FILE"
        else
            read -r elapsed exp_tot act_tot exp_hist act_hist status <<< "$out"
            if [[ "$status" == "OK" ]]; then
                correct_count=$((correct_count + 1))
            fi
            printf "%-6s %-16s %-16s %-20s %-20s %-14s %-12s\n" \
                "$rep" "$exp_tot" "$act_tot" "$exp_hist" "$act_hist" "$status" "$elapsed" | tee -a "$RUNS_FILE"
        fi
    done

    printf "label : %-12s rep: %-18s correct: %-18s hang: %-12s\n" "$label" "$REPS" "$correct_count" "$hang_count" | tee -a "$SUMMARY_FILE"
}

run_version "Plain" "$BIN_PLAIN"
run_version "Volatile" "$BIN_VOLATILE"
run_version "Atomic" "$BIN_ATOMIC"

echo ""
echo "Detailed run logs saved to $RUNS_FILE"
echo "Comparison summary saved to $SUMMARY_FILE"