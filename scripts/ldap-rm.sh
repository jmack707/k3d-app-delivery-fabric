#!/usr/bin/env bash
# scripts/ldap-rm.sh
# Remove the lldap container AND its data volume.
# Irreversible — all directory data (users, groups, passwords) is lost.
# Use 'task ldap:stop' to just pause it. The issued LDAPS cert under ldap/certs/
# is left in place (regenerate by deleting it before the next 'task ldap:setup').
set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"; lab_bootstrap

NAME="${LDAP_NAME:-k3d-app-delivery-fabric-ldap}"

echo ""
warn "This will remove the LDAP container AND all directory data (users, groups)."
echo ""

if [ "${FORCE:-0}" != "1" ]; then
  read -rp "  Type 'yes' to confirm: " CONFIRM
  if [ "${CONFIRM}" != "yes" ]; then
    info "Aborted"
    exit 0
  fi
fi

docker rm -f "${NAME}" 2>/dev/null && ok "Container '${NAME}' removed" || true
docker volume rm "${NAME}-data" 2>/dev/null && ok "Volume '${NAME}-data' removed" || true
echo ""
echo "  Recreate with: task ldap:setup"
echo ""
