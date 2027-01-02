# CLAUDE.md

Guidance for every agent working in this repository. Claude Code and pi both load this file.

## What this project is

`home-server` is the configuration of the maintainer's single home server, as code: Ansible roles configure the
host (users, SSH, packages, dotfiles, NAS mounts, backup, Docker), Ansible deploys the services as four Compose
stacks (proxy, monitoring, media, home automation), and the host applies the repository to itself with
`ansible-pull` from two systemd services and their timers, with no control machine. It replaces the old setup, two shell scripts and one
Compose file in `timothymamo/nuc-dietpi-install`. It is for the maintainer, who alone applies it to the host.
The plan is `docs/design/` (index `docs/design/README.md`); its milestones are the PRDs `prds/5-*.md` to
`prds/16-*.md`, each named after its issue.

**Status: planning.** The design, the ADRs (0009 to 0015, all Accepted; the maintainer's decisions D1 to D17
are recorded in `docs/design/decisions.md`) and the PRDs are written, each PRD with its issue (#5 to #16, built
in the order issue #17 holds); no role, playbook or stack exists yet.

## Ubiquitous language

Use these words, in code and prose, with exactly these meanings.

| Term | Meaning |
|---|---|
| host | The one physical machine this repository configures, named `homeserver` in the inventories. Never a molecule container. |
| instance | A molecule container a scenario converges; never the host. |
| old setup | What runs the host before the cut-over: the scripts and Compose file of `timothymamo/nuc-dietpi-install`. |
| role | An Ansible role under `roles/`, configuring one concern of the host; its variables start with its name. |
| playbook | A file under `playbooks/` that names hosts and roles and holds no task logic; `site.yml` is the one ansible-pull runs. |
| inventory | A folder under `inventories/`: `example` (documentation values, tests) or `home` (the logical host ansible-pull applies to). Neither holds real data in plain text. |
| stack | A group of services run as one Compose project from `stacks/<stack>/compose.yaml`: `proxy`, `monitoring`, `media` or `home_automation`. |
| service | One entry under `services:` in a stack's Compose file, a container on the host. |
| shared network | A Docker network more than one stack joins (`proxy-net`, `media-net`, `monitoring-net`), created by `compose_stacks` and `external` in every stack. |
| deployer | The `compose_stacks` role, which renders each stack's `.env` and runs Compose for it. |
| appdata | The services' own config data, under `/srv/appdata/<path>` on the host, each `<path>` the old `config/<path>` (the design's appdata layout); restored from the NAS, backed up to it, never in git. |
| ansible-pull run | One run of `ansible-pull` on the host by the `home-server-pull` or `home-server-pull-full` systemd service, under one lock so two never overlap: `site.yml` (or `host.yml` during a reinstall) from the tracked ref of this repository. A full run is the daily one that applies whether or not a commit arrived. |
| bootstrap | The maintainer's one-time run of `bootstrap/bootstrap.sh` on a freshly installed host, ending in its first ansible-pull run. |
| tracked ref | The branch or commit the host pulls: `main`, unless pinned to a full commit SHA (never a tag) in `/etc/home-server/pull.env`. |
| secrets backend | Where secrets and real host values live: SOPS and age in the repository ([ADR 0012](docs/adr/0012-choose-the-secrets-backend-sops-and-age-or-1password.md)). |
| secret | A value that grants access (password, token, private key); only in the secrets backend, never in plain text in git, a default, a test or a task's output. |
| real data | A value from the maintainer's systems (domain, address, user name, e-mail, hostname); kept out of git in plain text, like a secret. |
| apply | Running the playbook against the host. Only the maintainer, or the host's own timer, ever applies. |
| cut-over | The move of the host from the old setup to this repository (`prds/16-*`). |

## Architecture

**Planned: nothing below exists yet.** `docs/architecture.md` is the summary and `docs/design/` the detail; the
decisions are ADRs 0009 to 0015.

