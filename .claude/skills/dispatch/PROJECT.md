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

## After a merge

- When the maintainer says a PR merged, first check that it did (`gh pr view <n> --json state` shows
  `MERGED`). Only then close its unit, remove its worktrees, and append its local branches, one per line, to
  `.notes/branches-to-delete.txt` in the repository root for the maintainer to delete (CLAUDE.md rule 8).

## The queue

- The dispatch queue is issue #17: it holds the order the PRDs' issues are built in.
