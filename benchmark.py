"""Launch with torchrun locally or one worker per RANK on the isolated LAN."""

import argparse
import csv
from datetime import timedelta
import os
from pathlib import Path
import time

import torch
import torch.distributed as dist

from collectives import (binary_tree, binomial_tree, doubling, doubling_plan,
                         recursive_peer, ring, swing_peer)

RANKS = (2, 4, 8, 16)
FIXED_BYTES = 256 * 1024
SIZES = (1024, 4096, 16384, 65536, FIXED_BYTES, 1024**2, 4 * 1024**2, 8 * 1024**2)
WARMUPS = 2
REPEATS = 15


def measure(size, rank, ranks, check_only, explain=False):
    block = torch.arange(size, dtype=torch.uint8)
    expected = torch.stack([block + r for r in range(ranks)])
    result = torch.empty_like(expected)
    work = torch.empty_like(expected)
    message = torch.empty_like(block)
    local = expected[rank].clone()
    recursive = doubling_plan(rank, ranks, recursive_peer)
    swing = doubling_plan(rank, ranks, swing_peer)
    operations = [
        ("Ring", lambda: ring(local, result, rank, ranks)),
        ("Recursive doubling", lambda: doubling(local, result, work, recursive)),
        ("Swing", lambda: doubling(local, result, work, swing)),
        ("Binary tree", lambda: binary_tree(message, rank, ranks)),
        ("Binomial tree", lambda: binomial_tree(message, rank, ranks)),
    ]
    if explain and rank == 0:
        schedule = collective_schedule(ranks, recursive[0], swing[0])
    rows = []
    trials = range(1) if check_only else range(-WARMUPS, REPEATS)
    for trial in trials:
        offset = trial % len(operations)
        for name, run in operations[offset:] + operations[:offset]:
            gather = name in ("Ring", "Recursive doubling", "Swing")
            if explain and rank == 0:
                collective = "allgather" if gather else "broadcast"
                component = f"{collective}.{name.lower().replace(' ', '-')}"
                print(f"START {component} {schedule[name]}", flush=True)
            if gather:
                result.fill_(255)
                work.fill_(255)
            elif rank == 0:
                message.copy_(block)
            else:
                message.fill_(255)
            dist.barrier()
            start = time.perf_counter_ns()
            run()
            elapsed = time.perf_counter_ns() - start
            maximum = torch.tensor(elapsed, dtype=torch.int64)
            dist.reduce(maximum, dst=0, op=dist.ReduceOp.MAX)
            actual, reference = (result, expected) if gather else (message, block)
            if not torch.equal(actual, reference):
                raise ValueError(f"{name} returned incorrect data on rank {rank}")
            if explain:
                dist.barrier()
                if rank == 0:
                    print(f"PASS {component} Verified on all {ranks} ranks. "
                          f"Maximum rank time {maximum.item() / 1e6:.3f} ms.",
                          flush=True)
            if rank == 0 and trial >= 0:
                rows.append((ranks, size, name, trial, maximum.item()))
    return rows


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    parser.add_argument("--check", action="store_true", help="one correctness trial at 1 KiB")
    parser.add_argument("--explain", action="store_true", help="log each collective during --check")
    args = parser.parse_args()
    if args.explain and not args.check:
        parser.error("--explain requires --check")
    torch.set_num_threads(1)
    dist.init_process_group("gloo", timeout=timedelta(seconds=180))
    try:
        rank, ranks = dist.get_rank(), dist.get_world_size()
        sizes = SIZES if ranks == 8 else (FIXED_BYTES,)
        if args.check:
            sizes = (1024,)
        rows = []
        for size in sizes:
            rows.extend(measure(size, rank, ranks, args.check, args.explain))
            if rank == 0:
                print(f"PASS gloo All five collectives passed with {ranks} ranks and {size} bytes.", flush=True)
        dist.barrier()
        if rank == 0:
            args.directory.mkdir(parents=True, exist_ok=True)
            filename = args.directory / f"{ranks}-ranks.csv"
            temporary = filename.with_suffix(f".{os.getpid()}.tmp")
            with temporary.open("w", newline="") as stream:
                writer = csv.writer(stream)
                writer.writerow(("ranks", "bytes", "algorithm", "trial", "max_elapsed_ns"))
                writer.writerows(rows)
            temporary.replace(filename)
    finally:
        dist.destroy_process_group()


def collective_schedule(ranks, recursive_partners, swing_partners):
    recursive = ", ".join(map(str, recursive_partners)) or "none"
    swing = ", ".join(map(str, swing_partners)) or "none"
    children = ", ".join(map(str, range(1, min(3, ranks)))) or "none"
    strides = ", ".join(str(1 << level) for level in range(ranks.bit_length() - 1)) or "none"
    return {
        "Ring": f"{ranks - 1} rounds of one-block sends to the successor and receives from the predecessor.",
        "Recursive doubling": f"Rank 0 exchanges with {recursive}. Partner distance halves as block count doubles.",
        "Swing": f"Rank 0 exchanges with {swing} using alternating offsets. Block count doubles each round.",
        "Binary tree": f"Each rank forwards to children 2r+1 and 2r+2 when present. Rank 0 sends to {children}.",
        "Binomial tree": f"Each informed rank sends to a new rank. The strides are {strides}.",
    }


if __name__ == "__main__":
    main()
