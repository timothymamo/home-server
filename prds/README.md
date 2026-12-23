# PRDs

Product Requirements Documents: one per feature, named `<issue-number>-<slug>.md`. Each PRD has a GitHub
issue, and the orchestrator plans and delegates from it. Create one with the `prd-create` skill
(template: `.claude/skills/prd-create/template.md`).

A PRD is written in its own `prd/<n>-<slug>` worktree and merged before implementation starts; each
milestone is then built on its own branch and worktree (`start-work` skill). The PR that completes a PRD
moves it to `done/` and closes its issue.

## Migration plan

The PRDs of the migration from the old setup ([design](../docs/design/README.md)) were written together, and
each has its GitHub issue, named in its **Issue** line and in its file name, `<issue-number>-<slug>.md`. They
build in this order (the dispatcher's queue is issue
[#17](https://github.com/timothymamo/home-server/issues/17)): the secrets backend comes before the dotfiles,
and the home automation stack before the media and monitoring stacks. Every decision they depended on is made
([decisions](../docs/design/decisions.md#decisions-for-the-maintainer)), so none is blocked; each stays
**Draft** until its first milestone starts.

1. [#5](5-bootstrap-and-ansible-pull.md): repository skeleton, bootstrap and the ansible-pull services and timers
2. [#6](6-base-host-users-ssh-packages.md): base host: users, SSH and packages
3. [#8](8-secrets-backend.md): the secrets backend, SOPS and age
4. [#7](7-dotfiles.md): dotfiles for the admin user
5. [#9](9-nas-mounts.md): the NAS's shares as systemd mounts
6. [#10](10-docker-and-compose-deployer.md): Docker and the Compose stack deployer
7. [#11](11-proxy-stack.md): the proxy stack
8. [#14](14-home-automation-stack.md): the home automation stack
9. [#13](13-media-stack.md): the media stack
10. [#12](12-monitoring-stack.md): the monitoring stack
11. [#15](15-backup.md): backup of the services' config data
12. [#16](16-cut-over-and-decommission.md): cut-over and decommissioning of the old setup
