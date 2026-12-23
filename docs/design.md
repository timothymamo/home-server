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
9. [Testing](#testing)
10. [Later: GitOps for Compose](#later-gitops-for-compose)
11. [Mapping from the old setup](#mapping-from-the-old-setup)
12. [Defects of the old setup that the migration fixes](#defects-of-the-old-setup-that-the-migration-fixes)
13. [Decisions for the maintainer](#decisions-for-the-maintainer)
14. [Milestones](#milestones)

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

The services are one Compose file, `docker-compose/docker-compose.yaml`, with 30 services on four Docker
networks (`proxy-net`, `media-net`, `monitoring-net`, `wg`): Traefik as the reverse proxy with ACME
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
- The host keeps itself in sync with `main` through a systemd timer that runs `ansible-pull`.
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
bootstrap/
  bootstrap.sh                Run once by the maintainer on a fresh host: installs git and a pinned
                              ansible-core, places the backend's key, writes /etc/home-server/pull.env and
                              starts the first ansible-pull run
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
  pull/                       The systemd service and timer that run ansible-pull, and its failure hook
  users/                      The admin user, groups, sudo
  ssh/                        sshd hardening and authorized keys
  packages/                   Base packages, unattended upgrades, rsyslog, time zone
  dotfiles/                   zsh, starship, vim, aliases and git config for the admin user
  mounts/                     The NAS's CIFS shares as systemd mounts, with a credentials file
  backup/                     The nightly copy of the services' config data to the NAS
  docker/                     Docker Engine and the Compose plugin, daemon settings, start after the mounts
  compose_stacks/             The deployer: shared networks, each stack's files and .env, compose up
stacks/
  proxy/                      compose.yaml, plus fail2ban's jails and filters and Traefik's dynamic config
  monitoring/                 compose.yaml, plus telegraf.conf
  media/                      compose.yaml
  home_automation/            compose.yaml
molecule/                     (exists) One scenario per role, plus one for the whole site playbook
```

On the host:

```
/etc/home-server/pull.env           Repository URL, ref, inventory and limit for ansible-pull (no secret)
/etc/home-server/<backend key>      The age key or the 1Password token: root only, mode 0400
/var/lib/home-server/checkout/      ansible-pull's working copy of this repository
/var/lib/home-server/last-success   Timestamp of the last successful run (read by monitoring)
/opt/home-server/stacks/<stack>/    Each stack's compose.yaml, its files and its rendered .env (mode 0600)
/srv/appdata/<service>/             The services' config data (the old ~/config), backed up to the NAS
/mnt/nas/data, /mnt/nas/backup      The NAS's two shares
```

## Roles

Each role configures one thing, takes every value as a variable with a documented default (or asserts it is
set), and has a molecule scenario of its own. The table gives each role's job, its main variables and what its
scenario proves. Variable names follow the `ansible-implement` skill: they start with the role's name.

| Role | What it does | Main variables | What molecule verifies |
|---|---|---|---|
| `pull` | Installs `home-server-pull.service` and `.timer` (and the daily full run), the `OnFailure` hook and the log rotation; writes `/etc/home-server/pull.env` | `pull_repo_url`, `pull_ref`, `pull_interval`, `pull_full_run_time`, `pull_notify_command` | The unit files' content and modes; `systemd-analyze verify` on them where the image allows; the env file |
| `users` | Creates the admin user and its groups, sets its shell, gives it `sudo` with a password, locks the default DietPi or installer account if asked | `users_admin_name`, `users_admin_shell`, `users_admin_groups`, `users_admin_password_hash` (secret) | The user, its groups and shell, the sudoers drop-in passes `visudo -c` |
| `ssh` | Writes an `sshd_config.d` drop-in: no root login, no password login, only listed users; installs authorized keys | `ssh_authorized_keys`, `ssh_allow_users`, `ssh_port` | The drop-in's content, `sshd -t` passes, the keys file's content and mode |
| `packages` | Installs the base package list, enables unattended upgrades and `rsyslog` (fail2ban's sshd jail reads `/var/log/auth.log`), sets the time zone and locale | `packages_base`, `packages_extra`, `packages_timezone` | Each package installed; the unattended-upgrades config; the time zone link |
| `dotfiles` | Deploys `.zshrc`, `.zlogout`, `.aliases`, starship's config, `.vimrc` with pinned vim plugins, and `.gitconfig` from variables | `dotfiles_user`, `dotfiles_git_name`, `dotfiles_git_email`, `dotfiles_vim_plugins` (name and commit) | Each file's content, owner and mode; plugins at their pinned commit |
| `mounts` | Writes `/etc/home-server/smb-credentials` (0600, from the secrets backend) and a systemd `.mount` and `.automount` per share | `mounts_shares` (list: remote, path, options), `mounts_smb_username`, `mounts_smb_password` (secret) | The credentials file's mode and the unit files' content; mounting itself cannot run in a container |
| `backup` | Installs a script and a systemd timer that copies `/srv/appdata` to the NAS with `rsync`, pausing the databases' containers or dumping them first, keeping dated logs and pruning old ones | `backup_source`, `backup_destination`, `backup_schedule`, `backup_log_retention_days`, `backup_pre_hooks` | The script and units' content; the script's logic run against two folders inside the container |
| `docker` | Installs Docker Engine and the Compose plugin at pinned versions, writes `daemon.json` (log rotation), adds a drop-in so Docker starts after the NAS's mounts (`RequiresMountsFor=`), adds the admin user to `docker` | `docker_version`, `docker_compose_version`, `docker_daemon_options`, `docker_users`, `docker_requires_mounts` | Packages and versions, `daemon.json`, the drop-in's content; the daemon is not started in the container |
| `compose_stacks` | Creates the shared networks, copies each enabled stack's folder to `/opt/home-server/stacks/<stack>`, renders its `.env` from variables and secrets, and runs `docker compose up` for each stack, in order, only when something changed | `compose_stacks_enabled` (ordered list), `compose_stacks_networks`, `compose_stacks_env` (per stack, may hold secrets), `compose_stacks_appdata_root` | The files and `.env` modes; `docker compose config` passes for each stack with the example values |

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
  compose_stacks_domain: example.com
  ```

- `inventories/home/` is the inventory `ansible-pull` uses on the host. It names one logical host,
  `homeserver`, with `ansible_connection: local`, and holds only values that are not real data (the stacks
  to enable, the schedule, versions). The real values (the domain, the NAS's address, the user name, the
  e-mail addresses) and the secrets come from the secrets backend; where exactly is decision
  [D2](#decisions-for-the-maintainer).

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
Renovate's Compose manager finds `stacks/*/compose.yaml` and keeps moving the pinned image tags, as it does in
the old repository.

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
- **No host paths in the files.** `/home/<user>/config/<service>` becomes `${APPDATA}/<service>` and
  `/home/<user>/nas/data` becomes `${MEDIA_ROOT}`; the role sets both in `.env`.
- **No time zone in each service.** `TZ=${TZ}` from `.env`, set from `packages_timezone`.
- **Files a service mounts from the repository** (fail2ban's `seed-config.sh`, jails and filters,
  `telegraf.conf`) live beside the stack's `compose.yaml` and are mounted by relative path, as today.
- **IDs from the host.** Telegraf's hard-coded Docker group ID and the `PUID`/`PGID` of 1000 become `.env`
  values the role reads from the host's facts.

`.env` per stack, rendered by the role with mode `0600` and owner root, holds the stack's variables; only the
stack that needs a secret gets it (the media stack never sees Authelia's settings). The list of each stack's
variables, with which ones are secret, is in each stack's PRD.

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

1. Install Debian (decision [D3](#decisions-for-the-maintainer)) with an SSH server and the maintainer's
   key, by hand or from a preseed.
2. Download `bootstrap/bootstrap.sh` from a tagged commit of this repository, read it, and run it as root.
   Never pipe it from the network into a shell (the old setup's `wget -O - ... | bash`).
3. The script installs `git`, `python3-venv` and the backend's tool (`sops` at a pinned version and checksum,
   or the 1Password CLI), creates `/opt/home-server/venv` from `bootstrap/requirements-host.txt` (ansible-core
   pinned by hash, the version CI tests with), and installs the collections of `requirements.yml` into it.
4. It asks for the backend's key (the age identity, or the 1Password service account token), which the
   maintainer pastes from their password manager, and writes it to `/etc/home-server/` with mode `0400`,
   owner root. The key never passes through a file in the repository or a command line.
5. It writes `/etc/home-server/pull.env` (repository URL, ref, inventory, limit) and runs the first
   `ansible-pull` in the foreground, so the maintainer sees its output. That run installs the `pull` role's
   timer, and from then on the host keeps itself in sync.

### Every run

`home-server-pull.service` (a `Type=oneshot` unit, started by its timer) runs, as root:

```bash
/opt/home-server/venv/bin/ansible-pull \
  --url "$HOME_SERVER_REPO" --checkout "$HOME_SERVER_REF" \
  --directory /var/lib/home-server/checkout \
  --inventory inventories/home/hosts.yml --limit homeserver \
  --only-if-changed \
  playbooks/site.yml
```

- **Schedule.** `home-server-pull.timer` fires 5 minutes after boot and every 30 minutes after that, with up
  to 5 minutes' random delay; `--only-if-changed` makes a run with no new commit a no-op. A second timer runs
  the same playbook once a day without `--only-if-changed`, so drift on the host (a file edited by hand, a
  container stopped) is put back within a day. A `oneshot` unit never runs twice at once, so two runs never
  overlap.
- **Ref.** The host tracks `main` (decision [D4](#decisions-for-the-maintainer)). Every commit on `main` came
  through a pull request the maintainer approved and merged, so `main` is the reviewed state. To hold the
  host at a known commit, for a rollback or during a risky change, the maintainer sets `HOME_SERVER_REF` in
  `/etc/home-server/pull.env` to a tag or commit; the `pull` role never overwrites a ref set there by hand.
- **Commit verification (planned hardening).** `ansible-pull --verify-commit` refuses a commit whose
  signature does not verify. Since every commit on `main` is a merge through GitHub, GitHub signs it; the
  host would trust GitHub's web-flow key only. Decision [D5](#decisions-for-the-maintainer).
- **Secrets.** The run decrypts secrets on the host, in memory, at the time the variables are read: with SOPS,
  the `community.sops.sops` vars plugin reads `*.sops.yaml` files in the inventory with the age key at
  `/etc/home-server/age.key` (the unit sets `SOPS_AGE_KEY_FILE`); with 1Password, a lookup reads each item with
  the service account token the unit loads from `/etc/home-server/op.env`. Decrypted values reach only the
  files that need them (a stack's `.env`, the SMB credentials file), each mode `0600`; every task that
  handles one sets `no_log: true`.
- **Logs.** Output goes to the journal (`journalctl -u home-server-pull`). Ansible's `no_log` keeps secrets out
  of it.
- **Failure.** A failed run exits non-zero; systemd marks the unit failed and starts
  `home-server-pull-failure.service` (`OnFailure=`), which runs `pull_notify_command` (by default a mail through
  the host's `mailutils`, as the old backup did; a push notification is a later option). A failed run leaves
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
| What the host holds | One age private key, `/etc/home-server/age.key` | One service account token, `/etc/home-server/op.env` |
| What a run needs | Nothing outside the host: decryption is local | 1Password's API, reached over the network, within the account's rate limits |
| Adding a secret | The maintainer runs `sops` on their machine, commits the encrypted file through a PR | The maintainer adds an item in 1Password, and a PR adds the reference to it |
| Review | The PR shows which key changed, never its value | The PR shows the reference; the value's change is invisible to git |
| History | Every version of every secret is in git, encrypted, forever (the repository is public) | 1Password keeps the item's history, outside git |
| Tooling | `sops` on the host and the maintainer's machine; the `community.sops` collection | The `op` CLI on the host; the `community.general.onepassword` lookup |

Either way:

- The agents never decrypt. They hold no age private key and no 1Password token (CLAUDE.md, rule 3, and the
  deny rules of [ADR 0006](adr/0006-keep-the-host-secrets-for-one-command-and-the-1password-token-out-of-what-it-starts.md)
  already refuse `op`). A change that needs a new secret names the variable and documents it; the maintainer
  adds the value.
- The molecule scenarios use made-up values passed as plain variables in `converge.yml` (`changeme`,
  `example.com`), never the backend.
- The [Add a secret](guides/add-a-secret.md) guide is the maintainer's procedure for both.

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
| `dietpi.txt` | DietPi unattended-install answers: locale, network, SSH server, software IDs, SSH public key | Debian's installer or a preseed (D3); the key goes to `ssh_authorized_keys` in the backend's file; locale and time zone to `packages`. Its `AUTO_SETUP_CUSTOM_SCRIPT_EXEC` points at a script no longer in the repository: dropped |
| `root-install-script.sh`: create user, passwordless sudo | The admin user | `users` |
| `root-install-script.sh`: write `authorized_keys`, `PermitRootLogin no` | SSH access | `ssh` (also disables password login, as DietPi's `SOFTWARE_DISABLE_SSH_PASSWORD_LOGINS=1` did) |
| `root-install-script.sh`: `apt install ...`, `rsyslog` | Base packages | `packages` (`build-essential` only if still needed: D7) |
| `root-install-script.sh`: starship `curl \| sh` | The prompt | `dotfiles` (Debian's `starship` package, or a release pinned by checksum) |
| `root-install-script.sh`: append to `/etc/fstab`, `mount` | The NAS's two CIFS shares | `mounts` (systemd mount units, credentials file from the backend) |
| `root-install-script.sh`: `cp -R /mnt/backup/.../config` | Restore the services' config data | Cut-over PRD (plan-12): a one-time restore into `/srv/appdata`, by the maintainer |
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
(restored from the NAS in the cut-over) and the Traefik `acme.json` (in that data).

## Defects of the old setup that the migration fixes

Found while reading the old repository. Each is fixed by the role or stack named, not copied over.

1. Scripts are not idempotent: a second run appends the NAS lines to `/etc/fstab` again. (Every role.)
2. Installation is piped from the network into a root shell (`wget ... | bash`, `curl ... | sh`).
   (`bootstrap.sh` is downloaded and read first; starship from a package or a pinned checksum.)
3. The admin user has passwordless `sudo` until the very last step sets a password. (`users`.)
4. The Docker start delay does not work, by its own comment. (`docker`, `RequiresMountsFor=`.)
5. The iptables rules between Docker networks are not persistent and pick the networks by grepping routes.
   (Dropped; shared external networks.)
6. The backup passes `--rsh` to a local copy, has a stray `file.txt` argument, `exit -1`, and copies the live
   InfluxDB and SQLite databases while they are written. (`backup`, with pre-hooks.)
7. The fstab comment says the SMB credentials file does not work and a username and password go in the line
   itself. (`mounts`: a root-only credentials file with systemd mount units.)
8. Several variables the Compose file reads are missing from `.env-example` (the ACME e-mail, the WireGuard
   host, allowed IPs and DNS, the notifiarr key and password), and some in it are no longer used (the Pi-hole
   password and the Telegraf database password). (Each stack's PRD lists its variables.)
9. The gluetun WireGuard private key is read from a variable named for a token. (The media stack names it
   for what it is.)
10. Telegraf runs with a hard-coded Docker group ID. (Read from the host's facts.)
11. The Traefik dashboard is served without authentication on plain HTTP. (The proxy stack puts it behind
    Authelia or drops it: decision in that PRD.)
12. The vim plugins and their manager are cloned at whatever their default branch holds. (`dotfiles`, pinned.)

## Decisions for the maintainer

Each needs the maintainer's choice before the PRD it blocks starts. The recommendation is the planner's.

| # | Decision | Options | Recommendation | Blocks |
|---|---|---|---|---|
| D1 | Secrets backend ([ADR 0012](adr/0012-choose-the-secrets-backend-sops-and-age-or-1password.md), Proposed) | SOPS and age in the repository; 1Password service account | **SOPS and age**, with a post-quantum age identity and the private key backed up in the maintainer's 1Password | plan-04 onwards |
| D2 | Where the real, non-secret host values live (domain, NAS address, user name, e-mail addresses); the project rule says real data stays out of git | (a) encrypted in the repository with the secrets (SOPS); (b) in 1Password with the secrets; (c) a host-local file `/etc/home-server/host.yml` written at bootstrap | **(a) with SOPS, or (b) with 1Password**: the same place as the secrets, so the host is rebuilt from the repository and one key. With (a), confirm that a SOPS-encrypted value satisfies the "Never commit real data" rule | plan-01 (inventory shape), plan-04 |
| D3 | Base OS ([ADR 0014](adr/0014-run-the-host-on-debian-rather-than-dietpi.md), Proposed) | Keep DietPi; plain Debian 13 | **Debian 13**: the molecule image is Debian trixie, and DietPi's own tools rewrite files the roles manage | plan-01 |
| D4 | The ref the host tracks | `main`; release tags; a `production` branch | **`main`**, with `HOME_SERVER_REF` in `pull.env` to pin a tag or commit by hand | plan-01 |
| D5 | Verify commit signatures in ansible-pull | Yes, trusting GitHub's web-flow key; no | **Yes**, once the first run works without it: it stops a pushed commit that did not come through a merge on GitHub | plan-01 (as a follow-up milestone) |
| D6 | Docker packages | Debian's `docker.io` and Compose plugin; Docker's own apt repository | **Docker's apt repository**, pinned by version: the Compose v2 plugin and current Engine, and Renovate can follow the pins with a custom manager | plan-06 |
| D7 | Package list | Keep the old list; trim it | **Trim**: drop `build-essential`, `nfs-common` (only CIFS is mounted) and the font (no desktop) unless the maintainer uses them | plan-02 |
| D8 | SSH keys on the host | Generate a key pair for the user, as today; none | **None**: the host pulls over HTTPS and pushes nothing | plan-02 |
| D9 | The `dclean` alias, which prunes all images and volumes | Keep; rename; drop | **Drop** (or rename to something not typed by accident): a volume prune deletes named volumes' data | plan-03 |
| D10 | Backup method | rsync of `/srv/appdata` to the NAS, as today, fixed; restic with snapshots | **rsync first** (parity, the cut-over relies on the NAS copy's layout), restic as a later PRD | plan-11 |
| D11 | Failure notification | Mail through `mailutils`; a push service | **Mail** to start (the host already sends it), a push service later | plan-01 |
| D12 | Exposure of `.home` services over plain HTTP and the Traefik dashboard | Keep as is; Authelia in front of every admin UI; HTTPS everywhere | **Authelia in front of the dashboard and the admin UIs**, the rest as today; HTTPS for `.home` later | plan-07 |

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
