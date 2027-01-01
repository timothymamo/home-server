# Testing

[ADR 0013](../adr/0013-test-the-roles-with-molecule-in-containers.md) records the approach; the `ansible-tdd`
skill is the procedure. In short:

- Every role gets a molecule scenario, `molecule/<role>/`, written first (red) by the tester and made to pass
  (green) by the coder. A `site` scenario applies `playbooks/site.yml` with the example inventory, so the
  roles are tested together and in order.
- The instances are containers from the pinned image of `molecule/driver/Containerfile` (Debian trixie with
  Python), started by nerdctl in the VM and docker in CI. Never a real host, a VM of its own or a cloud
  instance.
- Every scenario converges twice; the second run must change nothing.
- `verify.yml` asserts with Ansible's own modules (`ansible.builtin.stat`, `slurp`, `command` with
  `changed_when: false`) on files, packages, users and the output of checkers (`sshd -t`, `visudo -c`,
  `docker compose config`).

What a container cannot show, and how each part is covered instead:

| Not possible in a container | Covered by |
|---|---|
| systemd running units and timers | The unit files' content; `systemd-analyze verify` where the image has systemd's tools |
| Mounting CIFS shares | The unit files and the credentials file; the mount itself on the maintainer's first apply |
| Running the Docker daemon and the containers | Packages, `daemon.json` and the drop-in; `docker compose config` on each stack, which needs no daemon. The `compose_stacks` scenarios set `compose_stacks_deploy: false`, so the role's `deploy.yml` (the shared networks, `docker_compose_v2` up and down, and the `namespace.yml` it imports, which recreates the network-namespace dependants), the only tasks that use `community.docker`, is never included: the collection is not installed for molecule, and those tasks are proved by the maintainer's apply |
| `ansible-pull` against GitHub | The unit's command line; ansible-pull itself only on the host |
| Decrypting with the real key | Roles take plain variables; one scenario may test the vars plugin with a throwaway key made in the test, never committed |
| Two pull runs at once | The lock in both units' `ExecStart=`; `flock` itself is util-linux's |

What is left is the maintainer's first apply of each milestone on the host, which each PRD's last acceptance
criterion names.

