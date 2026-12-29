# PRD #12: The monitoring stack

**Status:** Draft
**Issue:** [#12](https://github.com/timothymamo/home-server/issues/12)

## Problem

InfluxDB, Telegraf, Grafana and speedtest-tracker are in the one Compose file; Telegraf runs privileged, with
the Docker socket and a hard-coded Docker group ID, and writes to InfluxDB through the proxy's LAN-only name;
nothing watches whether the host's own `ansible-pull` runs succeed.

## Outcome

`stacks/monitoring/compose.yaml` runs the four services as the `monitoring` project
([ADR 0011](../docs/adr/0011-deploy-one-compose-project-per-stack-with-ansible.md)), Telegraf reaches InfluxDB
directly on `monitoring-net`, runs unprivileged as a dedicated non-root uid with narrow read-only host mounts, it
reaches Docker through the stack's own filtering socket proxy (its `DOCKER_HOST`, from the `.env`'s `SOCKET_PROXY_HOST`, D13(a)) with no socket mounted
and no Docker group ID, Telegraf reports the age of the full run's stamp
`/var/lib/home-server/last-full-success` (#28) and an alert fires when it is older than about 26 hours, and
Grafana's and InfluxDB's UIs are reached only at home or over WireGuard, through Traefik on plain HTTP with their own logins and no Authelia (D12(a)).

## Scope

| | In scope | Out of scope |
|---|---|---|
| Services | `influxdb`, `telegraf`, `grafana`, `speedtest-tracker` at the old pinned tags, now with digests; the stack's own filtering Docker socket proxy for Telegraf (D13(a)) | Grafana dashboards (config data) |
| Files | `stacks/monitoring/telegraf/telegraf.conf` (the old one, output URL changed, `HOST_PROC`/`HOST_SYS` paths, one input for the full run's success stamp, `last-full-success`), `stacks/monitoring/grafana/provisioning/datasources/influxdb.yaml` (Grafana's InfluxDB datasource) and `stacks/monitoring/grafana/provisioning/alerting/last-full-success.yaml` (the alert on the full run's success stamp) | |
| Mounts | `${APPDATA}/<path>` per the design's [appdata layout](../docs/design/compose-stacks.md#appdata-layout) (`influxdb2`, `influxdb2-config`, `grafana`, `speedtest`); host paths only from the [allowlist](../docs/design/compose-stacks.md#host-path-allowlist): `HOST_PROC`, `HOST_SYS`, `HOST_OS_RELEASE`, `HOME_SERVER_STATE_DIR` (the success stamps' folder), `HOST_ROOTFS` (the disk input needs it: see Decisions), and `DOCKER_SOCKET` (mounted by the socket proxy only) | Telegraf's `privileged` (dropped) |
| Networks | `monitoring-net` and `proxy-net` (speedtest-tracker) as external; the stack's own `internal: true` network that only the socket proxy and Telegraf join | A network shared with the proxy stack's socket proxy (no cross-stack dependency, ADR 0011) |
| Variables | `.env` (`compose_stacks_env.monitoring`): `TZ`, `APPDATA`, `PUID`, `PGID`, `DOCKER_GID` (the last four the role's), `TELEGRAF_UID` and `TELEGRAF_GID` (`65530` in the example: inside the range Debian reserves, 65000 to 65533, and above systemd's dynamic range, which ends at 65519, so no system, regular or dynamic account or group holds it; both keys are required, and the deployer refuses a uid that is not a decimal number from 1 to 65533, is `PUID` or is held by an account of the host, and a gid that is not a decimal number from 1 to 65533, is `PGID`, the appdata gid or the docker group's gid, or is held by a group of the host), `HOME_DOMAIN`, `HOST_PROC`, `HOST_SYS`, `HOST_OS_RELEASE`, `HOST_ROOTFS`, `HOME_SERVER_STATE_DIR` (`/var/lib/home-server`), `DOCKER_SOCKET`, `SOCKET_PROXY_HOST` (the stack's socket proxy's `tcp://` address, passed to Telegraf as its own `DOCKER_HOST`; the deployer refuses a `DOCKER_HOST` key in `.env`, PRD #10), `INFLUXDB_USER` (real data), `TELEGRAF_INFLUXDB_ORG`, `TELEGRAF_INFLUXDB_BUCKET`, `SPEEDTEST_MAIL_HOST`, `SPEEDTEST_MAIL_USERNAME` and `SPEEDTEST_MAIL_FROM_ADDRESS` (real data), `SPEEDTEST_MAIL_PORT`, `SPEEDTEST_MAIL_ENCRYPTION`. Secret files (`compose_stacks_secret_files.monitoring`, every content a secret): `influxdb_password` (the old `INFLUXDB_USER_PASSWORD`), `telegraf_influxdb_token`, `grafana_influxdb_token` (Grafana's datasource's token), `speedtest_mail_password`, `speedtest_app_key`; and `compose_stacks_secret_file_groups.monitoring`, `TELEGRAF_GID`, the group of Telegraf's token file | The unused `TELEGRAF_DB_PASSWORD` and `PIHOLE_PASSWORD` (the latter a dummy value in the old repository's history: nothing to rotate) |

## Acceptance criteria

- [x] Given `stacks/monitoring/compose.yaml`, then `docker compose config` passes with the example values,
  and `monitoring-net` and `proxy-net` are external.
- [x] Then `telegraf` has no `privileged` (D14(a) carries the other services' privileges over as accepted debt, not
  Telegraf's), and its `user:` is a dedicated uid:gid that
  no other service uses and that owns no host file: `${TELEGRAF_UID}:${TELEGRAF_GID}`, both in Compose's
  required form (`${TELEGRAF_UID:?...}`), so a missing key stops the stack rather than falling back to the
  image's own `telegraf` user; never `${PUID}`, never
  the admin user's uid, never uid 0 or gid 0. With the host's `/proc` mounted, a process can read
  `/proc/<pid>/environ` and `/proc/<pid>/root` of every process of its own uid, so Telegraf as `${PUID}`
  would read the media services' secrets. The `compose_stacks` scenario's `docker compose config` output
  shows no `privileged` and the `user:`, and asserts that the uid differs from `PUID` and from the admin
  user's uid, and the gid (`TELEGRAF_GID`) from `PGID` and from every group of the admin user's. The PRD
  requires `TELEGRAF_UID`/`TELEGRAF_GID`, chosen outside the host's uid and gid ranges: an image's
  fixed `telegraf` uid can match a host system account that owns files.
- [x] Then the file holds no literal host path: every volume source starts with `${APPDATA}` (a row of the
  appdata layout), is relative to the stack's folder, or is `${HOST_PROC}`, `${HOST_SYS}`,
  `${HOST_OS_RELEASE}`, `${HOME_SERVER_STATE_DIR}`, `${DOCKER_SOCKET}` or, only if this PRD says why the disk
  input needs it, `${HOST_ROOTFS}`, each mounted `:ro`.
- [x] Then every image is pinned by tag and digest.
- [x] Then the `influxdb` service's `user:` is `${PUID}:${PGID}` (never the image's uid 1000, the admin
  user's on the new host), and its folders take the default owner: neither `influxdb2` nor
  `influxdb2-config` is a path of `backup_restore_ownership_exceptions` in `inventories/example/`.
- [x] Then the `influxdb` service mounts `${APPDATA}/influxdb2` on `/var/lib/influxdb2` (its data) and
  `${APPDATA}/influxdb2-config` on `/etc/influxdb2` (its configuration), so no path the image declares as a
  volume is left an anonymous volume: `docker compose config` shows both binds, and the first milestone
  lists here the volumes the pinned image declares (its `Config.Volumes`), each the target of one of them.
- [x] Then every secret whose image reads it from a file is passed as a file, not an environment variable.
- [x] Then `telegraf.conf`'s InfluxDB output URL is `http://influxdb:8086`.
- [x] Then `telegraf.conf` has a file-age input on the full run's success stamp,
  `/var/lib/home-server/last-full-success` (written by the daily full run on its own success only, #28),
  read from its folder, mounted read-only from `${HOME_SERVER_STATE_DIR}`, and an alert fires when the stamp is older than about 26 hours
  (the daily run plus slack for the run's length and the timers' delays), so a failed full run stays visible
  after a later incremental run succeeds (that run updates only `last-success`, which monitoring does not read).
- [x] Then Grafana, InfluxDB and speedtest-tracker are routed by Traefik only on the HTTP entrypoint, on
  names under `${HOME_DOMAIN}`, with the proxy stack's `home-only` middleware and without Authelia (D12(a),
  the [exposure model](../docs/design/security-model.md#exposure)); none is on the HTTPS entrypoint; and they
  publish no port except on `127.0.0.1` (Home Assistant, on the host network, reaches InfluxDB there).
- [x] Then the stack has its own socket proxy (D13(a)), the only service that
  mounts `${DOCKER_SOCKET}`, allowing only `GET` on `/_ping`, `/version`, `/info`, `/containers/json`,
  `/containers/{id}/json`, `/containers/{id}/stats`, `/networks`, `/networks/{id}` and `/events`, filtered
  by method and exact path (the [design's allowlist](../docs/design/security-model.md#containers-with-host-access)), and
  nothing else: through it, `GET /containers/{id}/archive?path=/` and `GET /containers/{id}/export` are
  refused, as are `logs`, `attach` (including `/attach/ws`), `top`, `changes` and anything that writes; it
  and Telegraf alone join the stack's `internal: true` network; Telegraf's
  Docker endpoint is `${SOCKET_PROXY_HOST}` (its `DOCKER_HOST`) and it mounts no socket.
- [x] Given the `compose_stacks` scenario with the stack enabled, then its `.env` holds exactly the variables
  above, mode `0600`.
- [ ] The maintainer's apply: Grafana shows the host's metrics and the full run's success-stamp age, at home and over the
  VPN, and none of the stack's names answers from the internet.

## Milestones

1. [x] `stacks/monitoring/` and its example values.
   The pinned image `influxdb:2.10.3@sha256:31744e294887be53884d2f1dc4b933d652c6be0517f3334171ca3be2d945b065`
   declares two volumes (`Config.Volumes`, linux/amd64): `/etc/influxdb2` and `/var/lib/influxdb2`, the
   targets of `${APPDATA}/influxdb2-config` and `${APPDATA}/influxdb2`.
2. [ ] Its secrets in the backend (the maintainer, in commits of their own): the encrypted values of
   `compose_stacks_env.monitoring` (`INFLUXDB_USER`, `SPEEDTEST_MAIL_HOST`, `SPEEDTEST_MAIL_USERNAME`,
   `SPEEDTEST_MAIL_FROM_ADDRESS`, with the stack's other keys beside them) and every content of
   `compose_stacks_secret_files.monitoring`.

## Decisions and open questions

- Decided ([design](../docs/design/decisions.md#decisions-for-the-maintainer)): D12(a), plain HTTP at home
  and over the VPN as an accepted risk, and D13(a), the socket proxy. `PUID`:`PGID` is `2000`:`2000` on the
  host (A17). Telegraf's `privileged` and its `/` mount are not
  left to D14: a privileged container is root on the host, and a uid-0 one with `/` mounted reads the
  backend's key and every `.env`, so this PRD removes both. Telegraf's inputs need only read access to
  `/proc`, `/sys` and the filesystems' usage.
- **The disk input keeps `${HOST_ROOTFS}`** (the host's `/`, read-only, on `/hostfs`), settled in the first
  milestone: the input reads the host's mount table from `HOST_PROC` (`/proc/1/mountinfo`) and statfs's each
  filesystem through `HOST_MOUNT_PREFIX` (`/hostfs`), so the narrow mounts give no filesystem's usage but
  those they happen to sit on. It is readable only as Telegraf's dedicated uid:gid (`65530`:`65530` in the
  example, inside Debian's reserved 65000 to 65533 and above systemd's dynamic range, so no account or group
  of the host holds it, and the deployer refuses any id an account or group of the host holds), which reads no root-only file and owns no file
  of the host's or another service's.
- **Telegraf's token file.** Telegraf reads its InfluxDB token with its Docker secret store
  (`@{docker_secretstore:telegraf_influxdb_token}`, `/run/secrets`), never from the environment. Compose
  outside Swarm mounts a secret file with its host owner, group and mode, so the file is root's with the group
  `TELEGRAF_GID`, `0440`: the `compose_stacks` role now takes a stack's extra secret-file groups from
  `compose_stacks_secret_file_groups` (never `0`, the appdata group's, the docker group's or any gid a group of
  the host holds). The old `docker_log` input is
  dropped: the socket proxy refuses `logs`.
- The socket proxy's path rules are anchored at both ends, allow the optional `/v1.NN` prefix and match the
  path after normalisation (no `..` or `//` route to `archive`); the refusal checks include the versioned
  form (`/v1.47/containers/{id}/archive`).
- **The stamp's folder is mounted, not the stamp.** A single-file bind mount keeps the old inode when the file
  is replaced by a rename, and the pull role does replace `last-full-success` so (a `.new` file moved into
  place with `mv -f`): Telegraf mounts the folder, `${HOME_SERVER_STATE_DIR}` (`/var/lib/home-server`),
  read-only on the same path. The pull role makes the folder root's `0755` and the stamps `0644`, so Telegraf's
  uid reads them; the checkout inside is root's, `0700`, so it reads nothing of the repository.
- Home Assistant's InfluxDB variables (`HA_INFLUXDB_BUCKET`, `HA_INFLUXDB_ORG`, `HA_INFLUXDB_TOKEN`) are in
  the old `.env-example` and the live `.env` (the maintainer's inventory of the mini-PC), but the Compose
  file passes them to no service: Home Assistant's InfluxDB settings, if any, are in its own config data
  (`secrets.yaml`), restored as they are. They are not carried over. Home Assistant keeps reaching InfluxDB
  on `127.0.0.1`, as above.
- **InfluxDB runs as `${PUID}:${PGID}`.** Its image runs as its own `influxdb` user, uid 1000, which owns its
  folder today and is the admin user's uid on the new host
  ([ownership plan](../docs/design/ownership.md#accounts-and-groups)); see the
  [acceptance criterion](#acceptance-criteria) on its `user:` and folder owner.
- **InfluxDB's configuration folder** (a gap found with the maintainer's
  [answers](../docs/design/decisions.md#answers-to-the-plans-open-points)). The image also declares
  `/etc/influxdb2` (its configuration, such as the `influx` CLI's saved connections) as a volume the old file
  does not mount, so on the old host it is an anonymous volume, outside the backup, and it would stay one on
  the new host. This stack mounts it from `${APPDATA}/influxdb2-config`, a new row of the
  [appdata layout](../docs/design/compose-stacks.md#appdata-layout), so the backup (#15) holds it with the
  server's data (`/var/lib/influxdb2`, `${APPDATA}/influxdb2`). The cut-over (#16) copies the old anonymous
  volume's content into it before the old disk is wiped. Like `influxdb2`, it belongs to `PUID`, the
  default owner.
- The live `.env`'s other keys of this stack, by name, match the old `.env-example`: `INFLUXDB_USER`,
  `INFLUXDB_USER_PASSWORD` (now `INFLUXDB_PASSWORD`, secret), `TELEGRAF_INFLUXDB_TOKEN`,
  `TELEGRAF_INFLUXDB_ORG`, `TELEGRAF_INFLUXDB_BUCKET` and the `SPEEDTEST_*` values; `TELEGRAF_DB_PASSWORD`
  is unused, as above. InfluxDB's `DOCKER_INFLUXDB_INIT_*` settings act only on an empty data folder, so the
  restored folder keeps the real organisation, bucket and users.
- Telegraf's `user:` today names the host's `docker` group by number; the new Telegraf has no group of the
  host's (it reaches Docker through its socket proxy), so the number is not carried.
