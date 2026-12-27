# Repository layout

Where everything lives in the repository: the code, the documentation, and the files that set up the
agents' environment. [Architecture](../architecture.md) explains why the code is laid out as it is.

The folders marked "planned" come with the migration PRDs ([design](../design/target-layout.md#target-layout)).

```
bootstrap/                    The Debian installer's preseed (preseed.cfg), the one-time bootstrap script
                              (bootstrap.sh) and the host's pinned ansible-core (requirements-host.txt)
stacks/                       Planned: one Compose project per stack (proxy, monitoring, media, home_automation)
roles/                        The roles, one per concern of the host (pull so far)
playbooks/, inventories/      site.yml (host.yml, then services.yml); inventories/example and inventories/home
                              (never used by agents on real hosts)
ansible.cfg, requirements.yml ansible-pull's settings on the host, and the pinned collections
molecule/                     The tests: one folder per scenario (molecule.yml, converge.yml, verify.yml)
  driver/                     How scenarios get their containers: create.yml, destroy.yml, the pinned image
                              (Containerfile) and the connection plugin that reaches them
tools/                        The pinned tools: requirements.in, requirements.txt (with hashes), .python-version
.yamllint, .ansible-lint      The linters' rules (make lint)
```

```
docs/                         Contributor guide, architecture, ADRs (index: docs/README.md)
prds/                         Product requirements, one per feature
mk/                           The language pack's make targets (lang.mk) and the gate check
dev/worktree.sh               Creates the worktree for a branch (make worktree)
dev/shellcheck.sh             shellcheck on every tracked shell script (make lint-core)
dev/host-requirements.sh      Writes bootstrap/requirements-host.txt from tools/requirements.txt (make
                              host-requirements), and checks the two agree (make check)
dev/host-wheels.sh            Checks bootstrap/requirements-host.txt has a hash-pinned wheel for every package
                              on the host's Python, downloading them from PyPI without installing (make check)
dev/actionlint.sh             The pinned actionlint, on .github/workflows (make lint-core)
dev/gitleaks.sh               The pinned gitleaks, on the git history (make lint-core)
dev/secret-vars.sh            Refuses a secret-named variable outside role defaults, inventories/example/ and
                              the encrypted files (make lint-core)
dev/gitleaks.toml             gitleaks' configuration, the default rules plus post-quantum and lower-case
                              legacy age keys (every scan of the repository passes it with --config)
.cache/                       The pinned tools' downloads (git-ignored)
.githooks/                    Refuse commits and pushes to main (make git-hooks)
.worktrees/                   One git worktree per pull request (git-ignored)
.dot-agent-deck.toml          Multi-agent orchestration
.claude/skills/               Skills used by the agents (Claude Code and pi)
.claude/settings.json         Claude Code's allow and deny rules
.pi/settings.json             Points pi at .claude/skills
.pi/extensions/               pi's project extension refusing env-printing commands (ADR 0004)
.pi/deny-env-printing.json    The patterns that extension refuses
```

The Lima VM the agents run in, and the commands that create, provision and start it, are not in this
repository: they are in `~/agents-host` ([Development environment](../dev-environment.md)). `make gate-check`
(`mk/gate-check.mk`) is the one Mac-side target this repository carries; it runs agents-host's gate check.
