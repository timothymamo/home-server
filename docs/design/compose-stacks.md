# Compose stacks

Each stack is a folder under `stacks/` with a `compose.yaml`, the files its services mount read-only (fail2ban's
jails, `telegraf.conf`, Authelia's access policy `stacks/proxy/authelia/access-control.yml`), and nothing
else. Those files are mounted by a path relative to the stack's folder, beside a service's
`${APPDATA}/<path>` and never copied into appdata, and the deployer copies them verbatim: they may use only
the service's own templating (Authelia's `template` filter, `{{ env "NAME" }}`), never Jinja. The Compose
files are plain Compose, not Jinja templates: every value that differs per host or is secret is a
`${VARIABLE}` that Compose reads from the stack's `.env`, which the `compose_stacks` role renders. This
keeps the files deployable by `docker compose` alone, by Ansible today and by a GitOps tool later ([ADR 0011](../adr/0011-deploy-one-compose-project-per-stack-with-ansible.md)).
Every image is pinned by tag and digest (`image: <name>:<tag>@sha256:<digest>`), so a tag re-pushed upstream
never reaches the host without a PR: Renovate's Compose manager finds `stacks/*/compose.yaml` and, with
`pinDigests` (added to `.github/renovate.json5` by #11, the first stack), moves both together.
Each image follows its stable channel, a plain version tag: `lidarr` and `prowlarr` left linuxserver's nightly
tags for their newest stable plain tags (#160, the maintainer's choice, a downgrade accepted), so no Renovate
rule for a `-nightly` versioning is left. A plain linuxserver tag such as fail2ban's `1.1.0` is moved to every
rebuild of that version, so the tag alone no longer names the build: the digest does, and Renovate's digest PRs
follow each rebuild.

| Stack | Services (from the old Compose file) | Networks |
|---|---|---|
| `proxy` | `web` (Traefik), `authelia`, `fail2ban`, `fail2ban-ui`, `wg-easy` | `proxy-net`; Traefik also joins `media-net` and `monitoring-net`; the stack's own: `wg` (wg-easy's and Traefik's alone, with its subnets; Traefik reaches wg-easy's UI there, issue #153), `docker-api` (`internal: true`, only the socket proxy and Traefik) and `fail2ban-ui` (fail2ban-ui's alone); `fail2ban` on the host network |
| `monitoring` | `influxdb`, `telegraf`, `grafana`, `speedtest-tracker` | `monitoring-net`, `proxy-net` (speedtest-tracker) |
| `media` | `gluetun`, `transmission`, `sabnzbd`, `sonarr`, `sonarr-4k`, `radarr`, `radarr-4k`, `lidarr`, `chaptarr`, `prowlarr`, `flaresolverr`, `plex`, `tautulli`, `audiobookshelf`, `notifiarr` | `media-net`, `monitoring-net` (tautulli) |
| `home_automation` | `homeassistant`, `esphome` | host network |

Rules that follow from splitting one Compose file into four projects:

- **Shared networks are external.** `proxy-net`, `media-net` and `monitoring-net` are created by the
  `compose_stacks` role (with `media-net`'s pinned subnet, which SABnzbd's trusted-proxy setting relies on,
  and `proxy-net`'s, `compose_stacks_proxy_net_subnet`, which holds Traefik's fixed address), and every stack
  declares the ones it joins as `external: true`. No stack owns a network another stack uses, so taking a
  stack down never breaks another.
- **Traefik's address is fixed** (#81). The proxy stack gives Traefik `TRAEFIK_PROXY_NET_ADDRESS` on
  `proxy-net` and the highest `gw_priority` of its networks, so its IPv4 default route is always `proxy-net`.
  `proxy-net` is IPv4 alone, so Traefik's IPv6 default route is the one IPv6 network it joins, `wg` (#148):
  the host's uplink has no global IPv6, so Traefik's outbound IPv6 fails and Go falls back to IPv4.
  Traefik reaches the host-network services (Home Assistant, ESPHome, Plex) through the host gateway, and
  they see that address as Traefik's: it is the one address Home Assistant's `http.trusted_proxies` lists.
  The address lies outside `proxy-net`'s `ip_range` (`compose_stacks_proxy_net_ip_range`, #91), the part of
  the subnet Docker hands out to the other containers, so none of them takes it while Traefik is recreated;
  the role refuses an address outside the subnet, inside the range, or the subnet's network, first host
  (Docker's gateway) or broadcast address, and does the same for wg-easy's `WG_ADDRESS_V4` in `WG_SUBNET_V4`
  and, but for the broadcast address IPv6 has not, its `WG_ADDRESS_V6` in `WG_SUBNET_V6` (#148).
  Traefik also has fixed addresses on the proxy stack's `wg` network, `TRAEFIK_WG_ADDRESS_V4` and
  `TRAEFIK_WG_ADDRESS_V6` (#148), where wg-easy sends its clients' requests for the host's LAN addresses
  (`HOST_LAN_ADDRESSES`, [the security model](security-model.md#how-a-wireguard-client-reaches-a-home-only-name)):
  the role refuses one outside `WG_SUBNET_V4` or `WG_SUBNET_V6`, the subnet's network, first host or (IPv4)
  broadcast address, or wg-easy's own `WG_ADDRESS_V4` or `WG_ADDRESS_V6`, and a `HOST_LAN_ADDRESSES` that is
  not a comma-separated list of IPv4 and IPv6 addresses (an empty entry, whitespace or a CIDR). `WG_SUBNET_V4` and `WG_SUBNET_V6` are the Docker network
  `wg`'s subnets, not the range wg-easy gives its clients, which is in wg-easy's database (`WG_DEFAULT_ADDRESS`
  once, then its UI).
- **Pinned subnets stay clear of one another** (#89). `media-net`'s and `proxy-net`'s subnets and the proxy
  stack's `WG_SUBNET_V4` lie outside Docker's address pool (`compose_stacks_docker_pool`, which matches the
  docker role's `default-address-pools`, `172.16.0.0/12`: Docker could hand a pinned subnet to another network
  while its own is down), overlap none of the others, and the two shared networks' overlap no `HOME_SUBNETS`
  entry. `HOME_SUBNETS` holds wg-easy's `WG_ADDRESS_V4/32` and `WG_ADDRESS_V6/128` and no other entry inside
  `WG_SUBNET_V4` or `WG_SUBNET_V6`, and none holding `proxy-net`'s gateway; it must hold each of the two the
  stack sets (#148). The role refuses any other
  placement, naming the variables only.
- **No `depends_on` across stacks.** Compose cannot express it. Home Assistant's dependencies on InfluxDB,
  Grafana and Transmission, and every service's dependency on Traefik, become the deployment order in
  `compose_stacks_enabled` (proxy, monitoring, media, home automation) plus the services' own retries.
  `depends_on` stays within a stack (transmission on gluetun, tautulli on plex).
- **No literal host path in the files.** Data paths start with `${APPDATA}` or `${MEDIA_ROOT}`:
  `/home/<user>/config/<path>` becomes `${APPDATA}/<path>` ([appdata table](#appdata-layout)) and
  `/home/<user>/nas/data` becomes `${MEDIA_ROOT}` (a folder inside the data share's mount point,
  [ownership plan](ownership.md#nas-mounts)). Any other host path a service needs is one of the named
  variables of the [host-path allowlist](#host-path-allowlist), set in `.env` by the role and mounted
  read-only (one writable exception, named there). A path relative to the stack's folder (`./fail2ban/...`)
  is the stack's own file, not a host path.
- **No time zone in each service.** `TZ=${TZ}` from `.env`, set from the inventory's
  `compose_stacks_env.<stack>.TZ` (a literal or a host variable), not from `packages_timezone`: the services
  play does not load the `packages` role.
- **Files a service mounts from the repository** (fail2ban's `seed-config.sh`, jails and filters,
  `telegraf.conf`) live beside the stack's `compose.yaml` and are mounted by relative path, as today.
- **IDs from the host.** Telegraf's hard-coded Docker group ID goes (it reaches Docker through its socket
  proxy, D13(a)), and the `PUID`/`PGID` of 1000 become `.env` values. `PUID`/`PGID` is a dedicated service
  account the `users` role creates with a fixed uid and gid (`users_service_uid`, `users_service_gid`): no
  login shell, no `sudo`, not in `docker`, and never the admin user's uid or one of its gids (today's 1000 is
  the admin user); the [ownership plan](ownership.md#service-account-and-file-ownership) moves the files to it. Whoever runs as `PUID` can read
  `/proc/<pid>/environ` and `/proc/<pid>/root` of every `PUID` container and the secret files readable by
  `PUID`, so the admin user must not share it. Keeping 1000 was the option D15 did not take.
- **Secrets as files where the image allows.** A secret a service reads from `.env` is in its container's
  environment, which `docker inspect` (and so anything that can read the Docker API) shows. Where an image
  reads a secret from a file (Compose `secrets:`, or a `*_FILE` variable), the stack uses that, with the
  file rendered by `compose_stacks` into the stack's `secrets/` folder (root, `0700`), as
  `secrets/<name>` (owner root, group root, the service account's or, for a service with a dedicated
  uid:gid of its own such as Telegraf, a gid its stack lists in `compose_stacks_secret_file_groups`),
  readable only by root and the
  service's own uid, and referenced as `./secrets/<name>`; each stack's PRD lists which of its secrets can be
  files. The role removes every other file in `secrets/` (a secret dropped from `compose_stacks_secret_files`
  or renamed leaves nothing behind), and refuses a stack whose source folder in the repository holds a
  `secrets` entry, which the role's own folder would mix with.
- **No secret in `command:` or a label.** A service's command line and its labels are what `docker inspect`,
  `docker ps` and Compose's own output show, and what the deployer's Compose task returns: a stack never puts
  a secret there, not even as a `${VARIABLE}` from `.env` (the scenario checks every stack for a
  secret-named variable in either). The deployer's Compose tasks register their results under `no_log`, so
  their output, labels and commands included, never reaches the journal of an ansible-pull run.

`.env` per stack, rendered by the role with mode `0600` and owner root, holds the stack's variables; only the
stack that needs a secret gets it (the media stack never sees Authelia's settings). The list of each stack's
variables, with which ones are secret, is in each stack's PRD.

## The value checks, on the host and on the Mac

The deployer checks every value before it changes anything (`roles/compose_stacks/tasks/main.yml`, with the
problem lists of its `vars/main.yml`): the subnets and fixed addresses, `HOME_SUBNETS`, each stack's variables
and secret files. On the host a refusal costs a failed ansible-pull run, found only after the change is merged.
At the cut-over one did: a Docker gateway put into `HOME_SUBNETS` passed the Mac's `make check-home-values` and
was refused at the next pull run (#157).

So the Mac runs the same checks, from the same source. `dev/check-home-values.sh` hands the inventory's two
documents to `dev/check-home-values-rules.py`, which holds no rule of its own: it reads every
`ansible.builtin.assert` of the role's `tasks/main.yml`, with its `when:` and `vars:`, and evaluates it with
ansible-core's templating library against what the services play gives the role (the role's defaults,
`playbooks/group_vars/all.yml`, the inventory, `playbooks/services.yml`'s play vars and the role's vars). No
playbook runs and nothing reaches a host. A check added as an `assert` of `tasks/main.yml` that reads only
values runs on the Mac with no change to either script, so the two cannot drift apart; an assert in an included
task file, or one that reads a registered result, does not run there. What needs the host stays the host's: a `getent` result stands for a
host with Docker's group alone, and an assert that reads another task's result (a `stat`, the daemon's
networks) is skipped. Every stack of `stacks/` counts as enabled, as the script's other checks do.

A failed check prints the keys its message names (`rule: HOME_SUBNETS, compose_stacks_proxy_net_subnet
(compose_stacks: Check each stack's variables and secret files)`), never the message's prose or a value; the
role's messages lead with the key (`compose_stacks_secret_files.<stack>.<name>.mode`) for that reason. So the
rule: **a `compose_stacks_*_problems` message and an assert's message name keys, never a value**, since the Mac
script prints every token of them that looks like a key's name, and a value written there would reach its
output. The
checks run once the script's own found nothing, since the role reads complete values. The Mac needs
ansible-core 2.19 or later (`brew install ansible`); the VM and CI use the install `tools/requirements.txt` pins.

## Host-path allowlist

The only host paths outside `${APPDATA}` and `${MEDIA_ROOT}` a stack may mount, each as a `.env` variable the
`compose_stacks` role sets (the default is the path on Debian). A stack PRD that needs another one adds a row
here in the same PR. Device paths under `devices:` are variables in the same way.

| Variable | Default | Stack: service | Mode | Why |
|---|---|---|---|---|
| `AUTH_LOG` | `/var/log/auth.log` | proxy: `fail2ban`, `fail2ban-ui` | read-only | The sshd jail reads it |
| `HOST_MODULES_DIR` | `/lib/modules` | proxy: `wg-easy` | read-only | Loads the WireGuard module, as today |
| `DOCKER_SOCKET` | `/var/run/docker.sock`, the only value the role accepts | proxy: the socket proxy only; monitoring: the stack's own socket proxy only (D13(a)) | read-only mount; the API stays read-write, see D13 | Traefik's Docker provider; Telegraf's Docker input |
| `HOST_PROC` | `/proc` | monitoring: `telegraf` | read-only | Host CPU, memory, network and process metrics (`HOST_PROC` in Telegraf) |
| `HOST_SYS` | `/sys` | monitoring: `telegraf` | read-only | Host hardware and disk I/O metrics (`HOST_SYS` in Telegraf) |
| `HOST_OS_RELEASE` | `/etc/os-release` | monitoring: `telegraf` | read-only | The host's OS in the metrics' tags |
| `HOST_ROOTFS` | `/` | monitoring: `telegraf`, on `/hostfs` | read-only; uid 0 in the container would read root-only files (`age.key`, every `.env`), so Telegraf runs as a dedicated non-root uid:gid (`TELEGRAF_UID`:`TELEGRAF_GID`) that no other service uses and that owns no host file, never `PUID` or the admin user's (#12): it reads no root-only file | Disk usage of the host's filesystems: the disk input reads the host's mount table from `HOST_PROC` (`/proc/1/mountinfo`) and statfs's each filesystem through `/hostfs` (`HOST_MOUNT_PREFIX`); the narrower mounts above give a filesystem's usage only where they reach it, so #12 keeps it |
| `HOME_SERVER_STATE_DIR` | `/var/lib/home-server` | monitoring: `telegraf` | read-only | The age of the last good full ansible-pull run (#28), from the stamp `last-full-success` inside it. The folder, not the file: the pull role replaces the stamp with `mv -f`, and a single-file bind mount keeps the old inode. The pull role makes the folder `0755` and the stamps `0644`; the checkout inside is root's, `0700`, so Telegraf's uid reads the stamps alone |
| `HOST_MACHINE_ID` | `/etc/machine-id` | media: `notifiarr` | read-only (read-write today) | Notifiarr's stable client ID |
| `TUN_DEVICE` | `/dev/net/tun` | media: `gluetun` (device) | device | The VPN tunnel |
| `PLEX_TRANSCODE_DIR` | `/var/cache/home-server/plex-transcode` | media: `plex` | **read-write**, the one writable exception. `compose_stacks` creates it (parent `/var/cache/home-server` root, `0755`) owned by the media stack's `PUID`:`PGID`, mode `0700`, and fails if the path is a symlink; never under a sticky world-writable folder (`/tmp`, `/var/tmp`), where another local user could create it first. #13 keeps this folder rather than a `tmpfs` mount: the role creates it whenever an enabled stack sets `PLEX_TRANSCODE_DIR`, so the role names no stack | Scratch space for transcoding (`/tmp/transcoding` today); not appdata, not backed up |
| `HOST_DBUS_DIR` | `/run/dbus` | home_automation: `homeassistant` | read-only | Bluetooth, as today |
| `HA_SERIAL_DEVICE` | `/dev/serial/by-id/usb-EXAMPLE-if00` (the real stick's `by-id` name is a value of the inventory) | home_automation: `homeassistant` (device) | device | The Zigbee stick, a USB ACM serial device (group `dialout`). The old file names `/dev/ttyACM0`, which another USB serial device can take after a reboot; the `by-id` link always names this stick |

The host's devices, from the maintainer's inventory: the Zigbee stick is its only USB serial device, and its
integrated GPU (`/dev/dri/card0`, `/dev/dri/renderD128`, groups `video` and `render`) is used by no service
today: Plex transcodes in software. Giving Plex the render node (hardware transcoding) would be a row here
(`PLEX_RENDER_DEVICE`, a device) and the `render` group for Plex, added by the PR that turns it on; it is not
part of the migration (accepted, [A15](decisions.md#answers-to-the-plans-open-points)). No Z-Wave stick is attached; Bluetooth reaches Home Assistant only through
`HOST_DBUS_DIR`, as today.

Dropped from the old file: notifiarr's `/var/run/utmp` mount (it only shows logged-in users) and
`config/fail2ban-run`, the socket folder fail2ban and its UI share, which becomes a named volume of the proxy
stack (runtime state, neither restored nor backed up).

## Appdata layout

Every old `config/<path>` volume source keeps its relative path under `/srv/appdata`, so the restore in the
cut-over is a copy with no renames, and each stack mounts `${APPDATA}/<path>` with the same `<path>`. This
table is the mapping #16 restores and every stack PRD's mounts must match. One row has no old `config/`
source: `influxdb2-config`, InfluxDB's configuration folder, an anonymous volume on the old host that the
plan now mounts so the backup holds it (a gap found with the
[answers to the plan's open points](decisions.md#answers-to-the-plans-open-points)).

| Old source (`~/config/...`) | New source | Stack: service |
|---|---|---|
| `traefik` (Traefik's config, its dynamic config and `acme.json`) | `/srv/appdata/traefik` | proxy: `web` |
| `traefik-logs` | `/srv/appdata/traefik-logs` | proxy: `web`; read-only in `fail2ban`, `fail2ban-ui` |
| `authelia` | `/srv/appdata/authelia` | proxy: `authelia` |
| `fail2ban-lsio` | `/srv/appdata/fail2ban-lsio` | proxy: `fail2ban`; its `fail2ban/` subfolder in `fail2ban-ui` |
| `fail2ban-ui` | `/srv/appdata/fail2ban-ui` | proxy: `fail2ban-ui` |
| `fail2ban-run` | not restored: a named volume | proxy: `fail2ban`, `fail2ban-ui` |
| `wireguard` | `/srv/appdata/wireguard` | proxy: `wg-easy` |
| `influxdb2` | `/srv/appdata/influxdb2` | monitoring: `influxdb` (its data, `/var/lib/influxdb2`) |
| none: the old host's anonymous volume for `/etc/influxdb2` | `/srv/appdata/influxdb2-config` | monitoring: `influxdb` (its configuration, `/etc/influxdb2`); new, so the backup holds it; the cut-over copies the old volume's content into it |
| `grafana` | `/srv/appdata/grafana` | monitoring: `grafana` |
| `speedtest` | `/srv/appdata/speedtest` | monitoring: `speedtest-tracker` |
| `gluetun` | `/srv/appdata/gluetun` | media: `gluetun` |
| `transmission` | `/srv/appdata/transmission` | media: `transmission` |
| `sabnzbd` | `/srv/appdata/sabnzbd` | media: `sabnzbd` |
| `sonarr`, `sonarr-4k` | `/srv/appdata/sonarr`, `/srv/appdata/sonarr-4k` | media: `sonarr`, `sonarr-4k` |
| `radarr`, `radarr-4k` | `/srv/appdata/radarr`, `/srv/appdata/radarr-4k` | media: `radarr`, `radarr-4k` |
| `lidarr` | `/srv/appdata/lidarr` | media: `lidarr` |
| `chaptarr` | `/srv/appdata/chaptarr` | media: `chaptarr` |
| `prowlarr` | `/srv/appdata/prowlarr` | media: `prowlarr` |
| `plex` | `/srv/appdata/plex` | media: `plex` |
| `tautulli` | `/srv/appdata/tautulli` | media: `tautulli` |
| `audiobookshelf` | `/srv/appdata/audiobookshelf` | media: `audiobookshelf` (its metadata stays under `${MEDIA_ROOT}`, as today) |
| `notifiarr` | `/srv/appdata/notifiarr` | media: `notifiarr` |
| `homeassistant` | `/srv/appdata/homeassistant` | home_automation: `homeassistant` |
| `esphome/config` | `/srv/appdata/esphome/config` | home_automation: `esphome` |

`flaresolverr` and `telegraf` have no config data. `${APPDATA}` is `/srv/appdata` on the host.

Deployment: the role checks every variable (with `compose_stacks_deploy` on, the shared networks,
`compose_stacks_media_net_subnet`, `compose_stacks_proxy_net_subnet` and `compose_stacks_proxy_net_ip_range`
included, each pinned subnet and ip_range a strict IPv4 CIDR naming its network's own address, the ip_range
inside its subnet, and, after the variables, where the pinned subnets and the fixed addresses lie (the rules
above: outside Docker's pool and one another, Traefik's address outside the ip_range, no network, gateway or
broadcast address); a value that is undefined fails the check, never passes as empty; each `.env` value on one line, no CR, LF, NUL, vertical tab, form feed, U+001C to U+001E, NEL, U+2028
or U+2029; each
secret file owned by root, its group root, the service account's or one of its stack's
`compose_stacks_secret_file_groups` (never `0`, the appdata group's, the docker group's or any gid a group of the
host holds), its content neither empty nor only whitespace; `TELEGRAF_UID` and `TELEGRAF_GID` set together, and
set by an enabled stack whose Compose file reads them (`$NAME` or `${NAME...`, outside comments, never after
an escaping `$$`), each a decimal number from 1 to 65533 (as is each `compose_stacks_secret_file_groups` gid), the uid not `PUID`
and held by no account of the host, the gid not `PGID`, the appdata gid or the docker group's gid and held by no
group of the host (read with `getent`); `DOCKER_SOCKET`, when set, exactly
`/var/run/docker.sock`; every other variable an enabled stack's `compose.yaml` reads (by the same scan:
`$NAME`, `${NAME}` or `${NAME:?message}`) a key of that stack's `compose_stacks_env` or one the role writes into
its `.env` itself (`PUID`, `PGID`, `APPDATA`, `DOCKER_GID`), the message naming the stack and the key: Compose
would take a missing one for empty, and `${NAME:?message}` stops it only after the role has changed the host;
no enabled stack's source folder holding a `secrets` entry or another Compose file than `compose.yaml`
(`compose.override.yaml`, which Compose would merge by itself, `compose.<name>.yaml` or
`docker-compose*.yaml`); no enabled stack's `compose.yaml` using a variable modifier (`${NAME:-default}`,
`${NAME-default}`, `${NAME:+...}`: only `${NAME}` and `${NAME:?message}`) or holding a host-path URI
(`file:/...`, `file://host/...`, `unix:/...`, `scheme:///...`), anywhere in the document), that `PLEX_TRANSCODE_DIR`
and its parent are no symlink, that `compose_stacks_cache_dir`, when it exists, is owned by root and not
world-writable, and that neither `compose_stacks_dir` nor an enabled stack's folder in it is a symlink (each
read with `stat`, `follow: false`), before it changes anything; so, with `compose_stacks_deploy` on, does the check that reads the shared networks from
Docker and fails when an existing one is not the network asked for or not on its pinned subnet and ip_range
(the message names the network, never a subnet); it creates a missing one with `--subnet` and `--ip-range`. It creates `${APPDATA}` (root, the appdata group, `0750`) and `/opt/home-server/stacks`
(root, `0755`); for each enabled stack, in order, it copies the folder verbatim (`copy`, never `template`; files
root `0644`, folders `0755`, so a script a service runs is started through its interpreter, as wg-easy runs
`/bin/sh home-dnat.sh`; the one exception is a file a service runs only when it is executable, listed by path in
the role's `compose_stacks_executable_files` (`roles/compose_stacks/vars/main.yml`) and copied root `0755`:
today the proxy stack's `fail2ban/seed-config.sh`, which linuxserver's init runs from `/custom-cont-init.d` only
when it is executable, #153; the checkout's own mode is never used, and a new such script is added to that list
in review and bind-mounted `:ro` in the stack's Compose file; an enabled stack's source folder that is itself a
symlink, and a symlink anywhere in it, to a file or a folder, are refused before anything is created, the
message naming the stack for its folder and each link inside by its path in the stack (`<stack>/<path>`), never
what it points to, so no file from outside the stack's folder is copied), renders `.env`
(root, `0600`: `PUID`, `PGID` and `APPDATA` from the role, then `compose_stacks_env.<stack>`, a value that needs
quoting single-quoted so Compose reads it literally; a key starting with `COMPOSE_` or `DOCKER_` is refused, as
Compose may read such a variable from the project's `.env` to choose its files, project or daemon, with one
exception, the allowlist's `DOCKER_SOCKET`; so a client's socket proxy address is `SOCKET_PROXY_HOST`, which the
stack maps to its container's `DOCKER_HOST`) and the stack's secret files under `secrets/` (root, `0700`),
removing any other file there, all in `no_log` tasks; it
creates the writable folder; then, with `compose_stacks_deploy` on, it creates the shared networks and runs
`community.docker.docker_compose_v2` with `state: present`, `remove_orphans: true` and `pull: missing`
(`recreate: always` when a copied or secret file of the stack changed, which Compose does not see). It
reports a change only when a container was created or recreated, so the second molecule converge, and an
`ansible-pull` run with nothing new, change nothing. A stack removed from `compose_stacks_enabled` is not
stopped automatically: `compose_stacks_absent` lists stacks to take down (Compose down, then its folder is
removed), so removing one is a deliberate change; a stack in neither list is left alone, and a file removed
from a stack's folder in the repository stays on the host until the stack is taken down.

A service with `network_mode: service:<x>` joins `<x>`'s network namespace when it starts and keeps it when
`<x>` alone is recreated or restarted: it is left with a dead namespace and no network, and Compose, which sees
its own configuration unchanged, leaves it so. At the cut-over Transmission, beside gluetun in the media stack,
lost its network this way (#145). So, only when the bring-up changed something, `tasks/namespace.yml` recreates
each such dependant, alone and without its dependencies: `compose_stacks_namespace_dependants` lists every
`{stack, host, service}` pair from the enabled stacks' source `compose.yaml`, and
`compose_stacks_namespace_recreate` keeps those whose `<x>` the bring-up's `actions` show created, recreated,
started or restarted, and skips a dependant the bring-up itself already recreated, as it joined the new
namespace then. A bring-up that changed nothing recreates nothing, so the second converge stays unchanged.

`compose_stacks_deploy` is off only where no Docker daemon runs (the molecule scenarios and the example
inventory's site scenario, [testing](testing.md)): the role then writes the files alone and never loads
`community.docker`.

## Adding or removing a service

New services are added by the agents (issue #123): the maintainer asks the dispatcher for one as an issue,
reviews and merges the agents' PR, and adds the host values it names in a commit of their own. The
[Add a service to a stack](../guides/add-a-service.md) guide is the maintainer's side; the agents' side (the
test, the Compose entry, the example values, `make check`) follows the skills and these rules, with the ones
above:

- **A new stack** (a service that fits none of the four) is a new folder under `stacks/` and an entry in
  `compose_stacks_enabled`, which deserves its own PRD.
- **Test first.** The `compose_stacks` scenario checks each stack's raw Compose file, its `.env` and the
  output of `docker compose config` with the example values, so a new service's assertions go there before
  the service does (CLAUDE.md, Testing).
- **The digest pin** is set once by hand; Renovate moves the tag and the digest together from then on.
- **The appdata row** of a new service, and its row in #16's restore mapping, come in the same PR, as does a
  new row of the host-path allowlist for any other host path or device.
- **Secrets as files** because an environment variable is shown by the Docker API to anything that can
  inspect the container (above).
- **Exposure.** A new service's router is a home-only name: the HTTP entrypoint `web`, the host
  `<name>.${HOME_DOMAIN}` and the proxy stack's `home-only` IP allowlist middleware, no Authelia
  ([exposure](security-model.md#exposure)). A service that must be reached from the internet without the VPN
  is a decision of its own: an HTTPS public name, Authelia, and a row in the exposure table, in its PRD. A port
  is published only on `127.0.0.1`, which holds only on Docker Engine 28.0 or later, which the `docker` role
  pins.
- **Host access.** No `privileged`, host network, added capability or Docker socket unless its PRD says why
  (decisions D13 and D14, [containers with host access](security-model.md#containers-with-host-access)).
- **Rollout.** Once the PR is merged, the host's next run (or `systemctl start home-server-pull`) creates the
  container.
- **Removing** a service from its Compose file is enough: the deployer runs Compose with `remove_orphans`, so
  the container goes on the next run. Its data in `${APPDATA}` stays until the maintainer deletes it. The
  removal PR takes its appdata row and its row in #16's restore mapping out too, so the layout keeps naming
  only what runs. The folder is deleted by its full path, checked first, since a `rm -r` of an empty `<path>`
  would take `/srv/appdata` whole; and once it is gone, the next backup's `rsync --delete` removes it from the
  NAS copy as well, so data that may be wanted again is copied elsewhere on the NAS before: to a folder of its
  own on the backup share, beside the backup's destination and outside it, where `rsync --delete` never
  reaches. A `<path>` another service still mounts is neither deleted nor taken out of the layout, hence the
  check of `main`'s stacks first. That `rsync` runs with `--max-delete` (`backup_max_delete`, `1000`, the
  [backup role](roles-and-playbooks.md)): `rsync` makes at most that many deletions and stops at the
  next, so a folder of more than 1000 entries (as `find | wc -l` counts them, the folder itself included) would
  stop the backup at the cap with an error, its deletions part done, so the maintainer counts the folder first and, for a larger one,
  raises `backup_max_delete` for one run in a commit of their own and sets it back after, as the cut-over does
  for the [unmapped folders](ownership.md#unmapped-folders).
- **Its variables.** The removal PR takes the keys only the removed service read out of
  `compose_stacks_env.<stack>` (shared stack keys such as `TZ` stay) and its entry out of
  `compose_stacks_secret_files.<stack>` in `inventories/example/`; the host's values sit in
  `inventories/home/host_vars/homeserver/secrets.sops.yaml` (both maps live whole there, since a map defined in
  two host_vars files is replaced, not merged), so the maintainer takes them out in a commit of their own. A
  key the Compose file no longer reads is harmless meanwhile; a secret file dropped from the list is removed
  by the role. A new service's host values go into the same file, best before its PR is merged (issue #123):
  the role accepts a key of `compose_stacks_env` or `compose_stacks_secret_files` that no Compose file reads
  yet, under an existing stack or under a stack key no `stacks/<stack>/` folder has yet, as long as that key is
  a stack's name (a lower-case letter or digit, then lower-case letters, digits, `_` and `-`; any other key
  is refused, and never shown, since it may be a value pasted into the wrong place). Values merged after the
  PR leave a window in which the role refuses the stack, before it changes anything, and so every run stops
  at `compose_stacks` for all stacks.

## Later: GitOps for Compose

The design leaves room for a GitOps tool to take over the stacks later, without rework:

- The stacks are plain Compose files in `stacks/<stack>/`, with every per-host value and secret in a `.env`
  the files only reference. A tool that watches a folder of a Git repository and runs `docker compose up`
  (several exist, some with SOPS support) can deploy them as they are.
- The deployer is one role, `compose_stacks`, with one switch per stack. Moving a stack to GitOps means
  removing it from `compose_stacks_enabled` (so Ansible stops deploying it, without taking it down) and
  pointing the tool at its folder.
- Ansible keeps the host (Docker, networks, mounts, backup) and could deploy the GitOps agent itself as one
  more stack.
- With SOPS, the tool can decrypt the stack's values with the same age key, or Ansible keeps rendering the
  `.env`.

That move is a later PRD and an ADR that supersedes part of ADR 0011; nothing in this plan depends on it.
