# Service account and file ownership

How every service keeps working after the migration, when the files it reads and writes change hands. It
follows decision [D15](decisions.md#decisions-for-the-maintainer): the admin user is not in the `docker` group,
and `PUID`/`PGID` is a dedicated service account, never the admin user. Every name and number on this page is
a variable with an example value; the real numbers and the exception list come from the maintainer's
inventory of the mini-PC, which is read-only input, never committed, and filled in during the cut-over
([#16](../../prds/16-cut-over-and-decommission.md)).

## Today

On the old setup:

- The NAS's two CIFS shares are mounted owned by DietPi's default user (`dietpi`, uid 1000 on DietPi).
- The files under the old `config/` folder are owned by that user, by `root`, or by the maintainer's own user,
  depending on which service wrote them and how (a `PUID` of 1000, a container running as root, a copy by
  hand).
- On Debian the first user the installer creates gets uid 1000 too: on the new host that is the admin user.
  Restored as they are, the files the services own today would belong to the admin user, and the services,
  running as the new service account, could not write to them.

## Accounts and groups

The `users` role ([#6](../../prds/6-base-host-users-ssh-packages.md)) creates:

| What | Variable | Example | Rule |
|---|---|---|---|
| The service account (`PUID`) | `users_service_name`, `users_service_uid` | `svc-home`, `2000` | A fixed uid, the same on every reinstall, so restored files keep matching it; no login shell, no `sudo`, not in `docker`; never the admin user's uid |
| Its primary group (`PGID`) | `users_service_gid` | `2000` | A fixed gid; never one of the admin user's groups, so the admin user cannot read the secret files a stack renders `root:<PGID>` `0640` ([Compose stacks](compose-stacks.md#compose-stacks)) |
| The appdata group | `users_appdata_group`, `users_appdata_gid` | `appdata`, `2001` | A fixed gid, different from `PGID`; the admin user is a member, the service account is not. It is how the admin user reads the services' data without `sudo` |

The `compose_stacks` role sets every stack's `PUID` and `PGID` in `.env` from the same values (passed through
the inventory, since a role reads only its own variables), and its scenario asserts they differ from the admin
user's uid and groups. Services whose image runs as root or as a fixed uid of its own (Traefik, Authelia,
InfluxDB, Grafana, Home Assistant, ESPHome, wg-easy, gluetun, depending on the image) do not use `PUID`: their
folders are the [exceptions](#ownership-exceptions) below.

## Appdata

- `/srv/appdata` itself: owner root, group `users_appdata_group`, mode `0750`, so the admin user can list it
  and no other user can.
- Every folder under it: owner `users_service_uid`, group `users_appdata_gid`, with the setgid bit (`2775` for
  folders), so files the services create inherit the appdata group; their mode is the service's own umask
  (`022` in most images), which gives the group read access. The admin user reads them through the group and
  changes them with `sudo`.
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
`users` values; the role writes them into the unit's `Options=` beside `credentials=`.

## Restore

A restore (the cut-over's first one, and any reinstall) copies a NAS copy into `/srv/appdata` and then sets
the owners. The `backup` role ([#15](../../prds/15-backup.md)) installs it as a script,
`/usr/local/sbin/home-server-restore <source>`, so the cut-over and a reinstall run the same tested steps:

1. Refuse unless `/etc/home-server/restore-pending` exists (no stack runs and no backup runs meanwhile).
2. `rsync --archive` from the source (a snapshot or copy of the backup share) into `/srv/appdata`.
3. `chown -R -h -P <backup_restore_owner>:<backup_restore_group> /srv/appdata/*`: `-P` never follows a
   symlink while recursing and `-h` changes a symlink itself, never its target, so a symlink in the NAS copy
   that points outside `/srv/appdata` (to `/etc`, say) changes nothing outside it.
4. Set the setgid bit on every folder (`find /srv/appdata -type d -exec chmod g+s {} +`, which does not follow
   symlinks).
5. Apply the exceptions, in the order listed, with `chown -R -h -P` and, where an entry gives one, `chmod`.

`backup_restore_owner` and `backup_restore_group` default to nothing and are set in the inventory to the
service account's uid and the appdata gid.

## Ownership exceptions

`backup_restore_ownership_exceptions` lists the paths, relative to `/srv/appdata`, whose owner is not the
service account: files that must stay root-owned, or belong to an image's own fixed uid. Each entry has `path`,
`owner`, `group` and optionally `mode`:

```yaml
# inventories/example/host_vars/homeserver.yml (planned); example values only
backup_restore_ownership_exceptions:
  - path: traefik          # Traefik runs as root and refuses an acme.json readable by others
    owner: 0
    group: 0
    mode: u=rwX,go=
```

The real list is the maintainer's, from the mini-PC inventory.

## To confirm against the mini-PC inventory

**To confirm against the mini-PC inventory:** the plan above assumes what the old repository shows. The
maintainer's inventory of the mini-PC may change it in these places, each a step of the cut-over
([#16](../../prds/16-cut-over-and-decommission.md)):

- **Ownership exceptions:** which folders under `config/` are owned by root or by an image's own uid, and
  which must stay so (the exception list above, and its modes).
- **The uid and gid numbers:** `users_service_uid`, `users_service_gid` and `users_appdata_gid` must not clash
  with an image's fixed uid that owns files, or with an account Debian creates.
- **Devices:** USB devices beyond the Zigbee stick (`HA_SERIAL_DEVICE`) and Bluetooth, which would need rows
  in the [host-path allowlist](compose-stacks.md#host-path-allowlist) and their group (`dialout`) for the
  service that opens them.
- **Extra `.env` keys:** variables in the host's `.env` that the old `.env-example` does not list, which the
  stack PRDs must add.
- **Cron jobs and timers:** anything scheduled on the host besides `/etc/cron.daily/rsync-nas`, which would
  need a role or a decision to drop it.
