"""Configure one dedicated Ethernet interface on an isolated five-node LAN."""

import argparse
import json
from pathlib import Path
import re
import subprocess


def address(node):
    return f"10.85.0.{node}"


def configure(node, device, macs):
    if len(macs) != 5 or len(set(macs)) != 5 or not all(
        re.fullmatch(r"(?:[0-9a-f]{2}:){5}[0-9a-f]{2}", mac) for mac in macs
    ):
        raise ValueError("Supply five distinct MAC addresses, one per line in node order")
    if not re.fullmatch(r"[a-zA-Z0-9_-]+", device) or device == "lo":
        raise ValueError("Use the dedicated Ethernet interface")
    if Path(f"/sys/class/net/{device}/address").read_text().strip() != macs[node - 1]:
        raise ValueError("This interface's MAC does not match the entry for this node")
    current = json.loads(subprocess.check_output(["ip", "-j", "-4", "addr", "show", "dev", device]))
    if any(a["local"] != address(node) or a["prefixlen"] != 32 for interface in current for a in interface["addr_info"]):
        raise ValueError("Use an isolated interface with no existing IPv4 configuration")

    def ip(*args):
        subprocess.run(["ip", *args], check=True)

    ip("link", "set", device, "up")
    ip("addr", "replace", address(node) + "/32", "dev", device)
    for key, value in [("ip_forward", 1), ("conf.all.send_redirects", 0),
                       (f"conf.{device}.send_redirects", 0), ("conf.all.accept_redirects", 0),
                       (f"conf.{device}.accept_redirects", 0)]:
        subprocess.run(["sysctl", "-qw", f"net.ipv4.{key}={value}"], check=True)
    for offset in (-1, 1):
        neighbor = (node - 1 + offset) % 5 + 1
        ip("route", "replace", address(neighbor) + "/32", "dev", device, "src", address(node))
        ip("neigh", "replace", address(neighbor), "lladdr", macs[neighbor - 1],
           "nud", "permanent", "dev", device)
    for offset in (-2, 2):
        destination = (node - 1 + offset) % 5 + 1
        hop = (node - 1 + (1 if offset > 0 else -1)) % 5 + 1
        ip("route", "replace", address(destination) + "/32", "via", address(hop),
           "dev", device, "src", address(node))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("node", type=int, choices=range(1, 6))
    parser.add_argument("interface")
    parser.add_argument("macs", type=Path)
    args = parser.parse_args()
    configure(args.node, args.interface, args.macs.read_text().lower().split())
