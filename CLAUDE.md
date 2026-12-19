# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

A self-hosted server stack, currently media-focused, defined as rootless Podman quadlets.
The scope is deliberately widening beyond media - prefer changes that generalise over ones that
assume the stack is only Sonarr/Radarr/Jellyfin.

| Path | What it is |
|---|---|
| `stacks/` | **what is actually running.** Rootless Podman quadlets. Change these to change the server. |
| `apps/` | **what those units deploy into containers.** One directory per service. |
| `host/butane/` | the Ignition config that defines the host itself - applied |
| `host/systemd/` | plain systemd units that run on the host rather than in a container |
| `secrets/` | every credential, sops+age encrypted; `.env` is rendered from it |
| `docs/` | what was learned the hard way, and most of what this file used to carry. See the index below. |

**One rule holds those two apart: unit definitions in `stacks/`, the files they deploy in `apps/`.**
A payload gets into its container by an `ExecStartPre=` copy on that service's quadlet, so git stays
authoritative and nothing has to be tracked inside the gitignored `config/` tree. Four services use
it today: `apps/caddy/` (the Caddyfile, bind-mounted rather than copied), `apps/tdarr/plugins/`,
`apps/sonarr/scripts/` and `apps/jellyfin/custom.css`.

**The migration happened on 2026-08-12.** The server runs uCore with rootless Podman quadlets.
`docker-compose.yaml` was kept for reference until 2026-08-14 and is now deleted: the two runtimes
had diverged (Compose still defined a `tdarr-node-02` that has no quadlet, and had no `bazarr`,
which does), so "it documents a configuration that demonstrably worked" had stopped being true.
`git log` has it if it is ever wanted.

**The service user is `core`, uid 1000** - not `avanserv`, which no longer exists. Fedora CoreOS
ships `core` at uid 1000 and Ignition cannot create a second user there, so the account that already
held the uid was adopted. The filesystem stores uids, so `/mnt/media` and `config/` needed no chown.

There is no application code here: no build, no lint, no test suite. The unit of work is a
service definition, and the verification loop is "does the container come up and stay healthy".

## Where the rest of this lives

**This file used to carry all of it, and stopped being loadable.** It reached 133 KB - about 33,000
tokens read in full before any work begins, whether the session is about a Caddy route or the
transcode policy. The known-state section was lifted out on 2026-08-19 for that reason and the rest
followed the same day, by the same rule: **lifted whole, never rewritten.** The arguments in them
are load-bearing and several were paid for in outages.

| File | What it carries |
|---|---|
| `docs/networking.md` | one network per trust boundary, `isolate=true`, the torrent pod, the media mount, ingress and passkey sign-on |
| `docs/media-pipeline.md` | `queued/` -> `transcoded/`, Tdarr's libraries and flow traps, the transcode policy, the Radarr `[VO]` profile, hardlinks, the seeding policy |
| `docs/observability.md` | `status.json` and its stable check ids, Prometheus and the collector, the alert chain to the phone |
| `docs/backups.md` | the three copies, the append-only off-site key, and why a backup is not proven until restored |
| `docs/dashboard.md` | the Vue application, its five sources, and what it may and may not assert |
| `docs/repo-conventions.md` | `config/` vs `apps/`, how a file reaches a container, ASCII, `bin/lint-repo.sh` |
| `docs/agents.md` | the three tiers, the marker contract, the phase invocation, and what must never travel to ntfy |
| `docs/ci.md` | the three CI lanes, the nested container engine, the credential that never enters a container, and what a lane may reach |
| `docs/known-state.md` | the seventy-four conclusions from auditing the running host |

**What stays here is what has to be known BEFORE touching anything**: what this is, how a change
reaches the server, secrets, the commands, and the known-state index below. Everything else is one
`Read` away, and the index is what tells you to go and read it.

**A new section belongs in one of those files, not here.** Adding it here is how this file grew back
past the point that forced the split.

## Deployment model

