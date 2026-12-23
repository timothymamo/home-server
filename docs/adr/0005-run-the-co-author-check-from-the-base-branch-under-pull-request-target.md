# 0005. Run the co-author check from the base branch's workflow under pull_request_target

- Status: Accepted
- Date: 2026-11-27

## Context

The co-author check refuses a pull request whose commits carry a co-author address, an author address or a
committer address that `.github/co-author-addresses.txt` does not list, since a squash merge credits every
distinct author, and GitHub credits the account an address belongs to with every commit whose trailer names
it. A trailer with no address at all, such as the tester's `Co-Authored-By: pi (DeepSeek V4.1 Flash)`, names
nobody's account and passes.

A check that runs on `pull_request` takes its steps from the pull request's own workflow file. A pull request
can rewrite the job (run its own copy of the check, drop the range, `exit 0`) in the same diff it is checked
on, and the check passes. Only the maintainer's code-owner review stands in the way. The check should not
depend on that review.

## Decision

**The co-author check is a workflow of its own, `.github/workflows/coauthor-trailers.yml`, whose one step
runs `.github/scripts/coauthor-trailers.sh`. On a public repository it is triggered by
`pull_request_target`. GitHub reads that trigger's workflow from the base branch, never from the pull
request, so for every pull request into `main` the job definition, the script that runs and the allow list
all come from `main`. The job checks out only the base commit, fetches the pull request's commits as git
objects that it never checks out or runs, holds a read-only token and uses no secret.** Its job name is
`Co-author trailers (base)`, and the maintainer makes it a required check pinned to GitHub Actions.

### The script

`.github/scripts/coauthor-trailers.sh <base>..<head>` reads the commits of a plain two-dot range (no white
space, no third dot, no side empty or starting with a dash), and fails on:

- an author or committer address the allow list does not hold (an empty address passes: it credits no
  account);
- a co-author trailer, a line whose trimmed form starts with `Co-Authored-By` in any letter case, then
  optional spaces or tabs, then a colon, that holds an `@` and does not end in exactly one `<address>` with
  no `@` or angle bracket outside it, or whose address the allow list does not hold;
- an allow list it cannot read at the range's base commit, a line of it that is not one address, an
  address listed twice, or a range that holds no commit: it fails closed, never passing a check that read
  nothing.

Addresses are compared in any letter case. Every git call runs with `--no-replace-objects`,
`GIT_CONFIG_GLOBAL=/dev/null` and `GIT_CONFIG_NOSYSTEM=1`, so no replace ref, global or system configuration
changes the commits, the list or the messages it reads. The allow list is read from the range's base commit
with `git show`, never from the working tree.

### The workflow

- **Trigger.** `pull_request_target` with the `types:` `[opened, synchronize, reopened, edited]` and no
  `branches:`, `branches-ignore:`, `paths:` or `paths-ignore:`: a required check that never reports blocks
  its pull request for good. A push moves the head (`synchronize`), and retargeting the base branch is an
  `edited` event, so a pull request that passed into another branch and is then retargeted to `main` is
  checked again by `main`'s copy.
