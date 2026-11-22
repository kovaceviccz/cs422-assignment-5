# Five-machine Ethernet ring

For the bonus part of Assignment 5, I connected my laptop and four Raspberry Pis to a TP-Link TL-SG105 switch. The machines form a logical ring using static IPv4 routes. Packets between non-neighboring machines are forwarded through an intermediate host.

![Laptop and four Raspberry Pis wired to the TL-SG105](setup.jpg)

- n1: Ubuntu laptop
- n2–n5: Raspberry Pi 3 Model B+, Raspberry Pi OS Lite
- Each machine connects to its corresponding switch port.

## Demo

From the repository root on the laptop:

```sh
./bonus/demo
```

With Wi-Fi enabled, the command runs a preview. For the actual demo, disconnect the laptop from external networks and run it again.

The script checks the routing tables, ARP entries, ping and SSH connectivity, captures packets forwarded through n2 and n5, and runs all five collective algorithms with eight ranks.

To include the performance benchmarks:

```sh
./bonus/demo full
```

Results and logs are saved under `runs/`. The path of the latest completed full benchmark is also saved in `~/.cache/cs422-pi-setup/latest-physical-full-path`.

Reconnect Wi-Fi manually after the run.

## Benchmark results

The [measurements used in my report](../results/physical-ring/) contain 825 timed trials, their summary, and the four plots.

To regenerate the plots from the saved measurements:

```sh
.venv/bin/python assignment5.py --plot results/physical-ring
```

To compile the report:

```sh
typst compile report.typ results/assignment-5-report.pdf
```

## Network configuration

Each machine has the address `10.85.0.n/32`, where `n` is its node number.

For example, the routes from n1 are:

| Destination | Path |
| --- | --- |
| n2 | n1 → n2 |
| n3 | n1 → n2 → n3 |
| n4 | n1 → n5 → n4 |
| n5 | n1 → n5 |

Each host has direct routes and permanent ARP entries for its two neighbors. The other two hosts are reached through the closer neighbor.

IPv4 forwarding is enabled and ICMP redirects are disabled. The switch itself requires no special configuration.

### Manual setup

All five machines need Python, CPU PyTorch with Gloo, OpenSSH client and server, iproute2, procps, ping and tcpdump. The laptop also needs the plotting dependencies.

Keep the repository at `~/cs422-assignment-5` and the Python environment at `.venv` on each machine. Install packages appropriate for each machine's OS and architecture.

Check Gloo:

```sh
.venv/bin/python -c 'import torch.distributed as d; assert d.is_gloo_available()'
```

Configure passwordless SSH between all hosts, including n1 connecting to itself. Use the same login name or configure the remote user in SSH. Verify host-key fingerprints on the first connection and keep private keys on their respective machines.

Create `macs.txt` on each host with the five wired MAC addresses in n1–n5 order. To find an interface's MAC address:

```sh
cat /sys/class/net/INTERFACE/address
```

Disconnect Wi-Fi, VPNs and other external connections before configuring the ring. Use local consoles and dedicated Ethernet interfaces with DHCP disabled and no existing IPv4 addresses. The firewall must allow SSH, ICMP, Gloo's TCP connections and IPv4 forwarding.

Run the configuration script on each host with its node number, Ethernet interface and MAC file. For example, on n1:

```sh
sudo python3 bonus/configure_ring.py 1 enp1s0 macs.txt
ip -4 route
ip neigh
```

The configuration is temporary. Reboot the machines and restore their original network profiles after the experiment.

### Verify forwarding

Check ping and SSH connectivity from every host to every other host. Set `NODE` to the current machine's number:

```sh
for n in 1 2 3 4 5; do
    [ "$n" = "$NODE" ] && continue
    ping -c 2 -W 2 "10.85.0.$n" && ssh -o BatchMode=yes "10.85.0.$n" hostname
done
```

To verify that n2 forwards packets between n1 and n3, start this capture on n2:

```sh
sudo tcpdump -p -n -e -vv -i eth0 -c 2 'icmp[0] == 8 and src host 10.85.0.1 and dst host 10.85.0.3'
```

Then, on n1:

```sh
ping -c 1 10.85.0.3
```

The two captured frames should have the same IP endpoints and ICMP sequence number. The Ethernet addresses change from n1 → n2 to n2 → n3, and the TTL decreases by one.

Repeat on n5 for traffic from n1 to n4.

## Run the benchmarks manually

```sh
python3 bonus/run.py runs/demo --ranks 8 --check
python3 bonus/run.py runs/physical-ring
.venv/bin/python assignment5.py --plot runs/physical-ring
```

Ranks are assigned to n1–n5 in order, wrapping back to n1 after the fifth rank. At eight ranks, all five machines participate.

The benchmark uses the same message sizes, rank counts, repetitions and correctness checks as the loopback experiments.

Run only one launcher at a time. Only rank 0 writes the results.

## Rebuild a Raspberry Pi

The scripts in `pi-setup/` prepare the microSD cards, install the workers and collect the wired MAC addresses.

For example, to rebuild n2:

```sh
lsblk -e7 -o PATH,SIZE,RM,TRAN,LABEL,MOUNTPOINTS
python3 bonus/pi-setup/flash.py 2 --device /dev/sdb
```

Replace `/dev/sdb` with the actual microSD device. Flashing erases the entire selected device.

Boot n2, connect it to switch port 2 and verify its new SSH host key before updating the laptop's setup cache.

With all five machines connected to the setup LAN, run:

```sh
bash bonus/pi-setup/install.sh 2
bash bonus/pi-setup/prepare-ring-ssh.sh
```

The installer uses the cached ARM64 packages. The second script regenerates the MAC list and SSH configuration.
