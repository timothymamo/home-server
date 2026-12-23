# PRD plan-07: The proxy stack

**Status:** Draft
**Issue:** none yet. Opened when the maintainer accepts the plan (issue #2); the file is then renamed
`<n>-proxy-stack.md` ([prds/README.md](README.md#migration-plan)).

## Problem

Traefik, Authelia, fail2ban, its UI and wg-easy sit in the one Compose file with every other service, with
the user's home path, the domain and the time zone written into it, and their variables partly missing from
`.env-example`.

## Outcome

`stacks/proxy/compose.yaml` runs the five services as the `proxy` Compose project, with every per-host value
and secret from its `.env`, fail2ban's jails and filters beside it, and the dashboard no longer open without
authentication.

## Scope

| | In scope | Out of scope |
|---|---|---|
| Services | `web` (Traefik), `authelia`, `fail2ban`, `fail2ban-ui`, `wg-easy`, at the old repository's pinned image tags | New services; Authelia's own configuration (in its config data) |
| Files | `stacks/proxy/fail2ban/` (seed script, jails, filter) | Traefik's `acme.json` (config data) |
| Networks | `proxy-net`, `media-net`, `monitoring-net` as external; `wg` as the stack's own, its subnets as variables | |
| Variables | `.env`: `TZ`, `APPDATA`, `DOMAIN`, `ACME_EMAIL`, `DUCKDNS_TOKEN` (secret), `WG_HOST`, `WG_ALLOWED_IPS`, `WG_DEFAULT_DNS` | |

## Acceptance criteria

- [ ] Given `stacks/proxy/compose.yaml`, then `docker compose config` passes with `inventories/example/`'s
  values, and the file holds no host path outside `${APPDATA}`, no domain and no time zone literal.
- [ ] Then every image is pinned by tag (no `latest`), and Renovate's dry run finds each one.
- [ ] Then Traefik's dashboard router uses the Authelia middleware, or the dashboard is off (D12).
- [ ] Then `proxy-net`, `media-net` and `monitoring-net` are `external: true`.
- [ ] Given the `compose_stacks` scenario with the proxy stack enabled, then its `.env` holds exactly the
  variables above, mode `0600`.
- [ ] The maintainer's apply: on the host, HTTPS on the public names gets a valid certificate, Authelia's
  login appears for wg-easy, and `fail2ban-client status` lists the three jails.

## Milestones

1. [ ] `stacks/proxy/` and its entries in `inventories/example/` and the `compose_stacks` scenario.
2. [ ] Its secrets in the backend (the maintainer).

## Decisions and open questions

- D12 of the [design](../docs/design.md#decisions-for-the-maintainer).
- fail2ban reads the host's `/var/log/auth.log`, which needs `rsyslog` (plan-02).