This repo is the source of truth. The server runs a **git checkout of it** at `/var/home-server`,
reachable over passwordless SSH as `home` (WAN, via the router's `9122 -> 22` forward) or
`home.local` (direct, `192.168.0.100`). **Prefer `home.local`** - the WAN route depends on NAT
hairpinning and on the forward still pointing at the right address.

**The same applies in the BROWSER, and it costs more than it does over SSH.** Every public hostname
here is a CNAME to `avanserv.duckdns.org`, which resolves to the server's own WAN address
(`91.86.121.124`), so a LAN machine loading `watch.avanserv.me` sends every request out through the
router and back in through NAT loopback. Measured against `/web/index.html`: **12-16 ms direct
against 74-79 ms proxied, about 5x per request** - and a Jellyfin page is ~29 JS bundles plus 30-60
images, so a full load went 283-684 ms direct against 898-1612 ms proxied. Nothing is misconfigured;
the packets are simply taking a long way round.

**Split-horizon DNS would fix it, and was CONSIDERED AND DECLINED on 2026-08-15.** Recorded here
because the measurement above reads like a pending action item and will otherwise be re-proposed
every time someone rediscovers it. Three things settled it:

- **It is not perceptible.** 5x on a number that starts at 12 ms is still under a tenth of a second,
  and nobody browsing has ever noticed. The measurement is real; the complaint was theoretical.
- **A blanket override was unavailable.** `*.avanserv.com` served a DIFFERENT machine, so the
  override could not be `avanserv.com` -> `192.168.0.100`; it had to enumerate the hostnames Caddy
  answers for. That is a second list of the Caddyfile's site blocks, maintained by hand, in a
  place nothing validates - the most driftable shape this repository has a name for. **This reason
  lapsed with the move to `avanserv.me`**, a zone this host has to itself, where one
  `*.avanserv.me` override on a LAN resolver would do. The other two stand, and they are what the
  decision rests on. A PUBLIC wildcard is a different thing and was tried: it breaks issuance.
- **Both places to put it are worse than the problem.** On the router it is unversioned state this
  repo cannot see, verify or restore, which is the whole reason `host/butane/ucore.bu` exists. On
  the server it is a resolver container the whole house then depends on for DNS, so the machine
  going down stops being "the media stack is offline" and starts being "the internet is broken".

It would also silently change what `bin/verify-host.sh --routes` measures, since that battery
resolves the same public names from the server itself - it would stop proving the WAN path and
nothing would say so.

`~/.config/containers/systemd/{common,torrent,media,infra}` are symlinks into `stacks/`, so
`git pull && systemctl --user daemon-reload` is the entire deploy - there is no copy step.

**`~/.config/systemd/user/` is a second symlink root**, pointing at `host/systemd/`. It holds plain
systemd units rather than quadlets - things that run *on the host* rather than in a container, which
is how they reach services that are deliberately unable to reach each other. It does not exist on a
fresh host and is not created by Ignition; see `host/systemd/README.md` for the one-time setup.

**Containers run `PUID=0`/`PGID=0`, which is not a privilege escalation.** Rootless Podman maps
container UID 0 to the invoking user, `core` (uid 1000), which is what owns `/mnt/media` and
`config/`. A container "running as root" is uid 1000 on the host. Anything *other* than 0 maps into
the subuid range (`core:100000:65536`) and cannot read the data.

```bash
ssh home.local 'cd /var/home-server && git status --short'   # ALWAYS do this before editing
```

**The remote has drifted from git before**, and it is easy to cause. Reconcile any drift into git
*before* making changes, or your edits will be silently clobbered or will clobber someone else's.

**Change files here, commit, then `git pull` on the server - never edit them over SSH.** Editing
the checkout directly recreates the drift, and the next `git pull` refuses to apply with "local
changes would be overwritten". The only thing that legitimately differs on the server is the
runtime state under `config/`.

## Secrets

**`.env` is generated, not edited.** It is rendered from `secrets/env.sops.env` - every value
encrypted with sops+age, committed to this public repo, which is what finally puts the credentials
under version control and into a backup. Editing `.env` in place works right up until the next
render silently discards it.

```bash
sops secrets/env.sops.env      # decrypts into $EDITOR, re-encrypts on save
git commit && git push          # then on the server:
ssh home.local 'cd /var/home-server && git pull && ./bin/render-env.sh &&
                systemctl --user daemon-reload && systemctl --user restart <affected units>'
```

- **Two age recipients**, workstation and server, so losing either machine does not lock you out.
  Their private keys are at `~/.config/sops/age/keys.txt` and belong in a password manager - they
  are the one thing here that cannot be regenerated. Adding a third recipient means editing
  `.sops.yaml` *and* running `sops updatekeys secrets/env.sops.env`; existing files are not
  re-encrypted for you.
- **The creation rule is matched against the file sops reads, not the one it writes.** Seeding
  `secrets/env.sops.env` from `.env` therefore matches as `.env`, which is why `.sops.yaml` covers
  both names. Without that it fails with an unhelpful "no matching creation rules found".
- **The SAME message means "your path did not resolve".** `sops secrets/env.sops.env` from anywhere
  but the repo root - a leftover `ssh` session especially, where the checkout is `/var/home-server` -
  makes sops treat it as a file to CREATE, go looking for a creation rule, and report *"config file
  not found, or has no creation rules, and no keys provided through command line options"*. Nothing
  is wrong with the config or the key: DECRYPTING works from any directory, because the recipients
  are in the file. `cd` to the repo, or give an absolute path.
- **Variable names stay legible and empty values stay unencrypted.** That is deliberate: a diff
  should still show which credential changed. It does mean the file publishes the shape of the
  stack, which `stacks/` and `.env.sample` already do in full.
- **sops' dotenv format does not preserve every comment**, so a rendered `.env` is barer than a
  hand-written one. `.env.sample` is the documentation; **update it whenever you add a variable**,
  or the next person gets `variable is not set` from `${VAR:?err}`.
- `sops` and `age` are static binaries in `~/.local/bin` on both machines, not system packages -
  `/usr/local` needs a sudo password on the server and this does not. That directory is absent from
  a non-interactive ssh `PATH`, which is why `render-env.sh` sets it itself.

## Commands

All of these run on the server as `core`, from `/var/home-server`. **No `sudo`** - the stack is
rootless, and `systemctl --user` is a different unit space from `systemctl`.

```bash
git pull && systemctl --user daemon-reload    # the whole deploy; quadlets are symlinked in
./bin/render-env.sh                           # regenerate .env after a secrets change
systemctl --user restart <service>
systemctl --user status <service>
journalctl --user -u <service> -f
podman ps                                     # STATUS shows healthy/unhealthy
systemctl --user list-units --failed          # the fastest health check
podman ps --filter health=unhealthy           # the one that catches a live-but-broken service

systemctl --user start caddy-build            # after editing apps/caddy/Dockerfile (~75s)
systemctl --user start home-server-dashboard-build.service   # THE DEPLOY for apps/dashboard/
systemctl --user start home-server-conduct-runner-build.service  # build, smoke, promote :latest
systemctl --user restart dashboard            # then swap onto the new bundle
podman exec caddy caddy reload --config /etc/caddy/Caddyfile   # routing change, no downtime

./bin/verify-host.sh                          # the whole battery; also writes the MOTD
./bin/verify-host.sh --routes                 # plus the public routes (slow)
./bin/verify-host.sh --json | jq .summary     # the same findings, machine-readable
jq -r '.checks[]|select(.status!="pass")|"\(.status)  \(.id)  \(.message)"' \
  /var/lib/home-server/status.json            # what the hourly run last found
bin/collect-metrics.py --print | grep container_network   # the per-segment counters
./bin/verify-media.sh "/mnt/media/library/transcoded/movies/<film>/<film>.mkv"
./bin/verify-media.sh --library movies        # will these drift in a browser?
./bin/requeue-drifting.sh --dry-run           # the keyframe backlog: what it would re-transcode
./bin/requeue-drifting.sh                     # three files; COPIES, never moves - see docs/media-pipeline.md
podman auto-update --dry-run                  # 17 rows with a policy, not an empty table
systemctl --user list-timers                  # verify hourly, backup + auto-update + search nightly,
                                              # restore-verify weekly Wed + off-site first Mon

systemctl --user start home-server-backup     # back up now rather than waiting for 03:00
journalctl --user -u home-server-backup -n 50
systemctl --user start home-server-verify-restore          # does the SERVER's copy restore? Wed 05:30
systemctl --user start home-server-verify-restore-offsite  # the off-site copy; first Mon, ~4.6GB egress
grep restore_verified ~/.cache/home-server/backup-state    # what has been proven, and when

./bin/search-missing.py --dry-run --verbose   # what is missing, and what is merely unreleased
systemctl --user start home-server-search.service   # sweep now rather than waiting for 04:30
```

**From the workstation**, because they either need credentials the server does not have or have to
outlive the machine they are talking about:

```bash
./bin/verify-restore.sh                       # the WORKSTATION's third copy at ~/backups
./bin/verify-restore.sh --repo offsite --deep # the drill: the surviving copy, without the server
# `--repo local` is the third copy, NOT the server's - the server verifies its own two on timers.
./bin/backup-config.sh && ./bin/backup-offsite.sh   # the third copy, and the off-site prune
./bin/reboot-host.sh --dry-run                # pre-flight for the one dangerous operation
./bin/lint-repo.sh                            # ASCII, exec bits, shellcheck, quadlet dry-run
```

**Updates are automatic, in two independent tracks.** Containers: `podman-auto-update.timer`
nightly, following tags, rolling back on a failed start. Host: `rpm-ostreed-automatic.timer`
nightly, which **stages and never reboots**. Applying it is either a deliberate human act via
`bin/reboot-host.sh`, or `home-server-reboot.timer` hourly from 05:00 to 09:00 on Sundays, and from
06:00 to 09:00 on any other morning when the staged deployment carries a **critical** advisory - which
applies a staged deployment only when greenboot is armed to undo it and refuses on anything else.
**Five attempts rather than one, because the refusal that actually fires is transient**: the
encoder gate means a Tdarr job running at 05:08 used to cost the deployment a whole week. A
deployment that
boots but breaks sshd now rolls itself back rather than being a car journey; `bin/verify-host.sh`
still tells you one is waiting, via `/run/motd.d/`.

**The reboot procedure, which is the only genuinely dangerous step, is now a script.** Run it from
the **workstation**, because the waiting cannot happen on the machine that is rebooting:

```bash
./bin/reboot-host.sh --dry-run    # pre-flight only: health, /boot, encoder idle, what is staged
./bin/reboot-host.sh              # the whole sequence, with a typed confirmation
```

It does what the hand procedure did, with the two mistakes that have actually been made built in as
code rather than as warnings to remember: it derives the **booted** deployment index rather than
assuming 0, and it unpins and runs `rpm-ostree cleanup -r` afterwards. **On a failed verification it
stops with the pin still in place**, because that pin is the rollback.

```bash
# what it does, if you would rather type it
rpm-ostree status && df -h /boot              # what is staged, and room to apply it
systemctl --user list-units --failed; podman ps --filter health=unhealthy
nvidia-smi --query-gpu=utilization.encoder --format=csv   # 0,0 - nothing mid-encode
# pin the BOOTED deployment - NOT index 0, which is the staged one when one exists
idx=$(rpm-ostree status --json | jq '[.deployments[]] | map(.booted) | index(true)')
sudo ostree admin pin "$idx"
sudo systemctl reboot                         # on a day you could reach the machine
./bin/verify-host.sh                          # then UNPIN - a pin can cost a whole /boot slot
idx=$(rpm-ostree status --json | jq '[.deployments[]] | map(.pinned) | index(true)')
sudo ostree admin pin "$idx" --unpin && sudo rpm-ostree cleanup -r
```

**A unit stuck in `activating` is usually a `Restart=always` loop, not slow progress.** Read the
journal rather than waiting - the real error scrolls past between restarts, and the restart counter
tells you how long it has been failing.

There is no `docker compose config` equivalent. The nearest linter is generating the units without
starting anything, which catches syntax errors but **not** unset variables:

```bash
/usr/libexec/podman/quadlet -dryrun -user
```

**That path, not `/usr/lib/systemd/user-generators/podman-system-generator`** - this podman ships
the generator as `podman-user-generator` and the standalone binary is the one above. The wrong path
fails with `No such file or directory`, which reads like the check is unavailable rather than
misspelled.

Changing a network's subnet or options is not a live edit: a network cannot be modified in place or
removed while containers are attached, so it takes stopping the stack, `podman network rm`, and
starting again.

The Caddyfile can be checked without deploying it, which is worth doing since a bad one takes the
whole ingress down. `acme_dns gandi` does not exist in the stock image, so validation needs the
custom build:

```bash
podman run --rm -v "$PWD/apps/caddy/Caddyfile:/etc/caddy/Caddyfile:ro" \
  -e DOMAIN=example.com -e PORT_TDARR_WEB=8265 \
  -e PORT_QBITTORRENT_WEB=8200 -e PORT_JOAL_WEB=8221 -e GANDI_BEARER_TOKEN=dummy \
  home-server/caddy:latest caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile
```

## Known state

**The seventy-four conclusions from auditing the running host live in `docs/known-state.md`.** They
moved out of this file on 2026-08-19, when it passed the character budget that decides what is
loaded into context at all - so the choice was not which paragraphs to keep, it was whether the file
carrying them stayed loadable. Nothing was rewritten or dropped; the section was lifted whole.

**The index below is the half that has to stay here**, because knowing a landmine exists is what
sends you to read it, and an entry nobody knows about is one nobody reads. **Read the full entry
before changing anything in the area it names** - most of them record a failure where every visible
signal read green.

**Append to `docs/known-state.md` AND add the matching line here. Both halves or neither.**

### The rename, and the three things that did not follow
- Moving the checkout dangles the `greenboot/required.d` symlink, which is a red boot, and leaves
  renamed units in runtime state as `failed` phantoms only `reset-failed` clears.
- The project was `media-stack` until 2026-08-15. Three `git grep` hits are deliberate, and the
  restic identity was rewritten in place rather than edited.

### Podman is not Docker
- `firewalld` now governs published ports - closed by default, symptom `No route to host` against a
  container that looks perfectly healthy.
- SELinux blocks `/dev/net/tun` until `container_use_devices` is on, with **no AVC logged**.
- Podman does not create missing bind-mount source directories, and `Restart=always` makes that a
  silent 5-second retry loop rather than a failure.
- Podman will not guess a registry: every image reference must be fully qualified.
- Every quadlet interpolating a variable needs its own `EnvironmentFile=`, `.network` units included.
- `/mnt` is a symlink to `/var/mnt`, so the unit is `var-mnt-media.mount` with `Where=/var/mnt/media`.
- Quadlet's `Environment=` splits on whitespace and truncates silently. Quote any value with a space.

### Reaching a service, and restoring one
- A 302 from an admin route proves the proxy and sign-on, not the backend.
- A config restored from a running stack can carry live lock files; qBittorrent then exits one
  second after starting, logging only `termination initiated`.
- `WebUI\LocalHostAuth` must be `false`, or gluetun's port-forward push gets a 403 for ever - and
  **JOAL shares that namespace**, so it reaches qBittorrent's WebUI unauthenticated. Not cheaply
  fixable; what would close it is dropping JOAL.
- **The daily passkey prompt was Tinyauth's stock `sessionExpiry`, absolute rather than idle-based**
  - stamped at login, never refreshed, so constant use did not extend it. Not the nightly
  auto-update: `NRestarts=0` across a 24h-apart pair of sign-ins. Now thirty days. Pocket ID's
  60-minute `SESSION_DURATION` is left alone deliberately - it is what keeps the rollover a real
  passkey ceremony rather than a silent redirect.

### The host: image, driver, and which updater is armed
- uCore `stable-nvidia-lts`, immutable: host tools go in `~/.local/bin`, host config in
  `host/butane/ucore.bu`, and Ignition runs once so editing it changes nothing running.
- `-lts` is the NVIDIA **driver** branch, not an LTS kernel. Reverting the tag reinstalls 610.
- Zincati and `bootc-fetch-apply-updates.timer` are **masked**, not disabled - exactly one updater
  may be armed, and `disable` is silently undone by a `Wants=` elsewhere.
- `AutomaticUpdatePolicy=stage` is uCore's own default, restated in `ucore.bu` deliberately.
- The image ref is `ostree-image-signed:docker://`. Do not ship your own policy or key through
  Ignition - it becomes a permanent `/etc` override that survives a key rotation.

### Container auto-update, and the rollback it rests on
- Images follow tags, nightly. `Notify=healthy` is what makes the rollback fire, and a `.build` unit
  needs its own timer because auto-update does not trigger one.
- **A rollback restores the image and cannot un-migrate a database.** The 9.5-hour Pocket ID outage,
  and why a health probe shelling out to `curl` is an undeclared dependency on a binary the image
  merely happens to ship. **Eighteen of the twenty-seven quadlets still probe that way, and NONE of
  those eighteen images declares a healthcheck of its own** - so Pocket ID's fix cannot be copied
  across, and `containers.probe_binaries` watches the dependency instead. This line said "ten" until
  2026-08-19, when it was counted.
- **The rollback now has a restore point in front of it.** `bin/pre-update-snapshot.sh` runs as
  `ExecStartPre=` on `podman-auto-update.service`, because the updater fires at ~00:00 and the
  backup at 03:00 - so the newest snapshot was 21 hours old at exactly the moment one was needed.
- The nightly prune does not eat the rollback - but **never run `prune -a`**.
- That same prune fails the unit over a leftover buildah working container, and the failure names the
  one component that was working.
- uCore ships its own `nvidia-cdi-refresh`; a second CDI spec is rejected rather than merged.

### `/boot` holds two slots and cannot be grown
- One slot per distinct kernel+initramfs, 303 MB of 350 used, and XFS cannot be shrunk. Five
  corrections learned by doing it wrong: pinning the booted index rather than 0, unpinning after
  verifying, WARN vs FAIL under `--greenboot`, `cleanup -r` taking two deployments, and the pending
  deployment it cannot reclaim at all.
- **A clean `rpm-ostree db diff` does not mean a slot is free to skip.** uCore rebuilds the
  initramfs every image build, so a perl-only diff with an identical kernel still writes 146 MB.
  Compare the initramfs objects; the loader entry does not exist until finalization.

### The nightly OS updater can silently skip a real update
- `rpm-ostree upgrade --check` can be wrong and `rpm-ostreed-automatic` believes it, so the host
  stops taking OS security updates indefinitely while every signal reads green.

### Checks that could not see the thing they measured
- **`conduct verify` cannot tell a change that broke the gate from a gate that was already broken**,
  and blames the phase for both. Proved by a refusal on a test GitHub Actions calls green on the
  identical base. The pinned base and the artifact rescue both earned themselves in the same run.
  **Closed 2026-08-24**, and the reason it looked expensive was wrong: the base is measured only
  after the head gate has already failed, in the same rebuilt worktree. The base commit turned out
  to be the one that added the failing test. The comparison is the failing `make` target, `None` is
  not a target and must not match another `None`, the rebuild destroys the head tree so everything
  is read out of it first, the cache is keyed on the runner image as well as the base - and none of
  it distinguishes a flaky test from either cause.
- A check that counts the unit executing it blocks the remedy for its own condition.
- `update.policy_count` spent three minutes a run asking every registry a local question - and read
  `$repo` several hundred lines before it was assigned, reporting "not measured".
- **Caddy was down for 35 minutes and three checks looked straight at it**: a dependency failure is
  `inactive`, not `failed`, and a container that never started is absent rather than unhealthy.
- `routes.ntfy` asked for `/`, ntfy's public web UI, so it was wrong in both directions at once.
- **`ContainerRestartLoop` read a counter that resets on every restart**, so it could never fire -
  0 through all 6,224 of Pocket ID's restarts. Systemd's `NRestarts` is the one that survives.
- **`Restart=always` at `RestartSec=5` cannot reach systemd's 5-in-10s limit**, so no unit here ever
  gave up. Detection was never the problem; an end state was.
- **Alertmanager was a destination and never a scrape target**, so three of the four hops to the
  phone were unmeasured - including the 401 its own config file warns about.
- **The one job that proves the backups restore was the one job with no record**, and running it
  found the workstation's third copy four days stale.
- **A Postgres dump outlives its own accuracy**, because the shadow tree is never deleted and the
  `protect` filter keeps last night's copy - so existence and freshness are asserted by different
  scripts on different machines.
- **`systemctl show` reports a unit that does not exist as `inactive`, exit 0**, so any
  hand-maintained watchlist is a check that stops firing the moment a name drifts. `LoadState` is
  the only discriminator - and for a *slice* even that reads `loaded`, because systemd synthesises
  slices; `FragmentPath` is what tells a real unit file from a default.
- **Asking `rpm-ostree` a question starts the daemon you were asking about**, so polling
  `rpm-ostreed.service` to detect an OS update makes it busy. Read the `transaction` field instead.
- **A `Slice=` naming a slice with no unit file silently gets systemd's defaults**, so the fleet's
  one aggregate ceiling can be absent while every member is healthy and fully observed. The
  `host/systemd/` symlink loop globs by EXTENSION, which is where that comes from.
- **The collector's cgroup join was flat**, so the first unit ever placed in a slice would have lost
  32 of its 43 series with nothing but a counter to say so. Not `/proc/<pid>/cgroup` - the pod
  members resolve somewhere else entirely.
- **"A container" meant "a quadlet" in six readers at once.** One throwaway `podman run --rm` made
  `identity_unresolved` read 1, inflated two counts, and minted network series under an unbounded
  label. The skips key on the PRESENCE of `io.home-server.ephemeral`, and `grep -vxF ""` matches
  every line, so the empty case has to short-circuit or it PASSes at zero.
- **Do not give a phase runner a unit label to "fix" the skip** - the dashboard's worst-five
  availability strip would then carry dead runners for thirty days each.
- **A Windmill worker's tags hot-reload from a row in Postgres**, so `WORKER_TAGS=` in the quadlet is
  a bootstrap the UI overrides at run time with nothing in `git diff`. `agents.worker_lanes` reads
  them back out of the database.
- **A Windmill worker serves no HTTP**, so its probe is a `psql` query - the only one here that asks
  a second container whether the first is doing its job. A worker that registers nothing leaves no
  unit failed and no container unhealthy; work just queues.
- **`worker_ping` keeps a row per worker name and the name changes on every start**, so row counts -
  including `workers_alive` in Windmill's own health endpoint - over-count after a restart.
- **A `chcon` is what lets a phase read its own worktree**, it is undone silently by any
  `restorecon`, and type inheritance is what carries it to every file created afterwards.
- **`--security-opt label=level:s0` fixes a trap this design does not have.** The MCS categories
  come from `:Z`, not from bind mounts; four runs proved every file lands at `s0`. Shipping it would
  have removed per-container separation for nothing.
- **`isolate=true` blocks more than other bridges**: a published port reached at the host's LAN
  address DNATs into the owning container's bridge, so Caddy and Jellyfin are unreachable from a
  fleet network. The host itself and the internet are not.
- **`Nice=` cannot be set on a transient scope**, and a read-only rootfs turns every cache
  environment variable into a required mount.
- **`Persistent=true` does not fire on first enable** - the stamp file is written straight away - so
  the one image nothing else builds needs a one-time start in `host/systemd/README.md`.
- **`node:24-trixie-slim` ships no `python3`, `git` or `make`**, and trixie renamed `libmagic1` to
  `libmagic1t64`.
- **A fact key and a collector metric name landing on one exposition file rejects the WHOLE
  scrape**, because the battery is hourly and the collector runs every 30s, so the two disagree by
  construction. `bin/lint-repo.sh` leg 9 makes it a build failure. The agent families are one letter
  apart: `agents_*` facts against `home_server_agent_*` metrics.
- **A lint leg that greps for a literal metric name cannot see one built by concatenation**, which
  the first version of leg 9 proved by passing with a planted collision. Prefixes are the fix, and
  the bare `home_server_` bridge must be excluded or it fails on all ninety.
- **`ActiveState` is `active` for a long-running unit whether busy or idle** - the mirror of the
  oneshot trap one gate over. The phase refusal reads a marker, and believes it only while the
  heartbeat is fresh.

### The orchestrator, and four assumptions its first live run contradicted
- **`Environment=` does not expand `${VAR}` from `EnvironmentFile=`**, and `os.makedirs` on the
  resulting literal path succeeds rather than raising - so the state database lands outside the tree
  the backup walks and nothing says so.
- A detached `podman run` lands **outside** `app-agents.slice`; only the scope-wrapped runner is in
  it. `--cgroup-parent` is the fix and its own failure is a limitless transient slice, silently.
- **`--name` is not a DNS alias**, so a container named `<id>-db` cannot answer to `db`.
- An environment variable a config uses **verbatim** is a different hazard from one it derives:
  `REDIS_URL` must name logical database 1, or e2e isolation collapses with every test still passing.
- A guard keying on "is the database on loopback" refuses inside a namespace, where the address is a
  service name. Its own comment names the premise a phase runner breaks.
- **The reconciler reaped a live verification 27 seconds before it finished**, because the lease's
  pid had been overwritten with the container's - covering the setup window and never the teardown
  one, on the branch that has no grace period. A hand run beside `serve` is the only way to see it.
- **A person can answer a step that belongs to conduct and nothing on the server can stop them.**
  Every suspend is an approval form; `user_groups_required` and `self_approval_disabled` were both
  measured and neither binds an admin, which this one-seat workspace's only human is. The boundary
  is one-directional by measurement, not by oversight.
- **One dead flow job stopped the whole fleet for two hours**, because the undelivered-answer retry
  runs unguarded at the top of the cycle, ahead of the notifications and the dispatch pass.
- **Granting `Bash` without `BashOutput` is a grant that fails silently**: a phase backgrounded its
  own type-check, could not read it, committed three type errors and answered `done` with no
  concerns. The same task on an earlier run reported the exact issue as a concern.


### The gate the fleet was going to trust, and six ways it was not a gate
- **Running git in a directory is running its owner's code.** `core.fsmonitor`, `core.hooksPath`,
  `textconv` and `remote.url = ext::sh -c` all exec from a repo's own config, only three git options
  are protected-config-only, and two of the trigger calls shipped before any model phase existed.
- **A diff is only as trustworthy as the ref it is measured against.** `origin/main` lives in the
  worktree, so `git update-ref` empties the diff while the tree stays clean and every path check
  passes.
- **`git clone --local` hardlinks the object store**, so a writable `.git` in a container is write
  access to the mirror every other clone is made from - and it surfaces later as a git bug.
- **A receipt its own subject can mint is not evidence**, and a hook whose command cannot be found
  **fails open**. A `PreToolUse` hook must never answer `allow`: that bypasses the permission system.
- **`git reset --hard` does not make a tree pristine**, and a phase that committed nothing passes
  every other check.
- **The file that decides what a check means is usually not the file a short list names**, which is
  why the protected paths are two tiers - and why a deleted test escapes both.

### The mirror is not a cache, and the second key cannot go where the first one is
- A phase container cannot just clone the branch: the repo is private and the runner may hold no
  GitHub credential at all, the diff's base must come from a repository the phase cannot write, and
  one host-side copy is what pins base and worktree to the same moment.
- **A second deploy key added to the existing `Host github.com` block loses to `IdentitiesOnly`**,
  and GitHub answers a valid key for the wrong repository with `repository not found` - which reads
  as a bad URL. `-F /dev/null` is the fix.
- **Refreshing the base at verification time breaks `merge-base --is-ancestor`**, so a good run is
  refused for something the refresh did. Fetch at dispatch, and **pin the base on the run row** -
  verify runs later, and reading it live lets the nightly timer move it under a finished run.
- **`CREATE TABLE IF NOT EXISTS` does not add a column to an existing table**, and the first UPDATE
  naming it raises inside a phase that already ran. Migrate on `pragma_table_info`, not on the
  exception.
- A mirror that stopped fetching looks exactly like one nobody pushed to. `FETCH_HEAD`'s mtime dates
  the attempt, not the change.

### The control plane's arrow, and three states that look alike in the journal
- conduct polls Windmill and Windmill cannot reach conduct: a listener needs the podman-socket
  SELinux denial or a firewalld hole. In `paths.ts` that is `conduct` never appearing as a `to`.
- **Work is a suspended flow step, addressed by MODULE ID from git** - not by a payload. conduct
  answering an approval step would be conduct approving its own gate.
- **`jobs/queue/list` declares `args` and `flow_status` and returns both null** - the schema
  describes the type, not what the endpoint fills. Reading the schema is not measuring the endpoint.
- **A `suspend` belongs to the module it PRECEDES**, so the module reading `WaitingForEvents` is the
  next one. Naming the wrong one made conduct skip its own work with no error anywhere.
- A flow drift check must strip Windmill's generated `lock` by name, or it fires on every flow.
- `agents.approvals_pending` counts conduct's suspended steps too and cannot separate them in SQL.
- **The answer is stored before it is delivered**, so an undeliverable one retries the resume and
  never the twenty-minute phase.
- **An unset token HOLDS and a 401 FAILS the cycle.** A rollout must not look like a fault; a
  revoked token must not look like health.
- A flow is a Postgres row the UI can edit, so `serve` rewrites it from git at every start.
- The verify lane stopped being the semaphore when the arrow inverted; conduct's lease is.

### The loop closed, and the two wasted runs on the way there
- `avanserv/upskald#249` is a draft PR the fleet opened on 2026-08-24: task in, model phase, gate on
  a tree it could not write, a person on a phone, PR out. The base-gate cache made the verification
  15 minutes rather than 30, and a red gate published because the base was red on the same target.
- Three ship runs for one PR. Neither waste was the fleet working badly: one click on conduct's own
  suspended step, and one tool granted without the tool that reads its result.

### What a phase is given, and the flags that decide it
- **`--setting-sources` has three values and does three different things**: `''` loads no skills and
  no `CLAUDE.md`, `user` loads the container's own ephemeral HOME, `project` loads the branch's - and
  its hooks. Only one of the three is safe here, and it is not the one that was set.
- **`--model` unset meant Sonnet** while every workstation session was on Opus, and nothing said so.
- A mount is not access: `Read` and `Glob` are confined to the working directory, so a declared
  `--add-dir` is what makes a read-only mount openable. The first live run answered correctly anyway,
  by finding a way round.
- rtk's hook answers `updatedInput` and never a permission decision - but `Bash(rtk:*)` is `Bash(*)`,
  so `permission_denials` is empty from now on and that silence is not evidence.
- A cold knowledge-graph build is 12s and 38 MB - but **the graph stores absolute paths**, so it is
  per WORKTREE and not per project; sharing it is refused, loudly, naming the other tree's files.
- **A phase that hit `--max-budget-usd` exits non-zero exactly like a broken `make install`.** Only
  the result event's subtype tells them apart, and nothing read it.

### Windmill will not make a suspend conditional the obvious way
- **`skip_if` disables that module's suspend whatever the predicate evaluates to** - proved with a
  literal `false` - so a gate built with it can only publish, never ask. On the waiting module it
  does not prevent the wait. A `branchone` hides the suspend in a sub-job where `current_module()`
  reads `None`. `stop_after_if` is what works, and needs no change to conduct at all.
- **`user_auth_required: true` makes the owner resume endpoint fail as enterprise-only**, so conduct
  was already unable to answer the human gate by a mechanism nobody had found. **Removed
  deliberately 2026-08-29** so the dashboard could answer the card it now shows.

### The publish path, and two ways a killed phase never came back
- **A report is a value, not a status**: a flow module returning `{"ok": false}` succeeds, so a
  failed gate was recorded as a green flow from the moment the transport landed.
- **A phase killed mid-run wedged its own step for ever** - `poll` opens the dispatch row before it
  dispatches - and `state.py`'s comment said the opposite. The retry loop also had no prefix guard,
  so one plausible way to record a notification would have let conduct approve its own gate.
- **`main` is not branch protected**, so one name check is the whole boundary; and a branch named
  for a reused worktree lets a pull request change under an approval.
- A deploy key has no REST surface; a `pull_requests:write` PAT has labels and reviews, and is not a
  Bot. ntfy would have delivered nothing four different ways, all exiting 0.
- A planted commit cannot prove the chain, because `prepare_worktree` resets the tree.
- **The base pin read the wrong repository**, so a phase was blamed for commits other people pushed
  between the mirror refreshing and staging catching up. An empty commit was refused for touching
  `Makefile`.
- **The encoder gate refused on a device the fleet cannot address** - a runner gets no GPU at all -
  and, dispatch being continuous, any transcode queue stopped the fleet outright.
- **A drift check can fire on a key the server refuses to keep** - Windmill drops a default, so git
  held a key the deployed flow never had. The mirror image of the `lock` trap.

### The round, and four ways a phase reads a tree that is not the one it was sent to
- `prepare_worktree` is destructive, so every phase after the first one continues someone's work -
  and resetting deletes the commits under review, silently. `continues` and `needs_commits` are two
  tuples because they answer different questions, and the planning phase is in neither.
- A continuing phase must INHERIT the base pin, not take one. Keying the graph build on `needs_task`
  made the squash phase rebuild 38 MB it never opened.

### A stable branch name, and the guarantee the head sha was quietly providing
- `stop_after_if` fires correctly after a resumed suspend, measured both directions. A task-shaped
  branch is mutable, which gives back the run-N/run-N+1 hazard - closed by a publication refusal at
  the planning step and by `--force-with-lease` on the sha conduct itself pushed.
- A squash rewrites history and the TREE is what carries the gate across it. The round counter must
  never be a flow argument, the continuation marker is cleared before the start, and the publication
  pass must run before the continuation pass.

### Three ways a new phase reads something that is not there
- `ALLOW_BASH_READONLY` had no git, and the reviewing phase's first instruction is `git diff`. rtk
  rewrites `git diff` into a summary, so a review would report findings about code it never saw. A
  bare `git commit` opens an editor a container does not have.
- All three answer confidently from less information than they were given, and none of them fails.

### One artefact for two readers, and the flag that unmade a pull request
- `+` is a successful FORCED push and `_FLAGS` listed three of git's six, so a squash that worked
  was read as a refusal and the PR opened describing a commit its branch no longer held. Every
  check green, because the tree was right the whole time.
- The approval card is not a PR description; withholding the `pr` skill did not stop the fleet
  writing a body, only the right one; and two phases naming one finding differ by a word, which a
  case-folded title comparison cannot see.

### A binary that answers is not a binary that works
- `node` is assumed by every JS action and declared by none, so ENOENT names the prek HOOK rather
  than the interpreter; `nodejs24` ships `node` alone, without `npm`/`npx`.
- **Fedora builds node `small-icu`**, so `Intl.DisplayNames` answers `NL` for `NL` - one test of
  4,460, no throw and no warning. The gate asserts the display NAME, never `icu_small`.
- A binary list is only as good as its enumeration: 26 asserted, and a lane shipped that could not
  lint.

### Turning a feature off costs nothing when it bills per person
- GHAS bills per ACTIVE COMMITTER, so disabling it on 17 of 19 repos saved $0; and a minimal
  configuration silently defaults every setting it does not name to `disabled`.
- `advanced_security` reports **absent**, not `disabled`, on a repo that is actively billing - the
  `code-scanning/default-setup` **403 is the only reliable negative** - and a PATCH naming it is
  rejected ATOMICALLY, so `secret_scanning` stayed on while the call looked sent.
- **`gh api --jq` prints error bodies to STDOUT**, so "did it return anything" reads a refusal as an
  answer; and `visibility` comes back lowercase, which made a billable count read 0 at $47/month.

### The engine kept its state where the job could reach it, and the ninth reproduction still did not fire
- `XDG_RUNTIME_DIR` was on the 1777, 512 MB `/tmp` a job's own steps write to - locks, exit files,
  and the pause pid file that owns the namespace every nested layer is mounted into.
- **`runroot` loses to `XDG_RUNTIME_DIR` silently**, exactly as `graphroot` loses to
  `rootless_storage_path`; the gate must ask the ENGINE, not read the file back.
- **`/run` was uncapped at 7.8G inside a 3,584M `MemoryMax`**, and an explicit `--tmpfs` REPLACES the
  read-only-tmpfs mount, so `tmpcopyup` is required. uid 1000 cannot `mkdir` in `/run`.
- **Nine reproductions of upskald's `api-checks` failure, none of which fired** - the last taking the
  namespace hypothesis apart three ways in one run. The move is a correctness fix, NOT the cure.
- **So the shim stopped being only a witness**, and that reversal is stated. A failing `podman
  start` writes zero bytes to stdout, which is the only reason a retry is safe; `docker start -a`
  returns the CONTAINER's exit code, so it must never be retried.

### The store remembered the old runroot, and podman believed it over everything
- **libpod records its runroot in `db.sql` at the root of the GRAPH ROOT**, a lane bind mount
  that outlives every image upgrade - and podman uses the recorded value over the environment
  AND `storage.conf`, silently. Third of a family, after `graphroot` and `runroot`.
- The result is **two engines over one store**: `pause.pid` under one runtime dir, `alive` and
  `exits` under another, with mount refcounts split between them.
- **Reproduced on demand after ten reproductions that fired at nothing** - and the repair is
  deleting `db.sql` alone, never the store. **A split is NOT sufficient to break
  `docker start`**, so it is not the `api-checks` fix.
- **The smoke test already had the assertion and reported `ok`**, because `runner()` builds a
  FRESH lane and a fresh lane has no stale `db.sql`. The gate is `ci.runtime_dir` in
  `verify-host.sh`, which reads a RUNNING lane - **proved to FAIL before it was trusted**.
- **`podman exec` without `--user` is container root and reports `rootless: false`**, a
  different code path; it answered `/tmp` for a lane whose jobs used `/run`.
- A smoke leg ran `docker info` and claimed to prove `DOCKER_HOST` - but the shim execs LOCAL
  podman, which honours `CONTAINER_HOST`. `.env`/`.path` in the never-cleaned runner tree
  rewrite every job step's environment.

### The post-mortem measured the wrong mount namespace, and reported it as a finding
- **Rootless podman mounts inside the PAUSE PROCESS's namespace**, so `/proc/self/mountinfo` and
  `ls -A <layer>/merged` from a shell see nothing the nested engine mounted, however healthy.
- Measured on a **running** postgres: `overlay mounts shim-ns=1 pause-ns=2`, `merged entries
  shim-ns=0 pause-ns=18`. The failing job reported exactly what a WORKING container gives, so
  "the nested podman mounted nothing" was never measured. Retracted from three files.
- `/proc/<pid>/root` resolves paths in that namespace and needs only the same uid. **Print both
  numbers labelled**, so the old reading can still be recognised.
- **libpod unmounts on a failed start**, so the post-mortem runs AFTER cleanup - an empty
  `merged/` cannot separate "never mounted" from "mounted then torn down". Read `State.Status`.
- **The instrument had no control**: that block had never been printed on a SUCCEEDING start.

### A backlog is a corpus, and the parent task is in it
- Nothing ever asked the tracker whether a follow-up already existed, so a re-run re-filed its own
  follow-ups and a duplicate of a task a PERSON wrote was never checked at all.
- The subset rule survives a wider corpus; the length at which it is trusted does not. Measured over
  905 open tasks: 9 collisions bare, 3 at a four-word floor on BOTH sides, and all three real.
  Epics are dropped, and a follow-up's own parent task is a false positive only a live run showed.
- A tracker search that fails must file anyway and say so, and the cap applies to what survives.

### A failed flow is unrecoverable and almost nothing in it is
- A Windmill `CompletedJob` is terminal, but the plan, the commits, the report and the review all
  survive - so a resume is a NEW flow run that skips the three model phases conduct recorded as
  done. The gate is never skipped: it costs no credits and the push lives inside it.
- `run.result = 'ok'` is not "the step succeeded", a skip that trusts a flag alone publishes
  whatever is in the tree now, and `not payload.get("exit_code")` also matches a phase that exited 0.

### The last step of the pipeline is the first one that leaves the host
- A transient `exit 128` on the push threw away a run that had already planned, changed and gated.
  Retried three times, and "worth retrying" keys on the absence of a per-ref line - a rejection
  always prints one, a transport failure never does.
- ssh's trailer is identical for four different causes, so keeping git's LAST line kept the useless
  one. A handler that raised was answered and never echoed, so the journal said only "failed".

### The worktree is reused between changes, and so is everything keyed on it
- "The most recent X on this worktree" is the previous TASK's X until this one overwrites it. The
  planning phase would have triaged a stale review; the push would have leased against a branch
  belonging to another task, which git refuses outright.

### A filesystem that counts against the memory ceiling, and a browser that fills it
- **A tmpfs inside a container is part of its MEMORY budget**, unreclaimable without swap, so a full
  one pins the cgroup at `MemoryHigh` for ever. `/tmp` 2g plus `/dev/shm` 1g inside a 3G `MemoryMax`
  could reach the hard limit with every process behaving.
- **`--shm-size` was inert** because podman mounts `/dev/shm` `noexec` and Chromium falls back to
  `$TMPDIR` - the `exec` flag that makes `/tmp` usable is what made Chromium prefer it. 1,925 MB in
  969 unlinked fds.
- **`MemoryHigh` throttles and does not kill**, so `oom_kill` stayed 0, nothing failed, nothing
  paged, and `cpu.stat` proved CPU innocent. The browser said `ERR_INSUFFICIENT_RESOURCES` and
  Playwright said `element(s) not found` - which is a different sentence from "not visible".
- **`du` cannot see an unlinked file**: 49 MB against `df`'s 2,047 MB. Only `df` and `/proc/*/fd`.
- **A container is not memory- or CPU-namespaced**, so Chromium sizes pools from the host's 15.8 GB
  and node from `nproc` 12, inside a 3 GB, 4-core cgroup. The hosting side has to leave room.

### Two defects in one uCore image
- `policy.json` shipped truncated with NUL padding: nothing could be pulled or built, 22 running
  containers stayed healthy throughout, and **`jq` accepts the broken file**. The repair is a local
  `/etc` override that `deploy.image_policy` carries the removal trigger for.
- Performance Co-Pilot shipped unlabelled binaries and blocked an OS update. Its timers report
  `disabled` from `list-unit-files` and were active - check `list-timers`.

### greenboot, GRUB, and the red boot that arms the fallback
- **A red boot arms GRUB itself and stays armed until a green boot**, silently turning the next
  deliberate reboot into a rollback while every signal reads correct. Four things went wrong at once,
  including six sites selecting on `.staged` when `pending` is the state that boots next.
- `greenboot.verdict` FAILed for ever over an event nobody could act on. The `red.d` hook assertion
  is what makes the downgrade to WARN sound rather than a silencer.

### A digest that is not comparable, and a marker a reboot wipes
- Two kinds of sha256 name the same image, so the obvious digest check fires on every host, on every
  run, on a perfectly current machine. Resolve the index to this host's architecture first.
- `ExecMainExitTimestamp` is runtime state a reboot wipes, so "has never run" and "has not run since
  boot" look identical.

### Disks, and where things must not be put
- `/mnt/media` has no redundancy, holds only re-downloadable media, and is deliberately not backed up.
- Transcode scratch stays off the media disk - do not "simplify" it back under the media volume.
- `nv-patch.sh` is deleted and should not come back.
- `config/` is on `nvme0n1p4`, not `p3`. `p3` is the 350 MB `/boot`.

### The segmentation, and what it buys
- The forbidden edges are verified **by IP from a throwaway container**, never by name resolution.
- Prowlarr is the single hop out of `net-solver`, so its own login matters more than the others'.
- SMT is on deliberately, which removes FCOS's `nosmt`; `net-solver` isolation is the barrier that
  is trusted instead, and the `kernel_arguments` block is what to revert if that stops looking right.
- Gluetun's HTTP and Shadowsocks proxies are off - unauthenticated, they were an open proxy into
  the VPN for any LAN device.
- Services address each other over their shared network, never a public hostname.
- Tinyauth's token and userinfo URLs are internal; only the two the browser follows stay public.

### Logs, and why priority is not a signal
- A container's stdout is journal priority 6 and its stderr is priority 3, so an application logging
  to stderr records every cheerful 200 as a journal **error**.
- `journalctl -p err` is still not usable: Jellyfin alone emits 2,644 priority-3 lines a day of
  ffmpeg chatter and cannot be told otherwise. Alerting keys on unit state and container health.
- podman's `health_status` events were 47.3% of all journal bytes and are now off entirely.

### The media spindle, measured
- It gets **slower** with concurrency - two readers cost 45% of total throughput and the penalty is
  head travel, not layout. The answer to "it's slow" is fewer jobs, never more bandwidth.
- Tdarr's spindle reads are a burst at job ingest; it then works entirely from the NVMe cache.

### Jellyfin and the transcode pipeline
- Jellyfin is the largest CPU consumer and is not serving anybody: **trickplay has its own hardware
  switches**, independent of playback's, and all three shipped off.
- Playback hardware decoding was **never** off - a line-matching grep cannot show an XML element's
  contents, which is how that was misdiagnosed.
- An irregular keyframe interval breaks browser playback, and the symptom names neither cause.
  Throttling is innocent, and `bin/verify-media.sh` is the check.
- Jellyfin sitting **at** its `MemoryHigh` with a climbing throttle counter is fine. Read `anon` vs
  `inactive_file` and `memory.pressure`, not `memory.events high`.
- Jellyfin 10.11's own queries are slow; inherent to the EF Core rewrite, not a configuration problem.
- Two NVENC sessions already pin the encoder block at 100%, which is why the worker limits are
  `transcodegpu:2, transcodecpu:0`.
- `queueSortType: sortPathAZ` is how episodes come out in order.
- The community "5 steps" flow was actively destructive and is retained only as a rollback.
- A Tdarr health check is a full-file decode; queueing 470 wedged the whole host while it still
  answered ICMP and completed TCP handshakes.

### cgroup limits, and the controller that was not delegated
- **`CPUQuota` protects the host and tells the guest nothing.** `nproc` reads 12 inside a cgroup that
  delivers 4, so every worker pool oversubscribes 3x - measured at 5x slower and a reproducibly
  refused good change. `AllowedCPUs` is the half that was missing, and `--cpus` does not fix `nproc`.
- `io` is **not** delegated to the user manager by default, so every `IOWeight=` in `stacks/` was
  inert - the control aimed at the cause above was the one not working. Verify; the failure is silence.
- Every service quadlet carries `MemoryHigh`/`MemoryMax`; the Tdarr units add CPU and IO weights.
  These are systemd cgroup directives, not podman flags.
- Tdarr runs again, both units. **A `Wants=` on a disabled unit silently re-enables it** - use
  `After=` for ordering, never `Wants=`.

### Indexers, and three ways to find nothing while everything is green
- **Adding indexers was the wrong answer and was measured rather than argued.** Most of what is
  "missing" is not released yet, and `isAvailable` reads true for a 2027 film - it means "may Radarr
  grab this", not "does this exist".
- **The `[VO]` floor was unreachable and this file asserted the opposite.** 124 releases, 0 approved,
  and the "scores ~50" claim above was wrong for as long as the profile existed.
- **A back-catalogue title is searched once, at add time, and never again.** RSS only carries new
  uploads, so 94 episodes stayed missing while three approved releases sat on a configured indexer.
  `bin/search-missing.py` is the fix.
- **Searching by season was the obvious economy and returned nothing**, because a season query asks
  for a season PACK. Disproved by the first live run; the cap is counted in episodes now.
- **A stalled download blocks every alternative release and reports itself as `downloading`.** One
  refused all 49 candidates for a film with `already meets cutoff`, six of them at score 870.
- The ISP resolver returns a blocking page for several indexer domains, which is why prowlarr and
  flaresolverr carry their own `DNS=`.
- **That override works and is no longer the explanation for a down indexer.** Six zeros were five
  unrelated causes, none of them DNS.
- Prowlarr pushes every indexer to every application and retries the refused ones for ever. Some gap
  between the three counts is correct, so read them - do not alert on equality.

### A restart that cut a stream, and the gate that was looking at the wrong device
- **The nightly update interrupted a live session on 2026-08-19**, at one-minute resolution in the
  series: two of three connected clients never came back. `podman auto-update` takes no
  per-container filter, so the whole run is gated instead.
- **`ExecCondition=` skips a unit without failing it** where `ExecStartPre=` fails it, which is why
  the update gate exits 1 to refuse and `reboot-when-staged.sh` exits 0.
- **A DirectPlay session opens no encode session**, so the reboot window's `nvidia-smi` gate read 0%
  while a film played. The same measurement is priced two ways on purpose: unknown refuses before a
  reboot and proceeds before an update, and `update.playback_probe` keeps the open direction from
  being a blind spot.
- **A staleness filter drops ghosts; only the ceiling drops a tab left open all night** - one
  measured run of 18.4 hours. Three days, not the encoder's fourteen, because the interruption is
  cheap.
- **The host is on UTC and the household is not**, so "move it to 5am" would have landed the update
  on top of the 03:00 backup.
- **The `host/systemd/` symlink loop globs by EXTENSION** and knew only `*.service.d`, so the first
  `*.timer.d` was invisible with `daemon-reload` reporting success. Third time.
- **Widening a `Persistent=true` timer's calendar fires it immediately on the next
  `daemon-reload`** - the new schedule creates missed elapses in the past. The mirror of the
  first-enable trap. A skipped unit also reports `Result=exec-condition`, which is not a failure.
- **A skipped run CLEARS `ExecMainExitTimestamp` rather than leaving it stale**, so `check_timer_run`
  says "has never run" and FAILs from the FIRST deferral. Got wrong twice before it was measured;
  the check grades on the deferral age and reads none of the unit's own timestamps.

### The dashboard measured one thing twice, and drew another thing two ways
- **`sum(rate(node_disk_*))` counted the media spindle twice**: diskstats drops partitions and not
  device-mapper, so dm-0 was added to the sda it sits on. Measured, 0.0003% apart.
- A byte axis stepped in base ten is round before the unit conversion and ragged after it - a
  16 GiB frame labelled "0 B / 5 GB / 9 GB / 14 GB". Byte and rate axes step on powers of two.
- **The same findings were drawn twice and disagreed about `note`** - amber in the strip, grey in
  the list - and no fixture had one, so nothing could see it. `checkTone()` is the one mapping.
- **The dead man's switch was rendered as a warning.** Filtered out now; and because hiding it must
  not hide its absence, a response without it raises a `fail` line in its place.
- **The legend was right on the one chart it was written for, and reuse broke it.** The swatch took
  the CHART's tone and the STACK's ramp; the lines take the series' own and a different ramp - so
  `/ci` drew three lanes teal, orange and red under three identical faint teal swatches, listed
  backwards. The correct copy was three functions away in the same file. `seriesStyle()` is the one
  copy now, and its index is the BAND index or an absent swap device shifts every brightness.
- **The hue it was failing to copy should not have existed**: `LANE_TONES` made a healthy lane 3 red
  for ever, beside a table drawing its rail teal. Hue is status; brightness separates, and floors at
  0.5. `charts.ts` had never been loaded by smoke at all.

### The credential that could not read the number, and four defects on the path to it
- A `claude setup-token` gets **403 `user:profile`** from `GET /api/oauth/usage`, which a signed-in
  workstation reads fine - so the account-wide percentages three consumers promised are unreachable
  from a headless host. The status on the phase's own model call is what replaced them, and
  **absence must PROCEED rather than refuse**, the inverse of the rule the endpoint design had.
- **`shutil.rmtree` on a symlinked directory deletes nothing and raises inside `ignore_errors`**,
  while `isdir` follows the link and says yes - a planted `.git/hooks` survived and `post-checkout`
  ran as `core` outside every boundary. The report was built from `listdir` before the removal, so
  it claimed a deletion that never happened.
- **`core.quotePath` C-quotes any non-ASCII path**, so a refused path escaped classification by
  being spelled with an accent. A drift check compared a flow's `value` and never its `schema`. A
  `# noqa` on one imported name does not cover the import, and `ruff --fix` would have deleted a
  live attribute.
- **`git reset --hard` leaves untracked files** and `prepare_worktree` never cleaned - the lesson
  was applied to the verification tree only, and worktrees are reused.
- **Starting an MCP server is a process spawn, not a tool call**, so no hook sees it. `--bare` skips
  hooks; `--permission-mode bypassPermissions` is the supported spelling of the bypass.
  `--setting-sources ''` loads nothing while `--settings` still installs the hook, and a hook
  outranks `--allowed-tools`. `-p` silently ignores a settings file that fails validation.

### A runner that cannot be contained the way a phase runner is, and a health status nobody sets
- **Podman drives healthchecks with transient systemd timers, and a container has no systemd**, so
  `--health-cmd` only warns and the status stays `starting` for ever - while GitHub's runner waits
  on it with NO RETRY CAP and upskald sets `timeout-minutes:` on zero jobs. A six-hour hang with the
  container running, the service serving and nothing on this host reporting anything wrong. The fix
  is a poll loop; polling FASTER than the declared interval fails a healthy postgres instead.
- **An engine old enough to ship in an LTS cannot run a container here; a newer one can with almost
  nothing.** Ubuntu 24.04's podman 4.9.3 refuses with `newuidmap: write to uid_map failed` - every
  range in the map, `CAP_SETUID` present, and NO AVC even with `semodule -DB`. podman 5.8.4 does it
  with DEFAULT capabilities and SELinux enforcing, so the base is `quay.io/podman/stable`, whose
  own user already has subuid ranges that fit a rootless outer container. `setup-python`'s
  Ubuntu-only assets are closed by baking Python into `RUNNER_TOOL_CACHE`.
- **Four flags, bisected, and none of the refusals names the one that fixes it**:
  `container_engine_t` (not `label=disable`, which runs as `unconfined_t` and removes SELinux
  entirely), `unmask=ALL` (locked mounts, not masking), `--cap-add=SYS_ADMIN` (a detached container
  sets its own hostname; this makes `--read-only` hygiene rather than a boundary), `/dev/net/tun`.
- **A one-command probe and the real workload took different code paths** - an interactive
  `podman run alpine echo ok` needs no tap device and a DETACHED one does, which is every
  `services:` block. **`/dev/net/tun` is group-0 and the NESTED namespace loses that**, so the
  runner's PRIMARY gid must be 0; the chmod that looks like the fix returns EPERM and, written
  `|| true`, fails invisibly.
- **`--read-only` breaks the runner before podman is involved** - `--jitconfig` is written to disk as
  `.runner`/`.credentials` and read back for a label. The writable tree is also what stops a mint
  storm, because a JIT config carries no `disableUpdate`.
- **A lane's bind mounts mask what the image put under them** ($HOME hid the engine's own config,
  the tool-cache mount hid the baked Python), **`cp -a` carries the MCS categories** so the next
  container cannot read what it was given, **`core` cannot `rm` a lane** without `podman unshare`,
  and **`rootless_storage_path` under `[storage]`** is the key that is read - `graphroot` is not.
