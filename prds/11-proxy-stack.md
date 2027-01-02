# PRD #11: The proxy stack

**Status:** Draft
**Issue:** [#11](https://github.com/timothymamo/home-server/issues/11)

## Problem

Traefik, Authelia, fail2ban, its UI and wg-easy sit in the one Compose file with every other service, with
the user's home path, the domain and the time zone written into it, and their variables partly missing from
`.env-example`. Traefik serves the internet with the Docker socket mounted, and the admin UIs are on plain
HTTP.

## Outcome

`stacks/proxy/compose.yaml` runs the five services as the `proxy` Compose project
([ADR 0011](../docs/adr/0011-deploy-one-compose-project-per-stack-with-ansible.md)), with every per-host
value and secret from its `.env`, fail2ban's jails and filters beside it, images pinned by tag and digest.
Only wg-easy is reachable from the internet: its WireGuard port (UDP), and its web UI on HTTPS behind
Authelia. Every other name Traefik routes is reached only at home or over WireGuard, on plain HTTP, with no
Authelia (D12(a), the [exposure model](../docs/design/security-model.md#exposure)).

## Scope

| | In scope | Out of scope |
|---|---|---|
| Services | `web` (Traefik), `authelia`, `fail2ban`, `fail2ban-ui`, `wg-easy`, at the old repository's pinned image tags, now with digests; a filtering Docker socket proxy (D13(a)), `wollomatic/socket-proxy`, configured by its command's flags; the `home-only` IP allowlist middleware, defined by labels on Traefik, which every other stack's routers use and Traefik's static configuration sets on the HTTP entrypoint (`--entrypoints.web.http.middlewares=home-only@docker`, in the `web` service's command, which is Traefik's whole static configuration: with command-line flags Traefik reads no static configuration file; checked on the maintainer's apply); Authelia's access policy (`access_control` and `regulation`) as a file in the stack folder, `stacks/proxy/authelia/access-control.yml`, with no domain literal: the rule's domain is the Go template action `{{ env "WG_UI_HOST" }}`, written as a quoted YAML string (`domain: '{{ env "WG_UI_HOST" }}'`) so the unrendered file also parses, which Authelia's `template` configuration filter fills in from the container's environment (Authelia does not expand `${...}`, and Compose interpolates only `compose.yaml` and `.env`); the `authelia` service's `environment:` passes `WG_UI_HOST=${WG_UI_HOST}`, `X_AUTHELIA_CONFIG_FILTERS=template` and `X_AUTHELIA_CONFIG=/config/configuration.yml,/policy/access-control.yml`, and mounts the file read-only by relative path (`./authelia/access-control.yml:/policy/access-control.yml:ro`), beside `${APPDATA}/authelia` on `/config` and never copied into appdata (a folder of its own, so Docker creates no mount point file in appdata) | New services; the rest of Authelia's configuration (users, session and storage secrets) and Traefik's own config, dynamic config and `acme.json` (appdata, `${APPDATA}/traefik`) |
| Files | `stacks/proxy/fail2ban/` (seed script, jails, filter); `stacks/proxy/authelia/access-control.yml` (Authelia's access policy, mounted read-only on `/policy`, never copied into appdata) | |
| Mounts | `${APPDATA}/<path>` per the design's [appdata layout](../docs/design/compose-stacks.md#appdata-layout) (`traefik`, `traefik-logs`, `authelia`, `fail2ban-lsio`, `fail2ban-ui`, `wireguard`); a named volume for fail2ban's socket folder (the old `config/fail2ban-run`); host paths only from the [allowlist](../docs/design/compose-stacks.md#host-path-allowlist): `AUTH_LOG`, `HOST_MODULES_DIR`, `DOCKER_SOCKET` | |
| Networks | `proxy-net`, `media-net`, `monitoring-net` as external; the stack's own: `wg`, with its IPv4 and IPv6 subnets and wg-easy's static addresses in them as variables; `wg-net`, which only wg-easy and Traefik join (Traefik reaches wg-easy's UI there, never on proxy-net; superseded by #153, which removed `wg-net`: Traefik reaches wg-easy's UI on `wg` at `WG_ADDRESS_V4`); `docker-api`, `internal: true`, which only the socket proxy and Traefik join (D13(a)); `fail2ban-ui`, which fail2ban-ui alone joins, its port published on the loopback (#85); `fail2ban` on the host network | |
| Exposure | The [exposure model](../docs/design/security-model.md#exposure): wg-easy's web UI (`WG_UI_HOST`, `wg-easy.<domain>`) and Authelia's portal (`AUTHELIA_HOST`, `auth.<domain>`) on the HTTPS entrypoint with the wildcard certificate `*.<domain>` from DuckDNS's DNS challenge (A1); the Traefik dashboard on during the migration, as a home-only name, behind `TRAEFIK_DASHBOARD` (A3: the command's `--api=${TRAEFIK_DASHBOARD}`, so `false` turns off the whole API, never `--api.insecure`); every other router on the HTTP entrypoint with the `home-only` middleware, but fail2ban-ui, which has no login and so no router, reached only through an SSH tunnel to its loopback port (#85); the router's port-forward list | HTTPS on the home-only names (D12(b), a possible later PRD) |
| Variables | `.env`: `TZ`, `APPDATA`, `PUID`, `PGID` (Authelia's `user:`), `APPDATA_GID` (the appdata gid, `2001`, A17; the `fail2ban` service's `PGID`; a dedicated uid for its `PUID`, if the first milestone chooses one, is a variable beside it), `DOMAIN` (the maintainer's DuckDNS domain, real data; `example.duckdns.org` in `inventories/example/`), `HOME_DOMAIN` (the suffix of the names reached only at home or over the VPN), `HOME_SUBNETS` (for `home-only`: the home network's subnet and wg-easy's two addresses, `WG_ADDRESS_V4/32` and `WG_ADDRESS_V6/128`, never a WireGuard subnet; superseded by #148, which replaced "the home network's and the WireGuard subnets"), `WG_UI_HOST` (`wg-easy.<domain>`; example `wg-easy.example.duckdns.org`), `AUTHELIA_HOST` (`auth.<domain>`; example `auth.example.duckdns.org`), `ACME_EMAIL`, `TRAEFIK_DASHBOARD` (`true` or `false`, default `false`; `true` in the home inventory until a week after the cut-over, A3), `WG_PORT` (UDP, default `51820`), `WG_SUBNET_V4`, `WG_SUBNET_V6`, `WG_ADDRESS_V4`, `WG_ADDRESS_V6`, `TRAEFIK_WG_ADDRESS_V4` and `TRAEFIK_WG_ADDRESS_V6` (Traefik's fixed addresses on `wg`, #148), `HOST_LAN_ADDRESSES` (the host's LAN addresses wg-easy DNATs its clients' requests from, #148), `AUTH_LOG`, `HOST_MODULES_DIR`, `DOCKER_SOCKET`, `SOCKET_PROXY_HOST` (the socket proxy's `tcp://` address on its internal network, Traefik's Docker endpoint, passed to Traefik as its own `DOCKER_HOST`; the deployer refuses a `DOCKER_HOST` key in `.env`, PRD #10), `TRAEFIK_PROXY_NET_ADDRESS` (Traefik's fixed address on proxy-net, inside `compose_stacks_proxy_net_subnet`, real data; the one address Home Assistant's `http.trusted_proxies` lists, #81), and `DOCKER_GID` (the host's `docker` group, which the socket proxy runs as: the deployer reads it from the host and writes it, like `PUID`). Not in `.env`: `WG_HOST`, `WG_ALLOWED_IPS` and `WG_DEFAULT_DNS`, which wg-easy 15 does not read ([decisions](#decisions-and-open-questions)). Secrets passed as files (Compose `secrets:` or `*_FILE`) where an image supports it: `DUCKDNS_TOKEN` (secret, the DNS challenge's), the file `secrets/duckdns_token` in the stack's root-only `secrets/` folder (root, `0600`; Traefik runs as root; #62 item 4), read through `DUCKDNS_TOKEN_FILE`, never a `.env` key | |
| Renovate | `pinDigests` for the Compose manager in `.github/renovate.json5` | Other Renovate changes |

## Acceptance criteria

- [x] Given `stacks/proxy/compose.yaml`, then `docker compose config` passes with `inventories/example/`'s
  values (documentation ranges only: `203.0.113.0/24` and `2001:db8::/64` for the `wg` subnets, never the
  example home network's `192.0.2.0/24` or `media-net`'s `198.51.100.0/24`), and the file
  holds no literal host path (every volume source starts with `${APPDATA}`, is a named volume, a path relative
  to the stack's folder, or one of `${AUTH_LOG}`, `${HOST_MODULES_DIR}`, `${DOCKER_SOCKET}`, each mounted
  `:ro`), no domain, no address and no time zone literal.
- [x] Then every `${APPDATA}/<path>` source is a row of the design's appdata layout for this stack.
- [x] Then every image is pinned by tag and digest (`<name>:<tag>@sha256:<digest>`, no `latest`), Renovate's
  config has `pinDigests` for the Compose manager, and its dry run finds each image.
- [x] Then the `wg` network's subnets are `${WG_SUBNET_V4}` and `${WG_SUBNET_V6}`, and wg-easy's addresses on
  it are `${WG_ADDRESS_V4}` and `${WG_ADDRESS_V6}`.
- [x] Then only two routers are on the HTTPS entrypoint: wg-easy's web UI on `${WG_UI_HOST}` with the
  Authelia middleware, and Authelia's portal on `${AUTHELIA_HOST}`; their certificate is the wildcard
  `*.${DOMAIN}` alone (the routers' `tls.domains[0].main` label, no `sans` for the bare domain: DuckDNS holds
  one TXT record per domain, so the challenge for the bare domain and the wildcard cannot be answered at
  once), from Traefik's `duckdns` DNS-challenge provider with `DUCKDNS_TOKEN` (A1); and HTTP requests for
  those two names redirect to HTTPS.
- [x] Then every other router (the Traefik dashboard if on; fail2ban-ui has none since #85) is on the HTTP entrypoint only, on a
  name under `${HOME_DOMAIN}`, with the `home-only` middleware (an IP allowlist of `${HOME_SUBNETS}`) and
  without Authelia; no router with the Authelia middleware is on the HTTP entrypoint (D12(a)).
- [x] Then a check in `make test` asserts, over every stack's Compose file, that every
  `traefik.http.routers.<name>` names exactly one `traefik.http.routers.<name>.entrypoints` label (one
  entrypoint, `web` or `websecure`). Traefik's static configuration, which sets `home-only` on the HTTP
  entrypoint so every HTTP router gets the allowlist even without its own label, lives in
  `${APPDATA}/traefik` (out of this PRD's files) and is set and checked on the maintainer's apply (last
  criterion).
- [x] Then `${HOME_SUBNETS}` in `inventories/example/` holds only the home network's subnet and wg-easy's
  two addresses on `wg` (`192.0.2.0/24`, `203.0.113.42/32` and `2001:db8::2a/128`; superseded by #148, which
  replaced the whole WireGuard subnets `203.0.113.0/24` and `2001:db8::/64`), and the check fails if any of its CIDRs overlaps (contains, or is contained in)
  `172.16.0.0/12` (Docker's default address pool), the default bridge's subnet, the shared networks' pinned
  subnets (media-net's and proxy-net's) or the stacks' internal networks'. The check skips the
  `wg` network, inside which `HOME_SUBNETS` holds wg-easy's two addresses alone (#148); a negative test gives
  `HOME_SUBNETS` a sub-range (`172.17.0.0/16`) and the check fails.
- [x] Then the deployer refuses, on the host and before it changes anything, a `HOME_SUBNETS` entry that is not
  an IPv4 or IPv6 CIDR (an empty entry or one with whitespace included), is a `/0`, or overlaps the
  IPv4-mapped IPv6 range `::ffff:0:0/96`, `172.16.0.0/12` or a shared network's subnet (numeric prefix
  comparison, IPv4 and IPv6), with a message that names the stack and `HOME_SUBNETS` and never the value
  (#78).
- [x] Then Traefik's command makes the HTTP entrypoint the default (`--entrypoints.web.asDefault=true`), so a
  router without an entrypoints label is never on HTTPS (#78).
- [x] Then Traefik drops every capability but `NET_BIND_SERVICE` (`cap_drop: [ALL]`,
  `cap_add: [NET_BIND_SERVICE]`) (#78).
- [x] Then wg-easy is on `wg-net`, a network of its own that only it and Traefik join (`traefik.docker.network=wg-net`),
  and not on `proxy-net` (#78; superseded by #153, which removed `wg-net`: Traefik reaches wg-easy's UI on
  `wg`, which only the two join, and wg-easy is still not on `proxy-net`).
- [x] Then `stacks/proxy/authelia/access-control.yml` parses as YAML as it is (its template action is a
  quoted string), and, rendered with the example values (a check in `make test` that replaces each
  `{{ env "NAME" }}` with the example value of `NAME`, as Authelia's `template` filter does with its
  environment, fails on any other template action or on a leftover `{{`, and parses the result), has
  `access_control.default_policy: deny`, one rule whose domain is the example `WG_UI_HOST` with
  `policy: two_factor` (TOTP or WebAuthn enabled), and no rule with `bypass` or
  `one_factor`; `regulation` is enabled (`max_retries` above 0, a `find_time` and a `ban_time`); and wg-easy
  keeps its own password (`PASSWORD_HASH` or its successor, secret) as a second layer behind Authelia.
- [x] Then the `authelia` service's `environment:` sets `WG_UI_HOST=${WG_UI_HOST}`,
  `X_AUTHELIA_CONFIG_FILTERS=template` and an `X_AUTHELIA_CONFIG` that names
  `/policy/access-control.yml`, and the file is mounted
  `./authelia/access-control.yml:/policy/access-control.yml:ro`.
- [x] Then the `authelia` service's `user:` is `${PUID}:${PGID}` (never `1000:1000`, the admin user's uid on
  the new host).
- [x] Then the Traefik dashboard is off unless `TRAEFIK_DASHBOARD` is `true`: with `false`, `--api=false` turns
  off the whole API, so the dashboard router's labels stay but the router is inert (its service,
  `api@internal`, does not exist) and no dashboard router answers; `docker compose config` shows both
  values. With `true`, its router is on the HTTP entrypoint only,
  on a name under `${HOME_DOMAIN}`, with `home-only` and without Authelia
  (A3: on during the migration, off a week after the cut-over, [#16](16-cut-over-and-decommission.md)). If
  the dashboard's `api.dashboard` lives in the static configuration in `${APPDATA}/traefik` rather than in
  the service's command, the first milestone records it, and turning the dashboard off also changes that
  file (the maintainer's step in #16).
- [x] Then no service but Traefik (80, 443) and wg-easy's WireGuard port (`${WG_PORT}`, UDP) publishes a port
  on a non-loopback address: wg-easy's UI and fail2ban-ui bind `127.0.0.1` only, if at all (which holds on
  Docker Engine 28.0 or later, D6).
- [x] Then the socket proxy (D13(a)) is the only service that mounts `${DOCKER_SOCKET}`; it allows only
  `GET` on `/_ping`, `/version`, `/info`, `/containers/json`, `/containers/{id}/json`, `/networks`,
  `/networks/{id}` and `/events`, filtered by method and exact path (the
  [design's allowlist](../docs/design/security-model.md#containers-with-host-access)), and nothing else: through it,
  `GET /containers/{id}/archive?path=/` and `GET /containers/{id}/export` are refused, as are `logs`,
  `attach` (including `/attach/ws`), `top`, `changes` and anything that writes; it joins only
  the stack's own `internal: true` network, which only it and Traefik join (never `proxy-net`,
  `media-net` or `monitoring-net`); Traefik's Docker endpoint is `${SOCKET_PROXY_HOST}` (its `DOCKER_HOST`) and Traefik mounts no
  socket. The PRD's last section records that the proxy still lets Traefik read every container's
  environment (`GET /containers/{id}/json`).
- [x] Then every secret whose image reads it from a file is passed as a file, not an environment variable.
- [x] Then each service that keeps `privileged`, host networking or an added capability (`fail2ban`: host
  network, `NET_ADMIN`, `NET_RAW`; `wg-easy`: `NET_ADMIN`, `SYS_MODULE`) is listed in this PRD as kept,
  accepted debt per D14(a).
- [x] Then `proxy-net`, `media-net` and `monitoring-net` are `external: true`.
- [x] Given the `compose_stacks` scenario with the proxy stack enabled, then its `.env` holds exactly the
  variables above, mode `0600`; the check also allows `F2B_PUID`, `FAIL2BAN_PUID`, `F2B_UID` and
  `FAIL2BAN_UID` (names for the dedicated uid for the `fail2ban` service's `PUID`, if a milestone chooses one), and no
  other key.
- [ ] The maintainer's apply: from outside the home network without the VPN, wg-easy's public name gets a
  valid certificate and shows Authelia's login, a WireGuard client connects on `${WG_PORT}`, and no other
  name answers (a home-only name sent to 443 finds no router); at home and over the VPN, `fail2ban.<home
  domain>` finds no router (fail2ban-ui has none, #85), and fail2ban-ui answers through an SSH tunnel to the
  host's loopback (`ssh -L 8095:127.0.0.1:8095`, then `http://127.0.0.1:8095`); `fail2ban-client status`
  lists the three jails. Authelia asks for
  the second factor on wg-easy's name; `authelia config validate` passes on the host with both configuration
  files (`--config` the restored `configuration.yml` and the policy file, the filter on), the restored file
  holds no `access_control` or `regulation` key, and the effective rules are the policy file's. The
  maintainer sets `home-only` on the HTTP entrypoint in Traefik's static configuration in
  `${APPDATA}/traefik` (YAML `entryPoints: web: http: middlewares: [home-only@docker]`, or the CLI flag
  `--entrypoints.web.http.middlewares=home-only@docker`) and checks that a home-only router without its own
  `home-only` label answers from `HOME_SUBNETS` and is refused (403) from any other address. The maintainer
  confirms, from Traefik's access log, the source address Traefik sees for a request from a VPN client
  (wg-easy's `WG_ADDRESS_V4`, the one address every VPN client shares there, not a Docker bridge or gateway
  address; superseded by #148, which replaced "the client's WireGuard address") and that `HOME_SUBNETS` matches it
  without any Docker bridge subnet; if Traefik sees a bridge address, the allowlist is fixed before the
  cut-over, never widened to that subnet. With Traefik's capabilities dropped (#78) the maintainer checks that
  it binds 80 and 443, renews the certificate and writes `acme.json` in `${APPDATA}/traefik` and its access log
  in `${APPDATA}/traefik-logs` (root without `CAP_DAC_OVERRIDE` or `CAP_CHOWN` writes only where root's own
  mode allows: if a write fails, the folder's owner or mode is fixed, never a capability added), and that
  `docker inspect web` shows `CapDrop` `ALL` and `CapAdd` `NET_BIND_SERVICE` alone. With wg-easy on `wg-net`
  (#78) the maintainer checks that wg-easy's public name still reaches its UI through Authelia, that
  `docker network inspect wg-net` lists only `web` and `wg-easy` (superseded by #153, which removed `wg-net`:
  `docker network inspect proxy_wg` lists only `web` and `wg-easy`), and that from another container on
  `proxy-net` (authelia's, with `wget` or `curl` if it has one) `wg-easy:51821` does not answer.
  fail2ban-ui has no login of its own (only OIDC with an external provider, none configured: the
  [security model](../docs/design/security-model.md#exposure)), so it has no router and joins only a network
  of its own (#85): the maintainer checks that its port is published on `127.0.0.1:8095` alone (`ss -ltnp`),
  that `docker network inspect proxy_fail2ban-ui` lists `fail2ban-ui` alone, and that fail2ban's callback
  still reaches it there. Traefik has its fixed address on proxy-net (#81): `docker inspect web` shows
  `TRAEFIK_PROXY_NET_ADDRESS` on proxy-net, and its default route goes through proxy-net (`ip route` in the
  container, or Home Assistant's log showing that address for a request through Traefik).

## Milestones

1. [x] `stacks/proxy/`, `pinDigests`, and the stack's entries in `inventories/example/` and the
   `compose_stacks` scenario; the pinned Authelia tag checked against 4.38 (the `template` filter).
2. [ ] Its secrets and real values in the backend (the maintainer, in commits of their own).

## Decisions and open questions

- Decided ([design](../docs/design/decisions.md#decisions-for-the-maintainer)): D12(a), plain HTTP for the
  home-only names as an accepted risk ([security model](../docs/design/security-model.md#accepted-risk-plain-http-at-home-and-over-the-vpn));
  D13(a), the socket proxy; D14(a), privileges carried over as accepted debt.
- Answered by the maintainer ([answers](../docs/design/decisions.md#answers-to-the-plans-open-points)): A1
  (the public names and their wildcard certificate), A3 (the dashboard during the migration), A7 (the policy
  file in `stacks/proxy/authelia/`, accepted), A16 (`WG_PASSWORD` dropped and rotated) and A17
  (`APPDATA_GID` is `2001`).
- **The public names (A1).** Authelia's forward-auth redirects the browser to its own portal, so the portal
  has a public HTTPS name of its own: `auth.<domain>` (`AUTHELIA_HOST`), and wg-easy's UI is
  `wg-easy.<domain>` (`WG_UI_HOST`), both under the maintainer's DuckDNS domain (`DOMAIN`, real data in the
  backend). The certificate is the wildcard `*.<domain>` from DuckDNS's DNS challenge, with `DUCKDNS_TOKEN`,
  which the live `.env` already holds. Only those two names are routed on HTTPS; the home-only names stay on
  plain HTTP under `HOME_DOMAIN` (D12(a)); D12(b), later, would reuse the same wildcard.
- **The Traefik dashboard (A3)** is on during the migration (`TRAEFIK_DASHBOARD=true` in the home inventory),
  a home-only name reached at home or over the VPN only, and turned off a week after the cut-over, once
  everything works: #16's guide has the step.
- Authelia's access policy lives in the stack folder so that review and `make test` see it; it needs an
  Authelia release with configuration filters and the `template` filter (`X_AUTHELIA_CONFIG_FILTERS=template`)
  and several configuration files: Authelia 4.38 or later. The first milestone checks the old pinned tag
  against that minimum and, if it is older, records the upgrade (a Renovate PR) before the stack uses the
  policy file; the policy itself does not change.
- The policy file is the only source of `access_control` and `regulation`. The restored
  `${APPDATA}/authelia/configuration.yml` holds both today, and Authelia merges its configuration files, so
  before the stack's first start the maintainer removes both keys from it (the cut-over's restore step, #16).
  The maintainer's apply runs `authelia config validate` with both files, as the service loads them, and
  checks the effective rules are the policy file's (`default_policy: deny`, the one `two_factor` rule).
- The router's two port forwards (the WireGuard port, UDP, and 443) are the
  [security model's list](../docs/design/security-model.md#the-routers-port-forwards). Those two are already
  the only ones today; the cut-over (#16) checks the router's forwards are exactly those two and removes any
  other (port 80 included), which today means no change.
- fail2ban reads the host's auth log through `${AUTH_LOG}`, which needs `rsyslog` (#6).
- fail2ban (host network) calls back to its UI on `127.0.0.1`, so fail2ban-ui keeps a loopback-only port.
- The socket proxy's path rules are anchored at both ends, allow the optional `/v1.NN` prefix and match the
  path after normalisation (no `..` or `//` route to `archive`); the refusal checks include the versioned
  form (`/v1.47/containers/{id}/archive`).
- wg-easy keeps the `/lib/modules` mount (`${HOST_MODULES_DIR}`, read-only) to load the WireGuard module, as
  today.
- From the maintainer's inventory of the mini-PC (read-only input; generic facts only):
  - **Authelia runs as `${PUID}:${PGID}`.** The old file sets `user: "1000:1000"`, the admin user's uid on the
    new host ([ownership plan](../docs/design/ownership.md#accounts-and-groups)); its folder takes the
    default owner ([acceptance criterion](#acceptance-criteria): the `authelia` service's `user:`).
  - **fail2ban's bans must reach Docker's published ports.** Today its Traefik jails reject banned addresses
    in a chain on the `input` hook, which the packets for Traefik's published ports never pass (they are
    translated to the container and pass `forward`): the bans block nothing
    ([defect 14](../docs/design/old-setup.md#defects-of-the-old-setup-that-the-migration-fixes)). The Traefik
    jails' action works on Docker's `DOCKER-USER` chain (or an nftables chain on the `forward` hook) and
    matches the original destination port; the sshd jail stays on `input`. The maintainer's apply bans a test
    address and checks that it gets no answer on 443 (`fail2ban-client set <jail> banip`, then `unbanip`).
  - **fail2ban's mounted folder, `fail2ban-lsio`, is never the service account's** (the old `fail2ban`
    folder is unmapped). Its linuxserver image runs without `PUID` today, so the folder belongs to the image's
    default user (`911`); its configuration names the commands fail2ban runs with `NET_ADMIN` on the host
    network. Like every linuxserver image it runs `lsiown -R abc:abc /config` when it starts, so the folder
    takes the service's `PUID` and `PGID` (`911` each when unset) at every start, whatever the restore set.
    The first milestone confirms that behaviour on the pinned image, sets `PGID` on the `fail2ban` service to
    the appdata gid (`${APPDATA_GID}`), and either leaves `PUID` unset (`911`) or sets it to a dedicated uid of its own, never the
    service account's; the ownership plan's exception for `fail2ban-lsio` follows: `owner` that uid (`911`
    by default), `group` the appdata gid (the service's `PGID`), `mode: u=rwX,g=rX,o=`
    ([exceptions](../docs/design/ownership.md#ownership-exceptions)).
  - **The live `.env`'s keys, by name**, beyond the old `.env-example`: `ZERO_SSL_EMAIL` (now `ACME_EMAIL`,
    real data), `WG_HOST`, `WG_ALLOWED_IPS` and `WG_DEFAULT_DNS` (same names, real data, not secret).
    `WG_PASSWORD` is in the live `.env` but the Compose file passes it to no service, and `WG_DEVICE` is
    commented out: neither is carried over. The maintainer rotates the WireGuard password all the same
    (A16; it is on #16's rotation checklist). wg-easy's release line in use (15) keeps its login, and much of
    its configuration, in its own data (`${APPDATA}/wireguard`, restored as it is), so the acceptance
    criterion's "own password" is that login; the first milestone checks which `WG_*` variables the pinned
    release still reads and drops from `.env` those it ignores. `DUCKDNS_TOKEN` (secret) keeps its name.
  - The router forwards exactly the two ports of the
    [security model's list](../docs/design/security-model.md#the-routers-port-forwards) today, to the host;
    Traefik publishes 80 and 443 on every address and wg-easy its WireGuard port, while wg-easy's UI and
    fail2ban-ui bind `127.0.0.1`: the stack keeps that.

### What the first milestone found and decided

- **Accepted debt (D14(a)), kept as it is:** `fail2ban` keeps the host network and `NET_ADMIN` and
  `NET_RAW` (its bans change the host's own firewall); `wg-easy` keeps `NET_ADMIN` and `SYS_MODULE` (its
  interface and the WireGuard module) and its sysctls. No service is `privileged`. A hardening PRD after #16
  narrows them.
- **The socket proxy still shows every container's environment.** Traefik's Docker provider needs
  `GET /containers/{id}/json`, which returns each container's `Config.Env`: whoever controls Traefik reads every
  secret a stack passes as an environment variable. Hence the secrets passed as files where the image allows
  (`DUCKDNS_TOKEN` here).
- **The socket proxy is `wollomatic/socket-proxy` (1.14.0),** a scratch image that takes its allowlist as
  command flags: one `-allowGET` regex, which the proxy anchors (`^...$`) and matches against the path without
  its query, with the optional `/v1.NN` prefix and container and network ids that start with a letter or digit
  (so no `..` or `//` route reaches `archive`); `-allowHEAD` on `/_ping` alone; no other method, so every write
  is refused; `-allowfrom=web`, so only Traefik is served. It runs as `65534:${DOCKER_GID}` with a read-only
  root, every capability dropped and `no-new-privileges`, and mounts the socket `:ro`; it listens on `0.0.0.0`
  (every IPv4 address of the container: `docker-api` has no IPv6) on that internal network alone. Traefik gets both
  `DOCKER_HOST` and `--providers.docker.endpoint` set to `${SOCKET_PROXY_HOST}`.
- **`DOCKER_GID` is the deployer's.** `compose_stacks` reads the host's `docker` group (`getent`) when it
  deploys and writes its gid into every stack's `.env`, as it writes `PUID`, `PGID` and `APPDATA`; it refuses
  the key in `compose_stacks_env`, and with `compose_stacks_deploy` on it fails if the group is missing. The
  gid is whatever Docker's packages gave the group, so no inventory holds it.
- **wg-easy 15 reads none of `WG_HOST`, `WG_ALLOWED_IPS`, `WG_DEFAULT_DNS`:** its host, port, DNS, allowed IPs
  and login are in its database in `${APPDATA}/wireguard`, restored as it is. They are dropped from `.env`
  and from the secrets backend's list. Its UI runs on plain HTTP behind Traefik (`INSECURE=true`) and
  publishes no port: Traefik reaches it on `proxy-net`.
- **The loopback port is `127.0.0.1`.** fail2ban-ui publishes `127.0.0.1:8095` to its port 8080, and
  `CALLBACK_URL` is `http://127.0.0.1:8095`, as the security model has it. The stack's file may hold the
  loopback `127.0.0.1` and the unspecified `0.0.0.0` as address literals (neither is real data), and no
  other. The maintainer's apply checks that fail2ban's callback reaches the UI there.
- **fail2ban's bans for Traefik act in `DOCKER-USER`** (defect 14): the Traefik jails' banaction is
  `stacks/proxy/fail2ban/action.d/docker-user.local`, a chain `f2b-<jail>` that `DOCKER-USER` jumps to for
  each of the jail's ports (`80`, `443`), matched as the original destination port
  (`-m conntrack --ctorigdstport`); the sshd jail stays on `INPUT`. fail2ban's `PGID` is `${APPDATA_GID}` and
  its `PUID` is left unset (the image's `911`), as the ownership plan's exception for `fail2ban-lsio` has it.
- **Authelia 4.39.28** is above the 4.38 the policy file needs (configuration filters, several files): no
  upgrade first. The forward-auth middleware uses 4.38's endpoint, `/api/authz/forward-auth`, which reads the
  portal's address from the restored configuration's `session.cookies[].authelia_url` (the maintainer's
  check on the apply), no longer from an `rd=` parameter.
- **The two public names' HTTP routers** (`wg-easy-http`, `authelia-http`) only redirect to HTTPS; like every
  router on the HTTP entrypoint they also pass `home-only` from the entrypoint.
