"""Run the local rank and size sweeps, then plot their completion times."""

import argparse
from datetime import datetime
import os
from pathlib import Path
import subprocess
import sys

from benchmark import RANKS
from plots import make_comparison_plots, make_plots


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--plot", type=Path, help="plot a completed local or LAN run")
    mode.add_argument("--compare", action="store_true", help="plot the two archived runs together")
    args = parser.parse_args()
    if args.compare:
        print(make_comparison_plots(Path("results")))
        sys.exit()
    if args.plot:
        directory = args.plot
    else:
        directory = Path("runs") / datetime.now().strftime("%Y%m%d-%H%M%S-%f")
        directory.mkdir(parents=True)
        env = dict(os.environ, GLOO_SOCKET_IFNAME="lo", OMP_NUM_THREADS="1", OPENBLAS_NUM_THREADS="1")
        for ranks in RANKS:
            subprocess.run([sys.executable, "-m", "torch.distributed.run", "--standalone",
                            f"--nproc-per-node={ranks}", "benchmark.py", str(directory)],
                           env=env, check=True)
    make_plots(directory)
    print(directory)
