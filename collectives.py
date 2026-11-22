"""Point-to-point collective communication on CPU tensors."""

import torch
import torch.distributed as dist


def exchange(outgoing, destination, incoming, source):
    receive = dist.irecv(incoming, src=source)
    send = dist.isend(outgoing, dst=destination)
    receive.wait()
    send.wait()


def ring(block, result, rank, ranks):
    result[rank].copy_(block)
    for step in range(ranks - 1):
        owner = (rank - step) % ranks
        exchange(result[owner], (rank + 1) % ranks,
                 result[(owner - 1) % ranks], (rank - 1) % ranks)


def recursive_peer(rank, level, ranks):
    return rank ^ (1 << level)


def swing_peer(rank, level, ranks):
    offset = (1 - (-2) ** (level + 1)) // 3
    if rank % 2:
        offset = -offset
    return (rank + offset) % ranks


def doubling_plan(rank, ranks, peer):
    """Build the exchange partners and the final permutation once per rank."""
    if ranks < 1 or ranks & (ranks - 1):
        raise ValueError("The doubling schedules require a power-of-two rank count")
    owners = [[r] for r in range(ranks)]
    partners = []
    for level in reversed(range(ranks.bit_length() - 1)):
        partners.append(peer(rank, level, ranks))
        owners = [own + owners[peer(r, level, ranks)] for r, own in enumerate(owners)]
    positions = [0] * ranks
    for position, owner in enumerate(owners[rank]):
        positions[owner] = position
    return partners, torch.tensor(positions, dtype=torch.long)


def doubling(block, result, work, plan):
    partners, positions = plan
    work[0].copy_(block)
    count = 1
    for partner in partners:
        exchange(work[:count], partner, work[count:2 * count], partner)
        count *= 2
    torch.index_select(work, 0, positions, out=result)


def binary_tree(message, rank, ranks):
    if rank:
        dist.irecv(message, src=(rank - 1) // 2).wait()
    for child in (2 * rank + 1, 2 * rank + 2):
        if child < ranks:
            dist.isend(message, dst=child).wait()


def binomial_tree(message, rank, ranks):
    stride = 1
    while stride < ranks:
        if rank < stride and rank + stride < ranks:
            dist.isend(message, dst=rank + stride).wait()
        elif stride <= rank < 2 * stride:
            dist.irecv(message, src=rank - stride).wait()
        stride *= 2
