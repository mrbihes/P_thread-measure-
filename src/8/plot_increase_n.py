#!/usr/bin/env python3


import argparse
import csv
import math
import os
import statistics
from pathlib import Path
from typing import Dict, List, Optional, Tuple

import matplotlib.pyplot as plt


LOCK_ORDER = ["tas", "ttas", "ttas_backoff", "ticket", "pthread_mutex"]
LOCK_LABELS = {
    "tas": "TAS",
    "ttas": "TTAS",
    "ttas_backoff": "TTAS + backoff",
    "ticket": "Ticket",
    "pthread_mutex": "pthread_mutex",
}
F_VALUES = [0.5, 0.1]


def parse_serial_baselines(summary_path: Path, csv_path: Path) -> Dict[float, float]:

    serial_times: Dict[float, float] = {}

    if summary_path.exists():
        with summary_path.open("r", encoding="utf-8") as fh:
            for line in fh:
                line = line.strip()
                if line.startswith("T_serial_F0.5_median="):
                    val = float(line.split("=", 1)[1].strip())
                    serial_times[0.5] = val
                elif line.startswith("T_serial_F0.1_median="):
                    val = float(line.split("=", 1)[1].strip())
                    serial_times[0.1] = val

    # Fallback if serial runs were recorded directly in CSV under lock='serial'
    grouped_serial: Dict[float, List[float]] = {0.5: [], 0.1: []}
    with csv_path.open("r", encoding="utf-8", newline="") as fh:
        reader = csv.DictReader(fh)
        for row in reader:
            lock = (row.get("lock") or "").strip().lower()
            if lock != "serial":
                continue
            time_str = (row.get("time_s") or "").strip()
            if time_str in ("", "time_out", "NA", "N/A"):
                continue
            f_val = float(row["F"])
            grouped_serial.setdefault(f_val, []).append(float(time_str))

    for f_val, times in grouped_serial.items():
        if f_val not in serial_times and times:
            serial_times[f_val] = statistics.median(times)

    missing = [f for f in F_VALUES if f not in serial_times]
    if missing:
        raise ValueError(
            f"Missing serial reference times for F={missing}. "
            f"Ensure {summary_path} exists or serial rows are in {csv_path}."
        )

    return serial_times


def read_run_times(csv_path: Path) -> Dict[Tuple[float, str, int], List[Optional[float]]]:
    runs: Dict[Tuple[float, str, int], List[Optional[float]]] = {}

    with csv_path.open("r", encoding="utf-8", newline="") as fh:
        reader = csv.DictReader(fh)
        for row in reader:
            lock = (row.get("lock") or "").strip().lower()
            if not lock or lock == "serial":
                continue
            n_val = int(row["N"])
            f_val = float(row["F"])
            time_str = (row.get("time_s") or "").strip()

            key = (f_val, lock, n_val)
            runs.setdefault(key, [])

            if time_str in ("", "time_out", "NA", "N/A"):
                runs[key].append(None)
            else:
                runs[key].append(float(time_str))

    return runs


def compute_medians(
    runs: Dict[Tuple[float, str, int], List[Optional[float]]]
) -> Dict[Tuple[float, str, int], Optional[float]]:
    """Compute median execution time per (F, lock, N). Returns None if any repetition timed out."""
    medians: Dict[Tuple[float, str, int], Optional[float]] = {}
    for key, vals in runs.items():
        if not vals or any(v is None for v in vals):
            medians[key] = None
        else:
            medians[key] = statistics.median([v for v in vals if v is not None])
    return medians


def amdahl_theoretical(f: float, n: int, h: int) -> float:
    eff_n = min(n, h)
    return 1.0 / (f + (1.0 - f) / eff_n)


def karp_flatt(speedup: float, n: int, h: int) -> Optional[float]:
    if n < 2 or n > h or speedup <= 0.0:
        return None
    return ((1.0 / speedup) - (1.0 / n)) / (1.0 - (1.0 / n))


def write_metrics_table(
    out_csv: Path,
    thread_counts: List[int],
    serial_times: Dict[float, float],
    medians: Dict[Tuple[float, str, int], Optional[float]],
    h: int,
) -> None:
    """Save computed median times, Amdahl limit, speedup S(N), and Karp-Flatt e(N) to CSV."""
    out_csv.parent.mkdir(parents=True, exist_ok=True)
    with out_csv.open("w", encoding="utf-8", newline="") as fh:
        writer = csv.writer(fh)
        writer.writerow([
            "F",
            "lock",
            "N",
            "median_time_s",
            "t_serial_s",
            "amdahl_smax",
            "speedup",
            "karp_flatt",
        ])
        for f_val in F_VALUES:
            t_ser = serial_times[f_val]
            locks_present = sorted(
                {k[1] for k in medians if math.isclose(k[0], f_val)},
                key=lambda x: (LOCK_ORDER.index(x) if x in LOCK_ORDER else len(LOCK_ORDER), x),
            )
            for lock in locks_present:
                for n_val in thread_counts:
                    s_max = amdahl_theoretical(f_val, n_val, h)
                    med_t = medians.get((f_val, lock, n_val))
                    if med_t is None or med_t <= 0.0:
                        writer.writerow([
                            f_val,
                            lock,
                            n_val,
                            "time_out",
                            f"{t_ser:.9f}",
                            f"{s_max:.6f}",
                            "time_out",
                            "NA",
                        ])
                    else:
                        speedup = t_ser / med_t
                        kf = karp_flatt(speedup, n_val, h)
                        kf_str = f"{kf:.6f}" if kf is not None else "NA"
                        writer.writerow([
                            f_val,
                            lock,
                            n_val,
                            f"{med_t:.6f}",
                            f"{t_ser:.9f}",
                            f"{s_max:.6f}",
                            f"{speedup:.6f}",
                            kf_str,
                        ])


