#!/usr/bin/env bash
# scripts/ldap-seed.sh
# Seed (or re-seed) the lldap container with the pre-built users and groups under
# ldap/bootstrap/. Idempotent: enforces the desired users/groups without deleting
# anything else (DO_CLEANUP=false).
#
# Uses lldap's bundled bootstrap.sh (/app/bootstrap.sh), which sets passwords via
# the bundled /app/lldap_set_password helper. bootstrap.sh needs curl/jq/jo; when
# run as root (the default lldap image) it apt/apk-installs them on first use, so
# the first seed needs internet unless those tools are already present.
set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"; lab_bootstrap

LDAP_NAME="${LDAP_NAME:-k3d-app-delivery-fabric-ldap}"
LDAP_ADMIN_USER="${LDAP_ADMIN_USER:-admin}"
LDAP_ADMIN_PASSWORD="${LDAP_ADMIN_PASSWORD:-ldap-admin-lab}"

if ! docker ps --format '{{.Names}}' | grep -q "^${LDAP_NAME}$"; then
  err "LDAP container '${LDAP_NAME}' is not running. Start it with: task ldap:setup"
  exit 1
fi

# Confirm the bundled bootstrap script is present in the image.
if ! docker exec "${LDAP_NAME}" test -f /app/bootstrap.sh; then
  err "/app/bootstrap.sh not found in ${LDAP_NAME} (image: unexpected lldap layout)."
  err "Cannot seed automatically — check the lldap image version."
  exit 1
fi

info "Seeding users and groups from ldap/bootstrap/ ..."
# Run inside the container: it reaches its own API on localhost:17170 and can use
# the bundled password helper. Configs are mounted read-only at /bootstrap.
if docker exec \
    -e LLDAP_URL="http://localhost:17170" \
    -e LLDAP_ADMIN_USERNAME="${LDAP_ADMIN_USER}" \
    -e LLDAP_ADMIN_PASSWORD="${LDAP_ADMIN_PASSWORD}" \
    -e USER_CONFIGS_DIR="/bootstrap/user-configs" \
    -e GROUP_CONFIGS_DIR="/bootstrap/group-configs" \
    -e DO_CLEANUP="false" \
    "${LDAP_NAME}" /app/bootstrap.sh; then
  ok "Seed complete"
else
  err "Seeding failed. Common cause: bootstrap.sh could not install curl/jq/jo"
  err "(no internet on first seed). Check: docker logs ${LDAP_NAME}"
  exit 1
fi
echo ""
