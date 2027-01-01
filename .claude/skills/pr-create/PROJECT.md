# home-server's own rules for the pr-create skill

The `pr-create` skill (`SKILL.md` beside this file) reads this file. It is not a skill of its own.

## Open, step 2: when the coder's `make check` counts

- Skip step 2's `make check` when the orchestrator's task states that the coder's `make check` passed on a
  commit, and that commit is exactly the one to push: `git -C <path> rev-parse HEAD` prints the same full SHA,
  and `git -C <path> status --porcelain` prints nothing (no change, staged or not, and no untracked file).
  Say in the report that step 2 was skipped, and on which SHA the coder's run passed.
- Otherwise run `make check` as the skill says: when the task names no such run or no SHA, when `HEAD`
  differs (a commit of your own, such as step 3's PRD move, counts), or when anything is uncommitted.
- CI still runs `make check` on the PR, and the coder still runs it before each commit (CLAUDE.md,
  Commands).
- Why: `make check` takes about 40 minutes of the VM's CPU; a second run on the same commit finds nothing
  the first did not (issue #166).
