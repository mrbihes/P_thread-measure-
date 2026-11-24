#!/bin/bash

SOURCE="src/1/benchmark_0S.c"
ASM_FILE="build/1/benchmark_0S.s"
EXE_FILE="build/1/benchmark_0S"
RESULT_FILE="res/1/calibrated_iterations.txt"

HASH_CONSTANT="1099511628211"

TARGET_TIME=2.0
TOLERANCE=0.05

TOTAL_ITERS=1000000
MAX_ATTEMPTS=15

rm -f "$ASM_FILE" "$EXE_FILE" "$RESULT_FILE"

echo -e "called 1_benchmark.sh \n"
echo "Target time: $TARGET_TIME seconds"
echo "Accepted range: $MIN_TIME - $MAX_TIME seconds"


# ==================  Generate assembly  ========================

echo
echo "Generating assembly..."

gcc -std=c11 -O2 -pthread -S "$SOURCE" -o "$ASM_FILE" || exit 1

# ====================== Check hashing constant ====================


echo
echo "Checking hashing constant..."

MATCH=$(grep -nF "$HASH_CONSTANT" "$ASM_FILE")

if [ -z "$MATCH" ]; then
    echo "ERROR: Hashing constant not found!"
    exit 1
fi

echo "SUCCESS: Hashing constant found."
echo "Complete matching line:"
echo "$MATCH"

# ===================== Compile executable =====================

echo
echo "[3] Compiling C program..."

gcc -std=c11 -O2 -pthread "$SOURCE" -o "$EXE_FILE" || exit 1

echo "Compilation successful."

# ======================= Manual calibration ===================

echo
echo "Starting manual calibration..."

while true
do
    echo
    echo "------------------------------------------"
    echo "TOTAL_ITERS: $TOTAL_ITERS"
    echo "------------------------------------------"

    OUTPUT=$("$EXE_FILE" "$TOTAL_ITERS" 2>&1)
    STATUS=$?

    if [ "$STATUS" -ne 0 ]; then
        echo "ERROR: Benchmark execution failed!"
        echo "$OUTPUT"
        exit 1
    fi

    echo "$OUTPUT"

    ELAPSED=$(echo "$OUTPUT" | awk '
        /Execution time:/ {
            print $3
            exit
        }
    ')

    if ! [[ "$ELAPSED" =~ ^[0-9]+([.][0-9]+)?$ ]]; then
        echo "ERROR: Could not extract execution time."
        exit 1
    fi

    echo
    echo "Measured time: $ELAPSED seconds"

    read -r -p "Is this execution time good? (y/n): " ANSWER

    if [[ "$ANSWER" == "y" || "$ANSWER" == "Y" ]]; then

        echo
        echo "SUCCESS: Benchmark configuration accepted!"

        echo "TOTAL_ITERS=$TOTAL_ITERS | TIME=${ELAPSED}s" \
            >> "$RESULT_FILE"

        echo "Saved to $RESULT_FILE"
        break

    elif [[ "$ANSWER" == "n" || "$ANSWER" == "N" ]]; then

        echo
        read -r -p "Enter a new iteration count: " NEW_ITERS

        
        NEW_ITERS=${NEW_ITERS//_/}

        
        if [[ ! "$NEW_ITERS" =~ ^[0-9]+$ ]] || \
           [ "$NEW_ITERS" -lt 1 ]; then
            echo "ERROR: Please enter a valid positive integer."
            continue
        fi

        TOTAL_ITERS=$NEW_ITERS

    else
        echo "Please enter y or n."
    fi

done

echo

echo "==================== CALIBRATION FINISHED ======================"

