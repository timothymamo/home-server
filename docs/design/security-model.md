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
verification (D5) narrows what reaches the host to commits created on github.com; it does not replace these
preconditions.

## Containers with host access

Several services keep the host access they have today; each is a decision, not an accident of the copy:

- **The Docker socket** is mounted into Traefik, which serves the internet, and into Telegraf. `:ro` on the
  mount does not limit the API: whoever controls either container controls Docker, which is root on the host,
  and the host holds the backend's key. Decided ([D13](decisions.md#decisions-for-the-maintainer)): a filtering
  socket proxy that allows only the read endpoints each client calls.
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
  - Each client finds its proxy through a `.env` variable, `DOCKER_HOST` (the proxy's `tcp://` address on
    that network), and no longer mounts the socket.
  - The socket proxy is the control for Traefik. Telegraf's host exposure comes mostly from `privileged` and
    the host's root filesystem, which #12 removes (next item).
- **Privileged containers, host networking and capabilities:** `homeassistant` (privileged, host network,
  `NET_ADMIN`, `NET_RAW`), `esphome` (privileged, host network), `plex` (host network), `fail2ban` (host
  network, `NET_ADMIN`, `NET_RAW`), `wg-easy` (`NET_ADMIN`, `SYS_MODULE`) and `gluetun` (`NET_ADMIN`, the tun
  device). Decided ([D14](decisions.md#decisions-for-the-maintainer)): carried over as accepted debt, each listed
  in its stack's PRD, and narrowed in a hardening PRD after #16. `telegraf` (privileged today, with the
  host's root filesystem) is not part of D14: D14(a) carries the others over as accepted debt, but not
  Telegraf: #12 drops its `privileged`, runs it as a dedicated uid:gid (the image's own `telegraf` user,
  or `TELEGRAF_UID`/`TELEGRAF_GID` in `.env`) that no other service uses and that owns no host file, never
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
| The internet | **wg-easy only**: its WireGuard port (UDP), and its web UI behind **Authelia** | The router forwards the WireGuard port to the host, and the HTTPS port (443) to Traefik, which routes only wg-easy's public name (and Authelia's login portal, which the forward-auth redirect needs) on its HTTPS entrypoint, with a certificate for those names from the DNS challenge |
| The internet, through a vendor's relay | Home Assistant, through Nabu Casa's cloud relay; Plex, through [Plex Relay](https://support.plex.tv/articles/216766168-accessing-a-server-through-relay/) | Outbound connections the services open themselves; **no port is forwarded for either** |
| Home, or the WireGuard VPN | Every other service, and Home Assistant and Plex directly | Through Traefik on the names reached only at home or over the VPN, on plain HTTP (D12(a)), with **no Authelia**: each service's own login, where it has one |

Rules that follow:

- **Authelia sits only in front of a service reached from outside the home network without the VPN.** Today
  that is wg-easy's web UI alone. A service that ever needs such access gets Authelia and an HTTPS public
  name in the PR that exposes it, and a row in this table.
- **Only the public names are on Traefik's HTTPS entrypoint.** Every other router is on the HTTP entrypoint
  only, which the router does not forward, with an IP allowlist middleware (`home-only`) as a second layer:
  a request for a home-only name that arrives on 443 from the internet finds no router. The allowlist is the
  `.env` variable `HOME_SUBNETS`: the home network and the WireGuard subnets (`WG_SUBNET_V4`,
  `WG_SUBNET_V6`), never one of Docker's bridge subnets, which would let every container through. Traefik's
  static configuration sets it on the entrypoint (`entryPoints.web.http.middlewares=home-only@docker`), so
  every HTTP router gets it by default and none can forget it. `make test` checks that every router names
  exactly one entrypoint; the static configuration lives in `${APPDATA}/traefik`, out of the stack's files, so
  the entrypoint middleware is set and verified on the maintainer's apply of #11, as is which source address
  Traefik sees for a VPN client.
- **Authelia denies by default.** Its `access_control.default_policy` is `deny`; wg-easy's public name
  (`${WG_UI_HOST}`) needs `two_factor` (TOTP or WebAuthn), `regulation` (locking an account after failed
  logins) is on, and wg-easy keeps its own password as a second layer behind Authelia.
- **No Authelia middleware on the HTTP entrypoint.** Authelia over HTTP protects nothing: its login, session
  cookie and forward-auth headers could be read and replayed by anyone on the path.
- **The Traefik dashboard stays off** unless the maintainer turns it on, and then it is a home-only name like
  the others.
- **Plex never opens a port by itself:** UPnP and NAT-PMP are off on the router and Plex is given no manual
  public port, so from outside Plex's apps reach it through the relay (Plex's "Enable Relay" setting on).
  Which of Plex's remote-access settings the relay needs is checked on the maintainer's apply of #13.
