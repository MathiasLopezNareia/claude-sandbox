#!/bin/bash
# Entrypoint for the `firewall` sidecar service. Runs as root with NET_ADMIN.
#
# It applies the egress allowlist to its own network namespace, signals
# readiness (a marker file the compose healthcheck watches), then sleeps to keep
# the namespace alive. The `claude` service joins this namespace via
# network_mode: "service:firewall" and only starts once the healthcheck is green,
# so Claude never has an unfiltered network and — having no NET_ADMIN — cannot
# change the rules.
#
# FIREWALL_MODE controls behaviour when the firewall cannot be applied:
#   enforce (default) - exit non-zero; the sidecar never becomes healthy, so the
#                       `claude` service refuses to start (fail closed).
#   warn              - log loudly and continue WITHOUT a firewall (unsafe).
#   off               - skip the firewall entirely (unsafe).
set -euo pipefail

FIREWALL_MODE="${FIREWALL_MODE:-enforce}"
READY=/run/firewall-ready
rm -f "$READY"

case "$FIREWALL_MODE" in
    off)
        echo "FIREWALL_MODE=off — network is UNRESTRICTED (unsafe)." >&2
        ;;
    warn)
        if /usr/local/bin/init-firewall.sh; then
            echo "Firewall applied."
        else
            echo "WARNING: firewall failed to apply; network is UNPROTECTED (FIREWALL_MODE=warn)." >&2
        fi
        ;;
    enforce|*)
        if ! /usr/local/bin/init-firewall.sh; then
            echo "FATAL: firewall failed to apply and FIREWALL_MODE=enforce." >&2
            echo "       The sandbox will not come up. Check NET_ADMIN/NET_RAW caps" >&2
            echo "       and outbound DNS, or set FIREWALL_MODE=warn/off to override." >&2
            exit 1
        fi
        echo "Firewall applied."
        ;;
esac

# Signal readiness for the compose healthcheck, then hold the network namespace.
touch "$READY"
echo "Firewall sidecar ready — holding network namespace."
exec sleep infinity
