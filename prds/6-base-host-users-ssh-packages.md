# PRD #6: Base host: users, SSH and packages

**Status:** Draft
**Issue:** [#6](https://github.com/timothymamo/home-server/issues/6)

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
| `users` | Admin user (taken over from the installer), groups, login shell, sudoers drop-in requiring a password, password hash variable; the services' account for `PUID`/`PGID` with a fixed uid and gid (no login, no `sudo`, not in `docker`); the appdata group, with the admin user in it; locked `nologin` system accounts and groups reserving the image uids `472` and `911` ([ownership plan](../docs/design/ownership.md#accounts-and-groups)) | The shell's dotfiles (#7); the hash's real value (#8); the real uid and gid numbers (the maintainer, #16) |
| `ssh` | `sshd_config.d` drop-in `10-home-server.conf` (no root login, no password login, `AllowUsers`), the file the preseed first writes; authorized keys | Port knocking, 2FA |
| `packages` | The old package list as it is (decision D7: `nfs-common`, `cifs-utils`, `rsync`, `mailutils`, `build-essential`, `vim`, `zsh` and its plugins, the font, `rsyslog`), unattended upgrades, `rsyslog` enabled, time zone, locale | Docker (#10); starship and vim plugins (#7) |

## Acceptance criteria

- [ ] Given the `users` scenario with `users_admin_name: admin`, then the user exists with the listed groups
  and shell, and `/etc/sudoers.d/` holds a drop-in for it without `NOPASSWD`, which `visudo -c` accepts.
- [ ] Then the services' account (`users_service_name`, the stacks' `PUID`/`PGID`) exists with the uid
  `users_service_uid` and primary gid `users_service_gid`, a `nologin` shell, no sudoers entry and no
  `docker` membership, its uid differs from the admin user's uid and its gid from every group of the admin
  user's; the group `users_appdata_group` exists with gid `users_appdata_gid`, different from
  `users_service_gid`, the admin user is a member and the service account is not; the role fails with an
  assert message if a fixed uid or gid is already taken by another account or group. Whoever runs as `PUID` reads `/proc/<pid>/environ` and
  `/proc/<pid>/root` of every `PUID` container and the secret files readable by `PUID`, so the admin user
  must not be that account (keeping 1000 was the option D15 did not take).
- [ ] Then the image uids `472` and `911`, in Debian's dynamic system range, are reserved: each is a locked
  system account with a `nologin` shell and a system group of the same number (example names `img-grafana`
  and `img-lsio`), and `getent passwd 472 911` and `getent group 472 911` name only those accounts and
  groups ([ownership plan](../docs/design/ownership.md#accounts-and-groups)).
- [ ] Then the appdata group gives the admin user read access and never write: no task of these roles makes
  a folder or file group-writable for `users_appdata_gid`, and, once `/srv/appdata` holds the restored data
  (#15, #16), `sudo find /srv/appdata -mindepth 1 -type d -perm -g+w` lists nothing but a listed exception
  ([ownership plan](../docs/design/ownership.md#appdata)). Group write would let the admin user change Home
  Assistant's configuration, a privileged container on the host network, without `sudo`.
- [ ] Given the `ssh` scenario, then `/etc/ssh/sshd_config.d/10-home-server.conf` sets `PermitRootLogin no`,
  `PasswordAuthentication no` and `AllowUsers` to the listed users, `sshd -t` passes, and the admin user's
  `authorized_keys` holds exactly `ssh_authorized_keys`, mode `0600`.
- [ ] Given the `packages` scenario, then `packages_base` defaults to the old setup's list, nothing trimmed
  (D7), every package in it is installed, `rsyslog` is
  enabled, `/etc/localtime` points at `packages_timezone`, and unattended upgrades are configured for
  security updates.
- [ ] Then `/etc/sysctl.d/60-home-server-ipv6.conf` sets `accept_ra = 0` for `all`, `default` and
  `packages_uplink_interface` (the scenario asserts all three keys), and `/etc/network/interfaces` holds no
  `inet6` stanza for
  `packages_uplink_interface`; if the first milestone finds the preseed installs `dhcpcd` as the DHCP
  client, `/etc/dhcpcd.conf` holds `noipv6rs` and `noipv6` (or the client runs with `-4`, and the scenario
  asserts that instead).
- [ ] Given any of the three, when converged twice, the second run reports no change.
- [ ] Given a missing required variable (`users_admin_name`, `ssh_authorized_keys`), then the role fails
  with an assert message naming it.
- [ ] The maintainer's apply: SSH as the admin user with a key works, as root and with a password it is
  refused, `sudo` asks for the password, `/var/log/auth.log` is written, and the uplink has no global IPv6
  address: `ip -6 addr show dev <uplink> scope global`, with `<uplink>` typed as the value of
  `packages_uplink_interface` (not a shell variable, which would be empty on the host), exits with status 0
  and prints nothing (a non-zero status, such as an unknown device, is a failure, not a pass; Docker's `wg`
  bridge has a global address by design once #11 runs).
- [ ] The maintainer's apply, after a reboot: `sysctl net.ipv6.conf.<uplink>.accept_ra`, with `<uplink>`
  as above, exits with status 0 and prints `net.ipv6.conf.<uplink>.accept_ra = 0`, and
  `ip -6 addr show dev <uplink> scope global`, with `<uplink>` as above, exits with status 0 and prints
  nothing (an address taken by SLAAC before the key applied would survive until the reboot, so only this
  check after it shows the key's effect).

## Milestones

1. [ ] `packages` and `molecule/packages/`; records which DHCP client the preseed installs (below).
2. [ ] `users` and `molecule/users/`.
3. [ ] `ssh` and `molecule/ssh/` (after `users`: `AllowUsers` names the admin user).

## Decisions and open questions

- Decided ([design](../docs/design/decisions.md#decisions-for-the-maintainer)): D7 (keep the old package list
  as it is, nothing trimmed), D8 (no SSH key pair generated on the host), D2 (the user name is real data,
  encrypted with the secrets; SSH public keys are not,
  [ADR 0015](../docs/adr/0015-keep-the-real-host-values-with-the-secrets.md)) and D15 (a dedicated service
  account, the admin user not in `docker`).
- The scenarios pass a made-up password hash and a made-up public key. On the host, the password hash comes
  from the secrets backend (#8); the public keys, without their comments, are plain text in
  `inventories/home/` where review sees them.
- The installer creates the admin user from `bootstrap/preseed.cfg` with the same password hash and key
  ([Install Debian on the host](../docs/guides/install-debian.md)); the roles take it over and change nothing
  when the values match.
- `sudo` with a password fixes defect 3 only while the admin user is not in the `docker` group (D15,
  #10).
- The old setup's appdata belongs to uid 1000 (DietPi's default user, and InfluxDB's image user), `root`, an
  image's own uid or the maintainer's own user, and uid 1000 is the admin user on the new host. The migration
  (#16) and every restore (#15) set its owners per the
  [ownership plan](../docs/design/ownership.md#restore), or the services cannot write to it after the
  switch. The uid and gid numbers are fixed, so a reinstall gives the same owners; the maintainer chooses
  them in the cut-over (#16) by the [ownership plan's rules](../docs/design/ownership.md#accounts-and-groups)
  (outside `0`–`999` and `1000`, and none of the image uids `472`, `911`, `1000`, `1883` or Telegraf's), and
  the example inventory uses `2000`, `2000` and `2001`, which satisfy them.
- **The old host's sshd permits root login** (keys only, port 22), as the maintainer's inventory shows,
  although the old script meant to forbid it ([defect 13](../docs/design/old-setup.md#defects-of-the-old-setup-that-the-migration-fixes)).
  The `ssh` role's drop-in fixes it; the maintainer's apply checks it with `sudo sshd -T`, which shows the
  setting sshd really uses, and not only with the file.
- **Packages installed by hand on the old host** (from the inventory's `apt-mark showmanual`), beyond the old
  list and beyond what Debian's installer and DietPi's base bring. D7 keeps the old list as it is, so none is
  added unless the maintainer says so in this PRD's first milestone. Recommendation for each group:
  - Admin tools: `curl`, `wget`, `git`, `gpg`, `htop`, `traceroute`, `iperf3`, `ethtool`, `hdparm`,
    `usbutils`, `pciutils`, `bash-completion`, `zstd`. Recommended: add them to `packages_base` (`git` and
    `curl` the bootstrap needs anyway). `iperf3` as a client tool only: Debian enables an `iperf3` server
    service when the package is installed, which the role disables (the old host runs one).
  - Hardware: `intel-microcode` and the Ethernet adapter's firmware. Recommended: let the installer choose
    them (Debian 13's installer installs the firmware and microcode the hardware needs) and add none by hand.
  - Wi-Fi firmware (several `firmware-*` packages). Recommended: drop; Wi-Fi is off on the host.
  - `samba` (its `smbd` and `nmbd` are enabled on the old host, though no script or service mentions them).
    Recommended: drop, unless the maintainer names what it serves; then it is a role and a PRD of its own.
  - `speedtest`, the vendor's speed test CLI from the vendor's own apt repository. Recommended: drop;
    speedtest-tracker (#12) measures the line, and a third-party apt repository is a supply-chain source the
    plan would otherwise not need.
  - DietPi's and the installer's own (`fake-hwclock`, `dhcpcd-base`, `ifupdown`, old kernels): dropped with
    DietPi.
- `nfs-common` (D7) brings `rpcbind`, enabled on the old host with no NFS mount. Recommended: keep the
  package (D7) and disable `rpcbind` and its socket, so nothing listens on port 111 at home; the role does it
  only if the maintainer agrees in the first milestone.
- DietPi's sysctls (`vm.swappiness`, `ping_group_range`, `kernel.printk`) are not carried over: the old host
  had no swap, the new host has the swap volume the installer's `atomic` recipe creates
  (`bootstrap/preseed.cfg`) and keeps Debian's default `vm.swappiness`, and the rest are DietPi's choices,
  not the services' needs.
- The uplink takes no global IPv6 address: the `packages` role writes a sysctl drop-in
  (`/etc/sysctl.d/60-home-server-ipv6.conf`) with `accept_ra=0` for `all`, `default` and the uplink
  (`net.ipv6.conf.<packages_uplink_interface>.accept_ra`). All three are needed: `all` does not reach
  interfaces that already exist, `default` reaches only interfaces created after it is written, and
  systemd's udev rule (`99-systemd.rules`) re-runs `systemd-sysctl --prefix=/net/ipv6/conf/<name>` when each
  network device is added, so the uplink's own key is applied whenever the NIC appears. A NIC probed before
  `systemd-sysctl` runs would otherwise keep `accept_ra=1` and take a SLAAC address; with the three keys the
  uplink is covered whichever comes first. The role also removes any `inet6` stanza the
  installer wrote for the uplink (`packages_uplink_interface`) in `/etc/network/interfaces` (no SLAAC, no
  DHCPv6). The first milestone records which DHCP client the preseed installs: Debian 13 may use
  `dhcpcd-base`, which does SLAAC in user space and ignores `accept_ra`. If it is dhcpcd, the role also
  writes `noipv6rs` and `noipv6` to `/etc/dhcpcd.conf` (or makes it run with `-4`), and the scenario asserts
  it. IPv6 itself stays on (loopback, Docker's `wg` network, whose bridge carries a global address from
  `WG_SUBNET_V6` by design). The router's IPv4 NAT is what keeps the internet out, and with no global address
  on the uplink there is no IPv6 path around it
  ([#16](16-cut-over-and-decommission.md#acceptance-criteria) checks it, and stops the cut-over if one is
  there).
- Lock-out guard: the `ssh` role asserts `ssh_authorized_keys` is not empty before it disables password
  login.
