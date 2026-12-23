# PRD plan-08: The monitoring stack

**Status:** Draft
**Issue:** none yet. Opened when the maintainer accepts the plan (issue #2); the file is then renamed
`<n>-monitoring-stack.md` ([prds/README.md](README.md#migration-plan)).

## Problem

InfluxDB, Telegraf, Grafana and speedtest-tracker are in the one Compose file; Telegraf runs with a
hard-coded Docker group ID and writes to InfluxDB through the proxy's `.home` name; nothing watches whether
the host's own `ansible-pull` runs succeed.

## Outcome

`stacks/monitoring/compose.yaml` runs the four services as the `monitoring` project, Telegraf reaches InfluxDB
directly on `monitoring-net`, its Docker group ID comes from the host, and Telegraf reports the age of
`/var/lib/home-server/last-success`.

## Scope

| | In scope | Out of scope |
|---|---|---|
| Services | `influxdb`, `telegraf`, `grafana`, `speedtest-tracker` at the old pinned tags | Grafana dashboards (config data) |
| Files | `stacks/monitoring/telegraf/telegraf.conf` (the old one, output URL changed, one input for the last-success stamp) | |
| Variables | `.env`: `TZ`, `APPDATA`, `PUID`, `PGID`, `DOCKER_GID`, `INFLUXDB_USER`, `INFLUXDB_PASSWORD` (secret), `TELEGRAF_INFLUXDB_TOKEN` (secret), `TELEGRAF_INFLUXDB_ORG`, `TELEGRAF_INFLUXDB_BUCKET`, the `SPEEDTEST_MAIL_*` values (password secret), `SPEEDTEST_APP_KEY` (secret) | The unused `TELEGRAF_DB_PASSWORD` and `PIHOLE_PASSWORD` |

## Acceptance criteria

- [ ] Given `stacks/monitoring/compose.yaml`, then `docker compose config` passes with the example values,
  `monitoring-net` and `proxy-net` are external, and Telegraf's `user:` uses `${DOCKER_GID}`.
- [ ] Then `telegraf.conf`'s InfluxDB output URL is `http://influxdb:8086`.
- [ ] Then `telegraf.conf` has a file-age input on `/var/lib/home-server/last-success`, mounted read-only.
- [ ] Given the `compose_stacks` scenario with the stack enabled, then its `.env` holds exactly the variables
  above, mode `0600`, and `DOCKER_GID` is the container's `docker` group ID.
- [ ] The maintainer's apply: Grafana shows the host's metrics and the last-success age.

## Milestones

1. [ ] `stacks/monitoring/` and its example values.
2. [ ] Its secrets in the backend (the maintainer).

## Decisions and open questions

- Whether Home Assistant's InfluxDB variables (`HA_INFLUXDB_*` in the old `.env-example`) are still used by
  Home Assistant's own config: the maintainer checks during plan-10.
