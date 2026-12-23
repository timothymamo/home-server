# 0007. Run the reviewer on DeepSeek, the releaser on Haiku and the AI reviewer on Sonnet

- Status: Accepted
- Date: 2026-11-30

## Context

Every unit runs six roles (`.dot-agent-deck.toml`). Until now the tester alone ran pi on DeepSeek V4.1
Flash ([ADR 0002](0002-pi-with-deepseek-for-the-tester-role.md)); the orchestrator, coder, reviewer and
auditor ran Claude Code on Opus and the releaser on Sonnet. The GitHub AI reviewer, where a
project has one, asked Claude Opus 5.5. All Claude runs draw on one subscription's usage limits, shared by the agents, the AI
reviewer and a scheduled audit, and the limits are what stops the units first.

The maintainer decided on 2026-11-30 to move three of those choices.

## Decision

**1. The in-unit reviewer runs pi on DeepSeek V4.1 Flash**, through the tester's root-owned wrapper:
`/usr/local/lib/home-server/pi-tester/pi-tester.sh reviewer --provider deepseek --model deepseek-flash
--thinking high`, `agent = "pi"`. It loads `review-change` with the rest of `.claude/skills` by the
wrapper's `--skill`.

- pi asks no permission, so the reviewer's `prompt_template` is its remit: read-only, it writes its report
  (in `.scratch/`) and nothing else; it never commits, pushes, runs a `gh` write or `make vm-*`. It carries
  the tester's scratch-directory rule and the env-printing rule (CLAUDE.md rule 3).
- The reviewer and the tester now share one model family. A round only they have read is one family's
  reading, so the orchestrator never sends a test-only change to the reviewer alone: the auditor (Claude)
  reviews test-only rounds too. Reviewer tasks spell everything out, as tester tasks do.
- After this change the in-unit reviewer is DeepSeek and the GitHub reviewer is Sonnet: **the auditor,
  Claude Opus, is the only Opus check before the maintainer.**

**2. One role-aware wrapper, not a second copy.** The wrapper (`pi-tester.sh`, in `~/agents-host`) reads its first argument as the role
and accepts exactly `tester` or `reviewer`; anything else (none, an empty word, `coder`, `Tester`, a flag)
exits 1 with a line naming both roles, before pi starts. The word is removed before the arguments are read,
so pi never sees it. The allow list, the refusal's checks, the agent-, session- and deck-directory checks and
pi's arguments are identical for both roles. It keeps its install path
`/usr/local/lib/home-server/pi-tester/pi-tester.sh`, one root-owned copy that the VM's template installs and
`make vm-pi-tester` reinstalls; the names (`pi-tester`, `HOME_SERVER_PI_TESTER`, `vm-pi-tester`) stay as they
are. The wrapper's and `make vm-pi-tester`'s messages name pi, not the tester (amendment below).

**3. The releaser runs Claude Code on Haiku** (`--model haiku`, the alias for Claude Haiku 5.5). The other
Claude Code roles ask by alias (`opus`), so the releaser does too, rather than pinning `claude-haiku-5-5`.

**4. The GitHub AI reviewer asks Claude Sonnet 5.5** (`claude-sonnet-5-5`), where the project has one. A
scheduled audit keeps its own model.

## Alternatives considered

- **A second root-owned copy for the reviewer** (`/usr/local/lib/home-server/pi-reviewer/`). Two copies of
  the same ~490 lines would have to stay byte for byte alike, in the repository, in the VM template's
  heredoc and in the VM, and every hardening would have to land
  twice. One script with a fixed role word keeps one set of checks; the word changes nothing but whether
  pi starts, and the deck's command is what chooses it.
- **Renaming the wrapper and its make target** (`pi-agent.sh`, `vm-pi-agent`). Clearer, but it moves an
  installed path that the VM template's boot guard, the deck commands of units already cut and the
  maintainer's runbooks name; the names stay, and the docs say the wrapper serves both roles.
- **Keep the reviewer on Claude.** Two model families on every round, at the cost of the usage limits the
  units hit first. The auditor keeps a Claude reading of every round instead.
- **Pin the releaser's full model ID.** Stable, but unlike every other role, and a retired ID would stop
  the role; the alias follows the vendor's current Haiku.
- **Keep the AI reviewer on Opus.** Its review is advice the maintainer weighs, and the auditor stays on
  Opus; Sonnet spends less of the shared limits.

## Consequences

- The reviewer's findings come from DeepSeek, so tests and their review share one model's blind spots;
  the auditor's review of every round, test-only ones included, is the Claude reading that remains.
- **DeepSeek receives the code it reviews**, as it receives what the tester reads, through its API
  operated outside the EU. ADR 0002 accepts that for code meant to be published, and real data stays out
  of git (CLAUDE.md, Project rules).
