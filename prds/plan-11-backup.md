# PRD plan-11: Backup of the services' config data

**Status:** Draft. Depends on decisions D10 and D16.
**Issue:** none yet. Opened when the maintainer accepts the plan (issue #2); the file is then renamed
`<n>-backup.md` ([prds/README.md](README.md#migration-plan)).

## Problem

The old daily backup (`/etc/cron.daily/rsync-nas`) copies the services' config data to the NAS while their
databases are being written, passes options that do nothing (`--rsh` to a local copy, a stray `file.txt`), and
reports failure only in a log on the NAS. The cut-over (plan-12) depends on a good copy.

## Outcome

The `backup` role ([ADR 0009](../docs/adr/0009-configure-the-host-with-ansible-roles.md)) copies
`/srv/appdata` to the NAS's backup share every night with `rsync`, after stopping the services that write a
database (D16) and starting them again after, keeps a dated log there for `backup_log_retention_days`, refuses
to copy into an unmounted destination or from an empty source, or while a restore is pending
(`/etc/home-server/restore-pending`), and notifies the maintainer when it fails. The
stacks it quiesces are the Compose projects of [ADR 0011](../docs/adr/0011-deploy-one-compose-project-per-stack-with-ansible.md).

## Scope

| | In scope | Out of scope |
|---|---|---|
| Copy | `rsync --archive --delete` of `backup_source` to `backup_destination`, refusing to run when the destination is missing or is not a mount point (`mountpoint -q`), when the source is empty, or while `/etc/home-server/restore-pending` exists (`backup_restore_marker`) | Snapshots and versioning (restic, D10: a later PRD) |
| Consistency | `backup_quiesce`: the services that write a database (by default InfluxDB, Grafana, the \*arr services, SABnzbd, Plex, Tautulli, Audiobookshelf, speedtest-tracker, Home Assistant and ESPHome), stopped with `docker compose -p <stack> stop <service>` before the copy and started after, also when the copy fails (D16 option a) | Every service's own export; `sqlite3 .backup` (D16 option c) |
| Scheduling | A systemd service and timer, `OnFailure=` the same notification as the pull | cron |

If the maintainer picks D16's option (b) instead, `backup_quiesce` holds only InfluxDB, this PRD's outcome
says that SQLite copies may be inconsistent, and the design's defect 6 is marked fixed only in part.

## Acceptance criteria

- [ ] Given the `backup` scenario, then `/usr/local/sbin/home-server-backup` and its service and timer exist,
  the timer runs at `backup_schedule`, and the service has `RequiresMountsFor=` the destination.
- [ ] Given the script run inside the container with a source folder and a destination that is a mount point
  (a tmpfs the container already has, such as `/dev/shm`, or a tmpfs the driver adds), then the destination matches the source, a dated log is
  written, and logs older than the retention are removed.
- [ ] Given a destination that does not exist, then the script exits non-zero and copies nothing.
- [ ] Given a destination that exists but is not a mount point, then the script exits non-zero and copies
  nothing (nothing is written under it).
- [ ] Given an empty source, then the script exits non-zero and the destination is unchanged.
- [ ] Given a non-empty source and the restore marker present, then the script exits non-zero, logs that a
  restore is pending, and the destination is unchanged.
- [ ] Given `backup_quiesce` with services, then the script stops each listed service before `rsync` and starts
  it after, and starts it again when `rsync` fails (checked with a stub `docker` command on the `PATH` in the
  container that records its calls).
- [ ] Then `shellcheck` passes on the script.
- [ ] Converged twice, the second run reports no change.
- [ ] The maintainer's apply: a run started by hand writes a copy and a log on the NAS, the quiesced services
  are back up after it, and a run with the share unmounted fails, notifies, and writes nothing under the
  mount point.

## Milestones

1. [ ] The `backup` role and `molecule/backup/`.

## Decisions and open questions

- D10 (rsync first) and D16 (backup consistency: stop the database writers, recommended) of the
  [design](../docs/design.md#decisions-for-the-maintainer).
- The destination keeps the old layout, and `/srv/appdata` keeps the old relative paths
  ([appdata layout](../docs/design.md#appdata-layout)), so the copy the old setup made is the one the cut-over
  restores.
- During a reinstall the restore marker, not the empty-source refusal, protects the NAS's copy: once the
  restore has started `/srv/appdata` is no longer empty, and an `rsync --delete` then would remove from the
  NAS every file not yet restored. `bootstrap.sh --host-only` creates the marker and the maintainer removes it
  only after the restore ([design: bootstrap](../docs/design.md#bootstrap-once-per-install-by-the-maintainer)).
- The old setup's appdata, and so the NAS's copy, belongs to uid 1000. A restore, and the cut-over's first one
  (plan-12), `chown`s it to the services' account (plan-02) before the stacks start, or the services cannot
  write to it after the switch.
