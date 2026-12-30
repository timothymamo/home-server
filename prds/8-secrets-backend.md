# PRD #8: The secrets backend

**Status:** Draft
**Issue:** [#8](https://github.com/timothymamo/home-server/issues/8)

## Problem

From the mounts on, roles need real secrets and real host values on the host, and the repository may hold
neither in plain text. The roles so far take them as variables; nothing yet supplies those variables on the
host.

## Outcome

On the host, each `ansible-pull` run decrypts the secrets and the real host values from the repository's
`*.sops.yaml` files with the host's age identity, in memory, and passes them to the roles as ordinary variables; the maintainer has a documented way to add,
change and rotate one; the agents and the tests never need the backend.

## Scope

| | In scope | Out of scope |
|---|---|---|
| SOPS and age | `community.sops` in `requirements.yml`, the vars plugin enabled in `ansible.cfg`, the variable names of the roles built before it (#5 and #6; the admin password hash is the first secret) in `inventories/example/`, since #7 and every later PRD name their own; `bootstrap.sh`'s key step: it uses `/etc/home-server/age.key` when the maintainer has copied it there, streamed over `ssh` (a reinstall, [install guide](../docs/guides/install-debian.md#9-copy-the-age-identity)), checking owner root and mode `0400` and never overwriting it, or else generates the host's age identity (post-quantum if the pinned `sops` accepts it, else X25519), prints its public key and stops; installing `age` and a pinned `sops`; CLAUDE.md's "Never commit real data" rule reworded for encrypted values ([ADR 0015](../docs/adr/0015-keep-the-real-host-values-with-the-secrets.md)); by the maintainer, in commits of their own: `.sops.yaml` with the recipients and `inventories/home/host_vars/homeserver/secrets.sops.yaml` with the values | Encrypting the stacks' secrets (each stack's PRD names its own; the maintainer encrypts them); 1Password (rejected in ADR 0012) |
| CI | A workflow under `.github/workflows/` (a later `.github` change, in this PRD's wiring milestone) with two checks made required on `main`: every value in every `*.sops.yaml` is encrypted; a PR that changes `.sops.yaml` or a `*.sops.yaml` fails unless the maintainer opened it and signed every commit that adds encrypted content of its own (a clean merge of `main`, which brings `main`'s version of each encrypted file in unchanged, adds none) and every other commit that changes an encrypted file, but for a clean merge (the base tip's version, a forward merge of `main`, or one side's version unchanged), checked from the base branch's copy of the workflow. The workflow file added to CODEOWNERS. The guide recommends a pre-commit hook on the maintainer's machine running the same encrypted-values check | Checks on the maintainer's machine beyond that hook |
| Guides and bootstrap | The [Add a secret](../docs/guides/add-a-secret.md) guide made exact; the bootstrap guide's key step, including the copy of a new identity in 1Password (A6); `bootstrap.sh --pull` running its first run through `systemd-run` with `SOPS_AGE_KEY_FILE` | Rotating the agents' own secrets ([ADR 0006](../docs/adr/0006-keep-the-host-secrets-for-one-command-and-the-1password-token-out-of-what-it-starts.md)) |

## Acceptance criteria

- [x] Given the repository, then `make lint-core`'s gitleaks finds no secret, and no file outside the
  backend's (`*.sops.yaml`) holds a value from the host.
- [ ] Then every value in `secrets.sops.yaml` is encrypted (`sops` metadata present, no
  plain value), and `.sops.yaml` lists exactly the host's and the maintainer's age public keys.
- [x] Then no commit of an agent's PR introduces content to `.sops.yaml` or a `*.sops.yaml` file, and
  CODEOWNERS names the maintainer for them.
- [x] Then CI has two required checks on `main`: one fails when any value in a `*.sops.yaml`
  is not encrypted, the other fails a PR that changes `.sops.yaml` or a `*.sops.yaml` unless the maintainer
  made it; a test PR from the agents' account that introduces content to one fails, and CODEOWNERS names the maintainer
  for the workflow that runs them (the human layer).
  - The identity check MUST run from the base branch's copy, since a `pull_request` run uses the PR's own
    copy of the workflow: `pull_request_target`, no checkout of the PR's code, `permissions: contents: read,
    pull-requests: read`, no secret referenced, and every value that comes from the PR (file names, branch,
    title) passed to `run:` through `env:`, never by `${{ }}` inside `run:`.
  - It trusts only what a pusher cannot forge, never a commit's author name or email (set by whoever pushes):
    the PR's author (`pull_request.user.login`) is the maintainer, and every commit that introduces encrypted
    content is signed with `verification.verified: true` and resolving to the maintainer's account.
  - A PR touches an encrypted file when its file list (the net diff against `main`) names one, or when any of
    its commits introduces encrypted content: a path whose blob differs from that path's blob in every parent
    (a root commit: any path; a commit of one parent: any change). A merge that takes each encrypted file
    unchanged from one of its parents (a clean merge of `main`, local or GitHub's "Update branch", whoever made
    it) introduces nothing. A rollback merge, which brings an older version in from one parent, introduces
    nothing either: the rule for the commits that change an encrypted path, below, is what stops it, and the
    net diff makes the PR count as touching one. GitHub's file list compares with
    one common ancestor only, so the check also computes the net diff from git: a path counts when the head's
    blob differs from the base tip's and from at least one `git merge-base --all` result, which a criss-cross
    history cannot hide (#52, item 1). On a PR that touches an encrypted file, every commit that changes an
    encrypted path must be the maintainer's (author and committer) and verified, but for a clean merge: one
    whose each changed encrypted file has the base tip's blob, or comes unchanged from one of its two parents
    while the other holds every merge base's blob of the file (left it unchanged): the parent taken is either
    in the base's history (a forward merge of `main`) or one of the PR's listed commits (its own side, checked
    in turn; any other parent fails the check closed). So another writer's rollback on the maintainer's
    own PR fails (#52, item 2), and so does a merge that replays a value a later commit of the PR superseded
    (the side holding the later value changed the file too, so the merge is not clean), which a check of the
    commits that introduce content alone let through (round-1 audit, B1). A merge of `main` ("Update branch")
    stays clean after `main` changes one of its encrypted files (a forward merge of the base, round-2 review):
    it takes a version `main` itself held over a side that had not changed the file, so it brings no value
    to `main`, and merging the head into `main` keeps `main`'s later version. The cost: a merge that changes
    a file both sides changed (a conflict resolved, or two edits git combines without a conflict, such as
    disjoint edits to `.sops.yaml` or a comment in a `*.sops.yaml`) must be the maintainer's own signed
    commit. What remains: a verified commit
    of the maintainer's counts as theirs wherever it came from, so an old one merged in from outside `main`
    (another branch, a fork) still passes.
  - GitHub signs with web-flow every commit it creates for any user ("Update branch", "Resolve conflicts", the
    web editor, the contents API), so a web-flow signature proves nothing about who wrote the content, and a
    web-flow commit's `author.login` is only the account GitHub maps the commit's author e-mail to, which a
    pusher sets: advisory. A web-flow commit that introduces encrypted content fails, whoever its author: the
    maintainer makes such a commit locally and signs it.
  - The maintainer's commits that touch an encrypted file are signed (`git commit -S`, with a key registered on
    their GitHub account): the check fails an unsigned one.
  - The check lists the PR's commits through the API, which returns at most 250: a PR with more fails closed,
    never checked in part. A rename or a deletion of an encrypted file counts as touching it.
  - An option weighed (#52, item 11): a ruleset that lets only the maintainer create branches under one
    prefix, and the check requires encrypted-file PRs to come from that prefix. **Not adopted** (2026-12-26):
    the criss-cross and rollback checks (#52, items 1 and 2) close the rollback paths it would guard; the
    check already trusts only the PR's author and GitHub-verified signatures resolving to the maintainer, which
    a branch name adds nothing to; and a prefix rule would be a second place (the ruleset and the script) to
    keep in step. The maintainer can still create it later; creating a ruleset is the maintainer's alone.
  - A lint against overriding a decrypted value (#52, item 12): `dev/secret-vars.sh`, run by `make lint-core`,
    refuses a key whose name holds password, passwd, secret, token, private_key or api_key (any case) in
    `roles/*/vars/`, a playbook (play `vars:` or `set_fact`) and every inventory but `example` outside its
    `*.sops.yaml`; role defaults, `inventories/example/`, `molecule/` and the encrypted files may name one.
    A `set_fact` or `include_vars` in a role's tasks, and real-data names that are not secret-named (a domain,
    an address), stay with review.
  - Its forms widened (#59, item 1): it also reads a flow mapping's keys (`vars: {x_password: ...}`), a
    `name=value` pair (`set_fact: x_token=...`) and INI inventories (`*.ini` and files without an extension:
    `[all:vars]` lines and `host1 x_token=...`), and the names passphrase, apikey and `pass` as a whole part
    of the name (`db_pass`), and, once `roles/compose_stacks` renamed its non-secret checks to
    `compose_stacks_mounted_file_*` (#11), `credential`. Its failures print a file's path with every unusual byte as `?`
    (#59, item 7). **Stay with review:** a `vars_files` or `include_vars` that names a file outside the linted
    folders (the file it names is linted only where it lies), and a symlink (find lists only regular files,
    so a linked file is read where its target lies, if there).
  - The identity check after `main` moved (#59, items 9 and 10): a merge that takes an encrypted file from a
    parent neither in the base's history nor among the PR's listed commits (a branch merged in that has since
    landed on `main`, when an old run is re-run) is no longer a failure but a merge that is not clean, so it
    must be the maintainer's verified commit. An accepted run prints the SHA of each commit it accepted, and
    the guide asks the maintainer to compare the PR's commits with those they pushed before merging: a
    verified commit of theirs merged in from outside `main` still passes, the risk that remains.
  - [x] The two scripts' rules, as far as tests without GitHub prove them: `make scripts-test` (part of
    `make check`, so CI runs it) runs `.github/scripts/tests/sops-encrypted-values-test.sh` and
    `sops-identity-test.sh` on scratch repositories, the identity test with a fake `gh` that applies the
    script's own `--jq`. The required checks on `main` and the test PR from the agents' account stay the
    maintainer's, and so does this criterion's box.
- [x] Then a web-flow commit by the agents' account that introduces encrypted content (a conflict resolution
  on GitHub, or any commit that adds content of its own) fails the identity check, while a clean "Update
  branch", which brings `main`'s blob in unchanged, passes, and keeps passing after `main` changes that file
  again. Why not the stricter rule: the project merges `origin/main` into a PR's branch and never rebases or
  rewrites it, so failing every commit that changes an encrypted file, or every merge of `main` that no
  longer matches its tip, would block every PR open when a secret changes on `main`, for good. The script tests
  (`.github/scripts/tests/sops-identity-test.sh`, `make scripts-test`) prove the clean merge, local and
  web-flow, and a local merge that adds content, and a web-flow commit that adds content fails whoever GitHub
  maps its author to (the agents' account and the maintainer's: `agent-web-flow-introduces`,
  `maintainer-web-flow-introduces`, #52 item 3). The test PR from the agents' account on GitHub is the
  required-checks criterion's, above, and stays the maintainer's.
- [ ] Given D17(a), then the ruleset's only bypass is the maintainer's account in the mode "for
  pull requests only", and the guide has the maintainer merge an encrypted-value PR on GitHub only once its
  checks pass.
- [x] Given the `pull` scenario, then both pull services set `Environment=SOPS_AGE_KEY_FILE=/etc/home-server/age.key`
  (a path, never the key), and `/etc/home-server` is root-owned, mode `0700`, and
  `/etc/home-server/age.key`, when present, root-owned, mode `0400`.
- [x] Given the `site` scenario, then it still converges with plain made-up values and no backend.
- [x] Given `bootstrap.sh`, then: when `/etc/home-server/age.key` exists (copied by the maintainer), the script checks it
  is a regular file owned by root, mode `0400`, in `/etc/home-server` (root, `0700`), fails with a message
  saying what to fix when it is not, and never overwrites it; when it does not exist, the script generates
  the identity under `umask 077` with mode `0400`, owner root, into a temporary file it moves into place
  with `ln` (never overwriting a key, and removing the temporary file when anything fails), prints the public key and stops before any
  `ansible-pull`; it never reads a key from the terminal or its arguments; and `--pull` runs the first run
  through `systemd-run --wait --pipe --collect` with `-p Environment=SOPS_AGE_KEY_FILE=/etc/home-server/age.key`,
  under the pull services' lock.
- [x] Then the bootstrap guide ([Bootstrap a host](../docs/guides/bootstrap-a-host.md#4-back-up-and-register-a-new-age-identity),
  step 4, which [Add a secret](../docs/guides/add-a-secret.md#7-add-or-replace-a-recipient), step 7, links to
  before a new host identity is registered) has the step that backs up a newly
  generated host identity (A6): right after `bootstrap.sh` prints the public key and stops, and before the
  maintainer registers that key in `.sops.yaml`, the maintainer stores a copy of the private key in
  1Password, streamed from the host over `ssh` into 1Password (`op`), never shown in a terminal, copied to a
  clipboard or written to a file on the way; and then confirms that the copy in 1Password matches the host's
  public key (`age-keygen -y` on the copy, read back the same way, prints the key `bootstrap.sh` printed).
  `bootstrap.sh` itself never sends the key anywhere: the copy is the maintainer's step.
- [x] Then the plan notes which `sops` release is pinned and whether it accepts age's
  post-quantum recipients, and the identity type follows from it.
- [ ] The maintainer's apply: an `ansible-pull` run on the host sets the admin user's password hash from the
  backend, and `journalctl -u home-server-pull` shows no secret value.

## Milestones

1. [x] The maintainer accepts ADR 0012 with SOPS and age, and decides D2 (ADR 0015) and D17 (done on
   2026-12-23, issue #4).
2. [ ] The backend's wiring: configuration, the variable names in `inventories/example/`, bootstrap step,
   guide, CLAUDE.md's "Never commit real data" wording (an agent's PR); the CI workflow under
   `.github/workflows/` with its two checks (encrypted values, and the author of changes to encrypted files),
   the workflow file added to CODEOWNERS; the maintainer then makes both checks required on `main`.
3. [ ] The values of the roles built before it (#5 and #6) put in the backend: `.sops.yaml` and the encrypted files
   (the maintainer, in commits of their own). The roles built after this PRD (#7 onwards) each name their
   values in their own PR, and the maintainer encrypts them then.

## Decisions and open questions

- Decided ([design](../docs/design/decisions.md#decisions-for-the-maintainer)): D1 (SOPS and age), D2 (the real
  values encrypted with the secrets, [ADR 0015](../docs/adr/0015-keep-the-real-host-values-with-the-secrets.md))
  and D17 (the maintainer's bypass "for pull requests only", so CI runs and the merge commit is
  web-flow-signed for D5).
- Answered by the maintainer ([answers](../docs/design/decisions.md#answers-to-the-plans-open-points)):
  - **A4:** the wiring milestone rewords CLAUDE.md's "Never commit real data" for encrypted values
    ([ADR 0015](../docs/adr/0015-keep-the-real-host-values-with-the-secrets.md)): accepted.
  - **A6:** a new host's age identity is generated on the host, as ADR 0012 says, and the maintainer also
    stores a copy in 1Password as its backup. The step goes into the bootstrap guide and the Add a secret
    guide with this PRD's wiring milestone (acceptance criterion above); the
    [secrets page](../docs/design/secrets.md#secrets) states the rule. A reinstall streams that copy back
    ([install guide](../docs/guides/install-debian.md#9-copy-the-age-identity)), so without it a reinstall
    would need a new identity and every encrypted file re-encrypted to it.
- **The pinned `sops` and the identity type (wiring milestone, 2026-12-25):** `bootstrap.sh` pins `sops`
  [v3.13.3](https://github.com/getsops/sops/releases/tag/v3.13.3), the current release, by version and by the
  SHA-256 of its `linux.amd64` and `linux.arm64` binaries (the release's `sops-v3.13.3.checksums.txt`),
  Renovate moving the three together. That release accepts age's post-quantum hybrid recipients: it builds on
  `filippo.io/age` v1.3.1 ([go.mod](https://github.com/getsops/sops/blob/v3.13.3/go.mod)), and its age key
  source parses an `age1pq1...` recipient with `age.ParseHybridRecipient`
  ([age/keysource.go](https://github.com/getsops/sops/blob/v3.13.3/age/keysource.go)), as every release from
  v3.12.0 does (v3.11.0 does not). But the identity is generated on the host with Debian 13's `age`, which is
  1.2.1 in trixie ([sources.debian.org](https://sources.debian.org/src/age/); 1.3.2 and 1.4.0 are only in
  forky and sid), and `age-keygen -pq` arrived with age 1.3.0
  ([release](https://github.com/FiloSottile/age/releases/tag/v1.3.0)). So the host's identity is **X25519**,
  generated with `age-keygen -o`; a post-quantum identity would need an age newer than Debian 13 ships. When
  Debian's stable `age` reaches 1.3, a new identity can be post-quantum, and the recipients rotated to it
  ([Add a secret](../docs/guides/add-a-secret.md#7-add-or-replace-a-recipient)).
- **`community.sops` by commit (#52, item 10):** `requirements.yml` installs it from its git repository at
  the full commit SHA of the `2.5.2` tag (`1fafe5529a53e5900db9995b5b5ef60fd944d9b7`), not by version from
  Galaxy; Renovate moves the tag and the commit together (a custom manager in `.github/renovate.json5`).
- **A fixture from the real sops (#52, item 13):** the values check's test reads
  `.github/scripts/tests/fixtures/sops-v3.13.3.sops.yaml` when it exists and must accept it, and prints SKIP
  until then. It is a `*.sops.yaml`, so the maintainer writes it, with the pinned sops, a throwaway age key and
  made-up values, in a commit of their own.
- `SOPS_AGE_KEY_FILE` keeps the key out of environments and command lines, not out of reach of a task running
  as root; review of what reaches `main` remains the control.
- The maintainer alone creates the key, edits `.sops.yaml` and the encrypted files, in commits of their own
  (CLAUDE.md, Project rules). An agent's PR names each variable in `inventories/example/` with a made-up value
  and in its PRD; it cannot add a placeholder to an encrypted file, since that needs the data key.
- The bootstrap has two steps for a new host identity: it is registered in `.sops.yaml` (the maintainer's
  merge) between `bootstrap.sh` and `bootstrap.sh --pull`. A reinstall copies the backed-up identity, already
  a recipient, with one copy streamed over `ssh` into the host's memory (tmpfs, `/dev/shm`) before
  `bootstrap.sh`, never on the installer's USB stick or into a file on a disk on the way
  ([install guide](../docs/guides/install-debian.md#9-copy-the-age-identity)). tmpfs can be swapped out: the
  key's protection at rest is the host's disk itself, which holds its plaintext copy in
  `/etc/home-server/age.key`.
- SSH public keys stay in plain text, without comments (D2, #6); the password hash is encrypted.
- SOPS adds `sops` and `age` to the host and the maintainer's machine; testing the vars plugin in molecule
  would add them to the VM (CLAUDE.md, rule 11: the maintainer adds them) and is optional.
