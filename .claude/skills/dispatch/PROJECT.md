# home-server's own rules for the dispatch skill

The `dispatch` skill (`SKILL.md` beside this file) reads this file. It is not a skill of its own. The values
the skill names (`<cli>`, `<unit limit>`, `<review limit>`, `<notes dir>`, ...) are in CLAUDE.md's
"Dispatcher" table.

## Notify the maintainer

- The notifier is installed in the VM from agents-host, at `/usr/local/lib/home-server/notify/notify.sh`
  (root-owned). The skill's "Notify the maintainer" section says when to call it; never read its files or
  run it with `on`, `off`, `send` or `test`.

## Units

- One unit runs at a time, whatever `<unit limit>` allows.

## After a merge

- When the maintainer says a PR merged, first check that it did (`gh pr view <n> --json state` shows
  `MERGED`). Only then close its unit, remove its worktrees, and append its local branches, one per line, to
  `.notes/branches-to-delete.txt` in the repository root for the maintainer to delete (CLAUDE.md rule 8).

## The queue

- The dispatch queue is issue #17: it holds the order the PRDs' issues are built in.
