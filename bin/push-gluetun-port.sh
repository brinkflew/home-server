#!/usr/bin/env bash
# ==============================================================================
# Give qBittorrent the port gluetun was forwarded, and bind it to the tunnel
# ------------------------------------------------------------------------------
# RUNS ON THE SERVER, by hand or from bin/remediate-findings.sh when
# torrent.port_forward warns. gluetun's own VPN_PORT_FORWARDING_UP_COMMAND does
# the same on every reconnect; this repairs a push that was lost.
#
# No credential: the pod shares one namespace and LocalHostAuth is false in it.
# See docs/known-state.md.
# ==============================================================================

set -euo pipefail

port=$(timeout 15 podman exec gluetun cat /tmp/gluetun/forwarded_port 2>/dev/null || true)
case "$port" in
	''|*[!0-9]*) echo "push-gluetun-port: gluetun has no forwarded port right now" >&2; exit 1 ;;
esac

timeout 30 podman exec qbittorrent curl -fsS -m 20 \
	--data-urlencode "json={\"listen_port\":$port,\"current_network_interface\":\"tun0\"}" \
	"http://127.0.0.1:${PORT_QBITTORRENT_WEB:-8200}/api/v2/app/setPreferences"

echo "push-gluetun-port: qBittorrent listens on tun0:$port"
