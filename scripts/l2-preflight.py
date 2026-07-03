#!/usr/bin/env python3
# scripts/l2-preflight.py
# Validate the L2 LAN settings from lab.env and derive the Docker --ip-range that
# confines k3d's nodes to exactly the requested addresses. On success prints the
# derived CIDR (stdout) and exits 0; on failure prints human-readable errors and
# exits 1. Called by create-cluster.sh for both L2 modes (ipvlan and macvlan),
# which share identical LAN settings and differ only in the Docker driver.
#
# Usage: l2-preflight.py SUBNET GATEWAY SHIM_IP HOST_IP EXPECTED_COUNT NODE_IP...
import sys
import ipaddress


def main():
    a = sys.argv[1:]
    if len(a) < 6:
        print("internal error: l2-preflight expects >= 6 arguments")
        return 1

    subnet_s, gw_s, shim_s, host_s, expected_s = a[:5]
    node_args = a[5:]
    errs = []

    try:
        subnet = ipaddress.ip_network(subnet_s, strict=False)
    except ValueError as e:
        print(f"LAB_NET_SUBNET '{subnet_s}' is not a valid CIDR ({e}).")
        return 1

    def parse(x, label):
        try:
            return ipaddress.ip_address(x)
        except ValueError:
            errs.append(f"{label} '{x}' is not a valid IP address.")
            return None

    gw = parse(gw_s, "LAB_NET_GATEWAY")
    shim = parse(shim_s, "LAB_NET_SHIM_IP")

    host = None
    if host_s and host_s not in ("", "0.0.0.0", "localhost"):
        try:
            host = ipaddress.ip_address(host_s)
        except ValueError:
            host = None  # non-literal LAB_HOST_IP: skip the collision check

    try:
        expected = int(expected_s)
    except ValueError:
        expected = None

    nodes = []
    for x in node_args:
        v = parse(x, "LAB_NET_NODE_IPS entry")
        if v is not None:
            nodes.append(v)

    if expected is not None and len(node_args) != expected:
        errs.append(
            f"LAB_NET_NODE_IPS has {len(node_args)} IP(s) but need {expected} "
            f"(1 server + LAB_AGENTS). Adjust the list or LAB_AGENTS to match."
        )
    if len(set(nodes)) != len(nodes):
        errs.append("LAB_NET_NODE_IPS contains duplicate addresses.")
    for n in nodes:
        if n not in subnet:
            errs.append(f"node IP {n} is outside LAB_NET_SUBNET {subnet}.")
    for label, addr in [("LAB_NET_GATEWAY", gw), ("LAB_NET_SHIM_IP", shim),
                        ("LAB_HOST_IP", host)]:
        if addr is not None and addr in nodes:
            errs.append(f"{label} {addr} collides with a node IP.")
    if gw is not None and shim is not None and gw == shim:
        errs.append("LAB_NET_SHIM_IP must differ from LAB_NET_GATEWAY.")
    if shim is not None and shim not in subnet:
        errs.append(f"LAB_NET_SHIM_IP {shim} is outside LAB_NET_SUBNET {subnet}.")

    s = sorted(nodes)
    if len(s) >= 2 and any(int(s[i + 1]) - int(s[i]) != 1 for i in range(len(s) - 1)):
        errs.append("LAB_NET_NODE_IPS must be contiguous (e.g. \"...192 ...193 ...194\").")

    rng = None
    if s and not errs:
        need = len(s) + 2  # headroom for k3d's transient tools node
        prefix = 32
        while (1 << (32 - prefix)) < need and prefix > 0:
            prefix -= 1
        block = ipaddress.ip_network(f"{s[0]}/{prefix}", strict=False)
        if block.network_address != s[0]:
            suggest = block.network_address
            suggested = " ".join(str(suggest + i) for i in range(len(s)))
            errs.append(
                f"LAB_NET_NODE_IPS must start on a /{prefix} boundary so k3d's IPAM "
                f"hands the nodes exactly those addresses. Nearest boundary at or "
                f"below your start is {suggest}. Try LAB_NET_NODE_IPS=\"{suggested}\" "
                f"(or another aligned start)."
            )
        elif not block.subnet_of(subnet):
            errs.append(f"derived Docker range {block} is not inside {subnet}.")
        else:
            rng = block

    if errs:
        for e in errs:
            print(e)
        return 1

    print(str(rng))
    return 0


sys.exit(main())
