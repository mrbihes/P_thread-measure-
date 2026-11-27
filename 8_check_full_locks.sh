#!/usr/bin/env bash
set -euo pipefail

INC_DIR="src/6"
SRC_LOCKS="src/6/locks.c"
SRC_SWEEP="src/8/amdahl_lock_sweep.c"

BUILD_DIR="build/8"
RES_DIR="res/8"
PERF_DIR="$RES_DIR/perf"
RUN_OUT_DIR="$RES_DIR/runs"
BIN_SWEEP="$BUILD_DIR/amdahl_lock_sweep"

PREDICTIONS_FILE="predictions.md"
ITERS_FILE="res/1/calibrated_iterations.txt"
W_FILE="res/2/w_calibration.txt"

CSV_FILE="$RES_DIR/amdahl_sweep_runs.csv"
SUMMARY_FILE="$RES_DIR/amdahl_summary.txt"

mkdir -p "$BUILD_DIR" "$RES_DIR" "$PERF_DIR" "$RUN_OUT_DIR"

echo -e "called 8_check_full_locks.sh \n"

### ==================  Step 31 Guard: Require predictions.md first  ========================
if [[ ! -s "$PREDICTIONS_FILE" ]]; then
    echo "Error: $PREDICTIONS_FILE does not exist or is empty." >&2
    echo "Step 31 requires writing and committing predictions.md BEFORE running Task 4." >&2
    exit 1
fi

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

