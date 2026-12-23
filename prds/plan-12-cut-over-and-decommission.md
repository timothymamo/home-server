# PRD plan-12: Cut-over to the new setup and decommissioning of the old one

**Status:** Draft
**Issue:** none yet. Opened when the maintainer accepts the plan (issue #2); the file is then renamed
`<n>-cut-over-and-decommission.md` ([prds/README.md](README.md#migration-plan)).

## Problem

Every role and stack exists and is tested, but the host still runs the old setup. Moving it is a reinstall
([ADR 0014](../docs/adr/0014-run-the-host-on-debian-rather-than-dietpi.md), if accepted), a restore of the
services' data, and checks that each service came back; then the old repository must stop being a way to
configure the host.

## Outcome

The host runs Debian (or DietPi, per D3) configured only by this repository through `ansible-pull`, every
service of the old Compose file runs in its stack with its data, the old repository is archived with a pointer
here, and every credential that was ever in it or on the old host is rotated.

## Scope

| | In scope | Out of scope |
|---|---|---|
| Runbook | `docs/guides/cut-over.md`, in this order: final backup; reinstall; `bootstrap.sh`, then `bootstrap.sh --pull --host-only` (the host play only: no Docker, no stack); restore of `/srv/appdata` from the NAS; remove `HOME_SERVER_PLAYBOOK` from `pull.env` and `systemctl start home-server-pull-full` (the services play, on the restored data); service checks; rollback | Automating the reinstall |
| Data | Restore of the old `config/` copy into `/srv/appdata`, path for path, per the table below, with owners fixed | Media on the NAS (untouched) |
| Old repository | A README pointing here; archiving it on GitHub (the maintainer) | Rewriting its history |
| Credentials | A rotation checklist (the maintainer) | |
| Project | CLAUDE.md's status from planning to live; the PRDs moved to `prds/done/` | |

### Restore mapping

Every volume source under the old `config/` folder, and where it is restored. Each relative path is kept, so
the restore is a copy with no renames; each stack PRD mounts `${APPDATA}/<path>` with the same `<path>`. The
design's [appdata layout](../docs/design.md#appdata-layout) is the same table with the services that mount
each path; the two must stay equal.

| Old volume source (`config/...`) | Restored to | Note |
|---|---|---|
| `traefik` | `/srv/appdata/traefik` | Traefik's config, dynamic config and `acme.json` |
| `traefik-logs` | `/srv/appdata/traefik-logs` | Optional: logs only |
| `authelia` | `/srv/appdata/authelia` | |
| `fail2ban-lsio` | `/srv/appdata/fail2ban-lsio` | Its `fail2ban/` subfolder is also fail2ban-ui's `/etc/fail2ban` |
| `fail2ban-ui` | `/srv/appdata/fail2ban-ui` | |
| `fail2ban-run` | not restored | Runtime socket folder; a named volume now |
| `wireguard` | `/srv/appdata/wireguard` | wg-easy's peers |
| `influxdb2` | `/srv/appdata/influxdb2` | The `influxdb` service |
| `grafana` | `/srv/appdata/grafana` | |
| `speedtest` | `/srv/appdata/speedtest` | The `speedtest-tracker` service |
| `gluetun` | `/srv/appdata/gluetun` | |
| `transmission` | `/srv/appdata/transmission` | |
| `sabnzbd` | `/srv/appdata/sabnzbd` | |
| `sonarr`, `sonarr-4k` | `/srv/appdata/sonarr`, `/srv/appdata/sonarr-4k` | |
| `radarr`, `radarr-4k` | `/srv/appdata/radarr`, `/srv/appdata/radarr-4k` | |
| `lidarr` | `/srv/appdata/lidarr` | |
| `chaptarr` | `/srv/appdata/chaptarr` | |
| `prowlarr` | `/srv/appdata/prowlarr` | |
| `bazarr/config` | `/srv/appdata/bazarr/config` | Nested, as today |
| `plex` | `/srv/appdata/plex` | |
| `tautulli` | `/srv/appdata/tautulli` | |
| `audiobookshelf` | `/srv/appdata/audiobookshelf` | |
| `notifiarr` | `/srv/appdata/notifiarr` | |
| `homeassistant` | `/srv/appdata/homeassistant` | |
| `esphome/config` | `/srv/appdata/esphome/config` | Nested, as today |

## Acceptance criteria

- [ ] Given `docs/guides/cut-over.md`, then it lists every service of the old Compose file with the check
  that shows it works, and a rollback (re-run the old scripts from the last NAS copy) for each step before
  the old disk is wiped.
- [ ] Then the guide's restore step has one row for every `config/<path>` volume source of the old Compose
  file, as in the restore mapping above, and every `${APPDATA}/<path>` mount of plan-07 to plan-10 is one of
  its rows.
- [ ] Then the guide starts no stack before the restore: the first run is host-only (`--host-only`), and the
  stacks start only with the full run after the restore.
- [ ] The maintainer's apply: every check in the guide passes on the host, a run of `ansible-pull` after the
  cut-over reports no change, and the night's backup completes.
- [ ] The maintainer's step: the old repository is archived, and every credential on the rotation checklist
  is rotated.

## Milestones

1. [ ] The cut-over guide (docs).
2. [ ] The cut-over itself (the maintainer, on the host).
3. [ ] Status updates: CLAUDE.md, the README, `prds/done/`.

## Decisions and open questions

- A maintenance window: the services are down from the final backup until the full run after the restore.
- The order (host play, restore, services play) keeps the stacks from initialising empty folders and the
  backup from copying an empty `/srv/appdata` over the NAS's copy (it refuses an empty source, plan-11).
- Before the first `bootstrap.sh --pull`, the maintainer checks the trust-boundary preconditions of
  [ADR 0010](../docs/adr/0010-sync-the-host-with-ansible-pull-and-no-control-machine.md) (plan-01).
- The credential rotation checklist is given to the maintainer outside the repository; it is not committed.
