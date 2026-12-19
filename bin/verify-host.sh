#!/usr/bin/env bash
# ==============================================================================
# Is this host actually healthy, or only reachable?
# ------------------------------------------------------------------------------
# RUNS ON THE SERVER, as `core`. This is the battery host/RUNBOOK.md signed the
# migration off with, made runnable, plus the checks that only matter once the
# host updates itself.
#
# An OS update changes the NVIDIA driver - it ships INSIDE the uCore image, and
# the move to stable-nvidia-lts took it 610.57.04 -> 580.173.02. A CDI spec
# names that version in dozens of paths, so "the GPUs work" is not something to
# infer from a container being Up. Both Jellyfin and tdarr-node-01 consume
# nvidia.com/gpu=1, and a stale spec surfaces as a failed transcode hours later.
#
# It writes /run/motd.d/40-home-server.motd, so the result is the first thing an
# ssh session shows. THE MOTD CARRIES ITS OWN TIMESTAMP: a quiet MOTD and a
# checker that stopped running are otherwise indistinguishable, and the second
# one is the failure that hides every other failure.
#
# It also writes /var/lib/home-server/status.json on every non-greenboot run -
# the same findings, keyed by a STABLE ID rather than by prose, for a dashboard
# to read. That file is additionally this script's own durable record: it was
# the only automated job here that wrote no marker of its last success, and a
# MOTD on tmpfs does not survive a reboot.
#
# Usage:
#   bin/verify-host.sh              check, print, write the MOTD; exit 1 on FAIL
#   bin/verify-host.sh --quiet      MOTD only, no stdout - what the timer runs
#   bin/verify-host.sh --json       the same findings as JSON on stdout
#   bin/verify-host.sh --routes     also walk the public route battery (slow)
#   bin/verify-host.sh --greenboot  host-level checks ONLY, for greenboot
#
# --greenboot deliberately drops every container and user-manager check. It runs
# as root before the user session exists, and more importantly a greenboot check
# that fails rolls the whole deployment back: a slow Tdarr start must never be
# able to do that. It answers "did the OS come up correctly", nothing more.
#
# It is silent on success and prints its FAILs to stderr, which is what puts the
# reason for a rollback in the journal rather than only in the MOTD. It writes no
# JSON at all, and --json --greenboot together is an error: that mode's stdout
# and exit code are load-bearing in the rollback decision.
#
# Overrides, for exercising branches without waiting for the real thing:
#   HOME_SERVER_STATUS_FILE   where status.json goes
#   HOME_SERVER_BOOT_STATE    greenboot's verdict file
#   HOME_SERVER_GREENBOOT_BIN / _ETC, HOME_SERVER_GRUB_CUSTOM
#   HOME_SERVER_GRUBENV       GRUB's environment block, which decides what boots
#   HOME_SERVER_POLICY_JSON / _POLICY_IMAGE   the container signature policy
#                             podman uses, and the one the OS image ships
# ==============================================================================

set -uo pipefail

# ${HOME:-/root} rather than $HOME, and that fallback is load-bearing rather than
# defensive. systemd gives a system service LANG and PATH and nothing else - HOME
# is NOT in the default environment - so under `set -u` a bare $HOME aborts bash
# on this line, before a single check runs. greenboot would then read exit 1 as a
# failed health check and roll back a perfectly good deployment, and because
# --greenboot implies --quiet it would do so with nothing in the journal saying
# why. It has never bitten because the only caller today is bin/reboot-host.sh,
# over ssh as `core`, where HOME is set.
export PATH="${HOME:-/root}/.local/bin:$PATH"

QUIET="" ROUTES="" GREENBOOT="" JSON=""
while [ $# -gt 0 ]; do
	if   [ "${1:-}" = "--quiet" ];     then QUIET=1
	elif [ "${1:-}" = "--routes" ];    then ROUTES=1
	elif [ "${1:-}" = "--json" ];      then JSON=1; QUIET=1
	elif [ "${1:-}" = "--greenboot" ]; then GREENBOOT=1; QUIET=1
	else echo "verify-host: unknown argument: $1" >&2; exit 2
	fi
	shift
done

# Refused rather than silently ignored. Under --greenboot this script's stdout
# is where the reason for an OS rollback is recorded, and its exit code is what
# decides on one - so a JSON document on that stream would displace the only
# legible account of why the machine reverted. See the emit block at the end.
if [ -n "$JSON" ] && [ -n "$GREENBOOT" ]; then
	echo "verify-host: --json and --greenboot are mutually exclusive" >&2
	exit 2
fi

# Root when greenboot calls us, `core` otherwise. Passwordless sudo is available
# but -n means we never hang waiting for a password prompt nobody can answer.
if [ "$(id -u)" = 0 ]; then priv() { "$@"; }; else priv() { sudo -n "$@"; }; fi

# DERIVED, NOT HARDCODED, and defined UP HERE rather than beside its first
# reader. From BASH_SOURCE, so it answers "the checkout I am part of" rather
# than "the checkout at /var/<name>" - the same sentence right up until the tree
# moves, which is exactly when the answer matters.
#
# It used to be assigned inside the Checkout section, several hundred lines
# below two other checks that now read it. Under `set -u` an unset $repo makes
# their command substitutions fail into an empty string, so update.policy_count
# silently reported "not measured" - a check reading green-ish from a variable
# that did not exist yet. Anything here that needs the tree needs it before the
# first section runs.
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# ------------------------------------------------------------------------------
# Findings, and their machine-readable shadow
# ------------------------------------------------------------------------------
# THE FIRST ARGUMENT IS A STABLE ID; THE PROSE IS NOT. A dashboard keys on
# `cdi.driver_match` and never on the sentence after it, so rewording a message
# whenever the message is wrong costs nothing. The id is a bare word rather than
# a quoted string so it reads as a key rather than as more prose, and so
# bin/lint-repo.sh can grep the whole set out and prove it is unique.
#
# PARALLEL ARRAYS rather than one array of delimited records. Not because a
# delimiter would be hard to pick, but because the encoding then lives in one
# place - the emit block - instead of at 95 call sites.
fails=() warns=() notes=()
sect_id=() sect_title=()
chk_sect=() chk_id=() chk_status=() chk_msg=()
fact_k=() fact_t=() fact_v=()
cur_sect=none

record() {  # <status> <id> <message>
	chk_sect+=("$cur_sect") chk_id+=("$2") chk_status+=("$1") chk_msg+=("$3")
}
say()  { cur_sect="$1"; sect_id+=("$1") sect_title+=("$2")
         [ -n "$QUIET" ] || printf '\n\033[1m==> %s\033[0m\n' "$2"; }
ok()   { record pass "$1" "$2"; [ -n "$QUIET" ] || printf '  \033[32mPASS\033[0m  %s\n' "$2"; }
bad()  { record fail "$1" "$2"; fails+=("$2"); [ -n "$QUIET" ] || printf '  \033[31mFAIL\033[0m  %s\n' "$2"; }
warn() {
	# A FLEET THAT IS DELIBERATELY OFF IS NOT DEGRADED. While fleet_off is set -
	# only inside the Agents section, see there - an agents.* warn is recorded as
	# a note, worded as itself, so it neither pages through AgentCheckWarning nor
	# disappears. The three containment ids are exempt: they grade what the
	# fleet would run inside, which is still true of a stopped one.
	if [ -n "${fleet_off:-}" ]; then
		case "$1" in
			agents.slice_limits|agents.runner_isolation|agents.fleet_root_label) ;;
			agents.*) note "$1" "fleet off: $2"; return 0 ;;
		esac
	fi
	record warn "$1" "$2"; warns+=("$2"); [ -n "$QUIET" ] || printf '  \033[33mWARN\033[0m  %s\n' "$2"
}
note() { record note "$1" "$2"; notes+=("$2"); }

# A number a dashboard would otherwise have to parse back out of prose. Type is
# str (default), num or bool; an EMPTY value becomes JSON null, which is how
# "not measured" stays distinct from zero.
#
# ALWAYS PASS ${var:-}. Under `set -u` a fact() naming a variable some branch
# did not set aborts the script - after every check has run and before the MOTD
# is written, with an exit code bin/reboot-host.sh reads as an unhealthy host.
# That is the sharpest edge in this file.
fact() { fact_k+=("$1") fact_t+=("${3:-str}") fact_v+=("$2"); }

uptime_s=$(cut -d. -f1 /proc/uptime)

# HOISTED, because two sections read it now. It used to be declared inside the
# greenboot section; the deploy section grades the reclaim out of the same file
# and runs first.
boot_state="${HOME_SERVER_BOOT_STATE:-/var/lib/home-server/boot-state}"

# Did a nightly oneshot run, and did it succeed?  Shared by the OS updater and
# the container one, because the failure mode is identical: a timer that stopped
# firing looks exactly like a quiet upstream, and the silence hides everything.
#
# ExecMainExitTimestamp is RUNTIME state and is wiped by a reboot, so "never
# run" and "not run since we booted twenty minutes ago" are indistinguishable
# from the unit alone. Warning on the second one means every reboot produces a
# false alarm for up to a day, which is exactly how a person learns to ignore
# this line. So it is only a finding once the machine has been up longer than
# ------------------------------------------------------------------------------
# The /var census, read once and shared
# ------------------------------------------------------------------------------
# bin/storage-census.sh walks /var hourly on its own timer and leaves this
# marker; two sections read it - containers.volume_orphans and the whole
# Capacity section - so the path is spelled here and nowhere else. The walk is
# 9.4 s and deliberately does NOT happen in this script: the battery is what
# --greenboot runs, and its exit code decides whether the OS rolls back.
CENSUS="${HOME_SERVER_STORAGE_STATE:-$HOME/.cache/home-server/storage-census}"
census_get() { sed -n "s/^$1=//p" "$CENSUS" 2>/dev/null | tail -1; }

# THE SAME SHAPE FOR bin/probe-credentials.sh, and it is read from TWO sections
# a couple of thousand lines apart - the ingress family for the Gandi token, the
# agents family for the model and publish ones. Spelled once here for the reason
# CENSUS is: a path repeated in two places is a path that drifts in one.
#
# NOT A SHARED GRADING HELPER, THOUGH, AND THAT IS DELIBERATE. The obvious
# economy is one check_credential() taking an id and a key prefix, and it costs
# two things this repository has already priced. The remedies differ - a refused
# Gandi token is `sops secrets/env.sops.env` and a new PAT, a refused push key
# is host/systemd/README.md, a refused model token is a re-run of `claude
# setup-token` - and the ingress family rejected a shared matcher in as many
# words for exactly that. And a helper calling `ok "$id"` puts no literal id in
# this file, so bin/lint-repo.sh's check-id leg stops seeing them; check_backup_age
# is the one place that trade was worth making and it says so.
CRED_STATE="${HOME_SERVER_CREDENTIAL_STATE:-$HOME/.cache/home-server/credential-state}"
cred_get() { sed -n "s/^$1=//p" "$CRED_STATE" 2>/dev/null | tail -1; }

# Hours since a probe leg last ran, or empty if it never has. The legs are
# independent by construction in that script, so each carries its own stamp and
# one going quiet does not age the others.
cred_age_h() {  # <leg>
	local at e
	at=$(cred_get "$1_probe_at")
	[ -n "$at" ] || return 0
	e=$(date -d "$at" +%s 2>/dev/null) || return 0
	echo $(( ( $(date +%s) - e ) / 3600 ))
}

# the timer's period.
check_timer_run() {  # <id> <label> <period-seconds> <unit> [--user]
	local id="$1" label="$2" period="$3" unit="$4"
	local run rc age stale_h
	# An array rather than a bare $scope: the argument is absent for system
	# units, and an unquoted empty variable is the one spelling that both
	# disappears and splits on whitespace when it does not.
	local scope=()
	[ -z "${5:-}" ] || scope=("$5")

	# "NEVER RUN" AND "NOT INSTALLED" ARE DIFFERENT FINDINGS AND systemctl WILL
	# NOT TELL THEM APART FOR YOU. `systemctl show` answers about a unit that
	# does not exist quite happily - ActiveState inactive, ExecMainExitTimestamp
	# empty, exit 0 - so every caller here was one renamed unit away from
	# reporting "has never run, and this machine has been up 207h" about a name
	# that no longer exists. That is a check firing at nothing while sounding
	# specific, which is the failure this file keeps finding. LoadState is the
	# only discriminator, and docs/known-state.md records it.
	#
	# Seen for real on 2026-09-08: this helper was pointed at
	# home-server-boot-reclaim.service before the unit had been symlinked, and
	# said the timer had stopped firing rather than that there was no timer.
	#
	# An EMPTY LoadState is a third thing - the manager could not be asked at
	# all, which is what a `--user` query gets as root at boot - and must not be
	# reported as either.
	local loaded
	loaded=$(systemctl "${scope[@]}" show "$unit" -p LoadState --value 2>/dev/null)
	case "${loaded:-}" in
		loaded) ;;
		"")     note "$id" "could not ask systemd about $unit - $label not measured"; return ;;
		*)      bad "$id" "$unit is '$loaded', not loaded - nothing is running $label. See host/systemd/README.md for the symlink and the enable line."; return ;;
	esac

	run=$(systemctl "${scope[@]}" show "$unit" -p ExecMainExitTimestamp --value 2>/dev/null)
	rc=$(systemctl "${scope[@]}" show "$unit" -p ExecMainStatus --value 2>/dev/null)
	if [ -z "$run" ]; then
		if [ "$uptime_s" -lt "$period" ]; then
			ok "$id" "$label has not run since boot ($((uptime_s / 60))m ago) - not yet due"
		else
			bad "$id" "$label has never run, and this machine has been up $((uptime_s / 3600))h"
		fi
		return
	fi
	age=$(( ( $(date +%s) - $(date -d "$run" +%s) ) / 3600 ))
	# Stale at two periods, DERIVED rather than hardcoded. It used to be a flat
	# 48h, which happens to be two periods for the three nightly callers and is
	# wrong for anything else: pointed at the weekly reboot window it would have
	# gone red every Tuesday, so the period argument was half-used and the helper
	# could not express the timer it was most needed for.
	stale_h=$(( period * 2 / 3600 ))
	if [ "${rc:-1}" != 0 ]; then
		# No "- nothing is updating" tail here: this helper is shared with the
		# backup, and a failed backup run reporting that nothing is updating
		# sends you to look at entirely the wrong subsystem.
		bad "$id" "the last $label run FAILED (exit $rc, ${age}h ago)"
	elif [ "$age" -gt "$stale_h" ]; then
		bad "$id" "the last $label run was ${age}h ago - the timer has stopped firing"
	else
		ok "$id" "last $label run ${age}h ago, exit 0"
	fi
}

# ------------------------------------------------------------------------------
# The address, first. The router's 9122 -> 22 forward points at a fixed address,
# so if it moved you want to know inside the session you already have rather
# than discovering it the next time you try to connect.
# ------------------------------------------------------------------------------
say net "Network"
if ip -4 -o addr show scope global | grep -q '192\.168\.0\.100/24'; then
	ok net.lan_address "192.168.0.100/24 held"
else
	bad net.lan_address "the LAN address moved - the router's port forward now points nowhere"
fi

# ------------------------------------------------------------------------------
# The segmentation, which was asserted in prose and graded nowhere
# ------------------------------------------------------------------------------
# TWO CHECKS READ isolate= AND NEITHER OF THEM READS A STACK SEGMENT.
# agents.runner_isolation reads it on net-conduct-*, ci.runner_isolation on
# net-ci-*, and the ten networks in stacks/common/ - the ones that decide
# whether FlareSolverr can reach Sonarr - were graded by nothing at all. The
# dashboard drew "all isolate=true" as STATIC TEXT in the bundle until
# 2026-09-09, which is an assertion about the host made by a file that never
# asked it.
#
# ISOLATION IS NOT FREE UNDER PODMAN AND THAT IS THE WHOLE POINT. Docker put
# every bridge in DOCKER-ISOLATION-STAGE-2; netavark does not, so these networks
# created plain are fully routable to one another - measured, not assumed, on
# this host before the option was adopted. The topology would look segmented and
# be flat, and every unit file would read identically either way.
#
# DECLARED AND LIVE ARE TWO DIFFERENT QUESTIONS AND BOTH ARE ASKED. A network
# cannot be modified in place: changing an option means stopping the stack,
# `podman network rm` and starting again. So a segment whose unit says
# isolate=true can be running WITHOUT it - created before the line was added, or
# recreated by hand - and nothing about the unit file would say so. The mirror
# case matters too: a live network that git does not declare loses the option
# the next time the host is rebuilt from this repository.
#
# EMPTY IS NOT false. `podman network inspect --format '{{index .Options
# "isolate"}}'` returns an EMPTY STRING for a network created without the
# option, never the word false - which is why the comparison is against `true`
# and why only a segment stacks/ declares may be graded at all.
#
# stacks/common/*.network IS THE AUTHORITY, not a list here - the same one
# agents.runner_isolation, containers.units_active and update.policy_count use.
#
# A READ, AND THE PROBE IS SOMEWHERE ELSE. "Do the networks still carry the
# option?" is this, and it costs two `podman network inspect` calls a segment.
# "Is the isolation enforced by the kernel?" is a packet, and it lives in
# bin/verify-segmentation.sh on a weekly timer, because a container per
# forbidden edge every hour is 8,760 containers a year for a property that
# changes when somebody edits a unit file. The same split agents.runner_isolation
# already draws, arrived at for the same reason.
#
# GUARDED ON --greenboot INLINE, like deploy.boot_reclaim_run. That run is as
# ROOT at boot, and rootless podman's networks belong to `core`: asking there
# would find none of them and report every segment missing, on the one code path
# whose exit status decides an OS rollback.
if [ -z "$GREENBOOT" ]; then
	seg_undeclared="" seg_unisolated="" seg_absent="" seg_n=0
	for seg_f in "$repo"/stacks/common/*.network; do
		[ -e "$seg_f" ] || continue
		seg_name=$(basename "$seg_f" .network)
		seg_n=$(( seg_n + 1 ))
		if ! grep -q '^Options=isolate=true' "$seg_f"; then
			seg_undeclared="$seg_undeclared $seg_name"
			continue
		fi
		seg_live=$(podman network inspect "$seg_name" --format '{{index .Options "isolate"}}' 2>/dev/null)
		case "$seg_live" in
			true) ;;
			"")   # Absent and un-isolated are told apart by whether podman knows
			      # the network at all - an unstarted stack is not a breach.
			      if podman network exists "$seg_name" 2>/dev/null; then
				      seg_unisolated="$seg_unisolated $seg_name"
			      else
				      seg_absent="$seg_absent $seg_name"
			      fi ;;
			*)    seg_unisolated="$seg_unisolated $seg_name" ;;
		esac
	done
	fact net_segments_declared "$seg_n" num
	fact net_segments_unisolated "$(printf '%s' "$seg_unisolated" | wc -w)" num
	if [ "$seg_n" -eq 0 ]; then
		note net.segment_isolation "no .network units under $repo/stacks/common - the segmentation cannot be read from this checkout"
	elif [ -n "$seg_unisolated" ]; then
		warn net.segment_isolation "stack segment(s) running WITHOUT isolate=true:$seg_unisolated - their units declare it, so these bridges are live and fully routable to every other one. Netavark does not inherit Docker's inter-bridge isolation, and a network cannot be modified in place: this needs the stack stopped, 'podman network rm', then daemon-reload and start"
	elif [ -n "$seg_undeclared" ]; then
		warn net.segment_isolation "stack segment(s) whose unit does NOT declare Options=isolate=true:$seg_undeclared - whatever they are doing now, a rebuild from this repository would create them flat"
	elif [ -n "$seg_absent" ]; then
		note net.segment_isolation "$seg_n segment(s) declare isolate=true and$seg_absent do not exist yet - the stack has not been started, so there is nothing to grade"
	else
		ok net.segment_isolation "all $seg_n stack segment(s) declare isolate=true and carry it live"
	fi

	# --------------------------------------------------------------------------
	# isolate=true does not cover a published port, so a second table does
	# --------------------------------------------------------------------------
	# apps/netns-guard/guard.nft says why. Asked of the namespace rather than of
	# the timer, because the namespace is rebuilt underneath a timer that ran.
	if ! podman network exists net-ingress 2>/dev/null; then
		note net.netns_guard "net-ingress does not exist - the stack has not been started, so there is nothing to guard"
	elif guard_live=$(podman unshare --rootless-netns nft list table inet home_server_guard 2>/dev/null) \
		&& grep -q 'ct status dnat.*drop' <<<"$guard_live" \
		&& grep -q 'ip daddr 169\.254\.1\.2.*drop' <<<"$guard_live"; then
		ok net.netns_guard "the namespace guard is loaded - neither a published port nor pasta's host mapping is a way between segments"
	else
		warn net.netns_guard "the namespace guard is NOT loaded in full - any container can reach another segment's published port through the host, whatever isolate=true says. Run bin/apply-netns-guard.sh and check home-server-netns-guard.timer"
	fi

	# --------------------------------------------------------------------------
	# And whether the kernel actually drops the packet
	# --------------------------------------------------------------------------
	# THE OTHER HALF OF THE QUESTION ABOVE, AND THE ONLY ONE THAT IS EVIDENCE.
	# `isolate=true` being set is a statement about configuration; a forbidden
	# edge being dropped is a statement about the host. The second used to be
	# established solely by somebody running `podman run --rm --network
	# net-solver busybox` by hand, so between one person's curiosity and the
	# next the segmentation was an assertion.
	#
	# WEEKLY AND NOT HOURLY, WHICH IS WHY THIS GRADES A MARKER. A container per
	# forbidden edge every hour is 8,760 of them a year for a property that
	# changes when somebody edits a unit file - and the isolation option itself
	# is already read hourly one check up. bin/verify-segmentation.sh does the
	# packets; this reads what it left behind.
	#
	# `unproven` IS NOT `ok`, AND THAT IS THE WHOLE DESIGN OF THAT SCRIPT. Every
	# way the probe can fail - a missing image, a podman that will not start a
	# container, a renamed network - makes every forbidden edge read "dropped",
	# which is the answer it hopes for. So it probes one edge that MUST connect,
	# and discards the run when that one does not. A check reading "0 open
	# edges" off a run that proved nothing would be the instrument-with-no-
	# control failure this repository has already recorded once.
	seg_state="${HOME_SERVER_SEGMENT_STATE:-${HOME:-/root}/.cache/home-server/segment-state}"
	seg_at=$(sed -n 's/^segments_verified_at=//p' "$seg_state" 2>/dev/null | tail -1)
	seg_open=$(sed -n 's/^segments_edges_open=//p' "$seg_state" 2>/dev/null | tail -1)
	seg_blocked=$(sed -n 's/^segments_edges_blocked=//p' "$seg_state" 2>/dev/null | tail -1)
	seg_ctl=$(sed -n 's/^segments_control=//p' "$seg_state" 2>/dev/null | tail -1)
	seg_names=$(sed -n 's/^segments_open_edges=//p' "$seg_state" 2>/dev/null | tail -1)
	seg_age_d=""
	if [ -n "$seg_at" ]; then
		seg_e=$(date -d "$seg_at" +%s 2>/dev/null) || seg_e=""
		[ -n "${seg_e:-}" ] && seg_age_d=$(( ( $(date +%s) - seg_e ) / 86400 ))
	fi
	fact net_containment_at "${seg_at:-}"
	fact net_edges_open "${seg_open:-}" num
	fact net_edges_blocked "${seg_blocked:-}" num

	if [ -z "$seg_at" ]; then
		if [ "$uptime_s" -lt 604800 ]; then
			ok net.containment "no forbidden-edge probe recorded yet (up $((uptime_s / 3600))h) - the timer is weekly, so this is not yet due"
		else
			warn net.containment "the forbidden edges have NEVER been probed, and this machine has been up $((uptime_s / 86400))d - so the segmentation is a claim about unit files and nothing has sent a packet at it. Check home-server-verify-segmentation.timer; host/systemd/README.md carries the one-time start"
		fi
	elif [ -n "$seg_open" ] && [ "$seg_open" -gt 0 ]; then
		warn net.containment "$seg_open forbidden edge(s) are reachable:${seg_names:+ $seg_names} - the segmentation is not in force where it says it is. A REFUSED connection counts here as well as an open one: the packet arrived and only the port was shut, so that edge opens the moment anything listens. See docs/networking.md"
	elif [ "$seg_ctl" != proven ]; then
		warn net.containment "the last forbidden-edge probe could not prove itself ($seg_ctl) - the control edge that must connect did not, so every 'dropped' result on that run is indistinguishable from a probe that never ran. journalctl --user -u home-server-verify-segmentation"
	elif [ -n "$seg_age_d" ] && [ "$seg_age_d" -gt 17 ]; then
		warn net.containment "the forbidden edges were last probed ${seg_age_d}d ago against a weekly timer - two missed runs, so the timer has stopped firing"
	else
		ok net.containment "${seg_blocked:-0} forbidden edge(s) dropped ${seg_age_d:-?}d ago, proved against a control that connected"
	fi
fi

# ------------------------------------------------------------------------------
# Deployment. `stage` means updates are downloaded and written but never applied
# unattended; the reboot is a separate, human act.
# ------------------------------------------------------------------------------
say deploy "Deployment"
# THE SAME OVERRIDE bin/reboot-when-staged.sh CARRIES, for the same reason it
# gives: most of the interesting deployment states - staged, pending, lagging,
# advisory-bearing - cannot be produced on demand on a healthy host, and an
# untestable branch is the same shape as a check that cannot fail. This
# repository has found enough of those. Both are read only from the environment,
# so nothing in the unit path can reach them.
if [ -n "${HOME_SERVER_STATUS_JSON:-}" ]; then
	status_json=$(cat "$HOME_SERVER_STATUS_JSON" 2>/dev/null)
else
	status_json=$(rpm-ostree status --json 2>/dev/null)
fi
if [ -z "$status_json" ]; then
	bad deploy.booted "rpm-ostree status returned nothing"
	booted_ver="?" next_ver="" next_finalized="" pinned_count=0
else
	booted_ver=$(jq -r '.deployments[] | select(.booted) | .version' <<<"$status_json")
	booted_ref=$(jq -r '.deployments[] | select(.booted) | ."container-image-reference" // "-"' <<<"$status_json")

	# INDEX 0 IS WHAT BOOTS NEXT, AND `select(.staged)` IS NOT.
	# ostree has TWO pre-boot states and this file knew only one:
	#
	#   staged   written, NOT finalized. .staged=true, no /boot entry yet,
	#            /run/ostree/staged-deployment exists. Finalized at shutdown.
	#   pending  FINALIZED. .staged=FALSE, /boot entry written and costing a
	#            slot, and it is what GRUB will boot.
	#
	# A deployment reaches `pending` whenever it was finalized at shutdown and
	# then not booted - which happens whenever GRUB takes the fallback, i.e.
	# after any red boot whose counter is still armed. On 2026-08-18 exactly
	# that happened, and every consumer of `select(.staged)` went blind at once:
	# the MOTD banner vanished, deploy.image_digest reported "nothing has staged
	# it" about a deployment sitting finalized at index 0, and
	# bin/reboot-when-staged.sh refused with "nothing is staged" - which would
	# have left it unbooted, and /boot full, for ever.
	#
	# Deployments are ordered by boot priority, so index 0 is the answer in all
	# four shapes: staged (index 0), pending (index 0), steady state (index 0 IS
	# booted, so this is empty), and booted-plus-rollback (the rollback is index
	# 1, so this is empty). One expression, no state enumeration.
	next_dep=$(jq -c '.deployments[0] | select(.booted | not)' <<<"$status_json")
	next_ver=$(jq -r '.version // ""' <<<"${next_dep:-{\}}")
	# Whether its /boot entry is already written, which is the difference
	# between "a reboot must find room for a kernel" and "a reboot need not".
	# bin/reboot-host.sh gates on this.
	next_finalized=$(jq -r 'if .staged then "" else "yes" end' <<<"${next_dep:-{\}}")
	# uCore's version string is the FCOS build date, and it does not move on
	# every image change - a rebase to a signed ref, or a week of package
	# updates, can leave it identical to the booted one. "OS UPDATE STAGED
	# 44.20260720.3.1" against a booted 44.20260720.3.1 reads as a no-op and
	# gets ignored, so carry the digest when the version cannot tell them apart.
	next_dig=$(jq -r '.["base-checksum"] // .checksum // ""' <<<"${next_dep:-{\}}" | cut -c1-8)
	next_signed=$(jq -r '.["container-image-reference"] // ""' <<<"${next_dep:-{\}}")
	pinned_count=$(jq '[.deployments[] | select(.pinned)] | length' <<<"$status_json")
	depl_count=$(jq '.deployments | length' <<<"$status_json")
	# HOW MANY /boot ENTRIES EXIST, which is not the deployment count and is the
	# number greenboot's fallback actually depends on. A STAGED deployment has no
	# entry - finalization writes one, at shutdown - so `[staged, booted]` is two
	# deployments and ONE entry, with nothing for GRUB to fall back to. That shape
	# is the ordinary state here for six days of every week.
	boot_entries=$(jq '[.deployments[] | select(.staged | not)] | length' <<<"$status_json")

	ok deploy.booted "booted $booted_ver"

	# The whole point of a signed ref: the OS image is verified against ublue's
	# cosign keys rather than merely fetched over TLS.
	#
	# THIS CHECKS THE REF, NOT THE POLICY, and on 2026-08-18 it PASSED for hours
	# on a host where signature verification was not happening at all and no
	# image could be pulled. The ref is a string in rpm-ostree's metadata; what
	# verification actually depends on is /etc/containers/policy.json, which is a
	# separate file that can be absent, permissive or unparseable while the ref
	# says exactly this. deploy.image_policy below is the half that measures it.
	case "$booted_ref" in
		ostree-image-signed:*) ok deploy.image_signed "image signature verification is on" ;;
		*)                     warn deploy.image_signed "booted from an UNVERIFIED ref ($booted_ref)" ;;
	esac

	# ------------------------------------------------------------------------
	# The policy that ref depends on, which the image itself broke
	# ------------------------------------------------------------------------
	# On 2026-08-18 ucore image e5bf6651 shipped /usr/etc/containers/policy.json
	# as 256 bytes of the GENERIC containers-common default followed by ~2.5 KB
	# of NUL padding - right length, wrong content. Consequences, none of which
	# any check here could see:
	#
	#   - NOTHING could be pulled or built. Go's JSON decoder rejects trailing
	#     NULs: `invalid character '\x00' after top-level value`. Every podman
	#     pull, every .build unit and podman-auto-update would have failed,
	#     nightly, while 22 running containers stayed healthy because a running
	#     container needs no policy.
	#   - The 256 bytes that DID parse were `insecureAcceptAnything` with no
	#     sigstoreSigned scope at all, so had it parsed, ublue's cosign
	#     verification would have been silently OFF while deploy.image_signed
	#     went on reporting it as on.
	#
	# The same image also shipped five PCP binaries unlabelled, so this is a bad
	# build rather than one defect - and greenboot was right to reject it. The
	# repair is a local /etc override taken from the good copy the image ships at
	# /usr/share/ublue-os/signing/usr/etc/containers/policy.json.
	#
	# DO NOT TEST THIS WITH jq. jq ACCEPTS the broken file - it stops at the end
	# of the top-level value and ignores the padding - so the obvious spelling is
	# a check that passes on exactly the input it exists to catch. Python's
	# decoder rejects it the same way Go's does, which is what podman uses.
	#
	# FAIL rather than WARN, and it runs under --greenboot deliberately: a
	# deployment that can pull no image is broken, the breakage ships IN the
	# image, and a rollback is precisely the fix. This is the check that would
	# have caught e5bf6651 on its first boot.
	# AND THE REPAIR NEEDS ITS OWN EXIT, which is why this reads TWO files.
	# /etc is what podman uses and what the repair wrote; /usr/etc is what the
	# IMAGE ships. Once the two differ, a local override is in force - ostree
	# preserves it for ever, and the entry this file's image-ref note makes
	# applies in full: after a ublue cosign key rotation a stale override pins
	# this host to DEAD KEYS and every pull fails. Reading only /etc, this check
	# would report the repair as healthy for as long as it existed and could
	# never say when it had stopped being needed.
	#
	# So the removal trigger is a check rather than a sentence in CLAUDE.md,
	# because a sentence is the thing this repository keeps proving nobody acts
	# on.
	policy_json="${HOME_SERVER_POLICY_JSON:-/etc/containers/policy.json}"
	policy_image="${HOME_SERVER_POLICY_IMAGE:-/usr/etc/containers/policy.json}"
	# DO NOT REWRITE THIS WITH jq. jq ACCEPTS the broken file - it stops at the
	# end of the top-level value and ignores the NUL padding - so the obvious
	# spelling passes on exactly the input this exists to catch. Python's
	# decoder rejects it the way Go's does, which is what podman uses.
	policy_eval() {  # <file> -> ok | permissive:.. | missing | unparseable
		python3 -c '
import json, sys
try:
    d = json.load(open(sys.argv[1]))
except FileNotFoundError:
    print("missing"); raise SystemExit
except Exception:
    print("unparseable"); raise SystemExit
default = (d.get("default") or [{}])[0].get("type", "?")
scopes = (d.get("transports", {}).get("docker", {}) or {})
signed = any(e.get("type") == "sigstoreSigned"
             for k, v in scopes.items() if k.startswith("ghcr.io/ublue-os")
             for e in v)
print("ok" if (default == "reject" and signed) else "permissive:%s:%s" % (default, signed))
' "$1" 2>/dev/null
	}
	policy_state=$(policy_eval "$policy_json")
	policy_img_state=$(policy_eval "$policy_image")
	# An override is "the two files differ", not "/usr/etc is broken" - so a
	# divergence for any other reason is reported the same way and is equally
	# worth knowing about.
	policy_override=""
	cmp -s "$policy_json" "$policy_image" 2>/dev/null || policy_override=1
	fact policy_override "${policy_override:+yes}"
	fact policy_image_state "${policy_img_state:-}"
	case "$policy_state" in
		missing)     bad  deploy.image_policy "$policy_json is MISSING - nothing can pull or build an image" ;;
		unparseable) bad  deploy.image_policy "$policy_json is UNPARSEABLE - nothing can pull or build an image; the good copy is /usr/share/ublue-os/signing/usr/etc/containers/policy.json" ;;
		permissive*) warn deploy.image_policy "$policy_json parses but does NOT verify ublue signatures ($policy_state) - pulls work, verification does not" ;;
		ok)
			if [ -z "$policy_override" ]; then
				ok deploy.image_policy "container signature policy enforces ublue's cosign keys"
			elif [ "$policy_img_state" != ok ]; then
				# PASS, NOT WARN, and deliberately. Nothing is wrong: podman
				# works and signatures verify. A permanent amber for a correct
				# state nobody can act on is what teaches people to skim
				# warnings - the same argument that softened greenboot.verdict.
				# The message is what carries it.
				ok deploy.image_policy "policy enforces ublue's cosign keys, via a LOCAL OVERRIDE - the image still ships a $policy_img_state $policy_image, so this file is load-bearing"
			else
				bad_msg="the image now ships a VALID $policy_image - the local override in $policy_json is no longer needed and will pin this host to dead keys after a ublue key rotation; remove it with 'sudo rm $policy_json' and confirm podman still pulls"
				warn deploy.image_policy "$bad_msg"
			fi
			;;
		*)           note deploy.image_policy "could not evaluate $policy_json - not measured" ;;
	esac

	# Not the tag we think we are on is worth catching: stable-nvidia and
	# stable-nvidia-lts differ only by the NVIDIA driver branch, and the kernel
	# is identical, so nothing else would reveal a silent swap.
	case "$booted_ref" in
		*:stable-nvidia-lts) ok deploy.image_tag "tracking stable-nvidia-lts (driver 580 branch)" ;;
		*) warn deploy.image_tag "tracking an unexpected image: ${booted_ref##*ucore}" ;;
	esac

	# An if/else rather than the `||` this used to be. A check that speaks only
	# when it fails is, from the JSON's side, indistinguishable from a check
	# that did not run - so every id now reports on both branches.
	if [ "$pinned_count" -eq 0 ]; then
		ok deploy.pinned "no deployment is pinned"
	else
		warn deploy.pinned "$pinned_count deployment(s) PINNED - a forgotten pin fills /boot"
	fi
fi

# OUTSIDE the if/else on purpose, so these keys are present-and-null when
# rpm-ostree returned nothing rather than vanishing from the document. A
# dashboard can then tell "not measured" from "measured as empty"; a key that
# comes and goes forces it to guess.
fact booted_version  "${booted_ver:-}"
# next_version rather than staged_version: the key names what it measures - the
# deployment that boots next - and the old name was only ever right for half of
# the states it was read in. A consumer keying on staged_version wants this.
fact next_version    "${next_ver:-}"
fact next_finalized  "${next_finalized:-}"
fact deployments     "${depl_count:-}"   num
fact pinned          "${pinned_count:-}" num

# READ ONCE, PARSED TWICE. The text form carries two things the JSON does not:
# the effective policy, and SecAdvisories. There is no advisory key anywhere in
# `rpm-ostree status --json` - checked - so the severities that decide whether a
# lagging host is a Sunday problem or a tonight problem are only available here.
# Asking rpm-ostree a question starts the daemon, so this must stay ONE call.
if [ -n "${HOME_SERVER_RPM_OSTREE_TEXT:-}" ]; then
	status_text=$(cat "$HOME_SERVER_RPM_OSTREE_TEXT" 2>/dev/null)
else
	status_text=$(rpm-ostree status 2>/dev/null)
fi

# The effective policy, from rpm-ostree rather than from the file, so a config
# that failed to parse shows up as the default rather than as what we wrote.
policy=$(sed -n 's/^AutomaticUpdates: *\([a-z]*\).*/\1/p' <<<"$status_text")
if [ "$policy" = "stage" ]; then
	ok deploy.update_policy "automatic updates: stage (never reboots on its own)"
else
	bad deploy.update_policy "automatic update policy is '${policy:-none}', expected 'stage'"
fi

# THE CHECKS THAT CATCH A STOPPED UPDATER. If ublue ever rotates its signing
# key, or /boot fills, nothing stages - and that is indistinguishable from a
# stream with no new releases unless the run's exit status is asserted.
if [ "$(systemctl is-enabled rpm-ostreed-automatic.timer 2>/dev/null)" = enabled ]; then
	ok deploy.update_timer "rpm-ostreed-automatic.timer enabled"
else
	bad deploy.update_timer "rpm-ostreed-automatic.timer is not enabled - nothing checks for updates"
fi
check_timer_run deploy.update_run "OS update check" 86400 rpm-ostreed-automatic.service

# AND THE ONE THAT CATCHES A STALLED UPDATER, WHICH IS A DIFFERENT FAULT. The
# two above prove the timer is armed and that it ran to completion. Neither can
# tell "you are up to date" from "this updater has stopped seeing updates", and
# on 2026-08-17 those were the same sentence: rpm-ostree reported "No updates
# available" while ghcr.io held a newer amd64 manifest, and had done since a
# `rpm-ostree cleanup -r` removed a staged deployment without clearing whatever
# the upgrade path compares against. Every other signal here read green.
#
# NOT UNDER --greenboot. This is the only check that talks to the internet, and a
# registry round trip must never take part in deciding whether the OS rolls
# itself back. It is also the only one that would make a rollback depend on DNS.
#
# WARN, NEVER FAIL, for the reason the Logs and Metrics sections give: a reboot
# does not fix a stalled updater, and a FAIL here would block bin/reboot-host.sh
# and bin/reboot-when-staged.sh - the trap this battery has now hit three times.
# It does mean the generic CheckFailing alert rule (== 3) cannot see it, so
# apps/prometheus/rules/ carries an OsImageStale rule aimed at this id.
#
# COMPARING LIKE WITH LIKE IS THE WHOLE DIFFICULTY, and the obvious version is
# wrong every single time. rpm-ostree records the PLATFORM MANIFEST digest in
# container-image-reference-digest; `skopeo inspect` reports the INDEX digest.
# Both are sha256, both look like the answer, and comparing them yields a check
# that fires for ever on a perfectly current host. The ref is a two-entry OCI
# index, so the remote side must be resolved to THIS host's architecture first.
image_digest_local="" image_digest_remote="" image_arch=""
if [ -z "$GREENBOOT" ] && [ -n "${booted_ref:-}" ] && [ "${booted_ref:-}" != "-" ]; then
	image_ref=${booted_ref#*:}; image_ref=${image_ref#docker://}
	# podman's arch, not uname's: OCI says amd64 where uname says x86_64.
	image_arch=$(podman info --format '{{.Host.Arch}}' 2>/dev/null)
	image_raw=$(timeout 20 skopeo inspect --raw "docker://$image_ref" 2>/dev/null)
	# An index resolves per architecture; a single-arch ref carries no
	# .manifests at all, and there its own digest is the answer.
	image_digest_remote=$(jq -r --arg a "${image_arch:-amd64}" \
		'if .manifests then (.manifests[] | select(.platform.architecture == $a
		 and .platform.os == "linux") | .digest) else "" end' \
		<<<"$image_raw" 2>/dev/null | head -1)
	[ -n "$image_digest_remote" ] || image_digest_remote=$(timeout 20 \
		skopeo inspect --no-tags "docker://$image_ref" 2>/dev/null \
		| jq -r '.Digest // ""' 2>/dev/null)

	# Against what WOULD run, not what is running - which is index 0, for the
	# reason spelled out at next_dep above. Written as `select(.staged)` this
	# was wrong in the one state that matters: a FINALIZED pending deployment
	# has .staged=false, so the selector missed it, fell through to the booted
	# digest, and reported "nothing has staged it" about a deployment whose
	# /boot entry was already written. The advice it then gave - run
	# `rpm-ostree upgrade` - was the one action that could not help.
	image_digest_local=$(jq -r '(.deployments[0] | select(.booted | not)
		| ."container-image-reference-digest") // empty' <<<"$status_json" 2>/dev/null)
	[ -n "$image_digest_local" ] || image_digest_local=$(jq -r '(.deployments[]
		| select(.booted) | ."container-image-reference-digest") // empty' \
		<<<"$status_json" 2>/dev/null)
fi

if [ -n "$GREENBOOT" ]; then
	: # deliberately not measured on the rollback path - see above
elif [ -z "$image_digest_remote" ] || [ -z "$image_digest_local" ]; then
	# ONLY AN EXPLICIT ANSWER COUNTS, the same rule as the nightly off-site
	# delete probe. No network, no skopeo, an index carrying no entry for this
	# architecture - all inconclusive, and a DNS blip must never be able to read
	# as a stalled updater.
	note deploy.image_digest "could not resolve the published image digest - not measured"
elif [ "$image_digest_local" != "$image_digest_remote" ]; then
	warn deploy.image_digest "a NEWER image is published and nothing has applied it - have ${image_digest_local:7:12}, published ${image_digest_remote:7:12}; 'sudo rpm-ostree upgrade' is the first thing to try"
elif [ -z "${next_ver:-}" ]; then
	ok deploy.image_digest "running the published ${image_arch:-} image (${image_digest_local:7:12})"
elif [ -z "${next_finalized:-}" ]; then
	# Staged and matching: the ordinary state between the nightly stage and the
	# Sunday window. Nothing to do, but say which of the three it is - the old
	# message could not, and that is how the case below hid inside this one.
	ok deploy.image_digest "the published image is staged (${image_digest_local:7:12}); the reboot window applies it"
else
	# FINALIZED AND STILL NOT BOOTED, which is never ordinary. Finalization
	# happens at shutdown, so the very next boot should have taken it - and a
	# deployment that is written, entered in /boot and unbooted means that boot
	# selected something else. GRUB's fallback is how: see greenboot.boot_target.
	# It also costs a second /boot slot, on a partition that holds two.
	warn deploy.image_digest "the published image is APPLIED but has not booted (${image_digest_local:7:12}) - a reboot selected something else; check greenboot.boot_target, then reboot"
fi
fact image_digest_local  "$image_digest_local"
fact image_digest_remote "$image_digest_remote"

# ------------------------------------------------------------------------------
# HOW LONG WE HAVE BEEN BEHIND, which is the one thing nothing here measured.
# ------------------------------------------------------------------------------
# deploy.image_digest above answers "is the newest image applied". It cannot
# answer "for how long has it not been", because the staged state is a PASS -
# correctly, that is the ordinary shape six days a week - and a check that never
# leaves pass cannot feed OsImageStale, which keys on == 2. So on 2026-09-09 the
# host had been running a 21-day-old image carrying a CRITICAL advisory, the
# whole 2026-09-06 window had been lost to /boot space, and every signal in this
# battery read green.
#
# EVERY OTHER AGE SIGNAL KEYS ON A CLOCK THE UPDATER RESETS. rpm-ostreed
# re-stages nightly whether or not the image moved: on 2026-09-09 at 08:21 it
# re-stamped /run/ostree/staged-deployment for an UNCHANGED digest, so
# staged_age_d read 0 for a deployment that had been waiting four days. That is
# what makes bin/reboot-when-staged.sh's ESCALATE_STAGED_D=14 and the MOTD's
# 7-day escalation unreachable rather than merely slow.
#
# base-timestamp IS THE ONE THAT SURVIVES. Two timestamps sit on every
# deployment and they answer different questions:
#
#   timestamp       when this deployment was WRITTEN. Reset by the nightly
#                   re-stage; on the staged row it is always ~today.
#   base-timestamp  when the image COMMIT was built. Moves only when the
#                   content moves, so nothing local can reset it.
#
# NOT the version string, for the reason next_dig exists twenty lines up:
# uCore's version is the FCOS build date and does not move on every image
# change, so parsing 44.YYYYMMDD would inherit exactly the defect that comment
# was written about.
booted_base_ts=$(jq -r '(.deployments[] | select(.booted)
	| .["base-timestamp"]) // empty' <<<"${status_json:-{\}}" 2>/dev/null)
image_base_age_d=""
[ -z "$booted_base_ts" ] || \
	image_base_age_d=$(( ( $(date -u +%s) - booted_base_ts ) / 86400 ))

# Text-only, so this is a sed over output already in hand rather than a second
# call. Absent when nothing is staged, and absent is NOT zero.
adv_critical=$(sed -n 's/.*SecAdvisories:.*[^0-9]\([0-9]\+\) critical.*/\1/p' <<<"${status_text:-}" | head -1)
adv_important=$(sed -n 's/.*SecAdvisories:.*[^0-9]\([0-9]\+\) important.*/\1/p' <<<"${status_text:-}" | head -1)

# TWO MISSED WINDOWS, DERIVED. The window is Sundays 05:00-09:00, so an image
# published just after one waits a week for the next; with the staging lead that
# is comfortably under 14. Fourteen days therefore means a whole window went by
# without applying, which has a cause worth reading - and 21, the state that
# prompted this check, means two did.
IMAGE_AGE_WARN_D=14
# THREE DAYS WHEN A CRITICAL ADVISORY IS WAITING, and the severity picks the
# threshold rather than getting a check of its own. A separate
# deploy.sec_advisories was designed and REJECTED here: Fedora ships important
# and moderate advisories on very nearly every image, so a check grading their
# presence would be amber every week of the year and would page on a schedule
# rather than on an event. That is the rule that cried wolf, and this file
# carries the argument against it already.
#
# What is actionable is never "a security update exists" - one always does - it
# is "one has been waiting longer than its severity justifies". So there is one
# finding, and upstream's own scale chooses which deadline applies to it. No
# second severity scale is invented; `critical` is read, nothing is re-graded.
IMAGE_AGE_WARN_CRITICAL_D=3
image_age_limit=$IMAGE_AGE_WARN_D
adv_note=""
if [ -n "${adv_critical:-}" ] && [ "${adv_critical:-0}" -gt 0 ]; then
	image_age_limit=$IMAGE_AGE_WARN_CRITICAL_D
	adv_note=", carrying $adv_critical CRITICAL advisory(s)"
elif [ -n "${adv_important:-}" ] && [ "${adv_important:-0}" -gt 0 ]; then
	adv_note=", carrying $adv_important important advisory(s)"
fi

if [ -z "${image_base_age_d:-}" ]; then
	note deploy.image_age "the booted image's build date could not be read - not measured"
elif [ -z "${next_ver:-}" ]; then
	# NOTHING NEWER EXISTS, so age is not a finding. A host correctly running
	# the most recent image must never age into a warn - that is the direction
	# this check has to be silent in, and the one a threshold alone gets wrong.
	ok deploy.image_age "running a ${image_base_age_d}-day-old image, and nothing newer has been published"
elif [ "$image_base_age_d" -lt "$image_age_limit" ]; then
	ok deploy.image_age "the booted image is ${image_base_age_d}d old and a newer one is waiting${adv_note} - inside the ${image_age_limit}d window"
else
	# WARN, NEVER FAIL, for the reason deploy.image_digest gives at length:
	# bin/reboot-host.sh and bin/reboot-when-staged.sh both refuse on an
	# unhealthy battery, so failing here would block the OS security updates
	# this check exists to complain about not getting. The escalation belongs in
	# the alert rule, which is OsImageLagging.
	warn deploy.image_age "the booted image is ${image_base_age_d}d old and a newer one has been waiting${adv_note} - past ${image_age_limit}d a reboot window has been missed; check deploy.boot_free and reboot.window_refused for why"
fi
fact image_base_age_days   "${image_base_age_d:-}" num
fact image_advisories_critical  "${adv_critical:-}"  num
fact image_advisories_important "${adv_important:-}" num

# Only ONE updater may be armed. Two would both write deployments into a /boot
# that holds two kernels, and the loser fails overnight with nobody watching.
#
# The list is id:unit pairs rather than bare unit names, because the id cannot
# be derived from the unit: bootc-fetch-apply-updates.timer would mangle into
# something nobody would grep for.
for pair in deploy.rival_zincati:zincati.service \
            deploy.rival_bootc:bootc-fetch-apply-updates.timer; do
	id="${pair%%:*}" u="${pair#*:}"
	st=$(systemctl is-enabled "$u" 2>/dev/null || true)
	case "$st" in
		masked|disabled|"") ok "$id" "$u is $st" ;;
		*) bad "$id" "$u is $st - a second updater is armed" ;;
	esac
done

# /boot holds exactly two kernels and cannot be grown: nvme0n1p4 is XFS, which
# cannot be shrunk by any tool, so enlarging it means repartitioning the disk
# that carries config/.
boot_free=$(df -Pm /boot | awk 'NR==2 {print $4}')
fact boot_free_mb "${boot_free:-}" num
if [ -z "$boot_free" ]; then
	# Guarded because the comparison below is a bare -ge on this value: an
	# unreadable df left it empty, `[` errored on the missing operand, and the
	# elif chain then emitted a finding with an empty number - on the code path
	# that decides whether the OS rolls itself back.
	note deploy.boot_free "/boot free space could not be read - not measured"
elif [ "$boot_free" -ge 160 ]; then
	ok deploy.boot_free "/boot ${boot_free}M free, ${depl_count:-?} deployment(s)"
elif [ "${pinned_count:-0}" -gt 0 ]; then
	# A PIN IS THE USUAL CAUSE, AND IT IS NOT THE SAME PROBLEM. Pinning the
	# booted deployment is free until you reboot; after that, if the deployment
	# you booted into carries a different initramfs, the pin is suddenly holding
	# a second full slot. A firmware bump alone is enough for that.
	#
	# Measured twice now, both times immediately after an attended reboot:
	# 171M free before, 26M after, and 171M again the moment the old deployment
	# was unpinned and `rpm-ostree cleanup -r` run.
	#
	# So this is self-inflicted, temporary, and fixed by the step that comes
	# next anyway - which makes it a WARN with the remedy attached, not a FAIL.
	# As a FAIL it told bin/reboot-host.sh that a perfectly good deployment was
	# bad, and that script's failure path advises a rollback.
	warn deploy.boot_free "/boot only ${boot_free}M free, but ${pinned_count} deployment(s) pinned - unpin and 'sudo rpm-ostree cleanup -r' reclaims it"
elif [ -n "$GREENBOOT" ]; then
	# A ROLLBACK CANNOT FIX A FULL /boot. It makes it worse: the deployment
	# being rolled back to needs its own slot. So under --greenboot this must
	# not be a FAIL, whatever the cause - the same rule the Logs and Metrics
	# sections already follow, and which the pin branch above applies for one
	# specific cause without ever generalising it.
	#
	# It cost a healthy boot on 2026-08-16. Three deployments had accumulated,
	# /boot hit 26M, this check FAILed, greenboot marked the boot red - and then
	# could not act on its own verdict: "Boot counter exhausted but no rollback
	# trigger set - manual intervention required".
	#
	# Nothing is lost by softening it here. The full battery still FAILs, so it
	# reaches the MOTD and status.json hourly, and both reboot paths refuse on
	# their own df: each re-checks /boot against its own BOOT_MIN_MB=160,
	# independently of this battery. (This used to say bin/reboot-host.sh gated
	# its pre-flight on the FULL battery. It has gated on --greenboot since
	# 2026-08-17, which is why its own df is what covers /boot there.)
	warn deploy.boot_free "/boot only ${boot_free}M free - the next staged update cannot write its kernel, but a rollback would need a slot of its own and make it worse"
else
	bad deploy.boot_free "/boot only ${boot_free}M free - the next staged update cannot write its kernel"
fi

# THE RESERVE IS A LIE THIS PARTITION CANNOT AFFORD. df's Avail is f_bavail,
# which excludes the root-reserved blocks for root TOO - and ostree runs as root
# - so ext4's default 5% was subtracted from every gate on this host at once:
# BOOT_MIN_MB in both reboot scripts, the literal above, and the reclaim's. On a
# 350 MB partition that is 19.2 MiB, and it took the margin over the 145.3 MiB
# ostree needs from 45 MiB down to 26. Holding blocks back for root is a
# sensible default on a filesystem users write to and pointless on one only
# ostree writes to.
#
# CHECKED RATHER THAN ASSUMED BECAUSE IT IS HOST STATE THIS REPOSITORY CANNOT
# RESTORE. Ignition cannot apply it after install, so it was done by hand on
# 2026-09-08 and a reinstall silently gets the 5% back.
boot_dev=$(findmnt -no SOURCE /boot 2>/dev/null)
boot_tune=""
[ -z "$boot_dev" ] || boot_tune=$(priv tune2fs -l "$boot_dev" 2>/dev/null)
boot_reserved=$(sed -n 's/^Reserved block count: *//p' <<<"$boot_tune" | tail -1)
boot_blocksize=$(sed -n 's/^Block size: *//p' <<<"$boot_tune" | tail -1)
fact boot_reserved_blocks "${boot_reserved:-}" num
if [ -z "${boot_reserved:-}" ] || [ -z "${boot_blocksize:-}" ]; then
	note deploy.boot_reserve "/boot's reserved block count could not be read - not measured"
elif [ "$boot_reserved" -eq 0 ]; then
	ok deploy.boot_reserve "/boot reserves nothing for root, so df tells the reboot gates the truth"
else
	warn deploy.boot_reserve "/boot holds $(( boot_reserved * boot_blocksize / 1048576 ))M back from root, so every /boot gate here under-reads by that much - 'sudo tune2fs -m 0 $boot_dev', see host/systemd/README.md"
fi

# THE RECLAIM'S DURABLE RECORD. bin/reclaim-boot-slot.sh drops the rollback
# deployment's /boot slot after a green boot, which is the step
# bin/reboot-when-staged.sh structurally cannot take because it reboots and the
# process that would take it dies with the machine.
#
# EXACTLY ONE STATE IS A FAIL HERE, AND IT IS NOT "IT REFUSED". Nearly every
# path in that script is a refusal, and most describe conditions nobody can act
# on before Sunday - so a FAIL on one would page critical for the script working
# correctly. What cannot be tolerated is the repair arm having destroyed a
# staged update and not put one back: that converts a loud condition into a
# quiet one, and the only other thing that would ever notice is
# deploy.image_digest, as a WARN, six hours later.
#
# AND "IT REFUSED" IS NOT THE SAME SENTENCE AS "IT HAD NOTHING TO DO", which is
# what this check said for the first eight days of its life. write_state() was
# the only writer in that script and it always sets boot_reclaim_at, so every
# one of its nineteen refusals was invisible and the absent key read as "has not
# had to do anything yet" - true on a quiet week, and false in exactly the state
# the script exists for. Measured: on 2026-09-06 the reboot window refused five
# times for want of a /boot slot, the reclaim was dying at its own lock on the
# 7th, and this check reported `pass` throughout while the host went 21 days
# behind a CRITICAL advisory.
#
# SIX HOURS, AND THE NUMBER IS SET BY THE CADENCE RATHER THAN BY THE HARM. The
# timer runs every thirty minutes, so six hours is twelve consecutive refusals -
# past any of the transient shapes (a backup running, an rpm-ostree transaction,
# the nightly update check) and into the structural ones. It also leaves the
# best part of a week's notice before the Sunday window this protects.
#
# THE RECORD CANNOT GO STALE, which is what makes grading it on age honest:
# bin/reclaim-boot-slot.sh clears it both on a successful reclaim and at its own
# df gate the moment /boot is found to have room. So a tag standing here means
# the condition is standing too, not that something once went wrong.
reclaim_at=$(sed -n 's/^boot_reclaim_at=//p' "$boot_state" 2>/dev/null | tail -1)
reclaim_err=$(sed -n 's/^boot_reclaim_error=//p' "$boot_state" 2>/dev/null | tail -1)
reclaim_ref=$(sed -n 's/^boot_reclaim_rollback_ref=//p' "$boot_state" 2>/dev/null | tail -1)
reclaim_freed=$(sed -n 's/^boot_reclaim_freed_mb=//p' "$boot_state" 2>/dev/null | tail -1)
reclaim_gone=$(sed -n 's/^boot_reclaim_destroyed_digest=//p' "$boot_state" 2>/dev/null | tail -1)
reclaim_back=$(sed -n 's/^boot_reclaim_restaged_digest=//p' "$boot_state" 2>/dev/null | tail -1)
reclaim_rej_at=$(sed -n 's/^boot_reclaim_refused_at=//p' "$boot_state" 2>/dev/null | tail -1)
reclaim_rej_tag=$(sed -n 's/^boot_reclaim_refused_tag=//p' "$boot_state" 2>/dev/null | tail -1)
fact boot_reclaim_at         "${reclaim_at:-}"
fact boot_reclaim_freed_mb   "${reclaim_freed:-}" num
fact boot_reclaim_rollback_ref "${reclaim_ref:-}"
fact boot_reclaim_refused_at  "${reclaim_rej_at:-}"
fact boot_reclaim_refused_tag "${reclaim_rej_tag:-}"

# OUTSTANDING MEANS NEWER THAN THE LAST SUCCESS, and the comparison is belt and
# braces rather than the mechanism: write_state() drops the refusal keys, so a
# record that is present is already after the last reclaim. It is kept because
# this reads a file five other programs write and one of them is a greenboot
# hook running as root at boot - an ordering this check should not have to
# assume.
reclaim_rej_age_h=""
if [ -n "${reclaim_rej_at:-}" ]; then
	reclaim_rej_e=$(date -d "$reclaim_rej_at" +%s 2>/dev/null) || reclaim_rej_e=""
	reclaim_ok_e=$(date -d "${reclaim_at:-@0}" +%s 2>/dev/null) || reclaim_ok_e=0
	if [ -n "${reclaim_rej_e:-}" ] && [ "$reclaim_rej_e" -ge "${reclaim_ok_e:-0}" ]; then
		reclaim_rej_age_h=$(( ( $(date +%s) - reclaim_rej_e ) / 3600 ))
	fi
fi

# THE FAIL ARM IS FIRST AND UNCONDITIONAL. A destroyed-and-not-restaged update
# can coexist with a later refusal - the repair arm's own restage_repeat is
# exactly that shape - and putting the refusal ahead of it would mask the only
# FAIL this check has behind a warning.
if [ -n "${reclaim_gone:-}" ] && [ -z "${reclaim_back:-}" ]; then
	bad deploy.boot_reclaim "the /boot reclaim destroyed a staged update at $reclaim_at and did not put one back - 'sudo rpm-ostree upgrade' re-stages it, and it does NOT happen on its own"
elif [ -n "${reclaim_rej_age_h:-}" ] && [ "$reclaim_rej_age_h" -ge 6 ]; then
	warn deploy.boot_reclaim "the /boot reclaim has been refusing for ${reclaim_rej_age_h}h ($reclaim_rej_tag, since $reclaim_rej_at) and /boot still has no room - that is $(( reclaim_rej_age_h * 2 )) consecutive refusals, so it is structural rather than something in its way. The unattended reboot window needs the slot this would free; 'journalctl --user -u home-server-boot-reclaim' carries the full sentence"
elif [ -n "${reclaim_rej_age_h:-}" ]; then
	note deploy.boot_reclaim "the /boot reclaim refused ${reclaim_rej_age_h}h ago ($reclaim_rej_tag) and /boot is still short - most refusals here clear on the next run, and this clears itself the moment /boot has room"
elif [ -z "${reclaim_at:-}" ]; then
	ok deploy.boot_reclaim "the /boot reclaim has not had to do anything yet, and has not refused"
elif [ -n "${reclaim_err:-}" ]; then
	warn deploy.boot_reclaim "the last /boot reclaim ($reclaim_at) reported: $reclaim_err"
elif [ -n "${reclaim_ref:-}" ]; then
	# NAMES THE REF AND CLAIMS NO MORE THAN THAT. The pin is measured to survive
	# the drop and the prune that follows it; whether `ostree admin deploy` on
	# it yields a bootable deployment with a correct container origin is NOT
	# measured, so this does not say "recoverable".
	ok deploy.boot_reclaim "/boot reclaim at $reclaim_at freed ${reclaim_freed:-?}M; the deployment it dropped is still on disk as $reclaim_ref"
else
	warn deploy.boot_reclaim "/boot reclaim at $reclaim_at freed ${reclaim_freed:-?}M but pinned nothing - what it dropped is reachable only from the registry"
fi

# `systemctl --user` CANNOT BE ANSWERED AS ROOT AT BOOT, which is why this one
# is guarded and deploy.update_run above is not.
if [ -z "$GREENBOOT" ]; then
	check_timer_run deploy.boot_reclaim_run "boot slot reclaim" 3600 home-server-boot-reclaim.service --user
fi

# ------------------------------------------------------------------------------
# Storage. The label matters as much as the mount: without context= every
# container start would relabel 7.3 TB, so it is set once here and nowhere else.
# ------------------------------------------------------------------------------
say storage "Storage"
mopts=$(findmnt -n -o OPTIONS /var/mnt/media 2>/dev/null)
if [ -z "$mopts" ]; then
	bad storage.media_mount "/var/mnt/media is not mounted"
elif [[ "$mopts" == *context=system_u:object_r:container_file_t:s0* ]]; then
	ok storage.media_mount "/mnt/media mounted with the container SELinux label"
else
	bad storage.media_mount "/mnt/media is mounted WITHOUT context= - containers cannot read it"
fi

# SMART drive health check
if command -v smartctl >/dev/null 2>&1; then
	for dev in /dev/sda /dev/nvme0; do
		[ -e "$dev" ] || continue
		dname=$(basename "$dev")
		s_out=$(sudo -n smartctl -j -n standby -H -A "$dev" 2>/dev/null || true)
		if [ -n "$s_out" ]; then
			s_pass=$(echo "$s_out" | jq -r '.smart_status.passed // empty' 2>/dev/null)
			if [ "$s_pass" = "true" ]; then
				ok "storage.smart_health_$dname" "SMART overall health assessment passed for $dname"
			elif [ "$s_pass" = "false" ]; then
				bad "storage.smart_health_$dname" "SMART reports $dname as FAILING"
			fi
			# Check NVMe wear ratio
			n_wear=$(echo "$s_out" | jq -r '.nvme_smart_health_information_log.percentage_used // empty' 2>/dev/null)
			if [ -n "$n_wear" ]; then
				fact "nvme_wear_percent_$dname" "$n_wear" num
				if [ "$n_wear" -gt 80 ]; then
					warn "storage.nvme_wear_$dname" "NVMe $dname endurance consumed is ${n_wear}% (>80%)"
				else
					ok "storage.nvme_wear_$dname" "NVMe $dname endurance consumed is ${n_wear}%"
				fi
			fi
		fi
	done
fi

# ------------------------------------------------------------------------------
# GPU and CDI. This is the group that does not exist anywhere else and is the
# reason this script was written.
# ------------------------------------------------------------------------------
say gpu_cdi "GPU / CDI"
gpu_count=$(nvidia-smi -L 2>/dev/null | grep -c '^GPU ' || true)
fact gpu_count "${gpu_count:-}" num
if [ "${gpu_count:-0}" -eq 2 ]; then
	ok gpu.count "2 GPUs visible to the host"
else
	bad gpu.count "nvidia-smi lists ${gpu_count:-0} GPU(s), expected 2"
fi

# EXACTLY ONE SPEC. uCore ships nvidia-cdi-refresh.{path,service}, which writes
# /run/cdi/nvidia.yaml on tmpfs and regenerates it whenever the driver changes.
# A second, persistent copy in /etc/cdi survives the update that invalidates it,
# and two files defining nvidia.com/gpu=1 with different library paths is a
# conflict the resolver rejects rather than merges.
specs=()
[ -f /etc/cdi/nvidia.yaml ] && specs+=(/etc/cdi/nvidia.yaml)
[ -f /run/cdi/nvidia.yaml ] && specs+=(/run/cdi/nvidia.yaml)
case ${#specs[@]} in
	1) ok cdi.spec_count "one CDI spec (${specs[0]})" ;;
	0) bad cdi.spec_count "no CDI spec at all - no container can get a GPU" ;;
	*) bad cdi.spec_count "TWO CDI specs (${specs[*]}) - they will conflict at the next driver change" ;;
esac

# The spec hardcodes the driver version in dozens of paths, so a spec that was
# not regenerated points at libraries the update deleted.
if [ ${#specs[@]} -gt 0 ]; then
	spec_drv=$(grep -om1 'host-driver-version=[0-9.]*' "${specs[0]}" | cut -d= -f2)
	live_drv=$(nvidia-smi --query-gpu=driver_version --format=csv,noheader 2>/dev/null | head -1)
	if [ -n "$spec_drv" ] && [ "$spec_drv" = "$live_drv" ]; then
		ok cdi.driver_match "CDI spec matches the running driver ($live_drv)"
	else
		bad cdi.driver_match "CDI spec names driver ${spec_drv:-?} but the running driver is ${live_drv:-?}"
	fi
fi

fact driver_version "${live_drv:-}"

if systemctl is-active --quiet nvidia-cdi-refresh.path 2>/dev/null; then
	ok cdi.refresh_watcher "nvidia-cdi-refresh.path is watching for driver changes"
else
	warn cdi.refresh_watcher "nvidia-cdi-refresh.path is not active - the spec will go stale on update"
fi

# ------------------------------------------------------------------------------
# Host prerequisites. Every one of these has failed silently at least once.
# ------------------------------------------------------------------------------
say host "Host prerequisites"

# Rootless Podman publishes through a userspace process that binds like any
# other daemon, so firewalld's INPUT rules apply normally - ports are closed by
# default here, which is the reverse of the Docker host.
fw_svc=$(priv firewall-cmd --list-services 2>/dev/null)
fw_prt=$(priv firewall-cmd --list-ports 2>/dev/null)
#
# COLLECTED INTO ONE FINDING rather than emitted per rule. This used to print up
# to three separate `bad`s and one collective `ok`, so the outcomes and the
# checks did not line up: there is no id that is emitted on every path when four
# calls can fire in six combinations. Naming what is missing in a single message
# says the same thing, and means host.firewalld reports exactly once whatever
# happens - including the unreadable case, which is the same question answered
# "do not know" rather than a different question.
fw_missing=""
if [ -z "$fw_svc$fw_prt" ]; then
	warn host.firewalld "could not read firewalld (needs sudo -n)"
else
	for want in http https ssh; do
		case " $fw_svc " in *" $want "*) ;; *) fw_missing="$fw_missing $want" ;; esac
	done
	case " $fw_prt " in *" 8096/tcp "*) ;; *) fw_missing="$fw_missing 8096/tcp" ;; esac
	if [ -z "$fw_missing" ]; then
		ok host.firewalld "firewalld allows http, https, ssh and 8096/tcp"
	else
		bad host.firewalld "firewalld is missing:$fw_missing - 8096/tcp means Jellyfin is unreachable on the LAN"
	fi
fi

if [ "$(loginctl show-user core -p Linger --value 2>/dev/null)" = yes ]; then
	ok host.linger "lingering enabled - the stack starts without a login"
else
	bad host.linger "lingering is OFF - the stack will not start at boot"
fi

if [ "$(getsebool container_use_devices 2>/dev/null | awk '{print $3}')" = on ]; then
	ok host.container_use_devices "container_use_devices is on - gluetun can open /dev/net/tun"
else
	bad host.container_use_devices "container_use_devices is off - the VPN cannot create its TUN device"
fi

# io is NOT delegated by default, and an undelegated controller is accepted
# silently and does nothing. The failure is silence, so it must be asserted.
if [[ "$(systemctl show user@1000.service -p DelegateControllers --value 2>/dev/null)" == *io* ]]; then
	ok host.io_delegated "the io controller is delegated - IOWeight= actually applies"
else
	bad host.io_delegated "io is NOT delegated - every IOWeight= and IOReadBandwidthMax= is inert"
fi

# UNDER --greenboot, THE UNIT RUNNING THIS CHECK IS NOT EVIDENCE ABOUT IT.
# greenboot-healthcheck.service is what execs this script in that mode, so
# counting it here is self-referential - the same trap the Boot health section
# documents about grading its own previous run, and verify.timer_enabled about
# asserting its own liveness.
#
# It is self-sustaining rather than merely untidy. A failed unit stays failed
# for the rest of the boot, so one red boot makes this FAIL for ever after,
# which makes --greenboot exit 1, which makes bin/reboot-host.sh and
# bin/reboot-when-staged.sh both refuse - blocking the reboot that is precisely
# what clears the runtime state. Only `systemctl reset-failed` escaped it, by
# hand, on 2026-08-16.
#
# Nothing is lost: whatever made greenboot fail is measured by THIS battery, in
# this same run, and is reported directly. The failed unit adds no information -
# it only carries a verdict past the point where its cause was fixed. At real
# boot time the unit is `activating` rather than `failed`, so this filter is a
# no-op there; it only affects the later gated runs, which is where it bit.
#
# awk rather than `grep -v`: set -uo pipefail is in force and a grep that
# matches nothing exits 1. ${GREENBOOT:+...} leaves skip empty in the full
# battery, where `$1 != ""` matches every real line, so that path is unchanged.
sysfailed=$(systemctl list-units --failed --no-legend --plain 2>/dev/null \
	| awk -v skip="${GREENBOOT:+greenboot-healthcheck.service}" '$1 != skip {print $1}' \
	| paste -sd' ' -)
if [ -z "$sysfailed" ]; then ok host.failed_units "no failed system units"
else bad host.failed_units "failed system units: $sysfailed"; fi

# ==============================================================================
# Everything below is the APPLICATION stack, and greenboot must not see it. A
# rollback triggered by a slow Tdarr start would be both wrong and invisible.
# ==============================================================================
if [ -z "$GREENBOOT" ]; then
	# ----------------------------------------------------------------------
	# What greenboot made of the last boot.
	# ----------------------------------------------------------------------
	# Deliberately OUTSIDE --greenboot, even though the subject is host-level:
	# this reads what the greenboot check wrote, so asserting it there would be
	# the check grading its own previous run.
	#
	# Every part of this fails quietly, which is the reason to assert it. A
	# check that has stopped running, a symlink that was never made, and a
	# rollback path that cannot fire all look exactly like a host that keeps
	# booting cleanly.
	say greenboot "Boot health"
	# Overridable so this section's own branches can be exercised without a
	# reboot. "Armed" is the claim here that fails silently, so being able to
	# test the logic that reports it is worth three variables.
	gb_etc="${HOME_SERVER_GREENBOOT_ETC:-/etc/greenboot}"
	gb_cfg="${HOME_SERVER_GRUB_CUSTOM:-/boot/grub2/custom.cfg}"
	gb_grubenv="${HOME_SERVER_GRUBENV:-/boot/grub2/grubenv}"
	# THE BINARY, NOT /etc/greenboot, IS WHAT "INSTALLED" MEANS. /etc is
	# merged forward across deployments and can be created by hand, so it
	# survives a rollback to a deployment that has no greenboot in it - and
	# would then report an armed rollback that cannot happen. /usr is part of
	# the deployment, so the binary answers the question honestly.
	gb_bin="${HOME_SERVER_GREENBOOT_BIN:-/usr/libexec/greenboot/greenboot}"

	# The loudest thing here. A red boot means a deployment was rejected, and
	# this mark is also what stops bin/reboot-when-staged.sh rebooting into the
	# same image tonight - so it is cleared by a person, not aged out.
	gb_red=$(sed -n 's/^red_boot_at=//p' "$boot_state" 2>/dev/null | tail -1)
	gb_red_csum=$(sed -n 's/^red_boot_csum=//p' "$boot_state" 2>/dev/null | tail -1)
	fact red_boot_at "${gb_red:-}"
	if [ -z "$gb_red" ]; then
		ok greenboot.red_boot "no boot has been rejected"
	else
		bad greenboot.red_boot "greenboot REJECTED a boot at $gb_red${gb_red_csum:+ (${gb_red_csum:0:12})} - unattended reboots are held until a DIFFERENT deployment is offered; clear it with 'sudo bin/clear-red-boot.sh' once understood"
	fi

	# Hoisted out of the chain below so greenboot.installed reports on both
	# branches. It used to be the first arm of an if/elif, which meant it spoke
	# only when greenboot was missing - and everything downstream of it was
	# skipped, so a host without greenboot produced one WARN and then silence
	# where seven checks should have been.
	if [ -x "$gb_bin" ]; then
		ok greenboot.installed "greenboot is installed"
	else
		warn greenboot.installed "greenboot is not installed - a bad deployment cannot roll itself back"
	fi

	if [ -d "$gb_etc/check" ]; then
		gb_dangling=$(find "$gb_etc/check" -xtype l 2>/dev/null || true)
		if [ -n "$gb_dangling" ]; then
			bad greenboot.dangling_symlinks "greenboot has dangling symlink(s) in $gb_etc/check: $(printf '%s' "$gb_dangling" | tr '\n' ' ')"
		else
			ok greenboot.dangling_symlinks "no dangling symlinks in $gb_etc/check"
		fi
	fi

	if [ ! -x "$gb_bin" ]; then
		: # nothing further to say; the WARN above is the whole finding
	elif [ ! -r "$boot_state" ]; then
		# NO VERDICT IS TWO DIFFERENT THINGS, and conflating them deadlocks.
		# If greenboot ran this boot and recorded nothing, the check is broken
		# and that is a finding. If it has not run at all - the state for the
		# whole of the boot in which greenboot was installed or enabled, since
		# that boot predates it - then there is simply nothing to report yet.
		#
		# Failing on the second one is a trap with no exit: bin/reboot-host.sh
		# refuses to reboot a host the battery calls unhealthy, and only a
		# reboot can produce the verdict whose absence made it unhealthy. Found
		# exactly that way, by the pre-flight correctly refusing.
		if [ -n "$(systemctl show greenboot-healthcheck.service -p ExecMainExitTimestamp --value 2>/dev/null)" ]; then
			bad greenboot.verdict_present "greenboot ran but recorded no verdict - is the check symlinked into /etc/greenboot/check/?"
		else
			warn greenboot.verdict_present "greenboot has not run since this boot - the next reboot is its first"
		fi
	else
		gb_result=$(sed -n 's/^greenboot_result=//p' "$boot_state" | tail -1)
		gb_at=$(sed -n 's/^greenboot_checked_at=//p' "$boot_state" | tail -1)
		gb_epoch=$(date -d "${gb_at:-@0}" +%s 2>/dev/null || echo 0)

		# Did it run THIS boot? A verdict older than the current boot means the
		# check silently stopped running, which is indistinguishable from a
		# healthy host unless the timestamps are compared. The uptime guard is
		# the same one check_timer_run uses: greenboot runs during the
		# multi-user transaction, so anything under five minutes is a race
		# against ourselves rather than a finding.
		if [ "$uptime_s" -gt 300 ] && [ "$gb_epoch" -lt "$(( $(date +%s) - uptime_s ))" ]; then
			bad greenboot.verdict "greenboot recorded no verdict for this boot (last was ${gb_at:-never}) - the check is not running"
		else
			# RED IS A FACT ABOUT THIS BOOT, AND ONLY A REBOOT REWRITES IT.
			# Left as an unconditional FAIL this is the one finding here with
			# no remedy a person can perform: greenboot.red_boot is cleared by
			# hand and clears, deploy.boot_free is fixed and clears, and this
			# one keeps firing CheckFailing at critical every 4h until the
			# machine happens to reboot - up to a week, given the Sunday
			# window. That is precisely the "send enough of them that the
			# critical ones stop being read" failure the alerting design is
			# written against, and it happened: the 2026-08-16 red boot was
			# understood and repaired on the 17th and still alerting on the
			# 18th.
			#
			# So red_boot_at is read as the ACKNOWLEDGEMENT it already is.
			# greenboot.red_boot is the actionable FAIL - it is what holds
			# unattended reboots, and it has a documented clearing procedure
			# that asks the only question worth asking. This check is the
			# descriptive half. One event, one FAIL; once a human has answered
			# it, a standing WARN in the MOTD and on the dashboard until the
			# next boot, which is all that is left to say.
			#
			# THE DOWNGRADE IS ONLY SOUND BECAUSE greenboot.red_hook EXISTS.
			# An absent red_boot_at otherwise has two readings - acknowledged,
			# or the red.d hook never ran - and they are indistinguishable from
			# this file alone. Asserting the hook is what collapses them to the
			# first. Do not soften this without that check.
			#
			# Nothing covers the tail of "acknowledged and then never rebooted"
			# here, and nothing needs to: a host that stops applying staged
			# deployments surfaces as deploy.image_digest, which OsImageStale
			# already alerts on at WARN after 6h.
			case "$gb_result" in
				green)   ok greenboot.verdict "greenboot verified this boot healthy" ;;
				red)
					if [ -n "$gb_red" ]; then
						bad greenboot.verdict "greenboot FAILED this boot's health check"
					else
						warn greenboot.verdict "greenboot FAILED this boot's health check at ${gb_at:-?}, and it has been acknowledged - the verdict is rewritten at the next boot"
					fi
					;;
				timeout) warn greenboot.verdict "greenboot's health check timed out - inconclusive, nothing was rolled back" ;;
				missing) warn greenboot.verdict "greenboot found no checkout to run - nothing was verified this boot" ;;
				*)       warn greenboot.verdict "greenboot recorded an unrecognised verdict '${gb_result:-none}'" ;;
			esac
		fi

		# ARMED IS TWO THINGS, AND EITHER MISSING IS SILENT. The check must be
		# in required.d - wanted.d only logs - AND the GRUB counter must exist,
		# because without the GRUB custom.cfg greenboot arms a boot_counter
		# that nothing counts down. Neither absence shows up anywhere else.
		if   [ -e "$gb_etc/check/required.d/40-home-server.sh" ]; then gb_dir=required
		elif [ -e "$gb_etc/check/wanted.d/40-home-server.sh" ];   then gb_dir=wanted
		else gb_dir=absent
		fi
		gb_grub=no
		[ -f "$gb_cfg" ] && gb_grub=yes

		# THE ORDERING DROP-IN, ASSERTED BY ITS EFFECT RATHER THAN ITS
		# PRESENCE. It was first shipped as a symlink into /var/home-server,
		# where PID 1 cannot read it under SELinux: `systemctl cat` printed it
		# and none of it applied. Checking that the file exists would have
		# passed throughout. Ask systemd what it actually loaded instead.
		if systemctl show greenboot-healthcheck.service -p After --value 2>/dev/null | grep -q 'firewall-stack-ports.service'; then
			ok greenboot.ordering_dropin "greenboot's ordering drop-in is loaded"
		else
			bad greenboot.ordering_dropin "greenboot's ordering drop-in is NOT loaded - the check races the units it asserts"
		fi

		# Enabled is separate from installed, and FCOS ships
		# 99-default-disable.preset - so layering greenboot leaves every one of
		# its units disabled and nothing runs at boot. Silent, and it looks
		# exactly like a host that has never had a bad deployment.
		if [ "$(systemctl is-enabled greenboot-healthcheck.service 2>/dev/null)" = enabled ]; then
			ok greenboot.unit_enabled "greenboot-healthcheck.service is enabled"
		else
			bad greenboot.unit_enabled "greenboot-healthcheck.service is not enabled - no check runs at boot"
		fi

		if [ "$gb_dir" = absent ]; then
			bad greenboot.armed "the home-server check is in neither required.d nor wanted.d - greenboot is not checking this host"
		elif [ "$gb_dir" != required ] || [ "$gb_grub" != yes ]; then
			warn greenboot.armed "greenboot is observe-only (${gb_dir}.d, GRUB counter: ${gb_grub}) - a bad deployment will NOT roll back"
		elif [ "${boot_entries:-0}" -ge 2 ]; then
			ok greenboot.armed "greenboot is armed - a failed check reverts to the other /boot entry"
		else
			# ARMED WITH NOWHERE TO GO *RIGHT NOW*, and two things were wrong
			# with how this branch used to read. The first is why softening the
			# second is affordable rather than a silencer.
			#
			# IT COUNTED DEPLOYMENTS AND CALLED THE COUNT COVER. A staged
			# deployment is not a rollback target and writes no /boot entry at
			# all, so `[staged, booted]` counted 2 and took the branch below,
			# reporting "a failed check reverts the deployment" with nothing to
			# revert to. That is the ordinary shape here for six days of every
			# week, and it was wrong in the reassuring direction on the one check
			# whose job is to say whether the safety net is there.
			#
			# AND THE STATE IT NOW MEASURES CORRECTLY IS NOT ACTIONABLE, so it is
			# a note rather than the WARN it was. The next boot that can go bad
			# is a boot into a NEW deployment, and at that moment this one is the
			# fallback - the cover arrives with the risk it covers. What is left
			# over is a red boot on an UNCHANGED deployment, which a rollback
			# cannot fix anyway: greenboot stops itself there rather than
			# looping, having exhausted the counter with no trigger set, and
			# there is no action to take. A permanent WARN for that is a rollout
			# looking like a fault.
			note greenboot.armed "greenboot is armed; ${boot_entries:-?} /boot entry, so the fallback arrives with the next deployment that boots"
		fi

		# ARMED SAYS THE CHECK RUNS. THIS SAYS THE VERDICT IS REMEMBERED, and
		# nothing asserted it until 2026-08-18. red.d is what breaks the loop
		# FCOS's own documentation names: after a rollback, nothing has told the
		# updater the image was bad, so it stages the same digest again within
		# the day. 50-record-red-boot.sh is what stops that - it writes
		# red_boot_at, bin/reboot-when-staged.sh refuses while it is there, and
		# a human clears it.
		#
		# Its absence is silent in the worst way. Every other greenboot check
		# still passes, a red boot still rolls back, and the ONLY consequence is
		# that the mark is never written - so the unattended window reboots into
		# the same rejected deployment the following Sunday, for ever, healing
		# nothing and telling no one.
		#
		# It also carries greenboot.verdict's downgrade: with this proven, an
		# absent red_boot_at means acknowledged rather than never-recorded.
		if [ -e "$gb_etc/red.d/50-record-red-boot.sh" ]; then
			ok greenboot.red_hook "the red-boot hook is installed"
		else
			bad greenboot.red_hook "50-record-red-boot.sh is NOT in $gb_etc/red.d - a rejected deployment would leave no mark and the unattended window would re-apply it"
		fi

		# WHAT GRUB WILL ACTUALLY BOOT, which is not what rpm-ostree says.
		# THIS IS THE CHECK THAT WAS MISSING ON 2026-08-18, and its absence cost
		# an OS update: bin/reboot-host.sh ran, reported PASS twice, and the host
		# came back on the deployment it started from. custom.cfg reads exactly
		# two variables -
		#
		#   if [ -n "${boot_counter}" -a "${boot_success}" = "0" ]; then
		#     if [ "${boot_counter}" = "0" -o "${boot_counter}" = "-1" ]; then
		#       set default=1                      <- the PREVIOUS deployment
		#
		# - and boot_success is set to 1 only by a green greenboot run. So a red
		# boot leaves the pair armed, and it stays armed across every repair
		# until the machine boots green ONCE. Here it survived two days: the
		# cause was fixed, red_boot_at was cleared by hand, every check passed,
		# and GRUB was still pointed at the fallback with nothing saying so.
		#
		# THE TWO MARKERS ARE SEPARATE ARMS AND ONLY ONE WAS EVER VISIBLE.
		# red_boot_at is ours and holds bin/reboot-when-staged.sh; boot_counter
		# is GRUB's and decides what boots. Clearing ours does not clear GRUB's -
		# which is the whole reason bin/clear-red-boot.sh now does both.
		#
		# boot_counter's PRESENCE is the entire condition: greenboot clears it on
		# every green boot, so finding it here means the last boot was not green
		# and the next one takes the fallback. boot_success is read only to
		# describe the state, never to decide it - it is 0 for the first seconds
		# of every boot, before greenboot runs, and a check that keyed on it
		# would fire against itself.
		#
		# FAIL is safe. This whole section is inside `if [ -z "$GREENBOOT" ]`, so
		# it never runs on the rollback path and cannot block either reboot
		# script - the trap this battery has hit three times.
		# THE EXIT CODE, NOT THE OUTPUT. An emptied grubenv lists nothing and is
		# a perfectly clean one - keying on `[ -z "$gb_env" ]` reported it as
		# "not measured", i.e. the healthiest possible state read as the
		# unknown one. Caught by the fixture that exercises this, which is the
		# whole reason the override exists.
		# AND THE FILE HAS TO EXIST, tested separately because grub2-editenv
		# exits 0 with no output on a path that is not there - so the exit code
		# alone reported a MISSING grubenv as "the next boot selects the default
		# deployment". Green, from measuring nothing. Both wrong answers here
		# were found by the fixture rather than by reading the code.
		gb_readable="" gb_env=""
		if priv test -f "$gb_grubenv" 2>/dev/null &&
		   gb_env=$(priv grub2-editenv "$gb_grubenv" list 2>/dev/null); then gb_readable=1; fi
		gb_counter=$(sed -n 's/^boot_counter=//p' <<<"$gb_env" | tail -1)
		gb_success=$(sed -n 's/^boot_success=//p' <<<"$gb_env" | tail -1)
		fact boot_counter "${gb_counter:-}"
		fact boot_success "${gb_success:-}"
		if [ -z "$gb_readable" ]; then
			note greenboot.boot_target "could not read $gb_grubenv - not measured"
		elif [ -z "$gb_counter" ]; then
			ok greenboot.boot_target "the next boot selects the default deployment"
		else
			bad greenboot.boot_target "GRUB is armed to boot the FALLBACK deployment (boot_counter=$gb_counter, boot_success=${gb_success:-unset}) - a reboot would roll back rather than apply anything; clear it with 'sudo /var/home-server/bin/clear-red-boot.sh'"
		fi
	fi

	# After the block, not inside it: gb_result is only assigned on one path, and
	# a key that appears and disappears forces a reader to guess which it is.
	fact greenboot_result "${gb_result:-}"

	# --------------------------------------------------------------------------
	# The reboot window. greenboot judges a deployment AFTER the reboot; this is
	# what decides there is one at all, so it belongs directly after greenboot's
	# verdict and before anything about containers.
	#
	# Its failure is silent by construction: if the timer stops, greenboot stays
	# armed, every container stays healthy, the battery stays green, and
	# deployments simply pile up unapplied - which is the exact failure greenboot
	# was layered to fix. Every other timer here already has this check; this one
	# was the only one without it.
	# --------------------------------------------------------------------------
	say reboot "Reboot window"

	# Initialised unconditionally: the MOTD below reads it, that block also runs
	# under --greenboot, and `set -u` is on.
	reboot_next=""
	if [ "$(systemctl --user is-enabled home-server-reboot.timer 2>/dev/null)" = enabled ]; then
		ok reboot.timer_enabled "home-server-reboot.timer enabled"
		# Computed HERE rather than in the MOTD block, because that block also
		# runs under --greenboot - as root, at boot, where there is no
		# XDG_RUNTIME_DIR and `systemctl --user` cannot answer at all.
		reboot_next=$(systemctl --user list-timers home-server-reboot.timer \
			--no-legend --no-pager 2>/dev/null | awk 'NR==1 {print $1, $2, $3, $4}')
	else
		bad reboot.timer_enabled "home-server-reboot.timer is not enabled - a staged deployment would never be applied"
	fi

	# A WEEK, not a night. The unit fires five times on a Sunday morning - and four
	# times on any other morning carrying a staged critical advisory, since
	# 2026-09-11 - and in the ordinary case declines on all of them, because nothing
	# is staged; what this asserts is that the group ran at all. The weekday window
	# can only make this fresher, never staler, so the period is unchanged. Possible only since check_timer_run
	# started deriving its staleness threshold from the period it is given.
	check_timer_run reboot.window_run "unattended reboot window" 604800 home-server-reboot.service --user

	# THE MARKER FINALLY EARNING ITS KEEP. bin/reboot-when-staged.sh writes this
	# immediately before rebooting, because afterwards there is no process left
	# to write anything - and until now nothing read it, so "the window applied
	# an update on Sunday" and "the window has not fired since March" still
	# looked identical from this side. It is also the only thing that
	# distinguishes an unattended reboot from a power cut.
	unatt=$(sed -n 's/^unattended_reboot_at=//p' "$boot_state" 2>/dev/null | tail -1)
	if [ -z "$unatt" ]; then
		ok reboot.last_applied "the reboot window has not applied a deployment yet"
	else
		unatt_epoch=$(date -d "$unatt" +%s 2>/dev/null || echo 0)
		boot_epoch=$(( $(date +%s) - uptime_s ))
		# A window rather than an equality: the mark is written seconds before
		# `systemctl reboot` and the boot that follows takes as long as it takes.
		if [ "$unatt_epoch" -le "$boot_epoch" ] && [ "$unatt_epoch" -gt "$(( boot_epoch - 600 ))" ]; then
			ok reboot.last_applied "this boot was applied by the unattended window at $unatt"
		else
			ok reboot.last_applied "the reboot window last applied a deployment at $unatt"
		fi
	fi

	# WHY THE LAST WINDOW WAS LOST, which nothing recorded until 2026-09-09.
	# bin/reboot-when-staged.sh exits 0 on every refusal by design - a timer
	# that goes red on a quiet week is a timer people stop reading - so
	# reboot.window_run above can only say the group RAN. On 2026-09-06 it ran
	# five times, refused all five for /boot space, spent the whole week's
	# window, and left the host three weeks behind a critical advisory with
	# every check on this host green. The journal had it; nothing graded the
	# journal, and it rotates.
	#
	# GRADED AGAINST THE APPLY, NOT THE CLOCK. A refusal is only a finding while
	# it is still the most recent thing that happened: a window that refused at
	# 05:06 and applied at 09:04 is a window that worked, and reading the
	# refusal alone would call that a fault for a week.
	wref_at=$(sed -n 's/^window_refused_at=//p' "$boot_state" 2>/dev/null | tail -1)
	wref_tag=$(sed -n 's/^window_refused_tag=//p' "$boot_state" 2>/dev/null | tail -1)
	if [ -z "$wref_at" ]; then
		# NAMES THE LIMIT OF WHAT IT CAN SEE. The recorder went in on 2026-09-06 and
	# the five refusals that prompted it are not in this file, so an absent key
	# means "nothing has refused since something started writing them down" and
	# not "nothing has ever refused". The distinction stops mattering once a
	# window has passed, and until then a reader deserves to know which sentence
	# they are being told - the same reason deploy.boot_reclaim now separates a
	# refusal from an absence rather than reading both as health.
	ok reboot.window_refused "no reboot window has refused a staged deployment since the refusals started being recorded"
	else
		wref_epoch=$(date -d "$wref_at" +%s 2>/dev/null || echo 0)
		wref_age_d=$(( ( $(date +%s) - wref_epoch ) / 86400 ))
		if [ "${unatt_epoch:-0}" -ge "$wref_epoch" ]; then
			ok reboot.window_refused "the last refusal ($wref_tag, $wref_at) was followed by an apply"
		elif [ "$wref_age_d" -lt 7 ]; then
			# INSIDE ONE WINDOW IS NOT YET A FINDING. Refusing is what this
			# gate is for, and the next Sunday is the ordinary remedy - so the
			# reason is worth saying and is not worth waking anybody for.
			note reboot.window_refused "the last reboot window refused: $wref_tag, ${wref_age_d}d ago - the next Sunday is the ordinary remedy"
		else
			warn reboot.window_refused "the reboot window has refused since $wref_at (${wref_age_d}d, $wref_tag) and nothing has applied since - a whole window has been lost; deploy.image_age says how far behind that has left the host"
		fi
	fi
	fact window_refused_at  "${wref_at:-}"
	fact window_refused_tag "${wref_tag:-}"

	say update "Container updates"

	# The same argument as rpm-ostreed-automatic above: a timer that has stopped
	# firing, or a run that failed, looks exactly like a week with no upstream
	# releases. There is no alerting here yet, so the MOTD is the channel - which
	# means the check has to exist rather than the failure being assumed visible.
	if [ "$(systemctl --user is-enabled podman-auto-update.timer 2>/dev/null)" = enabled ]; then
		ok update.podman_timer "podman-auto-update.timer enabled"
	else
		bad update.podman_timer "podman-auto-update.timer is not enabled - no container ever updates"
	fi
	# THE DEFERRAL IS READ BEFORE THE RUN AGE, because it is the only thing that
	# makes a stale run age legible. bin/update-when-idle.sh is an ExecCondition=
	# on podman-auto-update.service, and a skipped unit never advances
	# ExecMainExitTimestamp - so two nights of somebody watching Jellyfin at every
	# attempt looks EXACTLY like a timer that has stopped firing, which is the
	# sentence check_timer_run would print. A rollout must not look like a fault.
	#
	# The ceiling is 3 days, in bin/update-when-idle.sh, which owns it. Repeated
	# here only inside a message; if the two ever disagree the script is right.
	upd_state="${HOME_SERVER_UPDATE_STATE:-${HOME:-/var/home/core}/.cache/home-server/update-state}"
	upd_defers=$(sed -n 's/^defers=//p' "$upd_state" 2>/dev/null | tail -1)
	upd_since=$(sed -n 's/^deferring_since=//p' "$upd_state" 2>/dev/null | tail -1)
	upd_defer_at=$(sed -n 's/^last_defer_at=//p' "$upd_state" 2>/dev/null | tail -1)
	upd_ran_at=$(sed -n 's/^last_run_at=//p' "$upd_state" 2>/dev/null | tail -1)
	upd_allowed_at=$(sed -n 's/^last_allowed_at=//p' "$upd_state" 2>/dev/null | tail -1)
	upd_unknown_at=$(sed -n 's/^last_unknown_at=//p' "$upd_state" 2>/dev/null | tail -1)
	case "$upd_defers" in ''|*[!0-9]*) upd_defers=0 ;; esac
	upd_since_d=""
	if [ -n "$upd_since" ]; then
		upd_epoch=$(date -d "$upd_since" +%s 2>/dev/null)
		[ -z "${upd_epoch:-}" ] || upd_since_d=$(( ( $(date +%s) - upd_epoch ) / 86400 ))
	fi
	upd_ran_h=""
	if [ -n "$upd_ran_at" ]; then
		upd_epoch=$(date -d "$upd_ran_at" +%s 2>/dev/null)
		[ -z "${upd_epoch:-}" ] || upd_ran_h=$(( ( $(date +%s) - upd_epoch ) / 3600 ))
	fi
	upd_allowed_h=""
	if [ -n "$upd_allowed_at" ]; then
		upd_epoch=$(date -d "$upd_allowed_at" +%s 2>/dev/null)
		[ -z "${upd_epoch:-}" ] || upd_allowed_h=$(( ( $(date +%s) - upd_epoch ) / 3600 ))
	fi
	fact update_playback_defers "${upd_defers:-}" num
	fact update_playback_deferred_at "${upd_defer_at:-}"

	# A SKIPPED RUN CLEARS ExecMainExitTimestamp, IT DOES NOT MERELY FAIL TO
	# ADVANCE IT. Measured: after one ExecCondition= refusal the unit reports an
	# empty ExecMainStartTimestamp AND an empty ExecMainExitTimestamp under a
	# fresh InvocationID, on a day it had genuinely run and finished at 00:01:45.
	# So check_timer_run does not go gradually stale here - it reports "has never
	# run" and FAILs from the FIRST deferral, on a host that updated hours ago.
	#
	# That is why this branch cannot be conditioned on the run age, which was the
	# first attempt at fixing the noise below: the age is not merely old, it is
	# absent, so the condition could never fire and every deferral went straight
	# to a FAIL saying the update had never run.
	#
	# GRADED BY THE DEFERRAL INSTEAD, because the first version WARNed on a single
	# night - the gate working exactly as designed - and took summary.status with
	# it. A check that fires on normal operation is one people learn to ignore.
	# One or two nights is normal and PASSes; past that it is worth a look,
	# because the 3d ceiling should be about to end it.
	#
	# THE GATE MUST HAVE RUN RECENTLY FOR ANY OF THIS TO EXPLAIN ANYTHING. A
	# streak left behind by a gate that itself stopped running explains nothing
	# and would turn this into the silencer it exists to avoid, so a stale
	# last_run_at falls through to the helper and its blunter verdict.
	# A SUCCESSFUL RUN ERASES ITS OWN EVIDENCE, WHICH IS THE SECOND SKIP REASON AND
	# THE ONE THE ARM BELOW COULD NOT SEE. The deferral above is not the only thing
	# bin/update-when-idle.sh refuses for: once a run is allowed, it suppresses the
	# LATER ATTEMPTS OF THE SAME NIGHT for six hours, and
	# host/systemd/podman-auto-update.timer.d fires at 00:00, 01:00 and 02:00. So a
	# night that updates is a night that then skips twice - and a skip clears
	# ExecMainExitTimestamp exactly as the block above describes.
	#
	# Measured on 2026-08-24: allowed at 00:08:21, Finished at 00:09:40, then
	# "the update already ran" at 01:01:33 and again at 02:08:09. From 01:01 onward
	# check_timer_run reported the update had NEVER run, on a host that had updated
	# fifty minutes earlier. Every night that works looks like this; the check was
	# green only in the gap between the run and the first suppression.
	#
	# GRADED ON last_allowed_at, WHICH IS THE DURABLE RECORD AND WAS ALREADY BEING
	# WRITTEN - the script has recorded it all along and nothing read it. That is
	# the rule this repository already holds for every automated job: a unit that
	# exits 0 is not a record, because a reboot and now a skip both wipe it.
	#
	# IT COMES FIRST BECAUSE IT IS THE STRONGEST EVIDENCE. A fresh last_allowed_at
	# says the update ran, which answers this check outright; a stale one falls
	# through to the deferral arm, which explains WHY it has not, and then to the
	# helper's blunter verdict when nothing explains it.
	if [ -n "$upd_allowed_h" ] && [ "$upd_allowed_h" -le 26 ]; then
		ok update.podman_run "the container update ran ${upd_allowed_h}h ago - the later attempts of that night skip themselves for six hours, and a skip clears ExecMainExitTimestamp, so the unit's own timestamps say 'never run' on a night that worked"
	elif [ -n "$upd_since_d" ] && [ -n "$upd_ran_h" ] && [ "$upd_ran_h" -le 26 ]; then
		if [ "$upd_since_d" -lt 2 ]; then
			ok update.podman_run "the container update was deferred ${upd_since_d}d ago, $upd_defers attempt(s) - somebody was watching Jellyfin. A skip clears ExecMainExitTimestamp, so this is a deferral and not a stopped timer"
		else
			warn update.podman_run "the container update has been DEFERRED ${upd_since_d}d, $upd_defers attempt(s) - somebody was watching Jellyfin each time. Past 3d it updates anyway. This is a deferral, not a stopped timer"
		fi
	else
		check_timer_run update.podman_run "container update" 86400 podman-auto-update.service --user
	fi

	# The escalation not firing is the failure worth naming here. Everything else
	# this check can see is normal operation: a deferral of a night or two is the
	# gate working, and no deferral at all is the common case.
	if [ -z "$upd_since_d" ]; then
		ok update.playback_defer "no container update is being held for playback"
	elif [ "$upd_since_d" -lt 3 ]; then
		ok update.playback_defer "the container update is deferred ${upd_since_d}d of 3 for playback, $upd_defers attempt(s)"
	else
		warn update.playback_defer "the container update has been deferred ${upd_since_d}d, past the 3d ceiling that should have overridden it - the escalation in bin/update-when-idle.sh is not firing"
	fi

	# A GATE THAT CANNOT ANSWER PROCEEDS, AND MUST SAY SO. bin/update-when-idle.sh
	# updates anyway when Jellyfin cannot be asked, because failing closed would
	# let a broken media server stop all 27 containers updating. That is the right
	# direction and it is also a blind spot, so it is measured rather than left to
	# pass in silence - the same argument home_server_collector_client_unavailable
	# makes for a source that lost its endpoint and kept reporting healthy.
	if [ -z "$upd_unknown_at" ]; then
		ok update.playback_probe "the playback gate has always been able to ask Jellyfin"
	else
		upd_epoch=$(date -d "$upd_unknown_at" +%s 2>/dev/null)
		upd_unk_h=$(( ( $(date +%s) - ${upd_epoch:-0} ) / 3600 ))
		if [ -z "${upd_epoch:-}" ] || [ "$upd_unk_h" -gt 48 ]; then
			ok update.playback_probe "the playback gate last failed to reach Jellyfin at $upd_unknown_at, over 48h ago"
		else
			warn update.playback_probe "the playback gate could not reach Jellyfin at $upd_unknown_at and updated without checking - see JELLYFIN_API_KEY and the jellyfin container"
		fi
	fi

	# A FAILED ROLLBACK AND A BURPED PRUNE ARE THE SAME FINDING TODAY, and they
	# could not be further apart. update.podman_run reports "exit 125" for both:
	# for the housekeeping error above, which leaves a correctly updated stack
	# running, and for 2026-08-19, where the rollback of pocket-id.service failed
	# and there was no sign-on anywhere in the stack for nine and a half hours.
	# Two nights of the trivial one had already taught the reader what "exit 125"
	# means before the serious one arrived wearing exactly the same words.
	#
	# SCOPED TO THE LAST INVOCATION, not a time window. The unit runs nightly, so
	# a rollback three weeks ago is history rather than a finding, and grepping a
	# window would keep reporting it until the window slid past.
	#
	# Two distinct signals, and the ORDER MATTERS because the worse one is the
	# rarer one: `during rollback` is podman failing to restore the previous
	# image, which is the state that leaves a service down. The report's own
	# UPDATED column is the softer signal - a rollback that WORKED. MATCH BOTH
	# WORDS THERE: this podman writes `failed` in that column, not the `rolled
	# back` the documentation shows, and a matcher for the documented spelling
	# alone would have read the 2026-08-19 run as a clean night.
	pau_inv=$(systemctl --user show podman-auto-update.service -p InvocationID --value 2>/dev/null)
	if [ -z "$pau_inv" ]; then
		note update.rollback "podman-auto-update has no recorded invocation yet"
	else
		pau_log=$(journalctl --user "_SYSTEMD_INVOCATION_ID=$pau_inv" -o cat --no-pager 2>/dev/null)
		pau_broke=$(printf '%s\n' "$pau_log" \
			| sed -n 's/.*restarting unit \([^ ]*\) during rollback.*/\1/p' | sort -u | paste -sd' ' -)
		pau_back=$(printf '%s\n' "$pau_log" \
			| sed -nE 's/^ *([a-z0-9-]+\.service) .*(rolled back|failed)$/\1/p' | sort -u | paste -sd' ' -)
		fact update_rollback_failed "${pau_broke:-}"
		fact update_rolled_back "${pau_back:-}"
		if [ -n "$pau_broke" ]; then
			# GRADED ON WHETHER IT IS STILL TRUE, not on whether it happened.
			# This reads the LAST INVOCATION, which on a nightly timer can be
			# up to a day old - so the service it names may well have been
			# repaired since. Saying "that service is down" about a container
			# that is up is how a check stops being believed, and FAIL here
			# would also block bin/reboot-host.sh over a finished incident.
			#
			# Still reported once recovered, and deliberately: a rollback that
			# could not complete means an upstream image was published that
			# cannot run here AND that the way back was blocked, which is worth
			# knowing until the next run clears it.
			pau_down=""
			for pau_u in $pau_broke; do
				[ "$(systemctl --user is-active "$pau_u" 2>/dev/null)" = active ] \
					|| pau_down="$pau_down $pau_u"
			done
			if [ -n "$pau_down" ]; then
				bad update.rollback "the last update run COULD NOT ROLL BACK:$pau_down - still not active; restore the database from ~/.cache/home-server/pre-update-db/ or pull the newer image again, because the rollback is not the repair"
			else
				# DOES NOT SAY WHAT TONIGHT WILL DO, and an earlier draft did.
				# There are two ways this state is reached and they lead
				# opposite ways: someone went FORWARD to the newer image, in
				# which case nothing is re-offered, or the old one was repaired,
				# in which case it is. Telling them apart means asking the
				# registry, which is what update.policy_count was moved off for
				# costing three minutes a run. So state the fact and name the
				# command instead of guessing - a check that overstates is how a
				# check stops being read.
				warn update.rollback "the last update run could not roll back$( \
					printf ' %s' "$pau_broke") - active again since, so this is history rather than an outage; confirm which image won with 'podman inspect <name> --format {{.ImageName}}'"
			fi
		elif [ -n "$pau_back" ]; then
			warn update.rollback "the last update run rolled back:$( \
				printf ' %s' "$pau_back") - the new image would not go healthy, so an upstream release cannot run here"
		else
			ok update.rollback "the last update run rolled nothing back"
		fi
	fi

	# Caddy is built here, and `local` policy notices a new image without ever
	# producing one - so if this timer stops, Caddy silently stops updating while
	# every other service carries on.
	if [ "$(systemctl --user is-enabled home-server-caddy-build.timer 2>/dev/null)" = enabled ]; then
		ok update.caddy_build_timer "home-server-caddy-build.timer enabled"
	else
		bad update.caddy_build_timer "home-server-caddy-build.timer is off - Caddy will never be rebuilt"
	fi

	# ARMED IS NOT RAN, and only one of the two was ever asserted for these.
	# containers.failed_units catches a build that FAILS - it caught both of
	# these on 2026-08-18. Nothing caught a timer that quietly stops FIRING,
	# which is the same shape as every other job here and the reason
	# check_timer_run exists. A week for Caddy, whose timer is Saturday 22:00.
	check_timer_run update.caddy_build_run "Caddy image rebuild" 604800 \
		home-server-caddy-build.service --user

	# The dashboard is the second built image, and its timer carries MORE than
	# Caddy's does: this image's content comes from the checkout, so this timer
	# is also the deploy path. Without it a `git pull` that changes
	# apps/dashboard/src/ deploys nothing at all - silently, while every other
	# kind of change in the same commit takes effect on daemon-reload.
	if [ "$(systemctl --user is-enabled home-server-dashboard-build.timer 2>/dev/null)" = enabled ]; then
		ok update.dashboard_build_timer "home-server-dashboard-build.timer enabled"
		# THE ONE WHERE "HAS NOT RUN" MEANS "HAS NOT DEPLOYED". Nightly, and it
		# matters more than Caddy's: a stalled Caddy rebuild leaves a working
		# proxy on a slightly old image, while a stalled dashboard rebuild
		# leaves the committed source and the served bundle silently diverging.
		check_timer_run update.dashboard_build_run "dashboard rebuild" 86400 \
			home-server-dashboard-build.service --user
	else
		bad update.dashboard_build_timer "home-server-dashboard-build.timer is off - the dashboard will never pick up a commit"
	fi

	# Every container that can be auto-updated should be. A unit that lost its
	# policy would simply never appear here again, silently.
	#
	# LOCAL LABELS, NOT `podman auto-update --dry-run`. That command answers a
	# question this check is not asking: it contacts EVERY REGISTRY for every
	# container to work out whether a newer image exists. Measured 2026-08-18,
	# it took **three minutes** and was, on its own, essentially the entire
	# runtime of the battery - 3m02s wall against 4.2s of CPU, the rest pure
	# network wait. Hourly, that is ~500 registry round trips a day to count a
	# number that changes only when a quadlet does, and bin/reboot-host.sh runs
	# the full battery in its pre-flight, so a human waited three minutes for it
	# at exactly the moment they wanted an answer. The same objection
	# deploy.image_digest's comment already raises about ONE registry call.
	#
	# The policy is a LABEL on the container - `io.containers.autoupdate`, set
	# from AutoUpdate= in the quadlet - so it is local metadata and reads in
	# 0.055s.
	#
	# EXACT, NOT A FLOOR, because the expected set is derivable. It used to be
	# `>= 20`, which is a magic number that has to be remembered whenever a
	# service is added - and it silently tolerated up to three missing policies.
	# Both sides now come from the same authority the topology and
	# containers.units_active checks use: the unit files in stacks/.
	#
	# `-a` INCLUDES STOPPED CONTAINERS DELIBERATELY. `podman auto-update` only
	# ever saw running ones, so this check quietly read 21 instead of 23 while
	# caddy and dashboard were down - a number that moved for a reason that had
	# nothing to do with what it claims to measure. Whether a container is
	# RUNNING is containers.units_active's question, and it answers it properly.
	#
	# A MASKED QUADLET IS DELIBERATELY OFF AND IS NOT EXPECTED. Masking is how a
	# generated unit is turned off here - `disable` does nothing to one - and the
	# agent fleet's four Windmill quadlets are masked while it is off, since
	# 2026-09-29. Its container is --rm, so it is gone rather than stopped, and
	# counting its file would FAIL this on a host doing exactly what it was told.
	# containers.units_active below names the masked set, so none of it is silent.
	quadlet_masked() {
		# quadlet_masked <stacks/.../name.container|.pod>
		local b u
		b=$(basename "$1")
		case "$b" in
			*.container) u="${b%.container}.service" ;;
			*.pod)       u="${b%.pod}-pod.service" ;;
			*)           return 1 ;;
		esac
		[ "$(systemctl --user is-enabled "$u" 2>/dev/null)" = masked ]
	}
	au_expected=0
	for qf in "$repo"/stacks/*/*.container; do
		grep -q '^AutoUpdate=' "$qf" 2>/dev/null || continue
		quadlet_masked "$qf" || au_expected=$((au_expected + 1))
	done
	au_count=$(podman ps -a --filter label=io.containers.autoupdate \
		--format '{{.Names}}' 2>/dev/null | wc -l)
	if [ "${au_expected:-0}" -eq 0 ]; then
		note update.policy_count "no quadlet declares AutoUpdate= - not measured"
	elif [ "${au_count:-0}" -eq "$au_expected" ]; then
		ok update.policy_count "all $au_count containers carry an auto-update policy"
	else
		bad update.policy_count "${au_count:-0} of $au_expected containers carry an auto-update policy - a unit has lost AutoUpdate= or was never created"
	fi

	# A MAJOR VERSION ARRIVING THROUGH :latest, WHICH NOTHING COULD SEE.
	# ------------------------------------------------------------------------------
	# Jellyfin went 10.11 -> 12.0.0 overnight through its floating tag. Every
	# response SHAPE was unchanged, so it was an auth break only - and the
	# container STARTED HEALTHY, which is the whole problem: `Notify=healthy` is
	# what arms the auto-update rollback, so a major that breaks its CALLERS and
	# not itself has nothing for the rollback to act on. Three collector sources
	# 401'd, two of them guarding rather than raising, so `source_up` stayed 1
	# while their series simply stopped existing.
	#
	# Eleven images here follow a fully floating tag because their registries
	# publish no rolling major - lscr.io ships `latest` and pinned builds and
	# nothing between - so pinning is not available and DETECTION is what is
	# left. A person who knows a major landed last night can check the callers;
	# the cost of this whole class was not knowing.
	#
	# LOCAL, AND DELIBERATELY SO. `podman image inspect` reads metadata already
	# on this disk. It must never become a registry round trip: update.policy_count
	# spent three minutes a run asking every registry a local question, and
	# deploy.image_digest's ONE call is already argued for at length above.
	#
	# The label is upstream's and its spelling is nobody's to control -
	# `12.0ubu2604-ls48`, `5.2.3_v2.0.14-ls475`, `dev_2.86.01_2026_08_05T...` -
	# so only a LEADING integer is read and anything else is unlabelled rather
	# than zero. An unreadable label must not read as agreement.
	majors_state="${HOME_SERVER_IMAGE_MAJORS:-$HOME/.cache/home-server/image-majors}"
	mj_jumped="" mj_unlabelled=0 mj_seen=0 mj_new=""
	while read -r cname cimage; do
		[ -n "$cname" ] || continue
		mj_seen=$((mj_seen + 1))
		ver=$(podman image inspect "$cimage" \
			--format '{{index .Labels "org.opencontainers.image.version"}}' 2>/dev/null)
		case "$ver" in
			[0-9]*) maj=${ver%%[!0-9]*} ;;
			*)      maj="" ;;
		esac
		if [ -z "$maj" ]; then
			mj_unlabelled=$((mj_unlabelled + 1))
			continue
		fi
		mj_new="${mj_new}${cname}=${maj}"$'\n'
		was=$(sed -n "s/^${cname}=//p" "$majors_state" 2>/dev/null | tail -1)
		if [ -n "$was" ] && [ "$was" != "$maj" ]; then
			mj_jumped="${mj_jumped}${mj_jumped:+, }${cname} ${was}->${maj}"
		fi
	done <<-EOF
		$(podman ps --filter label=io.containers.autoupdate \
			--format '{{.Names}} {{.Image}}' 2>/dev/null)
	EOF

	if [ "$mj_seen" -eq 0 ]; then
		note update.image_major "no auto-updating container could be inspected - not measured"
	elif [ -n "$mj_jumped" ]; then
		# WARN, never FAIL. A major is not a fault - it is a thing to go and
		# look at - and a FAIL here would refuse the next reboot window through
		# bin/reboot-when-staged.sh's battery gate, which is the trap
		# deploy.image_digest already documents twice.
		warn update.image_major "a MAJOR version changed under a floating tag: $mj_jumped - the container can start healthy while its callers break, which is what the auto-update rollback cannot see. Check anything that speaks to it before assuming this is fine"
	elif [ "$mj_unlabelled" -gt 0 ]; then
		ok update.image_major "$((mj_seen - mj_unlabelled)) of $mj_seen images carry a readable major, unchanged since the last run"
	else
		ok update.image_major "all $mj_seen image majors unchanged since the last run"
	fi
	fact image_majors_seen       "$mj_seen"       num
	fact image_majors_unlabelled "$mj_unlabelled" num

	# RECORDED AFTER GRADING, so a jump is reported exactly once and the next
	# run compares against what is actually running now. Written whole, and this
	# file has no other writer - unlike boot-state, where rewriting it destroyed
	# twelve keys belonging to somebody else.
	if [ -n "$mj_new" ] && [ -z "${HOME_SERVER_IMAGE_MAJORS_RO:-}" ]; then
		mkdir -p "$(dirname "$majors_state")" 2>/dev/null
		printf '%s' "$mj_new" >"$majors_state.tmp" 2>/dev/null \
			&& mv "$majors_state.tmp" "$majors_state" 2>/dev/null
	fi

	# THE ONE IMAGE A PERSON HAS TO ADVANCE BY HAND.
	# ------------------------------------------------------------------------------
	# windmill-server is pinned to a floating PATCH tag because upstream
	# publishes no rolling major - `stacks/README.md` explains the shape - and
	# that README says outright: "Nothing advances the minor but a person
	# reading this row." Nothing did. Measured 2026-09-09 at 1.792 against
	# upstream's 1.807.0, fifteen releases, on the control plane the whole agent
	# fleet runs through.
	#
	# ONE CALL A DAY, NOT ONE AN HOUR, and no new timer to get there. The marker
	# below is the cache: the battery runs hourly, the answer changes weekly, and
	# update.policy_count is on record for having spent three minutes a run
	# asking registries a question it could answer locally. Not under --greenboot
	# for deploy.image_digest's reason - a rollback must never depend on DNS.
	#
	# The releases API rather than `skopeo list-tags`: upstream has published
	# 2,198 tags and only the newest RELEASE is the question being asked.
	pin_state="${HOME_SERVER_PIN_STATE:-$HOME/.cache/home-server/pin-state}"
	pin_now=$(date -u +%s)
	pin_checked=$(sed -n 's/^checked_at=//p' "$pin_state" 2>/dev/null | tail -1)
	pin_latest=$(sed -n 's/^windmill_latest=//p' "$pin_state" 2>/dev/null | tail -1)
	if [ -z "$GREENBOOT" ] \
		&& [ "$(( pin_now - ${pin_checked:-0} ))" -ge 72000 ]; then
		fresh=$(timeout 20 curl -sS --max-time 20 \
			https://api.github.com/repos/windmill-labs/windmill/releases/latest \
			2>/dev/null | jq -r '.tag_name // empty' 2>/dev/null)
		fresh=${fresh#v}
		# ONLY AN EXPLICIT ANSWER COUNTS - the same rule as the off-site delete
		# probe and deploy.image_digest. A rate limit, a DNS blip or an API
		# change must leave yesterday's answer in place, never overwrite it with
		# an empty one that would read as "nothing has been released".
		if [ -n "$fresh" ]; then
			pin_latest="$fresh"
			mkdir -p "$(dirname "$pin_state")" 2>/dev/null
			{ echo "windmill_latest=$pin_latest"; echo "checked_at=$pin_now"; } \
				>"$pin_state.tmp" 2>/dev/null && mv "$pin_state.tmp" "$pin_state" 2>/dev/null
		fi
	fi
	pin_have=$(sed -n 's/^Image=.*windmill:\(.*\)$/\1/p' \
		"$repo"/stacks/infra/windmill-server.container 2>/dev/null | tail -1)
	# Minor number only. The patch floats by design and the major has been 1 for
	# the life of the project, so the minor is the whole signal.
	pin_have_n=$(printf '%s' "${pin_have:-}" | cut -d. -f2)
	pin_latest_n=$(printf '%s' "${pin_latest:-}" | cut -d. -f2)
	case "${pin_have_n:-x}${pin_latest_n:-x}" in
		*[!0-9]*) pin_behind="" ;;
		*)        pin_behind=$(( pin_latest_n - pin_have_n )) ;;
	esac
	pin_fleet_off=""
	case "$(systemctl --user is-enabled home-server-conduct.service 2>/dev/null)" in
		enabled|enabled-runtime) ;;
		*) pin_fleet_off=1 ;;
	esac
	if [ -z "${pin_latest:-}" ] || [ -z "${pin_behind:-}" ]; then
		note update.pin_lag "the published windmill release could not be resolved - not measured"
	elif [ "$pin_behind" -gt 10 ] && [ -n "$pin_fleet_off" ]; then
		# NOT A WARN WHILE THE THING IT PINS IS MASKED. The fleet has been off
		# on purpose since 2026-09-29 and the four Windmill quadlets with it, so
		# a bump made now runs its schema migration unobserved on the day the
		# fleet comes back - the opposite of what this check is for. The same
		# predicate the Agents section downgrades on, asked here because that
		# section is a thousand lines further down. The bump is a step in
		# host/systemd/README.md's "AND BACK ON", where it can be watched.
		note update.pin_lag "fleet off: windmill is pinned at ${pin_have} and upstream is at ${pin_latest} - ${pin_behind} releases behind. Nothing runs it while the fleet is off; bump the pin as part of turning the fleet back on, see host/systemd/README.md"
	elif [ "$pin_behind" -le 10 ]; then
		ok update.pin_lag "windmill pinned at ${pin_have}, upstream ${pin_latest} - ${pin_behind} release(s) behind"
	else
		# TEN, DERIVED: windmill ships roughly a minor a week, so ten is about a
		# quarter unattended - past which the changelog stops being readable in
		# one sitting and the bump stops being a bump.
		warn update.pin_lag "windmill is pinned at ${pin_have} and upstream is at ${pin_latest} - ${pin_behind} releases behind, and nothing advances this but a person. It is three files and one number; a half-done bump is two binaries against one schema, so bin/lint-repo.sh asserts they agree"
	fi
	fact pin_windmill_behind "${pin_behind:-}" num

	# ------------------------------------------------------------------------------
	say backup "Backups"
	# ------------------------------------------------------------------------------
	# config/ is the only thing here that cannot be rebuilt from git, and until
	# 2026-08-14 the backup ran on the workstation by hand - so a fortnight away
	# was a fortnight with no backups, and nothing said so. It now runs here
	# nightly, which means the failure mode moved rather than disappearing: a
	# timer that stopped firing, or an off-site key that stopped working, looks
	# exactly like everything being fine.
	#
	# bin/backup-server.sh writes the marker below after each leg. Reading the
	# repositories directly would be better, except the off-site one is a network
	# call with credentials, and this runs every hour.
	if [ "$(systemctl --user is-enabled home-server-backup.timer 2>/dev/null)" = enabled ]; then
		ok backup.timer_enabled "home-server-backup.timer enabled"
	else
		bad backup.timer_enabled "home-server-backup.timer is not enabled - config/ is not being backed up"
	fi
	check_timer_run backup.run "backup" 86400 home-server-backup.service --user

	# Same ${HOME:-} guard as line 42. This branch only runs as `core`, where
	# HOME is always set, but an unbound expansion aborts the whole script
	# under `set -u` and that is too sharp an edge to leave lying around.
	backup_state="${HOME:-/root}/.cache/home-server/backup-state"
	# <id> <label> <key> <max-hours> <severity> [hint]
	#
	# THE HINT IS WHAT A READER DOES NEXT, and it differs by caller in a way the
	# label cannot carry. Most of these legs are fixed by looking at the job that
	# writes the marker; the two server-side restore verifications are fixed by
	# starting a unit, and on a fresh host "has EVER been recorded" means the
	# one-time start in host/systemd/README.md was skipped rather than that
	# anything is broken. Appended to both the absent and the stale message, so
	# the sentence is the same wherever it is read from. Optional, so every
	# existing caller is unchanged.
	check_backup_age() {
		local id="$1" label="$2" key="$3" max="$4" sev="$5" hint="${6:-}" at age
		at=$(sed -n "s/^${key}=//p" "$backup_state" 2>/dev/null | tail -1)
		fact "backup_$key" "${at:-}"
		if [ -z "$at" ]; then
			# Same argument as check_timer_run: on a host that has just been
			# rebuilt this is true and uninteresting, and a finding nobody can
			# act on is how someone learns to ignore this whole block.
			if [ "$uptime_s" -lt 86400 ]; then
				ok "$id" "no $label recorded yet (up $((uptime_s / 60))m) - not yet due"
			elif [ "$sev" = warn ]; then
				# HONOUR THE DECLARED SEVERITY HERE TOO. This used to be an
				# unconditional `bad`, which overrode a caller that had
				# explicitly chosen WARN - on the one path with the LEAST
				# information, where all that is known is that a marker is
				# absent. That is how a workstation-side retention job came to
				# block an OS reboot: backup.offsite_prune_age is declared
				# warn, reported fail, and bin/reboot-host.sh gated the whole
				# battery.
				#
				# BRANCHED RATHER THAN `"$sev" "$id"`, which is the tidier
				# spelling and would be wrong: bin/lint-repo.sh counts ids
				# preceded by a LITERAL ok|bad|warn|note, so the variable form
				# silently drops both callers from lint's coverage. Same lesson
				# as the boot_free branches above.
				warn "$id" "no $label has EVER been recorded${hint}"
			else
				bad "$id" "no $label has EVER been recorded${hint}"
			fi
			return
		fi
		age=$(( ( $(date +%s) - $(date -d "$at" +%s) ) / 3600 ))
		if [ "$age" -le "$max" ]; then
			ok "$id" "$label ${age}h ago"
		else
			"$sev" "$id" "the $label is ${age}h old (limit ${max}h)${hint}"
		fi
	}
	# The local copy is on the same disk as config/, so it is the weaker of the
	# two: it covers a bad change, not a dead disk. The off-site one is the copy
	# that survives nvme0n1, which is why its ceiling is tight as well.
	check_backup_age backup.local_age           "local backup"    local_at   48 bad
	check_backup_age backup.offsite_age         "off-site backup" offsite_at 72 bad
	# The server's key cannot delete, deliberately - so nothing here prunes the
	# off-site repository and it grows until the workstation runs
	# bin/backup-offsite.sh. Slow, but unbounded if nobody ever does.
	check_backup_age backup.offsite_prune_age   "off-site prune" offsite_pruned_at 720 warn
	# "Cannot delete" is the whole reason the server is allowed to hold a backup
	# credential at all, and it is enforced by an ABSENCE - nothing grants delete
	# outside locks/, so there is no Deny statement to eyeball and a policy that
	# has silently widened looks exactly like one that works. It also lives
	# outside this repository, in Scaleway's bucket and IAM policies, where a
	# console edit or a key rotation can change it with nothing here noticing.
	# backup-server.sh therefore re-proves it nightly and writes this marker only
	# on a confirmed refusal; 48h matches the local ceiling, so one unreachable
	# night is tolerated and a real drift surfaces on the second.
	check_backup_age backup.offsite_delete_denial "off-site delete denial" offsite_policy_ok_at 48 bad
	# The metrics store is captured by its own admin API rather than by the file
	# copy, and that step is deliberately non-fatal - losing metrics history must
	# never abort the run carrying the *arr databases and Caddy's private keys.
	# WARN rather than FAIL for the same reason: a stopped Prometheus would
	# otherwise block the unattended reboot window, and a reboot does not fix it.
	# Without this the step could stop working and nothing would ever say so.
	check_backup_age backup.tsdb_snapshot_age   "metrics snapshot" tsdb_snapshot_at 48 warn
	# THE RESTORE POINT THE ROLLBACK CANNOT PROVIDE. podman auto-update restores
	# the image and cannot un-migrate the database, so bin/pre-update-snapshot.sh
	# runs as ExecStartPre= on podman-auto-update.service at ~00:00 - 21 hours
	# newer than the 03:00 backup, which is the gap Pocket ID fell through on
	# 2026-08-18.
	#
	# WARN, not FAIL, and 48h to match the updater's own ceiling. Two different
	# things make this marker go stale and only one of them is this check's
	# business: if the UPDATER stopped running, update.podman_run already says so
	# and says it better, and a second FAIL adds nothing but a blocked reboot. The
	# case this exists for is the quiet one - the updater running normally while
	# the drop-in is no longer wired, which happens on a rebuilt host where
	# host/systemd/README.md's symlink loop was not re-run. Then the protection is
	# gone and everything else still reads green.
	check_backup_age backup.pre_update_age      "pre-update database snapshot" pre_update_db_at 48 warn

	# THE ONE DATABASE THAT IS NOT A FILE IN config/. windmill-db is Postgres, so
	# it is excluded from the copy and dumped by pg_dumpall instead - and the dump
	# has the property none of the others do: it survives its own obsolescence. The
	# shadow tree is never deleted and the backup's `protect` filter keeps last
	# night's staged copy, so a stopped database leaves a dump that is
	# re-snapshotted nightly and looks current for ever. bin/verify-restore.sh
	# proves the dump EXISTS and is whole; only this marker proves one was taken.
	#
	# GUARDED ON THE CONTAINER RUNNING, which is not decoration. check_backup_age
	# honours the declared severity on its no-marker-ever path, so without the
	# guard a deliberately stopped fleet warns for ever - and a stopped windmill-db
	# is containers.units_active's finding, which says it better and says it once.
	#
	# 48h, matching the two above: the dump runs twice a night, at 03:00 with the
	# backup and at ~00:00 ahead of the container update, so one missed run is
	# slack rather than a signal.
	if podman ps --format '{{.Names}}' 2>/dev/null | grep -qx windmill-db; then
		check_backup_age backup.windmill_dump_age "Windmill cluster dump" windmill_dump_at 48 warn
	else
		# Empty, so it becomes JSON null - "not measured" stays distinct from a zero
		# that a dashboard would draw as 1970.
		fact backup_windmill_dump_at ""
		note backup.windmill_dump_age "windmill-db is not running, so no cluster dump is expected"
	fi

	# A BACKUP IS NOT PROVEN UNTIL IT HAS BEEN RESTORED, which this repository has
	# said in prose since the backups were built and never once measured. Every
	# leg above records that it RAN; none of them records that what it produced can
	# be read back, and bin/verify-restore.sh - the script that answers exactly
	# that - wrote nothing at all until 2026-08-19. "Nobody has run this since
	# March" and "this ran last night" were indistinguishable.
	#
	# WARN AND NOT FAIL, for the reason the whole backup block already gives:
	# bin/reboot-host.sh refuses to act on a host this battery calls unhealthy,
	# and a restore verification that is overdue is not fixed by a reboot.
	#
	# FOUR KEYS, FOUR CEILINGS, AND THE KEYS MUST NOT BE SHARED. A single marker
	# would let a cheap automated run stand in for a copy nobody has tested, so
	# every repository kind bin/verify-restore.sh knows about writes its own:
	#
	#   server          the server's OWN nightly repository, /var/backups. Weekly,
	#                   from home-server-verify-restore.timer.
	#   server_offsite  the off-site copy, read from here. Monthly.
	#   offsite         the off-site copy, read from the WORKSTATION - the drill
	#                   that proves it is reachable without this machine.
	#   local           the workstation's THIRD copy at ~/backups.
	#
	# THE TWO WORKSTATION CEILINGS ARE LONG BECAUSE A PERSON HAS TO BE HOME; the
	# two server ones are two periods of their timer, matching the 48h the nightly
	# legs above use for the same reason. The off-site drill's ceiling is the
	# longest of the four and it is the most important of them, not the least -
	# it pulls data back across the network and costs egress.
	#
	# `server` EXISTED FOR A MONTH BEFORE ANYTHING VERIFIED IT. The server's own
	# repository is the copy an ordinary restore would use, written nightly by
	# automation, and it was the one copy with no verification and no marker -
	# because `--repo local` names the workstation's third copy, which reads like
	# it means this one. See docs/known-state.md.
	check_backup_age backup.restore_server_age  "server restore verification" \
		restore_verified_server_at  336 warn \
		" - home-server-verify-restore.timer writes it weekly; if it has never run at all, the one-time start in host/systemd/README.md was skipped"
	check_backup_age backup.restore_synthetic_server_age "synthetic restore verification" \
		restore_synthetic_verified_server_at 336 warn \
		" - home-server-verify-restore.timer writes it weekly with --synthetic; run bin/verify-restore.sh --repo server --synthetic"
	check_backup_age backup.restore_server_offsite_age "off-site restore verification from the server" \
		restore_verified_server_offsite_at 1440 warn \
		" - home-server-verify-restore-offsite.timer writes it monthly; if it has never run at all, the one-time start in host/systemd/README.md was skipped"
	check_backup_age backup.restore_local_age   "local restore verification" \
		restore_verified_local_at   720 warn
	check_backup_age backup.restore_offsite_age "off-site restore verification" \
		restore_verified_offsite_at 2160 warn

	# ------------------------------------------------------------------------------
	say checkout "Checkout"
	# ------------------------------------------------------------------------------
	# Containers update themselves nightly and the OS stages itself nightly, but
	# the unit definitions only move when a human types `git pull` - so this is
	# the one part of the system with no automation and no feedback. The remote
	# has drifted from git before, and an edit made over ssh is invisible until
	# the next pull refuses with "local changes would be overwritten".
	# DERIVED, not a literal. Every other script here computes its root from
	# BASH_SOURCE; this one hardcoded the path, so it checked "is the checkout
	# at /var/<name> clean" rather than "is the checkout I am part of clean".
	# Those are the same sentence right up until the tree moves, which is
	# exactly when you want the answer to be about the tree that moved.
	dirty=$(git -C "$repo" status --porcelain 2>/dev/null)
	fact checkout_clean "$([ -z "$dirty" ] && echo true || echo false)" bool
	if [ -z "$dirty" ]; then
		ok checkout.clean "checkout is clean"
	else
		bad checkout.clean "LOCAL CHANGES on the server: $(echo "$dirty" | awk '{print $2}' | tr '\n' ' ')"
	fi

	# ls-remote rather than fetch: it writes nothing into .git, so this script
	# stays read-only apart from the MOTD. The cost is that it cannot tell ahead
	# from behind - only that the two differ, which is the thing worth saying.
	local_head=$(git -C "$repo" rev-parse HEAD 2>/dev/null)
	remote_head=$(git -C "$repo" ls-remote origin HEAD 2>/dev/null | awk '{print $1}')
	if [ -z "$remote_head" ]; then
		note checkout.matches_origin "could not reach origin - not a health problem"
	elif [ "$local_head" = "$remote_head" ]; then
		ok checkout.matches_origin "checkout matches origin"
	else
		warn checkout.matches_origin "checkout is not at origin (local ${local_head:0:7}, origin ${remote_head:0:7})"
	fi

	# THE ONE PIECE OF REAL CONFIGURATION GIT DOES NOT ACTUALLY OWN.
	# apps/tdarr/flows/ is "a record, not a deployment": Tdarr has no
	# import-from-disk mechanism, so the flow that decides what happens to every
	# file in the library lives in its SQLite database and is edited in a GUI.
	# The export is tracked so a flow can be reviewed and diffed at all - but
	# nothing re-exported it, so "re-export after any edit" was a thing to
	# remember rather than a thing enforced, and the copy in git could become
	# fiction with no signal anywhere.
	#
	# THIS BELONGS HERE RATHER THAN IN bin/lint-repo.sh, and that is not
	# arbitrary. The linter runs on the workstation and Tdarr runs on the
	# server, so a leg there would have to skip when it cannot reach Tdarr -
	# which is exactly the shellcheck failure this repository already has a
	# name for: a check that silently does nothing looks identical to one that
	# passes. Section `checkout` because the question is the same one this
	# section already asks - has reality drifted from what git says.
	#
	# THE COLLECTION IS FlowsJSONDB. The singular FlowJSONDB answers 200 with an
	# EMPTY BODY, so a wrong name reads as "no flows" rather than as an error -
	# the same shape as the VariablesJSONDB note in docs/media-pipeline.md.
	#
	# NORMALISED BEFORE COMPARING, because the editor's export and the database
	# genuinely differ in ways that mean nothing: every edge in the export
	# carries `animated` and `type: smoothstep` which the database omits, and
	# node positions move whenever anyone drags a box. Comparing raw would fire
	# on cosmetics for ever and teach everyone to ignore it.
	#
	# ONLY FLOWS TRACKED IN GIT ARE COMPARED. The database also holds the
	# five-part destructive community flow, deliberately retained as a rollback,
	# and an unreferenced "Flow 0" - none of which git claims to own.
	tdarr_drift="" tdarr_missing="" tdarr_checked=0
	if podman ps --format '{{.Names}}' 2>/dev/null | grep -qx tdarr-server; then
		flows_json=$(podman exec tdarr-server curl -sf -X POST \
			-H 'Content-Type: application/json' \
			-d '{"data":{"collection":"FlowsJSONDB","mode":"getAll"}}' \
			http://localhost:8266/api/v2/cruddb 2>/dev/null)
		if printf '%s' "$flows_json" | jq -e 'type == "array" and length > 0' >/dev/null 2>&1; then
			for ff in "$repo"/apps/tdarr/flows/*.json; do
				[ -e "$ff" ] || continue
				tdarr_checked=$((tdarr_checked + 1))
				fid=$(jq -r '._id // "?"' "$ff" 2>/dev/null)
				if ! printf '%s' "$flows_json" | jq -e --slurpfile t "$ff" '
						def norm: {
							name, priority,
							plugins: [ (.flowPlugins // [])[] | del(.position) ],
							edges:   [ (.flowEdges   // [])[] | del(.animated, .type) ]
						};
						($t[0]) as $tracked
						| (map(select(._id == $tracked._id)) | first) as $running
						| ($running != null) and (($running | norm) == ($tracked | norm))
					' >/dev/null 2>&1; then
					if printf '%s' "$flows_json" | jq -e --arg i "$fid" 'any(._id == $i)' >/dev/null 2>&1; then
						tdarr_drift="$tdarr_drift $fid"
					else
						tdarr_missing="$tdarr_missing $fid"
					fi
				fi
			done
		fi
	fi
	fact tdarr_flows_checked "$tdarr_checked" num
	if [ "$tdarr_checked" -eq 0 ]; then
		# BEST-EFFORT, LIKE promote-transcoded.py's Tdarr call. If Tdarr is down
		# or the API changed, this must say "not measured" - reporting "no
		# drift" because nothing could be read is the failure this check exists
		# to prevent, wearing a different hat.
		note checkout.tdarr_flows "Tdarr flows not compared - tdarr-server unreachable or returned nothing"
	elif [ -z "$tdarr_drift" ] && [ -z "$tdarr_missing" ]; then
		ok checkout.tdarr_flows "$tdarr_checked tracked Tdarr flow(s) match the running database"
	else
		warn checkout.tdarr_flows "Tdarr flow(s) differ from apps/tdarr/flows/:${tdarr_drift}${tdarr_missing:+ (absent from Tdarr:$tdarr_missing)} - re-export from the flow editor, or the copy in git is fiction"
	fi

	say secrets "Secrets"
	# ------------------------------------------------------------------------------
	# THE ONE THING HERE THAT CANNOT BE REGENERATED. Everything else on this host
	# rebuilds from git or from a backup; the age private keys do not, and without
	# them secrets/env.sops.env is a public file full of ciphertext. Step 11 of
	# host/RUNBOOK.md is "the age key - nothing works before this", and until
	# 2026-08-19 nothing ever confirmed that this machine's key still worked.
	#
	# ASSERTED BY DECRYPTING, not by looking at the recipient list. bin/lint-repo.sh
	# already compares the recipients named in .sops.yaml against those on the file,
	# which is the drift a diff can show. This is the other half and the one a text
	# comparison cannot reach: whether the private key on THIS machine still opens
	# it. A key file that was truncated, chowned, or restored from the wrong backup
	# passes every list comparison ever written.
	#
	# The plaintext goes to /dev/null and is never held, printed, or written. Same
	# argument as the off-site delete probe: prove the property, keep nothing.
	sops_src="$repo/secrets/env.sops.env"
	if [ ! -f "$sops_src" ]; then
		note secrets.decryptable "no secrets/env.sops.env in the checkout"
	elif ! command -v sops >/dev/null 2>&1; then
		# PATH is set at the top of this script, so this is a genuinely absent
		# binary rather than the non-interactive-ssh trap render-env.sh documents.
		warn secrets.decryptable "sops is not installed - the encrypted secrets cannot be verified OR rendered"
	elif sops --decrypt --input-type dotenv --output-type dotenv "$sops_src" >/dev/null 2>&1; then
		ok secrets.decryptable "this host's age key still decrypts secrets/env.sops.env"
	else
		bad secrets.decryptable "this host CANNOT decrypt secrets/env.sops.env - ./bin/render-env.sh will fail and .env cannot be regenerated; check ~/.config/sops/age/keys.txt against .sops.yaml"
	fi

	# RENDERED, NOT EDITED - and a `git pull` that changes the encrypted source
	# does not re-render anything. The deploy for a secrets change is three steps
	# and the middle one is easy to skip, so the stack keeps running happily on the
	# previous credential until something restarts and cannot authenticate.
	# Comparing mtimes catches exactly that window and nothing else.
	if [ ! -f "$sops_src" ] || [ ! -f "$repo/.env" ]; then
		note secrets.env_current "no rendered .env to compare"
	elif [ "$repo/.env" -nt "$sops_src" ]; then
		ok secrets.env_current ".env is newer than the encrypted source"
	else
		bad secrets.env_current "secrets/env.sops.env is NEWER than .env - a secrets change was pulled and never rendered; run ./bin/render-env.sh then restart the affected units"
	fi

	# WHAT THE ROUND BROWSER PUBLISHES, MEASURED RATHER THAN TRUSTED.
	#
	# bin/collect-metrics.py renders one document per round into the directory
	# the dashboard bind-mounts read-only: the events, the approval card, and
	# the phase transcripts. Its INPUT is 0600 on this host precisely because
	# "if a run ever prints its environment, the runner's token lands here
	# durably" - so the output being readable rests entirely on a redaction
	# pass, and reading that pass's source is not evidence that it ran.
	#
	# IT NAMES THE VARIABLE AND NEVER THE VALUE. status.json is itself served to
	# the dashboard, so a check quoting the secret it found would publish it a
	# second time while reporting the first.
	#
	# NO CREDENTIAL WAS IN THE CORPUS WHEN THIS SHIPPED - measured over all 73
	# phase logs, the only .env values appearing anywhere were DOMAIN, a cache
	# path, a URL and a repo slug. So this is not repairing a live leak; it is
	# what fires the day a phase prints its environment, which is the day nobody
	# is looking. Proved to fail first by planting a real token into a scratch
	# document: it named GITHUB_PR_READ_TOKEN, and went quiet when the plant was
	# removed.
	#
	# A FAIL RATHER THAN A WARN, and here rather than in Agents, where the
	# charter is WARN-or-NOTE. The file is already being served; there is no
	# version of this worth deferring.
	# A VALUE THIS REPOSITORY ALREADY PUBLISHES IS NOT A SECRET, AND THIS FIRED
	# ON ONE FOR A DAY. Every .env pair of twelve characters or more was treated
	# as a credential, so `AGENTS_REPO_SLUG` FAILed the check permanently -
	# and .env.sample carries that variable, in this public repository, under a
	# comment reading "NOT A SECRET, and it is in secrets/env.sops.env only
	# because that is where .env is rendered from".
	#
	# REDACTING IT WOULD HAVE BEEN THE WRONG FIX. The slug is in every pull
	# request URL the board already renders as a link, and in the approval card's
	# own first line; a redaction pass that removed it would break the link and
	# hide something the same page shows two panels away.
	#
	# SO THE EXEMPTION IS DERIVED RATHER THAN LISTED. A value is skipped only
	# when .env.sample carries it IDENTICALLY - which means this repository has
	# already committed it to a public remote, and there is nothing left for this
	# check to protect. No second list to maintain, and exempting one is a
	# deliberate act with an obvious meaning: publish the value in the file whose
	# whole job is documenting the variable.
	#
	# IT FAILS SAFE. .env.sample carries a placeholder or an empty value for
	# everything else - DOMAIN is `DOMAIN=` there - so every real credential is
	# still compared, and a variable whose sample value merely LOOKS similar does
	# not match, because the test is equality and not a prefix.
	rdoc_dir="${DOCKER_VOLUME_CACHE:-/var/home-server/cache}/dashboard"
	rdoc_n=$(find "$rdoc_dir" -maxdepth 1 -name 'round-*.json' -type f 2>/dev/null | wc -l)
	rdoc_sample="$repo/.env.sample"
	[ -f "$rdoc_sample" ] || rdoc_sample=/dev/null
	if [ ! -f "$repo/.env" ]; then
		note secrets.rendered_documents "no .env, so what the render should have hidden cannot be known"
	elif [ "${rdoc_n:-0}" -eq 0 ]; then
		note secrets.rendered_documents "no rendered round documents to check"
	else
		rdoc_leaked=$(awk -F= '
			# The first file is .env.sample: what this repository publishes.
			FNR == NR {
				if ($0 ~ /^[A-Za-z_][A-Za-z0-9_]*=/) {
					k = substr($0, 1, index($0, "=") - 1)
					v = substr($0, index($0, "=") + 1)
					gsub(/^"|"$/, "", v)
					if (v != "") published[k] = v
				}
				next
			}
			/^[A-Za-z_][A-Za-z0-9_]*=/ {
				k = substr($0, 1, index($0, "=") - 1)
				v = substr($0, index($0, "=") + 1)
				gsub(/^"|"$/, "", v)
				if (length(v) >= 12 && published[k] != v) print k "\t" v
			}' "$rdoc_sample" "$repo/.env" 2>/dev/null |
			while IFS="$(printf '\t')" read -r rdoc_k rdoc_v; do
				[ -n "$rdoc_v" ] || continue
				if grep -R -F -q -- "$rdoc_v" "$rdoc_dir"/round-*.json 2>/dev/null; then
					printf '%s ' "$rdoc_k"
				fi
			done)
		rdoc_leaked=${rdoc_leaked% }
		if [ -n "$rdoc_leaked" ]; then
			bad secrets.rendered_documents "a rendered round document contains the value of: $rdoc_leaked - these files are served to the browser, so the redaction pass in bin/collect-metrics.py is not covering what reaches it. Names only here on purpose: status.json is itself readable by the dashboard"
		else
			# THE EXEMPTED COUNT IS PRINTED, because a check that quietly stops
			# looking at something is one nobody can audit. Names, never values -
			# the same rule the FAIL arm follows and for the same reason.
			rdoc_pub=$(awk -F= 'FNR == NR { if ($0 ~ /^[A-Za-z_][A-Za-z0-9_]*=/) { k = substr($0, 1, index($0, "=") - 1); v = substr($0, index($0, "=") + 1); gsub(/^"|"$/, "", v); if (v != "") published[k] = v } next } /^[A-Za-z_][A-Za-z0-9_]*=/ { k = substr($0, 1, index($0, "=") - 1); v = substr($0, index($0, "=") + 1); gsub(/^"|"$/, "", v); if (length(v) >= 12 && published[k] == v) print k }' "$rdoc_sample" "$repo/.env" 2>/dev/null | paste -sd" " -)
			ok secrets.rendered_documents "$rdoc_n round document(s) served, and no .env value survives into any of them${rdoc_pub:+ (not checked, because .env.sample publishes the same value: $rdoc_pub)}"
		fi
	fi

	say containers "Containers"

	userfailed=$(systemctl --user list-units --failed --no-legend --plain 2>/dev/null | awk '{print $1}' | paste -sd' ' -)
	if [ -z "$userfailed" ]; then ok containers.failed_units "no failed user units"
	else bad containers.failed_units "failed user units: $userfailed"; fi

	# THE CONDITION THAT USED TO REPORT ITSELF THREE SCRIPTS AWAY, as
	# "podman-auto-update.service failed" - which is worse than silence, because
	# it names the one thing that was working. The chain, found on 2026-08-18:
	#
	#   a .build unit interrupted mid-run leaves a buildah working container in
	#   storage -> it holds the build-cache layer it was made from, so that image
	#   is dangling AND in use -> `podman image prune -f` exits 125 on it ->
	#   podman ships that prune as ExecStartPost= on podman-auto-update.service,
	#   so the unit is marked failed every night while `podman auto-update`
	#   itself exits 0 and every container updates correctly.
	#
	# Seven of them had accumulated across two occasions, holding 2.1 GB of
	# dangling images and blocking 12.1 GB of reclaim. Nothing measured any of
	# it. host/systemd/podman-auto-update.service.d/ now makes that prune
	# non-fatal, which is only defensible because this check reports the real
	# condition - so do not remove one without the other.
	#
	# WARN rather than FAIL: it is reclaimable disk, not a health problem, and a
	# fourth critical alert for housekeeping is the failure this whole change is
	# about. Buildah leftovers report their status as exactly `Storage`; a real
	# container reports `Up ...` or `Exited ...`, so the two cannot be confused.
	orphans=$(podman ps -a --external --format '{{.Status}} {{.Names}}' 2>/dev/null \
		| awk '$1 == "Storage" {print $2}' | paste -sd' ' -)
	if [ -z "$orphans" ]; then
		ok containers.storage_orphans "no leftover build containers in storage"
	else
		warn containers.storage_orphans "leftover build container(s) in storage: $orphans - they hold dangling images, so the nightly 'podman image prune -f' cannot reclaim; clear with 'podman rm --storage <name>'"
	fi

	# ORPHANED VOLUMES, WHICH THE CHECK ABOVE STRUCTURALLY CANNOT SEE.
	# --------------------------------------------------------------------------
	# containers.storage_orphans counts leftover BUILD CONTAINERS. This counts
	# anonymous VOLUMES nothing references, which is a different subject with a
	# different remedy - and it was completely unmeasured until 2026-09-09, when
	# 332 of 340 volumes turned out to be orphaned, holding 9,227 MB and growing
	# since the migration on 2026-08-12.
	#
	# THE NIGHTLY RECLAIM CANNOT REACH THEM AND THAT IS THE POINT. The
	# ExecStartPost= on podman-auto-update.service is `podman image prune -f`;
	# images and volumes are different stores.
	#
	# WHAT MINTED THEM, measured by classifying all 332 by their contents: 171
	# postgres data directories and 81 valkey, from conduct's per-phase
	# datastores, against 40 empty and 36 nested container stores from CI. A
	# quadlet does NOT leak - the generator emits `--rm` on ExecStart and
	# `podman rm -v -f -i` on ExecStop - so this was two call sites passing
	# `rm -f` without `-v`, one in each repository, plus two image VOLUME paths
	# no mount covered. All four are fixed; this is what says so if one returns.
	#
	# BOTH CONJUNCTS, NEVER EITHER ALONE. A night of recreates legitimately
	# leaves a few fresh orphans, which is the system working; a leak is orphans
	# that are OLD. 48h is two of podman-auto-update.timer's cycles, which is
	# check_timer_run's "stale at two periods" rule applied to the thing that
	# mints them, and 1024 MB is 0.4% of /var and about three days of the
	# measured rate - so it fires within days of a leak restarting and never on
	# ordinary residue.
	#
	# WARN, NEVER FAIL, for containers.storage_orphans' own stated reason: it is
	# reclaimable disk, not a health problem, and bin/reboot-host.sh refuses to
	# act on a host this battery calls unhealthy.
	vol_total=$(census_get volumes_total)
	vol_orph=$(census_get volumes_orphaned)
	vol_orph_mb=$(census_get volumes_orphaned_mb)
	vol_oldest=$(census_get volume_orphan_oldest_at)
	vol_age_h=""
	if [ -n "$vol_oldest" ]; then
		vol_oldest_e=$(date -d "$vol_oldest" +%s 2>/dev/null || echo "")
		[ -n "$vol_oldest_e" ] &&
			vol_age_h=$(( ( $(date +%s) - vol_oldest_e ) / 3600 ))
	fi
	if [ -z "$vol_orph" ]; then
		note containers.volume_orphans "the census has not recorded podman's volume counts - not measured"
	elif [ "$vol_orph" -eq 0 ]; then
		ok containers.volume_orphans "no orphaned anonymous volumes of ${vol_total:-?}"
	elif [ -z "$vol_age_h" ] || [ "$vol_age_h" -le 48 ]; then
		ok containers.volume_orphans "$vol_orph of ${vol_total:-?} volume(s) orphaned, none older than 48h - ordinary residue from a recreate, which the next teardown reclaims"
	elif [ -n "$vol_orph_mb" ] && [ "$vol_orph_mb" -gt 1024 ]; then
		warn containers.volume_orphans "$vol_orph of ${vol_total:-?} anonymous volume(s) are orphaned, holding ${vol_orph_mb}MB, and the oldest is ${vol_age_h}h old - something is minting volumes nothing removes. The nightly 'podman image prune -f' structurally cannot reclaim these. 'podman volume ls --filter dangling=true' lists them and 'podman volume prune' reclaims; do NOT reach for 'prune -a', which takes the auto-update rollback images with it"
	else
		note containers.volume_orphans "$vol_orph of ${vol_total:-?} volume(s) orphaned holding ${vol_orph_mb:-?}MB, oldest ${vol_age_h}h - orphaned but not yet costly"
	fi
	fact storage_volumes_total "${vol_total:-}" num
	fact storage_volumes_orphaned "${vol_orph:-}" num
	fact storage_volumes_orphaned_mb "${vol_orph_mb:-}" num

	# EVERY QUADLET IS SUPPOSED TO BE RUNNING, AND NOTHING ASSERTED IT.
	# On 2026-08-18 caddy was DOWN for 35 minutes - every public service
	# unreachable - while this battery reported "22 containers up, none
	# unhealthy" and zero failed units. Three checks looked straight at it and
	# none could see it:
	#
	#   containers.healthy       counts what IS running and looks for unhealthy.
	#                            A container that never started is not
	#                            unhealthy, it is ABSENT, and absent is
	#                            indistinguishable from "not part of the stack".
	#   containers.failed_units  a dependency failure leaves the unit `inactive
	#                            (dead)`, NOT `failed` - caddy-build.service
	#                            failed and systemd skipped caddy.service with
	#                            "Job caddy.service/start failed with result
	#                            'dependency'". Nothing was left in a failed
	#                            state to count.
	#   routes.*                 only runs under --routes, which is not the
	#                            hourly path.
	#
	# So the fix is to compare against what SHOULD run rather than what does.
	# The expected set comes from the unit files in stacks/, never a list here -
	# a hand-maintained roster is the most driftable thing this repo has a name
	# for, and it would have to be edited in lockstep with every new service.
	expected_inactive=""
	masked_units=""
	for qf in "$repo"/stacks/*/*.container "$repo"/stacks/*/*.pod; do
		[ -e "$qf" ] || continue
		qb=$(basename "$qf")
		# Masked is deliberately off - see quadlet_masked above - so it is named
		# in the message rather than failed.
		if quadlet_masked "$qf"; then
			masked_units="$masked_units ${qb%.*}"
			continue
		fi
		case "$qb" in
			*.container) qu="${qb%.container}.service" ;;
			*.pod)       qu="${qb%.pod}-pod.service" ;;
			*)           continue ;;
		esac
		qs=$(systemctl --user is-active "$qu" 2>/dev/null)
		[ "$qs" = active ] || expected_inactive="$expected_inactive $qu(${qs:-unknown})"
	done
	if [ -z "$expected_inactive" ] && [ -z "$masked_units" ]; then
		ok containers.units_active "every quadlet service is active"
	elif [ -z "$expected_inactive" ]; then
		ok containers.units_active "every quadlet service is active, except those masked deliberately:$masked_units"
	else
		bad containers.units_active "quadlet service(s) NOT running:$expected_inactive"
	fi

	# THE CONTAINERS THAT ARE NOT PART OF THE STACK. conduct starts its phase
	# runners and their datastores with `podman run --rm`, so they are not
	# quadlets, they live for minutes, and they must not be measured as though
	# they were services. Listed ONCE here and subtracted at the three sites
	# below, because podman has no "not this label" filter.
	#
	# `grep -vxF "$eph"` IS ONLY CORRECT WHEN $eph IS NON-EMPTY. A multi-line -F
	# pattern is a set of fixed strings, which is exactly right - but an EMPTY
	# pattern matches every line, so without the guard the normal case (no fleet
	# running, which is every day until conduct ships) would filter out all
	# twenty-five containers and PASS with "0 containers up, none unhealthy".
	# The failure only appears when nothing is wrong, which is the worst
	# possible time for it to appear.
	eph=$(podman ps --filter label=io.home-server.ephemeral --format '{{.Names}}' 2>/dev/null)
	managed() { if [ -z "$eph" ]; then cat; else grep -vxF "$eph"; fi; }
	eph_n=$(printf '%s' "$eph" | grep -c . || true)
	fact containers_ephemeral "${eph_n:-0}" num

	running=$(podman ps --format '{{.Names}}' 2>/dev/null | managed | wc -l)
	fact containers_running "${running:-}" num
	# THE ONLY FAIL IN THE SET, WHICH IS WHY IT IS FILTERED AND NOT JUST TRUSTED
	# TO --no-healthcheck. Every ephemeral container conduct starts carries that
	# flag, so none of them has a health state to report - but a flag lives in
	# another repository, and a FAIL here blocks bin/reboot-host.sh and so an OS
	# security update. That is the one blast radius worth spending a filter on.
	unhealthy=$(podman ps --filter health=unhealthy --format '{{.Names}}' 2>/dev/null | managed | paste -sd' ' -)
	# The clause only speaks when there is something to say. ${eph_n:+...} would
	# not do it - "0" is a non-empty string - and the MOTD is read by a person on
	# every ssh, where "0 ephemeral" for the months before conduct ships is noise
	# about a concept the host does not have yet. The explicit zero that a reader
	# CAN alert on is the containers_ephemeral fact above, which is always set.
	eph_says=""
	[ "${eph_n:-0}" -eq 0 ] || eph_says=", $eph_n ephemeral"
	if [ -z "$unhealthy" ]; then ok containers.healthy "$running containers up, none unhealthy$eph_says"
	else bad containers.healthy "unhealthy: $unhealthy"; fi

	# duckdns, unpackerr and the pod's infra container define no healthcheck.
	# A check that assumes all of them do reports those three broken for ever.
	for c in jellyfin tdarr-node-01; do
		if podman ps --format '{{.Names}}' 2>/dev/null | grep -qx "$c"; then
			if podman exec "$c" nvidia-smi -L 2>/dev/null | grep -q '^GPU '; then
				ok "containers.gpu_${c//-/_}" "$c can see its GPU"
			else
				bad "containers.gpu_${c//-/_}" "$c cannot see a GPU - check the CDI spec"
			fi
		else
			note "containers.gpu_${c//-/_}" "$c is not running, GPU not checked"
		fi
	done

	# THE PROBE THAT MEASURES ITS OWN TOOLING RATHER THAN THE APPLICATION.
	# On 2026-08-19 Pocket ID 2.14.0 dropped `curl` from its Dockerfile. The
	# quadlet's HealthCmd was `curl -fsS http://localhost:1411/healthz`, so the
	# probe exited 127 against an application that was up, serving, and had
	# already completed a SCIM sync. The startup gate burned all 60 retries,
	# Notify=healthy never fired, systemd killed the unit, and podman auto-update
	# rolled the image back to 2.13.0 - which could no longer open the schema
	# 2.14.0 had just migrated. Nine and a half hours with no sign-on anywhere.
	#
	# THE FIX FOR POCKET ID DOES NOT GENERALISE, which is why this check exists
	# rather than a second round of quadlet edits. Pocket ID could adopt the
	# healthcheck its image declares; measured on 2026-08-19, EIGHTEEN of the
	# twenty-three quadlets probe with curl or wget and `podman image inspect`
	# reports NONE for the declared healthcheck of every one of them. There is
	# nothing to fall back to, so the dependency cannot be removed - only
	# watched. Same argument as the nightly off-site delete-probe and
	# logs.healthcheck_events: prove the property by testing it, because nothing
	# reports it directly.
	#
	# WARN, NEVER FAIL. bin/reboot-host.sh refuses to act on a host this battery
	# calls unhealthy, and a missing probe binary is not something a reboot
	# fixes - the same rule the Logs, Metrics and Seeding sections all follow.
	# Because it is a WARN the generic CheckFailing rule (== 3) cannot carry it,
	# so apps/prometheus/rules/home-server.yml has ProbeBinaryMissing at == 2.
	# Adding a WARN and expecting the generic rule to notify is the silent half.
	#
	# IT READS PODMAN'S RESOLVED HEALTHCHECK, not the quadlet text: that is what
	# is actually going to run, it survives a unit being edited without a
	# daemon-reload, and it needs no parsing of Environment= interpolation.
	probe_missing=""
	probe_checked=0
	while read -r pc; do
		[ -n "$pc" ] || continue
		# {{.Config.Healthcheck.Test}} renders as a Go slice - [CMD-SHELL cmd].
		# Strip the brackets and the CMD/CMD-SHELL prefix; what is left begins
		# with the command, which is the only word worth testing.
		ptest=$(podman inspect "$pc" --format '{{if .Config.Healthcheck}}{{.Config.Healthcheck.Test}}{{end}}' 2>/dev/null)
		[ -n "$ptest" ] || continue
		probe_checked=$((probe_checked + 1))
		# TAKE THE FIRST WORD, NOT THE FIRST PLAUSIBLE-LOOKING ONE. The first
		# version skipped anything beginning with `/` on the grounds that an
		# absolute path is deliberate, and so tested the next word along - which
		# for pocket-id's `/app/pocket-id healthcheck` is the SUBCOMMAND. It
		# duly reported a missing binary called `healthcheck` on a container
		# that was perfectly healthy.
		pcmd=$(printf '%s' "$ptest" | tr -d '[]' | awk '{ if ($1 == "CMD-SHELL" || $1 == "CMD") print $2; else print $1 }')
		if [ -z "$pcmd" ] || [ "$pcmd" = NONE ]; then continue; fi
		# `sh -c`, AND THAT IS THE WHOLE POINT OF THIS CHECK REPEATING ITSELF.
		# podman exec runs no shell, so `podman exec c command -v curl` looks
		# for an executable named `command`, finds none, and reports curl
		# missing on all twenty-one containers - a check that fires on
		# everything is as useless as one that fires on nothing, and this one
		# managed to reproduce the exact trap CLAUDE.md documents about
		# promtool. `command -v` is a shell builtin and needs a shell.
		#
		# An absolute path is tested as a path rather than looked up on PATH,
		# because `command -v /app/pocket-id` answers on the string alone.
		case "$pcmd" in
			/*) pprobe="test -x '$pcmd'" ;;
			*)  pprobe="command -v '$pcmd'" ;;
		esac
		podman exec "$pc" sh -c "$pprobe" >/dev/null 2>&1 \
			|| probe_missing="$probe_missing $pc($pcmd)"
	# `managed` for the same reason, plus one of its own: the name comes from
	# podman ps and the `podman exec` above runs seconds later, so a --rm
	# container that exits in between fails the exec and is recorded as a probe
	# whose binary is missing. That WARN pages, latches for an hour, and names a
	# container nobody can inspect.
	done <<-EOF
		$(podman ps --format '{{.Names}}' 2>/dev/null | managed)
	EOF
	fact probe_binary_missing "$(printf '%s' "$probe_missing" | wc -w)" num
	fact probe_binary_checked "$probe_checked" num
	if [ "$probe_checked" -eq 0 ]; then
		# Zero from zero containers proves nothing - the same reason
		# logs.healthcheck_events refuses to pass on an empty host.
		note containers.probe_binaries "no container declares a health probe - nothing to check"
	elif [ -z "$probe_missing" ]; then
		ok containers.probe_binaries "all $probe_checked health probes can run the binary they invoke"
	else
		warn containers.probe_binaries "health probe(s) invoke a binary the image no longer has:$probe_missing - the probe will exit 127 against a healthy application and podman auto-update will roll it back; see the Pocket ID entry in docs/known-state.md"
	fi

	# --------------------------------------------------------------------------
	# Agents. The containment the coding-agent fleet runs inside.
	# --------------------------------------------------------------------------
	# WARN OR NOTE, NEVER FAIL, for the reason the Seeding, Logs and Metrics
	# sections below all give: bin/reboot-host.sh refuses to act on a host this
	# battery calls unhealthy, and nothing an agent fleet does wrong is fixed by
	# a reboot. This whole section is inside `if [ -z "$GREENBOOT" ]`, so the
	# unattended reboot window never sees it either.
	say agents "Agents"

	# THE FLEET CAN BE OFF ON PURPOSE, since 2026-09-29: conduct disabled, the
	# four Windmill quadlets masked, and CI lanes 4 and 5 running on its cores -
	# bin/github-runner.sh refuses those two lanes unless this same predicate
	# holds. conduct's marker and database outlive it, so the stateful checks
	# below would otherwise keep warning about rounds and heartbeats nothing is
	# meant to be advancing. warn() above turns those into notes while this is
	# set, and it is cleared again before the next section.
	fleet_off=""
	# Anything but ENABLED, and never "is it disabled": a unit linked in from
	# host/systemd/ that is not enabled reads `linked`. bin/github-runner.sh
	# asks the identical question.
	case "$(systemctl --user is-enabled home-server-conduct.service 2>/dev/null)" in
		enabled|enabled-runtime) ;;
		*)
			fleet_off=1
			note agents.fleet "the agent fleet is deliberately off (home-server-conduct.service not enabled) and CI lanes 4 and 5 hold its cores - its checks below report as notes. To turn it back on, disable those two lanes first; see host/systemd/README.md"
			;;
	esac

	# THE FAILURE THIS EXISTS FOR IS SILENCE. A `Slice=` naming a slice with no
	# unit file does NOT fail - systemd instantiates it with defaults - so a
	# symlink that was never made, a host rebuilt from host/systemd/README.md
	# before its glob was widened, or a tidied ~/.config/systemd/user/ produces a
	# fleet in which every unit starts, stays healthy, stays fully observed and
	# is contained by nothing at all. That is the io-delegation failure one
	# directive over, and it was inert here for months.
	#
	# READ BACK OUT OF THE CGROUP, never `systemctl --user show`: that reports
	# what the unit file SAYS, which is the half that was never in doubt.
	#
	# It asserts the limits are SET, not their exact figures. An exact assertion
	# would be a second copy of app-agents.slice in a place nothing reconciles,
	# which is the most driftable shape this repository has a name for.
	agents_slice="/sys/fs/cgroup/user.slice/user-$(id -u).slice/user@$(id -u).service/app.slice/app-agents.slice"
	if [ ! -d "$agents_slice" ]; then
		# A slice with no running member has no cgroup directory at all, so this
		# is "nothing to contain yet" rather than a finding. containers.units_active
		# above is what says a member should be running and is not.
		fact agents_slice_unlimited ""
		note agents.slice_limits "app-agents.slice has no running members - nothing to contain yet"
	else
		# Unlimited spells itself differently per controller, and all four
		# spellings were read off this host rather than guessed:
		#   memory.max  max          cpu.max   max 100000
		#   io.weight   default 100  pids.max  max
		unlimited=""
		[ "$(cat "$agents_slice/memory.max" 2>/dev/null)" != max ] || unlimited="$unlimited MemoryMax"
		[ "$(cat "$agents_slice/memory.high" 2>/dev/null)" != max ] || unlimited="$unlimited MemoryHigh"
		[ "$(cat "$agents_slice/cpu.max" 2>/dev/null)" != "max 100000" ] || unlimited="$unlimited CPUQuota"
		[ "$(cat "$agents_slice/io.weight" 2>/dev/null)" != "default 100" ] || unlimited="$unlimited IOWeight"
		[ "$(cat "$agents_slice/pids.max" 2>/dev/null)" != max ] || unlimited="$unlimited TasksMax"
		# cpuset SPELLS UNLIMITED AS EMPTY, which is the one spelling that also
		# means "inherited" - so cpuset.cpus is read rather than
		# cpuset.cpus.effective, and an empty answer here is AllowedCPUs absent
		# from the slice rather than a controller that is not delegated.
		#
		# IT IS THE ONE OF THE SIX WHOSE ABSENCE IS NOT A CONTAINMENT FAILURE.
		# The other five leave the fleet unbounded; this one leaves it bounded
		# and LYING TO ITSELF, which cost a 5x slowdown and a reproducibly
		# refused good change before anybody looked. See the unit file.
		[ -n "$(cat "$agents_slice/cpuset.cpus" 2>/dev/null)" ] || unlimited="$unlimited AllowedCPUs"
		fact agents_slice_unlimited "$(printf '%s' "$unlimited" | wc -w)" num
		fact agents_slice_memory_max "$(cat "$agents_slice/memory.max" 2>/dev/null)"
		if [ -z "$unlimited" ]; then
			ok agents.slice_limits "app-agents.slice is bounded on all six controls, and the guest sees the CPU count it will actually get"
		else
			warn agents.slice_limits "app-agents.slice reads UNLIMITED for:$unlimited - the fleet is running with systemd's defaults, not host/systemd/app-agents.slice; check the unit is symlinked into ~/.config/systemd/user/ and that the controller is delegated"
		fi
	fi

	# THE ONE-VERIFY-LANE INVARIANT IS A ROW IN POSTGRES, NOT A LINE IN GIT.
	# stacks/infra/windmill-worker-verify.container carries WORKER_TAGS=verify,
	# and that is a BOOTSTRAP: Windmill keeps worker-group configuration in its
	# `config` table - it ships worker__default, worker__native and
	# worker__reports already seeded - and workers watch that table and HOT
	# RELOAD it. Create a worker__verify row from the UI and it wins, at run
	# time, with no restart, and `git diff` shows nothing at all.
	#
	# So this reads the tags back out of the database, which is the same
	# argument agents.slice_limits makes one level up: read the state out of the
	# thing that enforces it, never out of the file that requests it.
	#
	# IT IS DELIBERATELY NOT THE WORKERS' HEALTH PROBE. Those assert liveness
	# only, because a probe that failed on a tag change would mark the unit
	# unhealthy and then, on the next auto-update, fail its start and roll back
	# an image that was never the problem.
	#
	# The superuser name comes out of the container rather than out of .env -
	# the bin/snapshot-databases.sh idiom, so there is no second copy of the
	# value to drift. The SQL travels as an environment variable for the same
	# reason it does there: nesting three levels of quoting into one podman
	# argument is how a check ends up silently measuring nothing.
	#
	# DISTINCT, AND DEDUPED AGAIN IN THE SHELL, BECAUSE worker_ping HAS A ROW PER
	# WORKER *NAME* AND THE NAME IS REGENERATED ON EVERY START. Windmill mints
	# wk-<group>-<host>-<random> at boot and never deletes the old row, so for
	# the whole freshness window after a restart - including every nightly
	# podman-auto-update - a lane has TWO fresh rows. The first version of this
	# check compared the joined output and duly reported the verify lane as
	# "drifted to [verify verify]", which is a check firing on the thing working.
	# /api/health/status has the same shape and read workers_alive:4 with two
	# containers running.
	#
	# So it asserts the SET of tag lists per lane, never the row count. The count
	# is a property of there being one quadlet file per lane, which
	# containers.units_active already covers.
	if ! podman ps --format '{{.Names}}' 2>/dev/null | grep -qx windmill-db; then
		fact agents_worker_lanes ""
		note agents.worker_lanes "windmill-db is not running, so the worker lanes cannot be read"
	else
		lane_sql="select distinct worker_group || '=' || array_to_string(custom_tags, ',') from worker_ping where ping_at > now() - interval '120 seconds' order by 1"
		lanes=$(podman exec -e LANE_SQL="$lane_sql" windmill-db \
			sh -c 'psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -Atc "$LANE_SQL"' 2>/dev/null)
		lane_n=$(printf '%s\n' "$lanes" | sed -n 's/=.*//p' | sort -u | grep -c . || true)
		fact agents_worker_lanes "${lane_n:-0}" num
		verify_tags=$(printf '%s\n' "$lanes" | sed -n 's/^verify=//p' | sort -u | paste -sd' ' -)
		if [ "${lane_n:-0}" -eq 0 ]; then
			# Distinct from "not running", and the distinction is the finding:
			# containers.healthy is what says a unit is down, and this says the
			# units are up and nothing is taking jobs.
			note agents.worker_lanes "no Windmill worker has pinged in the last two minutes - nothing is taking jobs"
		elif [ "$verify_tags" = verify ]; then
			ok agents.worker_lanes "$lane_n worker lane(s) alive, and the verify lane still listens to verify alone"
		elif [ -z "$verify_tags" ]; then
			warn agents.worker_lanes "no worker is in the verify group - lanes read [$lanes] - so a verify job queues for ever, or runs in the default lane beside a second one"
		else
			warn agents.worker_lanes "the verify lane has drifted to [$verify_tags] - that is Windmill's config table overriding WORKER_TAGS in the quadlet, it is not in git, and one verify at a time is no longer enforced"
		fi
	fi

	# THE LABEL IS THE WHOLE REASON A PHASE CAN READ ITS OWN WORKTREE, AND
	# NOTHING VERSIONS IT. The runner bind-mounts the worktree with neither :z
	# nor :Z - :z relabels the SOURCE, which by the second phase holds a 607 MB
	# venv and a 368 MB node_modules, and :Z locks every other container out of
	# a tree three of them mount. So the fleet root is relabelled ONCE, by hand,
	# and SELinux type inheritance carries it: a file created in a
	# container_file_t directory is container_file_t, whether conduct creates it
	# from the host or a phase creates it from inside a container. Measured, not
	# assumed.
	#
	# `chcon` is not durable. A `restorecon -R /var` or a relabelling reboot
	# resets the tree, every phase then dies on a permission error that names
	# SELinux nowhere, and `git diff` shows nothing because the label was never
	# in git. The durable form needs `semanage`, which is a layered package this
	# host's rules argue against - so the fix stays a one-line chcon and this is
	# what says when it has been undone.
	#
	# IT READS THE ROOT AND NOTHING ELSE. Inheritance is what makes the tree
	# correct, so the root is the only place the answer can change; a recursive
	# walk over a gigabyte of node_modules every hour would cost far more than
	# it could ever find.
	fleet_root="${DOCKER_VOLUME_CACHE:-/var/home-server/cache}/conduct"
	if [ ! -d "$fleet_root" ]; then
		fact agents_fleet_root_label ""
		note agents.fleet_root_label "$fleet_root does not exist yet - conduct has no worktree root to label"
	else
		fr_ctx=$(stat -c %C "$fleet_root" 2>/dev/null)
		fr_type=$(printf '%s' "$fr_ctx" | cut -d: -f3)
		fact agents_fleet_root_label "${fr_type:-}"
		if [ "$fr_type" = container_file_t ]; then
			ok agents.fleet_root_label "the fleet root is container_file_t, so a phase can read the tree it was given"
		else
			warn agents.fleet_root_label "the fleet root is ${fr_type:-unlabelled}, not container_file_t - every phase will fail on a permission error naming SELinux nowhere; fix with 'chcon -R -t container_file_t $fleet_root', and note a restorecon will undo it again"
		fi
	fi

	# THE ONE THING A PHASE IS GIVEN THAT NOTHING IN GIT CAN RESTORE.
	#
	# The fleet's memory of a project - 148 files on the day this was written -
	# is written continuously by workstation sessions and reaches the server only
	# when somebody runs bin/sync-agent-assets.sh. That makes its failure mode
	# silence rather than an error: the mount stays, the files stay, every phase
	# starts normally, and they quietly describe a codebase from a month ago.
	# Nothing else here would ever say so.
	#
	# SEVEN DAYS, WHICH IS DELIBERATELY GENEROUS. The memory is knowledge rather
	# than configuration and a week-old entry about why a test flakes is still
	# true. What this is for is the sync that stopped in March.
	#
	# THE NEWEST mtime AND NOT THE DIRECTORY'S. rsync updates the directory on
	# every run whether or not anything changed, so `stat` on the root would
	# report the sync and never the content.
	memory_root="$fleet_root/memory"
	if [ ! -d "$memory_root" ]; then
		fact agents_memory_age_hours ""
		note agents.memory_age "no $memory_root - no project ships a memory to its phases yet"
	else
		mem_newest=$(find "$memory_root" -type f -printf '%T@\n' 2>/dev/null | sort -rn | head -1)
		if [ -z "$mem_newest" ]; then
			fact agents_memory_age_hours ""
			warn agents.memory_age "$memory_root exists and is empty - a phase gets a MEMORY.md index whose every link is a file it cannot open; run ./bin/sync-agent-assets.sh from the workstation"
		else
			mem_age=$(( ( $(date +%s) - ${mem_newest%.*} ) / 3600 ))
			fact agents_memory_age_hours "$mem_age"
			if [ "$mem_age" -le 168 ]; then
				ok agents.memory_age "the fleet's memory was last synced ${mem_age}h ago"
			else
				warn agents.memory_age "the fleet's memory is ${mem_age}h old, limit 168h - every phase is still being handed it and it is describing an older codebase; run ./bin/sync-agent-assets.sh from the workstation"
			fi
		fi
	fi

	# A ROUND THAT NEVER ENDED, which is what a continuation pass that stopped
	# firing looks like from outside.
	#
	# A chain is opened by the planning step and closed when the run reaches the
	# publish path, so a round is under an hour and one still open past six is
	# either a flow that died mid-round or a pass that is not running. Left
	# alone it is not merely untidy: the counter it holds is what decides how
	# many rounds the NEXT change on that worktree gets, so a stale row silently
	# hands the following task one round instead of two.
	#
	# READ OUT OF THE DATABASE RATHER THAN OFF THE CONTROL PLANE. This battery
	# already holds that line for the tracker one comment down and for
	# routes.ntfy: a check that asks a service is a check that reports that
	# service's outage as this host's fault. reconcile reaps these itself; this
	# is the detector for reconcile having stopped.
	# python3 AND NOT sqlite3. The CLI is not installed on this host - uCore
	# ships neither and `/usr` is read-only - while python3's sqlite3 module is
	# what conduct itself uses, so it is present by construction. Reading the
	# file directly rather than shelling to `conduct status` keeps this battery
	# independent of the orchestrator being importable, which is the state it is
	# most likely to be in when this fires.
	chain_db="${CONDUCT_STATE_DB:-${DOCKER_VOLUME_CONFIG:-/var/home-server/config}/conduct/conduct.db}"
	stale_rounds=""
	open_rounds=""
	if [ -f "$chain_db" ]; then
		chain_read=$(python3 - "$chain_db" <<-'PY' 2>/dev/null || true
		import sqlite3, sys, time
		conn = sqlite3.connect("file:%s?mode=ro" % sys.argv[1], uri=True)
		try:
		    rows = conn.execute(
		        "SELECT worktree_id, attempts, opened_at FROM chain"
		        " WHERE closed_at IS NULL").fetchall()
		except sqlite3.Error:
		    rows = []
		cut = time.strftime("%Y-%m-%dT%H:%M:%SZ",
		                    time.gmtime(time.time() - 6 * 3600))
		print(len(rows))
		for wt, n, opened in rows:
		    if (opened or "") < cut:
		        print("%s (%s round(s), opened %s)" % (wt, n, opened))
		PY
		)
		open_rounds=$(printf '%s\n' "$chain_read" | head -1)
		stale_rounds=$(printf '%s\n' "$chain_read" | tail -n +2)
	fi
	fact agents_rounds_open "${open_rounds:-}"
	if [ ! -f "$chain_db" ]; then
		note agents.rounds_open "no conduct database at $chain_db - nothing has run"
	elif [ -n "$stale_rounds" ]; then
		warn agents.rounds_open "a review round has been open for over 6h: $(echo "$stale_rounds" | tr '\n' ';') - the flow died mid-round or the continuation pass has stopped, and the row's counter shortens the NEXT change on that worktree; conduct reconcile clears it"
	else
		ok agents.rounds_open "${open_rounds:-0} review round(s) open, none older than 6h"
	fi

	# A HOLD SOMEBODY SET AND HAS NOT COME BACK TO, and the two ways that goes
	# wrong point in opposite directions.
	#
	# A DELIBERATE PAUSE MUST NOT READ AS A FAULT. That lesson is already
	# expensive here: turning intake off left a stamp ageing past agents.intake's
	# hour, and AgentCheckWarning paged the phone every thirty minutes for a
	# state somebody had asked for. So a fresh hold is a `note`, and the message
	# names the switch rather than implying a problem.
	#
	# AND A HOLD IS BOUNDED BY SOMETHING IT DOES NOT CONTROL, which is the
	# inverse and is why this cannot simply stay quiet. conduct does not answer a
	# held step, and the step's own suspend timeout is 24h - so a hold left over
	# the weekend does not pause a round, it FAILS one, and the only signal
	# before that is this line. The warn lands with hours to spare rather than at
	# the cliff.
	held_rows=""
	if [ -f "$chain_db" ]; then
		held_rows=$(python3 - "$chain_db" <<-'PY' 2>/dev/null || true
		import sqlite3, sys, time, calendar
		conn = sqlite3.connect("file:%s?mode=ro" % sys.argv[1], uri=True)
		try:
		    rows = conn.execute(
		        "SELECT name, at FROM control"
		        " WHERE value = 'on' AND name LIKE 'hold:%'").fetchall()
		except sqlite3.Error:
		    rows = []          # conduct has not migrated yet; absent, not zero
		for name, at in rows:
		    try:
		        age = int(time.time() - calendar.timegm(
		            time.strptime(at, "%Y-%m-%dT%H:%M:%SZ")))
		    except (TypeError, ValueError):
		        continue
		    print("%s %d" % (name.split(":", 1)[1], age))
		PY
		)
	fi
	held_n=$(printf '%s' "$held_rows" | grep -c . || true)
	held_oldest=$(printf '%s\n' "$held_rows" | awk '{print $2}' | sort -rn | head -1)
	case "$held_oldest" in ''|*[!0-9]*) held_oldest=0 ;; esac
	fact agents_holds_open "$held_n" num
	fact agents_hold_age "$held_oldest" num
	# 20h OF THE 24h CONDUCT_TIMEOUT. Four hours is enough to act on a morning
	# alert about something set the previous afternoon.
	if [ "$held_n" -eq 0 ]; then
		ok agents.control_holds "no round is held - dispatch is running for every worktree"
	elif [ "$held_oldest" -gt 72000 ]; then
		warn agents.control_holds "$held_n round(s) held, the oldest for $((held_oldest / 3600))h - conduct does not answer a held step and the step's own suspend timeout is 24h, so this stops being a pause and fails the flow. Release it or let it go"
	else
		note agents.control_holds "$held_n round(s) held by hand, the oldest for $((held_oldest / 3600))h - dispatch is stopped for those worktrees and running for every other, which is a state somebody asked for"
	fi

	# WHETHER THE FLEET CAN READ ITS OWN WORK, and this is a configuration check
	# rather than a live one on purpose. It asks whether the credential is there,
	# the same thing agents.model_credential asks and for the same reason: an
	# hourly POST to a third party puts that party's uptime in the path of this
	# battery, and routes.ntfy already sits behind --routes for exactly that.
	#
	# UNSET IS A note AND NOT A warn. With these empty the fleet runs as it did
	# before the tracker existed - the work arrives as words in the `task` field
	# and no stage moves - so an empty set is a configuration, not a fault. A
	# PARTIAL set is the fault: it reads as configured and fails on the first call.
	odoo_have=0
	for v in ODOO_URL ODOO_DB ODOO_API_KEY; do
		grep -qE "^$v=.+" "$repo/.env" 2>/dev/null && odoo_have=$((odoo_have + 1))
	done
	fact agents_tracker_vars "$odoo_have"
	if [ "$odoo_have" -eq 0 ]; then
		note agents.tracker_configured "no Odoo credential in .env - runs carry their task as text and no stage is moved, which is the fleet's behaviour before the tracker existed"
	elif [ "$odoo_have" -eq 3 ]; then
		ok agents.tracker_configured "conduct can read a task and move it between stages"
	else
		warn agents.tracker_configured "only $odoo_have of ODOO_URL, ODOO_DB and ODOO_API_KEY are set - that reads as configured and fails on the first call, which is worse than none of them"
	fi

	# THE ISOLATION IS PROVEN LIVE ELSEWHERE, AND THIS IS THE HALF THAT CAN RUN
	# HOURLY. The plan had this check run a throwaway container against
	# windmill-db by IP every hour. It cannot: a live probe needs a fleet
	# network, none exists between phases, so the check would have to create and
	# destroy a podman network ~9,000 times a year - against a /16 that gives
	# 256 subnets, where a leak from a killed run is silent and cumulative. That
	# is the failure this repository already lists as a risk, and a check must
	# not be the thing that causes it.
	#
	# So the two questions split the way the backup's did in step 3. "Is the
	# isolation enforced by the kernel?" is proven BY IP, from a runner-shaped
	# container, in bin/conduct-runner-smoke.sh - at every rebuild, where the
	# network is created, used and removed inside one trap. "Do the fleet's
	# networks still carry it?" is this, and it is a read.
	#
	# THE SECOND ARM IS THE ONE THAT WOULD MATTER MOST. A runner attached to a
	# stack network is the single failure this whole tier exists to prevent, and
	# it costs one `podman ps`. Note it also fires on a HAND-RUN diagnostic that
	# carries the label - step 5's own negative control is exactly that shape -
	# which is correct rather than a false positive, and clears when it exits.
	# Filtered in the shell rather than with `--filter name=`, whose matching is
	# a substring in some podman versions and an anchored regex in others - the
	# kind of difference that silently widens what a check believes it saw.
	fleet_nets=$(podman network ls --format '{{.Name}}' 2>/dev/null | grep '^net-conduct-' || true)
	unisolated=""
	for fn in $fleet_nets; do
		[ "$(podman network inspect "$fn" --format '{{index .Options "isolate"}}' 2>/dev/null)" = true ] ||
			unisolated="$unisolated $fn"
	done
	# The stack's own networks, derived from stacks/ rather than listed here -
	# the same authority containers.units_active and update.policy_count use.
	stack_nets=$(for nf in "$repo"/stacks/common/*.network; do
		[ -e "$nf" ] || continue
		basename "$nf" .network
	done)
	strays=""
	for ec in $(podman ps --filter label=io.home-server.ephemeral --format '{{.Names}}' 2>/dev/null); do
		for sn in $stack_nets; do
			podman inspect "$ec" --format '{{range $k, $v := .NetworkSettings.Networks}}{{$k}} {{end}}' 2>/dev/null |
				grep -qw "$sn" && strays="$strays $ec:$sn"
		done
	done
	fact agents_fleet_networks "$(printf '%s\n' "$fleet_nets" | grep -c . || true)" num
	fact agents_runner_strays "$(printf '%s' "$strays" | wc -w)" num
	if [ -n "$strays" ]; then
		warn agents.runner_isolation "an ephemeral container is attached to a stack network:$strays - a phase runner can reach the services that segment holds, which is the one edge this tier exists to prevent"
	elif [ -n "$unisolated" ]; then
		warn agents.runner_isolation "fleet network(s) without isolate=true:$unisolated - netavark does not inherit Docker's inter-bridge isolation, so those bridges are fully routable to every other one"
	elif [ -n "$fleet_nets" ]; then
		ok agents.runner_isolation "$(printf '%s\n' "$fleet_nets" | grep -c .) fleet network(s), all isolate=true, and no runner on a stack segment"
	else
		note agents.runner_isolation "no net-conduct-* network exists, so no phase is in flight - the live by-IP proof is bin/conduct-runner-smoke.sh"
	fi

	# --------------------------------------------------------------------------
	# conduct itself, through a marker that does not exist yet
	# --------------------------------------------------------------------------
	# THE CONTRACT IS WRITTEN HERE AND HONOURED IN /var/agents, which is the order
	# the build sequence insists on: do not ship the orchestrator before the thing
	# that measures what it spends. A fleet that burns quota before anything reads
	# the quota is the week-one failure this whole section exists to prevent, so
	# the readers land first and conduct is written against them.
	#
	# FLAT key=value, THE backup-state AND metrics-state SHAPE EXACTLY. Two shell
	# readers parse it - this file and bin/reboot-when-staged.sh - and the key set
	# is a literal list in bin/collect-metrics.py, so what it can mint is bounded
	# by construction rather than by a promise nobody checks.
	#
	# EVERY CHECK BELOW NOTES WHILE THE FILE IS ABSENT, which is every hour until
	# conduct ships. A finding nobody can act on is how a reader learns to skip a
	# whole section, and this one would otherwise have had months of practice.
	#
	# MIND THE PREFIX. Facts here are `agents_` and become home_server_agents_*;
	# the collector's own family is home_server_agent_*, SINGULAR. They are one
	# letter apart, and a collision is not a wrong number: collect-metrics.py's
	# FACT_OWNED_ELSEWHERE records that Prometheus rejects the WHOLE SCRAPE when
	# two samples of one name disagree, so one careless key takes every metric on
	# the host down until somebody reads the exposition by hand. bin/lint-repo.sh
	# leg 9 is what makes that a build failure instead.
	conduct_state="${HOME:-/root}/.cache/home-server/conduct-state"
	cget() { sed -n "s/^$1=//p" "$conduct_state" 2>/dev/null | tail -1; }
	# Seconds since an ISO-8601 key, or EMPTY when it is missing or unparseable -
	# which the callers below all treat as "not measured" rather than as zero.
	cage() {
		local stamp epoch
		stamp=$(cget "$1")
		[ -n "$stamp" ] || return 0
		epoch=$(date -d "$stamp" +%s 2>/dev/null) || return 0
		[ -n "$epoch" ] || return 0
		printf '%s' "$(( $(date +%s) - epoch ))"
	}

	# SECOND RESOLUTION AND metrics.collector_fresh's SHAPE, deliberately not
	# check_timer_run: that helper grades in whole hours, so against a poll loop
	# it would compare a zero-hour age to a zero-hour threshold and pass an
	# orchestrator that stopped fifty minutes ago.
	cd_ok=$(cget last_ok_at)
	cd_age=$(cage last_ok_at)
	if [ ! -e "$conduct_state" ]; then
		note agents.conduct_fresh "no marker at $conduct_state - conduct is not installed yet"
	elif [ -n "$cd_age" ] && [ "$cd_age" -le 600 ]; then
		ok agents.conduct_fresh "conduct completed a cycle ${cd_age}s ago"
	elif [ -n "$cd_age" ]; then
		warn agents.conduct_fresh "conduct's last completed cycle was ${cd_age}s ago, limit 600s - it is either wedged mid-poll or stopped and left the marker behind, and the marker alone cannot tell you which"
	elif [ "${uptime_s:-0}" -lt 600 ]; then
		ok agents.conduct_fresh "nothing recorded in the ${uptime_s}s since boot - not yet due"
	else
		warn agents.conduct_fresh "the marker exists but records no completed cycle - conduct has started and never got through a poll"
	fi
	fact agents_conduct_last_ok_at "${cd_ok:-}"
	fact agents_conduct_age_s "${cd_age:-}" num

	# A STATUS, NOT A PERCENTAGE, AND THAT IS A CORRECTION RATHER THAN A CHOICE.
	# This block graded quota_5h_pct and quota_week_pct from the day it was
	# written, against GET /api/oauth/usage - which does return exactly those, and
	# which answers **403 permission_error: OAuth token does not meet scope
	# requirement user:profile** to a `claude setup-token`, the only long-lived
	# credential a headless server can hold. Measured from this host with the real
	# token on 2026-08-23, before anything was built on it.
	#
	# What IS available is the API's own unified rate-limit status, emitted as a
	# `rate_limit_event` on the phase's own model call: allowed, allowed_warning
	# or rejected, per window, with the epoch the window clears. Account-wide,
	# needing no second credential, and incapable of drifting from what the model
	# saw because it IS what the model saw.
	#
	# THE HOLD EXPIRES BY ITSELF AND THERE IS NO STALENESS ARM ANY MORE. The old
	# one existed because a percentage went out of date silently; a status carries
	# `resets_at`, so the window either has rolled over or has not and the API said
	# when. An age is still recorded because "conduct has not run a model phase in
	# a week" is worth being able to see, but it grades nothing.
	#
	# NO DOLLAR CEILING, AND ITS ABSENCE IS STILL A DECISION. A price per token
	# would have to be invented and would measure nothing that can stop the fleet.
	q_status=$(cget quota_status)
	q_window=$(cget quota_window)
	q_resets=$(cget quota_resets_at)
	q_age=$(cage quota_read_at)
	# A PERSON HAVING LIFTED THE WARNING HOLD, and the key is ABSENT unless one
	# is live - conduct's override_until answers None for an expired stamp as
	# well as for a missing row, so there is no "has it passed yet" to compute
	# here. Its presence is the whole discriminator.
	q_override=$(cget quota_override_until)
	q_override_epoch=""
	if [ -n "$q_override" ]; then
		q_override_epoch=$(date -d "$q_override" +%s 2>/dev/null || true)
	fi
	# Cleared when the window the API named has already rolled over. Same rule
	# conduct applies, restated here rather than inferred, because the two must
	# agree about whether the fleet is holding.
	q_cleared=0
	if [ -n "$q_resets" ]; then
		q_reset_epoch=$(date -d "$q_resets" +%s 2>/dev/null || true)
		[ -n "$q_reset_epoch" ] && [ "$(date +%s)" -ge "$q_reset_epoch" ] && q_cleared=1
	fi
	case "$q_status" in
		"")
			note agents.quota_headroom "conduct has recorded no rate-limit status - no model phase has run yet, and there is nothing to read until one does" ;;
		allowed)
			ok agents.quota_headroom "the ${q_window:-model} window last reported allowed${q_age:+, ${q_age}s ago}" ;;
		*)
			if [ "$q_cleared" = 1 ]; then
				ok agents.quota_headroom "the ${q_window:-model} window reported $q_status but has since cleared${q_resets:+ (at $q_resets)} - the fleet is dispatching again"
			# THE FOURTH ARM, AND IT EXISTS SO THIS STOPS SAYING SOMETHING FALSE.
			# conduct holds at allowed_warning by default; a person can lift that
			# to `rejected` for the life of one window, and the arm below would
			# then WARN "the fleet is holding, which is what it is meant to do"
			# about a fleet dispatching all night - a sentence AgentCheckWarning
			# pages the phone with after thirty minutes.
			#
			# A NOTE RATHER THAN AN ok, AND SILENT EITHER WAY. Notes do not alert
			# (== 2 is warn; a note is 1), so this pages nobody - but it is a
			# state somebody chose and will want reminding of, which is more than
			# `ok` says and less than a fault. Same posture as agents.intake:
			# holding is not a fault, and neither is deliberately not holding.
			#
			# ONLY BELOW `rejected`. An override moves the level to `rejected`
			# and no further, so a rejection is a genuine hold whatever anybody
			# asked for, and it keeps the arm below.
			elif [ -n "$q_override" ] && [ "$q_status" != "rejected" ]; then
				note agents.quota_headroom "the ${q_window:-model} window reported $q_status, and the warning hold is lifted until $q_override - the fleet is dispatching on purpose and holds at a rejection either way; conduct control quota_pace restores it"
			else
				# WHAT THE HOLD IS, AND WHOSE IT IS. The default sentence claims
				# the fleet stopped itself; under a live override a rejection is
				# the API refusing, which is a different thing to have found out.
				if [ -n "$q_override" ]; then
					warn agents.quota_headroom "the ${q_window:-model} window reported $q_status${q_resets:+ and does not clear until $q_resets} - the warning hold was lifted until $q_override, so this is the API refusing rather than the fleet pacing itself"
				else
					warn agents.quota_headroom "the ${q_window:-model} window reported $q_status${q_resets:+ and does not clear until $q_resets} - the fleet is holding, which is what it is meant to do; this is worth a look only if you did not expect the account to be near its limit"
				fi
			fi ;;
	esac
	# NUMERIC FOR THE STORE, THE WORD FOR THE PERSON, which is the same split
	# home_server_check_status already makes for pass/note/warn/fail. q_window is
	# read only into the message above and never becomes a label: it is the
	# forbidden-label family, by the phase_label precedent.
	case "$q_status" in
		"") q_rank="" ;;
		allowed) q_rank=0 ;;
		allowed_warning) q_rank=1 ;;
		rejected) q_rank=2 ;;
		*) q_rank=2 ;;
	esac
	# --------------------------------------------------------------------------
	# The pass that chooses the fleet's own work, and why it stopped choosing
	# --------------------------------------------------------------------------
	# AN INTAKE THAT HAS STOPPED LOOKS EXACTLY LIKE AN EMPTY BACKLOG, and that is
	# the whole reason this check exists. Both states are "no run started"; both
	# leave every unit active, every container healthy and the journal quiet. The
	# tracker being unreachable, the API key being revoked, a stage somebody
	# renamed, an exception in the pass - all of them present as a fleet that has
	# simply run out of things to do, which is the one explanation nobody
	# investigates.
	#
	# SO WHAT IS GRADED IS THE LOOK AND NOT THE RUN. conduct stamps
	# intake_last_at on EVERY look, including one that picked nothing, so a stamp
	# that has stopped advancing is the fault and a fresh stamp with a reason
	# beside it is health. Same shape as the mirror whose fetch stopped:
	# FETCH_HEAD's mtime dates the attempt rather than the change.
	#
	# ABSENT IS A note AND NOT A warn, on agents.tracker_configured's precedent.
	# No stamp at all means no project has `intake` armed, which is a
	# configuration rather than a fault - the fleet then behaves exactly as it did
	# before this existed and a person types the task id.
	#
	# AND ABSENT COVERS A PAUSE, NOT ONLY A FLEET THAT NEVER CHOSE. The intake
	# table outlives the switch, so a project armed once and turned off again
	# keeps its last stamp for ever - which would age straight into the warn
	# below and page the phone every half hour through AgentCheckWarning for a
	# state somebody asked for. conduct's `_intake_keys` skips a disarmed project
	# for that reason, so the key goes away with the switch and lands here. What
	# this branch cannot do is tell the two apart, and it does not try: the
	# message names the switch, which is the thing that is true either way.
	#
	# THE STALENESS BOUND IS FOUR CADENCES rather than one. conduct looks every
	# INTAKE_SEC (900s), but a look is SKIPPED while anything is in flight - and a
	# round is most of an hour - so one missed cadence is the normal state of a
	# working fleet. An hour without a look, on the other hand, means either a
	# very long round or a pass that is no longer running.
	#
	# THIS SAID "AND BOTH ARE WORTH A SENTENCE" AND WARNED ON BOTH, which was
	# right while a round was most of an hour and stopped being right on
	# 2026-08-29. The quota override lets the fleet run continuously for the life
	# of a window - two days, in the first use of it - so "a very long round" went
	# from an occasional state to the intended one, and a warn on it pages the
	# phone through AgentCheckWarning every thirty minutes for a fleet that is
	# working exactly as asked. That is how a reader learns to skip a section.
	#
	# THE MARKER ALREADY TELLS THEM APART and this was not reading it. A look is
	# skipped precisely BECAUSE something is in flight, so `phase_in_flight` is
	# not a second opinion about the same question - it is the cause. Busy is a
	# NOTE naming the phase; a stale look with nothing running is still the warn,
	# because that one is the fleet silently sitting idle.
	#
	# IT OPENS NO BLIND SPOT. A phase that never ends cannot mask this for ever:
	# agents.phase_stuck grades a phase past 10800s against a scope whose
	# RuntimeMaxSec is 5400, so a wedged phase is already somebody else's finding.
	#
	# AND `phase_in_flight` IS ONLY THE FIRST OF TWO BUSY SIGNALS, which this
	# learned the same day by warning about it. `_intake_idle` refuses to take
	# work while a round conduct opened is still open - "a pull request is still
	# pending on <worktree>" - and it returns WITHOUT stamping, because that path
	# is busy rather than a decision. So a round waiting on a person ages the
	# stamp past an hour with no phase running, which is the ordinary end of
	# every round the gate sends to a human, and it read as "the intake pass has
	# stopped". A suspended step is the same kind of cause as a running phase:
	# not a second opinion, the reason the look did not happen.
	#
	# A HUMAN GATE NOBODY ANSWERS IS STILL FOUND, by agents.approvals_pending at
	# twelve hours on the same measurement. This one goes quiet; that one does
	# not, so the pair still covers a fleet that has genuinely stalled.
	# THE SUSPENDED-STEP COUNT, HOISTED FROM agents.approvals_pending A HUNDRED
	# LINES BELOW, because this check needs the same answer and measuring it
	# twice would be two sources for one truth. Both grade it; only one asks.
	wm_up=""
	podman ps --format '{{.Names}}' 2>/dev/null | grep -qx windmill-db && wm_up=1
	ap_n=""
	ap_age=0
	if [ -n "$wm_up" ]; then
		ap_sql="select count(*), coalesce(max(extract(epoch from (now() - created_at)))::bigint, 0) from v2_job_queue where suspend > 0"
		ap_row=$(podman exec -e AP_SQL="$ap_sql" windmill-db \
			sh -c 'psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -Atc "$AP_SQL"' 2>/dev/null)
		ap_n=${ap_row%%|*}
		ap_age=${ap_row##*|}
		case "$ap_n" in ''|*[!0-9]*) ap_n="" ;; esac
		case "$ap_age" in ''|*[!0-9]*) ap_age=0 ;; esac
	fi

	intake_at=$(cget intake_last_at)
	intake_age=$(cage intake_last_at)
	intake_why=$(cget intake_last_why)
	intake_busy=$(cget phase_in_flight)
	intake_phase=$(cget phase_label)
	fact agents_intake_age "${intake_age:-}"
	if [ -z "$intake_at" ]; then
		note agents.intake "no project has \`intake\` armed - conduct records no look at all in that state, whether it has never chosen work or was paused deliberately - so the fleet takes the work it is given and chooses none"
	elif [ -n "$intake_age" ] && [ "$intake_age" -gt 3600 ] && [ "$intake_busy" = 1 ]; then
		note agents.intake "conduct last looked for work ${intake_age}s ago and the cadence is 900s, because a look is skipped while a phase runs and one has been running throughout: ${intake_phase:-a phase in flight}. agents.phase_stuck is what grades a phase that never ends"
	elif [ -n "$intake_age" ] && [ "$intake_age" -gt 3600 ] && [ -z "$ap_n" ]; then
		# UNREADABLE IS NOT STOPPED. With windmill-db down the busy signal cannot
		# be asked for at all, and a fleet whose control plane is missing already
		# has findings of its own - warning here would be a second one for one
		# cause, which is what hoisting the measurement was meant to avoid.
		note agents.intake "conduct last looked for work ${intake_age}s ago and the cadence is 900s, but the suspended-step count could not be read - so a stopped pass and a round waiting on a person cannot be told apart from here. agents.approvals_pending names why it is unreadable"
	elif [ -n "$intake_age" ] && [ "$intake_age" -gt 3600 ] && [ "${ap_n:-0}" -gt 0 ]; then
		note agents.intake "conduct last looked for work ${intake_age}s ago and the cadence is 900s, because a look is also skipped while a round conduct opened is still open - and $ap_n flow step(s) are suspended, so one is. The fleet resumes the moment that round is answered; agents.approvals_pending is what grades one nobody answers"
	elif [ -n "$intake_age" ] && [ "$intake_age" -gt 3600 ]; then
		warn agents.intake "conduct last looked for work ${intake_age}s ago, the cadence is 900s, no phase is running and NOTHING is suspended - so the intake pass has stopped and the fleet will now sit idle looking exactly as it would with an empty backlog${intake_why:+ (last reason: $intake_why)}"
	elif [ -n "$intake_why" ]; then
		# HOLDING IS NOT A FAULT AND MUST NOT READ AS ONE. Every reason conduct
		# writes here is a decision it was told to make - the Review cap, the
		# quota window, an empty pool - so this stays `ok` and puts the reason in
		# the message. A fleet that is deliberately idle and a fleet that is
		# broken are told apart by the AGE above, never by this string.
		ok agents.intake "conduct looked ${intake_age:-?}s ago and started nothing: $intake_why"
	else
		ok agents.intake "conduct looked ${intake_age:-?}s ago and took work"
	fi
	# --------------------------------------------------------------------------
	# The model credential, and the one thing a podman secret cannot prove
	# --------------------------------------------------------------------------
	# THREE ARMS, AND THE THIRD IS WHY THIS EXISTS. That a token is in .env and
	# that a secret of the right name exists are both cheap to check and neither
	# is interesting on its own. What no other signal on this host can see is the
	# secret being OLDER than the .env it came from: the phases then authenticate
	# with the previous token while conduct paces with the new one, every
	# container is healthy, every unit is active, and the only symptom is a model
	# call failing for a reason that names none of this.
	#
	# NAMED FOR WHAT IT CAN PROVE, on agents.publish_configured's precedent. A
	# secret existing is not a token that still authenticates - a setup-token can
	# be revoked in a browser - so this is deliberately not called
	# model_credential_valid. The live proof is a model phase running.
	# `.UpdatedAt.Unix`, NOT `.UpdatedAt`, AND THAT IS THE WHOLE ARM. podman
	# renders the plain field as `2026-08-23 08:01:57.298203118 +0000 UTC` - a
	# numeric offset AND a zone name - which `date -d` rejects outright:
	# "invalid date". The guard below is written to skip an unparseable value
	# rather than compare an empty string, so the staleness arm read as PASS on a
	# genuinely stale secret and could never have fired. Caught by touching .env
	# and watching nothing happen, which is the only way this class shows up:
	# every other arm worked, and the one the check exists for was inert.
	cred_var=$(sed -n 's/^CLAUDE_RUNNER_OAUTH_TOKEN=//p' "$repo/.env" 2>/dev/null | tail -1)
	cred_updated=$(podman secret inspect conduct-claude-token --format '{{.UpdatedAt.Unix}}' 2>/dev/null || true)
	case "$cred_updated" in ''|*[!0-9]*) cred_updated="" ;; esac
	if [ -z "$cred_var" ]; then
		note agents.model_credential "no CLAUDE_RUNNER_OAUTH_TOKEN in .env - the fleet has no model credential, so no model phase can run"
		fact agents_model_credential 0 num
	elif [ -z "$cred_updated" ]; then
		warn agents.model_credential "the token is in .env and no podman secret carries it - every model phase fails at 'podman run' before its container starts; run ./bin/sync-podman-secrets.sh"
		fact agents_model_credential 0 num
	else
		cred_secret_epoch=$cred_updated
		cred_env_epoch=$(stat -c %Y "$repo/.env" 2>/dev/null || true)
		if [ -n "$cred_secret_epoch" ] && [ -n "$cred_env_epoch" ] &&
			[ "$cred_secret_epoch" -lt "$cred_env_epoch" ]; then
			warn agents.model_credential "the podman secret predates the last .env render by $(( (cred_env_epoch - cred_secret_epoch) / 60 ))m - phases would authenticate with the old token while conduct paces with the new one, and nothing else here would say so; run ./bin/sync-podman-secrets.sh"
			fact agents_model_credential 0 num
		else
			ok agents.model_credential "a model credential in .env and a podman secret no older than it - presence and freshness only; agents.model_credential_valid is the one that asks whether it still authenticates"
			fact agents_model_credential 1 num
		fi
	fi

	# --------------------------------------------------------------------------
	# And whether that credential is still accepted
	# --------------------------------------------------------------------------
	# THE CHECK ABOVE ENDS ITS OWN PASS MESSAGE BY SAYING THIS IS UNMEASURED, and
	# it was right to: a read of the filesystem establishes presence and
	# freshness and can establish nothing else. A revoked token then reads green
	# here, green in the podman secret, and fails twenty minutes into a phase -
	# with the fleet still taking work, because nothing upstream knows.
	#
	# ONLY 401 IS THE FINDING, AND THAT IS A DELIBERATE NARROWING. This is a
	# `claude setup-token` OAuth credential with scopes, and one of them has
	# already been measured answering 403 `user:profile` to an endpoint it was
	# not entitled to - a scope refusal from a token that authenticates
	# perfectly. So bin/probe-credentials.sh treats 401 as rejection and every
	# other answer as "it got past authentication", which is the only question
	# being asked. Reading 403 as revoked would warn for ever about a working
	# fleet, which is the shape docs/known-state.md's memoryTone entry is about.
	#
	# WARN RATHER THAN FAIL, and covered by AgentCheckWarning with no new rule -
	# every agents.* warn pages through that matcher. It must NOT join
	# AgentContainmentLost's regex: that rule is critical and is about a boundary,
	# and this is work not starting.
	cred_model_res=$(cred_get model_probe_result)
	cred_model_det=$(cred_get model_probe_detail)
	cred_model_age=$(cred_age_h model)
	fact agents_model_credential_probed_at "$(cred_get model_probe_at)"
	if [ -z "$cred_model_res" ]; then
		if [ "$uptime_s" -lt 86400 ]; then
			ok agents.model_credential_valid "no model credential probe recorded yet (up $((uptime_s / 60))m) - not yet due"
		else
			warn agents.model_credential_valid "the model credential has NEVER been probed, and this machine has been up $((uptime_s / 3600))h - check home-server-credential-probe.timer; host/systemd/README.md carries the one-time start"
		fi
	elif [ "$cred_model_res" = failed ]; then
		warn agents.model_credential_valid "the model credential is no longer accepted: $cred_model_det. Every phase will fail at its first model call and the fleet will keep taking work; re-run 'claude setup-token', put it in secrets/env.sops.env, then ./bin/render-env.sh and ./bin/sync-podman-secrets.sh"
	elif [ -n "$cred_model_age" ] && [ "$cred_model_age" -gt 48 ]; then
		warn agents.model_credential_valid "the model credential was last probed ${cred_model_age}h ago against a daily timer - the last answer was '$cred_model_res', and it is now old enough that it is not evidence about today"
	elif [ "$cred_model_res" = skipped ]; then
		note agents.model_credential_valid "the model credential was not probed ${cred_model_age:-?}h ago: $cred_model_det"
	else
		ok agents.model_credential_valid "the model API accepted the token ${cred_model_age:-?}h ago"
	fi

	fact agents_quota_rank "${q_rank:-}" num
	fact agents_quota_cleared "$q_cleared" num
	fact agents_quota_age_s "${q_age:-}" num
	# EMPTY WHEN THERE IS NO OVERRIDE, which `fact ... num` drops rather than
	# writing as 0 - the same distinction q_rank already makes for "no reading".
	fact agents_quota_override_at "${q_override_epoch:-}" num

	# 10800s is twice the phase scope's own RuntimeMaxSec. Past that the scope
	# should already have killed it, so this fires on the scope having failed
	# rather than on a slow phase - which is why it is not tuned to the phase.
	pif=$(cget phase_in_flight)
	p_age=$(cage phase_started_at)
	# FREE TEXT FOR A SENTENCE, NEVER A LABEL. The forbidden-label family is
	# worktree path, branch, PR number, job id and session id; this is that
	# family, and it stays in the message where prose belongs.
	p_label=$(cget phase_label)
	if [ ! -e "$conduct_state" ]; then
		note agents.phase_stuck "no marker - no phase can be in flight"
	elif [ "${pif:-0}" != 1 ]; then
		ok agents.phase_stuck "no phase in flight"
	elif [ -n "$p_age" ] && [ "$p_age" -gt 10800 ]; then
		warn agents.phase_stuck "a phase has been in flight for $((p_age / 60))m${p_label:+ ($p_label)} - past twice its scope's RuntimeMaxSec, so the scope that was meant to kill it did not; look for a runner that outlived it and a lease conduct will not reclaim"
	else
		ok agents.phase_stuck "a phase is in flight${p_age:+ (${p_age}s)}${p_label:+, $p_label}"
	fi
	fact agents_phase_in_flight "${pif:-}" num
	fact agents_phase_age_s "${p_age:-}" num

	# A LEAKED RUNNER IS WHAT bin/collect-metrics.py's ephemeral skip PROMISED
	# SOMEBODY WOULD WATCH: "a leaked runner is a container with this label that
	# outlived its transient scope". Those containers are deliberately absent
	# from every other container series, so nothing else can see one at all.
	#
	# {{.StartedAt}} is a unix epoch, so this is a subtraction rather than a date
	# parse. 7200s is RuntimeMaxSec plus slack - a runner past it outlived the
	# scope that was supposed to kill it, which is a different fault from a slow
	# phase and is what agents.phase_stuck above covers instead.
	#
	# IT FILTERS ON THE LABEL ALONE, AND SINCE 2026-08-24 THAT IS TWO FLEETS.
	# A CI lane carries io.home-server.ephemeral by necessity - without it the
	# 30-second collector would mint network series under a name that never
	# repeats - so this check sees `ci-*` containers as well as `conduct-*` ones.
	#
	# THE NUMBER STAYS 7200 AND THE MESSAGE WIDENED, which is the deliberate half.
	# A lane's scope carries RuntimeMaxSec=5400 and its driver tears an idle
	# registration down at 1800s, so a healthy lane cannot reach this ceiling -
	# which is precisely why bin/github-runner.sh's idle timeout is not an
	# optimisation. Raising the number to "make room" for CI would have blinded
	# the check for the agent fleet too, on a shared threshold neither fleet owns.
	leaked=$(podman ps --filter label=io.home-server.ephemeral \
		--format '{{.Names}} {{.StartedAt}}' 2>/dev/null |
		awk -v now="$(date +%s)" -v max=7200 \
			'$2 ~ /^[0-9]+$/ && now - $2 > max {printf " %s", $1}')
	fact agents_runners_leaked "$(printf '%s' "$leaked" | wc -w)" num
	if [ -n "$leaked" ]; then
		warn agents.runners_leaked "ephemeral container(s) past their scope's ceiling:$leaked - the transient scope is meant to kill one at RuntimeMaxSec and these outlived it; 'podman rm -f' them, then look at why nothing reclaimed them. TWO FLEETS CARRY THIS LABEL: a conduct-* name is conduct's reconciler, a ci-* name is bin/github-runner.sh - see docs/ci.md"
	else
		ok agents.runners_leaked "${eph_n:-0} ephemeral container(s), none past its scope's ceiling"
	fi

	# COUNTED, NEVER RECONCILED BY NAME. conduct's SQLite state is what knows
	# which worktree belongs to which lease, and this file has no business
	# opening it - so the marker publishes a count and this compares two numbers.
	# More directories than leases is a reap that did not happen; the reverse is
	# conduct's own problem and it says so itself.
	wt_dir="$fleet_root/worktrees"
	wt_n=$(find "$wt_dir" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | wc -l)
	wt_claimed=$(cget worktrees)
	case "$wt_claimed" in ''|*[!0-9]*) wt_claimed="" ;; esac
	fact agents_worktrees "${wt_n:-0}" num
	if [ ! -d "$wt_dir" ]; then
		note agents.worktree_orphans "$wt_dir does not exist yet - conduct has made no worktree"
	elif [ -z "$wt_claimed" ]; then
		note agents.worktree_orphans "$wt_n worktree director(ies) on disk, and no marker to compare them against"
	elif [ "$wt_n" -le "$wt_claimed" ]; then
		ok agents.worktree_orphans "$wt_n worktree director(ies), all of them claimed"
	else
		warn agents.worktree_orphans "$wt_n worktree director(ies) on disk against $wt_claimed conduct claims - the difference is 1.25 GB of node_modules and .venv each that nothing will ever reap; 'rm -rf' them once conduct is stopped"
	fi

	# --------------------------------------------------------------------------
	# The control plane, read out of its own database
	# --------------------------------------------------------------------------
	# `wm_up` and the suspended-step count are measured ABOVE, beside
	# agents.intake, because that check needs the same answer - see the hoist
	# there. What is left here is the grading.
	#
	# v2_job_queue.suspend IS THE PREDICATE, measured against the live schema
	# rather than guessed: it is an int holding how many approvals a suspended
	# job still needs, and resume_job holds the signed rows that answer them.
	#
	# THE AGE IS THE FINDING, NOT THE COUNT. Windmill notifies once, when the job
	# suspends, and never repeats it - so an approval nobody saw waits for ever
	# while everything reads green. A pending approval is normal; a twelve-hour
	# old one means the notification was missed.
	#
	# IT COUNTS CONDUCT'S STEPS TOO, since 2026-08-22, and the wording below says
	# so rather than pretending otherwise. Work reaches conduct as a suspended step
	# on the same mechanism the human gates use, so `suspend > 0` cannot tell the
	# two apart in SQL. In practice a conduct step is claimed within one 60s poll,
	# so anything old enough to reach the 12h threshold is genuinely stuck whoever
	# it was waiting on - which is the finding either way.
	if [ -z "$wm_up" ]; then
		fact agents_approvals_pending ""
		note agents.approvals_pending "windmill-db is not running, so pending approvals cannot be read"
	else
		fact agents_approvals_pending "${ap_n:-}" num
		if [ -z "$ap_n" ]; then
			note agents.approvals_pending "the suspended-job count could not be read - not measured"
		elif [ "$ap_n" -eq 0 ]; then
			ok agents.approvals_pending "nothing is suspended - no gate waiting on a human, and no step waiting on conduct"
		elif [ "$ap_age" -gt 43200 ]; then
			warn agents.approvals_pending "$ap_n suspended step(s), the oldest for $((ap_age / 3600))h - conduct claims its own within one 60s poll, so at this age it is a human gate nobody saw. Windmill notified once when it suspended and nothing repeats that, so this is the only thing that will say so"
		else
			ok agents.approvals_pending "$ap_n suspended step(s) - a human gate, or one conduct has not polled for yet - oldest $((ap_age / 3600))h"
		fi
	fi

	# THE CONTROL FLOW IS SEPARABLE, WHICH THE CHECK ABOVE SAYS IT IS NOT - and
	# both statements are true. `suspend > 0` cannot tell a human gate from a
	# conduct step INSIDE f/agents/ship, which is what that comment is about.
	# But `v2_job.runnable_path` names the flow and `v2_job.args` carries the
	# action, so a command posted from the dashboard separates outright. Measured
	# against the live schema, not read off a doc page.
	#
	# WHAT THIS WATCHES IS A DEFECT THAT LOOKED EXACTLY LIKE HEALTH. conduct's
	# poll loop is single-threaded and a phase blocks it - and `_await_phase`
	# calls `serve.refresh(ok=True)` every 15s while blocked, so `last_ok_at`
	# stayed two seconds old through nineteen minutes of not polling. On
	# 2026-08-28 a disarm waited 32 minutes with every signal on this host green
	# and nothing anywhere able to say so. conduct now answers control steps from
	# inside the phase wait, so a command sitting here means that stopped working.
	#
	# `restart` IS EXCLUDED BECAUSE ITS WAIT IS DELIBERATE. It cancels a flow and
	# starts another, which conduct must not do from inside the phase whose flow
	# that is - so it is applied at the phase boundary by design, and alerting on
	# it would be alerting on a decision. Excluded here rather than absorbed into
	# a threshold big enough to hide the real thing.
	if [ -z "$wm_up" ]; then
		fact agents_control_lag_seconds ""
		note agents.control_lag "windmill-db is not running, so a waiting command cannot be read"
	else
		cl_sql="select count(*), coalesce(max(extract(epoch from (now() - q.created_at)))::bigint, 0) from v2_job_queue q join v2_job j on j.id = q.id where q.suspend > 0 and j.runnable_path = 'f/agents/control' and coalesce(j.args->>'action', '') <> 'restart'"
		cl_row=$(podman exec -e CL_SQL="$cl_sql" windmill-db \
			sh -c 'psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -Atc "$CL_SQL"' 2>/dev/null)
		cl_n=${cl_row%%|*}
		cl_age=${cl_row##*|}
		case "$cl_n" in ''|*[!0-9]*) cl_n="" ;; esac
		case "$cl_age" in ''|*[!0-9]*) cl_age=0 ;; esac
		if [ -z "$cl_n" ]; then
			fact agents_control_lag_seconds ""
			note agents.control_lag "the waiting-command age could not be read - not measured"
		else
			fact agents_control_lag_seconds "$cl_age" num
			if [ "$cl_n" -eq 0 ]; then
				ok agents.control_lag "no command is waiting on conduct"
			elif [ "$cl_age" -gt 300 ]; then
				warn agents.control_lag "$cl_n command(s) waiting on conduct, the oldest for $((cl_age / 60))m - conduct answers intake and holds from inside the phase wait, so at this age it has stopped polling. Its heartbeat cannot show this: the phase wait refreshes it every 15s whether or not the loop is looking at anything"
			else
				ok agents.control_lag "$cl_n command(s) waiting on conduct, oldest ${cl_age}s - inside the pass it answers them on"
			fi
		fi
	fi

	# IS THE ROUND BROWSER BEING FED AT ALL? Whether it says anything it should
	# not is a DIFFERENT question with a different answer, and it lives in the
	# Secrets section - see secrets.rendered_documents. Splitting them is not
	# tidiness: every check in this section is WARN or NOTE by charter, because
	# bin/reboot-host.sh refuses to act on a host this battery calls unhealthy
	# and nothing an agent fleet does wrong is fixed by a reboot. A leaked
	# credential in a served file IS worth a FAIL, so it cannot be graded here.
	rd_dir="${DOCKER_VOLUME_CACHE:-/var/home-server/cache}/dashboard"
	rd_n=$(find "$rd_dir" -maxdepth 1 -name 'round-*.json' -type f 2>/dev/null | wc -l)
	rd_bytes=$(find "$rd_dir" -maxdepth 1 -name 'round-*.json' -type f \
		-printf '%s\n' 2>/dev/null | awk '{s += $1} END {print s + 0}')
	fact agents_round_documents "${rd_n:-0}" num
	fact agents_round_bytes "${rd_bytes:-0}" num
	if [ "${rd_n:-0}" -eq 0 ]; then
		# ABSENT IS NOT HEALTHY AND IS NOT A FAULT EITHER. It is the ordinary
		# state for a few minutes after a deploy and the permanent state if the
		# source is failing, and those must not read alike - so this says which
		# one it cannot tell rather than passing at zero.
		note agents.round_detail "no round documents yet - ordinary for a few minutes after a deploy, and what a silently failing render also looks like; see home_server_collector_source_up{source=\"round_detail\"}"
	else
		ok agents.round_detail "$rd_n round document(s), $((rd_bytes / 1024))KB - the board can show what those rounds did"
	fi

	# 2048MB IS ABOUT A HUNDRED TIMES TODAY'S 18MB, and the slack is the point:
	# what this catches is job logs and completed-job rows accumulating, which
	# arrives in hundreds of megabytes rather than in dozens. It shares nvme0n1p4
	# with config/, the metrics store and /var/backups, and that disk has no
	# redundancy.
	wdb_ceiling_mb=2048
	if [ -z "$wm_up" ]; then
		fact agents_windmill_db_mb ""
		note agents.windmill_db_size "windmill-db is not running, so its size cannot be read"
	else
		wdb_b=$(podman exec -e DB_SQL="select pg_database_size(current_database())" windmill-db \
			sh -c 'psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -Atc "$DB_SQL"' 2>/dev/null)
		case "$wdb_b" in ''|*[!0-9]*) wdb_b="" ;; esac
		wdb_mb=""
		[ -z "$wdb_b" ] || wdb_mb=$(( wdb_b / 1048576 ))
		fact agents_windmill_db_mb "${wdb_mb:-}" num
		if [ -z "$wdb_mb" ]; then
			note agents.windmill_db_size "pg_database_size could not be read - not measured"
		elif [ "$wdb_mb" -le "$wdb_ceiling_mb" ]; then
			ok agents.windmill_db_size "the Windmill database is ${wdb_mb}MB of the ${wdb_ceiling_mb}MB budget"
		else
			warn agents.windmill_db_size "the Windmill database is ${wdb_mb}MB, over the ${wdb_ceiling_mb}MB budget - look at job-log retention before it competes with config/ and the metrics store for a disk with no redundancy"
		fi
	fi

	# THE SECOND CHECKOUT, and it drifts for the same reason the first one does.
	# /var/agents holds conduct's own code, deployed the same way this repository
	# is - git pull, no copy step - so an edit made over ssh is silently clobbered
	# by the next pull, or blocks it. The checkout section above says all of this
	# about /var/home-server; this is the same failure one directory over, and
	# nothing else looks at it.
	agents_repo=/var/agents
	if [ ! -d "$agents_repo/.git" ]; then
		fact agents_checkout_dirty ""
		note agents.checkout_drift "$agents_repo is not a checkout yet - conduct's code lands there when it ships"
	else
		ad_dirty=$(git -C "$agents_repo" status --porcelain 2>/dev/null | wc -l)
		fact agents_checkout_dirty "${ad_dirty:-0}" num
		if [ "${ad_dirty:-0}" -eq 0 ]; then
			ok agents.checkout_drift "$agents_repo is clean"
		else
			warn agents.checkout_drift "$agents_repo has $ad_dirty uncommitted change(s) - the next 'git pull' there will refuse or clobber them, and the orchestrator running is not the orchestrator in git"
		fi
	fi

	# THE MIRROR, WHICH LOOKS FINE WHEN IT HAS STOPPED. cache/conduct/mirrors/ is
	# where every phase worktree is cloned from and where conduct verify takes the
	# base of every diff, and it is fetched nightly by
	# home-server-mirror-update.timer over a read-only deploy key.
	#
	# A MIRROR THAT STOPPED FETCHING IS INDISTINGUISHABLE FROM ONE NOBODY HAS
	# PUSHED TO. Its refs are valid, every clone made from it works, every phase
	# runs - and the diff a human is asked to approve is against a base GitHub has
	# moved past. conduct/verify.py refuses at 72h, which is the backstop rather
	# than the detector: by then three nightly fetches have failed and nothing has
	# said so. FETCH_HEAD's mtime is the durable record, written by the fetch
	# itself, which is what this repository's own rule asks of every automated job.
	#
	# 36h, not 24. The timer is daily with a 5-minute jitter, so one missed night
	# is a real signal and one late run is not - the same reasoning as the backup
	# ages one section over.
	mirror_root="${DOCKER_VOLUME_CACHE:-/var/home-server/cache}/conduct/mirrors"
	mf_oldest="" mf_stale="" mf_n=0
	if [ ! -d "$mirror_root" ]; then
		fact agents_mirror_age_s ""
		note agents.mirror_fresh "$mirror_root does not exist yet - conduct has no project mirror"
	else
		for mf_repo in "$mirror_root"/*.git; do
			[ -d "$mf_repo" ] || continue
			mf_n=$((mf_n + 1))
			# FETCH_HEAD, not HEAD and not the newest ref. A fetch that brings
			# nothing down still writes FETCH_HEAD, so this dates the ATTEMPT -
			# and "nothing changed upstream" must not read as "the timer stopped".
			mf_head="$mf_repo/FETCH_HEAD"
			if [ ! -f "$mf_head" ]; then
				mf_stale="$mf_stale ${mf_repo##*/}(never)"
				continue
			fi
			mf_age=$(( $(date +%s) - $(stat -c %Y "$mf_head" 2>/dev/null || echo 0) ))
			if [ -z "$mf_oldest" ] || [ "$mf_age" -gt "$mf_oldest" ]; then
				mf_oldest=$mf_age
			fi
			if [ "$mf_age" -gt 129600 ]; then
				mf_stale="$mf_stale ${mf_repo##*/}($((mf_age / 3600))h)"
			fi
		done
		fact agents_mirror_age_s "${mf_oldest:-}" num
		if [ "$mf_n" -eq 0 ]; then
			note agents.mirror_fresh "no mirror under $mirror_root - conduct has cloned none yet"
		elif [ -n "$mf_stale" ]; then
			warn agents.mirror_fresh "mirror(s) not fetched recently:$mf_stale - every diff conduct verify measures is against a base GitHub has moved past, and it refuses outright at 72h; 'systemctl --user start home-server-mirror-update.service' and read its journal, the usual cause is the deploy key"
		else
			ok agents.mirror_fresh "$mf_n mirror(s), oldest fetched $((${mf_oldest:-0} / 3600))h ago"
		fi
	fi

	# CAN THE FLEET PUBLISH AT ALL, and this check is named for what it can prove
	# rather than for what you would like to know. A file existing is not a
	# write-capable deploy key and a row in Windmill's `variable` table is not an
	# unexpired token, so `publish_ready` would have been a promise this cannot
	# keep - it would read green for the whole window between a fine-grained PAT
	# expiring and somebody pressing Approve after forty minutes of compute.
	#
	# THE LIVE PROOF IS DELIBERATELY ELSEWHERE, and the precedent is
	# agents.runner_isolation: an hourly `git push --dry-run` would be 8,760
	# authentications against GitHub a year to detect a credential that changes
	# about never. The write direction is proved in host/systemd/README.md's setup
	# loop, and token expiry is surfaced by the flow step itself from GitHub's own
	# github-authentication-token-expiration response header - by the one caller
	# that holds the token and can therefore ask.
	#
	# WHAT IT DOES CATCH: a key that was never made, one that a restore or an
	# editor left group-readable (ssh refuses a 0644 key and says nothing useful),
	# one with a passphrase (there is no agent under a systemd --user unit, so the
	# push hangs), and the browser-reachable kill switch having been pulled.
	pk_path="${HOME}/.ssh/upskald_push"
	pk_state="" pk_mode=""
	if [ ! -f "$pk_path" ]; then
		pk_state="no push key at $pk_path"
	else
		pk_mode=$(stat -c %a "$pk_path" 2>/dev/null || echo "?")
		case "$pk_mode" in
		600|400) : ;;
		*) pk_state="the push key is mode $pk_mode; ssh refuses anything more open" ;;
		esac
		# A PASSPHRASE IS A HANG, NOT AN ERROR. `ssh-keygen -y -P ""` answers the
		# public half for an unencrypted key and fails for an encrypted one, and
		# it never touches the network.
		if [ -z "$pk_state" ] && ! ssh-keygen -y -P "" -f "$pk_path" >/dev/null 2>&1; then
			pk_state="the push key has a passphrase, and a systemd --user unit has no agent to answer it"
		fi
	fi

	pr_var=""
	if [ -z "$(podman ps --filter name=^windmill-db$ --format '{{.Names}}' 2>/dev/null)" ]; then
		pr_var="unknown"
	else
		var_sql="select count(*) from variable where path = 'f/agents/github_pr_token'"
		pr_var=$(podman exec -e VAR_SQL="$var_sql" windmill-db \
			sh -c 'psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -Atc "$VAR_SQL"' 2>/dev/null)
		pr_var="${pr_var:-unknown}"
	fi

	if [ -n "$pk_state" ]; then
		fact agents_publish_configured 0 num
		warn agents.publish_configured "$pk_state - conduct verify will pass and then refuse to publish, see host/systemd/README.md"
	elif [ "$pr_var" = "unknown" ]; then
		fact agents_publish_configured 0 num
		note agents.publish_configured "the push key is present and windmill-db is not running, so the pull-request token cannot be read"
	elif [ "$pr_var" = "0" ]; then
		fact agents_publish_configured 0 num
		warn agents.publish_configured "the push key is present but f/agents/github_pr_token is absent from the Windmill workspace - the kill switch is pulled, so an approved run errors instead of opening a pull request. Deliberate is fine; forgotten is not"
	else
		fact agents_publish_configured 1 num
		ok agents.publish_configured "a push key at mode $pk_mode with no passphrase, and a pull-request token in the workspace - presence only; agents.publish_credential_valid is the one that asks whether either still authenticates"
	fi

	# --------------------------------------------------------------------------
	# And whether either of them is still accepted
	# --------------------------------------------------------------------------
	# THE MOST EXPENSIVE PLACE IN THE PIPELINE TO FIND OUT. Publishing is the
	# LAST step: a round has planned, changed, gated and paid for three model
	# phases before it reaches the push, so a refused key costs the whole run
	# rather than the minute it would have cost at the start.
	#
	# A DAILY `git ls-remote`, NOT AN HOURLY ONE, and the distinction is the
	# whole reason this is a check over a marker rather than a call from here.
	# The comment on agents.publish_configured rejected a live probe on the
	# explicit grounds of "~8,760 GitHub auths a year for a credential that
	# almost never changes" - which is an objection to the cadence, and a correct
	# one. 365 is a different number. It also does not replace the
	# github-authentication-token-expiration header the publish flow already
	# reads; that is the exact answer at the exact moment, and this is the one
	# that arrives before the round starts.
	#
	# HALF-PROVEN IS A REAL ANSWER HERE. Windmill stores a secret workspace
	# variable encrypted, so what the probe can read back is not usable as a
	# bearer token - it says so and grades the push key alone rather than
	# implying it proved both.
	cred_pub_res=$(cred_get publish_probe_result)
	cred_pub_det=$(cred_get publish_probe_detail)
	cred_pub_age=$(cred_age_h publish)
	fact agents_publish_probed_at "$(cred_get publish_probe_at)"
	if [ -z "$cred_pub_res" ]; then
		if [ "$uptime_s" -lt 86400 ]; then
			ok agents.publish_credential_valid "no publish credential probe recorded yet (up $((uptime_s / 60))m) - not yet due"
		else
			warn agents.publish_credential_valid "the publish credentials have NEVER been probed, and this machine has been up $((uptime_s / 3600))h - check home-server-credential-probe.timer; host/systemd/README.md carries the one-time start"
		fi
	elif [ "$cred_pub_res" = failed ]; then
		warn agents.publish_credential_valid "a publish credential is no longer accepted: $cred_pub_det. A round would plan, change and gate green, then fail at the one step that leaves the host; see host/systemd/README.md for the key and docs/agents.md for the token"
	elif [ -n "$cred_pub_age" ] && [ "$cred_pub_age" -gt 48 ]; then
		warn agents.publish_credential_valid "the publish credentials were last probed ${cred_pub_age}h ago against a daily timer - the last answer was '$cred_pub_res', and it is now old enough that it is not evidence about today"
	elif [ "$cred_pub_res" = skipped ]; then
		note agents.publish_credential_valid "the publish credentials were not probed ${cred_pub_age:-?}h ago: $cred_pub_det"
	else
		ok agents.publish_credential_valid "$cred_pub_det (${cred_pub_age:-?}h ago)"
	fi

	# --------------------------------------------------------------------------
	# Continuous integration. The CI lanes, their ceiling and their containment.
	# --------------------------------------------------------------------------
	# WARN OR NOTE, NEVER FAIL, on the Agents section's charter and for the same
	# reason: bin/reboot-host.sh refuses to act on a host this battery calls
	# unhealthy, and nothing a CI lane does wrong is fixed by a reboot. A lane
	# that has stopped taking jobs must never be why an OS security update does
	# not get applied.
	#
	# THE LANES ARE INVISIBLE TO EVERY OTHER READER ON THIS HOST, and that is why
	# this section has to exist rather than being covered by the container
	# checks. A lane carries io.home-server.ephemeral, so bin/collect-metrics.py
	# skips it - correct, because its name never repeats and the series would
	# accumulate under an unbounded label in a 400-day store. The consequence is
	# that a wedged lane produces no series, no failed unit and no unhealthy
	# container. That is the Windmill-worker trap exactly: work just queues. So
	# the lane's own marker is the signal, and these checks read it.
	fleet_off=""
	say ci "Continuous integration"

	ci_lanes_enabled=""
	ci_lanes_failed=""
	ci_lanes_active=0
	for l in 1 2 3 4 5; do
		u="home-server-github-runner@$l.service"
		[ "$(systemctl --user is-enabled "$u" 2>/dev/null)" = enabled ] || continue
		ci_lanes_enabled="$ci_lanes_enabled $l"
		case "$(systemctl --user is-active "$u" 2>/dev/null)" in
			active) ci_lanes_active=$((ci_lanes_active + 1)) ;;
			*)      ci_lanes_failed="$ci_lanes_failed $l" ;;
		esac
	done
	fact github_runner_lanes_active "$ci_lanes_active" num
	fact github_runner_lanes_failed "$(printf '%s' "$ci_lanes_failed" | wc -w)" num

	if [ -z "$ci_lanes_enabled" ]; then
		note ci.lanes_alive "no CI lane is enabled - this host runs no self-hosted GitHub Actions jobs"
	elif [ -z "$ci_lanes_failed" ]; then
		ok ci.lanes_alive "$ci_lanes_active CI lane(s) enabled and active"
	else
		# A LANE COMES TO REST RATHER THAN LOOPING, which is the whole point of
		# the start limit on that unit, so `failed` here is a deliberate end
		# state and the driver's exit code says which. 3 is configuration, 4 is
		# a missing image, 5 is a credential GitHub rejected, 6 is a bad runner
		# group. None of them is fixed by waiting.
		warn ci.lanes_alive "CI lane(s)$ci_lanes_failed are not active - read 'systemctl --user status home-server-github-runner@<n>' for the exit code: 3 configuration, 4 missing image, 5 credential rejected, 6 bad runner group. A lane comes to rest deliberately rather than retrying a state a restart cannot fix."
	fi

	# --------------------------------------------------------------------------
	# The markers.
	# --------------------------------------------------------------------------
	# READ FROM THE FILES THE DRIVERS WRITE, one per lane, because a whole-file
	# rewrite needs a single owner and two drivers sharing one file is a race
	# that loses samples silently.
	ci_hb_worst=""
	ci_jobs_today=0
	ci_in_flight=0
	ci_job_age=""
	ci_disk_worst=""
	ci_disk_lane=""
	ci_version=""
	ci_version_lane=""
	ci_quick_worst=0
	ci_quick_lane=""
	ci_refused=""
	ci_refused_lane=""
	ci_markers=0
	ci_mem_peak=""
	ci_mem_lane=""
	ci_pids_peak=""
	ci_mem_max_ev=0
	ci_oom=0
	ci_resets=0
	ci_reset_at=""
	ci_reset_reason=""
	ci_store_jobs=""
	for l in 1 2 3 4 5; do
		m="${HOME:-/var/home/core}/.cache/home-server/ci-state-$l"
		[ -f "$m" ] || continue
		ci_markers=$((ci_markers + 1))

		hb=$(sed -n 's/^heartbeat_at=//p' "$m" 2>/dev/null | tail -1)
		if [ -n "$hb" ]; then
			hb_e=$(date -d "$hb" +%s 2>/dev/null)
			if [ -n "${hb_e:-}" ]; then
				hb_age=$(( $(date +%s) - hb_e ))
				if [ -z "$ci_hb_worst" ] || [ "$hb_age" -gt "$ci_hb_worst" ]; then
					ci_hb_worst="$hb_age"
				fi
			fi
		fi

		jt=$(sed -n 's/^jobs_today=//p' "$m" 2>/dev/null | tail -1)
		case "$jt" in ''|*[!0-9]*) ;; *) ci_jobs_today=$((ci_jobs_today + jt)) ;; esac

		if [ "$(sed -n 's/^job_in_flight=//p' "$m" 2>/dev/null | tail -1)" = 1 ]; then
			ci_in_flight=$((ci_in_flight + 1))
			js=$(sed -n 's/^job_started_at=//p' "$m" 2>/dev/null | tail -1)
			if [ -n "$js" ]; then
				js_e=$(date -d "$js" +%s 2>/dev/null)
				if [ -n "${js_e:-}" ]; then
					ja=$(( $(date +%s) - js_e ))
					if [ -z "$ci_job_age" ] || [ "$ja" -gt "$ci_job_age" ]; then
						ci_job_age="$ja"
					fi
				fi
			fi
		fi

		dm=$(sed -n 's/^lane_disk_mb=//p' "$m" 2>/dev/null | tail -1)
		case "$dm" in
			''|*[!0-9]*) ;;
			*) if [ -z "$ci_disk_worst" ] || [ "$dm" -gt "$ci_disk_worst" ]; then
					ci_disk_worst="$dm"; ci_disk_lane="$l"
				fi ;;
		esac

		# THE HIGH-WATER MARKS, WORST LANE WINS. Each is a maximum the driver
		# already keeps across every job that lane has run, so this is picking
		# the worse of two lifetimes rather than sampling anything.
		mp=$(sed -n 's/^lane_mem_peak_mb=//p' "$m" 2>/dev/null | tail -1)
		case "$mp" in
			''|*[!0-9]*) ;;
			*) if [ -z "$ci_mem_peak" ] || [ "$mp" -gt "$ci_mem_peak" ]; then
					ci_mem_peak="$mp"; ci_mem_lane="$l"
				fi ;;
		esac

		pp=$(sed -n 's/^lane_pids_peak=//p' "$m" 2>/dev/null | tail -1)
		case "$pp" in
			''|*[!0-9]*) ;;
			*) if [ -z "$ci_pids_peak" ] || [ "$pp" -gt "$ci_pids_peak" ]; then
					ci_pids_peak="$pp"
				fi ;;
		esac

		me=$(sed -n 's/^lane_mem_max_events=//p' "$m" 2>/dev/null | tail -1)
		case "$me" in ''|*[!0-9]*) ;; *) ci_mem_max_ev=$((ci_mem_max_ev + me)) ;; esac
		ok_=$(sed -n 's/^lane_oom_kills=//p' "$m" 2>/dev/null | tail -1)
		case "$ok_" in ''|*[!0-9]*) ;; *) ci_oom=$((ci_oom + ok_)) ;; esac

		sr=$(sed -n 's/^store_resets=//p' "$m" 2>/dev/null | tail -1)
		case "$sr" in ''|*[!0-9]*) ;; *) ci_resets=$((ci_resets + sr)) ;; esac
		sj=$(sed -n 's/^store_jobs=//p' "$m" 2>/dev/null | tail -1)
		case "$sj" in
			''|*[!0-9]*) ;;
			*) if [ -z "$ci_store_jobs" ] || [ "$sj" -gt "$ci_store_jobs" ]; then
					ci_store_jobs="$sj"
				fi ;;
		esac

		# ONLY A HEAL IS KEPT, and the newest one wins. A window reset is the
		# design working on a schedule and a budget reset is a disk fact; a heal
		# is the `services:` failure having come back, which is the only one of
		# the three anybody needs to be told about.
		rr=$(sed -n 's/^last_reset_reason=//p' "$m" 2>/dev/null | tail -1)
		if [ "$rr" = heal ]; then
			ra=$(sed -n 's/^last_reset_at=//p' "$m" 2>/dev/null | tail -1)
			if [ -z "$ci_reset_at" ] || [ "$ra" \> "$ci_reset_at" ]; then
				ci_reset_at="$ra"; ci_reset_reason="lane $l"
			fi
		fi

		# THE OLDEST LANE IS THE ONE GITHUB REFUSES FIRST, so the lowest version
		# wins rather than whichever lane was read last.
		rv=$(sed -n 's/^runner_version=//p' "$m" 2>/dev/null | tail -1)
		case "$rv" in
			''|unknown) ;;
			*) if [ -z "$ci_version" ] ||
				[ "$(printf '%s\n%s\n' "$rv" "$ci_version" | sort -V | head -1)" = "$rv" ]; then
					ci_version="$rv"; ci_version_lane="$l"
				fi ;;
		esac

		qe=$(sed -n 's/^quick_exits=//p' "$m" 2>/dev/null | tail -1)
		case "$qe" in
			''|*[!0-9]*) ;;
			*) if [ "$qe" -gt "$ci_quick_worst" ]; then
					ci_quick_worst="$qe"; ci_quick_lane="$l"
				fi ;;
		esac

		# A refusal counts for an hour: long enough for the hourly run to see
		# one, short enough that a re-seeded lane clears on its own.
		rfa=$(sed -n 's/^runner_refused_at=//p' "$m" 2>/dev/null | tail -1)
		if [ -n "$rfa" ]; then
			rfa_e=$(date -d "$rfa" +%s 2>/dev/null)
			if [ -n "${rfa_e:-}" ] && [ $(( $(date +%s) - rfa_e )) -le 3600 ]; then
				ci_refused=$(sed -n 's/^runner_refused=//p' "$m" 2>/dev/null | tail -1)
				ci_refused_lane="$l"
			fi
		fi
	done

	fact github_runner_jobs_today "$ci_jobs_today" num
	fact github_runner_job_in_flight "$ci_in_flight" num
	fact github_runner_job_age_s "${ci_job_age:-}" num
	fact github_runner_disk_mb "${ci_disk_worst:-}" num
	fact github_runner_heartbeat_age_s "${ci_hb_worst:-}" num
	fact github_runner_mem_peak_mb "${ci_mem_peak:-}" num
	fact github_runner_pids_peak "${ci_pids_peak:-}" num
	fact github_runner_mem_max_events "$ci_mem_max_ev" num
	fact github_runner_oom_kills "$ci_oom" num
	fact github_runner_store_resets "$ci_resets" num

	if [ "$ci_markers" -eq 0 ]; then
		note ci.heartbeat "no CI lane has written a marker - none has run yet"
	elif [ -z "$ci_hb_worst" ]; then
		warn ci.heartbeat "a CI lane marker exists with no parseable heartbeat_at - the driver wrote it and something truncated it"
	elif [ "$ci_hb_worst" -le 300 ]; then
		ok ci.heartbeat "every CI lane wrote its marker within ${ci_hb_worst}s"
	else
		# THE POLL IS 30 SECONDS, so 300 is ten missed rounds - a driver wedged
		# mid-call rather than a slow one. A lane whose unit is active while its
		# marker has gone stale is the shape nothing else on this host can see.
		warn ci.heartbeat "the stalest CI lane marker is ${ci_hb_worst}s old against a 30s poll - the unit may be active while the driver is wedged; read 'journalctl --user -u home-server-github-runner@<n>'"
	fi

	# A JOB PAST TWICE ITS SCOPE'S CEILING, which mirrors agents.phase_stuck. The
	# scope carries RuntimeMaxSec=5400 and is supposed to kill a lane at it, so
	# this is "the thing that should have stopped it did not" rather than "a slow
	# job", which are different faults with different fixes.
	if [ "$ci_in_flight" -eq 0 ]; then
		ok ci.job_stuck "no CI job in flight"
	elif [ -z "$ci_job_age" ]; then
		ok ci.job_stuck "$ci_in_flight CI job(s) in flight"
	elif [ "$ci_job_age" -le 10800 ]; then
		ok ci.job_stuck "$ci_in_flight CI job(s) in flight, oldest ${ci_job_age}s"
	else
		warn ci.job_stuck "a CI job has been in flight ${ci_job_age}s, past twice its scope's RuntimeMaxSec - the transient scope was meant to kill it and did not; 'systemctl --user list-units --type=scope' and look for ci-lane-*"
	fi

	# The lane's own budget, so the driver's own garbage collection is visible
	# before it has to act rather than only after.
	if [ -z "$ci_disk_worst" ]; then
		note ci.lane_disk "no CI lane has reported its disk use yet"
	elif [ "$ci_disk_worst" -le "${GITHUB_RUNNER_LANE_MAX_MB:-16384}" ]; then
		ok ci.lane_disk "the largest CI lane holds ${ci_disk_worst}MB of its ${GITHUB_RUNNER_LANE_MAX_MB:-16384}MB budget"
	else
		warn ci.lane_disk "CI lane $ci_disk_lane holds ${ci_disk_worst}MB, over its ${GITHUB_RUNNER_LANE_MAX_MB:-16384}MB budget - the driver clears work, tmp and the nested image store at the top of its next cycle, so this clears itself unless the budget is simply too small"
	fi

	# The ceilings, read back from what jobs actually used.
	# --------------------------------------------------------------------------
	# host/systemd/app-ci.slice SIZES THREE LANES ON A 15.8 GB HOST, and names its
	# own failure mode as silence. The driver keeps memory.peak and pids.peak off
	# each transient scope - the only
	# window there is, since --collect removes the scope the moment the container
	# exits - so this grades the ceilings against the load rather than against
	# the file that declares them.
	#
	# GRADED ON THE EVENTS, NOT ON THE PEAK, AND THE DIFFERENCE IS THE WHOLE
	# POINT. memory.peak includes page cache, so a lane sitting at its ceiling
	# having just run `uv sync` and `bun install` is reclaim working exactly as
	# MemoryHigh intends - app-agents.slice records that same reading being
	# misread once already. `memory.events max` is the hard ceiling actually
	# binding, and oom_kill is the kernel having chosen a victim.
	ci_mem_ceiling=3584
	ci_pids_ceiling=1024
	if [ -z "$ci_mem_peak" ] && [ "$ci_markers" -gt 0 ]; then
		note ci.lane_headroom "no CI lane has recorded a scope peak yet - a lane records one when it finishes a job, so this clears itself after the next one"
	elif [ -z "$ci_mem_peak" ]; then
		note ci.lane_headroom "no CI lane has run, so nothing has been measured against the ceilings"
	elif [ "$ci_oom" -gt 0 ]; then
		bad ci.lane_headroom "the kernel has killed $ci_oom process(es) in a CI lane for breaching MemoryMax - a job died for a reason its own log will not explain. Raise MemoryMax on the scope in bin/github-runner.sh AND MemoryHigh/MemoryMax on host/systemd/app-ci.slice together: five lanes at the scope ceiling already exceed the slice by 3,328M, so raising one alone moves which limit binds without adding headroom."
	elif [ "$ci_mem_max_ev" -gt 0 ]; then
		warn ci.lane_headroom "a CI lane has hit MemoryMax $ci_mem_max_ev time(s) - allocation was refused at the hard ceiling rather than throttled at MemoryHigh, which is the reading that justifies raising it. Lane $ci_mem_lane peaked at ${ci_mem_peak}MB of ${ci_mem_ceiling}MB; read 'anon' against 'inactive_file' in the scope's memory.stat before changing a number."
	elif [ -n "$ci_pids_peak" ] && [ "$ci_pids_peak" -gt "$(( ci_pids_ceiling * 8 / 10 ))" ]; then
		warn ci.lane_headroom "a CI lane reached $ci_pids_peak processes against a TasksMax of $ci_pids_ceiling - the symptom when this binds is 'fork: Resource temporarily unavailable' raised by something unrelated, naming neither the slice nor the limit. Re-derive TasksMax on the scope and on host/systemd/app-ci.slice from this peak."
	else
		ok ci.lane_headroom "CI lane $ci_mem_lane peaked at ${ci_mem_peak}MB of ${ci_mem_ceiling}MB and ${ci_pids_peak:-?} of $ci_pids_ceiling processes, with no allocation refused at the hard ceiling"
	fi

	# A lane that healed itself is the `services:` failure having come back.
	# --------------------------------------------------------------------------
	# THE ONE THING THAT MUST NOT BE SILENT. The failure this watches for was
	# diagnosed by hand over weeks, cured by a manual wipe, and has no known
	# cause; the driver now does the wipe itself so a job does not stay red, and
	# the entire cost of that convenience is that the recurrence would otherwise
	# leave no trace anybody looks at. It keeps the store's metadata under
	# FLEET_ROOT/forensics before resetting, which is what this points at.
	#
	# A WINDOW RESET IS NOT REPORTED, because it fires on a job counter by design
	# and reporting it would train the reader to ignore this line.
	# IT AGES OUT, AND A CHECK THAT CANNOT IS THE REASON. `last_reset_reason`
	# lives in the marker and the driver reads it back across a restart, so
	# without a window this warns for ever after one heal - and a warning that
	# never clears is a warning nobody reads, which is the failure mode it exists
	# to prevent. Seven days is long enough that nobody misses one and short
	# enough that it stops being furniture; past that it is history with a
	# capture attached, which is a note.
	ci_reset_age=""
	if [ -n "$ci_reset_at" ]; then
		ci_reset_e=$(date -d "$ci_reset_at" +%s 2>/dev/null)
		[ -n "${ci_reset_e:-}" ] && ci_reset_age=$(( ( $(date +%s) - ci_reset_e ) / 86400 ))
	fi

	if [ -n "$ci_reset_at" ] && [ -n "$ci_reset_age" ] && [ "$ci_reset_age" -ge 7 ]; then
		note ci.lane_store "$ci_reset_reason healed itself ${ci_reset_age} days ago, which is history rather than a live finding - the capture is still under '\$GITHUB_RUNNER_ROOT/forensics' (default /var/home-server/cache/github-runner/forensics) and is the only record of that state there is"
	elif [ -n "$ci_reset_at" ]; then
		warn ci.lane_store "$ci_reset_reason healed itself at $ci_reset_at - the docker shim exhausted its retries on a 'docker start', which is the api-checks failure recurring. The store's metadata was kept before the reset: look under '\$GITHUB_RUNNER_ROOT/forensics' (default /var/home-server/cache/github-runner/forensics), because twelve reproductions have failed to recreate that state and this is the first capture of it. See docs/ci.md."
	elif [ "$ci_markers" -eq 0 ]; then
		note ci.lane_store "no CI lane has written a marker, so nothing is known about its store"
	else
		ok ci.lane_store "no CI lane has had to heal itself; the oldest nested store has served ${ci_store_jobs:-0} job(s) of its 50-job window, over $ci_resets reset(s) in total"
	fi

	# --------------------------------------------------------------------------
	# One engine per lane, or none of the containment below means anything.
	# --------------------------------------------------------------------------
	# libpod RECORDS ITS RUNROOT IN db.sql AT THE ROOT OF THE GRAPH ROOT, and the
	# graph root is a lane bind mount that outlives every image upgrade. Change
	# XDG_RUNTIME_DIR and podman does not complain: it reads the recorded value
	# and uses it, while the rootless pause process is still registered from the
	# environment. The lane then runs two engines over one store -
	# `pause.pid` under one runtime directory, `alive`/`events`/`exits` under
	# another - and containers/storage keeps overlay mount refcounts under the
	# runroot, so each can believe a layer is mounted that the other never
	# mounted. The symptom is `docker create` succeeding and `docker start`
	# opening `.containerenv` in an empty rootfs.
	#
	# THIS CANNOT LIVE IN bin/github-runner-smoke.sh, and that is the whole reason
	# it is here. That script builds a fresh lane per run, and a fresh lane has no
	# db.sql to be stale - so the assertion passes there whatever the deployed
	# image does. Only a lane that has already run work can show it, and this is
	# the only battery on this host that looks at one.
	#
	# AS uid 1000, NOT THE DEFAULT. `podman exec` without --user is container
	# root, which reports `rootless: false` and resolves its runtime directory by
	# a different code path entirely - it answered /tmp for a lane whose jobs were
	# using /run and sent this investigation the wrong way for an hour.
	ci_rt_containers=$(podman ps --format '{{.Names}}' 2>/dev/null | grep -E '^ci-[0-9]+-' || true)
	if [ -z "$ci_rt_containers" ]; then
		fact github_runner_runtime_split ""
		note ci.runtime_dir "no CI lane container is running, so the engine's runtime directory was not measured - this is not a pass"
	else
		ci_rt_bad=""
		ci_rt_seen=0
		while read -r ci_rt_c; do
			[ -n "$ci_rt_c" ] || continue
			ci_rt_seen=$((ci_rt_seen + 1))
			# File tests only - asking `podman info` would start an engine inside
			# a lane that may be mid-job, and it would answer with the stale value
			# rather than reveal it.
			ci_rt_out=$(podman exec --user 1000 "$ci_rt_c" sh -c '
				printf "X=%s\n" "$XDG_RUNTIME_DIR"
				for d in "$XDG_RUNTIME_DIR" /tmp/podman-run /tmp/podman-run-$(id -u) /run/user/$(id -u); do
					[ -n "$d" ] || continue
					[ -e "$d/libpod/tmp/alive" ] && printf "A=%s\n" "$d"
					[ -e "$d/libpod/tmp/pause.pid" ] && printf "P=%s\n" "$d"
				done' 2>/dev/null)
			ci_rt_x=$(printf '%s\n' "$ci_rt_out" | sed -n 's/^X=//p' | head -1)
			ci_rt_a=$(printf '%s\n' "$ci_rt_out" | sed -n 's/^A=//p' | sort -u)
			ci_rt_p=$(printf '%s\n' "$ci_rt_out" | sed -n 's/^P=//p' | sort -u)
			if [ -z "$ci_rt_x" ]; then
				ci_rt_bad="$ci_rt_bad $ci_rt_c(unreadable)"
			elif [ "$ci_rt_a" != "$ci_rt_p" ] || [ "$ci_rt_a" != "$ci_rt_x" ]; then
				ci_rt_bad="$ci_rt_bad $ci_rt_c(env=$ci_rt_x live=${ci_rt_a:-none} pause=${ci_rt_p:-none})"
			fi
		done <<<"$ci_rt_containers"

		if [ -n "$ci_rt_bad" ]; then
			fact github_runner_runtime_split 1
			bad ci.runtime_dir "a CI lane runs TWO podman engines over one store -$ci_rt_bad. libpod's db.sql in the lane's graph root records the runroot it was created with and silently beats both the environment and storage.conf, so overlay mount refcounts land in two places and a service container creates but will not start. apps/github-runner/scripts/runner-init.sh removes a stale db.sql at lane start; a lane reaching this state means that guard did not fire"
		else
			fact github_runner_runtime_split 0
			ok ci.runtime_dir "$ci_rt_seen CI lane(s) keep the engine's runtime state in one directory"
		fi
	fi

	# --------------------------------------------------------------------------
	# The ceiling, read out of the cgroup.
	# --------------------------------------------------------------------------
	# THE FAILURE THIS EXISTS FOR IS SILENCE, and it is the same one
	# agents.slice_limits was written for. A `Slice=` naming a slice with no unit
	# file does NOT fail - systemd instantiates it with defaults - so a symlink
	# that was never made produces lanes that start, stay healthy, stay fully
	# observed and are contained by nothing at all.
	#
	# READ BACK OUT OF THE CGROUP, never `systemctl --user show`: that reports
	# what the unit file SAYS, which is the half that was never in doubt.
	ci_slice="/sys/fs/cgroup/user.slice/user-$(id -u).slice/user@$(id -u).service/app.slice/app-ci.slice"
	if [ ! -d "$ci_slice" ]; then
		fact github_runner_slice_unlimited ""
		note ci.slice_limits "app-ci.slice has no running members - nothing to contain yet"
	else
		ci_unlimited=""
		[ "$(cat "$ci_slice/memory.max" 2>/dev/null)" != max ] || ci_unlimited="$ci_unlimited MemoryMax"
		[ "$(cat "$ci_slice/memory.high" 2>/dev/null)" != max ] || ci_unlimited="$ci_unlimited MemoryHigh"
		[ "$(cat "$ci_slice/cpu.max" 2>/dev/null)" != "max 100000" ] || ci_unlimited="$ci_unlimited CPUQuota"
		[ "$(cat "$ci_slice/io.weight" 2>/dev/null)" != "default 100" ] || ci_unlimited="$ci_unlimited IOWeight"
		[ "$(cat "$ci_slice/pids.max" 2>/dev/null)" != max ] || ci_unlimited="$ci_unlimited TasksMax"
		# cpuset SPELLS UNLIMITED AS EMPTY, and it is the one of the six whose
		# absence is not a containment failure but a correctness one: without it
		# a lane reads the host's 12 cores from a cgroup that delivers two, and
		# app-agents.slice measured that at 5x slower with a reproducibly
		# refused good change.
		[ -n "$(cat "$ci_slice/cpuset.cpus" 2>/dev/null)" ] || ci_unlimited="$ci_unlimited AllowedCPUs"
		fact github_runner_slice_unlimited "$(printf '%s' "$ci_unlimited" | wc -w)" num
		if [ -z "$ci_unlimited" ]; then
			ok ci.slice_limits "app-ci.slice is bounded on all six controls, and a lane sees the CPU count it will actually get"
		else
			warn ci.slice_limits "app-ci.slice reads UNLIMITED for:$ci_unlimited - the lanes are running with systemd's defaults, not host/systemd/app-ci.slice; check the unit is symlinked into ~/.config/systemd/user/ and that the controller is delegated"
		fi
	fi

	# --------------------------------------------------------------------------
	# Containment.
	# --------------------------------------------------------------------------
	# THE SAME TWO ARMS agents.runner_isolation HAS, over the net-ci-* prefix.
	# The live by-IP proof is bin/github-runner-smoke.sh, for that check's stated
	# reason: an hourly create-and-destroy would be the leak it is looking for.
	ci_nets=$(podman network ls --format '{{.Name}}' 2>/dev/null | grep '^net-ci-' || true)
	ci_unisolated=""
	for cn in $ci_nets; do
		[ "$(podman network inspect "$cn" --format '{{index .Options "isolate"}}' 2>/dev/null)" = true ] ||
			ci_unisolated="$ci_unisolated $cn"
	done
	ci_stack_nets=$(for nf in "$repo"/stacks/common/*.network; do
		[ -e "$nf" ] || continue
		basename "$nf" .network
	done)
	ci_strays=""
	for ec in $(podman ps --filter label=io.home-server.ephemeral --format '{{.Names}}' 2>/dev/null | grep '^ci-' || true); do
		for sn in $ci_stack_nets; do
			podman inspect "$ec" --format '{{range $k, $v := .NetworkSettings.Networks}}{{$k}} {{end}}' 2>/dev/null |
				grep -qw "$sn" && ci_strays="$ci_strays $ec:$sn"
		done
	done
	fact github_runner_networks "$(printf '%s\n' "$ci_nets" | grep -c . || true)" num
	fact github_runner_strays "$(printf '%s' "$ci_strays" | wc -w)" num
	if [ -n "$ci_strays" ]; then
		warn ci.runner_isolation "a CI lane is attached to a stack network:$ci_strays - a workflow can reach the services that segment holds, which is the one edge this tier exists to prevent"
	elif [ -n "$ci_unisolated" ]; then
		warn ci.runner_isolation "CI network(s) without isolate=true:$ci_unisolated - netavark does not inherit Docker's inter-bridge isolation, so those bridges are fully routable to every other one"
	elif [ -n "$ci_nets" ]; then
		ok ci.runner_isolation "$(printf '%s\n' "$ci_nets" | grep -c .) CI network(s), all isolate=true, and no lane on a stack segment"
	else
		note ci.runner_isolation "no net-ci-* network exists, so no lane has ever started - the live by-IP proof is bin/github-runner-smoke.sh"
	fi

	# The same one-line label check agents.fleet_root_label makes, and the same
	# caveat: inheritance is what makes the tree correct, so the root is the only
	# place the answer can change, and a restorecon undoes it silently.
	ci_root="${DOCKER_VOLUME_CACHE:-/var/home-server/cache}/github-runner"
	if [ ! -d "$ci_root" ]; then
		fact github_runner_root_label ""
		note ci.fleet_root_label "$ci_root does not exist yet - no lane has been prepared"
	else
		cr_type=$(stat -c %C "$ci_root" 2>/dev/null | cut -d: -f3)
		fact github_runner_root_label "${cr_type:-}"
		if [ "$cr_type" = container_file_t ]; then
			ok ci.fleet_root_label "the CI lane root is container_file_t, so a lane can read the tree it was given"
		else
			warn ci.fleet_root_label "the CI lane root is ${cr_type:-unlabelled}, not container_file_t - every lane will fail on a permission error naming SELinux nowhere; fix with 'chcon -R -t container_file_t $ci_root', and note a restorecon will undo it again"
		fi
	fi

	# --------------------------------------------------------------------------
	# The runner version, which is the only check here with a deadline.
	# --------------------------------------------------------------------------
	# GITHUB ENFORCES A MINIMUM RUNNER VERSION. A runner too far below it stops
	# being given jobs, and the symptom is a job that queues for ever while the
	# runner shows online and idle - nothing here fails, nothing is unhealthy,
	# and no unit is inactive.
	#
	# IT GRADES THE LANE'S TREE, NEVER THE IMAGE'S ARG. A just-in-time runner
	# polls with `disableUpdate=true` and never updates itself, so the lane runs
	# whatever it was seeded with: the weekly build tracks upstream and the
	# driver re-seeds a lane whose tree differs from the promoted image. Behind
	# upstream for under two weeks is that pipeline in progress; past two weeks
	# it has stopped, and on 2026-11-05 a stopped one cost four days of CI. The
	# age is upstream's latest release, so a release stream faster than two
	# weeks would keep this a note; ci.runner_refused below is the backstop that
	# reads the refusal itself.
	#
	# THE COMPARISON IS MADE WEEKLY BY THE SMOKE TEST, not here. Asking
	# api.github.com hourly for a number that moves monthly is the mistake
	# update.policy_count already made in another direction; the smoke test is
	# already talking to that host and writes the answer down.
	ci_latest_file="$ci_root/.runner-version-latest"
	ci_latest=$(sed -n 's/^runner_version_latest=//p' "$ci_latest_file" 2>/dev/null | tail -1)
	ci_checked=$(sed -n 's/^runner_version_checked_at=//p' "$ci_latest_file" 2>/dev/null | tail -1)
	ci_published=$(sed -n 's/^runner_version_published_at=//p' "$ci_latest_file" 2>/dev/null | tail -1)
	ci_behind_d=""
	if [ -n "$ci_published" ]; then
		pb_e=$(date -d "$ci_published" +%s 2>/dev/null)
		[ -z "${pb_e:-}" ] || ci_behind_d=$(( ( $(date +%s) - pb_e ) / 86400 ))
	fi
	ci_checked_age=""
	if [ -n "$ci_checked" ]; then
		ck_e=$(date -d "$ci_checked" +%s 2>/dev/null)
		[ -z "${ck_e:-}" ] || ci_checked_age=$(( ( $(date +%s) - ck_e ) / 86400 ))
	fi
	fact github_runner_version_check_age_d "${ci_checked_age:-}" num

	if [ -z "$ci_version" ] && [ "$ci_markers" -eq 0 ]; then
		note ci.runner_version "no CI lane has recorded a runner version yet"
	elif [ -z "$ci_latest" ] || [ -z "$ci_checked_age" ]; then
		note ci.runner_version "the lane runs ${ci_version:-an unknown version} and upstream's latest has not been read - home-server-github-runner-build.timer records it weekly"
	elif [ "$ci_checked_age" -gt 14 ]; then
		warn ci.runner_version "upstream's runner version was last read ${ci_checked_age} days ago, so this cannot say whether the lanes are behind. GitHub stops giving jobs to a runner past its minimum version, and that failure is a job queueing for ever with the runner showing online. Run 'systemctl --user start home-server-github-runner-build.service'."
	elif [ "$ci_version" = "$ci_latest" ]; then
		ok ci.runner_version "the lanes run $ci_version, which is upstream's latest"
	elif [ -n "$ci_behind_d" ] && [ "$ci_behind_d" -gt 14 ]; then
		warn ci.runner_version "lane $ci_version_lane runs ${ci_version:-an unknown version} and upstream released $ci_latest ${ci_behind_d} days ago - the weekly build should have reached every lane by now, and a lane does not update itself. GitHub refuses a runner below its minimum version with no other symptom than jobs that never start. Read 'journalctl --user -u home-server-github-runner-build.service', then 'journalctl --user -u home-server-github-runner@$ci_version_lane | grep seed'."
	else
		note ci.runner_version "lane ${ci_version_lane:-?} runs ${ci_version:-unknown} against upstream's $ci_latest${ci_behind_d:+, released ${ci_behind_d} days ago} - the weekly build and the lane's re-seed carry it, and this warns past 14 days"
	fi

	# THE REFUSAL ITSELF, which ci.runner_version can only infer. A runner GitHub
	# will not serve connects, is answered 403, exits without a job, and the lane
	# mints again - unit active, heartbeat fresh, every mint a 201, so nothing
	# else here moves. bin/github-runner.sh quotes the runner's own log line into
	# the marker; three quick exits in a row without one is the same shape with
	# a reason that log did not name.
	fact github_runner_quick_exits "$ci_quick_worst" num
	if [ "$ci_markers" -eq 0 ]; then
		note ci.runner_refused "no CI lane has written a marker - none has run yet"
	elif [ -n "$ci_refused" ]; then
		warn ci.runner_refused "lane $ci_refused_lane's runner was refused within the hour and no job can start on it: $ci_refused. A lane re-seeds from the promoted image between jobs, so if the image is current this clears by itself; otherwise run 'systemctl --user start home-server-github-runner-build.service'."
	elif [ "$ci_quick_worst" -ge 3 ]; then
		warn ci.runner_refused "lane $ci_quick_lane's runner has exited $ci_quick_worst times in a row without a job and before its idle ceiling - GitHub is turning it away. Read the newest runner/_diag/Runner_*.log under that lane's root for the reason."
	else
		ok ci.runner_refused "no lane's runner has been turned away"
	fi

	# The image itself, graded on its own creation time rather than on the unit's
	# ExecMainExitTimestamp - the effect is the thing, and runtime state is wiped
	# by a reboot.
	# `.Created.Unix`, NOT `.Created`, AND THIS FILE ALREADY RECORDS THE TRAP ONE
	# CHECK OVER. podman renders the plain field as a Go timestamp carrying both a
	# numeric offset AND a zone name, which `date -d` rejects outright - so
	# ci_img_e came back empty, the `${ci_img_e:-0}` fallback made it the epoch,
	# and a freshly built image reported itself as **20,690 days old**. Loud
	# rather than silent, which is the only merciful part. Same fix as
	# agents.model_credential's `.UpdatedAt.Unix`.
	ci_img_created=$(podman image inspect localhost/home-server/github-runner:latest \
		--format '{{.Created.Unix}}' 2>/dev/null)
	if [ -z "$ci_img_created" ]; then
		fact github_runner_image_age_d ""
		if [ -z "$ci_lanes_enabled" ]; then
			note ci.image_fresh "no CI runner image exists and no lane is enabled"
		else
			warn ci.image_fresh "a CI lane is enabled and localhost/home-server/github-runner:latest does not exist - nothing builds it on demand, so run 'systemctl --user start home-server-github-runner-build.service' once"
		fi
	else
		# A SUBTRACTION RATHER THAN A DATE PARSE, now that the format is an epoch.
		# Guarded anyway: a non-numeric answer must not become an age of 20,690
		# days, which is what the previous `${var:-0}` produced and is far more
		# alarming than "could not be read".
		case "$ci_img_created" in
			''|*[!0-9]*) ci_img_age="" ;;
			*) ci_img_age=$(( ( $(date +%s) - ci_img_created ) / 86400 )) ;;
		esac
		fact github_runner_image_age_d "${ci_img_age:-}" num
		if [ -z "$ci_img_age" ]; then
			warn ci.image_fresh "localhost/home-server/github-runner:latest exists but its creation time did not read as an epoch - check the podman format string in this check rather than the image"
		elif [ "$ci_img_age" -le 14 ]; then
			ok ci.image_fresh "the CI runner image is ${ci_img_age} day(s) old"
		else
			warn ci.image_fresh "the CI runner image is ${ci_img_age} days old against a weekly timer - check home-server-github-runner-build.timer and whether its last run failed the smoke test, which deliberately leaves :latest where it was"
		fi
	fi

	# --------------------------------------------------------------------------
	# The tool-cache seed, which the smoke test structurally cannot grade.
	# --------------------------------------------------------------------------
	# THIS EXISTS BECAUSE THE SMOKE TEST PASSED ON THE ONE SHAPE THAT BROKE, and
	# that is the same division of labour ci.runtime_dir has with the db.sql
	# guard rather than a second opinion about the same thing.
	# bin/github-runner-smoke.sh builds a FRESH lane on every run; a fresh lane
	# has no tool cache, so it is always seeded, so the seed is always current in
	# what the smoke test can see. The failure is entirely about a lane that
	# already has one.
	#
	# WHAT IT COST: the `ensurepip` work went into the image on 2026-08-27 and
	# reached NEITHER deployed lane. runner-init's guard read
	# `[ ! -d "$RUNNER_TOOL_CACHE/Python" ]`, so a lane was seeded exactly once
	# ever. Measured that morning - the image seed held `pip pip3 python python3`,
	# both lanes held `python python3` from the day before - with the tool cache
	# present, the .complete marker in place, setup-python resolving 3.13 in
	# 150ms, and every check on this host green. The guard now compares a stamp;
	# this is what says whether it is working on the lanes that exist.
	#
	# A MISMATCH IS A NOTE, NOT A WARNING, AND ONLY BECOMES ONE WITH AGE. The
	# repair is automatic and happens at the next container start, so a lane that
	# is merely between jobs is momentarily behind by design. What is worth
	# reporting is a lane that has taken jobs since the image changed and is
	# still behind, which means the stamp mechanism itself is not working.
	ci_seed_want=""
	ci_seed_want=$(podman run --rm --label io.home-server.ephemeral \
		--entrypoint /bin/sh localhost/home-server/github-runner:latest \
		-c 'cat /opt/hostedtoolcache-seed/.seed-version 2>/dev/null' 2>/dev/null | tr -d '\r\n')
	ci_seed_stale=""
	ci_seed_checked=0
	for l in 1 2 3 4 5; do
		ci_lane_tc="$ci_root/lanes/$l/toolcache/.seed-version"
		podman unshare test -d "$ci_root/lanes/$l/toolcache" 2>/dev/null || continue
		ci_seed_checked=$((ci_seed_checked + 1))
		ci_seed_have=$(podman unshare cat "$ci_lane_tc" 2>/dev/null | tr -d '\r\n')
		[ "$ci_seed_have" = "$ci_seed_want" ] || ci_seed_stale="$ci_seed_stale $l"
	done
	fact github_runner_toolcache_stale "$(printf '%s' "$ci_seed_stale" | wc -w)" num
	if [ -z "$ci_seed_want" ]; then
		note ci.toolcache_seed "the image declares no tool-cache seed stamp - either it predates the stamp or the Dockerfile's find|sha256sum produced nothing, in which case runner-init re-copies the seed on every container start rather than never"
	elif [ "$ci_seed_checked" -eq 0 ]; then
		note ci.toolcache_seed "no lane has a tool cache yet - this is not a pass"
	elif [ -z "$ci_seed_stale" ]; then
		ok ci.toolcache_seed "every lane's tool cache carries the image's seed stamp ($ci_seed_want)"
	else
		warn ci.toolcache_seed "lane(s)${ci_seed_stale} carry a tool cache from a different image seed than localhost/home-server/github-runner:latest. runner-init re-copies on the next container start, so this clears itself; if it does not, the stamp comparison in apps/github-runner/scripts/runner-init.sh is not firing and the lane is serving whatever interpreter it was first given"
	fi

	# --------------------------------------------------------------------------
	# The shared artifact store, and the half of it that must never be swept.
	# --------------------------------------------------------------------------
	# ONE DIRECTORY MOUNTED INTO BOTH LANES, exported to a job as
	# CI_ARTIFACT_STORE. upskald's producing job and its consuming job land on
	# different lanes routinely, so "shared" is the requirement rather than an
	# optimisation - and a per-lane store would not fail, it would answer with
	# somebody else's data.
	#
	# state/ IS GRADED HARDER THAN runs/ AND THAT IS THE WHOLE CHECK. runs/ is
	# per-run scratch; losing it costs a re-run. state/baselines.json is the
	# coverage ratchet's memory, and losing it does not turn upskald's gate red -
	# scripts/check_coverage.py reads "absent" and PASSES, with a warning, for
	# every surface at once. So the failure is a gate that silently enforces
	# nothing, from a file this host is now the only copy of apart from the
	# backup.

	# THE BUDGET, AND IT IS DERIVED FROM WHAT /var CAN AFFORD RATHER THAN
	# FROM WHAT THE STORE COSTS. /var is 237,899 MB. Reserve the 10% that
	# FilesystemFillingUp defends (23,790), subtract what everything except
	# this store holds today (112,326 measured 2026-09-09) and the headroom
	# the other capped consumers are still owed - three lanes 28,594, the
	# journal 10,797, the TSDB 16,000 - and 46,392 MB is what is left. 40960
	# is that rounded down, leaving about 5 GB for the uncapped set to drift.
	#
	# IT USED TO CLOSE ON THE RETENTION WINDOW AND THAT ADVICE IS SPENT. This
	# comment told a reader the window was the number that had to move, and it
	# moved twice - 30 to 13 on 2026-09-09, and there was nowhere further to
	# go, because 7 is a hard floor the sweep refuses below. What actually
	# fitted was the OTHER lever this check kept naming: 99.96% of the store
	# is one artifact class. bin/ci-artifacts-sweep.sh now keeps *-nyc for 3
	# days and everything else for the 30 upskald asked for, which is about
	# 11 GB at the measured 7.07 runs/day against this same 40960.
	#
	# SO A BREACH NOW MEANS SOMETHING DIFFERENT, and the message below says
	# the new thing rather than the old one. Before the split it meant "thirty
	# days does not fit this filesystem". After it, with nyc bounded at three
	# days, it means either that the arrival rate has risen far past the 17
	# runs/day this was sized to survive, or that a SECOND large artifact
	# class has appeared - and that second one is the likely reading, because
	# nothing else in the store has ever been above 1 MB a run. Measure the
	# classes before touching either window.
	#
	# THE SWEEP'S OWN HEADER PRICED THIS AT 2.5 MB/RUN. It was never right:
	# the mean is 506 MB and was stable at 400-530 on every one of the 13
	# days the store had existed when it was first measured.
	ci_artifact_budget_mb="${CI_ARTIFACT_BUDGET_MB:-40960}"
	fact github_runner_artifact_budget_mb "$ci_artifact_budget_mb" num

	ci_store="${GITHUB_RUNNER_ARTIFACTS:-$ci_root/artifacts}"
	if [ ! -d "$ci_store" ]; then
		fact github_runner_artifact_state_bytes ""
		fact github_runner_artifact_runs_mb ""
		if [ -z "$ci_lanes_enabled" ]; then
			note ci.artifact_store "no shared artifact store and no lane enabled"
		else
			warn ci.artifact_store "a CI lane is enabled and $ci_store does not exist - bin/github-runner.sh creates it in preflight and refuses to start a lane without it, so a lane is either not running or running against an image that does not know about the store"
		fi
	else
		# COUNTED, NOT MEASURED IN BYTES, AND THAT DISTINCTION IS THE CHECK.
		# The first version of this graded on `du -sb state/`, which cannot tell
		# a seeded store from a store with something else in it: any stray file
		# makes the byte count non-zero and this reports `ok` while a consumer
		# reading its own `<owner>/<repo>/baselines.json` gets nothing and
		# PASSES on `absent`. That is the same shape as the defect this store
		# was built to remove, one layer out - not a gate that cannot check, but
		# a check that grades a number nothing depends on.
		#
		# A LIVE-BUT-UNSEEDED STORE PRODUCES A PIPELINE EXACTLY AS GREEN AS A
		# SEEDED ONE, so "CI is green" cannot separate them and the difference
		# surfaces on the day a real regression lands and nothing stops it.
		# `baselines.json` is what a consumer opens, so it is what gets counted.
		ci_baselines=$(podman unshare find "$ci_store/state" -mindepth 3 -maxdepth 3 \
			-name baselines.json -type f 2>/dev/null | grep -c . || true)
		case "$ci_baselines" in ''|*[!0-9]*) ci_baselines=0 ;; esac
		fact github_runner_artifact_baselines "$ci_baselines" num
		ci_state_bytes=$(podman unshare du -sb "$ci_store/state" 2>/dev/null | cut -f1)
		ci_runs_mb=$(podman unshare du -sm "$ci_store/runs" 2>/dev/null | cut -f1)
		case "$ci_state_bytes" in ''|*[!0-9]*) ci_state_bytes="" ;; esac
		case "$ci_runs_mb" in ''|*[!0-9]*) ci_runs_mb="" ;; esac
		fact github_runner_artifact_state_bytes "${ci_state_bytes:-}" num
		fact github_runner_artifact_runs_mb "${ci_runs_mb:-}" num

		# THE SWEEP'S OWN RECORD, not ExecMainExitTimestamp - which a reboot
		# wipes, so "has never run" and "has not run since boot" read alike.
		ci_swept_at=$(sed -n 's/^swept_at=//p' \
			"${HOME_SERVER_CI_ARTIFACT_STATE:-$HOME/.cache/home-server/ci-artifacts-state}" 2>/dev/null | tail -1)
		ci_swept_age=""
		if [ -n "$ci_swept_at" ]; then
			ci_swept_e=$(date -d "$ci_swept_at" +%s 2>/dev/null)
			case "$ci_swept_e" in
				''|*[!0-9]*) ;;
				*) ci_swept_age=$(( ( $(date +%s) - ci_swept_e ) / 86400 )) ;;
			esac
		fi

		if ! podman unshare test -d "$ci_store/state" 2>/dev/null; then
			warn ci.artifact_store "$ci_store has no state/ subtree - upskald's coverage baseline lives there, and a lane reading a store without it treats the baseline as absent, which PASSES their gate on every surface"
		elif [ "$ci_baselines" -eq 0 ]; then
			warn ci.artifact_store "the artifact store exists and holds NO baselines.json (${ci_state_bytes:-0} bytes of other content under state/) - so any coverage gate reading it gets 'absent' and PASSES, on every surface at once, and a green pipeline says nothing about whether a regression would have been caught. Seed it; see docs/ci.md"
		elif [ -n "$ci_swept_age" ] && [ "$ci_swept_age" -gt 3 ]; then
			warn ci.artifact_store "the artifact store holds ${ci_state_bytes} bytes of baseline and ${ci_runs_mb:-?}MB of run scratch, but the sweep last ran ${ci_swept_age} days ago against a daily timer - check home-server-ci-artifacts-sweep.timer"
		elif [ -n "$ci_runs_mb" ] && [ "$ci_runs_mb" -gt "$ci_artifact_budget_mb" ]; then
			warn ci.artifact_store "the artifact store holds ${ci_runs_mb}MB of run scratch, over its ${ci_artifact_budget_mb}MB budget - unlike a CI lane nothing clears this on its own. The window is no longer the lever: the sweep keeps *-nyc for CI_ARTIFACT_NYC_KEEP_DAYS and everything else for CI_ARTIFACT_KEEP_DAYS, and on 2026-09-11 nyc was 99.96% of the store, so three days of it is about 11 GB at 7.07 runs a day and 26 GB at 17. Reaching this budget now means either a far higher arrival rate than that, or a SECOND large artifact class - measure the classes before moving either window, because nothing but nyc has ever been above 1MB a run. See bin/ci-artifacts-sweep.sh, docs/ci.md and capacity.var_commitment"
		elif [ -z "$ci_swept_at" ]; then
			note ci.artifact_store "the artifact store holds ${ci_state_bytes} bytes of baseline and ${ci_runs_mb:-?}MB of run scratch; the sweep has never recorded a run, which on a fresh install means the one-time start in host/systemd/README.md was skipped"
		else
			ok ci.artifact_store "the shared artifact store holds $ci_baselines coverage baseline(s) (${ci_state_bytes} bytes) and ${ci_runs_mb:-?}MB of its ${ci_artifact_budget_mb}MB budget in run scratch, swept ${ci_swept_age} day(s) ago"
		fi
	fi

	# --------------------------------------------------------------------------
	# Seeding policy. Whether the 72h floor is actually being enforced.
	# --------------------------------------------------------------------------
	# WARN OR PASS, NEVER FAIL, for the reason the Logs and Metrics sections
	# below already give: bin/reboot-host.sh refuses to act on a host this
	# battery calls unhealthy, and a share-limit manager that has stopped must
	# never hold up an OS security update. Its failure mode is a disk that grows,
	# which is exactly the kind of thing a reboot does not fix.
	#
	# THE INVARIANT IS THE GLOBAL LIMITS BEING OFF, and it is checked rather than
	# assumed because it lives in a UI anybody can click. A new torrent's limits
	# default to -2, "use the global one" - so a global limit switched back on
	# reaps torrents hours into their life, silently, and the 72h floor this
	# whole policy exists for stops existing. The script re-asserts it every run;
	# this proves the script is still running.
	say seeding "Seeding policy"

	if [ "$(systemctl --user is-enabled home-server-seeding.timer 2>/dev/null)" = enabled ]; then
		ok seeding.timer_enabled "home-server-seeding.timer enabled"
	else
		warn seeding.timer_enabled "home-server-seeding.timer is not enabled - no torrent is ever promoted past the 72h floor, so nothing is ever cleaned up"
	fi

	seeding_state="${HOME:-/root}/.cache/home-server/seeding-state"
	sd_ok=$(sed -n 's/^last_ok_at=//p' "$seeding_state" 2>/dev/null | tail -1)
	sd_age=
	if [ -n "$sd_ok" ]; then
		sd_epoch=$(date -d "$sd_ok" +%s 2>/dev/null)
		[ -z "$sd_epoch" ] || sd_age=$(( ( $(date +%s) - sd_epoch ) / 3600 ))
	fi
	# Stale at three hours against an hourly timer, so one missed tick reads as
	# a blip rather than as a fault - the same tolerance the off-site delete
	# probe gets for the same reason.
	if [ -n "$sd_age" ] && [ "$sd_age" -le 3 ]; then
		ok seeding.run_age "the policy was applied ${sd_age}h ago"
	elif [ -n "$sd_age" ]; then
		warn seeding.run_age "the policy was last applied ${sd_age}h ago, limit 3h - torrents past 72h are not being promoted"
	elif [ "${uptime_s:-0}" -lt 3600 ]; then
		ok seeding.run_age "not applied in the $((uptime_s / 60))m since boot - not yet due"
	else
		warn seeding.run_age "the seeding policy has no record of a successful run"
	fi

	fact seeding_last_ok_at "${sd_ok:-}"
	fact seeding_managed "$(sed -n 's/^managed=//p' "$seeding_state" 2>/dev/null | tail -1)" num
	fact seeding_holding "$(sed -n 's/^holding=//p' "$seeding_state" 2>/dev/null | tail -1)" num

	# --------------------------------------------------------------------------
	# Torrent client. Whether the disk IO backend is still the one chosen.
	# --------------------------------------------------------------------------
	# WHY THIS EXISTS AT ALL. Until 2026-08-19 qBittorrent was pinned to
	# :libtorrentv1, because libtorrent 2.0 memory-maps torrent data and this
	# host's media spindle loses 45% of its throughput to a second concurrent
	# reader. That pin held qBittorrent 5.2.3 against libtorrent 1.2.20 -
	# published 2025-01-28, with no upstream release in the nineteen months
	# since, while the 2.0 line shipped three. A performance decision had
	# quietly become a decision to run frozen code that parses untrusted input
	# from arbitrary peers.
	#
	# The move to 2.0 is safe only because of a SETTING: DiskIOType=2 (Posix)
	# selects a non-mmap disk IO backend, which is qBittorrent's own answer to
	# the exact objection the pin was made for. Verified in release-5.2.3,
	# src/base/bittorrent/sessionimpl.cpp - Posix installs
	# customPosixDiskIOConstructor, and the whole switch is inside
	# #ifdef QBT_USES_LIBTORRENT2.
	#
	# AND IT LIVES IN GITIGNORED RUNTIME STATE, which is why it is asserted
	# rather than trusted. config/qbittorrent/ is not in this repository, so a
	# restore from backup brings back whatever DiskIOType was in the snapshot -
	# and Default on a 2.0 build is mmap, silently reinstating the behaviour the
	# pin spent nineteen months of frozen library avoiding. Exactly the class of
	# the Sonarr download-client host that a restore reverts to `gluetun`.
	#
	# WARN, NEVER FAIL, and only when the client actually reports a 2.x build -
	# on 1.2 the setting is inert and reads 0, so demanding 2 there would fire
	# for ever on a correct configuration. The numbers come from the marker
	# bin/apply-seeding-policy.py writes hourly, so this needs no second
	# credential and no second connection into the pod.
	say torrent "Torrent client"

	tor_lt=$(sed -n 's/^libtorrent=//p' "$seeding_state" 2>/dev/null | tail -1)
	tor_dio=$(sed -n 's/^disk_io_type=//p' "$seeding_state" 2>/dev/null | tail -1)
	fact torrent_libtorrent "${tor_lt:-}"
	fact torrent_disk_io_type "${tor_dio:-}" num
	case "${tor_lt:-}" in
		"")
			note torrent.disk_io_type "the torrent client's build has not been read - see seeding.run_age" ;;
		2.*)
			if [ "${tor_dio:-}" = 2 ]; then
				ok torrent.disk_io_type "libtorrent $tor_lt with DiskIOType=Posix - no memory-mapped torrent data"
			else
				warn torrent.disk_io_type "libtorrent $tor_lt is running with DiskIOType=${tor_dio:-unset}, not 2 (Posix) - torrent data is memory-mapped, which is what the old :libtorrentv1 pin existed to avoid on this spindle; set it with 'json={\"disk_io_type\":2}' to app/setPreferences and restart the pod"
			fi ;;
		*)
			ok torrent.disk_io_type "libtorrent $tor_lt - DiskIOType is inert before 2.0, nothing to assert" ;;
	esac

	# THE CLIENT CAN BE HEALTHY, SEEDED AND UNREACHABLE. With a stale port, or
	# unbound from tun0, the WebUI answers, a few existing peers keep moving
	# data, and every new download reads "stalled with no connections" - which
	# looks like dead releases and invites blocklisting good ones.
	# bin/remediate-findings.sh acts on this warning.
	tor_fwd=$(timeout 15 podman exec gluetun cat /tmp/gluetun/forwarded_port 2>/dev/null)
	tor_pref=$(timeout 15 podman exec qbittorrent curl -s -m 10 \
		"http://127.0.0.1:${PORT_QBITTORRENT_WEB:-8200}/api/v2/app/preferences" 2>/dev/null \
		| jq -r '"\(.listen_port) \(.current_network_interface)"' 2>/dev/null)
	if [ -z "$tor_pref" ]; then
		warn torrent.port_forward "qBittorrent's preferences could not be read, so its listen port is unknown"
	elif [ -z "$tor_fwd" ]; then
		warn torrent.port_forward "gluetun holds no forwarded port - no peer can connect in; journalctl --user -u gluetun"
	elif [ "$tor_pref" = "$tor_fwd tun0" ]; then
		ok torrent.port_forward "qBittorrent listens on tun0:$tor_fwd, the port the VPN forwards"
	else
		warn torrent.port_forward "qBittorrent listens on '${tor_pref}' and the VPN forwards $tor_fwd on tun0 - downloads will read as stalled with no connections while their swarms are alive. Run bin/push-gluetun-port.sh"
	fi

	# --------------------------------------------------------------------------
	# Search sweep. Whether anything is still asking for what is missing.
	# --------------------------------------------------------------------------
	# WARN OR PASS, NEVER FAIL, for the reason the Seeding policy section above
	# and the Logs and Metrics sections below all give: bin/reboot-host.sh
	# refuses to act on a host this battery calls unhealthy, and a stalled
	# search sweep must never hold up an OS security update.
	#
	# WHAT THIS IS ACTUALLY WATCHING FOR is the failure that produced the script:
	# Sonarr and Radarr search for a title once, when it is added, and RSS sync
	# afterwards only ever sees what an indexer published recently. So a series
	# that ended in 2004 is never looked for again, and the symptom is
	# indistinguishable from "no release exists" - 94 episodes were missing while
	# three approved 1080p releases sat on an indexer that was already
	# configured. A dead timer here recreates that silently.
	#
	# THE TWO COUNTS ARE REPORTED SEPARATELY, and neither is a verdict on its
	# own. 21 films missing of which 16 are not released yet is HEALTHY; the gap
	# between them is the only number that says there is work going undone.
	say search "Search sweep"

	if [ "$(systemctl --user is-enabled home-server-search.timer 2>/dev/null)" = enabled ]; then
		ok search.timer_enabled "home-server-search.timer enabled"
	else
		warn search.timer_enabled "home-server-search.timer is not enabled - nothing ever searches again for a title whose add-time search came up empty"
	fi

	search_state="${HOME:-/root}/.cache/home-server/search-state"
	ss_ok=$(sed -n 's/^last_ok_at=//p' "$search_state" 2>/dev/null | tail -1)
	ss_age=
	if [ -n "$ss_ok" ]; then
		ss_epoch=$(date -d "$ss_ok" +%s 2>/dev/null)
		[ -z "$ss_epoch" ] || ss_age=$(( ( $(date +%s) - ss_epoch ) / 3600 ))
	fi
	# 48h against a daily timer, so one missed night reads as a blip rather than
	# a fault and a real regression surfaces on the second - the same tolerance,
	# for the same reason, as the nightly off-site delete probe.
	if [ -n "$ss_age" ] && [ "$ss_age" -le 48 ]; then
		ok search.run_age "the last sweep was ${ss_age}h ago"
	elif [ -n "$ss_age" ]; then
		warn search.run_age "the last sweep was ${ss_age}h ago, limit 48h - missing media is no longer being searched for"
	elif [ "${uptime_s:-0}" -lt 86400 ]; then
		ok search.run_age "no sweep in the $((uptime_s / 3600))h since boot - not yet due"
	else
		warn search.run_age "the search sweep has no record of a successful run"
	fi

	# A STALLED DOWNLOAD IS NOT PATIENCE, and it is the most effective way to be
	# unable to find something that is plentifully available: the item reads
	# `downloading`, so nothing looks wrong, while every alternative release for
	# it is refused as "already meets cutoff". One was found sitting at "no
	# connections" for five days, blocking all 49 candidates for that film.
	# Clearing it deletes a partial download, so this reports and never acts.
	ss_stalled=$(sed -n 's/^stalled=//p' "$search_state" 2>/dev/null | tail -1)
	if [ -z "$ss_stalled" ]; then
		note search.stalled_queue "no sweep has recorded the queue yet"
	elif [ "$ss_stalled" -eq 0 ]; then
		ok search.stalled_queue "no stalled downloads"
	else
		warn search.stalled_queue "$ss_stalled stalled download(s) - each one blocks every alternative release for that item; see journalctl --user -u home-server-search"
	fi

	fact search_last_ok_at "${ss_ok:-}"
	fact search_movies_missing "$(sed -n 's/^movies_missing=//p' "$search_state" 2>/dev/null | tail -1)" num
	fact search_movies_searchable "$(sed -n 's/^movies_searchable=//p' "$search_state" 2>/dev/null | tail -1)" num
	fact search_episodes_missing "$(sed -n 's/^episodes_missing=//p' "$search_state" 2>/dev/null | tail -1)" num
	fact search_episodes_searchable "$(sed -n 's/^episodes_searchable=//p' "$search_state" 2>/dev/null | tail -1)" num
	fact search_stalled "${ss_stalled:-}" num

	# --------------------------------------------------------------------------
	# The library itself. Whether what Tdarr wrote will actually play.
	# --------------------------------------------------------------------------
	# THE ONLY FAILURE ON THIS HOST THAT A PERSON REPORTS BEFORE A CHECK DOES.
	# A file whose keyframes fall closer together than Jellyfin's 6s HLS segment
	# makes ffmpeg merge GOPs until it has six seconds, so segment N carries
	# different media than playlist entry N and the error ACCUMULATES - +3.838s
	# after one segment, +22.397s after twenty-five, measured. What it looks
	# like is the picture jumping and subtitles drifting, and the symptom names
	# neither the cause nor the file.
	#
	# bin/verify-media.sh HAS EXISTED FOR WEEKS AND NO UNIT REFERENCED IT. It is
	# on home-server-verify-media.timer now, weekly; this grades what it left
	# behind.
	#
	# IT GRADES THE MARKER AND NOT THE UNIT, WHICH IS THE WHOLE REASON THERE IS
	# NO check_timer_run CALL HERE. That service carries an ExecCondition= that
	# defers while somebody is watching - the spindle loses 45% of its
	# throughput to two readers - and A SKIPPED RUN CLEARS
	# ExecMainExitTimestamp RATHER THAN LEAVING IT STALE. check_timer_run would
	# report "has never run" and FAIL from the first deferral, on a host that
	# swept the library perfectly six days earlier. update.podman_run paid for
	# that lesson and reads its own state file first for the same reason.
	#
	# 17 DAYS, NOT 14. The timer is weekly and the gate can defer a week, so two
	# missed sweeps is the first honestly abnormal number; 17 gives that a few
	# days of margin rather than firing on the Thursday a stream happened to be
	# running.
	say media "Media library"

	media_state="${HOME_SERVER_MEDIA_STATE:-${HOME:-/root}/.cache/home-server/media-state}"
	media_at=$(sed -n 's/^media_verified_at=//p' "$media_state" 2>/dev/null | tail -1)
	media_bad=$(sed -n 's/^media_files_bad=//p' "$media_state" 2>/dev/null | tail -1)
	media_checked=$(sed -n 's/^media_files_checked=//p' "$media_state" 2>/dev/null | tail -1)
	media_names=$(sed -n 's/^media_bad_names=//p' "$media_state" 2>/dev/null | tail -1)
	media_err=$(sed -n 's/^media_error=//p' "$media_state" 2>/dev/null | tail -1)
	media_age_d=""
	if [ -n "$media_at" ]; then
		media_e=$(date -d "$media_at" +%s 2>/dev/null) || media_e=""
		[ -n "${media_e:-}" ] && media_age_d=$(( ( $(date +%s) - media_e ) / 86400 ))
	fi
	fact media_verified_at    "${media_at:-}"
	fact media_files_checked  "${media_checked:-}" num
	fact media_files_bad      "${media_bad:-}" num

	# TWO IDS, AND THE FIRST LIVE SWEEP IS WHY. They were one, which conflated
	# "the instrument is working" with "here is what it found" - and those want
	# opposite treatment the moment the finding is a BACKLOG rather than an
	# event. Measured 2026-09-09: the first full sweep flagged the majority of
	# what it had read, all with the same signature - a 10.427s ceiling with
	# scattered sub-second gaps, which is NVENC's 250-frame cap plus adaptive
	# I-frames at scene cuts, i.e. every file transcoded before `-no-scenecut 1`
	# landed in the Tdarr flow. That is days of re-transcoding, not an incident.
	#
	# SO media.keyframe_drift IS DELIBERATELY NOT ALERTED, and update.pin_lag is
	# the precedent said out loud: "a lagging pin is true continuously until
	# somebody does an afternoon's work, so a rule would page on a schedule
	# rather than on a change". A standing obligation belongs in the MOTD and on
	# the dashboard, where it is read when somebody is deciding what to do next.
	# A rule firing every twelve hours about a backlog is how people learn to
	# ignore a channel.
	#
	# AND media.verify_run IS, because a sweep that has stopped running IS an
	# event, and the two must not be able to mask each other. With one id, a
	# library backlog would have hidden a broken instrument behind an identical
	# warn - which is the failure this whole section exists to avoid, arriving
	# from inside.
	if [ -z "$media_at" ]; then
		if [ "$uptime_s" -lt 604800 ]; then
			ok media.verify_run "no library keyframe sweep recorded yet (up $((uptime_s / 3600))h) - the timer is weekly, so this is not yet due"
		else
			warn media.verify_run "the library's keyframe grid has NEVER been swept, and this machine has been up $((uptime_s / 86400))d - check home-server-verify-media.timer; host/systemd/README.md carries the one-time start"
		fi
	elif [ -n "$media_err" ]; then
		# THE OVERLOADED EXIT CODE, SEPARATED. `exit 1` from that script is both
		# "files will drift" and "there is no jellyfin container", which are
		# opposite findings. This arm is the second one, and it must not read as
		# the library being fine.
		warn media.verify_run "the last library sweep could not run: $media_err - so the ${media_checked:-0} file(s) it reports say nothing about the library. journalctl --user -u home-server-verify-media"
	elif [ -n "$media_age_d" ] && [ "$media_age_d" -gt 17 ]; then
		warn media.verify_run "the library's keyframe grid was last swept ${media_age_d}d ago against a weekly timer - two missed sweeps is more than the playback gate explains, so the timer or its ExecCondition has stopped letting it through"
	else
		ok media.verify_run "${media_checked:-0} library file(s) swept ${media_age_d:-?}d ago"
	fi

	# NOT MEASURED IS A NOTE, NOT A PASS. When the sweep has not run or could not
	# run, this has no opinion about the library and must not offer one -
	# media.verify_run above carries the reason, and reading an absent sweep as
	# "none drifting" is absence-read-as-health in the one place this section was
	# written to prevent it.
	if [ -z "$media_at" ] || [ -n "$media_err" ]; then
		note media.keyframe_drift "not measured - see media.verify_run for why the sweep has no result"
	elif [ -n "$media_bad" ] && [ "$media_bad" -gt 0 ]; then
		warn media.keyframe_drift "$media_bad of ${media_checked:-?} library file(s) have keyframes closer than the 6s HLS segment and WILL drift in a browser:${media_names:+ $media_names} - re-transcode them, or watch them in a native client, which direct-plays. ./bin/verify-media.sh --full <file> shows the grid. This is a BACKLOG rather than an incident and is deliberately not alerted"
	else
		ok media.keyframe_drift "${media_checked:-0} library file(s) checked, none with keyframes closer than the HLS segment"
	fi

	# THE REWORK SIDING, WHOSE ONLY CORRECT STATE IS EMPTY. bin/requeue-drifting.sh
	# copies drifting files into library/rework/<type>, a Tdarr library watches it,
	# and the flow's last node DELETES each file as it promotes the output - so a
	# file still sitting there is one the flow did not finish with.
	#
	# AND NOTHING ELSE ON THIS HOST WOULD SAY SO. That is the whole reason this
	# check exists rather than being left to Tdarr: a failed Tdarr job leaves no
	# failed unit and no unhealthy container - tdarr-node-01 goes on reporting
	# healthy, because serving is what it is probed for - and the job sits on the
	# Jobs tab where only somebody already looking would find it. The siding is the
	# witness, the way the agent fleet's marker is.
	#
	# AGE, NOT COUNT, IS THE FINDING. A batch in flight is the ordinary state for
	# tens of minutes at a time and must read as work rather than as a fault; two
	# NVENC sessions at 100% is what that looks like. Six hours is well past the
	# slowest single file this flow has produced and comfortably inside a batch,
	# so it separates "encoding" from "stuck" without knowing Tdarr's queue.
	#
	# NOTE AND NEVER WARN, on media.keyframe_drift's own precedent one gate up: the
	# backlog it belongs to is deliberately unalerted, and a stuck file is a thing
	# to notice while deciding what to do next rather than a page. It is also a
	# FAIL that must not exist - a FAIL here would block an OS security update over
	# a film, which is the mistake SuccessExitStatus=1 was added to undo.
	rework_dir="${HOME_SERVER_REWORK_DIR:-${DOCKER_VOLUME_MEDIA:-/mnt/media}/library/rework}"
	rework_n="" rework_oldest_h=""
	if [ -d "$rework_dir" ]; then
		rework_n=$(find "$rework_dir" -type f ! -name '.*' 2>/dev/null | grep -c . || true)
		case "$rework_n" in ''|*[!0-9]*) rework_n=0 ;; esac
		if [ "$rework_n" -gt 0 ]; then
			rework_old=$(find "$rework_dir" -type f ! -name '.*' -printf '%T@\n' 2>/dev/null \
				| sort -n | head -1 | cut -d. -f1)
			case "${rework_old:-}" in
				''|*[!0-9]*) ;;
				*) rework_oldest_h=$(( ( $(date +%s) - rework_old ) / 3600 )) ;;
			esac
		fi
	fi
	fact media_rework_queued "${rework_n:-}" num
	fact media_rework_oldest_h "${rework_oldest_h:-}" num
	if [ ! -d "$rework_dir" ]; then
		note media.rework_stuck "no rework siding at $rework_dir - nothing has been re-queued, which is the ordinary state; bin/requeue-drifting.sh refuses rather than creating it, because a directory nothing watches would swallow the files"
	elif [ "$rework_n" -eq 0 ]; then
		ok media.rework_stuck "the rework siding is empty - nothing is mid-re-transcode and nothing has been left behind"
	elif [ -n "$rework_oldest_h" ] && [ "$rework_oldest_h" -ge 6 ]; then
		note media.rework_stuck "$rework_n file(s) have been in the rework siding for ${rework_oldest_h}h - the flow deletes each one as it promotes the output, so this long means a job failed and left it. A failed Tdarr job leaves no failed unit and no unhealthy container, so nothing else here would say so: read Tdarr's Jobs tab, and 'find $rework_dir -type f -printf \"%T+ %p\\n\" | sort | head'"
	else
		ok media.rework_stuck "$rework_n file(s) in the rework siding, oldest ${rework_oldest_h:-0}h - a batch in flight, which is what this looks like while the encoder is working"
	fi

	# Scratch space check for Tdarr NVMe cache
	tdarr_scratch="${DOCKER_VOLUME_CACHE:-/var/home-server/cache}/tdarr"
	if [ -d "$tdarr_scratch" ]; then
		sc_total=$(df -P "$tdarr_scratch" | awk 'NR==2 {print $2}' 2>/dev/null || true)
		sc_avail=$(df -P "$tdarr_scratch" | awk 'NR==2 {print $4}' 2>/dev/null || true)
		if [ -n "$sc_total" ] && [ "$sc_total" -gt 0 ]; then
			sc_pct=$(( (sc_avail * 100) / sc_total ))
			fact media_scratch_free_pct "$sc_pct" num
			if [ "$sc_pct" -lt 15 ]; then
				warn media.scratch_space "NVMe transcode scratch buffer has only ${sc_pct}% free headroom (<15%)"
			else
				ok media.scratch_space "NVMe transcode scratch buffer has ${sc_pct}% free headroom"
			fi
		fi
	fi

	# --------------------------------------------------------------------------
	# Logs. The policy, and whether it is actually in force.
	# --------------------------------------------------------------------------
	# EVERY CHECK HERE IS WARN OR PASS, NEVER FAIL, and that is a constraint
	# rather than a preference. bin/reboot-host.sh refuses to reboot a host this
	# battery calls unhealthy, so a FAIL here would block reboots over a log
	# directory - and none of these findings is fixed by a reboot or a rollback.
	# It is the same mistake the /boot pin logic above already documents.
	#
	# THE EXPECTED VALUES ARE DECLARED HERE AS WELL AS IN THE DROP-IN, on
	# purpose. A check that reads its expectation out of the file it is checking
	# asserts only that the file parses - the same argument as greenboot's
	# ordering drop-in, which is asserted by its effect rather than its presence.
	say logs "Logs"
	jd_want_max=16G jd_want_retention=90d
	jd_cap_mb=16384 cfg_log_ceiling_mb=500

	# The EFFECT of Storage=persistent, not the setting. Without this directory
	# the journal is tmpfs, nothing survives a reboot, and every other check in
	# this section is measuring something that is about to be thrown away.
	if [ -d /var/log/journal ]; then
		ok logs.persistent "the journal is persistent"
	else
		warn logs.persistent "/var/log/journal does not exist - the journal is tmpfs and a reboot loses all of it"
	fi

	# Ask systemd what it MERGED, not what is on disk. A drop-in can be present
	# and not loaded, and `ls` cannot tell the difference.
	jcfg=$(systemd-analyze cat-config systemd/journald.conf 2>/dev/null)
	if [ -z "$jcfg" ]; then
		warn logs.dropin_loaded "could not read the effective journald configuration"
	elif grep -q '10-home-server.conf' <<<"$jcfg"; then
		ok logs.dropin_loaded "the home-server journald drop-in is loaded"
	else
		warn logs.dropin_loaded "no home-server journald drop-in is loaded - retention is whatever the default happens to be"
	fi

	# tail -1 reproduces systemd's own last-wins precedence, so a later-sorting
	# drop-in that overrides ours is caught rather than hidden.
	jval() { sed -n "s/^[[:space:]]*$1=//p" <<<"$jcfg" | tail -1; }
	jd_bad=""
	[ "$(jval SystemMaxUse)"     = "$jd_want_max" ]       || jd_bad="$jd_bad SystemMaxUse=$(jval SystemMaxUse)"
	[ "$(jval MaxRetentionSec)"  = "$jd_want_retention" ] || jd_bad="$jd_bad MaxRetentionSec=$(jval MaxRetentionSec)"
	if [ -z "$jcfg" ]; then
		: # already warned above; do not say the same thing twice
	elif [ -z "$jd_bad" ]; then
		ok logs.dropin_values "journald keeps ${jd_want_retention}, capped at ${jd_want_max}"
	else
		warn logs.dropin_values "journald policy differs from this repo:${jd_bad}"
	fi

	# THE EFFECT CHECK THAT MAKES THE TWO ABOVE MEAN ANYTHING. If usage is over
	# the declared cap then journald is not enforcing what the file says,
	# whatever the file says.
	jd_mb=$(du -sm /var/log/journal 2>/dev/null | awk '{print $1}')
	fact journal_mb "${jd_mb:-}" num
	fact journal_cap_mb "$jd_cap_mb" num
	if [ -z "$jd_mb" ]; then
		warn logs.disk_usage "could not measure /var/log/journal"
	elif [ "$jd_mb" -le "$jd_cap_mb" ]; then
		ok logs.disk_usage "journal is ${jd_mb}M of ${jd_cap_mb}M"
	else
		warn logs.disk_usage "journal is ${jd_mb}M, over the ${jd_cap_mb}M cap - the limit is not being enforced"
	fi

	# Measured rather than declared. head -1 exits early on SIGPIPE, so this
	# reads the front of the journal rather than all of it - 6ms, not seconds.
	jd_oldest=$(journalctl -q -o short-unix --no-pager 2>/dev/null | head -1 | cut -d. -f1)
	if [ -n "${jd_oldest##*[!0-9]*}" ] && [ -n "$jd_oldest" ]; then
		jd_days=$(( ( $(date +%s) - jd_oldest ) / 86400 ))
		fact journal_retention_days "$jd_days" num
		# The interesting case is not "short" on its own - a freshly installed
		# host is legitimately short. It is short WHILE AT THE CAP, which means
		# size is the binding constraint and the stated 90 days is fiction.
		if [ "$jd_days" -lt 30 ] && [ "${jd_mb:-0}" -ge "$jd_cap_mb" ]; then
			warn logs.retention "only ${jd_days}d of journal and it is at the size cap - volume has outgrown the ${jd_want_retention} policy"
		else
			ok logs.retention "${jd_days}d of journal history"
		fi
	else
		fact journal_retention_days "" num
		warn logs.retention "could not read the oldest journal entry"
	fi

	# These are log lines that were LOST. A rate limit doing its job silently is
	# how the one line you needed goes missing, so it has to be counted rather
	# than assumed absent - which is also why the drop-in states the limits.
	sup_raw=$(journalctl -q --no-pager --since=-24h -u systemd-journald -o cat 2>/dev/null | grep '^Suppressed ' || true)
	sup_n=$(sed -n 's/^Suppressed \([0-9]*\) messages.*/\1/p' <<<"$sup_raw" | awk '{s += $1} END {print s + 0}')
	fact journal_suppressed_24h "${sup_n:-0}" num
	if [ "${sup_n:-0}" -eq 0 ]; then
		ok logs.suppressed_24h "journald dropped nothing in 24h"
	else
		warn logs.suppressed_24h "journald dropped ${sup_n} messages in 24h - absence of a log line is no longer evidence"
	fi

	# PROVEN, NOT READ. podman info does not expose healthcheck_events, so the
	# only way to know host/containers/containers.conf is in force is to count
	# the events it is supposed to have stopped - the same argument as the
	# nightly off-site delete-probe.
	#
	# 15 MINUTES, not 60. The window has to be long enough that zero cannot
	# happen by chance and short enough to clear promptly after a change: with
	# gluetun at 5s, most containers at 60s and the Tdarr nodes at 120s, a
	# quarter of an hour is several hundred events if the setting is on. At 60m
	# it was safe but took a full hour to stop reporting events that predated
	# the fix, which reads as "the change did not work".
	#
	# timeout, because `podman events` streams by default and a hung probe in an
	# hourly timer has nothing else bounding it. An inconclusive probe is a WARN,
	# never a pass: unknown is not zero.
	if hc_out=$(timeout 15 podman events --since=15m --until=1s \
			--filter event=health_status --format '{{.Status}}' 2>/dev/null); then
		hc_n=$(grep -c . <<<"$hc_out" || true)
		[ -n "$hc_out" ] || hc_n=0
		fact healthcheck_events_15m "$hc_n" num
		if [ "$hc_n" -eq 0 ] && [ "${running:-0}" -eq 0 ]; then
			# ZERO EVENTS FROM ZERO CONTAINERS PROVES NOTHING. Without this the
			# probe reads PASS on a host where the whole stack is down, which is
			# the reading least likely to be true and most likely to be trusted.
			note logs.healthcheck_events "no containers running - healthcheck_events cannot be proved either way"
		elif [ "$hc_n" -eq 0 ]; then
			ok logs.healthcheck_events "no health_status events from $running containers - healthcheck_events is off"
		else
			warn logs.healthcheck_events "$hc_n health_status events in the last 15 min - healthcheck_events=false is NOT in force, and they are ~47% of journal volume"
		fi
	else
		fact healthcheck_events_15m "" num
		warn logs.healthcheck_events "could not read podman events - cannot prove healthcheck_events is off"
	fi

	# config/ is the one thing here that cannot be rebuilt from git, and it is
	# staged and copied to two restic repositories every night. The backup
	# already excludes these directories, so this is about the NVMe rather than
	# the snapshots - an app that starts looping fills the disk config/ is on.
	cfgroot="${DOCKER_VOLUME_CONFIG:-/var/home-server/config}"
	cfg_log_mb=0 cfg_log_top=""
	if [ -d "$cfgroot" ]; then
		# Process substitution rather than a pipe, so the accumulator survives
		# the loop - same idiom as bin/lint-repo.sh. sort -rn puts the largest
		# first, so the first iteration names the offender.
		while read -r sz path; do
			cfg_log_mb=$(( cfg_log_mb + sz ))
			[ -n "$cfg_log_top" ] || cfg_log_top="${path#"$cfgroot"/} (${sz}M)"
		done < <(find "$cfgroot" -maxdepth 3 -type d \( -name logs -o -name log -o -name Logs \) \
			-print0 2>/dev/null | xargs -0 -r du -sm 2>/dev/null | sort -rn)
		fact config_log_mb "$cfg_log_mb" num
		if [ "$cfg_log_mb" -le "$cfg_log_ceiling_mb" ]; then
			ok logs.config_log_size "app logs under config/ are ${cfg_log_mb}M"
		else
			warn logs.config_log_size "app logs under config/ are ${cfg_log_mb}M, over ${cfg_log_ceiling_mb}M - largest is ${cfg_log_top}"
		fi
	else
		fact config_log_mb "" num
		note logs.config_log_size "no config tree at $cfgroot - not measured"
	fi

	# --------------------------------------------------------------------------
	# Metrics. Is anything recording, and is it recording the truth?
	# --------------------------------------------------------------------------
	# EVERY CHECK HERE IS WARN OR PASS, NEVER FAIL, for exactly the reason the
	# Logs section above gives: bin/reboot-host.sh and bin/reboot-when-staged.sh
	# both refuse to act on a host this battery calls unhealthy, so a FAIL here
	# would let a stopped collector block an OS security update. None of these
	# findings is fixed by a reboot or by a rollback.
	#
	# The host cannot route to a rootless podman bridge, so every query goes in
	# through `podman exec` - the same escape hatch containers.gpu_* uses, and
	# the reason net-metrics needs no published port.
	say metrics "Metrics"

	if [ "$(systemctl --user is-enabled home-server-metrics.timer 2>/dev/null)" = enabled ]; then
		ok metrics.timer_enabled "home-server-metrics.timer enabled"
	else
		warn metrics.timer_enabled "home-server-metrics.timer is not enabled - the host-side series stop and every graph of them freezes"
	fi

	# DELIBERATELY NOT check_timer_run. That helper grades in whole hours -
	# age=$((.../3600)) against stale_h=$((period*2/3600)) - so against a
	# 30-second period it compares a zero-hour age to a zero-hour threshold and
	# passes a collector that stopped 55 minutes ago. Second resolution here,
	# with the same uptime guard the helper uses, because a machine that booted
	# a minute ago has legitimately not collected anything yet.
	m_ok=$(sed -n 's/^last_ok_at=//p' \
		"$HOME/.cache/home-server/metrics-state" 2>/dev/null | tail -1)
	# WHICH SOURCE, which this check could not say for the two hours it spent
	# correctly reporting an age nobody could act on. The marker's list is
	# STICKY - a slow source that did not run this tick keeps its verdict, see
	# degraded_sources() - so an hourly battery can sample it at all; before
	# that it was empty on nine ticks in ten and this would have read clean
	# ~90% of the time it was asked.
	m_failed=$(sed -n 's/^sources_failed=//p' \
		"$HOME/.cache/home-server/metrics-state" 2>/dev/null | tail -1)
	m_why=
	[ -z "$m_failed" ] || m_why=" - $(printf '%s' "$m_failed" | tr ',' ' ') failing"
	m_age=
	if [ -n "$m_ok" ]; then
		m_epoch=$(date -d "$m_ok" +%s 2>/dev/null)
		[ -z "$m_epoch" ] || m_age=$(( $(date +%s) - m_epoch ))
	fi
	if [ -n "$m_age" ] && [ "$m_age" -le 300 ]; then
		ok metrics.collector_fresh "metrics collected ${m_age}s ago"
	elif [ -n "$m_age" ]; then
		warn metrics.collector_fresh "the last successful collection was ${m_age}s ago, limit 300s${m_why} - those graphs are showing a gap, not a healthy host"
	elif [ "${uptime_s:-0}" -lt 120 ]; then
		ok metrics.collector_fresh "nothing collected in the ${uptime_s}s since boot - not yet due"
	else
		warn metrics.collector_fresh "the collector has no record of a successful run${m_why}"
	fi
	fact metrics_last_ok_at "${m_ok:-}"
	# A STRING, so source_status mints no home_server_metrics_sources_failed
	# from it - only bool and numeric facts become series, which is what keeps
	# this clear of bin/lint-repo.sh's fact/metric collision leg.
	fact metrics_sources_failed "${m_failed:-}"
	fact metrics_collect_age_s "${m_age:-}" num

	# Endpoints that need no URL encoding are chosen deliberately. The
	# label-values API answers "which collectors are running" and the targets
	# API answers "how many are down" without a PromQL matcher, so this section
	# carries no percent-encoded query strings for a later edit to break
	# silently. promq is only for bare metric names.
	promq() {  # <metric name, no braces or matchers> -> first sample value
		podman exec prometheus wget -q -O - \
			"http://127.0.0.1:9090/api/v1/query?query=$1" 2>/dev/null \
			| jq -r '.data.result[0].value[1] // empty' 2>/dev/null
	}

	prom_up=
	if podman exec prometheus wget -q -O /dev/null \
		http://127.0.0.1:9090/-/healthy 2>/dev/null; then
		prom_up=1
		ok metrics.prometheus_up "prometheus is answering"
	else
		warn metrics.prometheus_up "prometheus is not answering /-/healthy - nothing is being recorded"
	fi

	# THE CHECK THIS SECTION EXISTS FOR. A dead exporter does not blank a graph,
	# it freezes it at the last value it managed to scrape - which renders as a
	# flat, healthy-looking line. Nothing else here would notice.
	tgt_json=
	[ -z "$prom_up" ] || tgt_json=$(podman exec prometheus wget -q -O - \
		'http://127.0.0.1:9090/api/v1/targets?state=active' 2>/dev/null)
	tgt_total=$(printf '%s' "$tgt_json" | jq -r '.data.activeTargets|length' 2>/dev/null)
	tgt_down=$(printf '%s' "$tgt_json" \
		| jq -r '[.data.activeTargets[]|select(.health!="up")]|length' 2>/dev/null)
	tgt_names=$(printf '%s' "$tgt_json" \
		| jq -r '[.data.activeTargets[]|select(.health!="up")|.scrapePool]|unique|join(" ")' 2>/dev/null)
	if [ -z "${tgt_total:-}" ]; then
		warn metrics.targets_down "the scrape target list could not be read"
	elif [ "${tgt_down:-0}" -eq 0 ]; then
		ok metrics.targets_down "all $tgt_total scrape targets up"
	else
		warn metrics.targets_down "$tgt_down of $tgt_total scrape targets down ($tgt_names) - those graphs are frozen, not blank"
	fi
	fact metrics_targets_total "${tgt_total:-}" num
	fact metrics_targets_down "${tgt_down:-}" num

	# --------------------------------------------------------------------------
	# The alerting path, which cannot be trusted to report its own failure
	# --------------------------------------------------------------------------
	# EVERY OTHER CHECK IN THIS SCRIPT IS WATCHED BY THE ALERTING CHAIN. This one
	# watches the chain, and it has to live here rather than in a Prometheus rule
	# for the obvious reason: a rule about a broken notifier cannot be delivered
	# by the notifier. status.json and the MOTD are the out-of-band channel, so
	# these three findings are the only warning that alerting has stopped.
	#
	# It is also the exact failure this deployment actually hit. Alertmanager
	# named a password file on the read-only mount, where ExecStartPre= cannot
	# write it - so every container stayed healthy, promtool and amtool both
	# passed, Prometheus discovered the Alertmanager, and every notification
	# failed with a 401 recorded nowhere but Alertmanager's own log.
	rules_n=
	[ -z "$prom_up" ] || rules_n=$(podman exec prometheus wget -q -O - \
		http://127.0.0.1:9090/api/v1/rules 2>/dev/null \
		| jq -r '[.data.groups[].rules[]]|length' 2>/dev/null)
	if [ -z "${rules_n:-}" ]; then
		warn metrics.alert_rules "the alerting rules could not be read"
	elif [ "$rules_n" -gt 0 ]; then
		ok metrics.alert_rules "$rules_n alerting rules loaded"
	else
		warn metrics.alert_rules "no alerting rules are loaded - nothing can fire"
	fi
	fact metrics_alert_rules "${rules_n:-}" num

	am_n=
	[ -z "$prom_up" ] || am_n=$(podman exec prometheus wget -q -O - \
		http://127.0.0.1:9090/api/v1/alertmanagers 2>/dev/null \
		| jq -r '.data.activeAlertmanagers|length' 2>/dev/null)
	if [ -z "${am_n:-}" ]; then
		warn metrics.alertmanager_up "the Alertmanager list could not be read"
	elif [ "$am_n" -gt 0 ]; then
		ok metrics.alertmanager_up "$am_n Alertmanager reachable from prometheus"
	else
		warn metrics.alertmanager_up "prometheus has no Alertmanager - rules evaluate and go nowhere"
	fi

	# Delivery, as opposed to configuration. A rising error counter is the
	# signature of a bridge that is refusing or unreachable, and it is the only
	# place that shows up short of reading the journal.
	notify_err=$(promq 'increase(prometheus_notifications_errors_total[1h])')
	notify_err=${notify_err%%.*}
	if [ -z "${notify_err:-}" ]; then
		note metrics.alert_delivery "notification errors not measured"
	elif [ "$notify_err" -eq 0 ]; then
		ok metrics.alert_delivery "no alert delivery errors in the last hour"
	else
		warn metrics.alert_delivery "$notify_err alert deliveries failed in the last hour - alerts are being evaluated and dropped"
	fi
	fact metrics_notify_errors "${notify_err:-}" num

	# THE HOP AFTER THAT ONE. metrics.alert_delivery above measures Prometheus
	# handing an alert to Alertmanager; this measures Alertmanager handing it to
	# the ntfy bridge, which is where the credential lives and therefore where a
	# 401 happens. Until 2026-08-19 nothing measured it at all, for a reason
	# worth keeping: Alertmanager appears in prometheus.yml under `alerting:`,
	# which makes it a destination rather than a scrape target, so its counters
	# existed and were collected by nobody.
	#
	# NOT MEASURED IS ITS OWN ANSWER HERE, deliberately. A zero would claim the
	# bridge is fine, and the state this is most likely to be in on a host where
	# something is wrong is "the series is missing", which is the one reading
	# that must not be reported as healthy.
	bridge_err=$(promq 'increase(alertmanager_notifications_failed_total{integration="webhook"}[1h])')
	bridge_err=${bridge_err%%.*}
	if [ -z "${bridge_err:-}" ]; then
		warn metrics.alert_bridge "the Alertmanager->ntfy counters are not being collected - the last hop to the phone is unmeasured"
	elif [ "$bridge_err" -eq 0 ]; then
		ok metrics.alert_bridge "no ntfy bridge delivery failures in the last hour"
	else
		bad metrics.alert_bridge "$bridge_err notification(s) failed on the Alertmanager->ntfy hop in the last hour - alerts are grouped and then dropped, so nothing reaches the phone"
	fi
	fact metrics_bridge_errors "${bridge_err:-}" num

	# node-exporter's namespace-scoped collectors must stay off. /proc/net is a
	# symlink to self/net, so it resolves in the READER's network namespace and
	# not in the mounted procfs - a bridge-networked node-exporter therefore
	# reports its own container's interfaces while looking exactly like it is
	# reporting the host's. Wrong numbers under the right names, which is the
	# one failure a dashboard cannot show you.
	#
	# Asserted by which collectors are RUNNING, not by which series exist:
	# bin/collect-metrics.py supplies the real node_network_* through the
	# textfile collector, so by name the two are indistinguishable.
	cols=
	[ -z "$prom_up" ] || cols=$(podman exec prometheus wget -q -O - \
		'http://127.0.0.1:9090/api/v1/label/collector/values' 2>/dev/null \
		| jq -r '.data[]?' 2>/dev/null)
	netns_on=$(printf '%s\n' "$cols" \
		| grep -xE 'netdev|netstat|netclass|sockstat|softnet|arp|conntrack|udp_queues' \
		| paste -sd' ' -)
	if [ -z "$cols" ]; then
		warn metrics.node_netns_scope "node-exporter's collector list could not be read"
	elif [ -z "$netns_on" ]; then
		ok metrics.node_netns_scope "node-exporter's namespace-scoped collectors are off"
	else
		warn metrics.node_netns_scope "node-exporter is running namespace-scoped collectors ($netns_on) - those series describe its own container, not the host"
	fi

	# The per-segment byte counters, which are the whole data layer of the
	# Network page. ABSENT AND ZERO ARE DIFFERENT ANSWERS and both are asked
	# for: an empty read means source_container_network did not run at all, a
	# zero means it ran and matched nothing. Either way every spoke on that page
	# renders as unmeasured - which is the correct rendering, and still a thing
	# somebody should be told about rather than left to notice.
	#
	# WARN, never FAIL, for the reason the rest of this section gives: the
	# reboot scripts gate on this battery, and a blank network panel must never
	# hold up an OS security update.
	cn_pairs=$(promq home_server_container_network_pairs); cn_pairs=${cn_pairs%%.*}
	cn_unmap=$(promq home_server_container_network_unmapped_interfaces); cn_unmap=${cn_unmap%%.*}
	if [ -z "$prom_up" ] || [ -z "${cn_pairs:-}" ]; then
		warn metrics.container_network "the per-segment byte counters could not be read - source_container_network may not have run at all"
	elif [ "$cn_pairs" -eq 0 ]; then
		warn metrics.container_network "no container/segment pair was measured - every spoke on the Network page reads as unmeasured"
	elif [ "${cn_unmap:-0}" -ne 0 ]; then
		warn metrics.container_network "$cn_pairs pair(s) measured, but $cn_unmap interface(s) matched no podman network and are not a tunnel - traffic is being dropped on the floor"
	else
		ok metrics.container_network "$cn_pairs container/segment pairs measured"
	fi
	fact metrics_container_network_pairs "${cn_pairs:-}" num

	# A collector that fails on every scrape emits NOTHING, which looks exactly
	# like a metric nobody configured - no gap in a graph, no error in a
	# dashboard, just a panel that was never built. node_exporter keeps a
	# success flag per collector precisely so this is answerable, and it is worth
	# asking: three of them failed on the first deploy here, one of them
	# filesystem, and the only visible symptom was an empty query.
	failed_cols=$(podman exec prometheus wget -q -O - \
		'http://127.0.0.1:9090/api/v1/query?query=node_scrape_collector_success' 2>/dev/null \
		| jq -r '[.data.result[]|select(.value[1]=="0")|.metric.collector]|sort|join(" ")' 2>/dev/null)
	if [ -z "$prom_up" ]; then
		warn metrics.exporter_collectors "node-exporter's collector results could not be read"
	elif [ -z "$failed_cols" ]; then
		ok metrics.exporter_collectors "every node-exporter collector is succeeding"
	else
		warn metrics.exporter_collectors "node-exporter collectors failing silently: $failed_cols - each emits no series at all, which reads as 'not configured'"
	fi

	# Cardinality is what decides whether this store stays smaller than config/.
	# The first symptom of an unbounded label is the unit being killed at
	# MemoryMax, not a slow dashboard, so it is worth seeing it climb.
	#
	# 4500 IS DERIVED FROM A MEASUREMENT, not picked, and it has been raised
	# once. The original was 4000 against a steady state of 2896 on 2026-08-15 -
	# node-exporter's own, the collector's ~1050 through the textfile, and
	# Prometheus' self-scrape - which left about 38% headroom for the things
	# that legitimately grow.
	#
	# THE AGENT FLEET SPENT THAT HEADROOM. A container is 41-45 series measured
	# (windmill-db 41, windmill-server 45), so the store went from 2896 to 3924
	# over four days of new units, and step 8's two Windmill workers plus one
	# check were a further ~91 - landing near 4015 against a ceiling of 4000.
	# Deploying into a permanent WARN is not a budget, so the ceiling moved with
	# the reason written down rather than the finding being silenced.
	#
	# 4500 IS DELIBERATELY TIGHT - about ten more containers. The failure this
	# exists to catch is a label carrying a path, an id or an address, which
	# arrives in the hundreds rather than the dozens, so a generous ceiling
	# would not catch it any later but would hide ordinary growth for years.
	#
	# READ THE LIVE COUNT, NOT THIS ONE, WHEN RE-DERIVING IT. This check reads
	# head series, which counts every series in the head block whether or not it
	# is still receiving samples; `count({__name__=~".+"})` counts only the live
	# ones. The two agreed to within 3% once the head had compacted.
	#
	# EXPECT A TRANSIENT BREACH AFTER ANY RENAME, for that same reason. A series
	# that stops receiving samples stays in the head block until it is compacted
	# out, roughly two hours, so during that window both names are counted: the
	# rename to upstream container_* names read 3378 against a live 2896.
	# THE CEILING IS NOW DERIVED, because picking it is what put the store 16
	# series from its own limit on 2026-09-09 with every signal green. 4500 was
	# re-picked once already, from 4000, under exactly the pressure that had
	# just recurred - and re-picking a third time would have been the pattern
	# rather than the fix. Every term below is a measured or a chosen quantity
	# with a name, so the next person can see which one moved:
	#
	#   SERIES_BASE       what the store costs with NO services: node-exporter's
	#                     own, Prometheus' self-scrape, and the collector's
	#                     host-level series. MEASURED 2026-09-09 as head 4393
	#                     (4484 less the 91 retired that day) minus 45 x 27.
	#   SERIES_PER_SERVICE the marginal cost of one more service, unchanged and
	#                     still the measured maximum - windmill-db 41,
	#                     windmill-server 45. Note this is the cost of a
	#                     SERVICE, not of a container label: only 617 of the
	#                     1272 home_server_ series carry `container` at all.
	#   HEADROOM_SERVICES the slack, chosen rather than measured. Ten, which is
	#                     what 4500 bought in 2026-08 before the fleet spent it.
	#
	# COUNTED FROM stacks/, NOT FROM podman - the same authority
	# update.policy_count and containers.units_active use, and for a sharper
	# reason here: ephemeral CI lanes and conduct phase containers come and go,
	# so a budget keyed on RUNNING containers would breathe by several hundred
	# series and grade a different question every hour. A quadlet appears when
	# somebody adds a service, which is exactly when the budget should move.
	#
	# The label-explosion property survives the change: a path or an id arrives
	# in the hundreds, so it still breaches at once against ten services of
	# slack - while ordinary growth now moves the ceiling with itself.
	SERIES_BASE=3178
	SERIES_PER_SERVICE=45
	HEADROOM_SERVICES=10
	svc_count=$(find "$repo"/stacks -maxdepth 2 -name '*.container' 2>/dev/null | wc -l)
	series_expected=$(( SERIES_BASE + SERIES_PER_SERVICE * ${svc_count:-0} ))
	series_budget=$(( series_expected + SERIES_PER_SERVICE * HEADROOM_SERVICES ))

	series=$(promq prometheus_tsdb_head_series)
	series=${series%%.*}
	if [ -z "$series" ]; then
		warn metrics.series_count "the active series count could not be read"
	elif [ "${svc_count:-0}" -eq 0 ]; then
		# The glob failed, so the budget would be BASE alone and every host
		# would breach. Only an explicit answer counts.
		note metrics.series_count "$series active series - no quadlets found to size the budget against, so it was not measured"
	elif [ "$series" -le "$series_expected" ]; then
		ok metrics.series_count "$series active series, ${series_budget} budgeted for ${svc_count} services"
	elif [ "$series" -le "$series_budget" ]; then
		# INSIDE THE SLACK, AND WORTH SAYING SO. The old check went silent right
		# up to the breach, which is how a single commit could take 90% of the
		# remaining room without anything mentioning it.
		note metrics.series_count "$series active series of ${series_budget} - $(( (series_budget - series) / SERIES_PER_SERVICE )) more services' worth of room"
	else
		# NAME THE LIKELY CAUSE FROM THE ARITHMETIC. The old message said only
		# "look for a label carrying a path, a title, an id or an address",
		# which is the right advice for an explosion and the wrong advice for
		# ordinary growth - and growth is what was actually about to happen.
		over=$(( series - series_expected ))
		warn metrics.series_count "$series active series, over the ${series_budget} budget for ${svc_count} services - ${over} beyond what those services explain, so at $(( over / SERIES_PER_SERVICE )) services' worth this is $([ "$over" -gt $(( SERIES_PER_SERVICE * HEADROOM_SERVICES * 2 )) ] && echo 'far too much for growth: look for a label carrying a path, a title, an id or an address' || echo 'ordinary growth: re-derive SERIES_BASE, or retire what nothing reads')"
	fi
	fact metrics_series "${series:-}" num
	fact metrics_series_budget "${series_budget:-}" num

	# Retention is two limits, whichever is reached first, and this is the
	# tripwire for neither being enforced. It shares nvme0n1p4 with config/ and
	# /var/backups, so it is the NVMe this protects rather than the graphs.
	tsdbroot="${DOCKER_VOLUME_CONFIG:-/var/home-server/config}/prometheus"
	tsdb_mb=
	[ ! -d "$tsdbroot" ] || tsdb_mb=$(du -sm "$tsdbroot" 2>/dev/null | cut -f1)
	tsdb_ceiling_mb=18432
	if [ -z "$tsdb_mb" ]; then
		note metrics.tsdb_size "no metrics store at $tsdbroot - not measured"
	elif [ "$tsdb_mb" -le "$tsdb_ceiling_mb" ]; then
		ok metrics.tsdb_size "the metrics store is ${tsdb_mb}M"
	else
		warn metrics.tsdb_size "the metrics store is ${tsdb_mb}M, over ${tsdb_ceiling_mb}M - retention is not being enforced"
	fi
	fact metrics_tsdb_mb "${tsdb_mb:-}" num

	# --------------------------------------------------------------------------
	# This script's own liveness - and the one question it must NOT ask.
	# --------------------------------------------------------------------------
	# THERE IS DELIBERATELY NO check_timer_run FOR home-server-verify.service
	# HERE. It was written, it shipped, and it failed on the server within the
	# minute, in a way worth keeping:
	#
	#   - Inside its own unit, ExecMainExitTimestamp is EMPTY - systemd clears it
	#     when the service starts and only sets it on exit. So the check read
	#     "has never run" and raised a FAIL.
	#   - That FAIL made the unit exit 1. The next run then read ExecMainStatus=1
	#     and raised "the last run FAILED". Permanently, having caused it.
	#
	# A self-referential FAIL that also gates bin/reboot-host.sh. This is exactly
	# the trap the Boot health section documents - a check grading its own
	# previous run - and the reasoning that it was somehow different here was
	# simply wrong.
	#
	# A script cannot assert its own liveness: if it is not running nothing
	# evaluates the assertion, and if it is running the answer is trivially yes.
	# THAT is why status.json carries generated_at and lives somewhere a reboot
	# does not wipe - a stopped timer is detectable only from outside, by a
	# reader noticing the document has gone stale.
	#
	# What IS answerable from in here is the question one step earlier: is the
	# timer even armed? That reads systemd's configuration rather than this
	# script's own output, so it has no feedback loop.
	# ==========================================================================
	say capacity "Capacity"
	# --------------------------------------------------------------------------
	# WHAT NOTHING ON THIS HOST WAS ADDING UP. Every consumer of /var was sized
	# against the free space on the day it was written, and no two of them were
	# ever summed: the artifact store's 30-day window, three CI lanes at 20 GB
	# each, the TSDB's 16 GB and the journal's 16 GB. On 2026-09-09, with /var at
	# 146 GiB of 232 and 86 GiB free, those ceilings between them committed more
	# than the free space that was left - and every check on the host was green,
	# because each consumer was comfortably inside its own limit.
	#
	# THE INPUT IS bin/storage-census.sh's MARKER AND NOT A du HERE. The battery
	# is what --greenboot runs and its exit code decides whether the OS rolls
	# back; four traversals of 150 GB do not belong on that path. The census is
	# hourly on its own timer and this reads what it left, which is the same
	# "one measurement, several readers" shape ci.artifact_store already has.
	# --------------------------------------------------------------------------
	cen_at=$(census_get census_at)

	cap_total=$(census_get df_total_mb)
	cap_used=$(census_get df_used_mb)
	cap_unacc=$(census_get consumer_other_unaccounted_mb)

	# The census's own liveness. A stale census is not a capacity finding - it is
	# the reason the capacity findings below cannot be trusted, so it is graded
	# first and separately. Three hours is two of its hourly periods plus slack,
	# which is check_timer_run's own "stale at two periods" rule rather than a
	# number invented here.
	if [ -z "$cen_at" ]; then
		note capacity.census "bin/storage-census.sh has never recorded a walk - on a fresh install that means the one-time start in host/systemd/README.md was skipped, and nothing below is measured until it runs"
	else
		cen_e=$(date -d "$cen_at" +%s 2>/dev/null || echo "")
		cen_age=$(( ( $(date +%s) - ${cen_e:-0} ) / 3600 ))
		if [ -z "$cen_e" ]; then
			note capacity.census "the census marker's timestamp '$cen_at' could not be parsed - not measured"
		elif [ "$cen_age" -gt 3 ]; then
			warn capacity.census "the /var census last ran ${cen_age}h ago against an hourly timer - check home-server-storage-census.timer; every capacity finding below is that old"
		else
			ok capacity.census "the /var census ran ${cen_age}h ago"
		fi
	fi

	# --------------------------------------------------------------------------
	# Does the breakdown still add up?
	# --------------------------------------------------------------------------
	# THE CENSUS IS SELF-PROVING AND THIS IS WHERE THAT IS CASHED IN. Its named
	# consumers sum to df's used figure by construction, so whatever no consumer
	# claims lands in other_unaccounted rather than silently making every share
	# wrong. Measured on 2026-09-09: 1,925 MB of 150,468, 1.3% - essentially the
	# OS. A quarter is twenty times that and is reachable only when a root has
	# stopped being measured or something large has appeared that nothing names.
	if [ -z "$cap_unacc" ] || [ -z "$cap_used" ] || [ "${cap_used:-0}" -le 0 ]; then
		note capacity.var_breakdown "the census did not record a breakdown - not measured"
	else
		cap_unacc_pct=$(( cap_unacc * 100 / cap_used ))
		if [ "$cap_unacc_pct" -gt 25 ]; then
			warn capacity.var_breakdown "${cap_unacc}MB of /var's ${cap_used}MB (${cap_unacc_pct}%) is in nothing the census names - a consumer has appeared that bin/storage-census.sh does not measure, or one of its roots stopped being readable. Run it with --dry-run to see which"
		else
			ok capacity.var_breakdown "/var holds ${cap_used}MB, of which ${cap_unacc}MB (${cap_unacc_pct}%) is unaccounted"
		fi
	fi
	fact storage_unaccounted_mb "${cap_unacc:-}" num

	# --------------------------------------------------------------------------
	# The sum nobody was computing
	# --------------------------------------------------------------------------
	# COMMITTED = WHAT IS HELD NOW, PLUS WHAT EVERY CAPPED CONSUMER IS STILL
	# ENTITLED TO TAKE. Expressing it as headroom-still-owed rather than as a sum
	# of ceilings is what makes it composable: the TSDB is a part of config/ and
	# the journal a part of /var/log, so summing ceilings against consumers would
	# double-count the parts. Adding only the REMAINING entitlement is correct
	# whatever tree a capped thing lives in.
	#
	# THE CEILING SUMMED IS THE ENFORCED ONE, NEVER A CHECK'S TOLERANCE.
	# metrics.tsdb_size grades the store against 18432M, but that is the number
	# above which retention is provably not being enforced; what Prometheus
	# actually enforces is --storage.tsdb.retention.size=16GB in
	# stacks/infra/prometheus.container, so 16384 is what a commitment may claim.
	# Summing tolerances inflates every consumer by whatever slack its own check
	# was given, and the difference does not show up anywhere in the output.
	cap_committed=""
	if [ -n "$cap_used" ] && [ -n "$cap_total" ]; then
		cap_committed=$cap_used
		cap_owed() {
			# cap_owed <ceiling> <current>; adds the unused entitlement.
			[ -n "$2" ] || return 0
			[ "$1" -gt "$2" ] && cap_committed=$(( cap_committed + $1 - $2 ))
			return 0
		}
		cap_lanes=0
		for _l in $ci_lanes_enabled; do cap_lanes=$(( cap_lanes + 1 )); done
		cap_owed "$ci_artifact_budget_mb" "$(census_get consumer_ci_artifacts_mb)"
		# The same default bin/github-runner.sh resets a lane at; 16,384 since the
		# fifth lane, because five at the old 20,480 put this past 100%.
		[ "$cap_lanes" -gt 0 ] && cap_owed $(( cap_lanes * ${GITHUB_RUNNER_LANE_MAX_MB:-16384} )) "$(census_get consumer_ci_lanes_mb)"
		cap_owed "$jd_cap_mb" "$(census_get consumer_log_journal_mb)"
		cap_owed 16384 "${tsdb_mb:-}"
	fi

	if [ -z "$cap_committed" ] || [ -z "$cap_total" ] || [ "${cap_total:-0}" -le 0 ]; then
		note capacity.var_commitment "the census did not record /var's size - not measured"
	else
		cap_pct=$(( cap_committed * 100 / cap_total ))
		cap_msg="if every capped consumer reached its ceiling /var would hold ${cap_committed}MB of ${cap_total}MB (${cap_pct}%)"
		# 95 and 90 are FilesystemAlmostFull's and FilesystemFillingUp's own
		# lines one level up, so the three constants move together. WARN and NOTE
		# only, never FAIL: bin/reboot-host.sh refuses to act on a host this
		# battery calls unhealthy, and a capacity projection weeks out must never
		# hold up an OS security update.
		if [ "$cap_pct" -gt 95 ]; then
			warn capacity.var_commitment "$cap_msg - past FilesystemAlmostFull's line, and nothing would have done anything wrong. Lower a ceiling rather than deleting once by hand: CI_ARTIFACT_KEEP_DAYS, GITHUB_RUNNER_LANE_MAX_MB, SystemMaxUse, retention.size"
		elif [ "$cap_pct" -gt 90 ]; then
			note capacity.var_commitment "$cap_msg - past FilesystemFillingUp's line"
		else
			ok capacity.var_commitment "$cap_msg"
		fi
	fi
	fact storage_committed_mb "${cap_committed:-}" num
	fact storage_capacity_mb "${cap_total:-}" num

	say ingress "Ingress"
	# --------------------------------------------------------------------------
	# THE CHAIN EVERY PUBLIC HOSTNAME RESTS ON, AND NOTHING HERE HAD EVER READ A
	# CERTIFICATE. Fourteen names are served over TLS on Let's Encrypt certificates
	# Caddy issues per site block over DNS-01 against Gandi, and until 2026-09-09
	# no check on this host named one: not `cert`, not `acme`, not `dns`. The
	# `net` section is one check, about the LAN address.
	#
	# IT IS SILENT IN THREE DIRECTIONS AT ONCE, which is what makes it a section
	# rather than a line. A failed renewal is a JOURNAL entry, and this repository
	# deliberately does not alert on the journal - Jellyfin alone emits 2,644
	# priority-3 lines a day. Caddy stays HEALTHY throughout, serving an expiring
	# certificate perfectly until the second it expires; stacks/infra/caddy.container
	# says so in its own words - "the admin API on 2019 answering means the config
	# parsed and loaded, NOT that Caddy can still issue certificates". And the
	# route battery reads STATUS CODES, behind --routes, so it is not in the
	# hourly run and a 200 would prove nothing about expiry if it were.
	#
	# Measured 2026-09-09: ten of the fifteen expire on ONE day, because they were
	# issued together at the migration - so the outage is not one hostname, it is
	# all of them within hours of each other. Every certificate on disk was still
	# its FIRST issuance, 29 days before the first renewal Caddy had scheduled:
	# the DNS-01 path had not run since 2026-08-11 and nothing had ever exercised
	# it. Caddy renews at about thirty days remaining, so between "the renewal
	# started failing" and "everything is dark" there are thirty days in which
	# nothing on this host said anything.
	#
	# IT ASKS CADDY RATHER THAN RE-DERIVING THE POLICY. Beside each certificate is
	# a <name>.json carrying renewal_info._selectedTime - the moment Caddy has
	# decided it will renew THAT certificate, chosen out of Let's Encrypt's ARI
	# window. Reading it beats hardcoding "one third of the lifetime": it survives
	# Caddy changing its mind, and it is the rule ci.runtime_dir already states -
	# ask the ENGINE, do not read the policy back out of a file.
	#
	# WARN AND NOTE ONLY, NEVER FAIL, for the reason capacity.var_commitment gives
	# forty lines up: bin/reboot-host.sh and bin/reboot-when-staged.sh both refuse
	# to act on a host this battery calls unhealthy, so a certificate three weeks
	# out would block the OS security update it has nothing to do with. The
	# urgency is carried by the alert rule's severity, which is where it belongs.
	#
	# THE DNS HALF CANNOT DRIFT, WHICH DECIDES WHAT IS WORTH MEASURING. duckdns
	# logs "Detecting IPv4 via DuckDNS" - it asks duckdns.org what source address
	# its own request came from, so the record it sets IS this host's WAN address
	# by construction and no external address echo is needed here. What is
	# unmeasured is the updater dying: it serves no HTTP, so it never reports
	# health, and its rotated logs already hold 8 DuckDNS *website HTML* replies
	# against 4,936 successes. Those self-healed within the 5-minute retry, which
	# is why ingress.ddns_fresh grades a SUSTAINED failure and not a single one.
	#
	# Overridable so every branch below can be driven without waiting for a real
	# expiry - an untestable branch is the same shape as a check that cannot fail,
	# and this repository has found enough of those. Read only from the
	# environment, so nothing in the unit path can reach them.
	# --------------------------------------------------------------------------
	ing_cfg="${DOCKER_VOLUME_CONFIG:-/var/home-server/config}"
	ing_certs="${HOME_SERVER_CADDY_DATA:-$ing_cfg/caddy/data}/caddy/certificates"
	ing_ddns_log="${HOME_SERVER_DUCKDNS_LOG:-$ing_cfg/duckdns/duck.log}"
	# The Caddyfile and .env are overridable for the same reason the store is:
	# there is no rendered .env on a workstation, so without these two the
	# coverage and DNS branches could only ever be exercised on the server - and
	# a branch that can only be tested where it must not be tested is the same
	# shape as one that is never tested at all.
	ing_caddyfile="${HOME_SERVER_INGRESS_CADDYFILE:-$repo/apps/caddy/Caddyfile}"
	ing_env="${HOME_SERVER_INGRESS_ENV:-$repo/.env}"

	# DERIVED FROM THE CADDYFILE, NEVER A SECOND LIST. A hand-maintained copy of
	# the site blocks is what CLAUDE.md calls the most driftable shape this
	# repository has a name for, and the whole point of this check is to catch a
	# block whose certificate never issued - which a list written beside it could
	# not do. The two parenthesised SNIPPETS are not site blocks: there are 17
	# top-level blocks and 14 sites, and matching on the {$DOMAIN} placeholder is
	# what tells them apart.
	ing_domain=$(sed -n 's/^DOMAIN=//p' "$ing_env" 2>/dev/null | tail -1) || ing_domain=""
	# The placeholder is spelled [$]DOMAIN rather than \$DOMAIN because the
	# literal is what is wanted and shellcheck cannot tell the two apart inside
	# single quotes - SC2016 on a pattern that was already correct.
	ing_sites=$(grep -oE '^[a-z0-9][a-z0-9.-]*\.\{[$]DOMAIN\}' "$ing_caddyfile" 2>/dev/null |
		sed 's/\.{[$]DOMAIN}$//' | sort -u) || ing_sites=""
	# THE NAMES CADDY SERVES, which is what the two expiry checks grade. The store
	# outlives the Caddyfile: after the 2026-10-02 move to avanserv.me every
	# avanserv.com certificate stayed on disk, unrenewed by design, and read as a
	# renewal failure on fifteen names. Empty when the Caddyfile or DOMAIN cannot
	# be read, and then every certificate is graded, as before.
	ing_served=""
	if [ -n "$ing_domain" ]; then
		for ing_s in $ing_sites; do
			ing_served="$ing_served$ing_s.$ing_domain
"
		done
	fi
	ing_stale=0

	# THE FIRST FORWARD-LOOKING INTERVAL IN THIS FILE. Everything else here ages a
	# timestamp that has already happened; these subtract now from a date in the
	# future, so the sign is the other way round and an unparseable date has to
	# read as "not measured" rather than as an expiry in 1970.
	ing_now=$(date -u +%s)
	ing_present=0 ing_meta=0 ing_overdue=0
	ing_soon_d="" ing_soon_at="" ing_soon_host="" ing_overdue_hosts="" ing_hosts=""
	ing_why=""

	if ! command -v openssl >/dev/null 2>&1; then
		# PATH is set at the top of this script, so this is a genuinely absent
		# binary rather than the non-interactive-ssh trap render-env.sh documents.
		ing_why="openssl is not installed"
	elif [ ! -d "$ing_certs" ]; then
		ing_why="no certificate store at $ing_certs"
	else
		# `find | sort` through a herestring rather than a pipe, so the counters
		# below survive the loop - and the empty case yields ONE empty line, which
		# is what the guard on the first line is for.
		while IFS= read -r ing_crt; do
			[ -n "$ing_crt" ] || continue
			ing_host=$(basename "$ing_crt" .crt)
			ing_hosts="$ing_hosts$ing_host
"
			if [ -n "$ing_served" ] &&
				! printf '%s' "$ing_served" | grep -qxF "$ing_host"; then
				ing_stale=$(( ing_stale + 1 ))
				continue
			fi
			ing_present=$(( ing_present + 1 ))
			# THE LEAF, WHICH IS THE ONE THAT MATTERS: a .crt here holds the
			# chain, and `openssl x509` reads the first certificate in it.
			ing_end=$(openssl x509 -in "$ing_crt" -noout -enddate 2>/dev/null |
				sed -n 's/^notAfter=//p')
			ing_end_e=$(date -d "$ing_end" +%s 2>/dev/null) || ing_end_e=""
			if [ -n "${ing_end_e:-}" ]; then
				ing_d=$(( ( ing_end_e - ing_now ) / 86400 ))
				if [ -z "$ing_soon_d" ] || [ "$ing_d" -lt "$ing_soon_d" ]; then
					ing_soon_d=$ing_d
					ing_soon_host=$ing_host
					ing_soon_at=$(date -u -d "@$ing_end_e" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null) ||
						ing_soon_at=""
				fi
			fi

			# CADDY'S OWN INTENT, AGAINST THE CERTIFICATE IT HAS NOT REPLACED. A
			# renewal that HAPPENED moves notBefore past the _selectedTime it was
			# scheduled for and writes a new one further out - so "now is past the
			# selected time AND the certificate on disk still predates it" is the
			# shape of a renewal that did not happen, and it is true from the
			# moment Caddy misses its own appointment rather than weeks later.
			ing_sel=$(jq -r '.issuer_data.renewal_info._selectedTime // empty' \
				"${ing_crt%.crt}.json" 2>/dev/null) || ing_sel=""
			[ -n "$ing_sel" ] && ing_meta=$(( ing_meta + 1 ))
			ing_sel_e=$(date -d "$ing_sel" +%s 2>/dev/null) || ing_sel_e=""
			ing_nb=$(openssl x509 -in "$ing_crt" -noout -startdate 2>/dev/null |
				sed -n 's/^notBefore=//p')
			ing_nb_e=$(date -d "$ing_nb" +%s 2>/dev/null) || ing_nb_e=""
			if [ -n "${ing_sel_e:-}" ] && [ -n "${ing_nb_e:-}" ] &&
				[ "$ing_now" -gt "$ing_sel_e" ] && [ "$ing_nb_e" -lt "$ing_sel_e" ]; then
				ing_overdue=$(( ing_overdue + 1 ))
				ing_overdue_hosts="$ing_overdue_hosts $ing_host"
			fi
		done <<< "$(find "$ing_certs" -name '*.crt' 2>/dev/null | sort)"
	fi

	# 21 and 30 are Caddy's own renewal point and nine days past it. A healthy
	# certificate here oscillates between 90 days and about 30, so 30 is "the
	# window has opened and Caddy should be acting" - a note, because on any
	# ordinary day it means the renewal is in progress - and 21 is "it opened
	# nine days ago and the certificate has not moved", which is a finding.
	ing_stale_note=""
	[ "$ing_stale" -gt 0 ] &&
		ing_stale_note="; $ing_stale more in the store name no site block and are not graded"
	if [ -n "$ing_why" ]; then
		note ingress.cert_expiry "$ing_why - the certificates cannot be read"
	elif [ "$ing_present" -eq 0 ]; then
		note ingress.cert_expiry "no certificates under $ing_certs - Caddy has issued none, or the store moved"
	elif [ -z "$ing_soon_d" ]; then
		note ingress.cert_expiry "$ing_present certificate(s) present and none carried a readable notAfter - not measured"
	elif [ "$ing_soon_d" -le 21 ]; then
		warn ingress.cert_expiry "the soonest certificate expires in ${ing_soon_d}d ($ing_soon_host, of $ing_present) - past Caddy's own renewal point by more than a week, so the renewal is not merely late. Read ingress.renewal_due first, then \`journalctl --user -u caddy\` for the ACME error; the credential is GANDI_BEARER_TOKEN and a Gandi PAT can expire"
	elif [ "$ing_soon_d" -le 30 ]; then
		note ingress.cert_expiry "the soonest certificate expires in ${ing_soon_d}d ($ing_soon_host, of $ing_present) - inside Caddy's renewal window, which is where a healthy certificate spends a few days a quarter"
	else
		ok ingress.cert_expiry "the soonest of $ing_present certificate(s) expires in ${ing_soon_d}d ($ing_soon_host)${ing_stale_note}"
	fi

	if [ -n "$ing_why" ]; then
		note ingress.renewal_due "$ing_why - Caddy's renewal intent cannot be compared against what is on disk"
	elif [ "$ing_present" -eq 0 ]; then
		note ingress.renewal_due "no certificates under $ing_certs - nothing to renew"
	elif [ "$ing_meta" -eq 0 ]; then
		note ingress.renewal_due "$ing_present certificate(s) and none carries renewal_info._selectedTime - Caddy has not polled ARI yet, or the metadata moved. ingress.cert_expiry is the backstop while this is unreadable"
	elif [ "$ing_overdue" -gt 0 ]; then
		warn ingress.renewal_due "Caddy said it would renew${ing_overdue_hosts} and has not - the certificate on disk still predates the time it chose. This is the renewal path failing about thirty days before anything goes dark: \`journalctl --user -u caddy\` carries the ACME error, and GANDI_BEARER_TOKEN is the credential DNS-01 needs"
	else
		ok ingress.renewal_due "no certificate is past the renewal time Caddy chose for it ($ing_meta of $ing_present carry one)"
	fi

	# --------------------------------------------------------------------------
	# The credential the renewal will need, before the renewal needs it
	# --------------------------------------------------------------------------
	# ingress.renewal_due IS A BACKSTOP AND NOT A PROOF, which is the whole
	# reason this exists beside it. It fires when Caddy said it would renew and
	# has not - about thirty days before anything goes dark, which is a great
	# deal better than nothing and is still detection AFTER the path has broken.
	# Nothing exercised GANDI_BEARER_TOKEN at all: every certificate on disk is
	# its first issuance, so the DNS-01 write has not happened once since the
	# host was built, and the first renewal Caddy scheduled is 2026-10-10T01:46Z.
	# Ten of the fifteen expire within hours of each other on 2026-11-09.
	#
	# A WRITE, BECAUSE A READ PROVES THE WRONG HALF. A Gandi PAT carries scopes
	# and DNS-01 needs write: a token that can list the zone and not change it
	# authenticates perfectly and renews nothing. bin/probe-credentials.sh
	# creates a TXT record at a name nothing resolves and removes it again.
	#
	# WARN AND NEVER FAIL, for the same reason ingress.renewal_due is: this
	# script's exit code decides an OS rollback under --greenboot, and a Gandi
	# outage must not be able to block a security update. There are thirty days
	# of warning behind this and none of them are worth that.
	cred_gandi_res=$(cred_get gandi_probe_result)
	cred_gandi_det=$(cred_get gandi_probe_detail)
	cred_gandi_age=$(cred_age_h gandi)
	fact ingress_dns_credential_at "$(cred_get gandi_probe_at)"
	if [ -z "$cred_gandi_res" ]; then
		# The same "not yet due" shape check_backup_age uses: a host that came
		# up twenty minutes ago has not missed a daily probe, and saying it has
		# would make every reboot produce a finding.
		if [ "$uptime_s" -lt 86400 ]; then
			ok ingress.dns_credential "no DNS-01 credential probe recorded yet (up $((uptime_s / 60))m) - not yet due"
		else
			warn ingress.dns_credential "the DNS-01 credential has NEVER been probed, and this machine has been up $((uptime_s / 3600))h - so nothing has established that GANDI_BEARER_TOKEN can still write the TXT record every renewal needs. Check home-server-credential-probe.timer; host/systemd/README.md carries the one-time start"
		fi
	elif [ "$cred_gandi_res" = failed ]; then
		warn ingress.dns_credential "the DNS-01 credential probe FAILED: $cred_gandi_det. Every certificate here renews over DNS-01 against Gandi, so this is every public hostname going dark together about thirty days from now unless the token is replaced - 'sops secrets/env.sops.env', then ./bin/render-env.sh and restart caddy"
	elif [ -n "$cred_gandi_age" ] && [ "$cred_gandi_age" -gt 48 ]; then
		warn ingress.dns_credential "the DNS-01 credential was last probed ${cred_gandi_age}h ago against a daily timer - the last answer was '$cred_gandi_res', and it is now old enough that it is not evidence about today"
	elif [ "$cred_gandi_res" = skipped ]; then
		note ingress.dns_credential "the DNS-01 credential was not probed ${cred_gandi_age:-?}h ago: $cred_gandi_det"
	else
		ok ingress.dns_credential "the DNS-01 credential wrote and removed a TXT record ${cred_gandi_age:-?}h ago - the renewal path's own credential, exercised rather than assumed"
	fi

	ing_sites_n=0 ing_missing=""
	for ing_s in $ing_sites; do
		ing_sites_n=$(( ing_sites_n + 1 ))
		printf '%s\n' "$ing_hosts" | grep -qxF "$ing_s.$ing_domain" ||
			ing_missing="$ing_missing $ing_s"
	done

	if [ -n "$ing_why" ]; then
		note ingress.cert_coverage "$ing_why - the site blocks cannot be checked against the store"
	elif [ ! -f "$ing_caddyfile" ]; then
		note ingress.cert_coverage "no Caddyfile at $ing_caddyfile - the hostname list cannot be derived"
	elif [ -z "$ing_domain" ]; then
		note ingress.cert_coverage "no DOMAIN in $ing_env - the site blocks cannot be resolved to hostnames; run ./bin/render-env.sh"
	elif [ "$ing_sites_n" -eq 0 ]; then
		note ingress.cert_coverage "no site blocks matched in $ing_caddyfile - the extraction is out of step with the file"
	elif [ -n "$ing_missing" ]; then
		warn ingress.cert_coverage "site block(s) with no certificate:${ing_missing} - a hostname with no certificate fails the TLS handshake outright. Either its CNAME to the DuckDNS name is missing, so DNS-01 could not validate, or the issuance failed; \`journalctl --user -u caddy\` names which"
	else
		ok ingress.cert_coverage "all $ing_sites_n site block(s) have a certificate"
	fi

	# 1800s is six missed cycles. The updater runs about every five minutes and
	# the observed gaps are three to seven, so this sits clear of the ordinary
	# spread - and every one of the 8 historical failures healed inside one
	# retry. Keying on the newest SUCCESS rather than on any failure shape is
	# deliberate: DuckDNS answers a bad token with its own website HTML, so the
	# failure has no stable spelling and absence is the finding.
	ing_ddns_age=""
	if [ ! -r "$ing_ddns_log" ]; then
		note ingress.ddns_fresh "no readable DuckDNS log at $ing_ddns_log - not measured; LOG_FILE=true in stacks/infra/duckdns.container is what writes it"
	else
		ing_ddns_at=$(grep -a 'successful' "$ing_ddns_log" 2>/dev/null | tail -1 |
			sed -n 's/^DuckDNS request at \(.*\) successful\..*/\1/p') || ing_ddns_at=""
		ing_ddns_e=$(date -d "$ing_ddns_at" +%s 2>/dev/null) || ing_ddns_e=""
		[ -n "${ing_ddns_e:-}" ] && ing_ddns_age=$(( ing_now - ing_ddns_e ))
		if [ -z "$ing_ddns_at" ]; then
			note ingress.ddns_fresh "the DuckDNS log carries no successful update at all - not measured"
		elif [ -z "$ing_ddns_age" ]; then
			note ingress.ddns_fresh "the DuckDNS log's timestamp '$ing_ddns_at' could not be parsed - not measured"
		elif [ "$ing_ddns_age" -gt 1800 ]; then
			warn ingress.ddns_fresh "DuckDNS last updated successfully $(( ing_ddns_age / 60 ))m ago against a ~5m cycle - every public hostname is a CNAME to that record, and it serves no HTTP so nothing else reports it. Check DDNS_TOKEN and \`journalctl --user -u duckdns\`; a bad token is answered with DuckDNS's own web page rather than an error"
		else
			ok ingress.ddns_fresh "DuckDNS updated successfully $(( ing_ddns_age / 60 ))m ago"
		fi
	fi

	# THE ONE NAME LOOKUP IN THIS BATTERY, and it is here rather than in `net`
	# because that section runs under --greenboot: a resolver hiccup at boot must
	# never be an input to an OS rollback. It proves the CNAME chain rather than
	# the address - the record's value cannot be wrong, per the note at the top,
	# so what is worth asking is whether the domain still points at it.
	ing_probe=$(printf '%s\n' "$ing_sites" | head -1) || ing_probe=""
	ing_ddns_name=$(sed -n 's/^DDNS_SUBDOMAINS=//p' "$ing_env" 2>/dev/null |
		tail -1 | cut -d, -f1) || ing_ddns_name=""
	ing_site_a="" ing_ddns_a=""
	if [ -n "$ing_probe" ] && [ -n "$ing_domain" ]; then
		ing_site_a=$(getent hosts "$ing_probe.$ing_domain" 2>/dev/null |
			awk '{print $1; exit}') || ing_site_a=""
	fi
	if [ -n "$ing_ddns_name" ]; then
		ing_ddns_a=$(getent hosts "$ing_ddns_name.duckdns.org" 2>/dev/null |
			awk '{print $1; exit}') || ing_ddns_a=""
	fi
	ing_site_a="${HOME_SERVER_PUBLIC_DNS_ADDR:-$ing_site_a}"

	if [ -z "$ing_probe" ] || [ -z "$ing_domain" ]; then
		note ingress.public_dns "no site block or no DOMAIN to probe with - not measured"
	elif [ -z "$ing_ddns_name" ]; then
		note ingress.public_dns "no DDNS_SUBDOMAINS in $ing_env - the record to compare against is unknown"
	elif [ -z "$ing_ddns_a" ]; then
		note ingress.public_dns "$ing_ddns_name.duckdns.org did not resolve - not measured, and a resolver failure must not read as a broken CNAME"
	elif [ -z "$ing_site_a" ]; then
		warn ingress.public_dns "$ing_probe.$ing_domain does not resolve at all while $ing_ddns_name.duckdns.org answers $ing_ddns_a - the CNAME at the registrar is missing, and that hostname is unreachable from outside"
	elif [ "$ing_site_a" != "$ing_ddns_a" ]; then
		warn ingress.public_dns "$ing_probe.$ing_domain resolves to $ing_site_a but $ing_ddns_name.duckdns.org is $ing_ddns_a - the CNAME no longer follows the dynamic record, so the public names point somewhere this host does not control"
	else
		ok ingress.public_dns "$ing_probe.$ing_domain follows $ing_ddns_name.duckdns.org to $ing_ddns_a"
	fi

	fact ingress_cert_expiry_days "${ing_soon_d:-}" num
	fact ingress_cert_earliest_expiry_at "${ing_soon_at:-}"
	fact ingress_certs_present "${ing_present:-}" num
	fact ingress_sites_expected "${ing_sites_n:-}" num
	fact ingress_renewal_overdue "${ing_overdue:-}" num
	fact ingress_ddns_age_s "${ing_ddns_age:-}" num

	say verify "Self"
	check_timer_run remediate.run "self-healing remediation" 1800 home-server-remediate.service --user
	if [ "$(systemctl --user is-enabled home-server-verify.timer 2>/dev/null)" = enabled ]; then
		ok verify.timer_enabled "home-server-verify.timer enabled"
	else
		bad verify.timer_enabled "home-server-verify.timer is not enabled - the MOTD and status.json silently stop being refreshed"
	fi

	if [ -n "$ROUTES" ]; then
		say routes "Public routes"
		# `home` answers 302 to auth.<domain>, like every other protected route.
		# NOTE what that does and does not prove: a 302 from a protected route
		# says DNS, TLS, Caddy's block and the forward_auth to Tinyauth all
		# work, and says NOTHING about the backend, because an unauthenticated
		# request never reaches it. qBittorrent was crash-looping behind a
		# healthy-looking 302 once already. The dashboard's own health check is
		# what covers the container.
		for h in watch request id auth home sonarr radarr prowlarr tdarr torrent ntfy agents; do
			# NTFY SERVES ITS WEB UI AT / TO ANYONE, so the refusal this battery
			# wants to see is not on that path. Asked for "/", ntfy answers 200
			# whether it is deny-all or wide open - so the check could only ever
			# FAIL on a correctly configured server, and could never have
			# detected the thing it exists to detect. The property lives on a
			# TOPIC path, where deny-all answers 403 to anonymous, including for
			# a topic that does not exist. Measured 2026-08-18: / -> 200,
			# /home-server/json -> 403, /verify-host-probe/json -> 403.
			case "$h" in
				ntfy) rpath="/verify-host-probe/json?poll=1" ;;
				*)    rpath="/" ;;
			esac
			code=$(curl -s -o /dev/null -m 10 -w '%{http_code}' "https://$h.$ing_domain$rpath" 2>/dev/null)
			# ntfy IS THE ONE WHOSE HEALTHY ANSWER IS A REFUSAL, and it has to be
			# in this battery rather than left out: it is the route every alert
			# travels, so if it breaks, the thing that would have told you is the
			# thing that broke. An unauthenticated request to a deny-all instance
			# is answered 403 BY NTFY, which proves DNS, TLS, Caddy's route and
			# the backend all work. Accepting 200 here would be the bug - that
			# would mean anonymous access had been opened.
			case "$h:$code" in
				ntfy:401|ntfy:403) ok "routes.$h" "$h -> $code (refused, as it must be)" ;;
				ntfy:*) bad "routes.$h" "$h -> ${code:-no answer}, expected 401 or 403" ;;
				*:200|*:302|*:307) ok "routes.$h" "$h -> $code" ;;
				*) bad "routes.$h" "$h -> ${code:-no answer}" ;;
			esac
		done
	fi
fi

# ------------------------------------------------------------------------------
# The MOTD. Warnings only when warranted, plus two lines that are always there:
# a one-line summary, and when this last ran.
# ------------------------------------------------------------------------------
motd=/run/motd.d/40-home-server.motd
{
	printf '  \033[1m-- home-server -------------------------------------------------\033[0m\n'
	if [ -n "${next_ver:-}" ]; then
		staged_age=""
		# Only meaningful while the deployment is still STAGED - the file is
		# gone once ostree-finalize-staged has run, so a pending deployment has
		# no age here rather than a misleadingly fresh one.
		if [ -e /run/ostree/staged-deployment ]; then
			d=$(( ( $(date +%s) - $(stat -c %Y /run/ostree/staged-deployment) ) / 86400 ))
			staged_age=" (staged ${d}d ago)"
			[ "$d" -ge 7 ] && staged_age=" (staged ${d} DAYS ago - running a superseded image)"
		fi
		label="$next_ver"
		[ "$next_ver" = "${booted_ver:-}" ] && [ -n "$next_dig" ] && label="$next_ver @$next_dig"
		case "$next_signed" in ostree-image-signed:*) label="$label signed" ;; esac
		# PENDING AND STAGED READ DIFFERENTLY TO A PERSON DECIDING WHETHER TO
		# REBOOT. Staged means the reboot window will apply it. Pending means it
		# was already applied, a boot did not take it, and it is holding a /boot
		# slot until one does - so the banner must not call both "STAGED".
		if [ -n "${next_finalized:-}" ]; then
			printf '  \033[33mOS UPDATE APPLIED, NOT BOOTED\033[0m  %s - a reboot selected something else\n' "$label"
		else
			printf '  \033[33mOS UPDATE STAGED\033[0m  %s%s\n' "$label" "$staged_age"
		fi
		# NAME THE UNATTENDED ROUTE FIRST, because it is now the one that
		# usually applies this. Saying only "sudo systemctl reboot - attended"
		# reads as "nothing will happen until you do this", which stopped being
		# true when home-server-reboot.timer was armed.
		#
		# gb_red is empty under --greenboot (that section does not run), so the
		# held branch simply never fires there - correct, since the MOTD it
		# would be writing belongs to a boot that is still being judged.
		if [ -n "${gb_red:-}" ]; then
			printf '      HELD - a deployment was rejected at %s; the window will not fire until that is cleared\n' "$gb_red"
		elif [ -n "${reboot_next:-}" ]; then
			printf '      unattended: %s   (Sun 05:00-09:00, if nothing is transcoding)\n' "$reboot_next"
		fi
		printf '      sudo systemctl reboot   - or attended, now: be able to reach the machine\n'
	fi
	for f in ${fails+"${fails[@]}"}; do printf '  \033[31mFAIL\033[0m  %s\n' "$f"; done
	for w in ${warns+"${warns[@]}"}; do printf '  \033[33mWARN\033[0m  %s\n' "$w"; done
	printf '  %s -- /boot %sM free -- %s deployment(s)%s\n' \
		"${booted_ver:-?}" "${boot_free:-?}" "${depl_count:-?}" \
		"$([ "${pinned_count:-0}" -gt 0 ] && echo " -- ${pinned_count} PINNED")"
	if [ -z "$GREENBOOT" ]; then
		printf '  %s containers up -- driver %s\n' "${running:-?}" "${live_drv:-?}"
	fi
	printf '  \033[2mlast checked %s\033[0m\n\n' "$(date -u '+%Y-%m-%d %H:%M UTC')"
} | priv tee "$motd" >/dev/null 2>&1 || true

# ------------------------------------------------------------------------------
# The machine-readable half
# ------------------------------------------------------------------------------
# AFTER THE MOTD, BEFORE THE EXIT, and both halves of that matter. After,
# because the MOTD is the human channel and must be written even if jq is
# missing. Before, because a FAILING host is the one case a dashboard exists
# for - emitting after `exit 1` would produce a document for healthy hosts only.
#
# NOT UNDER --greenboot. That mode runs as root before the user session exists
# and its exit code decides whether the OS rolls back, so it gets no new failure
# modes: no jq, no sudo mkdir, no writes. Its verdict already has a durable home
# in boot-state, written by the greenboot wrapper. It still records ids into the
# arrays above - keeping one code path is safer than branching it - and simply
# never encodes them.
if [ -z "$GREENBOOT" ]; then
	status_file="${HOME_SERVER_STATUS_FILE:-/var/lib/home-server/status.json}"
	now=$(date -u '+%Y-%m-%dT%H:%M:%SZ')

	# THE DURABLE RECORD THIS SCRIPT HAS NEVER HAD. Every other automated job
	# here writes a marker that this battery then ages; this one wrote only a
	# MOTD, on tmpfs, which a reboot wipes. status.json lives in /var/lib and
	# carries generated_at, so it IS the marker - no second file needed.
	#
	# Read the previous success BEFORE overwriting it, so a run that FAILs
	# carries the old timestamp forward. Same argument as backup-server.sh:
	# "failing since Tuesday" and "has never once passed" must not look alike.
	verify_ok=$(sed -n 's/.*"verify_last_ok_at": *"\([^"]*\)".*/\1/p' "$status_file" 2>/dev/null | tail -1)
	[ ${#fails[@]} -gt 0 ] || verify_ok="$now"

	fact verify_last_run_at "$now"
	fact verify_last_ok_at  "${verify_ok:-}"
	fact verify_fail_count  "${#fails[@]}" num
	fact verify_warn_count  "${#warns[@]}" num
	fact uptime_s           "${uptime_s:-}" num

	# A DUPLICATE ID IS INVISIBLE FROM THE CONSUMER'S SIDE: two checks sharing a
	# key means a dashboard shows one and silently hides the other, for ever - a
	# check that does nothing, indistinguishable from one that works. Asserted
	# here rather than in bin/lint-repo.sh because an id legitimately appears
	# many times in the SOURCE, once per branch; what must be unique is what a
	# single run emits, and only a run knows that.
	dup_ids=$(printf '%s\n' ${chk_id+"${chk_id[@]}"} | sort | uniq -d | tr '\n' ' ')
	if [ -n "${dup_ids// /}" ]; then
		cur_sect=verify
		bad verify.unique_ids "duplicate check id(s) emitted: ${dup_ids}- a dashboard will hide one of each pair"
	fi

	# NUL-DELIMITED, and that is the whole safety argument: a bash string is
	# NUL-terminated, so it is the one byte a message provably cannot contain.
	# Quotes, backslashes, pipes and embedded newlines all survive and jq
	# escapes them on the way out.
	#
	# Index loops rather than `for x in "${arr[@]}"`: ${#arr[@]} is well-defined
	# on an empty array under `set -u`, so these need no ${arr+...} guard and the
	# body simply never runs.
	_stream_sections() { local i; for ((i = 0; i < ${#sect_id[@]}; i++)); do
		printf '%s\0%s\0' "${sect_id[i]}" "${sect_title[i]}"; done; }
	_stream_checks() { local i; for ((i = 0; i < ${#chk_id[@]}; i++)); do
		printf '%s\0%s\0%s\0%s\0' \
			"${chk_sect[i]}" "${chk_id[i]}" "${chk_status[i]}" "${chk_msg[i]}"; done; }
	_stream_facts() { local i; for ((i = 0; i < ${#fact_k[@]}; i++)); do
		printf '%s\0%s\0%s\0' "${fact_k[i]}" "${fact_t[i]}" "${fact_v[i]}"; done; }

	# .[:-1] drops the empty element split leaves after the final NUL. On an
	# empty stream split gives [""], so .[:-1] gives [] and the zero case needs
	# no special branch.
	j_sections=$(_stream_sections | jq -Rs 'split("\u0000") | .[:-1]
		| [ range(0; length; 2) as $i | { id: .[$i], title: .[$i+1] } ]' 2>/dev/null)
	j_checks=$(_stream_checks | jq -Rs 'split("\u0000") | .[:-1]
		| [ range(0; length; 4) as $i
		    | { section: .[$i], id: .[$i+1], status: .[$i+2], message: .[$i+3] } ]' 2>/dev/null)
	j_facts=$(_stream_facts | jq -Rs 'split("\u0000") | .[:-1]
		| [ range(0; length; 3) as $i
		    | { key: .[$i],
		        value: ( .[$i+2] as $v
		                 | if   $v == ""          then null
		                   elif .[$i+1] == "num"  then ($v | tonumber? // null)
		                   elif .[$i+1] == "bool" then ($v == "true")
		                   else $v end ) } ]
		| from_entries' 2>/dev/null)

	doc=""
	if [ -n "$j_sections" ] && [ -n "$j_checks" ] && [ -n "$j_facts" ]; then
		doc=$(jq -n \
			--arg     generated_at "$now" \
			--arg     host         "$(uname -n 2>/dev/null)" \
			--arg     routes       "${ROUTES:-}" \
			--argjson sections     "$j_sections" \
			--argjson checks       "$j_checks" \
			--argjson facts        "$j_facts" \
			'($checks | map(.status)) as $st
			 | { schema: 1,
			     generated_at: $generated_at,
			     host: $host,
			     mode: { routes: ($routes != "") },
			     summary: {
			       status: (if   ($st | any(. == "fail")) then "fail"
			                elif ($st | any(. == "warn")) then "warn"
			                else "pass" end),
			       pass:  ($st | map(select(. == "pass")) | length),
			       fail:  ($st | map(select(. == "fail")) | length),
			       warn:  ($st | map(select(. == "warn")) | length),
			       note:  ($st | map(select(. == "note")) | length),
			       total: ($st | length) },
			     sections: [ $sections[] as $s
			                 | ($checks | map(select(.section == $s.id))) as $c
			                 | $s + { pass: ($c | map(select(.status == "pass")) | length),
			                          fail: ($c | map(select(.status == "fail")) | length),
			                          warn: ($c | map(select(.status == "warn")) | length),
			                          note: ($c | map(select(.status == "note")) | length) } ],
			     checks: $checks,
			     facts: $facts }' 2>/dev/null)
	fi

	[ -z "$JSON" ] || printf '%s\n' "$doc"

	# A STALE status.json IS HONEST; A TRUNCATED ONE IS NOT. generated_at tells a
	# reader how old the document is, so declining to write anything when jq
	# failed costs nothing - whereas an empty {} would show a healthy host as
	# unknown, or a failing one as fine.
	if [ -n "$doc" ]; then
		priv mkdir -p "$(dirname "$status_file")" >/dev/null 2>&1
		if ! { printf '%s\n' "$doc" | priv tee "$status_file.tmp" >/dev/null 2>&1 \
			&& priv mv "$status_file.tmp" "$status_file" >/dev/null 2>&1; }; then
			# STDERR, NOT warn(), and the reason is circular by nature: the
			# document has already been encoded by this point, so a finding
			# recorded here could only be reported inside the file we just
			# failed to write. The timer runs --quiet, so stderr is what puts
			# this in the journal - the same reasoning that sends --greenboot's
			# FAILs there.
			#
			# Louder than the MOTD's `|| true` above because a silently stale
			# status file is exactly what a dashboard misreads as current.
			printf 'verify-host: could not write %s - any dashboard reading it is seeing stale data\n' \
				"$status_file" >&2
		fi

		# THE SERVED COPY, and it is a copy rather than a mount for a reason
		# that is not obvious.
		#
		# The file above is written through `priv`, i.e. sudo, so it is
		# root-owned inside a var_lib_t directory. container_t may not read
		# var_lib_t, and `:z` cannot rescue it: relabelling on a rootless
		# podman mount is performed by the INVOKING user, and `core` does not
		# own /var/lib/home-server, so chcon fails EPERM. The mount would be
		# accepted and the container would get permission denied.
		#
		# So the same bytes are written a second time, as core, into a small
		# dedicated directory that the dashboard bind-mounts :z,ro. That is the
		# identical shape as node-exporter's textfile drop, which CLAUDE.md
		# already names as the one directory here that may safely take a label.
		#
		# Best-effort, and deliberately so: this is a convenience for one
		# container, and the canonical file above is what everything else -
		# bin/collect-metrics.py included - reads. A dashboard showing a stale
		# document says so on its own, because generated_at travels inside it.
		served_dir="${DOCKER_VOLUME_CACHE:-/var/home-server/cache}/dashboard"
		if mkdir -p "$served_dir" 2>/dev/null; then
			if printf '%s\n' "$doc" >"$served_dir/status.json.tmp" 2>/dev/null; then
				mv "$served_dir/status.json.tmp" "$served_dir/status.json" 2>/dev/null || :
			fi
			rm -f "$served_dir/status.json.tmp" 2>/dev/null || :
		fi
	fi
fi

if [ ${#fails[@]} -gt 0 ]; then
	# UNDER --greenboot, SAY WHY ON STDERR. greenboot captures the check's
	# output into the journal, and --greenboot implies --quiet - so without
	# this a red boot is recorded as "exited 1" and the reason exists only in
	# a MOTD that, if the rollback fires, belongs to a deployment nobody is
	# running any more. Colour is deliberately omitted: this goes to the
	# journal, not a terminal.
	if [ -n "$GREENBOOT" ]; then
		for f in "${fails[@]}"; do printf 'verify-host: FAIL %s\n' "$f" >&2; done
	fi
	[ -n "$QUIET" ] || printf '\n\033[31m%d check(s) FAILED\033[0m\n' "${#fails[@]}"
	exit 1
fi
[ -n "$QUIET" ] || printf '\n\033[32mall checks passed\033[0m%s\n' \
	"$([ ${#warns[@]} -gt 0 ] && echo " (${#warns[@]} warning(s))")"
exit 0
