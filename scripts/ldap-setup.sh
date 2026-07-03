#!/usr/bin/env bash
# scripts/ldap-setup.sh
# Run lldap (a lightweight LDAP server) as a host container (independent of the
# cluster, like the registry and Gitea), issue an LDAPS server cert from the lab
# root CA, and seed a set of pre-built users and groups.
#
# Reachability mirrors the registry/Gitea: published on the host so tools on your
# LAN can bind to it. lldap listens internally on 3890 (LDAP), 6360 (LDAPS) and
# 17170 (web UI); those are published to the host ports below.
set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"; lab_bootstrap

# ── Config (overridable via lab.env / lab.secrets) ────────────────────────────
LDAP_NAME="${LDAP_NAME:-k3d-app-delivery-fabric-ldap}"
LDAP_IMAGE="${LDAP_IMAGE:-lldap/lldap:stable}"
LDAP_LDAP_PORT="${LDAP_LDAP_PORT:-389}"      # host port → container 3890 (plaintext LDAP)
LDAP_LDAPS_PORT="${LDAP_LDAPS_PORT:-636}"    # host port → container 6360 (LDAPS/TLS)
LDAP_WEB_PORT="${LDAP_WEB_PORT:-17170}"      # host port → container 17170 (web UI)
LDAP_ADMIN_USER="${LDAP_ADMIN_USER:-admin}"
LDAP_ADMIN_PASSWORD="${LDAP_ADMIN_PASSWORD:-ldap-admin-lab}"
LDAP_ADMIN_EMAIL="${LDAP_ADMIN_EMAIL:-admin@${LAB_DOMAIN:-lab.local}}"
LDAP_JWT_SECRET="${LDAP_JWT_SECRET:-lab-lldap-jwt-secret-change-me}"
LDAP_KEY_SEED="${LDAP_KEY_SEED:-lab-lldap-key-seed-change-me}"

# Base DN derived from LAB_DOMAIN (lab.local → dc=lab,dc=local) unless overridden.
LDAP_BASE_DN="${LDAP_BASE_DN:-dc=$(echo "${LAB_DOMAIN:-lab.local}" | sed 's/\./,dc=/g')}"

CERT_DIR="${REPO_DIR}/ldap/certs"
BOOTSTRAP_DIR="${REPO_DIR}/ldap/bootstrap"
CA_CERT="${REPO_DIR}/root_ca.crt"
CA_KEY="${REPO_DIR}/root_ca.key"

banner "LDAP (lldap) Setup"

if [ "${LDAP_ADMIN_PASSWORD}" = "ldap-admin-lab" ]; then
  warn "Using the default LDAP_ADMIN_PASSWORD — set one in lab.secrets to override"
fi
if [ "${LDAP_JWT_SECRET}" = "lab-lldap-jwt-secret-change-me" ] \
   || [ "${LDAP_KEY_SEED}" = "lab-lldap-key-seed-change-me" ]; then
  warn "Using default LDAP_JWT_SECRET / LDAP_KEY_SEED — set them in lab.secrets to override"
fi

# ── Local CA (needed to sign the LDAPS cert) ──────────────────────────────────
if [ ! -f "${CA_CERT}" ] || [ ! -f "${CA_KEY}" ]; then
  info "Local CA not found — creating it (scripts/ca-init.sh)..."
  bash "${SCRIPT_DIR}/ca-init.sh"
fi

# ── LDAPS server cert (issued from the lab root CA, idempotent) ────────────────
mkdir -p "${CERT_DIR}"
LDAP_CRT="${CERT_DIR}/ldap.crt"
LDAP_KEY="${CERT_DIR}/ldap.key"
if [ -f "${LDAP_CRT}" ] && [ -f "${LDAP_KEY}" ]; then
  ok "LDAPS server cert already exists — skipping"
else
  info "Issuing LDAPS server cert from the lab root CA..."
  # Build the SAN list: the LDAP hostname, localhost, the host IP, the macvlan
  # shim + node IPs (so LAN clients validating by IP succeed).
  san="DNS:ldap.${LAB_DOMAIN:-lab.local},DNS:ldap,DNS:localhost,IP:127.0.0.1"
  [ -n "${LAB_HOST_IP:-}" ] && san="${san},IP:${LAB_HOST_IP}"
  if lab_net_is_l2; then
    [ -n "${LAB_NET_SHIM_IP:-}" ] && san="${san},IP:${LAB_NET_SHIM_IP}"
    for nip in ${LAB_NET_NODE_IPS:-}; do san="${san},IP:${nip}"; done
  fi

  openssl genrsa -out "${LDAP_KEY}" 2048 2>/dev/null
  openssl req -new -key "${LDAP_KEY}" \
    -subj "/CN=ldap.${LAB_DOMAIN:-lab.local}/O=k3d-app-delivery-fabric" \
    -out "${CERT_DIR}/ldap.csr" 2>/dev/null
  openssl x509 -req -in "${CERT_DIR}/ldap.csr" \
    -CA "${CA_CERT}" -CAkey "${CA_KEY}" -CAcreateserial \
    -out "${LDAP_CRT}" -days 825 \
    -extfile <(printf 'subjectAltName=%s\nextendedKeyUsage=serverAuth\n' "${san}") \
    2>/dev/null
  rm -f "${CERT_DIR}/ldap.csr"
  ok "LDAPS cert issued (SANs: ${san})"