- **One commit for everything that is trusted.** Under `pull_request_target`, `github.sha` is the tip of
  the base branch, the commit GitHub read the workflow from. The checkout takes it (no `ref:`), so the
  script that runs and the allow list it reads (from the range's base) come from that one commit.
- **The range is `github.sha..head.sha`.** Those are the pull request's commits that the base branch's
  tip does not hold, the commits a merge would add. The check needs the full head SHA, which only the
  fetch brings, and the whole history (`fetch-depth: 0`) for the merge base. A range the run cannot find,
  for example after a force-push while it ran, fails the check closed, and the push's own run reports.
- **The pull request's code never runs.** Its commits are fetched as objects
  (`refs/pull/<n>/head`, the number checked to be a number first) and read only through `git log`. No step
  checks them out, switches to them, adds a worktree of them or builds them.
- **No `${{ }}` inside `run:`**: every event value reaches the shell through `env:`.
  `persist-credentials: false`.
- **Token and secrets.** Workflow-level `permissions: contents: read`, no `secrets.` anywhere in the file,
  no `environment:`. The repository is public, so the fetch needs no credential.
- **No cache.** Under `pull_request_target` a cache entry is saved in the base branch's scope, which every
  later run would restore.

### On a private repository

A private repository has no forks to guard against, and on GitHub Free no ruleset to require the check, so
the variant runs under `pull_request`, checks out the pull request's base commit
(`github.event.pull_request.base.sha`) and fetches the head with the workflow's `GITHUB_TOKEN`, passed to git
for that one fetch through the environment and never written to `.git/config`. It runs the same script on
`base.sha..head.sha`. Its steps come from the pull request, so it is an aid to the maintainer's review, not
a gate.

### Maintainer steps (public repository)

1. **Require it.** Edit `Protect main` → Require status checks to pass → add **`Co-author trailers
   (base)`** with **GitHub Actions** as its expected source, and save. Do it after the check's first run
   on a pull request: that run makes the name one GitHub offers in the ruleset's check list, and requiring a
   name that has never reported risks a typo that blocks every pull request. Check it:

   ```bash
   id=$(gh api repos/timothymamo/home-server/rulesets --jq '.[] | select(.name=="Protect main") | .id')
   gh api "repos/timothymamo/home-server/rulesets/$id" \
     --jq '.rules[] | select(.type == "required_status_checks") | .parameters.required_status_checks[]
           | select(.context == "Co-author trailers (base)") | tojson'
   # PASS: {"context":"Co-author trailers (base)","integration_id":15368}
   # FAIL: no row, no integration_id, or another one
   ```

2. **Before every merge,** check that the passing `Co-author trailers (base)` came from
   `main`'s workflow (the residual risk below: the required check matches the name and the app only).
   With `<head sha>` the pull request's head commit and `<n>` its number. The query lists every run of the name
   (`filter=all`; the default, `latest`, hides earlier ones) on every page (`--paginate`; a page holds
   30). `cancelled` rows are legitimate: `cancel-in-progress` cancels a run when a push or a title edit
   (`edited`) starts the next one.

   ```bash
   gh api --paginate 'repos/timothymamo/home-server/commits/<head sha>/check-runs?check_name=Co-author%20trailers%20(base)&filter=all' \
     --jq '.check_runs[] | [.id,.app.id,.status,.conclusion,.completed_at,.details_url] | @tsv'
   # PASS: at least one row is success, every row is success or cancelled, every row's app is 15368
   # FAIL: no success row, any other conclusion (failure, skipped, neutral, ...), a row not yet
   #       completed, or another app id
   # for each row, cancelled ones included, <run id> from its details_url (the number after /runs/):
   gh api repos/timothymamo/home-server/actions/runs/<run id> \
     --jq '[.event,.path,.head_sha,[.pull_requests[].base.ref]]'
   # PASS: ["pull_request_target",".github/workflows/coauthor-trailers.yml","<head sha>",["main"]]
   #       the last list is the pull requests open with that head now, not the base the run had: it
   #       is [] for a fork's pull request, or one that is closed or merged, or whose head branch is
   #       gone; the lists below are then the deciding lines
   # FAIL: another event, path or head SHA, or any base other than main
   gh pr list --search <head sha> --state all --json number,baseRefName
   gh api --paginate repos/timothymamo/home-server/commits/<head sha>/pulls --jq '.[]|[.number,.base.ref]|@tsv'
   # PASS: every pull request in both lists has base main. Only the first catches a closed,
   #       unmerged side pull request into another branch (the pulls endpoint finds open and merged
   #       ones only); the second is not search, which is eventually consistent and can miss a new
   #       pull request
   # FAIL: any base other than main in either list, for example a second pull request with that head
   #       into another branch
   gh api --paginate repos/timothymamo/home-server/issues/<n>/timeline --jq '.[]|select(.event=="base_ref_changed")'
   # PASS: no output (GitHub's own record: the pull request was never retargeted)
   # FAIL: any row. Then treat every check run on the head as suspect: a new head commit must be
   #       pushed and this step rerun on it
   ```

   The timeline line catches a retarget that the lines above cannot: retarget pull request `<n>` to a
   branch `x` whose `coauthor-trailers.yml` runs `exit 0` (its `edited` run posts a success row),
   retarget it back to `main`, then re-run `x`'s run so that `cancel-in-progress` cancels `main`'s run.
   The rows are then success and cancelled, every run's `pull_requests` lists `main` (the base now),
   and no other pull request has the head.

## Alternatives considered

1. **A ruleset "required workflow" pinned to `main`.** GitHub's "Require workflows to pass before
   merging" rule pins a workflow file at a ref, and the rule, not the pull request, decides which file
   runs. That would close the same gap and also the name-spoofing risk below. It is an
   organization-ruleset rule, and a repository owned by a user account cannot use it. If the repository
   ever moves into an organization, this ADR is worth revisiting.
2. **A `pull_request_target` job: chosen.** It needs no change to the owner. Reading the commits through
   the REST API (`pulls/{n}/commits`), instead of fetching them as objects, was weighed too and lost: it
   would need a token with pull request read and a second reading of messages and identities next to the
   git one. The commits endpoint also stops at 250 commits.
3. **Keep the job in `ci.yml` and document the gap.** It leaves a required check that the change under
   review can turn off, held only by the code-owner review that the check exists to support.

## Consequences

- A pull request into `main` that edits `coauthor-trailers.yml`, the script or the allow list is still
  checked by `main`'s copies. Its own change counts from the next pull request after the merge.
- A re-run of a `pull_request_target` run replays the original event, with the same `github.sha` and
  head, so it only repeats a flaky failure. A run against `main`'s newer tip needs a new event (a push,
  **Update branch**, a title edit, or a close and reopen).
