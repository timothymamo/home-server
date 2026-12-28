# How ansible-pull runs

How the host keeps itself in step with `main`, where to look when it does not, and how to hold it at a known
commit. The `pull` role (`roles/pull/`) came with [#5](../../prds/5-bootstrap-and-ansible-pull.md); the
decision is [ADR 0010](../adr/0010-sync-the-host-with-ansible-pull-and-no-control-machine.md) and the full
design is in [the design](../design/ansible-pull-flow.md#the-ansible-pull-flow).

## What runs, and when

| Unit | When | What |
|---|---|---|
| `home-server-pull.timer` | 5 minutes after boot, then every 30 minutes (up to 5 minutes' random delay) | Starts `home-server-pull.service` |
| `home-server-pull.service` | From its timer, or by hand | `ansible-pull` of the playbook in `/etc/home-server/pull.env` (`playbooks/site.yml` by default) from the ref there, only if a new commit arrived |
| `home-server-pull-full.timer` | Once a day at `pull_full_run_time` (03:00 by default; a run missed while the host was off starts at boot) | Starts `home-server-pull-full.service` |
| `home-server-pull-full.service` | From its timer, or by hand | The same run without `--only-if-changed`, which puts back anything that drifted |
| `home-server-pull-failure.service` | When either run fails | Runs `pull_notify_command` (mail to root by default, through `mailutils`, which the `packages` role installs, #6) with the failed unit's name and the last 50 lines of its journal on its standard input |

Each successful run writes the time to `/var/lib/home-server/last-success` (root, mode `0644`), and the full
run, on its own success only, to `/var/lib/home-server/last-full-success` too, which monitoring reads. A run may take up to `pull_run_timeout` (2 hours by default), waiting for the lock included.

A merged PR reaches the host within about half an hour. Both services take the same lock
(`flock /run/home-server/pull.lock`, in a folder only root can write), so when one fires while the other
runs, it waits: two runs never overlap. Both run `ansible-pull` with `LC_ALL=C.UTF-8`
(`Environment=LC_ALL=C.UTF-8`), since ansible-core refuses to start unless the locale's encoding is UTF-8, so a
run never depends on the host's own locale. Both pass `--full`, so the checkout keeps the repository's whole
history: without it ansible-pull fetches only the newest commit, and the checkout's `main` could no longer
fast-forward once `main` moves on, so every run would fail.

## When requirements.yml changes

`bootstrap.sh` installs the collections of `requirements.yml` into `/opt/home-server/collections` once, and
records the SHA-256 of the file it installed from in `/var/lib/home-server/requirements.sha256` (root, mode
`0644`). From then on the `pull` role, first in the play, compares the checkout's `requirements.yml` with that
stamp on every run: when they differ it runs `ansible-galaxy collection install --force -r requirements.yml -p
/opt/home-server/collections` (`--force`, so a collection already installed at another version is replaced by
the one the file now pins; with `LC_ALL=C.UTF-8`, the venv's `ansible-galaxy`) and, once that succeeds,
writes the new stamp. A run where the file did not change installs nothing and reports no change. A host
bootstrapped before the stamp existed has none, so its next run installs the collections once and writes it.

A change takes effect from the run **after** the one that installs it. ansible-pull loads the playbook, its
roles and its plugins (the `community.sops` vars plugin among them) when the run starts, with the collections
as they were before, and the install happens during that same run: the run that pulls a new or bumped
collection still uses the old one, or fails on a module it cannot find if the same change also starts using
a new collection. The next run, the incremental one after a later commit or the daily full run, uses what was
installed. So add or bump a collection in a PR of its own, merged before the PR that needs it, and start
`systemctl start home-server-pull-full` after it reached the host when the next PR should not wait for 03:00.

## Everyday commands (on the host, as root)

```bash
systemctl start home-server-pull         # apply now, if main has a new commit
systemctl start home-server-pull-full    # apply now, whatever changed
journalctl -u home-server-pull -u home-server-pull-full -n 100   # the last runs' output
systemctl list-timers 'home-server-*'    # when the next runs are
cat /var/lib/home-server/last-success    # when a run last succeeded
cat /var/lib/home-server/last-full-success    # when the full run last succeeded
```

## When a run fails

1. Read the output: `journalctl -u home-server-pull -n 200`. Secrets never appear in it (`no_log`).

   The failure mail carries the run's last 50 journal lines as they are, unfiltered, to wherever
   `pull_notify_command` sends them: one more reason every task that handles a secret sets `no_log: true`.
   The mail needs `mailutils`, which the `packages` role adds (#6): until #6 is applied, the notification
   fails too and a failed run shows only in the journal (`systemctl --failed` lists it).
2. A failed run stops where it failed; what it applied before stays applied, and every role is idempotent, so
   the next run carries on.
3. Fix it through a PR. Once merged, `systemctl start home-server-pull`.
4. If you cannot wait for a fix, pin the last good commit (below).

## Pin a commit, and roll back

Set the ref in `/etc/home-server/pull.env` to a **full commit SHA**, never a tag: tags are outside `main`'s
protection, and any writer can create or move one without review. Then run:

```bash
# /etc/home-server/pull.env
HOME_SERVER_REF=<full-commit-sha>
```

```bash
systemctl start home-server-pull-full
```

Write it exactly as shown. The `pull` role and `bootstrap.sh` check the **whole** of `pull.env` against one
strict grammar, and refuse the file, naming the offending line, unless:

- it holds printable ASCII only, with tabs and line feeds: no carriage return (save it with Unix line ends),
  NUL, other control byte or non-ASCII character anywhere, comments included;
- every line is empty, a `#` comment at the start of the line (not ending in `\`), or `KEY=value` with `KEY`
  one of `HOME_SERVER_REPO`, `HOME_SERVER_REF` and `HOME_SERVER_PLAYBOOK` at the start of the line, no space
  around `=`, no `export`, and no whitespace, quote or backslash in the value. No other key: systemd's
  `EnvironmentFile=` overrides the services' `Environment=`, so a stray `LC_ALL`, `PATH` or `PYTHONPATH` line
  would silently change how the run starts;
- every `HOME_SERVER_REF` line, not only the last, is `main` or a full 40-character commit SHA (never empty);
- every `HOME_SERVER_PLAYBOOK` line is a playbook under `playbooks/`, such as `playbooks/site.yml`.

Why the whole file: systemd's `EnvironmentFile=` reads more than these lines. It takes
`HOME_SERVER_REF = v1.2.3` as an assignment, joins a line ending in `\` or an open `"` with the next line, and
ends a line at a bare carriage return, so a line that looks harmless can hide a `HOME_SERVER_REF` that
systemd uses and a line-by-line check never saw.

The `pull` role never overwrites a ref you set there by hand. Set it back to `main` when the fix is merged.
The role's check of a kept ref makes a run with a bad ref (a tag, a short SHA, a line not in that form) fail
and notify you, but it cannot stop the code at that ref from running: ansible-pull checks the ref out and runs
that checkout's own playbook, role and check included, first. Only `bootstrap.sh`'s check, before it clones
anything, and you, by writing only full commit SHAs you have checked, prevent it.
Rolling back a change means reverting its PR on `main`; pinning is for the time in between.

## When ansible-pull itself is broken

A change to the `pull` role or `ansible.cfg` that breaks the run cannot be fixed by the next run. Pin the last
good commit as above and start a run by hand over SSH. If even that fails, run the command from
`/etc/systemd/system/home-server-pull.service` by hand to see the error.

## Cut the host off

The host runs whatever `main` holds, as root ([design: trust boundary](../design/security-model.md#trust-boundary-and-its-preconditions)).
If you suspect `main` or one of its writers is compromised, stop it applying at once, then investigate:

```bash
systemctl disable --now home-server-pull.timer home-server-pull-full.timer
# or keep the timers and pin the last commit you trust:
#   HOME_SERVER_REF=<full-commit-sha> in /etc/home-server/pull.env
```

Re-enable the timers only once `main`'s protection is checked again (the preconditions in the design).

## What never happens

- No agent runs `ansible-pull`, here or anywhere; the timer and you are the only ones.
- Nothing connects into the host to apply changes; the host only pulls from GitHub.
