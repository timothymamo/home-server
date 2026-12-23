# Security model

Who and what the host trusts, and the risks the plan accepts or leaves to a decision.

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
  and the host holds the backend's key. Decision [D13](decisions.md#decisions-for-the-maintainer): a filtering socket
  proxy that allows only the read endpoints each client calls, or the risk accepted as it is today.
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
  device). Decision [D14](decisions.md#decisions-for-the-maintainer): carry them over as accepted debt and narrow them in
  a later PRD, or narrow each in its stack's PRD now. `telegraf` (privileged today, with the host's root
  filesystem) is not part of D14: whatever D14 decides, #12 drops its `privileged`, runs it as a
  dedicated uid:gid (the image's own `telegraf` user, or `TELEGRAF_UID`/`TELEGRAF_GID` in `.env`) that no
  other service uses and that owns no host file, never `PUID`, the admin user's uid or gid 0, and gives it
  the narrow read-only mounts of the [allowlist](compose-stacks.md#host-path-allowlist) (`/proc`, `/sys`, `/etc/os-release`)
  instead of `/` (kept read-only only if its disk input needs it, and then readable only as that uid): a
  privileged Telegraf is root on the host, a uid-0 one with `/` mounted reads the backend's key, and one
  running as `PUID` with the host's `/proc` reads `/proc/<pid>/environ` and `/proc/<pid>/root` of every
  media service, so their secrets.
- **The admin user in the `docker` group** is root without a password (`docker run -v /:/host ...`): it
  could read the backend's key and every `.env`, and change what root runs next. It undoes the password on
  `sudo` (defect 3's fix) and the root-only modes above. Decision [D15](decisions.md#decisions-for-the-maintainer): no
  `docker` group membership (`sudo docker`), or the risk accepted.

## The LAN-only names

The old setup serves its internal names (a `.home` suffix; `home.arpa` is the reserved choice for new names)
over plain HTTP. Authelia over HTTP protects nothing against someone on the LAN: its login, session cookie
and forward-auth headers can be read and replayed there. So admin UIs are protected by Authelia only on HTTPS
routes. Decision [D12](decisions.md#decisions-for-the-maintainer): HTTPS on the LAN-only names, or plain HTTP on the LAN
recorded as an accepted risk. Either way the admin UIs (the Traefik dashboard, wg-easy, fail2ban-ui, Grafana,
InfluxDB) are reached from the network only through Traefik with Authelia, and any port they publish binds
`127.0.0.1` only (fail2ban calls back to its UI there; Home Assistant, on the host network, reaches InfluxDB
there). That binding holds only on Docker Engine 28.0 or later: before 28.0, a machine on the same LAN
segment could reach a port published on `127.0.0.1` by sending packets for it to the host's MAC address. So
D6 pins Engine 28.0 or later, and #10 checks it.
