#!/usr/bin/env bash
set -euo pipefail

INC_DIR="src/6"
SRC_LOCKS="src/6/locks.c"
SRC_MEASURE="src/7/measure_lock_zoo.c"

BUILD_DIR="build/7"
RES_DIR="res/7"
BIN_MEASURE="$BUILD_DIR/measure_lock_zoo"

ITERS_FILE="res/1/calibrated_iterations.txt"
W_FILE="res/2/w_calibration.txt"

UNCONTENDED_FILE="$RES_DIR/uncontended_cost.txt"
FAIRNESS_FILE="$RES_DIR/fairness_results.txt"

mkdir -p "$BUILD_DIR" "$RES_DIR"

# Clean previous outputs of this script
rm -f "$BIN_MEASURE" "$UNCONTENDED_FILE" "$FAIRNESS_FILE"

echo -e "called 7_Measurement_lock_zoo.sh \n"

### ==================  Read Iteration & W (F=0.1)  ========================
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

W_01=$(awk '$1 == "0.1" { print $3; exit }' "$W_FILE")
if [[ ! "$W_01" =~ ^[0-9]+$ ]]; then
    echo "Error: Could not parse W (F=0.1) from $W_FILE" >&2
    exit 1
fi

RUN_TIMEOUT="60s"
H=6
TWO_H=$((2 * H))
DURATION_SEC="1.0"
LOCKS=("TAS" "TTAS" "TTAS_BACKOFF" "TICKET" "MUTEX")

echo "Using TOTAL_ITERS=$TOTAL_ITERS, W(F=0.1)=$W_01, H=$H, 2H=$TWO_H, TIMEOUT=$RUN_TIMEOUT"

### ==================  Compile  ========================
echo "=== Compiling measure_lock_zoo with -DUSE_PAUSE ==="
gcc -std=c11 -O2 -pthread -I"$INC_DIR" -DUSE_PAUSE -o "$BIN_MEASURE" "$SRC_MEASURE" "$SRC_LOCKS" -lm

### ==================  Step 29: Uncontended Lock Cost (N=1, F=0.1)  ========================
echo ""
echo "=== Step 29: Measuring uncontended lock cost (all locks first, then serial; N=1, F=0.1, W=$W_01) ==="

declare -A LOCKED_TIMES
declare -A LOCKED_STATUSES
declare -A OVERHEAD_S_ARR
declare -A OVERHEAD_NS_ARR

# 1. Measure all locks first and save raw results into arrays
for L in "${LOCKS[@]}"; do
    set +e
    out=$(timeout "$RUN_TIMEOUT" "$BIN_MEASURE" "uncontended" "$L" "$TOTAL_ITERS" "$W_01")
    rc=$?
    set -e

    if [[ "$rc" -eq 124 ]]; then
        LOCKED_TIMES["$L"]=">=60s"
        LOCKED_STATUSES["$L"]="time_out"
    elif [[ "$rc" -ne 0 ]]; then
        echo "Error: uncontended measurement failed (rc=$rc) for lock $L." >&2
        exit "$rc"
    else
        read -r t_locked exp_tot act_tot exp_hist act_hist max_score <<< "$out"
        status="OK"
        if [[ "$act_tot" != "$exp_tot" || "$act_hist" != "$exp_hist" ]]; then
            status="MISMATCH"
        fi
        LOCKED_TIMES["$L"]="$t_locked"
        LOCKED_STATUSES["$L"]="$status"
    fi
done

# 2. Measure serial after all locks have finished
t_serial=$(timeout "$RUN_TIMEOUT" "$BIN_MEASURE" "serial" "$TOTAL_ITERS" "$W_01")

# 3. Calculate overheads and save into arrays
for L in "${LOCKS[@]}"; do
    t_locked="${LOCKED_TIMES[$L]}"
    status="${LOCKED_STATUSES[$L]}"

    if [[ "$status" == "time_out" ]]; then
        OVERHEAD_S_ARR["$L"]="N/A"
        OVERHEAD_NS_ARR["$L"]="N/A"
    else
        OVERHEAD_S_ARR["$L"]=$(awk -v tl="$t_locked" -v ts="$t_serial" -v iters="$TOTAL_ITERS" \
            'BEGIN { printf "%.12e", (tl - ts) / iters }')
        OVERHEAD_NS_ARR["$L"]=$(awk -v tl="$t_locked" -v ts="$t_serial" -v iters="$TOTAL_ITERS" \
            'BEGIN { printf "%.4f", ((tl - ts) / iters) * 1e9 }')
    fi
