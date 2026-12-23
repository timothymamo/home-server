# 0004. Refuse printing the environment in pi with a project extension, and in Claude Code with deny rules

- Status: Accepted. Carried over from shift2eu, whose
  [ADR 0044](https://github.com/timothymamo/shift2eu/blob/b0e66e5cf15844f4bcbb5effd93599592f2b915d/docs/adr/0044-refuse-printing-the-environment-in-pi-with-a-project-extension.md)
  holds the history: the incident, every amendment and audit round, and the table of every form still open.
  This record is the decision as it stands. The test rows that pin the lists there
  (`test/architecture/pienvdeny_test.go`, `pienvdenyreviewer_test.go`, `claudesettings_test.go`) are the
  project's where it carried them over; a generated project starts without them. The wrapper
  (`pi-tester.sh`) and the VM's template that installs it are agents-host's (`host/scripts/`, `lima/`)
- Date: 2026-12-06

## Context

The agents' API keys and tokens are in their environment and in `~/.config/dot-agent-deck/daemon.env`
(CLAUDE.md rule 3). In shift2eu the tester (pi on DeepSeek, [ADR 0002](0002-pi-with-deepseek-for-the-tester-role.md))
once ran `env | grep` while looking for its scratch directory and printed its key in its pane; the key had to be
rotated. Only words held the rule then.

pi has no setting that refuses a command, but an extension's `tool_call` handler sees every tool call before it
runs and can block it. Claude Code has `permissions.deny`. The reviewer also runs pi on DeepSeek
([ADR 0007](0007-run-the-reviewer-on-deepseek-the-releaser-on-haiku-and-the-ai-reviewer-on-sonnet.md)), and a
review never needs to write.

## Decision

Hold rule 3 with a second layer in both agents, beside the words in CLAUDE.md, and start pi so that a branch
cannot weaken that layer.

- **pi: an extension and pattern lists.** `.pi/extensions/deny-env-printing.ts` hooks `tool_call`. It refuses:
  - a bash command that matches a pattern of `.pi/deny-env-printing.json`'s `patterns`: the printers (`env`
    and `printenv` with no command after them, bare `set`, `export`, `declare`, `typeset`, `compgen -v`, BSD
    `ps e`, `make -p`), behind the redirects, assignments, keywords and wrappers that still run them (`sudo`,
    `timeout`, `bash -c`, ...); `/proc` paths and `.../environ`; `daemon.env` and the deck's key directory in
    every spelling bash reads the same; the expansion of a key by name (`$..._KEY`, `${..._TOKEN}`, `${!`);
    the interpreters' environment readers (`os.environ`, `process.env`, `ENVIRON`, `%ENV`, ...); `gh`'s token
    printers and the git and gh credential helpers; `jq`'s `env` and `$ENV`;
  - for the reviewer also every pattern of `reviewerPatterns`, with `reviewerReason`: git's writes to the
    branch, the history, the working tree, `.git` and the configuration, gh's pull request, issue, alias,
    extension, config and auth writes, `gh api` writes, and the deck's and the VM's make steps;
  - a read, grep, find, ls, edit or write whose path resolves (as pi itself resolves it: `@`, `file://`, `~`,
    `..`, pi's Unicode spaces) to `/proc`, the deck's key directory or `~/.config/home-server` (the agents App's
    token folder), or below one; a grep or find rooted at an ancestor of one (`~`, `~/.config`, `/`), which
    would walk into it;
  - a bash command over 32 KB, unread, pointing at the write tool.
- **The role comes from the wrapper and fails closed.** The extension applies `patterns` alone only when
  `HOME_SERVER_PI_ROLE` is unset, empty or exactly `tester`; any other value gets the reviewer's list too.
- **The patterns are linear and portable.** They use only the syntax Go's RE2 and JavaScript share, so a Go
  table tests what pi runs. Every group repeat and every scan of the rest of a line is bounded (`{0,8}`,
  `{0,512}`), a segment past a bound is refused whole, and a cost test runs both lists in Node over 32 KB
  commands, measuring CPU time relative to a reference match so a loaded runner does not fail it.
- **The extension fails closed after load.** A list that cannot be read or parsed, or a pattern that does not
  compile, refuses every bash command and says why; a handler that throws blocks its call. Its top level does
  nothing that can throw, since pi carries on without an extension that fails to load.
- **Claude Code: deny rules.** `.claude/settings.json`'s `permissions.deny` refuses `env` and `env *`,
  `/usr/bin/env*`, `printenv`, bare `set`, `export`, `declare` and `typeset` and each followed by a redirect,
  `export -p*`, `declare`/`typeset` `-p*`/`-x*`, `compgen -v*`/`-e*`/`-A*`, `*/proc/*/environ*`, `make -p*`,
  `ps e*`, `*daemon.env*`, `*.config/dot-agent-deck*`, `*$*API_KEY*`, `*$*TOKEN*`, the token printers and the
  credential helpers, and reading `/proc` and the deck's directory (`Read(//proc/**)`,
  `Read(~/.config/dot-agent-deck/**)`; `//` is Claude Code's absolute path). A prefix rule cannot tell
  `env VAR=value cmd` from `env | grep`, so the Claude Code roles refuse `env` with arguments altogether. The
  project settings load for every role; `--settings .claude/worker-settings.json` adds a layer.
- **pi starts through one installed wrapper.** The deck starts the tester and the reviewer as
  `/usr/local/lib/home-server/pi-tester/pi-tester.sh <role> ...`, a root-owned copy that the VM's template installs
  beside root-owned copies of the extension and the list; `make vm-pi-tester` in the host folder (or a VM
  rebuild) updates them, the maintainer's step only. The unit folder's `.pi/` files are never used for the
  checks or for `--extension`. The wrapper:
  - takes the role word first, `tester` or `reviewer`, and exits 1 on any other or none;
  - refuses a `PATH` with an empty or relative entry before it looks anything up;
  - fails closed before pi starts: the installed extension must be a non-empty file, the list a JSON object
    whose `patterns` and `reviewerPatterns` are non-empty arrays of strings with a `reviewerReason`, and node
    must import the extension (default export a function) and compile every pattern;
  - runs pi under `env -i` with an allow list: the role's model key, the basics (`HOME`, `PATH`, the locale,
    `TMPDIR`, `XDG_*`, ...) and the deck's pane variables; no GitHub token, no other agent's key, no `OTEL_*`;
  - sets `HOME_SERVER_PI_TESTER=1`, which the VM's login profile reads to leave `daemon.env` unsourced, so
    `bash -l` does not bring the keys back; `HOME_SERVER_PI_ROLE=<role>`; and `PI_OFFLINE=1`, as literals no
    pane variable can override;
  - starts pi with `--no-approve --no-extensions`, so pi applies no trust-gated project setting and discovers
    no extension, and passes only the installed refusal and the deck's own extension by `--extension` and the
    skills by `--skill`; it drops `--approve`/`-a`, `--session-dir` and `--agent-dir` with one line each,
    pins the session directory to pi's own default, and checks the agent directory and the deck's extension
    before it starts.
