# Security model

Who and what the host trusts, what it exposes, and the risks the maintainer accepted.

## Trust boundary and its preconditions

`ansible-pull` runs whatever the tracked ref holds (the playbooks, the roles, `ansible.cfg`, its plugins and
the collections `requirements.yml` names) as root, within 30 minutes of a merge, with no further gate. So
anyone who can put a commit on `main` has root on the host. The trusted writers are the maintainer (who
approves and merges every PR) and, only through PRs the maintainer approves, the agents' bot account and the
GitHub Apps (Renovate, the release App). The maintainer checks these preconditions on GitHub before the first
`bootstrap.sh --pull`, and after any change to the repository's settings:

- `main` is protected (a branch protection rule or ruleset): a pull request with at least one approving
  review is required, `require_last_push_approval` is on, force-pushes and deletions are blocked, and no
  App, bot or agent account may bypass the rule or push to `main` directly. The only bypass, if any, is the
  maintainer's own account, in the mode "for pull requests only", so even the maintainer's commits reach
  `main` through a PR on which CI runs (decision D17). A bypass actor applies to the whole repository, not to
  some files, so keeping it to the maintainer's own encrypted-value PRs is procedure, not a rule GitHub
  enforces; the account has 2FA, and no classic personal access token with `repo` scope sits on a shared
  machine.
