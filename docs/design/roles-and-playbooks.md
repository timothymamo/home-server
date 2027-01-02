# Roles, playbooks and inventories

## Roles

Each role configures one thing, takes every value as a variable with a documented default (or asserts it is
set), and has a molecule scenario of its own. The table gives each role's job, its main variables and what its
scenario proves. Variable names follow the `ansible-implement` skill: they start with the role's name.

| Role | What it does | Main variables | What molecule verifies |
|---|---|---|---|
| `pull` | First refuses a run in which a host variable still holds sops ciphertext (`ENC[AES256_GCM,`), also nested in a list or map or in an `ansible_*` connection variable, naming the variables and never their values; only the gathered facts, the `sops` metadata key and a rescue's `ansible_failed_task` and `ansible_failed_result` are skipped ([#138](secrets.md#the-maintainers-procedure)); installs `home-server-pull.service` and `.timer`, `home-server-pull-full.service` and `.timer` (the daily full run), both services behind one `flock` in `/run/home-server`, the `OnFailure` hook and the log rotation; writes `/etc/home-server/pull.env`; owns the checkout's and `/opt/home-server`'s modes; verifies every run's commit (`--verify-commit`, [commit verification](ansible-pull-flow.md#commit-verification)): checks its key files (`roles/pull/files/*.asc`, or `pull_verify_key_dir`) against the pinned fingerprints before anything changes, refusing a secret key in a key file or in the keyring, and keeps the keyring `/etc/home-server/gnupg` (root, `0700`) holding exactly the pinned keys | `pull_repo_url`, `pull_ref`, `pull_playbook`, `pull_interval`, `pull_full_run_time`, `pull_notify_command`, `pull_verify_key_fingerprint`, `pull_verify_key_dir` (the folder of the key files; empty, the default, is the role's `files/`; tests point it elsewhere) | The unit files' content and modes, the lock and the default `HOME_SERVER_PLAYBOOK` in both services; `--verify-commit`, `GNUPGHOME` and `WorkingDirectory=/` in both; the keyring's owner, mode and keys (a key no longer pinned deleted), the refusal of an unpinned key, a pinned key with no file, a secret-key file, a key file holding no public key and a secret key in the keyring, each leaving the keyring unchanged; the failure unit's message; the git module failing on an unsigned commit and on one signed by an unknown key; `systemd-analyze verify` on them where the image allows; the env file; the owners and modes of `/etc/home-server`, the checkout and `/opt/home-server`; the ciphertext refusal (a flat value, one nested in a list or map, an `ansible_ssh_pass`), by the visible check's name and without the value, and its acceptance of a plain variable, gathered facts and the `sops` metadata key; the `sops_decrypt` scenario runs `ansible.cfg` against a really encrypted fixture and checks that the value arrives decrypted |
| `users` | Takes over the admin user the installer created (`bootstrap/preseed.cfg`): its groups (those it has, plus `users_admin_groups` and the appdata group, never `docker` or the services' group: the role refuses either in `users_admin_groups` or as `users_appdata_group` before it changes anything, and removes a membership the user already has, D15), shell and `sudo` with a password; locks the installer's root password (the preseed already does); creates the services' account (`PUID`/`PGID`) with a fixed uid and gid: no login shell, no `sudo`, not in `docker`, never the admin user's uid or gids; creates the appdata group, of which the admin user is a member; reserves the image uids `472` and `911` with locked `nologin` system accounts and groups ([ownership plan](ownership.md#service-account-and-file-ownership)) | `users_admin_name`, `users_admin_shell`, `users_admin_groups`, `users_admin_password_hash` (secret), `users_service_name`, `users_service_uid`, `users_service_gid`, `users_appdata_group`, `users_appdata_gid` | The user, its groups and shell, the sudoers drop-in passes `visudo -c`; the service account's uid and gid are the variables', its shell is `nologin`, it has no sudoers entry and no `docker` membership, and its uid and gid differ from the admin user's uid and groups; the appdata group has the variable's gid, differs from `PGID`, and the admin user is in it; the admin user is in neither `docker` nor the services' group, even when it was before the run, and a `users_admin_groups` naming either, or a `users_appdata_group` equal to either, fails with a message naming it |
| `ssh` | Writes the `sshd_config.d` drop-in `10-home-server.conf` (the file the preseed first writes, so the role takes it over): no root login, no password login, only listed users; installs authorized keys | `ssh_authorized_keys`, `ssh_allow_users`, `ssh_port` | The drop-in's content, `sshd -t` passes, the keys file's content and mode |
| `packages` | Installs the base package list (D7's list and the admin tools of [A12](decisions.md#answers-to-the-plans-open-points)), disables `rpcbind` and the `iperf3` server (A11), enables unattended upgrades and `rsyslog` (fail2ban's sshd jail reads `/var/log/auth.log`), sets the time zone and the locale (`LANG` in `/etc/default/locale`; `C.UTF-8` is built into libc, any other locale is enabled in `/etc/locale.gen` and generated only when missing), installs and enables time sync (`systemd-timesyncd` with Debian's default NTP servers, none configured), sets the console keyboard (`/etc/default/keyboard` through `keyboard-configuration`; a change of the file rebuilds `console-setup`'s cached keymap with `setupcon --save-only`, which the console loads at boot; no X11); keeps the uplink from taking a global IPv6 address (`accept_ra=0` for `all`, `default` and the uplink itself, no `inet6` stanza on the uplink, no IPv6 in `dhcpcd` if the host uses it, [#6](../../prds/6-base-host-users-ssh-packages.md#decisions-and-open-questions)); leaves a trace of a crash ([#178](#the-packages-roles-crash-traces)): the panic sysctls in `/etc/sysctl.d/60-home-server-panic.conf`, the EFI pstore backend loaded at boot (`/etc/modules-load.d/home-server-pstore.conf`), journald's sync interval (`/etc/systemd/journald.conf.d/60-home-server.conf`), and `rasdaemon` installed and enabled | `packages_base`, `packages_extra`, `packages_timezone` (default `Europe/Amsterdam`), `packages_locale` (default `C.UTF-8`), `packages_keyboard_layout` (default `nl`), `packages_keyboard_model` (default `pc105`), `packages_uplink_interface` (default: the default route's interface, `ansible_default_ipv4.interface`, A17), `packages_kernel_panic` (default `10`), `packages_kernel_panic_on_oops`, `packages_kernel_softlockup_panic`, `packages_kernel_hardlockup_panic` and `packages_kernel_nmi_watchdog` (default `1` each), `packages_journald_sync_interval` (default `30s`), `packages_pstore_efi` (default `true`) | Each package installed; the unattended-upgrades config; the time zone link; the locale (`LANG`, `C.utf8` listed, a non-default locale enabled and generated); time sync (`systemd-timesyncd` installed and enabled, no `NTP=` set); the keyboard (`/etc/default/keyboard`'s content, `console-setup` installed, the cached keymap present, rebuilt when the layout changes and left alone when it does not, no X11 server); the IPv6 sysctl drop-in; the crash-trace drop-ins (the five panic sysctls and `kernel.hung_task_panic = 0`, `SyncIntervalSec=`, `efi_pstore`, and when `packages_pstore_efi` is false its removal and the modprobe file that sets `pstore_disable=Y`), a negative `packages_kernel_panic` or a switch other than 0 or 1 refused before anything is written, the panic sysctls' and journald's handlers gated on systemd, `rasdaemon` installed and enabled; a container cannot apply kernel sysctls or load a module, so the files and handlers are tested, not the running kernel |
| `dotfiles` | Installs zsh, its two plugins, starship (Debian's package), vim and git; deploys `.zshrc`, `.zlogout`, `.aliases`, starship's config, `.vimrc` with vim-plug and pinned vim plugins, and `.gitconfig` from variables | `dotfiles_user`, `dotfiles_git_name`, `dotfiles_git_email`, `dotfiles_ssh_aliases`, `dotfiles_packages`, `dotfiles_vim_plugins` (name, repo and commit), `dotfiles_vim_plug_repo`, `dotfiles_vim_plug_version` | Each file's content, owner and mode; plugins at their pinned commit |
| `mounts` | Installs `cifs-utils`; writes `/etc/home-server/smb-credentials` (root, 0600, from the secrets backend, in a `no_log` task) and a systemd `.mount` and `.automount` per share, named after the mount point as `systemd-escape --path` names it, with `credentials=`, each share's owner, group and modes (`uid=`, `gid=`, `file_mode=`, `dir_mode=`, `forceuid`, `forcegid`), `nosuid`, `nodev` and `_netdev` as CIFS options, then the share's own (`vers=3.0`) ([ownership plan](ownership.md#nas-mounts)); creates a missing mount point and never changes an existing one; enables and starts the `.automount` units where systemd runs; never touches `/etc/fstab`. The units are laid out as `systemd-fstab-generator` lays out an `x-systemd.automount,_netdev` line: the `.mount` has `Wants=` and `After=network-online.target`, so a direct start (Docker's and the backup's `RequiresMountsFor=`) waits for the network; the `.automount` keeps its default dependencies, is wanted by `remote-fs.target` and has no network ordering, since it is ordered before `local-fs.target` and `network-online.target` comes after that, so `network-online.target` there is an ordering cycle in which systemd drops the automount at boot (#175). It refuses, before anything changes (every check, the mount points' too, precedes installing `cifs-utils` and writing the credentials file), a share without `uid`, `gid`, `file_mode` or `dir_mode` (naming the share, by its index when it has no path, and the key), a malformed value, a mount point that is not a folder, an option it writes itself (`uid`, `gid`, `file_mode`, `dir_mode`, `forceuid`, `forcegid`, `nosuid`, `nodev`, `_netdev`), one that would undo those (`suid`, `dev`, `noperm`, `guest`, `posix`, `unix`, `linux`, `cifsacl`, `modefromsid`, `idsfromsid`, `setuids`, `dynperm`), `sec=none` (refused by its value, so `sec=krb5` and the other `sec=` values stay allowed), `vers=1.0` and `vers=1` in any case (SMB1: obsolete, and its CIFS Unix Extensions bring back the server's modes `unix` is refused for; `vers=2.0`, `vers=3.0` and the others stay allowed), and an option whose key starts with `pass`, `cred` or `user` in any case (it shows the key, never the value). With `mounts_shares` empty (the default) it manages nothing: no package, no file, no unit | `mounts_shares` (list: remote, path, uid, gid, file_mode, dir_mode, options), `mounts_smb_username`, `mounts_smb_password` (secret) | The credentials file's content, owner and mode and its task's `no_log`; the unit files' `What=`, `Where=`, `Type=` and `Options=`; the `.automount` without and the `.mount` with `Wants=` and `After=network-online.target`; no ordering cycle on the units (`systemd-analyze verify`, with a test stand-in ordered before `network-online.target` as the host's network is, after `local-fs.target`); no `/etc/fstab` line; `cifs-utils` and the mount points; the refusal of a share missing each ownership key; mounting itself cannot run in a container |
| `backup` | Installs `rsync`, `/usr/local/sbin/home-server-backup` and `home-server-backup.service` and `.timer` (`RequiresMountsFor=` the share's mount point, `OnFailure=` the pull runs' notification, `TimeoutStartSec=` `backup_run_timeout`, `TimeoutStopSec=10min` with the default `KillMode=control-group`, `Persistent=true`), and writes the scripts' settings to `/etc/home-server/backup.env` (`KEY=value` lines the scripts parse, never `source`), the paths the backup leaves out to `/etc/home-server/backup-exclude`, the exceptions to `/etc/home-server/restore-exceptions` and the restore's executables to `/etc/home-server/restore-executables`, all root `0600`. The script copies `/srv/appdata` to the NAS with rsync keeping no owner, group, mode or folder time, which the share cannot store, and leaving out `backup_exclude` ([Backup](ownership.md#backup), issue #155), in two steps: pass 1 of the whole tree with `--delete` and every service running, then, once the services that write a database are stopped (D16; a service that fails to stop aborts the run before the copy), one copy of only the names changed since pass 1 started, deleting only in the folders that changed, within `backup_quiesce_max` seconds of the first stop (issue #174), checking the destination again after the lock's wait, after pass 1, after the stops and right before that copy, holding the ansible-pull runs' lock throughout, and restarting the services right after the copy and on every way out (`docker compose restart`, not `start`: a stop of the unit during `docker compose stop` can leave a container still stopping), refusing an unmounted destination, a destination at or outside the share's top (the share holds other machines' backups; both paths resolved with `realpath -e`, the destination strictly below the mount and on it by `findmnt -T`, the [destination check](../../prds/15-backup.md#destination-check)), an empty source or a pending restore (`/etc/home-server/restore-pending`), with `rsync --max-delete` as a second layer, keeping dated logs and pruning old ones, and writing `.home-server-executables` (the source's executable files, which the share's `file_mode=0600` does not keep) at the destination's top after the copy; installs the restore script, `/usr/local/sbin/home-server-restore <source>`, that copies a NAS copy into `/srv/appdata` and sets its owners without following symlinks, its files `0640` and `u+x,g+x` on the executables of that manifest and of `backup_restore_executables` ([ownership plan](ownership.md#restore)). The role checks its variables before it changes anything (absolute paths of a safe character set, the destination strictly below its mount, the quiesce pairs, the exceptions' paths, owners and modes, the executables' relative paths, none starting with `#`) | `backup_source`, `backup_destination` (real data, no default), `backup_destination_mount`, `backup_log_dir`, `backup_max_delete`, `backup_quiesce_max`, `backup_schedule`, `backup_run_timeout`, `backup_log_retention_days`, `backup_quiesce`, `backup_exclude`, `backup_restore_marker`, `backup_restore_target`, `backup_restore_owner`, `backup_restore_group`, `backup_restore_ownership_exceptions`, `backup_restore_executables` | The scripts' and units' owners, modes and settings (`RequiresMountsFor=`, `OnFailure=`, `OnCalendar=`); the env, exceptions and `restore-executables` files' modes and content; both scripts run inside the container against tmpfs mounts: the happy path with its dated log and pruning, every refusal of the destination check, `--max-delete`, the empty source, the restore marker, the quiesce stops and restarts (a stub `docker`) also when `rsync` fails; the restore's owners, modes, setgid folders, symlinks, dotfiles, exceptions and their refusals, the backup's executables manifest, the restored executables of both lists and their skipped entries, and no FIFO (or device node, where the container allows `mknod`) created |
| `docker` | Installs Docker Engine and the Compose plugin at pinned versions, writes `daemon.json` (the `journald` log driver, [A14](decisions.md#answers-to-the-plans-open-points); `default-address-pools` pinned to `172.16.0.0/12` in `/24`s, so no network Docker creates falls back to `192.168.0.0/16` and overlaps a `HOME_SUBNETS` entry, #86), adds a drop-in so Docker starts after the NAS's mounts (`RequiresMountsFor=`); sets the `docker` group's members to exactly `docker_users`, removing anyone else, empty by default (D15) | `docker_version` (Engine 28.0 or later, D6, asserted before anything changes), `docker_compose_version`, `docker_containerd_version`, `docker_daemon_options`, `docker_users` (the group's exact members), `docker_requires_mounts` (passed from `mounts_shares` by `playbooks/services.yml`), `docker_apt_gpg_sha256` (Docker's signing key file's checksum) | Packages and versions, `daemon.json`, the drop-in's content; the daemon is not started in the container |
| `compose_stacks` | Creates the shared networks and the allowlist's writable folder, copies each enabled stack's folder to `/opt/home-server/stacks/<stack>`, renders its `.env` from variables and secrets and, where a stack asks for one, each secret as a file beside it, runs `docker compose up` for each stack, in order, only when something changed, and takes down the stacks listed as absent | `compose_stacks_enabled` (ordered list), `compose_stacks_absent`, `compose_stacks_networks`, `compose_stacks_env` (per stack, may hold secrets; it sets every variable the stack's Compose file reads but `PUID`, `PGID`, `APPDATA` and `DOCKER_GID`, which the role writes itself, and the role refuses a stack whose Compose file reads one it lacks; the writable folder is `compose_stacks_env.media.PLEX_TRANSCODE_DIR`; `TELEGRAF_UID` and `TELEGRAF_GID` are set together, and by every enabled stack whose Compose file reads them; each is refused unless it is a decimal number from 1 to 65533, the uid not `PUID` and held by no account of the host, the gid not `PGID`, the appdata gid or the docker group's gid and held by no group of the host, read with getent before any change), `compose_stacks_secret_files` (per stack, secrets rendered as files), `compose_stacks_secret_file_groups` (per stack, the other gids its secret files may name, for a service with a dedicated uid:gid of its own such as Telegraf; never `0`, `compose_stacks_appdata_gid`, the docker group's gid or any gid a group of the host holds; not a secret), `compose_stacks_appdata_root`, `compose_stacks_media_net_subnet`, `compose_stacks_proxy_net_subnet` and `compose_stacks_proxy_net_ip_range` (real data; the range lies inside `proxy-net`'s subnet and leaves `TRAEFIK_PROXY_NET_ADDRESS` out), `compose_stacks_service_uid`, `compose_stacks_service_gid` and `compose_stacks_appdata_gid` (the users role's ids, passed by `playbooks/services.yml`), `compose_stacks_service_name` (from `users_service_name`, passed by `playbooks/services.yml`), `compose_stacks_deploy` (off only where no Docker daemon runs) | The files and `.env` modes; `docker compose config` passes for each stack with the example values; each `.env`'s `PUID`/`PGID` is the `users` role's service account, never the admin user's uid or gids |

The order in `playbooks/site.yml` follows the dependencies: `pull` first (so a broken later role never leaves
the host without its timer), then `users`, `ssh`, `packages`, `dotfiles`, `mounts`, `backup`, `docker` and
last `compose_stacks`.

A role that runs tasks as an unprivileged user (`become_user`, such as `dotfiles` as the admin user) lets code
that user controls shape what those tasks report: a fact gathered or refreshed after it ran may describe a
path, uid or apt source the user planted. So a later role in the same play never takes a path, a uid or an apt
source from `ansible_facts`: it takes them from its own variables, or reads them itself as root (`getent`,
`stat`) at the point it uses them.

### The packages role's crash traces

On 2027-01-02 the host froze or reset several times and left nothing to read ([#178](https://github.com/timothymamo/home-server/issues/178)):
no panic in the journal, an empty `/sys/fs/pstore`, and a hard hang that stayed hung until the power was pulled.
The `packages` role, which already owns the host's sysctl drop-in, units and packages, makes the next one leave
a trace. It does not look for the cause.

- **Reboot on a lockup.** `kernel.panic = 10` reboots ten seconds after a panic (Debian's kernel defaults to 0,
  never), time for the message to reach pstore. `panic_on_oops`, `softlockup_panic` and `hardlockup_panic` turn
  an oops and a soft or hard lockup into a panic (Debian builds the detectors but leaves the panics off), and
  `nmi_watchdog = 1` keeps the hard lockup detector on. The panic timeout is a non-negative integer (a negative
  one reboots at once, before the message reaches pstore) and the four switches are 0 or 1; the role refuses
  anything else before it writes a file.
- **The soft-lockup trade.** A soft lockup is a CPU stuck in kernel code for 2 x `watchdog_thresh`, 20 seconds,
  such as memory reclaim or an NFS commit scan while the nightly backup and a transcode load the host. It may
  recover on its own; `softlockup_panic = 1` turns it into a reboot instead. The default follows #178, which
  asks that a lockup leave a trace rather than a hung host. `packages_kernel_softlockup_panic: 0` turns the
  panic off, and the soft lockup warning, with its stack, still reaches the journal.
- **`kernel.hung_task_panic = 0`, written on purpose.** A task blocked on a CIFS or NFS mount, such as a NAS that
  stops answering, is a hung task, and with `hung_task_panic = 1` the host would reboot for it. The kernel's
  default is 0, but the drop-in writes the 0 itself, and not as a variable, so the guarantee does not rest on a
  default that a kernel build or an earlier drop-in could change.
- **Keep the panic message.** `efi_pstore` (a module in Debian's kernel, `CONFIG_EFI_VARS_PSTORE=m`, enabled by
  default: `CONFIG_EFI_VARS_PSTORE_DEFAULT_DISABLE` is not set) writes the kernel log of a panic to EFI
  variables; at the next boot `systemd-pstore.service`, which Debian's systemd enables in `sysinit.target`, moves
  it to `/var/lib/systemd/pstore` and deletes the variables. It works with Secure Boot on: the module is signed
  by Debian, and the lockdown that Secure Boot turns on (integrity mode) restricts neither EFI variables nor
  pstore. systemd-pstore already pulls in `modprobe@efi_pstore.service`; the `modules-load.d` file loads the
  module at boot whatever the unit does.
- **`packages_pstore_efi: false`.** Removing the `modules-load.d` file alone would not turn the backend off,
  since systemd-pstore loads `efi_pstore` itself. So the role also writes `/etc/modprobe.d/home-server-pstore.conf`
  with `options efi_pstore pstore_disable=Y`: the module still loads, and registers no pstore backend. With
  `true` the modprobe file is removed.
- **Lose less of the journal.** The journal is persistent on Debian 13 (`/var/log/journal` exists and
  `Storage=auto`), so `journalctl -b -1` reads the boot before the crash; journald syncs it to disk every 5
  minutes by default, so a freeze lost the last minutes. `SyncIntervalSec=30s` loses at most 30 seconds.
- **Decode hardware errors.** `rasdaemon` logs machine checks, PCIe AER and firmware error records (GHES) to
  the journal and keeps them in its database (`ras-mc-ctl --summary`, `--errors`). The Boot Error Record the
  firmware leaves (`BERT` in `dmesg`) is only counted by the kernel. **rasdaemon acts on its own by default**:
  Debian 13's `rasdaemon` 0.8.3-1 ships `/etc/default/rasdaemon` with `PAGE_CE_ACTION="soft"`, so a memory page
  with more than `PAGE_CE_THRESHOLD="50"` corrected errors in `PAGE_CE_REFRESH_CYCLE="24h"` is soft-offlined
  (its data moved, no process killed). It offlines no CPU (`CPU_ISOLATION_ENABLE="no"`) and no memory row
  (`ROW_CE_ACTION="off"`), and runs no trigger (`TRIGGER_DIR=` empty). The role leaves these defaults as they
  are.

How the Debian facts above were checked, and how to confirm them on the host:

- The kernel options (`CONFIG_EFI_VARS_PSTORE=m`, `CONFIG_EFI_VARS_PSTORE_DEFAULT_DISABLE` not set): Debian's
  kernel configuration on salsa.debian.org, branch `debian/6.12/trixie`. On the host:
  `grep EFI_VARS_PSTORE /boot/config-$(uname -r)`. If a later kernel builds `efi_pstore` in
  (`CONFIG_EFI_VARS_PSTORE=y`), no module loads, so the modprobe file's option is ignored:
  `packages_pstore_efi: false` would then need `efi_pstore.pstore_disable=Y` on the kernel command line instead.
- Secure Boot's lockdown: the lockdown reasons in `include/linux/security.h` of Linux v6.12, where neither EFI
  variables nor pstore is restricted in integrity mode. On the host: `mokutil --sb-state`.
- systemd-pstore: `units/systemd-pstore.service.in` of systemd v257 (`WantedBy=sysinit.target`,
  `Wants=modprobe@efi_pstore.service`), and `systemd-pstore.service` enabled in a Debian 13 instance. On the
  host: `systemctl is-enabled systemd-pstore.service`.
- The backend on or off: `cat /sys/module/efi_pstore/parameters/pstore_disable` prints `N` with
  `packages_pstore_efi: true` and `Y` with `false`, after the next boot. The option is read when `efi_pstore`
  registers its backend, so turning pstore off (or on) takes effect at the next boot: on a running host the
  backend stays as it was, and the parameter shows `Y` only after a reboot.
- Breaking a reboot loop of lockups with `nowatchdog` ([the guide](../guides/read-a-crash-trace.md)): the
  option is documented in `Documentation/admin-guide/kernel-parameters.txt` of Linux v6.12 as turning both
  lockup detectors off. In `kernel/watchdog.c` it clears `kernel.watchdog`, the switch over both detectors, and
  the drop-in's `kernel.nmi_watchdog = 1` sets only the hard-lockup detector's own switch, which counts only
  while `kernel.watchdog` is on: neither detector comes back on, and the rest of `sysctl.d` still applies.
- rasdaemon's defaults: read from `/etc/default/rasdaemon` in a Debian 13 instance with the package installed.

Where to look after an unexpected reboot: [Read the trace of a crash](../guides/read-a-crash-trace.md).

### The docker role's pins and daemon options

**What Renovate reads.** The role installs Docker's apt repository's build of each package (D6), and Renovate
moves its three pins (`docker_version`, `docker_compose_version`, `docker_containerd_version`) from that same
repository (#92), through the "annotated versions" custom manager: `datasource=deb` with the package names
(`docker-ce`, `docker-compose-plugin`, `containerd.io`), a `packageRules` entry that gives them the repository
as `registryUrls` (`https://download.docker.com/linux/debian?suite=trixie&components=stable&binaryArch=amd64`,
the suite `trixie`, matching the role's `docker_apt_codename`: update the URL there if the role moves to
another suite), which the datasource reads as
`dists/<suite>/<component>/binary-<arch>/Packages.gz`, and an `extractVersion` that drops the epoch and the
Debian revision (`5:29.10.2-1~debian.13~trixie` to `29.10.2`; a pre-release such as `~rc.1` does not match). So
a bump opens only once the repository serves the version, never for an upstream release it lags or skips
(`containerd.io` most of all). The three move in one PR ("Docker Engine"), whose note keeps Engine at 28.0 or
later. Before #92 the pins followed upstream's GitHub tags and releases, and the PR's note asked the maintainer
to check the repository's `Packages` index first (#62, item 1).

**`no-new-privileges` and `live-restore`** (#62, item 10). Weighed against the stacks' needs (#11 to #14), the
choice is to turn both on in `docker_daemon_options`' default; done, with the docker scenario's test:

- `no-new-privileges: true` makes every container start with the kernel's `no_new_privs` flag, so no process
  in it gains privileges through a setuid binary or a file capability. None of the services needs that: each
  either starts as root and drops to its user (the linuxserver images' s6 init maps `abc` to `PUID`/`PGID` as
  root and starts the service as `abc`, and dropping privileges is allowed under the flag; fail2ban and
  wg-easy run as root), or runs as its `user:` from the start (Authelia, InfluxDB, Grafana, Telegraf). The
  capabilities a stack adds (`NET_ADMIN`, `NET_RAW`, `SYS_MODULE`) are the container's from its start, not
  gained through an `exec`, so the flag leaves them, and leaves `privileged` and host networking as they are
  (D14). The old setup already ran Traefik, Authelia and wg-easy with the flag. What it does stop: a non-root
  process reaching root through `sudo`, `su` or another setuid binary, or a binary's file capabilities taking
  effect (a non-root `ping`, or Telegraf's entrypoint, which gives its binary capabilities with `setcap` when
  started as root: #12 runs it as a dedicated uid, and checks its inputs need none). A service that does need
  it opts out with `security_opt: ["no-new-privileges=false"]`, a choice its stack's PRD names and explains.
- `live-restore: true` keeps the containers running while the daemon restarts. Without it, the role's restart
  handler (a `daemon.json` change, the drop-in, or a package bump, which Renovate's Docker Engine PR brings)
  stops every stack for the restart, the VPN and the reverse proxy among them, in the middle of an
  unattended ansible-pull run. The costs, accepted: `docker_daemon_options` changes reach only containers
  created after them (as they do without it); a container that writes much to its output can block while the
  daemon is down, as the pipe the daemon reads fills; Docker reattaches to its containers across patch and
  minor releases, which is how Renovate moves the pin, but may not across a skipped major release (restart
  the stacks then); and stopping `docker.service`, by hand or because a NAS mount it requires
  (`RequiresMountsFor=`) stops, no longer stops the containers: the drop-in still orders Docker's start after
  the mounts at boot, which is its purpose, and the services are stopped with `docker compose stop`. The
  handler's comment says so.

## Playbooks and inventories

Playbooks are thin (the `ansible-implement` skill): they name hosts and roles and nothing else.

```yaml
# playbooks/site.yml (planned)
- name: Configure the host
  ansible.builtin.import_playbook: host.yml

- name: Deploy the services
  ansible.builtin.import_playbook: services.yml
```

### Values more than one play reads

A role's defaults are visible only in the play that runs the role. `site.yml` runs two plays, so a value the
services play passes on from a role of the host play (the `users` role's service account, the `mounts` role's
shares) is undefined there wherever the inventory leaves it to that role's default. The cut-over found this
on the host (#145): `services.yml` read `users_service_name`, which the home inventory left to the `users`
role's default, and the first full run stopped.

The rule:

- **No play reads another role's default.** A play's `vars:` may pass a value on to a role only if that value
  is defined where every play sees it.
- **A value more than one play uses is defined once, in `playbooks/group_vars/all.yml`.** Ansible loads that
  file for every play of `site.yml` (and of `host.yml` and `services.yml` alone), below the inventory's
  `host_vars` in precedence, so the inventory still overrides each value. The role that owns the value reads
  the same name and keeps no second default for it (it checks the value is set), so the two can never differ.
  Today the file holds the `users` role's `users_service_name`, `users_service_uid`, `users_service_gid` and
  `users_appdata_gid`, which `services.yml` passes to `compose_stacks`, and the `mounts` role's `mounts_shares`
  (`[]`), whose mount points it passes to `docker` as `docker_requires_mounts`. A role's own scenario sets the
  values it needs itself, as the `users`, `ssh` and `mounts` scenarios do.
- **`dev/check-home-values.sh` counts a variable a play reads as required** unless the plays' vars or
  `playbooks/group_vars/all.yml` define it: subtracting the role defaults is right for a role's own variables,
  never for a play's, so the check fails on the Mac wherever the services play would fail on the host.
- The `site` scenario applies `site.yml` with an inventory that sets only what the home inventory must set,
  so a play that reads a role's default fails in the test.

There are two inventories, and neither holds real data:

- `inventories/example/` holds documentation values, used by the docs and by the molecule scenarios that
  apply the whole site playbook:

  ```yaml
  # inventories/example/host_vars/homeserver.yml (planned)
  users_admin_name: admin
  users_service_name: svc-home
  users_service_uid: 2000
  users_service_gid: 2000
  users_appdata_group: appdata
  users_appdata_gid: 2001
  packages_timezone: Europe/Amsterdam
  packages_locale: C.UTF-8
  packages_keyboard_layout: nl
  packages_keyboard_model: pc105
  mounts_shares:
    - remote: //192.0.2.10/data
      path: /mnt/nas/data
      uid: "{{ users_service_uid }}"
      gid: "{{ users_appdata_gid }}"
      file_mode: "0664"
      dir_mode: "0775"
      options:
        - vers=3.0
    - remote: //192.0.2.10/backup
      path: /mnt/nas/backup
      uid: 0
      gid: 0
      file_mode: "0600"
      dir_mode: "0700"
      options:
        - vers=3.0
  backup_destination: /mnt/nas/backup/example-host/appdata   # encrypted on the host: real data
  backup_restore_owner: "{{ users_service_uid }}"
  backup_restore_group: "{{ users_appdata_gid }}"
  backup_restore_ownership_exceptions:   # the ownership plan's example list; the real one is #16's
    - path: traefik
      owner: 0
      group: 0
      mode: u=rwX,go=
    # ... (docs/design/ownership.md, Ownership exceptions)
  compose_stacks_env:
    proxy:
      DOMAIN: example.duckdns.org
      AUTHELIA_HOST: auth.example.duckdns.org
      WG_UI_HOST: wg-easy.example.duckdns.org
  ```

- `inventories/home/` is the inventory `ansible-pull` uses on the host. It names one logical host,
  `homeserver`, with `ansible_connection: local`, and holds only values that are not real data (the stacks
  to enable, the schedule, versions). The real values (the domain, the NAS's address, the user name, the
  e-mail addresses) and the secrets are encrypted with SOPS in `host_vars/homeserver/secrets.sops.yaml`
  (decision [D2](decisions.md#decisions-for-the-maintainer),
  [ADR 0015](../adr/0015-keep-the-real-host-values-with-the-secrets.md)).

  ```yaml
  # inventories/home/hosts.yml (planned)
  all:
    hosts:
      homeserver:
        ansible_connection: local
  ```

`group_vars/all/` holds what every host shares (the time zone variable's default, the base packages);
`host_vars/homeserver/` holds the host's own choices. When there is a second host one day, it gets its own
`host_vars` folder and its own `--limit`.
