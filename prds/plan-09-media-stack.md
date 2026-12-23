# PRD plan-09: The media stack

**Status:** Draft. Depends on decision D14.
**Issue:** none yet. Opened when the maintainer accepts the plan (issue #2); the file is then renamed
`<n>-media-stack.md` ([prds/README.md](README.md#migration-plan)).

## Problem

Sixteen media services share the one Compose file with everything else; the VPN client's WireGuard private key
is read from a variable named for a token; the media paths are the user's home.

## Outcome

`stacks/media/compose.yaml` runs the media services as the `media` project
([ADR 0011](../docs/adr/0011-deploy-one-compose-project-per-stack-with-ansible.md)), Transmission still only through
gluetun, the media paths from `.env`, and Renovate keeps the nightly prowlarr and lidarr tags moving as the old
`renovate.json` did.

## Scope

| | In scope | Out of scope |
|---|---|---|
| Services | `gluetun`, `transmission`, `sabnzbd`, `sonarr`, `sonarr-4k`, `radarr`, `radarr-4k`, `lidarr`, `chaptarr`, `prowlarr`, `flaresolverr`, `bazarr`, `plex`, `tautulli`, `audiobookshelf`, `notifiarr`, at the old pinned tags, now with digests | The services' own settings (config data) |
| Mounts | `${APPDATA}/<path>` per the design's [appdata layout](../docs/design.md#appdata-layout) (including `bazarr/config`); media under `${MEDIA_ROOT}`; host paths only from the [allowlist](../docs/design.md#host-path-allowlist): `HOST_MACHINE_ID` (notifiarr, now read-only), `PLEX_TRANSCODE_DIR` (plex, the one writable exception), `TUN_DEVICE` (gluetun's device) | Notifiarr's `/var/run/utmp` mount (dropped: it only shows logged-in users) |
| Networks | `media-net` (external, created by `compose_stacks` with its pinned subnet in `compose_stacks_networks`) and `monitoring-net` (tautulli) | |
| Variables | `.env`: `TZ`, `APPDATA`, `MEDIA_ROOT`, `PUID`, `PGID`, `HOST_MACHINE_ID`, `PLEX_TRANSCODE_DIR`, `TUN_DEVICE`, `VPN_WIREGUARD_PRIVATE_KEY` (secret), `VPN_SERVER_COUNTRIES`, `VPN_SERVER_CITIES`, `TRANSMISSION_USERNAME`, `TRANSMISSION_PASSWORD` (secret), `NOTIFIARR_API_KEY` (secret), `NOTIFIARR_UI_PASSWORD` (secret) | |
| Renovate | The two `packageRules` (regex versioning for the nightly prowlarr and lidarr tags) in `.github/renovate.json5` | Other Renovate changes |

## Acceptance criteria

- [ ] Given `stacks/media/compose.yaml`, then `docker compose config` passes with the example values, every
  data path starts with `${MEDIA_ROOT}` or `${APPDATA}` (each `${APPDATA}` source a row of the appdata
  layout), the only other host paths are `${HOST_MACHINE_ID}` (`:ro`) and `${PLEX_TRANSCODE_DIR}`, the only
  device is `${TUN_DEVICE}`, and `transmission` has `network_mode: service:gluetun`.
- [ ] Then `PLEX_TRANSCODE_DIR` defaults to `/var/cache/home-server/plex-transcode` (never under `/tmp` or
  `/var/tmp`), and the `compose_stacks` scenario with the stack enabled shows it created by the role as a
  directory owned by the stack's `PUID`:`PGID`, mode `0700`, its parent `/var/cache/home-server` root-owned,
  mode `0755`; given a symlink at that path, the role fails instead of following it. (If this PRD chooses a
  `tmpfs` mount for Plex's transcoding instead, the variable and its allowlist row are removed.)
- [ ] Then every secret whose image reads it from a file is passed as a file, not an environment variable.
- [ ] Then every image is pinned by tag and digest.
- [ ] Then the services that keep host networking or a capability (`plex`: host network; `gluetun`:
  `NET_ADMIN`) are listed in this PRD, per D14, and every port the stack publishes (gluetun's, as today) is
  listed here with its reason.
- [ ] Then no `depends_on` names a service of another stack.
- [ ] Then `.github/renovate.json5` has the two `packageRules`, and Renovate's config validation passes.
- [ ] Given the `compose_stacks` scenario with the stack enabled, then its `.env` holds exactly the variables
  above, mode `0600`.
- [ ] The maintainer's apply: gluetun connects, Transmission's traffic leaves through it, and Plex and the
  \*arr services see their libraries.

## Milestones

1. [ ] `stacks/media/` and its example values.
2. [ ] The Renovate rules.
3. [ ] Its secrets in the backend (the maintainer).

## Decisions and open questions

- D14 (privileges carried over or narrowed) of the [design](../docs/design.md#decisions-for-the-maintainer):
  Plex keeps host networking, as today, unless D14 decides otherwise.
- `sonarr-4k` and `radarr-4k` stay as separate services, as today.
