#let repo = "https://github.com/kovaceviccz/cs422-assignment-5"
#let code(file, line, label) = link(repo + "/blob/main/" + file + "#L" + str(line), label)
#let data = csv("results/summary.csv", row-type: dictionary)
#let physical-folder = "results/physical-ring"
#let physical-data = csv(physical-folder + "/summary.csv", row-type: dictionary)
#let med(name, n, b, rows: data, divisor: 1) = {
  let row = rows.find(r => r.algorithm == name and int(r.ranks) == n and int(r.bytes) == b)
  str(calc.round(float(row.median_ms) / divisor, digits: 2))
}
#let physical-med(name, n, b, divisor: 1) = med(name, n, b, rows: physical-data, divisor: divisor)
#set document(title: "Collective Communication", author: "Marko Kovacevic")
#set page(paper: "us-letter", margin: (x: 0.9in, y: 0.74in), numbering: "1")
#set text(size: 10.5pt)
#set par(justify: true, leading: 0.65em)
#set heading(numbering: "1.")
#show heading.where(level: 1): set block(above: 1em, below: 0.55em)
#show figure.caption: set text(size: 9pt)
#show link: set text(fill: rgb("#234f68"))
#let plot(file, caption) = figure(image("results/comparison/" + file + ".pdf", width: 96%), caption: caption)

#v(0.11in)

#align(center)[
  #text(18pt, weight: "bold")[Collective Communication]
  #v(0.35em)
  #text(11pt)[Assignment 5]

  #v(1.4em)
  #text(11pt, weight: "bold")[Marko Kovacevic]

  #v(1.2em)
  CS 42200: Computer Networks
  #linebreak()
  Purdue University · Fall 2026
  #linebreak()
  Instructor: Vamsi Addanki
  #linebreak()
  TAs: Youngsuk Kim, Xiao Luo, and Albert Vo

  #v(1.2em)
  December 3, 2026
]

#v(1.5em)

#text(13pt, weight: "bold")[Abstract]

I implemented three AllGather algorithms and two broadcast algorithms using PyTorch Gloo. I measured their performance as I varied the message size and number of ranks. At eight ranks and 1 KiB per rank, recursive doubling and Swing were faster than Ring. For the bonus, I connected a laptop and four Raspberry Pis, configured static IPv4 routes to form a ring, and verified that the hosts forwarded packets as expected. I then repeated both experiments on this network. Swing was the fastest AllGather algorithm from 16 KiB through 8 MiB, while the binomial tree was faster at every tested broadcast message size.

= Introduction

In AllGather, each process, or rank, starts with its own block of data and ends up with all the blocks in rank order. In Broadcast, rank 0 starts with a message that needs to reach every other rank. I implemented both collectives using Gloo's point-to-point operations. The difference between the algorithms is which ranks communicate with each other and in what order.

I ran two experiments for each collective. In the first, I kept the number of ranks at eight and varied the message size. In the second, I kept the message size fixed and varied the number of ranks. This allowed me to observe how performance changed as more data was exchanged and as more ranks participated. The #link(repo)[assignment repository] contains my implementations and the recorded trial times.

I initially ran all ranks on my laptop using the loopback interface. For the bonus, I connected the laptop and four Raspberry Pi 3 Model B+ boards to an unmanaged TP-Link TL-SG105 switch. I configured static IP routes so that packets between non-neighboring hosts had to pass through an intermediate host. I then repeated the same experiments on this isolated network.

#pagebreak()
= Algorithms

Let $p$ be the number of ranks and $b$ the size of one AllGather contribution in bytes. In #code("collectives.py", 14, [Ring]), each rank first sends its own block to its successor. In subsequent rounds, it forwards the block received in the previous round. After $p-1$ rounds, every rank has all the blocks. From the round number, the receiving rank knows which rank the incoming block belongs to and can place it directly in the correct position.

