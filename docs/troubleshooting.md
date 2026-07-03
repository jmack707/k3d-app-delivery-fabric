# Troubleshooting

Common failure modes, each as **symptom → cause → fix**. For how the pieces fit
together see [architecture.md](architecture.md).

First stop for almost anything:

```bash
task argocd:apps                 # per-Application SYNC / HEALTH
kubectl get pods -A | grep -v -E 'Running|Completed'
task cni:status
```

---

## Root app stuck `Sync = Unknown` (`authentication required`)

**Symptom.** The Argo `Application` conditions show:

```
ComparisonError: Failed to load target state: failed to generate manifest for
source 1 of 1: rpc error: code = Unknown desc = authentication required
```

and no child apps are ever created.

**Cause.** Argo CD's repo-server can't clone the source repo — almost always
because `ARGOCD_REPO_URL` resolved to a **private** Git remote (e.g. private
GitHub) with no credential. This commonly happens when `lab.env` is recreated
blank and the bootstrap falls back to the git `origin`.

**Fix — preferred: use the public Gitea source.**

```bash
# in lab.env
ARGOCD_REPO_URL=http://host.k3d.internal:3000/giteaadmin/k3d-app-delivery-fabric.git
ARGOCD_TARGET_REVISION=<your branch>
```
```bash
task argocd:bootstrap && task argocd:wait
```

(With a running Gitea, leaving `ARGOCD_REPO_URL` blank also works — the bootstrap
auto-detects Gitea. `task gitea:setup` writes these for you.)

**Fix — alternative: give Argo a credential for the private repo.** Put a
read-scoped token in `lab.secrets`, then re-bootstrap:

```bash
# lab.secrets
ARGOCD_REPO_USERNAME=git
ARGOCD_REPO_PASSWORD=ghp_your_token
```

**Verify the repo-server can reach the source:**

```bash
kubectl -n argocd exec deploy/argocd-repo-server -- \
  git ls-remote http://host.k3d.internal:3000/giteaadmin/k3d-app-delivery-fabric.git | head
```