def plot_speedup_for_f(
    f_val: float,
    thread_counts: List[int],
    serial_times: Dict[float, float],
    medians: Dict[Tuple[float, str, int], Optional[float]],
    h: int,
    out_path: Path,
) -> None:
    t_ser = serial_times[f_val]
    fig, ax = plt.subplots(figsize=(8.5, 5.2))

    locks_present = sorted(
        {k[1] for k in medians if math.isclose(k[0], f_val)},
        key=lambda x: (LOCK_ORDER.index(x) if x in LOCK_ORDER else len(LOCK_ORDER), x),
    )

    for lock in locks_present:
        xs: List[int] = []
        ys: List[float] = []
        for n_val in thread_counts:
            med_t = medians.get((f_val, lock, n_val))
            if med_t is not None and med_t > 0.0:
                xs.append(n_val)
                ys.append(t_ser / med_t)
        if xs:
            label = LOCK_LABELS.get(lock, lock)
            ax.plot(xs, ys, marker="o", linewidth=2.0, label=label)

    # Theoretical Amdahl speedup curve (capped at H for N > H)
    amdahl_ys = [amdahl_theoretical(f_val, n_val, h) for n_val in thread_counts]
    ax.plot(
        thread_counts,
        amdahl_ys,
        linestyle="--",
        marker="s",
        linewidth=2.0,
        color="black",
        label=f"Amdahl theoretical (F={f_val}, H={h})",
    )

    ax.set_title(f"Measured vs. Theoretical Amdahl Speedup (F = {f_val})")
    ax.set_xlabel("Number of threads (N)")
    ax.set_ylabel("Measured speedup S(N) = T_serial / T_lock(N)")
    ax.set_xticks(thread_counts)
    ax.set_xticklabels([str(n) for n in thread_counts])
    ax.grid(True, linestyle=":", alpha=0.6)
    ax.legend(loc="best", frameon=True)

    fig.tight_layout()
    out_path.parent.mkdir(parents=True, exist_ok=True)
    fig.savefig(out_path, dpi=150)
    plt.close(fig)


def main() -> None:
    parser = argparse.ArgumentParser(description="Plot Amdahl speedup graphs from benchmark CSVs.")
    parser.add_argument(
        "--csv",
        type=Path,
        default=Path("res/8/amdahl_sweep_runs.csv"),
        help="Path to benchmark runs CSV (default: res/8/amdahl_sweep_runs.csv)",
    )
    parser.add_argument(
        "--summary",
        type=Path,
        default=Path("res/8/amdahl_summary.txt"),
        help="Path to summary file containing serial median baselines (default: res/8/amdahl_summary.txt)",
    )
    parser.add_argument(
        "--out-dir",
        type=Path,
        default=Path("report"),
        help="Output directory for generated graphs (default: report)",
    )
    parser.add_argument(
        "--metrics-csv",
        type=Path,
        default=Path("res/8/computed_metrics.csv"),
        help="Output CSV path for computed medians, speedup, and Karp-Flatt (default: res/8/computed_metrics.csv)",
    )
    parser.add_argument(
        "--h",
        type=int,
        default=6,
        help="Hardware thread count H (default: 6)",
    )
    args = parser.parse_args()

    if not args.csv.exists():
        raise FileNotFoundError(f"CSV file not found: {args.csv}")

    serial_times = parse_serial_baselines(args.summary, args.csv)
    runs = read_run_times(args.csv)
    medians = compute_medians(runs)

    thread_counts = sorted({k[2] for k in medians})
    if not thread_counts:
        raise ValueError(f"No lock benchmark rows found in {args.csv}")

    write_metrics_table(args.metrics_csv, thread_counts, serial_times, medians, args.h)

    for f_val in F_VALUES:
        f_tag = str(f_val).replace(".", "_")
        out_file = args.out_dir / f"speedup_F{f_tag}.png"
        plot_speedup_for_f(f_val, thread_counts, serial_times, medians, args.h, out_file)

    print(f"Computed metrics saved to: {args.metrics_csv}")
    print(f"Graphs saved to: {args.out_dir / 'speedup_F0_5.png'} and {args.out_dir / 'speedup_F0_1.png'}")


if __name__ == "__main__":
    main()