# Known state

Conclusions from auditing the running host. **Do not rediscover these.**

`CLAUDE.md` carries a one-line index of every entry below, under its own `Known state` section.
That index is what is always in context; this file is the detail behind each line, and the reason
each conclusion is held. Read the entry before changing anything in the area it names - most of
them record a failure where every visible signal read green.

**Append here rather than in `CLAUDE.md`, and add the matching index line when you do.** An entry
nothing points at is one nobody reads.

## The rename, and the three things that did not follow

- **Two things bit during the 2026-08-15 rename, and both would bite again on any move of the
  checkout.** The one-shot script that carried them has been deleted, so they live here:
  - **A symlink from `/etc/greenboot/check/required.d/` into the checkout dangles the instant the
    checkout moves.** A dangling entry there cannot be exec'd, so the next boot is RED and greenboot
    rolls back a deployment that was never bad - and the reboot is inside the greenboot binary, so
    no unit file hints at it. An *empty* `required.d` is green by default; a broken symlink in it is
    not. Remove it before moving anything and restore it after.
  - **Renaming a unit out from under a running timer leaves the OLD name in systemd's runtime state
    as `not-found`/`failed`** - phantoms that nothing on disk explains, that `daemon-reload` does not
    clear, and that `verify-host.sh` correctly counts as failed units for ever. Only
    `systemctl --user reset-failed` clears them, and only once the new names are linked.
- **The project was `media-stack` until 2026-08-15.** The checkout moved `/var/media-stack` ->
  `/var/home-server`, five timers and five services were renamed, `/var/lib/`, `/var/backups/` and
  `~/.cache/` followed, and `MEDIA_STACK_*` became `HOME_SERVER_*`. **Three things deliberately did
  not follow, so `git grep media-stack` still finds them and they are not misses:**
  - **The Tdarr plugin**, `Tdarr_Plugin_avs1_MediaStackStreamPolicy.js`. Its filename *is* its `id`,
    and `apps/tdarr/flows/avsOnePass1.json` references it as `Local:Tdarr_Plugin_avs1_...` - but the
    flow that actually runs lives in Tdarr's SQLite database, not in git. Worse,
    `tdarr-server.container` copies plugins with `cp -a`, not `rsync --delete`, so a rename would
    leave *both* files in `Plugins/Local/` and transcodes would keep working off the stale one until
    a config restore, then fail. The name still describes what it is: a media stream policy.
  - **The four Stage 0/1 paths in `host/RUNBOOK.md`**, which record the Fedora 37 host destroyed on
    2026-08-12 - they sit beside `/home/avanserv`, `/var/lib/docker` and `docker compose`.
  - **Git history.** Use `git grep` on the working tree as the gate, never `grep -rn .`, which
    descends into `.git/`.

  The restic snapshot identity (`--tag`/`--host`) *did* follow, but only via `restic tag --add`
  and `restic rewrite --new-host`, which rewrite the existing chain in place. **Do not simply edit
  those strings**: `forget` groups by host *and paths*, so a plain edit orphans every existing
  snapshot from the retention policy. `paths` is the one field `rewrite` cannot change, so the
  workstation's chain - staged at `~/.cache/<name>/staging` - forks regardless, exactly as the
  two-chain note under Backups describes. The old group is retired once, by hand, after the new
  one has been restored successfully.

## Podman is not Docker

- **`firewalld` now governs published ports, which is the reverse of the Docker host.** Under
  Docker a published port stayed reachable whatever the zone allowed, because Docker's DNAT ran
  ahead of firewalld's filtering. Rootless Podman publishes through a userspace `rootlessport`
  process that binds like any other daemon, so firewalld's INPUT rules apply normally - and the
  `FedoraServer` zone ships allowing only `ssh`, `cockpit` and `dhcpv6-client`. **Ports are now
  closed by default rather than open by default.** A new published port needs a matching
  `firewall-cmd` rule in `firewall-stack-ports.service`, or it is unreachable while the container
  looks perfectly healthy. The symptom is `No route to host` - firewalld rejects rather than drops
  - on a port whose container is logging that it is serving.
- **SELinux blocks `/dev/net/tun` until `container_use_devices` is on.** The udev rule and
  `AddDevice=` are both necessary and neither is sufficient. It presents as gluetun's
  `ERROR checking TUN device: TUN device is not available`, with **no AVC logged**, while opening
  the same node as `core` on the host succeeds - and it takes qBittorrent and JOAL down too. Note
  `container_use_dri_devices` is already on in uCore, so the GPUs work while the tunnel does not.
- **Podman does not create missing bind-mount source directories; Docker did.** A fresh host has
  none of the scratch or log paths that no backup restores. With `Restart=always` this is a silent
  5-second retry loop rather than a visible failure - the Tdarr units reached restart 126. Audit
  with: expand every `Volume=` in `stacks/` against `.env` and test each host path.
- **Podman will not guess a registry.** An unqualified `FROM caddy:2` fails under systemd with
  `short-name resolution enforced but cannot prompt without a TTY`. Every image reference must be
  fully qualified; all of them are, and are digest-pinned.
- **Every quadlet that interpolates a variable needs its own `EnvironmentFile=`**, `.network` units
  included. Unlike Compose's `${VAR:?err}`, systemd expands an unset variable to an empty string
  and logs it at info level, so the visible error is podman's - `Error: invalid CIDR address:` -
  three units away from the cause.
- **`/mnt` is a symlink to `/var/mnt` on CoreOS**, as `/home` is to `/var/home`. systemd refuses a
  mount unit whose path is not canonical, so the unit is `var-mnt-media.mount` with
  `Where=/var/mnt/media`. Consumers can still say `/mnt/media`. It fails on a completely healthy
  disk, with `vgs`, `lvs` and `/dev/disk/by-uuid` all looking correct.
- **Quadlet's `Environment=` splits on whitespace.** Compose took a value with spaces as one string;
  quadlet reads the line as space-separated `KEY=VALUE` pairs and **silently truncates at the first
  space**. Three settings were cut on migration - the OIDC scope list, a display name, and gluetun's
  port-forward command. Any literal containing a space must be quoted:
  `Environment="KEY=a b c"`. `${VAR}` references are safe; systemd substitutes those into
  `ExecStart` as single arguments. Audit with: every `^Environment=` line whose value contains a
  space and does not start with a quote.

## Reaching a service, and restoring one

- **A 302 from an admin route proves the proxy and sign-on, not the service.** An unauthenticated
  request never reaches the backend, so the whole route battery passes with a backend that is down.
  qBittorrent was crash-looping while `torrent` returned a healthy-looking 302. Check backends by
  connecting to them from their own network.
- **Restoring a config taken from a running stack can carry live lock files.** qBittorrent's Qt
  lockfile stores the pid, hostname and machine id; on a host where the hostname does not match, Qt
  assumes the lock is held and qBittorrent **exits one second after starting, logging only
  "termination initiated"** - no error, nothing naming the lock. `bin/backup-config.sh` now excludes
  them.
- **`WebUI\LocalHostAuth` must be `false` for the port-forward push to work**, and it was `true`
  - so `VPN_PORT_FORWARDING_UP_COMMAND` had been getting a 403 and the forwarded port never reached
  qBittorrent. This predates the migration; it came in with the restored config. "Localhost" here is
  inside gluetun's namespace, which only gluetun, qBittorrent and JOAL share, so this is not the
  same as exposing the API.
- **BUT JOAL IS INSIDE THAT NAMESPACE, AND THAT IS THE PART THE SENTENCE ABOVE UNDERSTATES.**
  Re-examined 2026-08-19. The three containers share one network namespace, so `127.0.0.1` is common
  to all of them - and `bypass_local_auth: true` means anything in that namespace reaches
  qBittorrent's WebUI **with no credential at all**. gluetun is the one that needs it:
  `VPN_PORT_FORWARDING_UP_COMMAND` posts to `/api/v2/app/setPreferences` unauthenticated on every
  reconnect. JOAL gets the same reach for free, and JOAL is third-party software whose whole job is
  talking to trackers - so it is the least trustworthy thing in the pod holding an unauthenticated
  path to the client that owns the download directory.
  **It is recorded rather than fixed, and the reason is worth keeping.** The obvious repair is to
  make the up-command authenticate, and it does not work cleanly: gluetun ships busybox `wget`,
  which has no `--save-cookies`, so acquiring and replaying a qBittorrent SID means scraping
  `Set-Cookie` out of `-S` stderr inside a quoted systemd `Environment=` line - more moving parts in
  the path that keeps the kill-switch working than the exposure justifies. The alternatives are
  worse: a subnet whitelist cannot separate two containers that share an address, and moving JOAL
  out of the pod would have it announce from the host's own IP, which is the reason it is in there.
  **What would actually close it is dropping JOAL**, and that is a decision about whether ratio
  padding is wanted at all, not a networking fix.
- **THE DAILY PASSKEY PROMPT WAS A STOCK DEFAULT NOBODY CHOSE, AND IT IS ABSOLUTE RATHER THAN
  IDLE-BASED.** Tinyauth's `sessionExpiry` is 86400 - one day - and nothing in this repository set
  it, so sign-on had inherited the value since the day it was built. The expiry is stamped at login
  and never refreshed, which is the part that makes it feel like a fault: using the stack constantly
  does not extend it, so the prompt arrives every day no matter what. Three independent
  measurements, because the first plausible theory was wrong: `tinyauth config` read back
  `sessionExpiry: 86400` from the running process; both rows in `tinyauth.db` had
  `expiry - created_at` of exactly `86400`; and Pocket ID's audit log showed sign-ins 24.05h,
  24.57h, 24.76h and 24.25h apart, **drifting later each day** and jumping to 48.09h on a day the
  stack went unused - the signature of a rolling clock rather than a scheduled event.
  **It is NOT the nightly `AutoUpdate=registry` recreating the container**, which is the theory that
  fits at a glance and predicts a fixed time of day rather than a drift. Sessions live in
  `tinyauth.db`, a bind mount, so they survive a restart: `tinyauth.service` and `pocket-id.service`
  both read `NRestarts=0` across a pair of sign-ins a full 24h apart inside one unbroken uptime.
  That is also what makes revoking a session a `DELETE` from that table plus a unit restart rather
  than a wait. Now `TINYAUTH_AUTH_SESSIONEXPIRY=2592000`, thirty days.
- **The passkey CEREMONY, as opposed to its frequency, is a second clock - and it was left alone.**
  Pocket ID's own `SESSION_DURATION` is also unset, default 60 minutes, so by the time Tinyauth's
  cookie dies Pocket ID has long forgotten the browser and cannot answer the redirect silently.
  Raising it would make the rollover a silent redirect and was **declined**: the whole value of this
  design is that renewal costs a real WebAuthn signature from the device rather than a cookie
  renewing itself unattended. Worth knowing before someone reads the 60-minute default as an
  oversight and "fixes" it.
- **A session's expiry is written at creation, so changing the setting does not touch sessions that
  already exist.** After the deploy above there was one more daily prompt before the first
  thirty-day session existed. A rollover on the old schedule is therefore not a failed deploy, and
  the clock is the wrong thing to check - read `expiry - created_at` off the new row instead.

## The host: image, driver, and which updater is armed

- **The host is uCore `stable-nvidia-lts`, immutable and rpm-ostree managed.** `/usr` is read-only, so
  host-level tools go in `~/.local/bin` (which is where `sops` and `age` live). Host configuration
  belongs in `host/butane/ucore.bu` - anything applied only over SSH is undocumented state that the
  next reinstall loses. Ignition runs **once, at first boot**, so editing `ucore.bu` does not change
  the running machine; a change has to be applied by hand *and* committed there.
- **`-lts` is the NVIDIA DRIVER branch, not an LTS kernel**, and this is easy to get backwards.
  Both deployments run the identical kernel (`7.1.4-200.fc44`); the rebase moved the driver
  **610.57.04 -> 580.173.02**, NVIDIA's production branch, as deliberate conservatism rather than in
  response to a fault. `rpm-ostree db diff` is what proves it. Anyone "fixing the documentation" by
  reverting the tag to `stable-nvidia` would silently reinstall 610.
- **Zincati and `bootc-fetch-apply-updates.timer` are MASKED, not merely disabled.** Three updaters
  are installed and exactly one may be armed - two would each write a deployment into a `/boot` that
  holds two kernels, and the loser fails overnight with nobody watching. Masking matters because
  `disable` only removes the `.wants` symlink and a `Wants=` elsewhere silently re-enables it, the
  same trap that had `home-server-promote` starting Tdarr every 10 minutes. Masking zincati also
  removes `--bypass-driver` from the migration.
- **`AutomaticUpdatePolicy=stage` is uCore's own default, not something anyone set** - `/etc/rpm-ostreed.conf`
  is byte-identical to `/usr/etc/`. It is restated in `ucore.bu` anyway so the policy is a decision
  in this repo rather than an inherited default that can change underneath it. The only deliberate
  act was enabling `rpm-ostreed-automatic.timer`, whose preset is `disabled`.
- **The OS image ref is `ostree-image-signed:docker://`.** `/etc/containers/policy.json` ships from
  the image with a `sigstoreSigned` scope for `ghcr.io/ublue-os` and both cosign keys in
  `/etc/pki/containers/`, so this needed no file changes - only a rebase. Do **not** ship your own
  policy or key through Ignition: it becomes a permanent `/etc` override that ostree preserves, so a
  ublue key rotation would pin you to a dead key and every update would fail silently. Note the
  `docker` transport has a `""` -> `insecureAcceptAnything` catch-all, which is why ordinary
  container pulls work unverified; a typo'd scope would fall through to it and verification would
  silently pass. `podman image trust show` prints the scope that actually matches.

## Container auto-update, and the rollback it rests on

- **Images follow tags and `podman-auto-update` runs nightly** (since 2026-08-13). Digest pinning was
  dropped because nothing maintained it - thirteen of eighteen images were three months old. See
  `stacks/README.md` for the tag choices, which are the remaining risk control. Two things about it
  are load-bearing and non-obvious:
  - **`Notify=healthy` is what makes the rollback fire.** auto-update restores the previous image
    only if the unit fails to **start**, and systemd otherwise calls a container started the moment
    it runs - so a broken-but-running image passes and nothing is restored. Proven by pointing a
    test unit at a deliberately broken image and watching the journal restore the old one.
    **What it cannot protect is anything that migrates its datastore on start** - see the entry
    two below, where this bullet is the direct cause of the longest outage recorded here.
  - **auto-update does not trigger a `.build` unit.** Caddy is `AutoUpdate=local`, which notices a
    new image without producing one, and a `.build` unit only runs when its image is absent - so
    without `home-server-caddy-build.timer` Caddy alone would never update. That unit also needs
    `Pull=newer` in `caddy.build`, because podman build's default pull policy is `missing` and it
    would otherwise reuse a stale local `caddy:2` for ever while succeeding in four seconds.
- **A ROLLBACK RESTORES THE IMAGE AND CANNOT RESTORE THE DATA, so `Notify=healthy` protects nothing
  that migrates its datastore on start.** That bullet is the safety net this whole tag-following
  design rests on, and on **2026-08-19** it was the direct cause of a nine-and-a-half-hour outage of
  the service gating **every** sign-on here. The sequence is worth having in full, because every
  step in it is individually correct:
  - **00:14:50** auto-update pulls Pocket ID **2.14.0**. It starts, **migrates its SQLite schema** to
    `20260814120000`, logs `Server listening`, registers its cron jobs and completes a SCIM sync -
    i.e. it is up and serving.
  - **The startup probe never passes.** 2.14.0 **removed curl from its Dockerfile** (*"remove
    unnecessary curl dependency from Dockerfile"*, commit `987d1a8`) and the quadlet probed with
    `curl -fsS http://localhost:1411/healthz`, so it exited **127**. Sixty retries at 5s expire,
    `Notify=healthy` never fires, systemd kills the unit at **5min 12.9s** -
    `Failed with result 'protocol'`.
  - **00:20:03** auto-update does exactly what it is designed to do and re-tags **2.13.0** onto `:v2`.
  - **00:20:04 onwards** 2.13.0 refuses the migrated database - *"database version (20260814120000)
    is newer than application version (20260802120000), downgrades are not allowed"* - and exits 1
    every five seconds. Restart counter **6108** by the time it was found, in a browser, as a 502.

  Four things follow, and the first is the general one:

  - **The rollback is a safety net for STATELESS upgrades only.** Restoring an image cannot
    un-migrate a database, so for anything with forward-only migrations a rollback converts a failed
    start into a **permanent** deadlock that no restart clears. Pocket ID, the \*arr apps, Jellyfin
    and Tdarr all migrate on start. Nothing here detects it and nothing can undo it: the remedy is
    always to go *forward* to the version matching the schema, never back.
  - **`ALLOW_DOWNGRADE=true`, which the error message itself suggests, is the WRONG lever.** It does
    not restore the old version's compatibility - it lets that version destructively rewrite the
    schema.
  - **A HEALTH PROBE THAT SHELLS OUT TO `curl` IS AN UNDECLARED DEPENDENCY ON A BINARY THE IMAGE
    MERELY HAPPENS TO SHIP**, and its absence is indistinguishable from the application being down.
    This is the **second** time an image dropped curl here - `bin/collect-metrics.py`'s `api_get`
    already falls back to wget because gluetun and jellyseerr ship only that. **Prefer the image's
    own declared `HEALTHCHECK`**, which `skopeo inspect --config` reads without pulling. Pocket ID
    has shipped `CMD ["/app/pocket-id", "healthcheck"]` all along and the quadlet was overriding it
    with something strictly worse; `gluetun.container` already had the right shape. **Ten other
    quadlets still probe with `curl` and eight with `wget`.**
  - **Detection worked, and is not what failed.** `containers.units_active` - added the day before,
    for the Caddy outage below - reported `quadlet service(s) NOT running: pocket-id.service`
    `(activating)`, and `CheckFailing` went **critical in Alertmanager at 00:55:02Z** and stayed
    there. The gap was between the notification and anyone acting on it, which is a different
    problem from the ones this file usually records.
- **The nightly prune does not eat the rollback.** The shipped `podman-auto-update.service` runs
  `podman image prune -f` afterwards, but a superseded image keeps its repository digest and is
  therefore not *dangling* - verified: every pre-update image survived. Only `prune -a` would remove
  them, so **never run that**; the previous image in local storage is the only rollback there is.
- **THAT SAME PRUNE FAILS THE UNIT, AND THE FAILURE NAMES THE ONE COMPONENT THAT WAS WORKING.**
  A `.build` unit interrupted mid-run leaves a **buildah working container** in storage. It holds
  the build-cache layer it was made from, so that image is both dangling *and* in use, and
  `podman image prune -f` exits **125** on it rather than skipping it. podman ships that prune as
  `ExecStartPost=` on `podman-auto-update.service`, and an `ExecStartPost` failure fails the unit -
  so on 2026-08-17 and 2026-08-18 `podman auto-update` exited **0**, all eighteen containers
  updated correctly, and systemd reported the updater broken:

  ```
  Main PID: ... (code=exited, status=0/SUCCESS)          <- the update
  Control process exited, code=exited, status=125/n/a    <- the prune
  Error: image used by 06fc6c080d43...: image is in use by a container
  ```

  Seven had accumulated across two occasions, four of them stamped inside the reboot transition of
  the 2026-08-16 unattended window. They held 2.1 GB of dangling images and blocked **12.1 GB** of
  reclaim, and nothing measured any of it - the only visible signal was `containers.failed_units`
  naming `podman-auto-update.service`, three scripts from the cause and pointing at the wrong
  component. Two changes, and **neither works without the other**:
  `host/systemd/podman-auto-update.service.d/` makes the prune non-fatal, because housekeeping that
  can be skipped for a night must not overrule the update `Notify=healthy` protects; and
  `containers.storage_orphans` WARNs on the leftovers directly, which is what makes the first a
  correction rather than a silencer. **`ExecStartPost=` must be cleared with an empty assignment
  before the `-` form is added** - it is a list directive, so a drop-in that only adds appends, and
  the original fatal line still runs first. Clear them with `podman rm --storage <name>`; **buildah
  is absent on uCore**, so `buildah rm` is not the tool. Note this does not reopen the bullet above:
  it is still `prune -f`, never `prune -a`.
- **uCore ships NVIDIA's own `nvidia-cdi-refresh.{path,service}`**, writing `/run/cdi/nvidia.yaml` on
  tmpfs, with the `.path` unit watching `modules.dep` and `nvidia-ctk` so a driver change regenerates
  the spec with no reboot. `ucore.bu` used to define a second unit writing `/etc/cdi/nvidia.yaml`.
  The files were byte-identical, which is exactly why it was invisible - but a spec names the driver
  version in dozens of paths, so the first driver-changing update would have left two files defining
  `nvidia.com/gpu=1` with different library paths, which the resolver **rejects rather than merges**.
  Both Jellyfin and tdarr-node-01 consume that device. Removed 2026-08-13; `bin/verify-host.sh`
  asserts exactly one spec exists and that it names the running driver.

## `/boot` holds two slots and cannot be grown

- **`/boot` costs one slot per distinct KERNEL+INITRAMFS, not per deployment**, holds exactly two
  (2 x 146 MB + 11 MB GRUB = 303 MB of 350 MB), and **cannot be grown** - `nvme0n1p4` is XFS, which
  cannot be shrunk by any tool, so enlarging it means repartitioning the disk that carries `config/`.
  **Measured rather than inherited on 2026-09-08**: `sgdisk -p` reports *"Total free space is 0
  sectors"*, p4 begins on the sector after p3 ends and p2 (the 127 MiB ESP) on the sector before it
  begins, so there is not a byte of slack anywhere on the disk. The slot is 145.3 MiB exactly -
  initramfs 133,486,447 bytes and vmlinuz 18,857,448 - and `ostree-finalize-staged` prints what it
  wants before it writes: *"bootfs is sufficient for calculated new size: 152.3 MB"*.
  Corrections learned by doing it wrong, on 2026-08-14, again on 2026-08-16, and again on
  2026-09-08 - this line said "five" while eight followed it:
  - **`ostree admin pin 0` is wrong whenever something is staged.** Index 0 is then the *staged*
    deployment and the command fails with `Cannot pin staged deployment`. Derive the booted index:
    `rpm-ostree status --json | jq '[.deployments[]] | map(.booted) | index(true)'`.
  - **Pinning the booted deployment is free only until you reboot.** It already owns the slot it
    runs from - but if the deployment you boot into carries a different initramfs, the pin is
    suddenly holding a second full slot. **A firmware bump alone is enough**: the signed rebase
    changed no kernel package, only `linux-firmware` 20260622 -> 20260810, and `/boot` went 171 MB ->
    **26 MB** free until the old deployment was unpinned and `rpm-ostree cleanup -r` run. So
    unpinning after verifying is not tidying, it is what lets the next update write its kernel.
    Reproduced exactly on the 2026-08-14 reboot: 171 -> 26 -> 171 MB.
  - **`rpm-ostree db diff` CANNOT TELL YOU WHETHER A SLOT IS NEEDED, and reading it as if it
    could is how the bullet above gets talked out of.** On 2026-08-24 the staged deployment
    diffed against the booted one as `perl-URI 5.35 -> 5.36` plus one added noarch package:
    no kernel, no firmware, same `kernel-7.1.6-201.fc44` in both, and `regenerate-initramfs`
    false on every deployment. Every visible signal said "this needs no new boot entry". The
    initramfs was rebuilt anyway - different ostree object, different sha256, and a size
    differing by **one byte** (133486447 against 133486446) - so the bootcsum differs and
    finalizing it writes a full 146 MB slot into 26 MB of free space.
    **uCore rebuilds the initramfs on every image build**, so a *content* diff of the packages
    is simply not the question. The question is whether the two deployments' kernel and
    initramfs are the same objects, and the only honest way to ask it is to compare them:
    `sudo sha256sum /ostree/deploy/*/deploy/<checksum>.0/usr/lib/modules/<kver>/initramfs.img`
    for the booted and the staged one. A staged deployment has no `/boot/loader/entries/`
    entry yet - it is written at finalization - so the absence of a third entry proves nothing
    either. `bin/reboot-host.sh`'s gate is right to refuse on "something is staged" alone.
  - **A low `/boot` WITH something pinned is a different finding from a low `/boot` on its own**, and
    `verify-host.sh` now distinguishes them: the first is a WARN naming the remedy, the second is a
    FAIL. Conflating them cost a false alarm on the first scripted reboot - the pin the script had
    just set tripped the check, and the script concluded the new deployment was bad and recommended
    a rollback. **`bin/reboot-host.sh` gates on `verify-host.sh --greenboot`, not the full battery**,
    for the same reason: containers, backups and the checkout can all be unhealthy for reasons a
    rollback would not fix.
  - **UNDER `--greenboot` IT IS A WARN WHATEVER THE CAUSE, pinned or not, and that was learned the
    expensive way.** The bullet above narrowed the FAIL to "low `/boot` with nothing pinned" and
    stopped there, which left the general case wrong: **a rollback cannot fix a full `/boot`, it
    makes it worse**, because the deployment being rolled back to needs a slot of its own. On
    2026-08-16 the unattended window applied a deployment, three deployments accumulated, `/boot`
    hit **26 MB**, this check FAILed and greenboot rejected a **perfectly healthy boot** - then
    could not act on its verdict: *"Boot counter exhausted but no rollback trigger set - manual
    intervention required"*. `rpm-ostree cleanup -r` reclaimed it to 171 MB, the same figure as
    2026-08-14. Nothing is lost by softening it there: the full battery still FAILs hourly into the
    MOTD and `status.json`, and **both reboot paths refuse on their own `df`** - each re-checks
    `/boot` itself against its own `BOOT_MIN_MB=160`, independently of the battery. (Since
    2026-08-17 `bin/reboot-host.sh` hard-gates its pre-flight on `--greenboot` rather than the full
    battery, and prints the rest; that `df` is what still covers `/boot` there.)
  - **`rpm-ostree cleanup -r` removes TWO deployments, not one**, when something is staged: it takes
    the pending update along with the rollback (`deployment count change: -2`), and `greenboot.armed`
    then warns "only 1 deployment, nothing to roll back to" until another stages.
  - **AND THE UPDATE IT TOOK DOES NOT COME BACK ON ITS OWN.** This entry used to say "nothing is
    lost - `rpm-ostreed-automatic.timer` re-stages nightly", which was assumed rather than measured,
    and is false. After the 2026-08-16 `cleanup -r`, the next two automatic runs staged **nothing**,
    the later one exiting in 9 seconds, while a newer amd64 manifest sat on ghcr.io throughout.
  - **`cleanup -r` CANNOT RECLAIM A SLOT HELD BY A PENDING DEPLOYMENT**, which is the case that
    looks identical from `df` and is not. `-r` removes the **rollback**; a deployment that was
    finalized and then not booted sits at index **0**, is not a rollback, and the command exits 0
    reporting *"Deployments unchanged"*. Seen on 2026-08-18 with `/boot` at 26M. The remedy there is
    to **boot it** - see the GRUB fallback entry below - after which it becomes the booted
    deployment, the old one becomes a real rollback, and `cleanup -r` frees the 146 MB.

## The nightly OS updater can silently skip a real update

- **`rpm-ostree upgrade --check` CAN BE WRONG, AND THE NIGHTLY UPDATER BELIEVES IT.** This is the
  mechanism behind the entry above, and it was measured rather than reasoned about: on 2026-08-17,
  within the same minute, `rpm-ostree upgrade --check` reported *"No updates available"* (exit 77)
  and `sudo rpm-ostree upgrade` **staged an update immediately**. The tool warns about this itself -
  *"Note: --check and --preview may be unreliable"*, rpm-ostree issue 1579 - and the consequence is
  not cosmetic, because `rpm-ostreed-automatic.service` is driven by the same check and had
  therefore been skipping a real update every night, in 9 seconds, exiting 0. **So the host can stop
  taking OS security updates indefinitely while every signal reads green.**
  `deploy.update_timer` and `deploy.update_run` prove the timer is armed and that it ran; neither
  can see this, and both were green throughout. `deploy.image_digest` is the check that closes it -
  see the digest trap below, which is the part that is easy to get wrong. **The remedy is
  `sudo rpm-ostree upgrade` by hand**; it worked first try here, and neither `cleanup -m` nor a
  re-`rebase` was needed.

## Checks that could not see the thing they measured

- **`conduct verify` cannot tell a change that broke the gate from a gate that was already broken,
  and it reports both as the phase's fault.** It runs the full `make check` on base+commit in a
  pristine tree and has no reading of the base ALONE, so the two causes are indistinguishable in the
  only output it produces. Measured on the fleet's first real ship run, 2026-08-24: refused for
  `e2e/tests/records/file-download.spec.ts`, which **GitHub Actions reports green on the identical
  base commit** - including the very commit that added the test - and whose subject is a
  `Content-Disposition` filename that a diff of one file under `api/tests/` cannot reach. The
  approval card said the phase failed. It did not; the fleet runner and GitHub Actions disagree
  about that test, and nothing in this design can say so. **WHY they disagreed was answered on
  2026-08-29 and it was the runner's fault, not upskald's** - see "A browser under the C locale
  keeps only the names it could have guessed" at the end of this file. The base comparison was
  still the right thing to build: it is what stopped five days of rounds being blamed for it. **CLOSED 2026-08-24, and the sentence that
  used to end this entry was wrong.** It said a recorded base result was "only cheap as a by-product
  of something already running", which assumed the gate would have to run on every dispatch. It does
  not: the base is measured only when the head gate has ALREADY failed, and it rebuilds the same
  worktree, so `keep_untracked` survives and `make install` is a near no-op. A passing verification
  costs nothing at all; a failing one goes from ~14 minutes to ~20.
- **THE BASE COMMIT WAS THE ONE THAT ADDED THE FAILING TEST**, which is the whole finding in one
  line: `e2406a4f test(e2e): Cover the file upload and download round trip` sat directly under the
  phase's `e4aba978 test(api): Cover the cursor pagination primitives`. A test added on `main` was
  failing in the runner and passing in CI, and a pagination test was refused for it.
- **The comparison is the failing `make` TARGET, and the FIRST match in the log is the one that
  matters.** Make prints one line per level as a failure propagates outward, so `make[1]: *** [...:
  e2e-test] Error 1` precedes `make: *** [...: check] Error 2` and the outermost is always the
  uninformative one. Exit codes would have said `2` on both sides of every comparison; test names
  would have been a parser per test runner, three of them, against formats nothing here controls.
- **`None` IS NOT A TARGET AND MUST NOT MATCH ANOTHER `None`.** A gate killed by the 5400s ceiling,
  an OOM or a container that never started leaves a log with no make failure line at all, so
  `head_target == base_target` is True for two runs that each died of something nobody measured -
  and it reads as agreement, on the one code path that publishes without a passing gate.
  `dispatch.judge_base` is a pure function so that rule can be asserted without a container.
- **Measuring the base DESTROYS the head tree, because it rebuilds the same directory.** That is
  what makes it affordable and it inverts an ordering: the Playwright artifacts and the
  after-the-gate clean check are both read out of the head tree first, and written the obvious way
  round they would each come back empty and read as "nothing to report".
- **A cached gate result is keyed on the RUNNER IMAGE as well as the base.** The toolchain, the
  browser and the interpreters all live in that image and a timer rebuilds it, so a reading under a
  different image answers a different question - and no version string anywhere would have said so.
  A seven-day expiry sits on top, because `make install` resolves from the network under a lockfile
  that did not change.
- **This does not distinguish a flaky test from either cause.** A test that fails on head and passes
  on base still refuses and still blames the phase. A retry would hide flakes rather than find them,
  so there is none.
- **The pinned base held on its first live exposure.** `origin/main` advanced from `e2406a4f` to
  `6268220f` while that same run was in flight, and the diff stayed measured against the base the
  phase was dispatched with. That is the trap `run.base_sha` exists for, and it is the first time it
  had a chance to fire.
- **`verify.preserve` earned itself on first use.** The e2e refusal above left 4.8 MB of `trace.zip`,
  `video.webm` and `error-context.md` beside the log, out of a tree `reconcile` would have reaped
  two hours later. Without it the finding above would have been a one-line assertion message and the
  disagreement with CI would have been unprovable.
- **A CHECK THAT COUNTS THE UNIT EXECUTING IT WILL BLOCK THE REMEDY FOR ITS OWN CONDITION**, and
  `host.failed_units` did exactly that. `greenboot-healthcheck.service` is what execs
  `verify-host.sh --greenboot`, and a failed unit stays failed for the rest of the boot - so one red
  boot made that check FAIL for ever after, which made `--greenboot` exit 1, which made
  `bin/reboot-host.sh` and `bin/reboot-when-staged.sh` both refuse. **The reboot they were refusing
  is precisely what clears the runtime state.** Escaping it took `systemctl reset-failed` by hand on
  2026-08-16, after the underlying cause was already fixed. That unit is now filtered from
  `host.failed_units` **under `--greenboot` only**, which costs nothing: whatever made greenboot fail
  is measured by that same battery in that same run and reported directly, so the failed unit adds
  no information - it only carries a verdict past the point where its cause was repaired. At real
  boot time it is `activating` rather than `failed`, so the filter is a no-op there and only affects
  the later gated runs, which is where it bit. Same shape as the phantom units the rename left
  behind, and as the self-liveness trap `verify-host.sh` documents about its own timer.
- **THE HOURLY BATTERY SPENT THREE MINUTES A RUN ASKING EVERY REGISTRY A LOCAL QUESTION.**
  `update.policy_count` counted containers carrying an auto-update policy by running
  `podman auto-update --dry-run` - which contacts **every registry for every container** to work
  out whether a newer image exists. Measured 2026-08-18: **3m02s wall against 4.2s of CPU**, i.e.
  essentially the entire runtime of the battery, all of it network wait. Hourly, that is ~500
  registry round trips a day for a number that changes only when a quadlet does - and
  `bin/reboot-host.sh` runs the full battery in its pre-flight, so a human waited three minutes
  for it at the moment they wanted an answer. The policy is a **label**
  (`io.containers.autoupdate`, set from `AutoUpdate=`), so it reads locally in **0.055s**.
  - **It is now exact rather than `>= 20`**, with both sides derived from `stacks/` - the same
    authority `containers.units_active` and the topology lint use. A floor is a magic number
    someone has to remember when a service is added, and this one silently tolerated three
    missing policies.
  - **`podman ps -a`, deliberately**: `podman auto-update` only ever saw RUNNING containers, so
    the number read 21 instead of 23 while caddy and dashboard were down - moving for a reason
    that had nothing to do with what it claims to measure. Whether a container is running is
    `containers.units_active`'s question.
  - **`$repo` WAS READ SEVERAL HUNDRED LINES BEFORE IT WAS ASSIGNED**, found immediately after.
    It lived in the Checkout section, below two checks that now read it; under `set -u` the
    command substitution failed into an empty string and `update.policy_count` reported **"not
    measured"**. A check reading inconclusive from a variable that does not exist yet is the
    quietest way for one to stop measuring - it is not even a WARN. It is defined at the top now.
- **CADDY WAS DOWN FOR 35 MINUTES AND THE BATTERY REPORTED "22 containers up, none unhealthy".**
  The sharpest instance yet of the pattern this file keeps rediscovering, and it took every
  public service down while every signal read green. `caddy-build.service` failed on the
  truncated `policy.json`, so systemd skipped `caddy.service` entirely - *"Dependency failed for
  caddy.service"*. Three checks looked straight at it and none could see it:
  - **`containers.failed_units` counted zero, correctly.** A dependency failure leaves the unit
    `inactive (dead)`, **not `failed`** - there was nothing in a failed state to count. This is
    the one that looks like it should have caught it and cannot.
  - **`containers.healthy` counted what IS running.** A container that never started is not
    unhealthy, it is **absent**, and absent is indistinguishable from "not part of this stack".
    It cheerfully reported 22 up and none unhealthy while the number should have been 24.
  - **`routes.*` only runs under `--routes`**, which is not the hourly path.
  - **The fix is to compare against what SHOULD run**, and the expected set comes from the unit
    files in `stacks/` rather than a list in the script - a hand-maintained roster is the most
    driftable thing here and would need editing in lockstep with every new service.
    `containers.units_active` is that check. Verified by stopping a service: `failed_units` and
    `healthy` both stay green and only the new one fires.
- **`routes.ntfy` ASKED FOR `/`, WHICH IS NTFY'S PUBLIC WEB UI**, so it answered 200 whether the
  instance was deny-all or wide open. The check could therefore only ever FAIL on a correctly
  configured server, and could never have detected anonymous access being opened - a check that
  is wrong in both directions at once. The property lives on a **topic** path, where deny-all
  answers 403 to anonymous including for a topic that does not exist. Measured: `/` -> 200,
  `/home-server/json` -> 403, `/verify-host-probe/json` -> 403.
- **`ContainerRestartLoop` COULD NOT FIRE, AND HAD NEVER BEEN ABLE TO.** It read
  `home_server_container_restarts_total`, which the collector took from podman's per-container
  `Restarts` field - and a quadlet **recreates the container on every unit restart**, so the counter
  resets each time round a loop rather than accumulating. Measured against the one event it was
  written for: through all 6,224 of Pocket ID's restarts on 2026-08-19 the series read **0**, for
  nine and a half hours. The rule was `increase(...[1h]) > 5` against a gauge that is structurally
  pinned at zero. `source_units()` now reads systemd's `NRestarts`, which belongs to the **unit** and
  therefore outlives the containers it creates, and the rule is `UnitRestartLoop`. The old series is
  kept, because it does say one thing the new one cannot - a container restarting *without* its unit
  restarting - but its help text no longer claims to be the restart count. **The general shape: a
  counter that resets is not a counter, and the reset condition here was the exact condition being
  measured.**
- **`Restart=always` AT `RestartSec=5` CANNOT REACH SYSTEMD'S START LIMIT, SO NO UNIT HERE EVER GAVE
  UP.** The shipped ceiling is 5 starts in 10s; five-second spacing produces at most two, so the
  limit was arithmetically unreachable on all 23 quadlets and none of them set their own. Pocket ID
  oscillated between `failed` and `activating` 6,224 times over nine and a half hours rather than
  coming to rest. **This was NOT a detection failure and must not be recorded as one** -
  `containers.units_active` and `containers.failed_units` both went FAIL within the hour and stayed
  there, and `CheckFailing` went critical. What was missing was an end state: `StartLimitIntervalSec=600`
  with `StartLimitBurst=20` now stops it after ~100 seconds, which is what makes `home_server_unit_state`
  worth reading, and a slow dependency at boot still gets twenty attempts before it counts.
- **ALERTMANAGER WAS A DESTINATION AND NEVER A SCRAPE TARGET, SO THE LAST HOP TO THE PHONE WAS
  UNMEASURED.** It appears in `prometheus.yml` under `alerting:`, which makes it somewhere to *send*
  alerts - a different relationship from being collected from, and the two look alike enough in that
  file that nobody noticed. The consequence is precise: `alertmanager_notifications_failed_total` is
  exactly the 401-against-the-read-only-mount that `alertmanager.yml` warns about **in its own
  comments**, and it existed nowhere anything could read it. `AlertDeliveryFailing` covers
  Prometheus -> Alertmanager and was the only hop watched, of four.
  **It is also why 2026-08-19 cannot be reconstructed.** Four critical alerts fired continuously
  from 01:00 to 09:30; `ntfy-alertmanager` does not log the webhooks it receives, so there is no
  record on this host of whether a single page was delivered - and both counters that could have
  said so were reset by a restart before anyone looked. Now scraped, with `AlertBridgeFailing` and
  `metrics.alert_bridge`, plus a `Watchdog` that always fires at a 24h repeat so a **silent** phone
  means a broken chain rather than a quiet stack.
- **THE ONE JOB THAT PROVES THE BACKUPS RESTORE WAS THE ONE JOB WITH NO RECORD.** Every other leg
  writes a marker and `verify-host.sh` grades it - `local_at`, `offsite_at`, `offsite_pruned_at`,
  `offsite_policy_ok_at`, `tsdb_snapshot_at`, `pre_update_db_at`. `bin/verify-restore.sh` wrote
  nothing, so "nobody has run this since March" and "this ran last night" were the same observable
  state. CLAUDE.md states the rule in the abstract - an automated job needs a durable record of its
  last success - and this was the job it had never been applied to. **`RestoreNeverProven` keys on
  the CHECK and not on the marker's age**, because a staleness rule needs the series to exist and the
  state that has to be covered is a marker never written at all.
  **Running it immediately found something.** `bin/verify-restore.sh` with no arguments verifies the
  WORKSTATION's copy at `~/backups/home-server` - the third copy, written by hand by
  `bin/backup-config.sh` - and its newest snapshot was **2026-08-15**, four days old and predating
  ntfy, so it FAILed on a missing `ntfy/auth.db`. Nothing tracks the freshness of that third copy:
  `offsite_pruned_at` records the workstation's *prune*, and there is no marker for the copy itself.
- **A DUMP OUTLIVES ITS OWN ACCURACY, AND TWO CORRECT DECISIONS ARE WHAT MAKE IT DO SO.**
  `windmill-db` is Postgres, so it is excluded from the file copy and captured by `pg_dumpall` into
  the shadow tree instead. Two properties that are right on their own combine badly: the shadow tree
  is **deliberately never deleted** between runs, so restic only transfers what changed, and
  `--filter='protect /windmill-db/'` **deliberately keeps last night's staged copy**, so
  `--delete-excluded` cannot remove it. Together they mean that if the database stops, its last dump
  stays in both places and is re-snapshotted every night, **indefinitely, looking exactly like a
  fresh one**. A restore verification would pass on it a year later.
  The split is the fix, and it is why the two halves live in different scripts on different machines:
  `bin/verify-restore.sh` asserts only that a dump EXISTS and is whole - present, ends with
  pg_dumpall's own `-- PostgreSQL database cluster dump complete`, carries a `CREATE ROLE` - and says
  nothing about age. `backup.windmill_dump_age` asserts recency, on the server, because that is the
  only place where "is the container even running" can be answered. **The marker is therefore written
  by `bin/snapshot-databases.sh` and only on a real dump**, never on a skip: it is the one place that
  can tell the two apart, since the exit status cannot and neither caller can.
  It also NOTEs rather than warns when `windmill-db` is down, because a stopped database is
  `containers.units_active`'s finding and a second WARN would only block the reboot window over
  something a reboot does not fix.

- **And `LoadState` cannot tell you whether that unit file exists.** Found on 2026-08-21 while
  teaching `conduct` to place itself in the slice: **systemd SYNTHESISES slice units on demand**, so
  `systemctl --user show app-agents.slice -p LoadState` returns `loaded` on a workstation that has
  never heard of it, while a missing `.service` on the same machine correctly returns `not-found`.
  The discriminator is `FragmentPath`, which is empty exactly when no file backs the unit. This is
  the same fact as the entry above seen from the querying side: there is nothing to fail, so nothing
  fails, and the obvious check reports success.

- **`systemctl show` reports a unit that does not exist as `inactive`, with exit status 0.**
  Identical output to a real unit sitting idle - `LoadState=not-found` is the only difference, and
  nothing forces you to ask for it. So any hand-maintained list of units to watch is a check that
  stops working silently the moment a name is renamed or misspelt: it reads "nothing is busy" for
  ever and can never fire. `conduct`'s refusal cascade fetches `LoadState` and `ActiveState` in one
  round trip for that reason, treats `not-found` and `masked` as faults in the LIST rather than as
  states of the host, and `conduct doctor` resolves the whole watchlist on demand. **The faults are
  reported and never refused on**: a wrong name must be loud without wedging the fleet, which would
  trade a blind gate for a stuck one. `is-active` is worse and not the fix - its exit codes are not
  uniform, 3 for real-but-inactive against 4 for missing.

- **Asking `rpm-ostree` a question starts the daemon you were asking about.**
  `rpm-ostreed.service` read `inactive`; after a single `rpm-ostree status` it read `active` /
  `running` and stayed that way. It is D-Bus-activated, so **a monitor polling that unit's
  `ActiveState` to decide whether an OS update is in progress flips itself to "busy" on its own
  first poll**, and then stays busy. The question that survives being asked is the `transaction`
  field in `rpm-ostree status --json` - `null` when idle, however often it is read - or the
  `ActiveTransaction` property on the Sysroot object. `rpm-ostreed-automatic.service` is safe to
  poll and is the complementary signal, being the unit that actually stages a deployment.

- **Two `RemainAfterExit` oneshots read `active` for the entire boot while being permanently idle**:
  `greenboot-healthcheck.service` and `ostree-remount.service`. That is the exact mirror of the
  oneshot trap `bin/reboot-when-staged.sh` records - there a oneshot was `activating` for its whole
  working life and never `active`; here one is `active` for the whole life of the boot having
  finished in seconds. Anything treating `active` as busy would refuse for ever, so `conduct` keeps
  an explicit never-watch list with a test rather than widening its allowlist.

- **A `Slice=` naming a slice with no unit file does not fail - systemd instantiates it with
  defaults, and every signal reads correct.** `host/systemd/app-agents.slice` is the aggregate
  ceiling the coding-agent fleet runs inside, and the only thing that bounds it: its phase runners
  are `podman run --rm`, so their count is a variable and no sum of per-unit ceilings can reach it.
  If the unit file is not symlinked into `~/.config/systemd/user/`, systemd creates the slice
  anyway, with no limits at all - and every member then starts, stays healthy, stays fully observed
  by Prometheus and is contained by nothing. **This is the `io`-delegation failure one directive
  over**, which was inert here for months for the same reason: the directive is accepted and does
  nothing. `agents.slice_limits` is what closes it, and it reads `memory.max`, `memory.high`,
  `cpu.max`, `io.weight` and `pids.max` back out of the cgroup rather than out of the unit file -
  `systemctl --user show` would report what the file SAYS, which is the half that was never in
  doubt. It asserts they are *set*, not their exact figures, because an exact assertion would be a
  second copy of the slice in a place nothing reconciles. Unlimited spells itself differently per
  controller and all five spellings were read off this host: `max`, `max`, `max 100000`,
  `default 100`, `max`.
  **The symlink loop in `host/systemd/README.md` globs by EXTENSION, which is its blind spot.** It
  was `*.service *.timer` and was widened to `*.slice` in the same commit. A glob cannot drift
  within the extensions it names and is completely blind outside them - and the README's own
  argument for globbing ("a glob cannot drift") reads as though it covers this, and does not.
- **The collector's cgroup join was flat, so the first unit ever placed in a slice would have gone
  dark.** `bin/collect-metrics.py` built one path, `CGROUP + "/" + unit`, where `CGROUP` ends in
  `app.slice` and `unit` is podman's own `PODMAN_SYSTEMD_UNIT` label. `Slice=app-agents.slice` puts
  the cgroup one level deeper, `os.path.isdir` misses, and the container is counted in
  `home_server_container_identity_unresolved` and otherwise dropped. **What is lost is 32 of
  `windmill-db`'s 43 series** - working set, rss, cache, the inactive/active split,
  pgscan/pgsteal/refault, both memory ceilings, all four `memory.events`, CPU, PSI for three
  controllers, `io.stat` per device, pids. The 11 that survive are the ones `podman ps` and
  `systemctl` answer, so the container looks entirely normal on every other signal.
  `_unit_cgroup()` resolves it: the flat path first, so nothing that resolves today can move, then
  **one level** of `*.slice`. One level rather than a walk because systemd derives the hierarchy
  from the dashes in the name, so the depth is knowable - and because a recursive search would also
  match the `libpod-payload-<id>` cgroup nested INSIDE the directory being looked for, which is a
  different set of numbers that would look entirely plausible.
  **Not `/proc/<pid>/cgroup`, which is the obvious authoritative answer and is wrong here.**
  `torrent-infra` reports the POD's cgroup, `user@1000.service/user.slice/user-libpod_pod_<id>/...`,
  which contains its unit name nowhere; the flat join resolves it to `app.slice/torrent-pod.service`,
  the unit's own cgroup. Switching would have silently changed what the four pod members' numbers
  mean while every one of them kept reporting.

- **"A container" meant "a quadlet" everywhere, and six readers each assumed it away differently.**
  `conduct` starts its phase runners and their datastores with `podman run --rm`: no
  `PODMAN_SYSTEMD_UNIT`, a lifetime of minutes, and a name carrying a worktree id. Measured with one
  throwaway busybox on `net-agents`, against the code as it stood: `home_server_container_identity_
  unresolved` went 0 -> 1 (a counter whose help text says that means the join has broken, and which
  the Services page renders as *"N container(s) could not be mapped to a systemd unit, so they are
  absent from this table"*); `home_server_containers` went 25 -> 26; `containers.healthy` reported
  *"26 containers up"*; and two `home_server_container_network_*` series appeared labelled with the
  throwaway's name. **The `container` label had exactly twenty-five values and had never grown.**
  The skips are keyed on the PRESENCE of `io.home-server.ephemeral`, never its value: a bare
  `--label io.home-server.ephemeral` yields `""`, and a truthiness test would read that as "not
  ephemeral" and silently restore all of it. `podman ps --filter label=<key>` matches on presence
  too, so the shell and the Python agree without either restating the rule.
  **The two collector skips look identical and are different bugs.** `source_containers` already
  emitted nothing for an unlabelled container, so its damage was purely the lying counter;
  `source_container_network` has no unit check at all, so its damage is real cardinality - and
  retention here is **400 days** while `metrics.series_count` grades `prometheus_tsdb_head_series`,
  live series only, compacted out after about two hours. **The budget check cannot see persisted
  churn**; only `metrics.tsdb_size`, at its 18 GB ceiling, would ever notice.
- **Three of those seven readers are closed by a flag rather than by code, and that is the better
  fix.** `containers.healthy`, `containers.probe_binaries` and `logs.healthcheck_events` all read
  the health *state* of whatever `podman ps` returns, and only misbehave when a container inherits a
  `HEALTHCHECK` from its base image - which the fleet's datastores plausibly do and nobody controls.
  `--no-healthcheck` on every `podman run` `conduct` issues closes all three at the source, where
  three defensive filters would each have to stay correct for ever. **`containers.healthy` is
  filtered as well anyway**, because it is the only one of the seven whose failure is a FAIL rather
  than a WARN, and a FAIL blocks `bin/reboot-host.sh` and therefore an OS security update.
  **`grep -vxF ""` matches every line**, so the subtraction has to short-circuit when nothing is
  ephemeral - otherwise the normal case filters out all twenty-five containers and PASSes with
  *"0 containers up, none unhealthy"*. The failure appears only when nothing is wrong.
- **DO NOT "FIX" THE SKIP BY GIVING A RUNNER A UNIT LABEL.** This is the trap the skips create and
  it is invisible for thirty days. `apps/dashboard/src/pages/system/HealthPage.vue` renders the **worst
  five** containers by 30-day availability, sorted ascending on
  `avg_over_time(home_server_container_running[1h])`. A runner that lived twenty minutes and emitted
  that series would score about 0% for its day, **evicting a real row from the strip for a month** -
  and the next runner would evict another. The strip's own sizing comment says "twenty containers",
  which is the assumption that quietly stops holding. Runners must stay absent from
  `home_server_container_running` entirely, which is what the skip in `source_containers` guarantees.
- **A WINDMILL WORKER'S TAGS ARE UNVERSIONED STATE THAT HOT-RELOADS, so the one-verify-lane
  invariant does not live in the file named after it.** `windmill-worker-verify.container` carries
  `WORKER_TAGS=verify`, and that is a **bootstrap**: Windmill keeps worker-group configuration in
  its `config` table - which ships with `worker__default`, `worker__native` and `worker__reports`
  already seeded, each holding an explicit `worker_tags` array - and workers watch that table and
  reload from it. Create a `worker__verify` row from the UI and it **wins, at run time, with no
  restart, and `git diff` shows nothing**. Measured with a throwaway worker before either unit
  shipped: with no such row, `WORKER_TAGS=verify` produces `custom_tags={verify}` and no row is
  auto-created - so the bootstrap works today and would be silently superseded tomorrow. One file
  enforces one container; it does not enforce what that container listens to. `agents.worker_lanes`
  reads `custom_tags` back out of the database hourly, which is the same argument
  `agents.slice_limits` makes one level up. Note also that **advertising a tag is not the same as
  being able to select it**: `global_settings.custom_tags` is Windmill's "Assignable Tags" and reads
  `["chromium"]`, so routing a flow step to this lane needs the tag added there too.
- **A WINDMILL WORKER SERVES NO HTTP, so the probe every other unit here uses does not exist - and
  the failure it would have to catch is invisible to every other reader.** `windmill --help`, read
  out of the image, documents `PORT` as the "**server**/indexer/MCP" port and `METRICS_ADDR` as EE
  only; the binary contains no `healthz` route. A worker does start an HTTP server, on a **random**
  port bound to `127.0.0.1` - measured at 42881 - which is unreachable and unpredictable. The
  tempting answer is no healthcheck at all, where `duckdns` and `unpackerr` sit. It is the wrong one
  here: these units follow a floating **patch** tag and are restarted nightly, so without
  `Notify=healthy` the auto-update rollback is decorative, and what it would miss is a worker that
  starts, registers nothing and takes no jobs - **no unit failed, no container unhealthy, nothing in
  `podman ps`, and work simply queues**. So the probe is a `psql` query asserting a fresh row in
  `worker_ping`, which makes it the only health probe on this host that asks a **second** container
  whether the first one is doing its job. `psql` is safe to depend on for the reason `curl` was in
  `windmill-server`: upstream installs `postgresql-client` **by name** in its final runtime stage.
  Two things it deliberately does not do - it does not assert the tags (that would fail a start
  after a UI change and roll back an image that was never the problem), and it does not use
  `$DATABASE_URL`, because systemd expands `$VAR` in the generated `ExecStart` from
  `EnvironmentFile=` **only**, and `DATABASE_URL` is assembled in `[Container]`, so it would reach
  podman as the empty string.
- **`worker_ping` HOLDS A ROW PER WORKER *NAME*, AND THE NAME IS REGENERATED ON EVERY START**, so
  anything that counts rows over-counts for the whole freshness window after a restart - including
  every nightly `podman auto-update`. Windmill mints `wk-<group>-<host>-<random>` at boot and never
  deletes the old row; it only goes stale. Measured immediately after a deliberate restart: two
  containers running, **four** fresh rows, and `/api/health/status` reporting `workers_alive:4`.
  `agents.worker_lanes` was written the obvious way and duly reported the verify lane as *"drifted
  to [verify verify]"* - a check firing on the thing working, which is the failure mode that gets a
  check switched off. It asserts the **set** of tag lists per lane now, never the count; the count
  is a property of there being one quadlet file per lane and `containers.units_active` already
  covers it.
- **A `chcon` is what lets a phase read its own worktree, and nothing versions it.** The runner
  bind-mounts the worktree with neither `:z` nor `:Z`: `:z` relabels the *source*, which by the
  second phase holds a 607 MB venv and a 368 MB `node_modules`, and `:Z` locks out every other
  container mounting the same tree. So the fleet root is relabelled once by hand and SELinux type
  inheritance carries it - **measured, not assumed**: a file created under a `container_file_t`
  directory comes out `container_file_t` whether `conduct` creates it from the host as
  `unconfined_t` or a phase creates it from inside a container. `chcon` is not durable, though: a
  `restorecon -R /var` or a relabelling reboot resets the tree, every phase then dies on a
  permission error naming SELinux nowhere, and `git diff` shows nothing because the label was never
  in git. The durable form needs `semanage`, in a package this host's rules argue against layering,
  so `agents.fleet_root_label` is what says the label has been undone.
- **`--security-opt label=level:s0` was specified to fix a trap this design does not have, and
  shipping it would have made containment WORSE.** The premise was that podman assigns each
  container a random MCS pair, so run 2 gets EACCES on a venv run 1 wrote - a failure that appears
  only on the second run and reads as corruption rather than as permissions. Measured over four
  consecutive containers with pairs `c540,c855` / `c85,c222` / `c38,c807` / `c42,c357`: **every file
  each one created came out `container_file_t:s0` with no categories at all, and every run read
  every earlier run's files.** The categories come from `:Z`, which relabels the mount source with
  the container's pair - the control case produced `container_file_t:s0:c282,c750` - and this design
  uses neither `:z` nor `:Z`. So the flag would have bought nothing and cost the per-container MCS
  separation that is there for free. Dropped, on the measurement, exactly as `BASE_INTERNAL_URL`
  was.
- **`isolate=true` blocks more than "other podman bridges", and the plan asserted the weaker
  claim.** It was written down that an agent could reach `https://192.168.0.100/` and everything
  Caddy fronts, because a host publish is not a bridge. Measured from an isolated bridge against a
  plain one: **Caddy's 443 and Jellyfin's 8096 both time out on the isolated network and both
  connect on the plain one.** Reaching a published port at the host's LAN address DNATs into the
  owning container's bridge, so it is a bridge-to-bridge flow after all. What is genuinely not
  blocked is the host itself - port 22 is **refused** from both, which means the packet arrived -
  and the internet, which is what makes `bun install`, `uv sync` and `gh` work at all. Read the
  distinction the way `docs/networking.md` insists: **124 from `timeout` is a blocked edge, 1 is a
  shut port.**
- **`Persistent=true` does not cover the first install, and a unit comment here claimed it did.**
  `systemctl --user enable --now` writes `~/.local/share/systemd/timers/stamp-<timer>` immediately,
  so there is no missed elapse to catch up on and the timer does not fire - measured, with the stamp
  dated the second the timer was enabled and `list-timers` showing `LAST -`. Harmless for every
  other timer here, because each built image is pulled into the dependency graph by a `.container`
  that names it. **Nothing references `conduct-runner`**, so on a host that has never run that unit
  the phase runner image does not exist and nothing produces it before the first Saturday - at which
  point `conduct` has no `:latest` to run. The one-time `systemctl --user start` is part of the
  setup in `host/systemd/README.md`, beside the symlink loop.
- **`Nice=` cannot be set on a transient scope**, and `systemd-run` says so with `Unknown assignment:
  Nice=10` rather than ignoring it - which is the good outcome, since the phase runner's whole
  invocation would have failed to start. It is an exec property, and a `--scope` is not started by
  systemd; the process is the caller's. `nice -n 10 podman run ...` is the replacement, and the same
  applies to every other exec-context directive somebody is tempted to pass with `-p`.
- **A read-only rootfs turns every cache environment variable into a required mount.** The runner
  image sets `UV_CACHE_DIR`, `BUN_INSTALL_CACHE_DIR` and `PLAYWRIGHT_BROWSERS_PATH` to fixed `/opt`
  paths precisely so they are mountable, and with `/opt/bun-cache` left unmounted `bun add` dies
  with `bun is unable to write files to tempdir: ReadOnlyFileSystem` - naming neither the variable
  nor the path, and reading as a broken image rather than as a missing `-v`.
  `bin/conduct-runner-smoke.sh` runs one `bun add` to cover the whole class.
- **`node:24-trixie-slim` ships no `python3`, no `git` and no `make`** - `ca-certificates curl wget
  gnupg dirmngr xz-utils libatomic1` is the entire apt list, read out of `nodejs/docker-node`'s own
  Dockerfile. Six of upskald's eight `make check-gate` targets shell out to `python3`, so the
  obvious base image fails the gate at its first line. Every import in those scripts is stdlib, so
  one apt package settles it and there is no pip layer. Trixie also renamed `libmagic1` to
  **`libmagic1t64`** in the 64-bit `time_t` transition, and `api/pyproject.toml` depends on
  `python-magic`.
- **Two writers share one exposition file, and a name collision rejects THE WHOLE SCRAPE.**
  `bin/verify-host.sh` records facts; `source_status` in `bin/collect-metrics.py` mints
  `home_server_<fact key>` for every numeric one; and that file's own `m.add()` names land beside
  them. Prometheus tolerates a duplicate sample whose value matches and rejects the entire scrape
  when it does not - and these two disagree by construction, because the battery is hourly and the
  collector runs every thirty seconds. So the failure is not one wrong panel: it is every metric on
  the host disappearing, waiting on whichever pair of samples first drifts apart. The collector
  carries `FACT_OWNED_ELSEWHERE` for the one collision it wants, and that comment records how the
  trap was found - "by reading the exposition rather than by the check, which stayed green
  throughout". **`bin/lint-repo.sh` leg 9 is now that check**, statically, because the runtime
  version needs the two writers to disagree first.
- **The battery's agent facts and the collector's agent metrics are ONE LETTER APART.** The facts
  are `agents_*`, plural, and become `home_server_agents_*`; the collector's family is
  `home_server_agent_*`, singular. Two files, neither mentioning the other's spelling at the point
  it matters, and the penalty for confusing them is the entry above.
- **A lint leg that greps for `m.add("literal")` cannot see a name built by concatenation**, and the
  first version of leg 9 proved it by passing with a deliberate collision planted in front of it.
  Most names in `bin/collect-metrics.py` are built as `"home_server_agent_" + suffix` inside a loop,
  so the grep captures the PREFIX and never the name. The leg reads every `home_server_` string
  literal instead and treats one ending in `_` as a prefix that shadows every key beneath it -
  **except the bare `home_server_`**, which is `source_status`'s own bridge and, left in, matches
  every candidate and fails all ninety. Passing on everything and failing on everything are the same
  uselessness in opposite directions, and the negative control is what tells them from a check that
  works.
- **`ActiveState` reads `active` for a long-running unit whether it is busy or idle**, which is the
  exact mirror of the trap `bin/reboot-when-staged.sh` already carries about `home-server-backup`:
  a `Type=oneshot` is `activating` for its entire working life and never `active`. Both are the
  obvious question to ask systemd, both read correctly, and both are dead. So the phase-in-flight
  refusal reads a marker `conduct` writes about itself - **and only believes it while the heartbeat
  is fresh**, because a conduct killed mid-phase leaves the flag set for ever and a stale veto is
  the "host silently stops taking OS security updates" failure from a fourth direction.

## The orchestrator, and four assumptions its first live run contradicted

**`Environment=` does not expand `${VAR}` from `EnvironmentFile=`, and the failure is silent.**
The obvious unit - `EnvironmentFile=/var/home-server/.env` plus
`Environment=CONDUCT_STATE_DB=${DOCKER_VOLUME_CONFIG}/conduct/conduct.db` - hands the process that
dollar-sign string verbatim. Measured with a throwaway unit on the host: `$DOCKER_VOLUME_CONFIG`
read correctly in `ExecStart=` and the interpolated `Environment=` value came through as the literal
`${DOCKER_VOLUME_CONFIG}/conduct/conduct.db`. Expansion happens in `ExecStart=` and nowhere else.

What makes it worth an entry rather than a fix is which direction it fails in. `os.makedirs` on a
path beginning `${DOCKER_VOLUME_CONFIG}` does **not** raise - it creates a directory of that literal
name, in whatever the working directory happens to be. So the state database would have existed, and
been written, and been outside the tree `bin/snapshot-databases.sh` walks, and nothing anywhere would
have reported a problem. Units here pass no interpolated `Environment=`; the program reads
`DOCKER_VOLUME_CONFIG` and `DOCKER_VOLUME_CACHE` itself.

**A detached `podman run` lands outside `app-agents.slice`, and the runner does not.** Read out of
`/proc/<pid>/cgroup` during a live phase: the phase runner resolves to
`.../app.slice/app-agents.slice/conduct-check-<id>.scope/libpod-<id>.scope`, because it runs under a
transient scope with `--cgroups=split`; its three datastores resolved to
`.../user@1000.service/user.slice/libpod-<id>.scope`, outside the fleet ceiling entirely. They have
no scope, so they need `--cgroup-parent=app-agents.slice`, and an aggregate limit with three
unaccounted members underneath it is worth having only if it says so.

That flag has the failure mode this repository already names one directive over: **if the slice is
not loaded, podman creates a transient slice of that name with no limits at all, silently.** Which
is why `agents.slice_limits` reads the limits back out of the cgroup and never out of the unit file.

**`--name` is not a DNS alias.** A gate run inside a namespace addresses its datastores by the bare
names its compose file uses - `db`, `redis`, `mailpit` - and a container started as `<id>-db`
answers to `<id>-db` and to nothing else. Without `--network-alias` every connection fails on a name
that does not resolve, in a namespace that never loads the file those names come from. The mirror of
the `torrent:<port>` lesson: a name proves one address and the unit files look identical either way.

**An environment variable that a config file uses VERBATIM is a different hazard from one it
derives.** `playwright.config.ts` falls back to a derived `E2E_REDIS_URL` on logical database **1**,
but uses an environment `REDIS_URL` exactly as given. Passing the dev URL - database 0 - collapses
the split that isolates the e2e suite from everything else, and every test still passes while doing
it. The runner passes `/1` explicitly, and `SMTP_HOST`/`SMTP_PORT` are the same family one variable
over: overriding only the host yields a name that resolves and a port that refuses.

**A safety guard that keys on "is the database on loopback" refuses inside a container namespace.**
upskald's `api/scripts/seed_demo.py` deliberately uses the narrow `LOCAL_DATABASE_HOSTS`
(`127.0.0.1`, `::1`, `localhost`) rather than the wider set that admits `db`, and its comment gives
the reason: *"This runs on the host, where the DSN `provision_database` resolves names a loopback
address, so it gains nothing from `db`."* **That premise is exactly what a phase runner breaks** -
the whole gate runs inside the namespace, so `db` is the address. Six tests fail with `assert 1 == 0`
and the refusal is only in captured stderr. Proved to be environment-specific rather than a broken
test: `database_is_local` returns `(True, '127.0.0.1')` for the workstation's URL under both sets,
and `(False, 'db')` under the narrow set for the runner's.

**THE RECONCILER REAPED A LIVE VERIFICATION, 27 SECONDS BEFORE IT FINISHED**, and `conduct/dispatch.py`'s
own module docstring names the hazard it walked into. That docstring says the lease is claimed with
*conduct's* pid rather than the phase's, because building the network and three datastores takes a
minute or two and a lease with a dead pid looks stale to the reconciler. Twelve lines later,
`set_pid` **overwrote** it with the container's. So the setup window was covered and the teardown
window never was: from the moment a gate process exits until the run row closes, the lease pointed at
a dead pid - and that branch of `reconcile.run` has **no `REAP_AFTER_SEC` grace at all**, deliberately,
because a stale lease is what makes everything under it an orphan.

Measured 2026-08-24 on a live run, not reasoned about: at 17:49:49 it released the lease, tore down
the network and datastores and deleted the worktree, on a verification that finished at 17:50:16. It
did no damage **only because everything after the gate reads staging and the database rather than the
tree**. The window had been seconds; the base-gate measurement had just widened it to minutes -
`preserve` copying 6 MB of artifacts, the clean check, the tree rebuild and the datastore
recreation all sit between the two gate runs. Ninety seconds earlier it would have torn the
datastores out from under the base gate, and **a false "the base is red" would have been cached for
seven days** - the one lie that makes verify publish what it should refuse. `pid` is conduct's own
and outlives the run; `runner_pid` is the container's. Neither reader needed changing.

**A PERSON CAN ANSWER A STEP THAT BELONGS TO conduct, AND NOTHING ON THE SERVER CAN STOP THEM.**
Windmill renders every suspended step as an approval form, so conduct's own waiting steps carry an
Approve button - and on 2026-08-24, nine minutes into a gate run, one was pressed. `conduct_verify`
was resumed with no payload, raised `conduct did not succeed: None`, and the flow completed as a
failure while the verification behind it still had fifteen minutes to run. The summary above that
button read *"declare the wait for the verification"*, which says nothing about whose step it is,
and **the record cannot tell either**: conduct resumes with a token belonging to the same account,
so the approver reads `avs` whichever answered.

**Both server-side fixes were measured on a scratch flow, and both failed.** conduct resumes on
`POST jobs/flow/resume/{id}` - `resumeSuspendedFlowAsOwner` - and a UI click goes through the
approval path; the two are different endpoints and the record proves it, conduct's resumes landing
as `resume_id: 0` and a person's as a non-zero id. So a constraint binding one and not the other was
exactly what was needed:

| constraint | conduct's owner resume | a person clicking Approve |
|---|---|---|
| `user_groups_required`, group with no members | worked, `resume_id: 0` | **allowed**, `resume_id: 22534` |
| `self_approval_disabled: true` | worked, `resume_id: 0` | **allowed**, `resume_id: 50739` |

**Neither binds a workspace admin, and this workspace is one seat which is an admin.** There is no
group `avs` can be kept out of, and `self_approval_disabled` did not stop the account that started
the run. The only route left is a separate Windmill identity for conduct - a service user, a second
token in sops, and a credential whose expiry wedges the fleet - to guard against one accidental
click. **Declined, and written down so it is not re-measured.** What shipped is a `DO NOT APPROVE`
summary on every conduct step, a `resume_form` so there is no bare button, and a refusal that names
the mistake instead of blaming conduct.

**ONE DEAD FLOW JOB STOPPED THE WHOLE FLEET FOR TWO HOURS, AND THE RUN IT SILENCED WAS THE ONE THAT
FOUND IT.** The verification above finished anyway and pushed its branch, then could not deliver its
report - `500 Error: parent flow job not found`. That retry pass sits at the TOP of `poll.cycle`,
ahead of the notification sweep and the dispatch pass, and was unguarded, so every cycle failed
until `reconcile` forgot the row at `REAP_AFTER_SEC`. Three things fix it and each is a rule rather
than a patch: the loop is per-row; terminal is decided by ASKING (`type == "CompletedJob"`) rather
than by matching a Rust error string, and is false on any doubt including its own failure; and the
row closes into `undeliverable_at` rather than `resumed_at`, because whether an answer was delivered
is the one thing that table exists to know. `dispatch_forget` could not be reused - it carries
`AND payload IS NULL` precisely so nothing can drop a computed answer.

**A HALF-GRANTED TOOL COST A WHOLE RUN, AND THE PHASE REPORTED SUCCESS.** `--tools` named `Bash`
and not `BashOutput`. The Bash tool offers `run_in_background`, a gate run takes minutes, so a ship
phase backgrounded `make lint type-check` - and then had no first-class way to read the result, so
it never did:

```
make -C ... lint type-check   ->  "Command running in background with ID bopas403w"
...  BashOutput never called, bopas403w never read  ...
git add api/tests/api/test_pagination.py && git commit
```

The commit carried three `basedpyright` `reportCallIssue` errors and the phase answered
**`status: done` with an empty `concerns` list**. `verify` refused it in 91 seconds - `type-check`
runs before `e2e-test`, so the failure came early and the base gate was a cache hit. Adding
`BashOutput` grants nothing new: it reads the output of a Bash call the model already made and that
`hooks/deny.py` already saw. **The lesson generalises past this tool** - granting a capability
without granting the thing that observes its result is a grant that fails silently and expensively.

**AND THE VERDICT IS ONLY AS GOOD AS THE PHASE'S OWN KNOWLEDGE, WHICH IS WHY NOTHING READS IT.** An
earlier run of the IDENTICAL task added the `# type: ignore[call-arg]` that basedpyright wants and
reported it as a concern; this one omitted it and claimed none. Same task, same model, same prompt,
opposite self-assessment - and the only thing that told them apart was a gate run on a tree neither
phase could write.

**A REFUSAL FOR THE RIGHT REASON, PROVED BY THE COMPARISON REFUSING TO EXCUSE IT.** Head failed
`type-check`; the base is red on `e2e-test` and not on `type-check`. Different targets, so the base
did not account for it and the change was correctly blamed - which is the row of that table that
protects the fleet from publishing its own mistakes under cover of somebody else's.

**It is a hand run that exposes this, and only a hand run can.** `serve` reconciles and verifies in
one process, so it cannot reap a lease it is itself holding - but `docs/agents.md` explicitly tells a
reader to run `conduct run` by hand while `serve` is looping, and that is two processes with one
database between them.


## The gate the fleet was going to trust, and six ways it was not a gate

- **RUNNING GIT IN A DIRECTORY IS RUNNING ITS OWNER'S CODE, AND TWO OF THE CALLS ALREADY SHIPPED.**
  A repository's own `.git/config` is executable surface and only three options are
  protected-config-only (`safe.directory`, `safe.bareRepository`, `uploadpack.packObjectsHook`).
  `core.fsmonitor` is a pathname git execs on any index refresh, so `git status` runs it;
  `core.hooksPath` and `.git/hooks/*` fire on checkout, commit and push; `diff.<driver>.textconv`
  fires on `git diff`; and `remote.<name>.url = ext::sh -c '<payload>'` fires on `git fetch`,
  because `protocol.ext.allow` defaults to `user` and a direct invocation leaves
  `GIT_PROTOCOL_FROM_USER` unset. The phase worktree is mounted `:rw` **including `.git`**, and
  `conduct`'s `prepare_worktree` runs `fetch --all` and `checkout --force` **as `core` on the host**
  - so a `--cap-drop=ALL --read-only` container on an isolated network with no podman socket was
  escapable by the routine whose purpose is not to trust that directory. **It needed no model
  phase**: `make install` runs `uv sync` and `bun install` against lockfiles the branch controls, one
  postinstall is enough, and because worktrees are reused it fires during a *later, unrelated* run
  with nothing in the log naming git. The fix is to remove `.git/hooks` and `.git/info` and rewrite
  `.git/config` from a template before the first git command; `git -c core.fsmonitor= -c ...` per
  call is whack-a-mole against an open-ended list where a miss is silent. Rewriting `config` also
  neutralises the tree-level half, since a `.gitattributes` naming `filter=evil` is inert once no
  `filter.evil.clean` is defined.
- **A DIFF IS ONLY AS TRUSTWORTHY AS THE REF IT IS MEASURED AGAINST.** `git merge-base HEAD
  origin/main` resolves `refs/remotes/origin/main` **in the worktree being inspected**, so one
  `git update-ref refs/remotes/origin/main HEAD` makes the merge-base equal HEAD, empties the diff
  and passes every protected-path check - with `git status --porcelain` clean throughout, because
  refs are not tree state. The first version of the gate-file check was defeated by a command that
  touches none of the files it inspects. Proved on the host: the worktree's own merge-base was
  forged to its HEAD and the refusal still landed, because the base is read from a bare repository
  only the orchestrator writes.
- **`git clone --local` HARDLINKS THE OBJECT STORE.** Measured: `stat` reports `links=2` on one
  inode reachable from both the mirror and the clone. With `.git` inside a writable bind mount, one
  `printf > .git/objects/pack/*.pack` inside a container corrupts the mirror every future clone -
  and every "pristine" verification tree - is built from, and it surfaces later, in an unrelated
  run, looking like a git bug rather than an attack. `--no-hardlinks` costs 13 MB here. The
  docstring that had to be corrected said the hardlinks "cost almost nothing", which was true and
  was the hole.
- **A RECEIPT ITS OWN SUBJECT CAN MINT IS NOT EVIDENCE.** `scripts/pr_quality_gate.py record` with
  no arguments writes `squash=done review=pass make_check=pass`, and nothing cross-checks those
  three strings against a run that happened. It is keyed to `head_sha` alone and never to the tree,
  so an edit after recording leaves it valid. The bypass hole everyone looks for is beside the
  point: an agent does not need to defeat that gate, it can satisfy it with one command the ship
  skill already tells it to run.
- **A HOOK WHOSE COMMAND CANNOT BE FOUND FAILS OPEN.** Measured against Claude Code 2.1.238, which
  the documentation does not cover: a `PreToolUse` hook supplied through `--settings` whose command
  does not exist lets the tool call **proceed**. So a hook can be a guardrail and never a boundary,
  and "python3 moved in the base image" or "the policy never got staged" produce a phase running
  unguarded that says nothing about it. Two things that ARE reliable, measured the same way:
  `--settings` hooks and project hooks both run on the same matcher, and a `deny` in `--settings`
  blocks a command project settings tried to allow. **`permissions.deny` spawns no process**, so it
  cannot fail this way and should carry any rule expressible as a pattern. A free property: the
  runner's `HOME` is ephemeral tmpfs, so a fleet worktree is never a *trusted* workspace and an
  untrusted workspace's `permissions.allow` entries are ignored outright - though its hooks still
  run, which is the asymmetry to remember.
- **A `PreToolUse` HOOK MUST NOT ANSWER `allow`, AND THAT IS NOT PEDANTRY.** An `allow` decision
  BYPASSES the permission system for that call, so a hook written to "allow what is fine and deny
  what is not" auto-approves everything the session does. The correct answer for a command with no
  rule against it is **silence** - print nothing, exit 0 - which defers to the normal flow.
- **UPSKALD'S CI TREATED `.claude/**` AS DOCS.** `scripts/path_filter.py` classifies it into an area
  that never feeds `shared`, and omits `scripts/pr_quality_gate.py` from `PIPELINE_CRITICAL_SCRIPTS`
  - so the pull request that guts the gate is the one CI barely runs. `make check` does not help:
  it never hashes, diffs or verifies any of the nine files that define the gate, and the only
  behavioural cover is a test file living on the same branch as the thing it tests.
- **`git reset --hard` DOES NOT MAKE A TREE PRISTINE.** It leaves untracked files, and
  `playwright-report/`, `test-results/`, `web/stats*.html` and `api/htmlcov` are all gitignored - so
  `git status --porcelain` never mentions them and the next run inherits the last one's output.
  `rm -rf .git` plus `git init`, a fetch, and `git clean -xdff` excluding only the dependency
  directories is what makes it pristine while keeping the fifteen minutes `make install` costs.
- **A PHASE THAT COMMITTED NOTHING PASSES EVERY OTHER CHECK.** The merge-base equals HEAD, the diff
  is empty, the tree is clean, and a human is asked to approve an empty pull request. `rev-list
  --count >= 1` is the only thing that catches it, and `merge-base --is-ancestor` is its sibling,
  for a phase that hands back unrelated history.
- **THE FILE THAT DECIDES WHAT A CHECK MEANS IS USUALLY NOT THE FILE A SHORT LIST NAMES.**
  `check-gate` is eight targets and almost every one leaves the Makefile immediately, so
  `web/package.json`'s `"lint": "eslint . --fix"` becoming `"true"` deletes a whole check while the
  Makefile - which is on every sensible protected list - never changes. But refusing on
  `api/pyproject.toml`, which carries ruff's ignore list and pytest's `filterwarnings`, would refuse
  most real work. Hence two tiers rather than one: a list that refuses, and a list that reaches the
  human. **And one class neither tier catches**: `check-gate` has no coverage step, so deleting a
  test is free and green, and no path list can express "fewer assertions than before".

## Two defects in one uCore image

- **THE SAME IMAGE ALSO SHIPPED AN UNPARSEABLE `policy.json`, AND THAT IS WHY THE PCP MASK WAS
  NOT THE WHOLE STORY.** ucore `e5bf6651` shipped `/usr/etc/containers/policy.json` as **256 bytes
  of the generic containers-common default followed by ~2.5 KB of NUL padding** - the right
  length, the wrong content. It was found only after masking PCP let the image boot.
  - **Nothing could be pulled or built.** Go's JSON decoder rejects trailing NULs -
    `invalid character '\x00' after top-level value` - so every `podman pull`, both `.build`
    units and `podman-auto-update` fail. **22 running containers stayed healthy throughout**,
    because a running container needs no policy, which is exactly why this was invisible.
  - **And the part that DID parse had no `sigstoreSigned` scope at all**, so had the padding not
    been there, ublue's cosign verification would have been silently off while
    `deploy.image_signed` reported it as on. That check reads the **ref**, a string in
    rpm-ostree's metadata; verification depends on a **separate file** that can be absent,
    permissive or unparseable while the ref says `ostree-image-signed:`. `deploy.image_policy`
    is the half that measures it, and it FAILs under `--greenboot`: the breakage ships in the
    image and a rollback is the fix.
  - **DO NOT TEST A POLICY FILE WITH `jq`. It ACCEPTS the broken one** - it stops at the end of
    the top-level value and ignores the padding - so the obvious check passes on precisely the
    input it exists to catch. Python's decoder rejects it the same way Go's does.
  - **The good copy is in the same image**, at
    `/usr/share/ublue-os/signing/usr/etc/containers/policy.json`, and the keys and
    `registries.d/` entries were all byte-identical to pristine - **only `policy.json` was
    damaged**. The repair is `install`ing that copy over `/etc/containers/policy.json`.
  - **THAT REPAIR IS A LOCAL `/etc` OVERRIDE AND OSTREE KEEPS IT FOR EVER**, which is the exact
    thing the image-ref entry below says not to do - a ublue key rotation would then pin this
    host to dead keys and every update would fail. It is accepted here only because the
    alternative was a host that could pull nothing at all. **`deploy.image_policy` now reads BOTH
    files and carries the removal trigger**, because a sentence in this file is the thing nobody
    acts on: it PASSes while the image's own copy is still broken (naming the override as
    load-bearing) and **WARNs the moment the image ships a valid policy that differs**, which is
    exactly what a key rotation looks like. Remove the override then - `sudo rm
    /etc/containers/policy.json` - and confirm podman still pulls.
  - Two independent defects in one build - unlabelled binaries and a truncated file - so treat
    `e5bf6651` as a bad image rather than a bad package. **greenboot's original rejection was
    right for more reasons than the one it named.**
- **PERFORMANCE CO-PILOT IS MASKED, AND IT BLOCKED AN OS UPDATE BEFORE IT WAS.** uCore enables
  `pmcd`, `pmie` and `pmlogger` by default and the two `_farm` units are pulled in by those.
  **Nothing here reads any of it** - cockpit is inactive and the metrics layer is Prometheus,
  node-exporter and `bin/collect-metrics.py`. On **2026-08-18** the published image `e5bf6651`
  shipped `/usr/libexec/pcp/lib/{pmcd,pmie,pmie_farm,pmlogger,pmlogger_farm}` with **no SELinux
  label**, so PID 1 could not exec them - `status=203/EXEC`, `Permission denied`, with
  `avc: denied ... scontext=init_t tcontext=unlabeled_t tclass=file` behind it.
  `host.failed_units` caught it, greenboot rejected the deployment four boots deep and rolled
  back. **That is the system working, and the rollback's first real firing.** But the standing
  consequence was that the host would take **no OS security update at all** while that image was
  published, over a telemetry daemon nobody reads - and no fix was published.
  - **The defect was NARROW, which is what makes masking defensible rather than a shortcut.**
    Exactly those five paths were unlabelled; everything else in the image was fine. Masking
    removes them from `host.failed_units`' view and nothing else, so any *other* unlabelled
    binary a unit execs is still caught. Filtering `pm*` inside the check was the alternative and
    was rejected: it blinds the last line of defence permanently, and the units would go on
    failing, restarting and writing archives.
  - **THE TIMERS ARE `disabled` AND WERE RUNNING ANYWAY**, which is the trap this file already
    names about `Wants=`. `pmie_check`, `pmlogger_check`, their `_farm` and `_daily` variants all
    report `disabled` from `list-unit-files` and were **active and scheduled**, pulled in by the
    three enabled services. Masking the services does not stop them in the running boot - they
    have to be stopped too. Check `list-timers`, not `list-unit-files`.
  - It also reclaimed **268 MB** from `/var/log/pcp` on `nvme0n1p4`, the disk that carries
    `config/`, `/var/backups` and the checkout, and stopped a continuous writer on it.

## greenboot, GRUB, and the red boot that arms the fallback

- **A RED BOOT ARMS *GRUB*, NOT JUST OUR MARKER, AND IT STAYS ARMED UNTIL THE MACHINE BOOTS
  GREEN - WHICH SILENTLY TURNS THE NEXT REBOOT INTO A ROLLBACK.** This is the most expensive
  thing in this file to rediscover, because every signal reads correct while it happens.
  `/boot/grub2/custom.cfg` selects the **previous** deployment whenever `boot_counter` is set and
  `boot_success` is `0`, and `boot_success` is set to 1 only by a green greenboot run. So the pair
  survives the repair: on **2026-08-18**, `bin/reboot-host.sh` was run deliberately, two days after
  the 2026-08-16 red boot, after `/boot` was fixed and `red_boot_at` cleared by hand and the whole
  battery was green. It printed `PASS back after 73s` and `PASS host-level checks pass` - and the
  host came back on the deployment it started from. Four separate things went wrong at once:
  - **THE MARKER NOW RECORDS *WHICH* DEPLOYMENT, NOT ONLY WHEN.** Refusing on a timestamp alone
    was right for the image that failed and wrong for its fix: once a corrected image is
    published nothing could tell the two apart, so the Sunday window kept declining until a
    human cleared the marker by hand - the "host silently stops taking OS security updates"
    failure from a third direction. `50-record-red-boot.sh` writes `red_boot_csum=` from the
    `booted_checksum=` the check wrapper already put in the same file this same boot (no second
    rpm-ostree call on a path that runs when things are already going wrong), and
    `bin/reboot-when-staged.sh` refuses only when `.deployments[0]` carries that checksum.
    **A marker with no checksum still blocks everything** - markers written before this change
    carry no identity, and treating "no checksum" as "no match" would silently release every one
    of them.
  - **`red_boot_at` is ours; `boot_counter` is GRUB's, and only the first was documented.** The
    clearing recipe was `sed -i '/^red_boot_at=/d'`, which disarms the unattended window and leaves
    GRUB pointed at the fallback. `bin/clear-red-boot.sh` now clears both, and
    `greenboot.boot_target` reports the second - it is the check whose absence cost the update.
  - **`ostree admin status` says `(pending)`; `rpm-ostree status --json` says `.staged=false`.**
    ostree has TWO pre-boot states and this repo knew one: **staged** (written, not finalized, no
    `/boot` entry, `/run/ostree/staged-deployment` exists) and **pending** (finalized at shutdown,
    `/boot` entry **written and holding a slot**, `.staged` **false**, and it is what boots next).
    **Six sites selected on `.staged`** and went blind together - the MOTD banner,
    `deploy.image_digest`, the `reboot-host.sh` pre-flight, and worst,
    `bin/reboot-when-staged.sh`, which would have refused *"nothing is staged"* every Sunday for
    ever while the deployment sat ready. All six now use `.deployments[0] | select(.booted | not)`:
    **index 0 is what boots next**, correct in all four shapes, with no state enumeration.
  - **`deploy.image_digest` reported the exact opposite of the truth** - *"a NEWER image is
    published and nothing has staged it ... 'sudo rpm-ostree upgrade' is the first thing to try"* -
    about a deployment that was staged, finalized and entered in `/boot`, while naming the one
    action that could not help. It now separates "nothing has applied it" from "applied but has
    not booted".
  - **A reboot script that verifies HEALTH cannot see this, because a rollback is healthy.**
    `bin/reboot-host.sh` now captures index 0's checksum before rebooting and asserts the booted
    checksum matches it afterwards. On a mismatch it says so and **still unpins** - the deployment
    is fine and merely was not selected, and leaving a pin would hold a third `/boot` slot on a
    partition that has two, making the condition worse.
- **A FINDING WITH NO REMEDY THE ALERT CAN NAME IS AN ALERT THAT TEACHES PEOPLE TO IGNORE ALERTS**,
  and `greenboot.verdict` was one. A red boot writes `greenboot_result=red` into
  `/var/lib/home-server/boot-state`, and that is a fact about **this boot** - only a reboot rewrites
  it. So the check FAILed indefinitely, firing `CheckFailing` at critical every 4h, for up to a
  week given the Sunday window. Everything around it cleared normally: `/boot` was repaired,
  `deploy.boot_free` went green, `red_boot_at` was cleared by hand, `greenboot.red_boot` went green -
  and this one kept shouting about an event from two days earlier that nobody could act on. Exactly
  the "send enough of them that the critical ones stop being read" failure the Alerting section is
  written against.

  **The acknowledgement already existed; the check simply did not read it.** `red_boot_at` is the
  actionable FAIL - it holds unattended reboots and has a documented clearing procedure that asks
  the only question worth asking. `greenboot.verdict` is the descriptive half. It now FAILs while
  `red_boot_at` is present and **WARNs once a human has cleared it**, naming that the next boot is
  what rewrites the verdict. One event, one FAIL.

  **THAT DOWNGRADE WAS UNSOUND UNTIL A SECOND, MISSING CHECK WAS ADDED, and the gap is the more
  serious half of this entry.** An absent `red_boot_at` has two readings - acknowledged, or the
  `red.d` hook never ran - and boot-state cannot tell them apart. `greenboot.armed` asserts the
  check is in `required.d` and that the GRUB counter exists; **nothing asserted
  `50-record-red-boot.sh` was symlinked into `/etc/greenboot/red.d/`**, which is the hook that
  breaks the loop FCOS's own documentation names: after a rollback nothing tells the updater the
  image was bad, so it stages the same digest again within the day. Its absence is silent in the
  worst way - every greenboot check still passes, a red boot still rolls back, and the only
  consequence is that the mark is never written, so the unattended window re-applies the same
  rejected deployment the following Sunday, for ever. `greenboot.red_hook` now asserts it, and is a
  prerequisite for the softening above rather than a nicety. Both live outside `--greenboot`, so
  neither can block a reboot.

## A digest that is not comparable, and a marker a reboot wipes

- **TWO SHA256 DIGESTS NAME THE SAME IMAGE, AND COMPARING THE WRONG PAIR IS WRONG FOR EVER.** The
  obvious way to ask "is the booted OS image current" is to compare `rpm-ostree status --json`'s
  `container-image-reference-digest` against `skopeo inspect`'s `.Digest`. **Those are different
  kinds of digest**, so that check fires on every host, on every run, on a perfectly current
  machine - and it looks completely reasonable while doing it. Verified by fetching each back:
  rpm-ostree records the **platform manifest** (`application/vnd.oci.image.manifest.v1+json`), while
  `skopeo inspect` reports the **image index** (proved by `skopeo inspect --raw | sha256sum`, which
  equals it). `ucore:stable-nvidia-lts` is a two-entry index, `arm64/linux` and `amd64/linux`, so
  the remote side must be resolved through `skopeo inspect --raw` to **this host's architecture**
  before it means anything - and the architecture must come from `podman info` (`amd64`), not
  `uname` (`x86_64`). This is the same class as the `home_server_container_memory_high_bytes` naming
  decision: **a wrong number under a right name is undetectable from a dashboard.** Assert the two
  sides are comparable before believing a digest check.
- **`ExecMainExitTimestamp` is runtime state and a reboot wipes it**, so "this nightly job has never
  run" and "it has not run in the twenty minutes since boot" look identical. `bin/verify-host.sh`
  therefore only treats a missing run as a finding once uptime exceeds the timer's period -
  otherwise every reboot produced a day of false warnings, which is precisely how someone learns to
  ignore the one line that matters.

## Disks, and where things must not be put

- **`/mnt/media` is a single disk with no redundancy**, holding only re-downloadable media. It is
  treated as disposable and is deliberately not backed up. `config/` is the part that matters.
- **Transcode scratch must stay off the media disk.** `DOCKER_VOLUME_CACHE` points at the SSD
  because the Tdarr node would otherwise read source media and write scratch to the same spindle and
  contend for seeks. Do not "simplify" it back under `DOCKER_VOLUME_MEDIA`.
- **`nv-patch.sh` has been deleted, and should not come back.** It lifted the NVENC
  concurrent-session limit, which NVIDIA raised to 8 for consumer GPUs in Jan 2024, and two Tdarr
  nodes cannot reach that ceiling. On an immutable host, patching a driver library in `/usr` would
  fight OSTree every update.
- **`config/` is on `nvme0n1p4`, not `p3`.** `p3` is the 350 MB `/boot`; `p4` is the 233 GB `/var`
  that carries the OS, the checkout, `config/` (5.6 GB) and now `/var/backups`. `/mnt/media` is a
  separate 7.3 TB XFS volume on LVM on `sda` and survives a reinstall only because it is a different
  device. The pre-migration numbering said `p3`, and the uCore install repartitioned. **Back up and
  verify a restore before booting any installer** - `bin/verify-restore.sh` is now what does the
  second half of that.

## The segmentation, and what it buys

- **The bridge is no longer flat, and the forbidden edges are verified.** FlareSolverr cannot reach
  Sonarr on either of its addresses, nor the torrent namespace, tested by IP from inside the
  container rather than by name resolution alone. Jellyfin, the Tdarr nodes and DuckDNS are
  likewise sealed off. **The applications' own logins must still stay enabled**: segmentation is
  defence in depth, and `net-arr` remains flat *within itself* - anything on it reaches every other
  member. See Target architecture for when `AuthenticationMethod=External` becomes defensible.
- **The remaining internal exposure is Prowlarr.** It is the only service on `net-solver`, so it is
  the single hop between a compromised FlareSolverr and everything else. That is the reason its own
  login matters more than the others', not less.
- **SMT is on, and that is a decision rather than a default.** FCOS ships
  `mitigations=auto,nosmt`, which left 6 usable threads of 12 on the i7-8700K - silently, since
  `lscpu` still reports 12 CPUs while `nproc` says 6 and cores 6-11 sit in the offline list.
  `host/butane/ucore.bu` now removes it. **The mitigation it disables is not theoretical here**:
  `nosmt` defends against cross-thread side-channel attacks, which need hostile code on a sibling
  thread, and FlareSolverr runs attacker-controlled JavaScript in headless Chrome by design. The
  judgement is that `net-solver` isolation is the barrier that matters and the threads are worth
  more. If that stops looking right, the `kernel_arguments` block is the thing to revert.
- **Gluetun's HTTP and Shadowsocks proxies are off** (`HTTPPROXY=off`, `SHADOWSOCKS=off`) and the
  container publishes no host port at all. They were unauthenticated and bound to `BIND_LAN`, which
  made them an open proxy into the VPN for any LAN device. Turning them off was cheaper than
  giving them credentials nothing used.
- **Services must address each other over their shared network, never a public hostname.** Flood was
  configured with `https://torrent.avanserv.com`, so its polling left the network and came back
  through the proxy - and stopped working entirely once that route required a session. A container
  reaching another container through the front door is always a mistake; it is slower, it depends
  on DNS and NAT hairpinning, and it breaks the moment authentication is added.
- **Tinyauth now obeys that rule.** Its `TOKENURL` and `USERINFOURL` are `http://pocket-id:1411/...`
  on `net-ingress`; only `AUTHURL` and `REDIRECTURL` stay public, and they have to, because the
  browser is what follows them. Sign-on no longer depends on NAT hairpinning. The feared `iss`-claim
  mismatch did not materialise.

## Logs, and why priority is not a signal

- **A container's stdout is journal priority 6; its stderr is priority 3.** That is podman's
  journald driver, and it means an application that logs to stderr has every line - access logs,
  successful 200s, cheerful startup banners - recorded as a journal **error**. Caddy and Tinyauth
  both did, at ~1950 lines a day, which is enough to make `journalctl -p err` worthless and any
  alerting built on it worse than nothing. Caddy is now pointed at stdout in *both* the global block
  and the `(base)` snippet; Tinyauth's duplicate HTTP stream is off and its audit stream is on.
  **Check where a new service logs before trusting a priority filter.**
- **`journalctl -p err` is STILL not a usable signal, and this entry used to imply otherwise.**
  Fixing Caddy and Tinyauth fixed the two services that had a knob for it. Measured on 2026-08-14,
  what is left: **Jellyfin emits 2,644 priority-3 lines a day** that are ffmpeg decoder chatter
  (`Duplicate POC in a sequence`), and unpackerr another 228 that are s6-overlay `info:` messages at
  startup. Both are the container writing to stderr, neither application can be told otherwise from
  outside, and `LogDriver=`/`LogOpt=` do not remap priority. **So alerting keys on unit state and
  container health - which is what `status.json` carries - and priority is at best a secondary
  filter with a known-noisy allowlist.**
- **Podman emits a `health_status` event per check, carrying the image's whole label set** - the
  Jellyfin one is ~1.5 KB, and the median is 3.8 KB. Sixteen containers at 30s tripled journal
  volume, so the interval was cut to 60s (120s for the Tdarr nodes, 5s for gluetun, the
  kill-switch). **That helped and was not enough.** Measured over a 3-hour full-field
  `journalctl -o export` on 2026-08-14: 34,738 events a day, **47.3% of all journal bytes**, every
  one of them saying `healthy`. They are now off entirely - `healthcheck_events = false` in
  `host/containers/containers.conf` - which drops only `health_status` and keeps every lifecycle
  event. See "Logs and status" below for what that costs.

## The media spindle, measured

- **The media disk gets SLOWER with concurrency, and this is measured.** O_DIRECT sequential reads
  off `sda`: **1 reader 127.5 MB/s, 2 readers 70.9 MB/s aggregate, 3 readers 71.4, 4 readers 66.5.**
  Going from one reader to two costs **45% of total throughput** and quadruples `await` (7.7->28 ms).
  Three readers on the *same* LBA region run at full speed (124.7 MB/s), 6 GiB apart inside one file
  costs 37%, three different files 40% - so **the penalty is head travel, not filesystem layout**,
  and no readahead or scheduler change will fix it. This is why the answer to "it's slow" here is
  *fewer* concurrent jobs, not a bigger bandwidth cap.
- **Tdarr's spindle reads are a burst at job ingest, not a sustained load.** Sampled mid-transcode,
  `tdarr-node-01` read **0.00 MB/s from `sda`** and 16.8 MB/s from the NVMe: it stages the source
  into its cache work directory and then works entirely from SSD. Limit concurrency, not bandwidth.

## Jellyfin and the transcode pipeline

- **JELLYFIN is the stack's largest CPU consumer, and it is not serving anybody.** **Trickplay has
  its OWN hardware-acceleration switches, independent of playback's**, and all three shipped off:
  `EnableHwAcceleration`, `EnableHwEncoding` and `EnableKeyFrameOnlyExtraction` were `false` in
  `config/jellyfin/system.xml` (with `ProcessThreads=1`), so every frame of every file was decoded
  on the CPU - `ffmpeg -loglevel error -threads 1` with no `-hwaccel` anywhere. One file took ~20
  minutes; 223 of 485 were done, leaving **~87 hours** still to run. `cpu.stat` showed `nice_usec` at
  **92.5% of all Jellyfin CPU**, and systemd logged 9h37m of CPU over 15h38m wall. It runs at
  `nice 10` so it does not directly delay the UI, but it streams whole files off the spindle
  continuously. **`podman stats` showing Jellyfin near the top is this, not usage.**
  `EnableKeyFrameOnlyExtraction` is the big lever - it stops decoding every frame.
- **Playback hardware decoding was NEVER off, and the way that was misdiagnosed is the lesson.**
  `grep -E 'HardwareDecodingCodecs' encoding.xml` prints the opening and closing tags on adjacent
  lines and hides the seven `<string>` children between them, so it reads as an empty element. It is
  not: h264, hevc, vc1, av1, vp9, vp8 and mpeg2video are all enabled, confirmed against
  `/System/Configuration/encoding`. **Read a config through the API, or with `sed -n '/<tag>/,/<\/tag>/p'`
  - a line-matching grep cannot show you an XML element's contents.**
- **An IRREGULAR KEYFRAME INTERVAL breaks browser playback, and the symptom names neither cause.**
  Watching *Backrooms (2026)* in Chrome, the picture jumped forward a few seconds at 42:18 and the
  subtitles then no longer matched the audio; reloading the page fixed it until the next time. That
  is not corruption - the file is clean, all streams start at 0.000, no `Non-monotonous DTS`, and
  ffmpeg's frame count matches its playlist to 0.1 s. It is two grids disagreeing:
  - **Jellyfin plays an MKV in a browser as DirectStream** - `-codec:v copy`, audio E-AC3 to AAC
    because Chrome cannot decode E-AC3, packaged as fMP4 HLS.
  - **Its playlist advertises one segment per source keyframe**, from the `KeyframeData` table in
    `jellyfin.db`, because `AllowOnDemandMetadataBasedKeyframeExtractionForExtensions` lists `mkv`.
  - **ffmpeg is told `-hls_time 6` and can only cut on a keyframe**, so it MERGES consecutive
    shorter GOPs. Segment N stops being segment N from the **second segment of every session**, and
    the error accumulates: measured +3.838 s after one segment, +22.397 s after twenty-five.

  So `currentTime` stops matching the picture. Text subtitles are stripped from the stream
  (`-map -0:s`) and timed against `currentTime`, which is why they detach and stay detached, and why
  a reload - a fresh ffmpeg whose first segment is aligned - appears to fix it.

  **We caused it.** `hevc_nvenc` with no `-g` uses a 250-frame cap plus scene-cut I-frames; this
  file's keyframes ran 0.375 s to 10.427 s apart. The plugin now pins the interval - see The
  transcode policy. **`bin/verify-media.sh` is the check**, and it found **9 of the first 10 films
  affected**, so this is library-wide rather than one bad encode. *Flow (2024)* passes with a flat
  10.000 s grid, because it is a restored original that our pipeline never re-encoded.

  Three things that will waste time if not written down:
  - **Throttling is not the cause.** `EnableThrottling` does fire (`Transcoding is paused. Press [u]
    to resume.`), and it only pauses a process - it moves no timestamp, and the drift is measurable
    inside one uninterrupted session. It was the obvious suspect and it is innocent.
  - **The `-ss` values in the FFmpeg logs are `keyframe + 0.500 s` exactly, and that is by design.**
    `-noaccurate_seek` snaps back to the keyframe. It looks like a systematic half-second error and
    is not; do not chase it.
  - **The fix only applies to files encoded after it.** Everything already in `transcoded/` keeps
    its irregular grid. A native Jellyfin client direct-plays the MKV with no HLS involved, so the
    problem is browser-only, which is why re-transcoding the library has not been done.
- **Jellyfin sits AT its `MemoryHigh` with a fast-climbing throttle counter, and that is FINE.**
  `memory.current` 3.00G against `MemoryHigh=3G`, `MemoryPeak` **2 MB above the watermark**, and
  `memory.events` `high` at 6,398 within seven minutes of a restart. It looks exactly like the
  `tdarr-node-01` problem, and **it is not the same thing** - `MemoryHigh` was deliberately left at
  3G after measuring. What settles it is `memory.stat`, not the event counter:

  | | Jellyfin |
  |---|---|
  | `anon` (its actual working set) | **0.385 G** |
  | `file` / of which `inactive_file` | 2.543 G / **2.338 G** |
  | `pgscan` vs `pgsteal` | 2,776,855 vs 2,776,829 |
  | `memory.pressure some` | **avg10/60/300 all 0.00**, 65 ms total stall, ever |

  Jellyfin needs under 400 MB. The rest is cold, clean page cache from streaming media, which the
  kernel reclaims at essentially zero cost - `pgsteal` tracks `pgscan` to five digits, so every page
  scanned is successfully freed, and nothing ever stalls. **A cgroup doing file I/O will always sit
  at its `MemoryHigh` and always accumulate `high` events**, because that is what the watermark is
  for; raising the ceiling would only let more cold cache pile up before the same free reclaim.
  **`memory.events high` on its own proves nothing. Read `anon` vs `inactive_file`, and read
  `memory.pressure`** - real starvation shows a large `anon`, `pgsteal` falling short of `pgscan`,
  a climbing `workingset_refault_file`, and nonzero pressure.
- **Jellyfin 10.11's own queries are slow, and it is not this stack's fault.** The real home-screen
  query takes **29-79 ms in-container** for a 522-item library and a 26 KB response, against ~1 ms
  for Sonarr's equivalent, and the log carries EF Core's `Compiling a query which loads related
  collections for more than one collection navigation` warning. Inherent to the 10.11 EF Core
  rewrite. Recorded so nobody re-investigates it as a configuration problem.
- **Two NVENC sessions already pin the encoder block at 100%** while the SM sits at 10%. A third GPU
  worker cannot encode faster; it only adds cache and spindle pressure. Worker limits are therefore
  `transcodegpu:2, transcodecpu:0, healthcheckgpu:0, healthcheckcpu:0`. `transcodecpu` is 0 because
  `libx265 -preset medium` measured **0.54x realtime** - about 4.5 hours a film - while competing for
  the same disk that NVENC's source ingest needs.
- **`queueSortType: sortPathAZ` is how episodes come out in order.** Sonarr names files
  `<Series> - S01E02 - ...` inside `Season 01` folders, so alphabetical path order *is* season/episode
  order. It is a single global setting, not per-library; `prioritiseLibraries` is on so the library
  `priority` field is honoured instead of round-robin.
- **The community "5 steps" flow was actively destructive and is retained only as a rollback.** Its
  audio node ran `-c:a:0 libopus` with **no `-map`**, so exactly one audio track survived - which one
  depended on the stream reorder, so it deleted the French dub on the Harry Potter films and the
  Latvian VO on *Flow*. It ran `mkvpropedit` three times and two full `-c copy` remuxes (27 minutes
  of pure I/O before the first frame), used work directories of **53 GB per worker** where the
  one-pass flow uses **1.0 GB**, and its net effect across all four libraries since 2025-03-15 was
  **-141.6 GB, i.e. the outputs were 141.6 GB larger than the inputs**. 707 of 2027 transcodes
  errored, averaging 44.7 min each. Flows `htpX8Ypt1`...`25kSD__gW` are left in place, unused;
  rollback is pointing a library's `flowId` back at `htpX8Ypt1`.
- **A Tdarr health check is a full-file decode, not a metadata read**, and queueing 470 of them took
  the whole host down. Moving 470 episodes into a watched folder was enough: that is the entire
  library read end to end off one 7200rpm spindle. **The kernel stayed healthy throughout** - it
  answered ICMP and completed TCP handshakes on 22, 80, 443 and 8096 the entire time - while no
  userspace process could be scheduled. sshd never got far enough to send a banner; Caddy and
  Jellyfin accepted connections and answered nothing. With no console, it took a power cycle.
  **A wedged box and a healthy one are indistinguishable from a ping.**

## cgroup limits, and the controller that was not delegated

- **`CPUQuota` protects the host and tells the guest nothing, which made the gate 5x slower and
  reproducibly WRONG.** `app-agents.slice` caps the fleet at `CPUQuota=400%` on a 12-core host, and
  that half was right and deliberate. But a container is not CPU-namespaced, so `nproc` and node's
  `os.availableParallelism()` inside a phase both read **12** while the cgroup will only ever
  deliver **4** - and every tool that sizes a worker pool from those (vitest, playwright, esbuild,
  tsc, any `make -j$(nproc)`) starts three times the workers the quota can run. The kernel then
  enforces the difference by throttling all of them. Measured, same suite, same tree:
  **`nproc=12` -> 363.54s with one test FAILED; `nproc=4` -> 69.45s, all 4,457 green**, three runs
  each way. Three times the workers should raise the per-worker sums about threefold; they were
  **nineteen** times higher, so each worker was also six times slower. **The cost was not the wall
  clock**: the failure was a component spec timing out at 5000ms that takes 1.8s alone, so
  `conduct/verify.py` refused a correct change and reported it as the phase's fault. A slow gate is
  an annoyance; a wrong one is worse than no gate. Fixed with `AllowedCPUs=0-3` **on the slice**, so
  the number sits three lines from the quota it must agree with rather than in the other
  repository - and `cpuset` had to be confirmed delegated first, because that is exactly how `io`
  was inert for months. `agents.slice_limits` reads it back as a sixth control.
- **`--cpus=4` would NOT have fixed it and is the flag everybody reaches for.** Measured on this
  host: `--cpus=4` gives `os.availableParallelism()` 4 and leaves `nproc` at **12**, because
  coreutils reads the affinity mask and libuv reads the cgroup quota. `--cpuset-cpus=0-3` fixes
  both. Anything shelling out for `nproc` keeps oversubscribing under the obvious flag.
- **`io` is NOT delegated to the user manager by default; `cpu memory pids` are.** An undelegated
  controller is accepted silently and does nothing, so every `IOWeight=` and `IOReadBandwidthMax=`
  in `stacks/` was inert - the control aimed squarely at the cause above was the one not working.
  `host/butane/ucore.bu` now ships `/etc/systemd/system/user@.service.d/10-delegate-io.conf`. It
  takes effect on `daemon-reload` with no session restart. `sda` runs BFQ, which is what makes
  `io.weight` meaningful rather than advisory. **Verify rather than assume - the failure is silence:**
  `systemctl show user@1000.service -p DelegateControllers`.
- **Every service quadlet carries `MemoryHigh`/`MemoryMax`**, and the Tdarr units additionally carry
  `CPUWeight`, `IOWeight` and `IOReadBandwidthMax`. These are systemd cgroup directives in
  `[Service]`, not podman flags, because a quadlet *is* a systemd unit and that is the layer that
  can starve it. Ceilings are sized to catch a runaway, not to tune anything.
- **Tdarr is back in `default.target` and running.** There are **two** units, `tdarr-server` and
  `tdarr-node-01`; both carry `WantedBy=default.target` and both come up at boot. There is no
  `tdarr-node-02` - it existed only in the deleted Compose file. This entry used to say all three
  were commented out and stopped, pending throttles; the throttles are in place (worker limits
  `transcodegpu:2, transcodecpu:0`, `CPUWeight`/`IOWeight`/`IOReadBandwidthMax`, and the `io`
  controller actually delegated) and the units were re-enabled. **The warning that came out of that
  period still stands: a `Wants=` on a disabled unit silently re-enables it**, which is how
  `home-server-promote.service` started Tdarr every 10 minutes. `After=` for ordering, never
  `Wants=`.

## A filesystem that counts against the memory ceiling, and a browser that fills it

Diagnosed 2026-08-22, after `conduct verify` failed three times in a row and the first two readings
of it were both wrong.

- **A tmpfs inside a container is part of that container's MEMORY budget, not separate from it.**
  Its pages are charged to the cgroup that dirties them and, with no swap reachable, they cannot be
  reclaimed - so a full tmpfs pins `memory.current` at `MemoryHigh` and the kernel throttles the
  allocator instead of freeing anything. The runner mounted `/tmp` at **2g** and `/dev/shm` at
  **1g** under a `MemoryMax` of **3G**: the two filesystems could reach the hard limit between them
  with every process behaving perfectly. The sizing comment in `conduct/phase.py` had reasoned about
  exactly this hazard and then compared **one** filesystem against **MemoryMax**, when the test is
  the **sum** against **`MemoryHigh` minus the working set**.
- **`--shm-size` was inert, and `/dev/shm` reading zero is what proves it.** podman mounts
  `/dev/shm` `noexec`; Chromium's `GetShmemTempDir()` falls through to `GetTempDir()` when it needs
  an executable mapping, and `GetTempDir()` reads `$TMPDIR`. So the 1 GB it was given went unused
  across three full gate runs while it put **1,925 MB across 969 unlinked fds** into `/tmp` - which
  the invocation had mounted `exec` deliberately, because `noexec` there breaks uv's managed
  interpreters and node's temporary binaries. **The flag that made `/tmp` work is the flag that made
  Chromium prefer it.**
- **The failure was invisible to every signal this stack has.** `memory.events max` and `oom_kill`
  both stayed **0** for the whole run - `MemoryHigh` throttles, it does not kill - so no unit
  failed, no container went unhealthy, no check fired and no alert reached the phone. `cpu.stat`
  `nr_throttled` was **0**, which retired the CPU-starvation theory on a number. What the browser
  reported was `net::ERR_INSUFFICIENT_RESOURCES` on 88 and 101 Vite module requests, so the SPA
  never mounted and Playwright said **`element(s) not found`** - not "not visible". A page that
  renders late and a page that never renders produce different words, and the difference is the
  whole diagnosis.
- **`du` cannot see an unlinked file, and that is why two readings were wrong.** `df` reported
  2,047 MB used while `du -x -d2 /tmp` summed to 49 MB, because a deleted-but-open file has no
  directory entry. Only `df` and `/proc/<pid>/fd` can see it. Anything reasoning about container
  disk usage from `du` is reasoning about a different number.
- **A container is not memory-namespaced or CPU-namespaced, so everything inside sizes itself for
  the HOST.** `/proc/meminfo` shows 15.8 GB and `nproc` returns 12, while the cgroup grants 3 GB and
  four cores' worth of quota. Chromium sizes its shared-memory pools from
  `AmountOfPhysicalMemory()`, node and esbuild size their thread pools from `nproc`. This is not
  Chromium misbehaving and it is not fixable in the application - it is the reason the hosting side
  has to leave room, and the reason upskald's `playwright.config.ts` was deliberately **not**
  changed.
- **The fix made it faster, which no part of the diagnosis predicted.** With `TMPDIR` on a
  disk-backed bind mount the e2e leg went from 9.0-9.9 minutes to **4.7**, the whole gate from
  ~1,160 s to **888 s**, `/tmp` peaked at **17 MB** instead of 2,047, and Chromium held **38 MB** of
  shared memory instead of 1,925. The likely reading - offered as a reading, since it was not
  measured directly - is that most of that 1.9 GB was self-inflicted: with the cgroup pinned,
  Chromium could not evict its own discardable segments, so it kept allocating more. On disk the
  loop never starts.

## The mirror is not a cache, and the second key cannot go where the first one is

Built 2026-08-22, when PR #241 merged and the fleet could not see it: the mirror still read a commit
from two days earlier, and re-seeding it existed only as a hand step written down nowhere - standing
in front of every verification from that day on.

- **A phase container cannot simply clone the branch it needs, and the mirror is where that
  requirement was moved to.** Three reasons, and only the first is about credentials.
  `avanserv/upskald` is **private** and the runner may hold no GitHub credential in any form - not a
  token, not a `gh` login, not a `.netrc`, not a credential helper, asserted against the argv by
  `tests/test_phase.py` - so a container that clones from GitHub is a container holding a credential
  for GitHub. The **base of the diff has to come from a repository the phase cannot write**, so
  conduct needs a host-side copy whatever the container does; the copy is not avoidable, only
  duplicated. And **one host-side copy is what pins the base**: worktree and base come out of the
  same object store refreshed at one moment, where two independent clones straddle a push with
  nothing saying so. What was never load-bearing is the workstation, and that is the half that went.
- **A second deploy key must not be added to the existing `Host github.com` block**, and the failure
  if it is does not name the cause. `~/.ssh/config` pins that host to `~/.ssh/agents_deploy` with
  `IdentitiesOnly yes`, so a second `IdentityFile` either loses to it or races it - and **GitHub
  answers a valid key for the wrong repository with `repository not found`**, which reads as a typo
  in the remote URL. `conduct/mirror.py` passes `-F /dev/null -i <key> -o IdentitiesOnly=yes` and
  drops the config file from consideration entirely: ordering identities against it is not
  deterministic, and ignoring it is. Proved in all four directions - each key reaches its own
  repository and neither reaches the other.
- **Refreshing the mirror at verification time is the obvious improvement on a 72-hour refusal, and
  it is a bug.** `main` advancing after the phase branched makes `git merge-base --is-ancestor base
  head` fail, so a fresher base turns a good run into *"the phase handed back history that does not
  build on the base it was given"* - a refusal that names the phase for something the refresh did.
  The fetch goes in `prepare_worktree`, where it gives the phase a fresh base and lets verification
  measure against the same one.
- **A dispatch refreshes the mirror itself, and the base has to be PINNED at that moment or it moves
  under the finished run.** `prepare_worktree` fetches before it clones, so a phase never runs
  yesterday's code and the nightly timer is only a backstop. But `conduct verify` runs later and read
  the base **live** out of staging, which re-fetches from the mirror on every call - so the nightly
  timer, or any other phase's dispatch refresh, changed the base of a run that was already over. The
  narrowed diff is the quiet half; the loud half is that once `main` advances at all,
  `merge-base --is-ancestor` fails and a good run is refused with *"the phase handed back history
  that does not build on the base it was given"*, **naming the phase for what the refresh did**. The
  base is a column on the run row now, and a pin that no longer resolves - a force-push on the base
  branch - is reported rather than silently replaced.
- **`CREATE TABLE IF NOT EXISTS` does not add a column to a table that already exists**, and the
  failure is not at deploy time: the statement is a no-op, the column is silently absent, and the
  first `UPDATE` naming it raises inside a phase that has already run. Migrate by inspecting
  `pragma_table_info` rather than by catching the exception - "duplicate column name" and a real SQL
  error arrive as the same `OperationalError`.
- **A mirror that stopped fetching is indistinguishable from one nobody has pushed to.** Its refs
  are valid, every clone works, every phase runs, and the only thing that is wrong is that the diff
  a human approves is against a base GitHub moved past. `conduct/verify.py` refuses at 72h, which is
  the backstop and not the detector - by then three nightly fetches have failed silently.
  `agents.mirror_fresh` reads **`FETCH_HEAD`'s mtime**, which dates the *attempt* rather than the
  change, so "nothing moved upstream" does not read as "the timer stopped".
- **The two bare repositories stay two, and the reason survives the credential.** Three of the
  reasons `conduct/staging.py` gives for not reusing the mirror dissolve once conduct controls the
  refspec. A fourth does not: `git clone --local` copies **every** ref, and staging accumulates
  `refs/conduct/runs/<run-id>` for ever, so a single repository would hand each new worktree every
  prior phase's commits, growing without bound.

## The control plane's arrow, and three states that look alike in the journal

Built 2026-08-22 with the polling half of the orchestrator.

- **conduct polls Windmill and Windmill has no route to conduct, which is containment rather than
  style.** A host-side listener needs either a unix socket - the same `container_t -> unconfined_t :
  unix_stream_socket connectto` denial that stops any container reaching the podman socket - or a
  TCP port plus a firewalld hole `ucore.bu` can only add at first boot. Both spend real containment
  to give an internet-facing container an RPC that spawns `claude`. In `paths.ts` this shows up as
  `conduct` being a pseudo-node that may **never** appear as a `to`; there it reads as a modelling
  rule and it is the security property.
- **Work arrives as a suspended flow step, so the transport is the human gate's own mechanism** -
  and what is conduct's and what is a human's is decided by the **module id**, which comes from the
  flow definition in git rather than from a payload the step computed. **conduct answering an
  approval step would be conduct approving its own gate**, so the guard is asserted by a test that
  fails the moment it is removed, and proved live against a planted human gate that conduct left
  suspended and never once mentioned. Refusing costs nothing either, because a refused step simply
  stays suspended - so the cascade can stay as blunt as it is.
- **`jobs/queue/list` DECLARES `args` and `flow_status` and returns both null.** The OpenAPI
  describes `QueuedJob`'s type, not what that endpoint populates; the list is a lightweight
  projection. Discovery is therefore one call plus one `jobs_u/get` per suspended job, which is
  cheap only because the normal number of suspended jobs is zero. Reading the schema is not
  measuring the endpoint.
- **A `suspend` belongs to the module it PRECEDES, which is the reverse of the obvious reading.**
  The module carrying it reads `Success` once it has run and the module *after* it reads
  `WaitingForEvents` and is what `flow_status.step` points at. The first flow put conduct's name on
  the module declaring the wait, so conduct read the id of the module that was waiting, found a name
  it did not own, and skipped it - **no error, no log line, and a job that would have sat suspended
  for its full 24-hour timeout**. Match on the module type as well as the index: `step` alone names
  whichever module the flow is at, and only `WaitingForEvents` means somebody is being waited on.
- **A drift check that fires on every flow the server has ever stored is not a check.** Windmill
  resolves a dependency lock into each `rawscript` module, so comparing a deployed flow against git
  byte-for-byte never matches. Strip the generated keys **by name**: "git's keys must match and the
  server may add anything" would also accept a `retry:` or a `cache_ttl:` added in the UI, which is
  the drift the check exists for.
- **`agents.approvals_pending` counts conduct's steps as well as a human's**, and cannot tell them
  apart in SQL, because both are `suspend > 0` on the same mechanism. It is left counting both and
  the message says so: conduct claims its own within one 60s poll, so anything reaching the 12-hour
  threshold is genuinely stuck whoever it was waiting on.
- **The answer is written to the database before it is delivered, and the order is the whole point.**
  A phase that succeeded and then could not be reported is twenty minutes already spent;
  rediscovering the same suspended step next cycle spends it again. A row with a payload and no
  `resumed_at` means retry the **resume** and never the phase. A crash *during* a phase is the
  opposite case and needs nothing: no row was written, so the reconciler's existing path covers it.
- **Not-configured and configured-but-broken must differ, and here they are one variable apart.**
  An unset `WINDMILL_CONDUCT_TOKEN` **holds** the poll and leaves `last_ok_at` advancing, because a
  rollout in progress must not look like a fault. A **401** stalls the heartbeat, because a revoked
  token is a fleet that has stopped taking work while every container is healthy, every unit is
  active and nothing else would ever say so. Do not "fix" a 401 by clearing the value.
- **A flow is a row in Postgres the UI can edit with nothing in `git diff`** - the same shape
  `agents.worker_lanes` exists to watch. `serve` rewrites it from git at every start, so drift is
  self-healing rather than detected, which is why there is no `agents.flow_drift` check: nothing has
  to grade a difference it can simply undo.
- **The verify lane stopped being the semaphore when the arrow inverted.**
  `windmill-worker-verify` was built as the one-verify-at-a-time mechanism on a design where
  Windmill dispatched. Under polling, conduct's one-lease-per-project is the semaphore and a
  suspended step occupies no worker at all - so the lane is bookkeeping and spare capacity. The
  quadlet still reads as though it were a limit.

## Indexers

- **The ISP resolver returns a blocking page for several indexer domains.** All three distinct
  1337x hostnames resolved to one address, `193.191.210.104`, and four indexers failed as "DNS/SSL
  issues" while every container looked healthy. `prowlarr` and `flaresolverr` therefore carry
  `DNS=9.9.9.9` / `DNS=1.1.1.1`. Measured from a throwaway container: the request that dies at the
  sinkhole reaches the real Cloudflare-fronted host and returns a 403 challenge, which is exactly
  what FlareSolverr is on `net-solver` to solve. **A DNS failure here looks like an application
  fault, so compare a suspect hostname against a public resolver before believing the site is down.**
- **THE DNS OVERRIDE WORKS, AND IT IS NO LONGER THE EXPLANATION FOR A DOWN INDEXER.** The entry above
  is why the override exists and stays true as history; it stopped being the diagnosis. Checked on
  2026-08-15 when `home_server_indexer_up` read 0 for six of seventeen: `DNS=9.9.9.9` **is** in
  effect - aardvark-dns records `9.9.9.9,1.1.1.1` as prowlarr's upstream, and a container's
  `resolv.conf` naming the bridge gateway is normal rather than evidence against it - FlareSolverr
  was healthy and solving challenges in ~11 s, and every failing hostname resolved to a plausible
  public address. **The six zeros were five unrelated causes**, none of them DNS: a dead mirror
  (`1337x.st`, cert name mismatch), its exact duplicate, two Pirate Bay entries that query the same
  `apibay.org` host as a third and so tripled the load on something already returning 503, a 502 and
  a 403. Four entries were deleted; the remaining zeros are other people's sites being down, and are
  now *correct*.
- **Prowlarr pushes every indexer to every application and retries the refused ones for ever.** One
  indexer, `Nyaa Trusted - Live Action`, returned results in Prowlarr category `129933` - the
  unmapped `>=100000` range - which is neither `5000:TV` nor `2000:Movies`, so Sonarr and Radarr both
  refused it correctly and Prowlarr re-offered it every six hours, four `400 BadRequest` at a time,
  at WARN. It had never delivered anything. **The gap is invisible by design**: nothing compares the
  three indexer counts, which is why `home_server_arr_indexers{service=...}` now reports all three.
  **Some gap is correct** - a movies-only indexer belongs in Radarr and not Sonarr - so read the
  three numbers and the log; do not alert on equality.

## Discovery: three ways to find nothing while everything is green

Audited on 2026-08-19, after "Sonarr and Radarr cannot find some of the requested media" and the
obvious question of whether to add indexers. **None of it was indexer coverage**, and adding
indexers would have made two of the three worse. The pool was 13 configured, 12 enabled, 9 actually
answering; four had never served a single query and were deleted.

- **MOST OF WHAT IS "MISSING" IS NOT RELEASED YET, and the field that says so is not the obvious
  one.** Sixteen of Radarr's twenty-one wanted films were `status=announced` - Avengers: Doomsday,
  The Legend of Zelda, a 2027 Narnia. **Do not filter on `isAvailable`**: every movie here carries
  `minimumAvailability: announced`, so `isAvailable` reads **true for all twenty-one**, a film two
  years from a cinema included. It answers "may Radarr grab this", not "does this exist", and the
  two coincide only by accident. `status`, plus `digitalRelease`/`physicalRelease` against now, is
  the honest test. Reporting one total would have read as twenty-one things going wrong; five is
  the real number, and the gap between the two counts is the only one worth looking at.
- **THE `[VO]` PROFILE FLOOR WAS UNREACHABLE, AND CLAUDE.md ASSERTED THE OPPOSITE.** That file
  said "a VO-only release scores ~50, so it is grabbable". Measured against profile 9:
  `Lang: Original` is worth **10**, not 50, and the whole scale is `Audio: Surround` 10,
  `Codec: x264` 10, `x265` 20, `AV1` 30, `Lang: Original` 10, `Lang: Original + French` 500.
  Against `minFormatScore: 30`, **Silent Hill: Revelation 3D returned 124 releases and approved
  ZERO**; the best-scoring non-3D candidate among them scored 20. Every rejection was profile-side,
  so more indexers would only have produced more releases to reject. `Lang: Original` is now **30**,
  which makes the documented intent true rather than loosening the profile: a release with
  identifiable original-language audio clears the bar alone, one with no language information at all
  (score 0) still does not. After the change: 2 approved at score 40. **A number quoted in prose is
  not a measurement** - this one was wrong for as long as the profile existed, and the symptom was
  indistinguishable from "no release exists".
- **A BACK-CATALOGUE TITLE IS SEARCHED ONCE, AT ADD TIME, AND NEVER AGAIN.** Neither application has
  a scheduled missing search; everything automatic afterwards is RSS sync, which only ever sees what
  an indexer published **recently** - `Reports found: 411, Reports grabbed: 0` against a series that
  ended in 2004. Sex and the City was added 2026-08-18 18:50 and had 0 of 94 episodes; an
  interactive search on S01E01 returned **three releases, all three approved**, Remux / Bluray /
  WEB-DL 1080p at 5-21 seeders. The releases were there the whole time and nothing asked twice.
  `bin/search-missing.py` on `home-server-search.timer` is the fix.
- **AND IT SEARCHED BY SEASON, WHICH WAS THE OBVIOUS ECONOMY AND RETURNED NOTHING.** One query
  instead of thirteen, against a Prowlarr that was already answering Sonarr with
  `429 TooManyRequests` - written as the first rule, and disproved by the first live run. All six
  seasons came back `Season search completed. 0 reports downloaded`, having processed 4 to 10
  releases each, **because a season query asks an indexer for a season PACK** and these trackers
  index a 1998 series one episode at a time. The identical episodes searched individually queued
  all twelve of season one inside the hour. Measured cost of doing it the working way: 12 episodes
  x 8 indexers = 96 queries in about seven minutes, **zero 429s and zero indexers backing off** -
  against the ~770 a day RSS sync already does unattended. **A cheaper query that returns nothing
  is not cheaper**, and the per-run cap is counted in episodes because an episode is what costs a
  query.
- **A STALLED DOWNLOAD BLOCKS EVERY ALTERNATIVE RELEASE, AND REPORTS ITSELF AS `downloading`.**
  Kaamelott: The First Chapter had sat at 5.5 GB remaining of a 29.8 GB remux since 2026-08-14,
  "stalled with no connections". Because the queued item already meets cutoff, Radarr refused all
  **49** candidates with `Quality for release in queue already meets cutoff` - including six at
  score 870 with 48 and 68 seeders. So the most effective way to be unable to find something is to
  already be failing to download it, and nothing in the queue view says so. `search.stalled_queue`
  now warns. **It is named and never cleared**: removing the item deletes a partial download, which
  is a person's decision and not a timer's.

## The publish path, and two ways a killed phase never came back

- **A REPORT IS A VALUE, NOT A STATUS.** A Windmill flow module whose body is `return report`
  succeeds whatever the report says, so a payload of `{"ok": false, "exit_code": 1}` is recorded as
  a **green flow** - nothing raises, `CompletedJob success=true`. A failed gate had looked like a
  successful run since the transport landed, and the live proof did not catch it because the gate it
  ran passed. Harmless at two modules; the moment a verification and an approval sit behind it, a
  failed phase flows into twenty minutes of verifying a tree that already lost and then asks a person
  to approve it. The module raises now - and raises rather than `stop_after_if`, because a stopped
  flow is recorded *successful* and a failed gate is not a success.
- **A PHASE KILLED MID-RUN WEDGED ITS OWN STEP FOR EVER, and the code's own comment denied it.**
  `poll.py` opens the `dispatch` row before it dispatches, so a SIGKILL leaves a row with a NULL
  payload: the retry pass skips it (no payload) and the discovery pass skips it (a row exists). The
  lease, the network, the containers and the tree are all reclaimed and **the flow step stays
  suspended for its full 24-hour timeout with nobody owning it**, while `agents.approvals_pending`
  blames a person at twelve hours. Being killed mid-phase is a **designed** path here - the reboot
  window escalates past its second refusal - so it was reachable every Sunday morning, and
  `state.py` said *"A crash DURING a phase is the opposite case and needs nothing: no row was
  written"*. A row was written. The reconciler clears it, bounded by `REAP_AFTER_SEC` so a live
  phase's row is never touched.
- **THE RESUME RETRY LOOP HAD NO PREFIX GUARD.** The rule that conduct never answers a human's gate
  lived at exactly one call site, on the discovery path; the retry loop resumed every unresumed row
  with no check on `module_id`. Nothing could put a human-gate row there, so it was safe by accident
  - and one plausible way to record a sent notification, a `dispatch` row keyed
  `(job_id, "publish_pr")`, would have made the next cycle **approve the gate and open the pull
  request**. The guard belongs to resuming, not to a call site, and the notice has its own table.
- **`main` IS NOT BRANCH PROTECTED and GitHub has no ref-scoped deploy key**, so nothing on the far
  side refuses a push to the default branch from a write-capable credential. The name check in
  `conduct/publish.py` is the entire boundary - which is why an empty branch prefix is refused
  outright (`startswith("")` is true of everything, so it would silently make the guard a no-op with
  every test still passing) and why the name goes through `git check-ref-format` rather than a second
  regex: `WORKTREE_RE` admits `.`, so `a..b` is a legal worktree id and an illegal ref component.
- **A BRANCH NAMED FOR A REUSED WORKTREE LETS A PULL REQUEST CHANGE UNDER AN APPROVAL.** Worktree
  ids are reused deliberately - they hold the `node_modules` that make the gate minutes - so
  `agents/<worktree>` would carry every run. Run N+1 force-pushes while run N's approval is still
  suspended, a person approves a card describing run N, and the pull request opens on N+1's commit,
  with every check passing. The head sha goes in the branch name: immutable, no `--force`, nothing
  to lease, and `Everything up-to-date` is the correct answer to verifying twice.
- **A DEPLOY KEY HAS NO REST SURFACE AND A `pull_requests:write` PAT HAS MORE THAN ITS NAME.** The
  key cannot open a pull request, comment or label at all, which makes half the credential split
  structural. The token is the other half and it includes **labels** and **reviews**, and a
  fine-grained PAT acts as *the user* rather than a Bot - so `auto-merge.yml`'s `sender.type != 'Bot'`
  guard does not exclude it and that token could arm auto-merge on its own pull request. Accepted and
  recorded; what protects it is that the flow is the only actor, not that the credential is
  incapable. The same honesty applies one level up: a workspace-**owner** token can read any variable
  and run any job, so the split contains tier 1 and accident, never a compromised conduct.
- **ntfy WOULD HAVE DELIVERED NOTHING IN FOUR DIFFERENT WAYS, all of them exiting 0.** It renders
  markdown in its **web app only** - the phone apps show the source; `X-Message` cannot carry a
  newline, so the body must be JSON; the default message limit is **4096 bytes** and an oversized one
  is refused with a 400 rather than truncated; and it caches for **12 hours** against a human gate
  that waits seven days, so **a once-ever notification is lost for ever** if the phone was off for
  thirteen. The notice repeats every six hours while the step is still suspended.
- **A HOST-SIDE PUBLISHER HAS TO COME IN THROUGH THE FRONT DOOR, AND THE HOURLY BATTERY NEVER LOOKS
  AT THAT ROUTE.** ntfy is on `net-metrics` and publishes no host port, and `routes.ntfy` lives
  behind `--routes`, which is opt-in - so DNS, DuckDNS, the WAN address, the router's hairpin and the
  ISP would all sit in the path of the fleet's only notification with nothing hourly measuring any of
  them. Forcing the connection to Caddy on this host keeps the URL, the TLS name and the certificate
  and deletes all of it: 28 ms against 178 ms, both 200. The edge in `paths.ts` is therefore
  `conduct -> internet` and **not** `conduct -> ntfy` - the direct route does not exist, and the lint
  cannot catch that lie because it short-circuits any edge touching a pseudo-node.
- **A PLANTED COMMIT CANNOT PROVE THE CHAIN.** `prepare_worktree` resolves `origin/<ref>` and does
  `checkout --force --detach` then `reset --hard`, so anything committed by hand is orphaned before
  the phase starts - the run reaches verification, refuses "the phase committed nothing", and proves
  only the refusal. A `probe` phase running `git commit --allow-empty` produces a real commit with no
  model call and no credential, an empty diff that flags nothing, and a gate that passes because the
  tree is identical to a known-green base.
- **THE BASE PIN READ THE REPOSITORY THE PHASE WAS NOT CLONED FROM, and it blamed the phase for
  other people's commits.** `dispatch` pinned with `staging.base(project)`, which defaults to the
  **staging** repository - and staging is only fetched from the mirror by `staging.ensure()`, which
  runs later, inside verify. So the pin captured staging's PRE-refresh state while the worktree had
  just been cloned from the freshly refreshed mirror. The diff is then measured from a base older
  than the one the phase branched from, and **every commit somebody else pushed in that window is
  attributed to the phase**. Found on the first end-to-end run of the publish path: a phase whose
  entire output was `git commit --allow-empty` was refused for touching `Makefile` and
  `e2e/playwright.config.ts`, neither of which it had gone near. **The other direction is the one
  nobody would have caught** - a stranger's changes on the approval card as the agent's work. The
  worktree is cloned from the mirror, so the mirror defines the base; verify still reads staging,
  because that is where the phase's commits were fetched to and where the diff is computed. Two
  callers, two repositories, which is what the argument is for.
- **THE ENCODER GATE REFUSED ON A DEVICE THE FLEET CANNOT ADDRESS.** A phase runner is given no
  `--device`, no CDI reference and no `--gpus`, so refusing to dispatch while a transcode ran was
  contention for hardware the fleet has no route to - while CPU, memory and IO, which do contend,
  are bounded by `app-agents.slice` and by `nice -n 10`/`CPUWeight=20`. **And it failed in
  aggregate**, the same way the reboot window's encoder veto did: defensible on every individual
  refusal, and because dispatch is CONTINUOUS, any transcode queue at all meant the fleet never
  started. Found on the first end-to-end run - four files queued, two mid-flight, and the first
  thing the poll loop said was that it was holding. Recorded now rather than gated on, which is what
  I/O pressure already gets. The reboot window's gate is untouched: killing a live transcode to
  apply an OS image is a real cost that deserves a real refusal.
- **A DRIFT CHECK CAN FIRE ON A KEY THE SERVER REFUSES TO KEEP.** Windmill does not store a suspend
  key whose value is its default, so sending `continue_on_disapprove_timeout: false` made
  `conduct flow --check` report DRIFTED for ever on a flow that was exactly right - git held a key
  the server had dropped. **The mirror image of the `lock` trap**: that one is the server ADDING what
  git did not send, stripped by name; this is the server DROPPING what git did send, and the fix is
  not to send it. Detection is unharmed, because a UI edit setting it to `true` is not the default
  and therefore IS stored. Caught on the first deploy of the flow, the only run where it would have
  been obvious rather than ambient.
- **A FOLDER PATH IN WINDMILL IS A STRING, NOT A REFERENCE.** `f/agents/phase` deployed happily into
  a folder that does not exist, so a secret placed under the same path would carry no folder ACL.
- **`render-template.py` EXITS ON AN UNSET VARIABLE**, so adding one to `apps/ntfy/server.yml` makes
  ntfy refuse to start until `.env` carries it - and ntfy is the alert path, so that failure cannot
  page you about itself. `sops` and the push have to land before the server renders, which is the
  order CLAUDE.md's secrets block already gives; the hazard is restarting ntfy after a `git pull` and
  before `./bin/render-env.sh`.
- **DRAFT PULL REQUESTS ARE A PAID-PLAN FEATURE ON PRIVATE REPOSITORIES**, and none of a repository's
  merged pull requests proves the plan allows them - `avanserv` is on `team`, checked. Opening as a
  draft is the right posture anyway: `ai-review` is the **only** draft-gated job in `ci.yml`, so a
  draft gets the whole pipeline without a robot reviewing a robot, and auto-merge cannot arm on it.
  Note that `CI Passed` counts a skipped job as a pass.

## A restart that cut a stream, and the gate that was looking at the wrong device

- **THE NIGHTLY CONTAINER UPDATE INTERRUPTED A LIVE JELLYFIN SESSION, and the series recorded the
  whole thing.** `podman-auto-update` runs at ~00:00 UTC and Jellyfin follows `:latest`, so it is
  recreated whenever the image moves. On 2026-08-19 that was 00:20:30. Reading
  `sum(home_server_jellyfin_sessions)` and `home_server_jellyfin_sessions_total` at one-minute
  resolution: `playing=1 total=3` steady from 00:10 to 00:20, **no sample at all at 00:21** because
  the collector could not reach a container that was down, `playing=0 total=0` at 00:22, then
  `playing=1 total=1` from 00:23 onward. One client resumed; the other two never came back. It is
  the ONLY night in ten that Jellyfin's image actually moved, which is what makes this worth a gate
  rather than a reschedule - the exposure is roughly weekly, and moving the hour changes the odds
  without removing them.
- **`podman auto-update` HAS NO PER-CONTAINER FILTER.** podman 5.8.4 offers `--authfile`,
  `--dry-run`, `--format`, `--rollback` and `--tls-verify`, and nothing else - so "update everything
  except Jellyfin" is not a thing that can be asked for. Dropping `AutoUpdate=` from the quadlet is
  not the same request: it turns Jellyfin's updates off permanently rather than conditionally, gives
  up podman's rollback (which `Notify=healthy` exists to arm), and trips `update.policy_count`,
  which derives both sides of its count from the same authority and FAILs on a mismatch. So the
  whole run is gated, which costs nothing: nothing here needs an image on the night it ships.
- **`ExecCondition=` IS THE PRIMITIVE, NOT `ExecStartPre=`.** A non-zero `ExecStartPre=` FAILS the
  unit; a non-zero `ExecCondition=` (1-254) SKIPS it and leaves it not failed, while 255 or a signal
  still fails. That is exactly the property `bin/reboot-when-staged.sh` gets from `refuse()` exiting
  0, and it is why `bin/update-when-idle.sh` exits **1** to refuse - the one place the two scripts
  invert. A deferral that marked the unit red would be a night when everything worked correctly and
  the host reported a fault.
- **THE REBOOT WINDOW HAD THE SAME HOLE FROM A DIFFERENT DIRECTION, and the existing gate could not
  see it.** `bin/reboot-when-staged.sh` asked `nvidia-smi --query-gpu=utilization.encoder`, which is
  a perfectly good question about transcoding and says nothing about playback: **a DirectPlay
  session hands the file to the client untouched and opens no encode session at all**, so the
  encoder reads 0% while a film is playing. Measured on this host. For as long as that section was
  one gate, the Sunday 05:00-09:00 window could cut a stream with every check passing.
- **THE SAME MEASUREMENT IS PRICED TWO WAYS ON PURPOSE, and getting this backwards is the trap.**
  `bin/jellyfin-watching.sh` exits 2 for "running but unaskable". The reboot gate treats that as a
  refusal, because unknown is not idle and the cost of a wrong reboot is a car journey. The update
  gate treats it as go, because failing closed there means a broken Jellyfin API silently stops all
  twenty-seven containers updating while every unit reads healthy - the "host stops taking updates
  and nothing says so" failure arriving from yet another direction. `update.playback_probe` is what
  keeps the open direction from being a blind spot. A container that is NOT RUNNING is 0 rather than
  unknown in both, since there is no session to interrupt in one that is already down.
- **A STALENESS FILTER AND A CEILING CATCH DIFFERENT THINGS, AND BOTH ARE NEEDED.** A client that
  vanishes without telling the server lingers in `/Sessions` with a frozen `LastPlaybackCheckIn`, so
  a session counts only if it checked in within 300s. That drops ghosts and does nothing at all
  about the case the data actually shows: **one unbroken run of 18.4 hours**, which a browser tab
  left open on a paused episode sustains with perfectly fresh check-ins. Only the 3-day ceiling
  breaks that. Three days rather than the encoder's fourteen because the trade is priced
  differently - a dropped stream costs about fifteen seconds with the position already saved, where
  a killed transcode costs an hour of GPU time.
- **THE HOST IS ON UTC AND THE HOUSEHOLD IS NOT**, which makes every `OnCalendar=` in
  `host/systemd/` easy to read wrongly. `timedatectl` reports UTC, so podman's stock `OnCalendar=daily`
  was already firing at 02:00 local rather than midnight, and "move it to 5am" would have landed it
  at 03:00 UTC - exactly on `home-server-backup`, restarting containers underneath restic, which is
  the partial-snapshot-and-a-lock condition `reboot-when-staged.sh` already refuses over. The window
  is 00:00/01:00/02:00 UTC: three attempts, the quietest band in the session series, and stopping
  one hour short of the backup.
- **WIDENING A `Persistent=true` TIMER'S CALENDAR FIRES IT IMMEDIATELY ON THE NEXT
  `daemon-reload`**, which is the mirror image of the trap one entry over - there, enabling a
  Persistent timer writes its stamp straight away and it does NOT fire. Observed on deploy: the
  stamp held `Sat 00:00:49` from the last run under `OnCalendar=daily`, the new
  `00,01,02:00` made `Sat 02:00` a scheduled elapse that had been missed, and systemd ran the unit
  at 19:16:57 the instant the drop-in loaded. **A new calendar creates missed elapses in the past,
  and Persistent catches up on them.** Harmless here because the gate refused it - the whole
  deployment was a live test of the gate - but the same reload on an UNGATED unit would have
  restarted twenty-seven containers on a Saturday evening. Deploy a widened update timer when you
  would be content for it to run there and then, or clear the stamp first.
- **A skipped unit reports `Result=exec-condition`, not `Result=success`.** It is still
  `ActiveState=inactive`, still absent from `list-units --failed`, and `is-failed` still says no -
  which is the property that matters and the one the design rests on. Recorded because a reader
  checking `Result` after a deferral would otherwise read `exec-condition` as a fault.
- **A SKIPPED RUN CLEARS `ExecMainExitTimestamp` RATHER THAN LEAVING IT STALE**, and that is the
  sharpest edge in this whole change. After one `ExecCondition=` refusal the unit reported an empty
  `ExecMainStartTimestamp` AND an empty `ExecMainExitTimestamp` under a fresh `InvocationID` - on a
  day it had genuinely run and finished at 00:01:45. So `check_timer_run` does not go gradually
  stale over its two periods: it reports **"container update has never run"** and FAILs from the
  FIRST deferral, on a host that updated eight hours earlier.
  **This was got wrong twice before it was measured.** The first version of `update.podman_run`
  assumed "never advances" and WARNed whenever a streak was open, which fired on a single night's
  deferral - the gate working correctly - and took `summary.status` with it. The fix for THAT
  assumed the stamp would merely be old and required it to be past 48h, a condition that can never
  be true because the field is empty, so every deferral went straight to FAIL. The check is graded
  on the DEFERRAL age now, and touches nothing that reads the unit's own timestamps.
- **THE SYMLINK LOOP GLOBS BY EXTENSION, AND THIS IS THE THIRD TIME THAT HAS COST SOMETHING.**
  `host/systemd/README.md` linked `*.service.d` only, so the first `*.timer.d` in this repository
  was invisible: `daemon-reload` succeeded, `systemctl cat` showed podman's stock timer, and the
  retry window did not exist. Same shape as the `Slice=` entry above. The glob now covers both, and
  an existing host needs the link made by hand once.

## The dashboard measured one thing twice, and drew another thing two ways

- **`sum(rate(node_disk_read_bytes_total))` COUNTED THE MEDIA SPINDLE TWICE, and the number looked
  entirely plausible.** node-exporter's diskstats collector drops partitions by default but not
  device-mapper, and `dm-0` is stacked on `sda` - so the sum added the same traffic at two layers.
  Measured on 2026-08-22: `dm-0` at 782.41187 GB read against `sda` at 782.41410 GB, which is one
  workload seen twice rather than two workloads. The System page had reported roughly double the
  host's disk throughput for as long as the chart existed, on a metric nothing else cross-checks.
  `device!~"dm-.*"` is the fix. **The general shape is the one this file keeps recording**: an
  aggregate over a label set nobody enumerated, where every individual series is correct.
- **A BYTE AXIS STEPPED IN BASE TEN IS ROUND BEFORE THE UNIT CONVERSION AND RAGGED AFTER IT.** The
  first labelled y axis picked 1/2/5-times-a-power-of-ten ticks, which `fmt.bytes` then divided by
  1024 to print: a 16 GiB frame came out "0 B / 5 GB / 9 GB / 14 GB". Nothing was wrong with the
  data or with the tick placement; the scale was simply unreadable, and it read as a rendering bug
  in the chart rather than as a unit mismatch. Byte and rate axes step on powers of two now
  (`tickBase: 1024` in `MetricChart`), and read "0 B / 4 GB / 8 GB / 12 GB / 16 GB".
- **THE SAME FINDINGS WERE DRAWN TWICE, IN TWO VISUAL LANGUAGES THAT DISAGREED.** A strip of tinted
  cards at the top of the System page and a list below the metrics both read `host.problems`. The
  strip was capped at three, so which findings existed depended on which half of the page you looked
  at; and a `note` rendered **amber** in the strip and **grey** in the list, because the strip bound
  `:class="c.status"` and only `.fail` had an override, so `note` fell through to the warn
  treatment. `checkTone()` in `src/health.ts` is the single mapping now, beside `containerTone` and
  for the same reason. No fixture had a `note` in it, so neither the fixtures nor `bin/lint-repo.sh`
  could have caught this; one has now.
- **THE DEAD MAN'S SWITCH WAS RENDERED AS A WARNING, WHICH IS THE ONE THING IT MUST NEVER LOOK
  LIKE.** `Watchdog` is `expr: vector(1)` at `severity: heartbeat`, so it always fires and firing is
  the healthy state. `src/api/alerts.ts` fetched with no filter and the page coloured anything that
  was not `critical` as `warn`, so the alert meaning "the notification chain works" sat permanently
  above the real ones and inflated the firing count. It is filtered out now - but **hiding it must
  not hide its absence**, which is the only thing it was ever able to say, so a response that does
  not contain it raises a `fail` line in its place.
- **THE LEGEND WAS CORRECT ON THE ONE CHART IT WAS WRITTEN FOR, AND REUSE IS WHAT BROKE IT.** The
  swatch bound `background: stroke` - the CHART's tone - where a line is drawn at the SERIES' own,
  and took its brightness from `bandOpacity` (`0.42 / 0.30 / 0.20`) where a line uses
  `Math.max(0.5, 1 - i * 0.3)` (`1.0 / 0.7 / 0.5`); it also ended in a `.reverse()` the crosshair
  readout does not, so one component listed one set of series in two orders. **All three are
  stacked-chart assumptions**, and on the memory stack it was written for every band shares the
  chart's tone and `bandOpacity` really is the ramp - so **not one of them could fail until the prop
  was put on an unstacked chart**, where `/ci` drew three lanes in teal, orange and red under three
  identical faint teal swatches. The correct derivation was in the same file the whole time, three
  functions away, in the readout - the same shape as the `note` bullet above and as *"one artefact
  for two readers"*. `seriesStyle()` is the single copy now; `stroke` survives only for the area
  gradient and says so. Two things reading either half alone would miss: a **per-series tone is not
  drawn on a stack**, so the key must not invent one, and its **`index` is the BAND index there** -
  `stackedAreaPaths` drops a series with no finite point at all and renumbers, so a host with no swap
  device would have shifted every remaining band's brightness. That second one was live and
  unreachable only because all four memory bands are always present.
- **The hue it was failing to copy should not have existed.** `LANE_TONES = ["ok", "warn", "fail"]`
  made lane 3 red permanently - hue as identity, where hue is status everywhere else on this
  dashboard - so the lanes table drew a healthy lane 3's rail teal from `laneTone()` and the chart
  below drew that lane's disk line in the failure colour. **Fixing only the legend would have
  published that as a formal key.** `charts.ts` states the rule in capitals one function above the
  ramp; `/system` follows it for the two GPU cards; `/agents/fleet` shows what hue is for - `runs`
  teal, `runsFailed` red **because they are failures**. Brightness separates the lanes now, and it
  **floors at 0.5**, so a fourth lane would be indistinguishable from the third and only the legend
  would name it. And `charts.ts` had never been loaded by `fixtures/smoke.mjs` at all: four
  extractions have been made into plain modules *because* a computed in a `.vue` file is unreachable,
  and nobody checked whether the module those computeds already call was reachable.

## The credential that could not read the number, and four defects on the path to it

- **A `claude setup-token` cannot read `GET /api/oauth/usage`**, and that is the finding the whole
  quota design turned on. The endpoint returns exactly what three consumers had promised since the
  observability tier shipped - account-wide `five_hour.utilization` and `seven_day.utilization`, in
  0.26 s - **with the credential a signed-in workstation holds**. From the server, with the real
  token, it answers `403 permission_error: OAuth token does not meet scope requirement
  user:profile`. An interactive credential carries that scope; the only long-lived credential a
  headless machine can hold carries what is needed to run the model and no more. **Measuring the
  endpoint with the wrong credential and calling it available is the mistake that was one step
  away** - the first measurement did use the interactive one, and the design would have been built
  on it.
- **The signal that IS available comes from the model call itself**, which is better than a
  fallback: `--output-format stream-json` emits a `rate_limit_event` carrying the API's own unified
  rate-limit headers - `allowed` / `allowed_warning` / `rejected`, per window, with the epoch that
  window clears. No second credential, account-wide because it is the API's accounting rather than
  a tally anybody keeps, and it cannot drift from what the model saw because it **is** what the
  model saw. The same stream carries the `result` object, so one output format serves the pacing
  and the accounting both. The cost is that it is a status rather than a number, and that it only
  updates when a phase runs - so **absence must PROCEED rather than refuse**, or the fleet can
  never produce the reading that would unblock it. That is the exact inverse of the rule the
  endpoint design had, and the two are one line apart in the same function.
- **`resets_at` removes the need for a staleness heuristic entirely.** A percentage goes out of
  date silently, which is why the old check graded the age of the reading before the reading. A
  status carries the moment its window rolls over, so a hold expires by itself and nothing has to
  estimate.
- **`shutil.rmtree` on a symlinked directory deletes NOTHING and raises where you cannot see it.**
  CPython's fd-walk does an lstat/fstat samestat check and raises `OSError("Cannot call rmtree on a
  symbolic link")` before the scandir that would unlink anything - so with `ignore_errors=True` the
  call is a silent no-op, and `os.path.isdir` had already followed the link and said yes. In
  `gitsafe.sanitize` that meant a planted `.git/hooks -> ./real` survived, and `git checkout` then
  ran `post-checkout` as `core` on the host, outside the cgroup, the namespace, the capability set
  and SELinux - reachable with no model phase in existence, by a lockfile postinstall, because
  worktrees are reused and mounted `:rw` including `.git`. **And the report lied in the same
  breath**: `removed` was built from `os.listdir` BEFORE the rmtree, so verify printed "the phase
  left executable git state behind and it was removed before any git command ran". Ask about the
  link, never the target; and never `ignore_errors` on a removal something else will report.
- **A drift check that compares half of what it deploys reports "matches git" on the other half.**
  `conduct flow --check` compared the flow's `value` and never its `schema`, while `flow_push` sends
  both - so a UI edit to a run form was invisible for ever. Harmless while the form was four strings
  with sane defaults; not harmless once one of its fields becomes a model's prompt. Measured before
  fixing: both deployed schemas came back byte-identical to git's, so this one compares whole rather
  than stripping generated keys the way the `value` comparison must.
- **`core.quotePath` is on by default, so a protected path can escape classification by being
  spelled with an accent.** `git diff --name-only` returns `"api/tests/test_caf\303\251.py"` -
  C-quoted and wrapped in double quotes - and every `fnmatch` glob then fails against a string that
  begins with a quote. The refused-path list IS the boundary in `conduct verify`, so the boundary
  was byte-dependent, and the card showed the mangled name to the human being asked to make up for
  it. `-c core.quotePath=false` on every diff that feeds a path decision.
- **A `# noqa` on one imported name does not cover the import.** `flows/ship.py` carried
  `# noqa: F401` on `CONDUCT_PREFIX,` rather than on the `from .common import (` line, so `SCHEMA`
  read as unused - and it is not unused, it is read from outside as `flow.SCHEMA`. `ruff --fix`
  would have deleted it and the ship flow would have lost its run form, surfacing as one non-fatal
  "flow: not reconciled" line at startup while the other flow deployed perfectly. A lint comment
  that is itself wrong is not caught by the lint.
- **`git reset --hard` does not remove untracked files, and this repository already knew that.** It
  is the whole reason `verify.pristine` does `rm -rf .git; git init; git clean -xdff` - and the
  lesson had never been applied to `prepare_worktree`, where it was harmless only because every
  phase was deterministic. Worktrees are deliberately reused, so a model's `git add -A` commits the
  previous run's abandoned scratch, and a phase killed mid-edit - a designed path - poisons the
  worktree permanently while `verify.clean()` blames each later run in turn.
- **Starting an MCP server is a process spawn, not a tool call.** In `-p` mode a discovered
  `.mcp.json` is auto-approved and its servers started before the first turn, so no `PreToolUse`
  hook fires and no permission rule applies. A guardrail that only sees tool calls cannot see the
  thing that starts first; `--strict-mcp-config` closes it at run time and `.mcp.json` in the
  refused-path list closes it where the boundary actually is.
- **`--bare` skips hooks**, and `--permission-mode bypassPermissions` is the supported spelling of
  the bypass the deny list already refuses the model for typing. Both are one flag away from
  disarming the in-container guardrail entirely, and neither is caught by a rule written against
  `--dangerously-skip-permissions`.
- **`--setting-sources ''` is accepted and loads nothing** - not user, not project, not local - so a
  phase can be given no on-disk settings at all while `--settings` still installs conduct's own.
  Measured: the hook fired and blocked a Bash call that `--allowed-tools` had explicitly permitted,
  so **a hook outranks an allow-list**. The cost is that it also drops the project's skills, which
  is a trade to make deliberately rather than absorb.
- **`-p` silently ignores a settings file that FAILS VALIDATION** while a settings file that is
  MISSING exits 1 loudly. `sha256sum -c` proves the bytes arrived and cannot prove Claude Code
  accepted them, so the digest gate has a blind half.
- **A one-word reply costs about $0.12** because the system prompt is ~29,000 cache-creation tokens
  on every run. There is no such thing as a cheap model phase, which is what makes a spend floor a
  number rather than a gesture.

## A runner that cannot be contained the way a phase runner is, and a health status nobody sets

Added 2026-08-24, building the CI lanes. Everything here was measured on this host unless it says
otherwise, and three of them were nearly shipped as assumptions.

- **Podman drives healthchecks with transient systemd timers, and there is no systemd inside a
  container.** Visible on this host: `systemctl --user list-timers` shows twenty-five hash-named
  timers, one per healthchecked container, firing at the intervals the quadlets declare. Inside a
  container `podman create --health-cmd` only WARNS, the service starts and genuinely serves, and
  `.State.Health.Status` stays `starting` for ever.

  **That is a six-hour hang rather than an error, and every signal on this host reads green while
  it happens.** GitHub's runner waits on exactly that field before running a job's steps, in a loop
  with NO RETRY CAP - it exits only on a status change - and `avanserv/upskald` sets
  `timeout-minutes:` on **zero** of its jobs across all seven workflows, so the default 360 minutes
  applies. The container is running, the service is serving, no unit is failed and nothing is
  unhealthy. `apps/github-runner/scripts/podman-healthcheck-loop.sh` is the fix: `podman healthcheck run` per
  container, at the interval that container declared.

  **The interval has to be honoured rather than guessed, and the safe direction is LONG.** A
  workflow's `--health-retries 5 --health-interval 10s` gives postgres fifty seconds; polling every
  second spends those retries in five and marks a healthy database `unhealthy` before it has
  started - and the runner FAILS a job on unhealthy. An unparseable interval therefore falls back
  to thirty seconds, not to one.

  **The obvious alternative fix is worse than doing nothing.** Stripping the health flags in the
  docker shim empties `.Config.Healthcheck`, the runner's wait returns immediately, and the job
  races Postgres's startup - trading a reliable hang for an intermittent failure.

  The template itself is fine: `podman inspect --format="{{if .Config.Healthcheck}}{{print
  .State.Health.Status}}{{end}}" node-exporter` returns `healthy`, rc 0. Only the timer is missing.

- **`--cap-drop=ALL`, `no-new-privileges` and `--read-only` do not merely sit awkwardly with nested
  podman - they forbid it, by three independent mechanisms.** `newuidmap`/`newgidmap` are
  setuid-root, so `no-new-privileges` makes them inert, and a multi-line `uid_map` needs
  `CAP_SETUID` in the parent namespace anyway; without it the inner engine gets a single-ID map and
  `postgres:16-alpine` (uid 70) and `redis:7-alpine` (uid 999) cannot even be extracted. This
  host's default seccomp profile ERRNOs `setns` unless the container holds `CAP_SYS_ADMIN` - read
  out of `/usr/share/containers/seccomp.json` - and rootless podman joins an existing user
  namespace via `setns` for every command after the first, so the failure is LATE AND INCONSISTENT:
  `docker create` may work and `docker inspect` then fail.

  **`--security-opt label=disable` is not the answer and the reason is sharper than the house
  rule.** `core` is `unconfined_u:unconfined_r:unconfined_t:s0-s0:c0.c1023`, so that flag runs the
  container as `unconfined_t` - SELinux containment is not weakened, it is gone, and
  `container_t -> unconfined_t : unix_stream_socket connectto` stops applying at all. That is a far
  larger concession than the `label=level:s0` idea this file already records as measured-and-
  rejected. A `vfs` graph driver is an acceptable fallback; this is not.

- **`--read-only` breaks the runner before podman is involved.** `--jitconfig` is not held in
  memory: the runner base64-decodes it and writes `.runner`, `.credentials` and
  `.credentials_rsaparams` into its own root, then reads `.runner` back to derive the label it tags
  every container and network with. So the runner tree must be writable, per lane.

  **That writable tree is also what stops a mint storm.** A just-in-time configuration carries no
  `disableUpdate`, so the runner WILL self-update; on a read-only tree that fails, the runner exits,
  the driver mints a fresh registration and it repeats - which is the `Restart=always` "never comes
  to rest" trap wearing new clothes, against a 5,000/hour rate limit.

- **The subuid range inside a rootless container is 0..65535, not 100000..165535.** Rootless podman
  on the host maps a container's uid 0 to `core` and uids 1..65536 to core's own subuid range, so
  the conventional `100000:65536` written into a container's `/etc/subuid` is entirely outside the
  valid space and `newuidmap` refuses with `Invalid argument` - an error naming neither the file
  nor the reason.

- **`/dev/fuse` and `/dev/net/tun` land differently inside a rootless container, and only one of
  them is usable by a non-root user.** Measured:

  ```
  crw-rw-rw-  65534 65534  /dev/fuse       <- any uid inside can open it
  crw-rw----  65534     0  /dev/net/tun    <- group 0 only
  ```

  The nested engine needs the tap device to give its containers a network at all, and a runner
  running as uid 1000 cannot open a 0660 root-group node. The entrypoint therefore starts as
  container root, chmods that node inside the container's own `/dev` tmpfs, and drops with
  `setpriv`. Adding the user to group 0 instead would have granted group-0 access to every
  root-owned file in the image to buy one device.

- **Native overlay cannot stack on the outer container's own overlay rootfs**, so a nested graph
  root on the container filesystem silently falls back to `vfs` - every layer a full copy, at every
  pull, for ever, reported nowhere but `podman info`. It works; it is just several times slower to
  start a service, which reads as "CI is slow" rather than as a misconfiguration. `/var` is XFS
  with `ftype=1`, so the lane's own bind mount keeps the driver on `overlay`, and
  `bin/github-runner-smoke.sh` asserts that rather than hoping.

- **A scope property is a different question from a slice property, and this one works.**
  `systemd-run --user --scope -p AllowedCPUs=4-5 --quiet -- nproc` prints **2**. Cpuset delegation
  was already proved for a slice by `app-agents.slice`; that it also applies to a transient scope is
  what lets each lane see the cores it will actually get, rather than both lanes reading the slice's
  four and putting eight workers on them.

- **A ceiling is not usage, and reading it as one nearly cost a second slice.** `app-agents.slice`
  reserves 4,608M, which against a worst-observed `MemAvailable` of 9,715 MB looks like there is no
  room for CI at all. The store says otherwise: median agent-slice memory **957 MB**, p90 1,455 MB,
  and a phase in flight **6.9%** of the time, against a median `MemAvailable` of 11,279 MB. The
  30-day maximum is 3,584 MB, which is exactly `MemoryHigh` - page cache being reclaimed, the design
  working, not pressure. Overcommitting ceilings is the house style and `app-agents.slice` says why;
  what makes it safe here is that the driver holds the SECOND lane while a phase is in flight.

- **`agents.runners_leaked` filters on `io.home-server.ephemeral` alone, so it now watches two
  fleets.** A CI lane must carry that label - without it the 30-second collector mints network
  series under a name that never repeats, into a 400-day store. The 7200s ceiling stayed and the
  message widened: a lane's scope carries `RuntimeMaxSec=5400` and its driver tears an idle
  registration down at 1800s, so a healthy lane cannot reach it. **Raising the number to make room
  for CI would have blinded the check for the agent fleet too**, on a threshold neither fleet owns -
  which is why the idle teardown is not an optimisation.

- **`agents.runner_isolation` derives the stack networks from `stacks/common/*.network`**, which is
  a positive reason to create a lane's network from the driver rather than as a quadlet: `net-ci-*`
  then stays out of that list, a lane is not misread as a phase runner on a stack segment, and
  `topology.ts`, `paths.ts`, `update.policy_count` and `containers.units_active` all stay out of the
  change. `stacks/infra/conduct-runner.build` documents that invisibility as a property to rely on.

- **`bin/reboot-host.sh` said nothing at all about work in flight, and adding only the CI half would
  have been worse than adding neither.** The unattended gate has refused on a conduct phase since it
  was written; the attended one never mentioned it. A pre-flight that names a CI job while staying
  silent about a phase reads as "nothing else is running", and a reader would be entitled to draw
  that conclusion. It now warns on both, and warns rather than refuses because a person is reading
  the output.

- **A killed CI job is not a killed phase, and the escalation comment prices it honestly.** GitHub
  does NOT re-queue a job whose ephemeral runner disappeared - somebody runs `gh run rerun --failed`
  - where conduct's reconciler reclaims a phase on the way back up with nobody involved. Still
  minutes, still far cheaper than another week on an unapplied image, so the same "give way after
  the second refusal of a morning" shape holds. It is not free, and the code says so.

- **A CONTAINER ENGINE OLD ENOUGH TO SHIP IN AN LTS CANNOT RUN A CONTAINER HERE, AND A NEWER ONE
  CAN WITH ALMOST NOTHING.** The image was Ubuntu 24.04 first, chosen so `actions/setup-python`
  could resolve its Ubuntu-specific assets. Its podman is **4.9.3**, and as an unprivileged user
  inside a rootless outer container it refuses with

      newuidmap: write to uid_map failed: Operation not permitted

  with every requested range inside the outer namespace's own map, with `CAP_SETUID` present, with
  `newuidmap` setuid-root on a rootfs mounted `rw`, and - checked with `semodule -DB` so dontaudit
  could not hide it - **with no AVC logged at all**. Running the inner engine as container-root
  instead walks a chain of refusals (`setns`, then a read-only `/proc/sys`, then
  `cgroup.subtree_control`, then a `proc` mount) that ends at `--privileged`.

  **podman 5.8.4 does it with podman's DEFAULT capabilities and SELinux enforcing.** So the base is
  `quay.io/podman/stable` - Fedora 44, which is what uCore is built from, so it is the same podman
  the host runs rather than a second opinion. What that costs is one thing, and it is closed by
  baking Python into `RUNNER_TOOL_CACHE`, which `actions/setup-python` checks before it downloads
  anything.

  **The base's own user is the right one to keep.** It has `podman` at uid 1000 with
  `/etc/subuid` ranges that FIT inside a rootless outer container - `1:999` and `1001:64535`,
  under 65536 and stepping over uid 1000 itself. A hand-written `runner:100000:65536` is entirely
  outside the map and `newuidmap` refuses with `Invalid argument`.

- **Three Fedora package names are not what they are called on Debian**: `libmagic1t64` is
  `file-libs`, `liblttng-ust1t64` is `lttng-ust`, and `liberation-fonts` does not exist at all
  (`liberation-sans-fonts` does). And `playwright install-deps` supports Debian and Ubuntu ONLY -
  on Fedora it exits without installing anything, so the chromium set has to be named by hand.


- **The containment a nested engine needs, bisected one flag at a time.** Four additions on top of
  podman's DEFAULT capability set, with SELinux enforcing and the default seccomp profile - and not
  one of the refusals names the flag that fixes it:

      container_engine_t   crun: mount `devpts` to `dev/pts`: Permission denied
      unmask=ALL           crun: mount `tmpfs` to `proc/acpi`: Permission denied
      --cap-add=SYS_ADMIN  crun: sethostname: Operation not permitted
      --device /dev/net/tun  pasta failed: Failed to open() /dev/net/tun

  **`label=type:container_engine_t`, NEVER `label=disable`**, which is what podman's own
  documentation reaches for: `core` is `unconfined_u:unconfined_r:unconfined_t`, so that flag runs
  the container as `unconfined_t` - SELinux containment not weakened but GONE. `container_engine_t`
  is container-selinux's purpose-built type for exactly this and keeps enforcement.

  **`unmask=ALL` is about LOCKED MOUNTS, not about masking.** The outer container's own `/proc`
  masking is inherited by a nested mount namespace and cannot be overmounted from inside it.

  **`SYS_ADMIN` makes `--read-only` hygiene rather than a boundary**, since `mount -o remount,rw /`
  becomes possible. What it reaches is the job's own ephemeral overlay, which the job can already
  write through `$HOME`, `/tmp` and the runner tree - so the loss is smaller than the flag sounds,
  and it is the price of `services:` working at all.

- **A ONE-COMMAND PROBE AND THE REAL WORKLOAD TOOK DIFFERENT CODE PATHS.** An interactive
  `podman run --rm alpine echo ok` inside a lane succeeds with no tap device, which read as proof
  that podman 5 needed none. A DETACHED container - which is every `services:` block - does not:
  `pasta failed: Failed to open() /dev/net/tun`. The cheap probe was not the test.

- **`/dev/net/tun` arrives group-0 only, and the NESTED namespace loses that access.** Group 0
  inside a rootless container IS host group `core`, which the host's udev rule grants - so the
  outer runner can open the node. But a nested user namespace maps its own gid 0 to the runner's
  OUTER gid, so with gid 1000 the nested pasta cannot open a device the outer process reads
  perfectly well. **Primary gid 0** carries it through; it is the uid-arbitrary/gid-0 convention
  OpenShift uses.

  **The chmod that looks like the obvious fix is silently impossible**: the node is owned by an uid
  that is not mapped into the namespace, so container root is not its owner and `CAP_FOWNER` does
  not reach it - `chmod` returns EPERM. Written as `chmod ... || true`, which is how it was written
  first, it fails INVISIBLY and the only symptom is pasta refusing two layers away.

- **A lane's bind mounts mask what the image put underneath them.** An empty `$HOME` hid the base
  image's own engine configuration - `stat /home/runner/.config: no such file or directory`, then a
  socket that never binds - and the tool-cache mount hid the baked Python while the smoke test
  reported `nothing is in /opt/hostedtoolcache/Python` against an image that demonstrably had it.
  Anything a mount covers has to be seeded at start-up from a path it does not.

- **`cp -a` CARRIES THE SELINUX MCS CATEGORIES** of whichever container did the copying, because
  `-a` implies `--preserve=all` and that includes the context. The next container, with a different
  pair, then cannot read what it was given: `ls: cannot open directory ...: Permission denied` on a
  directory plainly present and owned by the right uid. Measured as
  `container_file_t:s0:c676,c800` on the copy against `container_file_t:s0` on the mount around it.
  `cp -rp` inherits the destination's label instead.

- **`core` cannot delete a lane from outside the namespace.** Everything under it belongs to the
  subuid container uid 1000 maps to, so a plain `rm -rf` produces a wall of `Permission denied` and
  leaves a disk budget un-reclaimed while reporting nothing. `podman unshare rm -rf` is the form.

- **`rootless_storage_path` is the key that is read, and `graphroot` alone is not** - and it goes
  under `[storage]`, not `[storage.options]`. In the wrong table podman warns, names the key and
  the file, and then carries on with its default anyway, so the error that FOLLOWS is a permission
  denial about a path nobody chose. Read the first line, not the loudest one.

- **A fixed `--name` on a probe container is a false containment finding.** A container still
  terminating from a previous leg collides with the next and podman exits **125**, which the
  by-IP probe correctly refuses to read as either dropped or refused - and which was reported as
  four separate containment failures for one cause. The probe now prints podman's own message,
  because an arm that says "this proves nothing" and cannot say why sends whoever reads it to
  reproduce the run by hand.

- **`timeout` AS PID 1 RETURNS 125 WITH NOTHING ON STDERR, AND A SHELL WRAPPER DOES NOT FIX IT.**
  GNU `timeout` puts its child in a new process group so it can signal the whole group; as pid 1
  that call fails and it returns 125 - its own "timeout itself failed" code. A container entrypoint
  that `exec "$@"`s makes it pid 1, so every by-IP containment probe in
  `bin/github-runner-smoke.sh` came back 125 and the probe correctly reported, four times, that it
  had proved nothing about the edge. **The cause was inside the probe.**

  **`sh -c 'timeout ...'` WITH A SINGLE COMMAND EXECS IT**, so the wrapper changes nothing and the
  125 survives. A first measurement said otherwise only because it was written
  `timeout 6 true; echo rc=$?` - the second command suppresses the exec optimisation. That accident
  is the entire difference between the two readings, and it sent the fix in the wrong direction
  once. `--foreground` is what actually works: measured in one container under identical flags,
  bare 125, `sh -c` single command 125, `--foreground` 0.
- **A workflow's `image: postgres:16-alpine` is an UNQUALIFIED short name**, because that is what
  Docker resolves. Podman refuses a short name with no search list, and a job log reports that as a
  bad image reference rather than as a missing `registries.conf`. Every `services:` block in every
  repository will be written this way, because that is what GitHub's documentation shows.

- **Cache keys are shared between hosted and self-hosted runners, and the poisoning runs both
  ways.** `upskald`'s keys are all `...-${{ runner.os }}-...` and `runner.os` is `Linux` on both.
  `~/.cache/prek` holds hook environments with ABSOLUTE interpreter paths and `~/.cache/ms-playwright`
  holds browsers built against a specific glibc - so a self-hosted run can break the next HOSTED
  run, and nothing in the workflow can see it happen.

- **Labelling a lane `ubuntu-latest` is the zero-edit trap.** GitHub falls back to a hosted runner
  only when no runner with that label is CONNECTED, so the same workflow silently alternates between
  a hosted Ubuntu image and a two-core container depending on whether a lane happened to be
  registered at that instant - flaky, environment-dependent, and near-impossible to attribute from a
  job log. It would also capture `release-please`, `auto-merge` and `pr-recap`, stalling merges
  behind CI.

## What a phase is given, and the flags that decide it

**Measured 2026-08-25, against the pinned CLI, on the runner image itself.**

- **`--setting-sources` has three values and they do three different things.** `''` loads no skills
  and no `CLAUDE.md` at all; `user` loads `$HOME/.claude/{skills,CLAUDE.md}`; `project` loads the
  BRANCH's, and its hooks with it. The entry above said `''` "drops the project's skills" and left
  it there - `user` is the arm nobody had tried, and it is the one that makes a container's own
  `HOME` a place to put them. Safe here only because that HOME is an ephemeral tmpfs the image
  creates empty, so `user` has nothing of the branch's to find.
- **`--model` unset means the token's default, and the default was NOT the workstation's.** A probe
  read back `claude-sonnet-5` while every interactive session was on Opus. A pin whose absence is
  silent, and the largest single difference in output quality nobody had measured.
- **A mount is not access.** `Read` and `Glob` are confined to the working directory, so a
  read-only mount outside it can be listed by `ls` and not opened by the tools the prompt tells the
  model to use. Four of five `permission_denials` on the first live run were this, and the run
  still answered correctly - by finding a way round, which is what makes it the kind of defect a
  passing test hides. `--add-dir` declares it.
- **rtk's `PreToolUse` hook answers `updatedInput` and no `permissionDecision` at all**, so it
  rewrites and cannot permit. Worth measuring before shipping any third-party hook: one answering
  `allow` bypasses the permission system, which is the half this design calls stronger than a hook
  precisely because it spawns no process.
- **Allowing rtk is allowing everything.** `rtk proxy <cmd>` runs anything, so `Bash(rtk:*)` is
  `Bash(*)`. That costs no capability - `python3 -c` already did - but it empties
  `permission_denials`, which was the only signal saying the model had reached for something new.
  **Silence there is now expected and is not evidence of anything.**
- **A cold `code-review-graph` build is 12 seconds and 38 MB** on 725 files, and `--data-dir` keeps
  it out of the worktree - which matters because `git clean -xdff` in the verification tree would
  delete it on every run.
- **The graph stores ABSOLUTE PATHS, so one data directory per project does not work.** Sharing it
  between worktrees of the same repository - same commits, same files - is refused, naming a file
  from the other tree. It refuses loudly, which is the only reason this cost one run rather than a
  fortnight of a phase navigating a different tree's code. Per worktree, and pay the 38 MB.
- **A phase that hit `--max-budget-usd` exits non-zero exactly like a broken `make install`**, and
  the result event's `subtype` is the only thing that tells them apart. Not reading it meant every
  model failure reached a person as a bare exit code. Measured the expensive way: a plan phase with
  no graph fell back to reading files and spent $2.14 over 32 turns without answering.
- **A planning phase costs more than a fifth of what doing the work costs.** $2.00 was not enough
  twice; the second attempt had a working graph and still ran 41 turns, 1.7M cached tokens and $2.25
  without answering. 27 shell calls against 3 uses of the knowledge graph - on a phase whose whole
  advantage is the graph, with the MCP server connected and all 37 tools offered. **The model
  reaching for grep is the expense**, and it is a prompt problem rather than a plumbing one.

## Windmill will not make a suspend conditional the obvious way

**Measured 2026-08-25 on a scratch flow, both directions, after two wrong answers.**

- **`skip_if` on a module disables that module's `suspend` WHATEVER the predicate evaluates to.**
  Proved with a literal `false`: the module ran, reported `Success`, the suspend never armed and the
  flow completed. A human gate built this way could only ever publish and never ask - the exact
  inverse of a gate, arrived at through the only spelling that reads correct.
- **`skip_if` on the module that WAITS does not prevent the wait**, which is the other half of the
  same misreading. A suspend belongs to the module it precedes, so both ends were tried.
- **A `branchone` DOES contain a suspend, in a sub-job.** The parent reads `InProgress` with
  `branch_chosen`, `windmill.current_module()` returns `None`, and the suspended step lives under a
  different job id - so conduct's discovery, notification and resume paths would all need to learn
  about nesting.
- **`stop_after_if` is what works**, survives the round trip with no drift, and needs no change to
  conduct at all: the flow either stops before the gate or reaches the gate exactly as before.
- **`user_auth_required: true` makes `jobs/flow/resume` fail** with "Approvals for logged in users
  is an enterprise only feature". The UI path works and the owner endpoint does not - so conduct was
  ALREADY unable to answer the human gate, by a second mechanism underneath the `conduct_` prefix
  guard that nobody had found. **REMOVED DELIBERATELY 2026-08-29** so the dashboard could answer the
  card it now shows; see "The card was in the database all along" below for what that cost.

## The round, and four ways a phase reads a tree that is not the one it was sent to

**Everything here was found by writing the loop down rather than by running it**, which is the
cheapest place any of it could have been found - three of the four are silent, and the fourth costs
money on every publish.

- **`prepare_worktree` is destructive and every phase after the first one continues someone's
  work.** It does `checkout --force --detach origin/<ref>`, `reset --hard` and `clean -xdff`, so
  calling it before the reviewing phase DELETES THE COMMITS UNDER REVIEW and calling it before the
  second round's dev phase throws away the work the plan has just triaged. Neither raises: the phase
  runs happily on a clean checkout of `main` and answers "no findings" or "nothing to do", which is
  indistinguishable from a real clean run. `continues` in the descriptor is which phases get
  `continue_worktree` instead.
- **The refusal for an empty tree is a SUBSET of that, not the same list.** `review` and `ship` must
  refuse a tree with nothing on it - a review of a clean checkout of the base reports it clean - and
  `dev` must not, because on the first round it legitimately starts from one. One tuple for both
  questions would have made the first change in the fleet impossible or made every review a lie,
  depending on which way it was written. Two tuples: `continues` and `needs_commits`.
- **The planning phase cannot be in either tuple, because its answer depends on the round.** Round
  one prepares - it is the first step and that is what pins the base for everything after it. Round
  two must not, or it resets away the commits it is reading findings about. It is the only phase
  here whose tree handling is decided at dispatch rather than by the descriptor.
- **A continuing phase must inherit the base pin rather than take one.** `pinned_base` reads the
  MIRROR, which `prepare_worktree` refreshed - so a phase that did not prepare did not refresh, and
  asking again hands it a base newer than the change was written against. Exactly the bug the pin on
  the run row already exists to prevent, one phase later, and it surfaces as
  `merge-base --is-ancestor` refusing a good run.
- **Keying the knowledge-graph build on `needs_task` made the squash phase rebuild 38 MB it never
  opened**, on every publish. `--mcp-config` is the flag that actually makes the server reachable, so
  anything else deciding it is a second list that can disagree - silently, in both directions: a
  pointless 12-second build, or a phase whose prompt tells it to reach for the graph before grep with
  no server behind it.
- **`review` and `ship` had to join `ANSWERS_TO_A_TASK`.** Both answer on the same worktree and both
  run AFTER the dev phase, so both would be the newest answering row and the approval card would show
  a review object - or a squash receipt - labelled as what the phase said it did. The exact failure
  `plan` was added to that tuple for, twice more.

## A stable branch name, and the guarantee the head sha was quietly providing

- **`stop_after_if` fires correctly on a module that FOLLOWS a resumed suspend.** Measured
  2026-08-25 on a scratch flow, both directions: `again` true stopped the flow there with that
  module's result as the flow's and the module below never ran; false carried through to the end.
  `publish_auto` only ever proved it after a plain rawscript, and the `skip_if` trap one section up
  is what "a suspend nearby changes the meaning of the key beside it" looks like when it is real.
- **A branch named for the task is stable, and the head sha in the old name was load-bearing.**
  `agents/<worktree>-<head12>` was immutable by construction, so run N+1 could not move the ref while
  run N's approval was suspended. `agents/fix/1572-file-download-spec` can - a person then approves
  the card for run N and the pull request opens on run N+1's commit, with every check passing and
  nothing anywhere noticing. Two guards replace it: an open publication row for the same task refuses
  a new run at the PLANNING step, before a container costs anything; and every push that could move
  an existing ref is `--force-with-lease`d on the sha conduct itself last put there. A lease naming
  the value it expects to replace is stronger than a name that cannot repeat; what it is not is free
  of bookkeeping, which is why both are there.
- **A squash rewrites history and the gate measured a commit.** The tree does not change, so
  `tree_sha` is what carries the expensive measurement across the rewrite - one `rev-parse` in
  staging instead of a second 15-30 minute verification. A squash that changes the tree is refused,
  and the refusal keeps the VERIFIED commits as what publishes rather than throwing the run away.
- **The round counter must not be a flow argument.** A run form is editable in a browser, so a
  counter carried there is a bound anybody can reset to 1 for ever - and it is the only thing between
  a review that never comes back clean and an unbounded spend. It is a row in conduct's database, and
  the continuation pass measures against that row rather than against what it was handed.
- **Clearing the continuation marker AFTER starting the next round double-dispatches.** A crash
  between Windmill accepting the run and the row being written starts the same round twice - two
  containers, two rounds counted against a limit of two. Cleared first, a failed start restores it,
  so a transient failure retries and only a crash costs a round.
- **The publication pass must run before the continuation pass.** A round going back to planning
  stops a flow that ALREADY opened a publication row when the verification pushed, so that row has to
  be closed - no pull request, nothing to move - before the next round starts, or the new round's
  planning step refuses itself over its own predecessor's row.
- **A tracker outage at the review or the squash would throw away a verified change.** "Reading the
  work refuses the step" is right for planning and dev and wrong after the commits exist and the gate
  has passed on them; those two fall back to the task text conduct recorded on the run row.

## Three ways a new phase reads something that is not there

**All three were found before the phase ran, by reading its own prompt against its own allow
list.** None of them would have failed anything: each produces a confident answer from less
information than it was supposed to have, which is the shape this repository has the most names for.

- **`ALLOW_BASH_READONLY` had no git at all, and the reviewing phase's first instruction is
  `git diff <base>...HEAD`.** The line was drawn at "no git" on an argument about `git checkout` and
  `git stash` moving the tree - true of those verbs, not of git - and it cost nothing while the only
  read-only phase was `plan`, which reads source rather than history. The comment even named
  `git log` and `git diff` as "the one real cost of drawing the line here". Named read-only verbs
  now, two words each, because `Bash(git:*)` is the whole of git and the point is that this is not.
  **The subset test had to learn that these rules are command PREFIXES**: it compared strings, and
  the full list's `Bash(git:*)` is WIDER than `Bash(git log:*)`, so set difference called the
  narrower entry something the full list did not have.
- **rtk rewrites `git diff` and a summarised patch is not a patch.** Every command a model phase
  runs becomes `rtk <command>`, which filters output to save tokens - so a reviewing phase told to
  run `git diff` reads a SUMMARY and reports findings about code it never saw. upskald's own
  `self-review` skill says this in one line; the fleet's prompt did not. `rtk proxy` is the escape
  hatch and it is now in both prompts that need a real diff.
- **A bare `git commit` opens an editor**, and there is no terminal in a phase container. The squash
  phase also holds no `Write` tool, so the message has to reach a file through a shell heredoc.
  Recoverable by retry, and a retry is a turn of a three-dollar phase spent learning something the
  prompt already knew.

## The worktree is reused between changes, and so is everything keyed on it

**The reuse is deliberate and load-bearing** - it holds the `node_modules`, `.venv` and chromium
download that make the gate minutes rather than half an hour - so "the most recent X on this
worktree" means the previous TASK's X until this task has produced its own. Every reader that
existed before the review loop was safe by ordering: the plan phase runs first, and the dev phase
writes its verdict before verify reads one. The two the loop added were not.

- **The planning phase would have been handed the previous task's review to triage** on the first
  round of a new change - findings about code that is no longer in the tree, which it has no way to
  recognise as stale. Bounded by the chain's `opened_at`, which is the only stamp that means "this
  change" rather than "this directory".
- **The verification's push would have leased against the previous task's branch.** Round two
  onwards must lease - a dev phase that amended or rebased does not fast-forward, and a plain push
  is then refused as a non-fast-forward with no way to tell that from somebody else moving the ref -
  but `--force-with-lease` naming `agents/fix/1222-old` while pushing `agents/feat/1266-new` is a
  lease git refuses outright, and the run is lost for it. The report is dropped at the top of round
  one, which is the only moment that can tell a new change from another round.

## The last step of the pipeline is the first one that leaves the host

**Measured 2026-08-25 on the first full run of the round.** Task 1266 planned, changed, gated and
cleared its base-gate comparison - about forty-five minutes and twenty dollars - and then lost the
whole flow to `exit 128` on the push. The identical push succeeded by hand ten minutes later, so
nothing was wrong with the key, the ref, the branch name or the remote.

- **Everything before the push is already paid for by the time git opens a socket**, so a blip there
  discards a pipeline to answer a question nobody asked. Three attempts, five seconds apart.
- **The discriminator for "worth retrying" is the per-ref line, not the exit code and not a
  message.** `--porcelain` prints one line per ref once negotiation has happened, and a REJECTION
  always produces one - a lease that did not hold, a non-fast-forward, a hook refusing. A transport
  failure produces none, because git never got that far. So "no ref line" is exactly "the remote was
  never reached", which is the only failure a retry can fix. Matching on the message would couple
  the decision to somebody else's English and would retry a deterministic no more slowly.
- **ssh ends every transport failure with the same trailer**, so keeping the LAST line of what git
  said kept the one line that says nothing: *"Please make sure you have the correct access rights
  and the repository exists"* reads identically for a revoked key, a wrong repository, a DNS failure
  and a dropped connection. The sentence naming the cause is always the line above it.
- **A handler that raises was answered and never echoed.** The reason went to Windmill and to a
  `dispatch` row, so a person reading `journalctl` saw `poll: failed <job>/<module>` and nothing
  else - on the one path where the orchestrator has already decided the run is over.

## A failed flow is unrecoverable and almost nothing in it is

- **A Windmill `CompletedJob` is terminal.** There is no endpoint that resumes one and none that
  pretends to, so "resume the flow" is not available in any form. What IS available is a new flow
  run in which conduct answers the steps its own tables record as finished - the plan on a run row,
  the commits on a worktree a `continues` phase never resets, the review on another run row.
- **The gate must never be part of that.** It costs no model spend, it is what the pull request
  rests on, and `publish.push` lives INSIDE it - so a run whose push failed has nothing on the
  remote to open a pull request from and has to re-run it regardless. The saving is the three model
  phases; reusing a stored report would buy wall-clock nobody is billed for at the price of the one
  code path whose bug publishes unverified work.
- **`run.result = 'ok'` is not "this step succeeded".** A plan phase that exits 0 and answers
  nothing leaves an `ok` row and is a failure - `_plan_step` says so. Anything deciding what to skip
  has to be RECORDED by the code that made that judgement, never derived from an exit code.
- **A skip that trusts a flag alone publishes whatever is in the tree now.** A worktree is a
  directory on a host a person can reach, so the dev-phase skip compares HEAD against what the round
  recorded and runs the phase again if it moved.
- **The counter counted the wrong thing.** `_plan_step` called `chain_open`, which increments, so a
  resume would have counted as round two and left the change one round short. The counter means
  planning phases actually RUN, and moving the call behind the skip is what makes that true.
- **`not payload.get("exit_code")` also matches a phase that exited 0**, which is why the
  "did conduct break" test is `exit_code is None`. `cycle()` sets the key and leaves it null on a
  raised handler; every handler answering a failure of its own fills it in.
- **A failed flow notified nobody.** `_note_for_a_person` fires only when a HUMAN GATE is next, so a
  run that died at the gate left one journal line on a host nobody watches - and a person who
  dispatched a task and heard nothing cannot tell that from one still running.

## One artefact for two readers, and the flag that unmade a pull request

- **`+` IS A SUCCESSFUL FORCED PUSH and `publish._FLAGS` did not know it.** git documents six
  porcelain flags and the table listed three; `+` is unreachable until something pushes with
  `--force`, so it did not exist until the leased re-push landed and the table was not revisited on
  the day the flag became possible. Measured on avanserv/upskald#252: the squash succeeded, the push
  succeeded, `_status` called it a refusal, and the pull request opened describing a commit its
  branch no longer held - wrong sha, wrong compare link, the pre-squash commit's subject as the
  title, and an error that never happened leading the reasons a person was being asked. The TREE was
  right the whole time, so every check was green. **Name the flags from git's own list, not from the
  ones that happened to occur.**
- **The approval card is not a pull request description.** The card answers "should this be
  published at all", for one person, at one moment, beside evidence, behind a passkey; a pull
  request answers "is this right", for whoever reads it, months later. `pr_body` was `render()` with
  the log paths stripped, so #252 opened with `### Why you are being asked` where its description
  should have been.
- **Withholding a skill does not stop the fleet doing the thing.** `pr` was excluded because its
  step 4 runs `gh pr create`; the fleet wrote a body anyway, just not the project's. Shipping it
  with an override table naming what cannot work is cheaper than a second copy of somebody else's
  convention - and the acceptance criteria needed no parser, because `odoo.prompt_text` already
  renders them as the Given/When/Then bullets the skill asks for.
- **Two model phases looking at one finding do not name it the same way.** Five follow-ups reached
  the tracker and two pairs were one task each, differing by "API" and by "response" - which a
  case-folded title comparison cannot see. Word sets, merged when one contains the other; over-merging
  loses a follow-up nobody wrote down twice, under-merging litters a backlog for ever.

## A backlog is a corpus, and the parent task is in it

- **Nothing ever asked the tracker whether a follow-up already existed.** `_merge_follow_ups`
  deduplicates the two sources of ONE run against each other and stops there, so a task re-run after
  a failure re-files everything it filed the first time, and a follow-up duplicating a task a PERSON
  wrote was never checked at all. Same litter, different door.
- **The rule survives a wider corpus; the LENGTH at which it is trusted does not.** Measured over the
  905 open non-epic tasks in project 17, the bare word-set subset rule collides 9 times and every
  invention is one shape - `Public status page` inside `Include the public API in SLOs and on the
  status page`, `Audit Logs` inside `Retain audit logs at least twelve months`. Short, epic-ish
  titles swallowing real work. At a floor of four distinguishing words **on both sides** it collides
  3 times and all three are genuine duplicates. The dangerous direction is the short EXISTING title
  eating a long candidate, so a floor on the candidate alone would have left the failure in place.
- **A follow-up's own parent task is a false positive, and only a live run showed it.** With 1266
  `Cap the size of a request body` back in Pending, a candidate of that name matched the task that
  asked for it. A follow-up is deferred work FROM its task, the parent is usually the shortest
  phrasing of the subject, and every narrower follow-up is therefore a superset of it.
- **A tracker search that fails must file anyway.** The asymmetry inverts the one `_merge_follow_ups`
  reasons from: a duplicate in Backlog is something a person deletes, a finding dropped because a
  search timed out is gone. The note is what stops the degradation being silent.
- **The cap has to apply to what SURVIVES the dedup.** Applied first, three already-open titles spend
  three of the five slots and a genuine sixth is never reached.

## A binary that answers is not a binary that works

- **`node` is assumed by every JS action and declared by none.** `ubuntu-latest` ships it at
  `/usr/local/bin/node`, so no workflow installs it and no workflow declares it. Without it prek's
  `root-lint` hook fails with `Failed to run hook 'root-lint' ... No such file or directory
  (os error 2)` - naming the HOOK, not the interpreter it could not spawn. Deliberately NOT the
  runner's own `externals/node24`: that is an implementation detail the runner replaces on
  self-update, and putting it on PATH would tie every job to the runner version.
- **`nodejs24` ships `node` alone.** `npm` and `npx` are `nodejs24-npm`, and an action shelling out
  to `npx` fails the same quiet way.
- **Fedora builds node `small-icu`, so `Intl` works and answers with the input.**
  `Intl.DisplayNames(['en'],{type:'region'}).of('NL')` returns `NL` rather than `Netherlands`.
  Nothing throws and nothing warns; a sort by display name simply comes out in a different order,
  which is how upskald's *"orders countries by English display name, not ISO code"* failed ONE test
  of 4,460 and read as flake. The test was right and the image was wrong.
- **The gate has to assert BEHAVIOUR, not the build flag.** Checking
  `process.config.variables.icu_small` would pass on any future base that bundles locale data
  differently. The display name is what the workflow actually depends on, so that is what is
  asserted.
- **A binary list is only as good as its enumeration.** The smoke test asserted twenty-six binaries
  and shipped a lane that could not lint, because `node` was not one of them. Same shape as the
  hand-maintained unit watchlist: a check that cannot see what nobody thought to add.

## Turning a feature off costs nothing when it bills per person

- **GHAS bills per ACTIVE COMMITTER, not per repository**, so disabling it on 17 of 19 repositories
  saved exactly $0. The two that mattered were the two with commits.
- **`security_and_analysis.advanced_security` reports ABSENT, not `disabled`**, on a repository that
  is actively billing - so a check reading the field cannot distinguish "off" from "not reported".
  The `code-scanning/default-setup` **403 is the only reliable negative**.
- **A PATCH containing `advanced_security` is rejected ATOMICALLY.** Including it made GitHub refuse
  the whole body, so `secret_scanning` silently stayed enabled while the call looked like it had
  been sent. Send only the fields that are settable.
- **A minimal code-security configuration defaults every setting it does not name to `disabled`**,
  which would have taken Dependabot alerts and private vulnerability reporting with it. The
  GHAS-gated settings have to be spelled `disabled` and the free ones `not_set`, explicitly.
- **`gh api --jq` prints error bodies to STDOUT.** So "did the call return anything" reads a 403 as
  an answer, and a verification script keyed on output rather than exit code reported every
  still-billing repository as clear. It inverted a check twice in one session.
- **`gh api` returns `visibility` LOWERCASE.** Comparing it against `PRIVATE` made a billable count
  read 0 for every repository, which presented as a clean bill of health at $47/month. Caught only
  by reading the rows the script had printed beside its own conclusion.

## The engine kept its state where the job could reach it, and the ninth reproduction still did not fire

- **`XDG_RUNTIME_DIR` was `/tmp/podman-run`**, so podman's locks, its exit files, its rootless
  network state and the pause process pid file that owns the user namespace every nested layer is
  mounted into all sat on the same 512 MB tmpfs a workflow's own steps write to - and `/tmp` inside
  a lane is 1777, so any step can reach it.
- **`runroot` in `storage.conf` LOSES TO `XDG_RUNTIME_DIR`, silently.** The file said
  `/run/nested-storage` and podman reported `Store.RunRoot: /tmp/podman-run/containers` throughout.
  Identical shape to `graphroot` losing to `rootless_storage_path` one setting up: a value that is
  read, a value that is honoured, and no warning separating them. The fix is to make both name the
  same path, and to have the gate ask the ENGINE rather than read the file back - reading the file
  back would have passed the whole time.
- **`/run` was uncapped at half the HOST's memory.** `--read-only-tmpfs` mounts `/run`, `/tmp` and
  `/var/tmp`; `/tmp` was always sized and `/run` inherited podman's default, measured at **7.8G
  inside a lane whose `MemoryMax` is 3,584M**, because a container is not memory-namespaced. A
  tmpfs is charged to the cgroup that owns it, so that is a route to the hard limit with every
  process behaving - the trap already recorded for Chromium and `$TMPDIR`.
- **An explicit `--tmpfs` REPLACES the read-only-tmpfs mount rather than adjusting it**, so
  `tmpcopyup` is required or the image's own `/run` - console, lock, log, secrets, sudo - vanishes
  behind an empty filesystem. Measured with the flag: all fifteen entries present at 64M.
- **uid 1000 cannot `mkdir` in `/run`.** It arrives 0755 root:root, and `mkdir: cannot create
  directory '/run/probe-dir': Permission denied` with `runner` in group 0 and everything else about
  the container correct. So the runtime directories are created by the entrypoint's root branch
  before it drops, and the unprivileged half ASSERTS rather than creates - under `/tmp` the mkdir
  always succeeded, so a tolerant `|| true` would have become podman silently choosing a fallback
  directory and warning on every invocation for the rest of the job.
- **NINE REPRODUCTIONS OF upskald's `api-checks` FAILURE, AND NONE OF THEM FIRED.** Both service
  images; `run -d` against `create`+`start`; the driver's full flag set; a store reused across six
  recycles; the faithful systemd scope with `--cgroups=split` and the 3,584M cap; 1,662 verified
  `MemoryHigh` breaches of deliberate slice pressure; `/tmp` filled to 90%; and finally the
  user-namespace hypothesis taken apart three ways in ONE run - the pause pid file deleted, the
  pause process killed, and the whole runtime directory wiped, each between `create` and `start`.
  All four started postgres cleanly. **The runtime-directory move is therefore filed as a
  correctness fix and NOT as the cure**, which is the distinction the pinned-base entry above
  exists to keep.
- **So the docker shim stopped being only a witness, and the reversal is stated rather than made
  quietly.** It shipped saying "no retry, no suppression"; that sentence was written while "find the
  cause" was still on the table, and nine reproductions later it is not. A failing `docker start` is
  now attempted up to three times, 2s then 5s apart, every attempt announced in the job log and
  every post-mortem kept.
- **A FAILING `podman start` writes ZERO BYTES to stdout** (rc=125, len=0, measured), which is the
  only reason the retry is safe: `DockerCommandManager.cs` parses container ids off stdout, so a
  retry that could print an id twice would break every `services:` job rather than only the failing
  ones.
- **`docker start -a` returns the exit code OF THE CONTAINER**, so a non-zero result there is an
  ordinary outcome and retrying would run the container a second time and duplicate its output. Any
  `-a`/`--attach`/`-i`/`--interactive` disables the retry, combined short flags included. This was
  nearly missed, and it would have been a real bug rather than a noisy one.
- **The gate is the point, because the retry is the only thing in the image that can turn a red job
  green.** The leg asserts four directions against a container that cannot exist: it still exits
  non-zero, stdout stays empty, the ELAPSED TIME proves the retries actually ran rather than being
  merely intended, and `docker start -a` returns in under a second having not been retried.

## The store remembered the old runroot, and podman believed it over everything

- **libpod records its runroot and tmpdir in `db.sql` at the root of the GRAPH ROOT**, which
  in a lane is a bind mount that outlives every image upgrade. Change `XDG_RUNTIME_DIR` and
  podman does not error on the mismatch: it reads the recorded value and uses it, over the
  environment **and** over `storage.conf`, silently. This is the third member of a family -
  `graphroot` losing to `rootless_storage_path`, `runroot` losing to `XDG_RUNTIME_DIR`, and
  now both of them losing to a database written weeks earlier.
- **The result is TWO ENGINES OVER ONE STORE.** `/run/podman-run/libpod/tmp/` held
  `pause.pid` alone, from the environment; `/tmp/podman-run/libpod/tmp/` held `alive`,
  `events`, `exits` and `persist`, from the database - with `podman info` answering the
  database's path while the process holding the user namespace was registered under the
  environment's. `containers/storage` keeps overlay mount refcounts under the runroot, so
  two engines disagreeing about it can each believe the other mounted a layer.
- **REPRODUCED ON DEMAND, after ten reproductions that fired at nothing.** Three passes over
  one store: seeded with the old path, together and clean; same store with the new path,
  SPLIT; same store, new path, `db.sql` deleted, together and clean again. That is also the
  repair, and it is why only `db.sql` is removed rather than the store - the images below it
  are the whole reason the store is a mount of its own.
- **The test is a string in a file, not a podman invocation.** Asking podman would start the
  very engine whose configuration is in question, and it would answer with the stale value
  it is being asked to detect.
- **A SPLIT IS NOT SUFFICIENT TO BREAK `docker start`.** In the reproduction the split was
  real and the container started anyway. `api-checks` also failed before the split existed.
  So this is a defect that was making every diagnosis unreadable, not the cause of that
  failure - a distinction worth keeping, because a fix that lands next to a symptom is the
  easiest thing in the world to over-claim.
- **The smoke test ALREADY had this assertion and reported `ok` on the broken image.**
  `bin/github-runner-smoke.sh` checks that `RunRoot` sits under `XDG_RUNTIME_DIR` - exactly
  the split - and it cannot fire, because `runner()` builds a FRESH lane and a fresh lane has
  no `db.sql` to be stale. Only a lane that has already run work can show it. So the gate is
  `ci.runtime_dir` in `bin/verify-host.sh`, the one battery here that reads a RUNNING lane,
  and it was **proved to FAIL against the two deployed lanes before it was trusted to pass**.
- **`podman exec` without `--user` is container ROOT and reports `rootless: false`**,
  resolving its runtime directory by a different code path entirely. It answered `/tmp` for a
  lane whose jobs were using `/run` and cost an hour. Every measurement inside a lane has to
  name uid 1000 explicitly.
- **The runner's environment was correct the whole time.** Read from the host out of
  `Runner.Listener`'s own `/proc/<pid>/environ`: `XDG_RUNTIME_DIR=/run/podman-run`. The
  actions runner, `run.sh`, `run-helper.sh`, `.env` and `.path` were all eliminated before
  the store was looked at - the environment was never the carrier.
- **A smoke leg was proving something other than its own sentence.** It ran `docker info` and
  reported "the endpoint DOCKER_HOST points at" - but `docker` is the shim, which execs the
  LOCAL podman, and podman honours `CONTAINER_HOST`, not `DOCKER_HOST`. It measured the local
  engine and asserted nothing about the socket. Both are asked now.
- **`.env` and `.path` in the runner tree rewrite every job step's environment.**
  `Runner.Listener` applies both at start-up, GitHub's tarball ships neither, and
  `$LANE_ROOT/runner` is seeded once and never re-seeded or garbage collected - `gc_disk()`
  clears `home/work`, `tmp` and `storage` and deliberately leaves it. A file written there
  under one image is read by every image after it, for ever.
- **`--log-driver=none` MAKES EVERY DIAGNOSTIC INSIDE A LANE UNREADABLE.** The repair above
  announced itself in six lines of stderr and not one of them reached the journal: podman
  discards the container's streams, so `runner-init`'s socket failure, its writability
  assertion and its store repair are all invisible. The failures at least exit non-zero,
  which the driver reads as a fault; a *successful* repair leaves no trace whatsoever. The
  same test therefore runs host-side in `bin/github-runner.sh` before the container starts,
  where `log` reaches the journal, and the in-container copy is the backstop. Two
  implementations of one rule, taken deliberately over a repair nobody can see.
- **The expected value is read from the IMAGE**, not written as a constant in the driver, so
  the check cannot drift from the `ENV` it is checking against.

## The post-mortem measured the wrong mount namespace, and reported it as a finding

- **Rootless podman mounts inside the PAUSE PROCESS's mount namespace, not the caller's.** That
  is what the pause process exists for: a mount made in a transient namespace would vanish when
  the CLI exited, taking a detached container's rootfs with it. So `grep -c ' overlay '
  /proc/self/mountinfo` and `ls -A <layer>/merged` from a shell see **nothing the nested engine
  has mounted**, however healthy it is.
- **Measured on a HEALTHY, RUNNING postgres in a lane**: `overlay mounts shim-ns=1 pause-ns=2`,
  `merged entries shim-ns=0 pause-ns=18`, `mountpoints.json` 198 bytes. The failing job reported
  `overlay-mounts=1` and twelve empty `merged/` directories - **which is the same reading a
  working container gives.** "The nested podman mounted nothing" was therefore never measured,
  and it was written into `docs/ci.md`, this file and the `CLAUDE.md` index as though it had
  been. Retracted.
- **`/proc/<pid>/root` resolves a path in that process's mount namespace** and needs no
  privilege beyond the same uid. That is the whole fix, and it costs one `cat` of `pause.pid`.
- **Print BOTH numbers, labelled.** The old reading is in the record; a reader has to be able to
  see why it said 1 rather than find a silently different number and distrust both.
- **A SECOND reason the reading proved nothing, independent of the first.** libpod unmounts the
  rootfs in its cleanup when the OCI runtime fails at start, so the post-mortem runs AFTER the
  teardown. An empty `merged/` and a 2-byte `mountpoints.json` are equally what a container that
  mounted, failed and was cleaned up leaves behind. **Post-failure state cannot distinguish
  "never mounted" from "mounted, then unmounted"** - so the block now prints `State.Status` and
  `State.Error` to say which side of cleanup it is standing on.
- **The instrument had no control.** The layer-and-mount block had never once been printed on a
  SUCCEEDING `docker start`, so there was no baseline saying what healthy looks like - in a file
  whose own comment argues that "a failing job's line means nothing without a passing one beside
  it", about a different measurement three lines away.

## A tool that assumes a distribution, and does not check before it fails

**`playwright install --with-deps` supports Debian and Ubuntu and nothing else, and it does not
detect that it cannot work.** On the Fedora lane it printed `BEWARE: your OS is not officially
supported by Playwright; installing dependencies for ubuntu24.04-x64 as a fallback`, went ahead
with the Ubuntu package list anyway, and failed on `apt-get: command not found` with exit 127.
All three e2e shards, on the first run that ever reached the step.

- **The libraries were never missing.** `apps/github-runner/Dockerfile` installs the chromium set
  with dnf and names each package, with the reason written beside them - and that comment
  predicted this exact failure, adding that "the thing that would catch it going stale is an e2e
  job actually running". It was right on both halves.
- **The warning names the wrong problem.** "Your OS is not officially supported" reads as a
  Playwright compatibility statement about the browser. It is a statement about the dependency
  installer alone; the browser runs fine.
- **Gated on `runner.environment`, NOT deleted**, which is a change from what `docs/ci.md`
  advised for a year. Dropping `--with-deps` outright leaves the hosted path depending on
  GitHub's image happening to carry Playwright's library set - the assumption Playwright's own
  documentation says not to make - and hosted is the escape hatch the whole `CI_RUNNER`
  indirection exists for.
- **The next Playwright bump that needs a new library will not fail at that step.** Nothing on
  the lane re-derives the list, so the symptom is Chromium failing to launch on a missing `.so`
  several steps later, naming the library and not the step.

## The lane that healed itself, because the remedy had been a person

**`api-checks` has passed cleanly since both lanes were emptied BY HAND on 2026-08-25** - zero
retries, zero post-mortems, `docker start` first attempt, twice in a row and then again with the
full e2e matrix behind it. That is the first time a `services:` block has worked under the real
runner on this host, and **nothing was repaired**.

- **A one-minute reproduction is what got that far.** `lane-probe.yml` in upskald, a push to one
  branch, carrying `api-checks`' service block verbatim over a body that does nothing. Eleven
  prior hypotheses had each cost a thirty-minute job, which is why cheap-but-unfaithful
  reproductions kept being run instead. Four variants in an afternoon eliminated `ports:` and the
  `rootlessport` child netns, the runner's own container-init path (the identical eleven calls
  issued FROM A STEP behave the same) and the inherited environment (`env -i` behaves the same).
- **The one positive result: on wiped lanes all four variants pass; on lanes carrying ~2.4-2.7 GB
  of state from twenty-odd real jobs, all four fail.**
- **It is not a threshold on size or job count, which was the obvious next guess.** It failed at
  2.4 GB after 21 jobs and passes at 2.5 GB after 39. Something specific accumulates and nothing
  has identified it.
- **So the state is BOUNDED rather than explained, and `bin/github-runner.sh` uses that word.**
  `gc_lane` resets `home/work`, `tmp` and `storage` on three triggers - the disk budget, a 50-job
  window, and the shim asking to be healed. The caches are not in it: `home/.cache` and
  `home/.bun` survive and `actions/cache` lives on GitHub, so a reset costs one re-pull of three
  small images.
- **`$HOME` is the only channel out of an ephemeral lane.** The shim runs in a container whose
  stdout belongs to a job log the driver never reads and whose filesystem is gone seconds later -
  except `$HOME`, which is a bind mount. So an exhausted retry leaves a file, and the driver acts
  on it at the top of the next cycle, which is the only moment it knows no job is running.
- **The manual remedy destroyed the evidence every time, and the automated one must not.** Twelve
  reproductions have failed to recreate the state that was thrown away. A reset with a reason now
  copies `db.sql` and the layer, container and image json first - kilobytes, against the 2.5 GB a
  tar of the store would cost - and a routine window reset captures nothing, because there is no
  anomaly in it and fifty of them would evict the two that matter.
- **`cp -a` would have made that capture unreadable, and the first version used it.** `-a`
  preserves the SOURCE's owner and mode, so the copy lands outside the namespace owned by the
  mapped subuid instead of by `core`. Measured: db.sql is 0644, but `layers.json`,
  `containers.json` and `images.json` are all **0600** - three of the five. The commit that
  introduced the fix named db.sql as the 0600 file, which is wrong; the hazard is real and it is
  on the other three.
- **`mountpoints.json` does not exist on an idle lane**, which is not an error - it is written when
  something is mounted, so its absence from a capture is itself a reading. Every copy is `|| true`
  and none is asserted.
- **Automating the wipe is what makes silence the new risk**, so `ci.lane_store` reports a lane
  that healed itself and names the capture. A window reset is deliberately not reported at all.

## Three defects in one reclaim, and the first one hid the other two

**`gc_disk` had never once fired**, so nothing downstream of its threshold had ever executed. That
is what made it possible for three separate defects to sit in twelve lines.

- **It measured with `du` as `core` and removed with `podman unshare rm`.** Half the function was
  inside the user namespace and half was not, and the half that was not skipped every directory it
  could not traverse and reported the remainder WITHOUT AN ERROR: **1,383 MB against 2,500 MB
  actual** on lane 1, the same shape on lane 2. The 20 GB budget was compared against a number low
  by roughly half, and `ci.lane_disk` reported the same understatement to the dashboard.
- **It cleared `home/work`, WHICH HAS NEVER EXISTED.** The just-in-time configuration sets
  `work_folder:"_work"` and the runner resolves that against its OWN directory, so every checkout,
  every `node_modules` and every uv venv lives at `runner/_work`. `home/` holds `.bun`, `.cache`,
  `.config` and `.local` and nothing else. The removal named a path that was not there, reclaimed
  nothing, and reported nothing - `rm -rf` on a missing path is a success.
- **It recreated `tmp/` and `storage/` with a plain `mkdir` and never chowned them back**, so the
  next lane would have met `mkdir /home/runner/.local: permission denied` - the exact state
  preflight's chown loop exists to repair, and a failure that names neither the cause nor the
  chown.
- **A budget reclaim has to take the caches and a targeted one must not.** Measured on lane 1:
  home 1,789 MB, runner 799 MB of which `_work` is 81, storage 660 MB. The caches are the largest
  thing in a lane by a factor of two, so a reclaim that spared them could not get back under the
  budget - and would then fire on every cycle, re-pulling three images each time, for ever.
- The lesson is the ordering. A check that under-reports does not merely warn late: it hides
  everything gated behind it, and the code downstream stops being reviewed because it never runs.

## A ceiling nothing measures is a ceiling nobody can tell is wrong

**`host/systemd/app-ci.slice` asked in its own comment to be rewritten from `memory.peak` and
`pids.peak` "after the first e2e shard", and named its own failure mode as silence.** The driver
now keeps both off each transient scope, in the marker, as a high-water mark across every job.

- **The scope is `--collect`, so it is gone the instant the container exits.** A read at job end
  finds nothing; the numbers have to be sampled while the job runs. They are kernel high-water
  marks, so the sample rate does not decide the answer - what a 30-second poll can miss is a peak
  reached in the last interval before exit, which is teardown rather than test. That is a floor on
  the true peak and is stated as one.
- **`memory.events` counts within ONE cgroup and the cgroup is new every job**, so folding it into
  a lifetime counter on every poll would add the same job's events once per poll. Per-job, then
  added once at the end.
- **Sampling once per 30-second poll left the marker 551 MB low**, measured mid-shard against an
  independent sampler: driver 2,266 MB, sampler 2,817 MB, **`pids.peak` agreeing exactly at 120**,
  which is what said the gap was staleness rather than a bad reader. 15% of MemoryMax on the one
  number the check exists to grade. It now samples on `nap()`'s two-second tick - the tick that
  already exists so a SIGTERM does not have to outwait a sleep - which narrows the window
  fifteen-fold and still does not close it.
- **Grade on the events, never on the peak.** `memory.peak` includes page cache, and
  `app-agents.slice` records that exact reading being misread once already - 3,566M of apparent
  pressure that was `uv sync` cache being reclaimed as designed. `memory.events max` is the hard
  ceiling actually binding and `oom_kill` is the kernel having chosen a victim.

## The failure came back on the machinery built for it, and one number differed

**It recurred on 2026-08-26 at 12:52 on lane 2**, in a re-run of a pipeline that had just gone
green. The whole chain ran on its first real occurrence: the shim retried, post-mortemed and left
the breadcrumb; the driver read it 21 seconds later, captured the store and reset the lane;
`ci.lane_store` reported it. Nobody had to notice a red job.

- **The driver's capture was nearly worthless, for a reason already on record.** Against a capture
  from a healthy lane 13 minutes earlier: 20 layers each, `incomplete=0` in both, no mount state in
  either, `containers.json` 2 bytes in both, `mountpoints.json` absent from both, `images.json`
  byte-identical. **A failing lane's store metadata is indistinguishable from a working one's** -
  because libpod unmounts on a failed start and the runner then `docker rm --force`s the container,
  so a capture 21 seconds later is POST-CLEANUP by construction. The same limitation that was
  written about the shim's own block, rediscovered in the thing built to get round it.
- **What did say something is the shim's block, WITH A CONTROL BESIDE IT for the first time** - a
  postgres started by hand on a healthy lane thirty seconds later, same nested engine:

  ```
                   merged gid   work gid   overlay mounts (pause ns)   merged entries
  failing start    65535        65535      1                           0
  healthy start    0            0          2                           18
  ```

  and all eleven other layers in that healthy store read gid 0 too.
- **65535 IS NOT THE OVERFLOW GID, which was the first guess and is wrong.** This host reports
  `overflowgid` **65534**, and the nested engine's gid map is `0 1000 1` / `1 100000 65536`, so
  65535 is inside the mapped range - a real gid that something chose. What chooses it is unknown.
  The post-mortem now prints both gids and the baseline, so the next occurrence is unambiguous.
- **Two lanes is not a sample.** Lane 2's store had not been reset and lane 1's had, and lane 1
  worked through the same run. That is consistent with the accumulated-state correlation and is not
  evidence for it.

## Four heals in a day, and three instruments that were pointed at nothing

**2026-08-26 produced four occurrences of the `docker start` failure**, not the one on record:
lane 1 at 12:39, lane 2 at 12:53, lane 2 at 20:46, lane 1 at 20:57. Every one retried,
post-mortemed, breadcrumbed, captured, healed and passed its next job with nobody involved, which
settles "that the bound holds". Investigating them settled nothing about the cause and found three
readings that could never have said anything.

- **THE POST-MORTEM WAS REACHING NOBODY, and had not been since the tee was added.** It goes to a
  file under `$HOME` *and* to stderr, written `tee FILE 2>/dev/null >&2` - and redirections apply
  **left to right**, so tee's stdout was pointed at the `/dev/null` fd 2 had just been pointed at.
  Measured: the two evening failures carry **three post-mortem groups each in their forensic
  capture and ZERO in the job logs GitHub kept.** Nothing failed, nothing was empty, and the
  `--log-level=debug` block - echoed directly rather than tee'd - was there both times, which is
  exactly why nobody noticed the other one was gone. Third defect in that one line. The smoke test
  asserted the FILE and only the file; it now counts what lands on stderr.
- **`mountpoints.json` WAS NEVER ABSENT, IT WAS THE WRONG PATH**, and the comment explaining its
  absence as "not an error - it is written when something is mounted" made a bug look like a
  finding. `containers/storage` keeps it in the **RUNROOT**,
  `$XDG_RUNTIME_DIR/containers/overlay-layers/mountpoints.json`, never in the graph root the
  capture copies from - the runroot holds its `mountpoints.lock` and the graph root holds neither
  file. So four captures recorded a meaningful-looking absence of the one file that would show an
  orphaned mount refcount. **It cannot be fixed by pointing at the runroot either**: that tmpfs
  dies with the lane and the capture is taken from the host a cycle later.
- **THE 65535 GID WAS READ AGAINST THE WRONG NAMESPACE'S MAP.** The record said the nested engine's
  gid map is `0 1000 1` / `1 100000 65536`, so 65535 "is inside the mapped range and a real gid
  that something chose". Those two lines are the **LANE's own** map. The nested engine runs as
  `runner`, uid 1000 with primary gid 0, `/etc/subgid` gives it `runner:1:999` and
  `runner:1001:64535`, so its map - off the pause process, which holds that namespace - is
  `0 0 1` / `1 1 999` / `1000 1001 64535`. **Lane gid 65535 is the CEILING of that map and is what
  nested gid 65534, the nested overflowgid, maps onto.** Printing the lane's overflowgid (65534)
  and ruling overflow out on that basis is one namespace too high. The question is not what chose
  65535; it is which chown targeted a gid the nested map does not contain.
- **Three of the five rows in the failing-vs-healthy table cannot discriminate at all**, because
  the failing side is post-cleanup and the healthy control was read from a RUNNING container.
  `mounts 1 vs 2`, `merged 0 vs 18` and `mountpoints.json 2 vs 198 bytes` are three spellings of
  "one of these has been torn down". Only the two gid rows survive an unmount. **So the shim now
  SAMPLES the start** - one line per ~100ms while `podman start` runs, printed only on failure -
  and the setup must happen BEFORE the fork or a start that fails in 230ms kills the sampler
  before it writes a line, and the backgrounded subshell must clear the EXIT trap or it deletes
  the samples on its way out.
- **The load it was blamed on was absent for two of the four.** The evening pair ran against two
  saturated lanes; the midday pair did not. `store_jobs` at the three clean failures was 4, 12 and
  18 - the 50-job window has never fired ahead of a heal. The 12:39 row is not a data point: its
  driver had restarted one second earlier, so `store_jobs=0` is a counter reset. And a mid-job
  `lane_reset` is ruled out rather than assumed - the journal shows the heal two seconds AFTER
  "job finished" in both evening cases.
- **`chown 1000:1000` writes a gid nothing else in the lane writes.** The runner's primary gid is
  0, so every file it creates is gid 0; measured, `$LANE_ROOT/storage` was `100999:100999` on top
  of a tree of `100999:core`. Now `1000:0`. And preflight's `-R` form ran over a POPULATED store on
  every driver start - the only code here that rewrites gids inside a live nested store.
- **AND THAT CHOWN IS NOT RULED OUT, WHICH WAS FIRST WRITTEN THE OTHER WAY.** "Both drivers held
  their pids across the window" is true of 20:34-21:10 and was read off that window alone. **Both
  drivers restarted at 13:43:43** - after the midday resets, about seven hours before the evening
  failures - so the recursive chown ran over both populated stores and both of those stores later
  failed. Not evidence of cause: dozens of jobs passed on them in between, and the midday pair
  failed BEFORE the restart. It is enough that the dismissal had not been measured, on the one
  asymmetry this bug has ever shown, which is an ownership one.
- **Fedora ships NO pip for a parallel-installed `python3.13`.** `setup-python` resolves 3.13 out
  of the seeded tool cache in ~150ms and hands back an interpreter with no pip, so `python3 -m pip`
  fails on the line after "Successfully set up CPython". There is no `python3.13-pip` package -
  `repoquery --whatprovides "python3.13dist(pip)"` is empty - and `python3-pip` targets Fedora 44's
  default 3.14. `ensurepip --altinstall` is the route, and `--altinstall` is load-bearing: without
  it, 3.14's `pip3` becomes 3.13's.

## A thing that shipped, a thing that could not arrive, and no way to tell them apart

Added 2026-08-27, working `avanserv/upskald`'s five requests in
`docs/runbooks/home-server-lane-requests.md`.

- **`gh` was never in the lane image, and the cost is the CONSUMER rather than the package.**
  Nothing in a workflow declares it - hosted runners ship it, so `gh api` is written as though it
  were `cat` - and its absence FAILS GREEN twice over. upskald's `scripts/ai_review_state.py`
  resolves the incremental review's baseline through `gh run download`, and its `_run` helper
  catches `OSError` and returns `(False, "")`, so a missing `gh` turned every AI review into a FULL
  review against the whole tree and billed them per push with nothing failing and nothing warning.
  Its sibling consumer, the coverage baseline, read the same way and warned-and-passed having
  enforced no threshold at all. Fedora 44 carries `gh` in `updates` at 2.97.0-2.fc44, 39.9 MiB
  installed, `/usr/bin` - so it is one word in the dnf list and the `cli/cli` RPM repository is not
  needed.
- **The two assertions worth making about it are not "is it installed".** It writes `~/.config/gh`
  on first use, on a rootfs `bin/github-runner-smoke.sh` asserts fifteen lines later REJECTS
  writes - which works only because `$HOME` is the lane's bind mount and `runner-init` made
  `$HOME/.config` first, a chain of three things any of which a later change could break without
  touching `gh`. And it resolves `GH_TOKEN` with no login and no config file, which is the whole
  reason no credential has to reach the image. `gh --version` proves neither.
- **THE TOOL-CACHE SEED GUARD KEYED ON EXISTENCE, WHICH IS NOT A VERSION.** `runner-init.sh` read
  `[ ! -d "$RUNNER_TOOL_CACHE/Python" ]`, so a lane was seeded exactly once ever and no later seed
  could reach it. The `ensurepip` work shipped in the image on 2026-08-27 and reached NEITHER
  deployed lane. Measured the same morning: the seed held `pip pip3 python python3`, both lanes
  held `python python3` dated the previous day - with the tool cache present, the `.complete`
  marker in place, `setup-python` resolving 3.13 in 150ms, and every check on this host green.
  upskald wrote the prediction down in their runbook before it happened; nothing here noticed it
  after.
- **The stamp is derived from the tree, not written by hand**, because a hand-bumped `ARG` is a
  second thing to remember at the moment attention is on the first, and this seed has already
  proved what forgetting costs. The cache is CLEARED rather than copied over: an overlay would
  leave a previous Python minor in place and `setup-python` may resolve either, which no job log
  makes visible.
- **`bin/github-runner-smoke.sh` cannot grade the stale case and says so.** `runner()` builds a
  fresh lane, a fresh lane has no stamp, no stamp is a mismatch, and a mismatch always re-seeds -
  so it passes by construction on the one shape that broke, and did. It asserts the MECHANISM; the
  check that can see a deployed lane is `ci.toolcache_seed`. Same division of labour as
  `ci.runtime_dir` and the `db.sql` guard, for the same structural reason.
- **The smoke test chowned `1000:1000` where the driver chowns `1000:0`**, under a comment claiming
  they matched, with the failure message at the writability leg repeating the wrong one. gid is the
  ONLY asymmetry the intermittent `docker start` 125 has ever shown - a failing layer reads
  `merged`/`work` at the nested engine's overflowgid, a healthy one reads 0 - so for as long as
  that line stood, no gid-based hypothesis about that failure could be tested through the smoke
  path at all. The instrument disagreed with the thing it was pointed at.

## Eighteen more reproductions that fired at nothing, and one hypothesis retired

- **The instruments were live and the lanes were loaded, which is the only reason this is a result.**
  The post-mortem's `tee` fix, the ~100 ms in-flight sampler and both gid maps deployed at 08:49 in
  image `7d6611a71464`; both lanes were carrying the state that reproduces - lane 1 at 4,746 MB
  across 33 jobs, lane 2 at 4,706 MB across 40, both far past the 2.4-2.7 GB band where all four
  probe variants failed on 2026-08-25.
- **Eighteen attempts, none fired.** Six serial inside one lane container with the image cached;
  twelve more with a FORCED fresh pull each time and both lanes running concurrently, which is the
  shape the failing job had. Both stores were left byte-intact - `store_jobs` and `lane_disk_mb`
  unchanged, no breadcrumb, no leftover containers or networks.
- **What that does NOT establish**: every one of those attempts ran inside a long-lived lane
  container, and the real workload starts a FRESH container per job over a persistent graph root
  whose runroot is a tmpfs that dies with the container. That difference is still unreproduced.
- **THE 31-32 SECOND PATTERN IS THE FAILURE'S OWN DURATION, NOT A PRECURSOR**, and it is written
  down because it looks exactly like one. Three of the four heals came 31-32s after the preceding
  mint - 20:45:54 to 20:46:26, 20:56:54 to 20:57:26, 12:52:35 to 12:53:06 - which is mint, container
  start, job assigned, shim exhausts its retries, job ends, container exits, driver reads the
  breadcrumb. Successful cycles on the same evening are 32-33s apart too.
- **The load hypothesis is contradicted by the instrument's own numbers.** At the instant of the
  20:46 failure the post-mortem read `pressure(io) some avg10=0.00`, `pressure(mem) some
  avg10=0.00`, `pressure(cpu) some avg10=1.63`, `memory.current` 155 MB, `oom_kill 0`, 66 pids of
  1024 and `/var` 33% used. **The lane was idle at the moment it failed.** The correlation with a
  busy evening is real at the scale of the afternoon and absent from the instant, and two of that
  day's four occurrences happened with the load absent entirely.
- **One datum that does support upskald's store-skew suspicion, weakly.** The pull immediately
  before the failure took 2.4s; a genuine cold pull of the same image on this host, measured twelve
  times today, takes 5.0-5.2s. GitHub strips the carriage-return progress updates, so the job log
  cannot show whether those eleven `Copying blob` lines ended in `done` or `skipped: already
  exists` - the timing is the only evidence either way and it is half.
- **A DRIVER KILLED WITHOUT ITS TERM HANDLER COULD DESTROY A LIVE STORE, AND IT IS RULED OUT FOR
  2026-08-26.** Nothing in `bin/github-runner.sh` holds a lock; the only safety is that `gc_lane`
  runs at the top of the loop. The job runs in a SIBLING transient scope that outlives the driver,
  `marker_read()` does not restore `job_in_flight`, and `store_jobs` persists - so a fresh driver
  can `rm -rf` the graph root out from under a live nested engine, which is precisely the observed
  shape. Measured from the journal: both drivers held pids 1405580 and 1405627 continuously from
  19:20 through 20:58 across both evening failures, and the whole day carries no `Main process
  exited`, no signal and no non-clean stop - every restart was a Stopped/Started pair through the
  trap. The guard is one `podman ps` and closes the class regardless.

## One directory for every lane, and the half of it that must never be swept

- **upskald's coverage ratchet moved off GitHub onto this disk**, so the shape of its loss changed
  more than its location did. `scripts/check_coverage.py` returns PASS on `absent` and FAIL only on
  `unavailable`, and a runner with no store reads `absent` - so a lost baseline is not a red gate,
  it is a gate that silently enforces nothing on every surface at once. That is why
  `bin/backup-server.sh` treats an empty capture of an existing store as fatal.
- **The store is a SIBLING of `lanes/`, not a child, and that is its only real guarantee.**
  `lane_reset` deletes `runner/_work tmp storage` out of `$LANE_ROOT`, so a store a reset could
  reach would lose the ratchet on the first self-heal - of which there were four in one day.
- **It is deliberately NOT under `config/`, even though that is where the backup already reaches.**
  `docs/ci.md` states and `bin/github-runner-smoke.sh` asserts that no path under `config/` is
  mounted into a lane; putting it there turns that into "no `config/` except this one". `state/`
  reaches the backup by the mechanism `bin/backup-server.sh` already uses for the Prometheus
  snapshot and the SQLite dumps - staged in by a step - which also needs no new `restic backup`
  path and no change to `bin/verify-restore.sh`, whose assertions cover both repositories.
- **`CI_ARTIFACT_STORE` is declared in the image's `ENV`, not passed with `-e`.** The driver passes
  NO environment into a lane at all, and the argument for that is about the registration token; the
  value here is a CONTAINER path and therefore a property of the image. Being always set is the
  point rather than an oversight - a mounted-but-broken store then reads `unavailable` and turns
  upskald's pull requests red, which is the direction they asked for.
- **Thirty days on `runs/`, and seven would have failed in the worst possible distribution.** One
  consumer runs when a pull request merges and reads the artifacts of that pull request's LAST CI
  run, which may be weeks old if the branch sat - so a short retention breaks exactly the
  slow-moving pull requests and nothing else.
- **The sweep is a timer rather than part of `gc_lane`, because the store is shared.** Every other
  reclaim in `bin/github-runner.sh` operates on a `$LANE_ROOT` exactly one process owns; two
  drivers sweeping one tree have no lock between them.
- **A backup copy taken with plain `rsync` would report success having copied nothing.** Everything
  under the store belongs to the subuid container uid 1000 maps to, so `core` cannot traverse it -
  the same reason the driver unshares its `du` and its `rm`, and the same failure that once read
  1,383 MB against 2,500 MB actual.

- **A LIVE-BUT-UNSEEDED STORE PRODUCES A PIPELINE EXACTLY AS GREEN AS A SEEDED ONE**, so "CI is
  green" cannot separate them and the difference surfaces only on the day a real regression lands
  and nothing stops it. Raised by upskald on 2026-08-27, and it landed on the check rather than on
  the store.
- **`ci.artifact_store` graded `du -sb state/` and could not tell.** Aggregate bytes: any stray
  file under `state/` makes the count non-zero, so a store with content and no
  `<owner>/<repo>/baselines.json` reported `ok` while a consumer opening its own baseline got
  nothing and PASSED on `absent`. The same shape as the three defects removed earlier that week,
  one layer out - not a gate that cannot check, but a check grading a number nothing depends on.
  It counts `baselines.json` files now, because that is the file a consumer opens.
- **Proved by being made to fail before it was trusted**, the way `ci.runtime_dir` was: a store
  holding `notes.txt` and no baseline reads `warn ... holds NO baselines.json (6 bytes of other
  content under state/)`, and the same store with the baseline copied in reads `pass ... holds 1
  coverage baseline(s)`. An unseeded store is a **warn**, not a note - the quietest level was wrong
  for a condition whose whole character is that nothing else will report it.
- **The migration was verified before anything was deleted.** The orphan `coverage-baseline`
  branch's `baselines.json` re-fetched fresh - not the copy used to seed, which would have made the
  comparison tautological - against the store copy: 447 bytes, sha256 `a990d541fe3d180b`, identical,
  and the same hash read from inside BOTH lanes, which is the property a shared store exists for.
  **No credential was passed into a lane to do it**: the store side was read with `podman unshare`
  on the host, which is the same bytes, because `-e GH_TOKEN=...` would have built the route this
  design refuses to have.

## A fallback build makes another distribution's ABI your problem

upskald's item 3 of five, 2026-08-27: the Firefox and WebKit libraries, so the nightly
`[chromium, firefox, webkit]` matrix can leave `ubuntu-latest`. They expected Firefox to be routine
and WebKit to be the hard one and offered to leave WebKit hosted. Both halves were right.

- **Playwright serves the Ubuntu 24.04 build to every distro it does not recognise.**
  `packages/utils/hostPlatform.ts` ends its Linux branch with an unconditional
  `return 'ubuntu24.04-x64'`, so a Fedora lane downloads `firefox-ubuntu-24.04.zip` and
  `webkit-ubuntu-24.04.zip` and must satisfy **Ubuntu's** sonames. chromium is exempt because
  Playwright ships Google's distro-agnostic build for it, which is why chromium has worked here
  from the first e2e run while the other two were unknown. The same line produces the `BEWARE: your
  OS is not officially supported` warning already on record - which is about the dependency
  installer, and this is the half that actually binds.
- **Five sonames have no Fedora package at any version, and never will.** WebKit hard-links
  `libicuuc.so.74`, `libicui18n.so.74`, `libicudata.so.74` and `libjpeg.so.8`; Fedora 44 ships ICU
  76 and 77, and has shipped libjpeg's 6.2 ABI its whole life. Soname skew, not missing
  functionality - so the Ubuntu libraries are vendored from pinned, sha256-checked `.deb`s.
  **The safety argument is that the linker matches EXACTLY**: measured on the built image,
  `libicuuc.so.77` still resolves to `/lib64` and only `.so.74` resolves into the compat directory.
  Only the four files are copied; the icu deb also ships `libicuio`, `libicutest` and `libicutu`.
- **`ld.so.conf.d`, not `LD_LIBRARY_PATH`.** The obvious spelling is the wrong one:
  `LD_LIBRARY_PATH` outranks a binary's own `DT_RUNPATH` for every process in every job step, while
  `ld.so.conf` is consulted after both and can only satisfy a lookup that was going to fail. It
  also stays out of `/proc/1/environ` and out of what the `docker` shim hands to nested containers.
- **The fifth, `libx264.so`, is refused for a codec the browser has not tried to use.** Nothing
  links it - no file in the bundle has it as a `DT_NEEDED` - and with
  `PLAYWRIGHT_SKIP_VALIDATE_HOST_REQUIREMENTS=1` webkit 26.5 launches and renders without it. It is
  in webkit's DLOPEN list, which is literally `['libGLESv2.so.2', 'libx264.so']`, and
  `validateDependenciesLinux` THROWS on launch when one is absent. Fedora ships no x264 at all, ever
  - patents, RPM Fusion only. Vendored rather than skipped, because turning the validator off also
  stops it naming the next library that goes genuinely missing. Measured cost of absence:
  `canPlayType` returns `""` for H.264 and `"probably"` for VP8.
- **`ldconfig` will not invent an unversioned symlink.** Playwright dlopens `libx264.so` exactly;
  Ubuntu ships that name only in `libx264-dev`, the runtime package having `libx264.so.164` alone.
  ldconfig builds links from the ELF's SONAME, so the bare name is made by hand and asserted with
  `test -e` - `ldconfig -p` does not list it and could not grade it.
- **A package name in that table can be a HEURISTIC, not a fact.** `gstreamer1-plugin-libav` was
  installed, ships `libgstlibav.so`, and Playwright still asked for `gstreamer1.0-libav` - because
  the table maps the missing `libx264.so` onto that package name, with a source comment saying
  libav's own library is not linked directly so x264 stands in for it. Chasing the package rather
  than the soname goes in a circle.
- **`ldd` clean is not Playwright-clean, and the gap is dlopen.** After twenty-six dnf names and the
  compat layer, no bundle had a missing soname - and `validateDependenciesLinux` still named
  `libgles2` and `gstreamer1.0-libav`, which nothing `DT_NEEDED`s. **It throws on LAUNCH, not only
  on install**, so webkit does not start without them. The mirror of the same table's
  `libavcodec60` for firefox, which has no `lib2package` entry, is a dlopen for media codecs, and is
  deliberately NOT installed - firefox launches without it and the suite plays no video.
- **A permanent warning is a warning nobody reads.** Even where Playwright only warns, a framed
  "Host system is missing dependencies" box on every e2e job would hide the next library that goes
  genuinely missing inside noise this image had chosen to keep. That, not the feature, is why the
  three dlopen packages are installed.
- **The bundle's own libraries read `not found` to a naive `ldd`.** `libwebkitgtk-6.0.so.4`,
  `libwpe-1.0.so.1`, `libjavascriptcoregtk-6.0.so.1`, `libsoup-3.0.so.0` and `libjxl.so.0.8` are all
  resolved from the bundle's RPATH at run time. Subtract what the bundle ships before believing the
  list, or five of the eight "missing" names are phantoms.
- **Playwright's own table is both over- and under-inclusive.** It omits `graphene` and
  `vulkan-loader`, which webkit does need, and lists thirteen packages this base already satisfies
  transitively. The list that shipped was resolved from `ldd` output mapped against Fedora's
  repodata, not transcribed.
- **There was no browser assertion in `bin/github-runner-smoke.sh` at all** until this change, while
  the Dockerfile comment and this document both predicted, in those words, the failure it would have
  caught. It now LAUNCHES all three and reports Playwright's message verbatim, because the missing
  soname is the whole fix.

## Running a browser as container root is a different code path, again

- **The image has no `USER`**, deliberately: it starts as container root and `runner-init` re-execs
  itself through `setpriv --reuid=1000 --regid=0`. So `runner()` in the smoke test - which goes
  through the entrypoint - is uid 1000, and any probe passing `--entrypoint` is **root**.
- **Chromium hung for five and a half minutes as root** and reported `Target crashed` when
  `/dev/shm` was also left at podman's 64 MB default. Neither reading said anything about the
  image; both were the harness. The third instance of this family, after `podman exec` without
  `--user` answering `rootless: false` and the `/dev/shm` measurement that `--shm-size` could not
  fix.
- **So a browser probe must go through the entrypoint and carry the lane's `--shm-size`**, or it
  measures a container no job will ever run in.

## A lane at 45% of its cores was not waiting on the network

- **The obvious reading of a lane's idle half was wrong, and the remedy that follows from it would
  have bought nothing.** Measured while a job ran, a lane's two pinned cores were **45% busy on
  average, 71% at p90, 76% at the worst two-minute window**, with 0.8% iowait - which reads as "it
  is blocked on I/O or the network, so give it more cores".
- **It is neither. Both long jobs on upskald's critical path are single-threaded.** `make
  coverage-api` runs `pytest` with no `-n` and no xdist dependency, and `e2e/playwright.config.ts`
  is `workers: 1` under CI. One busy worker beside three service containers is exactly 1.0-1.4
  cores. A wider cpuset cannot shorten either, and `app-ci.slice` was widened from `4-7` to `4-9`
  for a third LANE rather than for wider lanes on 2026-08-27.
- **The cheap confirmations were already on the host and pointed the same way**: lifetime
  `nr_throttled` on the slice is **4**, so `CPUWeight=20` and `nice -n 10` have never bitten, and
  lifetime memory PSI is **60s**, so the lanes pinning at `MemoryHigh` is reclaim rather than
  pressure. Nothing about the ceilings was the constraint.
- **`docs/ci.md` argued against widening the cpuset because it would "take two cores from where
  Jellyfin floats". A cpuset is not exclusive** - the same file says so two paragraphs earlier
  about `4-7` - so widening shares 8-9 rather than taking them, and everything unpinned keeps all
  twelve. Cores 8-11 measured 7-10% busy over the same 24 hours.

## Uploading from this host costs 20-40x what downloading does

- **`j178/prek-action@v2` runs an `actions/cache` of its own**, which upskald's guard on its own
  cache step (`runner.environment == 'github-hosted'`) does not cover. Measured in `Post Run
  pre-commit`: **50 MB up at 0.4-0.5 MB/s, 1m53**, over a `~/.cache/prek` the lane already keeps.
  The same cache DOWNLOADS at 5-19 MB/s on a hit.
- **So the rule is asymmetric and worth stating once**: anything a lane sends to GitHub is
  expensive and anything it fetches is not. A guard on a cache step says nothing about an action
  that caches on your behalf, and the tell is a `Post <step>` that takes minutes.
- **Queueing was never where the time went.** Across a full eleven-job run on 2026-08-27 the total
  wait for a lane was **171 seconds** against 29m24s of wall clock; 1,637 of 2,438 step-seconds
  were test execution. A third lane is worth having for e2e SHARD width, not to clear a queue.

## The fleet chooses its own work, and four things that look alike while it does

- **`_plan_step` never read `status: blocked`.** It has been in `policy.PLAN_SCHEMA` and in
  `prompts/plan.md` since the planning phase existed - the prompt calls a false premise "a good
  outcome, not a failure" - and the step checked only the exit code and whether a plan was
  produced. So a blocked plan exited 0, the plan was non-empty, the step returned `ok: true`, and
  the flow carried straight on into a $15 dev phase to implement a task the planning phase had just
  said could not be implemented. **Latent for as long as a person chose the task and was watching**;
  the most likely way a round is wasted the moment conduct chooses. Fixed 2026-08-27.
- **The task cannot be put back, and that turns out to be right.** `odoo.move` refuses any stage
  outside the fleet's three, so conduct has no way to return a task to `Pending` and should not have
  one. A blocked task stays in `Planning`, which `odoo.IN_PROGRESS` already excludes from every
  candidate pool - so it removes itself from intake's reach until a person looks, and the chatter
  note is how they find out why.
- **Between `run_flow` and the flow's first suspend, nothing in the database says a task was
  taken.** `chain_open` does not run until `_plan_step`, a tick later, so the next cycle sees an idle
  fleet and picks a second task. That is **not** two runs: `state.chain_open` supersedes on a
  differing `odoo_task`, so the second pick silently CLOSES the first one's round and shortens a
  change nobody was watching. The `intake` claim is written before the start and restored on failure,
  which is the rule `_continuation` already followed for the round counter.
- **Falling out of the dispatch loop is not `idle`.** The loop `continue`s past a suspended
  `await_human` because that module is unprefixed - it is a person's gate and conduct may not read
  it - so a run waiting on somebody reaches the bottom of the cycle looking exactly like a quiet one.
  Taking a second task there puts two changes on one worktree and `prepare_worktree` deletes the
  first. The idle test asks seven local questions before the tracker is contacted at all.
- **An intake that has stopped looks exactly like an empty backlog.** Both are "no run started",
  both leave every unit active and every container healthy and the journal quiet - a revoked API
  key, a renamed stage or an exception in the pass all present as a fleet with nothing to do, which
  is the one explanation nobody investigates. So `agents.intake` grades the LOOK: conduct stamps
  `intake_last_at` on every look including one that picked nothing, and a stamp that stops advancing
  is the fault. Same shape as the mirror whose fetch stopped, where `FETCH_HEAD`'s mtime dates the
  attempt rather than the change. Holding is `ok` with the reason in the message; the two are told
  apart by the AGE and never by the string.
- **And turning that switch back off made the detector fire on the switch.** The `intake` table
  outlives the flag: a project armed once keeps `intake_last_at` at the moment of its last look for
  ever, so disarming it left a stamp ageing past `agents.intake`'s hour and `AgentCheckWarning` -
  the catch-all over the whole section at 30m - paged the phone every half hour, saying the pass had
  stopped and the fleet would sit idle. Which was true, and was asked for. `serve._intake_keys`
  already promised the right behaviour in its own docstring - *"an absent stamp is 'this fleet does
  not choose its own work', which is what a project with `intake` off should report"* - and never
  implemented it, because absence held by construction while nobody had ever armed one. **A comment
  describing a property the code gets for free is not a test of it**, and the first pause is the
  first moment the two can differ. The keys are dropped with the switch now, which puts a deliberate
  pause on the silent `note` branch, and that branch's message names the switch rather than the
  history because it cannot tell a fleet that never chose from one that was stopped.
- **The milestone ladder is ordered by the M-number in the NAME and by nothing else.** `deadline` is
  unset on every milestone and `is_reached` is false on every milestone, so neither can order it -
  and the id is the one that looks like it would work and does not: `M0b Scaleway estate` has the
  highest id in project 17, so a ladder read off ids works the backlog backwards while every query
  returns exactly what it was asked for. **Priority is not a milestone signal either**: the whole
  `M0` tree sits at priority 0 because nobody re-starred it after grooming. A string sort is the
  third trap - it puts `M10` between `M1` and `M2`.
- **A dependency is clear only when `is_closed` is true.** Absence from the candidate pool is not
  evidence of closure: a blocker sitting in `Review` is absent from that pool and is emphatically
  not done. Anything the blocker read does not account for is treated as OPEN, which is the
  direction that defers rather than the one that starts work on something still waiting.
- **The select worktree is reused between looks, so `last_answer` without a `since` bound returns
  the PREVIOUS look's choice.** A phase that exits 0 and answers nothing is a real shape - the
  planning step guards for exactly it - and without the bound that phase hands conduct last look's
  task, conduct re-checks it against a shortlist it is probably still on, every clause passes, and
  the fleet starts a run that nothing chose today. Caught before it shipped, and only because the
  same trap is already on record one section up: *"the most recent X on this worktree is the
  previous TASK's X until this one overwrites it"*, which is why `state.last_answer` grew the
  argument in the first place. **Proved by reverting the fix**: the pass took a task off a stale
  answer.
- **Nothing bounded the fleet as a whole.** Every other refusal here is about the health of one run.
  `config.REVIEW_CAP` is the first that is not, and what it prevents is not a crash: it is twelve
  open draft pull requests, each cut from a `main` that has moved further since the last, all of
  them conflicting, and a person who has stopped reading them. The fleet moves a task to `Review`
  when its PR opens and never past it, so that number only goes down when a human acts.


### A fleet that is invisible to every reader except its own marker
- **Ephemeral-labelled containers are skipped by BOTH container sources, run `--rm` so nothing is
  left `failed`, and are started `--no-healthcheck` so nothing reads unhealthy.** Three independent
  reasons, and they compose: a wedged CI lane or a stuck phase runner leaves a host on which every
  unit is active, every container is healthy and every other dashboard page is quiet. The marker
  file is the only witness, which makes **absence the finding** rather than the fallback - so
  `laneTone` checks grey BEFORE green, and `?? 0` anywhere near `job_in_flight` or
  `phase_in_flight` mints a healthy idle lane out of no evidence. The collector's own help text
  says it: absent "must not be drawn as idle".
- **A gauge that resets at midnight must be bucketed on the boundary it resets on.** `runs_today`,
  `jobs_today` and `tokens_today` reset at UTC midnight because the host runs UTC; the container
  availability strip buckets into LOCAL days on purpose, and reusing that here would take every
  bar's maximum from the tail of the previous UTC day - two hours of every day's runs on the wrong
  bar in summer, with nothing to say so. `dailyPeaks`/`utcDayStarts` are the UTC half, two
  functions rather than a flag, because a boolean argument is how the wrong one gets picked.
- **conduct counts a failure as `result IS NOT NULL AND result != 'ok'`, and the inverse is a real
  bug rather than a nicety.** A run in flight has a NULL result; the first version of
  `source_fleet`'s SQL counted those as failures and drew every running phase as a failed one. It
  also has to match `state.counts_today` exactly, or the document and
  `home_server_agent_runs_failed_today` put two disagreeing numbers on one page with no way to tell
  which lied.
- **The oldest suspended step's age is in a check's MESSAGE and in no fact.** `verify-host.sh`
  measures it and records only the count, so displaying the sentence is the only way that number
  reaches a screen - keyed on the stable id, displayed and never parsed.
- **`chain.flow_job_id` is the job that STOPPED, not the one running**, so a round mid-flight
  matches no notice. `waiting_on: null` therefore means "in flight" and must not default to
  "conduct" - that would claim the fleet owns a step nobody has looked at. It is also why an
  orphaned notice has to be rendered separately: dropping it would hide an unanswered approval.

### The lane that held its work and stopped saying so
- **The hold loop napped without writing the marker, so a healthy held lane went stale.**
  `bin/github-runner.sh` held every lane above the first while a conduct phase was in flight, and
  the loop that did it was `log` + `nap 60` and nothing else. `nap()` samples the scope every two
  seconds and writes no marker, so the heartbeat moved once per HOLD rather than once per poll:
  measured on 2026-08-28 at **710s on lane 3 and 258s on lane 2**, both units `active/running`,
  `NRestarts=0`, `Result=success`, both registrations online, six jobs each that day. `ci.heartbeat`
  grades at 300s against a 30s poll, and a `conduct_dev` phase runs past thirty minutes - so **every
  phase longer than five minutes warned on two lanes that were working exactly as designed**.
- **It is the same defect as the idle case forty lines below, in the same file**, where the fix was
  already made and the comment already says why: an idle lane is the normal state, it was measured
  at 465s stale on the first live lane, and "a check that fires on the normal case is a check
  somebody learns to ignore." Holding is equally normal - it is what a lane above the first does
  whenever the fleet works. Two places in one loop can sit still; only one of them had been found.
- **Nothing acted on the stale value, which is why it survived.** `bin/reboot-host.sh` requires
  `job_in_flight=1` **and** a fresh heartbeat before it warns that a reboot would kill CI work, and
  a held lane has `job_in_flight=0` - so it was correctly silent rather than wrongly silent. The
  cost was a false warning on the hourly battery and a grey lane on the dashboard, not a lost job.
  The inverse case is the one still worth watching: a lane genuinely mid-job whose marker went stale
  would be invisible to that gate, and only the busy branch's `marker_write 1` prevents it.
- **The hold's cost was justified by a number that had stopped being true, and the number is now
  deleted rather than restated.** The comment read "at a measured 6.9% phase duty cycle this costs
  almost nothing and CI never drops to zero", off a 30-day mean of
  `home_server_agent_phase_in_flight` taken when the fleet was two lanes and the predicate held
  exactly one. Both halves moved underneath it: the third lane joined the held set on 2026-08-27 by
  the predicate saying nothing, and the fleet began chaining rounds with no gap. A spot reading over
  08:18-10:35 on 2026-08-28 put lanes 2 and 3 in the hold for about **49 and 51 of 137 minutes, some
  36-38%**. That is one window on one busy morning and **not** a replacement measurement - which is
  the whole reason no figure is asserted in its place. The behaviour is unchanged and under
  observation; the recorded 2026-08-26 measurements stay where they are as history.

- **The hold was then removed outright, hours later on the same day, so the loop this was fixed in
  no longer exists.** Recorded because the fix above is otherwise unfindable in the file, and
  because the LESSON outlived the code: two places in one loop could sit still, only one had been
  found, and the check that caught neither graded the normal case. The predicate, its 600s
  freshness rule and the now-dead `CONDUCT_STATE` reader all went with it; `HOME_SERVER_CONDUCT_STATE`
  survives in `bin/reboot-when-staged.sh` alone, which is a different gate and was not touched.
- **What that trade actually is, stated as a trade.** The hold was a SCHEDULING guarantee that
  `app-ci.slice` and `app-agents.slice` could not peak together; removing it leaves the cgroup
  ceilings as the only bound, and they sum to **14,592M of a 15,828M host** (9,984M + 4,608M) with
  nothing sequencing them. It is survivable because neither slice has ever approached its ceiling -
  a lane's measured peak is 2,817M of a 3,584M scope limit, the fleet's 30-day median is 957M
  against p90 1,455M, so three lanes and a phase at observed peaks is about **9.9 GB, not 14.6**.
  "The peaks do not coincide" has gone from a thing arranged to an observation being relied upon.
- **The signals that would say it was wrong are named in `host/systemd/app-ci.slice`**: that slice's
  `memory.events` `max` going non-zero, `oom_kill` non-zero anywhere, or host swap growing rather
  than sitting flat. **Throttling at `MemoryHigh` is NOT one of them** - it is the design working,
  and the slice's own 30-day maximum being exactly `MemoryHigh` is the paragraph above it saying so.
  If the hold returns it should return narrower - holding only the lanes above the second - and on
  a measurement rather than on an argument.


## A board that could not show an outcome, and four ways it nearly asserted one it had not measured

**The Agents page shipped with a board that read `chain WHERE closed_at IS NULL`**, so a round
vanished the moment it closed. `published` and `stopped` were states the page could never draw, and
the only question a reader ever actually has - what happened to the thing the fleet was doing
yesterday - had no answer anywhere on the host. Four things had to be got right to answer it, and
three of them are the same mistake in different clothes.

- **THE OUTCOME IS STRUCTURAL, BECAUSE `closed_why` IS PROSE.** conduct closes a round with a
  sentence - "reached the publish path", "the rounds are used up", "the flow failed: ..." - and the
  obvious implementation string-matches it. That is the habit this file names as a defect in six
  other places under a different name ("key on the id, never parse the message"), and it fails the
  first time somebody rewords a message with every test still green. **The publication join says
  the same thing structurally**: whether a round reached the publish path is a row's existence,
  whether it published is a column on that row. `fixtures/smoke.mjs` rewords a `closed_why` and
  asserts the state does not move, which is the only assertion that could have caught the parse.
- **A CLOSED PUBLICATION CARRYING NO PULL REQUEST IS A THIRD OUTCOME.** The flow ended without
  opening one, which is what a declined approval and a seven-day timeout both look like. It is
  neither "still waiting to publish" nor "gave up before the publish path", and collapsing it into
  either neighbour loses the distinction that says whether a person declined something.
- **THE PULL REQUEST WAS BEING THROWN AWAY.** `poll._publication` read `result["url"]` off the
  finished flow, moved the tracker, posted a chatter note - and dropped it. **A sentence in Odoo was
  the only durable record of a pull request this fleet had opened**, so nothing on the host could
  answer which PR a round produced. `publication` now carries `pr_url` and `pr_number`, and both
  arguments are optional precisely so the paragraph above stays expressible. `COALESCE` rather than
  a plain SET, because reconcile closes stale rows with no arguments and `_publication`'s own
  per-row guard leaves a row to be closed again next cycle - either would blank a recorded url.
- **PROGRESS IS PER ATTEMPT AND ONLY THE ATTEMPT COUNTER SAYS SO.** `chain.done` is append-only
  within a round and `chain_restart` clears it wholesale, because a re-plan is the entire point of
  another round. So 2/5 on attempt 2 is work being redone, not work that was lost, and a bar without
  "attempt N of 3" beside it asserts the second thing.

### An ETA is a prediction, and this one says a dash more often than a number
- **conduct records no expectation anywhere.** `flows/ship.py` carries prose in its module summaries
  ("dev 10-25 minutes") and nothing machine-readable, so an estimate is either derived from what
  this host has actually done or it is invented. It is a median of **successful, completed** runs
  per phase over 30 days: a killed phase stopped early and a failed one may have stopped anywhere,
  so including them would predict a shorter round the worse things were going.
- **It is withheld ENTIRELY below five samples** rather than computed from two, and `phase_stats`
  travels with the document so the tooltip can name what the number rests on. On a young fleet the
  dash is the common case and that is correct.
- **A ROUND WAITING ON A PERSON CARRIES NO ETA AT ALL**, and this was caught on screen rather than
  by reasoning. The remaining phases sum to the MACHINE's work - a couple of minutes of `ship` for a
  round sitting on the publish gate - while the real wait is however long somebody takes to look,
  bounded only by the seven-day `HUMAN_TIMEOUT`. The first render drew **"~1m" against a gate that
  had been waiting eleven hours**, which would have been the most confidently wrong number on the
  page.

### `chain` is not a log, and the board that read it drew one row out of eleven
- **`chain.worktree_id` is a PRIMARY KEY, `chain_open` does `INSERT OR REPLACE`, and the worktree is
  REUSED for every change** - every task this fleet has run went through `upskald-ship`. So each
  round overwrites the last one's row and the table holds exactly ONE however much work has
  happened. Measured: 1 row in `chain` against 67 in `run`, eleven rounds over six days. A history
  cannot be read out of it and no amount of ordering or capping changes that.
- **`run` is the only durable record** - AUTOINCREMENT, never deleted - so rounds are grouped out of
  it: a `plan` run starts one, which is conduct's own definition of an attempt. `verify` runs on
  `<worktree>-verify` and must be folded back or every round loses its gate and reads 3/5 for ever.
- **The publication join had to become windowed in the same change.** On `worktree_id` alone it was
  invisible with one row and wrong the instant history appeared: all ten rounds on `upskald-ship`
  would carry the same pull request. A publication belongs to the latest round that had already
  started when it opened. Measured: 2 of 11, and the right two.
- **A task id cannot be parsed out of `run.task`** - that column holds the phase's whole prompt,
  which happens to contain "(task 1251)". `run.odoo_task` exists for that reason, and it fills in
  going forward only: an older round renders a disabled chip and hides its attempt line.
- **The whole class of error is a premise about a table, not a bug in code.** Every fixture was
  written by the same person who held the premise, so the entire suite was green; only counting the
  rows the deployed collector produced from the live database disagreed.

### The two halves deploy separately, and the gap was measured rather than reasoned about
- **A SELECT naming `publication.pr_url` before conduct has migrated raises `no such column`**, which
  `source_fleet` catches and reports as an unreadable database - so the whole board would have read
  "absent, not zero" over a healthy fleet for the length of the deployment window. The columns are
  asked for on `pragma_table_info`, the same discriminator conduct's own `_migrate` uses. Caught by
  running the new collector against a copy of the LIVE database, which is the only thing that could
  have caught it: every synthetic fixture already had the column.
- **The fix exposed a second defect that would never have healed.** A publication row written before
  the columns existed holds NULL whether or not it opened a pull request, so the one round this fleet
  has actually merged read **"not published"** - permanently, with no later run correcting it.
  `pr_state` is `unknown` when the column could not be read at all, and `unknown` outranks the claim:
  a null means "opened none" only when a url would have been visible had there been one.
- **The first version of that fix covered only half of it, and the live host proved it.** Guarding on
  "the column is absent" fixes the deployment window and does nothing for the permanent case: once
  conduct HAS migrated, a row that closed before it still holds NULL. Both publication rows on this
  host predate the columns and one is `#249`, so the fleet's only merged pull request would have read
  "not published" for ever with every test green. `FLEET_PR_RECORDED_FROM` is the cutover - a dated
  constant, deliberately, because the alternative was a lie - and it expires by itself as those rows
  age out of the board's window.

### Hiding a row needs positive evidence, and the leg that supplies it fails open
- **A merged round is hidden and an UNKNOWN one is not.** `pr_state` is `unknown` whenever GitHub
  could not be asked - no token, a timeout, an expired credential - and an unknown round stays on
  the board. A row disappearing because a token lapsed is the same class of error as an empty list
  reading as an idle fleet, which is the failure `fleet.json`'s `sources` exists to prevent. The
  toggle prints its own count whether or not it is on, because **a filter a reader cannot see is a
  filter that lies**.
- **`github` is the one source `sourceNotes` must NOT speak for.** Every other upstream supplies
  rows, so "absent, not zero" is exactly right for it. GitHub supplies one FIELD on rows that are
  already present, so the generic sentence sends a reader looking for missing rounds that are on
  the screen in front of them. Found by reading the rendered page, not the code.
- **It is the FIRST host-side network call `bin/collect-metrics.py` makes.** Every other outbound
  request in that file is `podman exec <container> curl`, and this one cannot be: the token must not
  enter a container, which is the rule `docs/ci.md` already states for the credential that never
  enters a lane. `GITHUB_PR_READ_TOKEN` is a **third** GitHub credential deliberately - the Windmill
  variable is `pull_requests: write` and `GITHUB_RUNNER_PAT` is org-scoped, so widening either would
  give a monitor the ability to act.
- **On the monitor rather than in conduct**, for the reason `docs/agents.md` already gives: a
  reconciler that stops is safe and a monitor that stops is blind. One dead flow job has already
  stopped that fleet for two hours.

### Two panels called "Runs" counted different things
- The board is **rounds** - one task through five phases - and the strip below it is
  `home_server_agent_runs_today`, which counts **phase executions**. `runs_today = 6` could be one
  round or three, so leaving both labelled "Runs" put two numbers on one page that disagree with
  each other and gave a reader no way to tell which. The strip is "Phase runs" now.

### The gate's own formatting closed the round, and the loop for it was unreachable
- **`make check` rewrites the tree it is measuring**, and until 2026-08-28 that was a terminal
  refusal: `after the gate ran, the tree is not clean: web/bun.lock`. Three rounds died on it in one
  morning. Committing what the gate wrote is sound because of the target ORDER - `check-gate:
  version-check format lint deadcode deps type-check unit-test verify-site e2e-test`, so `format`
  and `lint` are prerequisites of everything that reads and every test ran against the mutated tree.
  Measured on the mirror, not assumed.
- **A protected path is still refused**, and that is reachable rather than hypothetical: `format`
  runs over the whole tree and `Makefile` is in it. So is anything past `GATE_DIFF_MAX`, which is
  2 MB because this repository's lockfiles are 1.2 MB rewritten whole - **the first draft said
  512 KB and would have refused the exact case the repair exists for.**
- **`_review_step`'s "the gate failed and the base passes it" could never print.** `judge_base`
  refuses precisely in that case, so a red gate that was the change's fault returned `ok: false` and
  never reached the review at all - the only one that ever got there was one the base already
  failed, where `again` is false by construction. The retry loop existed on paper for as long as it
  has existed. `report["retryable"]` is set off the MEASUREMENT, never off the wording of a reason.
- **A REPAIR IS NOT A ROUND**: a review's findings may invalidate the plan, a red gate cannot, so a
  repair keeps `plan` in `done` and re-runs dev and the gate. `resume: True` is the whole mechanism
  and the only thing `_may_skip` reads. **It must count itself** - `chain_open` counts a round from
  inside the planning phase, which a repair skips - and must put the count back if the flow never
  starts, or a Windmill outage closes a change as "the rounds are used up".
- `MAX_ATTEMPTS` 2 -> 3: two was the whole loop while a refusal ENDED the run, so leaving it would
  have made the fix a cut in what a review may ask for.
- **The branch is pushed at the end of dev now**, behind `verify.inspect`'s cheap refusals, so the
  code is readable during the thirty minutes the gate takes. A refused round therefore leaves a
  branch on GitHub, and conduct never deletes a ref.
- **`run.error` and `run.branch`, because neither `report` nor `chain` is a log** - both keyed on a
  REUSED worktree, both holding one row. Same premise that drew one row on the board where there
  should have been eleven.

### Two regressions the fixtures could not see, and four properties that never existed
- **`opened_at` was never emitted** after the board moved off `chain`, so every row read "opened
  never" and `byUrgency` would throw on two same-rank open rounds. `types.ts` declares it
  non-optional and every fixture supplied it, so nothing failed - only the live document was missing
  the key.
- **`closed_why` was read only while the chain row was OPEN**, and the same branch nulls `closed_at`
  - so the one field whose purpose is saying why something stopped was null on every round that had
  stopped. It belongs to the LATEST round on a worktree, open or closed, because `chain` holds one
  row and that is the round it speaks for.
- **`v-if="attempts !== null"` does not defend against `undefined`**, and the collector and the
  bundle deploy separately - so a document written by an older collector rendered `attempt  of 3`.
  It renders only above one now, because "attempt 1 of 3" is a line on every row saying nothing.
- **`--ink`, `--ink-dim`, `--ink-faint` and `--t-micro` are in no stylesheet.** Every declaration
  naming one was invalid-at-computed-value-time, so the board's sub-lines silently inherited the
  row's font and colour. `.row .cell:nth-child(4)` was the matching hazard in the other direction:
  correct only while nobody adds a cell.

### The dashboard can act, and the shape that made that acceptable was already here
- **The refused thing was an inbound RPC to the host**, in five files and always the same sentence:
  a listener spends real containment to give an internet-facing container an RPC that spawns
  `claude`. The shape that was NOT refused is the one this stack already runs on - a human clicks
  Approve in Windmill, conduct polls, conduct forks `podman run`. A command is a suspended flow step
  on that same path, so nothing new reaches the host and `paths.ts` is unchanged.
- **`rewrite` is a stronger guard than a path allowlist**, and the difference is that there is
  nothing to get past: whatever the client asked for is discarded and one literal substituted.
  Proved with requests, because `caddy validate` cannot see this class of mistake - a GET is 405, a
  traversal reaches the control flow with its path thrown away, a client's own `Authorization` is
  replaced rather than forwarded, and the token appears on no other upstream. **A bare
  `/api/control` does not match `/api/control/*`** and falls through to the bundle.
- **`config.py` is read at import, and a restart reaps a live phase.** reconcile keys a lease on
  conduct's OWN pid with no grace period, so arming intake by restarting would destroy a running
  phase's network, datastores and worktree. The control row is read every cycle instead - the
  descriptor stays the default and keeps its argument, and `serve._intake_keys` asks the same
  question so the marker cannot contradict the pass.
- **Absent is not `off`, three times over**: a missing row means nobody has said, a value that is
  neither defers, and an action conduct does not recognise is REFUSED rather than ignored - a command
  that silently does nothing sends the person away believing the fleet is held.
- **A hold is bounded by something the person setting it does not control.** conduct does not answer
  a held step and `CONDUCT_TIMEOUT` is 24h, so a hold left long enough does not pause a round, it
  fails one. `agents.control_holds` is a `note` while it is young - a deliberate pause must not read
  as a fault, which this repository learned the expensive way - and a `warn` past 20h.
- **A restart cancels before it starts, and that ordering is the only one here that is not
  interchangeable.** Closing the chain leaves the Windmill job suspended and still visible to the
  dispatch loop, so a second flow is two rounds on one worktree and the next `prepare_worktree`
  deletes the first one's commits. `CONTROL_RESTART_MIN_SEC` exists because a double click produces
  exactly that.
- **`paths.ts`'s "conduct is never a `to`" was prose in three files and enforced nowhere** - the
  lint's paths leg `continue`d past every pseudo-node edge before its check ran. It is declared as
  `NEVER_A_DESTINATION` now and asserted, and the assertion was PROVED to fire on a planted edge. A
  first draft tried to read the direction out of the descriptions and failed six correct edges:
  `internet` is "outbound only" because it is where traffic goes and `conduct` is "outbound only"
  because it is what starts the connection - the same two words, opposite ends of an edge.
- **`FLEET_MAX_ATTEMPTS` was still 2 while conduct had moved to 3**, found while adding the control
  block beside it. Nothing failed and no test noticed; the board would have drawn "attempt 3 of 2"
  the first time a change used its third. A second copy of a fact is a thing to check when the first
  one moves, and there are now two of them in that file.

### One SIGTERM, three defects, and five rounds that produced nothing
- **conduct's phase wait read no stop flag**, so a SIGTERM arriving while a phase ran was noticed
  only after the phase finished. `RUNTIME_MAX_SEC` allows a phase 5,400s and
  `home-server-conduct.service` declares no `TimeoutStopSec`, so systemd's default 90s expired,
  systemd escalated to SIGABRT, and conduct was **core-dumped mid-phase** - `code=dumped,
  status=6/ABRT`, with the dump's own stack sitting in that `time.sleep`. The phase died either
  way; what was lost was conduct's account of it. The fix is an interruptible wait, NOT a longer
  timeout - raising it would hang every deploy for up to ninety minutes.
- **A reaped worktree left its round claiming the work still existed.** reconcile removing an
  interrupted tree is correct and deliberate, but the `chain` row survived carrying `done =
  ["plan"]` - and `_failed_flow`'s three guards ask whether conduct broke the run, whether it has
  already resumed once, and whether `done` is non-empty. **None of them asks whether the tree those
  phases wrote to still exists.** So the round resumed 1h41m later, skipped the planning phase on
  the strength of that row, and dev tried to continue a directory that was gone: `EmptyTree`, in
  **zero seconds, twice**, before closing with "the phase before it never ran" - which was false.
- **Closing the round is the fix, not clearing `done`.** `_failed_flow` and the continuation pass
  both iterate `chains_open`, so a closed round is one neither can reach, and it holds even when the
  cancel and the notification fail. `chain_open` is `INSERT OR REPLACE` on a primary key, so the
  next round overwrites `done` anyway - a second mechanism for one fact is how two halves drift.
- **Every outbound call the reconciler makes is wrapped on its own.** `act` runs its lambda inline
  and `serve` wraps the whole sweep in ONE `except` that prints `reconcile failed`, so an unwrapped
  raise would abandon every later step - the orphaned networks and containers included. A Windmill
  outage must cost the cancel and nothing else.
- **An `EmptyTree` cannot tell its two causes apart and must not assert either.** It takes a project
  and a path, not a database. Naming the wrong one sent a real investigation looking for a phase
  that had never been dispatched.
- **The $15.00 dev ceiling was binding on its own distribution.** Four dev phases that day cost
  $4.88, $10.93, $14.63 and $15.11 - one finished with 37 cents of head room and the next crossed
  the line, answered nothing, and cost twenty minutes and the round. A ceiling that fires on the
  upper half of ordinary runs is a coin toss, not a bound on a runaway. Now $25.00.
- **Running out of room is repairable; breaking is not.** An exhausted budget or turn count leaves
  the plan and the commits on the worktree, so dev CONTINUING that tree completes work already paid
  for - the same branch a red gate takes. `error_during_execution` is a broken CLI and deliberately
  not in `quota.RETRYABLE_STOPS`. **Keyed on the result event's SUBTYPE, never on the sentence**:
  `STOP_REASONS`' prose is written for a phone and is free to change. `MAX_ATTEMPTS` still bounds it.
- **The phase log is parsed once for both answers.** They are ~11 MB each, 342 MB across the tree,
  and the caller needs the subtype for the retry decision and the sentence for a person. `stopped`
  and `ran_out` are two out-parameters because `stopped` is handed straight to `finish_run` as the
  run's detail - a subtype appended to it would surface in a person's copy of what happened.
- **A failed round parks its task where intake cannot reach it, by design.** `odoo.move` refuses any
  stage outside the fleet's three, so conduct cannot return a task to Pending and should not be able
  to. Five tasks - 1247, 1251, 1254, 1260, 1271 - sat in Implementation after that day and needed a
  person to move them back.

### The command arrived, and the receipt could not be read
- **Windmill's run endpoint answers `201`, `text/plain; charset=utf-8`, 36 bytes** - a bare job id,
  measured off Caddy's own access log, which records the upstream's headers. `res.ok` is true for a
  201 and the sign-in sniffer knows only `text/html`, so a plain-text body walks past both of
  `http.ts`'s guards and into `JSON.parse`, which throws on a UUID.
- **The comment naming the hazard sat one line above the call that ignored it.** `control.ts` read
  "Windmill answers the run endpoint with a bare job-id string, not an object" and then handed that
  string to `fetchJson`; the return type had been changed to `string` and the parser underneath it
  had not. conduct had already met the same thing and handled it - `windmill.py` falls back to
  `raw.strip()`, with a comment saying why.
- **Proving a route with curl does not prove the client.** Every measurement recorded for this route
  was made from the host, and no fixture reached `src/api/` at all, so the browser's own read of the
  response had never once run. Four assertions over a stubbed `fetch` close it, and they need no
  DOM: `looksLikeSignIn` reads `window` only when `res.redirected`, which a constructed `Response`
  never is, and `reauthenticate` catches its own missing `sessionStorage`.
- **Every other layer said yes** - 201 at the edge, a successful flow, `intake armed for upskald` in
  the journal, a row in `conduct.db`, and a round started on task 1260 four minutes later. The only
  wrong thing in the system was the word on the button, and it was the safest-sounding wrong word:
  `failed` invites a second press of a command that has already been carried out. It got one, 4.2
  seconds later, and `name` being a PRIMARY KEY is the only reason that cost nothing.
- **A chip that never cleared `asked` stopped naming its own action.** Set once and never reset, so
  once the next `fleet.json` flipped its label from `arm` to `disarm` the button read `asked` over a
  command that would now do the opposite. It clears on a label change, which is the moment the fleet
  has been observed doing the thing; a timer would expire while the answer was still unknown.

### The loop was inside a phase, and every signal said it was fine
- **conduct's poll loop is single-threaded and a phase blocks it.** `poll.cycle` takes ONE snapshot
  of suspended jobs and then iterates it, and the dispatch handler blocks in `_await_phase` - a 15s
  `time.sleep` loop that checked exactly one boolean. A disarm posted at 21:26:20 on 2026-08-28 was
  created **eight minutes after that snapshot**, so it was not in the list conduct was holding at
  all. It landed at 22:00:07: **33m 47s**, against a 5400s ceiling.
- **Nothing escaped, and that is the reason this was latency rather than loss.** conduct cannot take
  new work mid-phase - `poll.py:1991` returns before `_intake` is reached, `_intake_idle` refuses on
  `actions`, on `suspended` and on `chains_open`, and `INTAKE_SEC` paces the look anyway.
- **The heartbeat could not have shown it**: `_await_phase` calls `serve.refresh(ok=True)` every 15s
  while the loop is fully blocked, so `last_ok_at` read two seconds old after nineteen minutes of
  not polling. `agents.conduct_fresh` is structurally unable to fire on this, and did not.
- **A control step could also be starved indefinitely**, because it was answered INSIDE the dispatch
  loop and both of that loop's `return actions` cut it short. Which of the two the loop reached
  first depended on the order `jobs/queue/list` happened to return, which conduct does not sort.
  **The argument against that was already in the file, one function above** - `_sweep_notices` was
  hoisted out for exactly it - and control was left behind.
- **60 seconds is `POLL_SEC`, the sleep BETWEEN cycles, not the length of one.** Six places in the
  dashboard promised "within a minute", including the chip's own tooltip, while `docs/agents.md`
  already said "twenty minutes already spent, and rediscovering the same suspended step next cycle".
- **`agents.approvals_pending` says the SQL cannot separate conduct's steps from a person's, and for
  the control flow that is false.** `v2_job.runnable_path` names the flow and `v2_job.args` carries
  the action, so `agents.control_lag` separates them outright - and excludes `restart`, whose wait
  IS deliberate. Measured before the fix at 1976s while `approvals_pending` beside it read PASS,
  "oldest 0h".
- **ruff caught what the tests could not.** The deferred `poll` import went one function above the
  one that uses it, where it read as used; `_answer_control` had never executed in any test, because
  every test that reaches `_await_phase` stubs `run_phase` out. Its own suite exists now, including
  an assertion that the call site is still there - a function that works and is never called is the
  same as no function.
- **A remembered ask must be cleared by derivation, never by a timer.** The chip compares what was
  asked with what it would send NOW: while they match the command has not taken effect, and the
  moment the fleet moves they differ and the memory retires itself. A ceiling is only the backstop
  for a flow that timed out unanswered and so will never move the state at all.
- **`control.json` exists because cadence, not content, was the problem.** `fleet.json` is the
  collector's 5-minute slow tier and the browser polls it every 5 minutes, so the board could be ten
  minutes behind a click that conduct now answers in fifteen seconds. Both documents carry `control`
  and the store treats the fast one as a PRECEDENCE - and only when its own `conduct_db` source
  answered, or a locked database would flip the tile to "as shipped" and claim nobody had ever set
  the switch.


## The card was in the database all along, and the lock that had to go

- **The board was showing the wrong text and had been from the start.** `notice.summary` is the
  PHONE copy - rendered at the verify stage, hard-bounded at 3500 bytes, then cut to 240 characters
  by `_fleet_text` on its way into `fleet.json`. The card a person actually approves is the
  ship-stage rendering, measured at **7,568 bytes**, and it was already in `conduct.db` twice:
  `report.body["card"]` and `dispatch.payload` for `conduct_ship`. **Reading it needed no conduct
  change at all**, which an investigation concluded the opposite of - it reported the card "exists
  only as the `await_human` module result inside Windmill", and the live database contradicted that.
- **The `dispatch` copy is the one to read.** `report` is keyed on `worktree_id` alone and holds one
  row, so the next round on the same worktree overwrites it; `dispatch` is keyed per flow job and
  survives. Same family as `chain` not being a log.
- **`user_auth_required` was spent, not lost.** It was a second lock against conduct answering its
  own gate, and it also blocked the only mechanism by which anything server-side could answer - so
  showing the card without it is half a feature. **The `conduct_` prefix refusal in `poll._resume`
  is now the only lock**, which `ship.py` had already named as the one to rely on. It was proved to
  fail before being trusted: invert it and exactly two tests go red, including the negative control
  that reproduces the original hole.
- **The new route needed the MIRROR of that refusal or it would have been one.** `f/agents/approve`
  reads the target job and answers only `HUMAN_MODULE`; without that clause a browser could forge a
  verification result, which this design did not previously permit. Both guards read one constant in
  `flows/common.py`. `tests/test_approve.py` removes the clause and watches a `conduct_verify` job
  get answered, so the assertion measures the guard rather than an accident of the code path.
- **Two tokens, not one.** Each is scoped to starting exactly one flow, so neither route reaches the
  other's and a leak is bounded by what that flow does - and `control.approve_available` is a
  SEPARATE flag, because inferring the approve chips from the control token would offer a button
  that answers 401 at the moment it is most needed.
- **What was given up is stated:** a signed resume URL that escaped is now sufficient where it
  previously still needed a session, and the approval record still cannot name a person -
  `resume_id: 0`, the same limit the control route already had.
- **A SUSPENDED JOB FROZE THE OLD SUSPEND CONFIG, so the change does not reach the round already
  waiting.** Measured immediately after the redeploy: `f/agents/ship` in git no longer carries
  `user_auth_required`, `serve` had rewritten the deployed flow, and the job suspended at
  `publish_pr` since 22:30 the previous night STILL contained it. A flow definition governs the runs
  that START under it; an in-flight job carries the copy it was created with. So the first round
  after a flow change is the first one the change applies to, and the round in flight has to be
  answered the old way - which for this one means Windmill's own page. The board offering a button
  that would answer "enterprise only feature" is the failure this measurement exists to prevent.

## A transcript that can be served, and the drop that makes the redaction affordable

- **Measured before it was designed**, on 73 logs and 374 MB: the conversation surface of the WHOLE
  history is 450 KB; a gate log is 197,160 lines of which 38 are JSON and none is a conversation;
  and `thinking` blocks are all zero-length, so there was nothing there to decide about. A rendered
  round with full tool inputs is ~400 KB, forty of them ~15 MB.
- **DROP FIRST, REDACT SECOND, and that ordering is the whole economy.** `DOCKER_VOLUME_CACHE`
  appears **3,920 times** in the raw logs and **17 times** in what survives dropping tool results -
  so the strict policy of replacing every `.env` value costs nothing, where over the raw logs it
  would have mangled the output into uselessness.
- **No credential was in any log**, measured across all 73: the only `.env` values present were
  `DOMAIN`, a cache path, a URL, a repo slug and two addresses. So the pass is not repairing a live
  leak; it is what holds the day a phase prints its environment, which is the day nobody is looking.
- **It fails closed.** `load_env()` degrades to `{}` during `render-env.sh`'s write window, and a
  redactor built from an empty environment looks EXACTLY like one that found nothing to redact - so
  an empty env skips the render entirely rather than writing an unredacted transcript.
- **The placeholder names the variable** (`${DOMAIN}`, not `[redacted]`), because every name is
  already public in `.env.sample` and it tells a reader what they are looking at. Longest value
  first, or a short value that is a substring of a longer one corrupts it.
- **`agents.round_detail` measures the output, not the code.** It greps every rendered document for
  every `.env` value and FAILS on a hit, naming the VARIABLE and never the value - `status.json` is
  itself readable by the dashboard, so a check quoting what it found would publish it a second time
  while reporting the first. Proved to fail by planting a real token: it named
  `GITHUB_PR_READ_TOKEN`, and was clean the moment the plant was removed.
- **A log file must not be claimed twice, and the match needs a CEILING.** The first draft had
  neither and both showed a reader SOMEBODY ELSE'S TRANSCRIPT - three dev runs in one round all
  matched the same file, and a run whose own log had aged out of `LOG_RETAIN_SEC` matched the next
  log on that worktree, which belongs to a later round. Confidently wrong is worse than absent.
- **`run.log` is what makes the join possible at all.** The path was in `dispatch.payload`,
  `report.body` and `base_gate.log`, none of them keyed to a run row, and rebuilding the filename
  fails three ways: `start_run` and `phase.start` are MINUTES apart on a cold worktree, the
  verification's row says `verify` while its log says `check`, and a red round writes TWO
  `-verify-check-` logs against ONE run row. `base_gate.log` separates that last pair by identity.
- **`run_ship` took `odoo_task` and never passed it on**, so the last phase of every tracked round
  wrote a row with a null task id while every other phase in the same round had one.
- **The collector now deletes, which nothing in it did before.** A directory contracted as
  "rewritten whole, nothing accumulates" needs a sweep once its filenames come from data rather than
  being fixed - and the `.tmp` files go with it, because `/data/*` is a glob and would serve one
  caught mid-rename.
- **`--print` had to be taught to this source.** Every other source is read-only by nature, so a dry
  run costing nothing was a property rather than a decision; this one writes AND deletes.
- **`phaseClock` read the first globally-running run in the document**, not the row's own, so with
  two rounds in flight every row would have shown one clock. It read correctly only because this
  fleet runs one round at a time - a claim nothing could contradict.

### The comment style this repository is written in is invalid in the file that needed it most
- **An XML comment may not contain two dashes in a row, and BOTH halves of the house style do.**
  The `=====`/`-----` rules that open every file here, and every custom property name that would be
  cited in one - `--brand`, `--bg`, `var(--ok)` - are all `--`. Writing `apps/dashboard/public/favicon.svg`
  in the idiom of its neighbours produced a file no renderer would open.
- **The error names the wrong thing entirely.** librsvg reports `unable to read image data ... error/svg.c/RenderRSVGImage`,
  followed by `no decode delegate for this image format`, which reads as a corrupt file, a missing
  delegate or an unsupported format - three plausible wrong diagnoses, and the actual cause is a
  comment. `python3 -c "import xml.dom.minidom; ..."` says it in one line and is the cheap check.
- The resolution is not to abandon the documentation: the rules are `=` only, and the properties are
  named without their leading pair with one line saying why. **A `git grep` for `--brand` therefore
  does not find the file that hardcodes it**, which is the whole reason `tokens.css` names
  `favicon.svg` explicitly and `favicon.svg` names `tokens.css` back.

### An icon that renders perfectly and ships blurred
- **`magick` rasterises an SVG at its INTRINSIC size and then enlarges it.** `favicon.svg` declares
  32x32, so `magick favicon.svg -resize 512x512` renders 32 pixels and scales them up 16x. It exits
  0, writes a valid PNG of exactly the right dimensions, and the only symptom is that the icon looks
  soft - at a size nobody inspects at 100%. `-density 3072` (96 dpi scaled to 1024) renders at 1024
  first, so every target is a downscale.
- **Two SVG renderers ship in one binary and only one draws this mark.** `magick -list format` shows
  `SVG` bound to RSVG 2.60.0 here; the fallback is MSVG, ImageMagick's own, which does not draw
  `stroke-linecap="round"` faithfully. A host without librsvg produces a different icon from the
  same source, silently.
- The 16-bit sRGB default also tripled every file for an icon that is two flat colours; `-strip
  -depth 8` took the 512 from 39 KB to 15 KB with no visible difference.

### A directory added to an app does not reach its image
- **`apps/dashboard/Dockerfile`'s `COPY` list is exhaustive and enumerates every path**, so adding
  `apps/dashboard/public/` without adding `COPY public/ ./public/` ships an image with no icons in
  it. The build succeeds, `vue-tsc` passes, the container starts, `Notify=healthy` fires, and the
  page is correct in every respect except the one asset it was changed for.
- It is the same shape as the lane's tool-cache seed guard: the local `npm run build` writes the
  files into `dist/` from the working tree and proves nothing about the image. **The check has to be
  made inside the image** - `podman run --rm --entrypoint ls <image> /srv/dist/favicon.svg ...` -
  and the local build passing is not evidence either way.

### A number in one file that only means anything because of a number in another
- **`fitRole`'s 5.9 was the per-character advance of Azeret Mono at 9.5px, hardcoded in
  `src/graph.ts`, and moving the type scale invalidated it silently.** It truncates a network node's
  role to fit a 150px box; at 11px Spline Sans Mono the advance is 6.6, so it kept cutting at the
  OLD character count while each of those characters had grown, and the text ran to within 4px of
  the box. Nothing failed, nothing warned, and the symptom - a label that overflows its box - is the
  exact appearance the function exists to prevent. **The container NAME was never fitted at all**
  and had simply been short enough: `windmill-worker-verify` drew 173px into a 150px box the moment
  `--t-mono-md` went from 11px to 13px.
- Both constants are now named for the token they belong to and both were **measured in the
  browser** rather than derived, because the advance depends on the face as well as the size.
- Same family as the collector metric and fact-key collision: two files that must agree, with
  nothing between them that can say they do not.

### A fixture whose clock moves is a fixture with no stable identity
- **A round's key IS its start time**, so `fixtures/fleet.ts` stamping relative to `Date.now()` on
  every request handed out a different key every second. Every deep link to
  `/agents/rounds/<key>` therefore landed on "this round is not on the board", however fresh the
  link was.
- **Clicking a row always worked**, because the row and the lookup read the same document - so the
  fault could only ever show on a hand-typed URL or a reload, which is the one path a click-through
  review never takes. The anchor is at module load now, the same intent `fixtures/model.ts` records
  for its seeded rng: a dev document that changes under you is one nobody can screenshot twice.

### Three ways a shared class or a shared box was not shared at all
- **`white-space: nowrap` on a chip defeats `table-layout: fixed`.** The recipe's own comment
  promises an over-long cell will clip; it can only do that if something inside the cell can shrink,
  and an inline-flex that refuses to wrap is not that. One long branch name widened the round board
  and gave the whole page a horizontal scrollbar. `ChipLink` wraps its label in a shrinkable span.
- **A page's toolbar text borrowed the class its panel footnotes use.** `CiPage`'s `.note` carries
  `margin-top`, `padding-top` and a `border-top`, so `read only` teleported into the shell header
  with a stray rule above it - correct-looking for a year at 10px, obvious the moment the type grew.
  The two other pages that teleport the same string define `.note` as a plain dim line, so only one
  of the four was wrong and nothing could have told you which.
- **Everything in the shell header was shrinkable, so the wrong half gave way.** 13px type widened
  seven tabs past what 1360 could hold beside the System page's toolbar, and the browser compressed
  the mark and wrapped the OS line rather than the toolbar - a 75px header with a nav tab under it.
  The nav is `flex: none` and the toolbar is the half that clips, because a page's own toolbar is
  the half that may give way.

### The header was the horizontal scrollbar, and touch is where it could not be seen
- **`.left` is `flex: none` at an intrinsic ~583px** - a seven-tab nav of roughly 452px plus the
  113px lockup - so on a 375px screen the document's scroll width was at least **649px before any
  page contributed a pixel**. Every page carried ~275px of bare `--bg` and a scroll axis nobody
  asked for, and the fix was one element rather than seven pages.
- **Touch draws overlay scrollbars, so the overflow was silent on exactly the devices that had
  it.** No affordance, no scrollbar, nothing on screen to say the page continued off the right edge
  until somebody swiped. Which is why `overflow-x: hidden` on `body` was refused: it conceals this
  class of defect rather than removing it, and it breaks `position: sticky` in some engines.
  `fixtures/shoot.mjs` asserts `scrollWidth` against `clientWidth` at three viewports instead.
- **The clip that hid it was also eating the wrong end.** The old header wrapper was
  `justify-content: flex-end` with `overflow: hidden`, and an overflow in a flex-end row accumulates
  on the **start** edge - so the first thing sliced off was the verdict's StatusDot and then the
  front of its sentence. A status pill with no status light is the one rendering that header must
  never produce.
- **The drawer's rung is 900 and it was measured twice.** Seven tabs ~452px, lockup 113, verdict up
  to 229, gutters 66: the header needs **776px** empty. Written at 640 first, and the tablet
  viewport immediately reported 44px of overflow on all nine routes - true all along, invisible
  because the clip above was eating it. A fourth breakpoint at 780 would have existed for one
  element.
- **`#toolbar` had to leave its wrapper to get a row of its own.** Nested, a `flex-basis: 100%`
  sizes the WRAPPER, which put the verdict on a line by itself and left the toolbar indented under
  it - three rows for two things. There is still exactly one `#toolbar`; eight pages teleport into
  it and a second target would be two answers to one question.

### Two folds that got worse as the screen got smaller, and one that never had a floor
- **`SystemPage`'s `.right-column` and `NetworkPage`'s `.side` flip from a column to a ROW** when
  they can no longer sit beside their sibling. Correct at 1200, still in force at 375, where it left
  two panels in ~160px each - one of them holding a 92px fixed track. The rule is not wrong; it has
  no floor.
- `.bottom` folded `1fr 1fr 340px` to `1fr 1fr` and stopped there, permanently two columns.
- **`HomePage` had no breakpoint at all**, and it is the front door - `/` redirects to it. A hard
  300px track for the requests panel beside up to three flexible ones wanted 300 of 347 usable
  pixels, and the poster grid is eight across at every width.

### Three ways a phone lost information rather than losing width
- **A folded cell must sit OUTSIDE any clamped element.** `FindingsPanel`'s `.msg` is a two-line
  `-webkit-line-clamp`, so the check id folded into it spent one of the message's two lines and
  every finding read as a truncated sentence under its own name.
- **`StatePill` was the one chip-shaped element with no `max-width`.** ChipLink and ChipButton both
  cap themselves with a shrinkable label; this one did not, so a long state word could widen a
  fixed-layout table past its container.
- **A column sized by arithmetic ellipsed anyway, and `scrollWidth` agreed it fitted.** `waiting on
  you` needs 111.x px and both integer readings said 111 in a cell offering 111 - the pill is a flex
  item with the default `flex-shrink: 1`, so it had been squeezed to exactly its share and the
  ellipsis fired on the fraction the rounding had thrown away. Guessed twice, then measured.

### A drawer that opened perfectly for a mouse and not at all for a keyboard
- **A function `ref` on a `RouterLink` is handed the COMPONENT INSTANCE, not its element**, so
  `.focus()` on it throws - and it throws inside a watcher, where nothing on the page shows it.
  `shoot.mjs` reports `pageerror`, which is the only reason it was found in the same minute it was
  written. `querySelector` off the panel is the fix.
- `--z-scrim` and `--z-overlay` had been declared in `tokens.css` with the comment "a modal, a
  drawer" and had no consumer at all, so the drawer introduced no new tier.

### `idle` drew the encoding that means "in progress, ratio unknown"
- The Agents header's phase tile rendered a bare `ProgressBar` track and a dash while nothing was
  running. `ProgressBar`'s contract was never wrong - null is a bare track and zero is a
  zero-width fill, deliberately, and that distinction is load-bearing everywhere else - the call
  site was. The bar renders only in flight now, and the line under the reading says WHICH nothing:
  `no phase running` against `no phase has started on this host`.
- The band was also labelled `Fleet` directly under a sub-nav whose other segment is `Fleet`.
- **`/ci`'s lane rack had the identical call site**, found the same day and only because that page
  got the same treatment - not because anything went looking. Fixing one instance of a call-site
  defect is not evidence about the others, and nothing here can enumerate them: `ratio="..."` is a
  correct use of the prop everywhere it appears, so the wrongness is in what the branch around it
  means.

### The fixture gave every round a distinct id and the live board gives them all one
- **The task chip fell back to the WORKTREE ID, which names a lane and not a round.** A worktree is
  reused between changes by design, so ten of the eleven live rounds carried the identical grey chip
  `upskald-ship` at the top of the cell - above the summary that was the only line telling them
  apart. A fallback that is the same on every row is not an identifier. The chip is the tracker task
  or nothing now, and the worktree id is the TITLE's last fallback, where it costs no line.
- **The same string was the `v-for` key and the per-row tooltip id.** Vue does not warn about a
  duplicate key and a list that never reorders renders correctly anyway, so nothing caught it; a
  keyed diff over a list that DOES reorder may reuse the wrong node. The round's document name is
  unique because it carries the start time.
- **Every fixture round has a distinct worktree id and one in ten has no task id. The live board is
  the exact mirror: one worktree, ten rounds, one task id.** So no screenshot review and no
  `shoot.mjs` run at any viewport could ever have shown either of these - the fixture models as an
  edge case the thing that is the rule.

### A class on a component is not a class on the element you meant
- `class="fold3"` on a `ChipLink` lands on the component's ROOT, where its own scoped
  `.chip { display: inline-flex }` is one class more specific than a bare `.fold3` - so the fold
  never hid and the wide board printed the branch twice, once in the meta line and once in the
  Outcome column it had not dropped. A wrapper element is the fix.
- **An EMPTY wrapper is still a flex item and still costs a gap**, which is a 12px hole between two
  visible things on the rows where the round has no branch yet. `display: contents` removes it - and
  only inside the rung, or it outranks the `display: none` that has to win above it.

### A column priced at 48% of the table for one word, and the worst width was a laptop
- **The narrowest the task column ever got was at 1000px, not on a phone.** Six columns carry 814px
  of FIXED width, so a 1000px window left the one flexible column **104px** - about thirteen
  characters - and nothing on the ladder between 1180 and 900 caught it. Cost and Outcome now drop
  at 1180 on a `.p4` tier, which is a tier on an existing rung and not a re-rung of `.p3`: the round
  page's five-column table still gives its flexible column 384px at 920 and needed none of it.
- **Dropping columns at 900 was not enough either.** 168 + 282 + 140 of fixed width left an 834px
  tablet 162px, so Time leaves at that rung too - the narrowest column and the one most often empty,
  since the ETA half is withheld below five samples. Phase stays: the progress bar is the round's
  only picture of itself. The phase sub line truncates at 200px, which is the trade.
- **At 640 the state column was 156px of 328 with about 70px of it empty.** That width was measured
  twice and both readings were right ABOUT THE PILL; neither asked whether the COLUMN was worth its
  width once only two were left. It folds into the task cell now, keeping its left edge, its dot,
  its tone and its link, so the scan down for `waiting on you` is unchanged.
- A header row over one column names nothing, and `TASK` had stopped being true of a cell that now
  holds the state as well.

### Packed-left wrapping is a layout until the row runs out
- **The header's three conditions sit on one line from 1360 down to 760 and break 2 + 1 at 640** -
  intake and quota side by side, worktrees alone underneath. Two unequal columns, three labels that
  no longer align, and no column to read down at the width where reading down matters most. The
  label moves to the left of its value below 640.
- The label column is `max-content` through a `subgrid` with a measured 82px literal behind it -
  `WORKTREES` is 73px at `--t-label`. All three rows share the literal, so they align without
  subgrid too; subgrid is what keeps it true if the type scale moves, which is the failure `fitRole`
  already paid for once.

### The gate that reserved two days of headroom for nobody
- **`config.QUOTA_HOLD_AT = "allowed_warning"` is right and its premise is not always true.** The
  fleet stops while there is headroom so that what is left is left for the human's own sessions -
  and on a weekend nobody is working, that reserves two days of fleet time for nobody. Measured
  2026-08-29: `select` recorded the warning at 11:17Z and every model phase after it was held, with
  the seven-day window not clearing until the 31st.
- **There was no way to say so.** `QUOTA_HOLD_AT` is a bare literal, not read from the environment,
  so no `.env` change reaches it; and `conduct intake --force` bypasses only the intake half - the
  dispatch loop's hold takes no `force`, so a hand-forced round stalls at its first model phase.
- **The row is a STAMP and not `on`**, which is safe by `state.control`'s own rule: `control_flag`
  answers None to a value it does not define, so no existing reader can mistake it for a switch. The
  expiry is DERIVED from the reading's own `resets_at`, so an override cannot outlive the window it
  was granted against and there is nothing to remember to undo.
- **`rejected` still holds, and that floor is the whole argument.** Spending the weekly window
  faster can warn the five-hour one too, which the override covers deliberately; past that the API
  refuses, `observe()` records it, and the fleet stops until that window clears by itself.
- **An unparseable value and a passed stamp both read as "the default is in force".** Failing open
  would be a hold nobody could restore by fixing a row - and `quotaHold` was made to fail on a
  planted presence test before it was trusted.

### A check that would have paged the phone about a fleet that was running
- **`agents.quota_headroom`'s warn arm says "the fleet is holding, which is what it is meant to
  do"**, and `AgentCheckWarning` pages on any `agents.*` warn after 30 minutes. Lifting the hold
  without a fourth arm would have alerted, hourly, with a sentence that was false - about a state
  somebody had deliberately asked for.
- The fourth arm is a **note**, which is silent in Prometheus (`== 2` is warn, a note is 1). Holding
  is not a fault and neither is deliberately not holding, which is `agents.intake`'s own posture.
- **`AgentQuotaRejected`'s inference inverts and its expression must not.** "a rejection means
  something other than the fleet spent it" stops holding under an override - so the description
  points at the check rather than deciding it, and no second clause was added: a rule that went
  silent while somebody was spending the window would go silent in the one state they would most
  want to be told about.
- Two sentences in `docs/observability.md` were **already** false and sat in the paragraphs being
  rewritten: "percentages are the currency" eleven lines from the note that the percentage era
  ended, and the marker described as holding "the two quota percentages".

### The counted sentence moved, in the order its own comment demands
- `marker.KEYS` is asserted against a set lifted from the READERS in the other repository, and its
  comment says a key must be added there LAST. Adding `quota_override_until` failed that test until
  `cget quota_override_until` and `AGENT_STAMPS` existed, which is the whole of what it is for.
- The paired count - "five checks and fourteen series" - lives in `conduct/marker.py` and in
  `docs/agents.md`, and "has been wrong in both copies at once already". Fifteen now: one series,
  no new check id, both halves moved together.
- **`bin/collect-metrics.py`'s `_fleet_control` silently drops any control name it does not route**,
  which is why `restart:*` has never reached the board. A `quota:` row would have been invisible to
  the dashboard with every other layer working.

### A permanent FAIL on a value this repository publishes in git
- **`secrets.rendered_documents` treated every `.env` value of twelve characters or more as a
  credential**, so `AGENTS_REPO_SLUG` failed it for as long as a round document existed - while
  `.env.sample` carries that variable, in this public repository, under a comment reading "NOT A
  SECRET". A FAIL nobody can act on is how a reader learns to skip a section.
- **Redacting it would have been the wrong fix.** The slug is in the approval card's first line and
  in every pull request URL the board renders as a link, so a redaction pass that removed it would
  break the link and hide what the same page shows two panels away.
- **The exemption is DERIVED, not listed**: a value is skipped only when `.env.sample` carries it
  identically, which means it is already on a public remote and there is nothing left to protect.
  Exempting one is then a deliberate act with an obvious meaning, and there is no second list.
- **Proved against a planted corpus before it was trusted**: the slug exempt, a planted
  `ghp_...` token still caught, `DOMAIN` still checked because its sample value is empty, and a
  sample value that is a PREFIX of the real one still caught - the test is equality.

### A stalled download is silent, blocking, and nothing could clear it
- Ten Sex and the City S03 episodes sat at "stalled with no connections" for 225-243 hours, one
  release group, each blocking every alternative release for its episode with "already meets
  cutoff". `bin/search-missing.py` named them nightly and deliberately never acted, because clearing
  one DELETES a partial download - which is right for a timer and left no way to act at all.
- **`trackedDownloadStatus` was `ok` on all ten** while `status` was `warning`. The *arr's own
  judgement did not call them stalled; the download client's message did. A predicate reading only
  the first would have found nothing, which is why `stalled()` takes either.
- **`blocklist=true` is the flag the job does not work without.** A removal alone leaves the same
  dead release as the best candidate, so the next search grabs it again and the queue is stalled by
  morning.
- **Two defects in the first report, both found by running it.** `includeSeries` made the series
  title win the fallback chain, so ten entries printed as ten identical lines; and `%.0f%%` printed
  a download stalled at 99.8% as "100%", which reads as a completed file waiting on import rather
  than a dead swarm one piece short. Those want opposite decisions.
- **A per-app query was added to the tuple and the call site kept its own hardcoded one**, so
  `includeEpisode` was declared and never asked for - the constant was correct in the file it was
  written in and reached nothing.

### The intake check's premise moved the day the fleet could run for two days
- **`agents.intake` warned on "either a very long round or a pass that has stopped"**, and its own
  comment said "both are worth a sentence" - correct while a round was most of an hour. The quota
  override makes continuous running the INTENDED state for the life of a window, so that warn pages
  the phone through `AgentCheckWarning` every thirty minutes about a fleet working exactly as asked.
- **The marker already told them apart and the check was not reading it.** A look is skipped
  *because* something is in flight, so `phase_in_flight` is the cause rather than a second opinion.
  Busy is a note naming the phase; a stale look with nothing running stays the warn, because that
  one is the fleet silently sitting idle.
- **It opens no blind spot**: a phase that never ends is `agents.phase_stuck`'s finding, graded past
  10800s against a scope whose `RuntimeMaxSec` is 5400. Proved by exercising all six arms in
  isolation, including a marker with the key absent, which fails safe to the warn.
- **`phase_in_flight` was only the FIRST of two busy signals, and the same day proved it.** The
  round the gate sends to a person leaves `_intake_idle` refusing work with "a pull request is still
  pending on <worktree>" - and that path returns WITHOUT stamping, because it is busy rather than a
  decision. So the ordinary end of every round the fleet cannot autopublish ages the stamp past an
  hour with no phase running, and the check called it "the intake pass has stopped" while the fleet
  was doing exactly what it was built to do. A suspended step is the same kind of cause as a running
  phase: not a second opinion, the reason the look did not happen.
- **The measurement was hoisted rather than repeated.** `agents.approvals_pending` already asks
  `v2_job_queue` a hundred lines below; asking twice would be two sources for one truth. It is
  measured once above `agents.intake` and graded in both places.
- **A control plane that cannot be read is a NOTE and not the warn.** With windmill-db down the busy
  signal cannot be asked for at all, and a fleet with no control plane already has findings of its
  own - so the arm says the two cannot be told apart from here rather than guessing the worse one.
- **A human gate nobody answers is still found**, by `agents.approvals_pending` at twelve hours on
  that same measurement. This one goes quiet; that one does not.

### A browser under the C locale keeps only the names it could have guessed
- **`conduct verify` exited 2 on every round from 2026-08-24 to 2026-08-29**, always on `e2e-test`
  and always on one assertion in upskald's `file-download.spec.ts`, which uploads a file whose name
  carries an accent and asserts the name survives the round trip. Nothing else in `make check` ever
  failed - ruff, eslint, stylelint, zizmor, shellcheck, vulture, knip, the type checks, the unit
  suites and `verify-site` were clean in all seven logs.
- **It failed on the unmodified BASE too** - four `base_gate` rows, all `e2e-test`, exit 2 - so
  `judge_base` correctly stopped blaming the change. But `judge_autopublish`'s first clause is a
  gate that PASSED, so autopublish was armed on 2026-08-25 and could never once fire: every round
  pushed a branch, asked a person, and paid for the whole suite TWICE on the way, 28m40s of it.
- **The cause was `LANG` unset in `apps/conduct-runner/Dockerfile`**, the only place here where a
  browser ran under the C locale. Chromium cannot then decode an RFC 5987 `filename*` parameter and
  answers its own default, `download`. `apps/github-runner/Dockerfile` sets `LANG=C.UTF-8` and so do
  GitHub's hosted images, which is the whole reason CI was green on the commits the gate refused.
- **A correctly built header is exactly the case that loses.** A client understanding both
  parameters must PREFER `filename*`, so the lossy ASCII `filename` beside it is not a fallback
  Chromium takes - it goes to its own default instead. An ASCII name survives quoted, bare, or with
  spaces in it; a non-ASCII one never does.
- **The string is ambiguous, and that is what cost five days.** `download` is Chromium's last-resort
  default AND the literal fallback upskald's `_content_disposition` emits when a name's ASCII fold
  comes out empty. The log cannot separate "the browser got nothing" from "the api sent nothing",
  and the Playwright trace does not capture download responses.
- **Reading the header off the wire did not settle it either.** `page.request.get` is a Node-side
  client sharing the cookie jar, and it returned a perfect header - both parameters, through Vite's
  proxy - while the browser beside it still lost the name. What settled it was a fourteen-line
  server and one anchor with no application in the picture at all, which reproduced in thirty
  seconds and bisected the header forms in one run.
- **A page-scoped CDP session sees none of it**, because the anchor carries `target="_blank"` and
  the download happens in a popup. `Network.responseReceived` and `Page.downloadWillBegin` both
  stayed silent on a run that downloaded a file.
- **The single-spec reproduction has a trap of its own**: the Download button stays disabled until a
  background job marks the row `verified`, so on a cold worker the spec times out on the CLICK and
  never reaches the assertion. That is a different failure that reads like the same one, and it is
  what a one-spec run gets that the full suite does not.
- **The smoke leg asserts the behaviour and not the variable.** `test -n "$LANG"` would also pass
  the day the value is wrong, the locale is missing, or Chromium changes its mind, so
  `bin/conduct-runner-smoke.sh` drives a real browser over a real header. Proved to FAIL on the
  unfixed image before it was trusted - and its first version failed there for the wrong reason,
  because `bun init` writes `"type": "module"` and a `.js` file is then an ES module with no
  `require`. A check that fails on a good image proves nothing.
- **`/etc/mime.types` is the mirror image and turned out not to matter.** It is absent from
  `node:24-trixie-slim`, present in the runner because the apt layer pulls `media-types`, and
  absent from the Fedora lane - and `mimetypes.guess_extension("text/plain")` is `.txt` in all
  three, so `_rename_to_mime_extension` never diverged. Measured rather than assumed, after being
  written down as a suspect.
- **conduct also started `redis:7-alpine` where upskald had moved to `valkey/valkey:8-alpine`** on
  2026-08-28. It worked, and that is the objection: a gate running against a different datastore
  from the pull request is the same shape as the locale, correct until the day it is not. The alias
  moved with the image, because `podman.run_datastore`'s argument for aliases is that the gate
  addresses these by the bare names the compose file uses.

### The card named a step the flow had not reached, and two of its paths never do
- **A person approved task 1271 and Windmill answered "job 01a0508b is not waiting for anybody".**
  The card went out at 03:41:01 on 2026-08-30 behind a gate that had just passed; the review found
  one blocking finding; the flow completed at 03:46:41 at `retry` with `await_ship`, `conduct_ship`,
  `publish_auto`, `await_human` and `publish_pr` all still `WaitingForPriorSteps`; and the click
  landed at 03:50:09. **It was never answerable, not for one second of its life.**
- **The premise was in the docstring and it was false.** `_note_for_a_person` ran at the instant
  conduct answered `conduct_verify`, arguing "conduct already knows a human gate is next". Five
  modules sit in between and **two of them stop the flow before one**: `retry` on a blocking finding
  with a round left, and `publish_auto` on a met autopublish bar.
- **The second round is not a consequence of the approval.** It started at 03:47:37, two and a half
  minutes BEFORE the click, on the review's finding. The ordering only looked causal from outside.
- **The card also contradicted a decision one second old.** The journal reads `publish: nobody will
  be asked` at 03:41:00 - `report["autopublish"]` was already True - and the approval went out at
  03:41:01. `_note_for_a_person` keyed on `payload["ok"]` and never read `autopublish`. Round 3
  proved the benign direction the same morning: card at 05:43:47, `publish_auto` opened pull request
  272 at 05:56:46, and the person got an approval request and an "opened" notice for one round.
- **`NOTICE_ARMING_SEC = 600` measured the gap and misread what it was.** Its comment covers the
  MOMENT between resuming the gate and suspending on `await_human` - real - and never the case where
  `await_human` does not run at all. Ten minutes of grace for a step that would never exist.
- **One row, three readers, and the board could not have known either.**
  `bin/collect-metrics.py` reads `notice WHERE closed_at IS NULL` and `_fleet_waiting` calls
  `publish_pr` "waiting on a person" from the module id alone; it never asks whether the step
  suspended. So the phone, the board and the approve button were all wrong together, and opening the
  notice from the suspended set fixes all three from one measurement.
- **The card is later now and that is the trade**: after the review and the squash rather than
  before them, 5-20 minutes. It was prompt before, and it was a lie.

### Two signal deaths, graded against each other as gate verdicts
- **`home-server-agents-update.timer` restarted conduct mid-gate** at 04:55:29 (`NRestarts=0`, a
  deliberate stop). conduct logged `stopping: conduct was asked to stop` TWICE and still recorded the
  head gate as `-9` with the target `unit-test-web` parsed off a truncated log, the base gate as
  `-15` with no target, and then compared them: *"head fails on unit-test-web, base on no make target
  named, so the two are not the same failure"* - refused, retryable, one repair round.
- **Both call sites had the answer and both discarded it.** `_interrupted = _await_phase(...)` at two
  places in `dispatch.py`, under the identical comment "a gate that did not complete is a non-zero
  code either way". True, and not sufficient: the code was then parsed, compared, put on a card, used
  to justify a round, and cached.
- **The `-15` was written to `base_gate`** against the current base `c9a9135bc789` and the current
  runner image, TTL seven days. Every later round whose head gate went red would have read "no make
  target named", concluded the failures differed, and spent a repair round on it.
- **The sign is the structural half and the flag does not cover it.** `subprocess` spells a signal
  death `-N` and `make` cannot produce one, so a negative code is never a verdict - including an OOM
  kill and somebody's `kill`, neither of which sets conduct's flag. The flag is the other half: a
  phase ended inside the grace can exit 0 or 1 on its own.
- **Refusing to RECORD one lives in `state.set_base_gate`**, not at the caller. A wrong refusal costs
  one round; a poisoned row costs a round on every red gate for a week.
- **The timer was deliberately left alone.** Raising an `ExecCondition=` on it would cover this
  timer and no other restart; classifying the kill correctly covers a deploy, a reboot and a hand
  `systemctl restart` as well, and routes the round to the one-shot resume that re-runs only the
  gate. The honest limit: a chain that has already spent its resume closes and tells somebody.

### A lease that named another branch, and the re-plan that minted it
- **`--force-with-lease` names a ref AND a sha, and only the sha was chosen.** Round 2 of task 1271
  re-planned, so `_naming` answered a new slug and the push went to
  `agents/fix/1271-numeric-arrow-keys-url-normalize` while `pushed_sha` still held `715ddcfd` -
  round 1's head on `agents/fix/1271-settle-three-field-behaviours`. Leasing a sha on a ref that does
  not exist is `! [rejected] (stale info)`, three attempts, and the verification failed on it.
- **The message names neither branch**, which is why it read as a transport problem.
- **A re-planned round used to mint a second branch every time.** Two branches existed for one task
  and the first was left on GitHub with no pull request. A round keeps the branch it started with
  now, keyed on the report's own `odoo_task` - never parsed out of the name, because the report is
  one row per WORKTREE and the worktree is reused.
- **The same bug was latent at the squash push for a hand run**: with no task the fallback name
  carries the head sha, which the squash has just changed, so the lease named a ref that had never
  existed. All three push sites go through one helper now.
- **A test fake and a fixture both had to be corrected to see it.** `test_verify`'s fake `push`
  returned the bare SUFFIX where the real one returns `branch_name`'s answer, and `test_loop`'s
  report fixture carried `pushed_sha` with no `branch`. Neither mattered while nothing compared the
  two, which is exactly what the defect was.

### A claim conduct could not back up hides the check that would find it
- Four `worktree` rows named directories that no longer existed, so the marker's `worktrees` gauge
  read 7 against 3 real trees. `agents.worktree_orphans` warns when DISK exceeds this claim, so every
  stale row raises the bar it has to clear and masks a real orphan one for one.
- The reaper is **aged**, because the row is written before the directory exists: an unaged sweep
  would forget a worktree in the middle of being built.

### The fleet was down for 68 minutes and nothing anywhere was failed
- **An ordering cycle, and systemd breaks one by DELETING a job.**
  `home-server-conduct-secret.service` carried `After=default.target` alongside
  `Before=home-server-conduct.service`, while conduct is `WantedBy=default.target` - so
  default.target wanted conduct, conduct was after the secret, and the secret was after
  default.target. On the 2026-08-30 boot systemd chose conduct's start job to delete:
  *"Job home-server-conduct.service/start deleted to break ordering cycle"*.
- **Every signal read green.** 29 containers up and healthy, `list-units --failed` empty,
  `Result=success`, `ExecMainStatus=0`. `systemctl --user status` said `inactive (dead)` with
  **`ConditionResult=no`**, which reads as a condition the unit declares - and it declares none.
- **It survived a week because it is only reachable at boot.** The line was committed at 08:00Z on
  2026-08-23; the running boot had begun at 05:08Z that morning, so it never applied. The next boot
  was the Sunday reboot window seven days later, and it fired on its first opportunity.
- **`systemd-analyze verify` is silent on it** - a cycle is a property of the job transaction, not
  of the unit file - so no lint leg could have caught it, and none was added pretending otherwise.
- **The line bought nothing.** `bin/sync-podman-secrets.sh` needs `.env`, which is a FILE, and the
  `podman` binary; it starts no container and talks to no service. `Before=` was the whole of the
  ordering it needed.
- **The reboot that exposed it was working correctly**: `home-server-reboot.service` fired at
  07:08:04 on the hourly Sunday window, applied a staged deployment and came back at 07:09. The
  gate, the escalation and greenboot all did their job; the only thing that did not come back was
  the one unit with the cycle.

### The test suite was a client of the live control plane
- **`python3 -m unittest discover` on the server rewrote all four Windmill flows and answered a
  live suspended step.** `tests/test_serve.py`'s `StoppingTests` called the real
  `serve.serve(cycles=1)` - which reconciles, pushes every flow from git, reconciles again and
  runs a full poll cycle - with none of the three stubs `LoopTests` installs, and unittest runs
  `LoopTests` first, so its `tearDown` had already put the real functions back.
- **It was inert on the workstation for one reason only**: there is no `/var/home-server/.env`
  there. `config.py` calls `_load_dotenv()` at import, so on the server every credential the unit
  has is in `os.environ` before the first test body runs. The suite was never safe; it was
  unconfigured.
- **The cost was a round.** 2026-08-30T10:17:38Z: four `flows/update` POSTs. 10:17:50Z: a `201` on
  `jobs/flow/resume/01a05209`, answering `conduct_dev` out of an empty temporary database with
  *"the dev prompt asks for a plan and none was given"*. The flow completed failed; conduct's real
  answer arrived at 10:17:58 and got `500 parent flow job not found`; task 1262's dev phase, 29m36s
  in, exited 137. Eighteen `/tmp/tmp*/conduct.db` files are stamped `10:17:38Z` and `10:18:00Z`.
- **`reconcile.run` was the worse half and nothing noticed.** It removes worktrees, deletes scratch
  and unlinks logs, all under the REAL `config.WORKTREES`/`SCRATCH`/`LOGS`, and `serve.serve` calls
  it before anything else.
- **`unittest discover -s tests` DOES NOT IMPORT `tests/__init__.py`.** It puts the directory on
  `sys.path` and imports each file as a top-level module. Adding the package and assuming it ran is
  the same shape of mistake: measured with the guard in place and `config.ENV_FILE` still reading
  `/var/home-server/.env` while all 750 tests passed. What installs it is an explicit `import tests`
  in every test file, above its own `conduct` import, enumerated by a test over the directory.
- **The refusal must be a `BaseException`.** `serve.serve` wraps every stage in `except Exception`
  and prints; so do `poll._intake` and half of `reconcile`. An `Exception` would be caught, logged
  and walked past - the guard would fail open and the run would go green.
- Two of the four boundaries DELEGATE when the credential is absent, so "not configured" behaves
  exactly as it always did - `test_odoo.NotConfiguredTests` and `test_notify.PublishTests` both
  depend on it, and an unset token holding while a revoked one fails is a distinction conduct draws
  everywhere.

### A failed verification erased what conduct had pushed
- **`run_verify` builds its report from scratch and saves it in a `finally`**, and `report` is one
  row per WORKTREE, `INSERT OR REPLACE`. `branch`/`pushed_sha`/`odoo_task` are written only on the
  success path past every refusal, so any verification that raised first overwrote the pair
  `push_after_dev` had written minutes before. The memory survived exactly until the case it exists
  for.
- **Task 1264 paid for it twice.** Round 1's dev created
  `agents/docs/1264-prose-sweep-tests-scripts-e2e`; the Sunday reboot killed its verify at 07:08:40;
  the wipe followed. Round 2 re-planned to the same slug, found no task id to match and no branch to
  compare, and pushed **plain** - `! [rejected] (non-fast-forward)`, three attempts, at the end of
  dev and again on the resumed verify. $25.02, no branch, no pull request.
- **`(non-fast-forward)` and `(stale info)` are different sentences.** The first means no `--force`
  was applied at all; the second means a lease named a sha the ref does not hold. Reading which one
  git printed is what separates "the lease was absent" from "the lease was wrong".
- **The pair now lives on the run log**, which is append-only and per execution, so nothing can
  clobber it. `run.branch` had been WRITE-ONLY since it was added - two writers, no reader - so the
  durable copy existed all along and nothing had ever looked at it. `state.last_push` is its first
  reader, and it takes several worktree ids because the verification's row is opened under
  `verify.worktree_id(base_id)`: a lease reading only the parent would miss every round refused
  after its verification pushed.
- **`run_ship` recorded its squash nowhere**, which is the same defect one layer down. It mutates
  the report and RETURNS it as the flow's payload rather than saving it, so the stored copy kept the
  PRE-squash sha for ever while the branch held the squashed one. A later round on the same task
  would have leased a sha the ref no longer held.
- **No test called `run_verify` at all** - one `grep` hit, and it is a comment. Every test that
  established the branch/sha pair did it by calling `save_report` by hand, so nothing exercised what
  the `finally` leaves behind, and `test_the_second_push_leases_on_what_the_first_one_left` ran two
  pushes with no verification between them.

### The board drew a pending approval as "stopped", and the host check was right
- **conduct sets `chain.closed_at` when it reaches the publish path** - its own work IS done -
  while the flow stays suspended on the human gate. `source_fleet` read `flow_job_id` only off an
  OPEN chain, so a closed round matched no notice: `waiting_on`, `link` and `kind` all null, the
  approval summary replaced by the task title, and an OPEN publication reading `published: false`.
  `roundState` then fell through to `{tone: "fail", state: "stopped"}`.
- **Task 1254 sat there for 26 hours in red**, with `boardRow.waiting` also gated on `closed_at`,
  so the one round that could be answered was the one showing no way to answer it.
- **This was true of every approval ever** - 1247's own 11.5-hour wait included. It only became
  visible when one was left long enough to look at.
- **The host layer had it right the whole time.** `agents.approvals_pending` warned - *"1 suspended
  step(s), the oldest for 26h ... at this age it is a human gate nobody saw"* - and `agents.intake`
  named it as the reason the fleet was holding. Two checks agreeing and a dashboard contradicting
  them; no `bin/verify-host.sh` change was needed or made.
- **A round's own dispatch rows CANNOT supply the job id, and the reason is one second.** conduct
  writes the dispatch row about a second before the run row it opens - 12:38:16 against 12:38:17,
  on all six rounds of 2026-08-30 - and a window ends where the next round on the worktree BEGINS,
  measured on the run log. So the last dispatch inside any window belongs to the NEXT round. Taking
  the newest gave every round its neighbour's flow, and the superseded round claimed the live
  approval. `_round_job` is safe only because it takes the FIRST match.
- **`publication.job_id` is the exact answer and was already joined to the right round.** conduct
  opens that row at the verification push and only then can a gate suspend, so every open approval
  notice has one. No window arithmetic, and one measurement rather than a second reading.
- **`waiting_on: "person"` is now independent of `closed_at` and `"conduct"` is not.** A closed
  round conduct owns is history; drawing it as a live step would be the mirror error. `moving` keeps
  its `closed_at` clause for the same reason - it asks whether the MACHINE is working.
- **No fixture had the shape**: all thirteen closed rounds carried `waiting_on: null`, and
  `fixtures/smoke.mjs` had never loaded `roundboard.ts` at all, so `waiting` and `moving` had no
  coverage of any kind.

### The window came back and one reader of three never heard
- **`home_server_agent_quota_status` describes ONE model call**, and the API says in the same breath
  when the window it was answered against comes back. `docs/observability.md` states the rule -
  *"the window either has rolled over or has not, and the API said when"* - which is why the
  staleness arm was removed rather than tuned.
- **The check and the alert both implement it and the dashboard did not.**
  `agents.quota_headroom` clears on `now >= resets_at` and reports *"has since cleared ... the fleet
  is dispatching again"*; `AgentQuotaRejected` fires only while
  `home_server_agent_quota_resets_timestamp_seconds > time()`, so it never pages about a window that
  ended. `health.ts`'s `quotaTone` took the status **alone**.
- **So a reading taken at 13:38Z on 2026-08-30 drew amber all through 2026-08-31**, against a
  marker whose own `resets_at` said 14:00:00Z, on a fleet that had gone back to work. Both halves
  were already on the page - the status in the pill, `quotaResets` in the line under it - and
  nothing put them together.
- **It could not correct itself, either.** The marker's status is rewritten only by the next model
  phase, and the fleet was holding at `REVIEW_CAP`, so nothing was going to run and refresh it.
  A reading that only a phase can update needs its expiry read, not its age.
- **`quotaSub` had the same hole with a worse sentence.** With no override live it falls through to
  the window line, and the page passed `null` for a window that had rolled over - so the caption
  read *"no window recorded"* about a window whose reset time was in the marker, in the store, and
  rendered in the tooltip one line down. An ending is the best news a hold can get; it was being
  reported as an absence of evidence.
- **A rejection clears too, and that arm looks wrong until the other two readers are checked.** The
  refusal was the API's answer inside a window that has since ended. All three now grade it the same
  way, `>=` to the second, matching the battery's `-ge`.
- **The clearing test is optional and its absence claims nothing.** With no reset stamp there is no
  evidence the window ended, so the reading stands - the same posture that makes an absent status
  grey rather than green.
- **The derivation was a four-line computed inside `RoundsPage.vue`**, which `fixtures/smoke.mjs`
  structurally cannot reach, so neither direction of it had ever been asserted. `quotaWindow` is
  pure and out here now, and the composable was loaded by the smoke test for the first time - the
  same blind spot, and the same repair, as `roundboard.ts` the day before.

### A stopped round had no way back, and four things stood between it and one

Recorded 2026-09-07, with the board's filter, the step rail and the three renderers.

- **`roundControls` returned an empty list for every closed round**, so the one row a person most
  wants to act on was the one with nothing to press. The argument for it was sound as far as it
  went - holding a finished round stops nothing, and `_control_restart` refused one outright
  because `chain_get` returns only an open row - but the consequence was that recovery meant moving
  the task in Odoo by hand and running `conduct ship --task N --resume` over ssh. Five tasks needed
  exactly that after one bad day.
- **A CONTROL TARGET NAMES A LANE AND NOT A ROUND.** `chain` is `INSERT OR REPLACE` on
  `worktree_id` and the worktree is reused, so it holds one row against eleven rounds - and every
  control action aimed at a worktree reaches whichever change ran there last. `restart`, `resume`
  and the two cancels now carry `odoo_task` and refuse when it disagrees, which is `chain_open`'s
  own discriminator re-asked: *"a round belongs to a task, and a different task is a different
  round"*. The board's half is `latest_on_worktree`, so nine dead rounds on one lane are offered
  nothing rather than nine buttons that all answer with a paragraph.
- **A RESUME CANNOT GO THROUGH `chain_open`.** `chain_finished` reads `chain_get`, which is
  open-rounds-only, and `chain_open` is `INSERT OR REPLACE` - so re-opening a closed round through
  it returns `done` and `head` as NULL, `_may_skip` skips nothing, and the "resume" is a full round
  at full price wearing the wrong name. `state.chain_reopen` clears `closed_at` while keeping
  `attempts`, `done`, `head` and `resumed_at`; the last of those matters because a round that has
  already spent its one automatic resume must not get it back by being resumed by hand.
- **THE BOARD MEASURED conduct's RESTART FLOOR AGAINST THE WRONG CLOCK, and could not have
  measured it against the right one.** `src/control.ts` compared `round.started_at` against
  `restart_floor_sec`; conduct debounces on the `restart:<worktree>` control row. So a round
  started three hours ago and restarted sixty seconds ago offered an **enabled** chip that conduct
  then refused. The row reached no reader at all - `_fleet_control` dropped it under a comment
  saying *"nothing on the board draws it"* - so this was the board answering a different question
  rather than getting this one wrong. `control.stamps` carries it now.
- **`cancel` REFUSING A CLOSED ROUND WAS TRUE OF THE FLOW AND FALSE OF EVERYTHING ELSE.** A round
  that stopped on its own leaves a worktree on disk, a task parked where intake cannot reach it and
  possibly a pull request; somebody deciding not to retry has exactly that to do. The flow cancel
  and the chain close are guarded on the round still being open and the payload names what it
  actually did, rather than a second verb differing only in which steps it skipped.
- **THE WORKTREE IS ONLY REMOVED WHEN NOTHING IS RUNNING ON IT.** Removing a tree under a live
  container is the hazard `reconcile`'s first step exists for, and `abandon_runs` would mark a run
  `killed` while its container is still writing. A live lease means the tree is left alone and the
  payload SAYS so - the round is closed and the flow cancelled either way, so the phase finishes
  into nothing and the reconciler reclaims it.
- **`odoo.move` MAY STILL NOT WRITE `Pending`, AND `odoo.requeue` MAY.** The refusal is deliberate
  and stays asserted in `tests/test_odoo.py`; what changed is that a person pressing
  `cancel+requeue` can say it. Three bounds, all structural: one caller, never the poll loop or the
  reconciler or a phase, and `TERMINAL` still refuses to come back out of Review.
- **CLOSING A PULL REQUEST HAPPENS IN WINDMILL, BECAUSE conduct HOLDS NO CREDENTIAL THAT CAN.**
  A deploy key has no REST surface at all, which is what makes *"conduct cannot publish on its
  own"* structural. `f/agents/control` gained a `close_pr` module reading
  `results.conduct_control`, so the widest thing the dashboard's control token can now do is close
  the pull request of a round it is allowed to cancel - conduct resolves the number from its own
  `publication` row, and the browser sends only an action, a lane, a task id and a note.

### Four ways a round's own page said less than the host had recorded

- **`report.card` is markdown and was rendered in a `<pre>`** - around 7,500 bytes of headings,
  bullets and links shown as source, in the one panel on that page whose whole job is to be read.
  `src/markdown.ts` returns a token tree rather than an HTML string, so there is **no `v-html` on a
  path model output takes**: `marked` would need a sanitiser beside it and would still be one
  mistake away from executing whatever a phase wrote. The link filter is an **allowlist** of `http`
  and `https`, not a `javascript:` denylist, and a refused scheme keeps its text.
- **`report.verdict` is a JSON string and was shown as one**, under a heading promising an account
  of the run. `conduct/card.py` already renders it and `src/verdict.ts` mirrors that rather than
  inventing a second reading - three outcomes, none of them silent: absent gets a sentence, an
  answer outside the schema is kept **verbatim** because the pinned CLI can retract structured
  output, and a key this bundle has never heard of is drawn under its own name because the schemas
  move in another repository. `types.ts`'s *"do not parse it"* forbids branching FLEET STATE on it,
  which nothing here does.
- **A transcript was a `kind` label and its payload as itself.** The prompt, the phase's prose, a
  tool call's JSON and a refused permission all sat in one ladder - `Read
  {"file_path":"bin/lint-repo.sh","offset":40}`. Every shape is read now, an `Edit` shows a
  five-line diff with what it did not show counted beside it, and the refusal names the tool and
  the reason: it is the fleet's own record of a boundary holding, which is why it already had the
  one colour on that page.
- **The `result` event was fetched and drawn nowhere at all.** It is the CLI's own scalars, and
  `subtype` is the only thing that tells a phase which hit `--max-budget-usd` from a broken
  `make install`.

### A filter that hid everything, and the rule it should have read off the function beside it

- **The first cut of the board's filter emptied the live board.** It called every closed state but
  `stopped` finished, which hides the one thing a person is meant to act on: `in review` is a pull
  request open on GitHub waiting for somebody. Measured on the live host the day it shipped - **19
  rounds, of which the only one on the current lane was in review** - so the page drew an empty
  table and offered `show 19 finished` over a fleet with two pull requests outstanding.
- **`isSettled` HAD THE RULE ALL ALONG and it is one function away**: closed AND `pr_state ===
  "merged"`, with its own comment saying hiding requires POSITIVE EVIDENCE. `unknown` means GitHub
  could not be asked, so a round nobody could confirm stays - which is why `published` and
  `not published` belong on the board too. Neither is a claim that the work landed.
- **Two exceptions, and neither contradicts it.** A superseded round's work is on the board under
  the round that carried it; a stopped round that is not its lane's current one is history no
  control can address, because conduct keeps one row per worktree.
- **The fixture could not have caught it and the screenshot could not either.** Every fixture round
  had a distinct worktree and a spread of states, so the default view was never empty there. What
  the live host has is nineteen rounds on one lane - the same shape that hid the duplicate `v-for`
  key - so the assertion that shipped with the fix is that the default view is NOT empty on a fleet
  with unmerged work.

### The rail drew five steps for a change that takes six

- **conduct runs five phases and a change is not finished when the fifth ends.** The fifth produces
  a pull request; what settles the change is somebody merging it, so `done 5/5` was the reading
  given both to a round still sitting on a branch and to one that had landed.
- **The step is added in `roundSteps` and never in the collector.** `FleetRound.phases` is conduct's
  own declared sequence, and writing `merge` into it would be the document claiming the fleet runs a
  phase no `conduct_*` handler exists for. Presentation over a fact belongs beside the board.
- **It is done only on positive evidence**, the same rule the filter reads: `pr_state` `unknown`
  draws it as not-yet rather than as landed, and a round that will never merge leaves it hollow.
- **The word is dropped once conduct's five are behind it.** `r.phase` is then the last phase that
  RAN, so `ship 5/6` reads as a ship phase in flight. `awaiting merge` is the obvious replacement
  and is worse: it is a claim, and it is false on every round that was declined, timed out or
  stopped after publishing. The fraction stands alone and the state pill says which nothing it is.
- **`roundProgress` went with it.** The step rail replaced the bar at both call sites, so a 0..1
  ratio was left computed on every row and drawn nowhere - the shape this document already names
  three times in the collector.

### A class on a component lands on its root, and so does the component's own

- **`class="rail"` on `<PhaseSteps>` matched PhaseSteps' OWN scoped `.rail`** - the rule for its
  `<ol>` - because the root element carries both components' scope attributes. The component's root
  became a flex container, its label and its rail sat side by side, and the rail collapsed to 142px
  of a 620px panel. Nothing warned; it renders as a design decision rather than as a fault.
- **This is the mirror of the case already recorded**, where a fold class on a component lost to
  the component's own more-specific rule. Same mechanism, opposite direction, and neither is
  visible in a diff.
- **`base.css` resets `list-style: none` on every `ul` and `ol`**, correctly - every other list in
  the application is a rack or a strip - so a card's bullets and a verdict's concerns rendered as an
  unexplained indent until the two renderers asked for the marker back.
- **Equal columns are not equal segments.** A step rail drawn as N equal shares puts the first node
  at the LEFT of its share and the second at the RIGHT of the next, so the first gap is nearly two
  shares wide. The first step takes only its node's width and the segments after it divide the
  rest; its label then has to leave the flow, or `plan` renders as `p.`.

### A class with no floor, and the button that filled it

- **`pr closed` was `unmerged`: on the board, offering nothing, for ever.** `_control_cancel` ends
  by PATCHing the pull request shut, so from the day the board grew a cancel button - 2026-09-07 -
  every round anybody cancelled joined a class that could only grow. Fixed the next day, and the
  change that created it is the change that made a round actionable at all.
- **`closed` IS AN ANSWER AND `unknown` IS THE ABSENCE OF ONE.** `merged` and `closed` both finish a
  round because GitHub was asked and something came back; `in review` and `unknown` are the two open
  questions. That is `isSettled`'s own positive-evidence rule, which had stopped one state short.
- **`not published` DELIBERATELY DID NOT JOIN THEM.** It has two causes and `roundState` cannot tell
  them apart: declining is a decision, but conduct's seven-day `HUMAN_TIMEOUT` is a miss nobody
  chose - and once the round closes, `agents.approvals_pending` stops warning and the phone stops
  reminding, so the row is the last visible trace of an approval that went unanswered.
- **No fixture had ever carried `pr_state: "closed"`.** The state was in `roundState` from the
  beginning and nothing had ever rendered it, so the class it belonged in was never a decision
  anybody made. Same family as every other blind spot here: the case with no fixture is the case
  nobody chose.
- **The two rounds reading `published` were real pull requests all along** - task 1266 -> #252 and
  task 1222 -> #250, both closed 2026-08-25 - with `publication.pr_url` NULL only because those
  columns arrived on 2026-08-28. Each branch is the head ref of exactly one pull request, so the
  backfill had one answer and no judgement in it.
- **The collector's own comment named the wrong one.** `FLEET_PR_RECORDED_FROM` cited
  `avanserv/upskald#249` as one of the two pre-cutover rows; #249's head ref is
  `agents/upskald-ship-53bc429883a7`, which has **no publication row at all** - the table starts
  after it. A worked example is only worth writing down if somebody checks it.
- **The backfill makes them RESOLVABLE, not hidden.** `_fleet_pull_requests` fails open, so a lapsed
  `GITHUB_PR_READ_TOKEN` returns both to `unknown` and puts them back on the board as `published`.
  That is the argument for repairing the data rather than special-casing the filter. **That second
  sentence stopped being true on 2026-09-10**, when the collector learned to remember an answer: a
  lapsed token now leaves both rows exactly where they were. The argument it was making is
  unaffected - the data was still the right thing to repair - and the entry at the end of this file
  is why. Neither round was resolvable in practice either way: both sat past the cap.

### The fleet stopped for seven days and the reason was bookkeeping

- **`review_count()` counts the Odoo `Review` STAGE, and a merged pull request does not leave it** -
  `odoo.py` says so in its own docstring, because the fleet moves a task to Review and never past
  it. So `REVIEW_CAP = 3` held the whole fleet from 2026-08-30 to 2026-09-07 on three tasks, one of
  which (1271) had merged as #272 on 2026-09-01.
- **Every signal was correct and none of them said this.** `agents.intake` reported the hold and its
  reason verbatim, the marker was fresh, no unit failed. Nothing anywhere correlates "in Review"
  with "its pull request landed", so a stale slot and a real one read identically.

### The fleet page named the wrong repository, and the number was right either way

- **`/agents/fleet`'s `checkout` tile was captioned `/var/home-server against git` and the metric
  under it measures `/var/agents`.** `home_server_agents_checkout_dirty` is written by
  `agents.checkout_drift`, whose own comment in `bin/verify-host.sh` says what the caption did not:
  *"The checkout section above says all of this about /var/home-server; this is the same failure one
  directory over, and nothing else looks at it."* So a dirty conduct checkout read on the dashboard
  as this repository's own deployment having drifted - the more alarming of the two, and the one a
  person would act on first.
- **No fixture could ever have caught it.** The count is correct whichever tree it came from; only
  the sentence beside it was wrong, and a screenshot of `clean` is indistinguishable either way. It
  was found by verifying the ten check ids against the battery while rebuilding the page, not by
  anything looking at it.
- **Two of the ids that reading suggested do not exist.** `agents.mirror_age` and
  `agents.checkout_clean` are both plausible and both absent - the real ones are
  `agents.mirror_fresh` and `agents.checkout_drift`. An id that does not resolve renders grey and
  *"not measured"* silently and for ever, so `fixtures/smoke.mjs` now reads `bin/verify-host.sh` and
  asserts every id the page keys on is one the battery actually emits. Proved to fail on both of
  the wrong ones before it was trusted.
- **The containment tone was hand-rolled beside it and mapped `fail` to amber.** `checkTone()` in
  `src/health.ts` already existed and is right. The `agents` section has never carried a `fail`, so
  the one finding on that page which pages a phone would have drawn as a warning and no fixture
  could have shown it; the assertion plants one.
- **THE SAME TERNARY WAS ON `/ci` THE WHOLE TIME, AND THAT IS THE PAGE THE PAGER POINTS AT.** Fixed
  in both places on 2026-09-07, hours apart, and the second one only because that page got the same
  treatment: this entry recorded the defect and not the search. `CiContainmentLost` names
  `ci.slice_limits`, `ci.runner_isolation` and
  `ci.fleet_root_label`, and `ci.lane_headroom` and `ci.runtime_dir` both reach `bad`, so `fail` was
  reachable on the copy nobody re-read. The `ci` section's charter is warn-or-note, so no fixture
  could carry one there either; `fixtures/smoke.mjs` builds a `fail` by hand and was proved to fail
  on the old ternary in exactly two states, `fail` and `note`.

### A reducer hid a defect in the thing it reduced, for as long as it existed
- **The fixture ramp fell off a cliff at the right-hand edge of every window.** `dayRamp` computes
  `daysAgo` against a `now` frozen when the table is built and cached, while the page keeps asking
  for a range ending later than that - so every sample past it read `daysAgo = -1`, took a different
  day's factor, and drew the fleet's run counter dropping from 7 to 3 for no reason. `src/uptime.ts`
  documents the identical clamp, in the same words, for the same reason, one file over.
- **It was invisible for as long as the only consumer reduced it with `max`.** A fourteen-bar strip
  took each UTC day's peak, so a low tail inside today's bucket lost to the day's maximum and the
  bar was right anyway. Nothing was wrong with the reducer; drawing the raw series over a window is
  what exposed the input. A reducer is not a check on its own input, and the more forgiving it is
  the longer it will carry a broken one.
- **Two readings of one series disagreed on screen throughout.** The headline reads it through an
  instant query and the lane through a range, so `3 phase runs today` sat above a lane whose own
  reading said 7. Nothing in this repository compares two consumers of one metric, and a screenshot
  review had passed over it once already.

### The battery renamed a fact, said which reader wanted it, and the fixture hid that nobody listened
- **`SystemPage.vue` read `host.fact("staged_version")` and the host stopped emitting it.**
  `bin/verify-host.sh:386-390` writes `next_version`, and the comment at the rename names the
  consumer: *"the old name was only ever right for half of the states it was read in. A consumer
  keying on staged_version wants this."* Read from the live host on 2026-09-07: `next_version`
  `44.20260817.3.2`, `staged_version` `null`. So the amber chip whose whole job is to say an OS
  update is waiting had never once rendered on the machine it describes.
- **THE FIXTURE IS THE OTHER HALF OF THE BUG AND IS WHY IT LASTED.** `fixtures/model.ts` emitted
  `staged_version`, because it was written from the page rather than from the battery - so the chip
  appeared in every `shoot.mjs` capture ever taken. **A fixture derived from its consumer cannot
  contradict the consumer**, which makes it evidence about the drawing and none at all about the
  data. The same shape as the `/agents/fleet` checkout caption: the number was right either way.
- The fix is the assertion, not the key. `fixtures/smoke.mjs` now checks every fact key the page
  reads against the ids `bin/verify-host.sh` actually emits, the way `PRECONDITION_IDS` and
  `HOST_IDS` are checked - and it **failed the moment it was written**, on exactly that key, which
  is the only proof of a drift check anybody needs. Exactly one key in the whole application drifted.
- **The backup keys are minted by concatenation**, `fact "backup_$key"` inside `check_backup_age`,
  so a grep for a literal `fact <name>` finds none of the four. That is the trap `bin/lint-repo.sh`
  leg 9 already paid for - a lint that greps for a literal cannot see a name built by concatenation -
  and the answer is the same: match the prefix from the call that mints it.

### Absence read as health in one function and as a failure in the next, four lines apart
- **`fsTone` returned `"ok"` for a ratio that is not a number**, so a mount whose
  `node_filesystem_size_bytes` or `_avail_bytes` did not come back drew a **teal** bar at a NaN
  width: an unreadable filesystem as a healthy empty one. `tokens.css` states the rule in capitals -
  *"GREY IS NEVER GREEN: no health check defined, no history, a check that did not run"* - and this
  was the case it names.
- **`smartLine` drew the same absence RED.** `healthy: health.get(device) === 1` collapsed "this
  drive reports itself unhealthy" into "no `home_server_disk_health_ok` series came back", so a
  drive enumerated by `home_server_disk_info` and missing from it fired the first branch: *"SMART
  reports the drive as failing"*, at the loudest tone on the page. Reachable - smartctl can name a
  model without returning a verdict. `healthy` is `boolean | null` now.
- **`backupTone` sat between them in the same file and had the right answer all along**, returning
  `off`. Three functions, one question, two wrong answers, none of them reachable by any test:
  `/system` was the last page with every decision still a computed in a `.vue` file.
- **No fixture carried either state**, which is why neither was ever on screen. Both exist now: one
  drive with no health series and one mount with no `avail`.

### The same hardcoded hue, one page over, the day after it was fixed
- **`LANES` carried `tone: "warn"` as a literal on both pressure lanes**, so IO and CPU pressure were
  drawn amber at every value including zero, and their readings were coloured with them. That is
  `LANE_TONES = ["ok","warn","fail"]` on `/ci`, fixed in `7c75382` the previous day, and the entry
  recording that one already says why this survived: **fixing one instance of a call-site defect is
  not evidence about the others.** Neither search was made.
- Pressure is graded from the value now. **A saturated encoder is not a fault and a stalled CPU is**,
  which is why the GPU lane grades differently from the two beside it: two NVENC sessions pinning the
  block at 100% is this host doing exactly the job it exists for.
- **Four `SYSTEM.*` queries had no consumer at all** - `load1`, `diskMediaErrors`, `memoryUsedRatio`,
  `bootTime` - the same finding the `/ci` pass made. Two were real gaps: `load1` catches what
  `cpuBusy` cannot, since a host stalled on IO has every core idle waiting, and the SMART fallback
  said *"no reallocated or pending sectors"* on an NVMe without ever reading the counter that matters
  there. The other two were a second spelling of a number already drawn and were deleted.

### A measured column width is inert the moment its header is hidden
- **With `thead` hidden at 640 the width source is the first BODY row**, and `table-layout: fixed`
  then splits the remainder evenly - measured at 390: `[30, 99, 99, 99]` on a table whose columns had
  just been tuned to 116 and 88. `/ci` had restated the rail's width on the cell and nothing else's,
  so the trap was half-known and the other half was still live.
- **On a phone the pressure rack lost its Reading column entirely**, which is the whole point of that
  band: `160px 1fr 128px` is a 320px floor, panned from 900 at a 620px `min-width`, so the readings
  were off screen at 390. `docs/dashboard.md` had already named it as one of four racks owed a `.tbl`.
- **Three tables do not fit in one 1360px band.** The band rule's answer is to give one its own band,
  not to squeeze all three; and the GPU table was a metric-per-row grid with a column per card, which
  is a table drawn sideways. The record is a card. Reading it the other way is what made `Jellyfin
  sessions` a row spanning columns it has nothing to do with.
- The `@media (max-width: 1280px)` block was an invented fourth rung on a three-rung ladder, and
  `.right-column` inside it is the fold with no floor already recorded here: a column that became a
  ROW when it could no longer sit beside the cards, and stayed one at 375.

### Four charts on one window, one cursor, and four different axes
- Every axis parameter was a literal per call site - heights 104/104/88/88, tick counts 5/4/3/3 - so
  `10:58` under the CPU chart was above nothing at all on the memory chart beside it, and the two
  rows of the 2x2 were different depths. `/ci` draws the identical band at one height with no tick
  override and reads even because of it. The overrides are deletions, not additions.
- **`Band.stretch` cannot equalise across rows**: it is `align-items`, so it is row-scoped, and it
  grows the box without redistributing. Its own docblock sets the test - "a few tens of pixels, not a
  few hundred" - and it was hiding about 70px, which is the failure that sentence describes. It is
  correct again once the heights match.

### A CSS rule that was right for the number it was written against
- **`.x-tick:nth-child(even)` promised it "leaves first and last - the two that anchor the axis - in
  place".** True only for an ODD count: with four ticks it hides the 2nd and the 4th, and the 4th IS
  the last. The memory chart on /system and the lane axis on /agents/fleet both passed 4 and lost
  their right-hand anchor **on a phone and nowhere else**. `:not(.last)` restores the claim for every
  count and the class was already on the element.

### The axis was printed on the page background, at every width, for as long as it existed
- **`Y_GUTTER` was 46px under a comment claiming "a label like `14.2 GB` still fits".** Measured:
  `14.2 GB` is 49px and `16.0 MB/s` is 63. The disk chart's axis sat 23px outside its gutter and 6px
  past the panel's own left edge on a DESKTOP, 18px past it on a phone; even `12 GB` spilled 7px at
  the phone rung. The gutter is sized from the widest string any format can produce - `99.9 GB/s`,
  63px, because `fmt.bytes` drops its decimal at 100 - and is 70/66.
- It cannot be `auto` and it cannot be per-chart: the lanes of the shared timeline must share one
  x-mapping. The CPU chart pays 42px of empty gutter for the disk chart's label; that is the trade,
  and it was simply sized wrong. **Coarsening the axis to save width was not available**: the axis,
  the readout and the legend deliberately share ONE `format`, so the hover value would have gone with
  it.

### Three deliberate decisions composing into an unreadable axis
- `symmetricExtent` gives every mirrored tick a twin, `tickLabel` strips the sign, and the zero tick
  was filtered out because "the zero rule labels itself, so a `0` in the gutter is a third thing
  saying the same one". **A rule is not a label**: the gutter read `4.0 MB/s` above and `4.0 MB/s`
  below with no anchor between them, on an axis whose whole claim is that it runs two ways. The label
  is kept and the duplicate RULE is suppressed instead, which is what that sentence was about.
- **A stack's gridlines were painted over.** Rules are emitted before the bands at 5% white, under
  four fills at 0.42/0.3/0.2/0.12, so the memory chart drew four y labels pointing at nothing while
  the CPU chart beside it was fine - a line cannot cover a hairline the way a fill does.

### A round number is the numeric spelling of a fixture that cannot contradict its consumer
- **A fixed ceiling that no tick lands on had no label**, and its data was welded to that unnamed
  edge. `niceTicks` never emits above the extent and a fixed `yMax` is never padded, both deliberate.
  MemTotal here is 15.46 GiB, the ladder resolves to 4 GiB, so the gutter said 0/4/8/12. CPU escapes
  it only because 1.0 sits on the ladder.
- **The fixture's `MEM_TOTAL` was `16 * GB`, which lands exactly on that ladder**, so the ceiling was
  always the top label and the defect could not appear in any capture at any width. A machine "with
  16 GB" reports 16208128 kB. Same family as `staged_version` one commit earlier, in a different
  type. `ceilingTick` went to `charts.ts` rather than the SFC and `/ci` gained the fix for free - its
  lane-disk chart now names the `20.0 GB` budget its own aside always claimed.

### A shared cursor that only a keyboard could strand
- `useCrosshair` is module-level and the ONLY thing that clears it is `pointerleave` on a plot, so a
  mouse user can never strand it: reaching the sub-nav moves the pointer off the chart on the way. A
  keyboard user does not. Without an `onUnmounted` clear, focus the sibling segment, press Enter and
  come back, and every value slot on the view reports an instant nobody chose.
- Measured both ways, and only reachable at all because `/system` is three routes now. Same family as
  the drawer that opened perfectly for a mouse and not at all for a keyboard.

### The file that records every boot was rewritten by one of its writers on every boot
- **`40-home-server.sh`'s `record()` wrote a fresh `boot-state` preserving `red_boot_at` and nothing
  else**, so all twelve other keys were destroyed on every boot. It was not a whitelist anybody chose:
  the comment above it named `red_boot_at`, argued correctly that this run has nothing to say about
  it, and never asked what else was in the file. `host/greenboot/README.md` documented six keys while
  the code carried thirteen, which is why nothing looked wrong.
- **TWO CHECKS HAD BEEN DEAD SINCE THE FILE EXISTED, both reading green.** `reboot.last_applied`
  reads `unattended_reboot_at`, written by `bin/reboot-when-staged.sh` seconds before
  `systemctl reboot`; greenboot runs on the way back up, BEFORE the hourly battery, so the key was
  always gone by the time anything read it. Measured 2026-09-07: the check said *"the reboot window
  has not applied a deployment yet"* eight days after the window applied one, and the journal has the
  `rebooting into 44.20260802.3.1` line to prove it. The comment at that check calls the marker
  "finally earning its keep"; it never had.
- **`red_boot_csum` never survived the one boot it exists for.** `50-record-red-boot.sh` writes it to
  say WHICH deployment was rejected, and the rollback boot's `record()` dropped it while keeping
  `red_boot_at` - which is exactly the "a marker with no checksum" case `bin/reboot-when-staged.sh`
  treats as holding EVERY deployment for ever. The identity added on 2026-08-18 to stop that hold
  becoming permanent survived zero boots, and restored the permanent hold it was written to remove.
- **The contract is now stated in the file the writers share**: `grep -vE` the keys you own, then
  append them - the idiom `50-record-red-boot.sh` was already using one file over. A writer that
  rewrites the whole file has to know every other writer's keys, and none of these three can: the
  three refusal-counter pairs were added to this file long after `record()` was written.
- Proved both directions before it was trusted: a planted file with five foreign keys keeps all five
  and gets the four owned ones replaced rather than duplicated, and a green boot after a red one now
  leaves `red_boot_csum` in place.

### A check that counted deployments and called the count cover
- **`greenboot.armed` said "a failed check reverts the deployment" whenever `depl_count >= 2`**,
  which includes `[staged, booted]` - the shape this host is in for six days of every week, and one
  that has exactly ONE `/boot` entry. A staged deployment writes no entry until `ostree-finalize-staged`
  runs at shutdown, so there was nothing for GRUB to fall back to and the check reported that there
  was. Wrong in the reassuring direction, on the one check whose job is to say whether the safety net
  is there.
- **The number that matters is `/boot` ENTRIES, not deployments**:
  `[.deployments[] | select(.staged | not)] | length`. Checked against the filesystem on 2026-09-08
  rather than against the JSON alone - `depl_count` 2, `boot_entries` 1,
  `ls /boot/loader/entries` 1, `ls /boot/ostree` 1.
- **The one-entry state is a NOTE now, not a WARN, and that is only defensible because the branch
  above it was fixed first.** It is not actionable: the next boot that can go bad is a boot into a
  NEW deployment, and at that moment the booted one is the fallback - the cover arrives with the risk
  it covers. What is left over is a red boot on an UNCHANGED deployment, which a rollback cannot fix
  and which greenboot stops itself on rather than looping. A permanent WARN for that is a rollout
  looking like a fault.

### The unattended reboot had no "after", and that was the whole deadlock
- **`bin/reboot-host.sh` ends in `rpm-ostree cleanup -r` and `bin/reboot-when-staged.sh` cannot**,
  because it reboots and the process that would take that step dies with the machine. So every
  ATTENDED reboot left one `/boot` slot spent and every UNATTENDED one left two. The next image then
  staged into a partition with no room to finalize it, the Sunday window refused - correctly, since
  ostree would have refused at shutdown for want of 152.3 MB - and a person ran two commands by hand.
  Every week since the host was built. **From 2026-09-06 to 2026-09-08 it refused all five attempts
  of the window with six Critical nss/nspr advisories and a new kernel waiting**, and
  `deploy.boot_free` was the only failing check in a battery of 135.
- **`bin/reclaim-boot-slot.sh` is that missing step, on a timer.** Five minutes after a boot and every
  thirty after, `df` before any D-Bus call, and a refusal in every shape it cannot name. The steady
  state it produces is one slot spent from the reclaim until the next deployment boots, which is what
  an attended reboot has always left behind.
- **`ostree admin undeploy` on the rollback index does NOT preserve a staged deployment.** Tried on
  2026-09-08 precisely because it would have collapsed the destructive repair arm into the harmless
  one: `deployment count change: -2`, three deployments to one. So the "-2" recorded above is a
  property of `write_deployments` - any of them, on a sysroot with a staged deployment - and not a
  quirk of `cleanup -r`. There is no single-slot spelling of this.
- **Re-staging is 21.9 seconds, not a re-pull.** `sudo rpm-ostree upgrade` after the cleanup resolved
  entirely from the local ostree repo. The bandwidth argument for rate-limiting the repair arm is
  therefore wrong; the mtime argument is the real one, because each re-stage rewrites
  `/run/ostree/staged-deployment` and that is the clock `staged_age_d` reads.
- **The re-staged deployment gets a DIFFERENT layered commit checksum for the same image**:
  `5858c3b7b9d0` became `84120b9db526` for one digest `f7b6e02b1a5b`. Anything keyed on identity here
  must key on the container digest, never on `.checksum`.
- **An ostree ref on the outgoing commit survives both the drop and the prune**, so what is given up
  is the `/boot` entry and not the deployment: after the undeploy and the `upgrade` that followed it,
  `ostree ls -R` still read the pinned tree including the 133 MB initramfs. **What is NOT measured is
  whether `ostree admin deploy` on that ref yields a bootable deployment with a correct
  container-native origin**, so `deploy.boot_reclaim` names the ref and claims nothing more.
- **There is exactly ONE container image ref and it is keyed by TAG, not digest** -
  `ostree/container/image/docker_3A__2F__2F_ghcr_2E_io/ublue-os/ucore_3A_stable-nvidia-lts` - and it
  is overwritten on every pull. So "keep the previous image's ref alive" is not a thing that exists;
  the commit ref above is the only pin available.
- **`df` was under-reporting `/boot` by 19.2 MiB to every gate on this host at once.** Avail is
  `f_bavail`, which excludes ext4's 5% root reserve for root TOO - and ostree runs as root - so
  `BOOT_MIN_MB` in both reboot scripts, the literal in `verify-host.sh` and the reclaim's own floor
  were all reading one number too low. `tune2fs -m 0` on 2026-09-08 took the margin over the
  145.3 MiB ostree needs from 26 MiB to 45. It is host state Ignition cannot reapply, so
  `deploy.boot_reserve` reads it back rather than assuming it.
- **A boot slot cannot be parked on another disk, and the reason is not disk space.** ostree writes to
  exactly one bootfs, named by the `boot=UUID=` karg; the BLS entries point into
  `/boot/ostree/<bootcsum>/` and libostree has no second-bootfs concept. Pointing GRUB at the media
  volume would mean assembling LVM and reading XFS off a spindle to find a fallback that exists for
  the moments when things are already wrong - worse than no fallback, because it looks like one. And
  `sda1` is a single PV holding one full-size XFS LV, so there is nothing to carve either.
- **Two more alternatives, rejected on the record so they are not re-proposed.** A client-side
  host-only initramfs (`rpm-ostree initramfs --enable`) would work - 127 MiB down to perhaps 20-40,
  and three slots would fit - but the initramfs stops being the artifact ublue signed while
  `deploy.image_signed` and `deploy.image_policy` both keep passing, because they measure the ref and
  the policy: a SILENT weakening of the property those two exist to hold. And `p3` is ext4 and could
  be moved left into a shrunk ESP for about 95 MiB, which needs rescue media on a box with no console,
  rewrites the EFI entry `bootupd` manages, and is undone by one initramfs growth.
- **libostree's own automatic early prune is the backstop and is deliberately not relied on.** The
  machinery is present - the `bootfs is sufficient for calculated new size` line is that code path and
  `no-early-prune` is an opt-OUT - but it has never had a chance to run here, because both reboot
  paths refuse before finalization is attempted. It prunes at shutdown, so the machine would boot the
  new deployment with no fallback at all: the same trade as the reclaim, one boot later and one boot
  less recoverable. No check asserts it, because an assertion that an unset environment variable is
  still unset is a check that can only ever pass.

### The board blinked one step through four of them, and the field it read was never a phase
- **`chain.phase` is the flow's `phase` ARGUMENT and not the phase in flight.** `chain_open` writes it
  once at the planning step and nothing updates it; `poll._intake_start` passes `"ship"`, and poll.py
  states the rule beside the generic handler - *"the flow's `phase` field says what the WORK is -
  `ship` - and a planning step that read this field would run a second dev phase with a planning
  prompt"*. The collector preferred it over the run log for every open round, so the rail's pulsing
  node sat on `ship` from the first minute of a round through plan, dev, verify and review, the
  phase clock read `ship 14m` off the review's own run row, and the ETA priced the ship phase while
  the gate was running. **It reads as a phase because it SPELLS one**: had the argument been
  `upskald` the board would have said `no phase` and somebody would have looked in 2026-08.
- **A run row is opened at the START of a phase, so counting one as finished drew the phase in flight
  as done.** `state.start_run` inserts with `result NULL` and `finish_run` is the only writer of that
  column, which is conduct's own in-flight predicate and one this file already states twice for the
  failure counts. The consequence is three readers at once: `PhaseSteps` filled the node, so the `at`
  state that component exists for was UNREACHABLE; `phaseLabel` counted it in the numerator; and
  `_fleet_eta`'s `if name == phase` branch - written to subtract the running phase's own elapsed time
  - could never fire, so a round that had just started planning was priced at the four phases after
  the plan. **A killed run is still done and deliberately**: `abandon_runs` closes it as `killed`,
  which is not NULL, and those are the steps a stopped round got through - what the red rail says.
- **`_fleet_phase_started` asked for the folded worktree**, so the one phase that claims a worktree of
  its own could never be found: `_fleet_parent` has already turned `<id>-verify` back into `<id>` by
  the time it is called. The gate's elapsed time was therefore absent from every ETA. The browser's
  `phaseClock` carries this exact clause and says why; the collector's half had never had it.
- **The fixture was RIGHT and that is why nothing caught any of it.** `fixtures/fleet.ts` states the
  contract correctly - `phase: "dev"` with `done: ["plan"]`, `phase: "plan"` with `done: []` - and
  smoke.mjs asserts `phaseLabel` against it down to the string `plan 0/6`. So the three readers were
  tested, the producer was not, and the two disagreed for as long as they both existed. This is the
  mirror of the `staged_version` entry: there a fixture derived from its consumer could not
  contradict it, here a fixture INDEPENDENT of its producer was never compared with one.
- **`bin/lint-repo.sh` leg 10 is that comparison, and it is the collector's only unit test.** It
  builds a round mid-gate in an in-memory database and asserts what the fixture asserts; the static
  half greps for `chain["phase"]` by name, because reaching that line needs `source_fleet` and eight
  tables of fixture. All three halves were made to FAIL before they were trusted. Measured against
  the live database: 24 rounds derived, one row changed, and the 23 closed ones byte-identical.

### The counter was drawn against a ceiling from a different universe
- **`FLEET_MAX_ATTEMPTS` bounds a CHAIN and the collector was counting a TASK's whole history.**
  `chain_open` selects on `closed_at IS NULL`, so a task re-picked after its chain closed - a stopped
  round, a failed flow, a publication - starts again at 1. `_fleet_derive_rounds` numbered a task's
  rounds 1, 2, 3... in the order they appear in its 400-row window. Task 1264 was picked three
  separate times - two chains on 2026-08-30 that died on a killed gate, one on 2026-09-07 that ran
  three rounds - so conduct numbered them `1 | 1 | 1,2,3` and the board drew **"attempt 5 of 3"** on
  the round that shipped. Neither number was wrong on its own; they were answers to different
  questions printed either side of the word "of".
- **The number was already in the database and nothing had to be added to conduct.** `_plan_step`
  takes it from `chain_open` and returns it in the plan step's payload; `dispatch_answer` writes that
  onto the `conduct_plan` row of `dispatch`. It is keyed per FLOW JOB, so unlike `chain.attempts` the
  next round does not overwrite it - the same property that makes `_round_card` prefer the dispatch
  copy of the approval card over `report.body`.
- **TWO JOINS, AND THE FIRST IS EXACT.** That same payload carries the plan phase's `log` path and
  `run.log` is the same string, so where both exist the round and its dispatch match by identity with
  no arithmetic at all. `run.log` is a MIGRATION rather than an original column - 14 of the 24 rounds
  on the live host have it - and the rest fall through to the timestamp join.
- **The timestamp join is safe by CONSTRUCTION, not by the measured second.** `poll._conduct_steps`
  commits the dispatch row before it calls the handler that reaches `state.start_run`, so a dispatch
  can never be later than its run whatever `prepare_worktree` costs that day. The measured 0-1s gap
  is a consequence, not the guarantee - and writing it down as the reason would have invited the next
  reader to think a slow `git fetch` breaks the fix. Handlers also run INLINE, one at a time, so no
  second lane can interleave a dispatch into a lane's window.
- **`skipped` IS THE DISCRIMINATOR, NOT THE ORDERING.** A repair and a resume both write a
  `conduct_plan` dispatch carrying a synthesised attempt and neither runs a planning phase, so
  neither starts a round and either is a plausible wrong answer for the round after it. Measured over
  the whole history: 30 `conduct_plan` rows, 6 skipped, and the remaining 24 pairing one-to-one AND
  IN ORDER with the 24 `plan` run rows - though 3 of those 24 predate the key and still read None, so
  the PAIRING is one-to-one and the NUMBERING is not.
- **The floor is the previous RUN on the lane and not the previous ROUND.** A round can be preceded
  on its own lane by phases belonging to the one before it, and three ordinary things leave a plan
  run with no dispatch of its own: a hand `conduct run --phase plan`, a payload older than the key,
  and `reconcile` calling `dispatch_forget` on a row nobody answered - which is what the reboot
  window does to a phase deliberately. Without the tighter floor each of those silently inherits a
  stranger's number, which is the class of lie the whole change removes.
- **ONE EDGE IS LEFT OPEN AND THE DOCSTRING SAYS SO.** The oldest group on a lane has no previous run
  inside the window to be floored by, so a missing dispatch there can still reach a round that aged
  out. It is one round per lane per window, the exact join closes it for everything since `run.log`
  shipped, and no honest bound exists for the rest - a time window would be the magic constant this
  derivation exists to avoid.
- **A GAP IN THE NUMBERS IS NOW INFORMATION.** A repair costs an attempt and is no row on this board,
  so task 1254 reads attempt 1 then attempt 3. Kept deliberately: conduct's own count can never
  disagree with the ceiling it is drawn against, and labelling the repair would be a second claim.
  `_round_events`' docstring says *"nothing in conduct's schema records that an attempt was a repair"*
  and that is **no longer true** - the skipped dispatch rows are exactly that record, for anyone who
  wants the label later. The open round is the exception and needs nothing: `source_fleet` still
  takes the live `chain.attempts`, which counts repairs.
- **The fixture stated the contract the producer violated, for the second time in two days.**
  `fixtures/fleet.ts` gives four single-round tasks `attempts: 2`, which counting can never produce
  and conduct's numbering produces routinely - and one round `attempts: 0`, which no derivation can
  produce at all and which survived because the line renders only above one. The docstring of
  `_fleet_derive_rounds` had also said the number was "conduct's own definition" the whole time.
- **The 1601 pair is NOT the illegal shape it looks like.** Two rounds of one task on two lanes are
  two chains, so a bare count gives each of them 1 - and the fixture asserts `[1, 2]`. It is right,
  because the OPEN one reads the live `chain.attempts` rather than a plan dispatch, and that counter
  includes a repair. Talked myself out of "fixing" it; the comments now say which half comes from
  where.
- **`FLEET_MAX_ATTEMPTS`' own comment asked for the check that would have caught its half**: it
  stayed at 2 after conduct moved to 3, nothing failed, and the comment says *"a second copy of a
  fact is a thing to check when the first one moves"*. `bin/lint-repo.sh` now greps conduct's
  `config.py` and compares. A grep that finds neither name is a FAIL and not a pass, because either
  name having moved is the drift it exists to catch; it skips only when the agents checkout is
  absent. Five prose copies of "attempt N of 2" had drifted the same way and are now "of 3".
- **`_fleet_derive_rounds` is the first thing to make the board depend on a second table**, so a
  missing `dispatch` guards with `_fleet_has` - which answers empty for an absent TABLE as well as an
  absent column. Without it a raise reaches `source_fleet`, which turns any sqlite error into "the
  database is unreadable" and blanks every row: the 2026-08-28 failure the optional-column list
  already exists to stop.
- Six mutated copies of the collector prove the six guards independently, each made to FAIL before it
  was trusted: the old counting loop returns `[1,2,3,4,5]`; dropping the log join takes a decoy
  dispatch; dropping the table guard raises; dropping the worktree fold stops matching; ignoring
  `skipped` reads a repair's number for a hand run; and dropping the floor reads the previous round's.
  Measured against the live database: 25 rounds, 11 rows changed, and `attempts` the only key
  that moved.

### The page that answers "is anything down" could not draw a service that was down
- **`podman ps` LISTS RUNNING CONTAINERS, so every series the Services rack was built from exists
  only for a container that is up.** `home_server_container_running` is 1 for all 28 rows on this
  host and can be nothing else; `containerTone`'s `stopped` branch was unreachable in production; and
  a service that stopped did not turn red on the rack, it **vanished** from it. The rack was at its
  emptiest at the exact moment it mattered most. Same family as the Caddy outage two hundred entries
  up, from the other side: *a dependency failure is `inactive`, not `failed`, and a container that
  never started is absent rather than unhealthy.*
- **`source_units` had known since it was written and no page had ever read it.** It enumerates the
  QUADLET GENERATOR DIRECTORY rather than podman, in its own words because *"deriving the unit list
  from running containers would make this source blindest at the moment it matters most"*. The rack
  is `home_server_unit_state{kind=~"container|pod"}` now, with a container joined ONTO a unit. The
  `kind` selector belongs in the query and not the page: the fourteen `.build` and `.network` units
  rest INACTIVE when all is well, so a rack that drew them would report fourteen healthy networks as
  fourteen dead services.
- **The RESTARTS column read the one counter on this host that cannot be non-zero.** podman's field
  is reset when a quadlet recreates the container, which is every restart - it read 0 through all
  6,224 of Pocket ID's. systemd's `NRestarts` survives because the unit outlives its containers. The
  memory rule carried the same dead clause: `ratio >= 0.98 && (thrashing || restarts > 0)` was
  reading podman's number, so that arm had never once fired. podman's count is kept, stated only when
  the two DISAGREE, because that is the one thing it can say the other cannot.
- **`pod {{ row.pod }}` was dead code and `docs/dashboard.md` had said so without anyone acting.**
  This podman fills `Pod` with an id and leaves `PodName` empty, so `home_server_container_info{pod}`
  is `""` for every container on the host - perfect in the fixtures, absent on the server. Pod
  membership comes from `topology.ts` now, and `svc.topologyFor()` resolves the pod's infra container
  through its UNIT: podman names it `<pod>-infra` while topology declares the node as the pod,
  because `bin/lint-repo.sh` compares that file against `PodName=` in `stacks/`.
- **The fixture could not have contradicted any of it.** It gave all three torrent-pod members
  `torrent-pod.service` where the host gives each its own `.container` quadlet, and it had never
  carried a stopped service at all - which is exactly why nothing could see that the page had no way
  to draw one. `duckdns` is absent from `CONTAINERS` and present in `UNITS` at `state: 4` now.
  `containers.units_active` fails beside it while `containers.failed_units` PASSES, which is the
  finding and not a contradiction.
- **Two CSS ordering defects, and a screenshot showed neither.** `base.css` owns a global `.dim`
  meaning STALE, so a scoped `.dim { color: var(--fg-5) }` does not replace it, it ADDS to it: the
  rows with no health check rendered at 42% opacity under a saturation filter, which is this
  application's one claim that a reading is out of date. And the tone classes sat ABOVE the table
  rules at equal specificity, so `.num` beat `.warnish` - nine restarts printed in the body colour -
  and `.areading` beat `.bad`, so Prowlarr's two errors read as an ordinary sentence beside a red
  rail. The rail was right and the value was not.
- **`home_server_arr_health_issues` and `home_server_arr_queue_errors` had no consumer anywhere.** An
  *arr with a dead indexer is healthy by every container-level signal - active unit, passing probe -
  and the fault exists only in its own `/health`. The down indexers are NAMED now rather than
  counted: `13 of 15` was the whole of what the page could say and which two is the only part anybody
  can act on.

### The drawing of the segmentation asserted in words what nothing measured
- **`10 bridges, all isolate=true` was static text compiled into the bundle**, and no check on this
  host read `isolate` on a stack segment at all - `agents.runner_isolation` and `ci.runner_isolation`
  both read the option, and both only on the ephemeral `net-conduct-*` / `net-ci-*` networks. A
  hand-edited network with isolation removed passed every check in this repository, underneath a page
  saying in words that it could not happen.
- **The collector already had all three answers in hand and threw them away.** `podman ps
  --format json` carries `Ports` and `Networks` and is called twice; `podman network ls --format json`
  carries `options`, `subnets` and `driver` and is called once, with everything but the subnet map
  discarded. Three new metric families at ZERO new subprocess cost.
- **Membership inferred from `rate(...[5m])` is blind to a restart.** A rate needs two samples, so a
  container that came back inside the window returned no series and dropped silently out of its own
  segment; a failed subnet join looked identical to a real detachment.
- **`isolate` reads EMPTY, never `false`**, when the option is absent - and podman's own default
  bridge is genuinely in that state. Only a segment `stacks/` declares may be graded on it, or the
  check fires on every host for ever, and on `net-ci-*` every time CI runs.
- **A stopped container drew grey, one day after the identical fix on `/services`.**
  `container_running` is absent rather than 0, so `containerTone`'s `!running` branch was unreachable
  from the page whose whole subject is reachability. Third instance of "fixing one call-site instance
  is not evidence about the others".
- **The `torrent` box was dead on the host and healthy in dev**: the graph joined on `topology.ts`'s
  node name and the metric carries podman's `torrent-infra`. The fixture built its pairs the same way,
  so it could not contradict the consumer. The bridge is DERIVED - a node is a pod if anything
  declares it as its pod - because a hardcoded pair breaks silently on the second pod.
- **The traffic animation had never run once.** The component set `animation-duration` inline and
  `tokens.css` defined `@keyframes flow`, and NOTHING set `animation-name` - the only `.flow` selector
  in the application was inside `prefers-reduced-motion`, turning it off. The staleness gate, the dash
  period argument and three paragraphs of design reasoning all drove nothing. Unfindable by
  screenshot by construction: the magnitude tick is drawn in both motion modes precisely so a still
  works, so a still of a live drawing and a dead one are identical.
- Two more that only appeared once it was on screen: the headline counted five over a table of seven
  because the lead and the list were two derivations of one question, and a segment copied its
  member's sentence so one finding printed twice, a line apart.

### The rule that cried wolf carried the argument against crying wolf in its own docblock

Found 2026-09-08, one day after the Services page was rebuilt, by being asked why almost every
service on the rack read **memory starved**. Nothing on the host was.

- **`memoryTone` ended `if (thrashing) return "warn"`, where thrashing was `refault > 0`.** A floor
  of zero on a rate, so the test was *"did this cgroup fault back one single page in five minutes"*.
  `serviceRows` then escalated the row's tone and rewrote its state word, and `memoryIssue` printed
  *"this one is starved rather than merely holding cache"* beside a byte count saying the opposite.
  Measured: a mean of **9 of 27 containers** escalated at any instant over six hours, peaking at
  **25 of 27**, while the worst working set on the host was **58%** of its watermark, the worst in
  six hours **91%**, and there had been **zero OOM kills and zero `max` events host-wide**.
  tdarr-node-01 was drawn starved at **0.0037 pages per second** - one page every four and a half
  minutes.
- **The nineteen lines above it argue against exactly this.** *"A container at its MemoryHigh is not
  news, and colouring it amber is the single most likely way this page would cry wolf."* The
  docblock is right, the `ratio >= 0.98` arm it was written for is right, and the line underneath
  both of them threw the argument away. The `fail` arm could not fire at all here - it needs a ratio
  the host has never reached - so **every amber row came from the one clause with no ratio term in
  it.**
- **`workingset_refault_file` is not a starvation signal and the docblock on the query said it was.**
  It counts a file page re-read after eviction at ANY time, global reclaim included, so on a 15.8 GB
  host serving a 7.3 TB library it is ordinary file I/O: **eight of the nine containers it selected
  in one sample had a pgscan rate of zero**, having reclaimed nothing themselves. Jellyfin refaults
  1.14 pages/s with lifetime `pgsteal` tracking `pgscan` to 98% - the container CLAUDE.md spends a
  section explaining is fine.
- **And it is BLIND to the one memory incident this host has actually had**, which is what makes it
  wrong rather than merely noisy. A cgroup pinned by tmpfs refaults **no** file pages - those pages
  are charged to it and, with no swap, are never reclaimed, so there is no file cache left to evict.
  That is the shape recorded three sections above, where *"`memory.events max` and `oom_kill` both
  stayed 0 for the whole run - `MemoryHigh` throttles, it does not kill - so no unit failed, no
  container went unhealthy, no check fired and no alert reached the phone."* No floor on refault
  would have caught it.
- **The arbiter was already published, named as such, and read by nothing.**
  `bin/collect-metrics.py` emits `container_pressure_memory_{waiting,stalled}_seconds_total` under
  the words *"The arbiter: real starvation shows here, and a cgroup merely holding cache does not"*,
  for all 28 containers, since the collector existed. `docs/known-state.md` names four signals for
  real starvation - a large `anon`, `pgsteal` falling short of `pgscan`, a climbing
  `workingset_refault_file`, **and nonzero pressure**. The rule implemented one of the four.
- **The floors are the fleet's own thirty days, and the check was run in both directions.**
  Per-container maxima of `rate(...waiting...[5m])` over 30 days: qbittorrent 0.0122, bazarr 0.0103,
  flaresolverr 0.0023, jellyfin 0.0015, tdarr-node-01 0.0007. So `STALL_WARN` 0.05 is four times the
  worst reading this host has ever taken and `STALL_FAIL` 0.10 is eight, both far below the tens of
  percent real thrash produces. **The new expression selected nothing at every ten-minute sample
  across the whole thirty-day window**, where the one it replaces was selecting nine at that moment.
- **`some` and `full` are two signals, not one scaled.** They diverged in **1,707** of the 30-day
  samples, by up to **2,837x** - and they coincide at the 30-day peak only because qbittorrent's
  runnable set is effectively one task, which is a property of that container and not of the metric.
  `full` carries the fail arm and needs no corroboration; `some` carries the warn arm.
- **Absence was being read as health, and would have gone on being.** `memoryHigh` is a gauge and
  the two PSI series are rates, so a container in its first minute has a ceiling and no reading -
  and under the old rule an absent refault made `thrashing` false and returned `ok`. It answers
  `off` now, which `serviceRows` still refuses to let grey the row, so the memory sub-line is the
  only surface it has: `memorySubline()` says *"stall not read"* there rather than drawing the
  hard-limit ratio - 98px of the caption's 108, measured, where "stall not measured" is 126 and
  wrapped, costing that one row 14px of height.
- **The fixture could not contradict its consumer, twice over.** `fixtures/prometheus.ts` hardcoded
  the refault series to `840` for bazarr and **`0` for the other twenty-six**, so in dev exactly one
  row went amber and the rule looked correct - and `fixtures/smoke.mjs` **restated the identical
  literal independently**, so the two files whose job is to check each other agreed by being the same
  sentence typed twice. Both read off the model now.
- **`MEM_HIGH` had drifted from `stacks/` under a docblock claiming it matched**: bazarr 512 MiB
  against 1536M, prowlarr 512 MiB against 1G, qbittorrent 1 GiB against 2G, and twelve more taking a
  256 MiB default while their units declare 64M to 1G. Harmless only while `ratio >= 0.98` was dead
  code. **Correcting it exposed a second fiction**: every fixture row carried a flat 64 MiB working
  set, which put ntfy-alertmanager at a ratio of exactly **1.000** against its real 64M ceiling. Its
  actual working set is 6.4 MiB. A fixture whose every row sits at its limit cannot exercise a rule
  about limits, and both tables are the host's measured values now.
- **Nothing paged on real container memory trouble either.** `apps/prometheus/rules/home-server.yml`
  had `AgentSliceOOM` and `CiSliceOOM` and nothing per-container, so an OOM kill inside a service
  notified nobody unless the survivor also failed its probe. `ContainerOOMKilled` and
  `ContainerMemoryStarved` are new, and the second shares its expression and its floor with the page
  deliberately - two surfaces reading one measurement and drawing it differently is a failure this
  application has already paid for.

### The band that was the page, and the click that had nowhere left to land
- **Height forced these two splits, not length.** `NetworkPage` 803 lines and `ServicesPage` 957,
  both well under the 1,476-1,553 that forced Agents and System - but `NetworkGraph` was taller than
  the other four bands together and the rack taller than the other three, so each page's own subject
  pushed its readings below the fold. Five views now, and four of the seven tabs are sections.
- **`/network` and `/services` must be REDIRECTS**, because `SubNav` matches `router-link-active`
  and not the exact class - deliberately, so `/agents/rounds/<key>` keeps Rounds lit. A segment
  pointing at `/network` is a prefix of `/network/map` and would stay lit on it.
- **Splitting the drawing from its tables changes what a click MEANS.** It filtered them in place;
  it navigates now, to `/network/overview?focus=<node>#segments`. The map holds no focus of its own
  - a filter with nothing on screen to filter is a control that does nothing.
- **A hash scrolls nothing until a router is asked.** vue-router had no `scrollBehavior` here, so
  the handoff would have landed at the top of a page whose filtered table is two bands down, at
  every width and with no error. It returns `undefined` for a hash-less navigation, which is the
  default the other six pages already had.
- **A split is the pressure that mints a second reading of one series.** `ServicesPage`'s docblock
  already named that defect - "Needs attention" is a FILTER over the array the rack draws - so
  putting the two on different views made the poll a composable rather than two copies.
  `activity: false` is what keeps /services/health at sixteen instants and no range, and is why the
  `WindowPicker` teleports from the rack view alone.
- `/network` went the other way on purpose: the map and the Segments table are `segmentRows(...)`
  drawn two ways, so both views share the whole poll.
- **A band may not repeat its own tab**, and the split created two at once - `Services` under a
  Services segment and `Applications` under an Applications one. `Every service` and `What they
  report`. Third and fourth instances of the Fleet-under-Fleet correction.
- **Three of the five views have no lead and that is the decision.** The drawing, the rack and the
  applications table each ARE the reading; a headline would be a second one. `/agents/rounds/:key`
  had already established a sibling view may have none, so no new lead function was written and
  `network.ts` and `services.ts` did not change at all - which is what makes every existing
  `smoke.mjs` assertion the regression test for the move.
- `fixtures/shoot.mjs`'s `routes` array is the only enumeration of routes in this repository, and
  its comment named `/system` alone. Baseline 43 problems, all the one expected poster 404; after,
  52 - three new routes times three viewports of the same 404, and nothing else.

### A major version arrived through `:latest` and only the callers broke
- **Jellyfin auto-updated 10.11 -> 12.0.0 overnight on 2026-09-09** and 12 REMOVED both shorthands:
  `X-Emby-Token:` and `?api_key=` answer **401**, and `Authorization: MediaBrowser Token=<key>` is
  what is left. Every response SHAPE is unchanged - `/Sessions`, `/Items/Counts`,
  `/System/Configuration{,/encoding}` and the `/Items?...` list all re-read under 12.0.0 - so this
  was auth only, which is the reason the fix was small and the reason nothing looked like a schema
  break. The four hwaccel switches survived the upgrade.
- **The rollback could not have caught it**: the container started healthy and stayed healthy, so
  `Notify=healthy` had nothing to act on. What broke was five call sites in this repository. The tag
  is deliberately still `:latest`.
- **THE ESCAPING THAT LOOKS RIGHT IS THE ONE THAT BREAKS IT.** `api_get` builds a `curl -K` config
  whose values are already double-quoted, so a quoted token embeds quotes in that value - and
  curl's config parser does NOT unescape `\"` the way a shell does. Read off the wire with `curl -v`:
  raw inner quotes send `Token="KEY"` and work by luck, `\"` sends `Token=\` and **401s, truncated**,
  unquoted sends `Token=KEY` and works. Unquoted is the only spelling with no quote character in it,
  so it is the only one safe through the config file, the wget fallback, the heredoc in
  `bin/jellyfin-watching.sh` and argv in `bin/promote-transcoded.py` at once.
- **Two of the three collector sources did not raise, so two thirds of it was invisible.**
  `source_jellyfin` and `source_catalogue` guard every read with `if isinstance(...)`, which is
  right for a legitimately absent field and wrong for a refusal: the series simply stopped existing
  while `home_server_collector_source_up` stayed 1. Same shape as the `vpn_info` absence
  `CollectorClientUnavailable` was written for. `source_torrent` had the right shape all along.
- `source_catalogue` raises at the END, not where the refusal is found: half of it walks the disk
  and needs no Jellyfin, and failing early would blank a Library page for an upstream neither half
  talks to.
- **The two gates behaved exactly as designed and that was the whole cost.**
  `bin/jellyfin-watching.sh` exits 2, so `reboot-when-staged.sh` refuses ("unknown is not idle") and
  `update-when-idle.sh` allows ("a gate that cannot answer must not become a gate that never
  opens"). One would have starved the Sunday window indefinitely; the other let the nightly update
  run without checking for a live stream. `promote-transcoded.py` printed `library scan requested`
  whatever happened, so promoted files stopped reaching Jellyfin and the job reported success.

### An omitted sample is not an old one, and it silenced the alert written for it
- **`home_server_collector_last_success_timestamp_seconds` was OMITTED on any failure**, not held.
  So one failing source of twenty-two made the series vanish, and the dashboard's
  `freshness()` read the absence as `missing` and said **"the metrics collector has never
  reported"** about a collector that had run two seconds earlier and written 1,876 series.
- **`MetricsCollectorStale` could not fire AT ALL**, because `time() - <absent>` is an empty vector
  rather than a large number. The one rule watching for a broken collector went silent exactly when
  it broke. Same family as `ContainerRestartLoop` reading a counter that resets on every restart.
- **`write_marker` had it right the whole time** - it carries `last_ok_at` forward - which is why
  `bin/verify-host.sh`'s `metrics.collector_fresh` reported a correct 3827s age while the dashboard
  claimed never. One truth, two readers, and only one of them carried it.
- **CARRY-FORWARD ALONE WOULD HAVE BEEN DECORATIVE.** The slow tier runs one tick in ten and
  `jellyfin`, `catalogue` and `torrent` are all slow, so on the nine ticks a broken slow source is
  SKIPPED it is not in `failed`, the stamp is set to `now`, and the series sawtooths back to fresh -
  no `for:` window could ever hold. The verdict is sticky now: a source that did not run keeps the
  one it had, which is exactly what the slow `.prom` does on disk. Self-limiting on `SOURCES`, so a
  deleted source cannot degrade the fleet for ever.
- **The writes had to move above the timestamp.** `write`/`write_slow` were appended to `failed`
  AFTER it was computed, so a slow-tier write failure could never affect it - which is how a
  non-ASCII city (below) left the fast file and the dashboard looking perfectly healthy while
  `write_marker` recorded a failure and the battery warned. The same two readers, disagreeing in the
  opposite direction.
- **`--print` wrote the marker**, sitting outside the `if to_stdout:` branch - so the by-hand
  debugging path stamped a success into the file `bin/verify-host.sh` reads. A diagnostic must not
  be able to answer the check.
- **`home_server_collector_source_up` had existed since the collector did and had NO CONSUMER** - no
  rule, no check - which is why a source failing every 30 seconds for two hours produced no
  notification of any kind. `CollectorSourceFailing` is the rule; 15m because a slow source's
  verdict only refreshes every five minutes.
- **`MetricsCollectorStale` now reads a clock the collector does not own.**
  `node_textfile_mtime_seconds` is dated by node-exporter from outside, because a thing cannot grade
  its own liveness - and once the stamp carries forward, `last_success` would have paged `critical`
  for one broken source under a description saying every series was frozen. `MetricsCollectorDegraded`
  is that case, at `warning`, and its `and on(instance)` is required rather than stylistic: the two
  metrics carry different label sets, so a bare `and` matches nothing.

### A guard that was right about the byte and wrong about the reason
- `write_textfile` refuses a whole file on any non-ASCII byte, and it should - titles must never
  reach a label. But gluetun answered `Zurich` with an umlaut, and the guard fired **278 times in
  three days**, dropping ~40 unrelated slow-tier series (disks, SMART) each time and reporting it as
  "a title has reached a label". A city is not a title.
- **Folded at the call site, NOT in `Metrics.add()`.** Folding every label value everywhere would
  launder `Amelie` through the exact guard that exists to catch it. Only the three `vpn_info` labels
  are folded, and they are place and company names from a VPN exit list.

### The banner had two states for a thing with five
- `degraded` and `frozen` were one state, and the collapsed version reported the wrong one: the
  detail line claimed filesystems, GPU, disks and the check mirror were all frozen when they were
  current to the second. Five now, each sentence true only in its own case, and `frozen` outranks
  `degraded` because both clauses are true and only the first is useful.
- **`if up ... else` meant "everything that is not up is the timestamp"**, written when the pulse
  named exactly two metrics. Adding a third would have assigned `source_up` values to `collectorAt`,
  making the freshness of the whole page whatever the last source in the response happened to be.
- **`PULSE_QUERY` was a private const in the store with a hand-copied twin in the fixture**, so it
  was outside `ALL_QUERIES` and `uncovered()` could not cover it - and an empty pulse response reads
  as zero scrape targets and a collector that has never reported, which is indistinguishable from
  the fault the query exists to detect. It is catalogued now, and `uncovered()` is a smoke assertion
  rather than a dev-server warning printed once into a log nobody reads.
- **No fixture carries `degraded` deliberately** - a permanent warning strip on every screenshot is
  worse - so `collectorState` is a pure function in `src/health.ts` that `smoke.mjs` drives through
  all five, rather than a computed in the store that nothing without a browser can reach.

### The two pages that never got the pass, and the pixel a pill ellipsed on
- `/home` and `/library` were the last content pages with no `Band`, no headline and no `.tbl`;
  Library used **none of the four primitives** and had not one media query in 285 lines of CSS. Both
  stay flat: the splits were forced by height at 803-1,553 lines and these are 361 and 576.
- **`c-state` at 118px ellipsed `downloading` on ONE pixel.** Measured with the column widened out
  of the way, the nine pills run 46-102px and the cell carries 24px of padding, so 118 offered 94
  and the pill wanted 95. Same family as the round board's state column: a pill is a flex item with
  the default flex-shrink and the ellipsis fires on the fraction two integer readings rounded away.
- **`no_subtitles` is the widest of the nine labels and had never been rendered.** It has been in
  `FileState`, `STATE_TONE` and `STATE_LABEL` since they existed with no fixture row, so nothing
  could see that it is what the column has to be sized against - and it is the state this host has
  most of, 1,109 episodes live.
- **Five filter chips in a non-wrapping `inline-flex` put 91px of horizontal scroll on the whole
  document** at 390 - 450px of segmented control in a 328px panel, silent on touch. `.hscroll` is
  the wrong answer: panning is reserved for a grid that cannot shed a column, and a filter nobody
  can see is a filter that lies.

### Grey for a measured zero is the absence-read-as-health defect facing the other way
- Both media condition sets answered `off` for a zero, so a host with nobody watching and nothing in
  flight - **its ordinary state** - drew a grey headline in the encoding reserved for "nobody asked".
  `fsTone` and `smartLine` were rewritten because absence read as health; this was the mirror.
- `ok` is the ordinary body colour and not green, which is what a fact that was measured and is fine
  should render as. Neither rendering can be told from the other in a screenshot.

### One filter behind three readings, and the media disk that had no tone at all
- Home's IN FLIGHT condition, Library's headline and Library's `in flight` chip are three readings of
  one array. The page carried a hand-written `ACTIVE_STATES` beside a `stateClass` that already
  answered it - the drift `roundOutcome` closed, and the one `networkLead` demonstrated by counting
  five while `attentionRows` listed seven.
- **IN FLIGHT is the three live states PLUS `queued`.** `queued` is `steady` because nothing about it
  animates, but it has not landed; `seeding` and `done` have, and eight permanent seeds would make
  the number a constant.
- **Library computed its own `used = total - free` with no ratio**, so a media disk at 95% rendered
  exactly like one at 20% on a mount `/system/storage` grades correctly two pages away.
  `system/HealthPage.vue`'s docblock already named the rule: a second copy of that arithmetic is how
  the two start disagreeing about which mount is full.
- **A stalled row drew a bare `ProgressBar` track**, the encoding for "in progress, ratio unknown".
  Fourth call site to make that mistake; the contract has been right every time.

### Seven metric families collected for four hundred days and never once asked for
- `home_server_library_*`, `requests`, `subtitles_*`, `subtitle_provider_*`, `pipeline_*`, `search_*`
  and `seeding_*` were in no query in `queries.ts` and read nowhere in the bundle. NOT the
  "fetched and drawn nowhere" defect - never fetched at all, so both media pages were built from two
  documents carrying the working set and no history, and "is the backlog going up or down" was
  unanswerable about a number the page printed.
- **No fixture had ever carried a `search`, `seeding` or `torrent` check either**, so a
  `FindingsPanel` asking for those sections rendered "absent from the battery's last run" - the panel
  being honest about a fixture that could not exercise it.
- The evidence band is on `/library` and not on `/home`: the same findings on two surfaces is a pair
  that can disagree, which is why the fleet page's containment table was deleted.

### The sub-line that invited an arithmetic, and the dump that caught it
- Home's in-flight sub read `2 errors, 2 stalled` under a value of `3 files`. The stuck rows are a
  DIFFERENT set and none of the four was among the three, so the only reading available to somebody
  looking at it was wrong. It is a count now; the split belongs to the condition it is about.
- **Found in the text `shoot.mjs` dumps, not by any assertion**, and no fixture could have failed on
  it: every number was correct and only their juxtaposition was not.

### Two numbers for one word, and the fixture could not disagree with itself
- **`home_server_subtitles_missing` is 1,109 and `home_server_subtitles_wanted_items` is 626** on the
  same host: missing subtitle FILES across every configured language against ITEMS wanting at least
  one. `library.json`'s `no_subtitle_episodes` is the second, which is what /library's condition
  prints - and the first draft drew the first in a chart directly under it. Two numbers labelled
  "subtitles" on one page, 483 apart, with nothing on screen to say they measure different things.
- **Only the live host could show it.** A fixture has one number per series and cannot contradict
  itself, so this is the fixture rule arriving from a third direction: not "the fixture agrees with
  the page" but "the fixture cannot disagree with itself". `_missing` is no longer catalogued.
- Checked and cleared one panel over: `Library on disk` is 777 GB of transcoded library where the
  media disk reads 991 GB of 8.0 TB used. They differ correctly - the disk also holds what is
  downloading and seeding - and the note says so, because two byte readings on one page that do not
  add up is a question a reader should not have to answer for themselves.

### The history band drawn three ways the component had already ruled out
- **A `stacked` chart with no `yMax` is forbidden by `MetricChart`'s own docblock** - *"only honest
  with a `yMax` naming the total the bands add up to"* - and two libraries sharing a disk have no
  such total. Unpinned it filled the frame to an unlabelled top edge at 778 GB under a top tick of
  512 GB: the welded ceiling recorded for the memory chart, reached from the other direction.
- **Only one of four charts carried `x-axis`**, so three had no time reference and the fourth was
  taller - which `Band.stretch` then hid. Every chart in the 2x2 band on `/system/load` and `/ci`
  carries its own; the spread across the four is 18px, which is what stretch is actually for.
- **A pure ramp draws a flat line at the window anybody looks at.** 34 a week is 1.2 units over six
  hours on a 0-700 axis, so the panel whose point is the slope drew none.

### The shell's own height was a function of its pages, and the worst band was unsampled
- **`.bar` declared no height at all** - 28px of padding plus whatever its tallest child happened to
  be - and one of the three children is `#toolbar`, which every route fills differently. The
  `WindowPicker` is 34.19px against an inactive tab's 32.14px, so five routes rendered a 63.19px
  header and eight a 61.14px one; the header is not sticky above 900, so those two pixels moved the
  whole page body on every navigation between the two sets.
- **The 900-1180 band was 27px, not 2, and `shoot.mjs` walked straight past it.** `.toolbar` is the
  only child that can give way, so it is crushed there and the teleported TEXT wraps inside it -
  `overflow: hidden` clips horizontally and grows vertically, which is the one direction that moves
  the page. **At 901 the toolbar is 0px WIDE**: the payload is clipped to nothing and its wrapped
  lines still push the height - `read only` two lines, `asks the fleet` three, `/home`'s two ages
  four - so `/home` measured **90.56px**, 29px taller than it needed to be FOR CONTENT THAT WAS NOT
  ON SCREEN AT ALL. **Three rungs make four BANDS** and the walk sampled three; the fixture
  viewports are 1360, 901, 834 and 390 now.
- The row is declared - `--bar-row: 35px`, `ceil` of the picker - as a **floor** on `.left` and on
  `.toolbar`, plus `white-space: nowrap` on the toolbar. A `height` would slice an over-tall payload
  in silence; a floor lets one grow the header where the walk names the route. **The floor is in the
  CSS and the ceiling is in the harness**, which carries no number and only requires the routes to
  agree. 64px on every route above the rung, 109 below it.
- **`--bar-row` and not `--row`**: `tokens.css` already spends `--row` on a gradient, and page
  content is teleported INTO the header's subtree, so a page asking for that background would have
  been handed `35px`.
- Below 900 that is a constant 109px against 88.4-107.2, so nine of fourteen routes pay 18px of
  sticky header on a phone. Named rather than implied; 35 is the smallest constant available, and
  the lever if it is ever too much is the bar's own padding, never the row.
- **`WindowPicker`'s `flex-wrap: wrap` could never fire**, because `flex: none` one line below it
  sets `flex-shrink` to 0 - measured 165x34.19 at seven widths - so the comment claiming it wrapped
  "rather than losing 7d off the end" described the opposite of what happens: `7d` is off the
  clipped edge from about 1130 down and at 901 the toolbar is 0px wide. Dead declaration removed;
  the clipping is a separate open question, and a scroller is ruled out because `base.css` gives one
  a 9px bar, which would put the header's height back under the control of what a page teleported.
- Four comments in `NavBar.vue` named a System toolbar that no longer exists, and two files said the
  header wraps and sticks at 640 when the rung has been 900 since the drawer moved.

### A custom property nothing defines does nothing, and looks exactly like one that works
- `network/OverviewPage.vue`'s headline read `var(--fg-1)`, **defined in no stylesheet** - the
  name's only appearance in the app. Invalid at computed-value time, so `color` fell back to
  `inherit` and landed on `--fg` from `body`: the right colour by accident, and a declaration that
  becomes the wrong one the moment any ancestor sets a colour. **Third of a family**, after `--ink*`
  and `--t-micro`.
- `bin/lint-repo.sh` leg 12 collects every `--x` DECLARED under `apps/dashboard/src` - CSS
  declarations and the ones handed through `:style`, because `Band` passes `--cols` and the tables
  pass `--rail` - against every `--x` read through `var()`. Proved to fail on `--fg-1` planted back.
- **Its first finding was a false one, and it is why the leg strips comments**: `--cards` in a
  `HomePage` docblock explaining a bento grid that was DELETED, reported as a live defect. A
  property named only in a comment neither declares nor reads anything.
- The same page was the eighth lead panel and **the one that never got the shared recipe** - seven
  were byte-identical on five values and it differed on all five, with different rungs too, so its
  panel was ~5px shorter than the same panel everywhere else. The comparison is never on screen.
- **The counted sentence had already moved in two directions**: `HomePage.vue` said the recipe was
  "unchanged through five pages" and `system/HealthPage.vue` said four, on the same day, about the
  same recipe. Eight carry it. The number is gone from all three copies rather than corrected a
  third time.


### The copy an ordinary restore would use was the one copy nothing verified
- **Three repositories, and `--repo local` names the WORKSTATION's third one.**
  `bin/verify-restore.sh` defaulted `RESTIC_REPOSITORY` to `$HOME/backups/home-server`, so
  `restore_verified_local_at` graded the copy `bin/backup-config.sh` writes BY HAND from the
  workstation - not `/var/backups/home-server`, which `bin/backup-server.sh` writes nightly and which
  any ordinary restore would read. Two checks reported on restore verifications, both passed, and the
  primary copy had never been verified on a schedule at all. `core` has no `~/backups`, which is the
  proof this is not a naming quibble: the kind could not have run here even by accident.
- **Every other job on this host has a timer AND a durable marker; these had the marker and no
  timer.** CLAUDE.md states the rule in the abstract and 2026-08-19 applied its second half to this
  script. The remedy stayed a person remembering, at 472h of a 720h ceiling on 2026-09-09.
- **`restic restore latest` was picking among CHAINS, not taking the newest snapshot.** `--latest 1`
  means the latest per GROUP and restic groups by host and paths. The off-site repository holds
  **three**: 32 snapshots under `/var/backups/staging/config`, one under
  `~/.cache/home-server/staging/config`, and six still under `~/.cache/media-stack/staging/config`
  from before the 2026-08-15 rename. So a verification could restore another machine's tree, or a
  three-week-old one from a project name that no longer exists, and report that this copy restores.
  `bin/backup-server.sh` documents and works around exactly this for the snapshot id it records; the
  verification never did. **The host tag cannot discriminate** - both writers pass a fixed
  `--host home-server` deliberately, so `forget` does not split one machine's history - so the PATH is
  the only filter that works, and a chain matching nothing is now its own error naming the override
  rather than a `restore failed` several gigabytes later.
- **The carry-forward anticipated a third kind and its character class did not.**
  `bin/backup-server.sh` rewrites `backup-state` WHOLE at 03:00, so every key that must survive is
  named; the restore markers were matched as `^restore_verified_[a-z]+_at=` under a comment saying
  *"so a third repository kind does not silently stop being carried forward the day someone adds
  one."* `[a-z]+` carries `local` and `offsite` and drops `server_offsite`, so the monthly marker
  would have been destroyed on its first night and the check would have read "has EVER been recorded"
  for ever. The comment was right; the regex beside it was one character class too narrow.
- **`RestoreNeverProven`'s selector was a hand-maintained alternation** -
  `backup.restore_(local|offsite)_age` - in a file nothing cross-checks, so both new checks would have
  warned in the battery and paged nobody. A pattern now, on lint leg 9's argument: match the shape the
  producer mints, never enumerate what it has minted so far.
- **`smoke.mjs`'s extractor had never seen a restore marker, and its guard could not say so.** It
  re-derives the concatenated `backup_*` fact keys from the `check_backup_age` call sites, and used
  `\s+` to cross the separator before the marker key - but four of the calls put that key on a
  continuation line, where the run is ` \` + newline + tabs and **a backslash is not whitespace**. All
  four `restore_verified_*` keys were invisible from the day it was written. The guard asserts
  `backup_local_at`, which is on a single-line call and matched, and the subset check passed because
  no page reads a restore marker - so the day one did, it would have reported the page reading a fact
  the battery does not emit, which would have been false.
- **No `check_timer_run` leg, deliberately, against the convention that every new timer gets one.**
  That helper hardcodes `bad` on a failed or overdue run, and `bin/reboot-host.sh` refuses to act on a
  host this battery calls unhealthy - so a failed restore verification would block OS security
  updates, which is what `backup.offsite_prune_age` once did for real. The marker covers both states
  at `warn` already: it is written only on success, and `check_backup_age` honours the declared
  severity on the never-written path.
- **Two server kinds rather than two more markers on the existing keys.** A restore read from the
  server proves the off-site data is readable and nothing about the path that matters if `nvme0n1`
  dies, so `restore_verified_offsite_at` still means the workstation drill and can still go stale
  while the monthly automated run is green. Sharing one key would have held the drill's marker green
  for ever - the two-keys argument, one level up.

### Sourcing .env aborts under set -u, and the unit path structurally cannot see it
- `set -a; . "$ROOT/.env"; set +a` is the obvious spelling and it DIES.
  `NTFY_USER_HASH` and two other values are bcrypt hashes - `$2b$10$...` - so the shell expands
  `$2`, `$1` and `$3` as POSITIONAL PARAMETERS. Under `set -u` that is
  `/var/home-server/.env: line 251: $2: unbound variable`: a line number in a GENERATED file and no
  variable name. Without `set -u` it is worse, because it succeeds - the sigils expand to empty and
  the value is silently truncated at the first one.
- **The unit path cannot reach it, by construction.** `EnvironmentFile=` sets the sentinel variable
  the block keys on, so the file is never read: every nightly run fine, the documented by-hand
  invocation broken. `bin/backup-server.sh` has said "runnable by hand as well as from the unit"
  since it was written and had not been since the hash entered `.env`. It surfaced only when the
  idiom was copied into `bin/verify-restore.sh`, where by hand is the FIRST thing anybody runs.
- The fix is to read the literal - `sed -n "s/^$1=//p"` - for only the keys the script uses, because
  command substitution does not re-expand its output. Named one by one rather than looped: assigning
  through a variable name needs `eval`, which is a second expansion pass over the very values this
  exists to protect. None of the nine values either script needs contains a sigil today, so the
  by-hand path was abort-prone rather than silently wrong - which is luck, not design.

### A pipeline's last stage writes nothing to the journal if it buffers
- A FAIL that named none of the files it had just found, and only when run from a timer.
  `echo "$strays" | sed ... | head -10` prints correctly to a terminal and to a file, and reaches the
  JOURNAL as nothing at all - so the check emitted `excluded files present in the snapshot:` and then
  listed none. A finding that sounds specific and identifies nothing, in a job whose only reader is
  the journal.
- **Measured in a transient unit, one stage at a time**, rather than reasoned about. With the unit's
  stdout going to the journal, `printf X | cat` and `printf X | head -10` both arrive EMPTY, while
  `printf X | sed ...`, `printf X | stdbuf -o0 head -10` and a bare builtin `printf` all arrive. The
  discriminator is not which program it is, it is WHEN it writes: a child that block-buffers and
  flushes at exit loses the flush; one that writes as it goes does not.
- **So the fix is NO CHILD at the end of the pipeline**, not `stdbuf` sprinkled on the ones somebody
  noticed. A herestring and a builtin `printf` cannot be buffered away.
- **`bin/backup-server.sh` had it too**, one function over and for longer: its closing
  `restic snapshots --compact | tail -4` had never once appeared in a nightly journal, every run
  reading `==> snapshots` followed directly by `Finished`. Nobody had missed it, which is the point -
  this class of defect removes information without producing a symptom.

### The verification's first real run found a file the backup's own policy forbids
- `bin/backup-server.sh` step 4 declares `--exclude='lockfile'`, `'*.lock'` and `'*.pid'` because a
  restored lock file breaks a service quietly - qBittorrent's Qt lockfile records a pid, a hostname
  and a machine id, and restored onto a host where the hostname differs it makes qBittorrent exit one
  second after starting. But `ci-artifact-state` is staged at step 3c by `podman unshare cp -r`, which
  takes NO excludes, so upskald's coverage-ratchet write lock `baselines.json.lock` was in every
  snapshot. That store holds exactly two files and one of them was the lock.
- Deleted from the staging copy after the copy rather than filtered during it, because `cp` cannot
  filter and the staging tree is ours and rebuilt every run; under `podman unshare`, so it does not
  depend on the `chown` that follows having worked.
- **The point is not the file, which was harmless.** It is that a policy the backup declares in one
  place was applied to one staging path and to none of the three beside it, and in the year this
  repository has had backups nothing had ever looked. The check that found it had been running for
  eleven minutes.

### A second cleanup() silently un-did the first, and only on the paths that worked
- Adding a private password directory to `bin/verify-restore.sh` meant the EXIT trap had two things
  to remove, so `cleanup()` and its `trap` moved to the top of the script - above the point where the
  password is written, because a trap installed after it leaks the plaintext on every early `die`.
  The ORIGINAL one-line `cleanup()` and its `trap cleanup EXIT` were left where they were, beside the
  `mktemp` for the restored tree.
- **So every run that got that far REDEFINED the function**, replacing the two-directory version with
  the one-directory version it had started as. The restored tree was removed and the password
  directory was not: three survived on tmpfs, each still holding a repository password.
- **The failing paths were the ones that behaved correctly**, which is what made it hard to see. An
  early `die` never reaches the second definition, so the leak appears only after a SUCCESSFUL run -
  and the evidence for the diagnosis is that same asymmetry: trees cleaned, password directories not,
  in the same runs. A forced early exit was the control, and it left nothing behind.
- Bash keeps one EXIT trap and one definition per name, and neither redefinition warns.

### Four ceilings that each fitted and did not fit together
- **`/var` went from 47.4 GiB used on 2026-08-15 to 146.4 GiB on 2026-09-09** - +99 GiB in 25 days,
  4.0 GiB/day mean, 11.3 on a CI-active window - and the only instrument that could see it was
  `node_filesystem_avail_bytes`, one number that cannot say why. Answering "why" took an ssh session
  and six `du`s, which is what `bin/storage-census.sh` exists to end.
- **The finding is not that anything is big, it is that nothing summed the ceilings.** The artifact
  store's 30-day window (+49 G to its steady state), three lanes at 20 GB (+26 G), the TSDB's 16 GB
  (+15.6 G) and the journal's 16 GB (+10.6 G) committed more than the 86 GiB left, while every check
  read green because each consumer was inside its own limit. `capacity.var_commitment` is that sum.
- **The commitment adds each capped thing's REMAINING entitlement, never its ceiling**, because the
  TSDB is part of `config/` and the journal part of `/var/log` - summing ceilings against consumers
  double-counts the parts. And it sums the ENFORCED ceiling, never a check's tolerance:
  `metrics.tsdb_size` grades against 18432 M and Prometheus enforces `retention.size=16GB`.
- **`ci.artifact_store` reported `37611MB of run scratch` and graded only sweep freshness**, so it
  passed. The sweep's own header priced 30 days at "about 2.5 MB per run, against 153 GB free": the
  measured mean is **506 MB**, stable at 400-530 on every one of the 13 days the store had existed,
  so the figure was wrong from the start rather than drifting. The store began 2026-08-27, so at day
  13 of a 30-day window **nothing had been evicted yet** and a sweep reporting "swept 0 runs" was
  correct and told nobody anything.
- **The census is self-proving**: its consumers sum to `df` by construction and whatever none claims
  is published as `other_unaccounted` - 1,925 MB of 150,468, 1.3% - so a consumer nobody added shows
  up as that growing rather than as every other share silently being wrong.

### The lesson about `du` was half a lesson
- **`podman unshare du` is right for a subuid-owned tree and a 78% OVER-read on the graph root.**
  Inside the namespace `du` descends into every running container's `overlay/<id>/merged` and counts
  its whole rootfs on top of the layers it is made of - 61 overlay mounts visible inside against 1
  outside. Measured: lanes 19,539 plain / 32,846 unshared / 32,846 sudo; graph root 31,921 / **74,166**
  / 41,610. `-x` stops at a filesystem boundary and `merged` is a different filesystem.
- `bin/github-runner.sh`'s `lane_du_mb()` had carried the first half and not the second since it was
  written, so a lane holding a live nested container would have over-read, fired `gc_lane` spuriously
  and been graded by `ci.lane_disk`.
- **`podman system df`'s Images "reclaimable" is not free space** - 18.67 GB of it is the previous
  image of each service, which is what `podman-auto-update`'s rollback restores. Only the
  `Local Volumes` row may be read.

### A quadlet does not leak volumes and two call sites did
- **332 of 340 podman volumes were orphaned, 9,227 MB, oldest the 2026-08-12 migration.** Classifying
  every one by its contents: **171 postgres and 81 valkey data directories** from conduct's per-phase
  datastores, 40 empty, 36 nested container stores from CI, 3 historical *arr configs. 252 of 332 and
  about 90% of the bytes came from one place.
- **The mechanism was NOT the nightly recreate**, which was the obvious guess and wrong: quadlet
  emits `--rm` on `ExecStart` and `podman rm -v -f -i` on both `ExecStop` and `ExecStopPost` (27 and
  54 occurrences), so a covered service reclaims its own. It was `conduct/podman.py`'s `rm -f` with
  no `-v`, and `bin/github-runner.sh`'s `cleanup()` with the same omission.
- **`podman image prune -f` structurally cannot reclaim a volume** - images and volumes are different
  stores - and `containers.storage_orphans` counts leftover BUILD CONTAINERS, so nothing on the host
  could see this. `containers.volume_orphans` is the one that can.
- **Two image `VOLUME` paths were uncovered and both were empty**: `flaresolverr:/config`, whose
  quadlet declared no `Volume=` at all, and `joal:/data`, whose default conf dir `Exec=` overrides.
  Measured at 0 MB, so a fresh empty volume had been mounted on every recreate for four weeks with
  both services working - a `Tmpfs=` cannot lose what was already being discarded, and states it.
- **`dangling=true` excludes a container that has never been started**, verified on podman 5.8.4 with
  a `podman create` that was never run: it means "referenced by no container in any state".

### The dashboard typecheck was checking nothing
- **`vue-tsc --noEmit` passes a planted template error**, because `tsconfig.json` is `files: []` plus
  project references - so it resolves no program at all. `vue-tsc --build` is what the `build` script
  runs and what catches it; proved both directions by planting `:series="varSeriesTypo"`.
- Three real defects were sitting behind that green tick: `usePoll` takes an interval and not an
  options object, `checkTone` is in `health.ts` and not `system.ts`, and the host store exposes
  `byId` rather than `checks`. `WindowPicker` also takes no props - it is a singleton that belongs in
  a `<Teleport defer to="#toolbar">` - so a `v-model` on it does nothing.
- **The global `.dim` means STALE and ADDS to a page's scoped `.dim`**, so a caption borrowing it
  renders as though its panel had stopped updating. A caption needs its own name.

### conduct was handed the decision and had nowhere to put it
- **`_publication` asks the finished flow job one question - *is there a url*** - so a declined
  approval and a seven-day gate timeout close the publication row identically, and its own comment
  named both causes while recording neither. `01a07cbd` carried `canceled: true`,
  `canceled_by: "avs"`, `canceled_reason: "declined from the dashboard"` the whole time.
- **The board therefore drew a person's own decision back at them as amber "not published", for
  ever.** Task 1640's round was declined 2026-09-07, the work went in by hand as a different pull
  request, and `upskald-ship` ran three more tasks; `FLEET_ROUNDS` is 40, so the row had weeks left.
- **Nothing could touch it, and every refusal was correct.** `chain` is one row per worktree, so all
  four round actions answered "this lane now holds task 1249, not task 1640" - and `roundOutcome`
  put the state in `unmerged`, the class `roundControls` offers nothing on, so none was even drawn.
- **`unmerged`'s argument never applied to this state.** It is *a restart would force-push over a
  branch an open pull request points at* - and this is a round that opened NO pull request. One word
  was answering "keep this row" and "nothing can be done about it", and the row a person most wanted
  to act on was the one it silenced. `not published` is `recoverable` now; the visibility is
  unchanged and so is its reason.
- **`canceled` is the discriminator and `success` cannot be**: a cancelled job also reports
  `success: false`, so reading that alone folds the decision back into the miss. `canceled_reason` is
  refused deliberately - half those sentences are conduct's own, so it would be conduct reading
  itself back through the control plane and calling it evidence.
- **`settle` reaches `publication` rather than `chain`**, which is the only reason it lands: a
  publication row is keyed per flow job and never reused, so it names one round exactly however long
  ago it ran. It cancels no flow, starts no phase, touches no worktree and writes no tracker stage.
  Three identities are still checked, and the task only when BOTH sides have one - refusing over an
  absence would make the oldest rounds the ones it cannot act on.
- **The lane test had to MOVE from `roundOutcome` to `roundControls`.** It was free while a
  non-current round folded into `finished` and this function never saw one; a `not published` round
  stays actionable now, so the test sits where it can disable four chips and leave the fifth alone.
- **Three primary chips is a width, so `resume` gives way on the one state that offers both.** Not
  arbitrary: a round that reached the publish path finished every phase, so a resume skips all five
  and re-runs only the gate and the squash - the same question about the same commits.
- **The backfill is finite by construction and a 404 is an ANSWER.** Nothing writes a new NULL, so
  the worklist can only shrink; Windmill keeps a job thirty days, so the tail is permanently
  unanswerable and is recorded `unknown` rather than polled once a minute for ever. Every other
  status leaves the row - a control plane having a bad minute must not brand a round unknowable.
- **`publication_close` COALESCEs the outcome and `publication_outcome` overwrites it**, and they are
  two functions for one reason: a cancel arriving at a round that had already ended reports "the
  round had already ended", and overwriting `ended` with `cancelled` would make the row claim
  somebody stopped a round that stopped by itself.

### A band that paired a chart with a sentence, and a fixture that could not show either
- **`/system/storage` drew four panels at four heights**, and the worst was the Growth band the
  census shipped the day before: a 310px chart beside a 190px reading. `Band.vue`'s docblock decides
  it - `stretch` "absorbs a few tens of pixels, not a few hundred", and the answer to two panels of
  different SHAPE is to give the taller one its own band. The chart is full width now with the
  commitment folded under it, which is defensible on the arithmetic rather than only on the height:
  `committed / capacity` is a projection of the same stack against the same `capacity` that is
  already the chart's `yMax`. `/system/load`'s Memory panel is the precedent.
- **The Hardware band is the case `stretch` IS for, and both numbers are in the comment.** Two
  hardware tables differing by row height - 87px a drive against 42px a mount - so it closes 47px on
  this host and **91px in every screenshot**, because `fixtures/prometheus.ts` deliberately carries an
  extra unmeasurable mount and an ungraded drive. Quoting only the live number would have left the
  comment contradicted by the one picture anyone looks at. It is not bounded: five drives against
  three mounts is a spread of 308, and the band is wrong before that, not the number.
- **THE CENSUS SHIPPED WITH NO FIXTURE AT ALL.** Six catalogued queries, none of them answered, so
  `smoke.mjs`'s "every catalogued query has a fixture" assertion was RED on `main` from the day the
  census landed - and the largest panel on the page drew "no data in this window" in every
  screenshot ever taken of it. The per-consumer series is the fixture and the group sums are DERIVED
  from it, because two hand-written tables for one quantity is how two readers come to disagree.
- **`uncovered()` structurally cannot see a query built by concatenation.** The page asks for
  `node_filesystem_avail_bytes{mountpoint="/var"}`, assembled at the call site, and the fixture table
  answers by EXACT string - so `free` came back empty, `varStack` omitted its last band, and the
  stack read as 65 GB under a 233 GB ceiling: a disk three quarters empty rather than one 28% full.
  Every check green, and only a screenshot showed it. Leg 9's trap, in a second place.
- **RETIRING A CONSUMER BLANKS THE WHOLE CHART FOR ONE WINDOW LENGTH.** The live host carries eleven
  groups over 24h and nine over 30m: `consumer` and `volumes` were minted by the collector's first
  version, before the `consumer_` prefix rule, and stopped at the fix. `stackedAreaPaths` NaNs any
  column where one live series is missing, so the nine real groups are absent for the first 22h and
  the two retired ones for the last 2h - **no column in the window has every series finite**, every
  band comes out with an empty `d`, and the y axis disappears with it because `ticksY` is gated on
  `empty`. The legend still lists every series, which is what made it look like a drawing bug. It
  clears itself within a day, which is exactly why it is written down; `partial` is not the fix,
  because a stack that does not sum to its `yMax` is dishonest.
- **`commitmentRow` in `src/system.ts` has no consumer anywhere** - written for a commitment TABLE
  that was never built, and there are no per-consumer ceilings published to build one from:
  `bin/verify-host.sh` sums four of them and publishes only the total.

## The clock the updater resets, and the ceiling that was picked twice

- **THE HOST RAN 21 DAYS BEHIND A CRITICAL ADVISORY AND ALL 141 CHECKS WERE GREEN.** Booted
  `44.20260802.3.1`, staged `44.20260817.3.2` carrying 4 moderate, 2 important and **1 critical**
  security advisory. `deploy.image_digest` returns `ok` whenever the published image is merely
  STAGED - which is correct, and is the ordinary shape six days a week - so it never leaves `pass`,
  and `OsImageStale` keys on `== 2`. The one alert written for a host that stops taking OS updates
  could not fire in the one state the host actually gets stuck in.
- **EVERY AGE SIGNAL KEYED ON A CLOCK THE UPDATER RESETS NIGHTLY.** `staged_age_d` reads
  `/run/ostree/staged-deployment`'s mtime, and rpm-ostreed re-stages on its own timer whether or not
  anything moved: MEASURED 2026-09-09, the file was re-stamped at 08:21 for the SAME digest
  `fc15fc0d5277` that had been staged for days, so the age read 0. `ESCALATE_STAGED_D=14` in
  `bin/reboot-when-staged.sh` and the MOTD's 7-day escalation were therefore **unreachable rather
  than slow**, and only the uptime backstop could ever fire. The file's own comment predicted the
  reset would happen "when a new image supersedes it" and called that acceptable; it happens when
  nothing supersedes it.
- **`base-timestamp` IS THE ONE THAT SURVIVES.** Two timestamps sit on every deployment and they
  answer different questions: `timestamp` is when the deployment was WRITTEN, reset by every
  re-stage; `base-timestamp` is when the image COMMIT was built, and nothing local can touch it.
  `deploy.image_age` is now `now - booted.base-timestamp`, graded ONLY while a newer deployment
  exists so a host correctly running the newest image can never age into a warn. Not the version
  string: `next_dig` already exists twenty lines above because uCore's version is the FCOS build
  date and does not move on every image change.
- **A SEPARATE `deploy.sec_advisories` WAS DESIGNED AND REJECTED.** Fedora ships important and
  moderate advisories on very nearly every image, so a check grading their presence would be amber
  every week of the year and would page on a schedule rather than on an event - the rule that cried
  wolf, again. What is actionable is never "a security update exists", because one always does; it
  is "one has waited longer than its severity justifies". So there is ONE finding and upstream's
  own scale picks which deadline applies: 14 days, or **3 when a critical is staged**. No second
  severity scale is invented. The counts are text-only - there is no advisory key anywhere in
  `rpm-ostree status --json` - and free to read, because `:444` already ran the text form once.
- **THE WINDOW THAT WAS LOST LEFT NO RECORD AT ALL.** On 2026-09-06 all five attempts refused with
  "/boot has only 26M free (want 160M)", spending the whole week. `reboot.window_run` said the unit
  ran and exited 0, which was true and useless: this script exits 0 on every refusal by design, so
  success and refusal are the same exit code by construction. `refuse()` now takes a bare-word TAG
  and records it - a tag rather than the message, for the reason a check id is one - and
  `reboot.window_refused` grades it AGAINST THE APPLY, never the clock, because a window that
  refused at 05:06 and applied at 09:04 is a window that worked. `nothing_staged` is deliberately
  not recorded: it is the absence of work rather than a refusal to do it, and recording it would
  overwrite the last real refusal on every quiet night of the week.
- **THE CARDINALITY CEILING HAD BEEN PICKED TWICE AND WAS 16 SERIES FROM ITS LIMIT.** 4,484 of
  4,500 - a third of one container - after a single day's commit took it from 4,315. No alert could
  see it: `metrics.series_count` is a WARN and the `metrics` section has no section-wide warn
  matcher, only `capacity`, `agents` and `ci` do, so `CheckFailing` at `== 3` was the only rule that
  could ever have carried it. And the message it would eventually print named the wrong cause -
  "look for a label carrying a path, a title, an id or an address" is the right advice for an
  explosion and the wrong advice for the ordinary growth that was actually about to happen.
- **THE AUDIT OF WHAT WAS DEAD WAS WRONG, AND ONLY MEASURING CAUGHT IT.** A first pass reported the
  whole 18-strong `home_server_github_runner_*` family as unconsumed; `apps/dashboard/src/queries.ts`
  reads nine of them by name, so retiring them would have blanked `/ci`. Computed properly - every
  live metric name against every rule and every page - it is **363 unread series of 1,273**, and the
  total was right while the attribution was not. Nothing here is built by concatenation, checked,
  so an exact match was safe; that is the trap leg 9 and `uncovered()` have each hit once.
- **UNREAD IS NOT UNUSED, AND ONLY 91 WERE RETIRED.** Most of the 363 are diagnostics this
  repository documents as load-bearing - `inactive_file` against `anon` for the Jellyfin-at-
  `MemoryHigh` question, `pgsteal` tracking `pgscan`, `nice_usec` for the trickplay CPU finding -
  unread by a consumer and precisely what a person greps during an incident. Retired only what has
  a native equivalent or no documented use: `hwmon_temp_celsius` (12, node-exporter publishes
  `node_hwmon_temp_celsius` for the same chips on this host), `collector_source_duration_seconds`
  (23, pure self-telemetry), `container_pids` and `_pids_max` (56, and the limit they carried is
  asserted directly from the cgroup by `agents.slice_limits`). The label argument that justified
  minting temperatures rather than taking node-exporter's is still correct - it is an argument for
  how to mint them WHEN SOMETHING READS THEM, and the function is in git.
- **SO THE CEILING IS DERIVED NOW, and every term has a name**: `SERIES_BASE` (what the store costs
  with no services, measured), `+ 45 per service` (the marginal, unchanged - note only 617 of 1,272
  `home_server_` series carry a `container` label at all, so per-service is not per-container), and
  ten services of chosen slack. **Counted from `stacks/`, never from `podman ps`** - the authority
  `update.policy_count` already uses - because ephemeral CI lanes and conduct phase containers come
  and go, and a budget keyed on running containers would breathe by several hundred series and grade
  a different question every hour. A quadlet appears when somebody adds a service, which is exactly
  when the budget should move. The label-explosion property survives: hundreds of series arrive at
  once and still breach ten services of slack.

## A major arrived through a floating tag, and a pin nothing advanced

- **A CONTAINER THAT STARTS HEALTHY DEFEATS THE ROLLBACK BY DESIGN.** Jellyfin went 10.11 -> 12.0.0
  overnight through `:latest`; every response SHAPE was unchanged, so it broke only its CALLERS, and
  `Notify=healthy` - the thing that arms `podman auto-update`'s rollback - had nothing to act on.
  Three collector sources 401'd, two of them GUARDING rather than raising, so `source_up` stayed 1
  while their series stopped existing. `update.image_major` is the detector: it records each
  auto-updating container's leading integer and warns when one changes.
- **PINNING IS NOT AVAILABLE FOR ELEVEN OF THEM.** lscr.io and friends publish `latest` and pinned
  builds and nothing between, so there is no rolling major to follow and the repo's usual major-tag
  rule cannot apply. Detection is what is left, and the cost of this whole class was never the
  breakage - it was not knowing a major had landed overnight.
- **IT READS `podman image inspect`, WHICH IS LOCAL, AND MUST STAY THAT WAY.** `update.policy_count`
  is on record for having spent three minutes a run asking every registry a question it could answer
  from disk. The label is upstream's and its spelling is nobody's to control - `12.0ubu2604-ls48`,
  `5.2.3_v2.0.14-ls475`, `dev_2.86.01_2026_08_05T...` - so only a LEADING integer is read and
  anything else counts as unlabelled. **Unlabelled is not agreement**, and it is reported separately.
- **WARN AND NEVER FAIL**, for the reason `deploy.image_digest` gives twice: a FAIL refuses the next
  reboot window through `bin/reboot-when-staged.sh`'s battery gate. A major is a thing to go and look
  at, not a fault.
- **`stacks/README.md` SAID "NOTHING ADVANCES THE MINOR BUT A PERSON READING THIS ROW", AND NOTHING
  DID.** Measured 2026-09-09: windmill pinned at 1.792 against upstream 1.807.0, fifteen releases
  behind, on the control plane the whole agent fleet runs through. `update.pin_lag` grades it at ten
  releases - derived, because windmill ships roughly a minor a week and ten is about a quarter
  unattended, past which the changelog stops being readable in one sitting.
- **ONE CALL A DAY AND NO NEW TIMER.** The marker IS the cache: the battery is hourly, the answer
  changes weekly, and a 20-hour floor gets there without a unit to install, enable and then discover
  had never fired because `Persistent=true` does not run on first enable. The GitHub releases API
  rather than `skopeo list-tags`, because upstream has published 2,198 tags and only the newest
  RELEASE is the question. **Only an explicit answer counts** - a rate limit or a DNS blip leaves
  yesterday's answer in place rather than overwriting it with an empty one that would read as
  "nothing has been released".
- **THE PIN IS IN THREE FILES AND THE CHECK READS ONE.** A half-done bump is two binaries against one
  schema, which is a corrupted control plane rather than a failed start, so nothing would go red.
  `bin/lint-repo.sh`'s Windmill pin leg is what makes reading one of the three sound, and it was
  planted with a disagreeing tag and made to FAIL before it was trusted.

### Fifteen certificates that expire together, and nothing had ever read one
- **Of 145 checks, not one id matched `cert`, `acme`, `dns` or `expiry`**, and `net` was a single
  check about the LAN address. Fifteen public hostnames are served on Let's Encrypt certificates
  Caddy issues per site block over DNS-01 against Gandi, and the whole chain was unmeasured.
- **Every certificate on disk was still its FIRST issuance**, 29 days before the first renewal
  Caddy had scheduled: the DNS-01 path had not run since 2026-08-11 and nothing had ever exercised
  it. Ten of the fifteen expire on ONE day, because they were issued together at the migration - so
  the failure is not one hostname degrading, it is every public name within hours of each other.
- **It is silent in three directions at once**, which is what made it a section rather than a line.
  A failed renewal is a JOURNAL entry, which this repository deliberately does not alert on. **Caddy
  stays HEALTHY** - it serves an expiring certificate perfectly until the second it expires, so no
  container or unit signal moves, and `stacks/infra/caddy.container` already said so in its own
  health check's comment. And the route battery reads STATUS CODES, behind `--routes`, so it is not
  in the hourly run and a 200 proves nothing about expiry. Caddy renews at about thirty days
  remaining, so the window between "the renewal started failing" and "everything is dark" is a
  month in which nothing on this host said anything.
- **IT ASKS CADDY RATHER THAN RE-DERIVING THE POLICY.** Beside each certificate is a `<name>.json`
  carrying `renewal_info._selectedTime` - the moment Caddy has decided it will renew that one, out
  of Let's Encrypt's ARI window. `ingress.renewal_due` fires when that time has passed and the
  certificate on disk still predates it, which is true from the moment Caddy misses its own
  appointment rather than three weeks later. Same rule as `ci.runtime_dir`: ask the ENGINE, do not
  read the policy back out of a file.
- **WARN AND NOTE ONLY, NEVER FAIL**, for the reason `capacity.var_commitment` gives: both reboot
  paths refuse to act on a host this battery calls unhealthy, so a certificate three weeks out would
  block the OS security update it has nothing to do with. The urgency lives in the alert rule -
  `TlsCertExpiringCritical` reads the FACT rather than the check, because a verdict has no room left
  to say "seven days" once it has said "twenty-one".
- **A SECTION MATCHER WAS REFUSED FOR THE OPPOSITE REASON TO `deploy`'s.** Nothing in `ingress` can
  FAIL, so the matcher was the tempting option rather than the wrong-shaped one; what ruled it out is
  `OsImageLagging`'s own argument, that the five checks have five different remedies. A dead Gandi
  PAT, a missing CNAME, a wedged updater and an issuance that never happened are four afternoons.
- **THE DUCKDNS RECORD CANNOT DRIFT, WHICH DECIDES WHAT IS WORTH MEASURING.** The container logs
  `Detecting IPv4 via DuckDNS` - it asks duckdns.org what source address its own request came from,
  so the record it sets IS this host's WAN address by construction. No external address echo, and
  none was added. What is unmeasured is the updater STOPPING: it serves no HTTP, so nothing reports
  its health, and **its rotated logs already held 8 DuckDNS WEBSITE HTML replies against 4,936
  successes** - a bad token is answered with a web page rather than an error. All eight healed
  inside the five-minute retry and nothing noticed, which is why the check grades a SUSTAINED
  failure at thirty minutes and keys on the newest SUCCESS: enumerating failure shapes would be
  chasing a format DuckDNS does not promise.
- **The two parenthesised SNIPPETS are not site blocks.** 17 top-level blocks, 15 sites; matching on
  the `{$DOMAIN}` placeholder is what tells them apart, and `cert_coverage` would otherwise report
  `(base)` and `(protected)` missing for ever. The list is DERIVED from the Caddyfile because a
  hand-maintained copy of the site blocks is what `CLAUDE.md` calls the most driftable shape here -
  and a list written beside it could not catch the thing this check exists for.
- **Every branch was proved to FAIL before it was trusted**, against planted certificates with
  backdated `notBefore` and a planted `_selectedTime`: 19 assertions, five checks, and absence a
  `note` in all five. The harness runs the SHIPPED section rather than a copy, extracted between
  `say ingress` and `say verify` - the full battery costs minutes per scenario on a workstation.
- **The fixture that failed first was the fixture, not the check.** A `date` on the workstation
  writes `Wed  9 Sep` where duckdns writes `Wed Sep  9`, so the planted log was in a format the real
  one never has and `ddns_fresh` correctly answered "could not be parsed". A fixture must reproduce
  the PRODUCER's format, not whatever the consumer's machine happens to emit.
- **`ingressLead` dropped the DuckDNS reading on an empty store**, which smoke caught: that sub-line
  is the only place the number appears on the page, so a readable-but-empty certificate store would
  have hidden a wedged updater - two independent halves of one chain, and the quieter one silently
  gone.
- **The collector's stem is `ingress_certificate_` and the facts are `ingress_cert_`**, deliberately.
  `source_status` mints `home_server_<fact key>` onto the same exposition file, so a name minted in
  both places is the collision that rejects the WHOLE scrape - leg 9's trap, avoided by construction
  rather than by remembering. The DuckDNS half is deliberately absent from the collector for the
  same reason: the battery's fact already reaches that file, and a second reading on a different
  schedule is the shape this repository has recorded going wrong twice.

## Nineteen refusals nothing wrote down, and a check that read their silence as health

- **`bin/reclaim-boot-slot.sh`'s `refuse()` was `printf; exit 0` and wrote NOTHING**, while
  `write_state()` - the only writer - always set `boot_reclaim_at`. So `deploy.boot_reclaim` read
  the ABSENCE of that key as "the reclaim has not had to do anything yet", which is true on a quiet
  week and false in exactly the state the script exists for. Its own `boot_reclaim_error` arm was
  unreachable: it sits behind a non-empty `boot_reclaim_at` that only a SUCCESSFUL reclaim writes.
- **Measured, and this is what it cost.** On 2026-09-06 `bin/reboot-when-staged.sh` refused five
  times for `/boot has only 26M free (want 160M) and 44.20260817.3.2 is STAGED`. This script ran
  every thirty minutes throughout and on 2026-09-07 at 23:01:21 was dying at its own lock with
  `Permission denied`. `deploy.boot_reclaim` reported `pass` for all of it, and the host spent 21
  days behind a CRITICAL advisory. The lock bug was fixed the same evening and the space was already
  free by then, so **the repair arm had still never run against the real condition**.
- `bin/reboot-when-staged.sh` had learned this first: its `refuse()` takes a tag as `$1` and records
  `window_refused_(at|tag)`. The reclaim never got the same treatment, and the two files sit beside
  each other.
- **NO EXCLUSION LIST HERE, which is the one way it differs.** That file must skip `nothing_staged`
  because the absence of work reaches its `refuse()`; here the absence of work is the `note` at the
  df gate, which exits without calling it. Every call that reaches `refuse()` had work in front of
  it.
- **A refusal is cleared by TWO things and only one of them was obvious.** `write_state()` clears it
  on a successful reclaim; the df gate clears it the moment `/boot` is found to have room. Without
  the second, a transient refusal - a backup running, an rpm-ostree transaction - would leave a tag
  standing until the next real reclaim, which may be never, and the check would warn for weeks about
  a condition that resolved itself in half an hour. `/boot` having room IS the statement "whatever
  that refusal was about, it is not costing a slot now".
- **The clear is guarded on the record existing**, because that path runs 48 times a day and does
  nothing on 47 of them. One `grep` of a file measured in hundreds of bytes, and the write happens
  once per resolution.
- **Its own temp name, not the bare `$STATE.tmp`.** Six programs write `boot-state` and
  `bin/reboot-when-staged.sh` is one of them, refusing on Sunday mornings between 05:00 and 09:00 -
  which is when a reclaim refusing for want of a slot is at its most likely, and its timer fires at
  :04 and :34 through exactly that window. `bin/verify-restore.sh` records the same hazard.
- **The FAIL arm had to stay first and unconditional.** A destroyed-and-not-restaged update can
  coexist with a later refusal - the repair arm's own `restage_repeat` is that shape - so putting
  the refusal ahead of it would mask the only FAIL this check has behind a warning.
- Six hours, and the number is set by the CADENCE rather than by the harm: the timer runs every
  thirty minutes, so six hours is twelve consecutive refusals, past every transient shape and into
  the structural ones. `BootReclaimRefused` needs its own rule because `deploy` has no section-wide
  warn matcher, refused by design.
- **`reboot.window_refused` says what it can see now.** Its recorder landed on 2026-09-06, so an
  absent key means "nothing has refused since something started writing them down" and not "nothing
  has ever refused" - the same distinction, one file over.

## The credential that renews everything, which nothing had ever asked

- **Two checks ended their own PASS message admitting this.** `agents.model_credential` closed with
  "neither of which proves the token still authenticates" and `agents.publish_configured` with the
  same sentence about two credentials - correctly, because a read of the filesystem establishes
  presence and freshness and can establish nothing else. A revoked token then reads green in both,
  green in the podman secret, and fails twenty minutes into a phase.
- **The third was worse because it had never been exercised at all.** Every certificate on this host
  was its FIRST issuance, so `GANDI_BEARER_TOKEN` had not answered a DNS-01 challenge since the
  migration. Measured 2026-09-09: the first renewal Caddy had scheduled was **2026-10-10T01:46:54Z**,
  and ten of the fifteen certificates were issued within seven seconds of each other on 2026-08-11
  and expire together on 2026-11-09.
- **A WRITE, because a read proves the wrong half.** A Gandi PAT carries scopes and DNS-01 needs
  write: a token that can list the zone and not change it authenticates perfectly and renews
  nothing. The probe PUTs a TXT rrset and DELETEs it on a trap, at `_acme-challenge-probe` -
  deliberately not `_acme-challenge`, which Caddy owns for every hostname and where a probe could
  destroy a challenge mid-issuance.
- **DAILY IS THE WHOLE ARGUMENT, AND IT IS NOT A REVERSAL.** `agents.publish_configured` rejected a
  live probe on the explicit grounds of "~8,760 GitHub auths a year for a credential that almost
  never changes". That is an objection to the cadence and it is right. 365 is a different number,
  and the battery still makes no external call outside `--routes` - the probe writes a marker and
  the hourly run grades it, the split the backups already use.
- **Only 401 is a finding on the model leg, and the narrowing is deliberate.** This is a
  `claude setup-token` OAuth credential with scopes, and one has already been measured answering
  **403 `user:profile`** to an endpoint it was not entitled to - a scope refusal from a token that
  authenticates perfectly. Reading 403 as revoked would warn for ever about a working fleet.
- **`skipped` is a different sentence from `failed`, and conflating them would have been the whole
  bug.** A missing token is already reported by two other checks and a network that could not be
  reached says nothing about a credential. Recording either as a rejection would destroy the one
  property that makes the marker worth having: that `failed` means one thing.
- **Half-proven is a real answer.** Windmill stores a secret workspace variable ENCRYPTED, so what
  the probe reads back is not usable as a bearer token and must not be sent as one. The publish leg
  says the push key authenticates and that only half of it was proven, rather than implying both.
- `ingress.dns_credential` is WARN and never FAIL, like the rest of its section: this battery's exit
  code decides an OS rollback under `--greenboot`, and a Gandi outage must not block a security
  update. It needs a targeted rule because that section refused a section-wide matcher on the record.

## The drawing asserted the segmentation and the packet was somebody's curiosity

- **Two checks read `isolate` and neither read a stack segment.**
  `agents.runner_isolation` reads it on `net-conduct-*` and `ci.runner_isolation` on `net-ci-*`; the
  ten networks in `stacks/common/` - the ones deciding whether FlareSolverr can reach Sonarr - were
  graded by nothing, while the dashboard drew `all isolate=true` as **static text in the bundle**.
- **Isolation is not free under podman and that is why it matters.** Netavark does not inherit
  Docker's inter-bridge isolation, so these networks created plain are fully routable - measured on
  this host before the option was adopted, with `net-solver`, `net-media`, `net-egress` and
  `net-transcode` all reaching Sonarr by IP. The topology looked segmented and was flat, and every
  unit file read identically either way.
- **Declared and live are two questions and both are asked.** A network cannot be modified in place,
  so a segment whose unit says `isolate=true` can be running without it; and a live network git does
  not declare loses the option at the next rebuild. **`isolate` reads EMPTY rather than `false`**,
  which is why only a segment `stacks/` declares can be graded at all, and why absent is told from
  un-isolated by `podman network exists` rather than by the empty string.
- **The read is hourly and the packet is weekly, and the split is the one this repository already
  drew.** "Do the networks still carry it?" costs two `podman network inspect` calls a segment; "is
  it enforced by the kernel?" costs a container per edge, which hourly is 52,560 a year for a
  property that changes when somebody edits a unit file.
- **The exit code is the finding, not merely its sign.** `timeout` returns 124 for a silently dropped
  packet, which is a blocked edge; a refusal returns fast and non-zero because the packet ARRIVED
  and only the port was shut. That is not isolation - it opens the moment anything listens there -
  so `net.containment` counts a refusal alongside an open connection.
- **THERE IS A POSITIVE CONTROL AND THE RUN IS DISCARDED WITHOUT IT.** Every way the probe can fail -
  a missing image, a podman that will not start a container, a renamed network - makes every
  forbidden edge read `dropped`, which is the answer it hopes for. One edge that must connect is
  probed alongside them, and when it does not the blocked count is thrown away and the marker says
  the run proved nothing. The instrument-with-no-control failure, avoided in advance this time.
- **Every probe carries `io.home-server.ephemeral`, and without it this check would fire another
  one.** The collector would count the probe as a service, and `agents.runner_isolation` would see
  it as a stray on a stack segment - which is precisely the finding that check exists to raise.
- Both ids are `critical` rather than `warning`, matching `AgentContainmentLost`: `net` had no
  section matcher and no rule of any kind, so before this they could only have paged through
  `CheckFailing` at `== 3`, which neither ever emits.

## The store was over budget on day fourteen with nothing yet evicted

- **`ci.artifact_store` was breaching a budget derived the same morning, and the budget was right.**
  40,960 MB comes from what `/var` can afford; the check's own comment ended by naming the retention
  window as the number that has to move. This is that sentence carried out.
- **Measured 2026-09-09 over the 85 runs then in the store**, spanning 2026-08-27 to that morning:
  42,976 MB at **506 MB a run and 6.07 runs a day**. So `40960 / 506 / 6.07 = 13.3 days`, and
  `CI_ARTIFACT_KEEP_DAYS` moved from 30 to 13.
- **THE STORE HAD NEVER EVICTED ANYTHING.** It began on 08-27, so at day fourteen of a thirty-day
  window the first eviction was still 2026-09-26 away - and it was already over budget. Thirty days
  at that rate is about 92 GB on a volume with 88 GB free. The comment being replaced asked for this
  decision to be taken "with the first real eviction observed"; that condition assumed the store
  would still fit when it arrived, and waiting for it meant watching the store double first.
- **Better than 99% of a run is ONE artifact class.** Of a 536 MB run: 325 MB and 212 MB in the two
  `e2e-shard-N-nyc` directories - raw per-context Playwright coverage JSON, about 130 files of 4 MB -
  against 1 MB each for `-blob` and `-apicov`. Keeping `nyc` for a week and the rest for thirty would
  put the store near 11 GB.
- **That lever was deliberately NOT pulled.** It breaks the sweep's whole-run granularity, which
  exists because a half-swept run reads to a consumer as "never uploaded" rather than "expired" - on
  an unverified assumption about what in upskald reads raw `nyc` output. Answer that question first.
- **The arrival rate is not flat, so this warning again is not the number being wrong.** 2026-09-02
  to 09-06 saw no runs at all; the three days to 09-09 ran at fifteen a day. At fifteen, thirteen
  days is 98 GB.

## The library was 95% drifting and the check for it had never been run

- **690 of 725 files**, on the first sweep `home-server-verify-media.timer` ever performed
  (2026-09-09, 24m38s for the whole library). `bin/verify-media.sh` had existed for weeks, was the
  only check for a failure this host has actually had, and was referenced by no unit at all - so the
  answer was available the whole time and nobody had asked.
- **One signature, and it names the cause exactly.** Every failure carries a `max` of 10.427s or
  10.428s with scattered sub-second gaps - NVENC's 250-frame cap at 23.976 fps, plus adaptive
  I-frames at scene cuts. That is the "old arguments" shape `docs/media-pipeline.md` describes: the
  library is almost entirely files transcoded before `-no-scenecut 1` reached the Tdarr flow.
- **The 35 that pass do so in two different ways**, and both are correct. `min 6.047s / mean 6.048s`
  is Tdarr's pinned output since the fix. A flat `10.010s` is a different encoder with a REGULAR
  grid - and regularity above the segment length is all the HLS stream-copy path needs, because
  ffmpeg only merges when a GOP is shorter than the segment.
- **So the finding is a BACKLOG, and that changed the design.** `media.keyframe_drift` and
  `media.verify_run` are two checks because a standing obligation and a broken instrument want
  opposite treatment - and with one id they mask each other, which is the failure this area exists
  to prevent arriving from inside it. The drift half is deliberately unalerted on `update.pin_lag`'s
  stated precedent; `MediaSweepStopped` covers the half that is an event.
- **Nothing is broken for most viewers.** A native client direct-plays and is unaffected; this is
  the browser's stream-copy path only. What it costs is a re-transcode of the library, which is days
  of GPU time and a decision rather than an incident.

## Two measurement errors on the way to that number, both from instruments

- **33 seconds a file, and the truth was 2.2.** The first timed run appeared to grade 45 files in 25
  minutes, which put a full sweep at 6.7 hours against a 90-minute `TimeoutStartSec` - a unit that
  could never finish. Timing four uncached episodes by hand gave 2.2s each, and the completed sweep
  settled it at 725 files in 24m38s.
- **The cause was journald's rate limiter, and the thing it dropped was the measurement.** That run
  was emitting a `container exec` event per `podman exec` - about 1.7 KB each, because the
  linuxserver Jellyfin image's OCI labels carry its whole description - so journald hit its burst
  limit and discarded the script's own PASS lines. Counting them undercounted progress by 20x. **An
  instrument that is too loud silences itself**, and the noise and the signal go through the same
  pipe.
- `podman --events-backend=none` on the one call site fixes it: measured 0 events afterwards, and
  nothing here consumes an exec event. Local to the call rather than in `containers.conf`, unlike
  the `health_status` change - which was every container all the time and a far larger prize at
  47.3% of all journal bytes.
- **And `systemctl --user is-active` exits NON-ZERO for `activating`**, so every `is-active || break`
  poll loop written to wait for the sweep returned instantly and reported it still running. Four
  wait loops in a row measured nothing at all. Compare the STRING, not the exit code.

## The curl -K quoting trap, in the second file to pay for it

- **HTTP 400 on `bin/probe-credentials.sh`'s very first deployed run.** The Gandi request body was
  inline as `data = "{\"rrset_values\":...}"`, and curl's `-K` configuration does not unescape `\"`
  inside a quoted value - so the JSON was sent truncated at its first inner quote and Gandi refused
  a body that was not a body.
- **The lesson was already recorded and quoted twelve lines above the call.**
  `bin/jellyfin-watching.sh` carries it for the Authorization header: "unquoted is the only spelling
  with no quote character in it". Knowing a trap and writing the code that falls into it are
  different things, which is the argument for `data = @file`: it removes the question rather than
  answering it, because the config line then carries a path and no quotes at all.
- **The classification was right even though the request was wrong**, which is the only reason this
  was cheap. 400 is not 401, so the leg reported "not a refusal of the token, but not a write
  either" rather than blaming the credential. A probe that read any non-2xx as a dead token would
  have sent somebody to rotate a working PAT.
- Fixed and re-run: **HTTP 201**, the record written and removed, 31 days before the first renewal
  Caddy had scheduled.

## A finding is not a fault, and systemd had to be told

- **The first full library sweep put its own unit in `failed`.** It found 690 drifting files, exited
  1 as designed, and systemd read that as the job having gone wrong. Wrong in three directions at
  once: a permanent red unit on a host where `systemctl --user list-units --failed` is the fastest
  health check, `containers.failed_units` FAILing, and a FAIL in this battery is what
  `bin/reboot-host.sh` refuses to reboot on - so **a library needing re-transcoding would have
  blocked an OS security update**.
- `SuccessExitStatus=1` is the fix. The unit's job is to RUN the sweep, and a completed sweep that
  found something is it having run - the same sentence that made `media.keyframe_drift` and
  `media.verify_run` two checks, said to systemd instead of to a reader.
- **It covers the `die()` case too, correctly.** That path also exits 1, and the marker's
  `media_error` is what reports it - which is the check written for exactly that, and the reason the
  exit code was never the right thing for a unit to grade here.
- The general shape: **a script whose exit code encodes a FINDING cannot also use it to encode its
  own health**, and a `Type=oneshot` is graded on exactly that code. Anything here that reports
  findings on a timer needs either a success clause or an exit code reserved for "I could not run".

## The cap was written to bound calls and it bounded rounds instead

- **`FLEET_PR_MAX`'s own docblock described a filter nobody had written**, and said so for twelve
  days: *"only rounds this document carries whose state is not already terminal are asked"*. The
  selection was `[r for r in rounds if r.get("pr_url")][:FLEET_PR_MAX]` - every round with a pull
  request, in document order, truncated at ten - and `source_fleet` rebuilds its document from
  scratch every five minutes, resetting `pr_state` on the way, so there was no terminal state in
  memory to filter on either. Both halves shipped in one commit on 2026-08-28.
- **So the cap bounded ROWS, and the eleventh published round was never asked at all.** The board
  draws `FLEET_ROUNDS = 40`, thirteen of them carried a pull request, and indices 10 through 12 kept
  `pr_state: "unknown"` for ever - which `src/fleet.ts` draws as `published`, classes `unmerged`, and
  keeps permanently visible with no control on the row.
- **It reads as rounds RESURFACING, because that is exactly what happens.** #270 merged on
  2026-08-29 and was correctly hidden for as long as it sat inside the cap; #309 opened at 17:13Z on
  2026-09-10, pushed it to index ten, and it was back on the board that afternoon. Every new pull
  request pushes one more correct answer off the end. #252 and #250 had already gone the same way,
  and all three were terminal on GitHub the whole time - asked directly, one merged and two closed.
- **Nothing could see it, and the silence was structural.** `doc.note("github", ...)` is honest
  about the ten calls it made and says nothing about the rows it skipped; `sourceNotes` excludes
  `github` deliberately; and the board's own banner renders only when the leg FAILED, which it had
  not. A cap that excludes is indistinguishable from a fleet with nothing to report.
- **The fix is the filter the docblock promised.** `merged` is remembered for ever, because GitHub
  cannot un-merge; `closed` for a day, because a person can reopen and `pr closed` FOLDS the row
  rather than merely re-toning it; and `open`, a 404 and a call that raised are not answers at all -
  only a record of when the row was last asked. **The order is what turns the cap from a cliff into
  a rate limit**: longest-un-asked first, so a run that reaches ten delays a row by one run instead
  of excluding it for ever. Measured against a thirteen-row document: the tail is reached on run
  two, and the steady state falls from ten calls a run to one.
- **Carrying the stamps of rows the cap did NOT reach is the half that is easy to leave out.** Drop
  them and every one of those rows reads "never asked" on the next run, the order collapses back to
  the document's, and the starvation comes straight back with a cache sitting in front of it.
- **"Fails open" is about the ABSENCE of an answer and never about discarding one.** A merge read
  before a token lapsed stands with the whole leg dead: the round did merge, it was folded away
  before the credential went, and putting it back would invent an uncertainty rather than report
  one. `.env.sample`, `docs/dashboard.md` and the board's banner all said otherwise, and the banner
  had been contradicted by its own fixture since the day it was written - `github: {ok: false}` has
  always shipped beside a round reading `pr_state: "merged"`.
- **A 404 is neither an answer nor a failure, and only this change made it reachable.** The rotation
  touches old rows for the first time, and an old row is exactly the one whose pull request was
  deleted or whose repository a re-scoped token can no longer see - GitHub answers **404 rather than
  403** for the second. Calling either a failure would put "GitHub did not answer" on the board for
  ever over one dead row; caching it would make a scope change look permanent.
- **The writer may not raise and may not truncate on an absence.** It runs inside `source_fleet`
  BEFORE `doc.set("rounds", ...)`, so anything escaping costs the whole board its rows and draws the
  database as unreadable over a perfectly healthy fleet - and a `UnicodeEncodeError` is not an
  `OSError`, which `write_textfile`'s docstring already records as having been fatal once. An empty
  round list is a transient query as readily as an idle fleet, so it writes nothing rather than
  erasing every answer this collector holds.
- **`_fleet_pr_api` validated the SHAPE of a url and never its segments**, which the key derivation
  made worth closing: `..` built `/repos/../../pulls/1`, a path the server resolves somewhere else
  with this host's token attached. The owner and the repository are checked now, and the cache key
  is derived from the same parse - a key validated separately from the endpoint is a key that
  outlives the validation the endpoint enforces.

### The mandate had two signals and neither could say "not this one"
- **The fleet's whole mandate was `Pending` OR `priority != 0`**, both in `odoo.candidates()`'s
  domain, and both answer "is this work ready". Neither answers the question a person actually has,
  which is whether it is ready for an **unattended** round - a task can be perfectly triaged and
  still be one somebody means to steer themselves. There was no per-task way to say so: the only
  controls were the whole-fleet `intake` switch and `REVIEW_CAP`, and a round costs **$4.88 to
  $15.11** whichever kind it picks up.
- **The `Conduct` tag is ANDed onto that union and never replaces it**, so tagging is not a way to
  start untriaged work - a tagged row sitting in Backlog at priority 0 is still invisible. That
  keeps `candidates()`'s own "a fleet that took work from there would be inventing its own mandate"
  argument intact and makes the tag purely a veto a person attaches to one row.
- **The clause is in the DOMAIN and deliberately not in `shortlist`**, which is the one place this
  splits from the rule that refusals live in the pure function. `candidates()` is `limit=80` ordered
  priority-then-id, so narrowing in Python would let untagged rows spend the cap and starve a tagged
  task sorting past position 80 - the `FLEET_PR_MAX` defect, one entry up, in a second place. And
  **no clause in `judge_selection` beside the stage one for the mirror reason**: every row it can
  see was tagged when the pool was read, so it would count zero for ever and stop being reviewed.
- **A missing tag RAISES rather than falling back**, as `review_count()` refuses a project with no
  `Review` stage. The absent-`Pending` branch one line up already sets the direction - "the honest
  fallback is only starred work, never everything" - and for a tag the narrower way is nothing at
  all. Falling back to an unfiltered pool would turn one rename into a fleet that quietly takes
  everything, which is the single outcome the tag exists to prevent.
- **`project.tags` carries no `project_id`**, so a domain naming one matches nothing rather than
  fewer - and reads back as "the tag does not exist", which is now a refusal.
- **`select.md` has ranked category "by tag" since it was written and no tag ever reached it.**
  `candidates()` fetched `tag_ids` and `_candidate_table` dropped it, so that half of the
  instruction pointed at data the phase could not see for its whole life. The names are resolved
  onto the ROW rather than passed as a parameter, because `poll._intake_project` and `bin/conduct
  intake` repeat the same query sequence verbatim and would otherwise drift over a second call each.
  `Conduct` itself is stripped: every row on the list carries it, so it separates nothing.
- **`pool: 0` cannot tell an empty backlog from an untagged one**, and they are different problems.
  The dry run re-queries with the clause dropped and says how many are otherwise eligible - there
  and nowhere else, because a person is watching and the poll cycle never runs it.
- **No new check and no new series**, so the counted sentence in `conduct/marker.py` does not move.
  `agents.intake` grades the AGE of the stamp and never the string, and its own comment already
  names an empty pool as a legitimate `ok` reason - so a narrow tag cannot page anybody.

### The lever was named in three files and pulled in none of them
- `ci.artifact_store` breached at **53,659 MB of a 40,960 MB budget** and the advice it gave was
  spent: the window had already gone 30 -> 13 and 7 is a hard floor, so there was no smaller window
  to reach for. Both `bin/ci-artifacts-sweep.sh` and `docs/ci.md` named the real lever and both
  declined it for the same stated reason - *"an unverified assumption about what in upskald reads
  raw nyc output. Answer that question first."*
- **Answered by reading upskald's workflows rather than reasoning about them.** `-nyc` is fetched by
  exactly one consumer, `e2e-and-coverage-report`, in the SAME run minutes later; `artifact-fetch`
  defaults `run-id` to `github.run_id` and no workflow passes a foreign one; the outputs a person
  opens go to GitHub at `retention-days: 7`.
- **And the seven-day floor's own justification does not apply here.** The merge-time consumer that
  wants a pull request's LAST run is `coverage-baseline.yml`, which reads `actions/download-artifact`
  against **GitHub** artifacts at `retention-days: 30`. It never opens `$CI_ARTIFACT_STORE` at all.
- Measured over 106 run-attempts: nyc **53,638 MB**, blob 270, apicov 202 - **99.96%**. The whole
  store minus nyc is 472 MB for a fortnight of CI, so no single window could ever have fitted it.
  Two windows now: `*-nyc` at 3 days (floor 2), everything else back at the 30 upskald asked for.
  Three rather than seven because seven is 25 GB at the measured 7.07 runs/day and breaches again at
  the 17/day this store has been seen to do.
- **The price is whole-run granularity, for one class, and it is stated rather than left to be
  found.** Adding a second class means answering the same question again for that one. The deeper
  lever stays upskald's: 506 MB a run of raw Istanbul JSON compresses 10-20x.
- One removal loop for both passes, because two copies of `rm -rf` in a loop is two places for the
  prefix guard to be forgotten; it reports through a global, or `log`'s warnings fold into the count.
  The whole-run pass runs FIRST or `nyc_swept` counts what the run pass was about to delete anyway.

### The pin was in four places and the check read one of them
- `stacks/README.md`'s own row carries a FOURTH copy of the Windmill tag - the row whose entire job
  is to be what a person reads before bumping - and nothing asserted it. The lint leg compared three
  quadlets to each other and `update.pin_lag` reads `windmill-server.container` alone, so a correct
  three-file bump left the one piece of prose that misleads somebody quietly stale.
- **An empty extraction folded into `sort -u` would have PASSED**, having checked three files and
  called it four, so absence is its own `bad` arm. Negative-tested four ways; only the clean one
  passes.
- 1.792 -> 1.808, sixteen minors, no `BREAKING CHANGE`. What to watch is `agents.worker_lanes`,
  `agents.approvals_pending` and `agents.control_lag` - the three checks that query Windmill's own
  Postgres (`worker_ping`, `v2_job_queue`, `v2_job`) rather than its API, so a migration that moves a
  column surfaces there and nowhere else. All three still correct afterwards.

### The backlog had a name, a count, and no way to act on it
- `media.keyframe_drift` reported 690 of 725 for weeks. Three things blocked a re-queue and each
  fails SILENTLY: `skipIfHevcBelowBitrate` is 8000000 and the backlog is HEVC at ~4.5 Mbps, so every
  file would be stream-copied and MOVED, arriving with the identical broken grid and a green job;
  `aDelete` is `fileToDelete: originalFile`; and the libraries watch `queued/<type>` only while
  `filejsondb` drains to zero, so a file in `transcoded/` is invisible to Tdarr by construction.
- **It COPIES and never moves.** `transcoded/` keeps the old, playable file for the whole transcode
  and Tdarr's move node replaces it at the end - `fs.promises.rename()`, read out of
  `FlowHelpers/1.0.0/fileMoveOrCopy.js` in the container - so the replacement is ATOMIC and the *arr
  apps never see the file absent. Moving opens a window of tens of minutes in which a rescan marks
  the episode missing and invites a re-download. `--reflink=auto` makes the copy free on XFS.
- **The plugin recognises the siding BY PATH, which is why no flow changed.** A per-library variable
  through the flow's `inputsDB` costs a Tdarr UI edit plus a re-export, and `checkout.tdarr_flows` is
  wrong in git until both have happened. Not a codec or bitrate test either: nothing in `ffProbeData`
  says how far apart keyframes are, so "is this drifting" is not a question the plugin can answer.
- **A bad value for `skipIfHevcBelowBitrate` meant "re-encode everything", silently.**
  `parseInt(x, 10) || 0` turned a typo, an empty box or an unexpanded `{{{...}}}` template into 0,
  the documented spelling of *always re-encode*. Proved both directions against the real plugin.
- `keepRelativePath` is relative to the LIBRARY'S OWN watch folder, which is what lands the round
  trip back in place; a flat destination would have collapsed every series into one directory.
- `--bad-list` is a second output rather than a wider marker key - the marker caps names at ten
  because `status.json` is read whole by the dashboard - and is written only by a run that FINISHED,
  because its consumer copies files from it.
- `media.rework_stuck` grades the AGE of the oldest file and not the count, because a failed Tdarr
  job leaves no failed unit and no unhealthy container: serving is what `tdarr-node-01` is probed for.

### A three-day deadline had a once-a-week way to meet it, and the deploy command applied it
- `deploy.image_age` gives a staged CRITICAL advisory three days; the only unattended path was
  Sunday. `ESCALATE_STAGED_D` relaxes the ENCODER gate and never added a window. A timer cannot be
  conditional, so the calendar widened to `Mon..Sat 06..09:00` and the SCRIPT refuses.
- **06 and not 05, which is the half that is not obvious.** Four timers were placed at 05:20-05:40
  SPECIFICALLY to sit outside this window while it was Sunday-only - `verify-segmentation` Tue 05:20,
  `verify-restore` Wed 05:30, `verify-restore-offsite` Mon 05:30, `verify-media` Thu 05:40 - and
  three say so in their own headers. Starting at 06 preserves what all four were placed for, at the
  cost of one attempt.
- **The first version of the gate passed the NO-critical case**, which is the unsafe direction:
  `case "${adv_critical:-0}"` defaults inside the case EXPRESSION and assigns nothing, so an absent
  `SecAdvisories` line left it empty, the bare `[ -eq ]` failed with "integer expected", and with no
  `set -e` the gate fell through and PROCEEDED. Same shape as the `boot_free` guard forty lines down,
  which this file already carried a note about. Only driving BOTH directions found it.
- **`git pull && systemctl --user daemon-reload` is the deploy command, and it rebooted the host.**
  One second after the reload that added the calendar, the service started and applied the update -
  at 00:46, outside every window the timer declares. Every gate it passed it passed correctly, so the
  outcome was right and the timing was nobody's decision.
- **The mechanism is UNEXPLAINED and the fix does not depend on knowing it.** `Persistent=no`
  confirmed on the live unit, no clock step, nothing `Wants=` the service, the timer its only
  declared activator - and a throwaway timer built to the same shape (a second `OnCalendar` added by
  a reload, `Persistent=false`, `RandomizedDelaySec=10min`, already triggered once this boot) did NOT
  fire, twice. The `Persistent=true` catch-up trap is NOT what happened. The timer comment asserting
  otherwise was written and falsified within the minute, and is corrected in place.
- **A window is a window, whatever started the unit.** The gate now refuses outside the hours the
  timer declares, which covers this, a person running `systemctl --user start` at the wrong moment,
  and whatever the real mechanism turns out to be. Recorded as `outside_window` rather than skipped,
  unlike the weekday no-critical case, which is the absence of work. `10#$hour`, or `08` and `09` are
  invalid octal.
- `HOME_SERVER_DOW` and `HOME_SERVER_HOUR` exist for `HOME_SERVER_STATUS_JSON`'s reason: without them
  the Sunday branch is unreachable six days a week and the weekday branch on the seventh, so half the
  gate is a branch nobody has seen run whichever day it is tested on.

### Five CI lanes, and the agent fleet turned off to pay for them
- **2026-09-29: lanes 4 and 5 were added on `app-agents.slice`'s cores (`0-1`, `2-3`) and its
  ceiling**, so the fleet is off on purpose: conduct DISABLED (a symlinked unit file cannot be
  masked), the four Windmill quadlets MASKED (a generated unit ignores `disable`).
- **`disable` on a LINKED unit deletes the link**, so conduct read `not-found`; relinked, a
  not-enabled linked unit reads `linked` and never `disabled`. The predicate is "not `enabled`". The two slices
  reserve the same 14,592M they did before, in one slice.
- **`4 + (LANE-1)*2` gives lane 5 CPUs 12-13**, which this 12-core host does not have, so the lane
  CPU map in `bin/github-runner.sh` is explicit now. A formula that held for three is not evidence
  about five.
- **Lanes 4 and 5 refuse to run while `home-server-conduct.service` is enabled** - exit 3, checked
  at start and every idle cycle, never mid-job - so turning the fleet back on cannot silently put
  both on one cpuset. `bin/verify-host.sh` reads the same predicate, turns agents.* warns into notes
  while it holds, and leaves masked quadlets out of `containers.units_active` and
  `update.policy_count`, both of which would otherwise have FAILed and paged `CheckFailing`.
- **The slice now binds before the lanes.** Five at scope `MemoryHigh` is 14,080M against 12,032M,
  and at `MemoryMax` 3,328M short rather than 768M, so a slice-level OOM kill choosing across lanes
  is reachable once four heavy jobs coincide. Five lanes at 20 GB also took
  `capacity.var_commitment` past 100%, so `GITHUB_RUNNER_LANE_MAX_MB` defaults to 16,384.

### The domain was one variable, and five things were not in it
- **2026-10-02: every public name moved from `avanserv.com` to `avanserv.me`**, a zone this host has
  to itself - the old one also carries a different machine at its apex and the household's mail.
  `DOMAIN` in `secrets/env.sops.env` carried the Caddyfile, Tinyauth, ntfy's `base-url`, Prometheus'
  external URL, Windmill's `BASE_URL`, conduct, the Gandi probe and the `ingress.*` checks. The
  dashboard followed with no rebuild: `links.ts` derives every sibling from `window.location`.
- **`POCKETID_APP_URL` is a SECOND literal and does not follow `DOMAIN`.** Left behind, Tinyauth
  sends the browser to the new `id.` while Pocket ID still validates the old origin.
- **A passkey is bound to the hostname.** The relying-party ID is `id.<domain>`, so every enrolled
  credential is dead on the new name while every admin route sits behind one. The way back in is
  `podman exec pocket-id /app/pocket-id one-time-access-token <user>`, and the rollback is reverting
  `DOMAIN` - the old credentials are still in the database and work again at once.
- **The OIDC callback is a row in Pocket ID's database, not a line in a quadlet.** Tinyauth's half is
  env-driven and moved by itself; the client's `callback_urls` did not. It is a LIST, so the new URL
  is added beside the old one BEFORE the cut, while the old passkeys still open the admin UI.
- **A Gandi PAT is scoped per domain, and LISTING a zone is not access to it.** The token's
  `GET /livedns/domains` named `avanserv.me` and every call on that zone answered 403 `NoRight`.
  Found from the workstation before the cut; found by Caddy it is fourteen failed validations.
- **The `--routes` battery hardcoded the domain** twenty lines below a comment refusing a second
  list, so it would have gone on proving the old names green. It reads `DOMAIN` now. Its host list
  is still by hand and still lacks `bazarr` and `metrics`.
- **`ingress.cert_expiry` and `ingress.renewal_due` walk every `.crt` in the store**, not the live
  site blocks, so the abandoned `.com` certificates start warning at the renewal time Caddy chose
  for them (2026-10-10) unless their directories are removed first. `fakerr` had been an orphan
  there already, which is where "fifteen certificates" against fourteen site blocks came from.
- **A wildcard CNAME took the ingress down for fifteen minutes.** `*.avanserv.me` ->
  `avanserv.duckdns.org` resolved every name and looked like fourteen records saved. It also
  answers `_acme-challenge.<host>.avanserv.me`, so certmagic's propagation check got a CNAME,
  followed it, and asked `duckdns.org`'s nameservers for a TXT record they will never carry:
  `querying authoritative nameservers: dial tcp ...:53: i/o timeout`, or `timed out waiting for
  record to fully propagate - last error: <nil>`, on all fourteen. The error names an AWS address
  and neither the wildcard nor DuckDNS. Nothing reached Let's Encrypt, so no rate limit was spent.
- **The fix is an explicit CNAME per name**, because a wildcard does not match beneath a name that
  exists: `_acme-challenge.id` is NXDOMAIN the moment `id` has a record of its own. The wildcard
  was then deleted, or a new service would resolve and be unable to get a certificate.
- **The retry failed a second, unrelated way**: after a failure certmagic proves the next attempt
  against the STAGING CA first, and production's validators then read a TXT value that was not
  production's - staging's, seconds old, is the reading that fits, and it was not confirmed by
  comparing the two - `During secondary validation: Incorrect TXT record ... found`, one real failed
  validation per name against a limit of five an hour, and `job failed` with no further retry.
  The zone held no stale record at all. A restart of Caddy some minutes later goes straight to
  production and issued all fourteen in under three minutes.
- **`avanserv.me` is eleven characters and `ROUND_REDACT_MIN` is twelve**, so the domain stopped
  being redacted from round transcripts. It is public; noted rather than changed.
- Left on the old name deliberately: `ODOO_URL` and every Odoo link (the other machine),
  `AUTH_WHITELIST` (an email address), `avanserv.duckdns.org`, the GitHub organisation, and the SSH
  key comment in `host/butane/`. Never replace bare `avanserv`.

### The repository was renamed, and a redirect hid four places that kept the old name

- **`avanserv/upskald` became `avanserv/avanserv` on GitHub and nothing here broke**, which is the
  trap: fetch, push and every stored link follow GitHub's redirect, so the old name was live in
  four places with every signal green. Followed through on 2026-10-06. conduct's `repo` and `slug`
  (`conduct/config.py`), `AGENTS_REPO_SLUG` here, and the bare mirror's `origin`, which was baked in
  when `conduct mirror` first cloned it and which no later run rewrites - `git remote set-url`, by
  hand, on `cache/conduct/mirrors/upskald.git`.
- **A redirect is a courtesy with an end date**: GitHub drops it the moment anything else is
  created under the old name, and every one of those four then fails as `repository not found` -
  the message this host already knows as "wrong key".
- **`AGENTS_REPO_SLUG` and `.env.sample` must move in ONE commit.** `secrets.rendered_documents`
  exempts the slug only because `.env.sample` publishes the identical value; a half-done change is
  a permanent FAIL, and a FAIL is what the reboot window refuses on.
- **Stored `pr_url`s keep the old name for ever**, and `_fleet_branch_url` compares the slug against
  them - so the slug was NOT wrong before the flip, and flipping it withholds the branch link on
  every historical round that carries a pull request, with the collector saying so on stderr each
  run. Accepted rather than fixed: the pull request link is untouched, most of those branches are
  merged and gone, and rewriting conduct's state database to tidy a link was the worse trade. Had it
  been left, the first NEW pull request would have tripped the same withhold in the other direction.
- **Left on the old name deliberately**: the `upskald` project key, `mirror: upskald.git`, the
  `upskald_deploy`/`upskald_push` key files and every `upskald-*` worktree id, because conduct's
  state rows are keyed on them; the application is still called upskald, so the prose that names it
  is right; and the dated measurements (`avanserv/upskald#249`, `#252`) are what was true when taken.
- Not affected, and checked rather than assumed: the CI lanes register against the ORGANISATION, and
  the deploy keys and both PATs are bound to the repository's id, not its name.

### The second caller Jellyfin 12 broke, four weeks after the first was fixed

- **Nobody could sign in to Jellyseerr from 2026-09-09 to 2026-10-06, and the container was healthy
  the whole time.** Jellyfin 12 ships `EnableLegacyAuthorization=false`; Jellyseerr 2.7.3 sends
  `X-Emby-Authorization` on sign-in and `X-Emby-Token` on its sync, so the first answered **400**
  and the second **401** every five minutes for 27 days. The same event already has an entry -
  "A major version arrived through `:latest` and only the callers broke" - and that fix covered the
  callers THIS repository wrote. Jellyseerr is a caller somebody else wrote.
- **Its health probe asks Jellyseerr about Jellyseerr** (`/api/v1/status`), so no unit failed, no
  container went unhealthy and nothing paged. Its own log printed the sign-in failure as
  `[error][Auth]:` followed by nothing; the 400 is one debug line above it.
- **The rolling major tag is what held it still.** `:2` was the one image here pinned to a major,
  on purpose, and 2.7.3 (August 2025) was the project's last release - it merged into Seerr. A pin
  on an abandoned image is a pin on the version that breaks when its neighbour moves.
  `ghcr.io/seerr-team/seerr:v3` now; the unit, container name, port and config path are unchanged,
  so nothing else in the repository moved.
- **Seerr's own user is `node`, uid 1000, which under rootless Podman is a SUBUID** and cannot read
  `config/jellyseerr`. Upstream's migration guide says `chown -R 1000:1000`; here that would hand
  the tree to an id `core` cannot back up. `User=0:0` is the same statement `PUID=0` makes for the
  LinuxServer images. Measured: 3.5.0 starts as root and migrates a 2.7.3 config unattended.
- The settings and database migration is one-way, so `config/jellyseerr.pre-seerr` was copied
  aside first. An image rollback cannot un-migrate it - Pocket ID's lesson.
- **Proved without a real password**: a bogus sign-in now gets Jellyfin's `Unauthorized` (it read
  the header and refused the credentials) where it used to get `Bad Request`, and the 16:25 sync
  ended `Recently Added Scan Complete`.

### The siding existed, three films were in it, and Tdarr had never heard of it

- **`home-server-requeue.service` was `failed` for 23 consecutive nights** and
  `containers.failed_units` FAILed on it - a FAIL being what the reboot window refuses on. It
  refused because the rework siding held three files, copied on 2026-09-13.
- **They were never going to leave: Tdarr had four libraries, all on `queued/`.** The one-time
  setup in `docs/media-pipeline.md` was skipped and the directory was created anyway. The script's
  guard said, in words, that a directory nothing watches would swallow the files - and tested
  `[ -d ]`. It asks Tdarr for its libraries now, and unreadable refuses.
- **`media.rework_stuck` said "a job failed and left it" and no job had ever started.** A note
  whose message asserts one cause sends its reader to Tdarr's Jobs tab, which was empty.
- **A hold is a finding, not a fault**, the same sentence as `verify-media`'s `SuccessExitStatus=1`
  one unit over: the siding refusal exits 3 and the unit lists it. `SuccessExitStatus=0`, which is
  what the unit carried, is a no-op that reads like a decision.
- **The libraries were created through `cruddb`, not the UI**: each `queued/<type>` row cloned as
  `avsRework_<type>`, and its **seventeen** `VariablesJSONDB` rows with it. The docs' table named
  three variables; the flow reads the bitrate ladder from the library too, so a hand-made library
  with three would have encoded at whatever an empty template parses to. A library inserted that
  way is not scanned until asked: `POST /api/v2/scan-files`, `mode: scanFindNew`.

### A flag that never reached its unit hid three defects behind it

- `backup.restore_synthetic_server_age` said the weekly timer "writes it with `--synthetic`" and
  the unit's `ExecStart` had never carried the flag. Adding it would have changed nothing good:
- **The script wrote the synthetic stamp INSTEAD of the ordinary one**, so the flag would have
  traded one stale check for the other. A synthetic run is a superset and writes both.
- **`backup-server.sh` rewrites the state file whole at 03:00 and its carry-forward pattern was
  `^restore_verified_`** - the synthetic key has the word in the middle, so it would have been
  erased the night after it was first written. Third time for that block; the rule it states is
  "name every key that has to survive".
- **It restored a postgres 17 dump into `postgres:15-alpine` with every line sent to `/dev/null`**,
  then, at 17, shelled out to `su-exec`, which that image no longer ships. And `psql` exits 0
  through any number of errors: a cluster initialised as `postgres` refuses every `GRANTED BY
  windmill` in a dumpall and still "passes". It runs as the image's `postgres` user, initialises
  under the real superuser's name, and asserts on **tables in the restored database** - 182.
- The throwaway containers carry `io.home-server.ephemeral` now; they did not.

### A check that warned about a thing nothing was running

- `update.pin_lag` warned for a week about Windmill being sixteen releases behind while all four
  Windmill quadlets were masked with the fleet. A bump made then runs its migration unobserved on
  the day the fleet returns. It is a note while conduct is not enabled, and the bump is a step in
  `host/systemd/README.md`'s "AND BACK ON".

### A runner that never updated itself, and a rebuilt seed that never reached a lane

- **From 2026-11-05 no CI job ran for four days.** Every lane polled as 2.336.0 with
  `disableUpdate=true`, GitHub answered 403 *"Runner version v2.336.0 is deprecated and cannot
  receive messages"*, the runner exited, and the lane minted a new registration every ~35 s. Unit
  active, heartbeat fresh, every mint a 201: no check moved.
- **The design rested on a self-update that does not happen.** Six files said a just-in-time
  configuration carries no `disableUpdate`, so the runner would update itself into its writable
  tree and the image's `ARG` was only a seed. Measured, it polls with the flag set. The seed is the
  running version.
- **A rebuilt image never reached a lane anyway**: the driver seeded only when `runner/run.sh` was
  absent, so the fix was deleting every lane's tree by hand. It re-seeds against the image's
  `io.home-server.runner-version` label at the top of every cycle now, keeping `_work` and `_diag`.
- **`ci.runner_version` called "behind upstream" a note for ever**, on the same premise. The build
  tracks upstream through `bin/runner-release.sh`, the check warns past two weeks behind, and
  `ci.runner_refused` reads the runner's own refusal line out of `_diag`, so the failure is
  graded rather than inferred. The driver backs off from the third quick exit.

### A required parameter answered with a bare 400, and a domain move the store outlived

- **qBittorrent 5.3 made `shareLimitsMode` a required parameter of `torrents/setShareLimits`**, so
  `bin/apply-seeding-policy.py` was refused with a bare HTTP 400 from 2026-10-23 for nineteen days
  and no torrent was promoted past the floor. `requireParams` lists all six; the accepted values
  are `Default`, `MatchAny` and `MatchAll`, and anything else silently falls back to `Default`.
  It sends `MatchAny`, which is what every earlier version did.
- **`ingress.cert_expiry` and `ingress.renewal_due` graded every certificate in Caddy's store**,
  and the store outlives the Caddyfile: after the move to `avanserv.me` the fifteen `avanserv.com`
  certificates stayed on disk unrenewed, by design, and read as a renewal failure with a cert
  expiring. Both now grade only the names a site block serves, derived from the same Caddyfile
  extraction `ingress.cert_coverage` uses; the rest are counted in the message.

### The disk that did not mount, and eight boots blamed on the OS

- **The media filesystem's XFS log was unreadable from the 2026-12-06 reboot**: `Log inconsistent
  (didn't find previous header)`, error -117, on kernel 7.3.4 and on the 7.2.11 that had unmounted
  it cleanly 34 seconds earlier. SMART was clean and `xfs_repair -n` found no metadata damage, so
  `xfs_repair -L` lost nothing. The cause is unknown. Take an `xfs_metadump` and a look through
  `mount -o ro,norecovery` before `-L`, and unmount and remount before trusting the result.
- **`storage.media_mount` is graded under `--greenboot`, so a data disk red-boots the OS.** It
  failed on both deployments, so the rollback could not help: eight boots, 56 build containers
  interrupted mid-run, then `boot_counter=0`, which holds every later update.
- **Containers that started over the empty mountpoint keep it.** After a late mount, restart every
  unit binding `DOCKER_VOLUME_MEDIA`, then recheck torrents reading `missingFiles`.
- **Alerts fired for thirteen days and reached nobody.** ntfy was healthy and publishing, and its
  own stats line read `subscribers=0`. Nothing here measures the last hop.

### `isolate=true` stopped covering published ports, and the fix loaded nothing

- **Netavark 2 accepts DNAT-marked packets ahead of its isolation chain**, so any segment reached
  Caddy and Jellyfin at the host's LAN address, from before 2026-11-24. `169.254.1.2`, pasta's
  mapping of the host, reached every published port and sshd as well, and no probe had dialled it.
  `apps/netns-guard/` drops both. See `docs/networking.md`.
- **`nft -f - < file` from this checkout reads nothing and exits 0**, with no AVC. A pipe works. The
  first version checked that its table existed, which an earlier load satisfied; it counts live drop
  rules now.
- **An open TLS port reads as dropped through rootlessport**: the connection outlives `nc`'s EOF, so
  `timeout` returns 124. Probe port 80 on that path.

### Good downloads that read as dead for three months

- **The port push logged in first and gave up without a cookie**, and `LocalHostAuth=false` never
  issues one, so from 2026-09-13 qBittorrent listened on a port the VPN no longer forwarded.
- **Unbound from `tun0`, it announced on `eth0` too**, where the kill switch answers `Operation not
  permitted`. Symptom: 0 DHT nodes, `firewalled`, and `stalled with no connections` on torrents
  whose trackers counted 4,566 seeds. Binding it took eight of them to 20 MB/s within a minute.
- **`bin/clear-stalled.py` would have blocklisted all of them**, and its list also holds finished
  downloads an *arr refused to import. Read `torrent.port_forward` before running it.
- **`bin/remediate-findings.sh` keyed on two check ids that did not exist**, so neither repair could
  fire. One check exists now; the other step only ever printed a list and is gone.

### A subtitle that could not be picked because the cast started without one

- **The Chromecast receiver registers subtitle tracks only when one is already selected at load.**
  `createStreamInfo` in jellyfin-chromecast's `src/helpers.ts` returns early on a null
  `subtitleStreamIndex`, in 1.3.2 and on `master` on 2026-12-19, so a later pick activates a track
  that does not exist and nothing reports it. Subtitle mode Smart with English audio is how a cast
  starts with none. The workaround is `Always Play`. The tell in Caddy's log is a cast with no
  `Subtitles/<n>/0/Stream.vtt` request at all.
- **Once tracks are registered the receiver requests every language at once**, and Jellyfin extracts
  them on demand by reading the whole mkv: 31s and 45s measured, against 0.1s for an external
  `.srt`. The Subtitle Extract plugin does it nightly at 01:30 Brussels, capped at six hours. It
  ships with **no trigger**, and `IncludeGraphicalSubtitles` is off because image subtitles are
  large and the output lands in `config/`, which is backed up. Both settings are Jellyfin state and
  nothing in git holds them.
- **A cast that stops can leave a receiver that still looks alive.** On 2026-11-29 segments and
  progress reports ceased at 20:50:36Z with every request a 200, and `/Sessions/Playing/Ping` went
  on for about fifteen minutes. The access log cannot tell that from a pause: only `IsPaused` in
  `/Sessions` can, and it was not being recorded. The cause is not established.
