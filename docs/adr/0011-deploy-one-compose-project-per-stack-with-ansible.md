# 0011. Deploy the services as one Compose project per stack, with Ansible, ready for GitOps later

- Status: Accepted (the maintainer chose Compose per stack in issue #2); implementation planned, from
  [#10](../../prds/10-docker-and-compose-deployer.md)
- Date: 2026-12-23

## Context

The old setup runs 27 services from one Compose file. One `docker compose up` touches all of them, one
mistake in the file stops all of them, and unrelated services (the media automation and Home Assistant) are
coupled by `depends_on`. The maintainer wants the services split into stacks (proxy, media, monitoring, home
automation), deployed by Ansible, with the option of moving them to a GitOps tool later.

## Decision

**Each stack is its own Compose project in `stacks/<stack>/compose.yaml`, written as plain Compose with every
per-host value and secret read from the stack's `.env`. The `compose_stacks` role creates the shared networks,
copies each enabled stack to `/opt/home-server/stacks/<stack>/`, renders its `.env` (mode `0600`) and runs
`docker compose up` through `community.docker.docker_compose_v2`, stack by stack in a fixed order.**

- Stacks: `proxy`, `monitoring`, `media`, `home_automation`, deployed in that order.
- The networks more than one stack joins (`proxy-net`, `media-net`, `monitoring-net`) are created by the
  role and declared `external: true` by every stack.
- No `depends_on` across stacks; the order and the services' own retries replace it.
- A stack leaves the deployment only when listed in `compose_stacks_absent`, never by being dropped from the
  enabled list, so moving a stack to another deployer does not take it down.
- Images are pinned by tag and digest (`<name>:<tag>@sha256:<digest>`), so a tag re-pushed upstream reaches
  the host only through a PR; Renovate's Compose manager moves both, with `pinDigests`.
- No literal host path: data under `${APPDATA}` or `${MEDIA_ROOT}`, and any other host path or device one
  of the named variables of the design's
  [host-path allowlist](../design/compose-stacks.md#host-path-allowlist).

## Alternatives considered

- **One Compose file, as today.** Keeps the coupling the split is meant to remove.
- **Compose files as Jinja templates rendered by Ansible.** Simpler variable handling, but a GitOps tool
  could not deploy them without Ansible, and Renovate cannot read a template reliably.
- **One Compose project per service.** Twenty-seven projects, and the services that belong together (gluetun and
  Transmission) would need external networks for every link.
- **Ansible's `docker_container` module per container.** Replaces Compose altogether; no GitOps path and
  every service rewritten as tasks.
- **`command: docker compose up -d`.** No reliable change reporting, so the idempotence check could not pass
  without a hand-written `changed_when`.

## Consequences

- `community.docker` becomes a dependency, pinned in `requirements.yml`, with its reason in the commit that
  adds it.
- A later GitOps tool can deploy a stack's folder as it is; the move is a later PRD and an ADR that supersedes
  this one's deployer part ([design: later, GitOps for Compose](../design/compose-stacks.md#later-gitops-for-compose)).
- molecule can check each stack with `docker compose config` (no daemon), but cannot start it; that is the
  maintainer's first apply.
- Every stack's PRD lists its `.env` variables and which are secret, and its implementing PRDs are
  [#11](../../prds/11-proxy-stack.md) to [#14](../../prds/14-home-automation-stack.md).
- The stacks keep the host access the old file gives some services (the Docker socket, privileged
  containers, host networking); decisions D13 and D14 of the
  [design](../design/decisions.md#decisions-for-the-maintainer) say whether that is narrowed or accepted.
