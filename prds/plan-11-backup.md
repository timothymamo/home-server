# PRD plan-11: Backup of the services' config data

**Status:** Draft
**Issue:** none yet. Opened when the maintainer accepts the plan (issue #2); the file is then renamed
`<n>-backup.md` ([prds/README.md](README.md#migration-plan)).

## Problem

The old daily backup (`/etc/cron.daily/rsync-nas`) copies the services' config data to the NAS while their
databases are being written, passes options that do nothing (`--rsh` to a local copy, a stray `file.txt`), and
reports failure only in a log on the NAS. The cut-over (plan-12) depends on a good copy.

## Outcome

The `backup` role copies `/srv/appdata` to the NAS's backup share every night with `rsync`, after quiescing the
databases, keeps a dated log there for `backup_log_retention_days`, and notifies the maintainer when it
fails.

## Scope

| | In scope | Out of scope |
|---|---|---|
| Copy | `rsync --archive --delete` of `backup_source` to `backup_destination`, refusing to run when the destination is not mounted | Snapshots and versioning (restic, D10: a later PRD) |
| Consistency | `backup_pre_hooks` and `backup_post_hooks` (default: stop and start the InfluxDB container, or an `influx backup` dump) | Every service's own export |
| Scheduling | A systemd service and timer, `OnFailure=` the same notification as the pull | cron |

## Acceptance criteria

- [ ] Given the `backup` scenario, then `/usr/local/sbin/home-server-backup` and its service and timer exist,
  the timer runs at `backup_schedule`, and the service has `RequiresMountsFor=` the destination.
- [ ] Given the script run inside the container with two folders as source and destination, then the
  destination matches the source, a dated log is written, and logs older than the retention are removed.
- [ ] Given a destination that does not exist, then the script exits non-zero without copying.
- [ ] Then `shellcheck` passes on the script.
- [ ] Converged twice, the second run reports no change.
- [ ] The maintainer's apply: a run started by hand writes a copy and a log on the NAS, and a run with the
  share unmounted fails and notifies.

## Milestones

1. [ ] The `backup` role and `molecule/backup/`.

## Decisions and open questions

- D10 (rsync first) of the [design](../docs/design.md#decisions-for-the-maintainer).
- The destination keeps the old layout, so the copy the old setup made is the one the cut-over restores.
