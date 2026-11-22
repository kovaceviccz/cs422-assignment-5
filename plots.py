"""Plot median completion times and the middle half of the timed trials."""

import csv
from collections import defaultdict
from pathlib import Path

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib.lines import Line2D
import numpy as np

from benchmark import FIXED_BYTES, RANKS, REPEATS, SIZES

GROUPS = {"allgather": ("Ring", "Recursive doubling", "Swing"),
          "broadcast": ("Binary tree", "Binomial tree")}
STYLES = [("#184e78", "o", "-"), ("#a34520", "s", "--"), ("#227357", "^", "-.")]


def format_axes(ax, group, sizes, x):
    ax.set(xscale="log", yscale="log", ylabel="Completion time (ms)")
    if sizes:
        ax.set_xticks(x, ["1K", "4K", "16K", "64K", "256K", "1M", "4M", "8M"])
        ax.set_xlabel(("Contribution per rank" if group == "allgather" else "Root message")
                      + " (K = KiB, M = MiB)")
    else:
        ax.set_xticks(x, list(map(str, x)))
        ax.set_xlabel("Number of ranks")
    bottom, top = ax.get_ylim()
    ticks = [k * 10.0 ** e for e in range(-6, 7) for k in (1, 2, 5)
             if bottom <= k * 10.0 ** e <= top]
    if len(ticks) <= 9:
        ax.set_yticks(ticks, [f"{t:g}" for t in ticks])
    ax.minorticks_off()
    ax.grid(axis="y", alpha=.22)


def make_plots(directory: Path):
    cells = defaultdict(dict)
    for n in RANKS:
        with (directory / f"{n}-ranks.csv").open() as stream:
            for row in csv.DictReader(stream):
                assert int(row["ranks"]) == n
                key = (n, int(row["bytes"]), row["algorithm"])
                trial = int(row["trial"])
                if trial in cells[key]:
                    raise ValueError(f"Duplicate trial in {key}")
                cells[key][trial] = int(row["max_elapsed_ns"]) / 1e6

    summary = []
    for group, names in GROUPS.items():
        for sweep in ("size", "ranks"):
            sizes = sweep == "size"
            x = SIZES if sizes else RANKS
            fig, ax = plt.subplots(figsize=(6.8, 2.6), layout="constrained")
            for name, (color, marker, line) in zip(names, STYLES):
                q = []
                for value in x:
                    n, b = (8, value) if sizes else (value, FIXED_BYTES)
                    samples = cells[n, b, name]
                    if set(samples) != set(range(REPEATS)) or min(samples.values()) <= 0:
                        raise ValueError(f"Invalid measurements for {name}, {n} ranks, {b} bytes")
                    q.append(np.percentile(list(samples.values()), (25, 50, 75)))
                    summary.append((group, sweep, n, b, name, *q[-1]))
                low, median, high = np.array(q).T
                ax.fill_between(x, low, high, color=color, alpha=.12, linewidth=0)
                ax.plot(x, median, color=color, marker=marker, markersize=4,
                        linestyle=line, linewidth=1.5, label=name)
            format_axes(ax, group, sizes, x)
            ax.legend(frameon=False, fontsize=8, loc="best")
            fig.savefig(directory / f"{group}-{sweep}.pdf")
            plt.close(fig)
    with (directory / "summary.csv").open("w", newline="") as stream:
        writer = csv.writer(stream)
        writer.writerow(("operation", "sweep", "ranks", "bytes", "algorithm", "q25_ms",
                         "median_ms", "q75_ms"))
        writer.writerows(summary)


def make_comparison_plots(results: Path):
    """Compare the two archived runs on the same axes for each sweep."""
    setups = []
    for label, directory, line in (("Loopback", results, "-"),
                                   ("Physical ring", results / "physical-ring", "--")):
        intervals = {}
        with (directory / "summary.csv").open() as stream:
            for row in csv.DictReader(stream):
                key = (row["sweep"], int(row["ranks"]), int(row["bytes"]), row["algorithm"])
                intervals[key] = tuple(float(row[field]) for field in ("q25_ms", "median_ms", "q75_ms"))
        setups.append((label, line, intervals))

    destination = results / "comparison"
    destination.mkdir(exist_ok=True)
    for group, names in GROUPS.items():
        algorithm_keys = [
            Line2D([], [], color=color, marker=marker, linestyle="None", label=name)
            for name, (color, marker, _) in zip(names, STYLES)
        ]
        setup_keys = [
            Line2D([], [], color="#333333", linestyle=line, label=label)
            for label, line, _ in setups
        ]
        keys = algorithm_keys + setup_keys
        for sweep in ("size", "ranks"):
            sizes = sweep == "size"
            x = SIZES if sizes else RANKS
            points = [(8, value) if sizes else (value, FIXED_BYTES) for value in x]
            fig, ax = plt.subplots(figsize=(6.8, 2.4), layout="constrained")
            for _, line, intervals in setups:
                for name, (color, marker, _) in zip(names, STYLES):
                    low, median, high = zip(*(intervals[sweep, n, b, name] for n, b in points))
                    ax.fill_between(x, low, high, color=color, alpha=.12, linewidth=0)
                    ax.plot(x, median, color=color, marker=marker, markersize=3.8,
                            markerfacecolor="white" if line == "--" else color,
                            linestyle=line, linewidth=1.35)
            format_axes(ax, group, sizes, x)
            ax.legend(handles=keys, ncol=len(keys), loc="lower center",
                      bbox_to_anchor=(.5, 1.01), frameon=False, fontsize=8)
            fig.savefig(destination / f"{group}-{sweep}.pdf")
            plt.close(fig)
    return destination
