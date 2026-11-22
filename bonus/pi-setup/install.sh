#!/usr/bin/env bash
set -euo pipefail

node=${1:-}
case "$node" in
  2|3|4|5) ;;
  *) printf 'Usage: bash bonus/pi-setup/install.sh NODE (2 through 5)\n' >&2; exit 2 ;;
esac

project=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
cache="$HOME/.cache/cs422-pi-setup"
remote="kovacevic@10.85.1.$node"
ssh_options=(
  -F /dev/null -i "$HOME/.ssh/cs422_ring_ed25519"
  -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=5
  -o "UserKnownHostsFile=$cache/known_hosts" -o StrictHostKeyChecking=accept-new
)
wheels=("$cache/wheels-aarch64/"*.whl)
tcpdump="$cache/tcpdump_4.99.5-2_arm64.deb"
if [[ ! -f ${wheels[0]} || ! -f $tcpdump ]]; then
  printf 'Prepare the ARM64 wheels and tcpdump package in %s first.\n' "$cache" >&2
  exit 1
fi
printf '%s  %s\n' 46c6c212edf2a1b08f1b3be39a29ada0605aca37b0daa17b346972d6286cdf00 "$tcpdump" | sha256sum --check --status

if [[ $(ssh "${ssh_options[@]}" "$remote" hostname) != "n$node" ]]; then
  printf 'Expected to reach hostname n%s over Ethernet.\n' "$node" >&2
  exit 1
fi

epoch=$(date +%s)
ssh "${ssh_options[@]}" "$remote" "sudo -n date --set=@$epoch >/dev/null && mkdir -p cs422-assignment-5 .cache/cs422-pi-setup/wheels-aarch64"
tar -C "$project" -cf - README.md assignment5.py benchmark.py collectives.py plots.py requirements.txt \
  bonus/README.md bonus/configure_ring.py bonus/run.py |
  ssh "${ssh_options[@]}" "$remote" 'tar -C cs422-assignment-5 -xf -'
scp -q "${ssh_options[@]}" "${wheels[@]}" "$remote:.cache/cs422-pi-setup/wheels-aarch64/"
scp -q "${ssh_options[@]}" "$tcpdump" "$project/bonus/pi-setup/requirements-arm64.txt" \
  "$remote:.cache/cs422-pi-setup/"

ssh "${ssh_options[@]}" "$remote" bash -s <<'REMOTE'
set -euo pipefail
cache="$HOME/.cache/cs422-pi-setup"
cd "$HOME/cs422-assignment-5"
python3 -m venv .venv
.venv/bin/python -m pip --disable-pip-version-check install --no-index --no-compile \
  --find-links "$cache/wheels-aarch64" --require-hashes -r "$cache/requirements-arm64.txt"
for attempt in {1..24}; do
  if result=$(sudo -n env LC_ALL=C dpkg -i "$cache/tcpdump_4.99.5-2_arm64.deb" 2>&1); then
    printf '%s\n' "$result"
    break
  fi
  if (( attempt == 24 )) || [[ $result != *'lock was locked'* ]]; then
    printf '%s\n' "$result" >&2
    exit 1
  fi
  if (( attempt == 1 )); then printf 'Waiting for the package manager lock.\n'; fi
  sleep 5
done
.venv/bin/python -c 'import torch; assert torch.distributed.is_gloo_available(); print(f"PyTorch {torch.__version__}: Gloo available")'
REMOTE