The script tests, `.github/scripts/tests/*-test.sh`, run through `run-script-tests.sh` (`make scripts-test`),
each with a private `TMPDIR` that it must leave empty: a test removes its scratch folder in an `EXIT` trap, and
the runner fails a test that leaves anything behind (issue #133). It also fails a test that makes its scratch
folder unreadable, and a folder that holds no test at all. An interrupted runner (INT, TERM or HUP) removes its
current scratch folder when it is empty, and never one that is not.

## Which CI jobs a change needs

Issue #133. CI runs `make check` as jobs: `lint` (`make check-lint`), a skip decision, and one molecule job per
scenario (`.github/workflows/ci.yml`). The decision is `.github/scripts/ci-skip-decision.sh` (#65). It prints
`skip` only when every path a pull request changes is on its allowlist. This section says what reads each
area, and so which jobs a change there needs. It also says how far CI may skip work without weakening a check.

### The required checks

The ruleset "Protect main" (on the default branch) requires four status checks. All of them come from GitHub
Actions:

| Required check | Workflow | Trigger |
|---|---|---|
| `make check` | `ci.yml`, the aggregate job | `pull_request`, push to `main` |
| `Encrypted values` | `sops-encrypted-values.yml` | `pull_request`, push to `main` |
| `Co-author trailers (base)` | `coauthor-trailers.yml` | `pull_request_target` |
| `Encrypted files author (base)` | `sops-identity.yml` | `pull_request_target` |

CodeQL and Dependency review (`security.yml`) are not required. None of the four required checks has a
`paths:` filter, and none may get one: a required check that never reports blocks its pull request for good.
CI saves work only inside `ci.yml`: the decision job turns jobs off with `if:`, and the aggregate `make check`
job accepts a job only when it was skipped by the decision.

### Area, readers and jobs

"Molecule" means the molecule jobs: the scenario list and the matrix. The `lint` job always runs. The table
lists which of its parts read each area. Every area is read by gitleaks, which scans the whole history on
every pull request, and by shellcheck if it holds a shell script.

| Area | Read by | Jobs a change needs |
|---|---|---|
| `roles/` | Every scenario that applies the role, `site`; `yamllint` and `ansible-lint`; `dev/secret-vars.sh` | lint, molecule |
| `playbooks/` | `site` (its converge is `playbooks/site.yml`); `yamllint` and `ansible-lint`; `dev/secret-vars.sh` | lint, molecule |
| `inventories/example/` | `site` (linked `host_vars`), `compose_stacks` (`include_vars` of `homeserver.yml`); `yamllint` and `ansible-lint` | lint, molecule |
| `inventories/home/` | No scenario (below); `yamllint` and `ansible-lint` (not the encrypted files); `dev/secret-vars.sh`; `Encrypted values` and `Encrypted files author (base)` for `*.sops.yaml`; the maintainer's `make check-home-values` | lint |
| `molecule/`, `.config/molecule/` | Molecule itself; `yamllint` and `ansible-lint` | lint, molecule |
| `stacks/` | `compose_stacks` (raw Compose checks, `docker compose config`). Not `site` today: `inventories/example/host_vars/homeserver.yml` sets `compose_stacks_enabled: []`, so `site` deploys no stack, though the role's default `compose_stacks_src` points at `stacks/` | lint, molecule |
| `bootstrap/bootstrap.sh`, `bootstrap/requirements-host.txt` | The `bootstrap` scenario copies both into its instance; shellcheck; `host-requirements-check`, `host-wheels-check` | lint, molecule |
| `bootstrap/preseed.cfg` | The Debian installer only; no scenario, no lint step reads it | lint (gitleaks) |
| `requirements.yml` | The `bootstrap` scenario (a fixture of the stubs) | lint, molecule |
| `ansible.cfg` | `ansible-lint`; no scenario, because molecule sets `ANSIBLE_CONFIG` to an `ansible.cfg` of its own | lint, molecule (kept, below) |
| `dev/` | `make check-lint`: shellcheck, actionlint, gitleaks and secret-vars are its scripts; `check-extra` runs `host-requirements.sh` and `host-wheels.sh`; `scripts-test` tests some of them. No scenario | lint |
| `.githooks/` | shellcheck; `pre-commit-hook-test.sh` (`scripts-test`). No scenario | lint |
| `.github/scripts/` and `tests/` | `scripts-test`, shellcheck; three other workflows run a script each (`sops-encrypted-values.yml`, `coauthor-trailers.yml`, `sops-identity.yml`; `security.yml` runs none), and `ci.yml` runs `ci-skip-decision.sh`, the decision itself | lint, molecule (kept, below) |
| `.github/workflows/` | actionlint, CodeQL (actions); GitHub runs them | lint, molecule (kept, below) |
| `.github/renovate.json5` and the other `.github/` files | Renovate; `coauthor-trailers.sh` reads `co-author-addresses.txt` from the base branch | lint |
| `tools/` | Every CI job that installs the Ansible tools (`requirements.txt`, `.python-version`); `host-requirements-check` | lint, molecule |
| `Makefile`, `mk/` | Every job: they define `make check-lint`, `make test` and `make test-scenarios` | lint, molecule |
| `.yamllint`, `.ansible-lint` | `make lint`, and `scripts-test`'s `lint-sops-test.sh`, both in the lint job; molecule runs no linter (no `lint` step in any `test_sequence`) | lint |
| `.gitignore` | git, for untracked files, and `ansible-lint`'s file discovery; CI checks out only tracked files | lint |
| `docs/`, `prds/`, `.claude/`, `.pi/` | People and agents; gitleaks | lint |
| The other root files (`README.md`, `CLAUDE.md`, `LICENSE`, `.sops.yaml`, …) | People, sops; `.sops.yaml` also `Encrypted files author (base)` | lint |

### Nothing molecule runs reads `inventories/home/`

Each scenario's provisioner gives molecule its own inventory: the `group_vars` in the scenario's
`molecule.yml`, or for `site` the links to `molecule/site/inventory_hosts` and
`inventories/example/host_vars`. Molecule also writes its own `ansible.cfg` and sets `ANSIBLE_CONFIG` to it, so
molecule bypasses the root `ansible.cfg`, whose `inventory` is `inventories/home/hosts.yml`.
`.config/molecule/config.yml` sets `prerun: false` and reads no inventory. A search of everything the molecule
jobs read (`molecule/`, `.config/molecule/`, `roles/`, `playbooks/`, `inventories/example/`, `stacks/`,
`bootstrap/`, `requirements.yml`, `tools/`, `mk/` and `Makefile`) for `inventories/home` finds:

- in `molecule/bootstrap/verify.yml` and `molecule/pull/verify.yml`, a regular expression for the string
  `inventories/home/hosts.yml` in a command line: what `bootstrap.sh` passes to `ansible-pull`, and the
  `--inventory` of the pull unit's `ExecStart=`. Neither reads the file;
- in `roles/pull/templates/pull-service.j2`, the same string written into the unit;
- in `bootstrap/bootstrap.sh:549`, the same string as an argument to `ansible-pull` on the host, which the
  `bootstrap` scenario stubs;
- comments: `requirements.yml:13`, `roles/ssh/defaults/main.yml` and `inventories/example/`.

`.github/scripts/ci-skip-readers.sh` turns this search into a check, for every entry of the molecule skip
list (below).

So a change to `inventories/home/hosts.yml` or to anything under `inventories/home/host_vars/` cannot change a
scenario's result. If the inventory's path changes, the change is in `roles/pull/` or `bootstrap/`, which run
every scenario.

The allowlist gets two entries: the folder `inventories/home/host_vars/` and the file
`inventories/home/hosts.yml`. It does not get `inventories/home/` itself. A new kind of file there
(`group_vars/`, a second inventory file) is unknown and runs everything until someone checks that it has no
reader and adds it. The existing `*.sops.yaml` rule for `inventories/home/` stays as it is.

### (a) More paths for the molecule skip list

The rule: a path joins only when no scenario, no file a scenario reads, and nothing the molecule jobs run
(`make test`, `make test-scenarios`, the tool installation) reads it. It must stay that way without anyone
having to remember. `.github/scripts/ci-skip-readers.sh` is that check. It reads the whole list from
`ci-skip-decision.sh`: `skip_folders`, `skip_files` and the suffix rule (`skip_suffix`, `skip_suffix_folder`).
It scans the molecule jobs' inputs (the scope of the search above, but `bootstrap/preseed.cfg`, plus
`collections/` and `.github/workflows/ci.yml`), every file as text, binary ones too, and fails when a line that
is not a comment names a listed path:

- A path is named at a path's start: the start of the line, a character that cannot be part of a path, `./`,
  `../`, `}/` (`{{ repo_root }}/dev/`), `)/` (`$(CURDIR)/dev/`), `]/` (`${arr[0]}/dev/`), `$NAME/`
  (`$MOLECULE_PROJECT_DIRECTORY/dev/`) or a positional parameter's `$1/` (`$1/dev/`), each of the last five also
  with a closing quote before the slash (`"$ROOT"/dev/`, `"$1"/.gitignore`,
  `"$(git rev-parse --show-toplevel)"/.gitignore`). A slash counts doubled or more, at the start and inside the
  path alike (`"$ROOT"//dev/`, `inventories/home//host_vars/`). `roles/dev/` is not `dev/`, and `/dev/null`
  after a blank or a quote (`"/dev/null"`) is not either.
- A folder entry counts with or without its slash, followed by a character that cannot be part of a name
  (`dev/x`, `dev/` and the word `dev`; not `devnull`). A file entry counts when nothing of a name follows it
  (`.gitignore`; not `roles/x/.gitignore`).
- A proper parent of a listed path counts on its own (`inventories/home`, `inventories`), unless it is itself
  a scanned input (`bootstrap`).
- So does a `*.sops.yaml` name at the root, and any path under `inventories/home/` whatever its name
  (`inventories/home/group_vars`): molecule reads nothing there. A role's `x.sops.yaml` does not count.
- A symlink is followed hop by hop to its end, and fails when a hop or the end is a listed path, under one or
  under `inventories/home/`, a parent of one, or when the chain loops.

An allowlist in the script exempts lines that read nothing: each item a file and one whole line of it, compared
trimmed, with its reason, never a substring of a line. A line of a make rule that the guard sees `make test`
or `make test-scenarios` reach, header or recipe, is not exempt. It tracks these forms only: it reads
`Makefile` and `mk/*.mk` together, joins lines continued with `\` (an untabbed continuation of a recipe line
included), accepts headers with leading blanks, and counts a rule as reached when one of its targets is `test`, `test-scenarios`, a
prerequisite of a reached rule or a word after `$(MAKE)`, `${MAKE}` or a plain `make` (at a command's start,
or after `;`, `&&`, `||`, `|`, `(` or a backquote) in a reached recipe, transitively. It skips the body of a
`define` ... `endef` block as rules, so a line there is checked like any other line outside a reached rule. It
fails closed: a rule whose target is a make variable (`$(TT):`) is always counted as reached, and a reached
rule with a variable among its prerequisites or its sub-make's targets makes every rule count. The items are
`mk/lang.mk`'s `ANSIBLE_DIRS` assignment and `lint` help text, the `git-hooks:` header and recipe, messages and
task names that name a guide, a design page, `.sops.yaml` or a `secrets.sops.yaml`, the pull unit's
template and `bootstrap.sh`'s `--inventory` and the `pull` scenario's regular expression for it, the
`sops_decrypt` scenario's own fixture inventory under `{{ sops_run_dir }}/inventories/home/` inside its
instance, the `bootstrap` scenario's made-up `.sops.yaml` that its stub clone writes into the checkout inside
its instance and `bootstrap.sh`'s read of that checkout's `.sops.yaml` (#158), a Jinja comment naming
`dev/check-home-values.sh`, words that are no path (Jinja variables
named `dev` or `docs`, the mount option `dev`), and recipes and help texts of targets the molecule jobs never
run. Errors fail closed: a missing `Makefile` or `molecule/`, a find or grep error, an unreadable file, or a
list in another shape (an array assigned twice or with `+=`, on one line or missing) stops it with a non-zero
exit. Its test, `.github/scripts/tests/ci-skip-readers-test.sh`, runs it on the repository itself in
`scripts-test`, in the `lint` job, which always runs.

The guard reads text, so it has limits, and review has to catch what falls outside them:

- A path split inside a component (`'dev' ~ '/x.sh'` is caught, `'d' ~ 'ev/x.sh'` is not), or built from text
  outside the scanned inputs (a Jinja `{{ root ~ '/dev/x.sh' }}` whose `root` comes from an extra variable or
  the environment), names nothing it can see.
- A makefile other than `Makefile` and `mk/*.mk` is not tracked, so its rules' recipes are exempt like any
  other line; if it is not under a scanned input, it is not scanned at all.
- A sub-make into another makefile (`$(MAKE) -C <dir>`, `make -f <file>`) is not followed there: only its
  target words are taken, as targets of `Makefile` and `mk/*.mk`.
- Rules that `$(eval ...)` generates are not seen.
- A rule hard-coded in `ci-skip-decision.sh`'s `skippable()`, outside the four lists, is invisible to the
  guard: only review and `ci-skip-decision-test.sh` catch it.
- A new top-level input of the molecule jobs outside the guard's fixed `inputs` list is not scanned until it
  joins that list.
- A comment line is never checked.

Bare-word matching of folders has a cost: a word such as `dev` or `docs` in a line that is not a comment fails
the guard, even when it names no path. The fix is a whole-line allowlist item with its reason, and only for a
line that reads nothing. The next push to `main` still runs every scenario, so a read the guard misses fails
there, after the merge, not in the pull request. These paths qualify, from the table:

| Entry | Kind | Why it qualifies |
|---|---|---|
| `inventories/home/host_vars/` | folder | Above |
| `inventories/home/hosts.yml` | file | Above |
| `dev/` | folder | Only `make check-lint` (lint-core, `check-extra`) and the maintainer's targets run it; `make test` runs no script of it |
| `.githooks/` | folder | Only shellcheck and `pre-commit-hook-test.sh`, both in `lint` |
| `.yamllint` | file | Only `make lint` and `lint-sops-test.sh`, both in `lint` |
| `.ansible-lint` | file | Only `make lint` and `lint-sops-test.sh`, both in `lint` |
| `.gitignore` | file | CI checks out tracked files only; no scenario reads it |
| `bootstrap/preseed.cfg` | file | Only the Debian installer; `molecule/bootstrap` copies `bootstrap.sh` and `requirements-host.txt`, not this |

These stay off the list, so a change to them still runs every scenario:

- `.github/workflows/` and `.github/scripts/` with its tests. They are CI's own machinery. A change to it should
  show the whole pipeline running, and `ci-skip-decision.sh` decides its own pull request. They change rarely,
  so a skip would save little. The existing test cases that expect `run` for `ci.yml`, the decision script and
  a fixture under `.github/scripts/tests/` stay.
- `ansible.cfg`. No scenario reads it today, but only because molecule sets `ANSIBLE_CONFIG`. That is the
  installed molecule's behaviour, which a Renovate bump could change, and the file changes rarely.
- `tools/`, `Makefile`, `mk/`, `requirements.yml`, `bootstrap/` (but `preseed.cfg`), `.config/molecule/`,
  `molecule/`, `roles/`, `playbooks/`, `inventories/example/`, `stacks/`: each one is read by the molecule jobs.

### (b) Per-scenario selection: a proposal, not built

The scenarios run at once, one job each. So a run takes as long as its longest scenario. In a full run on
`main` (#133's analysis), `compose_stacks` took 16 minutes, `pull` and `backup` 5 to 6, `site` 3.5, and the
other eight scenarios 0.5 to 3. What each scenario reads, besides `molecule/<scenario>/`, `molecule/driver/`
and the files every job reads (`.config/molecule/`, `tools/`, `Makefile`, `mk/`):

| Scenario | Reads |
|---|---|
| `backup` | `roles/backup/` |
| `bootstrap` | `bootstrap/bootstrap.sh`, `bootstrap/requirements-host.txt`, `requirements.yml` |
| `compose_stacks` | `roles/docker/`, `roles/compose_stacks/`, `stacks/`, `inventories/example/host_vars/homeserver.yml` |
| `docker` | `roles/docker/` |
| `dotfiles` | `roles/dotfiles/` |
| `mounts`, `mounts_precheck` | `roles/mounts/` |
| `packages` | `roles/packages/` |
| `pull` | `roles/pull/` |
| `site` | `playbooks/`, `inventories/example/`, every role, `stacks/` (conservative: with `compose_stacks_enabled: []` in the example inventory it deploys no stack today, but the role's default `compose_stacks_src` points there, and enabling a stack would make it a read) |
| `ssh` | `roles/users/`, `roles/ssh/` |
| `users` | `roles/users/` |

It is not built here, for three reasons:

- **Little gain where it counts.** The most frequent code changes are Renovate's image bumps in `stacks/` and
  changes to `compose_stacks`. Both need the 16-minute `compose_stacks` scenario, so they would finish no
  sooner. Only a change to another role would finish sooner: `users` alone runs `users`, `ssh` and `site`,
  about 3.5 minutes instead of 16. The repository is public, so the runner minutes it saves cost nothing.
- **The reads are hidden.** Scenarios read the repository through `playbook_dir ~ '/../../…'`, `include_vars`
  and `lookup('file', …)`. The `compose_stacks` role reads `stacks/` through `role_path`, and `site` reaches
  every role through the playbooks. A hand-kept map misses the next such read without any error. A missed
  read lets a broken change pass its pull request. The push to `main` runs everything and finds it, but only
  after the merge, with `main` red.
- **It changes the decision's interface.** The script would print a list of scenarios, not `skip` or `run`.
  The scenario job would filter the list, and the aggregate job would have to accept a partial matrix. That
  is a larger change to the job that guards the one required check of CI.

If CI time ever makes it worth it, the shape that fails closed would be:

1. A map in the script, from path prefixes to scenario names, as an allowlist like today's. A path that
   matches no entry selects every scenario. Any shared input (`molecule/driver/`, `.config/molecule/`,
   `tools/`, `Makefile`, `mk/`, `.github/workflows/ci.yml`, the script) selects every scenario. `site`
   is selected by every path that selects any scenario.
2. The output stays one line: `skip`, `run` (every scenario), or `run <name> <name> …`. The workflow turns a
   partial run into the matrix with the list's names alone, and still refuses a name that is not a scenario.
3. A test that fails when a scenario reads a repository path through `playbook_dir`, `role_path`,
   `MOLECULE_PROJECT_DIRECTORY` or `include_role` that the map does not give it. It also scans each
   `molecule/*/molecule.yml` (`links`, `env`, `provisioner.playbooks.*`) and the literal repository-relative
   paths in scenario and role tasks (`include_vars`, `lookup('file')`, `fileglob`), and fails closed on any
   path the map does not hold. A new hidden read then breaks `make check`, not `main`. `ci-skip-readers.sh`,
   which checks that no molecule input names a path of the skip list, is the first piece of that test.
4. The aggregate `make check` job accepts `success` for each scenario that ran. It still needs the list job's
   success, and it still fails on any failure or cancellation.

### (c) A lint skip: no

The `lint` job runs no step that a whole class of changes can do without:

- gitleaks scans the whole history for a secret on every pull request. A secret pasted into `docs/`, a PRD
  or a skill is exactly what it is for. So even a documentation change needs it.
- `yamllint`, `ansible-lint` and `dev/secret-vars.sh` read `inventories/home/`. The maintainer's values pull
  requests are the case #133 began with, so they need them.
- shellcheck reads every tracked shell script, wherever it is, including any under `.claude/`.

A partial skip (gitleaks alone for documentation) would save about one minute of a job that takes about two.
For such a pull request the molecule jobs are already skipped, so `lint` is the whole run. And the aggregate
would have to accept a second kind of decision. That is not worth the risk, so `lint` always runs whole.

### The other workflows

- `Encrypted values`, `Co-author trailers (base)` and `Encrypted files author (base)` are required. They run on
  every pull request and take seconds. Each one is cheap, guards something no other check does, and reports
  success when there is nothing to check (no encrypted file changed). They stay as they are.
- CodeQL analyses the workflows as actions. It is not required, so a `paths:` filter on
  `.github/workflows/**` would not block a merge. But it would change what the scan covers and when, so it is
  left to the maintainer. It is not part of #133.
- Dependency review is not required. It reads the dependency manifests' diff through GitHub's API, takes
  seconds and stays.

### Follow-up for the maintainer

None of the above needs a ruleset change. `make check` stays the one required check of `ci.yml`, and
skipped jobs still end in its success. If per-scenario selection (b) is built later, it too keeps the
aggregate job, so it needs no ruleset change either. The only optional step is the maintainer's: a `paths:`
filter on CodeQL, a workflow change, not a ruleset change.
