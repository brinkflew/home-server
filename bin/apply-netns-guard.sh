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

# THROUGH A PIPE, NEVER `< file`. Redirected from this checkout, nft reads
# nothing, loads nothing and exits 0 with no AVC logged; measured 2026-12-19.
# shellcheck disable=SC2002
cat "$repo/apps/netns-guard/guard.nft" | podman unshare --rootless-netns nft -f -

# EVERY DROP RULE, not the table's existence: an earlier load satisfies that.
want=$(grep -c '^[[:space:]]*iifname.*drop$' "$repo/apps/netns-guard/guard.nft")
live=$(podman unshare --rootless-netns nft list table inet home_server_guard | grep -c 'drop$' || true)
if [ "$live" -ne "$want" ]; then
	echo "apply-netns-guard: $live of $want drop rule(s) are live after loading" >&2
	exit 1
fi