- Each event runs `main`'s current tip, not the tip at the pull request's creation, so a check fixed on
  `main` applies to every open pull request at its next event.

Residual risks:

- **The required check pins the integration, not the workflow.** Any GitHub Actions workflow can report
  a job named `Co-author trailers (base)` from the same integration (15368). A pull request could add a
  `pull_request` job of that name to its own `ci.yml` that always passes. Its run would then sit beside
  the real one on the head commit, and GitHub would weigh the two check runs of one name in a way this
  repository does not control. The agents App can edit workflows, so
  this is not ruled out by permissions. What bounds it: the change is a workflow edit in the pull
  request's own diff, which the maintainer's code-owner review sees, and the AI reviewer, where the
  project has one, reads the diff. Only an organization-ruleset required workflow
  (alternative 1) removes it.
- **A passing run from another base branch (PLAUSIBLE, not verified).** The required check matches only
  the check run's name and the GitHub Actions app (15368), never the workflow file or the base ref.
  Someone with push rights (the agents App has contents and workflows write) can push a branch `x` whose
  own `coauthor-trailers.yml` keeps the job name `Co-author trailers (base)` but runs `exit 0`, then open
  a second pull request with the same head and base `x`, or retarget one to `x`. That run, from `x`'s
  copy, posts a passing check run of the same name on the same head SHA, and the pull request into `main`
  shows no workflow change in its own diff. Separately, a re-run of an old `main` run replays that run's
  `github.sha`, so it checks against that commit's older allow list and check (bounded: only a copy
  `main` once held). What bounds it
  today is the maintainer's pre-merge check (Maintainer steps, step 2), which looks at every check run of
  the name on the head commit, its event, the base of every pull request with that head, and the pull
  request's own retargets. A run's `pull_requests` cannot show the base a run had: it lists only the pull
  requests open with that head when it is read. So a retarget leaves no trace there: retarget the pull
  request to `x` (its `edited` run from `x`'s copy posts a success row), retarget it back to `main`, and
  re-run `x`'s run, which makes `cancel-in-progress` cancel `main`'s run. The rows are then success and
  cancelled, and every other line of step 2 passes; only the timeline's `base_ref_changed` events,
  GitHub's own record, show it, and then a new head commit must be pushed and checked again. The
  longer-term fixes are an organization required workflow (alternative 1), or a ruleset that refuses
  changes to `.github/workflows/**` on every branch but `main`.
- **A pull request into another branch runs that branch's copy** of the workflow, which could differ, or
  be missing. The required check matters only on `main`: when the pull request is retargeted to `main`,
  an `edited` run of `main`'s copy decides, and when that branch merges into `main`, the merging pull
  request's commits are checked again by `main`'s copy.
- **The repository's own `.git/config` is not isolated.** Under this workflow it is the
  config that `actions/checkout` writes on the runner for the base commit, not one the pull request
  controls.
- **Trust in the runner and the actions.** The job trusts the GitHub-hosted runner image, its git and
  bash, and the pinned `actions/checkout`, as every other job does.
