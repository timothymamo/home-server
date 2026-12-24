# 0009. Configure the home server host with Ansible roles

- Status: Accepted (the maintainer chose Ansible in issue #2); implementation planned, from
  [#5](../../prds/5-bootstrap-and-ansible-pull.md)
- Date: 2026-12-23

## Context

The home server is configured today by two shell scripts run once by hand
([design: the old setup](../design/old-setup.md#the-old-setup)). They are not idempotent (a second run appends to
`/etc/fstab` again), several steps say in their own comments that they do not work, nothing tests them, and
nothing puts the host back when it drifts. A reinstall means reading the scripts and the README and repeating
them by hand.

The repository was generated with the `ansible` language pack ([ADR 0008](0008-language-pack.md)): `make
lint` runs yamllint and ansible-lint, `make test` runs molecule, and the tester's and coder's skills are
written for Ansible.

## Decision

**The host is configured by Ansible roles in this repository, one role per concern: `pull`, `users`, `ssh`,
`packages`, `dotfiles`, `mounts`, `backup`, `docker` and `compose_stacks`, applied in that order by one
playbook, `playbooks/site.yml`.**

- Each role takes every value as a variable with a documented default, or asserts it is set; secrets are
  variables too, supplied by the secrets backend ([ADR 0012](0012-choose-the-secrets-backend-sops-and-age-or-1password.md)).
- Playbooks are thin: they name hosts and roles. The inventories hold no real data
  ([design: playbooks and inventories](../design/roles-and-playbooks.md#playbooks-and-inventories)).
- Only `ansible.builtin` modules where they suffice; a collection (`community.docker`, the secrets backend's)
  is added with a reason and pinned in `requirements.yml`.
- The services' own config data (Home Assistant's YAML, the \*arr databases) is not managed by Ansible: it is
  restored from the NAS once and backed up by the `backup` role.

## Alternatives considered

- **Keep and fix the shell scripts.** Idempotence, drift correction and tests would all have to be written
  by hand, which is what Ansible's modules already do.
- **NixOS.** Declarative and reproducible, but a new OS, a new language and no fit with the repository's
  language pack and the agents' skills.
- **cloud-init only.** It runs at first boot and does not correct drift afterwards.
- **Salt, Puppet or Chef.** Each needs an agent or a server for one host; Ansible needs Python and SSH or a
  local connection, and the pack is already Ansible.

## Consequences

- Every change to the host goes through a PR, a molecule scenario and the maintainer's review.
- What a container cannot test (systemd running units, CIFS mounts, the Docker daemon) is left to the
  maintainer's first apply of each milestone ([ADR 0013](0013-test-the-roles-with-molecule-in-containers.md)).
- `roles/example`, the template's, is removed by the first role.
- CLAUDE.md's Architecture section and [Architecture](../architecture.md) describe the roles as planned until
  they exist.