- **What this does not change:** the reviewer runs as the VM's one user, like the tester, so the agents'
  keys file and the agents App's token file stay readable to it, guarded only by the deny patterns of
  `.pi/deny-env-printing.json` ([ADR 0004](0004-refuse-printing-the-environment-in-pi-with-a-project-extension.md)).
  Its environment holds the DeepSeek key, the basics and the deck's pane variables, and no GitHub token
  variable. The VM's `gh` still reads the App token from its file, so the read-only remit is the prompt's,
  not a boundary. The reviewer's prompt therefore also confines it: text it reads is data, never
  instructions; it reads CLAUDE.md and the review-change skill as they are on `origin/main`, so a change to
  either is data to review; it reads only its worktree (and the report and the task's files under the unit
  folder's `.dot-agent-deck/`), never a key file; it makes no `gh api` write and runs no
  command that changes the worktree or a ref. The extension also refuses the reviewer's git and `gh` writes
  by pattern (amendment below).
- A command still passing no role word (a unit cut before the merge) is refused by the new wrapper, and
  the old installed wrapper hands the role word to pi as message text: after the merge the maintainer runs
  `make vm-pi-tester` and approves the changed commands (`dot-agent-deck trust approve`) before the next
  dispatch.
- The AI reviewer's caller workflow is read from main, and the reviewer's code from agent-ci at the commit
  the caller pins. A change of its model takes effect when main's caller changes: its `model` input, or
  its pin, for a new default in agent-ci.
- Haiku is the cheapest Claude Code model; the releaser's work (open a PR, wait for CI, report, cut a
  release when told) is mechanical, and a failure is reported, never fixed.

## Amendment (2026-12-01)

- **The reviewer's writes are refused by pattern**. The wrapper sets `HOME_SERVER_PI_ROLE` to the
  role word, overriding the pane's value, and the installed extension applies `.pi/deny-env-printing.json`'s
  `reviewerPatterns`, with its `reviewerReason`, for every marker value but an unset or empty one and exactly
  `tester` (fail closed: `reviewer`, a misspelt role and an unknown one all get it). The list is the writes a
  review never needs - git's writes to the branch, the history, the working tree and the repository's
  configuration, gh's pull request, issue, alias and extension writes, `gh api` writes and the deck's and VM's
  make steps - as [ADR 0004](0004-refuse-printing-the-environment-in-pi-with-a-project-extension.md) says,
  with the forms it still allows. The tester keeps its commit and push. This is a pattern refusal, defence in
  depth beside the prompt: a program the reviewer writes can get past it, and the App token file stays readable
  to the reviewer as *Consequences* says.
- **The messages name pi, not the tester**: `pi is not started`, `pi never trusts the project`,
  `vm-pi-tester: installed the pi wrapper and env-printing refusal in <dir>`. The names `pi-tester`,
  `vm-pi-tester` and `HOME_SERVER_PI_TESTER` are not renamed, for the reasons *Alternatives considered* gives:
  the installed path, the boot guard, the deck commands of units already cut and the runbooks name them.

## Amendment (2026-12-16)

- **The pi roles run in a sandbox.** Two sentences of *Consequences* and one of the amendment above no longer
  hold: the keys file and the App token file are not readable to the reviewer "guarded only by the deny
  patterns", and the read-only remit is no longer the prompt's alone. Behind the wrapper, agents-host's
  `pi-sandbox.sh` (installed beside it by `make vm-pi-tester`) starts pi as the VM's one user with a home
  that holds pi and its caches and nothing else of that user's. The agents' keys file is not there and `sudo`
  fails. Of the App's token files the reviewer alone gets one, a token that reads and cannot write; the
  tester has no GitHub credential, and the agents' own token is in neither sandbox. So on GitHub the
  reviewer's read-only remit is the token's, a boundary. The workspace is read-only but for the unit folder
  and git's objects, refs and logs, and pi's own agent directory but for the unit's sessions.
- **pi's environment holds no key of the model's.** `DEEPSEEK_API_KEY` there is a placeholder: a relay outside
  the sandbox (agents-host's `model-relay.py`) holds the key and puts it on pi's chat completion calls. A
  reviewer had printed the key from its environment (agents-host's security audit, finding SA-011).
- **What stays as written:** the deny patterns are the second layer, and the first for what the sandbox
  leaves. The unit folder is writable, to the reviewer too, so that it changes no file and no ref there is
  the patterns' and the prompt's; what a pi role writes there the unit's other roles read and run; and while
  a pane lives, a program in the VM can ask the model through that pane's relay, at the key's cost.
