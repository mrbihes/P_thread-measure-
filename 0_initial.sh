
#!/bin/bash

RESULT_FILE_CACHE="res/0/cache-line-size.txt"
RESULT_FILE_GOVERNOR="res/0/governor.txt"
RESULT_FILE_LSCPU="res/0/lscpu.txt"
RESULT_FILE_LSCPU_E="res/0/lscpu-e.txt"

rm -rf ./build ./res
mkdir -p ./build ./res
mkdir -p ./res/0 ./res/1 ./res/2 ./res/3 ./build/1 ./build/2 ./build/3
mkdir -p ./res/4 ./res/5 ./build/4 ./build/5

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