- **Any port a service publishes besides the router's two binds `127.0.0.1`** or is reached only at home
  (Plex's and Home Assistant's, on the host network): fail2ban calls back to its UI on `127.0.0.1`, and Home
  Assistant reaches InfluxDB there. The loopback binding holds only on Docker Engine 28.0 or later: before
  28.0, a machine on the same LAN segment could reach a port published on `127.0.0.1` by sending packets for
  it to the host's MAC address. So D6 pins Engine 28.0 or later, and #10 checks it.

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
([defects 14 and 15](old-setup.md#defects-of-the-old-setup-that-the-migration-fixes)); #13 and #11 fix them.

### Accepted risk: plain HTTP at home and over the VPN

Decision [D12](decisions.md#decisions-for-the-maintainer)(a): the names reached only at home or over the VPN
(the old `.home` suffix; `home.arpa` is the reserved choice for new names) stay on plain HTTP, as today. The
maintainer accepts that risk, for these reasons:

- **Who can see the traffic.** Only devices on the home network, and the host itself. Traffic over the VPN is
  encrypted by WireGuard up to the host, and none of these names is reachable from the internet, so the
  exposure is to a device already on the home network.
- **What it would reveal.** A device on the home network that is compromised or hostile could read or replay
  the services' logins and session cookies (Grafana, InfluxDB, fail2ban-ui, the \*arr services, Home
  Assistant), and so act in those services. It would gain no route to the internet-facing name, which stays on
  HTTPS behind Authelia. For most services that is the limit: their own data and secrets.
- **The two exceptions: Home Assistant and fail2ban-ui.** A session on either is worth **root on the host**.
  Home Assistant runs privileged, on the host network, with `NET_ADMIN`, and its administrator can add a
  `shell_command` or an integration that runs code in that container; fail2ban-ui drives fail2ban, which runs
  on the host network with `NET_ADMIN` and `NET_RAW` and whose configuration names the commands its actions
  run. So a cleartext Home Assistant or fail2ban-ui session read on the home network is a path to the host
  itself, its secrets included, not only to that service. The maintainer accepts this risk as stated here.
- **What keeps it small.** The services keep their own logins; no admin UI publishes a port beyond loopback;
  the HTTP routers accept only the home and VPN subnets; Authelia is never put on an HTTP route, so no doc
  claims a protection HTTP cannot give.
- **What would change it.** A device on the home network that is not trusted (a guest network bridged into
  it, IoT devices on the same segment), or a service that holds something worth more than its own data,
  reopens the decision.

**Later:** D12(b), HTTPS on these names with split DNS (names under the public domain, resolved to the host
only at home and over the VPN) and a wildcard certificate from the DNS challenge (`*.<domain>`, so the names
never appear in the public Certificate Transparency logs), is a possible later PRD. It needs no change to the
stacks' files beyond their routers' entrypoints, and would let Authelia protect the admin UIs at home too.
Home Assistant and fail2ban-ui, whose sessions are worth root on the host (above), are its first
candidates.
