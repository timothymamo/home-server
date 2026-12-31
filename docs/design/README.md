# Design: migrating the home server to Ansible, ansible-pull and Compose stacks

The plan for moving the home server from the old setup (two shell scripts and one Compose file in the public
repository `timothymamo/nuc-dietpi-install`) to this project: Ansible roles configure the **host**, one Compose
project per **stack** runs the services, Ansible deploys the stacks, and the host applies the repository to
itself with `ansible-pull`, with no control machine. This page is the design; the
[PRDs](../../prds/README.md#migration-plan) are the milestones that build it, and the ADRs from
[0009](../adr/0009-configure-the-host-with-ansible-roles.md) on record the decisions; the maintainer's answers to the open decisions are
[recorded](decisions.md#decisions-for-the-maintainer). Nothing here is built yet: the status of the project is
**planning**.

## Contents

1. [The old setup](old-setup.md#the-old-setup)
2. [Goals and non-goals](#goals-and-non-goals)
3. [Target layout](target-layout.md#target-layout)
4. [Roles](roles-and-playbooks.md#roles)
5. [Playbooks and inventories](roles-and-playbooks.md#playbooks-and-inventories)
6. [Compose stacks](compose-stacks.md#compose-stacks)
7. [The ansible-pull flow](ansible-pull-flow.md#the-ansible-pull-flow)
8. [Secrets](secrets.md#secrets)
9. [Security model](security-model.md#security-model), including [what is exposed](security-model.md#exposure)
   and [the old host's risks and their answers](security-model.md#the-old-hosts-risks-and-their-answers)
10. [Service account and file ownership](ownership.md#service-account-and-file-ownership)
11. [Testing](testing.md#testing), including [which CI jobs a change needs](testing.md#which-ci-jobs-a-change-needs)
12. [Later: GitOps for Compose](compose-stacks.md#later-gitops-for-compose)
13. [Mapping from the old setup](old-setup.md#mapping-from-the-old-setup)
14. [Defects of the old setup that the migration fixes](old-setup.md#defects-of-the-old-setup-that-the-migration-fixes)
15. [Decisions for the maintainer](decisions.md#decisions-for-the-maintainer): what the maintainer decided,
    and [the answers to the plan's open points](decisions.md#answers-to-the-plans-open-points)
16. [The cut-over](cut-over.md#the-cut-over): why the move from the old setup runs as it does
17. [Milestones](#milestones)

## Goals and non-goals

Goals:

- The host is described entirely by this repository plus one secret (the age identity)
  and the data on the NAS: a reinstalled host converges to the same state from a bootstrap and one
  `ansible-pull` run.
- Every role is idempotent and tested in molecule containers before it reaches the host.
- Services are grouped into four stacks (proxy, monitoring, media, home automation), each its own Compose
  project, deployed by Ansible.
- Secrets are never in plain text in git, in a role default or in a test; the backend is SOPS and age
  ([ADR 0012](../adr/0012-choose-the-secrets-backend-sops-and-age-or-1password.md)).
- Only wg-easy is reachable from the internet; every other service is reached at home or over its VPN
  ([security model](security-model.md#exposure)).
- Every service keeps working after the migration under its new owner, a dedicated service account
  ([ownership plan](ownership.md#service-account-and-file-ownership)).
- The host keeps itself in sync with `main` through two systemd services and their timers that run
  `ansible-pull`.
- The stacks' Compose files are plain files a GitOps tool could deploy later without rewriting them.

Non-goals (for this plan):

- No new services. The migration moves the services that run today; the commented-out zigbee2mqtt and
  mosquitto stay out.
- No second host, no cluster, no Kubernetes.
- No change to how the services themselves are configured inside their config data (Home Assistant's YAML,
  the \*arr databases): that data is restored from the NAS, not managed by Ansible.
- The NAS itself is out of scope; the host only mounts its shares.

## Milestones

Each is a PRD under [`prds/`](../../prds/README.md#migration-plan), in dependency order; each PRD's milestones
ship as one PR each.

1. [#5](../../prds/5-bootstrap-and-ansible-pull.md): repository skeleton, bootstrap script and the
   `pull` role.
2. [#6](../../prds/6-base-host-users-ssh-packages.md): `users`, `ssh` and `packages`.
3. [#8](../../prds/8-secrets-backend.md): the secrets backend, SOPS and age.
4. [#7](../../prds/7-dotfiles.md): `dotfiles`.
5. [#9](../../prds/9-nas-mounts.md): `mounts`.
6. [#10](../../prds/10-docker-and-compose-deployer.md): `docker` and `compose_stacks`.
7. [#11](../../prds/11-proxy-stack.md): the proxy stack.
8. [#14](../../prds/14-home-automation-stack.md): the home automation stack.
9. [#13](../../prds/13-media-stack.md): the media stack.
10. [#12](../../prds/12-monitoring-stack.md): the monitoring stack.
11. [#15](../../prds/15-backup.md): `backup`.
12. [#16](../../prds/16-cut-over-and-decommission.md): the cut-over and the old setup's
    decommissioning.
