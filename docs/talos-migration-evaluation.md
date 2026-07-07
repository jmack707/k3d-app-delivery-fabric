# Evaluation: migrating from k3d to Talos Linux

**Status:** evaluation / decision aid — no code changed.
**Question:** should this lab move its cluster substrate from
[k3d](https://k3d.io) (k3s-in-Docker) to [Talos Linux](https://www.talos.dev)?

**Short answer.** For the lab's stated purpose — CNI comparison and providing a
stable L2 backend for an external F5 BIG-IP / CIS to reach NodePorts — **Talos on
VMs is the architecturally stronger substrate and would remove the macvlan
promiscuous-mode hack this repo currently depends on.** But it is a real rewrite
of the imperative bootstrap layer and it trades away k3d's single biggest asset:
a whole cluster in ~30 seconds on one host, disposable with `task down`. **Talos
*in Docker* is not a good fit** — it loses the L2 story and hits a current
`cni: none` limitation. The recommended path (see the end) is to add Talos as an
*optional VM-based provider* behind the same `task up` interface, not to rip out
k3d.

---

## 1. What is actually coupled to k3d

The repo is already cleanly layered. Everything from CNI-install upward is plain
upstream Kubernetes and is **substrate-agnostic**. The k3d coupling is
concentrated in a small number of files:

| Layer | Files | Coupled to k3d? | Notes |
|---|---|---|---|
| Cluster creation | `scripts/create-cluster.sh` (15 k3d refs) | **Yes, heavily** | k3d CLI, `--k3s-arg` disables, macvlan Docker net + host shim, kubeconfig fix-up |
| Prereqs | `scripts/install-prereqs.sh` (14 refs) | **Yes** | Pins `k3d v5.7.4`, Docker |
| Host-addr / net helpers | `scripts/lib.sh` (7 refs) | Partial | `host.k3d.internal`, `cluster_host_addr`, `lab_net_is_l2` |
| Teardown | `Taskfile.yaml` | **Yes** | `k3d cluster delete` |
| Registry / Gitea | `scripts/registry-*.sh`, `gitea-*.sh` | No (Docker, not k3d) | Host containers; independent of cluster substrate |
| CNI install | `scripts/install-cilium.sh`, `install-calico.sh` | Slight | Helm values need Talos tweaks (see §4) |
| GitOps (Argo, apps, profiles, exposure) | `argocd/**`, `apps/**` | **No** | Pure Kubernetes — 100% portable |
| Docs | `docs/*.md` (56 k3d/k3s refs) | Documentation only | Rewrite needed |

**Roughly 60% of the repo — the entire GitOps layer, the app charts, the exposure
profiles, cert-manager, the CA — is portable unchanged.** The migration is almost
entirely about replacing `create-cluster.sh` and the host-reachability plumbing
in `lib.sh`, plus tooling and docs.

---

## 2. The two ways to run Talos — and only one fits this lab

Talos is an immutable, API-driven OS: no SSH, no shell, no package manager. You
manage it entirely through `talosctl` and a declarative **machine config** (YAML).
It ships **vanilla upstream Kubernetes**, not k3s. There are two relevant
provisioners:

### 2a. Talos in Docker (`talosctl cluster create`) — *poor fit*
- Nodes are Docker containers, like k3d. Fastest to stand up. **Closest 1:1
  swap for the k3d CLI.**
- **But it does not serve this lab's core purpose.** The macvlan-on-LAN trick
  that gives each node its own MAC on the physical LAN (so F5 BIG-IP reaches
  NodePorts at L2) is not a first-class feature of the Talos Docker provisioner —
  you'd be fighting the tooling, same as any Docker-container-on-the-LAN setup.
- **Current `cni: none` limitation:** this lab *requires* `cni: none` so it can
  install Cilium/Calico afterward. In Talos **v1.12+, `talosctl cluster create
  docker` hangs** waiting for nodes to become `Ready` (which they never do
  without a CNI) because the `--skip-k8s-node-readiness-check` flag was removed
  for Docker clusters ([siderolabs/talos #12884](https://github.com/siderolabs/talos/discussions/12884)).
  Workable, but a papercut squarely in this lab's path.

**Verdict:** Talos-in-Docker gives up the L2 story that justifies the lab and adds
friction. It does not beat k3d at k3d's own game.

### 2b. Talos on VMs (QEMU locally, or vSphere/Proxmox) — *the real fit*
- Each node is a **real VM** with its **own MAC on a bridged port group**,
  natively — **no macvlan driver, no host shim, no `host.k3d.internal`, and no
  need for the macvlan-specific promiscuous+forged-transmits gymnastics.** VMs on
  a vSwitch are normal networking; F5 BIG-IP/CIS reaches their NodePorts at L2 the
  same way it reaches any VM.
- Node IPs become **static VM IPs set in machine config** — cleaner and more
  deterministic than today's "confine Docker IPAM to a range, then verify the
  nodes landed where we asked" dance in `create-cluster.sh:250-261`.
- This is how Talos is *meant* to run, and it makes the lab a **more faithful
  mirror of a production cluster** (vanilla k8s, immutable OS) than k3s ever is.
- The repo already targets vSphere (the docs assume a vSwitch), so the platform
  is available.

**Verdict:** this is the version worth evaluating. Everything below assumes the
VM route.

---

## 3. What changes, breaks, or improves (VM route)

### Rewritten
- **`scripts/create-cluster.sh`** → `talosctl gen config` + machine-config
  patches + `talosctl apply-config` + `talosctl bootstrap` + `talosctl
  kubeconfig`. The macvlan Docker network, the `k3dshim0` host shim, the
  kubeconfig server-IP fix-up, and the node-IP verification loop all **go away**
  (the L2 problem they solve no longer exists on real VMs).
- **k3s-specific flags disappear.** `--disable=traefik`, `--disable=servicelb`,
  `--flannel-backend=none`, `--disable-network-policy` have **no Talos
  equivalent because Talos ships none of them** — it's vanilla k8s with no
  built-in ingress or LB. That's *less* to disable, not more. The one real knob
  is `cluster.network.cni.name: none` + `cluster.network.proxy.disabled: true`
  in machine config.
- **VM provisioning layer (new).** Someone has to create the VMs: a Talos
  ISO/disk image plus VM creation via `govc`/Terraform (vSphere) or `talosctl
  cluster create --provisioner qemu` (local KVM). This is genuinely new
  infrastructure the repo does not have today.

### Changes but straightforward
- **Registry mirror.** Today's `--registry-config` temp file (`create-cluster.sh:119`)
  becomes `machine.registries.mirrors` in machine config — declarative, in Git,
  which actually fits the GitOps ethos better. (Note the known ordering quirk:
  registry mirrors vs. a not-yet-running CNI, [talos #8940](https://github.com/siderolabs/talos/discussions/8940).)
- **Node→host reachability.** `host.k3d.internal` and `cluster_host_addr()` in
  `lib.sh` collapse to "the host's LAN IP," since VMs and the host share the LAN.
  Simpler than the current bridge-vs-shim split.
- **Prereqs.** `install-prereqs.sh` swaps `k3d v5.7.4` for `talosctl`; Docker is
  still needed for the host registry and Gitea, so those stay.
- **Teardown.** `k3d cluster delete` → `talosctl reset` / VM destroy.

### Improves
- **The macvlan hack is gone.** No more promiscuous-mode + forged-transmits
  requirement *for the CNI substrate* (standard VM MAC handling still applies,
  but that's ordinary vSphere networking, not the macvlan special case).
- **Declarative node config in Git** aligns with the repo's GitOps identity far
  better than imperative k3d CLI flags.
- **Production realism.** Vanilla k8s + immutable, secure-by-default OS. For a lab
  whose job is F5/CNI integration testing, matching production topology is a real
  win.
- **kube-proxy-free Cilium is first-class on Talos** — and this repo *already*
  runs Cilium with `kubeProxyReplacement=true` (`install-cilium.sh:29`), so that
  design choice carries over cleanly.

### Costs / risks
- **Loss of speed and disposability.** k3d gives you a cluster in ~30s on one
  host and `task reset` in a couple of minutes. Talos VMs boot from an image and
  go through gen-config → apply → bootstrap; `task reset` becomes minutes and
  depends on VM lifecycle. **This is the biggest thing you give up.**
- **More moving parts.** VM images, VM lifecycle, and a provisioner (govc/
  Terraform/qemu) are net-new surface area to build and maintain.
- **Immutable-OS debugging.** No SSH into nodes. Troubleshooting moves to
  `talosctl logs/dmesg/get`. Different muscle memory; the 23 k3d/k3s-based
  troubleshooting entries in `docs/troubleshooting.md` need rewriting.
- **CNI Helm tweaks.** Cilium on Talos needs Talos-specific values (cgroup
  handling, `securityContext.capabilities`, `k8sServiceHost` pointing at the
  Talos API endpoint). The existing values are ~80% there but not turnkey.
- **Identity/naming.** The repo, `CLUSTER_NAME`, and Docker network names are all
  `k3d-app-delivery-fabric`. Cosmetic, but pervasive.

---

## 4. Portability of the CNI layer (detail)

The Cilium install is closer to Talos-ready than you'd expect:
`ipam.mode=kubernetes`, `kubeProxyReplacement=true`, `k8sServiceHost/Port`,
`nodePort.enabled=true` (`install-cilium.sh:28-34`) are exactly the knobs Talos
guides recommend. The Talos-specific deltas are: mount/cgroup settings and
`securityContext` capabilities for the cilium-agent, and pointing
`k8sServiceHost` at the Talos control-plane endpoint. Calico needs the analogous
"non-flannel, self-managed" values it mostly already uses. **Neither is a
rewrite — they're value overlays gated on the substrate.**

---

## 5. Effort estimate (VM route)

| Work item | Size |
|---|---|
| New `create-cluster.sh` (talosctl gen/apply/bootstrap/kubeconfig) | **L** |
| VM provisioning layer (image + govc/Terraform or qemu) | **L** (net-new) |
| Machine-config templates (cni:none, proxy off, registry mirrors, static IPs) | M |
| `lib.sh` host-addr / net-mode simplification | S |
| CNI Helm value overlays for Talos | S–M |
| `install-prereqs.sh` (talosctl in, k3d out) | S |
| Taskfile teardown + naming | S |
| Docs rewrite (architecture, operations, reference, troubleshooting) | **L** |
| GitOps layer (Argo, apps, profiles, exposure) | **none — portable** |

Overall: a **medium-to-large** effort, front-loaded on `create-cluster.sh`, the
new VM provisioning layer, and docs. The declarative app half of the repo is
untouched.

---

## 6. Recommendation

**Don't rip and replace. Add Talos as an optional, VM-based cluster provider
behind the existing `task up` interface**, and keep the entire GitOps layer as-is.

Concretely:
1. Introduce a `CLUSTER_PROVIDER=k3d|talos` switch in `lab.env`. `task up` fans
   out to `create-cluster.sh` (k3d, unchanged) or a new `create-cluster-talos.sh`.
   Everything from `cni:install` upward is shared and untouched.
2. Target **Talos on VMs** (vSphere via govc/Terraform, or local qemu for
   dev). **Skip Talos-in-Docker** — it doesn't serve the L2 purpose and hits the
   `cni: none` Docker limitation.
3. Phase it: (a) stand up Talos + Cilium + Argo by hand and confirm F5 BIG-IP/CIS
   reaches NodePorts at L2 with no macvlan hack; (b) script it into the provider;
   (c) port docs.

**Choose Talos when** the goal is production-faithful F5/CNI integration testing
and you have vSphere/Proxmox capacity — it makes the L2 story cleaner and the
cluster more realistic. **Stay on k3d when** you want fast, disposable,
single-host labs — Talos-in-Docker does not beat k3d there, and the VM route
costs you k3d's speed. Keeping both, gated on one switch, gets you the realism
without throwing away the fast path.

---

### Sources
- [Talos: local QEMU platform](https://www.talos.dev/latest/talos-guides/install/local-platforms/qemu/)
- [Talos discussion #12884 — Cilium `cni: none` with Docker in v1.12+](https://github.com/siderolabs/talos/discussions/12884)
- [Talos discussion #8819 — machines on a network with a Docker cluster](https://github.com/siderolabs/talos/discussions/8819)
- [Talos discussion #8940 — registry mirrors before a running CNI](https://github.com/siderolabs/talos/discussions/8940)
- [Sidero docs — Deploying Cilium as the CNI](https://docs.siderolabs.com/kubernetes-guides/cni/deploying-cilium)
</content>
</invoke>
