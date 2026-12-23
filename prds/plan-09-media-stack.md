# PRD plan-09: The media stack

**Status:** Draft
**Issue:** none yet. Opened when the maintainer accepts the plan (issue #2); the file is then renamed
`<n>-media-stack.md` ([prds/README.md](README.md#migration-plan)).

## Problem

Sixteen media services share the one Compose file with everything else; the VPN client's WireGuard private key
is read from a variable named for a token; the media paths are the user's home.

## Outcome

`stacks/media/compose.yaml` runs the media services as the `media` project, Transmission still only through
gluetun, the media paths from `.env`, and Renovate keeps the nightly prowlarr and lidarr tags moving as the old
`renovate.json` did.

## Scope

| | In scope | Out of scope |
|---|---|---|
| Services | `gluetun`, `transmission`, `sabnzbd`, `sonarr`, `sonarr-4k`, `radarr`, `radarr-4k`, `lidarr`, `chaptarr`, `prowlarr`, `flaresolverr`, `bazarr`, `plex`, `tautulli`, `audiobookshelf`, `notifiarr`, at the old pinned tags | The services' own settings (config data) |
| Networks | `media-net` (external, pinned subnet as a variable) and `monitoring-net` (tautulli) | |
| Variables | `.env`: `TZ`, `APPDATA`, `MEDIA_ROOT`, `PUID`, `PGID`, `VPN_WIREGUARD_PRIVATE_KEY` (secret), `VPN_SERVER_COUNTRIES`, `VPN_SERVER_CITIES`, `TRANSMISSION_USERNAME`, `TRANSMISSION_PASSWORD` (secret), `NOTIFIARR_API_KEY` (secret), `NOTIFIARR_UI_PASSWORD` (secret) | |
| Renovate | The two `packageRules` (regex versioning for the nightly prowlarr and lidarr tags) in `.github/renovate.json5` | Other Renovate changes |

## Acceptance criteria

- [ ] Given `stacks/media/compose.yaml`, then `docker compose config` passes with the example values, every
  data path starts with `${MEDIA_ROOT}` or `${APPDATA}`, and `transmission` has `network_mode:
  service:gluetun`.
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

- Plex keeps host networking, as today.
- `sonarr-4k` and `radarr-4k` stay as separate services, as today.