- **`timeout` as pid 1 returns 125 with nothing on stderr**, so four by-IP containment probes
  reported they had proved nothing and the cause was inside the probe. **A shell wrapper does not
  fix it**: `sh -c 'timeout ...'` with a single command EXECS it. `--foreground` is what works, and
  a first measurement pointed the other way only because it happened to have a second command
  after the `;`.
- **A ceiling is not usage, and reading it as one nearly cost a second slice.** app-agents reserves
  4,608M and its 30-day median is **957 MB**, p90 1,455 MB, with a phase in flight 6.9% of the time.
  `-p AllowedCPUs=` works on a transient SCOPE as well as a slice - measured, `nproc` reads 2.
- **`agents.runners_leaked` filters on the ephemeral label alone, so it now watches two fleets.**
  The number stayed at 7200 and the message widened; raising it for CI would have blinded it for the
  agent fleet on a threshold neither owns. Creating a lane's network from the driver keeps `net-ci-*`
  out of `agents.runner_isolation`'s stack list, and the whole change out of `topology.ts`.
- **`bin/reboot-host.sh` said nothing about work in flight at all**, so adding only the CI half would
  have read as "nothing else is running". A killed CI job is NOT re-queued by GitHub, unlike a phase.
- **Noble already has a uid-1000 user, and three package names differ**: `liblttng-ust1t64`,
  `libmagic1t64`, and `containers-common` is `golang-github-containers-common`. A workflow's
  `image: postgres:16-alpine` is an unqualified short name podman refuses without a search list.
