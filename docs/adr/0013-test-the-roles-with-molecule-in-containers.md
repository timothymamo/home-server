# 0013. Test the host roles with molecule in containers, and leave what a container cannot show to the first apply

- Status: Accepted (the practice is already CLAUDE.md's); its use for the host roles is planned, from
  [plan-01](../../prds/plan-01-bootstrap-and-ansible-pull.md)
- Date: 2026-12-23

## Context

[ADR 0008](0008-language-pack.md) chose the `ansible` language pack, whose `make test` runs molecule, and
CLAUDE.md requires every scenario to run in containers from the pinned image of
`molecule/driver/Containerfile` and to be idempotent. Neither says how roles that manage systemd units, CIFS
mounts and the Docker daemon are tested when a container has none of them running, nor what is left untested.
The agents may never run Ansible against a real host, and the host has no staging twin.

## Decision

**Every role has a molecule scenario, `molecule/<role>/`, plus a `site` scenario that applies
`playbooks/site.yml` with `inventories/example/`. All run in containers of the pinned Debian trixie image. What
a container cannot run is verified by its artefacts, and the rest is the maintainer's first apply.**

- systemd units and timers: their files' content and modes, and `systemd-analyze verify` where the image has
  systemd's tools; never started.
- CIFS mounts: the unit files and the credentials file's mode; never mounted.
- Docker: packages, `daemon.json` and the drop-in; never started. Each stack is checked with `docker compose
  config` against the example `.env`, which needs no daemon.
- ansible-pull: the service's command line; never run against GitHub.
- Secrets: roles take made-up values as plain variables; no scenario uses the real backend or a committed key.
- Each PRD's last acceptance criterion is the maintainer's apply on the host, with what to check there.

## Alternatives considered

- **A systemd-enabled container (privileged, `/sbin/init`).** Closer to the host, but privileged containers
  in the VM and in CI weaken the isolation the agents rely on, and Docker-in-Docker would still be needed for
  the stacks.
- **A VM per scenario (Vagrant, Lima).** Forbidden for the agents (CLAUDE.md, Testing), and slow.
- **Testing on the host directly.** Forbidden for the agents, and no rollback.

## Consequences

- The tests are fast and safe, and catch most mistakes (syntax, templates, idempotence, checker failures).
- A class of faults (unit ordering at boot, a mount that fails, a container that does not start) is found
  only on the host; the maintainer's apply checklist in each PRD names them.
- If the trixie image ever differs from the host's OS (decision D3), a scenario may pass where the host fails;
  the image follows the host's Debian release.
