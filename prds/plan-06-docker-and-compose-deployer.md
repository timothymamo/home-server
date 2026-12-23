# PRD plan-06: Docker and the Compose stack deployer

**Status:** Draft. Depends on decisions D6, D13 and D15.
**Issue:** none yet. Opened when the maintainer accepts the plan (issue #2); the file is then renamed
`<n>-docker-and-compose-deployer.md` ([prds/README.md](README.md#migration-plan)).

## Problem

Docker comes from DietPi's installer, its start delay "did not work", and the services are started by hand
with `docker compose up` from one file. The stacks (plan-07 to plan-10) need an engine and a deployer first
([ADR 0011](../docs/adr/0011-deploy-one-compose-project-per-stack-with-ansible.md)).

## Outcome

The `docker` role installs Docker Engine and the Compose plugin at pinned versions and starts Docker only once
the NAS's shares are mounted; the `compose_stacks` role creates the shared networks and deploys each enabled
stack from `stacks/<stack>/` with its rendered `.env`, reporting a change only when a container changed.

## Scope

| | In scope | Out of scope |
|---|---|---|
| `docker` | Packages at pinned versions, Engine 28.0 or later (source per D6, with a Renovate comment), `daemon.json` (log rotation), a drop-in with `RequiresMountsFor=` the shares, `docker_users` in the `docker` group, empty by default (D15) | Rootless Docker; the socket proxy itself (a service of the proxy stack, plan-07, if D13 chooses it) |
| `compose_stacks` | Shared networks, copying stacks, rendering `.env` (`0600`), rendering stack secrets as files beside it where a stack asks for one (`compose_stacks_secret_files`), creating the allowlist's writable folder (`PLEX_TRANSCODE_DIR`: owner and mode per the [allowlist](../docs/design.md#host-path-allowlist), failing on a symlink), `docker_compose_v2` per stack in order, `compose_stacks_absent` | Any real stack (plan-07 onwards); a `hello` test stack lives under `molecule/` only |
| Dependency | `community.docker` in `requirements.yml`, with the reason in the commit | Other collections |

## Acceptance criteria

- [ ] Given the `docker` scenario, then `docker-ce` (or the D6 equivalent) and the Compose plugin are
  installed at `docker_version` and `docker_compose_version`, `docker compose version` runs, and
  `/etc/docker/daemon.json` holds `docker_daemon_options`; the role asserts `docker_version` is 28.0 or later
  (before 28.0, a port published on `127.0.0.1` is reachable from the LAN segment, which the design's
  loopback-only rule depends on).
- [ ] Then `/etc/systemd/system/docker.service.d/10-home-server.conf` has `RequiresMountsFor=` with each path
  in `docker_requires_mounts`.
- [ ] Then, with the default `docker_users: []`, the `docker` group has no member (D15); with a user listed,
  that user is a member.
- [ ] Then `/opt/home-server/stacks` and each stack's folder and files are owned by root and not writable by
  group or others.
- [ ] Given the `compose_stacks` scenario with a test stack, then `/opt/home-server/stacks/<stack>/` holds its
  `compose.yaml` and a `.env` of mode `0600`, owner root, with each variable of `compose_stacks_env[<stack>]`,
  and `docker compose config` in that folder passes.
- [ ] Then a variable marked secret never appears in the converge output (`no_log`).
- [ ] Then each secret file of `compose_stacks_secret_files[<stack>]` is rendered beside the stack's `.env`,
  owner root and readable only by root and the service's own uid.
- [ ] Then, with `PLEX_TRANSCODE_DIR` set, `/var/cache/home-server` is root, mode `0755`, and the folder is
  the media stack's `PUID`:`PGID` (the `users` role's service account, never the admin user's uid or gids,
  plan-02), mode `0700`; when the path is a symlink the role fails and changes
  nothing.
- [ ] Converged twice, the second run reports no change.
- [ ] Given a stack listed in neither `compose_stacks_enabled` nor `compose_stacks_absent`, then the role
  leaves it alone.
- [ ] The maintainer's apply: after a reboot Docker starts only once `findmnt` shows the shares, and the test
  stack's container (if deployed on the host) runs.

## Milestones

1. [ ] The `docker` role and `molecule/docker/`.
2. [ ] The `compose_stacks` role and `molecule/compose_stacks/`, with the shared networks, the secret files
   and the allowlist's writable folder.

## Decisions and open questions

- D6 (Docker packages, Engine 28.0 or later), D13 (the Docker socket: a filtering proxy or the accepted risk) and D15 (the admin
  user in the `docker` group, which is root without a password and undoes defect 3's fix and the root-only
  `.env` modes: recommended none, with `sudo docker`) of the
  [design](../docs/design.md#decisions-for-the-maintainer), and its
  [security model](../docs/design.md#security-model).
- The container cannot run the Docker daemon ([ADR 0013](../docs/adr/0013-test-the-roles-with-molecule-in-containers.md)):
  the `docker_compose_v2` task is tested for its arguments only, or skipped in molecule by a variable, which
  the PRD's first milestone settles.
- Compose `secrets: file:` outside Swarm bind-mounts the host file with its host owner and mode (`uid`, `gid`
  and `mode` are ignored), so the scenario asserts each secret file's exact owner and mode (for example
  `root:<service gid>` `0640`).
- `docker compose config` in the scenario needs the Compose plugin inside the container, installed by the
  role under test.
