
#!/bin/bash

RESULT_FILE_CACHE="res/cache-line-size.txt"
RESULT_FILE_GOVERNOR="res/governor.txt"
RESULT_FILE_LSCPU="res/lscpu.txt"
RESULT_FILE_LSCPU_E="res/lscpu-e.txt"

rm -rf ./build ./res
mkdir -p ./build ./res

echo -e "called 0_initial.sh \n"
 
echo -e "installing the required packages... \n"

sudo apt install build-essential linux-tools-generic

echo -e "finding the system information... \n" 

lscpu > $RESULT_FILE_LSCPU

lscpu -e  > $RESULT_FILE_LSCPU_E

echo -e "cpu information saved to "$RESULT_FILE_LSCPU" and "$RESULT_FILE_LSCPU_E" \n"

cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor \
    > $RESULT_FILE_GOVERNOR 2>&1

echo -e "frequency governor information saved to "$RESULT_FILE_GOVERNOR" \n"

echo "$(getconf LEVEL1_DCACHE_LINESIZE) Bytes" > $RESULT_FILE_CACHE 2>&1

echo -e "cache line size information saved to "$RESULT_FILE_CACHE" \n"