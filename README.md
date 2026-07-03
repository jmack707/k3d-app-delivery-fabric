# k3d-app-delivery-fabric

A self-contained, **GitOps-driven** Kubernetes lab built on [k3d](https://k3d.io).
It runs a set of intentionally-vulnerable demo apps (crAPI, Juice Shop, DVGA,
VAmPI) on a cluster with **no ingress controller, no LoadBalancer, and a CNI of
your choice** — purpose-built for CNI comparison (Calico vs Cilium), network-policy
testing, and as a stable backend for ingress / load-balancer integration work
done in a **separate** project.

The cluster's desired state lives in Git. [Argo CD](https://argo-cd.readthedocs.io)
reconciles it. You change YAML and push — you don't `kubectl apply` apps by hand.

> ⚠️ The demo apps are **deliberately vulnerable**. Run this on an isolated lab
> network, never on anything reachable from the internet.

---

## What you get

- A **k3d** cluster with no Klipper ServiceLB, no Traefik, and no default CNI.
- Your choice of **Cilium** (default) or **Calico**, installed post-cluster.
- **Argo CD** managing every app via an app-of-apps, reconciled from Git.
- **Self-hosted Gitea** (optional) as Argo's source of truth — no GitHub
  dependency, fully air-gappable. (GitHub also works.)
- A host-side **Docker registry** for fast, offline image pulls.
- An optional host-side **LDAP directory** ([lldap](https://github.com/lldap/lldap))
  pre-seeded with users and groups, serving LDAPS with a lab-CA cert — for
  authentication testing (`task ldap:setup`).
- One-switch **exposure profiles** (NodePort/ClusterIP × HTTP/HTTPS) and an
  optional **routing layer** that emits `Ingress` / F5 `VirtualServer` /
  Gateway API `HTTPRoute` manifests for an externally-managed controller.
- Two **network modes**: `macvlan` (default) puts the nodes on your LAN for an
  external load balancer (e.g. F5 BIG-IP) to reach at L2 — each node gets its own
  MAC (needs vSwitch promiscuous mode + forged transmits); `bridge` is a
  self-contained fallback.

### Capabilities at a glance

| Dimension | Options | Set with |
|---|---|---|
| OS | Debian/Ubuntu · RHEL family (Rocky/AlmaLinux/RHEL/Fedora) | — (auto-detected) |
| CNI | Cilium (default) · Calico | `CNI` |
| Network mode | macvlan (nodes on LAN, per-node MAC, default) · bridge (private Docker net) | `LAB_NET_MODE` |
| GitOps source | self-hosted Gitea (default) · GitHub / any `origin` | `ARGOCD_REPO_URL` |
| Exposure profile | mixed · nodeport-http/https · clusterip-http/https | `LAB_PROFILE` |
| Routing layer | none · nginx · cis (F5) · gateway | `INGRESS_KIND` |
| Apps | crAPI · Juice Shop · DVGA · VAmPI | `argocd/lab-apps/values.yaml` |
| Air-gap | local registry + Gitea, no internet needed after cache | `task registry:cache` |

---

## Architecture at a glance

```
   HOST (long-lived)        ┌─ registry ──┐  ┌─ local CA ─┐  ┌─ Gitea (Git repo) ─┐
                            └──────┬──────┘  └─────┬──────┘  └─────────┬──────────┘
                                   │ images        │ certs             │ Argo clones
   ─────────────────────────────────────────────────────────────────────────────
   BOOTSTRAP (task up)   ca:init → k3d cluster → CNI → cert-manager → Argo CD
   ─────────────────────────────────────────────────────────────────────────────
   GITOPS (Argo CD)      root app ─▶ app-of-apps ─▶ crapi · juiceshop · dvga · vampi
                                                  └▶ exposure (optional routing)
```

Everything above the lines is bootstrapped **imperatively** (it must exist before
GitOps can run). Everything below is **declarative** — Argo CD watches Git and
makes the cluster match. Full detail in
[docs/architecture.md](docs/architecture.md).

---

## Prerequisites

Debian/Ubuntu (apt) or the RHEL family — Rocky, AlmaLinux, RHEL, CentOS Stream,
Fedora (dnf/yum). `sudo bash scripts/install-prereqs.sh` installs everything.
`task` itself is one of the things it installs, so run the script directly the
first time (`task install` only works once `task` is on your PATH):

| Tool | Purpose |
|---|---|
| Docker CE | Runs k3d nodes, the registry, and Gitea |
| kubectl | Cluster management |
| k3d v5.7.4 | Kubernetes-in-Docker |
| Helm + helm-diff plugin | CNI, cert-manager, Argo CD, app charts |
| Helmfile | Helm release management (installed & verified by `task check`) |
| Task | Taskfile automation |
| jq, python3, `htpasswd` (apache2-utils / httpd-tools), `envsubst` (gettext), openssl, curl | Script dependencies |

Run `task check` any time to verify tooling and that `lab.env` / `lab.secrets`
exist.

---

## Quick start

```bash
# 1. Install prerequisites (once; log out/in afterwards for the docker group)
#    Run the script directly — `task` is installed *by* this step.
sudo bash scripts/install-prereqs.sh

# 2. Configure
cp lab.env.example lab.env
cp lab.secrets.example lab.secrets        # optional credentials
#    Set LAB_HOST_IP (your VM's IP). The default network mode is macvlan, so also
#    set the LAB_NET_* LAN details (subnet/gateway/node IPs/shim) — or switch to
#    LAB_NET_MODE=bridge for a self-contained cluster with no LAN config.

# 3. Start the host registry (survives cluster rebuilds)
task registry:setup
task registry:cache                        # optional: pre-pull images

# 4. (Recommended) self-hosted Git as Argo's source
task gitea:setup                           # creates the repo, wires lab.env for you

# 5. Bring the lab up, then verify
task up
task health
task test
```

`task up` is **idempotent** — re-run it any time to converge. To rebuild the
cluster from scratch, use `task reset`.

Cluster-only (pure network testing, no apps):

```bash
task cluster:only
```

---

## App endpoints

The address a NodePort answers on depends on `LAB_NET_MODE` (a ClusterIP app
publishes no NodePort — reach it via port-forward):

- **`macvlan` (default)** — nodes are on your LAN, so NodePorts answer on the
  **node IPs** (`LAB_NET_NODE_IPS`); any node works. `task argocd:ui`,
  `task health`, and `task test` print/probe the live node URLs for you.
- **`bridge`** — NodePorts are published on `LAB_HOST_IP`.

| App | HTTP | HTTPS (when its profile enables TLS) |
|---|---|---|
| crAPI | `http://<HOST>:30080` | `https://<HOST>:30443` |
| Juice Shop | `http://<HOST>:30081` | `https://<HOST>:30444` |
| DVGA | `http://<HOST>:30082` | `https://<HOST>:30445` |
| VAmPI | `http://<HOST>:30083` | `https://<HOST>:30446` |
| **Argo CD UI** | `http://<HOST>:30090` | — (insecure HTTP, lab only) |

`<HOST>` = a node IP from `LAB_NET_NODE_IPS` (macvlan) or `LAB_HOST_IP` (bridge).

Argo CD login: `admin` / `task argocd:password`. Per-app ports live in
`argocd/lab-apps/values.yaml` (not `lab.env`) and can change via GitOps as long
as they stay within `NODEPORT_RANGES`.

---

## The GitOps loop

The core day-2 workflow — never `kubectl apply` apps directly:

```bash
# edit YAML (an app chart, lab-apps values, or a profile) → commit → publish → reconcile
git commit -am "tweak exposure"
task gitea:push          # push to Argo's source of truth (Gitea)
task argocd:sync         # nudge Argo (it auto-refreshes anyway)
task argocd:apps         # watch SYNC / HEALTH
```

**Switch the whole lab's exposure** with one line in `lab.env`:

```bash
LAB_PROFILE=clusterip-http      # mixed | nodeport-http | nodeport-https | clusterip-http | clusterip-https
# then: task argocd:bootstrap && task argocd:wait
```

See [docs/operations.md](docs/operations.md) for changing a single app, adding
/removing apps, and the routing layer.

---

## Ingress / load balancer — out of scope (by design)

This lab **does not install or run** an ingress controller or load balancer. It
*can* emit the routing manifests for one:

```bash
INGRESS_KIND=nginx       # none | nginx | cis | gateway
# then: task argocd:bootstrap && task argocd:wait
```

…which renders an `Ingress` / F5 `VirtualServer` / Gateway API `HTTPRoute` per
app, pointing at the existing Services. **Installing and operating** NGINX
Ingress, F5 BIG-IP CIS, or NGINX Gateway Fabric is the job of a **separate
project** — those objects only carry traffic once that controller is present.
Details in
[docs/architecture.md](docs/architecture.md#the-exposure-layer-ingress_kind).

---

## Configuration

`lab.env` holds **host/infra** settings only (IP, CNI, NodePort ranges, profile
and routing selectors, registry/Gitea/Argo ports). **What deploys and how it's
exposed lives entirely in Git** (`argocd/lab-apps/`), and `task health`/`test`
read the live cluster — so there are no app lists to keep in sync. Credentials go
in `lab.secrets` (gitignored). Full tables in
[docs/reference.md](docs/reference.md).

Run **`task config`** to see the whole picture at a glance — your `lab.env`
settings, the *resolved* GitOps source Argo CD will use (an empty
`ARGOCD_REPO_URL` falls back to a running Gitea, then the git `origin`), and the
*live* root Application it's actually reconciling — with a warning if the live
source has drifted from `lab.env`.

**Network mode.** By default (`LAB_NET_MODE=macvlan`) the k3d nodes sit **directly
on your LAN** at the addresses in `LAB_NET_NODE_IPS`, each with its own MAC, so an
external load balancer (e.g. F5 BIG-IP) reaches their NodePorts at L2 with no host
route — set `LAB_NET_SUBNET`/`GATEWAY`/`NODE_IPS`/`SHIM_IP` to match your LAN (a
preflight validates them; `LAB_NET_PARENT` auto-detects the NIC) and allow
promiscuous mode + forged transmits on the vSwitch. Don't need that, or don't have
a free LAN IP block? Set `LAB_NET_MODE=bridge` for a self-contained cluster with
zero network config. See
[docs/troubleshooting.md](docs/troubleshooting.md#macvlan-mode--nodes-on-the-lan-for-an-external-load-balancer).

---

## Documentation

| Doc | What's in it |
|---|---|
| [docs/architecture.md](docs/architecture.md) | How it all fits: bootstrap vs GitOps, app-of-apps, Gitea source, profiles, exposure layer, NodePort ranges, the vendored crAPI chart. |
| [docs/operations.md](docs/operations.md) | Day-2 runbook: lifecycle, the GitOps loop, switching profiles/exposure, adding apps, host services, TLS trust. |
| [docs/reference.md](docs/reference.md) | Lookup tables: `lab.env`/`lab.secrets`, tasks, ports, profiles, `INGRESS_KIND`, app inventory, repo layout. |
| [docs/troubleshooting.md](docs/troubleshooting.md) | Real failure modes and fixes. |

---

## Repository layout

```
apps/        per-app Helm charts (+ vendored crAPI chart)
argocd/      root app-of-apps, lab-apps chart + profiles, exposure layer
ldap/        lldap host-service seed data (users/groups) + issued LDAPS cert
scripts/     bootstrap, lifecycle, registry/Gitea/LDAP helpers, verification
docs/        architecture · operations · reference · troubleshooting
Taskfile.yaml · lab.env.example · lab.secrets.example
```
