# PRDs

Product Requirements Documents: one per feature, named `<issue-number>-<slug>.md`. Each PRD has a GitHub
issue, and the orchestrator plans and delegates from it. Create one with the `prd-create` skill
(template: `.claude/skills/prd-create/template.md`).

A PRD is written in its own `prd/<n>-<slug>` worktree and merged before implementation starts; each
milestone is then built on its own branch and worktree (`start-work` skill). The PR that completes a PRD
moves it to `done/` and closes its issue.

## Migration plan

The PRDs of the migration from the old setup ([design](../docs/design.md)) were written together, before any
of them had an issue, so they are named by their order instead: `plan-<NN>-<slug>.md`, where `<NN>` is the
order they build in. Each one's **Issue** line says "none yet". When the maintainer accepts the plan, each
gets its issue (`gh issue create --label prd`), and the PR that adds the issue's number renames the file to
`<issue-number>-<slug>.md` and updates the links to it. Until then each is a Draft.

1. [plan-01](plan-01-bootstrap-and-ansible-pull.md): repository skeleton, bootstrap and the ansible-pull services and timers
2. [plan-02](plan-02-base-host-users-ssh-packages.md): base host: users, SSH and packages
3. [plan-03](plan-03-dotfiles.md): dotfiles for the admin user
4. [plan-04](plan-04-secrets-backend.md): the secrets backend (blocked on ADR 0012)
5. [plan-05](plan-05-nas-mounts.md): the NAS's shares as systemd mounts
6. [plan-06](plan-06-docker-and-compose-deployer.md): Docker and the Compose stack deployer
7. [plan-07](plan-07-proxy-stack.md): the proxy stack
8. [plan-08](plan-08-monitoring-stack.md): the monitoring stack
9. [plan-09](plan-09-media-stack.md): the media stack
10. [plan-10](plan-10-home-automation-stack.md): the home automation stack
11. [plan-11](plan-11-backup.md): backup of the services' config data
12. [plan-12](plan-12-cut-over-and-decommission.md): cut-over and decommissioning of the old setup
