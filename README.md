# Locks, Contention, and Amdahl's Law — HW1

This repository contains the C benchmarks, Bash scripts, measurement data, and plotting code for the homework on multithreaded synchronization and performance.

The goal of the project is to understand how synchronization affects parallel-program performance. We first establish serial and parallel baselines, examine incorrect unsynchronized access and Peterson's algorithm, then compare several lock implementations. Finally, we study scalability, fairness, cache hand-off, and false sharing. The experiments help explain why adding threads does not always improve performance and how lock design and hardware behavior affect the result.

## Repository layout

```text
.
├── 0_initial.sh ... 9_cache_effects.sh   # Experiment workflow
├── Makefile                              # Build and automation targets
├── predictions.md                        # Predictions written before experiments
├── src/
│   ├── 1/                                # Serial benchmark
│   ├── 2/                                # Calibration benchmark
│   ├── 3/                                # Parallel benchmark / race experiment
│   ├── 4/                                # Shared-work configuration experiment
│   ├── 5/                                # Peterson: plain, volatile, atomic
│   ├── 6/                                # Lock Zoo and lock implementations
│   ├── 7/                                # Lock measurements and fairness
│   ├── 8/                                # Amdahl sweep and plotting script
│   └── 9/                                # Cache hand-off and false sharing
├── build/                                # Compiled executables and assembly
├── res/                                  # Raw measurements and performance logs
├── report/                               # Generated figures and report material
└── backups/                              # Previous result sets saved by Makefile
```

The exact files present in `build/`, `res/`, and `report/` depend on which targets and experiments have been run.

## Requirements

### System tools

- Linux with a C compiler (GCC recommended).
- GNU Make.
- POSIX threads (`pthread`), provided by the system C library/toolchain.
- Bash and common command-line tools (`awk`, `sed`, `timeout`, `lscpu`, `nproc`).
- Linux `perf` for hardware/software performance-counter measurements in the relevant experiments.
- Python 3 for plotting.

### Python dependencies and installation

Python 3 is required for plotting. The plotting and data-analysis environment includes Matplotlib, NumPy, and pandas. Their dependencies are listed in `requirements.txt`. The archived plotting scripts currently use Matplotlib plus Python standard-library modules; NumPy and pandas are included for the analysis/generation workflow and any scripts that import them.

Install the dependencies from the repository root:

```bash
python3 -m pip install -r requirements.txt
```

If your system restricts installing packages globally, create and activate a virtual environment first:

```bash
python3 -m venv .venv
source .venv/bin/activate
python -m pip install --upgrade pip
python -m pip install -r requirements.txt
```

Then run `make plots` in the same activated environment. You only need to install the Python requirements once per environment.

### Hardware and permissions

The supplied experiment scripts and Makefile assume **6 hardware threads (`H=6`)**. The `make sweep` and `make run-all` targets check `nproc` and stop if it does not report 6. If you use a different machine, review the `H`, CPU-affinity, and thread-count assumptions in the Bash scripts before running the experiments; do not simply remove the check without updating those assumptions.

Some `perf` events may be restricted by the Linux kernel's `perf_event_paranoid` setting or by a virtual-machine/container environment. If `perf` reports a permission error, the measurements that depend on those counters may be unavailable. Do not interpret missing counters as zero.

## Compiler options

The Makefile currently uses:

```make
-std=c11 -O2 -pthread -D_DEFAULT_SOURCE
```

It also uses `-DUSE_PAUSE` for selected lock builds, and `-include string.h` when compiling the serial benchmark/assembly. The options mean:

- `-std=c11`: compile as C11, including C11 atomics.
- `-O2`: enable common compiler optimizations without using the more aggressive `-ffast-math` option.
- `-pthread`: enable pthread-related compiler and linker support.
- `-D_DEFAULT_SOURCE`: expose the relevant default-source interfaces on the target Linux system.
- `-DUSE_PAUSE`: enable the project's optional spin-wait hint where the source uses this macro.

The current Makefile does **not** add `-march=native`. If you decide to use it, record that change in the report because it makes generated code specific to the CPU used for compilation. Do not use `-ffast-math`; it is prohibited by the assignment.

## Build and run

Run commands from the repository root, where the `Makefile` is located.

