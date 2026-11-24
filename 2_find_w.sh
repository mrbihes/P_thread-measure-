#!/usr/bin/env bash
set -euo pipefail

SRC_FILE="src/2/benchmark_1S.c"
BIN_FILE="build/2/benchmark_1S"
RESULT_FILE="res/1/calibrated_iterations.txt"
OUT_FILE="res/2/w_calibration.txt"
STRUCT_FILE="res/2/struct_results.txt"

rm -f "$BIN_FILE" "$OUT_FILE" "$STRUCT_FILE"

# ==================  Read Itration  ========================
if [[ ! -f "$RESULT_FILE" ]]; then
    echo "Error: $RESULT_FILE not found. Run 1_benchmark.sh first." >&2
    exit 1
fi

TOTAL_ITERS=$(grep -oE 'TOTAL_ITERS=[0-9]+' "$RESULT_FILE" | tail -n 1 | cut -d'=' -f2)
if [[ ! "$TOTAL_ITERS" =~ ^[0-9]+$ ]]; then
    echo "Error: Could not parse TOTAL_ITERS from $RESULT_FILE" >&2
    exit 1
fi

C=64
RUNS=3
TOLERANCE="0.05"
MAX_ADJUST=8

echo "Using fixed TOTAL_ITERS=$TOTAL_ITERS (from $RESULT_FILE), RUNS=$RUNS (median)"

# ==================  Compile  ========================

gcc -O2 -pthread -o "$BIN_FILE" "$SRC_FILE"

# ==================  F:Compute median  ========================

median() {
    printf '%s\n' "$@" | sort -g | awk '
        { a[NR] = $1 }
        END {
            if (NR % 2 == 1) {
                printf "%.6f", a[(NR + 1) / 2]
            } else {
                printf "%.6f", (a[NR / 2] + a[NR / 2 + 1]) / 2.0
            }
        }
    '
}

# ==================  F:Compute median for all measures  ========================
measure_median() {
    local W="$1"
    local tw_vals=()
    local tc_vals=()
    local tw tc _ out

    for ((r = 1; r <= RUNS; r++)); do
        out=$("$BIN_FILE" "$TOTAL_ITERS" "$W")
        read -r tw tc _ <<< "$(head -n 1 <<< "$out")"
        tw_vals+=("$tw")
        tc_vals+=("$tc")

        {
            echo "=== W=$W | Run=$r ==="
            tail -n +2 <<< "$out"
        } >> "$STRUCT_FILE"
    done

    local med_tw med_tc med_f
    med_tw=$(median "${tw_vals[@]}")
    med_tc=$(median "${tc_vals[@]}")
    med_f=$(awk -v tw="$med_tw" -v tc="$med_tc" 'BEGIN { printf "%.6f", tc / (tw + tc) }')

    echo "$med_tw $med_tc $med_f"
}


echo "=== Measuring baseline ($RUNS runs, median) with W=1, C=$C ==="
read -r A_TIME T_C _ <<< "$(measure_median 1)"
echo "a   (median private_work, W=1) = $A_TIME ns/call"
echo "T_C (median shared_work, C=$C) = $T_C ns/call"

# ==================  F:Compute W0.1 , W0.5  ========================
find_real_w() {
    local target_F="$1"

    local W
    W=$(awk -v tc="$T_C" -v a="$A_TIME" -v f="$target_F" 'BEGIN {
        w = (tc * (1.0 - f)) / (f * a);
        w_int = int(w + 0.5);
        if (w_int < 1) w_int = 1;
        print w_int;
    }')

    local step=1
    local t_W t_C F_meas diff ok

    while [[ "$step" -le "$MAX_ADJUST" ]]; do
        read -r t_W t_C F_meas <<< "$(measure_median "$W")"

        diff=$(awk -v fm="$F_meas" -v ft="$target_F" 'BEGIN {
            d = fm - ft; if (d < 0) d = -d; printf "%.4f", d;
        }')
        ok=$(awk -v d="$diff" -v tol="$TOLERANCE" 'BEGIN { print (d <= tol) ? 1 : 0 }')

        echo "  [Target F=$target_F | try $step | median of $RUNS] W=$W -> t_W=${t_W}ns, t_C=${t_C}ns, F_meas=$F_meas (diff=$diff)" >&2

        if [[ "$ok" -eq 1 ]]; then
            break
        fi

        W=$(awk -v w="$W" -v tw="$t_W" -v tc="$t_C" -v ft="$target_F" 'BEGIN {
            if (tw <= 0) tw = 1e-9;
            w_new = w * ((tc * (1.0 - ft)) / (ft * tw));
            w_int = int(w_new + 0.5);
            if (w_int < 1) w_int = 1;
            print w_int;
        }')
        step=$((step + 1))
    done

    echo "$W $F_meas"
}

echo "=== Finding real W and F_measured ($RUNS runs each, median) ==="
read -r W_05 F_MEAS_05 <<< "$(find_real_w 0.5)"
read -r W_01 F_MEAS_01 <<< "$(find_real_w 0.1)"

{
    echo "TOTAL_ITERS=$TOTAL_ITERS"
    echo "RUNS_PER_CONFIG=$RUNS"
    echo "a_median_ns=$A_TIME"
    echo "T_C_median_ns=$T_C"
    echo ""
    printf "%-10s %-6s %-12s %-12s\n" "Target_F" "C" "W" "Measured_F"
    printf "%-10s %-6s %-12s %-12s\n" "0.5" "$C" "$W_05" "$F_MEAS_05"
    printf "%-10s %-6s %-12s %-12s\n" "0.1" "$C" "$W_01" "$F_MEAS_01"
} | tee "$OUT_FILE"

echo "Calibration saved to $OUT_FILE"
echo "Struct results saved to $STRUCT_FILE"