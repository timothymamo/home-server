# 0010. Sync the host with ansible-pull on a systemd timer, with no control machine

- Status: Accepted (the maintainer chose ansible-pull in issue #2); implementation planned, in
  [plan-01](../../prds/plan-01-bootstrap-and-ansible-pull.md)
- Date: 2026-12-23

## Context

Ansible usually runs from a control machine that reaches the host over SSH with a key and an inventory. There
is one host, the maintainer's laptop is not always on, and the agents may never run Ansible against a real host
or hold its SSH key (CLAUDE.md, Project rules). Changes reach `main` only through PRs the maintainer approves
and merges, so `main` is already the reviewed state the host should be in, as long as `main`'s protection
holds (Consequences).

## Decision

**The host applies this repository to itself: a systemd timer runs `ansible-pull` against `main` every 30
minutes (only when a new commit arrived) and once a day in full, with `ansible_connection: local`. There is no
control machine.**

- A one-time `bootstrap/bootstrap.sh`, downloaded by commit SHA, checked against its published checksum, read
  and run by the maintainer as root, installs git and a hash-pinned ansible-core in `/opt/home-server/venv`,
  places or creates the secrets backend's key and writes `/etc/home-server/pull.env`, then stops; its second
  step, `bootstrap.sh --pull`, starts the first run, once a new key is registered.
- The `pull` role, first in the playbook, owns two `Type=oneshot` services and their timers,
  `home-server-pull` (every 30 minutes, `--only-if-changed`) and `home-server-pull-full` (daily), and an
  `OnFailure=` hook that notifies the maintainer. systemd does not stop two different units running at once,
  so both wrap `ansible-pull` in `flock` on one lock file, and two runs never overlap.
- The ref is `main` by default; `HOME_SERVER_REF` in `pull.env` pins a tag or commit for a rollback, and the
  role never overwrites it.
- Secrets are decrypted on the host during the run, in memory, and written only to the files that need them
  (mode `0600`).
- Verifying commit signatures with `--verify-commit` is planned hardening, decision D5 of the
  [design](../design.md#decisions-for-the-maintainer). With GitHub's web-flow key it proves a commit was
  created on github.com, not that it was approved, so it does not replace branch protection.

Details: [design: the ansible-pull flow](../design.md#the-ansible-pull-flow).

## Alternatives considered

- **A control machine (the maintainer's laptop or a small always-on box) running `ansible-playbook` over
  SSH.** One more machine to keep, an SSH key with root on the host to protect, and nothing applies while
  it is off.
- **A CI runner (GitHub Actions) pushing over SSH or a VPN.** The host would have to accept inbound
  connections from CI, and a deploy key with root on the host would live in GitHub's secrets.
- **A self-hosted CI runner on the host.** A long-running agent with a GitHub token on the host, running
  whatever workflow a branch defines; more exposure than a pull of one branch.
- **Manual `git pull` and `docker compose up`** (the old `dcup` alias). No drift correction, nothing for the
  host configuration.

## Consequences

- **Whoever can put a commit on `main` has root on the host** within 30 minutes: the run applies the
  repository's playbooks, roles, `ansible.cfg` and collections as root, with no further gate. The trusted
  writers are the maintainer and, only through PRs the maintainer approves, the agents' bot account and the
  GitHub Apps (Renovate, the release App). Preconditions the maintainer checks before the first
  `bootstrap.sh --pull` and after any change to the repository's settings
  ([design: trust boundary](../design.md#trust-boundary-and-its-preconditions)):
  - `main` is protected: a PR with an approving review is required, `require_last_push_approval` is on,
    force-pushes and deletions are blocked, and no App, bot or agent account may bypass the rule or push to
    `main` directly (the only bypass, if any, is the maintainer's own account, decision D17);
  - `.github/CODEOWNERS` names the maintainer for `bootstrap/`, `roles/pull/`, `ansible.cfg`,
    `requirements.yml`, `inventories/home/`, `.sops.yaml` and `*.sops.yaml`, and a code owner's review is
    required;
  - Renovate never automerges.
- To cut the host off at once, the maintainer pins `HOME_SERVER_REF` in `pull.env` to the last commit known
  good, or stops both timers (`systemctl disable --now home-server-pull.timer home-server-pull-full.timer`).
- The host needs outbound HTTPS to GitHub only; nothing reaches into it.
- A change reaches the host within about 30 minutes of its merge; the maintainer can start a run at once with
  `systemctl start home-server-pull`.
- A broken change on `main` reaches the host; the defences are the PR's review and tests, the failure hook,
  and the pin in `pull.env`. A change that breaks `ansible-pull` itself needs the maintainer over SSH.
- ansible-core runs on the host, at the version CI tests with; Renovate moves `bootstrap/requirements-host.txt`.
- The play must work with `ansible_connection: local` and no `become` password: the service runs as root.
- Everything the run executes or reads to decide what to execute (the checkout, mode `0700`; `/opt/home-server`
  and its venv and stacks; `/etc/home-server`, mode `0700`) is owned by root and writable only by root.