In #code("collectives.py", 22, [recursive doubling]), each exchange carries all the blocks the sender has gathered so far. At eight ranks, rank 0 exchanges with ranks 4, 2, and 1 in order. In the first exchange, it receives block 4, followed by blocks 2 and 6 in the second exchange and the four odd-numbered blocks in the third. With each exchange, the distance between partners halves and the number of blocks exchanged doubles. #code("collectives.py", 26, [Swing]) uses the same batch sizes with different partners. At level $k$, an even rank adds $sum_(i=0)^k (-2)^i$ and an odd rank subtracts it, modulo $p$. For example, at levels 2, 1, and 0, rank 0 communicates with ranks 3, 7, and 1, respectively. This is the one-dimensional rule from #link("https://spcl.inf.ethz.ch/Publications/.pdf/2024_Swing_NSDI_Paper.pdf")[De Sensi et al.] in AllGather order.

In my #code("collectives.py", 48, [doubling implementation]), incoming blocks are appended to the blocks already collected so that the next exchange can use a contiguous buffer. At the end, a #code("collectives.py", 33, [precomputed permutation]) is used to copy the blocks into rank order. This final copy is included in the measured execution time.

All three AllGather algorithms use the same #code("collectives.py", 7, [exchange helper]). I post both the send and receive requests before waiting for either of them to complete. The buffers can be reused once both requests have completed.

#text(size: 9pt)[
```python
def exchange(outgoing, destination, incoming, source):
    receive = dist.irecv(incoming, src=source)
    send = dist.isend(outgoing, dst=destination)
    receive.wait()
    send.wait()
```
]

In Broadcast, a rank can forward the entire message once it has received a copy. In the #code("collectives.py", 58, [binary tree]), rank $r$ sends to its children $2r+1$ and $2r+2$, if they exist. It waits for the send to the left child to complete before sending to the right child. In the #code("collectives.py", 66, [binomial tree]), rank 0 first sends to rank 1. In the next round, ranks 0 and 1 send to ranks 2 and 3. All four ranks can then send to ranks 4 through 7 in the third round.

= Measurements

The laptop ran Linux 6.17 on an Intel Core i5-8250U (four cores, eight hardware threads), with Python 3.12 and PyTorch 2.15. I bound Gloo to loopback and used one compute thread per rank. For the message size experiment, I used eight ranks and varied the size from 1 KiB to 8 MiB. In AllGather, this is the amount of data contributed by each rank, while in Broadcast it is the size of the message at rank 0. For the second experiment, I fixed the message size at 256 KiB and tested 2, 4, 8, and 16 ranks. I used powers of two because the doubling algorithms require them.

The #code("benchmark.py", 23, [benchmark]) starts timing after a barrier, measures the duration of the collective on each rank using a monotonic clock, and records the longest duration. Startup, memory allocation, and schedule construction are done before timing begins. After each trial, every rank checks its output byte for byte. I used distinct blocks so that these checks would also detect incorrect ordering. I ran two warmup trials per algorithm, followed by 15 timed trials. I rotated the execution order so that each algorithm occupied every position three times. Each plot uses the same logarithmic time axis for both experimental setups. The points show the median execution times, and the shaded bands cover the middle 50% of the measurements.

#pagebreak()
= Bonus

For the bonus, I connected all five hosts to the same Layer 2 switch. The ring is formed by the IP routing configuration rather than by the physical arrangement of the Ethernet cables. Each host reaches its two non-neighbors through one of its neighboring hosts, while the switch forwards frames according to their destination MAC addresses.

#grid(
  columns: (1fr, 3.15in),
  gutter: 16pt,
  align: top,
  [
    #set par(justify: false)
    I connected the laptop (`n1`) and four Raspberry Pi 3 Model B+ boards (`n2` through `n5`) to switch ports 1 through 5, respectively. The laptop ran Ubuntu 24.04, and the Pis ran 64-bit Raspberry Pi OS Lite. All five ran CPU PyTorch 2.15 with Gloo. Before running the experiments, I disabled Wi-Fi on the laptop and verified that none of the five hosts had an IPv4 or IPv6 default route.

    Host `i` uses `10.85.0.i/32`. The #code("bonus/configure_ring.py", 14, [ring configuration]) gives each host an on-link route and a permanent ARP entry for each of its two neighbors. To reach the remaining hosts, packets are routed through the closer neighbor. I enabled IPv4 forwarding and disabled ICMP redirects so that the configured next hops would remain in use.
  ],
  figure(
    image("bonus/setup.jpg", width: 100%),
    caption: [
      Five Ethernet cables connect the laptop (n1, left) and four Raspberry Pi 3 Model B+ boards
      (n2 through n5, right) to the TL-SG105 switch in the center.
    ],
  ),
)

