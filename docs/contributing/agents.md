# Working with agents

The project is built by a team of AI agents, each in its own role, running in an isolated Lima VM.
This page says who does what and how to set up the VM and open the deck.

The project is built by a team of AI agents orchestrated with
[dot-agent-deck](https://github.com/vfarcic/dot-agent-deck): an **orchestrator** that plans from PRDs
and delegates to a **tester** (writes failing tests first), a **coder**, a **reviewer**, a security
**auditor** and a **releaser** that opens and verifies pull requests. The only human gate is the
maintainer's approval and merge: `Protect main` requires a code owner's approval, and
`.github/CODEOWNERS` names only the maintainer, so no agent, App or bot can land a change alone. On a
private repository GitHub Free enforces no review: there the agents never merge (the merge commands are
denied in `.claude/settings.json` and refused by the VM's `gh`), and the maintainer merges in GitHub's web
UI. Where the project has the AI reviewer, its comments and change requests are advice the maintainer
weighs, never a substitute for their review: a GitHub Actions workflow outside the VM reviews every pull
request into `main` with `main`'s `review-change` and `security-audit` skills as a reviewer App that
comments or requests changes and never approves. Nobody pushes to an agent's branch by hand: on a public
repository a push by the maintainer could not be approved (the last push needs someone else's approval).
Ask the agents for the change instead.

The tester runs [pi](https://pi.dev) on DeepSeek V4.1 Flash; every other role runs Claude Code. Tests and
the code they check come from different model families, so one model's blind spots are less likely to
end up in both ([ADR 0002](../adr/0002-pi-with-deepseek-for-the-tester-role.md)).
The tester signs its commits with one trailer, `Co-Authored-By: pi (DeepSeek V4.1 Flash)`, without an
email address, so GitHub credits no account for it (the `ansible-tdd` skill).

**What the check refuses.** The required **Co-author trailers (base)** check refuses a pull request
whose commits carry a co-author address `.github/co-author-addresses.txt` does not list, with or without
spaces before the trailer's colon, or whose author or committer address it does not list, since a squash
merge credits every distinct author. A fork's or a new contributor's pull request therefore
fails the check until their address is on the base branch's `.github/co-author-addresses.txt`: the
address is added by a separate pull request, merged first.

**Where it runs.** The check is `.github/workflows/coauthor-trailers.yml`'s alone, and its logic is
`.github/scripts/coauthor-trailers.sh`; `ci.yml` holds no co-author job. On a public repository it runs
under `pull_request_target`, so GitHub reads the workflow from the base branch, never from the pull
request: for every pull request into main the job's steps, the script and the allow list all come from
main. The job checks out only the base commit and fetches the pull request's commits as git objects that
it never checks out or runs. A pull request that changes the workflow or the script is still checked by
main's copies, and its own change takes effect once it is merged. On a private repository, which has no
forks to guard against, it runs under `pull_request` with the workflow's `GITHUB_TOKEN`. The check's git
calls ignore the global and the system git configuration.

**Known limits** ([ADR 0005](../adr/0005-run-the-co-author-check-from-the-base-branch-under-pull-request-target.md),
residual risks):

- The required check matches only the check run's name and the GitHub Actions app, never the workflow
  file or the base branch. A pull request could add an always-passing job of the same name to its own
  `ci.yml`, an edit its diff and the maintainer's code-owner review show.
- Someone with push rights could post a passing run of that name from another branch's copy of the
  workflow, through a second pull request with the same head or a retarget (plausible, not verified).
- The job trusts the runner image and the pinned actions, as every job does.

The agents run inside a [Lima](https://lima-vm.io) VM that can see this repository's workspace (the
directory that holds only the repository and the worktrees dot-agent-deck's dispatcher creates beside it)
and nothing else on your Mac. `~/agents-host` builds the VM, holds the host-side commands (`make vm-up`,
`make deck`, the credentials) and its runbooks say how to set a project up; this repository holds none of
it. Claude Code runs on your Claude subscription, through a token from `claude setup-token`. The agents'
GitHub credential is the agents App's installation token, which a job on the Mac mints and writes into the
VM.

Details: [docs/dev-environment.md](../dev-environment.md).
