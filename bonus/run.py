"""Launch the benchmark from n1 over SSH using the five ring addresses."""

import argparse
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import shlex
import subprocess


def run_worker(rank, ranks, args):
    host = f"10.85.0.{node_for_rank(rank)}"
    # The other machines may use different Ethernet interface names.
    other = "10.85.0.2" if host == "10.85.0.1" else "10.85.0.1"
    worker = [".venv/bin/python", "benchmark.py", str(args.directory)]
    if args.check:
        worker.append("--check")
    if args.explain:
        worker.append("--explain")
    cmd = (f"cd {shlex.quote(args.project)} && "
           f"export GLOO_SOCKET_IFNAME=$(ip -o route get {other} | "
           "awk '{for(i=1;i<=NF;i++) if($i==\"dev\") print $(i+1)}') && "
           f"exec env MASTER_ADDR=10.85.0.1 MASTER_PORT=29685 WORLD_SIZE={ranks} "
           f"RANK={rank} OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 {shlex.join(worker)}")
    subprocess.run(["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10", host, cmd],
                   check=True)


def node_for_rank(rank):
    return 1 + rank % 5


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path, help="output directory on n1")
    parser.add_argument("--project", default="cs422-assignment-5",
                        help="repository path on each host, absolute or relative to home")
    parser.add_argument("--ranks", type=int, choices=(2, 4, 8, 16), nargs="+",
                        default=(2, 4, 8, 16))
    parser.add_argument("--check", action="store_true")
    parser.add_argument("--explain", action="store_true", help="log each collective during --check")
    args = parser.parse_args()
    if args.explain and not args.check:
        parser.error("--explain requires --check")
    for ranks in args.ranks:
        placement = {}
        for rank in range(ranks):
            placement.setdefault(node_for_rank(rank), []).append(str(rank))
        hosts = "  ".join(f"n{node} [{', '.join(group)}]" for node, group in placement.items())
        print(f"START gloo {ranks} ranks on {len(placement)} hosts. {hosts}", flush=True)
        with ThreadPoolExecutor(max_workers=ranks) as pool:
            jobs = [pool.submit(run_worker, r, ranks, args) for r in range(ranks)]
            for job in jobs:
                job.result()
