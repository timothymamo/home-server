# PRD plan-08: The monitoring stack

**Status:** Draft. Depends on decisions D12, D13 and D14.
**Issue:** none yet. Opened when the maintainer accepts the plan (issue #2); the file is then renamed
`<n>-monitoring-stack.md` ([prds/README.md](README.md#migration-plan)).

## Problem

InfluxDB, Telegraf, Grafana and speedtest-tracker are in the one Compose file; Telegraf runs privileged, with
the Docker socket and a hard-coded Docker group ID, and writes to InfluxDB through the proxy's LAN-only name;
nothing watches whether the host's own `ansible-pull` runs succeed.

## Outcome

`stacks/monitoring/compose.yaml` runs the four services as the `monitoring` project
([ADR 0011](../docs/adr/0011-deploy-one-compose-project-per-stack-with-ansible.md)), Telegraf reaches InfluxDB
directly on `monitoring-net`, its Docker group ID comes from the host, Telegraf reports the age of
`/var/lib/home-server/last-success`, and Grafana's and InfluxDB's UIs are reached only through Traefik with
Authelia.

## Scope

| | In scope | Out of scope |
|---|---|---|
| Services | `influxdb`, `telegraf`, `grafana`, `speedtest-tracker` at the old pinned tags, now with digests | Grafana dashboards (config data) |
| Files | `stacks/monitoring/telegraf/telegraf.conf` (the old one, output URL changed, one input for the last-success stamp) | |
| Mounts | `${APPDATA}/<path>` per the design's [appdata layout](../docs/design.md#appdata-layout) (`influxdb2`, `grafana`, `speedtest`); host paths only from the [allowlist](../docs/design.md#host-path-allowlist): `HOST_ROOTFS`, `DOCKER_SOCKET` (or the socket proxy, D13), `LAST_SUCCESS_FILE` | |
| Variables | `.env`: `TZ`, `APPDATA`, `PUID`, `PGID`, `DOCKER_GID`, `HOST_ROOTFS`, `DOCKER_SOCKET`, `LAST_SUCCESS_FILE`, `INFLUXDB_USER`, `INFLUXDB_PASSWORD` (secret), `TELEGRAF_INFLUXDB_TOKEN` (secret), `TELEGRAF_INFLUXDB_ORG`, `TELEGRAF_INFLUXDB_BUCKET`, the `SPEEDTEST_MAIL_*` values (password secret), `SPEEDTEST_APP_KEY` (secret) | The unused `TELEGRAF_DB_PASSWORD` and `PIHOLE_PASSWORD` |

## Acceptance criteria

- [ ] Given `stacks/monitoring/compose.yaml`, then `docker compose config` passes with the example values,
  `monitoring-net` and `proxy-net` are external, and Telegraf's `user:` uses `${DOCKER_GID}`.
- [ ] Then the file holds no literal host path: every volume source starts with `${APPDATA}` (a row of the
  appdata layout), is relative to the stack's folder, or is `${HOST_ROOTFS}`, `${DOCKER_SOCKET}` or
  `${LAST_SUCCESS_FILE}`, each mounted `:ro`.
- [ ] Then every image is pinned by tag and digest.
- [ ] Then `telegraf.conf`'s InfluxDB output URL is `http://influxdb:8086`.
- [ ] Then `telegraf.conf` has a file-age input on the last-success stamp, mounted read-only from
  `${LAST_SUCCESS_FILE}`.
- [ ] Then Grafana and InfluxDB are routed by Traefik only on the HTTPS entrypoint with the Authelia
  middleware (D12), and publish no port except on `127.0.0.1` (Home Assistant, on the host network, reaches
  InfluxDB there).
- [ ] Then, if D13 chooses the socket proxy, Telegraf reaches Docker through it and mounts no socket; and
  `telegraf` is listed in this PRD as keeping `privileged` and the host's root filesystem, or narrowed, per
  D14.
- [ ] Given the `compose_stacks` scenario with the stack enabled, then its `.env` holds exactly the variables
  above, mode `0600`, and `DOCKER_GID` is the container's `docker` group ID.
- [ ] The maintainer's apply: Grafana shows the host's metrics and the last-success age.

## Milestones

1. [ ] `stacks/monitoring/` and its example values.
2. [ ] Its secrets in the backend (the maintainer, in commits of their own).

## Decisions and open questions

- D12 (HTTPS for the admin UIs), D13 (the Docker socket) and D14 (Telegraf's `privileged`) of the
  [design](../docs/design.md#decisions-for-the-maintainer).
- Whether Home Assistant's InfluxDB variables (`HA_INFLUXDB_*` in the old `.env-example`) are still used by
  Home Assistant's own config: the maintainer checks during plan-10.
