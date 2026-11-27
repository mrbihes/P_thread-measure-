#!/usr/bin/env bash
set -euo pipefail

INC_DIR="src/6"
SRC_LOCKS="src/6/locks.c"
SRC_HANDOFF="src/9/handoff.c"
SRC_FS="src/9/false_sharing.c"

BUILD_DIR="build/9"
RES_DIR="res/9"
PERF_DIR="$RES_DIR/perf"

BIN_HANDOFF="$BUILD_DIR/handoff"
BIN_FS="$BUILD_DIR/false_sharing"

ITERS_FILE="res/1/calibrated_iterations.txt"

HANDOFF_TXT="$RES_DIR/handoff_results.txt"
HANDOFF_CSV="$RES_DIR/handoff_results.csv"
FS_TXT="$RES_DIR/false_sharing_results.txt"
FS_CSV="$RES_DIR/false_sharing_results.csv"

mkdir -p "$BUILD_DIR" "$RES_DIR" "$PERF_DIR"
rm -f "$BIN_HANDOFF" "$BIN_FS" "$HANDOFF_TXT" "$HANDOFF_CSV" "$FS_TXT" "$FS_CSV" "$PERF_DIR"/*.log

echo -e "called 9_cache_effects.sh \n"

### ==================  Read Calibrated Iterations  ========================
if [[ ! -f "$ITERS_FILE" ]]; then
    echo "Error: $ITERS_FILE not found. Run 1_benchmark.sh first." >&2
    exit 1
fi

TOTAL_ITERS=$(grep -oE 'TOTAL_ITERS=[0-9]+' "$ITERS_FILE" | tail -n 1 | cut -d'=' -f2)
if [[ ! "$TOTAL_ITERS" =~ ^[0-9]+$ ]]; then
    echo "Error: Could not parse TOTAL_ITERS from $ITERS_FILE" >&2
    exit 1
fi

### ==================  Detect Hardware Parameters  ========================
H=$(nproc)
CACHE_LINE_SIZE=$(getconf LEVEL1_DCACHE_LINESIZE 2>/dev/null || echo "")
if [[ ! "$CACHE_LINE_SIZE" =~ ^[0-9]+$ || "$CACHE_LINE_SIZE" -le 0 ]]; then
    if [[ -f "res/0/cache-line-size.txt" ]]; then
        CACHE_LINE_SIZE=$(grep -oE '[0-9]+' "res/0/cache-line-size.txt" | head -n 1 || true)
    fi
fi
if [[ ! "$CACHE_LINE_SIZE" =~ ^[0-9]+$ || "$CACHE_LINE_SIZE" -le 0 ]]; then
    CACHE_LINE_SIZE=64
fi

HANDOFF_LOCK="TICKET"
HANDOFF_DURATION="1.0"
FS_ITERS_PER_THREAD="$TOTAL_ITERS"

echo "Using TOTAL_ITERS=$TOTAL_ITERS | FS_ITERS_PER_THREAD=$FS_ITERS_PER_THREAD | H=$H | CACHE_LINE_SIZE=${CACHE_LINE_SIZE}B"

### ==================  Compile  ========================
echo "=== Compiling handoff and false_sharing into $BUILD_DIR ==="
gcc -std=c11 -O2 -pthread -I"$INC_DIR" -DUSE_PAUSE -o "$BIN_HANDOFF" "$SRC_HANDOFF" "$SRC_LOCKS"
gcc -std=c11 -O2 -pthread -o "$BIN_FS" "$SRC_FS"

### ==================  Detect CPU Placements from lscpu -e  ========================
SMT_PAIR=""
DIFF_CORE_PAIR=""
DIFF_SOCKET_PAIR=""

if command -v lscpu >/dev/null 2>&1; then
    mapfile -t CPU_ROWS < <(lscpu -e 2>/dev/null | awk 'NR > 1 && NF >= 4 { print $1, $2, $3, $4 }')

    for ((i = 0; i < ${#CPU_ROWS[@]}; i++)); do
        read -r c1 n1 s1 k1 <<< "${CPU_ROWS[$i]}"
        for ((j = i + 1; j < ${#CPU_ROWS[@]}; j++)); do
            read -r c2 n2 s2 k2 <<< "${CPU_ROWS[$j]}"
            if [[ "$s1" == "$s2" && "$k1" == "$k2" && "$c1" != "$c2" ]]; then
                SMT_PAIR="$c1,$c2"
                break 2
            fi
        done
    done

    for ((i = 0; i < ${#CPU_ROWS[@]}; i++)); do
        read -r c1 n1 s1 k1 <<< "${CPU_ROWS[$i]}"
        for ((j = i + 1; j < ${#CPU_ROWS[@]}; j++)); do
            read -r c2 n2 s2 k2 <<< "${CPU_ROWS[$j]}"
            if [[ "$s1" == "$s2" && "$n1" == "$n2" && "$k1" != "$k2" ]]; then
                DIFF_CORE_PAIR="$c1,$c2"
                break 2
            fi
        done
    done

    for ((i = 0; i < ${#CPU_ROWS[@]}; i++)); do
        read -r c1 n1 s1 k1 <<< "${CPU_ROWS[$i]}"
        for ((j = i + 1; j < ${#CPU_ROWS[@]}; j++)); do
            read -r c2 n2 s2 k2 <<< "${CPU_ROWS[$j]}"
            if [[ "$s1" != "$s2" || "$n1" != "$n2" ]]; then
                DIFF_SOCKET_PAIR="$c1,$c2"
                break 2
            fi
        done
    done
fi

echo "Placements detected -> SMT: '${SMT_PAIR:-none}', Diff-Core: '${DIFF_CORE_PAIR:-none}', Diff-Socket/NUMA: '${DIFF_SOCKET_PAIR:-none}'"

### ==================  Step 40: Task 5a — Lock Hand-Off Cost  ========================
echo ""
echo "=== Step 40: Measuring Lock Hand-Off Cost (N=2, W=0, lock=$HANDOFF_LOCK, ~${HANDOFF_DURATION}s) ==="
echo "placement,cpu_numbers,elapsed_ns,total_acquisitions,ns_per_handoff,acq_t0,acq_t1,status" > "$HANDOFF_CSV"

{
    echo "TASK=5a_lock_handoff"
    echo "LOCK=$HANDOFF_LOCK"
    echo "THREADS=2"
    echo "W=0"
    echo "DURATION_SEC=$HANDOFF_DURATION"
    echo ""
    printf "%-32s %-18s %-20s %-18s\n" \
        "Placement" "CPU numbers" "Time per hand-off" "Status"
} > "$HANDOFF_TXT"

run_handoff_case() {
    local label="$1"
    local csv_label="$2"
    local pair="$3"

    if [[ -z "$pair" ]]; then
        if [[ "$csv_label" == "diff_socket_numa" ]]; then
            local msg="Not supported on this hardware (single socket / single NUMA node)"
            printf "%-32s %-18s %-20s %-18s\n" "$label" "N/A" "N/A" "$msg" | tee -a "$HANDOFF_TXT"
            echo "$csv_label,N/A,0,0,N/A,0,0,not_supported" >> "$HANDOFF_CSV"
        else
            printf "%-32s %-18s %-20s %-18s\n" "$label" "N/A" "N/A" "not_available" | tee -a "$HANDOFF_TXT"
            echo "$csv_label,N/A,0,0,N/A,0,0,not_available" >> "$HANDOFF_CSV"
        fi
        return 0
    fi

    local cpu_a cpu_b
    if [[ "$pair" == "UNPINNED" ]]; then
        cpu_a=-1
        cpu_b=-1
    else
        cpu_a="${pair%,*}"
        cpu_b="${pair#*,}"
    fi

    set +e
    local out
    out=$("$BIN_HANDOFF" "$HANDOFF_LOCK" "$HANDOFF_DURATION" "$cpu_a" "$cpu_b")
    local rc=$?
    set -e

    if [[ "$rc" -ne 0 ]]; then
        echo "Error: handoff failed (rc=$rc) for $label ($pair)" >&2
        exit "$rc"
    fi

    local elapsed_ns total_acq ns_per_ho acq0 acq1
    read -r elapsed_ns total_acq ns_per_ho acq0 acq1 <<< "$out"

    printf "%-32s %-18s %-20s %-18s\n" \
        "$label" "$pair" "${ns_per_ho} ns" "OK" | tee -a "$HANDOFF_TXT"
    echo "$csv_label,$pair,$elapsed_ns,$total_acq,$ns_per_ho,$acq0,$acq1,OK" >> "$HANDOFF_CSV"
}

run_handoff_case "SMT siblings" "smt_siblings" "$SMT_PAIR"
run_handoff_case "Different cores, same socket" "diff_cores_same_socket" "$DIFF_CORE_PAIR"
run_handoff_case "Different sockets / NUMA nodes" "diff_socket_numa" "$DIFF_SOCKET_PAIR"
run_handoff_case "Unpinned" "unpinned" "UNPINNED"

### ==================  Step 41: Task 5b — False Sharing (Packed vs Padded)  ========================
echo ""
echo "=== Step 41: Measuring False Sharing (Packed vs Padded, iters=$FS_ITERS_PER_THREAD, cache_line=${CACHE_LINE_SIZE}B) ==="
echo "variant,N,iters_per_thread,cache_line_bytes,time_s,cache_misses,total_incs,ok,perf_status" > "$FS_CSV"

{
    echo "TASK=5b_false_sharing"
    echo "TOTAL_ITERS=$TOTAL_ITERS"
    echo "CACHE_LINE_BYTES=$CACHE_LINE_SIZE"
    echo "ITERS_PER_THREAD=$FS_ITERS_PER_THREAD"
    echo "H=$H"
    echo ""
    printf "%-10s %-14s %-14s %-18s %-18s\n" \
        "Threads" "Packed time" "Padded time" "Packed cache misses" "Padded cache misses"
} > "$FS_TXT"

USE_PERF=0
PERF_PREFIX=()
if command -v perf >/dev/null 2>&1; then
    if perf stat -e cache-misses true >/dev/null 2>&1; then
        USE_PERF=1
    elif sudo -n perf stat -e cache-misses true >/dev/null 2>&1 || { sudo -v && sudo perf stat -e cache-misses true >/dev/null 2>&1; }; then
        USE_PERF=1
        PERF_PREFIX=(sudo)
    fi
fi

RAW_FS_N=(2 4 "$H")
FS_THREADS=()
for n_item in "${RAW_FS_N[@]}"; do
    if [[ "$n_item" -lt 1 ]]; then
        continue
    fi
    dup=0
    for existing in "${FS_THREADS[@]:-}"; do
        if [[ "$existing" == "$n_item" ]]; then
            dup=1
            break
        fi
    done
    if [[ "$dup" -eq 0 ]]; then
        FS_THREADS+=("$n_item")
    fi
done

run_fs_variant() {
    local mode="$1"
    local n_th="$2"
    local run_out="$RES_DIR/fs_${mode}_N${n_th}.out"
    local perf_log="$PERF_DIR/perf_fs_${mode}_N${n_th}.log"

    local p_misses="N/A"
    local p_status="no_perf"
    local rc=0

    set +e
    if [[ "$USE_PERF" -eq 1 ]]; then
        "${PERF_PREFIX[@]}" perf stat -o "$perf_log" -e cache-misses \
            "$BIN_FS" "$mode" "$n_th" "$FS_ITERS_PER_THREAD" "$CACHE_LINE_SIZE" > "$run_out"
        rc=$?
        if [[ "$rc" -eq 0 && -f "$perf_log" ]]; then
            p_misses=$(awk '/cache-misses/ { gsub(/,/, "", $1); print $1; exit }' "$perf_log")
            [[ -z "$p_misses" ]] && p_misses="N/A"
            p_status="OK"
        else
            p_status="perf_warn(rc=$rc)"
        fi
    else
        "$BIN_FS" "$mode" "$n_th" "$FS_ITERS_PER_THREAD" "$CACHE_LINE_SIZE" > "$run_out"
        rc=$?
    fi
    set -e

    if [[ "$rc" -ne 0 ]]; then
        echo "Error: false_sharing failed (rc=$rc) mode=$mode N=$n_th" >&2
        exit "$rc"
    fi

    local elapsed_s sum_val exp_val ok_flag
    read -r elapsed_s sum_val exp_val ok_flag <<< "$(< "$run_out")"
    rm -f "$run_out"

    echo "$mode,$n_th,$FS_ITERS_PER_THREAD,$CACHE_LINE_SIZE,$elapsed_s,$p_misses,$sum_val,$ok_flag,$p_status" >> "$FS_CSV"
    printf "%s %s\n" "$elapsed_s" "$p_misses"
}

for N in "${FS_THREADS[@]}"; do
    read -r packed_t packed_cm <<< "$(run_fs_variant "packed" "$N")"
    read -r padded_t padded_cm <<< "$(run_fs_variant "padded" "$N")"

    printf "%-10s %-14s %-14s %-18s %-18s\n" \
        "$N" "${packed_t}s" "${padded_t}s" "$packed_cm" "$padded_cm" | tee -a "$FS_TXT"
done

echo ""
echo "Task 5a results saved to $HANDOFF_TXT and $HANDOFF_CSV"
echo "Task 5b results saved to $FS_TXT and $FS_CSV"