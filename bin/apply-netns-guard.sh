#!/usr/bin/env bash
# ==============================================================================
# Load apps/netns-guard/guard.nft into podman's rootless network namespace
# ------------------------------------------------------------------------------
# RUNS ON THE SERVER, as `core`, from home-server-netns-guard.timer. Repeated
# because the namespace, and every table in it, is rebuilt at boot and whenever
# the last bridged container stops.
#
# See: docs/networking.md
# ==============================================================================

set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

podman unshare --rootless-netns nft -f - < "$repo/apps/netns-guard/guard.nft"
podman unshare --rootless-netns nft list table inet home_server_guard >/dev/null