done

# 4. Print/save output from arrays
{
    echo "TOTAL_ITERS=$TOTAL_ITERS"
    echo "TARGET_F=0.1"
    echo "W=$W_01"
    echo "THREADS=1"
    echo "T_serial_s=$t_serial"
    echo ""
    printf "%-14s %-14s %-14s %-22s %-22s %-10s\n" \
        "Lock" "T_serial_s" "T_locked_s" "Overhead_s_per_iter" "Overhead_ns_per_iter" "Status"
} | tee "$UNCONTENDED_FILE"

for L in "${LOCKS[@]}"; do
    printf "%-14s %-14s %-14s %-22s %-22s %-10s\n" \
        "$L" "$t_serial" "${LOCKED_TIMES[$L]}" "${OVERHEAD_S_ARR[$L]}" "${OVERHEAD_NS_ARR[$L]}" "${LOCKED_STATUSES[$L]}" | tee -a "$UNCONTENDED_FILE"
done

### ==================  Step 30: Fairness Measurement (W=0, ~1s, N=H and N=2H)  ========================
echo ""
echo "=== Step 30: Measuring lock fairness (W=0, ~${DURATION_SEC}s, N=$H and N=$TWO_H) ==="

FAIR_ROWS=()

for L in "${LOCKS[@]}"; do
    case "$L" in
        TAS)          display_lock="TAS" ;;
        TTAS)         display_lock="TTAS" ;;
        TTAS_BACKOFF) display_lock="TTAS + backoff" ;;
        TICKET)       display_lock="Ticket" ;;
        MUTEX)        display_lock="pthread_mutex" ;;
        *)            display_lock="$L" ;;
    esac

    for N in "$H" "$TWO_H"; do
        set +e
        out=$(timeout "$RUN_TIMEOUT" "$BIN_MEASURE" "fairness" "$L" "$N" "$DURATION_SEC")
        rc=$?
        set -e

        if [[ "$rc" -eq 124 ]]; then
            FAIR_ROWS+=("$(printf "%-16s %-10s %-18s %-18s %-14s" \
                "$display_lock" "$N" "time_out" "time_out" ">=60s")")
        elif [[ "$rc" -ne 0 ]]; then
            echo "Error: fairness measurement failed (rc=$rc) for lock $L, threads $N." >&2
            exit "$rc"
        else
            read -r elapsed total_acq min_acq max_acq counts_csv <<< "$out"

            metrics=$(awk -v n="$N" -v min_v="$min_acq" -v max_v="$max_acq" -v csv="$counts_csv" '
                BEGIN {
                    m = split(csv, arr, ",");
                    sum_x = 0.0;
                    sum_x2 = 0.0;
                    for (i = 1; i <= m; i++) {
                        x = arr[i] + 0.0;
                        sum_x += x;
                        sum_x2 += x * x;
                    }
                    if (min_v > 0 && sum_x2 > 0) {
                        ratio = max_v / min_v;
                        jain = (sum_x * sum_x) / (n * sum_x2);
                        printf "%.6f %.6f", ratio, jain;
                    } else {
                        printf "0.000000 0.000000";
                    }
                }')

            read -r max_min_ratio jain_idx <<< "$metrics"

            FAIR_ROWS+=("$(printf "%-16s %-10s %-18s %-18s %-14s" \
                "$display_lock" "$N" "$max_min_ratio" "$jain_idx" "$total_acq")")
        fi
    done
done

{
    echo "W=0"
    echo "DURATION_SEC=$DURATION_SEC"
    echo "H=$H"
    echo "TWO_H=$TWO_H"
    echo ""
    printf "%-16s %-10s %-18s %-18s %-14s\n" \
        "Lock" "Threads" "Maximum/minimum" "Jain_index" "Total_acq"
    for row in "${FAIR_ROWS[@]}"; do
        echo "$row"
    done
} | tee "$FAIRNESS_FILE"

echo ""
echo "Uncontended cost results saved to $UNCONTENDED_FILE"
echo "Fairness results saved to $FAIRNESS_FILE"