- **The tester's prompt** names its scratch directory, `.scratch/` in its worktree (git-ignored), and repeats
  rule 3 in one line.

## Alternatives considered

- **Words only.** What failed in shift2eu.
- **A global pi extension in the VM, outside git.** It would not be reviewed with the change that needs it or
  tested by `make check`. The installed copy is the project's file, reviewed in the project and installed by
  the maintainer.
- **Run the unit folder's wrapper and extension.** That folder is the agents' to write: a branch could weaken
  the refusal before pi starts on it.
- **Parse the command line in the extension.** A shell parser would tell more forms apart, but it is code the
  Go tables could not run; pattern data both sides read is testable.
- **A deny list of variables instead of the allow list.** It keeps out only the names it knows.

## Consequences

- A role that prints the environment, reads the key files or, as the reviewer, writes, is refused before the
  command runs, and told why.
- **A second layer, not a boundary.** Patterns cannot parse a shell. Still open: a program the agent writes
  and runs (a script, a test that logs the environment, a git setting that names a program); a tool other than
  bash and the named file tools (none other is active; enabling one reopens this decision); a printer or
  wrapper the list does not name (`find -exec env`, `script -q -c env /dev/null`); a word split by quotes or
  built by brace expansion or ANSI-C quoting; a prefix longer than a bound; a command assembled from a
  variable's value; a credential file read by a plain reader (`cat ~/.config/gh/hosts.yml`); for the reviewer,
  plain shell writes (a redirect, `sed -i`, `cp`) and `git fetch`. shift2eu's ADR 0044 tables every open
  form with its reason. The Lima VM stays the boundary (ADR 0002).
- **Claude Code's matcher cannot be checked offline** for a redirect in front of the command word
  (`2>&1 env`) or an option before a subcommand (`git -c x credential fill`); pi's patterns refuse both.
- **Both roles run as the VM's one user, in a sandbox** (agents-host's `pi-sandbox.sh`, behind the wrapper;
  as of 2026-12-16). `daemon.env` and the agents' App token file are not in it and `sudo` fails there; the
  reviewer has a token that reads and cannot write, the tester none; and the model's key is with a relay
  outside, with a placeholder in `DEEPSEEK_API_KEY`. So the patterns no longer guard those files alone: they
  are the second layer for them, and the first for what the sandbox leaves (the pane's variables, pi's own
  `auth.json`, the reviewer's writes in its unit folder).
- **Known false refusals,** each to be written differently: a quoted argument holding a printer word or a
  refused command (`git commit -m "env"`; use `git commit -F`, `--body-file`); a command that only names
  `daemon.env`, `process.env`, `environ`, `ENV` or a `/proc` path, such as a `grep` for them (use the file
  tools); `declare -x FOO=bar`; `make` with a quoted value holding `-p`; for the reviewer, `git tag` and
  `git stash` in every form and a bash search for a refused command string; a bash command over 32 KB.
  Since shift2eu's issue #1032 (2026-12-16), which narrowed three patterns that had refused commands that
  only read (a `go test -run '^(A|B)$' -v`, an `awk` program with `(...)>110` in it, an `rg` for the names
  of two `make` targets): a `coproc` or function name of more than 512 characters, and a line continued
  with a backslash over more than 512 characters, whatever follows.
- **Load failure fails open in pi,** but the wrapper's node check refuses to start pi when the installed
  extension does not load. The extension keeps to TypeScript that needs no transform (no `enum`, `namespace`
  or parameter properties).
- **A pattern Go accepts but JavaScript does not** would refuse nothing in pi and pass every Go test; a reviewer
  holds the patterns to the common syntax.
- **pi executes the project's `.pi/` code** through the installed copy, so a change to `.pi/` or to the
  wrapper is reviewed and audited like any code, and reaches the panes only after the maintainer runs
  `make vm-pi-tester`.
