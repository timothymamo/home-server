# PRD plan-02: Base host: users, SSH and packages

**Status:** Draft
**Issue:** none yet. Opened when the maintainer accepts the plan (issue #2); the file is then renamed
`<n>-base-host-users-ssh-packages.md` ([prds/README.md](README.md#migration-plan)).

## Problem

`root-install-script.sh` creates the admin user with passwordless `sudo`, writes an SSH key, disables root
login with `sed`, and installs packages, all once and by hand. A reinstall repeats it, and nothing notices
when a setting drifts.

## Outcome

The `users`, `ssh` and `packages` roles give the host its admin user (with a password for `sudo`), an sshd
that accepts only keys and only the listed users, and the base packages with unattended security updates,
`rsyslog`, the time zone and the locale.

## Scope

| | In scope | Out of scope |
|---|---|---|
| `users` | Admin user, groups, login shell, sudoers drop-in requiring a password, password hash variable; the services' account for `PUID`/`PGID` (no login, no `sudo`, not in `docker`) | The shell's dotfiles (plan-03); the hash's real value (plan-04) |
| `ssh` | `sshd_config.d` drop-in (no root login, no password login, `AllowUsers`), authorized keys | Port knocking, 2FA |
| `packages` | Base list (decision D7), unattended upgrades, `rsyslog` enabled, time zone, locale | Docker (plan-06); starship and vim plugins (plan-03) |

## Acceptance criteria

- [ ] Given the `users` scenario with `users_admin_name: admin`, then the user exists with the listed groups
  and shell, and `/etc/sudoers.d/` holds a drop-in for it without `NOPASSWD`, which `visudo -c` accepts.
- [ ] Then the services' account (`users_service_name`, the stacks' `PUID`/`PGID`) exists with a `nologin`
  shell, no sudoers entry and no `docker` membership, its uid differs from the admin user's uid and its gid
  from every group of the admin user's. Whoever runs as `PUID` reads `/proc/<pid>/environ` and
  `/proc/<pid>/root` of every `PUID` container and the secret files readable by `PUID`, so the admin user
  must not be that account (keeping 1000 is only the accepted-risk option beside D15).
- [ ] Given the `ssh` scenario, then `/etc/ssh/sshd_config.d/10-home-server.conf` sets `PermitRootLogin no`,
  `PasswordAuthentication no` and `AllowUsers` to the listed users, `sshd -t` passes, and the admin user's
  `authorized_keys` holds exactly `ssh_authorized_keys`, mode `0600`.
- [ ] Given the `packages` scenario, then every package in `packages_base` is installed, `rsyslog` is
  enabled, `/etc/localtime` points at `packages_timezone`, and unattended upgrades are configured for
  security updates.
- [ ] Given any of the three, when converged twice, the second run reports no change.
- [ ] Given a missing required variable (`users_admin_name`, `ssh_authorized_keys`), then the role fails
  with an assert message naming it.
- [ ] The maintainer's apply: SSH as the admin user with a key works, as root and with a password it is
  refused, `sudo` asks for the password, and `/var/log/auth.log` is written.

## Milestones

1. [ ] `packages` and `molecule/packages/`.
2. [ ] `users` and `molecule/users/`.
3. [ ] `ssh` and `molecule/ssh/` (after `users`: `AllowUsers` names the admin user).

## Decisions and open questions

- D7 (trim the package list), D8 (no SSH key pair generated on the host) and D2 (whether SSH public keys and
  the user name are real data, [ADR 0015](../docs/adr/0015-keep-the-real-host-values-with-the-secrets.md)) of
  the [design](../docs/design.md#decisions-for-the-maintainer).
- The scenarios pass a made-up password hash and a made-up public key. On the host, the password hash comes
  from the secrets backend (plan-04); the public keys, without their comments, are plain text in
  `inventories/home/` where review sees them (recommended), or encrypted if D2 decides they are real data.
- `sudo` with a password fixes defect 3 only while the admin user is not in the `docker` group (D15,
  plan-06).
- The old setup's appdata belongs to uid 1000. The migration (plan-12) and every restore (plan-11) `chown` it
  to the services' account, or the services cannot write to it after the switch.
- Lock-out guard: the `ssh` role asserts `ssh_authorized_keys` is not empty before it disables password
  login.
