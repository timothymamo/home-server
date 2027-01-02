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
(`/etc/home-server/restore-pending`), and notifies the maintainer when it fails. The stacks it quiesces are
the Compose projects of
[ADR 0011](../docs/adr/0011-deploy-one-compose-project-per-stack-with-ansible.md).

## Scope

| | In scope | Out of scope |
|---|---|---|
| Copy | `rsync --recursive --links --times --omit-dir-times --modify-window=1 --no-perms --no-owner --no-group --no-devices --no-specials --delete` (issue #155, below; `--archive` before it) of `backup_source`, less the paths of `backup_exclude`, to `backup_destination`, a folder inside the backup share (in this host's own folder, a new one beside the old `<host folder>/config`, [below](#decisions-and-open-questions)), never the share's top; refusing to run when `backup_destination_mount` (the share's mount point, `/mnt/nas/backup`) is not a mount point (`mountpoint -q`), when the destination is missing or not strictly below that mount point (the [destination check](#destination-check) below; the role does not create the destination, the maintainer does once, on the mounted share, [#16](16-cut-over-and-decommission.md#acceptance-criteria)), when the source is empty, or while `/etc/home-server/restore-pending` exists (`backup_restore_marker`) | Snapshots and versioning (restic, D10: a later PRD) |
| Consistency | `backup_quiesce`: the services that write a database (by default InfluxDB, Grafana, the \*arr services, SABnzbd, Plex, Tautulli, Audiobookshelf, speedtest-tracker, Home Assistant and ESPHome), stopped with `docker compose -p <stack> stop <service>` before the copy and restarted after (`docker compose -p <stack> restart <service>`), also when the copy fails (D16 option a); since issue #155 only after a first pass that copies while they run, and since issue #174 that first pass carries `--delete`, and the stopped window is one copy of what changed since it started, within `backup_quiesce_max` seconds (default 300) | Every service's own export; `sqlite3 .backup` (D16 option c) |
| Scheduling | A systemd service and timer, `OnFailure=` the same notification as the pull | cron |
| Restore | `/usr/local/sbin/home-server-restore <source>`: refuses unless the restore marker exists, copies the source into `/srv/appdata` with `rsync --archive --chown=0:0 --chmod=Dgo-w,Do=,Fug-s,Fa-x,Fgo-w,Fo= --numeric-ids --no-devices --no-specials --exclude='/.home-server-executables*'`, less the paths of `backup_exclude` (issue #164: `--exclude-from` a root-only copy of the lines of `BACKUP_EXCLUDE_FILE`, checked with the backup's rule before the target is created or changed; an exception at or under an excluded path refused; the key unset or empty, a warning and nothing left out; an excluded path already in the target kept, closed and owned like any other entry, and an executable under it skipped with a log line) (every entry `root:root`, whoever owns it in the source, and no file with setuid, setgid or an execute bit and nothing writable by group or others, even mid-copy), resets `/srv/appdata` itself to root, `backup_restore_group`, `0750` (rsync gives it the source top folder's mode), makes every entry it already holds `root:root` and closes it the same way, before the copy (so no folder of `/srv/appdata` is open to anyone but root while rsync runs) and again after it over what the copy left (a folder before what it holds, a folder whose `chown -h` fails pruned, refused if one is left), refuses a hard link (a non-folder whose inode has another name) or a device node, FIFO or socket already in `/srv/appdata`, before anything below it is changed and again after each pass, checks before step 4 changes any mode that every owner and group the last step gives (`backup_restore_owner`, `backup_restore_group` and each exception's) is a number or a name `getent` knows, then, while every entry is still `root:root` and no folder is writable by anyone but root, gives every file `a-x,u+rw,g+r,g-w,o=` (`0640`: a restored file's execute bits come only from the two lists), then `u+x,g+x` to each executable listed in `.home-server-executables` (which `home-server-backup` writes at its copy's top, read from a root-only copy of it in a temporary folder under `/run`, never through a symlink; a manifest that is not a regular file, a folder say, is ignored with a log line) or in `backup_restore_executables` (`/etc/home-server/restore-executables`; the role refuses an entry that is absolute, holds a line break, starts with `#` or has an empty, `.` or `..` component) (issue #99), then sets every folder to `2750`, applies the modes of `backup_restore_ownership_exceptions` (checking `mode` against an allow-list and refusing any other: comma-separated clauses each matching `^[ugo]+=[rwX]*$`, none giving `o` write, so no octal, `a`, `+`, `-`, `s` or `t` ([restore](../docs/design/ownership.md#restore), step 5); refusing an exception path that is or passes through a symlink, or whose `realpath` is not under `/srv/appdata`; `find -P` with `chown -h` and `chmod`, never `chown -R` or `chmod -R`; an exception with a mode first strips every execute bit from the files below it, so its mode is the whole mode) and clears setuid and setgid on every regular file, and sets the owners last, in `find -P -depth` passes with `chown -h` (never following a symlink; post-order, a folder after everything it holds, so every folder above an entry is still `root`'s when it is chowned): each entry gets the owner and group of the last exception whose path is it or above it, or `backup_restore_owner`:`backup_restore_group` when none is (issue #102, [ownership plan](../docs/design/ownership.md#restore)) | Removing the marker or starting the stacks (the maintainer, [bootstrap guide](../docs/guides/bootstrap-a-host.md)); the real exception list (the maintainer, #16) |

### Destination check

Before the copy, and before it stops any service, the backup script checks the destination in this order and
exits non-zero, deleting and copying nothing, at the first that fails:

1. `backup_destination_mount` is a mount point (`mountpoint -q`).
2. Both paths resolve: `mount=$(realpath -e -- "$backup_destination_mount")` and
   `dest=$(realpath -e -- "$backup_destination")` (a missing path, a dangling symlink or a loop fails here).
   Neither the role nor the script creates the destination: a missing destination stays a refusal on
   purpose, since a folder created on an unmounted or wrong path would turn a mistake into a copy, and the
   maintainer creates it once on the mounted share
   ([#16](16-cut-over-and-decommission.md#acceptance-criteria)).
   `rsync` is given the resolved `"$dest/"`, never the variable as written.
3. `dest` is strictly below `mount`: it starts with `"$mount/"` and differs from `mount` (a plain string
   prefix test on the resolved paths, so `<mount>X` and `<mount>/<folder>/..` both fail).
4. `dest` is on the share itself: `findmnt -n -f -d backward -P -o TARGET,FSTYPE -T "$dest"` (the last file
   system mounted there, the top of the stack, in one call) gives a `TARGET` equal to `mount`, and an
   `FSTYPE` that is not `autofs` (Decisions).

The script runs the same check again, and refuses when the destination no longer passes it or now resolves
elsewhere (issue #58): after the wait of up to two hours for the ansible-pull lock (Decisions), and, with
`backup_quiesce`, after pass 1 and after the stops (issue #155); and right before the copy that follows, the
stopped-window copy after its listing or, with no service to stop, the one pass (issue #174), on every path,
whether or not services were stopped and files copied again.

As a second layer, `rsync` runs with `--max-delete` set to `backup_max_delete` (default `1000`, the host's
value too, A17; a run that
would delete more stops with an error, and the maintainer looks before raising it once), so a destination
that passed the checks by mistake cannot empty the share.

## Acceptance criteria

- [x] Given the `backup` scenario, then `/usr/local/sbin/home-server-backup` and its service and timer exist,
  the timer runs at `backup_schedule`, and the service has `RequiresMountsFor=` the share's mount point
  (`backup_destination_mount`, never the destination: the unit is world-readable), `TimeoutStopSec=10min`
  and no `KillMode=` (the default `control-group`).
- [x] Given the script run inside the container with a source folder and a destination folder below
  `backup_destination_mount`, a mount point (a tmpfs the container already has, such as `/dev/shm`, or a
  tmpfs the driver adds), then the destination matches the source, a dated log is
  written, and logs older than the retention are removed.
- [x] Given a destination that does not exist, then the script exits non-zero and copies nothing.
- [x] Given a destination that exists but whose `backup_destination_mount` is not a mount point, then the
  script exits non-zero and copies nothing (nothing is written under it).
- [x] Given a destination equal to `backup_destination_mount`, or not below it, then the script exits non-zero
  and copies nothing: the backup share holds other machines' backups, which `--delete` at its top would
  remove.
- [x] Given each of these destinations, which resolve to the mount itself, then the script exits non-zero
  and deletes nothing under `backup_destination_mount` (a file at the mount's top, standing in for another
  machine's backup, is still there): `<mount>/<folder>/..` (`..` back to the top), `<mount>/` (a trailing
  slash), and a symlink below the mount that points to `<mount>` itself.
- [x] Given `<mount>X` as the destination (a sibling folder whose path starts with the mount's path, holding
  a file the source does not), then the script exits non-zero, and that file is still in `<mount>X` and
  nothing under `backup_destination_mount` has changed.
- [x] Given a destination below the mount point whose resolved path lies on another file system than the
  mount (`findmnt -n -f -d backward -P -o TARGET,FSTYPE -T <dest>` does not give the resolved mount, such
  as a second tmpfs mounted below it), then the script exits non-zero and copies nothing.
- [x] Given `backup_max_delete: 2` and a destination holding five files the source does not, then the script
  exits non-zero, logs the failure, and at most two of those files are deleted.
- [x] Given an empty source, then the script exits non-zero and the destination is unchanged.
- [x] Given a non-empty source and the restore marker present, then the script exits non-zero, logs that a
  restore is pending, and the destination is unchanged.
- [x] Given `backup_quiesce` with services, then the script runs pass 1 before it stops any service, stops
  each listed service before the one stopped-window copy and restarts it after it, also when a copy fails,
  logs `stopped for <n> s` once, and never calls `start` (issue #70, issue #155, issue #174) (checked with a
  stub `docker` command on the `PATH` in the container that records its calls).
- [x] Given `backup_quiesce` with services, then pass 1 runs with `--delete --max-delete`, a failure of pass 1
  other than exit 24 ends the run before any service stops, the destination check runs again after the lock,
  after pass 1, after the stops and right before the stopped-window copy, which runs with `--delete
  --max-delete` and the filter merge file, and no `rsync` runs after the restarts (issue #155, issue #174).
- [x] Given a file removed from a folder after pass 1 copied it, then the stopped-window copy deletes its copy;
  given a file only at the destination in a folder unchanged since pass 1, then it stays: the stopped-window
  copy deletes only in the folders that changed, never enters a folder with no changed name in or under it and
  never walks the share's whole tree (issue #174).
- [x] Given `BACKUP_QUIESCE_MAX` and a stopped-window copy still running after that many seconds from the first
  stop, then the script stops it, restarts the services, logs a line naming `BACKUP_QUIESCE_MAX`, removes its
  temporary files and exits non-zero; given a value that is not a whole number of at least 1, then it refuses
  before any stop; the role renders `backup_quiesce_max` (default 300) as `BACKUP_QUIESCE_MAX` (issue #174).
- [x] Given a file pass 1 copied that is rewritten at the same size and modification time before the services
  stop, then the script copies the files changed since pass 1 started again with `--ignore-times`, by a
  recursive `rsync` restricted by filter rules and never `--files-from`, while the services are stopped, and
  the destination holds the new content, for names with a leading `#` or `;`, a backslash, a line break, a
  wildcard, a leading `-` or a trailing space too; given a folder swapped for a symlink to a folder outside the
  source after pass 1, then nothing from outside the source reaches the destination; and the run's temporary
  files are removed on every way out (issue #155).
- [x] Given `BACKUP_EXCLUDE_FILE` holding a rule prefix, a wildcard, a relative path, a `..` component or a
  backslash, or set to a relative path or `-`, then the script exits non-zero before any copy or stop; given a
  list rewritten while the script waits for the pull lock, then the copy and `.home-server-executables` both
  follow the list read after the lock, and the excluded paths are neither copied nor listed (issue #155).
- [x] Given the restore script with `BACKUP_EXCLUDE_FILE` listing a folder (`/plex/Cache/`) and a file without a
  trailing `/` (`/plex/single.db`), then neither is copied into the target while a sibling (`single.db2`) is; an
  excluded path an earlier restore left in the target stays, `0640` and owned like any other file, and an
  executables entry under it is skipped with a log line; the exclude file holding a wildcard, a `.` component or a
  carriage return, or an exception at or under an excluded path, makes the script exit non-zero before the target
  is created or changed; `BACKUP_EXCLUDE_FILE` unset logs a warning and leaves nothing out; and no
  `/run/home-server-restore-exclude.*` is left after a run, failed or not (issue #164).
- [x] Given the restore script run inside the container with the marker present, a source folder holding a
  file, a nested folder and a symlink to a file outside the destination, `backup_restore_owner` and
  `backup_restore_group` set to a test uid and gid, and one exception (`path: traefik`, owner `0`, group `0`),
  then every restored file and folder is owned by the test uid and gid except `traefik` and what is under it
  (root), every folder has the setgid bit, the symlink itself is owned by the test uid and its target outside
  the destination keeps its owner.
- [x] Given the same restore, then no folder under the destination has group write (`find <dest> -type d
  -perm -g+w` lists nothing) except a listed exception, and no regular file has setuid or setgid (a source
  file with mode `4755` is restored without it).
- [x] Given a source whose top folder has mode `0775` and is owned by the test uid, then after the restore the
  destination itself is owner root, group `backup_restore_group`, mode `0750`, and `find <dest> -type d -perm
  -g+w` does not list it.
- [x] Given a source holding a top-level dotfile, then the restored dotfile has the test owner and group.
- [x] Given an exception with an octal mode (`mode: "0700"`), then the script exits non-zero.
- [x] Given an exception with each of the modes `o+w`, `a+w`, `go=rwX`, `u=rwXs` and `u=rwX,o=t`, then the
  script exits non-zero before it copies anything; given `u=rwX,g=rX,o=`, it applies it.
- [x] Given an exception whose path is a symlink in the source (`traefik` a symlink to a folder outside the
  destination), or a path below a symlinked folder, then the script exits non-zero and the symlink's target
  keeps its owner and mode.
- [ ] Given a source holding a device node (made with `mknod` in the container) and a FIFO, then neither is
  created in the destination. The FIFO is proved; the device node only where the container allows `mknod`,
  which the VM's rootless containers do not (the scenario skips that assertion there, so it stays open until
  a run where `mknod` works, such as CI's docker).
- [x] Given the restore script without the marker, then it exits non-zero and copies nothing.
- [x] Given a source whose files are `0600` (as the backup share shows them), then after the restore every
  regular file outside an exception with a mode is `u+rw,g+r,g-w,o=` (`0640`), so the appdata group reads it
  (issue #99).
- [x] Given a source whose `.home-server-executables` lists a file, and `backup_restore_executables` listing
  another, then both are `u+x,g+x` after the restore; an entry that is missing, a folder, a symlink or behind
  one is skipped with a log line and the restore completes; the manifest, and a
  `.home-server-executables.<random>` beside it, are not copied into the destination; a manifest that is a
  symlink is not followed, and one that is a folder is ignored with a log line, copied nowhere, its temporary
  copy under `/run` removed; a source owned by another user than root restores as a root-owned one does.
- [x] Given an exception with a mode (`u=rwX,go=`) over a file the executables lists name, then that file ends
  without an execute bit: the exception's mode is the whole mode.
- [x] Given `backup_restore_executables` with an entry that is absolute, holds a line break, starts with `#` or
  has an empty, `.` or `..` component, then the role fails before it changes anything, naming the entry.
- [x] Given a backup run, then the destination's top holds `.home-server-executables`, listing every regular
  file of the source with an execute bit, and its `rsync --delete` keeps it.
- [x] Then `shellcheck` passes on both scripts (`make lint-core`).
- [x] Converged twice, the second run reports no change.
- [ ] The maintainer's apply: a run started by hand writes a copy and a log on the NAS, the quiesced services
  are back up after it, and a run with the share unmounted fails, notifies, and writes nothing under the
  mount point.

## Milestones

1. [x] The `backup` role and `molecule/backup/`.

## Decisions and open questions

- Decided ([design](../docs/design/decisions.md#decisions-for-the-maintainer)): D10 (rsync first, restic a
  later PRD) and D16(a) (stop the database writers for the copy); `backup_max_delete` is `1000` on the host
  too, the default ([A17](../docs/design/decisions.md#answers-to-the-plans-open-points)).
- InfluxDB's configuration folder (`/etc/influxdb2`), an anonymous volume on the old host and so never
  backed up, is mounted from `${APPDATA}/influxdb2-config` by #12: it is under `backup_source` and in the copy
  like every other appdata folder, written while InfluxDB is stopped (it is in `backup_quiesce`). Nothing in
  this role names it.
- The destination keeps the old layout, and `/srv/appdata` keeps the old relative paths
  ([appdata layout](../docs/design/compose-stacks.md#appdata-layout)), so the copy the old setup made is
  the one the cut-over restores.
- During a reinstall the restore marker, not the empty-source refusal, protects the NAS's copy: once the
  restore has started `/srv/appdata` is no longer empty, and an `rsync --delete` then would remove from the
  NAS every file not yet restored. `bootstrap.sh --host-only` creates the marker and the maintainer removes it
  only after the restore
  ([design: bootstrap](../docs/design/ansible-pull-flow.md#bootstrap-once-per-install-by-the-maintainer)).
- The old setup's appdata, and so the NAS's copy, belongs to uid 1000 (DietPi's default user, the admin user
  on the new host), `root` or the maintainer's own user. A restore, and the cut-over's first one (#16), sets
  its owners with the restore script before the stacks start, or the services cannot write to it after the
  switch ([ownership plan](../docs/design/ownership.md#service-account-and-file-ownership)). The exception
  list's paths follow from the maintainer's inventory of the mini-PC
  ([exceptions](../docs/design/ownership.md#ownership-exceptions)); its gid is the appdata gid, `2001`
  ([A17](../docs/design/decisions.md#answers-to-the-plans-open-points)), and the list itself is the
  maintainer's, in the cut-over (#16).
- The backup share is shared with other machines (the maintainer's inventory): its top holds this host's
  folder, another machine's backup and the NAS's recycle bin. Hence `backup_destination_mount` beside
  `backup_destination`, and the refusal of a destination at or outside the share's top. `RequiresMountsFor=`
  names `backup_destination_mount`, the share's mount: the destination's own name, this host's folder on the
  NAS, is real data, and the unit file is world-readable while `backup.env` is root's alone (issue #58).
- The old backup is `/etc/cron.daily/rsync-nas`, the only job the old host schedules besides DietPi's and
  Debian's own; the cut-over removes it with the reinstall. The copy it made keeps the old layout, which is
  what the cut-over restores from.
- **The first backup after the cut-over and `--max-delete`.** The old backup's folder still holds the
  [unmapped folders](../docs/design/ownership.md#unmapped-folders), which the new host does not restore. A
  first `rsync --delete` into that folder would start deleting them, stop at `backup_max_delete` and fail.
  Decided: the cut-over (#16) points `backup_destination` at a new folder for the new host, inside this
  host's part of the backup share (recommended), so the first backup deletes nothing and completes. If the
  maintainer keeps the old folder instead, the first backup is expected to stop at the cap; the maintainer
  confirms that the NAS snapshot holds the unmapped folders, then raises `backup_max_delete` for one run.
- The backup itself copies as root. It first kept owners and modes (`rsync --archive`); the share stores
  neither, and a restore of a copy the new host made sets both itself, with the same script.
- **Issue #155, after the first nightly run took 2 h 34 min with the database writers stopped throughout**
  ([Backup](../docs/design/ownership.md#backup)): of the issue's four candidates, three are done. The flags
  keep no owner, group, mode or folder time (`--no-perms --no-owner --no-group --omit-dir-times`, with
  `--modify-window=1`), which the share cannot store, so `--archive` did a `chmod`, `chown` or `utime` on
  every file at every run. `backup_exclude` (`/etc/home-server/backup-exclude`, `--exclude-from`, no
  `--delete-excluded`) leaves out Plex's caches, codecs, crash reports and logs and ESPHome's build folder,
  each rebuilt by its service. Two passes: pass 1 with the services running and without `--delete` (a failure
  other than exit 24 stops the run before any service stops), then the destination check, the stops, pass 2
  with `--delete --max-delete`, the restarts: the downtime is pass 2 alone. (Issue #174 replaced pass 2, which
  walked the whole tree on the share with the services stopped for more than ten minutes: pass 1 now carries
  `--delete`, and the stopped window is one copy of the names changed since pass 1 started, deleting only in
  the folders that changed, within `backup_quiesce_max` seconds.) The fourth, the transport (an rsync
  daemon or SSH on the NAS), is deferred: it needs a NAS-side daemon or SSH user, a secret, a new destination
  check and an ADR, and is decided after the host's numbers ([Measure the
  backup](../docs/guides/measure-the-backup.md)).
- **Decided while building milestone 1:**
  - **The settings file is parsed, never sourced.** The role writes `/etc/home-server/backup.env` (root,
    `0600`: it names this host's folder on the NAS) as `KEY=value` lines; both scripts read only their known
    keys, take the value as the rest of the line, unquoted, and refuse any other line, so nothing in it runs
    as shell. A variable of the same name in the environment wins, which is how the scenario runs them.
  - **The backup takes the ansible-pull runs' lock** (`/run/home-server/pull.lock`, waiting up to two hours)
    before it stops a service, and holds it until every stopped service is started again: a pull run's
    `docker compose up` would otherwise start a database writer in the middle of the copy
    ([design](../docs/design/ansible-pull-flow.md#every-run)).
  - **A service that fails to stop aborts the run** before the copy (no copy of a database being written);
    the services already stopped are started again on the way out, and the run fails and notifies. A service
    that fails to start again also fails the run.
  - **`backup_run_timeout`** (default `6h`) is the service's `TimeoutStartSec=`: a hung copy is stopped and
    its services started again, rather than holding the lock and the stopped services for ever. The stop
    has `TimeoutStopSec=10min` (issue #58): starting up to 17 services again takes longer than systemd's
    default 90 s. `KillMode=` stays the default `control-group`, so the stop signal reaches rsync as well as
    the script and the script's trap runs at once; with `mixed` the script would wait for rsync before its
    trap, and the final SIGKILL could land before the services were started again.
  - **The exit handler restarts, never starts** (issue #70): a stop of the unit that lands during
    `docker compose stop` kills the CLI, not the container's stop, so a container may still be stopping when
    the trap runs. `docker compose start` would find it still running, do nothing, and the container would
    then stop and stay down; `docker compose -p <stack> restart <service>` waits for the stop and starts it.
  - **A key taken from the environment is logged** by its name, never its value, by both scripts (issue
    #58), so a run whose settings did not come from `backup.env` says so in the journal.
  - **No device node, socket or FIFO is copied** (`--no-devices --no-specials`, as in the restore, issue
    #58): one a compromised container planted in its appdata never reaches the share.
  - **Accepted risk: the source changes while it is copied.** Only the services of `backup_quiesce` are
    stopped; any other service, or a container that was compromised, may still write to `/srv/appdata`
    during the copy, swapping a file for a symlink or a folder between rsync's listing and its read. rsync
    copies a symlink as a symlink (it never follows one out of the source) and writes only below the
    resolved destination, so the risk is an inconsistent copy of that service's data, not a write outside
    the destination; restic snapshots (D10) are the later answer (issue #58).
  - **Defaults:** `backup_source` and `backup_restore_target` `/srv/appdata`, `backup_destination_mount`
    `/mnt/nas/backup`, `backup_log_dir` a `logs` folder beside the destination (never created: missing, or on
    an unmounted share, the run logs to the journal alone), `backup_log_retention_days` `30`,
    `backup_max_delete` `1000`, `backup_quiesce_max` `300` (issue #174), `backup_schedule` `*-*-* 04:00:00` (after the daily full pull run at 03:00,
    `Persistent=true`), `backup_quiesce` the database writers above, `backup_exclude` (issue #155) Plex's
    `Cache/`, `Codecs/`, `Crash Reports/` and `Logs/` under `/plex/Library/Application Support/Plex Media
    Server/` and ESPHome's `/esphome/config/.esphome/`. `backup_destination` has no default (real
    data, from the secrets backend on the host); `backup_restore_owner` and `backup_restore_group` are empty
    and the restore refuses to run until both are set; the exceptions are empty.
  - **An exception path missing from the source is refused**, like a symlinked one, before the copy, and
    checked again in the restored copy before any owner changes: a typo in the list must not leave a folder
    with the service account's owner unnoticed. An exception's mode keeps a folder's setgid bit (GNU `chmod`
    with a symbolic mode), so `u=rwX,g=rX,o=` gives `2750`, as the
    [restore](../docs/design/ownership.md#restore) steps say.
  - **A restore that stops after the copy began closes the modes** (review round 1): an `EXIT` trap, armed
    before the first change below the target (the pass over the entries already there, which runs before the
    copy since issue #99), sets the
    target back to `root:<backup_restore_group>` `0750`, clears setuid and setgid on regular files and strips
    group and other write from files and folders (never descending into a folder not owned by root, closing a
    root-owned folder that group or others can write before descending into it, and never
    changing a hard link), whatever stopped it short of a `SIGKILL` or a power loss
    (after which the restore must be run again before the marker is removed). Owners stay as copied, and
    folders may stay readable by others until a restore completes. The trap ignores a second `HUP`, `INT` or
    `TERM` while it runs (review round 3). The target itself is set so before the copy too.
  - **Neither script takes `/` as its source** (review round 1): each refuses a source that resolves to `/`
    before its containment checks, which compare each path with one trailing `/`, so `/` cannot slip past.
  - **The destination check and the automount.** On the host `/mnt/nas/backup` is a systemd automount: an
    `autofs` file system, with the cifs mount stacked on it once accessed. `mountpoint -q` is true for the
    `autofs` alone; the guard is `realpath -e` (whose access triggers the mount) and the `findmnt` check.
    util-linux 2.41's `findmnt -T` prints every file system mounted at the path's mount point, in mount order
    (the `autofs`, then the cifs), so a plain `-T` gives two lines and refuses every backup;
    `-f -d backward` gives the top of the stack, whose type must not be `autofs`. The scenario's tmpfs cannot
    stack an `autofs`, so the maintainer runs `findmnt -T /mnt/nas/backup/<folder>` once on the host at the
    cut-over (#16) and checks that the script's form names the cifs mount.
  - **The device node is tested only where `mknod` works.** The VM's rootless containers refuse `mknod`, so
    the scenario asserts the FIFO always and the device node only when it could create one; `--no-devices`
    is the same option for both.
  - **Values to encrypt** (the maintainer, ADR 0015): `backup_destination`, and `backup_log_dir` when the
    host sets one. The example inventory gives a made-up destination and the ownership plan's example
    exceptions; the real list is the cut-over's (#16).
