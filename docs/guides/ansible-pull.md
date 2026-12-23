# How ansible-pull runs

How the host keeps itself in step with `main`, where to look when it does not, and how to hold it at a known
commit. Planned: the `pull` role arrives with [plan-01](../../prds/plan-01-bootstrap-and-ansible-pull.md); the
decision is [ADR 0010](../adr/0010-sync-the-host-with-ansible-pull-and-no-control-machine.md) and the full
design is in [the design](../design.md#the-ansible-pull-flow).

## What runs, and when

| Unit | When | What |
|---|---|---|
| `home-server-pull.timer` | 5 minutes after boot, then every 30 minutes (up to 5 minutes' random delay) | Starts `home-server-pull.service` |
| `home-server-pull.service` | From the timer, or by hand | `ansible-pull` of `playbooks/site.yml` from the ref in `/etc/home-server/pull.env`, only if a new commit arrived |
| `home-server-pull-full.timer` | Once a day | The same run without `--only-if-changed`, which puts back anything that drifted |
| `home-server-pull-failure.service` | When a run fails | Notifies you (mail by default) |

A merged PR reaches the host within about half an hour. Runs never overlap.

## Everyday commands (on the host, as root)

```bash
systemctl start home-server-pull         # apply now, if main has a new commit
systemctl start home-server-pull-full    # apply now, whatever changed
journalctl -u home-server-pull -n 100    # the last run's output
systemctl list-timers 'home-server-*'    # when the next runs are
cat /var/lib/home-server/last-success    # when a run last succeeded
```

## When a run fails

1. Read the output: `journalctl -u home-server-pull -n 200`. Secrets never appear in it (`no_log`).
2. A failed run stops where it failed; what it applied before stays applied, and every role is idempotent, so
   the next run carries on.
3. Fix it through a PR. Once merged, `systemctl start home-server-pull`.
4. If you cannot wait for a fix, pin the last good commit (below).

## Pin a commit, and roll back

Set the ref in `/etc/home-server/pull.env` to a tag or a commit, then run:

```bash
# /etc/home-server/pull.env
HOME_SERVER_REF=<tag-or-commit>
```

```bash
systemctl start home-server-pull-full
```

The `pull` role never overwrites a ref you set there by hand. Set it back to `main` when the fix is merged.
Rolling back a change means reverting its PR on `main`; pinning is for the time in between.

## When ansible-pull itself is broken

A change to the `pull` role or `ansible.cfg` that breaks the run cannot be fixed by the next run. Pin the last
good commit as above and start a run by hand over SSH. If even that fails, run the command from
`/etc/systemd/system/home-server-pull.service` by hand to see the error.

## What never happens

- No agent runs `ansible-pull`, here or anywhere; the timer and you are the only ones.
- Nothing connects into the host to apply changes; the host only pulls from GitHub.
