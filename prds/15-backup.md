# PRD #15: Backup of the services' config data

**Status:** Draft
**Issue:** [#15](https://github.com/timothymamo/home-server/issues/15)

## Problem

The old daily backup (`/etc/cron.daily/rsync-nas`) copies the services' config data to the NAS while their
databases are being written, passes options that do nothing (`--rsh` to a local copy, a stray `file.txt`), and
reports failure only in a log on the NAS. The cut-over (#16) depends on a good copy.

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
| Copy | `rsync --archive --delete` of `backup_source` to `backup_destination`, a folder inside the backup share (this host's own folder, as the old `<host folder>/config`), never the share's top; refusing to run when `backup_destination_mount` (the share's mount point, `/mnt/nas/backup`) is not a mount point (`mountpoint -q`), when the destination is missing or not below that mount point, when the source is empty, or while `/etc/home-server/restore-pending` exists (`backup_restore_marker`) | Snapshots and versioning (restic, D10: a later PRD) |
| Consistency | `backup_quiesce`: the services that write a database (by default InfluxDB, Grafana, the \*arr services, SABnzbd, Plex, Tautulli, Audiobookshelf, speedtest-tracker, Home Assistant and ESPHome), stopped with `docker compose -p <stack> stop <service>` before the copy and started after, also when the copy fails (D16 option a) | Every service's own export; `sqlite3 .backup` (D16 option c) |
| Scheduling | A systemd service and timer, `OnFailure=` the same notification as the pull | cron |
| Restore | `/usr/local/sbin/home-server-restore <source>`: refuses unless the restore marker exists, copies the source into `/srv/appdata` with `rsync --archive --no-devices --no-specials`, resets `/srv/appdata` itself to root, `backup_restore_group`, `0750` (rsync gives it the source top folder's owner and mode), sets the owners below it with `find /srv/appdata -mindepth 1 -exec chown -h ... {} +` (never following a symlink) to `backup_restore_owner`:`backup_restore_group`, sets every folder to `2750` and takes group and other write from every file, applies `backup_restore_ownership_exceptions` (refusing an octal `mode`, one matching `^[0-7]+$`: a mode is symbolic, with `X`; refusing an exception path that is or passes through a symlink, or whose `realpath` is not under `/srv/appdata`; `find -P` with `chown -h` and `chmod`, never `chown -R` or `chmod -R`), then clears setuid and setgid on every regular file ([ownership plan](../docs/design/ownership.md#restore)) | Removing the marker or starting the stacks (the maintainer, [bootstrap guide](../docs/guides/bootstrap-a-host.md)); the real exception list (the maintainer, #16) |

## Acceptance criteria

- [ ] Given the `backup` scenario, then `/usr/local/sbin/home-server-backup` and its service and timer exist,
  the timer runs at `backup_schedule`, and the service has `RequiresMountsFor=` the destination.
- [ ] Given the script run inside the container with a source folder and a destination folder below
  `backup_destination_mount`, a mount point (a tmpfs the container already has, such as `/dev/shm`, or a
  tmpfs the driver adds), then the destination matches the source, a dated log is
  written, and logs older than the retention are removed.
- [ ] Given a destination that does not exist, then the script exits non-zero and copies nothing.
- [ ] Given a destination that exists but whose `backup_destination_mount` is not a mount point, then the
  script exits non-zero and copies nothing (nothing is written under it).
- [ ] Given a destination equal to `backup_destination_mount`, or not below it, then the script exits non-zero
  and copies nothing: the backup share holds other machines' backups, which `--delete` at its top would
  remove.
- [ ] Given an empty source, then the script exits non-zero and the destination is unchanged.
- [ ] Given a non-empty source and the restore marker present, then the script exits non-zero, logs that a
  restore is pending, and the destination is unchanged.
- [ ] Given `backup_quiesce` with services, then the script stops each listed service before `rsync` and starts
  it after, and starts it again when `rsync` fails (checked with a stub `docker` command on the `PATH` in the
  container that records its calls).
- [ ] Given the restore script run inside the container with the marker present, a source folder holding a
  file, a nested folder and a symlink to a file outside the destination, `backup_restore_owner` and
  `backup_restore_group` set to a test uid and gid, and one exception (`path: traefik`, owner `0`, group `0`),
  then every restored file and folder is owned by the test uid and gid except `traefik` and what is under it
  (root), every folder has the setgid bit, the symlink itself is owned by the test uid and its target outside
  the destination keeps its owner.
- [ ] Given the same restore, then no folder under the destination has group write (`find <dest> -type d
  -perm -g+w` lists nothing) except a listed exception, and no regular file has setuid or setgid (a source
  file with mode `4755` is restored without it).
- [ ] Given a source whose top folder has mode `0775` and is owned by the test uid, then after the restore the
  destination itself is owner root, group `backup_restore_group`, mode `0750`, and `find <dest> -type d -perm
  -g+w` does not list it.
- [ ] Given a source holding a top-level dotfile, then the restored dotfile has the test owner and group.
- [ ] Given an exception with an octal mode (`mode: "0700"`), then the script exits non-zero.
- [ ] Given an exception whose path is a symlink in the source (`traefik` a symlink to a folder outside the
  destination), or a path below a symlinked folder, then the script exits non-zero and the symlink's target
  keeps its owner and mode.
- [ ] Given a source holding a device node (made with `mknod` in the container) and a FIFO, then neither is
  created in the destination.
- [ ] Given the restore script without the marker, then it exits non-zero and copies nothing.
- [ ] Then `shellcheck` passes on both scripts.
- [ ] Converged twice, the second run reports no change.
- [ ] The maintainer's apply: a run started by hand writes a copy and a log on the NAS, the quiesced services
  are back up after it, and a run with the share unmounted fails, notifies, and writes nothing under the
  mount point.

## Milestones

1. [ ] The `backup` role and `molecule/backup/`.

## Decisions and open questions

- Decided ([design](../docs/design/decisions.md#decisions-for-the-maintainer)): D10 (rsync first, restic a
  later PRD) and D16(a) (stop the database writers for the copy).
- The destination keeps the old layout, and `/srv/appdata` keeps the old relative paths
  ([appdata layout](../docs/design/compose-stacks.md#appdata-layout)), so the copy the old setup made is the one the cut-over
  restores.
- During a reinstall the restore marker, not the empty-source refusal, protects the NAS's copy: once the
  restore has started `/srv/appdata` is no longer empty, and an `rsync --delete` then would remove from the
  NAS every file not yet restored. `bootstrap.sh --host-only` creates the marker and the maintainer removes it
  only after the restore ([design: bootstrap](../docs/design/ansible-pull-flow.md#bootstrap-once-per-install-by-the-maintainer)).
- The old setup's appdata, and so the NAS's copy, belongs to uid 1000 (DietPi's default user, the admin user
  on the new host), `root` or the maintainer's own user. A restore, and the cut-over's first one (#16), sets
  its owners with the restore script before the stacks start, or the services cannot write to it after the
  switch ([ownership plan](../docs/design/ownership.md#service-account-and-file-ownership)). The exception
  list's paths follow from the maintainer's inventory of the mini-PC
  ([exceptions](../docs/design/ownership.md#ownership-exceptions)); its real gid is the maintainer's, in the
  cut-over (#16).
- The backup share is shared with other machines (the maintainer's inventory): its top holds this host's
  folder, another machine's backup and the NAS's recycle bin. Hence `backup_destination_mount` beside
  `backup_destination`, and the refusal of a destination at or outside the share's top. `RequiresMountsFor=`
  names the destination, which systemd resolves to the share's mount.
- The old backup is `/etc/cron.daily/rsync-nas`, the only job the old host schedules besides DietPi's and
  Debian's own; the cut-over removes it with the reinstall. The copy it made keeps the old layout, so
  `backup_destination` is the same folder and the new backup's first run replaces it in place.
- The backup itself copies as root and keeps owners and modes (`rsync --archive`), so a later restore of a
  copy the new host made needs only the same script.
