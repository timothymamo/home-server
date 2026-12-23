# PRD plan-10: The home automation stack

**Status:** Draft. Depends on decision D14.
**Issue:** none yet. Opened when the maintainer accepts the plan (issue #2); the file is then renamed
`<n>-home-automation-stack.md` ([prds/README.md](README.md#migration-plan)).

## Problem

Home Assistant and ESPHome sit in the one Compose file, Home Assistant `depends_on` services of three other
groups (Traefik, Transmission, InfluxDB, Grafana, Telegraf), and the Zigbee stick's device path is written
into the file.

## Outcome

`stacks/home_automation/compose.yaml` runs Home Assistant and ESPHome as the `home_automation` project
([ADR 0011](../docs/adr/0011-deploy-one-compose-project-per-stack-with-ansible.md)) on the host network, with no dependency on other stacks, the USB device from a variable, and Traefik still routing to
them through the host gateway.

## Scope

| | In scope | Out of scope |
|---|---|---|
| Services | `homeassistant`, `esphome` at the old pinned tags, now with digests | `zigbee2mqtt` and `mosquitto` (commented out in the old file) |
| Mounts | `${APPDATA}/homeassistant` and `${APPDATA}/esphome/config` per the design's [appdata layout](../docs/design.md#appdata-layout); host paths only from the [allowlist](../docs/design.md#host-path-allowlist): `HOST_DBUS_DIR` (read-only, as the old `/run/dbus` mount) | |
| Devices | `HA_SERIAL_DEVICE` (default `/dev/ttyACM0`) | Bluetooth beyond the old `dbus` mount |
| Variables | `.env`: `TZ`, `APPDATA`, `HA_SERIAL_DEVICE`, `HOST_DBUS_DIR` | Home Assistant's own secrets (its `secrets.yaml`, in its config data) |

## Acceptance criteria

- [ ] Given `stacks/home_automation/compose.yaml`, then `docker compose config` passes with the example
  values, both services use `network_mode: host`, and neither has a `depends_on`.
- [ ] Then the device line reads `${HA_SERIAL_DEVICE}`, and the only host path outside `${APPDATA}` is
  `${HOST_DBUS_DIR}`, mounted `:ro`; each `${APPDATA}` source is a row of the appdata layout.
- [ ] Then every image is pinned by tag and digest.
- [ ] Then each service's `privileged`, host networking and added capabilities (`homeassistant`:
  `NET_ADMIN`, `NET_RAW`) are listed in this PRD as kept or narrowed, per D14.
- [ ] Given the `compose_stacks` scenario with all four stacks enabled, then they deploy in the order proxy,
  monitoring, media, home automation.
- [ ] The maintainer's apply: Home Assistant starts, sees the Zigbee stick, and is reachable through Traefik.

## Milestones

1. [ ] `stacks/home_automation/` and its example values.

## Decisions and open questions

- D14 of the [design](../docs/design.md#decisions-for-the-maintainer): the recommendation keeps
  `privileged: true` and host networking for both services as today, as accepted debt, and narrows them to
  the device and capabilities needed in a later hardening PRD; the other option narrows them here. A
  privileged container on the host network is as good as root on the host
  ([security model](../docs/design.md#containers-with-host-access)).