#align(center)[
#table(columns: (auto, auto, auto), align: left, stroke: none, inset: (x: 10pt, y: 4pt),
  table.hline(), table.header([Destination from n1], [Next hop], [IP path]), table.hline(stroke: 0.5pt),
  [10.85.0.2], [n2], [n1 → n2],
  [10.85.0.3], [n2], [n1 → n2 → n3],
  [10.85.0.4], [n5], [n1 → n5 → n4],
  [10.85.0.5], [n5], [n1 → n5], table.hline())
]

I first verified that every host could ping and establish an authenticated SSH connection with every other host. All 20 ordered pairs passed these checks. I then used packet captures to verify that packets actually followed the configured routes. For example, when `n1` pings `n3`, the IP destination is `n3`, but the first Ethernet frame is addressed to `n2`'s MAC address. The capture on `n2` showed that it forwarded the request in a new frame from its own MAC address to `n3`'s. I repeated the same check for traffic from `n1` to `n4` through `n5`. In both captures, the source and destination IP addresses, ICMP identifier, and sequence number remained unchanged, while the TTL decreased from 64 to 63.

The #code("bonus/run.py", 28, [launcher]) places ranks on `n1` through `n5` in order, then starts again at `n1`. At eight ranks, the first three hosts run two ranks each and the last two run one each. Before running the full experiments over Ethernet, I verified that all five implementations produced the correct output at eight ranks and a message size of 1 KiB. The size sweep used eight ranks from 1 KiB to 8 MiB, and the rank sweep used 2, 4, 8, and 16 ranks at 256 KiB. The measurements at eight ranks and 256 KiB were used in both experiments. As in the loopback experiments, I ran two warmup trials and 15 timed trials per algorithm and configuration. In total, I recorded 825 timed trials, which are available in the #link(repo + "/tree/main/" + physical-folder)[Ethernet experiment results]. The #link(repo + "/tree/main/bonus")[demo instructions] show how to repeat the checks.

#pagebreak()
= AllGather

For small messages, recursive doubling and Swing were both faster than Ring. At eight ranks and 1 KiB per rank, recursive doubling took #med("Recursive doubling", 8, 1024) ms and Swing took #med("Swing", 8, 1024) ms on loopback, compared with #med("Ring", 8, 1024) ms for Ring. I observed the same behavior on the Ethernet ring, where recursive doubling and Swing took #physical-med("Recursive doubling", 8, 1024) and #physical-med("Swing", 8, 1024) ms, respectively, compared with #physical-med("Ring", 8, 1024) ms for Ring (@gather-size).

At eight ranks, all three algorithms send seven blocks per rank, but they do so in a different number of rounds. With equal-cost paths and no contention, the lecture's #link("https://stygianet.cs.purdue.edu/courses/slides/collective-communication-part-2.pdf#page=32")[Hockney model] charges a startup cost $alpha$ per round and a cost $beta$ per byte. That gives $7 alpha + 7 b beta$ for Ring and $3 alpha + 7 b beta$ for either doubling schedule. For small messages, the startup cost accounts for a larger share of the total time, which explains why the four additional rounds in Ring matter.

#plot("allgather-size", [AllGather at eight ranks as each rank's contribution grows from 1 KiB to 8 MiB.]) <gather-size>

As the message size increased, the results changed. In both loopback runs, Ring became faster than the two doubling algorithms between 64 KiB and 256 KiB. At 8 MiB, Ring took #med("Ring", 8, 8388608) ms, Swing #med("Swing", 8, 8388608) ms, and recursive doubling #med("Recursive doubling", 8, 8388608) ms. Although each rank sent 56 MiB in all three algorithms, recursive doubling and Swing also had to copy the 64 MiB result into rank order. The results were different on the Ethernet ring, where Swing was the fastest algorithm from 16 KiB through 8 MiB. At the largest size it took #physical-med("Swing", 8, 8388608, divisor: 1000) s, Ring #physical-med("Ring", 8, 8388608, divisor: 1000) s, and recursive doubling #physical-med("Recursive doubling", 8, 8388608, divisor: 1000) s.

