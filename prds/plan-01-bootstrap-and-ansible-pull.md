# PRD plan-01: Repository skeleton, bootstrap and the ansible-pull timer

**Status:** Draft
**Issue:** none yet. Opened when the maintainer accepts the plan (issue #2); the file is then renamed
`<n>-bootstrap-and-ansible-pull.md` ([prds/README.md](README.md#migration-plan)).

## Problem

The host is configured by hand-run scripts and nothing keeps it in step with the repository. Before any role
can configure the host, the repository needs the skeleton every later PRD builds on (a playbook, inventories,
`ansible.cfg`, pinned collections), a way to bring a fresh host under management, and the timer that keeps
applying `main` ([ADR 0010](../docs/adr/0010-sync-the-host-with-ansible-pull-and-no-control-machine.md)).

## Outcome

A freshly installed host, after the maintainer runs `bootstrap/bootstrap.sh` once, applies
`playbooks/site.yml` from `main` by itself every 30 minutes when a commit arrived and once a day in full,
logs to the journal, and tells the maintainer when a run fails. At this point the playbook holds only the
`pull` role.

## Scope

| | In scope | Out of scope |
|---|---|---|
| Repository | `ansible.cfg`, `requirements.yml`, `playbooks/site.yml`, `host.yml`, `services.yml` (empty plays), `inventories/example/`, `inventories/home/` (logical host only), `.github/CODEOWNERS` (the maintainer for `bootstrap/`, `roles/pull/`, `ansible.cfg`, `requirements.yml`, `inventories/home/`, `.sops.yaml`, `*.sops.yaml`) | Any role but `pull`; removing `roles/example` happens here, with its scenario; the branch protection itself (the maintainer, on GitHub) |
| Bootstrap | `bootstrap/bootstrap.sh` in two steps (prepare and stop; `--pull`, with `--host-only` for a reinstall), `bootstrap/requirements-host.txt` (hash-pinned ansible-core), the [Bootstrap a host](../docs/guides/bootstrap-a-host.md) guide brought in line, the script's SHA-256 published in its PR | Installing the OS; the secrets backend's key (plan-04 adds that step) |
| `pull` role | `home-server-pull.service` and `.timer`, `home-server-pull-full.service` and `.timer`, the shared `flock`, `OnFailure=` hook, `pull.env` (with `HOME_SERVER_PLAYBOOK`), last-success stamp, the owners and modes of `/etc/home-server`, the checkout and `/opt/home-server` | Commit signature verification (milestone 4, after D5) |
| Tests | `molecule/pull/`, `molecule/site/` with the example inventory | Running ansible-pull against GitHub |

## Acceptance criteria

- [ ] Given the `site` scenario, when molecule converges `playbooks/site.yml` with `inventories/example/`
  twice, then the second run reports no change.
- [ ] Given the `pull` scenario, then `/etc/systemd/system/home-server-pull.service` runs
  `/opt/home-server/venv/bin/ansible-pull` with `--only-if-changed`, the URL, ref and playbook from
  `/etc/home-server/pull.env`, the inventory `inventories/home/hosts.yml` and `--limit homeserver`, and has
  `OnFailure=home-server-pull-failure.service`.
- [ ] Then `/etc/systemd/system/home-server-pull-full.service` runs the same command without
  `--only-if-changed`, with the same `OnFailure=`.
- [ ] Then both services' `ExecStart=` start with `/usr/bin/flock /run/lock/home-server-pull.lock`, the same
  lock file, so the two can never run at once; `bootstrap.sh --pull` takes the same lock.
- [ ] Then `home-server-pull.timer` has `OnBootSec=5min`, `OnUnitActiveSec` equal to `pull_interval`
  (default `30min`) and `RandomizedDelaySec=5min`, and starts `home-server-pull.service`;
  `home-server-pull-full.timer` starts `home-server-pull-full.service` daily at `pull_full_run_time`.
- [ ] Then `/etc/home-server` is mode `0700` and `/etc/home-server/pull.env` mode `0644`, both owner root, and
  the file holds `HOME_SERVER_REPO`, `HOME_SERVER_REF` and `HOME_SERVER_PLAYBOOK` (default
  `playbooks/site.yml`); when the file already holds a `HOME_SERVER_REF` or `HOME_SERVER_PLAYBOOK` different
  from the role's, a converge keeps it.
- [ ] Then `/var/lib/home-server/checkout` is mode `0700`, and `/opt/home-server`, its `venv` and `stacks` are
  owned by root, mode `0755` or tighter, with nothing under them writable by group or others.
- [ ] Then the failure unit runs `pull_notify_command` with the failed unit's name and the end of its journal,
  and each service writes `/var/lib/home-server/last-success` on success only.
- [ ] Given `bootstrap/bootstrap.sh`, then `shellcheck` passes (`make lint-core`); it refuses to run as a
  user other than root; it never pipes a download into a shell; it sets `umask 077` before it writes a key and
  reads a pasted key with `read -rs`; without `--pull` it stops after writing `pull.env`, before any
  `ansible-pull`; `--host-only` writes `HOME_SERVER_PLAYBOOK=playbooks/host.yml`.
- [ ] Given `bootstrap/requirements-host.txt`, then every line pins a version and a `--hash=sha256:`.
- [ ] The maintainer's preconditions, checked on GitHub before the first `bootstrap.sh --pull` (ADR 0010,
  Consequences): `main` requires a PR with an approving review and a code owner's review,
  `require_last_push_approval` is on, force-pushes and deletions are blocked, no App, bot or agent account
  can bypass the rule or push to `main` (the only bypass, if any, is the maintainer's own, D17), and Renovate
  does not automerge.
- [ ] The maintainer's apply: on the host, `bootstrap.sh` then `bootstrap.sh --pull` complete,
  `systemctl list-timers` shows both timers, `journalctl -u home-server-pull` shows a successful run, a forced
  failure (a bad `HOME_SERVER_REF`) produces a notification, and starting both services at once shows the
  second waiting for the first.

## Milestones

1. [ ] Skeleton: `ansible.cfg`, `requirements.yml`, the three playbooks, both inventories, `molecule/site/`,
   `.github/CODEOWNERS`; `roles/example` and its scenario removed.
2. [ ] The `pull` role and `molecule/pull/`.
3. [ ] `bootstrap/` and the bootstrap guide updated to match.
4. [ ] `--verify-commit` with GitHub's web-flow key, if the maintainer chooses it (D5):
   - the `pull` role installs the key into a keyring of root's own (`/etc/home-server/gnupg`, mode `0700`) and
     checks it against a pinned fingerprint, `pull_verify_key_fingerprint`; a key that does not match fails
     the run before any checkout is applied;
   - rotation: when GitHub announces a new web-flow key, a PR adds it beside the old one (both fingerprints
     pinned) before GitHub switches, and a later PR removes the old one; if a switch was missed, the
     maintainer pins `HOME_SERVER_REF` to the last verified commit and installs the new key by hand from the
     merged PR;
   - when verification fails, the failure hook's notification names the commit that failed, the fingerprint
     expected, and says that the host stays at its last applied commit;
   - the guide says what it proves: a commit created on github.com (API commits by any token holder
     included), the tip commit only, and no replacement for branch protection.

## Decisions and open questions

- D2 (where real host values live, [ADR 0015](../docs/adr/0015-keep-the-real-host-values-with-the-secrets.md)),
  D3 (Debian, [ADR 0014](../docs/adr/0014-run-the-host-on-debian-rather-than-dietpi.md)), D4 (`main`), D5
  (commit verification), D11 (notification by mail) and D17 (how the maintainer's own commits reach `main`,
  which the preconditions depend on) of the [design](../docs/design.md#decisions-for-the-maintainer) are
  needed before milestone 1.
- The trust boundary ([design: security model](../docs/design.md#trust-boundary-and-its-preconditions)):
  anyone who can put a commit on `main` has root on the host, so the preconditions above are part of this
  PRD's acceptance, not an afterthought.
- `--only-if-changed` compares the checkout's commit; a change only to `pull.env` needs a manual run.
