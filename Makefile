CC = gcc
CFLAGS = -std=c11 -O2 -pthread -D_DEFAULT_SOURCE
PAUSE = -DUSE_PAUSE
LOCKS = src/6/locks.c
INC = -Isrc/6
PYTHON = python3

.PHONY: all sweep plots

# Compile only.
all:
	mkdir -p $(addprefix build/,1 2 3 4 5 6 7 8 9)
	$(CC) $(CFLAGS) -include string.h -S src/1/benchmark_0S.c -o build/1/benchmark_0S.s
	$(CC) $(CFLAGS) -include string.h src/1/benchmark_0S.c -o build/1/benchmark_0S
	$(CC) $(CFLAGS) src/2/benchmark_1S.c -o build/2/benchmark_1S
	$(CC) $(CFLAGS) src/3/benchmark_0P.c -o build/3/benchmark_0P
	$(CC) $(CFLAGS) src/4/benchmark_1P.c -o build/4/benchmark_1P
	$(CC) $(CFLAGS) src/5/peterson_plain.c -o build/5/peterson_plain
	$(CC) $(CFLAGS) src/5/peterson_volatile.c -o build/5/peterson_volatile
	$(CC) $(CFLAGS) src/5/peterson_atomic.c -o build/5/peterson_atomic
	$(CC) $(CFLAGS) $(INC) $(PAUSE) src/6/benchmark_lock_zoo.c $(LOCKS) -o build/6/benchmark_lock_zoo
	$(CC) $(CFLAGS) $(INC) src/6/benchmark_lock_zoo.c $(LOCKS) -o build/6/benchmark_lock_zoo_nopause
	$(CC) $(CFLAGS) $(INC) $(PAUSE) src/7/measure_lock_zoo.c $(LOCKS) -lm -o build/7/measure_lock_zoo
	$(CC) $(CFLAGS) $(INC) $(PAUSE) src/8/amdahl_lock_sweep.c $(LOCKS) -o build/8/amdahl_lock_sweep
	$(CC) $(CFLAGS) $(INC) $(PAUSE) src/9/handoff.c $(LOCKS) -o build/9/handoff
	$(CC) $(CFLAGS) src/9/false_sharing.c -o build/9/false_sharing

# Scripts are sequential: later experiments consume calibration files.
# Archive previous measurements because scripts replace their own outputs.
sweep: all
	@test -s predictions.md || { echo 'Write predictions.md before the sweep.'; exit 1; }
	@test "$$(nproc)" = 6 || { echo 'Existing scripts assume H=6; review H and CPU placement before running on another machine.'; exit 1; }
	@backup=$$(mktemp -d backups/sweep.XXXXXXXX 2>/dev/null) || { mkdir -p backups; backup=$$(mktemp -d backups/sweep.XXXXXXXX); }; \
	for d in res report; do if [ -d "$$d" ]; then cp -a "$$d" "$$backup/" || exit 1; fi; done; \
	echo "Previous results archived in $$backup"
	mkdir -p $(addprefix res/,0 1 2 3 4 5 6 7 8 9)
	lscpu > res/0/lscpu.txt
	lscpu -e > res/0/lscpu-e.txt
	cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor > res/0/governor.txt 2>&1 || true
	getconf LEVEL1_DCACHE_LINESIZE > res/0/cache-line-size.txt
	# Reuse the existing manual iteration calibration, if available.
	test -s res/1/calibrated_iterations.txt || bash 1_benchmark.sh
	bash 2_find_w.sh
	bash 3_bad_way.sh
	bash 4_bad_way_change_c.sh
	bash 5_paterson.sh
	bash 6_lock_zoo.sh
	bash 7_Measurement_lock_zoo.sh
	bash 8_check_full_locks.sh
	bash 9_cache_effects.sh


plots:
	@test -s res/8/amdahl_sweep_runs.csv && test -s res/8/amdahl_summary.txt
	MPLBACKEND=Agg $(PYTHON) src/8/plot_increase_n.py --h "$$(sed -n 's/^H=//p' res/8/amdahl_summary.txt | head -n 1)"
	MPLBACKEND=Agg $(PYTHON) src/8/generate_analysis.py
