# Design: migrating the home server to Ansible, ansible-pull and Compose stacks

The plan for moving the home server from the old setup (two shell scripts and one Compose file in the public
repository `timothymamo/nuc-dietpi-install`) to this project: Ansible roles configure the **host**, one Compose
project per **stack** runs the services, Ansible deploys the stacks, and the host applies the repository to
itself with `ansible-pull`, with no control machine. This page is the design; the
[PRDs](../prds/README.md#migration-plan) are the milestones that build it, and the ADRs from
[0009](adr/0009-configure-the-host-with-ansible-roles.md) on record the decisions. Nothing here is built yet:
the status of the project is **planning**.

## Contents

1. [The old setup](#the-old-setup)
2. [Goals and non-goals](#goals-and-non-goals)
3. [Target layout](#target-layout)
4. [Roles](#roles)
5. [Playbooks and inventories](#playbooks-and-inventories)
6. [Compose stacks](#compose-stacks)
7. [The ansible-pull flow](#the-ansible-pull-flow)
8. [Secrets](#secrets)
9. [Security model](#security-model)
10. [Testing](#testing)
11. [Later: GitOps for Compose](#later-gitops-for-compose)
12. [Mapping from the old setup](#mapping-from-the-old-setup)
13. [Defects of the old setup that the migration fixes](#defects-of-the-old-setup-that-the-migration-fixes)
14. [Decisions for the maintainer](#decisions-for-the-maintainer)
15. [Milestones](#milestones)

## The old setup

The old setup is one small mini-PC running DietPi (a Debian derivative), installed by hand and then configured
by two shell scripts run once, in order:

- `dietpi.txt`: DietPi's unattended-install answers (locale, network, SSH server, the software to install:
  git and Docker).
- `root-install-script.sh`, run as root, piped from the network: creates the admin user with passwordless
  `sudo`, writes an SSH public key, installs packages (`nfs-common`, `cifs-utils`, `rsync`, `mailutils`,
  `build-essential`, `vim`, `zsh` and its plugins, a font, `rsyslog`), installs starship with `curl | sh`,
  disables root SSH login, appends two CIFS shares of the NAS to `/etc/fstab` and mounts them, copies the
  services' config data back from the NAS, writes a daily `rsync` backup of that data to the NAS
  (`/etc/cron.daily/rsync-nas`), clones the repository into the user's home and symlinks every file of it
  there (the dotfiles and the Compose folder), clones vim plugins, adds the users to the `docker` group and
  tries to delay Docker's start until the NAS is mounted.
- `user-install-script.sh`, run as the user: generates SSH keys, sets zsh as the shell, writes `.gitconfig`
  and `.smbcredentials` from their examples, runs `docker compose up`, opens iptables between two Docker
  networks, sets the user's password and reboots.

The services are one Compose file, `docker-compose/docker-compose.yaml`, with 27 services on four Docker
networks (`proxy-net`, `media-net`, `monitoring-net`, `wg`): five for the proxy, four for monitoring, sixteen
for media and two for home automation. Traefik as the reverse proxy with ACME
certificates through a DNS challenge, Authelia for forward authentication, fail2ban and its UI, a WireGuard
server (wg-easy), a VPN client (gluetun) carrying Transmission, the media automation services (the \*arr
family, SABnzbd, Plex and friends), InfluxDB, Telegraf, Grafana and speedtest-tracker for monitoring, and Home
Assistant and ESPHome for home automation. Secrets are in a plain `docker-compose/.env` on the host, made by
hand from `.env-example`; service config data lives in a `config/` folder in the user's home, backed up to the
NAS. Renovate moves the image tags (`renovate.json`). Updating means `git pull` and `docker compose up` by hand
(the `dcup` alias).

What hurts: nothing is idempotent (running a script twice appends to `fstab` twice), every step is manual and
undocumented between the scripts, secrets are plain text on disk, the scripts are not tested, several steps
say in their own comments that they do not work, and the one Compose file couples unrelated services.
[Defects of the old setup](#defects-of-the-old-setup-that-the-migration-fixes) lists each one.

## Goals and non-goals

Goals:

- The host is described entirely by this repository plus one secret (the key or token of the secrets backend)
  and the data on the NAS: a reinstalled host converges to the same state from a bootstrap and one
  `ansible-pull` run.
- Every role is idempotent and tested in molecule containers before it reaches the host.
- Services are grouped into four stacks (proxy, monitoring, media, home automation), each its own Compose
  project, deployed by Ansible.
- Secrets are never in plain text in git, in a role default or in a test; the backend is
  [ADR 0012](adr/0012-choose-the-secrets-backend-sops-and-age-or-1password.md)'s (Proposed, the maintainer
  decides).
- The host keeps itself in sync with `main` through two systemd services and their timers that run
  `ansible-pull`.
- The stacks' Compose files are plain files a GitOps tool could deploy later without rewriting them.

Non-goals (for this plan):

- No new services. The migration moves the services that run today; the commented-out zigbee2mqtt and
  mosquitto stay out.
- No second host, no cluster, no Kubernetes.
- No change to how the services themselves are configured inside their config data (Home Assistant's YAML,
  the \*arr databases): that data is restored from the NAS, not managed by Ansible.
- The NAS itself is out of scope; the host only mounts its shares.

## Target layout

The repository once the migration is complete. Folders marked "exists" are already there; the rest are
planned.

```
ansible.cfg                   Settings for ansible-pull on the host: roles path, inventory, the vars plugins
requirements.yml              The collections the playbooks use, pinned by version (community.docker and the
                              secrets backend's collection)
.sops.yaml                    With SOPS (D1): the age recipients; changed only by the maintainer
.github/CODEOWNERS            The maintainer owns bootstrap/, roles/pull/, ansible.cfg, requirements.yml,
                              inventories/home/, .sops.yaml and *.sops.yaml (plan-01)
bootstrap/
  bootstrap.sh                Run by the maintainer on a fresh host, in two steps: installs git, sops or op
                              and a pinned ansible-core, places or creates the backend's key and writes
                              /etc/home-server/pull.env; then, with --pull, the first ansible-pull run
  requirements-host.txt       ansible-core and its dependencies for the host, pinned by version and SHA-256
playbooks/
  site.yml                    The playbook ansible-pull runs: imports host.yml, then services.yml
  host.yml                    The base host: pull, users, ssh, packages, dotfiles, mounts, backup
  services.yml                docker, then compose_stacks
inventories/
  example/                    Documentation values only (192.0.2.0/24, example.com): the docs and tests use it
  home/                       The inventory ansible-pull uses: one logical host, homeserver, reached with
                              ansible_connection: local; no address, no real name (see Decisions, D2)
roles/                        (exists: roles/example, the template's, removed by the first role)
  pull/                       The systemd services and timers that run ansible-pull, and their failure hook
  users/                      The admin user, groups, sudo
  ssh/                        sshd hardening and authorized keys
  packages/                   Base packages, unattended upgrades, rsyslog, time zone
  dotfiles/                   zsh, starship, vim, aliases and git config for the admin user
  mounts/                     The NAS's CIFS shares as systemd mounts, with a credentials file
  backup/                     The nightly copy of the services' config data to the NAS
  docker/                     Docker Engine and the Compose plugin, daemon settings, start after the mounts
  compose_stacks/             The deployer: shared networks, each stack's files and .env, compose up
stacks/
  proxy/                      compose.yaml, plus fail2ban/ (seed script, jails, filter); Traefik's own config
                              and acme.json are appdata, not here
  monitoring/                 compose.yaml, plus telegraf/telegraf.conf
  media/                      compose.yaml
  home_automation/            compose.yaml
molecule/                     (exists) One scenario per role, plus one for the whole site playbook
```

On the host:

```
/etc/home-server/                   Root only, mode 0700
/etc/home-server/pull.env           Repository URL, ref, playbook, inventory and limit for ansible-pull (no
                                    secret), mode 0644
/etc/home-server/<backend key>      age.key or op-token: root only, mode 0400
/etc/home-server/gnupg/             With commit verification (D5): root's keyring with GitHub's web-flow key,
                                    mode 0700
/etc/home-server/restore-pending    Only during a reinstall: written by bootstrap.sh --host-only, removed by
                                    the maintainer after the restore; the backup refuses to run while it exists
/var/lib/home-server/checkout/      ansible-pull's working copy of this repository: root, mode 0700
/var/lib/home-server/last-success   Timestamp of the last successful run: root, mode 0644, so Telegraf's own
                                    uid can read it (read by monitoring)
/run/home-server/                   Root only, mode 0700 (RuntimeDirectory= of the pull units)
/run/home-server/pull.lock          The lock both pull services and bootstrap.sh --pull take, so two runs
                                    never overlap
/var/cache/home-server/             Root, mode 0755
/var/cache/home-server/plex-transcode/  Plex's transcoding scratch space: Plex's PUID:PGID, mode 0700
/opt/home-server/                   Root-owned, mode 0755, nothing in it writable by the admin user
/opt/home-server/venv/              The pinned ansible-core, root-owned
/opt/home-server/stacks/<stack>/    Each stack's compose.yaml, its files and its rendered .env (mode 0600)
/srv/appdata/<path>/                The services' config data (the old ~/config/<path>), backed up to the NAS
/mnt/nas/data, /mnt/nas/backup      The NAS's two shares
```

Everything root runs or reads to decide what to run (the checkout, the venv, the stacks, `/etc/home-server`)
is owned by root and writable only by root, so the admin user cannot change the code the next run applies;
the `pull` and `compose_stacks` scenarios check the owners and modes. That holds only while the admin user
is not in the `docker` group ([Security model](#security-model), D15).

## Roles

Each role configures one thing, takes every value as a variable with a documented default (or asserts it is
set), and has a molecule scenario of its own. The table gives each role's job, its main variables and what its
scenario proves. Variable names follow the `ansible-implement` skill: they start with the role's name.

| Role | What it does | Main variables | What molecule verifies |
|---|---|---|---|
| `pull` | Installs `home-server-pull.service` and `.timer`, `home-server-pull-full.service` and `.timer` (the daily full run), both services behind one `flock` in `/run/home-server`, the `OnFailure` hook and the log rotation; writes `/etc/home-server/pull.env`; owns the checkout's and `/opt/home-server`'s modes | `pull_repo_url`, `pull_ref`, `pull_playbook`, `pull_interval`, `pull_full_run_time`, `pull_notify_command` | The unit files' content and modes, the lock and the default `HOME_SERVER_PLAYBOOK` in both services; `systemd-analyze verify` on them where the image allows; the env file; the owners and modes of `/etc/home-server`, the checkout and `/opt/home-server` |
| `users` | Creates the admin user and its groups, sets its shell, gives it `sudo` with a password, locks the default DietPi or installer account if asked; creates the services' account (`PUID`/`PGID`): no login shell, no `sudo`, not in `docker`, never the admin user's uid or gids | `users_admin_name`, `users_admin_shell`, `users_admin_groups`, `users_admin_password_hash` (secret), `users_service_name` | The user, its groups and shell, the sudoers drop-in passes `visudo -c`; the service account's shell is `nologin`, it has no sudoers entry and no `docker` membership, and its uid and gid differ from the admin user's uid and groups |
| `ssh` | Writes an `sshd_config.d` drop-in: no root login, no password login, only listed users; installs authorized keys | `ssh_authorized_keys`, `ssh_allow_users`, `ssh_port` | The drop-in's content, `sshd -t` passes, the keys file's content and mode |
| `packages` | Installs the base package list, enables unattended upgrades and `rsyslog` (fail2ban's sshd jail reads `/var/log/auth.log`), sets the time zone and locale | `packages_base`, `packages_extra`, `packages_timezone` | Each package installed; the unattended-upgrades config; the time zone link |
| `dotfiles` | Deploys `.zshrc`, `.zlogout`, `.aliases`, starship's config, `.vimrc` with pinned vim plugins, and `.gitconfig` from variables | `dotfiles_user`, `dotfiles_git_name`, `dotfiles_git_email`, `dotfiles_vim_plugins` (name and commit) | Each file's content, owner and mode; plugins at their pinned commit |
| `mounts` | Writes `/etc/home-server/smb-credentials` (0600, from the secrets backend) and a systemd `.mount` and `.automount` per share | `mounts_shares` (list: remote, path, options), `mounts_smb_username`, `mounts_smb_password` (secret) | The credentials file's mode and the unit files' content; mounting itself cannot run in a container |
| `backup` | Installs a script and a systemd timer that copies `/srv/appdata` to the NAS with `rsync`, stopping the services that write a database first (D16) and starting them after, refusing an unmounted destination, an empty source or a pending restore (`/etc/home-server/restore-pending`), keeping dated logs and pruning old ones | `backup_source`, `backup_destination`, `backup_schedule`, `backup_log_retention_days`, `backup_quiesce`, `backup_restore_marker` | The script and units' content; the script's logic run against folders inside the container, including the refusals |
| `docker` | Installs Docker Engine and the Compose plugin at pinned versions, writes `daemon.json` (log rotation), adds a drop-in so Docker starts after the NAS's mounts (`RequiresMountsFor=`); adds `docker_users` to the `docker` group, empty by default (D15) | `docker_version` (Engine 28.0 or later, D6), `docker_compose_version`, `docker_daemon_options`, `docker_users`, `docker_requires_mounts` | Packages and versions, `daemon.json`, the drop-in's content; the daemon is not started in the container |
| `compose_stacks` | Creates the shared networks and the allowlist's writable folder, copies each enabled stack's folder to `/opt/home-server/stacks/<stack>`, renders its `.env` from variables and secrets and, where a stack asks for one, each secret as a file beside it, runs `docker compose up` for each stack, in order, only when something changed, and takes down the stacks listed as absent | `compose_stacks_enabled` (ordered list), `compose_stacks_absent`, `compose_stacks_networks`, `compose_stacks_env` (per stack, may hold secrets; the writable folder is `compose_stacks_env.media.PLEX_TRANSCODE_DIR`), `compose_stacks_secret_files` (per stack, secrets rendered as files), `compose_stacks_appdata_root` | The files and `.env` modes; `docker compose config` passes for each stack with the example values; each `.env`'s `PUID`/`PGID` is the `users` role's service account, never the admin user's uid or gids |

The order in `playbooks/site.yml` follows the dependencies: `pull` first (so a broken later role never leaves
the host without its timer), then `users`, `ssh`, `packages`, `dotfiles`, `mounts`, `backup`, `docker` and
last `compose_stacks`.

## Playbooks and inventories

Playbooks are thin (the `ansible-implement` skill): they name hosts and roles and nothing else.

```yaml
# playbooks/site.yml (planned)
- name: Configure the host
  ansible.builtin.import_playbook: host.yml

- name: Deploy the services
  ansible.builtin.import_playbook: services.yml
```

There are two inventories, and neither holds real data:

- `inventories/example/` holds documentation values, used by the docs and by the molecule scenarios that
  apply the whole site playbook:

  ```yaml
  # inventories/example/host_vars/homeserver.yml (planned)
  users_admin_name: admin
  packages_timezone: Etc/UTC
  mounts_shares:
    - remote: //192.0.2.10/data
      path: /mnt/nas/data
    - remote: //192.0.2.10/backup
      path: /mnt/nas/backup
  compose_stacks_env:
    proxy:
      DOMAIN: example.com
  ```

- `inventories/home/` is the inventory `ansible-pull` uses on the host. It names one logical host,
  `homeserver`, with `ansible_connection: local`, and holds only values that are not real data (the stacks
  to enable, the schedule, versions). The real values (the domain, the NAS's address, the user name, the
  e-mail addresses) and the secrets come from the secrets backend; where exactly is decision
  [D2](#decisions-for-the-maintainer), [ADR 0015](adr/0015-keep-the-real-host-values-with-the-secrets.md)
  (Proposed).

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

## Compose stacks

Each stack is a folder under `stacks/` with a `compose.yaml`, the files its services mount read-only (fail2ban's
jails, `telegraf.conf`), and nothing else. The Compose files are plain Compose, not Jinja templates: every
value that differs per host or is secret is a `${VARIABLE}` that Compose reads from the stack's `.env`, which
the `compose_stacks` role renders. This keeps the files deployable by `docker compose` alone, by Ansible today
and by a GitOps tool later ([ADR 0011](adr/0011-deploy-one-compose-project-per-stack-with-ansible.md)).
Every image is pinned by tag and digest (`image: <name>:<tag>@sha256:<digest>`), so a tag re-pushed upstream
never reaches the host without a PR: Renovate's Compose manager finds `stacks/*/compose.yaml` and, with
`pinDigests` (added to `.github/renovate.json5` by plan-07, the first stack), moves both together.

| Stack | Services (from the old Compose file) | Networks |
|---|---|---|
| `proxy` | `web` (Traefik), `authelia`, `fail2ban`, `fail2ban-ui`, `wg-easy` | `proxy-net`; Traefik also joins `media-net` and `monitoring-net`; `wg` is the stack's own |
| `monitoring` | `influxdb`, `telegraf`, `grafana`, `speedtest-tracker` | `monitoring-net`, `proxy-net` (speedtest-tracker) |
| `media` | `gluetun`, `transmission`, `sabnzbd`, `sonarr`, `sonarr-4k`, `radarr`, `radarr-4k`, `lidarr`, `chaptarr`, `prowlarr`, `flaresolverr`, `bazarr`, `plex`, `tautulli`, `audiobookshelf`, `notifiarr` | `media-net`, `monitoring-net` (tautulli) |
| `home_automation` | `homeassistant`, `esphome` | host network |

Rules that follow from splitting one Compose file into four projects:

- **Shared networks are external.** `proxy-net`, `media-net` and `monitoring-net` are created by the
  `compose_stacks` role (with `media-net`'s pinned subnet, which SABnzbd's trusted-proxy setting relies on),
  and every stack declares the ones it joins as `external: true`. No stack owns a network another stack
  uses, so taking a stack down never breaks another.
- **No `depends_on` across stacks.** Compose cannot express it. Home Assistant's dependencies on InfluxDB,
  Grafana and Transmission, and every service's dependency on Traefik, become the deployment order in
  `compose_stacks_enabled` (proxy, monitoring, media, home automation) plus the services' own retries.
  `depends_on` stays within a stack (transmission on gluetun, tautulli on plex).
- **No literal host path in the files.** Data paths start with `${APPDATA}` or `${MEDIA_ROOT}`:
  `/home/<user>/config/<path>` becomes `${APPDATA}/<path>` ([appdata table](#appdata-layout)) and
  `/home/<user>/nas/data` becomes `${MEDIA_ROOT}`. Any other host path a service needs is one of the named
  variables of the [host-path allowlist](#host-path-allowlist), set in `.env` by the role and mounted
  read-only (one writable exception, named there). A path relative to the stack's folder (`./fail2ban/...`)
  is the stack's own file, not a host path.
- **No time zone in each service.** `TZ=${TZ}` from `.env`, set from `packages_timezone`.
- **Files a service mounts from the repository** (fail2ban's `seed-config.sh`, jails and filters,
  `telegraf.conf`) live beside the stack's `compose.yaml` and are mounted by relative path, as today.
- **IDs from the host.** Telegraf's hard-coded Docker group ID (under D13(b) only) and the `PUID`/`PGID` of
  1000 become `.env` values the role reads from the host's facts. `PUID`/`PGID` is a dedicated service
  account the `users` role creates: no login shell, no `sudo`, not in `docker`, and never the admin user's
  uid or one of its gids (today's 1000 is the admin user). Whoever runs as `PUID` can read
  `/proc/<pid>/environ` and `/proc/<pid>/root` of every `PUID` container and the secret files readable by
  `PUID`, so the admin user must not share it. Keeping 1000 is possible only as an accepted risk, recorded
  beside D15, not chosen here.
- **Secrets as files where the image allows.** A secret a service reads from `.env` is in its container's
  environment, which `docker inspect` (and so anything that can read the Docker API) shows. Where an image
  reads a secret from a file (Compose `secrets:`, or a `*_FILE` variable), the stack uses that, with the
  file rendered by `compose_stacks` beside `.env`, readable only by root and the service's own uid; each
  stack's PRD lists which of its secrets can be files.

`.env` per stack, rendered by the role with mode `0600` and owner root, holds the stack's variables; only the
stack that needs a secret gets it (the media stack never sees Authelia's settings). The list of each stack's
variables, with which ones are secret, is in each stack's PRD.

### Host-path allowlist

The only host paths outside `${APPDATA}` and `${MEDIA_ROOT}` a stack may mount, each as a `.env` variable the
`compose_stacks` role sets (the default is the path on Debian). A stack PRD that needs another one adds a row
here in the same PR. Device paths under `devices:` are variables in the same way.

| Variable | Default | Stack: service | Mode | Why |
|---|---|---|---|---|
| `AUTH_LOG` | `/var/log/auth.log` | proxy: `fail2ban`, `fail2ban-ui` | read-only | The sshd jail reads it |
| `HOST_MODULES_DIR` | `/lib/modules` | proxy: `wg-easy` | read-only | Loads the WireGuard module, as today |
| `DOCKER_SOCKET` | `/var/run/docker.sock` | Under D13(a): proxy: the socket proxy only; monitoring: the stack's own socket proxy only. Under D13(b): proxy: Traefik; monitoring: `telegraf` | read-only mount; the API stays read-write, see D13 | Traefik's Docker provider; Telegraf's Docker input |
| `HOST_PROC` | `/proc` | monitoring: `telegraf` | read-only | Host CPU, memory, network and process metrics (`HOST_PROC` in Telegraf) |
| `HOST_SYS` | `/sys` | monitoring: `telegraf` | read-only | Host hardware and disk I/O metrics (`HOST_SYS` in Telegraf) |
| `HOST_OS_RELEASE` | `/etc/os-release` | monitoring: `telegraf` | read-only | The host's OS in the metrics' tags |
| `HOST_ROOTFS` | `/` | monitoring: `telegraf`, only if plan-08 shows the disk input needs it | read-only; uid 0 in the container would read root-only files (`age.key`, `op-token`, every `.env`), so Telegraf runs as a dedicated non-root uid:gid that no other service uses and that owns no host file, never `PUID` or the admin user's (plan-08) | Disk usage of the host's filesystems (`/hostfs` today); plan-08 prefers the narrower mounts above |
| `LAST_SUCCESS_FILE` | `/var/lib/home-server/last-success` | monitoring: `telegraf` | read-only | The age of the last good ansible-pull run |
| `HOST_MACHINE_ID` | `/etc/machine-id` | media: `notifiarr` | read-only (read-write today) | Notifiarr's stable client ID |
| `TUN_DEVICE` | `/dev/net/tun` | media: `gluetun` (device) | device | The VPN tunnel |
| `PLEX_TRANSCODE_DIR` | `/var/cache/home-server/plex-transcode` | media: `plex` | **read-write**, the one writable exception. `compose_stacks` creates it (parent `/var/cache/home-server` root, `0755`) owned by the media stack's `PUID`:`PGID`, mode `0700`, and fails if the path is a symlink; never under a sticky world-writable folder (`/tmp`, `/var/tmp`), where another local user could create it first. A `tmpfs` mount with no host path is the alternative plan-09 may choose | Scratch space for transcoding (`/tmp/transcoding` today); not appdata, not backed up |
| `HOST_DBUS_DIR` | `/run/dbus` | home_automation: `homeassistant` | read-only | Bluetooth, as today |
| `HA_SERIAL_DEVICE` | `/dev/ttyACM0` | home_automation: `homeassistant` (device) | device | The Zigbee stick |

Dropped from the old file: notifiarr's `/var/run/utmp` mount (it only shows logged-in users) and
`config/fail2ban-run`, the socket folder fail2ban and its UI share, which becomes a named volume of the proxy
stack (runtime state, neither restored nor backed up).

### Appdata layout

Every old `config/<path>` volume source keeps its relative path under `/srv/appdata`, so the restore in the
cut-over is a copy with no renames, and each stack mounts `${APPDATA}/<path>` with the same `<path>`. This
table is the mapping plan-12 restores and every stack PRD's mounts must match.

| Old source (`~/config/...`) | New source | Stack: service |
|---|---|---|
| `traefik` (Traefik's config, its dynamic config and `acme.json`) | `/srv/appdata/traefik` | proxy: `web` |
| `traefik-logs` | `/srv/appdata/traefik-logs` | proxy: `web`; read-only in `fail2ban`, `fail2ban-ui` |
| `authelia` | `/srv/appdata/authelia` | proxy: `authelia` |
| `fail2ban-lsio` | `/srv/appdata/fail2ban-lsio` | proxy: `fail2ban`; its `fail2ban/` subfolder in `fail2ban-ui` |
| `fail2ban-ui` | `/srv/appdata/fail2ban-ui` | proxy: `fail2ban-ui` |
| `fail2ban-run` | not restored: a named volume | proxy: `fail2ban`, `fail2ban-ui` |
| `wireguard` | `/srv/appdata/wireguard` | proxy: `wg-easy` |
| `influxdb2` | `/srv/appdata/influxdb2` | monitoring: `influxdb` |
| `grafana` | `/srv/appdata/grafana` | monitoring: `grafana` |
| `speedtest` | `/srv/appdata/speedtest` | monitoring: `speedtest-tracker` |
| `gluetun` | `/srv/appdata/gluetun` | media: `gluetun` |
| `transmission` | `/srv/appdata/transmission` | media: `transmission` |
| `sabnzbd` | `/srv/appdata/sabnzbd` | media: `sabnzbd` |
| `sonarr`, `sonarr-4k` | `/srv/appdata/sonarr`, `/srv/appdata/sonarr-4k` | media: `sonarr`, `sonarr-4k` |
| `radarr`, `radarr-4k` | `/srv/appdata/radarr`, `/srv/appdata/radarr-4k` | media: `radarr`, `radarr-4k` |
| `lidarr` | `/srv/appdata/lidarr` | media: `lidarr` |
| `chaptarr` | `/srv/appdata/chaptarr` | media: `chaptarr` |
| `prowlarr` | `/srv/appdata/prowlarr` | media: `prowlarr` |
| `bazarr/config` | `/srv/appdata/bazarr/config` | media: `bazarr` |
| `plex` | `/srv/appdata/plex` | media: `plex` |
| `tautulli` | `/srv/appdata/tautulli` | media: `tautulli` |
| `audiobookshelf` | `/srv/appdata/audiobookshelf` | media: `audiobookshelf` (its metadata stays under `${MEDIA_ROOT}`, as today) |
| `notifiarr` | `/srv/appdata/notifiarr` | media: `notifiarr` |
| `homeassistant` | `/srv/appdata/homeassistant` | home_automation: `homeassistant` |
| `esphome/config` | `/srv/appdata/esphome/config` | home_automation: `esphome` |

`flaresolverr` and `telegraf` have no config data. `${APPDATA}` is `/srv/appdata` on the host.

Deployment: for each enabled stack, in order, the role copies the folder, renders `.env`, and runs
`community.docker.docker_compose_v2` with `state: present`, `remove_orphans: true` and `pull: missing`. It
reports a change only when a container was created or recreated, so the second molecule converge, and an
`ansible-pull` run with nothing new, change nothing. A stack removed from `compose_stacks_enabled` is not
stopped automatically: `compose_stacks_absent` lists stacks to take down, so removing one is a deliberate
change.

## The ansible-pull flow

[ADR 0010](adr/0010-sync-the-host-with-ansible-pull-and-no-control-machine.md) records the decision; this is
how it runs. The user guide [How ansible-pull runs](guides/ansible-pull.md) is the maintainer's version.

### Bootstrap (once per install, by the maintainer)

0. Check the [preconditions](#trust-boundary-and-its-preconditions) on GitHub: `main`'s protection and
   CODEOWNERS. The host will run whatever `main` holds, as root.
1. Install Debian (decision [D3](#decisions-for-the-maintainer)) with an SSH server and the maintainer's
   key, by hand or from a preseed.
2. Download `bootstrap/bootstrap.sh` by the **full commit SHA** of a reviewed commit on `main` (a tag can be
   moved), compare its `sha256sum` with the value published in the PR or release notes that introduced that
   commit, read it, and run it as root. Never pipe it from the network into a shell (the old setup's
   `wget -O - ... | bash`).
3. **First step, `bootstrap.sh`:** it installs `git`, `python3-venv` and the backend's tool (`sops` at a
   pinned version and checksum, or the 1Password CLI), creates `/opt/home-server/venv` from
   `bootstrap/requirements-host.txt` (ansible-core pinned by hash, the version CI tests with), and installs the
   collections of `requirements.yml` into it.
4. It sets `umask 077` before it writes anything secret, then places the backend's key in
   `/etc/home-server/` (mode `0700`) with mode `0400`, owner root. Either the maintainer pastes an existing key
   (read with `read -rs`, never echoed; on a reinstall, the host's age identity from its backup), or, with
   SOPS on a new host, the script creates the host's age identity and prints its **public** key. The key never
   passes through a file in the repository or a command line.
5. It writes `/etc/home-server/pull.env` (repository URL, ref, playbook, inventory, limit) and **stops**,
   before any run that decrypts. With a new age identity the maintainer now adds its public key to
   `.sops.yaml` and re-encrypts (`sops updatekeys`) in a commit of their own, and merges it; with a pasted
   key that is already a recipient, or with 1Password, there is nothing to merge.
6. **Second step, `bootstrap.sh --pull`:** it runs the first `ansible-pull` in the foreground, so the
   maintainer sees its output, but as a transient systemd unit with the same properties as the pull
   services, not as a child of the maintainer's shell:

   ```bash
   systemd-run --unit=home-server-pull-bootstrap --wait --pipe --collect \
     -p Environment=HOME_SERVER_PLAYBOOK=playbooks/site.yml \
     -p EnvironmentFile=/etc/home-server/pull.env \
     -p RuntimeDirectory=home-server -p RuntimeDirectoryMode=0700 -p RuntimeDirectoryPreserve=yes \
     -p Environment=SOPS_AGE_KEY_FILE=/etc/home-server/age.key \
     /usr/bin/flock /run/home-server/pull.lock /opt/home-server/venv/bin/ansible-pull \
     --url '${HOME_SERVER_REPO}' --checkout '${HOME_SERVER_REF}' ... '${HOME_SERVER_PLAYBOOK}'
   ```

   The `SOPS_AGE_KEY_FILE` property is Option A's; with Option B the script passes
   `-p LoadCredential=op-token:/etc/home-server/op-token` in its place, never both, since `LoadCredential=`
   of a missing file fails the unit. The values are single-quoted so that systemd expands them from
   `EnvironmentFile=`, not the root shell; the command is the services' command below. So the first run takes the same lock, and gets the backend's key
   the same way, as every later run: the token is never exported into a shell or put on a command line. That
   run installs the `pull` role's units, and from then on the host keeps itself in sync.

**On a reinstall** of a host whose data is on the NAS, the stacks must not start on empty folders, and no
backup may run until the restore is complete: the nightly `rsync --delete` to the NAS's backup share, run
while `/srv/appdata` is only part restored, would delete from the NAS every file not yet restored, and that
copy may be the only one of the old host's data. So step 6 is `bootstrap.sh --pull --host-only`, which
writes `HOME_SERVER_PLAYBOOK=playbooks/host.yml` into `pull.env` and creates
`/etc/home-server/restore-pending`: the first run, and every timer run after it, applies only the host play
(no Docker, no stack), and the backup script refuses to run, and says so in its log, while the marker
exists. The maintainer then restores `/srv/appdata` ([appdata layout](#appdata-layout), plan-12),
preferably from a snapshot or copy of the backup share taken on the NAS before the reinstall rather than from
the share the backup writes to; sets `HOME_SERVER_PLAYBOOK=playbooks/site.yml` in `pull.env`, removes the
marker, and runs `systemctl start home-server-pull-full`, which deploys the stacks on the restored data. The
`pull` role never overwrites a `HOME_SERVER_PLAYBOOK` set there, as with the ref; both services also set
`Environment=HOME_SERVER_PLAYBOOK=playbooks/site.yml` before their `EnvironmentFile=`, so a `pull.env`
without the line still runs the whole site playbook.

### Every run

Two `Type=oneshot` services, each started by its own timer, run the same command as root, through one lock.
Both set `Environment=HOME_SERVER_PLAYBOOK=playbooks/site.yml`, then `EnvironmentFile=/etc/home-server/pull.env`
(which overrides it), and `RuntimeDirectory=home-server` with `RuntimeDirectoryMode=0700` and
`RuntimeDirectoryPreserve=yes`, so the lock is in a folder only root can write:

| Unit | Timer | Command |
|---|---|---|
| `home-server-pull.service` | `home-server-pull.timer`: 5 minutes after boot, then every 30 minutes, up to 5 minutes' random delay | The command below, with `--only-if-changed` |
| `home-server-pull-full.service` | `home-server-pull-full.timer`: once a day at `pull_full_run_time` | The same command without `--only-if-changed` |

```bash
/usr/bin/flock /run/home-server/pull.lock \
  /opt/home-server/venv/bin/ansible-pull \
  --url "$HOME_SERVER_REPO" --checkout "$HOME_SERVER_REF" \
  --directory /var/lib/home-server/checkout \
  --inventory inventories/home/hosts.yml --limit homeserver \
  --only-if-changed \
  "$HOME_SERVER_PLAYBOOK"
```

- **Schedule.** `--only-if-changed` makes a 30-minute run with no new commit a no-op. The daily full run
  applies whether or not a commit arrived, so drift on the host (a file edited by hand, a container stopped)
  is put back within a day.
- **No overlap.** systemd never starts one `oneshot` unit twice at once, but it does start two different units
  together: a full run can fire while a 30-minute run is still going. Both services therefore wrap
  `ansible-pull` in `flock` on `/run/home-server/pull.lock`, and so does `bootstrap.sh --pull`: the second
  run waits for the first to finish (each unit's `TimeoutStartSec=` bounds the wait), so two runs never
  share the checkout, a stack's `.env` or `docker compose up` at once. The lock is not in the world-writable
  `/run/lock`, where any local user could create it first and hold it, stopping every run. The `pull`
  scenario checks the lock and the runtime directory in both units.
- **Ref.** The host tracks `main` (decision [D4](#decisions-for-the-maintainer)), which is the reviewed state
  only while the [preconditions](#trust-boundary-and-its-preconditions) hold. To hold the host at a known
  commit, for a rollback or during a risky change, the maintainer sets `HOME_SERVER_REF` in
  `/etc/home-server/pull.env` to a **full commit SHA**, never a tag: the preconditions protect `main` only,
  and any writer with `contents: write` (the agents' App and the release App included) can create or move a
  tag without review. The `pull` role never overwrites a ref (or a `HOME_SERVER_PLAYBOOK`) set there by
  hand.
- **Commit verification (planned hardening).** `ansible-pull --verify-commit` refuses a checked-out commit
  whose signature does not verify against the keys in root's keyring. With GitHub's web-flow key there, it
  proves that the commit was **created on github.com**, not that it came through an approved merge: GitHub
  signs with that key every commit it creates, including web edits and commits any token holder or App (the
  agents' bot included) makes through the API. It stops a commit made elsewhere and pushed, such as one from
  a stolen token's local clone; it does not replace branch protection, and it checks the tip commit only.
  Decision [D5](#decisions-for-the-maintainer).
- **Secrets.** The run decrypts secrets on the host, in memory, at the time the variables are read: with SOPS,
  the `community.sops.sops` vars plugin reads `*.sops.yaml` files in the inventory with the age key at
  `/etc/home-server/age.key` (the unit sets `SOPS_AGE_KEY_FILE`); with 1Password, the unit loads the service
  account token with `LoadCredential=op-token:/etc/home-server/op-token`, so it is a file in the unit's
  `$CREDENTIALS_DIRECTORY` and not in the environment that every module and child process of the run
  inherits; only the lookup reads it (as the lookup's token option, or through a small wrapper that sets it
  for `op` alone). That keeps the token out of environments, process listings and accidental dumps (a
  module's debug output, a crash report); it does not keep it from a malicious task, which runs as root and
  can read the credentials directory like the key file. Against that, review of what reaches `main` remains
  the control. The first run, `bootstrap.sh --pull`, gets the key the same way (Bootstrap, step 6).
  Decrypted values reach only the files that need them (a stack's `.env`, the SMB
  credentials file), each mode `0600`; every task that handles one sets `no_log: true`.
- **Logs.** Output goes to the journal (`journalctl -u home-server-pull`). Ansible's `no_log` keeps secrets out
  of it.
- **Failure.** A failed run exits non-zero; systemd marks the unit failed and starts
  `home-server-pull-failure.service` (`OnFailure=` on both services), which runs `pull_notify_command` (by
  default a mail through the host's `mailutils`, as the old backup did; a push notification is a later
  option) with the failed unit's name and the last lines of its journal. A failed run leaves
  the host as far as it got: every role is idempotent, so the next run, or a fix merged to `main`, carries on
  from there. Monitoring reads `/var/lib/home-server/last-success` and alerts when it is older than a day.
- **A run that breaks ansible-pull itself** (a bad `pull` role or `ansible.cfg`) cannot fix itself: the
  maintainer reverts the change on `main` and runs `systemctl start home-server-pull` over SSH, or pins
  `HOME_SERVER_REF` to the last good commit. The `pull` role is first in the play for this reason, and its
  molecule scenario checks the unit files before anything else changes.

Agents never run `ansible-pull`, here or anywhere (CLAUDE.md, Project rules): the timer on the host is the
only thing that runs it, apart from the maintainer.

## Secrets

Two backends were asked for; [ADR 0012](adr/0012-choose-the-secrets-backend-sops-and-age-or-1password.md)
weighs them, recommends **SOPS with age**, and is **Proposed: the maintainer decides**. Until it is accepted,
the PRDs that need a secret are written so either backend fits: roles take secrets as ordinary variables, and
only the inventory layer (vars plugin or lookup) depends on the backend.

| | SOPS and age | 1Password service account |
|---|---|---|
| Where the secrets live | In this repository, as `*.sops.yaml` files whose values are encrypted to the host's age public key and the maintainer's | In a 1Password vault the service account can read |
| What the host holds | One age private key, `/etc/home-server/age.key` | One service account token, `/etc/home-server/op-token`, delivered to the run by `LoadCredential=` |
| What a run needs | Nothing outside the host: decryption is local | 1Password's API, reached over the network, within the account's rate limits |
| Adding a secret | An agent's PR names the variable; the maintainer runs `sops` on their machine and commits the encrypted value in a commit of their own | The maintainer adds an item in 1Password, and a PR adds the reference to it |
| Review | The PR shows which key changed, never its value, so only the maintainer may change these files | The PR shows the reference; the value's change is invisible to git, so every new reference is checked against the PRD |
| History | Every version of every secret is in git, encrypted, forever (the repository is public) | 1Password keeps the item's history, outside git |
| Tooling | `sops` on the host and the maintainer's machine; the `community.sops` collection | The `op` CLI on the host; the `community.general.onepassword` lookup |

Either way:

- The agents never decrypt. They hold no age private key and no 1Password token (CLAUDE.md, rule 3, and the
  deny rules of [ADR 0006](adr/0006-keep-the-host-secrets-for-one-command-and-the-1password-token-out-of-what-it-starts.md)
  already refuse `op`). A change that needs a new secret names the variable in `inventories/example/` (with a
  made-up value) and in its PRD; the maintainer adds the value.
- **Only the maintainer changes encrypted files** (CLAUDE.md, Project rules). With SOPS, anyone can encrypt
  to the public recipients, so a PR could replace `secrets.sops.yaml` with values of its author's choosing
  (an SSH key, a password hash) that the reviewer sees only as ciphertext and the host applies as root. So
  `.sops.yaml` and every `*.sops.yaml` are changed only in the maintainer's own commits; CODEOWNERS names
  the maintainer for them, and an agent's PR that touches one is refused. An agent cannot add a placeholder
  to an existing SOPS file anyway: that needs the data key, which means decrypting. How the maintainer's own
  commits reach `main` is decision [D17](#decisions-for-the-maintainer).
- **Checks, not only review.** Two required CI checks back that rule (a later `.github` change, plan-04):
  every value in every `*.sops.yaml` is encrypted (`sops` metadata present, no plain value), and a PR that
  changes `.sops.yaml` or a `*.sops.yaml` fails unless the maintainer opened it and every commit touching one
  is signed by the maintainer's account (verified by GitHub), never judged by a commit's author name or email,
  which the pusher sets. GitHub signs with web-flow every commit it creates for any user ("Update branch",
  "Resolve conflicts", the web editor, the API), so a web-flow commit passes only if its author resolves to
  the maintainer's account and it is a merge commit that brings each encrypted file in unchanged from one of
  its parents (or, the alternative, the maintainer rebases locally and signs, and web-flow commits never pass). Since a `pull_request` run uses the PR's own copy of
  a workflow, that check runs from the base branch's copy (`pull_request_target`, no checkout of the PR's
  code, read-only permissions, no secrets; plan-04 has the details), and the workflow is in CODEOWNERS as the
  human layer. On the maintainer's machine, a
  pre-commit hook that runs the same encrypted-values check stops a plain file before it is ever committed.
- **Option B's counterpart:** a PR could add an `op://` reference to any item the service account can read
  and render it somewhere readable. The vault is the host's alone, and review checks that every new
  reference names an item the PRD lists, rendered only into a `0600` file with `no_log`.
- **Public keys are not secrets.** `ssh_authorized_keys` (public keys, without their comments) stays in plain
  text where review can see it, so a PR cannot slip in a key unseen; it goes in an encrypted file only if the
  maintainer decides a public key is real data ([ADR 0015](adr/0015-keep-the-real-host-values-with-the-secrets.md),
  D2). The admin password hash is a secret and lives in the backend.
- The molecule scenarios use made-up values passed as plain variables in `converge.yml` (`changeme`,
  `example.com`), never the backend.
- The [Add a secret](guides/add-a-secret.md) guide is the maintainer's procedure for both.

## Security model

Who and what the host trusts, and the risks the plan accepts or leaves to a decision.

### Trust boundary and its preconditions

`ansible-pull` runs whatever the tracked ref holds (the playbooks, the roles, `ansible.cfg`, its plugins and
the collections `requirements.yml` names) as root, within 30 minutes of a merge, with no further gate. So
anyone who can put a commit on `main` has root on the host. The trusted writers are the maintainer (who
approves and merges every PR) and, only through PRs the maintainer approves, the agents' bot account and the
GitHub Apps (Renovate, the release App). The maintainer checks these preconditions on GitHub before the first
`bootstrap.sh --pull`, and after any change to the repository's settings:

- `main` is protected (a branch protection rule or ruleset): a pull request with at least one approving
  review is required, `require_last_push_approval` is on, force-pushes and deletions are blocked, and no
  App, bot or agent account may bypass the rule or push to `main` directly. The only bypass, if any, is the
  maintainer's own account, in the mode "for pull requests only", so even the maintainer's commits reach
  `main` through a PR on which CI runs (decision D17). A bypass actor applies to the whole repository, not to
  some files, so keeping it to the maintainer's own encrypted-value PRs is procedure, not a rule GitHub
  enforces; the account has 2FA, and no classic personal access token with `repo` scope sits on a shared
  machine.
- `.github/CODEOWNERS` (plan-01) names the maintainer for `bootstrap/`, `roles/pull/`, `ansible.cfg`,
  `requirements.yml`, `inventories/home/`, `.sops.yaml` and `*.sops.yaml`, and the rule requires a code
  owner's review.
- Renovate never automerges (`automerge: false` in `.github/renovate.json5`, as today).
- The host never tracks or pins a tag (`HOME_SERVER_REF` is `main` or a full commit SHA): tags are outside
  `main`'s protection. If D4 ever chooses release tags, a tag ruleset on `refs/tags/*` that blocks update and
  deletion and restricts creation to the maintainer and the release App becomes a precondition too.

To cut the host off from the repository at once (a suspected compromise of `main` or of a writer), on the host
as root: pin `HOME_SERVER_REF` in `/etc/home-server/pull.env` to the full SHA of the last commit known good,
or stop the timers with `systemctl disable --now home-server-pull.timer home-server-pull-full.timer`. Commit
verification (D5) narrows what reaches the host to commits created on github.com; it does not replace these
preconditions.

### Containers with host access

Several services keep the host access they have today; each is a decision, not an accident of the copy:

- **The Docker socket** is mounted into Traefik, which serves the internet, and into Telegraf. `:ro` on the
  mount does not limit the API: whoever controls either container controls Docker, which is root on the host,
  and the host holds the backend's key. Decision [D13](#decisions-for-the-maintainer): a filtering socket
  proxy that allows only the read endpoints each client calls, or the risk accepted as it is today.
  - The proxy's allowlist is by method and exact path, not by section: `GET` on `/_ping`, `/version` and
    `/info` (both clients call them first and fail without them), `/containers/json`, `/containers/{id}/json`,
    `/containers/{id}/stats` (Telegraf's proxy only), `/networks`, `/networks/{id}` and `/events`; nothing
    else. A `GET` under `/containers/` is not therefore read-only in effect: `archive` (what `docker cp`
    reads, mounted paths included), `export` (the whole filesystem), `logs`, `attach` (including
    `/attach/ws`), `top` and `changes` are refused. So the proxy must filter by path (a regex allowlist, for
    example); one that allows a whole section such as "containers, read" does not qualify.
  - It stops a compromised Traefik from being root on the host through the API, but not from reading
    secrets: `GET /containers/{id}/json`, which Traefik's provider needs, returns every container's
    `Config.Env`, so every secret a stack passes as an environment variable. Hence the rule to pass secrets as
    files where the image allows ([Compose stacks](#compose-stacks)).
  - The proxy is reachable only on a network of its own: in the proxy stack, an `internal: true` network
    that only the socket proxy and Traefik join, never `proxy-net` or `monitoring-net`, where every routed
    or monitoring service would reach the API. Telegraf gets a second proxy instance in the monitoring stack,
    on that stack's own `internal: true` network, so no stack depends on another's service (ADR 0011).
  - Each client finds its proxy through a `.env` variable, `DOCKER_HOST` (the proxy's `tcp://` address on
    that network), and no longer mounts the socket.
  - The socket proxy is the control for Traefik. Telegraf's host exposure comes mostly from `privileged` and
    the host's root filesystem, which plan-08 removes (next item).
- **Privileged containers, host networking and capabilities:** `homeassistant` (privileged, host network,
  `NET_ADMIN`, `NET_RAW`), `esphome` (privileged, host network), `plex` (host network), `fail2ban` (host
  network, `NET_ADMIN`, `NET_RAW`), `wg-easy` (`NET_ADMIN`, `SYS_MODULE`) and `gluetun` (`NET_ADMIN`, the tun
  device). Decision [D14](#decisions-for-the-maintainer): carry them over as accepted debt and narrow them in
  a later PRD, or narrow each in its stack's PRD now. `telegraf` (privileged today, with the host's root
  filesystem) is not part of D14: whatever D14 decides, plan-08 drops its `privileged`, runs it as a
  dedicated uid:gid (the image's own `telegraf` user, or `TELEGRAF_UID`/`TELEGRAF_GID` in `.env`) that no
  other service uses and that owns no host file, never `PUID`, the admin user's uid or gid 0, and gives it
  the narrow read-only mounts of the [allowlist](#host-path-allowlist) (`/proc`, `/sys`, `/etc/os-release`)
  instead of `/` (kept read-only only if its disk input needs it, and then readable only as that uid): a
  privileged Telegraf is root on the host, a uid-0 one with `/` mounted reads the backend's key, and one
  running as `PUID` with the host's `/proc` reads `/proc/<pid>/environ` and `/proc/<pid>/root` of every
  media service, so their secrets.
- **The admin user in the `docker` group** is root without a password (`docker run -v /:/host ...`): it
  could read the backend's key and every `.env`, and change what root runs next. It undoes the password on
  `sudo` (defect 3's fix) and the root-only modes above. Decision [D15](#decisions-for-the-maintainer): no
  `docker` group membership (`sudo docker`), or the risk accepted.

### The LAN-only names

The old setup serves its internal names (a `.home` suffix; `home.arpa` is the reserved choice for new names)
over plain HTTP. Authelia over HTTP protects nothing against someone on the LAN: its login, session cookie
and forward-auth headers can be read and replayed there. So admin UIs are protected by Authelia only on HTTPS
routes. Decision [D12](#decisions-for-the-maintainer): HTTPS on the LAN-only names, or plain HTTP on the LAN
recorded as an accepted risk. Either way the admin UIs (the Traefik dashboard, wg-easy, fail2ban-ui, Grafana,
InfluxDB) are reached from the network only through Traefik with Authelia, and any port they publish binds
`127.0.0.1` only (fail2ban calls back to its UI there; Home Assistant, on the host network, reaches InfluxDB
there). That binding holds only on Docker Engine 28.0 or later: before 28.0, a machine on the same LAN
segment could reach a port published on `127.0.0.1` by sending packets for it to the host's MAC address. So
D6 pins Engine 28.0 or later, and plan-06 checks it.

## Testing

[ADR 0013](adr/0013-test-the-roles-with-molecule-in-containers.md) records the approach; the `ansible-tdd`
skill is the procedure. In short:

- Every role gets a molecule scenario, `molecule/<role>/`, written first (red) by the tester and made to pass
  (green) by the coder. A `site` scenario applies `playbooks/site.yml` with the example inventory, so the
  roles are tested together and in order.
- The instances are containers from the pinned image of `molecule/driver/Containerfile` (Debian trixie with
  Python), started by nerdctl in the VM and docker in CI. Never a real host, a VM of its own or a cloud
  instance.
- Every scenario converges twice; the second run must change nothing.
- `verify.yml` asserts with Ansible's own modules (`ansible.builtin.stat`, `slurp`, `command` with
  `changed_when: false`) on files, packages, users and the output of checkers (`sshd -t`, `visudo -c`,
  `docker compose config`).

What a container cannot show, and how each part is covered instead:

| Not possible in a container | Covered by |
|---|---|
| systemd running units and timers | The unit files' content; `systemd-analyze verify` where the image has systemd's tools |
| Mounting CIFS shares | The unit files and the credentials file; the mount itself on the maintainer's first apply |
| Running the Docker daemon and the containers | Packages, `daemon.json` and the drop-in; `docker compose config` on each stack, which needs no daemon |
| `ansible-pull` against GitHub | The unit's command line; ansible-pull itself only on the host |
| Decrypting with the real key | Roles take plain variables; one scenario may test the vars plugin with a throwaway key made in the test, never committed |
| Two pull runs at once | The lock in both units' `ExecStart=`; `flock` itself is util-linux's |

What is left is the maintainer's first apply of each milestone on the host, which each PRD's last acceptance
criterion names.

## Later: GitOps for Compose

The design leaves room for a GitOps tool to take over the stacks later, without rework:

- The stacks are plain Compose files in `stacks/<stack>/`, with every per-host value and secret in a `.env`
  the files only reference. A tool that watches a folder of a Git repository and runs `docker compose up`
  (several exist, some with SOPS support) can deploy them as they are.
- The deployer is one role, `compose_stacks`, with one switch per stack. Moving a stack to GitOps means
  removing it from `compose_stacks_enabled` (so Ansible stops deploying it, without taking it down) and
  pointing the tool at its folder.
- Ansible keeps the host (Docker, networks, mounts, backup) and could deploy the GitOps agent itself as one
  more stack.
- The secrets backend decides how the tool gets `.env`: with SOPS, the tool decrypts with the same age key;
  with 1Password, the tool needs its own token or Ansible keeps rendering the `.env`.

That move is a later PRD and an ADR that supersedes part of ADR 0011; nothing in this plan depends on it.

## Mapping from the old setup

Every part of the old repository (`timothymamo/nuc-dietpi-install`, the `main` branch as read for this plan)
and where it goes. Paths on the left are the old repository's; on the right, this project's.

| Old path | What it does | New home |
|---|---|---|
| `README.md` | Manual install and setup steps | [Bootstrap a host](guides/bootstrap-a-host.md) and `bootstrap/bootstrap.sh` |
| `dietpi.txt` | DietPi unattended-install answers: locale, network, SSH server, software IDs, SSH public key | Debian's installer or a preseed (D3); the public key goes to `ssh_authorized_keys`, without its comment, in plain text (or encrypted, if D2 says so); locale and time zone to `packages`. Its `AUTO_SETUP_CUSTOM_SCRIPT_EXEC` points at a script no longer in the repository: dropped |
| `root-install-script.sh`: create user, passwordless sudo | The admin user | `users` |
| `root-install-script.sh`: write `authorized_keys`, `PermitRootLogin no` | SSH access | `ssh` (also disables password login, as DietPi's `SOFTWARE_DISABLE_SSH_PASSWORD_LOGINS=1` did) |
| `root-install-script.sh`: `apt install ...`, `rsyslog` | Base packages | `packages` (`build-essential` only if still needed: D7) |
| `root-install-script.sh`: starship `curl \| sh` | The prompt | `dotfiles` (Debian's `starship` package, or a release pinned by checksum) |
| `root-install-script.sh`: append to `/etc/fstab`, `mount` | The NAS's two CIFS shares | `mounts` (systemd mount units, credentials file from the backend) |
| `root-install-script.sh`: `cp -R /mnt/backup/.../config` | Restore the services' config data | Cut-over PRD (plan-12): a one-time restore into `/srv/appdata`, by the maintainer, path for path ([appdata layout](#appdata-layout)) |
| `root-install-script.sh`: `/etc/cron.daily/rsync-nas` | Daily rsync of config data to the NAS, dated logs, 14-day log pruning | `backup` (systemd timer, fixed script) |
| `root-install-script.sh`: clone repo, symlink everything into home, delete `.git` | Deploy the dotfiles and the Compose folder | `dotfiles` (files rendered per user) and `compose_stacks` (`/opt/home-server/stacks`); ansible-pull's checkout replaces the clone |
| `root-install-script.sh`: vim-plug and five plugins cloned at their default branch | Vim plugins | `dotfiles` (each plugin pinned to a commit) |
| `root-install-script.sh`: `usermod -aG docker`, `systemctl enable docker` | Docker access | `docker` |
| `root-install-script.sh`: `ExecStartPre=/bin/sleep 15` in Docker's unit ("DID NOT WORK") | Start Docker after the NAS | `docker` (a drop-in with `RequiresMountsFor=` the shares' paths) |
| `root-install-script.sh`: `chown -R` of the home ("DOESN'T ALWAYS WORK") | Ownership | Each role sets owner, group and mode on what it writes |
| `user-install-script.sh`: `ssh-keygen` (ed25519 and RSA), `~/.ssh/config` for GitHub | Keys for the user to push to GitHub from the host | Dropped: the host only pulls over HTTPS; no private key is made on the host (D8) |
| `user-install-script.sh`: docker zsh completion | Shell completion | `dotfiles` |
| `user-install-script.sh`: `chsh` to zsh | Login shell | `users` (`users_admin_shell`) |
| `user-install-script.sh`: `.gitconfig` from example with `HOST` | Git identity | `dotfiles` (`dotfiles_git_name`, `dotfiles_git_email` from the backend) |
| `user-install-script.sh`: `.smbcredentials` from example | NAS credentials | `mounts` (`/etc/home-server/smb-credentials`, 0600, from the backend) |
| `user-install-script.sh`: `docker compose up` | Start the services | `compose_stacks` |
| `user-install-script.sh`: iptables rules between two bridge networks ("UNSURE IF NEEDED") | Cross-network traffic | Dropped: services that must talk share an external network |
| `user-install-script.sh`: `passwd`, `poweroff --reboot` | Set a password, reboot | `users` (`users_admin_password_hash` from the backend); reboots only when the maintainer chooses |
| `.zshrc`, `.zlogout`, `.aliases`, `.vimrc`, `.config/starship.toml` | The admin user's shell environment | `roles/dotfiles/files/` or `templates/` (aliases with personal hosts become variables; `dclean`, which prunes volumes, is dropped or renamed so it is not typed by accident: D9) |
| `.gitconfig-example` | Git config template | `roles/dotfiles/templates/gitconfig.j2` |
| `.smbcredentials-example` | SMB credentials template | `roles/mounts/templates/smb-credentials.j2` |
| `fstab-example` | Reference fstab (LVM root, swap, tmpfs, NAS) | Only the NAS lines matter: `mounts`. The rest is the installer's |
| `.gitignore` | Ignores `.env` and service data | Not needed: no `.env` or data in this repository |
| `renovate.json` | Weekly image updates; regex versioning for the nightly prowlarr and lidarr tags | `.github/renovate.json5` (exists): the two `packageRules` move there with the media stack |
| `docker-compose/.env-example` | The services' secret and per-host variables | Each stack's `.env`, rendered by `compose_stacks` from the inventory and the backend |
| `docker-compose/docker-compose.yaml`: `web`, `authelia`, `fail2ban`, `fail2ban-ui`, `wg-easy` | Reverse proxy, auth, bans, VPN server | `stacks/proxy/compose.yaml` |
| `docker-compose/docker-compose.yaml`: `influxdb`, `telegraf`, `grafana`, `speedtest-tracker` | Metrics | `stacks/monitoring/compose.yaml` |
| `docker-compose/docker-compose.yaml`: `gluetun`, `transmission`, `sabnzbd`, the \*arr services, `flaresolverr`, `plex`, `tautulli`, `audiobookshelf`, `notifiarr` | Media | `stacks/media/compose.yaml` |
| `docker-compose/docker-compose.yaml`: `homeassistant`, `esphome` (and the commented-out `zigbee2mqtt`, `mosquitto`) | Home automation | `stacks/home_automation/compose.yaml` (the commented-out two stay out) |
| `docker-compose/docker-compose.yaml`: `networks:` | Four bridge networks, `media-net`'s pinned subnet, `wg`'s IPv4 and IPv6 subnets | `compose_stacks_networks` (the three shared ones); `wg` in the proxy stack |
| `docker-compose/services/fail2ban/` | Jails, a custom filter, a seed script | `stacks/proxy/fail2ban/` |
| `docker-compose/services/telegraf/telegraf.conf` | Telegraf's inputs and InfluxDB output | `stacks/monitoring/telegraf/telegraf.conf` (its InfluxDB URL becomes the service name on `monitoring-net`) |

Not in the old repository but on the host today, and so not migrated by Ansible: the services' config data
(restored from the NAS in the cut-over), including Traefik's own config, its dynamic config and `acme.json`
(in `config/traefik`, [appdata layout](#appdata-layout)).

## Defects of the old setup that the migration fixes

Found while reading the old repository. Each is fixed by the role or stack named, not copied over.

1. Scripts are not idempotent: a second run appends the NAS lines to `/etc/fstab` again. (Every role.)
2. Installation is piped from the network into a root shell (`wget ... | bash`, `curl ... | sh`).
   (`bootstrap.sh` is downloaded by commit, checked against its published checksum and read first; starship
   from a package or a pinned checksum.)
3. The admin user has passwordless `sudo` until the very last step sets a password. (`users`; the fix holds
   only if the admin user is not in the `docker` group, D15.)
4. The Docker start delay does not work, by its own comment. (`docker`, `RequiresMountsFor=`.)
5. The iptables rules between Docker networks are not persistent and pick the networks by grepping routes.
   (Dropped; shared external networks.)
6. The backup passes `--rsh` to a local copy, has a stray `file.txt` argument, `exit -1`, and copies the live
   InfluxDB and SQLite databases while they are written. (`backup`: it stops the services that write a
   database for the copy and starts them after, per D16; with D16's other option, only InfluxDB is consistent
   and this defect is fixed only in part, which plan-11 then says.)
7. The fstab comment says the SMB credentials file does not work and a username and password go in the line
   itself. (`mounts`: a root-only credentials file with systemd mount units.)
8. Several variables the Compose file reads are missing from `.env-example` (the ACME e-mail, the WireGuard
   host, allowed IPs and DNS, the notifiarr key and password), and some in it are no longer used (the Pi-hole
   password and the Telegraf database password). (Each stack's PRD lists its variables.)
9. The gluetun WireGuard private key is read from a variable named for a token. (The media stack names it
   for what it is.)
10. Telegraf runs with a hard-coded Docker group ID. (Read from the host's facts.)
11. The Traefik dashboard is served without authentication on plain HTTP. (The proxy stack puts it behind
    Authelia on HTTPS or drops it: D12.)
12. The vim plugins and their manager are cloned at whatever their default branch holds. (`dotfiles`, pinned.)

## Decisions for the maintainer

Each needs the maintainer's choice before the PRD it blocks starts. The recommendation is the planner's.

| # | Decision | Options | Recommendation | Blocks |
|---|---|---|---|---|
| D1 | Secrets backend ([ADR 0012](adr/0012-choose-the-secrets-backend-sops-and-age-or-1password.md), Proposed) | SOPS and age in the repository; 1Password service account | **SOPS and age**, with a post-quantum age identity and the private key backed up in the maintainer's 1Password. Before plan-04 relies on it, confirm the pinned `sops` release accepts age's post-quantum recipients; if not, start with an X25519 identity and rotate to post-quantum when it does | plan-04 onwards |
| D2 | Where the real, non-secret host values live (domain, NAS address, user name, e-mail addresses), whether an encrypted real value satisfies "Never commit real data", and whether SSH public keys are real data ([ADR 0015](adr/0015-keep-the-real-host-values-with-the-secrets.md), Proposed) | (a) encrypted in the repository with the secrets (SOPS); (b) in 1Password with the secrets; (c) a host-local file `/etc/home-server/host.yml` written at bootstrap | **(a) with SOPS, or (b) with 1Password**: the same place as the secrets, so the host is rebuilt from the repository and one key. Public keys, without comments, in plain text so review sees them | plan-01 (inventory shape), plan-02, plan-04 |
| D3 | Base OS ([ADR 0014](adr/0014-run-the-host-on-debian-rather-than-dietpi.md), Proposed) | Keep DietPi; plain Debian 13 | **Debian 13**: the molecule image is Debian trixie, and DietPi's own tools rewrite files the roles manage | plan-01 |
| D4 | The ref the host tracks | `main`; release tags; a `production` branch | **`main`**, with `HOME_SERVER_REF` in `pull.env` to pin a full commit SHA by hand, never a tag. Release tags would need a tag ruleset on `refs/tags/*` (update and deletion blocked, creation only by the maintainer and the release App) as one more precondition, since any writer can otherwise create or move a tag without review; a `production` branch would need the same protection as `main` | plan-01 |
| D5 | Verify commit signatures in ansible-pull | Yes, trusting GitHub's web-flow key, pinned by fingerprint; no | **Yes**, once the first run works without it. It proves a commit was created on github.com (which includes web edits and API commits by any token holder or App), so it stops a commit made elsewhere and pushed; it does not prove an approved merge, does not replace branch protection, and checks the tip commit only. Cost: a rotation of GitHub's key stops every run until the new key is installed (plan-01, milestone 4). It relies on every commit reaching `main` through a merge on github.com, which D17's recommendation keeps true; a direct push by the maintainer would need the maintainer's own signing key pinned beside the web-flow key | plan-01 (as a follow-up milestone) |
| D6 | Docker packages | Debian's `docker.io` and Compose plugin; Docker's own apt repository | **Docker's apt repository**, pinned by version, **Engine 28.0 or later** (a port published on `127.0.0.1` is reachable from the LAN segment on earlier Engines, which the loopback-only rule of the [security model](#the-lan-only-names) relies on): the Compose v2 plugin and current Engine, and Renovate can follow the pins with a custom manager | plan-06 |
| D7 | Package list | Keep the old list; trim it | **Trim**: drop `build-essential`, `nfs-common` (only CIFS is mounted) and the font (no desktop) unless the maintainer uses them | plan-02 |
| D8 | SSH keys on the host | Generate a key pair for the user, as today; none | **None**: the host pulls over HTTPS and pushes nothing | plan-02 |
| D9 | The `dclean` alias, which prunes all images and volumes | Keep; rename; drop | **Drop** (or rename to something not typed by accident): a volume prune deletes named volumes' data | plan-03 |
| D10 | Backup method | rsync of `/srv/appdata` to the NAS, as today, fixed; restic with snapshots | **rsync first** (parity, the cut-over relies on the NAS copy's layout), restic as a later PRD | plan-11 |
| D11 | Failure notification | Mail through `mailutils`; a push service | **Mail** to start (the host already sends it), a push service later | plan-01 |
| D12 | Transport of the LAN-only names (the old `.home` suffix) and their admin UIs ([security model](#the-lan-only-names)) | (a) plain HTTP on the LAN, recorded as an accepted risk: Authelia then protects nothing against the LAN; (b) HTTPS on the LAN-only names: names under the public domain resolved only on the LAN, with the certificate the DNS challenge already issues, nothing exposed; (c) HTTPS from an internal CA, its root installed on every client | **(b)**, with a **wildcard certificate** (`*.<domain>`, which the DNS challenge allows) rather than one per name, so the LAN-only names never appear in the public Certificate Transparency logs; Authelia in front of the Traefik dashboard and every admin UI, on HTTPS only; `home.arpa` for any name that stays LAN-only without HTTPS. Until it is built, (a) is the recorded risk and no doc claims Authelia protects an HTTP route | plan-07, plan-08 |
| D13 | The Docker socket in Traefik (internet-facing) and Telegraf ([security model](#containers-with-host-access)) | (a) a filtering socket proxy per stack that needs one (the proxy stack for Traefik, a second instance in the monitoring stack for Telegraf), each on an `internal: true` network only it and its client join, filtering by method and exact path and allowing only `GET` on `/_ping`, `/version`, `/info`, `/containers/json`, `/containers/{id}/json`, `/containers/{id}/stats` (Telegraf's proxy only), `/networks`, `/networks/{id}` and `/events` (never `archive`, `export`, `logs`, `attach`, `top` or `changes`), with the client's `DOCKER_HOST` pointing at it; (b) the socket mounted as today, recorded as an accepted risk | **(a)**: a compromise of Traefik should not be root on the host, which holds the key to every secret. It does not stop the disclosure of every container's environment (`GET /containers/{id}/json` returns `Config.Env`), so stacks pass secrets as files where the image allows; that rule holds only while the proxy refuses `archive` and `export`, which would read those files. It is the control for Traefik; Telegraf's host exposure is handled by plan-08 dropping its `privileged` and `/` mount (D14 row) | plan-06 (out of scope until decided), plan-07, plan-08 |
| D14 | Privileged containers, host networking and added capabilities (Home Assistant, ESPHome, Plex, fail2ban, wg-easy, gluetun) | (a) carry them over as today, recorded as accepted debt, narrowed in a later PRD; (b) narrow each in its stack's PRD (devices and capabilities instead of `privileged`) | **(a)**: the migration keeps behaviour; each stack PRD lists what it keeps, and a hardening PRD follows plan-12. Telegraf is outside this decision: plan-08 drops its `privileged`, runs it as a dedicated non-root uid (never `PUID`) and replaces the `/` mount with `/proc`, `/sys` and `/etc/os-release` read-only (keeping `/` only if its disk input needs it), whatever D14 decides | plan-07, plan-09, plan-10 |
| D15 | The admin user in the `docker` group (root without a password) | (a) no member by default (`docker_users: []`), the maintainer uses `sudo docker`; (b) the admin user in `docker`, as today, recorded as an accepted risk that undoes defect 3's fix and the root-only modes. Beside it, an option the plan does not choose: `PUID`/`PGID` kept at the admin user's 1000, as today, an accepted risk that lets the admin user read the `PUID` services' environments and secret files without `sudo` | **(a)**, and `PUID` a dedicated service account | plan-02, plan-06 |
| D16 | Backup consistency for the services that write a database (InfluxDB, and the SQLite databases of the \*arr services, Grafana, Plex, Tautulli, Home Assistant and others) | (a) stop the listed services (`backup_quiesce`) for the copy and start them after: a few minutes' nightly downtime; (b) quiesce InfluxDB only and say SQLite copies may be inconsistent; (c) `sqlite3 .backup` of each database file first | **(a)**: simple, covers every database, and the copy is restorable as it is | plan-11 |
| D17 | How the maintainer's own commits (the encrypted values, `.sops.yaml`) reach `main`, given a required review that nobody else can give | (a) a ruleset bypass for the maintainer's account alone, in the mode **"for pull requests only"**: the maintainer opens a PR from a branch of signed commits (`git commit -S`, a key registered on their GitHub account; the author check fails an unsigned one) and merges it on GitHub without a second review, so CI (gitleaks, the encrypted-values and author checks) runs on it and the merge commit is web-flow-signed, which keeps D5 working; (a') the same bypass in the mode "always", allowing a direct push: no CI before the commit is on `main` (a plain file saved by mistake is public at once, and the host runs it within 30 minutes), and D5 would need the maintainer's own signing key pinned beside the web-flow key, with its rotation; (b) a second human reviewer; (c) Option B (1Password), where values never pass through git. In (a) and (a') the bypass applies repository-wide to that account and every token of it, never to an App, the bot or an agent, so its use for those commits only is procedure; the account has 2FA and no classic personal access token with `repo` scope on a shared machine | **(a)** if D1 is SOPS; the maintainer merges such a PR only once its checks pass, since the bypass would also let a failing check through | plan-01 (the preconditions), plan-04 |

## Milestones

Each is a PRD under [`prds/`](../prds/README.md#migration-plan), in dependency order; each PRD's milestones
ship as one PR each.

1. [plan-01](../prds/plan-01-bootstrap-and-ansible-pull.md): repository skeleton, bootstrap script and the
   `pull` role.
2. [plan-02](../prds/plan-02-base-host-users-ssh-packages.md): `users`, `ssh` and `packages`.
3. [plan-03](../prds/plan-03-dotfiles.md): `dotfiles`.
4. [plan-04](../prds/plan-04-secrets-backend.md): the secrets backend, once ADR 0012 is accepted.
5. [plan-05](../prds/plan-05-nas-mounts.md): `mounts`.
6. [plan-06](../prds/plan-06-docker-and-compose-deployer.md): `docker` and `compose_stacks`.
7. [plan-07](../prds/plan-07-proxy-stack.md): the proxy stack.
8. [plan-08](../prds/plan-08-monitoring-stack.md): the monitoring stack.
9. [plan-09](../prds/plan-09-media-stack.md): the media stack.
10. [plan-10](../prds/plan-10-home-automation-stack.md): the home automation stack.
11. [plan-11](../prds/plan-11-backup.md): `backup`.
12. [plan-12](../prds/plan-12-cut-over-and-decommission.md): the cut-over and the old setup's
    decommissioning.
