# PRD plan-05: The NAS's shares as systemd mounts

**Status:** Draft
**Issue:** none yet. Opened when the maintainer accepts the plan (issue #2); the file is then renamed
`<n>-nas-mounts.md` ([prds/README.md](README.md#migration-plan)).

## Problem

The old setup appends two CIFS lines to `/etc/fstab` (again on every run), its own comment says the
credentials file does not work, and Docker starts before the shares are mounted, so containers can start on
empty folders.

## Outcome

The `mounts` role mounts the NAS's data share and backup share through systemd mount and automount units,
with a root-only credentials file, and the units are what the `docker` role (plan-06) and the `backup` role
(plan-11) depend on.

## Scope

| | In scope | Out of scope |
|---|---|---|
| Shares | A list, `mounts_shares` (remote, local path, options), default empty; the host's two shares from the backend | NFS (D7 drops `nfs-common`) |
| Credentials | `/etc/home-server/smb-credentials`, mode `0600`, root, from `mounts_smb_username` and `mounts_smb_password` | The NAS's own accounts |
| Units | `<path>.mount` and `<path>.automount` per share, `_netdev`, `uid`/`gid` of the admin user from facts | Removing the old `/etc/fstab` lines (plan-12) |

## Acceptance criteria

- [ ] Given the `mounts` scenario with two shares on `//192.0.2.10/...`, then for each a `.mount` unit exists
  whose name is the escaped path (`systemd-escape --path`), with `What=`, `Where=`, `Type=cifs` and
  `Options=` holding `credentials=/etc/home-server/smb-credentials`, and an `.automount` unit beside it.
- [ ] Then the credentials file is mode `0600`, owner root, and the task that writes it has `no_log: true`.
- [ ] Then `/etc/fstab` holds no line for the shares.
- [ ] Then `cifs-utils` is installed and each mount point exists.
- [ ] Converged twice, the second run reports no change.
- [ ] The maintainer's apply: after a reboot both shares are mounted (`findmnt`), and the credentials no
  longer appear in any world-readable file.

## Milestones

1. [ ] The `mounts` role and `molecule/mounts/`.

## Decisions and open questions

- The new mount paths (`/mnt/nas/data`, `/mnt/nas/backup`) differ from the old ones (a folder in the user's
  home, `/mnt/backup`); the stacks read them from `.env`, so nothing else depends on the old paths.
- Mounting itself cannot be tested in a container ([ADR 0013](../docs/adr/0013-test-the-roles-with-molecule-in-containers.md)).
