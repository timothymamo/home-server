# PRD #10: Docker and the Compose stack deployer

**Status:** Draft
**Issue:** [#10](https://github.com/timothymamo/home-server/issues/10)

## Problem

Docker comes from DietPi's installer, its start delay "did not work", and the services are started by hand
with `docker compose up` from one file. The stacks (#11 to #14) need an engine and a deployer first
([ADR 0011](../docs/adr/0011-deploy-one-compose-project-per-stack-with-ansible.md)).

## Outcome

The `docker` role installs Docker Engine and the Compose plugin at pinned versions and starts Docker only once
the NAS's shares are mounted; the `compose_stacks` role creates the shared networks and deploys each enabled
stack from `stacks/<stack>/` with its rendered `.env`, reporting a change only when a container changed.

## Scope

| | In scope | Out of scope |
|---|---|---|
| `docker` | Packages at pinned versions, Engine 28.0 or later from Docker's own apt repository (D6, with a Renovate comment), `daemon.json` (the `journald` log driver, A14), a drop-in with `RequiresMountsFor=` the shares, `docker_users` the `docker` group's exact members, empty by default (D15) | Rootless Docker; the socket proxies themselves (services of the proxy stack, #11, and of the monitoring stack, #12, per D13(a)) |
| `compose_stacks` | Shared networks, copying stacks, rendering `.env` (`0600`), rendering stack secrets as files beside it where a stack asks for one (`compose_stacks_secret_files`), creating the allowlist's writable folder (`PLEX_TRANSCODE_DIR`: owner and mode per the [allowlist](../docs/design/compose-stacks.md#host-path-allowlist), failing on a symlink), `docker_compose_v2` per stack in order, `compose_stacks_absent`; `/srv/appdata` itself (`compose_stacks_appdata_root`: root, the appdata group, `0750`, per the [ownership plan](../docs/design/ownership.md#appdata)) | Any real stack (#11 onwards); a `hello` test stack lives under `molecule/` only |
| Dependency | `community.docker` in `requirements.yml`, with the reason in the commit | Other collections |

## Acceptance criteria

- [x] Given the `docker` scenario, then `docker-ce` (from Docker's apt repository, D6) and the Compose plugin are
  installed at `docker_version` and `docker_compose_version`, `docker compose version` runs, and
  `/etc/docker/daemon.json` holds `docker_daemon_options`, whose default sets `log-driver` to `journald`
  and `log-level` to `warn` (A14); the role asserts `docker_version` is 28.0 or later
  (before 28.0, a port published on `127.0.0.1` is reachable from the LAN segment, which the design's
  loopback-only rule depends on).
- [x] Then `/etc/systemd/system/docker.service.d/10-home-server.conf` has `RequiresMountsFor=` with each path
  in `docker_requires_mounts`.
- [x] Then, with the default `docker_users: []`, the `docker` group has no member (D15); with a user listed,
  that user is a member.
- [x] Then `/opt/home-server/stacks` and each stack's folder and files are owned by root and not writable by
  group or others.
- [x] Given the `compose_stacks` scenario with a test stack, then `/opt/home-server/stacks/<stack>/` holds its
  `compose.yaml` and a `.env` of mode `0600`, owner root, with each variable of `compose_stacks_env[<stack>]`,
  and `docker compose config` in that folder passes.
- [x] Then the role copies `stacks/<stack>/` verbatim (the `copy` module, never `template`): a file of the
  test stack containing `{{ env "X" }}` arrives byte-identical (its checksum on the instance equals the
  source's).
- [x] Then `compose_stacks_appdata_root` (`/srv/appdata`) is owner root, group the appdata gid, mode `0750`,
  and each stack's `.env` sets `PUID` and `PGID` to the service account's fixed uid and gid from the
  inventory, which the scenario asserts differ from the admin user's uid and groups and from the appdata gid.
- [x] Then a variable marked secret never appears in the converge output (`no_log`).
- [x] Then each secret file of `compose_stacks_secret_files[<stack>]` is rendered in the stack's own `secrets/`
  folder (`<stack>/secrets/<name>`, the folder root's, `0700`, every other file in it removed), owner root and
  readable only by root and the service's own uid.
- [x] Then, with `PLEX_TRANSCODE_DIR` set, `/var/cache/home-server` is root, mode `0755`, and the folder is
  the media stack's `PUID`:`PGID` (the `users` role's service account, never the admin user's uid or gids,
  #6), mode `0700`; when the path is a symlink the role fails and changes
  nothing.
- [x] Converged twice, the second run reports no change.
- [x] Given a stack listed in neither `compose_stacks_enabled` nor `compose_stacks_absent`, then the role
  leaves it alone.
- [x] Given an enabled stack whose `compose.yaml` reads a variable (`$NAME`, `${NAME}` or `${NAME:?message}`)
  that is neither a key of its `compose_stacks_env` nor one the role writes itself (`PUID`, `PGID`, `APPDATA`,
  `DOCKER_GID`), then the role fails before it changes anything, naming the stack and the key, never a value
  (issue #99): Compose would read a missing key as empty, and `${NAME:?message}` stops it only after the
  role has written the stack's files.
- [ ] The maintainer's apply: after a reboot Docker starts only once `findmnt` shows the shares, and the test
  stack's container (if deployed on the host) runs.

## Milestones

1. [x] The `docker` role and `molecule/docker/`.
2. [x] The `compose_stacks` role and `molecule/compose_stacks/`, with the shared networks, the secret files
   and the allowlist's writable folder.

## Decisions and open questions

- Decided ([design](../docs/design/decisions.md#decisions-for-the-maintainer)): D6 (Docker's apt repository,
  Engine 28.0 or later), D13(a) (a filtering socket proxy per stack that needs one) and D15(a) (no member of
  the `docker` group, the maintainer uses `sudo docker`; `PUID`/`PGID` the service account's fixed uid and
  gid, per the [ownership plan](../docs/design/ownership.md#service-account-and-file-ownership)), with the
  design's [security model](../docs/design/security-model.md#security-model).
- The container cannot run the Docker daemon ([ADR 0013](../docs/adr/0013-test-the-roles-with-molecule-in-containers.md)).
  Settled: the role's Docker side (the shared networks, `docker_compose_v2` up for the enabled stacks and down
  for the absent ones) is `roles/compose_stacks/tasks/deploy.yml`, included only with `compose_stacks_deploy`
  on (the default). The scenarios, and the example inventory's site scenario, set it off, so molecule never
  loads `community.docker`, which is not installed for the tests (the tools pin ansible-core alone); those tasks
  are proved by the maintainer's apply.
- New real values for the secrets backend: `compose_stacks_media_net_subnet`, `media-net`'s pinned subnet
  (`198.51.100.0/24` in `inventories/example/`), and `compose_stacks_proxy_net_subnet`, `proxy-net`'s pinned
  subnet (`198.18.0.0/24`; #81, so Traefik's fixed address lies inside it), both required with
  `compose_stacks_deploy` on; and `compose_stacks_proxy_net_ip_range` (#91), the part of `proxy-net`'s subnet
  Docker hands out to the containers without a fixed address, leaving `TRAEFIK_PROXY_NET_ADDRESS` out
  (`198.18.0.0/25` in `inventories/example/`), encrypted beside the subnets and required with them. The stack PRDs
  (#11 to #14) add each stack's `compose_stacks_env` and `compose_stacks_secret_files`. The `docker` role adds
  none.
- `community.docker` is installed by `bootstrap.sh` with the other collections of `requirements.yml`. The
  `pull` role installs them again (`ansible-galaxy collection install --force`) whenever the file's SHA-256
  differs from the stamp `bootstrap.sh` or an earlier run wrote (#62 item 2, #78), so a host bootstrapped
  before this PR gets it on its next ansible-pull run, with no step by hand.
- The role uses only `community.docker.docker_compose_v2`, which drives the `docker compose` CLI and needs no
  Python library the host's venv (`bootstrap/requirements-host.txt`) lacks (PyYAML only with `definition`,
  which the role does not use). The shared networks are made with `docker network inspect` and
  `docker network create` (`ansible.builtin.command`), not `docker_network`, which needs Python's `requests`.
  The networks are read (`roles/compose_stacks/tasks/networks.yml`) after the variable and symlink checks,
  before anything changes; `deploy.yml` creates the missing ones once the files are written. A pinned network
  (`media-net` or `proxy-net`) that already exists with another subnet, or a network `docker network inspect` found by its id
  under another name, fails the run with a message naming the network but no subnet (the pinned one is real
  data; the read and create tasks are `no_log` for the same reason, and the checks loop over network names
  only, since `loop_control.label` does not keep a failed item's value out of the output): Docker cannot change a subnet in place, so the
  maintainer removes the network by hand.
- `.env` keys starting with `COMPOSE_` or `DOCKER_` are reserved: the role refuses them, with one exception,
  `DOCKER_SOCKET`, the [host-path allowlist](../docs/design/compose-stacks.md#host-path-allowlist)'s variable,
  which is no Docker CLI variable. Why: Compose reads its own `COMPOSE_*` settings from the project's `.env`, and
  may read Docker client variables such as `DOCKER_HOST` or `DOCKER_TLS_VERIFY` from it when it picks its
  daemon, so such a key could point the host's Compose at another daemon; refusing them is the safe side. A
  socket proxy's client therefore finds the proxy through `SOCKET_PROXY_HOST` in `.env`, which the stack maps
  to the variable its container reads (`environment: DOCKER_HOST: ${SOCKET_PROXY_HOST}`; #11, #12).
- Renovate moves the `docker` role's three pins through the "annotated versions" custom manager of
  `.github/renovate.json5`, which reads `roles/*/defaults/main.yml` with an optional `extractVersion=`.
  Its datasource is Docker's apt repository itself (`deb`, packages `docker-ce`, `docker-compose-plugin` and
  `containerd.io` in trixie's `stable` amd64 index, #92), the repository the role installs from, with an
  `extractVersion` that keeps the upstream version: a bump opens only once the repository serves it. The three
  move in one PR ("Docker Engine"), whose note keeps Engine at 28.0 or later. (Before #92 the datasources were
  upstream's GitHub tags and releases, and the note asked the maintainer to check the repository first.) `community.docker` in `requirements.yml` is moved by the manager PR #56 adds (git
  `version:` under a `# renovate: datasource=github-tags ... currentValue=` comment), not by this one.
- Compose `secrets: file:` outside Swarm bind-mounts the host file with its host owner and mode (`uid`, `gid`
  and `mode` are ignored), so the scenario asserts each secret file's exact owner and mode (for example
  `root:<service gid>` `0640`). The role takes only owner root (or `0`) and group root (or `0`) or the
  service account's group (`compose_stacks_service_gid`, or by name `compose_stacks_service_name`, which
  `playbooks/services.yml` passes from `users_service_name`): another group's members would read the secret.
  It refuses a secret file whose content is empty or only whitespace (#13), naming the stack and the secret,
  never the value: a service reading it would start with a blank login.
- A `.env` value must be on one line: the role refuses one holding CR, LF, NUL, a vertical tab, a form feed,
  the file, group or record separator (U+001C to U+001E), NEL (U+0085) or the Unicode line and paragraph
  separators (U+2028, U+2029), which a reader may take for the
  end of a line; a value that needs quoting may not hold a single quote or a backslash.
- Every variable an enabled stack's `compose.yaml` reads is a key of its `compose_stacks_env` or one the role
  writes into its `.env` itself (`PUID`, `PGID`, `APPDATA`, `DOCKER_GID`): the role refuses any other in its
  variables' check, before anything changes, naming the stack and the key (issue #99).
- A pinned subnet (`compose_stacks_media_net_subnet`, `compose_stacks_proxy_net_subnet`, a `subnet` of `compose_stacks_networks`) is a strict IPv4
  CIDR: octets 0 to 255, prefix 0 to 32, and its network's own address with no host bit set (`198.51.100.1/24`
  is refused for `198.51.100.0/24`); the message never shows the value. The check uses Jinja alone
  (`ansible.utils` is not a dependency).
- `docker compose config` in the scenario needs the Compose plugin inside the container, installed by the
  role under test.
- The old host (the maintainer's inventory of the mini-PC) runs a Docker Engine newer than 28.0 with the
  `overlay2` driver on cgroup v2, as Debian 13 gives; its `daemon.json` puts Docker's data on DietPi's
  userdata folder, uses the `journald` log driver and the `warn` log level. The new host keeps Debian's
  default data root (`/var/lib/docker`: images are pulled again, nothing is restored from it), and
  `docker_daemon_options` defaults to the `journald` driver with the `warn` level, as today: journald
  rotates the logs itself, so the role's "log rotation" is journald's own limits. Decided by the maintainer
  ([A14](../docs/design/decisions.md#answers-to-the-plans-open-points)): journald, not `json-file`.
- The shared networks keep today's names. Two keep pinned subnets: `media-net`'s
  (`compose_stacks_media_net_subnet`), the subnet SABnzbd's trusted-proxy setting relies on, and `proxy-net`'s
  (`compose_stacks_proxy_net_subnet`, #81), so Traefik's fixed address lies inside it. `monitoring-net` and the
  stacks' own networks take Docker's automatic subnets, as today. In `inventories/example/` `media-net`'s
  pinned subnet is `198.51.100.0/24` and `proxy-net`'s `198.18.0.0/24`, both outside the home network's
  `192.0.2.0/24` and the example WireGuard subnet's `203.0.113.0/24`, so the example values pass #11's check
  that no `HOME_SUBNETS` CIDR overlaps a shared network or a stack's internal network (the check skips the `wg`
  network, inside which `HOME_SUBNETS` holds wg-easy's `WG_ADDRESS_V4/32` and `WG_ADDRESS_V6/128` alone;
  superseded by #148, which replaced "whose subnets are the WireGuard ones in `HOME_SUBNETS` by design"); the
  real subnets are the maintainer's.
