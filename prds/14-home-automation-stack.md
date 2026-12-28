# PRD #14: The home automation stack

**Status:** Draft
**Issue:** [#14](https://github.com/timothymamo/home-server/issues/14)

## Problem

Home Assistant and ESPHome sit in the one Compose file, Home Assistant `depends_on` services of three other
groups (Traefik, Transmission, InfluxDB, Grafana, Telegraf), and the Zigbee stick's device path is written
into the file.

## Outcome

`stacks/home_automation/compose.yaml` runs Home Assistant and ESPHome as the `home_automation` project
([ADR 0011](../docs/adr/0011-deploy-one-compose-project-per-stack-with-ansible.md)) on the host network, with no dependency on other stacks, the USB device from a variable, and Traefik still routing to
them through the host gateway, on names reached only at home or over WireGuard, plain HTTP, no Authelia. From
outside, Home Assistant is reached through Nabu Casa's cloud relay, with no port forwarded
([exposure model](../docs/design/security-model.md#exposure)).

## Scope

| | In scope | Out of scope |
|---|---|---|
| Services | `homeassistant`, `esphome` at the old pinned tags, now with digests | `zigbee2mqtt` and `mosquitto` (commented out in the old file) |
| Mounts | `${APPDATA}/homeassistant` and `${APPDATA}/esphome/config` per the design's [appdata layout](../docs/design/compose-stacks.md#appdata-layout); host paths only from the [allowlist](../docs/design/compose-stacks.md#host-path-allowlist): `HOST_DBUS_DIR` (read-only, as the old `/run/dbus` mount) | |
| Devices | `HA_SERIAL_DEVICE`, the Zigbee stick by its `/dev/serial/by-id/` link (example `/dev/serial/by-id/usb-EXAMPLE-if00`; the old file names `/dev/ttyACM0`) | Bluetooth beyond the old `dbus` mount; a Z-Wave stick (none attached); the GPU |
| Exposure | Traefik's routers to both services on the HTTP entrypoint only, on names under `${HOME_DOMAIN}`, with the proxy stack's `home-only` middleware; Nabu Casa's cloud relay from outside (configured in Home Assistant's config data) | A port forward; Authelia |
| Variables | `.env`: `TZ`, `APPDATA`, `HOME_DOMAIN`, `HA_SERIAL_DEVICE`, `HOST_DBUS_DIR`, `ESPHOME_USERNAME` (real data, #81), beside the `PUID`, `PGID` and `DOCKER_GID` the deployer adds to every stack. Secret file (`compose_stacks_secret_files.home_automation`), never a `.env` key: `ESPHOME_PASSWORD` (`esphome_password`, #81) | Home Assistant's own secrets (its `secrets.yaml`, in its config data) |

## Acceptance criteria

- [x] Given `stacks/home_automation/compose.yaml`, then `docker compose config` passes with the example
  values, both services use `network_mode: host`, and neither has a `depends_on`.
- [x] Then the device line reads `${HA_SERIAL_DEVICE}`, and the only host path outside `${APPDATA}` is
  `${HOST_DBUS_DIR}`, mounted `:ro`; each `${APPDATA}` source is a row of the appdata layout.
- [x] Then every image is pinned by tag and digest.
- [x] Then ESPHome's dashboard password is passed as the secret file `esphome_password`, not an environment
  variable: no service's environment holds it or references `ESPHOME_PASSWORD`, and the `compose_stacks` role
  refuses the file when its content is empty or only whitespace.
- [x] Then each service's `privileged`, host networking and added capabilities (`homeassistant`:
  `NET_ADMIN`, `NET_RAW`) are listed in this PRD as kept, accepted debt per D14(a).
- [x] Then the stack's Traefik routers are on the HTTP entrypoint only, on names under `${HOME_DOMAIN}`, with
  the `home-only` middleware and without Authelia; none is on the HTTPS entrypoint (D12(a)).
- [x] Given the `compose_stacks` scenario with all four stacks enabled, then they deploy in the order proxy,
  monitoring, media, home automation.
- [ ] The maintainer's apply: Home Assistant starts, sees the Zigbee stick, and is reachable through Traefik
  at home and over the VPN; from outside without the VPN it is reachable through Nabu Casa's relay, while the
  router forwards no port for it. ESPHome's dashboard asks for its login on its home-only name and on port
  6052 alike (#81).

## Milestones

1. [x] `stacks/home_automation/` and its example values.

## Decisions and open questions

- D14(a) of the [design](../docs/design/decisions.md#decisions-for-the-maintainer), decided: both services
  keep `privileged: true` and host networking as today, and `homeassistant` keeps its added capabilities
  `NET_ADMIN` and `NET_RAW` (`esphome` adds none), as accepted debt, narrowed to the device and capabilities
  needed in a later hardening PRD. A privileged container on the host network is as good as root on the host
  ([security model](../docs/design/security-model.md#containers-with-host-access)).
- ESPHome's dashboard login (#81, decided): the old setup's dashboard had no login at all and listens on all
  addresses, port 6052, on the host network, and it compiles and runs code (external components, PlatformIO
  scripts) in a privileged container, so any device at home was root on the host. The stack now passes
  `USERNAME` from `.env` (`ESPHOME_USERNAME`, real data) in Compose's required form
  (`${ESPHOME_USERNAME:?...}`), and the password (`ESPHOME_PASSWORD`, a secret) as the secret file
  `secrets/esphome_password` (root, `0600`; ESPHome's image runs as root), both in the secrets backend.
  ESPHome reads `PASSWORD` from its environment alone, so the service's entrypoint (`/bin/sh -c`) sets it
  from `/run/secrets/esphome_password` inside the process, exits when the file is missing or empty, and then
  execs the image's own entrypoint and command (`/entrypoint.sh dashboard /config`); the role also refuses an
  empty or whitespace-only secret file. So the login fails closed, and the password is not in the container's
  environment as Compose sets it, which Traefik can read through the socket proxy
  (`GET containers/<id>/json`): the maintainer's choice, as for Notifiarr's secrets in PRD #13. The
  entrypoint and command restate the image's, so a Renovate bump that changes them needs this wrapper
  changed too; the maintainer's apply confirms the dashboard asks for this login. The login, not Authelia on the
  router, because it also covers the direct port 6052 on the host network, which a router's middleware would
  not, and needs no HTTPS name. Left as accepted debt: whoever is logged in is root on the host, and the login
  travels over plain HTTP at home ([security model](../docs/design/security-model.md#accepted-risk-plain-http-at-home-and-over-the-vpn));
  the later hardening PRD narrows its privileges.
- Home Assistant's port (8123) and ESPHome's are open on the host network to the home network and the VPN,
  as today; the router forwards neither. Home Assistant's `http:` settings (`use_x_forwarded_for`,
  `trusted_proxies`) and its Nabu Casa link are its config data, restored as they are.
- Home Assistant's `http.trusted_proxies` lists only Traefik's own address as Home Assistant sees it, never a
  whole subnet and never the home subnets, and `use_x_forwarded_for` is on only with that: widened, it would
  let a device at home that reaches 8123 directly, or a co-tenant of a trusted subnet (authelia, fail2ban-ui,
  wg-easy, ...), forge `X-Forwarded-For` and get past `ip_ban_enabled`. Traefik reaches Home Assistant through
  `host.docker.internal`, so Home Assistant sees the source address of Traefik's interface on the network that
  carries Traefik's default route. Pinned since #81: `compose_stacks` creates proxy-net on its pinned subnet
  (`compose_stacks_proxy_net_subnet`), and the proxy stack gives Traefik the fixed address
  `TRAEFIK_PROXY_NET_ADDRESS` on it, with `gw_priority` so proxy-net carries its default route; both are real
  data in the secrets backend. `http.trusted_proxies` lists that one address. The maintainer checks at the
  apply, in Home Assistant's log, that requests through Traefik come from it.
- Home Assistant and ESPHome run as root in their images, so their appdata is on the ownership plan's
  [exception list](../docs/design/ownership.md#ownership-exceptions): owner root, the appdata group reading,
  never the service account's, because write access to either configuration is root on the host. The
  maintainer's inventory of the mini-PC confirms it: their folders are owned by root, with part of Home
  Assistant's copied in by hand under the maintainer's own account, which the restore resets.
- The Zigbee stick is the only USB serial device on the host (the maintainer's inventory), a USB ACM device
  owned by group `dialout`. Home Assistant is privileged, so it needs no group for it; the device is named by
  its `by-id` link because `/dev/ttyACM0` can go to another USB serial device after a reboot
  ([defect 18](../docs/design/old-setup.md#defects-of-the-old-setup-that-the-migration-fixes)). The
  maintainer sets the real link in the inventory; it holds the stick's serial number, so it is real data.
- The old appdata holds folders of the commented-out `zigbee2mqtt` and `mosquitto` and of two voice services
  that are not in the old Compose file. They stay on the NAS's snapshot and are not restored
  ([unmapped folders](../docs/design/ownership.md#unmapped-folders)); bringing one back is that service's PR.
- The stack has no stack-specific `.env` key beyond the list above (the deployer adds `PUID`, `PGID`,
  `APPDATA` and `DOCKER_GID` to every stack's `.env`): the old `.env-example`'s `HA_INFLUXDB_*` reach no
  service (#12).