- **Cache keys are shared between hosted and self-hosted runners** (`runner.os` is `Linux` on both),
  so a self-hosted run can break the next HOSTED one. Labelling a lane `ubuntu-latest` is a trap:
  the fallback keys on whether a runner is CONNECTED, so a workflow silently alternates environments.

### A thing that shipped, a thing that could not arrive, and no way to tell them apart
- **`gh` was never in the lane image and the cost is the CONSUMER, not the package.** It fails
  green twice: an AI review silently goes full rather than incremental because `_run` catches
  `OSError`, and the coverage gate warned-and-passed having enforced no threshold at all. Fedora 44
  ships it; the two assertions worth making are that it can write `~/.config/gh` on a read-only
  rootfs and that it resolves `GH_TOKEN` with no login.
- **The tool-cache seed guard keyed on EXISTENCE, which is not a version**, so a lane was seeded
  once ever - and the `ensurepip` work shipped in the image and reached neither deployed lane with
  every signal green. The stamp is derived from the tree, the cache is cleared rather than copied
  over, and `ci.toolcache_seed` grades it because the smoke test builds a fresh lane and passes by
  construction.
- **The smoke test chowned `1000:1000` where the driver chowns `1000:0`** under a comment claiming
  they matched - and gid is the only asymmetry the `docker start` 125 has ever shown, so no
  gid-based hypothesis was testable through it.

### Eighteen more reproductions that fired at nothing, and one hypothesis retired
- Instruments live, both lanes loaded past the band that reproduces, eighteen attempts - six cached
  and serial, twelve with a forced fresh pull on both lanes at once - and none fired. Every one ran
  inside a LONG-LIVED lane container, which the real workload does not.
- **The 31-32 second gap before three of the four heals is the failure's own duration**, not a
  precursor; successful cycles that evening are 32-33s apart too.
- **The load hypothesis is contradicted by the post-mortem's own numbers**: io and memory pressure
  0.00, memory 155 MB, 66 pids of 1024 at the instant of failure. The lane was idle.
- **A driver killed without its TERM handler could `rm -rf` a live store** - no lock anywhere, the
  job in a sibling scope, `job_in_flight` not restored. **Ruled out for 2026-08-26**: both driver
  pids held continuously across both evening failures and the day carries no non-clean exit. Guarded
  anyway, in one `podman ps`.

### One directory for every lane, and the half of it that must never be swept
- The coverage ratchet moved off GitHub onto this disk, and `absent` PASSES upskald's gate while
  `unavailable` fails it - so a lost baseline enforces nothing on every surface at once, silently.
  An empty capture of an existing store is therefore fatal to the backup run.
- **A sibling of `lanes/`, not a child**, or `lane_reset` would take it on the first self-heal; and
  deliberately not under `config/`, or the "no `config/` in a lane" assertion becomes "except this
  one". `state/` is staged into the backup the way the TSDB snapshot already is.
- **`CI_ARTIFACT_STORE` is in the image's `ENV`, never an `-e`** - the driver passes no environment
  into a lane, and the value is a container path. Always being set is the point.
- **Two windows on `runs/`** - thirty days for a whole run, three for `*-nyc` - because nyc measured
  **99.96%** of the store and its only reader is the same run's fan-in; a sweep on its own timer,
  because two drivers over one shared tree have no lock; and `podman unshare` or the copy reports
  success having copied nothing.
- **A live-but-unseeded store gives a pipeline exactly as green as a seeded one**, so `ci.artifact_store`
  grading `du -sb state/` could not tell: any stray file made the bytes non-zero while a consumer
  opening its own `baselines.json` got `absent` and PASSED. It counts baselines now, an unseeded
  store is a **warn** rather than a note, and it was made to fail before it was trusted.
- The migration was verified by re-fetching the source fresh - not the copy used to seed - and
  matching sha256 from inside both lanes, with no credential passed into a lane to do it.

### A tool that assumes a distribution, and does not check before it fails
- **`playwright install --with-deps` supports Debian and Ubuntu only and does not detect that it
  cannot work**: on Fedora it warns, uses the Ubuntu package list anyway and exits 127 on
  `apt-get`. Gated on `runner.environment` rather than deleted, because hosted is the escape hatch.
  The next missing library surfaces as Chromium failing to launch, naming neither the step nor
  Playwright.

### A fallback build makes another distribution's ABI your problem
- Playwright's `hostPlatform.ts` returns `ubuntu24.04-x64` for every distro it does not recognise,
  so a Fedora lane must satisfy **Ubuntu's** sonames. chromium is exempt - Google's build is
  distro-agnostic - which is why it worked here from the first run and the other two did not.
- **Five sonames have no Fedora package at any version**: WebKit hard-links ICU 74 and
  `libjpeg.so.8` against Fedora's 76/77 and `.so.62`, and dlopens `libx264.so`, which Fedora
  excludes entirely for patents. Vendored from pinned `.deb`s, and safe only because the linker
  matches EXACTLY - measured, `.so.77` still resolves to `/lib64`. `ld.so.conf.d`, never
  `LD_LIBRARY_PATH`, which outranks a binary's own `DT_RUNPATH`. `ldconfig` will not invent the
  unversioned `libx264.so`, and a package name in Playwright's table can be a heuristic for a
  soname rather than a fact about the package.
- **`ldd` clean is not Playwright-clean**: `validateDependenciesLinux` names dlopen dependencies no
  `ldd` can see, and **throws on launch**, not only on install. The mirror is firefox's
  `libavcodec60`, which is a dlopen and deliberately absent. A permanent warning box would hide the
  next real one, which is why the three dlopen packages are installed anyway.
- The bundle's OWN libraries read `not found` to a naive `ldd`; Playwright's table omits `graphene`
  and `vulkan-loader` and lists thirteen this base already had. The smoke test had **no browser
  assertion at all** until 2026-08-27, while two documents predicted the failure it would catch.

### Running a browser as container root is a different code path, again
- The image has no `USER` - `runner-init` re-execs through `setpriv`, so a probe passing
  `--entrypoint` is root and measures a container no job runs in. Chromium hung five minutes as
  root, and reported `Target crashed` at podman's default 64 MB `/dev/shm`. Third of the family.

### The fleet chooses its own work, and four things that look alike while it does
- **`_plan_step` never read `status: blocked`**, which has been in the schema and the prompt since
  the planning phase existed - so a blocked plan returned `ok: true` and the flow spent $15
  implementing a task the planner had just said could not be implemented. The task cannot be moved
  back and should not be: it parks in `Planning`, which the candidate pool already excludes.
- **Between `run_flow` and the flow's first suspend nothing says a task was taken**, so a second
  would be picked - and `chain_open` supersedes on a differing `odoo_task`, so that silently CLOSES
  the first one's round. Claim before the start, restore on failure. **Falling out of the dispatch
  loop is not `idle`** either: it `continue`s past the unprefixed human gate.
- **An intake that has stopped looks exactly like an empty backlog**, so `agents.intake` grades the
  LOOK and not the run. Holding is `ok` with the reason in the message; the two are told apart by
  the AGE, never by the string.
- **Turning that switch back off made the detector fire on the switch**: the `intake` row outlives
  the flag, so a paused fleet aged into a warn and paged every half hour for a state somebody asked
  for. The keys are dropped with the switch now - a docstring had promised that and never
  implemented it, because absence held by construction until the first pause.
- **The milestone ladder is ordered by the M-number in the name and by nothing else** - `deadline`
  and `is_reached` are unset on every rung, the id runs backwards, priority is not a milestone
  signal, and a string sort puts `M10` between `M1` and `M2`. A dependency is clear only when
  `is_closed` is true; absence from the pool is not evidence.
- **The select worktree is reused, so `last_answer` without `since` returns the PREVIOUS look's
  choice** - and a phase that exits 0 answering nothing is a real shape. The fleet would start a run
  nothing chose today, with every clause passing. Same family as the stale review one row up.
- **Nothing bounded the fleet as a whole** until `REVIEW_CAP`. What it prevents is not a crash - it
  is twelve conflicting draft PRs and a person who has stopped reading them.

### The lane healed itself, because the remedy had been a person
- **`api-checks` has passed since both lanes were emptied BY HAND**, which repaired nothing. A
  one-minute reproduction eliminated `ports:`, the runner's container-init path and the inherited
  environment, and produced the one positive result: wiped lanes pass, lanes with ~2.5 GB of state
  from twenty-odd jobs fail. **Not a threshold** - it failed at 2.4 GB after 21 jobs and passes at
  2.5 GB after 39.
- **So the state is BOUNDED rather than explained**, on three triggers, and the shim's channel out
  of an ephemeral lane is a file in `$HOME` because that is the only part of one that outlives it.
  The manual remedy destroyed the evidence twelve reproductions have failed to recreate, so a reset
  with a reason keeps the store's metadata first - and a routine window reset keeps nothing, or
  fifty of them would evict the two that matter.
- **Three defects in one reclaim, and the first hid the other two** - it had never once fired.
  `du` outside the user namespace read 1,383 MB against 2,500 MB actual; it cleared `home/work`,
  which has never existed, because the workspace is `runner/_work`; and it recreated `tmp/` and
  `storage/` without chowning them back. A check that under-reports hides everything gated behind
  it, and code that never runs stops being reviewed.
- **`bin/github-runner-smoke.sh` structurally cannot see either**, building a fresh lane every run,
  which is the same blind spot that let the `db.sql` split through with a green tick.

### A ceiling nothing measures is a ceiling nobody can tell is wrong
- **Three e2e shards all pinned to `MemoryHigh` EXACTLY, to within 2 MB, with `max` and `oom_kill`
  at 0** - the throttle working, not a ceiling under strain. Nothing was raised. `anon` alone is
  2,607 MB of the 2,816M, so the 768M to `MemoryMax` is the whole margin.
- **The scope is `--collect`**, so its peaks have to be sampled while the job runs; they are kernel
  high-water marks, so the rate does not decide the answer, but the last interval before exit is
  missed and that makes it a floor. `memory.events` is per-cgroup and the cgroup is new every job.
- **`ai-review` now runs on a lane**, which `docs/ci.md` used to forbid. What widens is what runs,
  not what is held: the credential is upskald's repo secret, not this host's.

### The failure came back on the machinery built for it, and one number differed
- **It recurred 40 minutes later and healed itself**: shim retried, post-mortemed, left the
  breadcrumb; driver captured and reset 21 seconds later; `ci.lane_store` reported it. Nobody had
  to notice a red job.
- **The driver's capture was nearly worthless and the reason was already on record** - it runs
  POST-CLEANUP, so a failing store is byte-for-byte the shape of a working one. The limitation
  written about the shim's block, rediscovered in the thing built to get round it.
- **The shim's block finally had a CONTROL**: failing start reads `merged`/`work` gid **65535**,
  pause-ns overlay mounts 1, merged 0 entries; a healthy start thirty seconds later reads gid 0,
  mounts 2, merged 18 - as do all eleven other layers. **Not the overflow gid**, which is 65534
  here; 65535 is inside the engine's mapped range and something chose it.

### Four heals in a day, and three instruments that were pointed at nothing
- **The post-mortem was reaching NOBODY**: `tee FILE 2>/dev/null >&2` applies left to right, so
  tee's stdout went to the /dev/null fd 2 had just been pointed at. Three groups in the forensic
  capture, ZERO in the job logs. The smoke test asserted the file and only the file.
- **`mountpoints.json` was never absent, it was the wrong path** - it lives in the RUNROOT, and the
  comment explaining the absence away made a bug look like a finding.
- **65535 was read against the LANE's gid map, not the nested engine's.** Off the pause process the
  nested map is `0 0 1`/`1 1 999`/`1000 1001 64535`, so lane 65535 is its CEILING and is what the
  nested overflowgid maps onto. Not "a gid something chose".
- **Three of the five rows compared a post-cleanup failure against a RUNNING control**, so they
  could only ever differ. The shim now SAMPLES the start; setup before the fork, and the subshell
  must clear the EXIT trap that deletes the samples.
- **The load it was blamed on was absent for two of the four**, `store_jobs` was 4/12/18 against a
  50-job window, and a mid-job reset is ruled out by the journal.