- `bootstrap/`: the one-time script and the host's pinned ansible-core.
- `playbooks/`: `site.yml` imports `host.yml` and `services.yml`; playbooks name hosts and roles only.
- `inventories/`: `example/` and `home/`; real values and secrets come only from the secrets backend.
- `roles/`: `pull`, `users`, `ssh`, `packages`, `dotfiles`, `mounts`, `backup`, `docker`, `compose_stacks`, in
  that order in the play. A role reads only its own variables and facts, never another role's tasks, and never
  the secrets backend. The one exception is the `pull` role's first task, which reads every host variable to
  refuse undecrypted sops ciphertext (#138, `docs/design/secrets.md`).
- `stacks/<stack>/`: plain Compose, no Jinja, no literal host path, domain or secret; values from the stack's
  `.env`. Only `compose_stacks` reads `stacks/`. No `depends_on` across stacks.
- Enforced by ansible-lint and yamllint (`make lint`), molecule (`make test`, including `docker compose
  config` on each stack), gitleaks (`make lint-core`) and review.

## Commands

```bash
make worktree BRANCH=feat/12-short-name   # create or resume the worktree for a PR (prints its path)
make check             # lint-core + lint + test + vuln + check-extra: must pass before every commit
make lint-core         # shellcheck, actionlint, gitleaks and dev/secret-vars.sh, whatever the language
make lint              # yamllint, then ansible-lint, on roles/, playbooks/, collections/, inventories/, molecule/
make test              # molecule test on every scenario, in containers of this checkout's own
make test SCENARIO=pull   # molecule test on that one scenario alone (CI runs each in a job of its own)
make vuln              # nothing to do: Renovate moves the pinned tools
make fmt               # nothing to do: no formatter, make lint reports the layout
make build             # nothing to build
make help              # every target
```

`make test` is the only way Ansible runs here, and only against molecule's containers (Project rules below):
nerdctl starts them in the VM, docker in CI. The tools are the ones `tools/requirements.txt` pins, with every
dependency, by version and SHA-256; the VM and CI install from that file, and nothing is fetched when a target
runs except the container image `molecule/driver/Containerfile` pins by digest, the hash-pinned wheels of
`bootstrap/requirements-host.txt`, which `make check` downloads to check them, installing nothing, and what the
`sops_decrypt` scenario installs inside its own instance (Debian packages, the sops release `bootstrap.sh` pins
by SHA-256, and every collection `requirements.yml` pins by commit SHA, `community.sops` and `community.docker`),
and what the `mounts` scenario's prepare installs inside its own instance (Debian's `systemd` package, for
`systemd-analyze verify` only); nothing of it is installed on the VM.

## Testing

- Test first. Behaviour changes start with a failing test (skill: `ansible-tdd`).
- Tests are [molecule](https://docs.ansible.com/projects/molecule/) scenarios, `molecule/<scenario>/`: `converge.yml`
  applies the role or playbook to a container, `verify.yml` asserts on the result with Ansible's own modules.
- Every scenario must be idempotent: molecule converges twice, and the second run must report no change.
- The coder runs the scenarios. They need the VM's container runtime, which the sandbox of the pi roles does
  not hold (Multi-agent workflow): the tester and the reviewer cannot run `molecule`, `make test` or
  `make check`, never try another way to start a container, and report none of that as a finding. The tester
  writes a scenario and lints it (`make lint`); the coder runs it, confirms that it fails for the right reason
  before it implements, and confirms that it passes (`make check`).
- The instances are containers the driver playbooks in `molecule/driver/` start and remove. Never a real host,
  a VM of its own or a cloud instance (Project rules).
- Default tests never need credentials, a vault password or an inventory of real machines. They fetch only the
  pinned container image, and what a role under test, or `sops_decrypt`'s prepare (Debian packages, the sops
  release `bootstrap.sh` pins by SHA-256, and every collection `requirements.yml` pins by commit SHA,
  `community.sops` and `community.docker`), or `mounts`'s prepare (Debian's `systemd` package, for
  `systemd-analyze verify` only) installs inside its own container; nothing is installed on the VM.

