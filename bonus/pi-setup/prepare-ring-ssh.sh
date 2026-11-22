#!/usr/bin/env bash
set -euo pipefail

presets=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
cache="$HOME/.cache/cs422-pi-setup"
work="$cache/ring-ssh"
install -d -m0700 "$work"
umask 077

setup_ssh() {
  local node=$1
  shift
  ssh -F /dev/null -o BatchMode=yes -o ConnectTimeout=5 \
    -o "UserKnownHostsFile=$cache/known_hosts" -o StrictHostKeyChecking=yes \
    -o IdentitiesOnly=yes -i "$HOME/.ssh/cs422_ring_ed25519" "kovacevic@10.85.1.$node" "$@"
}

printf 'Host 10.85.0.1 10.85.0.2 10.85.0.3 10.85.0.4 10.85.0.5\n' > "$work/cs422_ring_config"
cat >> "$work/cs422_ring_config" <<'CONFIG'
    User kovacevic
    IdentityFile ~/.ssh/cs422_ring_ed25519
    IdentitiesOnly yes
    UserKnownHostsFile ~/.ssh/cs422_ring_known_hosts
    StrictHostKeyChecking yes
CONFIG
: > "$work/cs422_ring_authorized_keys"
: > "$work/cs422_ring_known_hosts"
: > "$work/macs.txt"

for node in 1 2 3 4 5; do
  if (( node == 1 )); then
    data=$(cat /sys/class/net/enp1s0/address "$HOME/.ssh/cs422_ring_ed25519.pub" /etc/ssh/ssh_host_ed25519_key.pub)
  else
    data=$(setup_ssh "$node" "test \"\$(hostname)\" = n$node && bash -s" <<'REMOTE'
set -e
key="$HOME/.ssh/cs422_ring_ed25519"
if [[ ! -e $key && ! -e $key.pub ]]; then
  ssh-keygen -q -t ed25519 -N '' -C "cs422-ring-$(hostname)" -f "$key"
fi
cat /sys/class/net/eth0/address "$key.pub" /etc/ssh/ssh_host_ed25519_key.pub
REMOTE
)
  fi
  mapfile -t lines <<< "$data"
  [[ ${#lines[@]} == 3 && ${lines[0]} =~ ^([0-9a-f]{2}:){5}[0-9a-f]{2}$ &&
    ${lines[1]} == 'ssh-ed25519 '* && ${lines[2]} == 'ssh-ed25519 '* ]]
  printf '%s\n' "${lines[0]}" >> "$work/macs.txt"
  printf '%s\n' "${lines[1]}" >> "$work/cs422_ring_authorized_keys"
  printf '10.85.0.%s %s\n' "$node" "${lines[2]}" >> "$work/cs422_ring_known_hosts"
done
test "$(sort -u "$work/macs.txt" | wc -l)" = 5
install -m644 "$work/macs.txt" "$presets/macs.txt"

install_ssh_files='set -eu
umask 077
mkdir -p "$HOME/.ssh"
tar -C "$HOME/.ssh" -xf -
config="$HOME/.ssh/config"
include="Include ~/.ssh/cs422_ring_config"
if ! grep -Fxq "$include" "$config" 2>/dev/null; then
  temporary=$(mktemp "$HOME/.ssh/config.XXXXXX")
  {
    printf "%s\nHost *\n\n" "$include"
    if test -f "$config"; then cat "$config"; fi
  } > "$temporary"
  mv "$temporary" "$config"
fi'

tar -C "$work" -cf - cs422_ring_config cs422_ring_authorized_keys cs422_ring_known_hosts |
  bash -c "$install_ssh_files"

for node in 2 3 4 5; do
  tar -C "$work" -cf - cs422_ring_config cs422_ring_authorized_keys cs422_ring_known_hosts |
    setup_ssh "$node" "$install_ssh_files"
  setup_ssh "$node" 'cat > "$HOME/cs422-assignment-5/macs.txt"' < "$work/macs.txt"
  setup_ssh "$node" 'cd "$HOME/cs422-assignment-5" && mkdir -p bonus/pi-setup && cat > bonus/pi-setup/switch-network.sh' \
    < "$presets/switch-network.sh"
  setup_ssh "$node" bash -s <<'REMOTE'
set -e
settings='AuthorizedKeysFile .ssh/authorized_keys .ssh/cs422_ring_authorized_keys'
sudo -n /usr/sbin/sshd -t -o "$settings"
printf '%s\n' "$settings" | sudo -n tee /etc/ssh/sshd_config.d/10-cs422-ring.conf >/dev/null
sudo -n systemctl reload ssh.service
REMOTE
done

printf 'Saved five wired MAC addresses to %s/macs.txt and installed ring SSH keys.\n' "$presets"