# Clean previous outputs of this script
rm -f "$BIN_SWEEP" "$CSV_FILE" "$SUMMARY_FILE" "$PERF_DIR"/*.log "$RUN_OUT_DIR"/*.txt

RUN_TIMEOUT="60s"
KILL_AFTER="5s"
REPS=3
H=6
TWO_H=$((2 * H))

# Required thread counts: 1, 2, 4, H, 2H, plus 8 if not already included
RAW_THREADS=(1 2 4 "$H" 8 "$TWO_H")
THREAD_COUNTS=()
for t in "${RAW_THREADS[@]}"; do
    already=0
    for existing in "${THREAD_COUNTS[@]:-}"; do
        if [[ "$existing" == "$t" ]]; then
            already=1
            break
        fi
    done
    if [[ "$already" -eq 0 ]]; then
        THREAD_COUNTS+=("$t")
    fi
done

LOCKS=("TAS" "TTAS" "TTAS_BACKOFF" "TICKET" "MUTEX")
F_TARGETS=("0.5" "0.1")
W_VALUES=("$W_05" "$W_01")

echo "TOTAL_ITERS=$TOTAL_ITERS | W(F=0.5)=$W_05 | W(F=0.1)=$W_01 | H=$H | 2H=$TWO_H"
echo "Thread counts: ${THREAD_COUNTS[*]} | Repetitions per config: $REPS | Timeout: $RUN_TIMEOUT"

### ==================  Compile  ========================
echo "=== Compiling amdahl_lock_sweep with -DUSE_PAUSE ==="
gcc -std=c11 -O2 -pthread -I"$INC_DIR" -DUSE_PAUSE -o "$BIN_SWEEP" "$SRC_SWEEP" "$SRC_LOCKS"

lock_csv_name() {
    case "$1" in
        TAS)          echo "tas" ;;
        TTAS)         echo "ttas" ;;
        TTAS_BACKOFF) echo "ttas_backoff" ;;
        TICKET)       echo "ticket" ;;
        MUTEX)        echo "pthread_mutex" ;;
        *)            echo "$1" ;;
    esac
}

median_of_three() {
    printf "%s\n%s\n%s\n" "$1" "$2" "$3" | sort -g | sed -n '2p'
}

append_perf_line() {
    local target_file="$1"
    local line="$2"
    if [[ "${#PERF_PREFIX[@]}" -gt 0 ]]; then
        printf "%s\n" "$line" | "${PERF_PREFIX[@]}" tee -a "$target_file" >/dev/null
        "${PERF_PREFIX[@]}" chown "$(id -u):$(id -g)" "$target_file" 2>/dev/null || true
    else
        printf "%s\n" "$line" >> "$target_file"
    fi
}

USE_PERF=0
PERF_PREFIX=()
if command -v perf >/dev/null 2>&1; then
    if perf stat -e task-clock true >/dev/null 2>&1; then
        USE_PERF=1
    elif sudo -n perf stat -e task-clock true >/dev/null 2>&1 || { sudo -v && sudo perf stat -e task-clock true >/dev/null 2>&1; }; then
        USE_PERF=1
        PERF_PREFIX=(sudo )
    fi
fi

### ==================  Step 35, 36 & 37: Benchmark + perf Together  ========================
echo ""
echo "=== Steps 35-37: Running Amdahl Benchmark + perf stat (-o <perf_file> > <run_output>) ==="
echo "lock,N,F,run,time_s,ops_min,ops_max,ok" > "$CSV_FILE"

PERF_SUMMARY="$PERF_DIR/perf_counters_summary.txt"
{
    echo "PERF_COUNTERS=task-clock,context-switches,cycles,instructions,cache-misses"
    echo "TOTAL_ITERS=$TOTAL_ITERS"
    echo "H=$H"
    echo "TWO_H=$TWO_H"
    echo ""
    printf "%-16s %-6s %-6s %-4s %-14s %-14s %-16s %-16s %-16s %-10s %-10s\n" \
        "Lock" "N" "F" "Run" "task_clock_ms" "ctx_switches" "cycles" "instructions" "cache_misses" "IPC" "Status"
} > "$PERF_SUMMARY"

declare -A MEDIAN_TIME_MAP
declare -A MEDIAN_OK_MAP

for idx in "${!F_TARGETS[@]}"; do
    TARGET_F="${F_TARGETS[$idx]}"
    W="${W_VALUES[$idx]}"

    for L in "${LOCKS[@]}"; do
        L_CSV=$(lock_csv_name "$L")

        for N in "${THREAD_COUNTS[@]}"; do
            run_times=()
            timed_out_any=0
            all_ok=1

            for ((r = 1; r <= REPS; r++)); do
                run_out_file="$RUN_OUT_DIR/run_${L_CSV}_N${N}_F${TARGET_F}_r${r}.txt"
                perf_out_file="$PERF_DIR/perf_${L_CSV}_N${N}_F${TARGET_F}_r${r}.log"

                if [[ "${#PERF_PREFIX[@]}" -gt 0 ]]; then
                    "${PERF_PREFIX[@]}" rm -f "$perf_out_file"
                else
                    rm -f "$perf_out_file"
                fi
                rm -f "$run_out_file"

                set +e
                if [[ "$USE_PERF" -eq 1 ]]; then
                    timeout --kill-after="$KILL_AFTER" "$RUN_TIMEOUT" \
                        "${PERF_PREFIX[@]}" perf stat -o "$perf_out_file" \
                        -e task-clock,context-switches,cycles,instructions,cache-misses \
                        "$BIN_SWEEP" "bench" "$L" "$TOTAL_ITERS" "$W" "$N" > "$run_out_file"
                    rc=$?
                else
                    timeout --kill-after="$KILL_AFTER" "$RUN_TIMEOUT" \
                        "$BIN_SWEEP" "bench" "$L" "$TOTAL_ITERS" "$W" "$N" > "$run_out_file"
                    rc=$?
                fi
                set -e

                if [[ "$rc" -eq 124 ]]; then
                    echo "$L_CSV,$N,$TARGET_F,$r,time_out,0,0,0" | tee -a "$CSV_FILE"
                    timed_out_any=1
                    all_ok=0
                    if [[ "$USE_PERF" -eq 1 ]]; then
                        append_perf_line "$perf_out_file" "Status: time_out (>=60s)"
                        printf "%-16s %-6s %-6s %-4s %-14s %-14s %-16s %-16s %-16s %-10s %-10s\n" \
                            "$L_CSV" "$N" "$TARGET_F" "$r" "time_out" "time_out" "time_out" "time_out" "time_out" "N/A" "time_out" | tee -a "$PERF_SUMMARY"
                    fi
                elif [[ "$rc" -ne 0 ]]; then
                    echo "Error: bench/perf failed (rc=$rc) for lock=$L N=$N F=$TARGET_F run=$r" >&2
                    exit "$rc"
                else
                    if [[ "$USE_PERF" -eq 1 && "${#PERF_PREFIX[@]}" -gt 0 && -f "$perf_out_file" ]]; then
                        "${PERF_PREFIX[@]}" chown "$(id -u):$(id -g)" "$perf_out_file" 2>/dev/null || true
                    fi

                    out=$(< "$run_out_file")
                    read -r time_s ops_min ops_max ok <<< "$out"
                    echo "$L_CSV,$N,$TARGET_F,$r,$time_s,$ops_min,$ops_max,$ok" | tee -a "$CSV_FILE"
                    run_times+=("$time_s")
                    if [[ "$ok" -ne 1 ]]; then
                        all_ok=0
                    fi

                    if [[ "$USE_PERF" -eq 1 && -f "$perf_out_file" ]]; then
                        parsed=$(awk '
                            /task-clock/       { gsub(/,/, "", $1); tc = $1 }
                            /context-switches/ { gsub(/,/, "", $1); cs = $1 }
                            /cycles/           { gsub(/,/, "", $1); cy = $1 }
                            /instructions/     { gsub(/,/, "", $1); ins = $1 }
                            /cache-misses/     { gsub(/,/, "", $1); cm = $1 }
                            END {
                                if (tc == "")  tc = "N/A";
                                if (cs == "")  cs = "N/A";
                                if (cy == "")  cy = "N/A";
                                if (ins == "") ins = "N/A";
                                if (cm == "")  cm = "N/A";
                                if (cy ~ /^[0-9]+$/ && ins ~ /^[0-9]+$/ && cy > 0) {
                                    ipc = sprintf("%.4f", ins / cy);
                                } else {
                                    ipc = "N/A";
                                }
                                printf "%s %s %s %s %s %s", tc, cs, cy, ins, cm, ipc;
                            }' "$perf_out_file")

                        read -r tc_val cs_val cy_val ins_val cm_val ipc_val <<< "$parsed"
                        printf "%-16s %-6s %-6s %-4s %-14s %-14s %-16s %-16s %-16s %-10s %-10s\n" \
                            "$L_CSV" "$N" "$TARGET_F" "$r" "$tc_val" "$cs_val" "$cy_val" "$ins_val" "$cm_val" "$ipc_val" "OK" | tee -a "$PERF_SUMMARY"
                    fi
                fi
            done

            key="${L}_${N}_${TARGET_F}"
            if [[ "$timed_out_any" -eq 1 || "${#run_times[@]}" -lt "$REPS" ]]; then
                MEDIAN_TIME_MAP["$key"]="time_out"
                MEDIAN_OK_MAP["$key"]="0"
            else
                med=$(median_of_three "${run_times[0]}" "${run_times[1]}" "${run_times[2]}")
                MEDIAN_TIME_MAP["$key"]="$med"
                MEDIAN_OK_MAP["$key"]="$all_ok"
            fi
        done
    done
done

if [[ "$USE_PERF" -eq 0 ]]; then
    echo "Warning: 'perf' unavailable or restricted; skipped perf counters." | tee -a "$PERF_SUMMARY"
fi

### ==================  Step 33 Baseline: Serial Reference (after lock runs)  ========================
echo ""
echo "=== Measuring Serial Reference Baselines (median of 3 runs) ==="

declare -A SERIAL_MEDIAN_MAP

for idx in "${!F_TARGETS[@]}"; do
    TARGET_F="${F_TARGETS[$idx]}"
    W="${W_VALUES[$idx]}"
    s_times=()

    for ((r = 1; r <= REPS; r++)); do
        serial_out_file="$RUN_OUT_DIR/serial_F${TARGET_F}_r${r}.txt"
        timeout --kill-after="$KILL_AFTER" "$RUN_TIMEOUT" \
            "$BIN_SWEEP" "serial" "$TOTAL_ITERS" "$W" > "$serial_out_file"
        st=$(< "$serial_out_file")
        s_times+=("$st")
    done

    s_med=$(median_of_three "${s_times[0]}" "${s_times[1]}" "${s_times[2]}")
    SERIAL_MEDIAN_MAP["$TARGET_F"]="$s_med"
    echo "Serial F=$TARGET_F (W=$W): runs=(${s_times[*]}) -> median=${s_med}s"
done

### ==================  Steps 32, 33, 34: Amdahl Limit, Speedup, Karp-Flatt Summary  ========================
echo ""
echo "=== Generating Amdahl Limit, Speedup S(N), and Karp-Flatt e(N) Summary ==="
{
    echo "TOTAL_ITERS=$TOTAL_ITERS"
    echo "H=$H"
    echo "TWO_H=$TWO_H"
    echo "REPS=$REPS"
    echo "T_serial_F0.5_median=${SERIAL_MEDIAN_MAP[0.5]}"
    echo "T_serial_F0.1_median=${SERIAL_MEDIAN_MAP[0.1]}"
} > "$SUMMARY_FILE"

for idx in "${!F_TARGETS[@]}"; do
    TARGET_F="${F_TARGETS[$idx]}"
    W="${W_VALUES[$idx]}"
    T_SER="${SERIAL_MEDIAN_MAP[$TARGET_F]}"

    {
        echo ""
        echo "--- F=$TARGET_F | W=$W | T_serial_median=${T_SER}s ---"
        printf "%-16s %-6s %-14s %-14s %-14s %-16s %-6s\n" \
            "Lock" "N" "Median_Time_s" "Amdahl_Smax" "Speedup_S(N)" "Karp_Flatt_e(N)" "OK"
    } | tee -a "$SUMMARY_FILE"

    for L in "${LOCKS[@]}"; do
        L_CSV=$(lock_csv_name "$L")
        for N in "${THREAD_COUNTS[@]}"; do
            key="${L}_${N}_${TARGET_F}"
            med_t="${MEDIAN_TIME_MAP[$key]}"
            ok_flag="${MEDIAN_OK_MAP[$key]}"

            # Step 32: Amdahl limit S_max(N), capped at H when N > H
            eff_n="$N"
            if [[ "$N" -gt "$H" ]]; then
                eff_n="$H"
            fi
            s_max=$(awk -v f="$TARGET_F" -v n="$eff_n" 'BEGIN { printf "%.6f", 1.0 / (f + (1.0 - f) / n) }')

            if [[ "$med_t" == "time_out" ]]; then
                printf "%-16s %-6s %-14s %-14s %-14s %-16s %-6s\n" \
                    "$L_CSV" "$N" ">=60s" "$s_max" "time_out" "N/A" "$ok_flag" | tee -a "$SUMMARY_FILE"
            else
                # Step 33: S(N) = T_serial / T_lock(N)
                speedup=$(awk -v ts="$T_SER" -v tl="$med_t" 'BEGIN { printf "%.6f", ts / tl }')

                # Step 34: e(N) = (1/S(N) - 1/N) / (1 - 1/N) ONLY for 2 <= N <= H
                if [[ "$N" -ge 2 && "$N" -le "$H" ]]; then
                    karp_flatt=$(awk -v s="$speedup" -v n="$N" '
                        BEGIN {
                            num = (1.0 / s) - (1.0 / n);
                            den = 1.0 - (1.0 / n);
                            printf "%.6f", num / den;
                        }')
                else
                    karp_flatt="N/A"
                fi

                printf "%-16s %-6s %-14s %-14s %-14s %-16s %-6s\n" \
                    "$L_CSV" "$N" "$med_t" "$s_max" "$speedup" "$karp_flatt" "$ok_flag" | tee -a "$SUMMARY_FILE"
            fi
        done
    done
done

echo ""
echo "CSV results saved to $CSV_FILE"
echo "Amdahl & Karp-Flatt summary saved to $SUMMARY_FILE"
echo "Raw run outputs saved in $RUN_OUT_DIR"
echo "Perf logs saved in $PERF_DIR"