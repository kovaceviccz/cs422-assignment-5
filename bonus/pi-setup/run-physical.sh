#!/usr/bin/env bash
set -euo pipefail

if [[ $# != 1 || ! $1 =~ ^(preview|demo|full)$ ]]; then
  printf 'Usage: ./bonus/pi-setup/run-physical.sh preview|demo|full\n' >&2
  exit 2
fi
mode=$1

log() {
  local status=$1 component=$2 line
  shift 2
  printf -v line '%(%H:%M:%S)T  %-7s [%s] %s' -1 "$status" "$component" "$*"
  if [[ -n ${output:-} ]]; then printf '%s\n' "$line" >> "$output/run.log"; fi
  printf '%s\n' "$line" 2>/dev/null || true
}

fail() {
  log ERROR "${current_phase:-run}" "$*" >&2
  exit 1
}

phase() {
  current_phase=$1
  shift
  log START "$current_phase" "$@"
}

relay_worker_events() {
  local status component details
  while read -r status component details; do
    if [[ -n $status ]]; then log "$status" "$component" "$details"; fi
  done
}

report_worker_errors() {
  local line
  while IFS= read -r line; do log ERROR worker "$line" >&2; done < <(tail -n 12 "$1")
}

check_isolation() {
  [[ $(nmcli radio wifi) == disabled ]] || fail 'Turn off Wi-Fi manually, then run the command again.'
  [[ -z $(ip -4 route show default)$(ip -6 route show default) ]] ||
    fail 'Disconnect external networks on the laptop before continuing. Keep the switch connected.'
  local connection_type device
  while IFS=: read -r connection_type device; do
    case "$connection_type" in
      vpn|wireguard|tun|gsm|cdma) fail "Disconnect the external connection on $device." ;;
      802-3-ethernet) [[ $device == enp1s0 ]] || fail "Disconnect the extra Ethernet interface $device." ;;
    esac
  done < <(nmcli -t -f TYPE,DEVICE connection show --active)
}

if [[ $mode != preview ]]; then check_isolation; fi

presets=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
project=$(cd "$presets/../.." && pwd -P)
cache="$HOME/.cache/cs422-pi-setup"
mkdir -p "$project/runs" "$cache"
exec 9> "$cache/physical.lock"
flock -n 9 || fail 'A physical ring run is already active.'
output=$(mktemp -d "$project/runs/physical-$mode.XXXXXX")
printf '%s\n' "$output" > "$cache/latest-physical-path"
cd "$project"

trap '' PIPE
log START run "Starting the CS 422 physical ring in $mode mode."
log PLAN topology 'TL-SG105 Layer 2 switch. Nodes n1 through n5 use ports 1 through 5.'
log PLAN topology 'Layer 3 static routes form the logical ring n1 - n2 - n3 - n4 - n5 - n1.'
if [[ $mode == preview ]]; then
  log INFO isolation "Preview. Laptop Wi-Fi is $(nmcli radio wifi)."
else
  log PASS isolation 'Laptop Wi-Fi is off and there are no default routes.'
fi

setup_ssh() {
  local node=$1
  shift
  ssh -F /dev/null -o BatchMode=yes -o ConnectTimeout=4 -o ServerAliveInterval=3 -o ServerAliveCountMax=2 \
    -o "UserKnownHostsFile=$cache/known_hosts" -o StrictHostKeyChecking=yes \
    -o IdentitiesOnly=yes -i "$HOME/.ssh/cs422_ring_ed25519" "kovacevic@10.85.1.$node" "$@"
}

ring_ssh() {
  local node=$1
  shift
  ssh -o BatchMode=yes -o ConnectTimeout=4 "10.85.0.$node" "$@"
}

