# Reference

Lookup tables for `lab.env`, `lab.secrets`, tasks, ports, profiles, and the app
inventory. For narrative explanations see [architecture.md](architecture.md) and
[operations.md](operations.md).

---

## `lab.env` variables

`lab.env` holds **host/infra** settings only. Which apps deploy and how they're
exposed lives in Git (`argocd/lab-apps/`), not here.

| Variable | Default | Change needs | Notes |
|---|---|---|---|
| `LAB_HOST_IP` | — (required) | `task reset` | Your VM's primary IP. In `bridge` mode external clients reach apps here; in `macvlan` mode it's used to auto-detect the parent NIC. |
| `LAB_DOMAIN` | `lab.local` | re-sync | Base domain for app hostnames / TLS SANs. |
| `CLUSTER_NAME` | `k3d-app-delivery-fabric` | `task reset` | k3d cluster name. |
| `CNI` | `cilium` | `task reset` | `cilium` or `calico` (installed post-cluster). |
| `LAB_AGENTS` | `2` | `task reset` | k3d agent node count (server is always 1). |
| `LAB_NET_MODE` | `macvlan` | `task reset` | `macvlan` (nodes on your LAN, one MAC per node — needs vSwitch promiscuous mode + forged transmits, default) · `bridge` (private Docker net, zero LAN config). |
| `LAB_NET_PARENT` | _(blank → auto)_ | `task reset` | macvlan parent NIC; blank auto-detects the iface holding `LAB_HOST_IP`. |
| `LAB_NET_SUBNET` | `172.16.20.0/24` | `task reset` | macvlan: your LAN subnet (CIDR). |
| `LAB_NET_GATEWAY` | `172.16.20.1` | `task reset` | macvlan: your LAN's real router. |
| `LAB_NET_NODE_IPS` | `"…192 …193 …194"` | `task reset` | macvlan: exact node LAN IPs — server first; count = `1 + LAB_AGENTS`; contiguous, free, aligned start. Become the CIS/BIG-IP pool members. |
| `LAB_NET_SHIM_IP` | `172.16.20.250` | `task reset` | macvlan: free host address for the `k3dshim0` shim so host↔node services work. |
| `LAB_PROFILE` | `mixed` | re-bootstrap | Exposure scenario; selects `lab-apps/profiles/<name>.yaml`. |
| `INGRESS_KIND` | `none` | re-bootstrap | Routing layer flavour: `none`/`nginx`/`cis`/`gateway`. |
| `NODEPORT_RANGES` | `"30080-30099 30440-30459"` | `task reset` | **bridge only** — host NodePort bands published at create (the L2 modes don't host-publish). |
| `ARGOCD_HTTP_PORT` | `30090` | `task reset` | Argo CD UI NodePort. In `bridge` mode must fall within `NODEPORT_RANGES`. |
| `ARGOCD_REPO_URL` | _(blank → auto)_ | re-bootstrap | Argo's source repo; blank auto-detects (Gitea → origin). |
| `ARGOCD_TARGET_REVISION` | _(blank → branch)_ | re-bootstrap | Branch/tag/SHA Argo tracks; blank = current branch. |
| `ARGOCD_WAIT_TIMEOUT` | `900` | n/a | Seconds `task argocd:wait` blocks for Healthy. |
| `REGISTRY_PORT` | `5000` | restart registry | Host registry port. |
| `REGISTRY_NAME` | `k3d-app-delivery-fabric-registry` | restart registry | Registry container name. |
| `GITEA_HTTP_PORT` | `3000` | restart Gitea | Gitea host port. |
| `GITEA_NAME` | `k3d-app-delivery-fabric-gitea` | restart Gitea | Gitea container name. |
| `GITEA_REPO` | `k3d-app-delivery-fabric` | re-setup | Repo name created in Gitea. |
| `GITEA_ADMIN_USER` | `giteaadmin` | re-setup | Gitea admin username. |
| `GITEA_IMAGE` | `gitea/gitea:1.22` | restart Gitea | Gitea image (commented by default). |
| `LDAP_NAME` | `k3d-app-delivery-fabric-ldap` | restart LDAP | lldap container name. |
| `LDAP_LDAP_PORT` | `389` | restart LDAP | Host port → container LDAP (3890). |
| `LDAP_LDAPS_PORT` | `636` | restart LDAP | Host port → container LDAPS (6360). |
| `LDAP_WEB_PORT` | `17170` | restart LDAP | Host port → container web UI (17170). |
| `LDAP_ADMIN_USER` | `admin` | restart LDAP | lldap admin username / bind user. |
| `LDAP_BASE_DN` | _(blank → from `LAB_DOMAIN`)_ | restart LDAP | Directory base DN; blank = `LAB_DOMAIN` as dc components. |
| `LDAP_IMAGE` | `lldap/lldap:stable` | restart LDAP | lldap image (commented by default). |

**Repo-URL resolution** (when `ARGOCD_REPO_URL` is blank): explicit value →
running Gitea with the lab repo → git `origin`. See
[architecture.md](architecture.md#source-of-truth-gitea-or-github).

---

## `lab.secrets` variables

`lab.secrets` is gitignored. All entries are optional.

| Variable | Purpose |
|---|---|
| `ARGOCD_ADMIN_PASSWORD` | Custom Argo CD admin password (bcrypt-hashed at install). |
| `ARGOCD_REPO_USERNAME` | Git username for a **private** `origin` repo (PAT auth ignores it; default `git`). |
| `ARGOCD_REPO_PASSWORD` | Git token/password for a **private** `origin` repo (a GitHub PAT with read access). |
| `GITEA_ADMIN_PASSWORD` | Gitea admin password (used to create the repo and push). |
| `LDAP_ADMIN_PASSWORD` | lldap admin/bind password (also authenticates the seed step). |
| `LDAP_JWT_SECRET` | Signs lldap web-session JWTs (any random string). |
| `LDAP_KEY_SEED` | Seeds lldap's private-key derivation (any random string). |
| `DOCKERHUB_USER` / `DOCKERHUB_PASS` | Docker Hub login for **node** image pulls — `create-cluster.sh` wires it into containerd auth so pulls beat the anonymous rate limit (use an access token as the password). Needs `task reset` to apply. |
| `NGINX_JWT`, `BIGIP_*` | Placeholders for future modules. |

> A **public** Gitea repo needs no credential. `ARGOCD_REPO_USERNAME/PASSWORD` are
> only for a private `origin` (e.g. a private GitHub repo).

---

## Tasks

Run `task --list` for the live list. Grouped here by area.

### Lifecycle
| Task | Description |
|---|---|
| `task up` | Full bring-up (idempotent): cluster → CNI → cert-manager → Argo CD → apps. |
| `task down` | Delete the cluster (registry, CA, Gitea preserved). |
| `task reset` | `down` + `up` (rebuild the cluster). |
| `task cluster:only` | Cluster + CNI only (no apps). |
| `task cluster:reset` | Rebuild cluster + CNI only. |
| `task health` | Verify nodes, CNI, app rollouts, NodePort reachability. |
| `task test` | Curl smoke tests against exposed app endpoints. |

### Setup
| Task | Description |
|---|---|
| `task install` | Install prerequisites (sudo; Debian/Ubuntu or RHEL family). |
| `task check` | Verify tools + `lab.env`/`lab.secrets` exist. |
| `task config` | Show lab config + GitOps source (`lab.env` vs resolved vs live), and flag drift. |
| `task ca:init` | Create the local root CA. |
| `task cluster` | Create the k3d cluster (skips if it exists). |
| `task cni:install` / `cni:status` / `cni:hubble` | Install / status / Hubble UI (Cilium). |
| `task pre-deploy` | Bootstrap cert-manager + CA + ClusterIssuer. |

### Argo CD
| Task | Description |
|---|---|
| `task argocd:install` | Install Argo CD via Helm (NodePort UI). |
| `task argocd:bootstrap` | Resolve repo + apply the root app-of-apps. |
| `task argocd:wait` | Block until all Applications are Synced/Healthy. |
| `task argocd:apps` | List Applications with sync/health. |
| `task argocd:sync` | Force a hard refresh/sync of all Applications. |
| `task argocd:password` | Print the initial admin password. |
| `task argocd:ui` | Print the UI URL. |

### Gitea (self-hosted Git)
| Task | Description |
|---|---|
| `task gitea:setup` | Start Gitea, create the repo, push, wire `lab.env`. |
| `task gitea:push` | Push the current branch to Gitea. |
| `task gitea:status` / `gitea:ui` | Container/repo status; print UI URL. |
| `task gitea:stop` / `gitea:rm` | Stop (keep data) / remove container + volume. |

### LDAP (lldap directory)
| Task | Description |
|---|---|
| `task ldap:setup` | Start lldap, issue its LDAPS cert, seed users/groups. |
| `task ldap:seed` | Re-seed users/groups from `ldap/bootstrap/` (idempotent). |
| `task ldap:status` / `ldap:ui` | Container status + endpoints; print UI URL. |
| `task ldap:stop` / `ldap:rm` | Stop (keep data) / remove container + volume. |

### Registry
| Task | Description |
|---|---|
| `task registry:setup` | Start the registry container (once). |
| `task registry:status` / `ls` | State + counts / list images. |
| `task registry:cache` | Pull all lab images → local registry. |
| `task registry:flush` | Delete all images (prompts). |
| `task registry:stop` / `rm` | Stop (keep data) / remove container + volume. |

### crAPI helpers
| Task | Description |
|---|---|
| `task crapi:mail` | Port-forward MailHog UI to `localhost:8025`. |
| `task crapi:logs` | Tail the identity service logs. |
| `task crapi:chart:update` | Re-vendor the upstream chart (re-applies lab patch). |

---

## Ports

| Service | Default NodePort | Notes |
|---|---|---|
| crAPI HTTP | `30080` | |
| crAPI HTTPS | `30443` | crAPI always serves both. |
| Juice Shop HTTP | `30081` | |
| Juice Shop HTTPS | `30444` | when TLS enabled. |
| DVGA HTTP | `30082` | |
| DVGA HTTPS | `30445` | when TLS enabled. |
| VAmPI HTTP | `30083` | |
| VAmPI HTTPS | `30446` | when TLS enabled. |
| Argo CD UI | `30090` | HTTP (insecure, lab only). |

**Where a NodePort answers depends on `LAB_NET_MODE`:** in `macvlan` (default) on
the **node LAN IPs** (`LAB_NET_NODE_IPS`); in `bridge` on `LAB_HOST_IP` (only
then do `NODEPORT_RANGES` apply — the ports must be published at create). A
ClusterIP app publishes **no** NodePort. Per-app port assignments are in
`argocd/lab-apps/values.yaml`.

**Host-service ports** (published by the host containers, not NodePorts — answer
on `LAB_HOST_IP`): registry `5000`, Gitea `3000`, LDAP `389` (LDAP) / `636`
(LDAPS) / `17170` (lldap web UI).

---

## Exposure profiles

Selected by `LAB_PROFILE`; files in `argocd/lab-apps/profiles/`.

| Profile | Service type | Scheme | Reachable on host? |
|---|---|---|---|
| `mixed` | per-app (the committed mix) | per-app | per-app |
| `nodeport-http` | NodePort | HTTP | yes |
| `nodeport-https` | NodePort | HTTPS | yes |
| `clusterip-http` | ClusterIP | HTTP | no (ingress-prep) |
| `clusterip-https` | ClusterIP | HTTPS | no (ingress-prep) |

---

## `INGRESS_KIND` options

The lab **renders** these manifests; the controller that consumes them is run by
a **separate project**.

| Value | Renders (per app) | Requires (elsewhere) |
|---|---|---|
| `none` | nothing | — |
| `nginx` | `networking.k8s.io/v1` Ingress | an NGINX ingress controller |
| `cis` | `cis.f5.com/v1` VirtualServer | F5 CIS CRDs + controller + BIG-IP |
| `gateway` | `gateway.networking.k8s.io/v1` Gateway + HTTPRoute | Gateway API CRDs + controller |

Per-controller settings: `argocd/exposure/values.yaml`.

---

## App inventory

| App | Namespace | Service / Deployment | Container port | Chart |
|---|---|---|---|---|
| crAPI | `crapi` | `crapi-web` | 80 / 443 | vendored OWASP (`apps/crapi/chart`) |
| Juice Shop | `juice-shop` | `juice-shop` | 3000 | `apps/juiceshop/chart` |
| DVGA | `dvga` | `dvga` | 5013 | `apps/dvga/chart` |
| VAmPI | `vampi` | `vampi` | 5000 | `apps/vampi/chart` |

Descriptive metadata (display name, ready timeout, extra test paths) is in the
`APP_META` table in `scripts/lib.sh`. Ports and Service types are **not** there —
they're read live from the cluster by `health`/`test`.

---

## Pinned versions

The lab pins these so runs are reproducible. To bump one, edit the value in the
noted script and `task reset` (or re-run the relevant step).

| Component | Version | Pinned in |
|---|---|---|
| k3d | `v5.7.4` | `scripts/install-prereqs.sh` |
| k3s (node image) | `v1.30.4-k3s1` | k3d 5.7.4 default |
| Cilium | `1.15.4` | `scripts/install-cilium.sh` |
| Calico | `v3.27.3` | `scripts/install-calico.sh` |
| cert-manager | `v1.14.7` | `scripts/pre-deploy.sh` |
| Argo CD (argo-helm chart) | `7.7.5` (Argo CD v2.13.x) | `scripts/install-argocd.sh` (`ARGOCD_CHART_VERSION`) |
| Helmfile | `0.162.0` | `scripts/install-prereqs.sh` |
| Gitea | `gitea/gitea:1.22` | `GITEA_IMAGE` in `lab.env` |
| lldap | `lldap/lldap:stable` | `LDAP_IMAGE` in `lab.env` |
| Registry | `registry:2` | `scripts/registry-setup.sh` |

Docker, kubectl, and Helm are installed at their **latest** by
`scripts/install-prereqs.sh` (not pinned).

---

## Repository layout

```
k3d-app-delivery-fabric/
├── README.md                 entry point
├── docs/                     this documentation
├── Taskfile.yaml             task automation
├── lab.env.example           host/infra config template
├── lab.secrets.example       credentials template (gitignored when copied)
├── scripts/                  bootstrap + lifecycle + helpers
│   ├── lib.sh                shared helpers + APP_META + GitOps-source resolver
│   ├── create-cluster.sh     k3d cluster (macvlan/bridge, NodePort ranges, shim)
│   ├── l2-preflight.py       validates LAB_NET_* + derives the Docker IP-range
│   ├── config-show.sh        `task config` — lab config + GitOps source view
│   ├── check-prereqs.sh / install-prereqs.sh   (verify / install tooling)
│   ├── install-cni.sh        Cilium/Calico install
│   ├── pre-deploy.sh         cert-manager + CA + ClusterIssuer
│   ├── install-argocd.sh / argocd-bootstrap.sh / argocd-wait.sh / argocd-url.sh
│   ├── health-check.sh / test-endpoints.sh   (read the live cluster)
│   ├── registry-*.sh / gitea-*.sh / ldap-*.sh   (host-side services)
│   └── crapi-chart-update.sh
├── apps/
│   ├── crapi/                vendored chart + values.yaml + lab-chart.patch
│   ├── juiceshop/chart/      per-app Helm chart
│   ├── dvga/chart/
│   └── vampi/chart/
├── ldap/                     lldap host-service assets
│   ├── bootstrap/            seed data: group-configs/ + user-configs/ (JSON)
│   └── certs/                issued LDAPS cert (gitignored)
└── argocd/
    ├── root-app.yaml         the app-of-apps entrypoint
    ├── lab-apps/             renders the AppProject + one Application per app
    │   ├── values.yaml       app set + per-app defaults (ports, namespaces)
    │   └── profiles/         LAB_PROFILE scenario files
    └── exposure/             routing manifests (INGRESS_KIND)
```