- **`chown 1000:1000` wrote a gid nothing else writes** (the runner's primary gid is 0), and
  preflight's `-R` ran over a populated store on every driver start. **Not ruled out for the
  evening pair**: both drivers restarted at 13:43:43, so it ran over both stores hours before they
  failed. The first version of that line said the opposite, off a window that started at 20:34.
- **Fedora ships no pip for a parallel `python3.13`** - no such package at all; `ensurepip
  --altinstall`, and `--altinstall` is what stops 3.14's `pip3` becoming 3.13's.

### A fleet that is invisible to every reader except its own marker
- Ephemeral-labelled, `--rm` and `--no-healthcheck` compose into a host where a wedged lane or a
  stuck phase leaves no failed unit, no unhealthy container and no other page anything to show. The
  marker is the only witness, so absence is the finding and grey is checked before green.
- A gauge that resets at UTC midnight must be bucketed on UTC; the availability strip's local days
  would take every bar's peak from the previous day. A NULL `run.result` is in flight, not failed.
  The oldest approval's age lives in a check's message and in no fact.

### The lane that held its work and stopped saying so
- **The hold loop napped without writing the marker**, so `ci.heartbeat` warned on two perfectly
  healthy held lanes - 710s and 258s stale, units active, registrations online. Same defect as the
  idle case forty lines below in the same file, where the fix and the reason were already written.
  Nothing acted on it: `reboot-host.sh` needs `job_in_flight=1` AND a fresh heartbeat, and a held
  lane has neither.
- **The hold's "costs almost nothing" rested on a 6.9% duty cycle measured at two lanes holding
  one**, and the third lane joined the held set by the predicate saying nothing. A 2026-08-28 spot
  reading put the held lanes near 36-38% of a busy morning - CI running at roughly one lane so that
  an overlap could not happen.
- **So the hold was removed outright the same day, and the loop that defect lived in is gone.** It
  was a SCHEDULING guarantee that the two slices could not peak together; the cgroup ceilings are
  now the only bound and they sum to **14,592M of a 15,828M host**. Survivable only because neither
  slice has ever neared its ceiling - three lanes plus a phase at observed peaks is ~9.9 GB, not
  14.6 - so "the peaks do not coincide" is now an observation relied upon, not a thing arranged.
  `app-ci.slice` names what would say otherwise; throttling at `MemoryHigh` is NOT it.

### A lane at 45% of its cores was not waiting on the network
- 45% mean, 71% p90, 76% max across a lane's two pinned cores with 0.8% iowait reads as "give it
  more cores", and does not mean that. **Both long jobs on upskald's critical path are
  single-threaded** - `pytest` with no `-n`, Playwright at `workers: 1` under CI - so no cpuset
  can shorten either. `app-ci.slice` widened `4-7` -> `4-9` for a third LANE, never wider lanes.
- Lifetime `nr_throttled` is 4 and lifetime memory PSI is 60s, so neither `CPUWeight` nor the
  ceilings were ever the constraint. And a cpuset is **not exclusive**, which is what `docs/ci.md`
  forgot one section after saying it: widening shares 8-9 rather than taking them from Jellyfin.

### Uploading from this host costs 20-40x what downloading does
- **`j178/prek-action@v2` caches on your behalf**, outside the `runner.environment` guard upskald
  put on its own cache step: 50 MB up at 0.4-0.5 MB/s, 1m53 per run, over a `~/.cache/prek` the
  lane already keeps. The same cache downloads at 5-19 MB/s. The tell is a `Post <step>` in minutes.
- **Queueing was never where the time went** - 171 seconds across eleven jobs against 29m24s of
  wall clock, 67% of which is test execution. The third lane is for e2e shard WIDTH, not a queue.


### A board that could not show an outcome, and an ETA that is usually a dash
- The round board read `closed_at IS NULL`, so `published` and `stopped` were states it could never
  draw. The outcome is the publication JOIN, never `closed_why`, which is prose - and a closed
  publication carrying no pull request is a THIRD outcome, not either neighbour.
- **conduct was throwing the pull request away**: a sentence in Odoo was the only record one had
  ever been opened. `publication` carries it now, optionally, and closes with COALESCE.
- Progress is `chain.done`, which is per ATTEMPT - so the row must keep printing "attempt N of 2".
- **A round waiting on a person gets no ETA.** The remaining phases are the machine's work; the real
  wait is a person, bounded by a seven-day timeout. The first render said "~1m" over an eleven-hour
  gate. Below five samples the estimate is withheld entirely rather than guessed.
- **Hiding a merged round needs positive evidence and the GitHub leg fails open** - `unknown` stays
  visible. It is the FIRST host-side network call the collector makes, on a third, read-only token,
  and `github` is the one source `sourceNotes` must not speak for.
- **`chain` IS NOT A LOG**: its worktree_id is a PRIMARY KEY on a REUSED worktree and `chain_open`
  does INSERT OR REPLACE, so it holds ONE row against eleven rounds in `run`. The board reads the run
  log and groups on `plan`; `chain` speaks only for the round in flight. The publication join is
  windowed in consequence, and `run.odoo_task` exists because a task id cannot be parsed out of the
  prompt in `run.task`.
- **The two halves deploy separately**: a SELECT naming `pr_url` before conduct migrates reads as an
  unreadable database and blanks the board. Guarded on `pragma_table_info`, caught against a copy of
  the LIVE database - every fixture already had the column. And a row written before those columns
  read "not published" permanently, so `unknown` outranks that claim.
- Two panels called "Runs" counted rounds and phase executions; `runs_today = 6` could be one round.

### The dashboard can act now, on the path work already takes
- A command is a SUSPENDED FLOW STEP, so nothing new reaches the host: the browser POSTs to Caddy,
  Caddy rewrites to one literal Windmill path with a server-side token, conduct polls and answers.
- `rewrite` beats an allowlist - the client's path is DISCARDED. Proved with requests; `caddy
  validate` passes a guard that protects nothing, and a bare `/api/control` does not match.
- `config.py` is read at import and a restart REAPS A LIVE PHASE, so the switch is a row read every
  cycle. Absent is not `off`, an unknown action is refused, and a hold dies at CONDUCT_TIMEOUT.
- A restart cancels BEFORE it starts, or it is two rounds on one worktree.
- `conduct` is never a `to` was prose and is now `NEVER_A_DESTINATION`, asserted and proved to fire.

### The gate rewrites the tree it is measuring, and the loop for that was unreachable
- `make check` runs `format` and `lint` BEFORE everything that reads, so the tested tree is the
  dirty one and committing it satisfies the assertion. A protected path and 2 MB are still refusals.
- **`_review_step`'s "the base passes it, so the change broke it" could never print**: judge_base
  refuses in exactly that case, so a red gate that was the change's fault never reached the review.
- A REPAIR keeps the plan and re-runs dev and the gate; it must count itself, because `chain_open`
  counts from inside the planning phase a repair skips. `MAX_ATTEMPTS` 2 -> 3.
- The branch is pushed at the end of dev, so a refused round now leaves one on GitHub for ever.
- `run.error` and `run.branch`: neither `report` nor `chain` is a log, both hold one row.

### Two dashboard regressions the fixtures could not see, and four properties that never existed
- `opened_at` was never emitted, so every row read "opened never"; `closed_why` was read only while
  the round was open, so it was null on every round that had stopped.
- `attempts !== null` does not catch `undefined`, and the collector and the bundle deploy
  separately. `--ink*`/`--t-micro` are in no stylesheet, so those declarations did nothing.

### One SIGTERM, three defects, and five rounds that produced nothing
- conduct's phase wait read no stop flag, so systemd's default 90s stop timeout expired while a
  phase ran and **core-dumped conduct mid-phase**. The fix is an interruptible wait, never a longer
  timeout - that would hang every deploy for up to ninety minutes.
- **A reaped worktree left its round claiming the work still existed**, and `_failed_flow`'s three
  guards never ask whether the tree exists - so a resume skipped the plan and failed in zero seconds
  twice. Closing the round is the fix, not clearing `done`; every outbound call the reconciler makes
  is wrapped on its own, or a Windmill outage abandons the rest of the sweep.
- **$15.00 was binding on the upper half of its own distribution** - four dev runs at $4.88, $10.93,
  $14.63 and $15.11. Running out is now repairable and breaking is not, keyed on the result event's
  SUBTYPE and never on the sentence; the log is parsed once for both answers.
- An `EmptyTree` cannot tell its two causes apart and must not assert either. A failed round parks
  its task where intake cannot reach it, by design, and only a person can move it back.


### The command arrived, and the receipt could not be read
- **Windmill's run endpoint answers `201 text/plain`**, 36 bytes of bare job id: `res.ok` is true for
  a 201 and the sign-in sniff knows only `text/html`, so it walked past both guards into
  `JSON.parse`. The comment naming the hazard was one line above the call that ignored it, and
  conduct had already hit and handled the same thing.
- **Proving a route with curl does not prove the client** - no fixture reached `src/api/`, so the
  browser's read of the response had never run. Every other layer said yes and the button said
  `failed`, which invites a second press of a command already carried out.
- A chip that never clears `asked` stops naming its own action once the label flips under it.


### The loop was inside a phase, and every signal said it was fine
- **conduct's poll loop is single-threaded**: `cycle` takes ONE snapshot of suspended jobs and then
  blocks in the dispatch, so a disarm posted eight minutes into a dev phase was not in the list at
  all and landed **33m 47s** later. Nothing escaped - conduct cannot take new work mid-phase - so it
  was latency, not loss.
- **`_await_phase` refreshes the heartbeat every 15s while the loop is fully blocked**, so
  `last_ok_at` read two seconds old after nineteen minutes of not polling. No check could fire.
  `agents.control_lag` is the one that can, and `v2_job.runnable_path` is what makes it possible -
  `approvals_pending`'s "the SQL cannot separate them" is false for the control flow.
- **60s is `POLL_SEC`, the sleep BETWEEN cycles, not the length of one** - six places said "within a
  minute". A control step was also answered INSIDE the dispatch loop, behind both of its early
  returns, so it could be starved on an ordering nothing sorted.
- **A remembered ask is cleared by derivation, never a timer**, and `control.json` is a cadence fix
  rather than a content one: the fast document is a PRECEDENCE over `fleet.json`, and only when its
  own source answered.

### The card was in the database all along, and the lock that had to go
- The board showed the PHONE copy cut to 240 characters; the card a person approves is 7,568 bytes
  and was already in `report.body` and `dispatch.payload`. Reading it needed no conduct change.
- `user_auth_required` was spent so the dashboard could answer, so the `conduct_` prefix is now the
  ONLY lock - proved to fail before being trusted. The approve flow carries its mirror, answering
  `publish_pr` and nothing else, or a browser could forge a verification result.
- **A suspended job FROZE the old suspend config**, so a flow change reaches the next round and not
  the one already waiting - measured on the redeploy itself.

### A transcript that can be served, and the drop that makes the redaction affordable
- **Drop tool results first, redact second**: `DOCKER_VOLUME_CACHE` is 3,920 hits raw and 17 in what
  survives, so the strict pass costs nothing. No credential was in any of the 73 logs.
- An unreadable `.env` SKIPS the render: a redactor built from an empty environment looks exactly
  like one that found nothing to redact. `agents.round_detail` greps the output, names the variable
  and never the value, and was proved to fail on a planted token.
- **A log must not be claimed twice and the match needs a ceiling**, or a reader is shown somebody
  else's transcript. `run.log` is what makes the join possible; the filename fails three ways.
- The collector deletes for the first time, `--print` had to be taught to a source that writes, and
  `phaseClock` read the first running run in the document rather than the row's own.

### The comment style this repository is written in is invalid in the file that needed it most
- An XML comment may not contain two dashes in a row, and both halves of the house style do: the
  `-----` rules, and every custom property a comment would cite. librsvg calls the result `unable to
  read image data`, which reads as a corrupt file rather than a comment.
- `favicon.svg` therefore hardcodes a hex that no `git grep` for the token will find, which is why it
  and `tokens.css` name each other explicitly.

### An icon that renders perfectly and ships blurred
- `magick` rasterises an SVG at its INTRINSIC size and enlarges, so a 32px source written to a 512px
  PNG exits 0, has the right dimensions and is soft. `-density` is the fix.
- Two SVG renderers ship in one binary; MSVG does not draw round caps faithfully, so a host without
  librsvg cuts a different icon from the same source, silently.

### A directory added to an app does not reach its image
- `apps/dashboard/Dockerfile`'s `COPY` list is exhaustive, so a new `public/` needs its own line.
  Without it the build succeeds, `vue-tsc` passes, the container reports healthy and the assets are
  simply absent.
- A local `npm run build` proves nothing about this: the check has to run inside the built image.

### A number in one file that only means anything because of a number in another
- `fitRole`'s 5.9 was Azeret Mono's advance at 9.5px, hardcoded in `graph.ts`; moving the type scale
  invalidated it silently and the label overflowed the box the function exists to fit it to. The
  node NAME was never fitted at all and had only ever been short enough.
- Both constants are named for their token now, and both were measured in the browser.

### A fixture whose clock moves is a fixture with no stable identity
- A round's key IS its start time, so a per-request `Date.now()` handed out a different key every
  second and every deep link landed on "not on the board".
- Clicking a row always worked, because the row and the lookup read the same document - so it could
  only show on a hand-typed URL or a reload.

### Three ways a shared class or a shared box was not shared at all
- `white-space: nowrap` on a chip defeats `table-layout: fixed`: the cell can only clip if something
  inside it can shrink, and one branch name gave the page a horizontal scrollbar.
- A page's toolbar text borrowed the class its panel footnotes use, so `read only` teleported into
  the shell header carrying a border. Three other pages define the same name differently.
- Everything in the shell header was shrinkable, so 13px type compressed the MARK and wrapped the OS
  line rather than the toolbar. The nav is `flex: none`; the toolbar is the half that clips.

### The header was the horizontal scrollbar, and touch is where it could not be seen
- `.left` is `flex: none` at ~583px, so a 375px screen had a 649px document BEFORE any page
  contributed - and overlay scrollbars made it silent on exactly the devices that had it.
- The clip hiding it ate the wrong end: a flex-end overflow accumulates on the START edge, so the
  verdict lost its status light first. `overflow-x: hidden` on `body` is refused for the same
  reason the check exists.
- The drawer's rung is 900 because the header needs 776px empty. Written at 640 and the tablet
  viewport named 44px on all nine routes - true all along, eaten by the clip.

### Two folds that got worse as the screen got smaller, and one that never had a floor
- Two media queries flip a column to a ROW when it can no longer sit beside its sibling, and stay a
  row at 375. The rule is not wrong; it has no floor. `.bottom` stopped at two columns.
- `HomePage` had no breakpoint at all, and `/` redirects to it.

### Three ways a phone lost information rather than losing width
- A folded cell must sit OUTSIDE any clamped element, or the id spends one of the message's lines.
- `StatePill` was the one chip-shaped element with no `max-width`.
- A column sized by arithmetic ellipsed anyway and `scrollWidth` agreed it fitted: the pill is a
  flex item that had been squeezed to exactly its share, and the ellipsis fired on the fraction.

### A drawer that opened perfectly for a mouse and not at all for a keyboard
- A function `ref` on a `RouterLink` is handed the COMPONENT INSTANCE, so `.focus()` throws - inside
  a watcher, where nothing shows it. `shoot.mjs`'s `pageerror` line is why it was found at all.
- `--z-scrim` and `--z-overlay` were declared for "a modal, a drawer" and had no consumer.

### The intake check's premise moved the day the fleet could run for two days
- `agents.intake` warned on "a very long round OR a stopped pass" and said both were worth a
  sentence - true while a round was an hour, false once an override lets the fleet run for two days.
- The marker's `phase_in_flight` is the CAUSE of the skipped look, not a second opinion. Busy is a
  note; stale with nothing running is still the warn. `agents.phase_stuck` covers a phase that
  never ends, so no blind spot.
- **`phase_in_flight` was only the FIRST of two busy signals.** A round waiting on a person ages the
  stamp past an hour with no phase running, which is the ordinary end of every round the gate sends
  to a human. The suspended-step count is hoisted from `agents.approvals_pending` rather than asked
  twice; unreadable is a note, not the warn.

### A permanent FAIL on a value this repository publishes in git
- `secrets.rendered_documents` treated every `.env` value of 12+ characters as a credential, so
  `AGENTS_REPO_SLUG` failed it for ever - while `.env.sample` publishes it under "NOT A SECRET".
- Redacting was the wrong fix: the slug is in every PR URL the board links to. The exemption is
  DERIVED - a value `.env.sample` carries identically is already on a public remote - so no second
  list. Proved against a planted token, an empty-placeholder DOMAIN and a prefix-only near-match.

### A stalled download is silent, blocking, and nothing could clear it
- Ten episodes at "no connections" for 225-243h, each blocking every alternative release with
  "already meets cutoff". `search-missing.py` names them and never acts, because clearing DELETES a
  partial - right for a timer, and it left no way to act at all. `bin/clear-stalled.py` is the
  person-shaped half.
- `trackedDownloadStatus` was `ok` on all ten; the download client's MESSAGE is what named them.
- `blocklist=true` is the flag the job does not work without, or the next search re-grabs the same
  dead release. `%.0f%%` drew 99.8% as "100%", which reads as a completed file awaiting import.

### The gate that reserved two days of headroom for nobody
- `QUOTA_HOLD_AT = allowed_warning` is right and its premise - that the headroom is being left for a
  human - is false on a weekend. There was no way to say so: a bare literal, and `--force` bypasses
  only the intake half.
- A `quota:account` control row whose value is a STAMP, safe because `control_flag` defers on a
  value it does not define. The expiry is DERIVED from the window's own `resets_at`, so it cannot be
  left on; `rejected` still holds, which is the floor that makes lifting the warning defensible.
- An unparseable value and a passed stamp both read as "the default is in force". Failing open would
  be a hold nobody could restore.

### A check that would have paged the phone about a fleet that was running
- `agents.quota_headroom`'s warn says "the fleet is holding, which is what it is meant to do", and
  `AgentCheckWarning` pages on any `agents.*` warn after 30m. The fourth arm is a NOTE - silent -
  because deliberately not holding is not a fault either.
- `AgentQuotaRejected`'s INFERENCE inverts and its expression must not: the description points at
  the check rather than deciding it. Two sentences in `docs/observability.md` were already false.

### The counted sentence moved, in the order its own comment demands
- `marker.KEYS` is asserted against a set lifted from the READERS in the other repo, and the key must
  be added there LAST - it failed until the readers existed, which is what it is for.
- "five checks and fourteen series" lives in two files and has been wrong in both at once. Fifteen.
- `_fleet_control` silently drops any control name it does not route, which is why `restart:*` has
  never reached the board.

### `idle` drew the encoding that means "in progress, ratio unknown"
- A bare `ProgressBar` track while nothing runs. The contract was right and the CALL SITE was wrong;
  the bar renders only in flight, and the sub-line says which nothing it is.
- The band was labelled `Fleet` directly under a sub-nav whose other segment is `Fleet`.
- `/ci`'s lane rack had the identical call site, found the same day only because that page got the
  same treatment. Fixing one instance of a call-site defect is not evidence about the others.

### The fixture gave every round a distinct id and the live board gives them all one
- The task chip fell back to the WORKTREE ID, which names a lane, and a worktree is reused - so ten
  of eleven live rounds opened with the identical chip, above the one line that told them apart.
- The same string was the `v-for` key and the tooltip id. Vue does not warn, and a list that never
  reorders renders correctly anyway.
- Every fixture round has a distinct worktree id and the live board has one. No screenshot at any
  viewport could have shown either.

### A class on a component is not a class on the element you meant
- `class="fold3"` on a `ChipLink` lands on its root, where the component's own `.chip` is one class
  more specific - so the fold never hid and the wide board printed the branch twice.
- An EMPTY wrapper is still a flex item and still costs a gap; `display: contents` inside the rung
  only, or it outranks the `display: none` that has to win above it.

### A column priced at 48% of the table for one word, and the worst width was a laptop
- The task column's narrowest reading was 104px at a 1000px WINDOW, not on a phone: six columns of
  814px fixed width, with nothing on the ladder between 1180 and 900. A `.p4` tier on the 1180 rung.
- Dropping columns at 900 left 590px fixed, so an 834px tablet gave the flexible column 162px; Time
  leaves there too. The state column was 156px of 328 at 640, about 70px of it empty.
- Both pill measurements were right ABOUT THE PILL; neither asked whether the COLUMN was worth it.
- A header row over one column names nothing.

### Packed-left wrapping is a layout until the row runs out
- The header's three conditions hold one line from 1360 to 760 and break 2 + 1 at 640 - two unequal
  columns and three labels that no longer align. Below 640 the label moves left of its value.
- `max-content` through a `subgrid`, with a measured 82px literal behind it, because a lone literal
  is the failure `fitRole` already paid for.

### A browser under the C locale keeps only the names it could have guessed
- **`LANG` unset made the gate red on every round for five days.** Chromium cannot decode an RFC
  5987 `filename*` under the C locale and answers its own default, `download` - and a correctly
  built header is the case that LOSES, because a client understanding both parameters must prefer
  the starred one over the ASCII fallback beside it. Every other runner here already set it.
- **`download` is also upskald's own empty-fold fallback**, so the log could not say which end lost
  the name; the trace does not capture download responses, and a page-scoped CDP session sees
  nothing because the anchor is `target="_blank"`. Fourteen lines of server settled it.
- It failed on the BASE too, so `judge_base` never blamed the change - and autopublish, whose first
  clause is a gate that PASSED, was armed on 2026-08-25 and could never fire.
- The datastore drift beside it: `redis:7-alpine` against the pull request's Valkey 8.

### The card named a step the flow had not reached, and two of its paths never do
- An approval was sent when the GATE passed, five modules early - and `retry` and `publish_auto`
  both STOP the flow before any human gate, so on both paths `publish_pr` never suspends. Task
  1271's card was unanswerable for its whole life, both ways in one morning.
- It also contradicted `publish: nobody will be asked`, logged one second earlier.
  `NOTICE_ARMING_SEC` measured the gap and misread which one it was.
- The phone, the board and the approve button all read the one notice row, so opening it from the
  suspended set fixes three readers at once - and the card is 5-20 minutes later on purpose.

### Two signal deaths, graded against each other as gate verdicts
- The nightly agents-update restarted conduct mid-gate. `-9` and `-15` were parsed for `make`
  targets, compared, carded, spent a repair round, and the `-15` was CACHED for seven days against
  the live base and image. Both call sites had `_interrupted` in hand and discarded it.
- A negative code is a signal and `make` cannot produce one, so the sign is the structural half and
  the flag is the other. The refusal to record lives in `state.set_base_gate`, not at the caller.
- The timer is deliberately untouched: classifying the kill covers every restart, not just that one.

### A lease that named another branch, and the re-plan that minted it
- `--force-with-lease` names a ref AND a sha, and only the sha was chosen - so a re-planned round
  leased round 1's head on round 1's branch while pushing to a new one. `(stale info)`, three
  attempts, and the message names neither branch.
- A round keeps the branch it started with now, keyed on the report's own `odoo_task` and never
  parsed out of the name. A test fake and a fixture both had to be corrected to see any of it.
- Four `worktree` rows named directories that were gone, which MASKS `agents.worktree_orphans`.
- A round a LATER one carried was drawn amber as "not published", asking for attention nobody owed.
  `superseded` is the third outcome; `unknown` outranks it, because a shrug is not a claim.

### The fleet was down for 68 minutes and nothing anywhere was failed
- **An ordering cycle, and systemd breaks one by DELETING a job** - conduct's, on the 2026-08-30
  boot. `After=default.target` on the secret unit, `Before=` conduct, conduct `WantedBy=` the same
  target. Every container healthy, no failed unit, and `ConditionResult=no` on a unit that declares
  no condition.
- **Only reachable at boot**, so it survived a week: committed at 08:00Z, the running boot had begun
  at 05:08Z, and the next boot was the Sunday window seven days later.
- `systemd-analyze verify` is SILENT on it - a cycle belongs to the job transaction, not the unit
  file - so no lint leg can catch it, and none was added pretending to.

### The test suite was a client of the live control plane
- `unittest discover` on the server rewrote all four flows and answered a live suspended step out of
  an empty temp database, killing a dev phase 29m36s in. Inert on a workstation for one reason: no
  `.env` there. `reconcile.run` - real worktrees, real scratch - was the worse half.
- **`discover -s tests` does not import `tests/__init__.py`**, so adding the package and assuming it
  ran is the same mistake; an explicit `import tests` per file is what installs it. The refusal must
  be a `BaseException` or `except Exception` swallows it and the run goes green.

### A failed verification erased what conduct had pushed
- `run_verify` rewrites the one-row-per-worktree report in a `finally`, so a gate that raised before
  its own push wiped the dev phase's branch and sha. The next round pushed plain:
  `(non-fast-forward)`, twice, $25.02, no pull request. `(stale info)` is the other sentence.
- The pair lives on the append-only run log now. `run.branch` had been WRITE-ONLY since it was
  added, so the durable copy always existed; the verification's row is under `<wt>-verify`, and
  `run_ship` recorded its squash nowhere at all.

### The board drew a pending approval as "stopped", and the host check was right
- conduct closes the round at the publish path while the flow is still suspended, so a closed round
  matched no notice and drew red for 26 hours - with the approve buttons suppressed. True of every
  approval ever. `agents.approvals_pending` and `agents.intake` were both correct throughout.
- **A round's dispatch rows cannot supply its job id**: conduct writes the dispatch one second
  before the run row it opens, so the last one in any window belongs to the NEXT round.
  `publication.job_id` is exact and was already joined. `waiting_on: "person"` is now independent of
  `closed_at`; `"conduct"` and `moving` are deliberately not.

### A stopped round had no way back, and four things stood between it and one
- `roundControls` offered nothing on a closed round, so the row somebody most wants to act on was
  the one with nothing to press. Recovery was moving the task in Odoo by hand and running conduct
  over ssh; five tasks needed exactly that after one bad day.
- **A control target names a LANE and not a round.** `chain` holds one row against eleven rounds, so
  the four round actions carry `odoo_task` and refuse when it disagrees - `chain_open`'s own
  discriminator re-asked - and the board offers only `latest_on_worktree`.
- **A resume cannot go through `chain_open`**: it is INSERT OR REPLACE, so re-opening returns `done`
  and `head` NULL and the resume skips nothing. `chain_reopen` keeps them, and `resumed_at` too.
- **The board measured conduct's restart floor against the round's start**, while conduct debounces
  on the `restart:<worktree>` row - which reached no reader at all, so the board was answering a
  different question rather than getting this one wrong.
- `cancel` refusing a closed round was true of the FLOW and false of the worktree, the task and the
  pull request. The tree is only removed when no live lease holds it, and the payload says which.
- `odoo.move` still may not write `Pending`; `odoo.requeue` may, from one caller a person presses.
- **Closing a pull request happens in Windmill**, because a deploy key has no REST surface - which
  is what makes "conduct cannot publish on its own" structural. conduct names the number.

### Four ways a round's own page said less than the host had recorded
- The card is markdown and was a `<pre>`; the verdict is JSON and was a `<pre>`; a transcript was a
  `kind` label and its payload as itself. No `v-html` on a path model output takes, and the link
  filter is an allowlist rather than a `javascript:` denylist.
- An answer outside its schema is kept VERBATIM, and a key this bundle has never heard of is still
  drawn: the schemas move in another repository. The `result` event was drawn nowhere at all.

### A filter that hid everything, and the rail that drew five of six steps
- The board's first filter called every closed state but `stopped` finished, which hides `in review`
  - a pull request waiting on a person. Measured live: **19 rounds, the only one on the current lane
  in review**, so the page drew an empty table under `show 19 finished`. `isSettled` had the rule one
  function away: closed AND merged, because hiding requires positive evidence.
- Superseded and a stopped round that is not its lane's current one are the two exceptions, and
  neither contradicts it: one is on the board under the round that carried it, the other is
  unreachable. No fixture could have caught this - every fixture round has its own worktree.
- **conduct runs five phases and a change takes six.** `merge` is added in `roundSteps` and never in
  the collector, done only on positive evidence, and the phase word is dropped once conduct's five
  are behind it - `ship 5/6` reads as a phase in flight and `awaiting merge` is false on a round
  that was declined. `roundProgress` went with the bar it fed.

### A class on a component lands on its root, and so does the component's own
- `class="rail"` on `<PhaseSteps>` matched the component's OWN `.rail`, made its root a flex
  container and collapsed the rail to 142px of 620. The mirror of the fold-class trap already here.
- `base.css` resets `list-style` on every list, so a rendered card's bullets are an indent until
  asked for back. And equal columns are not equal segments: the first node needs its own rule.

### The window came back and one reader of three never heard
- The quota status describes ONE model call and carries its own `resets_at`. `agents.quota_headroom`
  clears on it and `AgentQuotaRejected` will not fire past it; `quotaTone` read the status ALONE, so
  a 2026-08-30 reading drew amber all through the next day on a fleet that was dispatching - and it
  could not self-correct, because only a phase rewrites the status and the fleet was holding at
  `REVIEW_CAP`. Both halves were already on the page and nothing put them together.
- `quotaSub` captioned that same window "no window recorded" while its reset time sat in the tooltip
  one line down, and the derivation was a computed inside a `.vue` file, which smoke cannot reach.

### A class with no floor, and the button that filled it
- `_control_cancel` PATCHes the pull request shut, so every cancelled round joined `pr closed` -
  on the board, offering nothing, for ever. `closed` is an ANSWER where `unknown` is the absence of
  one, and `not published` stays visible because a seven-day timeout is a miss nobody chose.
- No fixture had ever carried `pr_state: "closed"`. The two live rounds reading `published` were
  #252 and #250 all along; the collector's own comment named #249, which has no publication row.

### The fleet stopped for seven days and the reason was bookkeeping
- `review_count()` counts the Odoo Review STAGE and a merged pull request does not leave it, so
  `REVIEW_CAP` held the fleet on three tasks, one of which had merged six days earlier. Every
  signal was correct; nothing correlates "in Review" with "its pull request landed".

### The fleet page named the wrong repository, and the number was right either way
- The `checkout` tile said `/var/home-server` and `agents.checkout_drift` measures `/var/agents` -
  conduct's own code. Only the caption was wrong, so no fixture could see it.
- Two plausible ids do not exist: it is `mirror_fresh` and `checkout_drift`, never `mirror_age` or
  `checkout_clean`. smoke.mjs now asserts every id against `bin/verify-host.sh`.
- The containment tone was hand-rolled and mapped `fail` to amber; `checkTone()` was already right.
  **The same ternary was on `/ci`**, which is the page `CiContainmentLost` sends somebody to, for
  too, found hours later only because that page got the same treatment - this entry recorded the
  defect and not the search.

### A reducer hid a defect in the thing it reduced
- A fixture ramp fell off a cliff at every window's right edge, and a `max` over the UTC day masked
  it for as long as that was the only consumer. Drawing the raw series is what exposed it; a reducer
  is not a check on its own input.
- The headline and the lane's own reading of one series disagreed on screen the whole time, because
  one is an instant query and the other a range. Nothing here compares two consumers of one metric.

### The battery renamed a fact, and the fixture hid that nobody listened
- The page read `staged_version`; `bin/verify-host.sh` emits `next_version` and its own comment names
  the reader that wanted it. The staged-update chip was dead on the live host for as long as it
  existed - and perfect in every screenshot, because the fixture was written from the page.
- **A fixture derived from its consumer cannot contradict the consumer.** The drift check is the fix,
  and it failed on exactly that key the moment it was written. The backup keys are built by
  concatenation, so the extraction matches a prefix - leg 9's trap, again.

### Absence read as health in one function and as a failure in the next
- `fsTone` drew an unmeasurable mount TEAL; `smartLine` drew a drive with no health series RED,
  "SMART reports the drive as failing". `backupTone` sat between them with the right answer.
- Three functions, one question, two wrong answers, none reachable by a test: `/system` was the last
  page with every decision still a computed in a `.vue` file. No fixture carried either state.

### The same hardcoded hue, one page over, the day after it was fixed
- Both pressure lanes carried `tone: "warn"` as a literal, so they were amber at every value. That is
  `LANE_TONES` on `/ci`, and that entry already says fixing one call-site instance is not evidence
  about the others. A saturated encoder is not a fault; a stalled CPU is.
- Four `SYSTEM.*` queries had no consumer. `load1` catches what `cpuBusy` cannot, and the SMART line
  never read the one counter an NVMe uses.

### A measured column width is inert the moment its header is hidden
- With `thead` gone at 640 the widths come from the first BODY row and the remainder splits evenly.
  On a phone the pressure rack had lost its Reading column outright - the point of the band.
- Three tables do not fit in one band; the rule is to give one its own, not to squeeze all three. A
  metric-per-row grid with a column per card is a table drawn sideways - the record is a card.

### Four charts on one window, one cursor, and four different axes
- Every axis parameter was a literal per call site - heights 104/104/88/88, ticks 5/4/3/3 - so a
  time under one chart was above nothing on the one beside it. `/ci` draws the same band at one
  height with no override. **`Band.stretch` is row-scoped**, so it was hiding 70px of mismatch rather
  than the "few tens of pixels" its own docblock allows.
- **`.x-tick:nth-child(even)` promised it "leaves first and last" and that held only for an ODD
  count**: with four ticks the 4th is hidden and the 4th IS the last. Two call sites passed 4 and
  lost their right-hand anchor on a phone and nowhere else.

### The axis was printed on the page background, at every width, for as long as it existed
- **`Y_GUTTER` was 46px under a comment claiming "a label like `14.2 GB` still fits".** It is 49px,
  and `16.0 MB/s` is 63 - so the disk chart's axis sat 6px past the panel's own left edge on a
  desktop and 18px on a phone. Sized from the widest string any format can produce now. It cannot be
  `auto`: the lanes share one x-mapping. Coarsening the axis was not available - it shares ONE
  `format` with the readout and the legend, deliberately.
- **A rule is not a label**: the mirror's zero tick was filtered out because "the zero rule labels
  itself", leaving two identical magnitudes with no anchor. The label is kept and the duplicate RULE
  is suppressed instead. And a stack's gridlines were emitted BEFORE the bands, so four y labels
  pointed at nothing - a line cannot cover a hairline the way a fill does.

### A round number is the numeric spelling of a fixture that cannot contradict its consumer
- **A fixed ceiling no tick lands on had no label** and its data was welded to that unnamed edge:
  MemTotal 15.46 GiB against a 4 GiB ladder. Invisible because the fixture's `MEM_TOTAL` was
  `16 * GB`, which lands exactly on it. Same family as `staged_version`, in a different type.
- **A shared cursor only a keyboard could strand.** `pointerleave` is the only thing that clears it,
  and reaching the sub-nav with a mouse moves the pointer off the chart on the way; a keyboard
  navigation does not. Reachable only because /system is three routes now.

### /system became three views, and the alerts came up
- 1,553 lines answering three questions, so an alert was band six of seven. `/system/health`,
  `/system/load`, `/system/storage`, alerts second on the one `/system` lands on. Second nested
  record; the name stays on the default child. Health asks for nine instants and NO ranges, so it has
  no cursor - and `system.ts` did not change to allow that, which is the return on the extraction.
- **Three sibling views cannot all open on the same word**, and the `storage` condition is labelled
  `disk` under a sub-nav whose third segment is Storage. The id does not move with the label.


### The file that records every boot was rewritten by one of its writers on every boot
- `record()` preserved `red_boot_at` and destroyed the other twelve keys, so `reboot.last_applied`
  and `red_boot_csum` had both been dead since the file existed, green throughout. Every writer owns
  its own keys and must `grep -vE` them out rather than rewrite the file.

### A check that counted deployments and called the count cover
- `greenboot.armed` called `depl_count >= 2` cover, but a STAGED deployment writes no `/boot` entry,
  so `[staged, booted]` - six days a week - had one entry and nothing to fall back to. Count entries,
  not deployments. The one-entry state is a note: the fallback arrives with the deployment that
  creates the risk.

### The unattended reboot had no "after", and that was the whole deadlock
- `reboot-host.sh` ends in `cleanup -r`; `reboot-when-staged.sh` reboots and the process that would
  do it dies with the machine. So every unattended reboot left two `/boot` slots spent and the next
  Sunday refused for ever. `bin/reclaim-boot-slot.sh` is the missing step, on a timer.
- `ostree admin undeploy` takes the staged deployment too (`-2`), so that is `write_deployments` and
  not a `cleanup -r` quirk; re-staging is 22s from the local repo and mints a NEW layered checksum
  for the same digest; an ostree ref on the outgoing commit survives the prune.
- `df` under-read `/boot` by 19.2 MiB to every gate at once - ext4's root reserve is excluded from
  Avail for root too. A boot slot cannot live on another disk: ostree has one bootfs, by karg.

### The board blinked one step through four of them, and the field it read was never a phase
- `chain.phase` is the flow's `phase` ARGUMENT - `"ship"` for every round - written once by
  `chain_open` and never updated. The collector preferred it over the run log, so the rail pulsed on
  `ship` through plan, dev, verify and review. It reads as a phase because it SPELLS one.
- A run row opens at the START of a phase, so counting it as done drew the phase in flight as
  finished, made `PhaseSteps`' `at` state unreachable and left `_fleet_eta` unable to subtract the
  running phase's own elapsed time. A KILLED run is still done - `abandon_runs` closes it.
- `_fleet_phase_started` asked for the folded worktree, so a running verification was invisible to
  the ETA. The browser's `phaseClock` had carried that clause all along.
- The fixture was RIGHT and that is why nothing caught it: the three readers were tested against
  `fixtures/fleet.ts` and the producer never was. `bin/lint-repo.sh` leg 10 is the comparison.

### The counter was drawn against a ceiling from a different universe
- `FLEET_MAX_ATTEMPTS` bounds a CHAIN and the collector counted a TASK's whole history, so task 1264
  - picked three separate times - read **"attempt 5 of 3"** on the round that shipped.
- conduct's own count was already on `dispatch.payload` for `conduct_plan`, keyed per flow job so the
  next round cannot overwrite it. Two joins: the plan phase's `log` path is exact, and the timestamp
  fallback is safe by CONSTRUCTION - the dispatch row is committed before the run row is opened.
- `skipped` excludes a repair or a resume; the floor is the previous RUN on the lane, not the
  previous round. The oldest group on a lane is a known open edge and the docstring says so.
- A GAP is now information: a repair costs an attempt and is no row, so 1254 reads 1 then 3.
  `_round_events`' "nothing records that an attempt was a repair" is no longer true.
- The fixture stated the contract again, including an `attempts: 0` no derivation can produce - but
  the 1601 pair's `[1, 2]` is RIGHT, because the open round reads the live counter that counts
  repairs. `FLEET_MAX_ATTEMPTS` finally has the check its own comment asked for, and five prose
  copies of "of 2" had drifted the same way the constant did.

### The page that answers "is anything down" could not draw a service that was down
- **`podman ps` lists RUNNING containers**, so the Services rack was built from series that exist
  only for a container that is up: `container_running` is 1 on all 28 rows and can be nothing else,
  and a service that stopped VANISHED from the rack rather than turning red. `source_units`
  enumerates the quadlet generator directory for exactly this reason and no page had ever read it.
- The RESTARTS column read podman's counter, which a quadlet resets on every restart - it read 0
  through all 6,224 of Pocket ID's - and the memory rule's `restarts > 0` clause read it too, so
  that arm had never fired. `pod {{ row.pod }}` was dead code the docs had already named.
- Two CSS ordering defects no screenshot shows: the global `.dim` means STALE and ADDS to a scoped
  one, and tone classes above the table rules lose to `.num` and `.areading` at equal specificity.
- `arr_health_issues` and `arr_queue_errors` had no consumer anywhere; an *arr with a dead indexer is
  healthy by every container-level signal. The down indexers are named now, not counted.

### The drawing of the segmentation asserted in words what nothing measured
- **`all isolate=true` was static text in the bundle** and no check read `isolate` on a stack
  segment - both `runner_isolation` checks read it only on the ephemeral networks. The collector
  already had ports, membership and the isolate flag in hand from calls it makes anyway.
- Membership inferred from a 5m rate is blind to a restart, and `isolate` reads EMPTY rather than
  `false` - so only a segment `stacks/` declares may be graded on it.
- **A stopped container drew grey a day after the identical fix on `/services`**, and the `torrent`
  box was dead on the host and healthy in dev because the fixture joined on the same wrong name.
- **The traffic animation had never run once**: `animation-duration` was set and `animation-name`
  never was, and the only `.flow` rule in the app was the one turning it off. Unfindable by
  screenshot by construction.

### The rule that cried wolf carried the argument against crying wolf in its own docblock
- `memoryTone` ended `if (thrashing) return "warn"` on `refault > 0` - a floor of ZERO on a rate - so
  a mean of 9 of 27 containers read "memory starved" at any instant and 25 of 27 at the peak, on a
  host whose worst working set was 58% of its watermark with no OOM kill anywhere. The nineteen
  lines of docblock above it argue against exactly that, and the `ratio >= 0.98` arm they were
  written for cannot fire here at all.
- **Refault is ordinary file I/O and is BLIND to the shape that matters**: eight of the nine
  containers it selected had reclaimed nothing themselves, and a tmpfs-pinned cgroup - the one
  incident this host has had - refaults no file pages at all, because there is no cache left to
  evict. PSI was published as "the arbiter", for all 28 containers, and read by nothing.
- Floors are the fleet's own 30 days: worst window 1.2%, so warn at 4x and fail at 8x, and the new
  expression selects nothing at every sample across that window. `some` and `full` are two signals -
  they diverged 1,707 times, by up to 2,837x.
- **Absence read as health** (a gauge resolves before its own rate does), the fixture hardcoded
  refault to 0 for 26 of 27 rows AND smoke restated the same literal, `MEM_HIGH` had drifted from
  `stacks/` under a docblock claiming it matched, and correcting it exposed a flat 64 MiB working set
  putting one row at a ratio of exactly 1.000. Nothing paged on a container OOM kill either.

### The band that was the page, and the click that had nowhere left to land
- Height forced these two splits, not length: 803 and 957 lines, both under the 1,476-1,553 that
  forced the others, but the drawing was taller than /network's other four bands together and the
  rack than /services' other three. Five views, and four of the seven tabs are sections now.
- **`/network` and `/services` must be REDIRECTS**: `SubNav` matches `router-link-active` and not
  the exact class, so a segment pointing at `/network` stays lit on `/network/map`.
- **Splitting a drawing from the tables it filtered changes what a click MEANS** - it navigates now,
  and the map holds no focus of its own. **A hash scrolls nothing until a router is asked**, and
  this one had no `scrollBehavior` at all.
- **A split is the pressure that mints a second reading of one series**, which /services' own
  docblock had already named - so the rack poll is a composable, and `activity: false` is what keeps
  the health view at no range query and the `WindowPicker` on the rack view alone.
- A band may not repeat its own tab: `Every service` and `What they report`, third and fourth
  instances of the Fleet-under-Fleet correction. Three of the five views have no lead deliberately,
  so `network.ts` and `services.ts` did not change and every `smoke.mjs` assertion is the regression
  test for the move.

### A major version arrived through `:latest` and only the callers broke
- Jellyfin 10.11 -> **12.0.0** overnight; `X-Emby-Token:` and `?api_key=` both **401**, and
  `Authorization: MediaBrowser Token=<key>` is what is left. Every response SHAPE is unchanged, so
  it was auth only - and the container started healthy, so the rollback had nothing to act on.
- **The escaping that looks right is the one that breaks it**: curl's `-K` config does not unescape
  `\"`, so a quoted token is sent truncated and 401s. Unquoted is the only spelling safe through
  all four transports at once.
- Two of the three collector sources GUARDED rather than raised, so `source_up` stayed 1 while their
  series simply stopped existing. The two playback gates then behaved exactly as designed, which is
  the whole cost: the Sunday reboot window starved and the nightly update stopped checking.

### An omitted sample is not an old one, and it silenced the alert written for it
- The collector OMITTED its success stamp on any failure, so one source of twenty-two made the
  series vanish - the banner said "has never reported" about a collector that had run two seconds
  earlier, and `MetricsCollectorStale` could not fire at all, because `time() - <absent>` is an
  empty vector. `write_marker` had carried it forward correctly the whole time.
- **Carry-forward alone would have been decorative**: a broken SLOW source is absent from `failed`
  on nine ticks in ten, so the stamp sawtooths back to fresh and no `for:` window holds. The verdict
  is sticky, the writes moved above the stamp, and `--print` no longer writes the marker.
- `home_server_collector_source_up` had never had a consumer. `MetricsCollectorStale` now reads
  `node_textfile_mtime_seconds`, because a thing cannot grade its own liveness.

### A guard that was right about the byte and wrong about the reason
- A non-ASCII city cost the whole slow tier 278 times in three days and was reported as "a title has
  reached a label". Folded at the call site and never in `Metrics.add()`, which would launder a real
  title through the guard that exists to catch it.

### The banner had two states for a thing with five
- `degraded` and `frozen` were one state and it reported the wrong one. `if up ... else` silently
  meant "everything else is the timestamp"; `PULSE_QUERY` was outside `ALL_QUERIES` so nothing could
  see the fixture drift; and no fixture carries `degraded` deliberately, so the state machine is a
  pure function `smoke.mjs` drives through all five.

### The two pages that never got the pass, and the pixel a pill ellipsed on
- `/home` and `/library` were the last content pages with no Band, no headline and no `.tbl`;
  Library used none of the four primitives. Both stay flat - the splits were forced by height.
- `c-state` at 118px ellipsed `downloading` on ONE pixel, and `no_subtitles` - the widest of the
  nine labels, and the state this host has most of - had never been rendered by any fixture.
- Five filter chips in a non-wrapping row put 91px of horizontal scroll on the document at 390,
  silent on touch. Panning is reserved for a grid that cannot shed a column.
- **Grey for a measured zero is absence-read-as-health facing the other way**: a host with nobody
  watching and nothing in flight drew its ORDINARY state in the encoding meaning "nobody asked".
- One filter behind three readings, because `ACTIVE_STATES` sat beside a `stateClass` that already
  answered it. `in flight` is the live states PLUS `queued`; `seeding` and `done` have landed.
- **The media disk had no tone at all** - Library did its own `used = total - free` with no ratio, so
  95% rendered exactly like 20% on a mount `/system/storage` grades two pages away. A stalled row
  also drew a bare ProgressBar track, which is the fourth call site to make that mistake.
- **Seven metric families were collected for four hundred days and never once asked for**, and no
  fixture had ever carried a `search`, `seeding` or `torrent` check either.
- A sub-line reading `2 errors, 2 stalled` under `3 files` invited an arithmetic that was wrong, and
  only the text `shoot.mjs` dumps could have caught it - every number was right on its own.
- **`subtitles_missing` is 1,109 and `subtitles_wanted_items` is 626 on one host** - files across
  languages against items wanting at least one - and a chart drew the first under a condition
  printing the second. Only the LIVE host could show it: a fixture has one number per series and
  cannot disagree with itself.
- **A `stacked` chart with no `yMax` is forbidden by MetricChart's own docblock**, and unpinned it
  welded to an unlabelled top edge - the memory chart's ceiling from the other direction. Only one
  of the four charts carried `x-axis`, and `Band.stretch` hid the height mismatch that caused.

### The shell's own height was a function of its pages, and the worst band was unsampled
- **`.bar` declared no height** - 28px of padding plus its tallest child - and one of the three
  children is `#toolbar`, which every route fills differently. Five routes rendered 63.19px and
  eight 61.14px; the header is not sticky above 900, so the whole page moved on navigation.
- **The 900-1180 band was 27px rather than 2, and `shoot.mjs` walked past it.** The toolbar is the
  only child that can give way, so the teleported TEXT wraps inside it - and at 901 it is 0px WIDE,
  so `/home` was 29px taller for content that was not on screen at all. **Three rungs make four
  BANDS**; the fixture viewports are 1360, 901, 834 and 390 now.
- `--bar-row: 35px` is a FLOOR on `.left` and `.toolbar` plus `white-space: nowrap` - the floor is
  in the CSS and the ceiling is in the harness, which carries no number. Below 900 that is a
  constant 109px against 88.4-107.2, named rather than implied.
- **`WindowPicker`'s `flex-wrap: wrap` could never fire** - `flex: none` one line below it - so its
  comment described the opposite of what happens: `7d` is clipped from ~1130 down.
- **A custom property nothing defines does nothing and looks like one that works.** `var(--fg-1)`
  fell back to `inherit` and landed on the right colour by accident; third of a family after
  `--ink*` and `--t-micro`, and `bin/lint-repo.sh` leg 12 grades it. Its first finding was a false
  one, in a comment, which is why it strips them.
- The same page was the eighth lead panel and the one that never got the shared recipe, and the
  sentence counting that recipe had already drifted in two directions at once.

### The copy an ordinary restore would use was the one copy nothing verified
- **`--repo local` names the WORKSTATION's third copy**, so two checks reported on restore
  verifications, both passed, and `/var/backups/home-server` - written nightly, read by any ordinary
  restore - had never been verified on a schedule. `core` has no `~/backups` at all.
- **`restic restore latest` picked among CHAINS**: `--latest 1` is per GROUP, the off-site repository
  holds three, and six of them predate the 2026-08-15 rename. The fixed `--host home-server` cannot
  discriminate, so the path is the only filter.
- The carry-forward's `[a-z]+` would have destroyed `server_offsite` nightly, under a comment
  anticipating a third kind; `RestoreNeverProven`'s alternation would have paged nobody; and
  `smoke.mjs`'s extractor had never seen a restore key, because a backslash is not whitespace.
- **No `check_timer_run` leg on purpose** - it hardcodes `bad`, and a failed restore verification must
  not block an OS security update. Two server kinds, two new markers, four ceilings; the workstation
  drill keeps its own key so an automated run cannot hold it green.

### Three things that only break where no unit ever looks
- **Sourcing `.env` under `set -u` ABORTS**: three values are bcrypt hashes, so the shell expands
  `$2`/`$1`/`$3` as positional parameters - `line 251: $2: unbound variable`, a line number in a
  generated file and no variable name. `EnvironmentFile=` sets the sentinel the block keys on, so the
  unit path never reads the file and cannot see it; `bin/backup-server.sh` claimed to be runnable by
  hand and had not been for months. Read the literal with `sed`, for only the keys used.
- **A pipeline's last stage writes NOTHING to the journal if it block-buffers.** Measured a stage at
  a time in a transient unit: `| cat` and `| head -10` arrive empty, `| sed`, `| stdbuf -o0 head` and
  a builtin `printf` arrive. So a FAIL named none of the files it had found, and the nightly backup's
  closing snapshot table had never once appeared. The fix is no child at the end, not `stdbuf`.
- **The backup declares `--exclude='*.lock'` and applied it to one staging path of four**, so
  upskald's coverage-ratchet write lock was in every snapshot. Found by the restore verification
  eleven minutes after it first ran, which is what that check is for.
- **A second `cleanup()` further down the file silently un-did the first**, so a password directory
  survived every SUCCESSFUL run while the failing paths cleaned up correctly. Bash keeps one
  definition per name and one EXIT trap, and neither redefinition warns.

### Four ceilings that each fitted and did not fit together
- `/var` went 47.4 -> 146.4 GiB in 25 days and the only instrument was one number that cannot say
  why. The artifact store, three lanes, the TSDB and the journal committed more than the free space
  between them while every check read green, because each was inside its OWN limit.
- The sweep priced 30 days at 2.5 MB/run; the measured mean is **506 MB**, and the store had never
  once reached steady state, so "swept 0 runs" was correct and told nobody anything.
- `bin/storage-census.sh` sums to `df` by construction, so a consumer nobody added grows the
  unaccounted band rather than silently making every share wrong.

### The lesson about `du` was half a lesson
- `podman unshare du` is right for a subuid tree and a **78% over-read on the graph root**, where it
  walks into each running container's `merged` and counts its rootfs twice. `-x` is the fix.
- `podman system df`'s Images "reclaimable" is the auto-update rollback, not free space.

### A quadlet does not leak volumes and two call sites did
- 332 of 340 volumes orphaned, 9,227 MB; classified by contents, **252 were conduct's per-phase
  postgres and valkey**. Quadlet emits `--rm` and `rm -v` and leaks nothing; two `rm -f` call sites
  missing `-v` did, plus two uncovered image `VOLUME` paths that were both empty.
- `podman image prune -f` cannot reclaim a volume, and `containers.storage_orphans` counts only build
  containers - so nothing on the host could see it.

### conduct was handed the decision and had nowhere to put it
- `_publication` asked the finished flow job one question, so a declined approval and a seven-day
  timeout closed the row identically - and the board drew a person's own decision back at them as
  amber `not published` for ever, on a lane that had run three other tasks since.
- Every refusal was correct: `chain` is one row per worktree. What was wrong was `unmerged`, whose
  argument - a restart force-pushing over an open pull request's branch - never applied to a round
  that opened none. `settle` reaches `publication`, keyed per flow job and never reused.

### The dashboard typecheck was checking nothing
- **`vue-tsc --noEmit` resolves no program** against a `files: []` tsconfig with project references,
  so it passes a planted template error. `--build` is the gate, and three real defects were sitting
  behind that green tick.
- The global `.dim` means STALE and ADDS to a scoped one, so a caption borrowing it reads as stale.

### A band that paired a chart with a sentence, and a fixture that could not show either
- A 310px chart beside a 190px reading is not what `stretch` is for, so the chart took its own band
  and the commitment folded under it - it is a projection of the same stack against the same yMax.
  Hardware IS the case for it, and both numbers are in the comment: 47px live, 91 in every
  screenshot, because the fixture carries an extra mount and drive on purpose.
- **The census shipped with no fixture at all**, so smoke's "every catalogued query has a fixture"
  was red on `main` and the page's largest panel drew nothing in every screenshot ever taken of it.
- **`uncovered()` cannot see a query built by concatenation**, so `free` was silently absent and the
  stack read as a disk three quarters empty rather than one 28% full. Leg 9's trap, second place.
- **Retiring a consumer blanks the whole chart for one window length** - two groups from the
  collector's first version meant no column had every series finite. The legend still listed them.
- `commitmentRow` has no consumer, and no per-consumer ceiling is published to build one from.

### The clock the updater resets, and the ceiling that was picked twice
- **The host ran 21 days behind a CRITICAL advisory with all 141 checks green.** `deploy.image_digest`
  returns `ok` while an image is merely STAGED - correct, and the ordinary shape six days a week - so
  it never reaches the `== 2` that `OsImageStale` fires on. The alert written for a host that stops
  taking OS updates could not fire in the state it actually gets stuck in.
- **Every age signal keyed on a clock the updater resets nightly**: rpm-ostreed re-stamped
  `/run/ostree/staged-deployment` for an UNCHANGED digest, so `ESCALATE_STAGED_D=14` and the MOTD's
  7-day escalation were unreachable rather than slow. `base-timestamp` is the one nothing local can
  touch, and `deploy.image_age` grades it only while something newer exists.
- A separate advisory check was designed and REJECTED - Fedora ships important advisories on nearly
  every image, so it would be amber every week. One finding, and upstream's scale picks the deadline:
  14 days, or 3 when a critical is staged.
- **A lost window left no record**: five refusals spent the 2026-09-06 window and this script exits 0
  on every refusal by design, so success and refusal are the same exit code. `refuse()` records a
  bare-word TAG now, and `reboot.window_refused` grades it against the APPLY, never the clock.
- **The series ceiling had been picked twice and was 16 from its limit**, with no rule able to see it:
  the `metrics` section has no warn matcher, so `CheckFailing` at `== 3` was its only reader.
- **The first audit of what was dead was wrong** - it called the `github_runner_*` family unconsumed
  while the dashboard reads nine by name, which would have blanked `/ci`. Measured properly it is 363
  of 1,273, and **only 91 were retired**: unread is not unused, and most of the rest are diagnostics
  this repo documents as load-bearing. The ceiling is derived now, counted from `stacks/` and never
  from `podman ps`, or ephemeral CI lanes make it breathe.

### A major arrived through a floating tag, and a pin nothing advanced
- **A container that starts healthy defeats the rollback by design**: Jellyfin 10.11 -> 12.0.0 broke
  only its CALLERS, so `Notify=healthy` had nothing to act on. Eleven images here follow `:latest`
  because their registries publish no rolling major, so detection is what is left -
  `update.image_major` records each leading integer locally and warns when one changes. Unlabelled
  is reported separately, because it is not agreement.
- **`stacks/README.md` said "nothing advances the minor but a person reading this row", and nothing
  did** - windmill 1.792 against upstream 1.807.0, fifteen releases, on the fleet's control plane.
  `update.pin_lag` grades it, one call a day with the marker as the cache and no new timer.
- The pin is in **three files** and the check reads one; a half-done bump is two binaries against one
  schema. `bin/lint-repo.sh`'s Windmill pin leg is what makes reading one of them sound.

### Fifteen certificates that expire together, and nothing had ever read one
- Of 145 checks not one id matched `cert`, `acme`, `dns` or `expiry`, and every certificate on disk
  was still its FIRST issuance - the DNS-01 path had not run since the migration. Ten of the fifteen
  expire on ONE day, so the outage is every public name at once.
- Silent three ways: a failed renewal is a JOURNAL line, **Caddy stays HEALTHY serving an expiring
  certificate until the second it expires**, and the route battery reads status codes behind
  `--routes`. Thirty days between "the renewal broke" and "everything is dark".
- `ingress.renewal_due` asks CADDY - `renewal_info._selectedTime` beside each certificate - rather
  than re-deriving "one third of the lifetime". WARN and never FAIL, or it blocks the reboot.
- **The DuckDNS record cannot drift** - the updater asks duckdns.org for its own source address - so
  what is measured is the updater STOPPING. Its logs already held 8 website-HTML replies against
  4,936 successes, all self-healed, all unnoticed.
- The two parenthesised SNIPPETS are not site blocks; the fixture that failed first was the fixture,
  writing `Wed  9 Sep` where duckdns writes `Wed Sep  9`.

### Nineteen refusals nothing wrote down, and a check that read their silence as health
- `reclaim-boot-slot.sh`'s `refuse()` wrote NOTHING and `write_state()` always sets
  `boot_reclaim_at`, so `deploy.boot_reclaim` read the absent key as "has not had to do anything
  yet" - and its `boot_reclaim_error` arm sat behind a key only a SUCCESS writes, so it was
  unreachable.
- **Measured**: five window refusals on 2026-09-06 for want of a /boot slot, the reclaim dying at
  its own lock on the 7th, the check `pass` throughout, and 21 days behind a CRITICAL advisory. The
  lock fix landed after the space was already free, so the repair arm had STILL never run for real.
- No exclusion list, unlike `reboot-when-staged.sh`: the absence of work is the `note` at the df
  gate, which never calls `refuse()`. **That gate also CLEARS a refusal** - /boot having room is the
  statement that whatever it named is not costing a slot - or a transient one stands for weeks.
- Its own temp name, because six programs write `boot-state` and the reboot window refuses on the
  Sunday mornings this fires at :04 and :34 through. The FAIL arm stays first and unconditional, or
  `restage_repeat` masks it.
- Six hours is twelve consecutive refusals, set by the cadence not the harm; `BootReclaimRefused`
  needs its own rule because `deploy` has no section matcher, refused by design.

### The credential that renews everything, which nothing had ever asked
- Two checks ended their own PASS message with "neither of which proves the token still
  authenticates", correctly - and the third credential had never been exercised AT ALL, because
  every certificate was its first issuance. First renewal Caddy scheduled: **2026-10-10T01:46:54Z**.
- **A WRITE, because a read proves the wrong half**: a PAT that can list the zone and not change it
  authenticates perfectly and renews nothing. At `_acme-challenge-probe`, never `_acme-challenge`,
  which Caddy owns and where a probe could destroy a challenge mid-issuance.
- **Daily is the argument and not a reversal.** `agents.publish_configured` rejected a live probe
  over "~8,760 auths a year"; that objects to the cadence and is right. 365 is a different number,
  and the battery still makes no external call outside `--routes`.
- **Only 401 is a finding on the model leg** - a scoped OAuth token has already been measured
  answering 403 to an endpoint it was not entitled to, and reading that as revoked would warn for
  ever about a working fleet.
- `skipped` is a different sentence from `failed`, or the marker loses the one property worth
  having; and Windmill stores a secret variable ENCRYPTED, so the publish leg says only half of it
  was proven rather than implying both.

### The drawing asserted the segmentation and the packet was somebody's curiosity
- Two checks read `isolate` and NEITHER read a stack segment, while the dashboard drew
  `all isolate=true` as static text. Netavark does not inherit Docker's inter-bridge isolation, so
  these ten networks created plain are fully routable - measured before the option was adopted.
- Declared and live are two questions: a network cannot be modified in place, so a unit can say
  `isolate=true` about a bridge that is not enforcing it. **`isolate` reads EMPTY rather than
  `false`**, so absent is told from un-isolated by `podman network exists`.
- The read is hourly and the packet weekly - a container per edge every hour is 52,560 a year for a
  property that changes when somebody edits a unit file.
- **The exit code is the finding, not merely its sign**: 124 is a dropped packet, and a refusal
  returns fast because the packet ARRIVED and only the port was shut, which opens the moment
  anything listens.
- **A POSITIVE CONTROL, or the run is discarded** - every way the probe can fail makes every edge
  read `dropped`. Every probe carries `io.home-server.ephemeral`, or `agents.runner_isolation` fires
  on it as a stray.

### The store was over budget on day fourteen with nothing yet evicted
- 42,976 MB against a 40,960 MB budget derived the same morning, at **506 MB a run and 6.07 runs a
  day** over 85 runs, so `40960 / 506 / 6.07 = 13.3` and `CI_ARTIFACT_KEEP_DAYS` went 30 -> 13.
- **It had never evicted anything**: the store began 08-27, so the first eviction was still weeks
  away and it was already over. Thirty days at that rate is ~92 GB on a volume with 88 GB free. The
  comment asked for "the first real eviction observed", which assumed it would still fit by then.
- **Better than 99% of a run is one artifact class** - two `e2e-shard-N-nyc` directories of raw
  Playwright coverage JSON, 325 MB and 212 MB of a 536 MB run against 1 MB each for the rest.
- That lever is deliberately NOT pulled: it breaks whole-run granularity, on an unverified
  assumption about what reads raw `nyc`. The arrival rate is not flat either - fifteen a day for the
  three days to 09-09 - so this warning again is the check working, not the number being wrong.

### The library was 95% drifting and the check for it had never been run
- **690 of 725 files** on the first sweep the timer ever performed, 24m38s for the library.
  `bin/verify-media.sh` had existed for weeks and was referenced by no unit, so the answer was
  available the whole time and nobody had asked.
- One signature: `max` 10.427s with scattered sub-second gaps, which is NVENC's 250-frame cap plus
  adaptive I-frames at scene cuts - the library is almost entirely files transcoded before
  `-no-scenecut 1` reached the Tdarr flow. The 35 that pass do so two ways, both correct: 6.047s
  from Tdarr since the fix, or a flat 10.010s, because REGULARITY above the segment length is all
  the stream-copy path needs.
- **The finding is a BACKLOG, which is why there are two ids.** `media.keyframe_drift` is
  deliberately unalerted on `update.pin_lag`'s precedent; `media.verify_run` is the event half. With
  one id they mask each other. A native client direct-plays and is unaffected.

### Two measurement errors on the way to that number, both from instruments
- **33 seconds a file, and the truth was 2.2** - which put a full sweep at 6.7 hours against a
  90-minute timeout, i.e. a unit that could never finish. It finished in 24m38s.
- **The cause was journald's rate limiter dropping the measurement.** A `container exec` event per
  `podman exec` at ~1.7 KB each (the linuxserver image's OCI labels carry its whole description) hit
  the burst limit and discarded the script's own PASS lines, undercounting progress 20x. **An
  instrument that is too loud silences itself.** `--events-backend=none` on the call site; 0 after.
- **`systemctl --user is-active` exits NON-ZERO for `activating`**, so four `is-active || break`
  wait loops in a row returned instantly and measured nothing. Compare the STRING.

### The curl -K quoting trap, in the second file to pay for it
- **HTTP 400 on the credential probe's first deployed run**: the Gandi body was inline as
  `data = "{\"rrset_values\":...}"` and curl's `-K` does not unescape `\"` inside a quoted value,
  so the JSON arrived truncated at its first inner quote.
- The lesson was already recorded AND quoted twelve lines above the call, for Jellyfin's
  Authorization header. `data = @file` removes the question rather than answering it.
- **The classification was right even though the request was wrong**, which is why it was cheap: 400
  is not 401, so the leg said "not a refusal of the token, but not a write either" rather than
  sending somebody to rotate a working PAT. Re-run: **HTTP 201**.

### A finding is not a fault, and systemd had to be told
- **The first full library sweep put its own unit in `failed`** - 690 drifting files, `exit 1` as
  designed, and systemd read the job as having gone wrong. That is a permanent red unit,
  `containers.failed_units` FAILing, and **a FAIL in this battery is what `bin/reboot-host.sh`
  refuses to reboot on** - so a library needing re-transcoding would have blocked an OS security
  update.
- `SuccessExitStatus=1`. The unit's job is to RUN the sweep, and a completed sweep that found
  something is it having run - the same sentence that made the drift and the run two checks, said to
  systemd instead of to a reader. The `die()` path is covered too, correctly: `media_error` in the
  marker is what reports it.
- The general shape: **a script whose exit code encodes a FINDING cannot also use it to encode its
  own health**, and a `Type=oneshot` is graded on exactly that code.

### The cap was written to bound calls and it bounded rounds instead
- **`FLEET_PR_MAX`'s docblock described a filter nobody had written** - "only rounds whose state is
  not already terminal are asked" - and the selection was the first ten rows with a pull request, in
  document order, on a document rebuilt from scratch every five minutes. So it bounded ROWS: the
  board draws forty, thirteen were published, and indices 10-12 were never asked at all.
- **Which reads as rounds RESURFACING.** `unknown` is drawn `published` and kept visible on purpose,
  so #270 - merged 2026-08-29, correctly hidden - came back the afternoon #309 pushed it past the
  cap. Every new pull request pushes one more correct answer off the end, and nothing could see it:
  the note is honest about the calls made and silent about the rows skipped.
- **The fix is that filter, plus an order.** `merged` is remembered for ever, `closed` for a day,
  and nothing else is an answer; longest-un-asked first turns the cap into a rate limit, so ten
  delays a row by a run rather than excluding it. **Carrying the stamps of rows the cap did not
  reach is the half that is easy to leave out** - without them the order collapses back to the
  document's and the starvation returns with a cache in front of it.
- **"Fails open" is about the ABSENCE of an answer, never about discarding one**: a merge read
  before a token lapsed stands with the leg dead. A 404 is neither answer nor failure - only this
  change reached old rows, and GitHub answers 404, not 403, for a repo a re-scoped token cannot see.

### The mandate had two signals and neither could say "not this one"
- The fleet's whole mandate was `Pending` OR `priority != 0`, and both answer "is this ready" rather
  than "is this ready for an UNATTENDED round" - a round costs $4.88-$15.11 either way. The
  `Conduct` tag is the per-task veto, ANDed onto that union so it can only ever take rows away.
- The clause is in the DOMAIN and NOT in `shortlist`, because `limit=80` would let untagged rows
  spend the cap - `FLEET_PR_MAX` one entry up, in a second place - and not in `judge_selection`
  either, where it could only ever count zero. **A missing tag RAISES**: the narrower fallback,
  every time, or one rename becomes a fleet that quietly takes everything.
- `select.md` has ranked category "by tag" since it was written and no tag ever reached it; the
  names are attached to the ROW so the two call sites cannot drift. `pool: 0` cannot tell an empty
  backlog from an untagged one, and only the dry run pays to ask. No new check, no new series.

### The lever was named in three files and pulled in none of them
- `ci.artifact_store` breached at 53,659MB of 40,960 with no smaller window available - 7 is a hard
  floor. The open question the sweep refused to guess at was answered by READING upskald's
  workflows: raw nyc has exactly one consumer, in the SAME run, minutes later.
- The seven-day floor's own justification does not apply here - the merge-time consumer reads
  **GitHub** artifacts, not this store. nyc measured **99.96%**, so no single window could ever have
  fitted it. Two windows: `*-nyc` 3 days, everything else back at 30. The price is whole-run
  granularity for one class, and a second class means answering the question again.

### The pin was in four places and the check read one of them
- `stacks/README.md`'s row is a FOURTH copy of the Windmill tag and nothing asserted it, so a correct
  three-file bump left the one piece of prose a person reads quietly stale. An empty extraction
  folded into `sort -u` would have PASSED having checked three and called it four.
- After a bump, watch `agents.worker_lanes`, `agents.approvals_pending` and `agents.control_lag`:
  they query Windmill's own Postgres rather than its API, so a migration surfaces there and nowhere.

### The backlog had a name, a count, and no way to act on it
- Three things blocked a media re-queue and each fails silently: `skipIfHevcBelowBitrate` stream-
  copies the backlog and MOVES it, `aDelete` takes `originalFile`, and a file in `transcoded/` is
  invisible to every Tdarr library by construction.
- **It COPIES and never moves**, so the \*arr apps never see the file absent - Tdarr's move node is
  `fs.promises.rename()`, which is atomic. The plugin recognises the siding BY PATH, so no flow
  changed and `checkout.tdarr_flows` stays green. A bad `skipIfHevcBelowBitrate` used to mean
  "re-encode everything", silently.

### A three-day deadline had a once-a-week way to meet it, and the deploy command applied it
- The reboot window widened to `Mon..Sat 06..09:00` for a staged CRITICAL advisory only. **06 and
  not 05 because four timers were placed at 05:20-05:40 specifically to dodge this window** while it
  was Sunday-only.
- The first gate PASSED the no-critical case: `case "${adv_critical:-0}"` defaults inside the case
  EXPRESSION and assigns nothing, so the bare `[ -eq ]` errored and fell through. Same shape as the
  `boot_free` guard in the same file.
- **`git pull && systemctl --user daemon-reload` rebooted the host**, one second after the reload,
  at 00:46, outside every declared window. **The mechanism is unexplained** - `Persistent=no`, no
  clock step, nothing `Wants=` it, and a same-shape reproduction did not fire twice - and the timer
  comment claiming `Persistent=false` prevents it was falsified within the minute. A window is a
  window whatever started the unit, so the gate now refuses outside its hours.

### Five CI lanes, and the agent fleet turned off to pay for them
- Lanes 4 and 5 run on the agent fleet's cores and memory ceiling, so the fleet is off on purpose
  (conduct disabled, Windmill masked) and those two lanes **refuse while conduct is enabled**. The
  CPU formula would have handed lane 5 cores that do not exist.
- **The slice now binds before the lanes**, and five lanes at 20 GB broke the `/var` commitment, so
  the lane disk budget is 16 GB. Turning the fleet back on is lanes first - `host/systemd/README.md`.

### The domain was one variable, and five things were not in it
- **Every public name moved to `avanserv.me` on 2026-10-02.** `DOMAIN` carried almost all of it;
  `POCKETID_APP_URL`, the OIDC callback in Pocket ID's database and the `--routes` battery did not
  follow, and **a passkey is bound to the hostname** - the way back in is
  `pocket-id one-time-access-token`, and reverting `DOMAIN` revives the old ones.
- **A Gandi PAT is scoped per domain**, and listing a zone is not access to it. Odoo, mail,
  DuckDNS and the GitHub org stay on `avanserv`.
- **A wildcard CNAME took the ingress down for fifteen minutes**: it answers
  `_acme-challenge.<host>` too, so Caddy's propagation check followed it into `duckdns.org` and
  timed out on all fourteen names. One CNAME per name, as before. The retry then failed a second
  way - certmagic proves a retry against STAGING first, and production then read a TXT that was not its own.

### The repository was renamed, and a redirect hid four places that kept the old name
- **`avanserv/upskald` is `avanserv/avanserv` since 2026-10-06** and nothing broke, because GitHub
  redirects - until something else takes the old name. conduct's `repo` and `slug`,
  `AGENTS_REPO_SLUG`, and the bare mirror's baked `origin` did not follow by themselves.
- **`AGENTS_REPO_SLUG` and `.env.sample` move in one commit** or `secrets.rendered_documents` FAILs
  for ever. Stored `pr_url`s keep the old name, so historical rounds lose their branch link by
  design. The `upskald` project key, mirror directory, key files and worktree ids are state keys.

### The second caller Jellyfin 12 broke, four weeks after the first was fixed
- **Jellyseerr sign-in answered 400 and its sync 401 for 27 days with the container healthy** -
  2.7.3 sends `X-Emby-*`, its probe asks Jellyseerr about Jellyseerr, and `:2` pinned an abandoned
  image. Now `ghcr.io/seerr-team/seerr:v3` under the same unit and container name.
- **Seerr's uid 1000 is a subuid here**: `User=0:0`, never upstream's `chown -R 1000:1000`. The
  config migration is one-way; `config/jellyseerr.pre-seerr` is the way back.

### The siding existed, three films were in it, and Tdarr had never heard of it
- The requeue unit was `failed` for 23 nights over a siding **no Tdarr library watched** - the
  guard tested `[ -d ]`. It asks Tdarr now; a held siding exits 3, which the unit lists.
- A rework library is `avsRework_<type>` cloned through `cruddb` with all **seventeen** variables,
  not the three the docs named, and is not scanned until `scan-files` is called.

### A flag that never reached its unit hid three defects behind it
- The weekly restore verification never passed `--synthetic`; behind that, the script wrote one
  stamp INSTEAD of the other, the nightly backup's carry-forward pattern would have erased it, and
  the Postgres step restored 17 into 15 with all output discarded. `psql` exits 0 through errors,
  so the assertion is tables in the restored database.
- `update.pin_lag` is a note while the fleet - and Windmill with it - is off.

### A runner that never updated itself, and a rebuilt seed that never reached a lane
- **A just-in-time runner polls with `disableUpdate=true` and never updates itself**, so 2.336.0
  was refused for four days from 2026-11-05 with every check green. The build tracks upstream now,
  a lane re-seeds when its tree differs from the image, and `ci.runner_refused` reads the 403.

### A required parameter answered with a bare 400, and a domain move the store outlived
- qBittorrent 5.3 made `shareLimitsMode` required, so the seeding policy was a 400 for nineteen
  days. The cert checks graded leftover `avanserv.com` certificates as a failed renewal; they grade
  only served site blocks now.

### The disk that did not mount, and eight boots blamed on the OS
- **The media disk's XFS log was unreadable for thirteen days** with SMART clean and the metadata
  intact; `xfs_repair -L` after a metadump. A data disk red-boots the OS, and the rollback cannot help.
- Containers started over an empty mountpoint keep it, and the alerts reached `subscribers=0`.

### `isolate=true` stopped covering published ports, and the fix loaded nothing
- **Netavark 2 accepts DNAT-marked packets ahead of its isolation chain**, and pasta's `169.254.1.2`
  reached the host's sshd. `apps/netns-guard/` drops both; `net.netns_guard` asserts it.
- `nft -f - < file` from this checkout loads nothing and exits 0. Use a pipe, count live rules.

### Good downloads that read as dead for three months
- **qBittorrent on a stale port, unbound from `tun0`, reads `stalled with no connections`** on live
  swarms. Check `torrent.port_forward` BEFORE `bin/clear-stalled.py`, which also lists finished
  downloads.
- Remediation keyed on check ids that did not exist.

### A subtitle that could not be picked because the cast started without one
- The Chromecast receiver registers subtitle tracks only if one is selected at load, so a mid-cast
  pick does nothing, silently. Subtitle mode `Always Play` is the workaround.
- Subtitle Extract's nightly trigger and its text-only setting are Jellyfin state, not git. A cast
  that stopped kept pinging, and the access log cannot tell a freeze from a pause.

## Target architecture

**Steps 1 and 2 are done.** The host is uCore `stable-nvidia-lts` and every service is a rootless
Podman quadlet: `network_mode: service:gluetun` became a Podman pod, `runtime: nvidia` became CDI
device refs, and every bind mount carries `:z`/`:Z` except `/mnt/media`, which is labelled once at
mount time by `context=` instead of relabelling 7.3 TB per container start.

Doing ingress, segmentation and secrets on the Compose stack first was the right call, but not for
the reason given at the time. The claim was that their configuration would "carry over unchanged".
**It did not** - segmentation had to be rebuilt with `isolate=true` because netavark does not
inherit Docker's inter-bridge isolation, and ingress needed firewalld rules that Docker made
unnecessary. What carried over was the *design*, and the fact that it had been proven to work: when
FlareSolverr could reach Sonarr on the new host, the question was "why is this different here",
not "was this ever right".

**Step 3 is done.** `bin/backup-offsite.sh` copies the repository to Scaleway Object Storage with
its own password, and both age keys and both restic passwords are in the password manager - which
was the actual gap, since the alternative was an off-site backup nobody could decrypt.

**Step 5 is done, and it replaced the pinning rather than building on it.** The old wording here
claimed digest pinning was auto-update's *prerequisite*; that was backwards. `AutoUpdate=registry`
resolves a tag, so a digest makes it a no-op - the two are alternatives, and the pinning was
abandoned because nothing maintained it. See `stacks/README.md`.

Remaining, in order:

1. **Monitoring**, so a failed unit surfaces without someone running `systemctl --user --failed`.
   `bin/verify-host.sh` and its MOTD cover the specific things automation puts at risk - a staged
   deployment nobody applies, an update run that silently stopped, a CDI spec that no longer matches
   the driver, a backup that has stopped running, a checkout that has drifted from git.

   **The data layer is done, 2026-08-15.** `/var/lib/home-server/status.json` carries every finding
   keyed by a stable id, plus a `facts` object of the numbers, rewritten hourly - see `docs/observability.md`. The journal is declared and bounded at 90 days, and 47% of its volume (podman's
   `health_status` events) is gone. **The durable-record gap named below is closed**: `status.json`
   carries `generated_at` and lives where a reboot does not reach, so this script finally has the
   marker every other job already had.

   **The time-series layer is done too, 2026-08-15** - Prometheus, node-exporter and
   `bin/collect-metrics.py`, at `metrics.avanserv.me`. See `docs/observability.md`. That closes the other half of
   what a dashboard needs: `status.json` says what is true now, and the store says when it stopped
   being true. **Everything that list named as "still to come" landed the same day**: GPU, sensors
   and SMART, the application sources over `podman exec`, all 92 checks as `home_server_check_status`
   series, and the TSDB snapshot in both backup scripts. **cAdvisor is the one item that was dropped
   rather than done** - the collector has to read the same cgroup files anyway for the four numbers
   cAdvisor does not export, so a second container would have been a second source for one truth.
   The steady-state cardinality was 2,896 series against the 4,000 the check budgeted for.
   **Both halves of that have moved**: the agent-fleet units took it to ~4,015, so the budget was
   re-derived to 4,500 on 2026-08-19. A container is 41-45 series, measured, which is what makes
   "one more service" a number rather than a shrug.

   **Re-picking that number a third time was refused on 2026-09-09, and the ceiling is DERIVED
   now.** It had reached 4,484 of 4,500 - sixteen series, a third of one container - having spent
   90% of the remaining room in a single day's commit, with the check still passing and no alert
   able to fire. `SERIES_BASE + 45 per service + ten services of slack`, counted from `stacks/`
   rather than from `podman ps` so ephemeral CI lanes cannot make it breathe. Ordinary growth now
   moves the ceiling with itself and a label carrying a path still breaches at once.

   **The notification path is done too, 2026-08-15**, which closes this item. Prometheus rules ->
   Alertmanager -> ntfy-alertmanager -> ntfy -> phone, in seven groups, at
   `ntfy.avanserv.me`. See `docs/observability.md`. Prometheus having alerting rules built in is part of why it
   was chosen over a store needing a second container for them, and that paid off exactly as
   expected.

   **The dashboard is done too, 2026-08-15, and this item is now closed.** A Vue 3 application at
   `home.avanserv.me`, in `apps/dashboard/`, built on the server from the checkout. It is what
   every keyed id and every series was for. See `docs/dashboard.md`.

   **All five pages are built as of 2026-08-18.** Network was the last, and it is the only one that
   needed a new measurement rather than a new arrangement of existing ones - see `docs/dashboard.md`.

   **All four pages were built as of 2026-08-17.** Home and Library needed Jellyfin sessions,
   Jellyseerr requests, poster images and the \*arr queues, none of which was collected - so they
   are a collector change first and two pages second. **It reads, and asks the fleet for three
   things**: no container can reach the podman socket, so restart and pull are still impossible and
   every media chip is still a deep link. The three that act - arm intake, hold a round, restart one
   - took the decision this line used to call "the next deliberate one" and took it the way the
   repository already trusts: the browser POSTs to Caddy, Caddy rewrites to one literal Windmill
   path with a server-side token, and conduct answers the suspended step on its next poll. No
   listener, no firewalld hole, `conduct` still never a `to`.

   **Do NOT build either on `journalctl -p err`.** Jellyfin alone emits 2,644 priority-3 lines a day
   of ffmpeg chatter and there is no lever to stop it - see Known state. Unit state and container
   health are the signal. Note also that `duckdns` and `unpackerr` never report health - neither
   serves HTTP - so a check assuming every container has a health status reports them broken for
   ever. `home_server_container_health` is **absent** for those two rather than zero, which is what
   lets the `ContainerUnhealthy` rule cover every container without naming any.

   **The generalisable lesson from the backup work: an automated job needs a durable record of its
   last success, not just a unit that exits 0.** `ExecMainExitTimestamp` is wiped by a reboot, and a
   pull-based job leaves no trace on the machine being watched at all. Anything added here should
   write its own timestamp somewhere `verify-host.sh` can read.
2. ~~greenboot, and only then an unattended reboot window.~~ **Done, 2026-08-14.** See
   `host/greenboot/README.md`. greenboot is layered - the one package on this host, and a
   deliberate exception to the rule below - and a rejected deployment rolls itself back. The
   reboot window is `home-server-reboot.timer`, hourly from 05:00 to 09:00 on Sundays and from 06:00
   to 09:00 on any other morning carrying a staged **critical** advisory, driven by
   `bin/reboot-when-staged.sh`, which is nothing but refusals - with one deliberate exception.

   **A gate that is correct every time can still be wrong in aggregate, and the encoder gate
   was.** It refuses while a transcode is running, which is right, but the window was a single
   instant and Tdarr jobs run for tens of minutes - so one busy minute cost the deployment a
   whole week, and a queue that stayed busy could do that indefinitely while every individual
   refusal remained defensible. Two changes, both needed: **five attempts across the morning**,
   so a transcode finishing at 05:30 does not cost seven days; and **an escalation** - past 14
   days staged or 30 days of uptime, the encoder stops being a veto and the transcode is killed.
   The trade is named rather than implied: a killed transcode is a *cost* of one hour of GPU
   time against a source that is hardlinked in `downloads/` and untouched, while another month
   on an unapplied image is a *risk*. Two clauses because they fail differently - the staged
   age resets whenever a new image supersedes the old one, so on a weekly release stream it
   could never reach 14, and only uptime cannot be starved.

   **The rollback is proven, not assumed**, by layering `tree` to make a second deployment and
   rejecting it: four red boots, then `Rollback successful`, then a clean boot on the deployment
   without `tree`, seven and a half minutes unattended. Three things that cost real time and
   would cost it again:

   - **GRUB boot counting does not work on FCOS out of the box, and its absence is silent.**
     greenboot ships its snippet to a bootupd *source* directory that layering never regenerates,
     so the counter is armed and never counted down: checks run, journal reads healthy, rollback
     cannot happen. `/boot/grub2/custom.cfg` is what closes it.
   - **greenboot reboots the machine itself on a red boot.** The unit files say otherwise - no
     `OnFailure=`, no `redboot.target` - and every one of those facts is true and leads to the
     wrong conclusion, because the behaviour is in the binary. Reasoning from unit files about
     what a program does is how a whole afternoon gets spent.
   - **A system unit, or a drop-in for one, cannot be a symlink into `/var/home-server`.**
     SELinux is Enforcing and the checkout is `var_t`, so PID 1 cannot read it - while
     `systemctl cat` prints the file happily and no AVC is logged. The check scripts *are*
     symlinks and correctly so: greenboot execs those itself. What systemd launches or parses
     must be labelled; what a running process then reaches is free.

**The applications keep their own logins.** Segmentation narrowed who can reach them; it did not
reduce `net-arr` to a single caller, so `AuthenticationMethod=External` would still trust five
containers rather than just Caddy. Revisit it only if those segments are split further, and note
that their *"Disabled for Local Addresses"* option is never the right tool here: Caddy and every
other container are RFC1918 addresses, so it disables authentication for precisely the attacker
path.

**Avoid host-level package dependencies.** `/usr` is read-only and every layered package makes the
next rebase slower and able to fail on dependency solving - which is why `nv-patch.sh` was deleted,
and the reason greenboot is a gate rather than a given.
