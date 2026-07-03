# Operations

Day-2 runbook. For the design behind these commands see
[architecture.md](architecture.md); for full lookup tables see
[reference.md](reference.md); for fixes see
[troubleshooting.md](troubleshooting.md).

---

## First-time setup

```bash
# 1. Install prerequisites (once, needs sudo). Log out/in afterwards for the docker group.
#    Run the script directly the FIRST time — Task itself is installed by it, so
#    `task install` only works on later runs. Debian/Ubuntu or RHEL family.
sudo bash scripts/install-prereqs.sh

# 2. Configure
cp lab.env.example lab.env          # set LAB_HOST_IP; the default macvlan mode also
                                    # needs the LAB_NET_* LAN details (or LAB_NET_MODE=bridge)
cp lab.secrets.example lab.secrets  # optional credentials

# 3. Verify tooling + see the resolved config
task check
task config             # lab config + where Argo will pull GitOps from

# 4. Start the host-side registry (once — it survives cluster rebuilds)
task registry:setup
task registry:cache     # optional: pre-pull all images while you have internet

# 5. (Recommended) self-hosted Git as Argo's source
task gitea:setup        # starts Gitea, creates the repo, writes ARGOCD_REPO_URL into lab.env

# 6. Bring the lab up
task up

# 7. Verify
task health
task test
```

`LAB_HOST_IP` (your VM's primary IP,
`ip route get 1.1.1.1 | grep -oP 'src \K[\d.]+'`) is always required. In the
default `macvlan` mode you also set the `LAB_NET_*` LAN details; `LAB_NET_MODE=bridge`
needs nothing else. `task config` echoes the resolved config.

### What to expect on the first run

The first `task up` **pulls ~1–2 GB** of images (Cilium, cert-manager, Argo CD,
and the apps) — budget several minutes on a fresh host. **crAPI is the slow one**:
7 containers with init-container ordering (DB → identity → the rest), so it's
`Progressing` for 2–4 minutes after the others are `Healthy`. Watch it:

```bash
kubectl -n crapi get pods -w        # containers go 1/1 in a staggered wave
```

