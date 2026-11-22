"""Prepare or write the Raspberry Pi OS card for one CS 422 ring node."""

import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
from tempfile import NamedTemporaryFile
from urllib.request import urlopen


PRESETS = Path(__file__).resolve().parent
CACHE = Path.home() / ".cache/cs422-pi-setup"
IMAGER = (
    "https://github.com/raspberrypi/rpi-imager/releases/download/v2.0.12/"
    "Raspberry_Pi_Imager-v2.0.12-desktop-x86_64.AppImage",
    "9589b1619b12008de8d2ed9e928d8d58901c1013f3305091c5cc238a5c9691e5",
)
IMAGE = (
    "https://downloads.raspberrypi.com/raspios_lite_arm64/images/"
    "raspios_lite_arm64-2026-12-02/2026-12-02-raspios-trixie-arm64-lite.img.xz",
    "db6f7b912393afd695b9488a6a78c61e891cd6af5bc4c00c0b394c6c6afd95eb",
)


def checksum(path):
    with path.open("rb") as file:
        return hashlib.file_digest(file, "sha256").hexdigest()


def verified_download(url, expected):
    path = CACHE / url.rsplit("/", 1)[-1]
    if path.is_file() and checksum(path) == expected:
        return path

    print(f"Downloading {path.name}", flush=True)
    with NamedTemporaryFile(dir=CACHE, delete=False) as file:
        temporary = Path(file.name)
        try:
            with urlopen(url, timeout=60) as response:
                shutil.copyfileobj(response, file)
            file.flush()
            if checksum(temporary) != expected:
                raise SystemExit(f"SHA-256 mismatch for {path.name}")
            temporary.replace(path)
        finally:
            temporary.unlink(missing_ok=True)
    return path


def card_details(device):
    info = subprocess.check_output(
        ["lsblk", "--json", "--bytes", "--nodeps", "--output", "PATH,SIZE,RM,RO,TYPE", str(device)],
        text=True,
    )
    disks = json.loads(info)["blockdevices"]
    if len(disks) != 1 or disks[0]["type"] != "disk" or not disks[0]["rm"] or disks[0]["ro"]:
        raise SystemExit("Select the whole writable removable card, such as /dev/sdb.")
    return disks[0]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("node", type=int, choices=range(2, 6))
    parser.add_argument("--device", type=Path, help="whole removable device, such as /dev/sdb")
    parser.add_argument("--public-key", type=Path, default=Path.home() / ".ssh/cs422_ring_ed25519.pub")
    args = parser.parse_args()

    subprocess.run(["ssh-keygen", "-lf", str(args.public_key)], check=True, stdout=subprocess.DEVNULL)
    public_key = args.public_key.read_text().strip()
    if len(public_key.splitlines()) != 1 or not public_key.startswith("ssh-ed25519 "):
        parser.error("--public-key must contain one Ed25519 public key")

    CACHE.mkdir(parents=True, exist_ok=True)
    for config in ("user-data", "network-config"):
        template = (PRESETS / f"{config}.in").read_text()
        data = template.replace("@NODE@", str(args.node)).replace("@PUBLIC_KEY@", json.dumps(public_key))
        (CACHE / f"n{args.node}-{config}").write_text(data)
    print(f"Prepared n{args.node} settings in {CACHE}", flush=True)
    if args.device is None:
        return

    device = args.device.resolve(strict=True)
    card = card_details(device)
    imager = verified_download(*IMAGER)
    image = verified_download(*IMAGE)
    imager.chmod(0o700)
    print(subprocess.check_output(["lsblk", "-o", "PATH,SIZE,LABEL,MOUNTPOINTS", str(device)], text=True))
    confirmation = input(f"Erase {device} ({card['size'] / 1024**3:.1f} GiB) for n{args.node}? Type {device}: ")
    if confirmation != str(device):
        raise SystemExit("Card write cancelled.")
    if args.device.resolve(strict=True) != device or card_details(device) != card:
        raise SystemExit("Card changed. Recheck the reader and run the command again.")

    subprocess.run([
        "sudo", str(imager), "--cli",
        "--cloudinit-userdata", str(CACHE / f"n{args.node}-user-data"),
        "--cloudinit-networkconfig", str(CACHE / f"n{args.node}-network-config"),
        str(image), str(device),
    ], check=True)


if __name__ == "__main__":
    main()
