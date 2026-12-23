# PRD plan-10: The home automation stack

**Status:** Draft
**Issue:** none yet. Opened when the maintainer accepts the plan (issue #2); the file is then renamed
`<n>-home-automation-stack.md` ([prds/README.md](README.md#migration-plan)).

## Problem

Home Assistant and ESPHome sit in the one Compose file, Home Assistant `depends_on` services of three other
groups (Traefik, Transmission, InfluxDB, Grafana, Telegraf), and the Zigbee stick's device path is written
into the file.

## Outcome

`stacks/home_automation/compose.yaml` runs Home Assistant and ESPHome as the `home_automation` project on the
host network, with no dependency on other stacks, the USB device from a variable, and Traefik still routing to
them through the host gateway.

## Scope

| | In scope | Out of scope |
|---|---|---|
| Services | `homeassistant`, `esphome` at the old pinned tags | `zigbee2mqtt` and `mosquitto` (commented out in the old file) |
| Devices | `HA_SERIAL_DEVICE` (default `/dev/ttyACM0`) | Bluetooth beyond the old `dbus` mount |
| Variables | `.env`: `TZ`, `APPDATA`, `HA_SERIAL_DEVICE` | Home Assistant's own secrets (its `secrets.yaml`, in its config data) |

## Acceptance criteria

- [ ] Given `stacks/home_automation/compose.yaml`, then `docker compose config` passes with the example
  values, both services use `network_mode: host`, and neither has a `depends_on`.
- [ ] Then the device line reads `${HA_SERIAL_DEVICE}`.
- [ ] Given the `compose_stacks` scenario with all four stacks enabled, then they deploy in the order proxy,
  monitoring, media, home automation.
- [ ] The maintainer's apply: Home Assistant starts, sees the Zigbee stick, and is reachable through Traefik.

## Milestones

1. [ ] `stacks/home_automation/` and its example values.

## Decisions and open questions

- `privileged: true` stays for both services as today; narrowing it to the device and capabilities needed is
  a later change.