To make first runs fast/offline, run `task registry:cache` beforehand and/or set
`DOCKERHUB_*` in `lab.secrets`. If a pod is stuck with **no progress for minutes**,
see [wedged image pull](troubleshooting.md#an-app-is-stuck-init--podinitializing-for-many-minutes-wedged-image-pull).

### What success looks like

`task health` ends with every check green, e.g.:

```
── Apps ─────────────────────────────────────────
  ✓ crapi: NodePort reachable (http://172.16.20.193:30080)
  ✓ juiceshop: deployment rollout complete
  → dvga: ClusterIP — host reachability check skipped
  ...
  ✓ All 15 checks passed
```

and `kubectl -n argocd get applications` shows every app `Synced / Healthy`.

---

## Lifecycle

```bash
task up             # full bring-up (idempotent — safe to re-run; it converges)
task down           # delete the cluster (registry, CA, and Gitea are preserved)
task reset          # down + up (rebuild the cluster from scratch)
task cluster:only   # cluster + CNI only, no apps (pure network testing)
task cluster:reset  # rebuild cluster + CNI only
```

Because `task up` is idempotent, you can re-run it to reconcile after changing
infra settings; it skips cluster creation if the cluster already exists. To
actually rebuild the cluster (e.g. after changing `CNI`, `LAB_AGENTS`, or
`NODEPORT_RANGES`), use `task reset`.

What survives a `down`/`reset`: the **registry**, the **local CA**, and the
**Gitea** container — all host-side and independent of the cluster. The apps
themselves come back automatically because Argo re-syncs them from Git.

---

## The GitOps loop (the core day-2 workflow)

You never `kubectl apply` or `helm install` apps directly. You edit YAML, push to
Argo's source repo, and let Argo reconcile:

```bash
# 1. edit manifests/values (e.g. an app chart, lab-apps values, or a profile)
vim argocd/lab-apps/profiles/mixed.yaml

# 2. commit
git commit -am "tweak exposure"

# 3. publish to Argo's source of truth
task gitea:push          # push the current branch to Gitea
#   (if you also use GitHub: git push  — keeps the remotes in sync)

# 4. let Argo reconcile (it auto-refreshes; this forces it now)
task argocd:sync

# 5. watch
task argocd:apps         # SYNC STATUS / HEALTH STATUS per Application
```

`task argocd:wait` blocks until everything is `Synced`/`Healthy` if you want a
gate (it's part of `task up`).

---

## Switching the exposure profile (all apps at once)

Pick a scenario with one switch, then re-point Argo:

```bash
# lab.env
LAB_PROFILE=clusterip-http      # mixed | nodeport-http | nodeport-https | clusterip-http | clusterip-https
```
```bash
task argocd:bootstrap && task argocd:wait
```

The profile is a committed file (`argocd/lab-apps/profiles/<name>.yaml`) that
Argo layers over the base values. See the
[profile matrix](reference.md#exposure-profiles).

---

## Changing one app's exposure

Profiles set every app at once; to change a single app, edit its entry in the
**active profile** (the one `LAB_PROFILE` selects — its values win over the
base). Example: put Juice Shop on ClusterIP while leaving the rest alone:

```bash
# argocd/lab-apps/profiles/mixed.yaml
apps:
  juiceshop:
    serviceType: ClusterIP     # was NodePort
    tls: true
```
```bash
git commit -am "juiceshop: ClusterIP"
task gitea:push
task argocd:sync
```

Argo updates the Service in place (dropping the NodePort) and frees those ports.
`task health`/`test` read the live cluster, so they'll correctly start skipping
the host probe for Juice Shop with no other edits.

A ClusterIP app isn't reachable on `LAB_HOST_IP`; reach it with a port-forward:

```bash
kubectl -n juice-shop port-forward svc/juice-shop 8081:3000   # http://localhost:8081
```

---

## Changing an app's port

Per-app NodePorts live in `argocd/lab-apps/values.yaml`
(`httpNodePort` / `httpsNodePort`). Edit, push, sync — **no cluster rebuild**, as
long as the new port stays inside `NODEPORT_RANGES`:

```yaml
# argocd/lab-apps/values.yaml
apps:
  dvga:
    httpNodePort: 30085      # must be within NODEPORT_RANGES
```

---

## Adding or removing an app

- **Disable an app:** set `enabled: false` for it in
  `argocd/lab-apps/values.yaml`, push, sync. Argo prunes it (namespace and all).
- **Re-enable:** set `enabled: true`, push, sync.
- **Add a brand-new app:** create `apps/<name>/chart` (copy one of the existing
  per-app charts), add an `apps.<name>` entry to `argocd/lab-apps/values.yaml`
  and the profile files, and add a row to the `APP_META` table in
  `scripts/lib.sh` (namespace, service name, display name, ready timeout, extra
  test paths) so `health`/`test` recognise it.

---

## North-south routing (`INGRESS_KIND`)

The lab can **emit** routing manifests for an ingress/LB controller, but it does
**not** install the controller — that's a separate project (see
[architecture.md](architecture.md#the-exposure-layer-ingress_kind)).

```bash
# lab.env
INGRESS_KIND=nginx       # none | nginx | cis | gateway
```
```bash
task argocd:bootstrap && task argocd:wait
```

An `exposure` Application appears and renders one routing object per app
(`Ingress` / `VirtualServer` / `HTTPRoute`) pointing at each app's Service.
Per-controller settings are in `argocd/exposure/values.yaml`. Set
`INGRESS_KIND=none` and re-bootstrap to prune the whole layer.

> Expect the `exposure` Application to sit at `Synced / Progressing` until a
> matching controller (run elsewhere) programs the routing objects. That's
> normal, not a failure — see
> [troubleshooting.md](troubleshooting.md#exposure-app-stuck-progressing).

---

## Wiring an external BIG-IP (CIS)

The lab is a ready backend for an external **F5 BIG-IP** — the default `macvlan`
mode puts the nodes on your LAN so BIG-IP reaches their NodePorts at L2. Operating
CIS/BIG-IP is a **separate project**; this is the last-mile checklist to point it
at the lab.

1. **Confirm the node IPs** (these are your pool members):
   ```bash
   kubectl get nodes -o wide            # INTERNAL-IP == your LAB_NET_NODE_IPS
   kubectl get svc -A | awk 'NR==1 || $3=="NodePort"'   # the NodePorts to target
   ```
2. **Make the apps you want to front NodePort** so they have a NodePort to target
   (e.g. `LAB_PROFILE=nodeport-http`, then `task argocd:bootstrap && task argocd:wait`).
   A ClusterIP app has no NodePort.
3. **Optionally emit CIS `VirtualServer` manifests** from the lab so CIS has the
   config CRDs to reconcile:
   ```bash
   # lab.env
   INGRESS_KIND=cis
   # then: task argocd:bootstrap && task argocd:wait
   # per-app VS address / IPAM label live in argocd/exposure/values.yaml
   ```
4. **On the BIG-IP:** its self-IP is on the same LAN (`LAB_NET_SUBNET`), so pool
   members `<node-IP>:<NodePort>` are reachable **with no static route** — the
   whole point of macvlan. If members show down, verify from BIG-IP:
   ```
   ping <node-IP>
   curl http://<node-IP>:<NodePort>/
   ```
   A plain TCP monitor passes once the port is open; an HTTP monitor needs the app
   to answer on the monitored path.

> Using `bridge` mode instead? Then BIG-IP needs a **static route** to the Docker
> node subnet via `LAB_HOST_IP`, since the nodes aren't on the LAN. macvlan removes
> that step.

The steps above use **nodeport** pool members (`<node-IP>:<NodePort>`), which the
`macvlan` LAN placement makes reachable at L2. If instead you run CIS in
**cluster / static-routing mode** (BIG-IP → pod IPs) and see
`Cilium node podCIDR annotation not found`, see
[F5 CIS logs "Cilium node podCIDR annotation not found"](troubleshooting.md#f5-cis-logs-cilium-node-podcidr-annotation-not-found).

---

## Argo CD access

```bash
task argocd:ui          # print the UI URL (node LAN IP in macvlan mode; LAB_HOST_IP in bridge)
task argocd:password    # print the initial admin password
task argocd:apps        # list Applications + sync/health
task argocd:sync        # force a hard refresh/sync of all Applications
task config             # lab config + resolved vs live GitOps source (flags drift)
```

Set a fixed admin password by putting `ARGOCD_ADMIN_PASSWORD` in `lab.secrets`
(it's bcrypt-hashed at install time and re-applied on every `task argocd:install`).

---

## Switching CNI

```bash
# lab.env
CNI=calico       # or cilium
```
```bash
task reset       # CNI is installed at cluster-create time, so this needs a rebuild
```

---

## Switching network mode (macvlan ⇄ bridge)

Where the nodes live is a cluster-create-time choice, so it's a `task reset`-class
change (like CNI). See
[architecture.md](architecture.md#network-modes-macvlan-default-vs-bridge) for the
full picture.

```bash
# lab.env — default: nodes on your LAN for an external LB (e.g. F5 BIG-IP)
LAB_NET_MODE=macvlan
LAB_NET_SUBNET=172.16.20.0/24
LAB_NET_GATEWAY=172.16.20.1                                  # your real router
LAB_NET_NODE_IPS="172.16.20.192 172.16.20.193 172.16.20.194" # 1 server + LAB_AGENTS, contiguous, aligned
LAB_NET_SHIM_IP=172.16.20.250

# …or the zero-config path (no LAN details needed):
# LAB_NET_MODE=bridge
```
```bash
task reset
kubectl get nodes -o wide     # macvlan: INTERNAL-IP == your LAB_NET_NODE_IPS
```

A preflight validates the `LAB_NET_*` values and refuses to build on bad input
(wrong count, out-of-subnet, non-contiguous, unaligned start, collisions). To
revert, set `LAB_NET_MODE=bridge` and `task reset`; the leftover macvlan network
and `k3dshim0` shim are harmless (removable per
[troubleshooting.md](troubleshooting.md#macvlan-mode--nodes-on-the-lan-for-an-external-load-balancer)).

**Hypervisor prerequisite.** In `macvlan` mode the parent NIC's vSwitch/portgroup
must allow **promiscuous mode + forged transmits** so the LAN sees each node's
distinct MAC. Without it the nodes come up but their NodePorts are unreachable —
see [macvlan vSwitch requirements](troubleshooting.md#macvlan-vswitch-requirements).

---

## Host services (independent of the cluster)

### Registry

```bash
task registry:setup     # start (idempotent)
task registry:status    # state + image/tag count
task registry:cache     # pull all lab images and push to the local registry
task registry:ls        # list images/tags
task registry:flush     # delete all images (prompts)
task registry:stop      # stop (keeps data volume)
task registry:rm        # remove container + volume (irreversible)
```

k3d nodes are pre-configured to mirror `host.k3d.internal:5000`, so pulls resolve
to the local registry when an image is cached there.

### Gitea

```bash
task gitea:setup        # start + create repo + push current branch + wire lab.env
task gitea:status       # container state, API, repo URL
task gitea:push         # push the current branch after committing
task gitea:stop         # stop (keeps data volume)
task gitea:rm           # remove container + volume (irreversible)
```

The Gitea repo is created **public**, so Argo needs no credential to read it.
Admin user is `GITEA_ADMIN_USER` (default `giteaadmin`); set
`GITEA_ADMIN_PASSWORD` in `lab.secrets`. Web UI: `http://LAB_HOST_IP:3000`.

### LDAP (lldap)

An optional [lldap](https://github.com/lldap/lldap) directory server, pre-seeded
with users and groups for authentication testing (bind against the apps, wire up
Argo CD/Dex, exercise LDAP tooling). Runs as a host container like the registry
and Gitea, and serves **LDAPS** with a cert issued from the lab root CA.

```bash
task ldap:setup         # start + issue LDAPS cert + seed users/groups (idempotent)
task ldap:seed          # re-seed users/groups after editing ldap/bootstrap/*
task ldap:status        # container state + endpoints
task ldap:stop          # stop (keeps data volume)
task ldap:rm            # remove container + volume (irreversible)
```

Host ports (see the `LDAP_*` block in `lab.env`): **389** LDAP, **636** LDAPS,
**17170** web UI. The base DN defaults to `LAB_DOMAIN` as dc components
(`lab.local` → `dc=lab,dc=local`); the admin bind is
`uid=admin,ou=people,<base-dn>`. Set `LDAP_ADMIN_PASSWORD` / `LDAP_JWT_SECRET` /
`LDAP_KEY_SEED` in `lab.secrets`.

Seed data lives in `ldap/bootstrap/` — one JSON file per group
(`group-configs/`) and per user (`user-configs/`). Defaults: groups `sysadmins`,
`developers`, `auditors`, `users` (plus lldap's built-in `lldap_admin`) and users
`alice` (admin), `bob`, `carol`, `dave`, `eve`, all with password `LabPassw0rd!`.
Edit those files and run `task ldap:seed` to converge (seeding is idempotent and
never deletes anything). Clients validating LDAPS should trust `root_ca.crt`
(e.g. `LDAPTLS_CACERT=root_ca.crt ldapsearch -H ldaps://LAB_HOST_IP:636 ...`).

> First seed needs internet: lldap's bundled `bootstrap.sh` installs `curl`/`jq`/
> `jo` on first use. For a fully air-gapped seed, pre-bake those into a custom
> `LDAP_IMAGE`.

---

## After a host reboot

The Docker containers (cluster nodes, registry, Gitea) have `--restart always`,
so they come back on their own. The one thing that does **not** survive a reboot
in `macvlan` mode is the **`k3dshim0` host shim** — without it, `kubectl`, the
registry mirror, and Gitea are unreachable from the host/nodes even though the
cluster is running.

Simplest recovery (idempotent — recreates the shim, skips the existing cluster):

```bash
task up
```

To make the shim **persistent** across reboots instead, install the
`k3dshim0.service` systemd unit from
[troubleshooting.md](troubleshooting.md#macvlan-mode--nodes-on-the-lan-for-an-external-load-balancer).
`bridge` mode has no shim, so nothing extra is needed there.

---

## crAPI maintenance

```bash
task crapi:mail              # port-forward MailHog UI to localhost:8025
task crapi:logs              # tail the identity service logs
task crapi:chart:update      # re-vendor the upstream chart (re-applies lab patch)
```

After `crapi:chart:update`, review the diff, then commit + `task gitea:push`.
If upstream changed the two Service templates the lab patches, the script warns
that `lab-chart.patch` didn't apply — re-add the `type` overrides by hand and
regenerate the patch (the script prints the one-liner).

---

## TLS trust

When an app has TLS enabled, cert-manager issues its certificate from the local
CA. Install `root_ca.crt` in your OS/browser to avoid warnings:

```bash
# Ubuntu / Debian
sudo cp root_ca.crt /usr/local/share/ca-certificates/k3d-app-delivery-fabric.crt
sudo update-ca-certificates

# RHEL family (Rocky / AlmaLinux / RHEL / Fedora)
sudo cp root_ca.crt /etc/pki/ca-trust/source/anchors/k3d-app-delivery-fabric.crt
sudo update-ca-trust

# macOS
sudo security add-trusted-cert -d -r trustRoot \
  -k /Library/Keychains/System.keychain root_ca.crt
```
