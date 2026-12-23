# PRD plan-07: The proxy stack

**Status:** Draft. Depends on decisions D12, D13 and D14.
**Issue:** none yet. Opened when the maintainer accepts the plan (issue #2); the file is then renamed
`<n>-proxy-stack.md` ([prds/README.md](README.md#migration-plan)).

## Problem

Traefik, Authelia, fail2ban, its UI and wg-easy sit in the one Compose file with every other service, with
the user's home path, the domain and the time zone written into it, and their variables partly missing from
`.env-example`. Traefik serves the internet with the Docker socket mounted, and the admin UIs are on plain
HTTP.

## Outcome

`stacks/proxy/compose.yaml` runs the five services as the `proxy` Compose project
([ADR 0011](../docs/adr/0011-deploy-one-compose-project-per-stack-with-ansible.md)), with every per-host
value and secret from its `.env`, fail2ban's jails and filters beside it, images pinned by tag and digest,
and every admin UI behind Authelia on HTTPS, reachable from the network only through Traefik.

## Scope

| | In scope | Out of scope |
|---|---|---|
| Services | `web` (Traefik), `authelia`, `fail2ban`, `fail2ban-ui`, `wg-easy`, at the old repository's pinned image tags, now with digests; a filtering Docker socket proxy if D13 chooses it | New services; Authelia's own configuration and Traefik's own config, dynamic config and `acme.json` (appdata, `${APPDATA}/traefik`) |
| Files | `stacks/proxy/fail2ban/` (seed script, jails, filter) | |
| Mounts | `${APPDATA}/<path>` per the design's [appdata layout](../docs/design.md#appdata-layout) (`traefik`, `traefik-logs`, `authelia`, `fail2ban-lsio`, `fail2ban-ui`, `wireguard`); a named volume for fail2ban's socket folder (the old `config/fail2ban-run`); host paths only from the [allowlist](../docs/design.md#host-path-allowlist): `AUTH_LOG`, `HOST_MODULES_DIR`, `DOCKER_SOCKET` | |
| Networks | `proxy-net`, `media-net`, `monitoring-net` as external; `wg` as the stack's own, with its IPv4 and IPv6 subnets and wg-easy's static addresses in them as variables; under D13(a), the stack's own `internal: true` network that only the socket proxy and Traefik join | |
| Variables | `.env`: `TZ`, `APPDATA`, `DOMAIN`, `ACME_EMAIL`, `DUCKDNS_TOKEN` (secret), `WG_HOST`, `WG_ALLOWED_IPS`, `WG_DEFAULT_DNS`, `WG_SUBNET_V4`, `WG_SUBNET_V6`, `WG_ADDRESS_V4`, `WG_ADDRESS_V6`, `AUTH_LOG`, `HOST_MODULES_DIR`, `DOCKER_SOCKET`, and under D13(a) `DOCKER_HOST` (the socket proxy's `tcp://` address on its internal network, Traefik's Docker endpoint). Secrets passed as files (Compose `secrets:` or `*_FILE`) where an image supports it, listed here | |
| Renovate | `pinDigests` for the Compose manager in `.github/renovate.json5` | Other Renovate changes |

## Acceptance criteria

- [ ] Given `stacks/proxy/compose.yaml`, then `docker compose config` passes with `inventories/example/`'s
  values (documentation ranges only: `192.0.2.0/24` and `2001:db8::/64` for the `wg` subnets), and the file
  holds no literal host path (every volume source starts with `${APPDATA}`, is a named volume, a path relative
  to the stack's folder, or one of `${AUTH_LOG}`, `${HOST_MODULES_DIR}`, `${DOCKER_SOCKET}`, each mounted
  `:ro`), no domain, no address and no time zone literal.
- [ ] Then every `${APPDATA}/<path>` source is a row of the design's appdata layout for this stack.
- [ ] Then every image is pinned by tag and digest (`<name>:<tag>@sha256:<digest>`, no `latest`), Renovate's
  config has `pinDigests` for the Compose manager, and its dry run finds each image.
- [ ] Then the `wg` network's subnets are `${WG_SUBNET_V4}` and `${WG_SUBNET_V6}`, and wg-easy's addresses on
  it are `${WG_ADDRESS_V4}` and `${WG_ADDRESS_V6}`.
- [ ] Then the Traefik dashboard, wg-easy and fail2ban-ui are routed only on the HTTPS entrypoint with the
  Authelia middleware (or the dashboard is off), per D12; no router with the Authelia middleware is on the
  HTTP entrypoint, and HTTP redirects to HTTPS. Under D12(b) the LAN-only names use the wildcard certificate,
  so no per-name certificate puts them in the Certificate Transparency logs.
- [ ] Then no service but Traefik (80, 443) and wg-easy's WireGuard port (UDP) publishes a port on a
  non-loopback address: wg-easy's UI and fail2ban-ui bind `127.0.0.1` only, if at all (which holds on Docker
  Engine 28.0 or later, D6).
- [ ] Then, if D13 chooses the socket proxy, only the socket proxy mounts `${DOCKER_SOCKET}`; it allows only
  `GET` on `/_ping`, `/version`, `/info`, `/containers/json`, `/containers/{id}/json`, `/networks`,
  `/networks/{id}` and `/events`, filtered by method and exact path (the
  [design's allowlist](../docs/design.md#containers-with-host-access)), and nothing else: through it,
  `GET /containers/{id}/archive?path=/` and `GET /containers/{id}/export` are refused, as are `logs`,
  `attach` (including `/attach/ws`), `top`, `changes` and anything that writes; it joins only
  the stack's own `internal: true` network, which only it and Traefik join (never `proxy-net`,
  `media-net` or `monitoring-net`); Traefik's Docker endpoint is `${DOCKER_HOST}` and Traefik mounts no
  socket. The PRD's last section records that the proxy still lets Traefik read every container's
  environment (`GET /containers/{id}/json`). If D13 accepts the risk, the PRD's last section says so.
- [ ] Then every secret whose image reads it from a file is passed as a file, not an environment variable.
- [ ] Then each service that keeps `privileged`, host networking or an added capability (`fail2ban`: host
  network, `NET_ADMIN`, `NET_RAW`; `wg-easy`: `NET_ADMIN`, `SYS_MODULE`) is listed in this PRD, per D14.
- [ ] Then `proxy-net`, `media-net` and `monitoring-net` are `external: true`.
- [ ] Given the `compose_stacks` scenario with the proxy stack enabled, then its `.env` holds exactly the
  variables above, mode `0600`.
- [ ] The maintainer's apply: on the host, HTTPS on the public names gets a valid certificate, Authelia's
  login appears for wg-easy, fail2ban-ui and the dashboard (if on), and `fail2ban-client status` lists the
  three jails.

## Milestones

1. [ ] `stacks/proxy/`, `pinDigests`, and the stack's entries in `inventories/example/` and the
   `compose_stacks` scenario.
2. [ ] Its secrets and real values in the backend (the maintainer, in commits of their own).

## Decisions and open questions

- D12 (HTTPS on the LAN-only names, or plain HTTP as an accepted risk), D13 (the Docker socket) and D14
  (privileged containers and capabilities) of the [design](../docs/design.md#decisions-for-the-maintainer).
  This PRD does not start before they are decided.
- fail2ban reads the host's auth log through `${AUTH_LOG}`, which needs `rsyslog` (plan-02).
- fail2ban (host network) calls back to its UI on `127.0.0.1`, so fail2ban-ui keeps a loopback-only port.
- The socket proxy's path rules are anchored at both ends, allow the optional `/v1.NN` prefix and match the
  path after normalisation (no `..` or `//` route to `archive`); the refusal checks include the versioned
  form (`/v1.47/containers/{id}/archive`).
- wg-easy keeps the `/lib/modules` mount (`${HOST_MODULES_DIR}`, read-only) to load the WireGuard module, as
  today.
