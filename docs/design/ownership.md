# Service account and file ownership

How every service keeps working after the migration, when the files it reads and writes change hands. It
follows decision [D15](decisions.md#decisions-for-the-maintainer): the admin user is not in the `docker` group,
and `PUID`/`PGID` is a dedicated service account, never the admin user. Every name and number on this page is
a variable with an example value. The uid and gid numbers are decided, and the host uses the example ones
([A17](decisions.md#answers-to-the-plans-open-points)); the exception list comes from the maintainer's
inventory of the mini-PC, which is read-only input, never committed, and is filled in during the cut-over
([#16](../../prds/16-cut-over-and-decommission.md)).

## Today

On the old setup, as the maintainer's inventory of the mini-PC shows it (read-only input; only its generic
facts are written here):

- The NAS's two CIFS shares are mounted with `uid=` and `gid=` set to DietPi's default user (`dietpi`, uid
  1000 on DietPi), with `forceuid` and `forcegid`, `vers=3.0`, `_netdev` and a credentials file in a user's
  home. Every file on both shares shows that owner and the modes `0755`, whatever the NAS stores.
- Most folders under the old `config/` folder belong to that uid 1000: the services with `PUID=1000`, and
  InfluxDB, whose image runs as its own `influxdb` user, also uid 1000. Others belong to `root` (the images
  that run as root: Traefik, Home Assistant, ESPHome, fail2ban-ui, part of Audiobookshelf and Notifiarr),
  to an image's own fixed uid (Grafana's `472`, set by its `user:`; `911`, the linuxserver images' default
  user, in the `fail2ban-lsio` folder the fail2ban service mounts, since that service sets no `PUID`; the
  `fail2ban` folder is unmapped), or to the maintainer's own account (part
  of Home Assistant's folder, copied by hand). Authelia runs with `user: "1000:1000"` written into the
  Compose file.
- The folder also holds data of services that are not in the old Compose file (about a dozen: tools tried and
  removed, the commented-out MQTT broker and Zigbee bridge, an earlier reverse proxy and fail2ban
  configuration) and runtime leftovers. None of it is mounted by a service today
  ([unmapped folders](#unmapped-folders)).
- On Debian the first user the installer creates gets uid 1000 too: on the new host that is the admin user.
  Restored as they are, the files the services own today would belong to the admin user, and the services,
  running as the new service account, could not write to them. The same holds for any service that runs as
  uid 1000 by its image or its `user:` (InfluxDB, Authelia): on the new host it would run as the admin
  user's uid, so each gets `user: "${PUID}:${PGID}"` in its stack (#11, #12).

## Accounts and groups

The `users` role ([#6](../../prds/6-base-host-users-ssh-packages.md)) creates:

| What | Variable | Example | Rule |
|---|---|---|---|
| The service account (`PUID`) | `users_service_name`, `users_service_uid` | `svc-home`, `2000` | A fixed uid, the same on every reinstall, so restored files keep matching it; no login shell, no `sudo`, not in `docker`; never the admin user's uid |
| Its primary group (`PGID`) | `users_service_gid` | `2000` | A fixed gid; never one of the admin user's groups, so the admin user cannot read the secret files a stack renders `root:<PGID>` `0640` ([Compose stacks](compose-stacks.md#compose-stacks)). The role refuses it, and `docker` (D15), in `users_admin_groups`, and removes the admin user from both if it is a member |
| The appdata group | `users_appdata_group`, `users_appdata_gid` | `appdata`, `2001` | A fixed gid, different from `PGID`; the admin user is a member, the service account is not. It is how the admin user reads the services' data without `sudo` |

The numbers are decided ([A17](decisions.md#answers-to-the-plans-open-points)): the service account is
`2000`:`2000` and the appdata gid `2001`, the example values, on the host too. They are not real data, so
they stay in plain text in `inventories/home/`. They clear
the old host's uids and gids (`1000`, `1001`). The rules they were chosen by, which any later change must
keep:

- Outside Debian's system range (`0` to `999`, where the packages' accounts and groups such as `docker`,
  `render`, `video` and `dialout` are allocated) and not `1000` (the admin user, the first account the
  installer creates). A number from `2000` up stays clear of the accounts `adduser` hands out next.
- Not a uid any image on the host runs as or owns files with: `0`, `472` (Grafana), `911` (the linuxserver
  images' default user), `1000` (InfluxDB's image user, DietPi's default user), `1883` (Mosquitto, whose
  appdata is on the NAS copy), and Telegraf's (#12). A service account that shared one of them would own, or
  be readable by, another image's files.
- `472` and `911` lie in Debian's dynamic range for system accounts and groups (`100` to `999`), where a
  package installed later could be given either as its own uid or gid and so own, or read, the image's
  folder. The `users` role reserves both: it creates a locked system account with a `nologin` shell, and a
  system group, for each (example names `img-grafana`, `472`, and `img-lsio`, `911`), so
  `getent passwd 472 911` and `getent group 472 911` name only those
  ([#6](../../prds/6-base-host-users-ssh-packages.md#acceptance-criteria)).
- Not the uid or gid of an account the old host had: a file copied from it by hand keeps that number, and on
  the new host it must name nobody, so the restore's owners are the only ones that count.
- `users_service_gid` and `users_appdata_gid` differ.

The `compose_stacks` role sets every stack's `PUID` and `PGID` in `.env` from the same values (passed through
the inventory, since a role reads only its own variables), and its scenario asserts they differ from the admin
user's uid and groups. Authelia and InfluxDB, which run as uid 1000 today (by `user:` and by their image),
run as `${PUID}:${PGID}` instead, so their folders follow the default rule. Services whose image runs as root
or as a fixed uid of its own (Traefik, Grafana, Home Assistant, ESPHome, fail2ban and its UI) do not use
`PUID`: the folders where that matters are the [exceptions](#ownership-exceptions) below. wg-easy, gluetun,
Audiobookshelf and Notifiarr run as root too, and root writes a folder whoever owns it, so the default owner
serves them.

## Appdata

- `/srv/appdata` itself: owner root, group `users_appdata_group`, mode `0750`, so the admin user can list it
  and no other user can.
- Every folder under it: owner `users_service_uid`, group `users_appdata_gid`, mode `2750`: the setgid bit,
  so files the services create inherit the appdata group, and the group can read but **never write**. Files
  take the service's own umask (`022` in most images), which gives the group read access and no more. A
  folder is `2755` only where a service that is neither its owner nor in its group must read it, and only as
  a listed [exception](#ownership-exceptions); no folder under `/srv/appdata` has group write except a listed
  exception.
- The maintainer accepted this read access, with the [exceptions](#ownership-exceptions) below
  ([A2](decisions.md#answers-to-the-plans-open-points)).
- The admin user reads through the group and changes anything with `sudo`, never directly. Group write would
  let the admin user, or anything running as it, change a service's configuration without the password: Home
  Assistant's configuration, for one, can run commands in a privileged container on the host network, so
  write access to its folder is root on the host.
- The appdata holds secrets of its own (Authelia's configuration, Home Assistant's `secrets.yaml`, the \*arr
  API keys): reading it through the group is the access the maintainer asked for, and it is why the admin
  user's password-protected `sudo` and D15 still matter. A folder whose files must not be group-readable is
  an exception with its own mode.

## NAS mounts

The `mounts` role ([#9](../../prds/9-nas-mounts.md)) sets the owner and modes of each share in its CIFS
options, since a CIFS share without Unix extensions shows every file with the mount's owner and modes:

| Share | Mount point | `uid` | `gid` | `file_mode` | `dir_mode` | Why |
|---|---|---|---|---|---|---|
| Data | `/mnt/nas/data` | `users_service_uid` (`2000`) | `users_appdata_gid` (`2001`) | `0664` | `0775` | The media services write as `PUID`; the admin user reads and writes through the group |
| Backup | `/mnt/nas/backup` | `0` | `0` | `0600` | `0700` | Only root's backup and restore touch it: it holds every service's appdata, secrets included |

Each entry of `mounts_shares` carries `uid`, `gid`, `file_mode` and `dir_mode`, set in the inventory from the
`users` values; the role writes them into the unit's `Options=` beside `credentials=`, with `forceuid` and
`forcegid`, as the old mounts have: if the NAS ever offers Unix extensions, the client still shows these
owners instead of the server's. It adds `nosuid` and `nodev`, so no setuid program or device node on the NAS
takes effect on the host. The SMB dialect stays an option of the share (`vers=3.0` today).

What the inventory shows of the shares' contents, and what follows:

- **Data share.** Its top holds the media folder the old setup mounted as `/home/<user>/nas/data`, and the
  NAS's recycle-bin folder. `${MEDIA_ROOT}` is therefore that folder inside the mount point
  (`/mnt/nas/data/<folder>`, a value of the inventory), not the mount point itself.
- **Backup share.** It is shared with other machines: its top holds this host's folder, another machine's
  backup and the NAS's recycle-bin folder. The backup writes only inside this host's folder
  (`backup_destination`), never at the share's top, because its `rsync --delete` would remove everything
  else there; it keeps no owner or mode there, which the share could not store ([Backup](#backup)) ([#15](../../prds/15-backup.md)). The cut-over points `backup_destination` at a new folder for
  the new host rather than the old `<host folder>/config` ([unmapped folders](#unmapped-folders)).

## Backup

The nightly backup (`home-server-backup`, [#15](../../prds/15-backup.md)) copies `/srv/appdata` into this
host's folder on the backup share. The share stores none of what `/srv/appdata` holds besides names, contents,
file times and symlinks: every file shows as `root:root` `0600` and every folder `0700` ([NAS
mounts](#nas-mounts)), whatever the copy asks. Since [#155](https://github.com/timothymamo/home-server/issues/155)
the copy asks for nothing more:

- **The flags.** `--recursive --links --times --omit-dir-times --modify-window=1 --no-perms --no-owner
  --no-group --no-devices --no-specials`, where #15 used `--archive` (`-rlptgoD`) and `--numeric-ids`. With
  `--archive`, rsync compared each file's owner, group, mode and each folder's time with the source's, found
  them different on the share at every run, and tried a `chown`, `chmod` or `utime` over the network for
  every one of them: on an unchanged tree of tens of thousands of files, that work was the run. Without them a
  rerun compares names, sizes and modification times and, for an unchanged file, does nothing.
  `--modify-window=1` lets a file time the share stores with less precision than ext4 count as equal, so a
  file is not copied again for a fraction of a second. Symlinks stay symlinks (`--links`), as before.
- **The restore never used what the flags drop.** It sets every owner and mode itself
  ([Restore](#restore), steps 2 to 6: `--chown=0:0`, every file `0640`, every folder `2750`, the
  exceptions, then the owners), and it gives execute bits back only from `.home-server-executables` and
  `backup_restore_executables` (step 4), because the share never kept one. Folder times were never kept on the
  share either; a restored folder has the time of its restore, which no service reads.
- **The excludes.** `backup_exclude` lists paths under `/srv/appdata` that the backup leaves out, written to
  `/etc/home-server/backup-exclude` (root, `0600`) and given to pass 1 with `--exclude-from`. By
  default: Plex's `Cache/`, `Codecs/`, `Crash Reports/` and `Logs/` (under `plex/Library/Application
  Support/Plex Media Server/`) and ESPHome's build folder `esphome/config/.esphome/`. Each is safe to lose:
  Plex rebuilds its caches and downloads its codecs again, crash reports and logs are of no use after a
  restore, and ESPHome rebuilds its toolchains and firmware at the next compile. Each entry is a literal path
  anchored at `/srv/appdata`'s top (a folder ends with `/`; no wildcard, no empty, `.` or `..` component),
  which the role and the script both check, so the script can leave exactly those paths out of
  `.home-server-executables`. The script reads the list after it takes the pull lock, before any copy and any
  stop: it refuses an exclude file whose own path is not absolute (rsync reads `-` as standard input), copies
  the checked lines to a root-only file of the run, which pass 1 reads, and keeps the same checked lines
  for the manifest and the stopped-window copy's rules, so a list an ansible-pull run rewrites while the backup waits for
  the lock cannot make the copy and the manifest disagree.
  The copy has no `--delete-excluded`: an excluded path already on the NAS stays there, untouched, so an
  exclude only ever narrows what a copy copies or deletes. The old copies from before #155 therefore stay on
  the NAS until the maintainer removes them once by hand ([Measure the backup](../guides/measure-the-backup.md),
  step 4), which frees their space. A restore never brings them back (#164): it reads the same exclude file,
  with the same check and the same messages, and leaves those paths out of its copy ([Restore](#restore),
  steps 1 and 2).
- **Pass 1 and the stopped window.** When `backup_quiesce` names services, pass 1 copies the whole tree with
  every service running, with `--delete --max-delete=<backup_max_delete>`: it moves nearly all of a night's
  changes, deletes at the NAS what is gone from `/srv/appdata`, and is the run's one walk of the share's copy
  (the stopped window's listing walks `/srv/appdata` once more, on the host's local disk). A failure of pass 1 ends the run before any service stops (exit 25, `--max-delete` reached,
  with the message the one pass gives); exit 24 (files that vanished while rsync read them, a running
  service's temporary files) is logged and the run goes on. The destination check runs again, the services
  stop, the check runs once more, and one stopped-window copy takes what changed since pass 1 started: it
  copies again, with `--ignore-times`, every file and symlink changed since, and deletes, with `--delete
  --max-delete=<backup_max_delete>`, the files and symlinks gone from every folder changed since; it never
  enters a folder with no changed name in or under it, and never walks the share's whole tree. The services restart right after it, before the manifest is written, and the restart logs
  `the services were stopped for <n> s`. Until #174 a second pass walked the whole tree again with the
  services stopped, for its `--delete`: on the CIFS share the destination's walk alone took minutes whatever
  changed, and the services stayed down for more than ten minutes. Why the copy again with
  `--ignore-times`: pass 1 gives each copy the modification time rsync read before it read the file, and rsync
  compares times in whole seconds (`--modify-window=1` widens that to one second either way), so a database a
  service wrote in place during pass 1, at the same size and within that window, would look unchanged to a
  quick check and keep its torn copy.
  - *Which names.* The script notes the time before pass 1 starts, less 2 seconds for the whole seconds of the
    clock and of the file times. After the stops, `find -P` lists the files, symlinks and folders of the source
    whose modification or change time is later: a write during pass 1 sets a file's change time, which no
    service can set back, and a name added, removed or renamed in a folder sets the folder's (a SQLite `-wal`
    file a service removes at its stop, after pass 1 copied it, is such a name). It follows no symlink and
    skips the excluded paths: a walk of the source, on the local disk (seconds on ext4, in proportion to the
    tree). A second `find -P` lists the names directly in each changed folder; a changed folder that vanished
    in between is dropped from it (and logged), and any other error of either listing fails the run. The
    folders' `+` rules (below) are written only after the second listing, and none for a folder that is gone
    by then or no longer a folder (renamed or moved away, removed, or replaced by a file or a symlink): its
    parent's `P` rules keep its copy at the NAS until the next night's pass 1. A folder that a service not in
    `backup_quiesce` renames after that check and before the copy reads it still has its old name's `+` rule,
    so the copy deletes the old name's copy and hides the new name, and the NAS lacks that data until the next
    night's pass 1: keep a service that renames its data folders in `backup_quiesce`. The change
    time covers a write through `write()` and a write fault on a clean mapped page. A service that writes
    again through a shared mapping (`MAP_SHARED`) to a page already dirty before pass 1 may leave the file its
    older times: a narrow window, as the kernel writes such pages back within about 30 seconds. No service of
    today's stacks is known to write so (SQLite writes through `write()`); add such a service's folder to the
    stopped window only with care. A folder renamed or moved during pass 1 keeps its old name at the NAS (the
    stopped window deletes no folder but one the source replaced with a file of the same name before its
    listing, below) and its new name is created there empty: the files that moved
    in with it keep their own times and are not copied. The next night's pass 1 removes the old name and
    copies the new one's unchanged contents, so until then the NAS holds that data under the old name.
  - *How they are copied.* Not by replaying the names: a stored name read back through the kernel would follow
    a folder a service swapped for a symlink after the listing, out of the source. The copy is a recursive
    rsync with pass 1's flags, restricted by filter rules in a NUL-separated merge file (`--from0
    --filter='merge <file>'`), first match winning, the sender side choosing what is sent and the receiver
    side what `--delete` may remove: the checked excludes first (`- /<path>`, neither sent nor deleted); `+
    /<file>` for every changed file and symlink and `+ /<folder>/` for every changed folder and every folder
    above a changed name that is still a folder after the second listing, the only folders the copy enters; `- /<folder>/<name>` for every unchanged name
    directly in a changed folder (neither sent nor deleted); `P /<folder>/*` (protect: the receiver side alone)
    for every other folder the copy enters, so nothing in it is deleted; `P /<folder>/*/` for every changed
    folder (`P /*/` for the top), which matches only a folder at the NAS, so no folder gone from a changed
    folder is deleted in the stopped window (a folder the source replaced with a file of the same name before
    the first listing is still replaced: the file's `+` rule matches first); then `H *` (hide: the sender side alone). So `--delete`
    removes only files and symlinks gone from a changed folder (a SQLite `-wal`), a folder gone from it waits
    for the next night's pass 1, and, as there is no `--delete-excluded`, never an excluded path. rsync's recursion with `--links` never enters a symlink. A
    folder swapped for a symlink is not descended into and, as its `+ /<folder>/` rule matches only a folder, is
    not copied as a folder. Every pattern starts with `/`, so no name reads as a comment or a rule prefix; a
    pattern that holds `*`, `?` or `[` has each `\`, `*`, `?` and `[` of a name escaped by a `\`, and one
    without them is literal, so each rule matches exactly its one name (or, with the `/*` the script adds, the
    names directly in its one folder), a line break, a leading `-` or a trailing space included.
  - *When.* The copy runs on every path, also when nothing changed (logged). The destination check runs once
    more after the rules are written, right before the copy. A list of more than 5000 files is logged as a
    warning naming the count: the services stay stopped while rsync matches every name against that many
    rules, so such a night's numbers go on #155. Exit 24 is logged; any other failure of the copy fails the
    run, the services restarted.
  - *The time limit.* The stopped window, from the first stop to the end of the copy, lasts at most
    `backup_quiesce_max` seconds (`BACKUP_QUIESCE_MAX`, by default 300: on the host the stopped window once
    copied 184 files in 28 s, and the limit still bounds how long `proxy` and `monitoring` find the services
    gone), plus the one `docker compose stop` in progress when it passes: a stop is not interrupted, but the
    limit is checked after each one and no further service is stopped past it. The listings, the destination
    checks in the window (`mountpoint`, `realpath -e`, `findmnt`) and the copy run under `timeout` with the
    seconds left, which sends `TERM` to the whole process group at the limit (and `KILL` to the command 10 s
    later if it ignores `TERM`; a process it started that ignores `TERM` is not waited for, and gets no copy of
    the pull lock, so it cannot hold the lock past the run); the run then logs a line naming `BACKUP_QUIESCE_MAX` and the limit and fails, the services
    restarted and the temporary files removed. A value that is not a whole number of at least 1 is refused
    before any stop. The limit relies on the stopped command dying: it holds only while the backup share is
    mounted `soft`, the CIFS default, which `roles/mounts` keeps (it writes no `hard`). On a `hard` mount a
    process waiting on a hung NAS retries without end and may sleep where no signal reaches it, and `timeout`
    waits for it, so a `hard` option on the backup share would let a hung NAS keep the services stopped.

  With `backup_quiesce` empty the copy is one pass of the whole tree with `--delete --max-delete`. The
  services are down for the stopped window alone: one listing of the source on the local disk, then a copy
  that has little to copy, never enters a folder with no changed name in or under it and never walks the
  share's whole tree, whatever the tree's
  size; with pass 1 it is the consistent copy of their databases, as the one
  pass was. The destination check runs after the wait for the pull lock, after pass 1, after the stops, and
  right before the stopped-window copy (or the one pass), on every path; the lock is held from before pass 1
  to the run's end; each pass's start and duration (the stopped-window copy is logged as `pass 1 re-copy of
  <n> changed files`), and how long the services were stopped, go to the journal and the dated log. The
  run's temporary files (the checked excludes and the stopped-window copy's rules) are root-only files in
  `/run/home-server`, removed on every way out: success, failure, refusal and signal, but for one case: a
  signal in the instant between `mktemp` creating a file and the script noting it can leave that one empty
  file, which no later run reads (each run makes files of its own, by new random names). The cleanup ignores
  further signals (`HUP`, `INT`, `TERM`) from its first line on, as the restore does, so a second signal while
  it runs cannot stop it before every service is restarted and every temporary file removed; one that lands in
  the few instructions at the cleanup's entry, before that line, can still cut it short, as a `SIGKILL` or a
  power loss would (untested).

**Why these four and not the transport.** Issue #155 weighed four changes after the first nightly run took
2 h 34 min with the database writers stopped throughout, and a rerun with almost nothing changed was still slow:
per-file work on unchanged files, not the amount of data. The flags remove that per-file work, the excludes
remove the largest folders of small files that need no backup, and pass 1 with the stopped window moves what
remains out of the services' downtime; none changes what a restore gets back but the excluded caches. The fourth, a
different transport (an rsync daemon or SSH on the NAS, so rsync compares on the NAS's side rather than over
SMB), is deferred: it needs a NAS-side rsync daemon or SSH user, a secret for it, a new destination check in
place of the mount's (the share mounted is what the checks above rely on) and an ADR. It is decided after the
host's numbers with the three changes above ([Measure the backup](../guides/measure-the-backup.md)).

## Restore

A restore (the cut-over's first one, and any reinstall) copies a NAS copy into `/srv/appdata` and then sets
the owners. The `backup` role ([#15](../../prds/15-backup.md)) installs it as a script,
`/usr/local/sbin/home-server-restore <source>`, so the cut-over and a reinstall run the same tested steps:

1. Refuse unless `/etc/home-server/restore-pending` exists (no stack runs and no backup runs meanwhile).
   Refuse a source or target that resolves to `/`, or either inside the other, before a missing target is
   created (on the path it will have), and again once it is. Before that, and before the target is created or
   changed, it reads `BACKUP_EXCLUDE_FILE` (`/etc/home-server/backup-exclude`, the backup's
   [excludes](#backup)) once and checks it exactly as `home-server-backup` does, with the same messages (its
   own path absolute, a readable file, each line a literal path anchored at the top: the two scripts share no
   file, so the check is the same function body in each); `BACKUP_EXCLUDE_FILE` unset or empty (a `backup.env`
   from before the key) leaves nothing out, with one warning line. An ownership exception whose path is, or is
   below, an excluded path is refused with the other exception checks (`the exception path <path> is at or under
   the excluded path <exclude>`): it would change entries the restore never copies. Then, before anything is
   copied, set `/srv/appdata` itself to `root:<backup_restore_group>` `0750` and check every exception's path
   in the source with step 5's path rules (no symlink on the way, it exists, its `realpath` below the source),
   so a bad list stops the restore with nothing copied. The source's executables manifest (step 4) is read
   here too, from a copy: `rsync --archive --no-recursive` (which copies a symlink as a symlink, never its
   target, and a folder as nothing) copies it into a temporary folder under `/run` only root can enter, and
   the script reads that copy, only when it is a regular file, so no symlink in the source is followed and the
   file read is the file checked; a manifest of any other kind is ignored with a log line. The temporary
   folder is removed with whatever it holds before the copy below.
2. `rsync --archive --chown=0:0 --chmod=Dgo-w,Do=,Fug-s,Fa-x,Fgo-w,Fo= --numeric-ids --no-devices
   --no-specials --exclude='/.home-server-executables*' --exclude-from=<checked copy>` from the source (a
   snapshot or copy of the backup share) into `/srv/appdata`, leaving out the excluded paths: rsync reads the
   checked lines from a root-only copy of the run under `/run`, removed on every way out, never the exclude file
   itself. An excluded path an earlier restore left in `/srv/appdata` stays (no `--delete`, no
   `--delete-excluded`) and is closed, owned and moded by the steps below like any other entry; an executables
   entry under an excluded path is never made executable (step 4). Every entry it creates or updates is `root:root` whatever owns it in the source
   (`--chown=0:0`), and its mode is stripped in the copy itself (`--chmod`): a file loses setuid, setgid,
   every execute bit, group write and all access for others, a folder group write and all access for others.
   So no `root`-owned setuid or setgid file and no folder anyone but root can write ever exists in
   `/srv/appdata`, even while rsync runs or after it fails half way. No device node, socket or FIFO from the
   NAS copy is created on the host, and neither the backup's executables manifest (step 4) nor a temporary
   file a stopped backup left beside it (`.home-server-executables.<random>`) is copied. `--archive` also
   gives `/srv/appdata` itself the mode of the source's top folder (stripped the same way, and `root:root`), so
   the script then resets it explicitly: `chown 0:<backup_restore_group> /srv/appdata && chmod 0750
   /srv/appdata` (its [appdata](#appdata) owner and mode). The steps below use `-mindepth 1` and never touch it
   again.

   The copy has no `--delete`, so an entry `/srv/appdata` already held and the source does not keep (on a
   restore run again over an earlier one) stays as it was: its owner (`backup_restore_owner`, say) and its
   mode. So **before the copy** (once step 1's checks have passed and `/srv/appdata` itself is locked), every
   entry already there that is not `root:root`, or is a folder with group write or any access for others, or a
   file with setuid, setgid, an execute bit, group write or any access for others, is made
   `root:root` with `chown -h` and then closed like a copied entry, a folder before what it holds:
   `find -P` visits a folder before it reads what it holds and runs `-exec ... \;` one entry at a time, so
   when an entry is changed every folder above it is already `root`-owned and closed, and nobody else can
   swap the entry for a symlink between `find`'s check and the change (`chmod` runs only on a folder or a
   regular file). A folder whose `chown -h` fails is pruned, so `find` never descends into a folder another
   user still owns, whose entries that user could swap. A `find -P` after it refuses the restore if any such
   entry is left, before anything is copied. So while rsync runs every folder of `/srv/appdata` is already
   `root:root` and closed: rsync updates no entry in a folder another user can write, and nobody else can add
   or swap an entry under it mid-copy (there is no such window left on the entries already in the target). The
   same pass, and the same refusal, run again after the copy and the reset of `/srv/appdata` itself, over what
   the copy left (it has no `--delete`); in the usual run it then finds nothing.

   A hard link (any entry but a folder whose inode has another name, which may be outside `/srv/appdata`) or
   a device node, FIFO or socket already in `/srv/appdata` refuses the restore, naming the entry with
   `printf %q`: rsync would update a hard link's owner and mode in place, on the shared inode, and so would
   every later `chown` or `chmod`, and the copy never makes a special file (`--no-devices --no-specials`), so
   one there is not the source's. The check (`find -P /srv/appdata -mindepth 1 ! -type d -links +1` and
   `\( -type b -o -type c -o -type p -o -type s \)`) runs first in step 1, before `/srv/appdata` itself is
   locked and before anything below it is changed, and again after each run of the pass above, when every entry
   is `root:root` and nobody else can make one; that pass, and the cleanup of a restore that stops (step 5),
   never touch such an entry. From here on, every
   entry below `/srv/appdata` is `root:root`, no folder is writable by anyone but root, and no file has a
   setuid, setgid or execute bit.
3. The owners, in `find -P -depth ... -exec chown -h <owner>:<group> {} +` passes run from inside
   `/srv/appdata`: first one per exception path, deepest first (`find -P ./<path> -depth ! -path './<later>'
   ! -path './<later>/*' ...` for each later exception below it, with that exception's owner and group), then
   one over the rest (`find -P . -mindepth 1 -depth`, leaving out every exception path the same way, with
   `<backup_restore_owner>:<backup_restore_group>`). `find -P` never follows a
   symlink and `chown -h` changes a symlink itself, never its target, so a symlink in the NAS copy that points
   outside `/srv/appdata` (to `/etc`, say) changes nothing outside it. Unlike a glob (`/srv/appdata/*`), it
   also reaches top-level dotfiles and does not fail on an empty folder.
   This step runs **last**, after steps 4, 5's modes and 6, which run while every entry below `/srv/appdata`
   is still `root:root` and no folder is writable by anyone but root (step 2, for copied and earlier entries
   alike): no other user can swap a path's component for a symlink while they walk and change it. Once a
   folder belongs to another account, that account can swap what it holds, so no path through it is used
   again (issue #102). The chown sets the exceptions' owners too (step 5): each entry gets the owner and group
   of the last exception whose path is it or above it, or `<backup_restore_owner>:<backup_restore_group>`
   when none is, the result of a hand-over of the whole tree followed by the exceptions in their order. It
   runs as `find -P -depth` passes (post-order, a folder after everything it holds, in order within one
   `-exec ... +` list): one per exception path, deepest path first, leaving out the paths of later exceptions
   below it (an exception a later one covers whole is skipped), then one over the rest of `/srv/appdata`
   (`-mindepth 1`). So when an entry is chowned, every folder above it is still `root`'s. Since the chown
   comes last, the restore checks first, before step 4 changes any mode, that each owner and group it will
   give (`<backup_restore_owner>`, `<backup_restore_group>` and every exception's) is a number or a name
   `getent` knows, and refuses the restore otherwise.
4. Set every folder to `2750`, and every file to `0640`: owner read and write, group read, no execute bit, no
   group write and no access for others (`find /srv/appdata -mindepth 1 -type d -exec chmod 2750 {} +`,
   `find /srv/appdata -mindepth 1 -type f -exec chmod a-x,u+rw,g+r,g-w,o= {} +`; `find` does not follow
   symlinks). All of it runs before step 3's chown. The backup share is mounted with `file_mode=0600`
   ([NAS mounts](#nas-mounts)), so every file of its copy comes back `0600` and without an execute bit anyway. A restored file's execute bits come **only**
   from the two lists below: a source file with an execute bit that neither lists ends `0640`. Then give
   `u+x,g+x` back to the files the services run (issue #99), listed in two places, one path relative to
   `/srv/appdata` per line:
   - `.home-server-executables` at the top of the source: `home-server-backup` writes it after each copy,
     every regular file of `/srv/appdata` with an execute bit (found with `find -P`, so never through a
     symlink), and keeps it from its own `rsync --delete` with the same exclude. A name holding a line break
     is left out with a warning in the backup's log. The restore reads its root-only copy (step 1), and
     skips an entry that is absolute or has an empty, `.` or `..` component, with a log line that writes the
     name with `printf %q`, so a name from the share cannot forge or garble a line of the log;
   - `backup_restore_executables`, which the role writes to `/etc/home-server/restore-executables` (root,
     `0600`): the maintainer's own list, for a copy older than the manifest (the cut-over's first restore,
     from the old setup's folder) or a file the manifest missed. The role refuses an entry that is absolute,
     holds a line break, starts with `#` (which the script would read as a comment) or has an empty, `.` or
     `..` component, naming it.

   An entry gets the bits only when it is a regular file in `/srv/appdata` reached through no symlink (every
   component checked with `-L`, as for the exceptions) and not under an excluded path; anything else
   (excluded, missing, a folder, a symlink or behind one) is skipped with a log line and does not stop the
   restore.

   Whoever can write the backup share therefore chooses which restored files become `u+x,g+x`: a new input
   the restore trusts, and a small one, since they can already change any appdata file the restore copies.
5. Apply the exceptions, in the order listed. For each, refuse (and stop with an error) when the path, or any
   of its components below `/srv/appdata`, is a symlink, when it does not exist in the restored copy, or when
   its `realpath` is not under `/srv/appdata`; all these are checked in the source before the copy (step 1)
   and again in the restored copy before step 4's file modes and step 3, so a refusal changes no owner or
   mode. From step 2's first pass over the entries already there on, a restore
   that stops before the end (an error, a refusal, a signal) sets `/srv/appdata` back to
   `root:<backup_restore_group>` `0750`, clears setuid and setgid on every regular file and strips group and
   other write from every file and folder, but never descends into a folder not owned by root (whose owner
   could swap what it holds for a symlink), closes a root-owned folder that group or others can write
   (`chmod go-w`, one at a time) before it descends into it, pruning one whose `chmod` fails, and never
   changes a hard link. Owners stay as they were or as copied, and folders may stay readable by others
   until a restore completes; a second `HUP`, `INT` or `TERM` during that cleanup is ignored. A restore
   killed outright (`SIGKILL`, a power loss) runs no cleanup at all, so it must be run again, to its end,
   before the marker is removed. The exception's owner and group are set by step 3, last; here, before it,
   where the entry gives a mode, first every execute bit stripped from the files below the path
   (`find -P /srv/appdata/<path> -type f -perm /0111 -exec chmod a-x {} +`), so the exception's mode is the
   whole mode and its `X` makes folders searchable, never a step 4 executable, then
   `find -P /srv/appdata/<path> \( -type d -o -type f \) -exec chmod <mode> {} +`. Never `chown -R` or
   `chmod -R`, which would follow a symlinked path given on the command line. The same mode reaches folders
   and files alike, so it must be symbolic and use `X` for the execute bit (`u=rwX,go=`), never octal (which
   would make every file executable or every folder unsearchable). The script checks every exception's
   mode against an allow-list when it starts, before it copies anything, and refuses (stops with an
   error) any other mode:
   - it is one or more comma-separated clauses, each matching `^[ugo]+=[rwX]*$` (no `a`, no `+` or `-`, no
     octal digit, no `s` or `t`);
   - no clause whose who-part holds `o` grants `w` (so `o=w` and `go=rwX` are refused; `o+w` and `a+w` are
     already refused by the clause pattern).
   A symbolic mode leaves a folder's setgid bit as step 4 set it (GNU `chmod`), so an exception folder with
   `u=rwX,g=rX,o=` ends `2750` and one with `u=rwX,go=` ends `2700`.
6. Clear setuid and setgid on every regular file
   (`find /srv/appdata -type f -perm /6000 -exec chmod ug-s {} +`), so no file from the NAS copy runs with
   another user's rights. Folders keep their setgid bit.

`backup_restore_owner` and `backup_restore_group` default to nothing and are set in the inventory to the
service account's uid and the appdata gid; the restore script refuses to run until both are set. It reads them
from `/etc/home-server/backup.env`, the exceptions from `/etc/home-server/restore-exceptions` and its list
of executables from `/etc/home-server/restore-executables`, which the role writes (root, `0600`). It never
removes the marker and never starts a stack.

## Ownership exceptions

`backup_restore_ownership_exceptions` lists the paths, relative to `/srv/appdata`, whose owner is not the
service account: files that must stay root-owned, or belong to an image's own fixed uid. Each entry has `path`,
`owner`, `group` and optionally `mode`, a symbolic mode using `X`, never octal ([restore](#restore), step 5):

The list follows from the inventory. Its shape, with the image uids that are public facts of the images and
the example gid for the appdata group:

```yaml
# inventories/example/host_vars/homeserver.yml (planned); example values only
backup_restore_ownership_exceptions:
  - path: traefik          # Traefik runs as root and refuses an acme.json readable by others
    owner: 0
    group: 0
    mode: u=rwX,go=
  - path: fail2ban-ui      # runs as root; its database drives fail2ban, which runs on the host network
    owner: 0
    group: 0
    mode: u=rwX,go=
  - path: traefik-logs     # Traefik runs as root with every capability dropped: it writes only root's files
    owner: 0
    group: 2001            # the appdata gid: fail2ban and fail2ban-ui read the access log
    mode: u=rwX,g=rX,o=
  - path: fail2ban-lsio    # the image's own user (911, or the dedicated uid #11 picks), never PUID
    owner: 911
    group: 2001            # the appdata gid: #11 sets the service's PGID to it, and the image
    mode: u=rwX,g=rX,o=    # gives /config that group at every start
  - path: homeassistant    # privileged, host network: write access to its config is root on the host
    owner: 0
    group: 2001
    mode: u=rwX,g=rX,o=
  - path: esphome/config   # privileged, host network, as above
    owner: 0
    group: 2001
    mode: u=rwX,g=rX,o=
  - path: grafana          # the image runs as its own uid (`user: "472:472"` today)
    owner: 472
    group: 2001            # the appdata gid, never 472 (Debian's dynamic system range)
    mode: u=rwX,g=rX,o=
```

`2001` is the example `users_appdata_gid`. An image's fixed uid (`472`, `911`) is used only as an `owner`,
never as a `group`: those numbers fall in Debian's dynamic range for system groups (100 to 999). The `users`
role reserves them ([accounts](#accounts-and-groups)), but the group of an image's folder is the appdata
group all the same, so the admin user reads it like every other folder.

Why these and no others:

- **A folder whose service is worth root on the host is never the service account's.** Home Assistant and
  ESPHome run privileged on the host network, fail2ban and its UI change the host's firewall and name the
  commands fail2ban runs. If `PUID` owned their configuration, anything running as `PUID` (every media
  service, through a flaw in one of them) could become root on the host. Of these, Home Assistant, ESPHome
  and fail2ban-ui run as root, so root's ownership costs them nothing. fail2ban itself (the linuxserver
  image, whose mounted folder is `fail2ban-lsio`) keeps its own non-PUID user: like every linuxserver image
  it runs `lsiown -R abc:abc /config` when it starts, which gives the folder the service's `PUID` and `PGID`
  (`911` each when unset). #11 sets the service's `PGID` to the appdata gid and leaves its `PUID` at `911`
  or sets it to a dedicated uid of its own (never the service account's); #11 records which, and the
  exception's `owner` follows it, with the appdata gid as `group` because the service's `PGID` is that gid.
  Otherwise each start would give the folder back to group `911`, and the admin user would lose its read.
  The cut-over checks the owner, group and mode again after the first full run (#16).
- **Traefik's folder** holds `acme.json`, the certificates' private keys, which Traefik refuses when other
  users can read it.
- **Traefik's log folder** (`traefik-logs`, #157). Traefik (`web`) runs as root with every capability dropped
  but `NET_BIND_SERVICE`. Without `CAP_DAC_OVERRIDE`, root is held to a file's permission bits like any other
  user, so it cannot write an `access.log` owned by the service account with mode `0640`: at the cut-over the
  restore gave the folder the default owner, and Traefik logged `Unable to create access logger ...
  permission denied`. The folder is root's, with the appdata group's read, so fail2ban and fail2ban-ui (which
  mount it read-only) and the admin user still read the log.
- **The general rule: a service that runs as root with `cap_drop: ALL` and writes into appdata needs a
  root-owned exception** (owner `0`), whatever its group and mode; without `CAP_DAC_OVERRIDE` and `CAP_CHOWN`
  it can neither write a file of the default owner nor take the file over. A test holds the rule: every such
  service in `stacks/` has an exception for each appdata path it mounts read-write. Today only `web` is one
(`traefik` and `traefik-logs`); the other services that drop every capability (`socket-proxy` in two stacks,
and Telegraf, which runs as its own uid) write no appdata.
- **An image's own fixed uid** owns its folder (Grafana's `472`), with the appdata group's read, never a
  group of the image's own. An image that runs as uid 1000 (InfluxDB) or a
  service whose `user:` says 1000 (Authelia) is not an exception: it runs as `PUID` on the new host
  ([accounts](#accounts-and-groups)).
- The other services that run as root (wg-easy, gluetun, Audiobookshelf, Notifiarr) take the default owner.
  Today's root-owned files in their folders, and the part of Home Assistant's folder owned by the
  maintainer's own account, need no entry: the restore sets every owner.
- `fail2ban-run` is not restored (a named volume), so it needs no entry.

Where the admin user can read, and where it is kept out on purpose:

| Path | Owner, group, mode | Admin user (through the appdata group) |
|---|---|---|
| `traefik` | root, root, `u=rwX,go=` | Kept out: `acme.json` holds the certificates' private keys |
| `fail2ban-ui` | root, root, `u=rwX,go=` | Kept out: its database drives fail2ban's actions on the host |
| `traefik-logs` | root, appdata group, `u=rwX,g=rX,o=` | Reads |
| `fail2ban-lsio` | `911` (or #11's uid), appdata group (the service's `PGID`), `u=rwX,g=rX,o=` | Reads |
| `homeassistant`, `esphome/config` | root, appdata group, `u=rwX,g=rX,o=` | Reads |
| `grafana` | `472`, appdata group, `u=rwX,g=rX,o=` | Reads |
| Everything else | `PUID`, appdata group, folders `2750`, files without group write | Reads |

The admin user reaches the two kept-out folders only through `sudo`.

The real list is the maintainer's: the same paths, with `group` the appdata gid, `2001` on the host as in
the example (A17), filled in during the cut-over ([#16](../../prds/16-cut-over-and-decommission.md)).

## Unmapped folders

The NAS's copy of the old `config/` folder holds more than the
[appdata layout](compose-stacks.md#appdata-layout) maps: the data of about a dozen services that are not in
the old Compose file, an earlier fail2ban configuration, and runtime leftovers (a folder named like a log file
in Traefik's folder, which Docker created when a file mount's source was missing). The restore copies its
whole source, so the cut-over prepares the source first: it restores from a copy of the snapshot that holds
only the layout's paths, and the unmapped folders stay in the snapshot on the NAS, where the maintainer can
fetch any of them later. The maintainer confirmed this ([A13](decisions.md#answers-to-the-plans-open-points)):
only the mapped paths are restored, and the snapshot is kept until each unmapped folder is kept or dropped.
A folder that becomes a service again comes back with that service's PR (a row of
the layout).

The old backup's folder on the NAS (the old `<host folder>/config`) still holds the unmapped folders. Were
`backup_destination` that folder, the new host's first backup would meet them as files its source lacks:
its `rsync --delete` would start deleting them, stop at `--max-delete` (`backup_max_delete`, `1000`) and
fail. So the cut-over ([#16](../../prds/16-cut-over-and-decommission.md)) points `backup_destination` at a
new folder for the new host in this host's part of the backup share (recommended), and the old folder stays
as it is until the maintainer drops it. If the maintainer keeps the old folder instead, the first backup is
expected to stop at the cap; the maintainer confirms that the NAS snapshot holds the unmapped folders, then
raises `backup_max_delete` for one run.

## Resolved against the mini-PC inventory

The maintainer's inventory of the mini-PC (read-only input, never committed) settled the points this plan
had left open. Each is written into the page or PRD named:

- **Ownership exceptions:** the list and its reasons above; Authelia and InfluxDB move to `PUID` (#11, #12).
- **The uid and gid numbers:** the rules under [accounts](#accounts-and-groups); the example values satisfy
  them, and the maintainer chose them for the host too (`2000`:`2000`, appdata gid `2001`, A17).
- **The NAS mounts:** `forceuid`/`forcegid`, `${MEDIA_ROOT}` a folder inside the data share, the backup in
  this host's own folder of a shared backup share ([NAS mounts](#nas-mounts), #9, #15).
- **Devices:** the Zigbee stick is the only USB device a service uses (by its `/dev/serial/by-id/` path,
  group `dialout`); the host has an integrated GPU (`/dev/dri`) that no service uses today
  ([host-path allowlist](compose-stacks.md#host-path-allowlist), #13, #14).
- **Extra `.env` keys:** listed in the stack PRDs (#11 to #14) and the
  [defects](old-setup.md#defects-of-the-old-setup-that-the-migration-fixes) of the old setup.
- **Cron jobs and timers:** besides `/etc/cron.daily/rsync-nas` (replaced by #15), only DietPi's own daily
  job and Debian's defaults run; nothing else to carry over
  ([the old host beyond the repository](old-setup.md#on-the-old-host-but-not-in-the-old-repository)).