sync_workers() {
  local node=$1
  tar -cf - benchmark.py collectives.py | setup_ssh "$node" "
    set -e
    cd \"\$HOME/cs422-assignment-5\"
    stage=\$(mktemp -d .workers.XXXXXX)
    trap 'rm -- \"\$stage/benchmark.py\" \"\$stage/collectives.py\" 2>/dev/null || true; rmdir \"\$stage\"' EXIT
    tar -m -xf - -C \"\$stage\" benchmark.py collectives.py
    (cd \"\$stage\" && printf '%s\\n' '$worker_hashes' | sha256sum --check --status)
    mv -- \"\$stage/benchmark.py\" \"\$stage/collectives.py\" .
  "
}

remote_switch='$HOME/cs422-assignment-5/bonus/pi-setup/switch-network.sh'
remote_macs='$HOME/cs422-assignment-5/macs.txt'
switch="$presets/switch-network.sh"
macs="$presets/macs.txt"
recovery="cs422-network-recovery-$$"
sshd_unit="cs422-ring-sshd-$$"
pi_recovery=4min
laptop_recovery=5min
stopped_by=
if [[ $mode == full ]]; then
  pi_recovery=27min
  laptop_recovery=28min
fi
phase setup 'Checking the five wired nodes.'
sudo -n true || fail 'This laptop needs working sudo to switch its Ethernet interface.'
[[ -r $macs ]] || fail 'Run prepare-ring-ssh.sh to collect the five wired MAC addresses.'
mapfile -t wired_macs < "$macs"
[[ ${#wired_macs[@]} == 5 ]] || fail 'Run prepare-ring-ssh.sh with all four Pis on the wired setup network.'
test -x .venv/bin/python || fail 'The laptop assignment virtual environment is missing.'
if [[ $(nmcli -g GENERAL.CONNECTION device show enp1s0) != cs422-pi-setup ]]; then
  nmcli -w 10 connection up cs422-pi-setup >> "$output/n1-ethernet.log" 2>&1 ||
    fail 'Connect n1 to switch port 1 and activate cs422-pi-setup.'
fi
log READY n1.setup 'Ethernet enp1s0 is using the setup profile.'
worker_hashes=$(sha256sum benchmark.py collectives.py)
for node in 2 3 4 5; do
  remote_hashes=$(setup_ssh "$node" bash -s -- "$node" 2> "$output/n$node-setup.stderr" <<'REMOTE'
set -e
test "$(hostname)" = "n$1"
cd "$HOME/cs422-assignment-5"
test -f bonus/pi-setup/switch-network.sh
test -f macs.txt
test -x .venv/bin/python
command -v tcpdump >/dev/null
sha256sum benchmark.py collectives.py
REMOTE
  ) ||
    fail "Could not verify n$node. Check power, switch port $node and its package setup."
  if [[ $remote_hashes != "$worker_hashes" ]]; then
    log UPDATE "n$node.setup" 'Synchronizing the two benchmark worker files from n1.'
    sync_workers "$node" 2>> "$output/n$node-setup.stderr" || fail "Could not update the worker files on n$node."
  fi
  log READY "n$node.setup" 'SSH is reachable and worker files match n1.'
done

cleanup() {
  local status=$?
  local run_status=$status
  local failed_phase=$current_phase
  local recovery_failed=0
  local -a jobs=()
  trap - EXIT
  trap '' INT TERM HUP
  set +e
  phase restore 'Restoring the setup Ethernet addresses.'
  for node in 2 3 4 5; do
    timeout -k 2s 8s ssh -n -o BatchMode=yes -o ConnectTimeout=4 "10.85.0.$node" \
      "sudo -n systemd-run --quiet --collect --timer-property=AccuracySec=100ms --on-active=10s /bin/bash $remote_switch setup $node eth0 $remote_macs" \
      >> "$output/n$node-ethernet.log" 2>&1 &
    jobs+=("$!")
  done
  for job in "${jobs[@]}"; do wait "$job"; done
  if sudo -n systemctl is-active --quiet "$sshd_unit.service"; then
    sudo -n systemctl stop "$sshd_unit.service" >> "$output/n1-ethernet.log" 2>&1 || recovery_failed=1
  fi
  if sudo -n bash "$switch" setup 1 enp1s0 "$macs" >> "$output/n1-ethernet.log" 2>&1; then
    sudo -n systemctl stop "$recovery.timer" >> "$output/n1-ethernet.log" 2>&1
    log READY n1.setup 'Setup address 10.85.1.1/24 is active.'
  else
    log WARN n1.setup 'The Ethernet recovery timer is still scheduled.' >&2
    recovery_failed=1
  fi
  sleep 7
  jobs=()
  for node in 2 3 4 5; do
    (
      for attempt in 1 2 3 4 5; do
        if setup_ssh "$node" "if systemctl is-active --quiet $recovery.timer; then sudo -n systemctl stop $recovery.timer; fi" \
          </dev/null 2>/dev/null; then
          log READY "n$node.setup" "Setup address 10.85.1.$node/24 responds to SSH."
          exit 0
        fi
        sleep 3
      done
      log WARN "n$node.setup" 'The Ethernet recovery timer is still scheduled.' >&2
      exit 1
    ) &
    jobs+=("$!")
  done
  for job in "${jobs[@]}"; do wait "$job" || recovery_failed=1; done
  if [[ $recovery_failed == 0 ]]; then
    log PASS restore 'All five nodes returned to their setup addresses.'
  elif [[ $status == 0 ]]; then
    status=1
  fi
  if [[ $status == 0 ]]; then
    if [[ $mode == full ]]; then
      printf '%s\n' "$output" > "$cache/latest-physical-full-path" ||
        log WARN evidence 'Could not update the pointer to the latest completed full run.'
    fi
    log PASS run "Physical ring $mode complete."
  elif [[ -n $stopped_by ]]; then
    log STOPPED run "Interrupted during $failed_phase by SIG$stopped_by (exit $status)." >&2
  else
    if [[ $run_status == 0 ]]; then failed_phase=$current_phase; fi
    log FAIL run "Failed during $failed_phase (exit $status)." >&2
  fi
  log SAVED evidence "Run directory $output"
  exit "$status"
}

sudo -n systemd-run --quiet --collect --unit="$recovery" --timer-property=AccuracySec=100ms \
  --on-active="$laptop_recovery" /bin/bash -c \
  'systemctl stop "$3.service"; bash "$1" setup 1 enp1s0 "$2"' \
  bash "$switch" "$macs" "$sshd_unit"
trap cleanup EXIT
trap 'stopped_by=INT; exit 130' INT
trap 'stopped_by=TERM; exit 143' TERM
trap 'stopped_by=HUP; exit 129' HUP

phase ring 'Installing /32 host routes and permanent ARP entries for the two ring neighbors.'
for node in 2 3 4 5; do
  setup_ssh "$node" "sudo -n systemd-run --quiet --collect --unit=$recovery --timer-property=AccuracySec=100ms --on-active=$pi_recovery /bin/bash $remote_switch setup $node eth0 $remote_macs"
  setup_ssh "$node" "sudo -n systemd-run --quiet --collect --timer-property=AccuracySec=100ms --on-active=4s /bin/bash $remote_switch ring $node eth0 $remote_macs"
done
sudo -n bash "$switch" ring 1 enp1s0 "$macs" >> "$output/n1-ethernet.log" 2>&1 || fail 'Could not configure n1.'
sudo -n install -d -m0755 /run/sshd
sudo -n systemd-run --quiet --collect --unit="$sshd_unit" /usr/sbin/sshd -D -f "$presets/sshd-n1.conf"
sleep 1
sudo -n systemctl is-active --quiet "$sshd_unit.service"

for node in 1 2 3 4 5; do
  for attempt in $(seq 1 8); do
    if ping -q -c 1 -W 1 "10.85.0.$node" >/dev/null &&
      ring_ssh "$node" true 2>> "$output/n$node-ethernet.log"; then break; fi
    if [[ $attempt == 8 ]]; then fail "n$node did not come up at 10.85.0.$node."; fi
    sleep 2
  done
  log READY "n$node.ring" "Ring address 10.85.0.$node/32 responds to ping and SSH."
done

phase forwarding 'Checking the forwarding tables and IPv4 router settings.'
for node in 1 2 3 4 5; do
  ring_ssh "$node" bash -s > "$output/n$node-network.txt" <<'REMOTE'
set -e
hostname
ip -br address
ip -4 route
ip neigh
for setting in ip_forward conf/all/send_redirects conf/all/accept_redirects; do
  printf '%s=' "$setting"
  cat "/proc/sys/net/ipv4/$setting"
done
REMOTE
  for setting in ip_forward=1 conf/all/send_redirects=0 conf/all/accept_redirects=0; do
    grep -Fxq "$setting" "$output/n$node-network.txt" || fail "Unexpected forwarding or redirect settings on n$node."
  done
  if [[ $node != 1 || $mode != preview ]]; then
    ring_ssh "$node" 'test -z "$(ip -4 route show default)$(ip -6 route show default)"' ||
      fail "n$node has an external default route."
  fi
  log PASS "n$node.ipv4" 'IPv4 forwarding enabled and ICMP redirects disabled.'
done
awk '$1 ~ /^10\.85\.0\./ && ($2 == "via" || ($2 == "dev" && $4 == "scope")) {
       sub(/\/32$/, "", $1)
       if ($2 == "via") printf "ROUTE n1.route Destination %s/32 via next hop %s.\n", $1, $3
       else printf "ROUTE n1.route Destination %s/32 is on-link.\n", $1
     }
     $NF == "PERMANENT" { printf "ARP n1.arp Permanent entry %s maps to MAC %s.\n", $1, $5 }' \
  "$output/n1-network.txt" | relay_worker_events
phase connectivity 'Running ICMP ping and SSH checks between the nodes.'
for node in 1 2 3 4 5; do
  if ! ring_ssh "$node" bash -s -- "$node" > "$output/n$node-connectivity.txt" 2>&1 <<'REMOTE'
set -e
for peer in 1 2 3 4 5; do
  if [[ $peer == "$1" && $1 != 1 ]]; then continue; fi
  ping -c 1 -W 2 "10.85.0.$peer"
  ssh -o BatchMode=yes -o ConnectTimeout=5 "10.85.0.$peer" hostname
done
REMOTE
  then
    fail "A peer check on n$node failed. See $output/n$node-connectivity.txt."
  fi
  log PASS "n$node.connectivity" 'Ping and SSH passed to all four peers.'
  if [[ $node == 1 ]]; then log PASS n1.connectivity 'Self-check passed.'; fi
done

phase capture 'Capturing both Ethernet frames for one ICMP echo request on each intermediate Pi.'
for pair in '2 3' '5 4'; do
  read -r router target <<< "$pair"
  trace="$output/n1-to-n$target-via-n$router.txt"
  log START "n$router.tcpdump" "Listening on eth0 for the echo request from n1 to n$target."
  ring_ssh "$router" "sudo -n timeout 15s tcpdump -p -n -e -vv -l -i eth0 -c 2 'icmp[0] == 8 and src host 10.85.0.1 and dst host 10.85.0.$target'" \
    > "$trace" 2>&1 &
  capture=$!
  sleep 2
  ping -q -c 1 -W 2 "10.85.0.$target" >/dev/null || fail "The capture ping to n$target failed."
  wait "$capture" || fail "The capture on n$router failed. See $trace."
  mapfile -t frames < <(sed -nE 's/^.* ([0-9a-f:]{17}) > ([0-9a-f:]{17}), ethertype IPv4.*ttl ([0-9]+),.*/\1 \2 \3/p' "$trace")
  mapfile -t requests < <(sed -n '/ICMP echo request/p' "$trace")
  [[ ${#frames[@]} == 2 && ${#requests[@]} == 2 && ${requests[0]} == "${requests[1]}" ]] ||
    fail "Expected two copies of one echo request in $trace."
  read -r from_in to_in ttl_in <<< "${frames[0]}"
  read -r from_out to_out ttl_out <<< "${frames[1]}"
  [[ $from_in == "${wired_macs[0]}" && $to_in == "${wired_macs[router-1]}" &&
     $from_out == "$to_in" && $to_out == "${wired_macs[target-1]}" ]] &&
    (( ttl_in - ttl_out == 1 )) || fail "Unexpected Ethernet addresses or TTL in $trace."
  packet=$(sed -nE 's/^ *([0-9.]+) > ([0-9.]+): ICMP echo request, id ([0-9]+), seq ([0-9]+),.*/IPv4 \1 -> \2, ICMP ID \3, sequence \4/p' <<< "${requests[0]}")
  [[ -n $packet ]] || fail "Could not read the ICMP packet fields in $trace."
  log FRAME "n$router.tcpdump" "Incoming MAC $from_in -> $to_in. TTL $ttl_in."
  log FRAME "n$router.tcpdump" "Outgoing MAC $from_out -> $to_out. TTL $ttl_out."
  log ICMP "n$router.tcpdump" "Both frames carry $packet."
  log PASS "n$router.forwarding" "Verified n1 -> n$router -> n$target. TTL dropped from $ttl_in to $ttl_out."
done

phase collectives 'Starting Gloo over Ethernet with one 1 KiB correctness trial per collective.'
if ! timeout 120s python3 bonus/run.py "$output/check" --ranks 8 --check --explain \
  2> "$output/check-workers.stderr" | relay_worker_events; then
  report_worker_errors "$output/check-workers.stderr"
  fail 'The eight-rank check failed.'
fi
if ! python3 - "$output/check/8-ranks.csv" > "$output/correctness.log" 2>&1 <<'PY'
import csv
import sys

with open(sys.argv[1], newline="") as stream:
    rows = list(csv.DictReader(stream))
if len(rows) != 5 or len({row["algorithm"] for row in rows}) != 5 or any(
    (row["ranks"], row["bytes"], row["trial"]) != ("8", "1024", "0") for row in rows
):
    raise SystemExit("Unexpected correctness results")
PY
then
  fail "The correctness CSV did not validate. See $output/correctness.log."
fi
log SAVED correctness "Five verified trials in $output/check/8-ranks.csv"

if [[ $mode == full ]]; then
  phase timing 'Rank sweep at 256 KiB and size sweep at eight ranks. Two warmups and 15 timed trials per point.'
  if ! timeout 23m python3 bonus/run.py "$output" 2> "$output/full-workers.stderr" | relay_worker_events; then
    report_worker_errors "$output/full-workers.stderr"
    fail 'The timing sweep stopped early. Completed CSVs are in the run directory.'
  fi
  phase plots 'Generating four completion-time plots from the trial CSVs.'
  if ! .venv/bin/python assignment5.py --plot "$output" > "$output/plots.log" 2>&1; then
    report_worker_errors "$output/plots.log"
    fail 'Plot generation failed. The timed CSVs are available.'
  fi
  log SAVED plots "Four PDFs and $output/summary.csv"
fi
if [[ $mode != preview ]]; then check_isolation; fi