### 1. Compile the programs

```bash
make
```

This compiles the C programs into `build/`. It also emits assembly for the serial benchmark at `build/1/benchmark_0S.s`. It does not run the full experiments.

### 2. Run the experiment sweep

```bash
make sweep
```

This target builds the programs, checks that `predictions.md` exists and that the machine reports six hardware threads, backs up existing `res/` and `report/` directories, records hardware information, and runs the experiment scripts from Phase 1 (when calibration data is missing) through Phase 9. The scripts run sequentially because later experiments depend on earlier calibration/results.

If `res/1/calibrated_iterations.txt` already exists, `make sweep` reuses it. Otherwise, it runs `1_benchmark.sh` to perform the calibration step. Follow any prompts printed by the scripts.

### 3. Generate the Amdahl plots

```bash
make plots
```

This runs the Python plotting script using the value of `H` recorded in `res/8/amdahl_summary.txt`. In the Makefile currently included with this project, the script path is:

```text
src/8/plot_increase_n.py
```

If you rename that file (for example, to `src/8/generate_plots.py`), update the Python script path in the `plots` recipe in the Makefile as well. The plot target requires the Amdahl CSV and summary files to exist first; run `make sweep` before `make plots` if they are missing.

### 4. Run the complete workflow from initialization

```bash
make run-all
```

This target backs up existing `res/` and `report/` directories, runs `0_initial.sh`, rebuilds/runs the phases in order, and finishes by invoking `make plots`. **Use this target carefully:** the initialization script resets generated build/result directories. The Makefile creates a backup first, but you should still verify the backup path printed in the terminal before proceeding.

### Run an individual phase

You can also run a script directly, for example:

```bash
bash 5_paterson.sh
bash 6_lock_zoo.sh
bash 8_check_full_locks.sh
bash 9_cache_effects.sh
```

Run `make` first if the required executables are not already built. Individual scripts may have their own assumptions, prompts, and prerequisites.

## Results and reproducibility

- `predictions.md` records the expected behavior before comparing the locks.
- `res/` stores experimental outputs, CSV files, summaries, hardware information, and (where collected) individual `perf` logs.
- `report/` stores generated figures and report-related material.
- `build/` stores compiled executables and assembly output.
- `backups/` stores previous `res/` and `report/` directories created by the Makefile before a sweep or full run.

Keep the raw CSV files and `perf` logs. The plots and calculated summaries are derived outputs; they should not replace the original measurements. When comparing runs, record the CPU model, core/thread count, CPU affinity, compiler version and flags, kernel/environment, and whether the run was on bare metal or a virtual machine.

For reliable comparisons, run the same configurations under the same conditions, preserve all repetitions (including timeouts and correctness failures), and regenerate plots from the raw data after the experiments. A timeout or failed correctness check is an experimental outcome and should not be silently discarded.

## Troubleshooting

**`make sweep` says the machine must have 6 hardware threads**  
The supplied scripts assume `H=6`. Check `nproc` and the CPU/affinity assumptions before adapting the scripts for another machine.

**`perf` reports permission denied or unavailable events**  
Check Linux perf permissions and whether the environment exposes hardware counters. Record unavailable events as unavailable; do not replace them with zero values.

**`make plots` says CSV or summary files are missing**  
Run the experiment sweep first and verify that `res/8/amdahl_sweep_runs.csv` and `res/8/amdahl_summary.txt` exist.

**Python cannot import a plotting or analysis package**  
Install all project Python dependencies with `python3 -m pip install -r requirements.txt` in the same Python environment used by Make. This installs Matplotlib, NumPy, and pandas.

**A benchmark times out or reports a correctness mismatch**  
Preserve the output and log, note the configuration and repetition, and report it. Do not treat a timeout or mismatch as a successful measurement.

## Important notes

- Do not use `-ffast-math`.
- Do not combine old and new measurements if benchmark timing or synchronization code has changed; rerun the affected experiments and clearly distinguish datasets.
- The benchmark results depend on CPU architecture, operating-system scheduling, affinity, compiler version, and system load. Results from different machines are not directly interchangeable.
- This README describes the Makefile and file names in the supplied project archive. If you rename scripts or change build/run behavior, update this document and the Makefile together.