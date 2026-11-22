# CS 422 Assignment 5

Implementation and performance comparison of collective communication algorithms using PyTorch Gloo.

[Assignment report (PDF)](results/assignment-5-report.pdf)

## Setup

I ran the local benchmarks on x86-64 Linux with Python 3.12 and CPU-only PyTorch.

```sh
python3 -m venv .venv
.venv/bin/python -m pip install -r requirements.txt
```

## Run the benchmarks

From the repository root:

```sh
.venv/bin/python assignment5.py
```

This tests all five algorithms with 2, 4, 8 and 16 ranks, varying both message size and rank count. Trial times, summaries and plots are saved in a new directory under `runs/`.

The largest AllGather contribution is 8 MiB per rank. I ran the benchmarks on a machine with 32 GiB of RAM.

## Five-machine Ethernet ring (bonus)

For the bonus, I connected my laptop and four Raspberry Pi 3 Model B+ boards to a TP-Link TL-SG105 switch. Static IPv4 routes form a logical ring, with the machines forwarding packets between non-neighboring hosts.

![Laptop and four Raspberry Pis connected to the switch](bonus/setup.jpg)

I repeated the benchmarks on this network and compared the results with the local loopback runs.

[Hardware setup and demo instructions](bonus/README.md)

## Results

- [Original loopback measurements](results/)
- [Second loopback run](results/repeat/)
- [Ethernet ring measurements](results/physical-ring/)
- [Loopback vs. Ethernet comparison plots](results/comparison/)

Each CSV row records the longest rank duration for one trial in nanoseconds. The plots report execution times in milliseconds. The comparison plots use the first loopback run.

To regenerate the original plots:

```sh
.venv/bin/python assignment5.py --plot results
```

To regenerate the comparison plots:

```sh
.venv/bin/python assignment5.py --compare
```

To rebuild the report with [Typst](https://typst.app/):

```sh
typst compile report.typ results/assignment-5-report.pdf
```

## Implementation

- [collectives.py](collectives.py) — All five collective communication algorithms.
- [benchmark.py](benchmark.py) — Timing and byte-for-byte correctness checks on every rank.
- [assignment5.py](assignment5.py) — Runs the benchmarks and generates plots.
- [bonus/](bonus/) — Raspberry Pi setup, routing configuration and distributed benchmarks.
- [report.typ](report.typ) — Assignment report source.