## Project rules

The project's own rules, which the general rules below do not cover:

- **Never commit real data in plain text.** Data from real systems stays out of git, but encrypted: real values
  and secrets are committed only encrypted with SOPS in a `*.sops.yaml` file, by the maintainer in commits of
  their own, never by an agent ([ADR 0015](docs/adr/0015-keep-the-real-host-values-with-the-secrets.md)).
  Fixtures are sanitised (`192.0.2.0/24`, `example.com`).
- **Never run a playbook against a real host.** Agents run Ansible only through molecule (`make test`), whose
  instances are containers in the VM. Never run `ansible-playbook`, `ansible`, `ansible-pull` or
  `ansible-console` yourself, with any inventory, and never point molecule or an inventory at a machine that is
  not one of its own containers. Never read or use an SSH key, a vault password or an inventory of real
  machines. Applying to real machines is the maintainer's alone, outside the VM.
- **Never decrypt, and never hold a secret's value.** Secrets and real host values reach the host only through
  the secrets backend (ADR 0012). Agents never hold or read its age identity, never run `sops` to decrypt,
  and never write a real value: a change that needs a new secret names the variable, gives it a made-up value
  in `inventories/example/`, and leaves the real value to the maintainer.
- **Roles take secrets as variables.** A role never reads the secrets backend itself, never puts a secret in a
  default, a template's literal or a molecule scenario, and sets `no_log: true` on every task that handles one.
  Tests use made-up values (`changeme`, `example.com`, `192.0.2.0/24`).
- **Only the maintainer changes encrypted files.** `.sops.yaml` and every `*.sops.yaml` are created, edited,
  re-encrypted or deleted only in the maintainer's own commits: a reviewer cannot read what such a file holds,
  and anyone can encrypt to its recipients. An agent never touches them, even with values of its own, and a
  PR that does is refused. An agent's PR names a new secret or real value in `inventories/example/` (with a
  made-up value) and in its PRD; the maintainer adds the encrypted value in a commit of their own.
- **Stacks are plain Compose.** `stacks/<stack>/compose.yaml` holds no Jinja and no literal host path: data
  paths start with `${APPDATA}` or `${MEDIA_ROOT}`, and any other host path or device is a variable of the
  host-path allowlist in `docs/design/compose-stacks.md`, mounted read-only unless the allowlist says
  otherwise. It holds no domain, address or secret, pins every image by tag and digest
  (`<name>:<tag>@sha256:<digest>`), and has no `depends_on` on another stack's service (ADR 0011).

## Rules

The general rules. They start at 3, the number the deck, the skills and pi's refusal cite; the project's own rules
are under Project rules above.

3. **Never handle credentials yourself.** Never read, print, log or
   persist credentials or the files that hold them. The agents' API keys and tokens are in the
   environment and in `~/.config/dot-agent-deck/daemon.env`, and the local OpenTelemetry Collector's
   Honeycomb ingest key, when the project sends telemetry, is in `/etc/home-server/otelcol.env`: never print the environment (`env`,
   `printenv`, `set`), never read those files, and never copy any of them into files, output or tests.
4. **Never work on `main`.** Every PRD milestone or issue gets its own branch, `<type>/<issue>-<slug>`, in
   its own worktree under `.worktrees/` (`make worktree BRANCH=...`, skill: `start-work`); a Renovate
   PR's existing `renovate/<name>` branch is resumed with `make worktree BRANCH=renovate/<name>`, never
   created. Every task gets an issue first, so its branch is `<type>/<issue>-<slug>` (`make worktree`
   refuses any other branch without an issue number): a task with none gets an issue filed before its worktree
   is made. Work only
   inside that worktree; the repository root stays on `main` and is never edited. Never commit or push to
   `main`, and never pass `--no-verify` to get past the hooks that refuse it. Commit messages are
   Conventional Commits (`feat(<scope>): ...`, `fix(<scope>): ...`, `test(...)`, `docs(...)`).
