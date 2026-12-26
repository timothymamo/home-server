# Architecture

How `home-server` is built: its layers, what each may depend on, and what enforces it. **Everything on this
page is planned**: no role, playbook or stack exists yet (the project is in planning, issue #2). The
[design](design/README.md) has the detail; this page is the summary CLAUDE.md's Architecture section points at, and
each layer's PRD makes its part real.

## Layers

From the host's boot to a running service, each layer built on the one above it:

| Layer | Path | Holds |
|---|---|---|
| Bootstrap | `bootstrap/` | The one-time script the maintainer runs on a fresh host, and the host's pinned ansible-core |
| Playbooks | `playbooks/` | `site.yml`, which imports `host.yml` (base roles) and `services.yml` (Docker and the stacks); hosts and roles only |
| Inventories | `inventories/example/`, `inventories/home/` | Variables: documentation values, and the logical host ansible-pull applies to; real values and secrets only through the secrets backend |
| Roles | `roles/<role>/` | One concern each: `pull`, `users`, `ssh`, `packages`, `dotfiles`, `mounts`, `backup`, `docker`, `compose_stacks` |
| Stacks | `stacks/<stack>/` | Plain Compose files and the files their services mount: `proxy`, `monitoring`, `media`, `home_automation` |
| Tests | `molecule/<scenario>/` | One scenario per role and a `site` scenario, in containers ([ADR 0013](adr/0013-test-the-roles-with-molecule-in-containers.md)) |

On the host, two systemd services and their timers run `ansible-pull`, which applies `playbooks/site.yml` from `main`; the
`compose_stacks` role deploys each stack as its own Compose project. A third service and timer, the `backup` role's
`home-server-backup`, copies `/srv/appdata` to the NAS each night under the same lock as the pull runs, so the two
never overlap ([design](design/ansible-pull-flow.md#every-run), [#15](../prds/15-backup.md)).

## Dependency rules

- **Playbooks name roles; roles never name playbooks or inventories.** A role reads only its own variables
  (prefixed with its name) and Ansible facts. Checked by ansible-lint (`var-naming`) and review.
- **Roles never call another role's tasks.** Order lives in the playbook. A role that needs another's result
  (Docker needs the mounts) takes it as a variable (`docker_requires_mounts`).
- **Roles never read the secrets backend.** Secrets reach roles as variables from the inventory layer, so the
  tests run without the backend.
- **Stacks never depend on Ansible.** A stack's files are plain Compose that `docker compose` can run with a
  `.env`; no Jinja and no literal host path in `stacks/` (data under `${APPDATA}` or `${MEDIA_ROOT}`, other
  host paths only from the design's [allowlist](design/compose-stacks.md#host-path-allowlist)). Only `compose_stacks` reads
  `stacks/`. Checked by `docker compose config` in
  the `compose_stacks` scenario.
- **Stacks never depend on each other.** No `depends_on` across stacks; shared networks are external and
  created by `compose_stacks`.
- **No real data anywhere in plain text** (CLAUDE.md, Project rules); gitleaks (`make lint-core`) catches
  secrets.

## Decisions

The ADRs behind this design, linked from the [index](README.md#architecture-decision-records):

- [0009](adr/0009-configure-the-host-with-ansible-roles.md): Ansible roles for the host.
- [0010](adr/0010-sync-the-host-with-ansible-pull-and-no-control-machine.md): ansible-pull, no control machine.
- [0011](adr/0011-deploy-one-compose-project-per-stack-with-ansible.md): one Compose project per stack.
- [0012](adr/0012-choose-the-secrets-backend-sops-and-age-or-1password.md): the secrets backend: SOPS and age.
- [0013](adr/0013-test-the-roles-with-molecule-in-containers.md): molecule in containers.
- [0014](adr/0014-run-the-host-on-debian-rather-than-dietpi.md): Debian rather than DietPi.
- [0015](adr/0015-keep-the-real-host-values-with-the-secrets.md): the real host values with the secrets.

The design's [security model](design/security-model.md#security-model) states what the host trusts (anyone who can merge to
`main` has root on it, so `main`'s protection is a precondition), what is reachable from the internet (only
wg-easy), and the risks the maintainer accepted in decisions D12 to D17.
