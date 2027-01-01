# PRD #13: The media stack

**Status:** Draft
**Issue:** [#13](https://github.com/timothymamo/home-server/issues/13)

## Problem

Sixteen media services share the one Compose file with everything else; the VPN client's WireGuard private key
is read from a variable named for a token; the media paths are the user's home.

## Outcome

`stacks/media/compose.yaml` runs the media services as the `media` project
([ADR 0011](../docs/adr/0011-deploy-one-compose-project-per-stack-with-ansible.md)), Transmission still only through
gluetun, the media paths from `.env`, and Renovate keeps the nightly prowlarr and lidarr tags moving as the old
`renovate.json` did (until #160 moved them to stable tags: the note at the end). Every media service is reached only at home or over WireGuard, through Traefik on plain
HTTP without Authelia; from outside, Plex is reached through Plex Relay, with no port forwarded
([exposure model](../docs/design/security-model.md#exposure)).

## Scope

| | In scope | Out of scope |
|---|---|---|
| Services | `gluetun`, `transmission`, `sabnzbd`, `sonarr`, `sonarr-4k`, `radarr`, `radarr-4k`, `lidarr`, `chaptarr`, `prowlarr`, `flaresolverr`, `bazarr` (removed by #160: the note at the end), `plex`, `tautulli`, `audiobookshelf`, `notifiarr`, at the old pinned tags, now with digests | The services' own settings (config data) |
| Mounts | `${APPDATA}/<path>` per the design's [appdata layout](../docs/design/compose-stacks.md#appdata-layout) (including `bazarr/config`); media under `${MEDIA_ROOT}`; host paths only from the [allowlist](../docs/design/compose-stacks.md#host-path-allowlist): `HOST_MACHINE_ID` (notifiarr, now read-only), `PLEX_TRANSCODE_DIR` (plex, the one writable exception), `TUN_DEVICE` (gluetun's device) | Notifiarr's `/var/run/utmp` mount (dropped: it only shows logged-in users) |
| Networks | `media-net` (external, created by `compose_stacks` with its pinned subnet in `compose_stacks_networks`) and `monitoring-net` (tautulli) | |
| Exposure | Routers on the HTTP entrypoint only, on names under `${HOME_DOMAIN}`, with the proxy stack's `home-only` middleware; Plex's own port on the host network, reached at home and over the VPN; Plex Relay from outside | A port forward for Plex; Authelia |
| Variables | `.env`: `TZ`, `APPDATA`, `MEDIA_ROOT`, `HOME_DOMAIN`, `PUID`, `PGID`, `HOST_MACHINE_ID`, `PLEX_TRANSCODE_DIR`, `TUN_DEVICE`, `VPN_SERVER_COUNTRIES`, `VPN_SERVER_CITIES`, `TRANSMISSION_USERNAME`, beside the `DOCKER_GID` the deployer adds to every stack. Secret files (`compose_stacks_secret_files.media`), never `.env` keys: `VPN_WIREGUARD_PRIVATE_KEY` (`wireguard_private_key`), `TRANSMISSION_PASSWORD` (`transmission_password`), `NOTIFIARR_API_KEY` (`notifiarr_api_key`) and `NOTIFIARR_UI_PASSWORD` (`notifiarr_ui_password`) | |
| Renovate | The two `packageRules` (regex versioning for the nightly prowlarr and lidarr tags) in `.github/renovate.json5`, removed by #160 (the note at the end) | Other Renovate changes |

## Acceptance criteria

- [x] Given `stacks/media/compose.yaml`, then `docker compose config` passes with the example values, every
  data path starts with `${MEDIA_ROOT}` or `${APPDATA}` (each `${APPDATA}` source a row of the appdata
  layout), the only other host paths are `${HOST_MACHINE_ID}` (`:ro`) and `${PLEX_TRANSCODE_DIR}`, the only
  device is `${TUN_DEVICE}`, and `transmission` has `network_mode: service:gluetun`.
- [x] Then `PLEX_TRANSCODE_DIR` defaults to `/var/cache/home-server/plex-transcode` (never under `/tmp` or
  `/var/tmp`), and the `compose_stacks` scenario with the stack enabled shows it created by the role as a
  directory owned by the stack's `PUID`:`PGID`, mode `0700`, its parent `/var/cache/home-server` root-owned,
  mode `0755`; given a symlink at that path, the role fails instead of following it. (If this PRD chooses a
  `tmpfs` mount for Plex's transcoding instead, the variable and its allowlist row are removed.)
- [x] Then every secret is passed as a file, not an environment variable: Notifiarr's two
  (`NOTIFIARR_API_KEY`, `NOTIFIARR_UI_PASSWORD`) through its `filepath:` values (Decisions below).
- [x] Then every image is pinned by tag and digest.
- [x] Then the services that keep host networking or a capability (`plex`: host network; `gluetun`:
  `NET_ADMIN`) are listed in this PRD as kept, accepted debt per D14(a).
- [x] Then no service of the stack has a `ports:` key: gluetun publishes nothing, not its HTTP proxy,
  Shadowsocks, Transmission's web UI or peer port, nor 8090 (A9). Transmission's web UI is reached only
  through its Traefik router (to gluetun, port 9091), as the old file routes it, and its
  router follows the criterion below. Plex, on the host network, publishes nothing either; its own port is
  reached at home and over the VPN.
- [x] Then every Traefik router of the stack is on the HTTP entrypoint only, on a name under `${HOME_DOMAIN}`,
  with the `home-only` middleware and without Authelia; none is on the HTTPS entrypoint (D12(a)).
- [x] Then no `depends_on` names a service of another stack.
- [x] Then, in `docker compose config`, gluetun and every \*arr service that uses Transmission (`sonarr`,
  `sonarr-4k`, `radarr`, `radarr-4k`) share `media-net`, and gluetun publishes no port: they reach
  Transmission at gluetun's name on `media-net`, port 9091 (issue #13's comment).
- [x] Then every service of the stack has `security_opt: [no-new-privileges:true]`, `transmission` and `plex`
  included, and gluetun's control server listens on `127.0.0.1:8000` alone (`HTTP_CONTROL_SERVER_ADDRESS`).
- [x] Then Transmission's `USER` uses Compose's required form (`${TRANSMISSION_USERNAME:?...}`), and
  `docker compose config` fails with Compose's required-variable error, naming the variable, when
  `TRANSMISSION_USERNAME` is missing or empty in `.env`; and the `compose_stacks` role refuses a secret file
  whose content is empty or only whitespace (so Transmission's and Notifiarr's password files are never
  blank): no service starts with a blank login.
- [ ] Then `.github/renovate.json5` has the two `packageRules`, and Renovate's config validation passes.
- [x] Given the `compose_stacks` scenario with the stack enabled, then its `.env` holds exactly the variables
  above, mode `0600`.
- [ ] The maintainer's apply: gluetun connects, Transmission's traffic leaves through it, and Plex and the
  \*arr services see their libraries, at home and over the VPN; from outside without the VPN, a Plex app
  plays through Plex Relay while the router forwards no port for Plex and has UPnP and NAT-PMP off, and none
  of the stack's names answers; from a device at home, none of gluetun's old ports (8888, 8388, 9091, 51413,
  8090) answers on the host's address, and Transmission's web UI answers on its home-only name. After the
  cut-over, the Transmission download client's test in each of `sonarr`, `sonarr-4k`, `radarr` and
  `radarr-4k` goes green (host `gluetun`, port 9091).

## Milestones

1. [x] `stacks/media/` and its example values.
2. [x] The Renovate rules.
3. [ ] Its secrets in the backend (the maintainer).

## Decisions and open questions

- Decided ([design](../docs/design/decisions.md#decisions-for-the-maintainer)): D14(a), privileges carried
  over, so Plex keeps host networking, as today; D12(a), plain HTTP at home and over the VPN.
- **Accepted debt (D14(a)), kept as it is:** `plex` keeps the host network (its own port, 32400, answers at
  home and over the VPN, and Traefik reaches it through the host gateway), and `gluetun` keeps `NET_ADMIN`
  and the tun device (`${TUN_DEVICE}`), which its VPN tunnel and firewall need. Both are narrowed, where
  possible, in the hardening PRD after #16.
- **gluetun's firewall (issue #13's comment):** the old file sets neither `FIREWALL_INPUT_PORTS` nor
  `FIREWALL_OUTBOUND_SUBNETS`, and the stack keeps that: gluetun's firewall accepts input from the subnet of
  its own Docker network, `media-net`, so Traefik and the four \*arr services reach Transmission at
  `gluetun:9091` there, and nothing else does (gluetun publishes no port). Recorded here; the maintainer's
  apply (the download client tests above) proves it on the host. If a test fails there, the fix is
  `FIREWALL_INPUT_PORTS=9091` on gluetun, never a published port. gluetun's HTTP control server (its API,
  port 8000, which can read and change the VPN's state) is bound to `127.0.0.1:8000`
  (`HTTP_CONTROL_SERVER_ADDRESS`), so it answers only inside gluetun's own namespace (gluetun and
  Transmission), never another container on `media-net`.
- **no-new-privileges on every service:** `transmission` and `plex` set it too. linuxserver's images start as
  root under s6 and drop to `PUID`:`PGID` with `s6-setuidgid`, which needs no setuid binary, so the flag does
  not stop that drop (the other linuxserver services of the stack already run with it).
- **Logins fail closed:** `TRANSMISSION_USERNAME` (Transmission's `USER`) is in Compose's required form
  (`${NAME:?...}`), so a missing or empty value stops `docker compose` instead of starting the UI without its
  login, and the role refuses an empty or whitespace-only secret file, Notifiarr's UI password and
  Transmission's password included. Notifiarr's two secrets are secret files, not in its container's
  environment, which Traefik can read through the socket proxy (`GET containers/<id>/json`)
  ([security model](../docs/design/security-model.md#accepted-risk-plain-http-at-home-and-over-the-vpn)).
- **Secrets as files:** gluetun's WireGuard private key (`VPN_WIREGUARD_PRIVATE_KEY`) is the secret file
  `secrets/wireguard_private_key` (root, `0600`; gluetun runs as root), read through
  `WIREGUARD_PRIVATE_KEY_SECRETFILE`; Transmission's password (`TRANSMISSION_PASSWORD`) is
  `secrets/transmission_password` (root, the service account's group, `0640`), read through linuxserver's
  `FILE__PASS`. Notifiarr's API key (`NOTIFIARR_API_KEY`) and UI password (`NOTIFIARR_UI_PASSWORD`) are
  `secrets/notifiarr_api_key` and `secrets/notifiarr_ui_password` (root, `0600`; Notifiarr's image runs as
  root), read through its `filepath:` values (`DN_API_KEY: filepath:/run/secrets/notifiarr_api_key`,
  `DN_UI_PASSWORD: filepath:/run/secrets/notifiarr_ui_password`): the maintainer's choice, which closes the
  `filepath:` follow-up. v0.10.1's source reads `filepath:`; the maintainer's apply confirms it (Notifiarr's
  UI login and its connection to notifiarr.com). None of the four is a `.env` key. The role refuses any
  secret file whose content is empty or only whitespace.
- **Transcoding:** `PLEX_TRANSCODE_DIR` stays a host folder (`/var/cache/home-server/plex-transcode`), not a
  `tmpfs` mount, so its allowlist row stays; the role creates it for any enabled stack that sets it.
- Answered by the maintainer ([answers](../docs/design/decisions.md#answers-to-the-plans-open-points)): A5
  (no Plex setting needed), A9 (gluetun publishes no port) and A15 (hardware transcoding in a later PR,
  accepted).
- Plex from outside: [Plex Relay](https://support.plex.tv/articles/216766168-accessing-a-server-through-relay/),
  which is bandwidth-limited, so remote streams are transcoded down. **Closed (A5):** no Plex setting is
  needed. The maintainer only signs in to Plex with their account, and Plex Relay works without a forwarded
  port. Plex's settings are its config data, not this repository's.
- The \*arr services, SABnzbd, Transmission, Tautulli, Audiobookshelf and Notifiarr's UIs keep their own
  logins, which travel over plain HTTP at home (the
  [accepted risk](../docs/design/security-model.md#accepted-risk-plain-http-at-home-and-over-the-vpn)).
- The services write as `PUID`:`PGID`, the service account; their appdata and the data share are owned per
  the [ownership plan](../docs/design/ownership.md#service-account-and-file-ownership).
- `sonarr-4k` and `radarr-4k` stay as separate services, as today.
- From the maintainer's inventory of the mini-PC (read-only input; generic facts only):
  - **gluetun's published ports.** Today gluetun publishes, on every address of the host, its HTTP proxy
    (8888/tcp), Shadowsocks (8388/tcp and udp), Transmission's web UI (9091/tcp), Transmission's peer port
    (51413/tcp and udp) and 8090/tcp, which no service of the file explains
    ([defect 15](../docs/design/old-setup.md#defects-of-the-old-setup-that-the-migration-fixes)). The router
    forwards none of them, so they are reached at home only. **Decided (A9): publish none.** They come from
    gluetun's own setup example, and some are old leftovers. Transmission is the only service that uses
    gluetun, and no device uses its HTTP proxy or Shadowsocks. Transmission's web UI is reached through
    Traefik under the home and VPN allowlist, like every other service, as the old Compose file already
    routes it (`transmission.home`). The maintainer's answer names `proxy-net`; the old file's route reaches
    gluetun on `media-net`, which Traefik also joins. The first milestone keeps the network the old route
    uses and records it here, and adds no network to gluetun for it. The peer port is useless unless the VPN
    provider forwards it, which it does not here.
  - **`MEDIA_ROOT`** is the media folder inside the data share, not its mount point
    ([ownership plan](../docs/design/ownership.md#nas-mounts)); every media path today is under it.
  - **No hardware transcoding.** The host has an integrated GPU, but Plex is given no device today and the
    migration keeps it so (A15, accepted); turning it on is a later PR with its own allowlist row
    ([host-path allowlist](../docs/design/compose-stacks.md#host-path-allowlist)).
  - **The live `.env`'s keys of this stack, by name**, beyond the old `.env-example`: `DN_API_KEY` and
    `DN_UI_PASSWORD`, Notifiarr's (now `NOTIFIARR_API_KEY` and `NOTIFIARR_UI_PASSWORD`, both secret files).
    `NORDVPN_TOKEN` becomes `VPN_WIREGUARD_PRIVATE_KEY` (secret), and `TRANSMISSION_USERNAME` and
    `TRANSMISSION_PASSWORD` keep their names. flaresolverr's `LOG_LEVEL`, `LOG_HTML` and `CAPTCHA_SOLVER`
    are not in the live `.env`, so their defaults in the Compose file apply; the stack writes those defaults
    as literals, not variables.
  - The VPN's country and city, written into the old file, are real data of the maintainer's choice:
    `VPN_SERVER_COUNTRIES` and `VPN_SERVER_CITIES` in the backend, as listed above.
- **Note (2027-01-01, #160): stable tags, and Bazarr removed.** The maintainer's decisions after the cut-over,
  recorded here without rewriting the PRD above:
  - `lidarr` and `prowlarr` left linuxserver's nightly tags for the newest stable plain tag of each, accepting
    the downgrade (lidarr goes back a major version); the two Renovate rules for the `-nightly` versioning went
    with them, and the supply-chain rule of #91 now covers chaptarr alone
    ([compose stacks](../docs/design/compose-stacks.md)).
  - `bazarr` was removed, as unused: its service, its `bazarr/config` appdata row and its place in
    `backup_quiesce`.