5. Architectural decisions get an ADR in `docs/adr/` (skill: `adr`).
6. New third-party dependencies need a reason in the commit message. Prefer the standard library.
7. Version bumps come from Renovate PRs (`.github/renovate.json5`), not by hand. Renovate finds the
   package manifests and workflow actions by itself; any other pinned version (such as the versions in
   `dev/actionlint.sh` and `dev/gitleaks.sh`) needs a `# renovate: datasource=... depName=...` comment on the line above. Keep those
   comments when editing, and add one to every new pin of that kind.
8. **Never delete a local branch.** That is the maintainer's job: `.claude/settings.json` denies
   `git branch -D` on purpose. Never work around the deny (`git branch -d`, `git update-ref -d`, deleting
   refs by hand). For a cleanup, write the local branches to delete, one per line, to a file in your
   scratchpad or temporary directory, and give the maintainer its absolute path and the command
   `xargs git branch -D < <file>` (`! xargs git branch -D < <file>` in Claude Code), which the maintainer
   runs in the VM, never in the workspace on the Mac (`docs/dev-environment.md`). Remove
   worktrees (`git worktree remove`) and delete remote branches (`git push origin --delete <branch>`)
   yourself. A worker hands the list to the orchestrator, which passes it on.
9. **Change files with your file-editing tool, never through the shell.** No heredoc, `cat >`, `tee`,
   `sed -i` or scripted rewrite (`python3 - <<'EOF'`) of a file; the formatters and generators `make`
   and the tests run (`make fmt`, `-update`) are fine. Write scratch files with that tool too, in your
   scratchpad or temporary directory. Write commit messages and PR bodies longer than one line the same
   way (`git commit -F <file>`, `gh pr create --body-file <file>`). Never `rm` a path held in a variable
   or built at run time (`rm -rf "$dir"`); leave scratch directories for the system to clean. Why: such
   commands stop an unattended pane at a permission prompt nobody answers.
