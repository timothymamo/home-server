# PRD #9: The NAS's shares as systemd mounts

**Status:** Draft
**Issue:** [#9](https://github.com/timothymamo/home-server/issues/9)

## Problem

The old setup appends two CIFS lines to `/etc/fstab` (again on every run), its own comment says the
credentials file does not work, and Docker starts before the shares are mounted, so containers can start on
empty folders.

## Outcome

The `mounts` role mounts the NAS's data share and backup share through systemd mount and automount units,
with a root-only credentials file, and the units are what the `docker` role (#10) and the `backup` role
(#15) depend on.

## Scope

| | In scope | Out of scope |
|---|---|---|
| Shares | A list, `mounts_shares` (remote, local path, `uid`, `gid`, `file_mode`, `dir_mode`, other options), default empty; the host's two shares from the backend | NFS mounts (D7 keeps `nfs-common` installed, but only CIFS is mounted) |
| Credentials | `/etc/home-server/smb-credentials`, mode `0600`, root, from `mounts_smb_username` and `mounts_smb_password` | The NAS's own accounts |
| Units | `<path>.mount` and `<path>.automount` per share, `_netdev`, `forceuid`, `forcegid`, and each share's `uid`, `gid`, `file_mode` and `dir_mode` per the [ownership plan](../docs/design/ownership.md#nas-mounts): the data share as the service account and the appdata group (`0664`/`0775`), the backup share as root only (`0600`/`0700`), set in the inventory from the `users` values | Removing the old `/etc/fstab` lines (#16); the real uid and gid numbers (the maintainer, #16) |

## Acceptance criteria

- [ ] Given the `mounts` scenario with two shares on `//192.0.2.10/...`, then for each a `.mount` unit exists
  whose name is the escaped path (`systemd-escape --path`), with `What=`, `Where=`, `Type=cifs` and
  `Options=` holding `credentials=/etc/home-server/smb-credentials` and the share's `uid=`, `gid=`,
  `file_mode=` and `dir_mode=` (the example inventory's `2000`, `2001`, `0664`, `0775` for the data share and
  `0`, `0`, `0600`, `0700` for the backup share), `forceuid` and `forcegid`, and an `.automount` unit beside
  it.
- [ ] Given a share without `uid`, `gid`, `file_mode` or `dir_mode`, then the role fails with an assert
  message naming the share and the missing key: a CIFS mount without them is owned by root and the services
  cannot write to it.
- [ ] Then the credentials file is mode `0600`, owner root, and the task that writes it has `no_log: true`.
- [ ] Then `/etc/fstab` holds no line for the shares.
- [ ] Then `cifs-utils` is installed and each mount point exists.
- [ ] Converged twice, the second run reports no change.
- [ ] The maintainer's apply: after a reboot both shares are mounted (`findmnt`) with the owners and modes
  above (`stat`), a media service writes to the data share, the admin user can read it without `sudo` and
  cannot list the backup share, and the credentials no longer appear in any world-readable file.

## Milestones

1. [ ] The `mounts` role and `molecule/mounts/`.

## Decisions and open questions

- The new mount paths (`/mnt/nas/data`, `/mnt/nas/backup`) differ from the old ones (a folder in the user's
  home, `/mnt/backup`); the stacks read them from `.env`, so nothing else depends on the old paths.
- Today both shares are mounted with `uid=` and `gid=` of DietPi's default user, `forceuid`, `forcegid`,
  `vers=3.0` and `_netdev` (the maintainer's inventory of the mini-PC), and every file shows that owner: the
  NAS's own permissions do not reach the host. The role writes `forceuid` and `forcegid` into every share's
  `Options=` (an acceptance criterion below), so Unix extensions on the NAS could not override `uid=` and
  `gid=`; `vers=` is one of the share's other options, `3.0` as today in the example inventory
  ([ownership plan](../docs/design/ownership.md#nas-mounts)).
- The data share's top holds the media folder and the NAS's recycle bin, so `${MEDIA_ROOT}` is the media
  folder inside `/mnt/nas/data`, set in the inventory, not the mount point. The backup share holds other
  machines' backups beside this host's folder, so the backup writes only into this host's folder (#15).
- Mounting itself cannot be tested in a container ([ADR 0013](../docs/adr/0013-test-the-roles-with-molecule-in-containers.md)).
