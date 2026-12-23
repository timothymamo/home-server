# PRD plan-04: The secrets backend

**Status:** Draft. Blocked on the maintainer's choice in
[ADR 0012](../docs/adr/0012-choose-the-secrets-backend-sops-and-age-or-1password.md) (Proposed).
**Issue:** none yet. Opened when the maintainer accepts the plan (issue #2); the file is then renamed
`<n>-secrets-backend.md` ([prds/README.md](README.md#migration-plan)).

## Problem

From the mounts on, roles need real secrets and real host values on the host, and the repository may hold
neither in plain text. The roles so far take them as variables; nothing yet supplies those variables on the
host.

## Outcome

On the host, each `ansible-pull` run reads the secrets and the real host values from the chosen backend, in
memory, and passes them to the roles as ordinary variables; the maintainer has a documented way to add,
change and rotate one; the agents and the tests never need the backend.

## Scope

| | In scope | Out of scope |
|---|---|---|
| Option A (SOPS and age) | `community.sops` in `requirements.yml`, the vars plugin enabled in `ansible.cfg`, the variable names plan-02 and plan-03 need in `inventories/example/`, `bootstrap.sh`'s first step generating the host's age identity (post-quantum if the pinned `sops` accepts it, else X25519), printing its public key and stopping, and installing a pinned `sops`; by the maintainer, in commits of their own: `.sops.yaml` with the recipients and `inventories/home/host_vars/homeserver/secrets.sops.yaml` with the values | Encrypting the stacks' secrets (each stack's PRD names its own; the maintainer encrypts them) |
| Option B (1Password) | The `op` CLI on the host via `bootstrap.sh`, the token file `/etc/home-server/op-token` delivered to both pull services by `LoadCredential=` (never `EnvironmentFile=`), lookups in `inventories/home/` that alone read it, caching within a run | A 1Password Connect server |
| CI (Option A) | A workflow under `.github/workflows/` (a later `.github` change, in this PRD's wiring milestone) with two checks made required on `main`: every value in every `*.sops.yaml` is encrypted; a PR that changes `.sops.yaml` or a `*.sops.yaml` fails unless the maintainer opened it and signed every commit that touches one (the one exception: a web-flow merge commit by the maintainer that brings `main`'s version of each encrypted file in unchanged), checked from the base branch's copy of the workflow. The workflow file added to CODEOWNERS. The guide recommends a pre-commit hook on the maintainer's machine running the same encrypted-values check | Checks on the maintainer's machine beyond that hook |
| Both | The [Add a secret](../docs/guides/add-a-secret.md) guide made exact; the bootstrap guide's key step; `bootstrap.sh --pull` running its first run through `systemd-run` with the backend's property | Rotating the agents' own secrets ([ADR 0006](../docs/adr/0006-keep-the-host-secrets-for-one-command-and-the-1password-token-out-of-what-it-starts.md)) |

## Acceptance criteria

- [ ] Given the repository, then `make lint-core`'s gitleaks finds no secret, and no file outside the
  backend's (`*.sops.yaml`, or none with Option B) holds a value from the host.
- [ ] Given Option A, then every value in `secrets.sops.yaml` is encrypted (`sops` metadata present, no
  plain value), and `.sops.yaml` lists exactly the host's and the maintainer's age public keys.
- [ ] Given Option A, then no commit of an agent's PR touches `.sops.yaml` or a `*.sops.yaml` file, and
  CODEOWNERS names the maintainer for them.
- [ ] Given Option A, then CI has two required checks on `main`: one fails when any value in a `*.sops.yaml`
  is not encrypted, the other fails a PR that changes `.sops.yaml` or a `*.sops.yaml` unless the maintainer
  made it; a test PR from the agents' account that touches one fails, and CODEOWNERS names the maintainer
  for the workflow that runs them (the human layer).
  - The identity check MUST run from the base branch's copy, since a `pull_request` run uses the PR's own
    copy of the workflow: `pull_request_target`, no checkout of the PR's code, `permissions: contents: read,
    pull-requests: read`, no secret referenced, and every value that comes from the PR (file names, branch,
    title) passed to `run:` through `env:`, never by `${{ }}` inside `run:`.
  - It trusts only what a pusher cannot forge, never a commit's author name or email (set by whoever pushes):
    the PR's author (`pull_request.user.login`) is the maintainer, and every commit that touches an encrypted
    file is signed with `verification.verified: true` and resolving to the maintainer's account.
  - The web-flow exception is narrow. GitHub signs with web-flow every commit it creates for any user ("Update
    branch", "Resolve conflicts", the web editor, the contents API), so a web-flow signature alone proves
    nothing about who wrote the content. A web-flow commit that touches an encrypted file passes only if both
    hold: (1) its author resolves to the maintainer's account, and (2) it is a merge commit whose tree, for
    every encrypted file, equals that file's blob in one of its parents (it brings `main`'s version in
    unchanged, adding no content of its own). The alternative is to drop the exception: the maintainer rebases
    such a branch locally and signs the result.
  - The maintainer's commits that touch an encrypted file are signed (`git commit -S`, with a key registered on
    their GitHub account): the check fails an unsigned one.
  - The check lists the PR's commits through the API, which returns at most 250: a PR with more fails closed,
    never checked in part. A rename or a deletion of an encrypted file counts as touching it.
  - An option to weigh: a ruleset that lets only the maintainer create branches under one prefix, and the
    check requires encrypted-file PRs to come from that prefix.
- [ ] Given Option A, then a web-flow commit by the agents' account ("Update branch" or a conflict
  resolution on GitHub) that touches an encrypted file fails the identity check.
- [ ] Given D17's recommendation, then the ruleset's only bypass is the maintainer's account in the mode "for
  pull requests only", and the guide has the maintainer merge an encrypted-value PR on GitHub only once its
  checks pass.
- [ ] Given Option B, then both pull services have `LoadCredential=op-token:/etc/home-server/op-token` and no
  `EnvironmentFile=` or `Environment=` holding the token; the inventory references items only by `op://`
  reference, each one named in a PRD; and the `pull` scenario shows `/etc/home-server` root-owned, mode
  `0700`, and `/etc/home-server/op-token` root-owned, mode `0400`, when present.
- [ ] Given the `site` scenario, then it still converges with plain made-up values and no backend.
- [ ] Given `bootstrap.sh`, then the key file it writes is mode `0400`, owner root, written under
  `umask 077`; the script reads a pasted key with `read -rs` and never echoes it; with a newly generated age
  identity it prints the public key and stops before any `ansible-pull`, and `--pull` runs the first one
  through `systemd-run --wait --pipe --collect` with `-p Environment=SOPS_AGE_KEY_FILE=/etc/home-server/age.key`
  (Option A) or `-p LoadCredential=op-token:/etc/home-server/op-token` (Option B), under the pull services'
  lock; the token never enters the script's own environment or a command line.
- [ ] Given Option A, then the plan notes which `sops` release is pinned and whether it accepts age's
  post-quantum recipients, and the identity type follows from it.
- [ ] The maintainer's apply: an `ansible-pull` run on the host sets the admin user's password hash from the
  backend, and `journalctl -u home-server-pull` shows no secret value.

## Milestones

1. [ ] The maintainer accepts ADR 0012 with one option (status Accepted), and decides D2 (ADR 0015) and D17.
2. [ ] The backend's wiring: configuration, the variable names in `inventories/example/`, bootstrap step,
   guide (an agent's PR); with Option A, the CI workflow under `.github/workflows/` with its two checks
   (encrypted values, and the author of changes to encrypted files), the workflow file added to CODEOWNERS;
   the maintainer then makes both checks required on `main`.
3. [ ] The plan-02 and plan-03 values put in the backend: `.sops.yaml` and the encrypted files, or the vault
   (the maintainer, in commits of their own).

## Decisions and open questions

- D1, D2 ([ADR 0015](../docs/adr/0015-keep-the-real-host-values-with-the-secrets.md)) and D17 (how the
  maintainer's own commits reach `main`: recommended, a bypass "for pull requests only", so CI runs and the
  merge commit is web-flow-signed for D5) of the [design](../docs/design.md#decisions-for-the-maintainer).
- `LoadCredential=` keeps the token out of environments and accidental dumps, not out of reach of a task
  running as root; review of what reaches `main` remains the control.
- The maintainer alone creates the key, edits `.sops.yaml` and the encrypted files, or fills the vault, in
  commits of their own (CLAUDE.md, Project rules). An agent's PR names each variable in `inventories/example/`
  with a made-up value and in its PRD; it cannot add a placeholder to an encrypted file, since that needs the
  data key.
- The bootstrap has two steps with SOPS: a new host's identity is registered in `.sops.yaml` (the maintainer's
  merge) between `bootstrap.sh` and `bootstrap.sh --pull`; a reinstall pastes the backed-up identity, already a
  recipient.
- SSH public keys stay in plain text, without comments, unless D2 decides otherwise (plan-02); the password
  hash is encrypted.
- Option A adds `sops` to the host and the maintainer's machine; testing the vars plugin in molecule would add
  `sops` and `age` to the VM (CLAUDE.md, rule 11: the maintainer adds them) and is optional.
