# PRD plan-08: The monitoring stack

**Status:** Draft. Depends on decisions D12 and D13 (D14 does not cover Telegraf, which this PRD narrows
whatever D14 decides).
**Issue:** none yet. Opened when the maintainer accepts the plan (issue #2); the file is then renamed
`<n>-monitoring-stack.md` ([prds/README.md](README.md#migration-plan)).

## Problem

InfluxDB, Telegraf, Grafana and speedtest-tracker are in the one Compose file; Telegraf runs privileged, with
the Docker socket and a hard-coded Docker group ID, and writes to InfluxDB through the proxy's LAN-only name;
nothing watches whether the host's own `ansible-pull` runs succeed.

## Outcome

`stacks/monitoring/compose.yaml` runs the four services as the `monitoring` project
([ADR 0011](../docs/adr/0011-deploy-one-compose-project-per-stack-with-ansible.md)), Telegraf reaches InfluxDB
directly on `monitoring-net`, runs unprivileged as a dedicated non-root uid with narrow read-only host mounts, its
Docker group ID (if it still needs one) comes from the host, Telegraf reports the age of
`/var/lib/home-server/last-success`, and Grafana's and InfluxDB's UIs are reached only through Traefik with
Authelia.

## Scope

| | In scope | Out of scope |
|---|---|---|
| Services | `influxdb`, `telegraf`, `grafana`, `speedtest-tracker` at the old pinned tags, now with digests; under D13(a), the stack's own filtering Docker socket proxy for Telegraf | Grafana dashboards (config data) |
| Files | `stacks/monitoring/telegraf/telegraf.conf` (the old one, output URL changed, `HOST_PROC`/`HOST_SYS` paths, one input for the last-success stamp) | |
| Mounts | `${APPDATA}/<path>` per the design's [appdata layout](../docs/design.md#appdata-layout) (`influxdb2`, `grafana`, `speedtest`); host paths only from the [allowlist](../docs/design.md#host-path-allowlist): `HOST_PROC`, `HOST_SYS`, `HOST_OS_RELEASE`, `LAST_SUCCESS_FILE`, `HOST_ROOTFS` only if the disk input needs it (this PRD says why), and `DOCKER_SOCKET` (mounted by the socket proxy under D13(a), by Telegraf under D13(b)) | Telegraf's `privileged` (dropped) |
| Networks | `monitoring-net` and `proxy-net` (speedtest-tracker) as external; under D13(a), the stack's own `internal: true` network that only the socket proxy and Telegraf join | A network shared with the proxy stack's socket proxy (no cross-stack dependency, ADR 0011) |
| Variables | `.env`: `TZ`, `APPDATA`, `PUID`, `PGID`, `TELEGRAF_UID` and `TELEGRAF_GID` (unless the image's own `telegraf` user is used), `DOCKER_GID` (under D13(b) only), `HOST_PROC`, `HOST_SYS`, `HOST_OS_RELEASE`, `HOST_ROOTFS` (if kept), `DOCKER_SOCKET`, `DOCKER_HOST` (under D13(a): the stack's socket proxy's `tcp://` address), `LAST_SUCCESS_FILE`, `INFLUXDB_USER`, `INFLUXDB_PASSWORD` (secret), `TELEGRAF_INFLUXDB_TOKEN` (secret), `TELEGRAF_INFLUXDB_ORG`, `TELEGRAF_INFLUXDB_BUCKET`, the `SPEEDTEST_MAIL_*` values (password secret), `SPEEDTEST_APP_KEY` (secret) | The unused `TELEGRAF_DB_PASSWORD` and `PIHOLE_PASSWORD` |

## Acceptance criteria

- [ ] Given `stacks/monitoring/compose.yaml`, then `docker compose config` passes with the example values,
  and `monitoring-net` and `proxy-net` are external.
- [ ] Then `telegraf` has no `privileged`, whatever D14 decides, and its `user:` is a dedicated uid:gid that
  no other service uses and that owns no host file: the image's own `telegraf` user, or
  `${TELEGRAF_UID}:${TELEGRAF_GID}` (group `${DOCKER_GID}` instead under D13(b) only); never `${PUID}`, never
  the admin user's uid, never uid 0 or gid 0. With the host's `/proc` mounted, a process can read
  `/proc/<pid>/environ` and `/proc/<pid>/root` of every process of its own uid, so Telegraf as `${PUID}`
  would read the media services' secrets. The `compose_stacks` scenario's `docker compose config` output
  shows no `privileged` and the `user:`, and asserts that the uid differs from `PUID` and from the admin
  user's uid, and the gid (`TELEGRAF_GID`) from `PGID` and from every group of the admin user's. The PRD
  recommends `TELEGRAF_UID`/`TELEGRAF_GID` always, chosen outside the host's uid and gid ranges: an image's
  fixed `telegraf` uid can match a host system account that owns files.
- [ ] Then the file holds no literal host path: every volume source starts with `${APPDATA}` (a row of the
  appdata layout), is relative to the stack's folder, or is `${HOST_PROC}`, `${HOST_SYS}`,
  `${HOST_OS_RELEASE}`, `${LAST_SUCCESS_FILE}`, `${DOCKER_SOCKET}` or, only if this PRD says why the disk
  input needs it, `${HOST_ROOTFS}`, each mounted `:ro`.
- [ ] Then every image is pinned by tag and digest.
- [ ] Then every secret whose image reads it from a file is passed as a file, not an environment variable.
- [ ] Then `telegraf.conf`'s InfluxDB output URL is `http://influxdb:8086`.
- [ ] Then `telegraf.conf` has a file-age input on the last-success stamp, mounted read-only from
  `${LAST_SUCCESS_FILE}`.
- [ ] Then Grafana and InfluxDB are routed by Traefik only on the HTTPS entrypoint with the Authelia
  middleware (D12), and publish no port except on `127.0.0.1` (Home Assistant, on the host network, reaches
  InfluxDB there).
- [ ] Then, if D13 chooses the socket proxy, the stack has its own socket proxy, the only service that
  mounts `${DOCKER_SOCKET}`, allowing only `GET` on `/_ping`, `/version`, `/info`, `/containers/json`,
  `/containers/{id}/json`, `/containers/{id}/stats`, `/networks`, `/networks/{id}` and `/events`, filtered
  by method and exact path (the [design's allowlist](../docs/design.md#containers-with-host-access)), and
  nothing else: through it, `GET /containers/{id}/archive?path=/` and `GET /containers/{id}/export` are
  refused, as are `logs`, `attach` (including `/attach/ws`), `top`, `changes` and anything that writes; it
  and Telegraf alone join the stack's `internal: true` network; Telegraf's
  Docker endpoint is `${DOCKER_HOST}` and it mounts no socket.
- [ ] Given the `compose_stacks` scenario with the stack enabled, then its `.env` holds exactly the variables
  above, mode `0600`, and, under D13(b), `DOCKER_GID` is the container's `docker` group ID.
- [ ] The maintainer's apply: Grafana shows the host's metrics and the last-success age.

## Milestones

1. [ ] `stacks/monitoring/` and its example values.
2. [ ] Its secrets in the backend (the maintainer, in commits of their own).

## Decisions and open questions

- D12 (HTTPS for the admin UIs) and D13 (the Docker socket) of the
  [design](../docs/design.md#decisions-for-the-maintainer). Telegraf's `privileged` and its `/` mount are not
  left to D14: a privileged container is root on the host, and a uid-0 one with `/` mounted reads the
  backend's key and every `.env`, so this PRD removes both. Telegraf's inputs need only read access to
  `/proc`, `/sys` and the filesystems' usage.
- Whether the disk input still needs `${HOST_ROOTFS}` (the host's `/`, read-only) to report every
  filesystem's usage, or the narrow mounts suffice: settled in the first milestone; if `/` stays, it is
  readable only as Telegraf's dedicated uid, which cannot read root-only files and owns no file of the host's
  or another service's.
- The socket proxy's path rules are anchored at both ends, allow the optional `/v1.NN` prefix and match the
  path after normalisation (no `..` or `//` route to `archive`); the refusal checks include the versioned
  form (`/v1.47/containers/{id}/archive`).
- The last-success stamp is a single-file bind mount, which keeps the old inode if the file is replaced by a
  rename: the backup writes it in place, or the scenario asserts the metric updates.
- Whether Home Assistant's InfluxDB variables (`HA_INFLUXDB_*` in the old `.env-example`) are still used by
  Home Assistant's own config: the maintainer checks during plan-10.