#pagebreak()
In Ring, rank 7 sends to rank 0 along `n3` → `n2` → `n1`, carrying a $b$-byte block over two hops. If we count the payload bytes each time they cross an Ethernet hop, the totals are $63b$ for Ring, $64b$ for Swing, and $72b$ for recursive doubling. Communication between ranks on the same host does not contribute to these totals. Ring and Swing therefore send almost the same total amount of data across the network. However, the total number of bytes does not show which interfaces are used simultaneously in each round. Buffer copies and CPU scheduling can also affect the measured execution time.

#plot("allgather-ranks", [AllGather with a fixed 256 KiB contribution per rank.]) <gather-ranks>

In the rank count experiment, each rank contributed 256 KiB, so the size of the final result increased from 512 KiB to 4 MiB. Ring was the fastest algorithm at every tested rank count in the first loopback run. Its median execution time increased from #med("Ring", 2, 262144) ms at two ranks to #med("Ring", 16, 262144) ms at sixteen ranks, where the processes shared eight hardware threads. On the Ethernet ring, all three algorithms took approximately 14 ms at two ranks. Ring was fastest at four and sixteen ranks. At eight ranks, Swing took #physical-med("Swing", 8, 262144) ms, compared with #physical-med("Ring", 8, 262144) ms for Ring (@gather-ranks).

= Broadcast

Both broadcast trees send the entire message a total of $p-1$ times, but their communication patterns differ. For example, at eight ranks, rank 2 in the binary tree sends to rank 5 before sending to rank 6. On the Ethernet ring, the first of these sends follows the path from `n3` through `n2` to `n1`. In the third round of the binomial tree, four ranks can send simultaneously, and each of these sends goes to a neighboring host.

At 1 KiB on loopback, the binomial tree took #med("Binomial tree", 8, 1024) ms, while the binary tree took #med("Binary tree", 8, 1024) ms. At 8 MiB, both algorithms took approximately 13 ms, and the middle 50% of their trial times overlapped. The difference was more noticeable on the Ethernet ring, where the binomial tree was faster at every tested message size. At 8 MiB, it took #physical-med("Binomial tree", 8, 8388608, divisor: 1000) s, compared with #physical-med("Binary tree", 8, 8388608, divisor: 1000) s for the binary tree. At this size, the middle 50% of the trial times did not overlap (@broadcast-size).

#plot("broadcast-size", [Broadcast at eight ranks as the root message grows from 1 KiB to 8 MiB.]) <broadcast-size>

#pagebreak()
At two ranks and 256 KiB, both algorithms perform the same operation: rank 0 sends the message to rank 1. On the Ethernet ring, both took approximately 7 ms. At sixteen ranks, the median execution times were #physical-med("Binomial tree", 16, 262144) ms for the binomial tree and #physical-med("Binary tree", 16, 262144) ms for the binary tree (@broadcast-ranks). On loopback, the differences between the two trees were small. For example, at eight ranks, the binary tree took 0.73 ms in both runs, while the binomial tree took 0.86 ms in the first run and 0.68 ms in the second.

#plot("broadcast-ranks", [Broadcast with a fixed 256 KiB root message.]) <broadcast-ranks>

= Use of AI
I used Codex to help write and debug code and to draft and revise the report.

= Repository
All code, benchmark scripts, and experiment results are available at #link(repo)[github.com/kovaceviccz/cs422-assignment-5].

= Conclusion

At 1 KiB, recursive doubling and Swing took roughly half as long as Ring on both networks, consistent with their lower round count. At larger message sizes, Ring performed better on loopback, where it avoids the additional buffer copy required by the doubling algorithms. On the Ethernet ring, Swing was fastest from 16 KiB through 8 MiB, sending nearly the same payload across Ethernet hops as Ring and less than recursive doubling.

For Broadcast, both trees performed similarly on loopback, but the binomial tree was faster at every tested message size on Ethernet. Its communication rounds allow multiple ranks to send to neighboring hosts simultaneously, whereas the binary tree sends to its children sequentially.

These results show that round count and byte volume alone do not explain collective performance. Buffer copies, physical communication paths, and link contention also need to be considered.
