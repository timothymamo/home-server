# PRD #5: Repository skeleton, bootstrap and the ansible-pull services and timers

**Status:** Draft
**Issue:** [#5](https://github.com/timothymamo/home-server/issues/5)

## Problem

The host is configured by hand-run scripts and nothing keeps it in step with the repository. Before any role
can configure the host, the repository needs the skeleton every later PRD builds on (a playbook, inventories,
`ansible.cfg`, pinned collections), a way to bring a fresh host under management, and the ansible-pull
services and timers that keep applying `main` ([ADR 0010](../docs/adr/0010-sync-the-host-with-ansible-pull-and-no-control-machine.md)).

## Outcome

A freshly installed host, after the maintainer runs `bootstrap/bootstrap.sh` once, applies
`playbooks/site.yml` from `main` by itself every 30 minutes when a commit arrived and once a day in full,
logs to the journal, and tells the maintainer when a run fails. At this point the playbook holds only the
`pull` role.

## Scope

| | In scope | Out of scope |
|---|---|---|
| Repository | `ansible.cfg`, `requirements.yml`, `playbooks/site.yml`, `host.yml`, `services.yml` (empty plays), `inventories/example/`, `inventories/home/` (logical host only), `.github/CODEOWNERS` (the maintainer for `bootstrap/`, `roles/pull/`, `ansible.cfg`, `requirements.yml`, `inventories/home/`, `.sops.yaml`, `*.sops.yaml`) | Any role but `pull`; removing `roles/example` happens here, with its scenario; the branch protection itself (the maintainer, on GitHub) |
| Bootstrap | `bootstrap/bootstrap.sh` in two steps (prepare and stop; `--pull`, with `--host-only` for a reinstall), `bootstrap/requirements-host.txt` (hash-pinned ansible-core), the [Bootstrap a host](../docs/guides/bootstrap-a-host.md) guide brought in line (the maintainer checks the script against their own clone: the commit is on `main` and `git show <sha>:bootstrap/bootstrap.sh` has the same SHA-256); `bootstrap/preseed.cfg` and the [Install Debian on the host](../docs/guides/install-debian.md) guide checked against the script (both written in issue #4) | Automating the BIOS, the USB stick or the router; the age identity (#8 adds that step) |
| `pull` role | `home-server-pull.service` and `.timer`, `home-server-pull-full.service` and `.timer`, the shared `flock`, `OnFailure=` hook, `pull.env` (with `HOME_SERVER_PLAYBOOK`), last-success stamp, the owners and modes of `/etc/home-server`, the checkout and `/opt/home-server`; commit signature verification (milestone 4, D5): the keyring `/etc/home-server/gnupg` with the pinned keys, `--verify-commit` | Installing `gpg` (`bootstrap.sh` and the `packages` role do) |
| Tests | `molecule/pull/`, `molecule/site/` with the example inventory | Running ansible-pull against GitHub |

## Acceptance criteria

- [x] Given the `site` scenario, when molecule converges `playbooks/site.yml` with `inventories/example/`
  twice, then the second run reports no change.
- [x] Given the `pull` scenario, then `/etc/systemd/system/home-server-pull.service` runs
  `/opt/home-server/venv/bin/ansible-pull` with `--only-if-changed`, the URL, ref and playbook from
  `/etc/home-server/pull.env`, the inventory `inventories/home/hosts.yml` and `--limit homeserver`, and has
  `OnFailure=home-server-pull-failure.service`.
- [x] Then `/etc/systemd/system/home-server-pull-full.service` runs the same command without
  `--only-if-changed`, with the same `OnFailure=`.
- [x] Then both services' `ExecStart=` start with `/usr/bin/flock /run/home-server/pull.lock`, the same
  lock file, so the two can never run at once, and both have `RuntimeDirectory=home-server`,
  `RuntimeDirectoryMode=0700` and `RuntimeDirectoryPreserve=yes`, so the lock's folder is root's alone (not
  the world-writable `/run/lock`); `bootstrap.sh --pull` takes the same lock.
- [x] Then both services set `Environment=HOME_SERVER_PLAYBOOK=playbooks/site.yml` before
  `EnvironmentFile=/etc/home-server/pull.env`, so a `pull.env` without the line runs the site playbook and
  one with it overrides the default.
- [x] Then `home-server-pull.timer` has `OnBootSec=5min`, `OnUnitActiveSec` equal to `pull_interval`
  (default `30min`) and `RandomizedDelaySec=5min`, and starts `home-server-pull.service`;
  `home-server-pull-full.timer` starts `home-server-pull-full.service` daily at `pull_full_run_time`.
- [x] Then `/etc/home-server` is mode `0700` and `/etc/home-server/pull.env` mode `0644`, both owner root, and
  the file holds `HOME_SERVER_REPO`, `HOME_SERVER_REF` and `HOME_SERVER_PLAYBOOK` (default
  `playbooks/site.yml`); when the file already holds a `HOME_SERVER_REF` or `HOME_SERVER_PLAYBOOK` different
  from the role's, a converge keeps it. The role's default ref is `main`, and the docs pin only a full commit
  SHA, never a tag (D4).
- [x] Then `/var/lib/home-server/checkout` is mode `0700`, and `/opt/home-server`, its `venv` and `stacks` are
  owned by root, mode `0755` or tighter, with nothing under them writable by group or others.
- [x] Then the failure unit runs `pull_notify_command` with the failed unit's name and the end of its journal,
  and each service writes `/var/lib/home-server/last-success` on success only, owner root, mode `0644`, so
  Telegraf's dedicated non-root uid (#12) can read it; `/var/lib/home-server` itself is mode `0755`.
- [x] Given `bootstrap/bootstrap.sh`, then `shellcheck` passes (`make lint-core`); it refuses to run as a
  user other than root; it never pipes a download into a shell; it sets `umask 077` before it writes a key,
  never reads a key from the terminal or its arguments, and never overwrites `/etc/home-server/age.key`
  (#8 adds the key step); without `--pull` it stops after writing `pull.env`, before any
  `ansible-pull`; `--pull` runs the first `ansible-pull` through `systemd-run --wait --pipe --collect` with
  the services' properties (`EnvironmentFile=`, the runtime directory, and
  `Environment=SOPS_AGE_KEY_FILE=/etc/home-server/age.key`) under `flock /run/home-server/pull.lock`,
  never with the key in its own environment or on a command line; `--host-only` writes
  `HOME_SERVER_PLAYBOOK=playbooks/host.yml` and creates `/etc/home-server/restore-pending` before the first
  `ansible-pull` run starts, so the backup timer that run installs never finds the marker missing.
- [x] Then no role creates or removes `/etc/home-server/restore-pending` (the `pull` role's handling of
  `/etc/home-server` leaves it alone, which the `pull` scenario checks with the marker present): only
  `bootstrap.sh --host-only` and the maintainer do.
- [x] Then in `bootstrap.sh` the `systemd-run` command's values (`'${HOME_SERVER_REPO}'`, `'${HOME_SERVER_REF}'`,
  `'${HOME_SERVER_PLAYBOOK}'`) are single-quoted, so systemd expands them from `EnvironmentFile=`, not the
  root shell; it passes `-p Environment=HOME_SERVER_PLAYBOOK=playbooks/site.yml` as the default, as the
  units do (a value in the `EnvironmentFile=` overrides it whatever the order).
- [x] Given `bootstrap/preseed.cfg`, then the script it downloads is at the path the preseed writes
  (`/root/bootstrap.sh`), the preseed runs nothing but the download, and the
  [install guide](../docs/guides/install-debian.md)'s last step is the bootstrap guide's first.
- [x] Given the guides, then the reinstall step after the restore sets `HOME_SERVER_PLAYBOOK=playbooks/site.yml`
  in `pull.env` (it never deletes the line and relies on nothing else), removes
  `/etc/home-server/restore-pending`, and starts `home-server-pull-full`.
- [x] Given `bootstrap/requirements-host.txt`, then every line pins a version and a `--hash=sha256:`.
- [ ] The maintainer's preconditions, checked on GitHub before the first `bootstrap.sh --pull` (ADR 0010,
  Consequences): `main` requires a PR with an approving review and a code owner's review,
  `require_last_push_approval` is on, force-pushes and deletions are blocked, no App, bot or agent account
  can bypass the rule or push to `main` (the only bypass, if any, is the maintainer's own, in the mode "for
  pull requests only", D17; the account has 2FA and no classic `repo`-scope token on a shared machine),
  Renovate does not automerge, and no tag is tracked or pinned (a tag ruleset on `refs/tags/*` first, if D4
  ever chooses release tags).
- [ ] The maintainer's apply: on the host, `bootstrap.sh` then `bootstrap.sh --pull` complete,
  `systemctl list-timers` shows both timers, `journalctl -u home-server-pull` shows a successful run, a forced
  failure (a bad `HOME_SERVER_REF`) produces a notification, and starting both services at once shows the
  second waiting for the first.
  Note: the notification is a mail through `mailutils`, which the `packages` role adds (#6); until #6 is
  applied, a failure shows only in the journal, so check the forced failure there and the mail once #6 is in.

## Milestones

1. [x] Skeleton: `ansible.cfg`, `requirements.yml`, the three playbooks, both inventories, `molecule/site/`,
   `.github/CODEOWNERS`; `roles/example` and its scenario removed.
2. [x] The `pull` role and `molecule/pull/`.
3. [x] `bootstrap/` and the bootstrap guide updated to match.
4. [x] `--verify-commit` with GitHub's web-flow key (D5, decided: yes, once the first run works without it):
   - the `pull` role installs the key into a keyring of root's own (`/etc/home-server/gnupg`, owner root, mode
     `0700`, which the `pull` scenario asserts beside the other owners and modes) and checks it against a
     pinned fingerprint, `pull_verify_key_fingerprint`; a key that does not match fails the run before any
     checkout is applied;
   - `git verify-commit` finds that keyring through `Environment=GNUPGHOME=/etc/home-server/gnupg` in both
     pull services and in `bootstrap.sh --pull`'s `systemd-run`, which the `pull` scenario asserts; nothing
     relies on root's default `~/.gnupg`;
   - every commit on `main` is created on github.com, the maintainer's own included: under D17(a) the
     maintainer's encrypted-value commits reach `main` through a PR merged on GitHub, so the merge commit
     carries the web-flow signature;
   - rotation: when GitHub announces a new web-flow key, a PR adds it beside the old one (both fingerprints
     pinned) before GitHub switches, and a later PR removes the old one; if a switch was missed, the
     maintainer pins `HOME_SERVER_REF` to the full SHA of the last verified commit and installs the new key by hand from the
     merged PR;
   - when verification fails, the failure hook's notification names the commit that failed, the fingerprint
     expected, and says that the host stays at its last applied commit;
   - the guide says what it proves: a commit created on github.com (API commits by any token holder
     included), the tip commit only, and no replacement for branch protection.

## Decisions and open questions

- Decided ([design](../docs/design/decisions.md#decisions-for-the-maintainer)): D1 (SOPS and age,
  [ADR 0012](../docs/adr/0012-choose-the-secrets-backend-sops-and-age-or-1password.md)), D2 (real host values
  encrypted with the secrets, [ADR 0015](../docs/adr/0015-keep-the-real-host-values-with-the-secrets.md)),
  D3 (Debian 13, [ADR 0014](../docs/adr/0014-run-the-host-on-debian-rather-than-dietpi.md)), D4 (`main`), D5
  (commit verification, milestone 4), D11 (notification by mail) and D17 (the maintainer's bypass "for pull
  requests only", which the preconditions depend on).
- The trust boundary ([design: security model](../docs/design/security-model.md#trust-boundary-and-its-preconditions)):
  anyone who can put a commit on `main` has root on the host, so the preconditions above are part of this
  PRD's acceptance, not an afterthought.
- `--only-if-changed` compares the checkout's commit; a change only to `pull.env` needs a manual run.