10. **Signal only what you started.**
    - Never (other agents' runs share this machine, and your run shares its group with your shell or
      your agent's tool):
      - send a signal (`kill`, `pkill`, `killall`) to a process you did not start yourself;
      - pick a process to signal by its name (`pgrep`, `pidof`, `pkill`);
      - signal a process group yourself (stopping a background run through your agent's tool is the
        exception: the tool started that group).
    - To be able to stop a run of your own: prefer your agent's tool's background mode and stop it through
      that tool, which stops the whole run. Otherwise:
      - start it as
        `cd <path> && { <cmd> < /dev/null > <log file in your scratchpad or temporary directory> 2>&1 & echo $!; ps -o lstart= -p $!; }`
        (the braces background only `<cmd>`; the redirects keep your shell tool from waiting on it) and
        note the pid and its start time;
      - to stop it, signal only that pid, and only after `ps -o lstart=,args= -p <pid>` shows both the
        start time and the command you noted: a pid is reused once its process exits, and every unit runs
        the same `make check`.
    - Leftovers: processes the run started (test binaries, a container) may outlive it; wait for the log to
      stop growing and report what still runs; never look them up (by name, `ps | grep` or group) to signal
      them.
    - If you kept no pid, or the run has exited, signal nothing: wait, or report it.
    - Why: a coder sent SIGTERM to the process group of a `make` it found with `pgrep -x make`, which may
      have been another unit's run.
11. **Never install system packages or tools.** No `apt`, `brew`, `sudo` install, `curl | sh` or global
    language-tool install, in the VM or anywhere else, even though the VM user's sudo would allow it. Report the
    need to your orchestrator instead: the maintainer adds the tool, to the VM's template in `~/agents-host` or
    as a tool the repository pins. A tool the repository pins by version and checksum and a `make` target fetches
    is a normal change, reviewed like any other (`docs/dev-environment.md`).

## Multi-agent workflow

The project is driven by [dot-agent-deck](https://github.com/vfarcic/dot-agent-deck) with six roles,
defined in `.dot-agent-deck.toml`: **orchestrator**, **coder**, **tester**, **reviewer**, **auditor**,
**releaser**. It runs inside an isolated Lima VM (`docs/dev-environment.md`).

| Role | Agent and model | Skills |
|---|---|---|
| orchestrator | Claude Code, Opus | `start-work`, `prd-create` |
| tester | pi, DeepSeek V4.1 Flash | `ansible-tdd` |
| coder | Claude Code, Opus | `ansible-implement`, `adr` |
| reviewer | pi, DeepSeek V4.1 Flash | `review-change` |
| auditor | Claude Code, Opus | `security-audit` |
| releaser | Claude Code, Haiku | `pr-create` |

Tests and implementation come from different model families on purpose (`docs/adr/0002-...`). The reviewer
shares the tester's family (ADR 0007), so a test-only round also goes to the auditor, the one Opus check
before the maintainer; the GitHub AI reviewer, where the project has one, runs Claude Sonnet.
Skills live only in `.claude/skills`: Claude Code finds them there, and the tester's and reviewer's pi loads them by
`--skill` (its wrapper starts pi with `--no-approve --no-extensions`; `.pi/settings.json` names
them only for a pi run by hand with `--approve`). Keep skills agent-neutral: refer to files and shell
commands, never to one agent's built-in tools. A skill's project-specific rules go in a `PROJECT.md` beside
its `SKILL.md` (`.claude/skills/<skill>/PROJECT.md`), which every skill's last line tells the agent to read when
it exists: the `SKILL.md` files themselves stay the template's, so they can be replaced by a newer copy.
Rule 3 has a second layer in both agents: the deny rules of
`.claude/settings.json`, and in pi the installed copy of `.pi/extensions/deny-env-printing.ts`, which
refuses the commands `.pi/deny-env-printing.json` lists (ADR 0004). The tester and the reviewer start through
`/usr/local/lib/home-server/pi-tester/pi-tester.sh` with their role word first (`tester` or `reviewer`; any other
word stops it), one root-owned copy of the wrapper and of the
refusal's two files that the VM's template in `~/agents-host` installs, which does not use the unit folder's copies
for its checks or for `--extension` and names them in one line. The wrapper starts pi with `--no-approve
--no-extensions`, so pi applies no trust-gated project setting (it still reads
`.pi/settings.json` as data before trust) and discovers no extension, and loads only the installed refusal
and the deck's extension by `--extension`; it drops an `--approve` or `-a` with one line, keeps the other
agents' keys out of pi's environment (and, with its marker, out of login shells) and refuses to start pi
unless node loads the installed extension. After a merge that changes
either refusal file the maintainer carries the merged files into agents-host's copies and runs
`make vm-pi-tester` in the project's host folder, `~/agents/home-server/host` (or rebuilds the VM); a merge alone
reaches no VM, and agents never do either step.

Behind the wrapper pi runs in a sandbox (`pi-sandbox.sh`, installed beside the wrapper; agents-host holds it
and says what it leaves open). A pi role keeps the VM user's id and loses that user's files. For the tester
and the reviewer that means:

- **No key file and no key.** The home holds pi and its caches: no `daemon.env`, no `~/.ssh`, no `~/.claude`,
  and `sudo` fails. `DEEPSEEK_API_KEY` is a placeholder: a relay outside the sandbox puts the model's key on
  pi's calls, so a placeholder there is not a fault. The tester has no GitHub token (`gh` says so, and
  nothing needs a refresh): it commits, and the releaser pushes. The reviewer's token reads and cannot write.
- **The workspace is read-only but for the unit folder and git's objects, refs and logs.** `git commit`,
  `stash`, `switch` and `reset` print `error: Unable to create '.../.git/packed-refs.lock'` and then succeed:
  carry on. A ref cannot be deleted (`git branch -d`, `git fetch --prune`), and `git config --local` or
  `--worktree`, `git remote add` and `--track` are refused. A pi role started in the main checkout commits
  in a pull request's worktree under `.worktrees/`, not in the main checkout itself.
- **Nothing outside is in reach.** No other unit's folder can be written, no process outside the sandbox is
  seen, and pi's own settings (`~/.pi/agent`) are read-only but for the unit's sessions. The network is as
  it was.

The deny patterns stay the second layer, and the first for what the sandbox leaves: the pane's variables and
pi's `auth.json` are still there to print, the reviewer can still write in its unit folder, and what a pi
role writes there the unit's other roles read and run. Rule 3 holds as it is, for every role.

Workers start with no memory of earlier tasks: everything needed is in the task text, the PRD, this file
and the skills. The first line of every task, `Worktree: <path>`, names the worktree to work in. Workers report only to their orchestrator via `dot-agent-deck work-done`; units report
to the dispatcher, and only the dispatcher talks to the maintainer. The single human gate is the
maintainer's approval and merge of a PR: no agent approves, merges an unapproved PR or enables
auto-merge. The AI review, where the project has one (`.github/workflows/ai-review.yml`, which calls
`timothymamo/agent-ci`'s reviewer on every pull request into `main`), is advice only: the maintainer weighs
its comments and change requests, it never approves, and its check, `review / AI review`, is never a
required check. Nobody pushes to an agent's branch by hand: on a public repository a push by the
maintainer could not be approved (`require_last_push_approval`).

### Dispatcher

Above the orchestrations sits the dispatcher: the pane that talks to the maintainer, dispatches each
issue or PRD milestone as a unit, verifies what the units report, closes a unit once its PR is ready and
cleans up after a merge. Its process is the `dispatch` skill; its memory holds only its state (the queue,
holds, decisions and the unit branches of waiting PRs). The skill refers to these values by name:

| Name | Value |
|---|---|
| Orchestration | `home-server` |
| CLI | `~/.local/bin/dot-agent-deck` |
| Unit limit | By the VM's size, the most that both its CPUs (`nproc`) and its memory reach: 1 running unit, 2 from 5 CPUs and 10 GiB, 3 from 8 CPUs and 16 GiB, 4 from 10 CPUs and 20 GiB, never more than 4 (`free -g` prints the memory's total just under it: 9 for 10 GiB; read both at a session's start and when the maintainer says the VM was resized): a unit is closed once its PR is verified and reported ready |
| Review limit | 10 PRs waiting for the maintainer's review or merge from 09:30 until 20:00, 20 from 20:00 until 09:30 (the local clock of the machine the deck runs on; counted as the sentence below the table says), not counting Renovate's PRs (author `app/renovate`; their label `dependencies` alone excludes nothing) or, with the release App, release-please's release PR (author `app/home-server-release`, head branch `release-please--branches--*` and label `autorelease: pending`, never the label alone) |
| Checks on a merged scratch tree | By the PR: none, a reduced check (`make check-lint` and the molecule scenarios the change reaches) or the full `make check`, as the section "The scratch check" of `.claude/skills/dispatch/PROJECT.md` decides |
| Maintainer notes directory | `.notes/` in the repository root (git-ignored) |
| Release flow | With the release App, the release-please PR, reviewed with the `release-tag` skill; without it, the maintainer releases by hand (`gh release create`) |

The review limit that counts is the one in force when a unit is dispatched, against the waiting PRs plus
the running units that will open a PR plus the new unit; after 09:30, units still running finish and their
PRs count, nothing new is dispatched until that count, the new unit included, fits the day limit, and a
finished PR is never held back or closed to get under it.
