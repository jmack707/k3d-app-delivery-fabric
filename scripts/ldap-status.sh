#!/usr/bin/env bash
# scripts/ldap-status.sh
# Show the lldap container state, web-UI reachability, and endpoints.
set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"; lab_bootstrap

LDAP_NAME="${LDAP_NAME:-k3d-app-delivery-fabric-ldap}"
LDAP_LDAP_PORT="${LDAP_LDAP_PORT:-389}"
LDAP_LDAPS_PORT="${LDAP_LDAPS_PORT:-636}"
LDAP_WEB_PORT="${LDAP_WEB_PORT:-17170}"
LDAP_ADMIN_USER="${LDAP_ADMIN_USER:-admin}"
LDAP_BASE_DN="${LDAP_BASE_DN:-dc=$(echo "${LAB_DOMAIN:-lab.local}" | sed 's/\./,dc=/g')}"
HOST_ADDR="$(app_access_host)"

banner "LDAP Status"
echo ""

if docker ps --format '{{.Names}}' | grep -q "^${LDAP_NAME}$"; then
  STATUS=$(docker inspect --format '{{.State.Status}}' "${LDAP_NAME}" 2>/dev/null || echo "unknown")
  STARTED=$(docker inspect --format '{{.State.StartedAt}}' "${LDAP_NAME}" 2>/dev/null || echo "unknown")
  ok "Container: ${LDAP_NAME}  [${STATUS}]"
  echo "  Started:   ${STARTED}"
elif docker ps -a --format '{{.Names}}' | grep -q "^${LDAP_NAME}$"; then
  warn "Container '${LDAP_NAME}' exists but is stopped"
  echo "  Start with: task ldap:setup"
  echo ""
  exit 0
else
  err "Container '${LDAP_NAME}' does not exist"
  echo "  Create with: task ldap:setup"
  echo ""
  exit 0
fi

echo ""
if curl -sf "http://127.0.0.1:${LDAP_WEB_PORT}/" &>/dev/null; then
  ok "Web UI reachable at http://127.0.0.1:${LDAP_WEB_PORT}"
  ok "Web UI reachable at http://${HOST_ADDR}:${LDAP_WEB_PORT}"
else
  err "Web UI not responding at http://127.0.0.1:${LDAP_WEB_PORT}"
  echo ""
  exit 1
fi

echo ""
echo "  Endpoints:"
echo "    Web UI:  http://${HOST_ADDR}:${LDAP_WEB_PORT}/   (login: ${LDAP_ADMIN_USER})"
echo "    LDAP:    ldap://${HOST_ADDR}:${LDAP_LDAP_PORT}"
echo "    LDAPS:   ldaps://${HOST_ADDR}:${LDAP_LDAPS_PORT}"
echo ""
echo "    Base DN: ${LDAP_BASE_DN}"
echo "    Bind DN: uid=${LDAP_ADMIN_USER},ou=people,${LDAP_BASE_DN}"
echo ""
echo "  Re-seed: task ldap:seed"
echo ""
