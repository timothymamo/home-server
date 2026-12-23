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
| Repository | `ansible.cfg`, `requirements.yml`, `playbooks/site.yml`, `host.yml`, `services.yml` (empty plays), `inventories/example/`, `inventories/home/` (logical host only) | Any role but `pull`; removing `roles/example` happens here, with its scenario |
| Bootstrap | `bootstrap/bootstrap.sh`, `bootstrap/requirements-host.txt` (hash-pinned ansible-core), the [Bootstrap a host](../docs/guides/bootstrap-a-host.md) guide brought in line | Installing the OS; the secrets backend's key (plan-04 adds that step) |
| `pull` role | Service, timer, daily full-run timer, `OnFailure=` hook, `pull.env`, last-success stamp | Commit signature verification (milestone 4, after D5) |
| Tests | `molecule/pull/`, `molecule/site/` with the example inventory | Running ansible-pull against GitHub |

## Acceptance criteria

- [ ] Given the `site` scenario, when molecule converges `playbooks/site.yml` with `inventories/example/`
  twice, then the second run reports no change.
- [ ] Given the `pull` scenario, then `/etc/systemd/system/home-server-pull.service` runs
  `/opt/home-server/venv/bin/ansible-pull` with `--only-if-changed`, the URL and ref from
  `/etc/home-server/pull.env`, the inventory `inventories/home/hosts.yml` and `--limit homeserver`, and has
  `OnFailure=home-server-pull-failure.service`.
- [ ] Then `home-server-pull.timer` has `OnBootSec=5min`, `OnUnitActiveSec` equal to `pull_interval`
  (default `30min`) and `RandomizedDelaySec=5min`; `home-server-pull-full.timer` runs the service without
  `--only-if-changed` daily at `pull_full_run_time`.
- [ ] Then `/etc/home-server/pull.env` is mode `0644`, owner root, and holds `HOME_SERVER_REPO` and
  `HOME_SERVER_REF`; when the file already holds a `HOME_SERVER_REF` different from `pull_ref`, a converge
  keeps it.
- [ ] Then the failure unit runs `pull_notify_command`, and the service writes
  `/var/lib/home-server/last-success` on success only.
- [ ] Given `bootstrap/bootstrap.sh`, then `shellcheck` passes (`make lint-core`), it refuses to run as a
  user other than root, and it never pipes a download into a shell.
- [ ] Given `bootstrap/requirements-host.txt`, then every line pins a version and a `--hash=sha256:`.
- [ ] The maintainer's apply: on the host, `bootstrap.sh` completes, `systemctl list-timers` shows both
  timers, `journalctl -u home-server-pull` shows a successful run, and a forced failure (a bad
  `HOME_SERVER_REF`) produces a notification.

## Milestones

1. [ ] Skeleton: `ansible.cfg`, `requirements.yml`, the three playbooks, both inventories, `molecule/site/`;
   `roles/example` and its scenario removed.
2. [ ] The `pull` role and `molecule/pull/`.
3. [ ] `bootstrap/` and the bootstrap guide updated to match.
4. [ ] `--verify-commit` with GitHub's web-flow key, if the maintainer chooses it (D5).

## Decisions and open questions

- D2 (where real host values live), D3 (Debian, [ADR 0014](../docs/adr/0014-run-the-host-on-debian-rather-than-dietpi.md)),
  D4 (`main`), D5 (commit verification) and D11 (notification by mail) of the
  [design](../docs/design.md#decisions-for-the-maintainer) are needed before milestone 1.
- `--only-if-changed` compares the checkout's commit; a change only to `pull.env` needs a manual run.
