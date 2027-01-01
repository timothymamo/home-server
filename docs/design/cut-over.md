# The cut-over

The move of the host from the old setup to this repository ([PRD #16](../../prds/16-cut-over-and-decommission.md)).
The maintainer's procedure is [Cut over from the old setup](../guides/cut-over.md); this page says why it runs
as it does. Step numbers are the guide's.

## The order is the safety

The host play runs first, the restore second, the services play last, so no stack starts on an empty folder:
wg-easy would open its setup wizard to whoever reaches its UI first, and InfluxDB would initialise a new
database. The restore marker, `/etc/home-server/restore-pending`, which `bootstrap.sh --pull --host-only`
creates (step 8), keeps the backup from running at all in between: a backup during a part-done restore would
`rsync --delete` from the NAS every file not yet restored. It stays until step 17
([the ansible-pull flow](ansible-pull-flow.md#bootstrap-once-per-install-by-the-maintainer)).

The services are down from step 4 until step 17's full run: the window holds the reinstall, the whole appdata
restore and the first pull of every image. The guide's `<...>` placeholders are typed as real values, never as
shell variables, which would be empty in the host's shell. A variable appears only where a block sets and reads
it itself, as in steps 3, 10 and 21. Step 3's `paths` and `have`, in the old host's zsh, and step 10's `paths`,
in the new host's, are arrays because both users' login shell is zsh, which does not split an unquoted `$paths` into words,
and `"${paths[@]}"` (and step 3's `"${have[@]}"`) gives one word per element in zsh and bash alike.

## Rollback

Until step 7 wipes the old disk, every step has its own rollback: the old setup still runs, or `docker compose
start` brings it back. The old containers are stopped, never removed (`stop`, never `down`), so their anonymous
volumes stay and `start` brings them back. From step 7 on, the rollback is the old setup reinstalled from the
last NAS copy (the old README's `root-install-script.sh` copies the config back from the NAS), with InfluxDB's
configuration copied back from step 4's folder. Nothing of the new host's is
needed for that: the snapshot, the old backup folder and step 4's copy stay on the NAS untouched until the
maintainer drops them.

## Values written out

`users_service_uid`, `users_service_gid` and `users_appdata_gid` are written out in `main.yml` even though
they equal the `users` role's defaults, so a later change of a default never moves the host's ids. The
`compose_stacks` role refuses, before it writes anything, every variable an enabled stack's Compose file reads
that neither the stack's `compose_stacks_env` nor the role itself sets (`PUID`, `PGID`, `APPDATA`,
`DOCKER_GID`), naming the stack and the key, so a missing key stops the run instead of reaching Compose as
empty; step 1 compares the keys all the same, so the run does not stop on a key at the cut-over. The role also
refuses pinned subnets and fixed addresses outside the rules step 1 checks (outside Docker's pool
`172.16.0.0/12`, the docker role's `default-address-pools`; no overlap; Traefik's address outside the IP range;
no network, gateway or broadcast address), naming the variable, never the value. `HOME_SUBNETS` holds wg-easy's
two addresses on the WireGuard network (`WG_ADDRESS_V4/32`, `WG_ADDRESS_V6/128`), never its whole subnet or a
Docker gateway (#148, [the security model](security-model.md#how-a-wireguard-client-reaches-a-home-only-name)). A subnet inside `172.16.0.0/12` moves to a private range the home network
does not use (for example a `/24` of `10.0.0.0/8` or `192.168.0.0/16` the router hands out nowhere). The inventory of the mini-PC was taken once, so step 1 compares what runs
now with it.

The router's forwards are written down before anything changes (step 2), so step 18 can compare and a rollback
can put them back; the list holds real data and stays outside the repository.

## Checking the values before step 4

A value the home inventory lacks would otherwise show up only on the host, at the first apply, after step 4 has
stopped the old setup: the services would stay down while the maintainer adds it. `make check-home-values`
(`dev/check-home-values.sh`, issue #121) runs on the Mac at the end of step 1, while the old setup still runs,
and reads `main.yml` and `secrets.sops.yaml` together. It reports:

- a value neither file sets: each role variable a role's tasks test with `is defined` that has no default, no
  play variable and no value in `playbooks/group_vars/all.yml` (the ids `playbooks/services.yml` passes to
  `compose_stacks` are not the inventory's); each variable a play's `vars:` read, unless the plays' vars or
  `playbooks/group_vars/all.yml` set it, never covered by a role's default, which another play cannot see
  (#145, [roles and playbooks](roles-and-playbooks.md#values-more-than-one-play-reads)); each
  `compose_stacks_env.<stack>.<KEY>` a stack's `compose.yaml` reads, by the same scan as the `compose_stacks`
  role's own check on the host (the two stay in step); each secret file a stack's `secrets:` lists; and the
  cut-over's own values from step 1, which a role default would let pass (the ids, `backup_destination`, the
  pinned subnets and IP range, `HA_SERIAL_DEVICE`, `MEDIA_ROOT`, the monitoring stack's
  `compose_stacks_secret_file_groups`, and the restore's two lists, set and not empty), and each secret file
  entry's `content`, `owner`, `group` and `mode`;
- a key of `main.yml` that belongs in the encrypted file: secret-named by `dev/secret-vars.sh`'s rule at any depth
  (the two share `dev/secret-name.sh`), or a top-level key of real data `inventories/example/` marks "Encrypted";
- a key set in both files;
- a placeholder left in a value: `changeme` (in any case), `example.com` or a documentation address
  (`192.0.2.`, `198.51.100.`, `203.0.113.`);
- once none of the above is found, every check the `compose_stacks` role makes on the values without the host
  (`HOME_SUBNETS` against the shared networks, Docker's pool and the wg subnet, the fixed addresses inside their
  subnets and outside the IP range, the secret files' owner, group, mode and content, and the rest), as `rule:`
  lines naming the keys: the role's own checks, run on the Mac ([compose stacks](compose-stacks.md#the-value-checks-on-the-host-and-on-the-mac),
  #157).

`inventories/example/` is not the list of what is required: it sets test-only values and values that repeat a
default, so the check derives what is required from the roles and stacks themselves, with short hand lists for
what cannot be derived.

It reads YAML with [yq](https://github.com/mikefarah/yq) (mikefarah's v4, `brew install yq`), the maintainer's
choice: a parser, not the line-based text matching of the lints, since the decrypted file's nesting decides what
a key is. Where yq is not on the PATH (the VM, CI), `dev/yq.sh` fetches a release pinned by version and SHA-256,
as `dev/gitleaks.sh` does, and checks the cached copy's SHA-256 again on every use. The maintainer's run, which
hands yq the decrypted text, uses only the yq on the PATH and stops, asking for `brew install yq`, without it:
never a binary from the workspace's cache. The compose_stacks role's checks also need an `ansible-playbook` of
ansible-core 2.19 or later on the PATH (`brew install ansible` on the Mac; the pinned install of
`tools/requirements.txt` in the VM and CI), whose Python runs `dev/check-home-values-rules.py`; without it the
script stops and says so.

It prints key names only, never a value, and discards yq's own error messages, which can quote the input, for a
message of its own that names the file: its output may be pasted into an issue or a log. `sops decrypt` writes
into a shell variable, never a file, so nothing decrypted is left on the disk. Agents never run it: they never
decrypt. Its tests (`.github/scripts/tests/check-home-values-test.sh`, in `make check`) run its test-only
options on made-up fixture files.

## The old host's anonymous volumes and executable files

Paths an image declares as a volume that the old Compose file does not bind-mount live in anonymous Docker
volumes: they are not in the appdata backup, and the reinstall removes them. One is known: InfluxDB's
configuration folder, `/etc/influxdb2` ([#12](../../prds/12-monitoring-stack.md#decisions-and-open-questions)),
which the new host mounts from `/srv/appdata/influxdb2-config`. Step 4 copies it to a folder **outside** the
old backup folder, because the old backup's `rsync --delete` would remove it from inside. Its `influx-configs`
holds InfluxDB's operator (all-access) token in plain text, which is why step 22 rotates that token, and why
the copy on the share is removed once the maintainer no longer means to roll back (the rollback needs it). The
snapshot of step 6 holds a copy too: once the token is rotated, the old one grants nothing.

The old backup keeps no execute bit (the share's `file_mode`) and holds no `.home-server-executables`, the list
the new backup writes for later restores, so the first restore takes its executables from
`backup_restore_executables` alone; the host play writes that list to `/etc/home-server/restore-executables`,
which is why its commit must be merged before step 8. Step 3 lists only files that start with `#!` or are ELF
programs, in the layout's paths, outside `.git` and ESPHome's `.esphome` cache: the old tree holds thousands of
files with an execute bit, most of them never run.

## The final backup and the snapshot

The final backup runs with the services stopped, so the copy is consistent. The dry-run `rsync` of step 5
lists what would still be copied, so an empty answer means the backup is complete. The restore reads from a
snapshot or copy taken on the NAS (step 6), never from the folder the backup writes to, and the
[unmapped folders](ownership.md#unmapped-folders) stay in that snapshot until each is kept or dropped (A13).
Many NAS show snapshots read-only in a folder of the share (`#snapshot`, `.snapshot`, `@snapshot`).

## The restore source and the restore

`home-server-restore` copies its whole source, so step 10 gives it a source, `restore-source`, that holds the
[restore mapping](../../prds/16-cut-over-and-decommission.md#restore-mapping)'s paths and nothing else: one
per volume source of the old Compose file, the [appdata layout](compose-stacks.md#appdata-layout)'s rows.
`fail2ban-run` is not restored (a runtime socket folder, a named volume now), `influxdb2-config` comes from
step 4's folder, and `traefik-logs` holds logs only, so it may be missing; step 10 then creates it empty,
since the restore refuses an exception whose path its source lacks (#157). The backup share is root's alone,
and its first access mounts it.

Step 10's copy reads the snapshot and writes `restore-source` over SMB, both on the NAS, so every byte goes
NAS to host to NAS; step 11's restore then reads it all over SMB again. Plex's folder alone holds a great many
small files, each one an SMB round trip, so this is slow. The restore takes any source outside its target, so
the guide offers two faster ways: run step 10's copy on the NAS itself, over ssh, and stream the restore
source to the host's local disk with `tar` over ssh, one stream instead of a round trip per file, then
restore from that local copy. ssh to the NAS asks for a password: an ssh agent that offers many keys first
is refused with `Too many authentication failures` before the prompt, so the guide turns public keys off for
those commands (`-o PubkeyAuthentication=no`).

The restore sets every owner without following a symlink ([ownership plan](ownership.md#restore)), which `cp`,
`rsync` alone or a `chown -R` would not. The exception list grants no group write and no uid 1000 (the admin
user), so the two `find`s of step 11 print nothing on a good restore. The backup share shows every file with its
mount's `file_mode` (`0600`), so the restore gives every file `0640` (the appdata group reads it) and
`u+x,g+x` (`0750`) to each file of `backup_restore_executables`; its log names each entry it skipped (missing,
a folder, a symlink). A restored file's execute bits come only from that list (and, on a later restore, the
backup's `.home-server-executables`): the restore strips every execute bit a source file has. The exceptions
then set their own modes over that, and every exception sets one, so no file below an exception keeps an
execute bit (the exception's mode is the whole mode); below `traefik` and `fail2ban-ui` (`u=rwX,go=`) every file
is `0600`, which the group does not read, which is why step 11's second mode check leaves them out. A file
the list missed must also be added to `backup_restore_executables`, or the next restore strips its execute bit
again; a file below an exception needs its chmod after every restore.

InfluxDB's configuration (step 11) follows the [restore's](ownership.md#restore) order: modes first, while the
copy is still root's (folders `2750`, files `0640`, the mode the restore gives a non-executable file), then,
last, the owner, handed over by `find -P -depth`, a folder after everything it holds. Once a folder belongs to
the service account, no command changes anything through it again.

## Before any stack starts

- **wg-easy** with an empty `/srv/appdata/wireguard` opens its setup wizard to whoever reaches its UI first.
  Release 15, the one the proxy stack pins, keeps its database in `wg-easy.db` there (#78).
- **Authelia** merges its configuration files, and the proxy stack's policy file
  (`stacks/proxy/authelia/access-control.yml`) is the only source of `access_control` and `regulation` (#11),
  so both keys come out of the restored `configuration.yml`.
- **Home Assistant** sees Traefik at its fixed address on `proxy-net`, `TRAEFIK_PROXY_NET_ADDRESS`
  ([#14](../../prds/14-home-automation-stack.md#decisions-and-open-questions), #81), so `http.trusted_proxies`
  lists that one address and nothing else, never a subnet or the home subnets. Current Home Assistant no
  longer reads `http:` from `configuration.yaml` (#145): it migrated the old block into its own storage once,
  and the setting now lives in its UI (Settings, System, Network). `check_config` still parses the YAML, so a
  check on the file passes while the old, migrated proxy setting stays in effect. So the guide sets Use
  X-Forwarded-For and the one trusted proxy in the UI, reached directly on the host's port 8123 (Home
  Assistant is on the host network, so that port needs no proxy), removes the `http:` block so the file
  claims nothing it does not do, and checks Home Assistant's own log.
- **The backup destination.** #15's role does not create `backup_destination`, and its script refuses a missing
  one, so step 15 creates it with the share mounted, before the marker is removed and so before the first
  backup. The `findmnt` line is the form the backup script uses to check the destination is on the share
  ([#15](../../prds/15-backup.md#decisions-and-open-questions)): it must name the cifs mount, never `autofs`. A
  new folder means the first backup copies into an empty folder and deletes nothing in the old backup folder,
  which keeps the unmapped folders. Keeping the old folder instead, the first backup meets the unmapped folders
  as files its source lacks, so its `rsync --delete` stops at `backup_max_delete` (`1000`) and fails: hence the
  fallback of raising it for one run.
- **The shared networks.** Docker is not installed before step 17, so normally no shared network exists and
  the full run creates `proxy-net` and `media-net` on their pinned subnets, `proxy-net` with its IP range. Only
  where Docker ran before (a full run started earlier, then rolled back) can one exist without its pinned
  subnet, or a `proxy-net` without its IP range (one created before #91 has none); the `compose_stacks` role
  then stops the run, naming the network. Docker cannot change a network in place, so the stacks on it come
  down and the network is removed, and the next run creates it as the role pins it.

## After the first full run

- **fail2ban's folder.** The fail2ban image resets its `/config` at every start, so its owner is checked after
  the first full run, not only after the restore.
- **IPv6.** The uplink has no global IPv6 address and accepts no router advertisement (#6). Docker's `wg`
  bridge has a global address from `WG_SUBNET_V6` by design, which is why the check names the uplink. The
  commands run one by one, with their status printed, so a misspelt interface shows as a failure, never a
  pass.
- **Docker's networks.** `/etc/docker/daemon.json` hands out every network Docker creates as a `/24` of
  `172.16.0.0/12` (#86), and the role refuses a pinned subnet inside it, so a clash means a network the role
  did not create.
- **Every service writes to its appdata.** Step 17 touches `/root/cut-over-full-run`, so `find -newer` names
  each folder written since. Two may be missing on a healthy host: `influxdb2-config` (InfluxDB reads its
  configuration) and `traefik` (Traefik writes `acme.json` only when it issues or renews a certificate, so its
  time may be old). `traefik-logs/access.log`'s own time shows today's write, while the folder's own time
  does not move. A missing row is a question to check, not by itself a fault.
- **The first backup is long, and stops services meanwhile.** The backup stops every service of
  `backup_quiesce` (those that write a database, D16) for the whole copy and starts them after. The first copy
  into the new `backup_destination` copies everything, so it takes far longer than a nightly one: meanwhile
  Traefik answers 404 for those services' names (their containers are stopped, so no router exists) and
  Telegraf cannot reach InfluxDB. So steps 19 and 20 wait for that backup to finish (`backup finished` in its log).
  Stopping it part way is safe: on every way out, a stop included, the script restarts each service it
  stopped (and logs `backup failed`, since it did not finish), and the next timer run (`backup_schedule`, 04:00)
  copies the rest.
- **App-to-app addresses** (#145). The restored apps point at each other by their old `*.home`-style names,
  which now resolve to Traefik, whose `home-only` middleware refuses them with 403: a container on
  `media-net` is neither at home nor on the VPN. Inside the stack an app reaches another by its service name
  and its own port on `media-net`, with no proxy in between, and Plex, on the host network, at the host's LAN
  address. So a step after the restore sets those addresses in each app.
- **Logins that moved into the secrets.** Transmission's and Notifiarr's logins now come from the secrets
  backend (PRD #13), so each app that stored the old ones (the \*arr apps' download client, Notifiarr's
  integrations) is given the new ones. SABnzbd checks the host name and the proxy of each request, so its
  `sabnzbd.ini` names Traefik's network and the LAN as trusted.
- **The home-only names** answer only at home and over the VPN, on plain HTTP
  ([D12(a)](decisions.md), [security model](security-model.md#exposure)), so step 20 checks each from both.
- **Authelia's check** (`authelia config validate`) reads both files, `X_AUTHELIA_CONFIG`, with the `template`
  filter, `X_AUTHELIA_CONFIG_FILTERS`, as the service loads them (#11).
- **The Traefik dashboard** stays on during the migration (A3) and goes off a week later. The proxy stack sets
  the API from `TRAEFIK_DASHBOARD` alone (`--api=${TRAEFIK_DASHBOARD}` in the `web` service's command,
  Traefik's whole static configuration, #11), so nothing in `${APPDATA}/traefik` changes.

## Rotating InfluxDB's operator token

The `influx` CLI in the `influxdb` container reads `influx-configs` (the image's `INFLUX_CONFIGS_PATH`,
`/etc/influxdb2/influx-configs`) and runs as the service account (the service's `user:`), so it keeps the
file's owner. No command of step 22 prints a token or puts one on the host's command line, where `sudo` would
log it: the CLI in the container takes the new token as a flag only for the moment `config set` runs, and the
token goes from `influx auth create` to `influx config set` through a shell variable and a pipe. `read -rs`
takes a token from the terminal without showing it and without putting it in the shell's history; `printf` is
a builtin, so no process's command line holds it; `unset` clears it. If `sudo` asks for a password there, it
reads it from the terminal, not from the pipe, and the `sudo test` just before has cached it. The host's
`python3` (ansible-pull's) reads the JSON, since the packages role installs no `jq`.

Without `influx-configs` (an empty old volume) the CLI has no saved connection and no token, so the block's
first command would fail: a config comes first. `--active` makes `<config name>` the config the following
`auth list` and `auth delete` run on; the `auth list` after `config set` already runs on the new token, so its
answer shows the new token works. It marks `operator` each token whose permissions name no organisation. In
case `auth delete` prints the deleted authorization, its output goes to `/dev/null`. The CLI may rewrite
`influx-configs` with a mode of its own, hence the final mode check.

The rest of the rotation checklist stays in the maintainer's password manager, never in the repository.
`WG_PASSWORD` is on it though nothing reads it (A16); `PIHOLE_PASSWORD` in the old repository's history was a
dummy value.