Refs printed → reachable. If it hangs, see
[repo-server can't reach Gitea](#repo-server-cant-reach-gitea).

---

## Bootstrap banner shows the wrong repo

**Symptom.** `task argocd:bootstrap` prints `Repo: https://github.com/...` when
you expected Gitea (or vice-versa).

**Cause.** `ARGOCD_REPO_URL` is empty in `lab.env`, so the bootstrap fell back
through the [resolution order](architecture.md#repo-url-resolution-order). A
blank value falls back to a running Gitea, then to git `origin`.

**Fix.** Set `ARGOCD_REPO_URL` explicitly in `lab.env` and re-bootstrap. Always
**read the banner** — `Repo:` shows exactly what Argo will clone.

---

## An app stuck `OutOfSync / Missing` — `provided port is already allocated`

**Symptom.** One app won't sync; its operation message says e.g.:

```
Service "crapi-web" is invalid: spec.ports[1].nodePort: Invalid value: 30443:
provided port is already allocated
```

**Cause.** Two Services want the same host NodePort. (Argo CD's own server
defaults its HTTPS NodePort to `30443`, which collides with crAPI — the lab pins
it to `30091` to avoid this, but a stale/leftover Service can also hold a port.)

**Diagnose — find the holder:**

```bash
kubectl get svc -A | grep 30443
```

**Fix.**

- If a **leftover/duplicate** Service holds it, delete it and let Argo recreate:
  ```bash
  kubectl -n <ns> delete svc <name> --force --grace-period=0
  kubectl -n argocd annotate app <app> argocd.argoproj.io/refresh=hard --overwrite
  ```
- If it's **Argo's own** `argocd-server` on `30443`, re-install picks up the
  pinned `30091`; or patch the running Service:
  ```bash
  kubectl -n argocd patch svc argocd-server -p '{"spec":{"ports":[{"port":443,"nodePort":30091}]}}'
  ```

A `refresh=hard` only re-*compares*; if auto-sync is in backoff, force a sync
from the UI (**SYNC**) or:

```bash
kubectl -n argocd patch app <app> --type merge \
  -p '{"operation":{"initiatedBy":{"username":"admin"},"sync":{"prune":true,"syncStrategy":{"apply":{}}}}}'
```

---

## crAPI stuck `Synced / Progressing` forever

**Symptom.** Every crAPI pod is `Running`, but the Application never reaches
`Healthy`; the not-healthy resource is `Service/mailhog-web-ingress`
(`Progressing`).

**Cause.** A Service of type `LoadBalancer` never gets an external IP in this
cluster (k3s ServiceLB is disabled), so Argo reports it `Progressing` forever.

**Fix (already in the lab).** The lab patches the crAPI chart so
`mailhog-web-ingress` (and `crapi-web`) are non-LoadBalancer; MailHog is reached
via `task crapi:mail`. If you re-vendored the chart and lost the patch, re-apply
it — see [stale crAPI patch](#crapi-chart-update-lost-the-lab-patch). More
generally, any `LoadBalancer` Service will hang `Progressing` here; use NodePort
or ClusterIP instead.

---

## `exposure` app stuck `Progressing`

**Symptom.** With `INGRESS_KIND != none`, the `exposure` Application is `Synced`
but stays `Progressing`.

**Cause.** This is **expected** when no matching controller is present. The lab
only *emits* the routing objects (`Ingress`/`VirtualServer`/`HTTPRoute`); Argo
judges their health by whether a controller has accepted/addressed them, and the
controller is run by a **separate project**.

**Fix / options.**

- Leave it — the objects are correct; they go `Healthy` once a controller (run
  elsewhere) programs them.
- Or set `INGRESS_KIND=none` and re-bootstrap to prune the layer (and let
  `task argocd:wait`/`task up` pass).

For `cis`/`gateway`, if Argo reports `no matches for kind VirtualServer/HTTPRoute`,
the controller's **CRDs aren't installed** — that's the separate project's job.

---

## `task up` fails: cluster already exists

**Symptom.**

```
FATA Failed to create cluster 'k3d-app-delivery-fabric' because a cluster with that name already exists
```

**Cause.** You ran `task cluster:only` (or `task cluster`) and then `task up`,
which tries to create the cluster again.

**Fix.** `task up` is idempotent and now **skips** creation when the cluster
exists, converging the rest. If you hit this on an older checkout, either run the
post-cluster steps directly, or `task reset` to rebuild cleanly. To rebuild from
scratch, always use `task reset` (or `task down` first).

---

## repo-server can't reach Gitea

**Symptom.** The root app stays `Unknown`, and the in-cluster `git ls-remote`
against the Gitea URL hangs or errors (but Gitea is up on the host).

**Cause.** Argo's repo-server is a **pod** and reaches Gitea via the cluster
gateway alias `host.k3d.internal:3000`. That path only works if Gitea is
published on all interfaces (it is, by default) and the alias resolves.

**Fix.** Use the host-IP form of the URL instead and re-bootstrap:

```bash
# lab.env
ARGOCD_REPO_URL=http://<LAB_HOST_IP>:3000/giteaadmin/k3d-app-delivery-fabric.git
```
```bash
task argocd:bootstrap
```

Confirm Gitea has your latest commit with `task gitea:status` (and `task
gitea:push` if not).

---

## crAPI chart-update lost the lab patch

**Symptom.** After `task crapi:chart:update`, the script warns:

```
lab-chart.patch did NOT apply — upstream changed these files
```

**Cause.** Re-vendoring overwrites `apps/crapi/chart/`; the lab re-applies
`apps/crapi/lab-chart.patch` automatically, but upstream changed the two Service
templates enough that the patch no longer fits.

**Fix.** Re-add the `type` overrides by hand in
`apps/crapi/chart/templates/web/ingress.yaml` and
`apps/crapi/chart/templates/mailhog/ingress.yaml` (make `type` come from a value,
default `LoadBalancer`; omit `nodePort` when `ClusterIP`), then regenerate the
patch (the script prints the exact `git diff … > apps/crapi/lab-chart.patch`
command).

---

## `task health` / `task test` report nothing

**Symptom.** No apps listed.

**Cause.** `health`/`test` derive the app list from Argo Applications
(`kubectl get applications -n argocd`). If Argo isn't installed/bootstrapped yet,
there's nothing to enumerate.

**Fix.** Finish the bring-up (`task argocd:bootstrap && task argocd:wait`), or run
`task up`. For a cluster with no apps by design, use `task cluster:only` (which
skips the app checks).

---

## Apps pull images slowly / from the internet

**Symptom.** `create-cluster.sh` warns `Registry not running — pods will pull
images from the public internet`, and first sync is slow.

**Cause.** The host registry isn't running or isn't primed. (Only lab images
tagged with the local registry go through the mirror; upstream images like
`crapi/*`, `postgres`, `mongo` pull from Docker Hub either way.)

**Fix.**

```bash
task registry:setup
task registry:cache     # pre-pull all lab images into the local registry
```

k3d mirrors `host.k3d.internal:5000` (the shim IP in ipvlan mode), so cached
images are used automatically.

**Avoid Docker Hub rate limits.** Anonymous Docker Hub pulls are capped
(100 / 6h per IP), which can throttle or stall a fresh cold start. Put a Docker
Hub login in `lab.secrets` and `task reset` — `create-cluster.sh` wires it into
the nodes' containerd auth for `registry-1.docker.io`:

```ini
# lab.secrets
DOCKERHUB_USER=youruser
DOCKERHUB_PASS=yourtoken     # a Docker Hub access token
```

---

## An app is stuck `Init` / `PodInitializing` for many minutes (wedged image pull)

**Symptom.** An app (classically crAPI's `identity`, which everything else waits
on) sits in `Init:x/y` or `PodInitializing` with **no progress for minutes**,
while other apps came up fine. `kubectl describe pod` shows a `Pulling` event with
**no matching `Pulled`**, and no `ImagePullBackOff` error.

**Cause.** A single Docker Hub image pull has **wedged** (a stalled connection to
a CDN layer that kubelet hasn't timed out on) — distinct from "slow." The host's
own egress is usually fine; it's the in-cluster pull that stuck. Confirm:

```bash
POD=$(kubectl -n crapi get pod -l app=crapi-identity -o name | head -1)
kubectl -n crapi describe $POD | sed -n '/Init Containers:/,$p'   # Pulling but no Pulled
docker exec k3d-<cluster>-agent-0 df -h / | tail -1               # rule out disk-full
```

**Fix — pull on the host, import into the nodes** (bypasses the stuck node pull):

```bash
imgs=$(kubectl -n crapi get pods \
  -o jsonpath='{range .items[*]}{range .spec.containers[*]}{.image}{"\n"}{end}{end}' \
  | sort -u | grep '^crapi/')
for i in $imgs; do docker pull "$i"; done            # host egress is healthy
k3d image import $imgs -c k3d-app-delivery-fabric    # load host→nodes, no Docker Hub
kubectl -n crapi delete pod $(kubectl -n crapi get pods --field-selector=status.phase!=Running -o name)
```

**Prevent it:** run `task registry:cache` before `task up`, and/or set the
`DOCKERHUB_*` credentials above so pulls are authenticated (fewer rate-limit
stalls). If node pulls stall *repeatedly* (not a one-off), suspect NIC-offload /
PMTUD on the ipvlan path — test `docker exec k3d-<cluster>-agent-0 wget -qO /dev/null https://speed.hetzner.de/100MB.bin`;
if it hangs, `sudo ethtool -K <parent-nic> tso off gso off gro off` on the host.

---

## ipvlan mode — nodes on the LAN for an external load balancer

`LAB_NET_MODE=ipvlan` is the **default**: it puts the k3d nodes **directly on your
LAN** at the addresses you list in `LAB_NET_NODE_IPS`, so an external device (e.g.
F5 BIG-IP) reaches node NodePorts at L2 with no host route. `LAB_NET_MODE=macvlan`
is the sibling L2 mode — same LAN placement and the same `LAB_NET_*` settings, but
each node gets its **own MAC** (see [ipvlan vs macvlan](#ipvlan-vs-macvlan) below).
Set the LAN details in `lab.env`, then build:

```bash
task down        # or task reset
task up
kubectl get nodes -o wide     # INTERNAL-IP should equal your LAB_NET_NODE_IPS
```

`lab.env` keys:

```ini
LAB_NET_MODE=ipvlan
LAB_NET_SUBNET=172.16.20.0/24
LAB_NET_GATEWAY=172.16.20.1                                  # your real router
LAB_NET_NODE_IPS="172.16.20.192 172.16.20.193 172.16.20.194" # 1 server + LAB_AGENTS
LAB_NET_SHIM_IP=172.16.20.250
```

**Guardrails.** A preflight (`scripts/l2-preflight.py`) validates these before
building and refuses on: wrong count vs `LAB_AGENTS`, addresses outside the subnet,
collisions with the gateway/shim/`LAB_HOST_IP`, non-contiguous IPs, or a start that
isn't on an aligned boundary (it prints the nearest valid start). After the cluster
comes up, `create-cluster.sh` verifies the live node IPs equal `LAB_NET_NODE_IPS`
and warns if they differ.

**Prefer the zero-config path?** Set `LAB_NET_MODE=bridge` — nodes live on a private
Docker bridge and the `LAB_NET_*` values are ignored (external reachability then via
`LAB_HOST_IP` NodePorts or a static route).

**How it works.** `create-cluster.sh` pre-creates an ipvlan-L2 Docker network on
the NIC that holds `LAB_HOST_IP` (override with `LAB_NET_PARENT`), confines its IPAM
to a range derived from `LAB_NET_NODE_IPS`, runs k3d with `--network … --no-lb`, and
adds a **host shim** (`k3dshim0`, `LAB_NET_SHIM_IP`) so the host and node→host
services (registry, Gitea) can reach the otherwise-isolated nodes. `task config`
shows the resolved Gitea/registry address (the shim IP under ipvlan).

<a id="ipvlan-vs-macvlan"></a>
**ipvlan vs macvlan.** The default `ipvlan` shares the parent NIC's MAC, so it
needs **no promiscuous mode / MAC-spoofing** on the hypervisor — every node
presents the *same* MAC. `macvlan` (`LAB_NET_MODE=macvlan`) is assembled the same
way but gives each node its **own MAC**, which some switches and load balancers
prefer; in return the parent NIC must be allowed to receive those extra MACs —
enable **promiscuous mode + forged transmits** on the vSphere portgroup (bare
metal goes promiscuous automatically). If the MACs are filtered, the nodes come up
but their NodePorts are unreachable. On Proxmox/KVM, either way make sure the VM
NIC's firewall **IP/MAC filter is off**, or the container IPs are dropped.

**The shim is not reboot-persistent.** Re-running `task up` recreates it, or make
it permanent (example for the `172.16.20.0/24` lab; adjust to your values):

```bash
# /etc/systemd/system/k3dshim0.service
[Unit]
After=network-online.target docker.service
Wants=network-online.target
[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/sbin/ip link add k3dshim0 link eth0 type ipvlan mode l2
ExecStart=/sbin/ip addr add 172.16.20.250/32 dev k3dshim0
ExecStart=/sbin/ip link set k3dshim0 up
ExecStart=/sbin/ip route replace 172.16.20.192/27 dev k3dshim0
ExecStop=/sbin/ip link del k3dshim0
[Install]
WantedBy=multi-user.target
```

> On `macvlan`, make the shim the matching driver: swap the first `ExecStart` for
> `ExecStart=/sbin/ip link add k3dshim0 link eth0 type macvlan mode bridge`.

**BIG-IP pool members go green with no route.** CIS now advertises the nodes'
LAN IPs (`172.16.20.x:NodePort`), directly reachable from the BIG-IP self-IP on
the same subnet. The static route from the bridge workaround is no longer needed —
delete it.

**Symptom: `kubectl` can't reach the API after switching.** On ipvlan the API
port isn't published to the host; `create-cluster.sh` rewrites the kubeconfig to
the server node's LAN IP (reached via the shim). If it still fails, confirm the
shim is up (`ip addr show k3dshim0`) and the route exists
(`ip route get <server-LAN-IP>`).

**Revert to the default.** Set `LAB_NET_MODE=bridge`, `task reset`. The leftover
ipvlan network and shim are harmless, but you can remove them:
`docker network rm <cluster>-lan` and `sudo ip link del k3dshim0`.

---

## F5 CIS logs "Cilium node podCIDR annotation not found"

**Symptom.** An external F5 BIG-IP CIS pointed at the lab logs, repeatedly:

```
[WARNING] Cilium node podCIDR annotation not found on node k3d-…-agent-0, node has spec.podCIDR …
```

**Cause.** CIS is running in **cluster / static-routing mode** (BIG-IP routes to
pod IPs), where it needs each node's pod CIDR. It reads that from a Node
annotation — `network.cilium.io/ipv4-pod-cidr` on Cilium ≥ 1.13, or the legacy
`io.cilium.network.ipv4-pod-cidr` — and takes the node IP from
`node.Status.Addresses`. This lab installs Cilium with **`ipam.mode=kubernetes`**,
where the pod CIDR is authoritative on `node.spec.podCIDR` (allocated by k3s from
`10.42.0.0/16`) and Cilium **does not write that annotation** — it only annotates
when it *owns* CIDR allocation (cluster-pool / cluster-scope IPAM). So the
annotation is absent and CIS warns. Note `annotateK8sNode=true` does **not** fix
this under `kubernetes` IPAM — it stays inert because Cilium isn't the CIDR owner.

**Fix (built in).** `scripts/install-cilium.sh` copies each node's `spec.podCIDR`
into the `network.cilium.io/ipv4-pod-cidr` annotation after the CNI is up,
re-applied on every `task up` / `task reset`, so the CIS integration survives a
rebuild. Verify:

```bash
kubectl get nodes -o custom-columns=\
NAME:.metadata.name,\
SPEC_PODCIDR:.spec.podCIDR,\
CILIUM_ANNO:.metadata.annotations.'network\.cilium\.io/ipv4-pod-cidr'
# CILIUM_ANNO should equal SPEC_PODCIDR on every node
```

If a node shows `<none>`, re-run `bash scripts/install-cilium.sh` (idempotent). To
stamp it by hand as a one-off:

```bash
for n in $(kubectl get nodes -o jsonpath='{.items[*].metadata.name}'); do
  cidr=$(kubectl get node "$n" -o jsonpath='{.spec.podCIDR}')
  kubectl annotate node "$n" "network.cilium.io/ipv4-pod-cidr=$cidr" --overwrite
done
```

**Don't need cluster mode?** If BIG-IP can reach the apps as `<node-IP>:<NodePort>`
(the default with `ipvlan`/`macvlan` — nodes are on the LAN), run CIS with
`--pool-member-type=nodeport` instead. In nodeport mode CIS never reads pod CIDRs,
so this warning disappears entirely and no annotation is required. See
[Wiring an external BIG-IP (CIS)](operations.md#wiring-an-external-big-ip-cis).
