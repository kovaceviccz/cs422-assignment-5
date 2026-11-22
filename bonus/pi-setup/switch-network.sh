#!/usr/bin/env bash
set -euo pipefail

if [[ $# != 4 || $EUID != 0 || ! $1 =~ ^(ring|setup)$ || ! $2 =~ ^[1-5]$ || ! $3 =~ ^[a-zA-Z0-9_-]+$ ]]; then
  printf 'Usage: sudo bash switch-network.sh ring|setup NODE ETHERNET_INTERFACE MAC_FILE\n' >&2
  exit 2
fi

mode=$1
node=$2
interface=$3
macs=$4
directory=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
state="/run/cs422-ring-$interface"
setup_address="10.85.1.$node/24"
ring_address="10.85.0.$node/32"
current=$(ip -4 -o address show dev "$interface" scope global | awk '{print $4}')
expected_mac=$(sed -n "${node}p" "$macs")
if [[ -z $expected_mac || $expected_mac != "$(cat "/sys/class/net/$interface/address")" ]]; then
  printf 'The wired interface MAC does not match n%s.\n' "$node" >&2
  exit 1
fi
if [[ -n $current && $current != "$setup_address" && $current != "$ring_address" ]]; then
  printf 'Unexpected IPv4 configuration on %s.\n' "$interface" >&2
  exit 1
fi

forward_rule=(-i "$interface" -o "$interface" -s 10.85.0.0/29 -d 10.85.0.0/29
  -m comment --comment cs422-ring-ethernet -j ACCEPT)

restore_setup() {
  if [[ -f $state/forward-rule ]]; then
    iptables -D FORWARD "${forward_rule[@]}"
    rm "$state/forward-rule"
  fi
  if ip -4 -o address show dev "$interface" | awk '{print $4}' | grep -Fxq "$ring_address"; then
    ip -4 address del "$ring_address" dev "$interface"
  fi
  ip -4 route flush dev "$interface"
  ip -4 neigh flush dev "$interface" nud permanent
  sysctl -q -p "$state/sysctls"
  nmcli device set "$interface" managed yes
  nmcli -w 15 connection up uuid "$(cat "$state/profile")" ifname "$interface"
  rm "$state/sysctls" "$state/profile"
  rmdir "$state"
}

if [[ $mode == setup ]]; then
  if [[ -d $state ]]; then restore_setup; else test "$current" = "$setup_address"; fi
  exit
fi

if [[ $current == "$ring_address" && -d $state ]]; then exit; fi
if [[ $current != "$setup_address" || -e $state ]]; then
  printf 'Expected %s on %s before switching to the ring.\n' "$setup_address" "$interface" >&2
  exit 1
fi

profile=$(nmcli -g GENERAL.CON-UUID device show "$interface")
[[ $profile =~ ^[a-f0-9-]+$ ]]
settings=$(sysctl net.ipv4.ip_forward net.ipv4.conf.all.send_redirects "net.ipv4.conf.$interface.send_redirects" \
  net.ipv4.conf.all.accept_redirects "net.ipv4.conf.$interface.accept_redirects")
install -d -m0700 "$state"
printf '%s\n' "$profile" > "$state/profile"
printf '%s\n' "$settings" > "$state/sysctls"
trap restore_setup ERR
nmcli device set "$interface" managed no
ip -4 address del "$setup_address" dev "$interface" 2>/dev/null || true
python3 "$directory/../configure_ring.py" "$node" "$interface" "$macs"
if [[ $node == 1 ]] && ! iptables -C FORWARD "${forward_rule[@]}" 2>/dev/null; then
  iptables -I FORWARD 1 "${forward_rule[@]}"
  touch "$state/forward-rule"
fi
