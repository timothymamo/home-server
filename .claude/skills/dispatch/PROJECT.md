# home-server's own rules for the dispatch skill

The `dispatch` skill (`SKILL.md` beside this file) reads this file. It is not a skill of its own. The values
the skill names (`<cli>`, `<unit limit>`, `<review limit>`, `<notes dir>`, ...) are in CLAUDE.md's
"Dispatcher" table.

## Notify the maintainer

- The notifier is installed in the VM from agents-host, at `/usr/local/lib/home-server/notify/notify.sh`
  (root-owned). The skill's "Notify the maintainer" section says when to call it; never read its files or
  run it with `on`, `off`, `send` or `test`.

## The stall check and the disk check

- Run both at every interaction with the maintainer, and at least once an hour while units run.
- **Stall check.** For each running unit, take the time of its last sign of life, the newest of: the newest
  commit in its PR worktree (`<unit dir>/.worktrees/`), the newest file in `<unit dir>/.dot-agent-deck/`, and
  a change in that worktree's `git status` since the last check.
  - Silent for more than 60 minutes, and not waiting on the maintainer: send it a follow-up that tells it to
    resume (`<cli> inbox send --folder <unit dir> --file <file>`), and tell the maintainer.
  - Still silent 30 minutes after that follow-up: propose to the maintainer closing the unit and
    re-dispatching it from its branch.
- **Disk check.** `df -h` and `df -i` for `/tmp` and the workspace. Either above 90% is a blocker (the
  skill's "a full disk"): queue it with the notifier and report it to the maintainer at once.
- **After a VM or session restart,** run both checks for every running unit before dispatching anything new.
- Why: on 2026-12-31 `/tmp` ran out of inodes and a unit's coder round died without reporting; the unit sat
  silent for about 20 hours before anyone noticed.

## The scratch check

The skill's `<checks>` (Verify, step 6). Decide it after steps 1 to 5, which stay as they are, for the PR's
current head (`headRefOid`). Take the first case that applies:

1. **No scratch run** when all three hold:
   - CI passed on that head (step 2: every check of `gh pr checks <n>` passed, none pending);
   - CI already saw the current `main`: the head contains it (`git fetch origin` first, then
     `git merge-base --is-ancestor origin/main <headRefOid>` exits 0), or the run of `ci.yml` that passed on
     that head started after `main`'s last commit (its `createdAt` from
     `gh run list -R timothymamo/home-server --workflow ci.yml --commit <headRefOid> --json createdAt,conclusion`
     is later than `git log -1 --format=%cI origin/main`; CI tests the PR merged with `main` as it was then);
   - no other waiting PR touches any of the same files (step 5 found none).

   Say in the report that no scratch run was needed, and why.
2. **The full `make check`** on the scratch tree when the PR changes test or build scaffolding, any path under
   `molecule/driver/`, `.config/molecule/`, `tools/`, `mk/`, `.github/workflows/` or `dev/`, or `Makefile`;
   or when two or more overlapping waiting PRs are checked together (step 5); or when a path of the PR is
   on neither the skip list nor the map below.
3. **Otherwise, the reduced check** on the scratch tree: `make check-lint`, then `make test SCENARIO=<s>` for
   each scenario `<s>` the change reaches, one after the other. Find them so:
   - Run `.github/scripts/ci-skip-decision.sh origin/main <headRefOid>` in the scratch tree (the same script
     and list as CI's skip decision). `skip` means no scenario reads any changed path: run `make check-lint`
     alone. `run` means map each changed path (`gh pr diff <n> --name-only`) that is not on its skip list,
     with the rules below. No script lists the scenarios for a diff: the map is the rule.
   - `roles/<role>/...`: `site` (its `playbooks/site.yml` applies every role), and every scenario that names
     the role: `grep -rlw -- '<role>' molecule --include='*.yml' | cut -d/ -f2 | sort -u`, without `driver`.
     The word search lists more scenarios than apply the role (a task text that names it); run them all.
   - `molecule/<s>/...`: `<s>`.
   - `playbooks/...`: `site`, `pull` and `bootstrap`.
   - `stacks/...`: `compose_stacks`.
   - `inventories/example/...`: `site`, `compose_stacks` and `backup`.
   - `bootstrap/bootstrap.sh`, `bootstrap/requirements-host.txt` or `requirements.yml`: `bootstrap`,
     `sops_decrypt` and `pull`.
   - `ansible.cfg`, `.github/scripts/...` and `tests/...`: no scenario (molecule writes its own
     `ansible.cfg`; `make check-lint`'s `scripts-test` runs the scripts' tests).
   - The map knows these scenarios: `backup`, `bootstrap`, `compose_stacks`, `docker`, `dotfiles`, `mounts`,
     `mounts_precheck`, `packages`, `pull`, `site`, `sops_decrypt`, `ssh` and `users`. When
     `make test-scenarios` lists another, or the PR adds a scenario, it is case 2 until this map says what the
     new scenario reads.

   Name in the report the commands you ran and the scenarios they covered.
- Why: `make check` takes about 40 minutes of the VM's CPU, and the coder and CI already run it on every PR.
  The scratch run covers the one gap left: the ruleset does not require branches to be up to date, so a PR
  can merge after `main` moved (issue #166).

## After a merge

- When the maintainer says a PR merged, first check that it did (`gh pr view <n> --json state` shows
  `MERGED`). Only then close its unit, remove its worktrees, and append its local branches, one per line, to
  `.notes/branches-to-delete.txt` in the repository root for the maintainer to delete (CLAUDE.md rule 8).

## The queue

- The dispatch queue is issue #17: it holds the order the PRDs' issues are built in.