- `.github/CODEOWNERS` (#5) names the maintainer for `bootstrap/`, `roles/pull/`, `ansible.cfg`,
  `requirements.yml`, `inventories/home/`, `.sops.yaml` and `*.sops.yaml`, and the rule requires a code
  owner's review.
- Renovate never automerges (`automerge: false` in `.github/renovate.json5`, as today).
- The host never tracks or pins a tag (`HOME_SERVER_REF` is `main` or a full commit SHA): tags are outside
  `main`'s protection. If D4 ever chooses release tags, a tag ruleset on `refs/tags/*` that blocks update and
  deletion and restricts creation to the maintainer and the release App becomes a precondition too.

To cut the host off from the repository at once (a suspected compromise of `main` or of a writer), on the host
as root: pin `HOME_SERVER_REF` in `/etc/home-server/pull.env` to the full SHA of the last commit known good,
or stop the timers with `systemctl disable --now home-server-pull.timer home-server-pull-full.timer`. Commit
verification (D5, [the ansible-pull flow](ansible-pull-flow.md#commit-verification)) narrows what reaches the
host to a tip commit created on github.com, API commits by any token holder included; it checks the tip only
and does not replace these preconditions.

## Containers with host access

Several services keep the host access they have today; each is a decision, not an accident of the copy:

- **The Docker socket** was mounted, in the old setup, into Traefik, which serves the internet, and into
  Telegraf. `:ro` on the mount does not limit the API: whoever controls either container controls Docker,
  which is root on the host, and the host holds the backend's key. Decided
  ([D13](decisions.md#decisions-for-the-maintainer)(a)), which narrows that access: neither client mounts the
  socket any more, and each reaches Docker only through its stack's filtering socket proxy, which allows only
  the read endpoints the client calls.
  - The proxy's allowlist is by method and exact path, not by section: `GET` on `/_ping`, `/version` and
    `/info` (both clients call them first and fail without them), `/containers/json`, `/containers/{id}/json`,
    `/containers/{id}/stats` (Telegraf's proxy only), `/networks`, `/networks/{id}` and `/events`; nothing
    else. A `GET` under `/containers/` is not therefore read-only in effect: `archive` (what `docker cp`
    reads, mounted paths included), `export` (the whole filesystem), `logs`, `attach` (including
    `/attach/ws`), `top` and `changes` are refused. So the proxy must filter by path (a regex allowlist, for
    example); one that allows a whole section such as "containers, read" does not qualify.
  - It stops a compromised Traefik from being root on the host through the API, but not from reading
    secrets: `GET /containers/{id}/json`, which Traefik's provider needs, returns every container's
    `Config.Env`, so every secret a stack passes as an environment variable. Hence the rule to pass secrets as
    files where the image allows ([Compose stacks](compose-stacks.md#compose-stacks)).
  - The proxy is reachable only on a network of its own: in the proxy stack, an `internal: true` network
    that only the socket proxy and Traefik join, never `proxy-net` or `monitoring-net`, where every routed
    or monitoring service would reach the API. Telegraf gets a second proxy instance in the monitoring stack,
    on that stack's own `internal: true` network, so no stack depends on another's service (ADR 0011).
  - Each client finds its proxy through a `.env` variable, `SOCKET_PROXY_HOST` (the proxy's `tcp://` address
    on that network), which the stack passes as the container's own `DOCKER_HOST`
    (`DOCKER_HOST: ${SOCKET_PROXY_HOST}`), and no longer mounts the socket. The `.env` itself never sets
    `DOCKER_HOST`: Compose may read that key from the project's `.env` to choose its daemon, so the deployer
    refuses every `DOCKER_` and `COMPOSE_` key there but the allowlist's `DOCKER_SOCKET`.
  - The socket proxy is the control for Traefik. Telegraf's host exposure comes mostly from `privileged` and
    the host's root filesystem, which #12 removes (next item).
- **Privileged containers, host networking and capabilities:** `homeassistant` (privileged, host network,
  `NET_ADMIN`, `NET_RAW`), `esphome` (privileged, host network), `plex` (host network), `fail2ban` (host
  network, `NET_ADMIN`, `NET_RAW`), `wg-easy` (`NET_ADMIN`, `SYS_MODULE`) and `gluetun` (`NET_ADMIN`, the tun
  device). Decided ([D14](decisions.md#decisions-for-the-maintainer)): carried over as accepted debt, each listed
  in its stack's PRD, and narrowed in a hardening PRD after #16. `telegraf` (privileged today, with the
  host's root filesystem) is not part of D14: D14(a) carries the others over as accepted debt, but not
  Telegraf: #12 drops its `privileged`, runs it as a dedicated uid:gid (`TELEGRAF_UID`/`TELEGRAF_GID` in `.env`,
  both required) that no other service uses and that owns no host file, never
  `PUID`, the admin user's uid or gid 0, and gives it the narrow read-only mounts of the
  [allowlist](compose-stacks.md#host-path-allowlist) (`/proc`, `/sys`, `/etc/os-release`) instead of `/`
  (kept read-only only if its disk input needs it, and then readable only as that uid): a privileged
  Telegraf is root on the host, a uid-0 one with `/` mounted reads the backend's key, and one running as
  `PUID` with the host's `/proc` reads `/proc/<pid>/environ` and `/proc/<pid>/root` of every media service,
  so their secrets.
- **The admin user in the `docker` group** is root without a password (`docker run -v /:/host ...`): it
  could read the backend's key and every `.env`, and change what root runs next. It undoes the password on
  `sudo` (defect 3's fix) and the root-only modes above. Decided
  ([D15](decisions.md#decisions-for-the-maintainer)): no `docker` group membership (`sudo docker`); the admin
  user reads the services' data through the appdata group instead
  ([ownership plan](ownership.md#service-account-and-file-ownership)).

## Exposure

What can be reached from where, decided with D12 (issue
[#4](https://github.com/timothymamo/home-server/issues/4)):

| Reached from | What | How |
|---|---|---|
| The internet | **wg-easy only**: its WireGuard port (UDP), and its web UI behind **Authelia** | The router forwards the WireGuard port to the host, and the HTTPS port (443) to Traefik, which routes only wg-easy's public name (`wg-easy.<domain>`, `WG_UI_HOST`) and Authelia's login portal (`auth.<domain>`, `AUTHELIA_HOST`, which the forward-auth redirect needs) on its HTTPS entrypoint, with a wildcard certificate (`*.<domain>`) from DuckDNS's DNS challenge |
| The internet, through a vendor's relay | Home Assistant, through Nabu Casa's cloud relay; Plex, through [Plex Relay](https://support.plex.tv/articles/216766168-accessing-a-server-through-relay/) | Outbound connections the services open themselves; **no port is forwarded for either** |
| Home, or the WireGuard VPN | Every other service, and Home Assistant and Plex directly | Through Traefik on the names reached only at home or over the VPN, on plain HTTP (D12(a)), with **no Authelia**: each service's own login, where it has one |

The public names ([A1](decisions.md#answers-to-the-plans-open-points)): `<domain>` (`DOMAIN`) is the
maintainer's DuckDNS domain, a real value in the secrets backend (`example.duckdns.org` in the docs and the
example inventory). The certificate is the wildcard `*.<domain>`, requested alone (not with the bare
`<domain>` beside it: DuckDNS holds one TXT record per domain, so a certificate for both would need two at
once), through Traefik's DuckDNS DNS-challenge provider with `DUCKDNS_TOKEN`. Only the two public names are
routed on the HTTPS entrypoint; the wildcard also keeps the names out of the public Certificate Transparency
logs.

Rules that follow:

- **Authelia sits only in front of a service reached from outside the home network without the VPN.** Today
  that is wg-easy's web UI alone. A service that ever needs such access gets Authelia and an HTTPS public
  name in the PR that exposes it, and a row in this table.
- **Only the public names are on Traefik's HTTPS entrypoint.** Every other router is on the HTTP entrypoint
  only, which the router does not forward, with an IP allowlist middleware (`home-only`) as a second layer:
  a request for a home-only name that arrives on 443 from the internet finds no router. The allowlist is the
  `.env` variable `HOME_SUBNETS`: the home network and wg-easy's two addresses on the `wg` network,
  `WG_ADDRESS_V4/32` and `WG_ADDRESS_V6/128`, which every WireGuard client's request comes from
  ([below](#how-a-wireguard-client-reaches-a-home-only-name)); never a whole `wg` subnet, a Docker gateway
  (`proxy-net`'s included) or a Docker bridge range, each of which would let every container through. Traefik's
  static configuration sets it on the entrypoint (`entryPoints.web.http.middlewares=home-only@docker`), so
  every HTTP router gets it by default and none can forget it, and makes the HTTP entrypoint the default one
  (`entryPoints.web.asDefault=true`), so a router without an entrypoints label is never on HTTPS. The
  deployer (`compose_stacks`) refuses a `HOME_SUBNETS` entry that is empty, has whitespace, is not a CIDR,
  is a `/0`, or overlaps the IPv4-mapped IPv6 range (`::ffff:0:0/96`, which Traefik reads as IPv4), Docker's
  address pool (`172.16.0.0/12`) or a shared network's subnet (#78), or that overlaps `WG_SUBNET_V4` or
  `WG_SUBNET_V6` and is not exactly `WG_ADDRESS_V4/32` or `WG_ADDRESS_V6/128`, or that holds `proxy-net`'s
  gateway, and a `HOME_SUBNETS` that lacks `WG_ADDRESS_V4/32` or `WG_ADDRESS_V6/128` while the stack sets
  that address (#148), before it changes anything. `make test` checks that every router names
  exactly one entrypoint; the static configuration lives in `${APPDATA}/traefik`, out of the stack's files, so
  the entrypoint middleware is set and verified on the maintainer's apply of #11, as is which source address
  Traefik sees for a VPN client (the cut-over's step 20).
- **Authelia denies by default.** Its `access_control.default_policy` is `deny`; wg-easy's public name
  (`${WG_UI_HOST}`) needs `two_factor` (TOTP or WebAuthn), `regulation` (locking an account after failed
  logins) is on, and wg-easy keeps its own password as a second layer behind Authelia.
- **No Authelia middleware on the HTTP entrypoint.** Authelia over HTTP protects nothing: its login, session
  cookie and forward-auth headers could be read and replayed by anyone on the path.
- **The Traefik dashboard is on only during the migration**
  ([A3](decisions.md#answers-to-the-plans-open-points)): a home-only name like the others (on the HTTP
  entrypoint with `home-only`, never on HTTPS), reached at home or over the VPN only, and turned off a week
  after the cut-over once everything works (#16's guide has the step). Off is the default; the switch is the
  proxy stack's `TRAEFIK_DASHBOARD` (#11).
- **Plex never opens a port by itself:** UPnP and NAT-PMP are off on the router and Plex is given no manual
  public port, so from outside Plex's apps reach it through the relay. No Plex setting is needed for it
  ([A5](decisions.md#answers-to-the-plans-open-points)): the maintainer only signs in to Plex with their
  account, and Plex Relay works without a forwarded port.
- **gluetun publishes no port** ([A9](decisions.md#answers-to-the-plans-open-points)). Transmission, the
  only service behind it, is reached through Traefik under `home-only`, as the old file already routes
  it; nothing uses gluetun's HTTP proxy or Shadowsocks.
- **Any port a service publishes besides the router's two binds `127.0.0.1`** or is reached only at home
  (Plex's and Home Assistant's, on the host network): fail2ban calls back to its UI on `127.0.0.1`, and Home
  Assistant reaches InfluxDB there. The loopback binding holds only on Docker Engine 28.0 or later: before
  28.0, a machine on the same LAN segment could reach a port published on `127.0.0.1` by sending packets for
  it to the host's MAC address. So D6 pins Engine 28.0 or later, and #10 checks it.
- **fail2ban-ui has no login of its own.** Its pinned release (v1.6.2; `docs/configuration.md`, "OIDC
  authentication", and `docs/security.md`, "Authentication model", in its repository) offers only OIDC, with an
  external provider (`OIDC_ENABLED`, `OIDC_PROVIDER` and the provider's issuer, client and redirect URL), and
  no local username or password. The proxy stack configures no provider, so the UI answers anyone who reaches
  it, and a request there is worth root on the host (below). So it has **no Traefik router** (#85): no device
  at home or on the VPN reaches it by name, and it joins a network of its own, `fail2ban-ui`, which no other
  container joins. It answers only on its loopback port (`127.0.0.1:8095`, for fail2ban's callback), which the
  maintainer reaches through an SSH tunnel (`ssh -L 8095:127.0.0.1:8095 <host>`, then
  `http://127.0.0.1:8095`); there, every process on the host and every service on the host network (fail2ban,
  Home Assistant, ESPHome, Plex) still reaches it, the risk left. The path: OIDC, once the home network has an
  identity provider (Authelia's OpenID Connect provider is the candidate), recorded here and in #11 when it is
  turned on; a router comes back only with it, or on `websecure` behind Authelia if the UI is needed from a
  phone. Until then the maintainer checks on each apply of the proxy stack that the port is bound to
  `127.0.0.1` alone (`ss -ltnp`), that `fail2ban.<home domain>` does not answer, and that no other host-network
  service is added without a review of this risk; the apply check stays the maintainer's (#78).
- **wg-easy's UI is reached only by Traefik.** wg-easy joins one network, the proxy stack's `wg`, which only
  Traefik shares with it, at fixed addresses, for the VPN's clients (below); Traefik reaches the UI there, at
  `WG_ADDRESS_V4`, on `:51821` (#153; it had a second network of the two alone, `wg-net`, until then). wg-easy
  is not on `proxy-net`, whose other containers would otherwise reach its UI without Authelia (#78). A VPN
  client does not reach the UI directly either: `home-dnat.sh` drops its requests for `:51821` (below).

### How a WireGuard client reaches a home-only name

A home-only name resolves to the host's LAN address, so a WireGuard client's request for it leaves wg-easy
for the host's published port. Without more, Docker DNATs it there to Traefik on `proxy-net` and, because it
crosses from one bridge to another, masquerades it to `proxy-net`'s gateway: Traefik sees the address every
container's request to a published port comes from, and `home-only` either refuses the client or, with that
gateway in `HOME_SUBNETS`, lets every container through (#148, found at the cut-over).

So the request never reaches the host:

- Traefik (`web`) joins the proxy stack's `wg` network at fixed addresses, `TRAEFIK_WG_ADDRESS_V4` and
  `TRAEFIK_WG_ADDRESS_V6`, inside `WG_SUBNET_V4` and `WG_SUBNET_V6` and never wg-easy's own; `proxy-net`
  stays its IPv4 default route (`gw_priority`). `proxy-net` is IPv4 alone, so `wg`, the one IPv6 network
  Traefik joins, becomes its IPv6 default route. The host's uplink has no global IPv6
  ([below](#the-routers-port-forwards)), so an outbound IPv6 connection from Traefik (to Let's Encrypt, say)
  fails, and Go falls back to IPv4 through `proxy-net`; the cut-over's step 20 checks that the certificate
  still renews.
- At every start, before its image's own entrypoint, wg-easy runs `stacks/proxy/wg-easy/home-dnat.sh`
  (mounted read-only). In wg-easy's own network namespace, IPv4 with `iptables` and IPv6 with `ip6tables`, for
  each of the host's LAN addresses (`HOST_LAN_ADDRESSES`) and each of ports 80 and 443: TCP in on `wg0` to that
  address is given the mark `0x148` (mask `0x148/0x148`, table `mangle`) and DNATed to Traefik's `wg` address,
  and TCP to Traefik's address carrying the mark is SNATed to wg-easy's own (`WG_ADDRESS_V4`, `WG_ADDRESS_V6`).
  The mark, not a source range, says the packet came in on `wg0`: nothing from another interface is ever
  SNATed to wg-easy's address. And once per family, in `mangle`'s `FORWARD`: TCP in on `wg0` to Traefik's `wg`
  address on any port but 80 and 443 is dropped, and so is every other protocol, so at Traefik's `wg` address
  a client reaches Traefik on those two ports alone (never its metrics on `:8082`). `wg` is the one network
  wg-easy shares with Traefik (#153), so that is Traefik's only address a client reaches through wg-easy.
  `mangle`'s `FORWARD` runs before `filter`'s and sees the destination after DNAT. And once per family, in
  `mangle`'s `INPUT`: TCP in on `wg0` to port 51821, wg-easy's UI, at any of wg-easy's own addresses is dropped
  (#153), so a VPN client reaches the UI only through Traefik and Authelia, like everyone else; Traefik's own
  request comes over the `wg` bridge, never `wg0`, and passes. `mangle`'s `INPUT` runs before `filter`'s,
  where wg-easy's PostUp appends its accepts. The rules name one interface, `wg0`, the WireGuard interface wg-easy creates
  under that fixed name, and never Docker's `eth0` or `eth1`, whose order Docker does not keep; they are
  checked before they are added, and a bad value stops the container before any rule. wg-easy's own PostUp
  appends its MASQUERADE and its `filter` `FORWARD` accepts and its PostDown deletes only those; neither
  flushes a table nor touches `mangle` (wg-easy 15.5.0's default hooks), so the rules keep their place across
  an interface restart. Its MASQUERADE would give the same address where it matches first. No capability is
  added: wg-easy's `NET_ADMIN` is D14(a)'s.
- **wg-easy's per-client firewall does not bypass the drops.** When it is turned on (its UI, Admin, Interface;
  off by default, `firewall_enabled`), wg-easy 15.5.0 inserts a jump to its own chain at the top of `filter`'s
  `FORWARD` (`-I FORWARD 1 -i wg0 -j WG_CLIENTS`, `src/server/utils/firewall.ts`), and that chain accepts
  whatever each client's allowed destinations hold. It never writes to `mangle`, whose `FORWARD` has already
  dropped Traefik's other ports by then, so the firewall can only narrow what a client reaches.
- `HOME_SUBNETS` then names the LAN and `WG_ADDRESS_V4/32` and `WG_ADDRESS_V6/128` alone, and holds both
  whenever they are set: only wg-easy's clients, and wg-easy itself, reach Traefik from those addresses. The
  deployer refuses the rest (above).
- **Every VPN client shares one address at Traefik.** Traefik, its access log and `home-only` see
  `WG_ADDRESS_V4` (or `_V6`) for every WireGuard client, never the client's own address: the log cannot tell
  two clients apart, and neither can fail2ban, which reads it. A Traefik jail that bans `WG_ADDRESS_V4` puts
  its rule in the host's `DOCKER-USER` chain (`FORWARD`), matched by source and original port 80 or 443; the
  request from wg-easy to Traefik crosses the `wg` bridge from one container to another, which passes the
  host's `FORWARD` only where `br_netfilter` is loaded with `net.bridge.bridge-nf-call-iptables=1` (Docker
  loads it for some bridge settings, not for every one). Where it is, one client's failed logins or scanned
  paths (5 401s in 10 minutes, or 2 probes) ban every VPN client from every home-only name for the jail's ban
  time; where it is not, the ban stops nothing from the VPN. Either way Authelia's `regulation`
  still locks the account. This shared address is why the Traefik jails ignore it (next item).
- **fail2ban's Traefik jails ignore wg-easy's two addresses** (proposed in #153; the maintainer may overturn
  it). At every start fail2ban's `seed-config.sh` writes `jail.d/zz-ignoreip.local`: for each Traefik jail,
  the seed's jails that set `banaction = docker-user` (`traefik-auth` and `traefik-botsearch`), an `ignoreip`
  of fail2ban's own loopbacks (`127.0.0.1/8 ::1`) and `WG_ADDRESS_V4` and `WG_ADDRESS_V6`, each only when the
  stack sets it, from fail2ban's environment. Never `[DEFAULT]` and never another jail: `sshd` still bans
  those addresses, accepted because the host's SSH takes keys alone (`PasswordAuthentication no`, so failed
  attempts guess nothing), and an `sshd` ban is a rule on the host's `INPUT` chain for the SSH port alone,
  which the maintainer lifts from the LAN (`sudo docker exec fail2ban fail2ban-client set sshd unbanip
  <address>`) or waits out (1
  hour). Why the Traefik jails: a ban of that address locks out every VPN client at once,
  the maintainer included, and only where `br_netfilter` is on, so it punishes everyone for one client and
  protects nothing elsewhere; a VPN client already holds a WireGuard key, a credential of its own, and
  Authelia's `regulation` still locks the account after failed logins, and wg-easy's own login still applies.
  What still limits a VPN client: its WireGuard key (revoked in wg-easy's UI), `home-dnat.sh`'s drops (80 and
  443 alone at Traefik, never wg-easy's UI port), Authelia's `regulation` and each service's own login. The
  seed writes host addresses only: a value with a prefix other than `/32` or `/128`, or anything but an
  address, stops the script with nothing ignored; `WG_SUBNET_V4`, `WG_SUBNET_V6`, `HOME_SUBNETS` and anything
  wider are never ignored, so a LAN address is still banned as before. The `.local` files in `jail.d` are
  read after fail2ban-ui's `jail.local`, and in name order, so `zz-ignoreip.local` comes after the jails' own
  files too: the UI cannot drop the two addresses from the Traefik jails, neither by its global `ignoreip`
  nor by a jail-level one, and an ignore list set in the UI applies to every other jail but not to these two
  (the seed's list replaces it there). Each section sets `ignoreip` alone, so no other setting of a jail
  changes, and fail2ban-ui stays on the loopback alone. The seed finds the Traefik jails only in the
  `*.conf` and `*.local` files of its `jail.d` (the ones fail2ban reads), read as fail2ban reads them: a
  section header is `[name]` at the start of its line with nothing but spaces after it, and a section's
  effective `banaction` is the last one set for it. A jail is a Traefik jail when that effective `banaction`
  is `docker-user` or `docker-user[...]`; any other line starting with `[` (indented, with a note after it,
  malformed) is refused, and so is any other uncommented mention of `docker-user` (`action = docker-user`, a
  line before any section), so no jail bans through `docker-user` without the `ignoreip`. A new Traefik jail
  must therefore ban through an action named `docker-user`: one with another ban action gets no `ignoreip`
  unless the seed is extended to find it. When `seed-config.sh` refuses, fail2ban still starts, with the
  jails copied and no `ignoreip` file: fail-closed for security, since wg-easy's addresses stay bannable at
  Traefik, and the refusal shows only in the container's log (`sudo docker logs fail2ban`). A refusal always
  comes after the seed removed the file; an error before that (copying the seed's files over the live ones)
  stops the script with the file of an earlier start, if any, left in place. linuxserver's
  init runs the seed only when it is executable: the deployer copies it `0755`
  ([compose-stacks.md](compose-stacks.md)). Until #153's fix it copied it `0644`, so on a host deployed
  before that fix the seed has never run: its live `jail.d`, `filter.d` and `action.d` are those restored
  from the old setup's appdata and fail2ban-ui's, with no `zz-ignoreip.local`, and the first start after the
  fix copies the seed's files over them (the cut-over guide's step 20 checks the result).
- **The first pull after #153's fix, on a host already deployed.** The seed's mode changes from `0644` to
  `0755`, so the deployer sees a copied file of the proxy stack changed and recreates the whole proxy stack:
  a short outage of the home-only names, and every VPN session drops. The seed's first run then starts the
  `sshd` jail (on the host's `INPUT`: 5 failures in 10 minutes ban for an hour, and it ignores neither the
  shared WireGuard address nor `HOME_SUBNETS`) and the two Traefik jails (on `DOCKER-USER`). It overwrites
  only the live files that have the same names as its own: any other old file in `jail.d`, `filter.d` or
  `action.d` stays, and fail2ban merges it with the seed's by name order. A jail whose `logpath` does not
  exist yet (`/var/log/auth.log` for `sshd`, Traefik's `access.log`) can stop fail2ban at its first start;
  `sudo docker logs fail2ban` then names the missing file (`fail2ban-client status` answers only while
  fail2ban's server runs, so it shows the jails once it is back), and restarting fail2ban once the log exists
  recovers. So that first pull is started from home or the LAN, or at the host's console, never over
  the VPN: the recreation drops the session, and the `sshd` jail can ban the shared VPN address, which every
  VPN client shares. An ssh client that offers many keys (1Password's agent) counts each refused key as a
  failure ("Too many authentication failures"), so ssh to the host offers the host's key alone
  ([the ansible-pull guide](../guides/ansible-pull.md#before-you-start) has the steps).
- **CI checks wg-easy's entrypoint.** `stacks/proxy/compose.yaml` repeats the pinned image's `Entrypoint` and
  `Cmd` to run `home-dnat.sh` first, and a new image could change them without a word in its tag. CI's lint
  job pulls the image the file pins, for `linux/amd64` and `linux/arm64`, and
  `.github/scripts/wg-easy-entrypoint.sh` fails when its `Entrypoint` or `Cmd` no longer equals what the file
  sets (#153); Renovate's note on wg-easy's PRs keeps the hooks and the `WorkingDir` to read by hand.

IPv6 works the same way where the host has a LAN IPv6 address for a client to reach (a ULA, since the uplink
has no global one, [below](#the-routers-port-forwards)) and wg-easy gives its clients IPv6; with IPv4
addresses alone in `HOST_LAN_ADDRESSES`, no IPv6 mark, DNAT or SNAT rule is added, while the two `ip6tables`
drops to `TRAEFIK_WG_ADDRESS_V6` and the one to wg-easy's UI port are added always.

`WG_SUBNET_V4` and `WG_SUBNET_V6` are the subnets of the Docker network `wg`, where wg-easy and Traefik sit.
They are not the range wg-easy gives its clients, which lives in its database (`wg-easy.db`, set once by
`WG_DEFAULT_ADDRESS` or in its UI): that range must lie outside every Docker network and the LAN, and the
cut-over checks it. The names stay as they are: renaming them would force edits to the maintainer's encrypted
values for a naming gain alone, so they are documented here, in the stack's Compose file and in the example
inventory instead.

Weighed and not taken:

- **wg-easy on `proxy-net`** (the issue's sketch), DNATing to Traefik's `proxy-net` address: every other
  container on `proxy-net` would reach wg-easy's UI without Authelia, which the rule above keeps out (#78).
- **Turning masquerade off on the `wg` bridge**: Docker's masquerade there is what gives the VPN's clients
  their way to the internet, which they would lose.
- **A rule in the host's own firewall**: outside the stacks, in no Compose file, against ADR 0011's plain
  Compose stacks that carry everything a service needs beside their `compose.yaml`; and Docker rewrites its
  own chains on every restart.

### The router's port forwards

The complete list, which the cut-over ([#16](../../prds/16-cut-over-and-decommission.md)) leaves on the
router and nothing else:

| External port | Protocol | To | For |
|---|---|---|---|
| The WireGuard port (`WG_PORT`, 51820 by default) | UDP | The host, the same port | wg-easy's WireGuard server |
| 443 | TCP | The host, port 443 | Traefik's HTTPS entrypoint: wg-easy's web UI and Authelia's portal only |

Port 80 is not forwarded (the certificates come from the DNS challenge). The cut-over checks the router's
forwards are exactly these two and removes any other (port 80 included), which today means no change. UPnP
and NAT-PMP stay off, so no service adds one.

The list covers IPv4, where the router's NAT keeps every other port out. It holds for IPv6 only because the
uplink has no global IPv6 address: the `packages` role
([#6](../../prds/6-base-host-users-ssh-packages.md#decisions-and-open-questions)) sets `accept_ra=0` for
`all`, `default` and the uplink itself (systemd's udev rule applies a per-interface key from
`/etc/sysctl.d` whenever the device appears, `default` reaches only interfaces created after it is written,
and `all` does not reach interfaces that already exist, so the three together cover the uplink whichever
comes first), leaves the uplink no `inet6` stanza and keeps the DHCP client from doing IPv6, so the
uplink takes no address by SLAAC or DHCPv6. (Docker's `wg` bridge carries a global address from
`WG_SUBNET_V6` by design; it is not on the uplink.) Should the maintainer give the uplink a global IPv6
address later, the router must first drop unsolicited inbound IPv6 to the host. The cut-over's runbook
checks the assumption (`ip -6 addr show dev <uplink> scope global`, with `<uplink>` typed as the value of
`packages_uplink_interface`, exits with status 0 and prints nothing; a non-zero status is a failure, not a
pass) and,
where it does not hold, stops until the address is removed or the maintainer confirms the router drops
unsolicited inbound IPv6 ([#16](../../prds/16-cut-over-and-decommission.md#acceptance-criteria)).

The maintainer's inventory of the mini-PC shows the router forwarding exactly these two today, to the host,
and the old Compose file putting only wg-easy's UI and Authelia's portal on Traefik's HTTPS entrypoint: the
exposure model holds as it is, and the cut-over's check of the forwards changes nothing. What the inventory
adds is inside the home network: gluetun publishes several ports on every address of the host, against the
loopback rule above, and fail2ban's bans for Traefik block nothing, since they sit on the `input` hook and
the published ports pass `forward`
([defects 14 and 15](old-setup.md#defects-of-the-old-setup-that-the-migration-fixes)); #13 (no gluetun port
at all, A9) and #11 fix them.

### Accepted risk: plain HTTP at home and over the VPN

Decision [D12](decisions.md#decisions-for-the-maintainer)(a): the names reached only at home or over the VPN
(the old `.home` suffix; `home.arpa` is the reserved choice for new names) stay on plain HTTP, as today. The
maintainer accepts that risk, for these reasons:

- **Who can see the traffic.** Only devices on the home network, and the host itself. Traffic over the VPN is
  encrypted by WireGuard up to the host, and none of these names is reachable from the internet, so the
  exposure is to a device already on the home network.
- **What it would reveal.** A device on the home network that is compromised or hostile could read or replay
  the services' logins and session cookies (Grafana, InfluxDB, the \*arr services, Transmission, Notifiarr,
  Home Assistant, ESPHome), and so act in those services. It would gain no route to the internet-facing name, which stays on
  HTTPS behind Authelia. For most services that is the limit: their own data and secrets.
- **The exceptions: Home Assistant, ESPHome and fail2ban-ui.** A session on Home Assistant or ESPHome's
  dashboard is worth **root on the host**. ESPHome runs privileged on the host network and compiles and runs
  code (external components, PlatformIO scripts) for whoever is logged in to its dashboard, on its router or
  on port 6052; its dashboard login (`ESPHOME_USERNAME` and `ESPHOME_PASSWORD`, #81) is the control, chosen
  over Authelia because it covers the direct port on the host network too, which a router's middleware would
  not. The Compose file takes the user name in the required form (`${ESPHOME_USERNAME:?...}`), so a missing or
  empty value stops `docker compose` instead of starting the dashboard with no login, and the password is a
  secret file (`esphome_password`, root's, `0600`), which the service's entrypoint reads into `PASSWORD`
  inside the process alone and refuses to start without when it is missing or empty: the login fails closed.
  So the password is not in the container's environment as Compose sets it, which Traefik can read through the
  socket proxy (`GET containers/<id>/json`, which the proxy allows for discovery). Notifiarr's two secrets
  (`notifiarr_api_key`, `notifiarr_ui_password`) are secret files too, which Notifiarr reads through its
  `filepath:` values ([PRD #13](../../prds/13-media-stack.md)); the first apply confirms that Notifiarr
  v0.10.1 reads them (its source says it does), with its web UI login and its connection to notifiarr.com.
  Its password travels over plain HTTP at home like every other
  login here, and ESPHome's privileged host
  network stays accepted debt, recorded in [PRD #14](../../prds/14-home-automation-stack.md), until the
  hardening PRD that follows #16 ([D14](decisions.md#decisions-for-the-maintainer)).
  Home Assistant runs privileged, on the host network, with `NET_ADMIN`, and its administrator can add a
  `shell_command` or an integration that runs code in that container. So a cleartext Home Assistant or ESPHome
  session or login read on the home network is a path to the host itself, its secrets included, not only to
  that service. fail2ban-ui, which drives fail2ban (on the host network with `NET_ADMIN` and `NET_RAW`, its
  configuration naming the commands its actions run), has no login and so no router: it is reached only
  through an SSH tunnel to its loopback port (above), never over plain HTTP. The maintainer accepts this risk
  as stated here.
- **What keeps it small.** The services keep their own logins, ESPHome's dashboard included (#81);
  fail2ban-ui, which has none, has no router and answers on loopback alone, reached through an SSH tunnel
  (#85); no admin UI publishes a port beyond loopback; the HTTP routers accept only the home and VPN subnets;
  Authelia is never put on an HTTP route, so no doc claims a protection HTTP cannot give.
- **What would change it.** A device on the home network that is not trusted (a guest network bridged into
  it, IoT devices on the same segment), or a service that holds something worth more than its own data,
  reopens the decision.

**Later:** D12(b), HTTPS on these names with split DNS (names under the public domain, resolved to the host
only at home and over the VPN) and the wildcard certificate the public names already use (`*.<domain>`, so
the names never appear in the public Certificate Transparency logs), is a possible later PRD. It needs no
change to the stacks' files beyond their routers' entrypoints, and would let Authelia protect the admin UIs
at home too. Home Assistant and ESPHome, whose sessions are worth root on the host (above), are its first
candidates, and fail2ban-ui's router could come back with it.

## The old host's risks and their answers

The maintainer asked about five risks the inventory of the mini-PC shows on the old host. Each answer says
what the old host does, what the new host does instead, and what is left.

1. **Root login over SSH.** The old host's sshd permits root login (keys only, port 22), although the old
   script sets `PermitRootLogin no`: the running sshd never applied it
   ([defect 13](old-setup.md#defects-of-the-old-setup-that-the-migration-fixes)). Until the cut-over, only a
   holder of a key that root's account accepts can use it. On the new host the `ssh` role's drop-in sets
   `PermitRootLogin no`, `PasswordAuthentication no` and `AllowUsers` the admin user, the preseed locks root's
   password, and the maintainer's apply checks the setting sshd really uses with `sudo sshd -T`, not only the
   file ([#6](../../prds/6-base-host-users-ssh-packages.md#acceptance-criteria)). Left: nothing; the admin
   user reaches root through `sudo` with a password.
2. **fail2ban's bans block nothing for Traefik.** Its Traefik jails reject banned addresses in a chain on the
   `input` hook, but the packets for Traefik's published ports are translated to the container and pass the
   `forward` hook, so a banned address still reaches Traefik
   ([defect 14](old-setup.md#defects-of-the-old-setup-that-the-migration-fixes)). On the new host the Traefik
   jails' action works on Docker's `DOCKER-USER` chain (or an nftables chain on the `forward` hook) and
   matches the original destination port; the sshd jail stays on `input`; the maintainer's apply bans a test
   address and checks that it gets no answer on 443 ([#11](../../prds/11-proxy-stack.md#decisions-and-open-questions)).
   Left: the only public routes are wg-easy's UI and Authelia's portal, where Authelia's `regulation` locks an
   account after failed logins whatever fail2ban does.
3. **No host firewall.** The old host filters nothing on the `input` hook beyond fail2ban's chain, so at
   home every listening port answers: sshd, the SMB server, the `iperf3` server, `rpcbind`, gluetun's
   published ports and the host-network services. The new host has no host firewall either: it is not part
   of the migration, and would be a PRD of its own. What it does instead is listen on less. From the
   internet, the router's NAT forwards only wg-easy's two ports ([the list](#the-routers-port-forwards)), and
   the uplink takes no global IPv6 address, so there is no IPv6 path around the NAT
   ([A8](decisions.md#answers-to-the-plans-open-points)). At home, the SMB server is gone (A10), the `iperf3`
   server and `rpcbind` are disabled (A11), gluetun publishes no port (A9), the admin UIs are reached only
   through Traefik's `home-only` routers or on `127.0.0.1` (fail2ban-ui on `127.0.0.1` alone, #85), and the
   ports published on loopback stay there
   because Docker Engine is 28.0 or later (D6). Left: sshd (keys only) and the host-network services
   (Home Assistant, ESPHome, Plex, fail2ban's own) answer any device at home, as they do today; D14 carries
   them over as accepted debt.
4. **Secret files readable by every user.** The old setup keeps its secrets in plain files in a user's home
   (the Compose `.env`, the SMB credentials) beside the services' config data, written with default modes,
   so files that hold secrets can be read by every local user. On the new host every file that holds a secret is root's or the service's
   alone: each stack's `.env` is root, `0600`, and its secret files `root:<PGID>` `0640`
   ([Compose stacks](compose-stacks.md#compose-stacks)); the SMB credentials are
   `/etc/home-server/smb-credentials`, root, `0600` (#9, whose apply checks that the credentials appear in no
   world-readable file); the age identity is root, `0400`, in `/etc/home-server`, `0700`
   ([secrets](secrets.md#secrets)); `/srv/appdata` is root, the appdata group, `0750`, so no user outside the
   group even lists it, and its folders are `2750` ([ownership plan](ownership.md#appdata)). In git the
   secrets exist only encrypted. Left: the admin user reads the appdata, its secrets included (Authelia's
   configuration, Home Assistant's `secrets.yaml`), through the appdata group, as accepted in
   [A2](decisions.md#answers-to-the-plans-open-points), except Traefik's and fail2ban-ui's folders; it reads
   no `.env`, no secret file and no key without `sudo`.
5. **The InfluxDB backup.** The old backup copies InfluxDB's data while the database writes it, so the copy
   may not open ([defect 6](old-setup.md#defects-of-the-old-setup-that-the-migration-fixes)), and InfluxDB's
   configuration folder, `/etc/influxdb2`, is an anonymous Docker volume that is not backed up at all. On the
   new host the backup stops InfluxDB (with every other service that writes a database, D16(a)) for the copy
   and starts it after ([#15](../../prds/15-backup.md)); its configuration folder is mounted from
   `${APPDATA}/influxdb2-config` ([#12](../../prds/12-monitoring-stack.md)), so it is in the backup like
   its data; and the cut-over copies the old anonymous volume's content into that folder before the old disk
   is wiped ([#16](../../prds/16-cut-over-and-decommission.md)). Left: a few minutes of missing metrics each
   night while InfluxDB is stopped; versioned backups are restic's later PRD (D10).
