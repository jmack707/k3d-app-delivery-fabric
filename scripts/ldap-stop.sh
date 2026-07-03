#!/usr/bin/env bash
# scripts/ldap-stop.sh
# Stop the lldap container without removing it or its data volume.
# Restart later with: task ldap:setup
set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"; lab_bootstrap

NAME="${LDAP_NAME:-k3d-app-delivery-fabric-ldap}"

if docker ps --format '{{.Names}}' | grep -q "^${NAME}$"; then
  docker stop "${NAME}"
  ok "LDAP '${NAME}' stopped (data preserved)"
  echo "  Restart with: task ldap:setup"
else
  warn "LDAP '${NAME}' is not running"
fi
echo ""