fi

# ── Start container (idempotent) ──────────────────────────────────────────────
if docker ps --format '{{.Names}}' | grep -q "^${LDAP_NAME}$"; then
  ok "LDAP '${LDAP_NAME}' already running"
else
  if docker ps -a --format '{{.Names}}' | grep -q "^${LDAP_NAME}$"; then
    info "Removing stopped LDAP container..."
    docker rm "${LDAP_NAME}"
  fi
  info "Starting lldap container (${LDAP_IMAGE})..."
  # Port bindings follow the registry's model. Under macvlan the shim IP the nodes
  # use to reach the host may not exist yet, so publish on all interfaces; under
  # bridge, bind loopback + the host IP explicitly.
  if lab_net_is_l2; then
    LDAP_PORTS=(
      -p "${LDAP_LDAP_PORT}:3890"
      -p "${LDAP_LDAPS_PORT}:6360"
      -p "${LDAP_WEB_PORT}:17170"
    )
  else
    LDAP_PORTS=(
      -p "127.0.0.1:${LDAP_LDAP_PORT}:3890"  -p "${LAB_HOST_IP}:${LDAP_LDAP_PORT}:3890"
      -p "127.0.0.1:${LDAP_LDAPS_PORT}:6360" -p "${LAB_HOST_IP}:${LDAP_LDAPS_PORT}:6360"
      -p "127.0.0.1:${LDAP_WEB_PORT}:17170"  -p "${LAB_HOST_IP}:${LDAP_WEB_PORT}:17170"
    )
  fi
  docker run -d \
    --name "${LDAP_NAME}" \
    --restart always \
    "${LDAP_PORTS[@]}" \
    -v "${LDAP_NAME}-data:/data" \
    -v "${CERT_DIR}:/certs:ro" \
    -v "${BOOTSTRAP_DIR}:/bootstrap:ro" \
    -e LLDAP_LDAP_BASE_DN="${LDAP_BASE_DN}" \
    -e LLDAP_LDAP_USER_DN="${LDAP_ADMIN_USER}" \
    -e LLDAP_LDAP_USER_PASS="${LDAP_ADMIN_PASSWORD}" \
    -e LLDAP_LDAP_USER_EMAIL="${LDAP_ADMIN_EMAIL}" \
    -e LLDAP_JWT_SECRET="${LDAP_JWT_SECRET}" \
    -e LLDAP_KEY_SEED="${LDAP_KEY_SEED}" \
    -e LLDAP_LDAPS_OPTIONS__ENABLED=true \
    -e LLDAP_LDAPS_OPTIONS__PORT=6360 \
    -e LLDAP_LDAPS_OPTIONS__CERT_FILE=/certs/ldap.crt \
    -e LLDAP_LDAPS_OPTIONS__KEY_FILE=/certs/ldap.key \
    "${LDAP_IMAGE}"
fi

# ── Wait for the web UI / API ─────────────────────────────────────────────────
info "Waiting for lldap to be ready..."
if ! wait_for_url "http://127.0.0.1:${LDAP_WEB_PORT}/" 90 "lldap"; then
  err "lldap did not become ready"
  docker logs "${LDAP_NAME}" 2>&1 | tail -20
  exit 1
fi
ok "lldap is up"

# ── Seed users and groups (idempotent) ────────────────────────────────────────
LDAP_ADMIN_USER="${LDAP_ADMIN_USER}" LDAP_ADMIN_PASSWORD="${LDAP_ADMIN_PASSWORD}" \
LDAP_NAME="${LDAP_NAME}" bash "${SCRIPT_DIR}/ldap-seed.sh"

# ── Summary ───────────────────────────────────────────────────────────────────
HOST_ADDR="$(app_access_host)"
banner "LDAP ready"
echo "  Web UI:      http://${HOST_ADDR}:${LDAP_WEB_PORT}/   (login: ${LDAP_ADMIN_USER})"
echo "  LDAP:        ldap://${HOST_ADDR}:${LDAP_LDAP_PORT}"
echo "  LDAPS:       ldaps://${HOST_ADDR}:${LDAP_LDAPS_PORT}   (cert signed by the lab root CA)"
echo ""
echo "  Base DN:     ${LDAP_BASE_DN}"
echo "  Bind DN:     uid=${LDAP_ADMIN_USER},ou=people,${LDAP_BASE_DN}"
echo "  Users DN:    ou=people,${LDAP_BASE_DN}"
echo "  Groups DN:   ou=groups,${LDAP_BASE_DN}"
echo ""
echo "  Seeded users (default password 'LabPassw0rd!'): alice bob carol dave eve"
echo "  Seeded groups: sysadmins developers auditors users  (+ built-in lldap_admin)"
echo ""
echo "  Test a bind (needs ldap-utils / openldap-clients on the host):"
echo "    ldapsearch -x -H ldaps://${HOST_ADDR}:${LDAP_LDAPS_PORT} \\"
echo "      -D uid=${LDAP_ADMIN_USER},ou=people,${LDAP_BASE_DN} -w '<password>' \\"
echo "      -b ${LDAP_BASE_DN} '(objectClass=person)'"
echo "    (add: LDAPTLS_CACERT=${CA_CERT}  to trust the LDAPS cert)"
echo ""
echo "  Re-seed after editing ldap/bootstrap/*: task ldap:seed"
echo ""
