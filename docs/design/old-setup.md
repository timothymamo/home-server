# The old setup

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

## Mapping from the old setup

Every part of the old repository (`timothymamo/nuc-dietpi-install`, the `main` branch as read for this plan)
and where it goes. Paths on the left are the old repository's; on the right, this project's.

| Old path | What it does | New home |
|---|---|---|
| `README.md` | Manual install and setup steps | [Bootstrap a host](../guides/bootstrap-a-host.md) and `bootstrap/bootstrap.sh` |
| `dietpi.txt` | DietPi unattended-install answers: locale, network, SSH server, software IDs, SSH public key | `bootstrap/preseed.cfg` for Debian's installer (D3, [Install Debian on the host](../guides/install-debian.md)); the public key also goes to `ssh_authorized_keys`, without its comment, in plain text (D2); locale and time zone also to `packages`. Its `AUTO_SETUP_CUSTOM_SCRIPT_EXEC` points at a script no longer in the repository: dropped |
| `root-install-script.sh`: create user, passwordless sudo | The admin user | `users` |
| `root-install-script.sh`: write `authorized_keys`, `PermitRootLogin no` | SSH access | `ssh` (also disables password login, as DietPi's `SOFTWARE_DISABLE_SSH_PASSWORD_LOGINS=1` did) |
| `root-install-script.sh`: `apt install ...`, `rsyslog` | Base packages | `packages`: the whole old list, as today (D7), apart from Docker's packages (`docker`) |
| `root-install-script.sh`: starship `curl \| sh` | The prompt | `dotfiles` (Debian's `starship` package, or a release pinned by checksum) |
| `root-install-script.sh`: append to `/etc/fstab`, `mount` | The NAS's two CIFS shares | `mounts` (systemd mount units, credentials file from the backend) |
| `root-install-script.sh`: `cp -R /mnt/backup/.../config` | Restore the services' config data | Cut-over PRD (#16): a one-time restore into `/srv/appdata`, by the maintainer, path for path ([appdata layout](compose-stacks.md#appdata-layout)) |
| `root-install-script.sh`: `/etc/cron.daily/rsync-nas` | Daily rsync of config data to the NAS, dated logs, 14-day log pruning | `backup` (systemd timer, fixed script) |
| `root-install-script.sh`: clone repo, symlink everything into home, delete `.git` | Deploy the dotfiles and the Compose folder | `dotfiles` (files rendered per user) and `compose_stacks` (`/opt/home-server/stacks`); ansible-pull's checkout replaces the clone |
| `root-install-script.sh`: vim-plug and five plugins cloned at their default branch | Vim plugins | `dotfiles` (each plugin pinned to a commit) |
| `root-install-script.sh`: `usermod -aG docker`, `systemctl enable docker` | Docker access | `docker` |
| `root-install-script.sh`: `ExecStartPre=/bin/sleep 15` in Docker's unit ("DID NOT WORK") | Start Docker after the NAS | `docker` (a drop-in with `RequiresMountsFor=` the shares' paths) |
| `root-install-script.sh`: `chown -R` of the home ("DOESN'T ALWAYS WORK") | Ownership | Each role sets owner, group and mode on what it writes; the restored appdata gets its owners from the restore script ([ownership plan](ownership.md#service-account-and-file-ownership)) |
| `user-install-script.sh`: `ssh-keygen` (ed25519 and RSA), `~/.ssh/config` for GitHub | Keys for the user to push to GitHub from the host | Dropped: the host only pulls over HTTPS; no private key is made on the host (D8) |
| `user-install-script.sh`: docker zsh completion | Shell completion | `dotfiles` |
| `user-install-script.sh`: `chsh` to zsh | Login shell | `users` (`users_admin_shell`) |
| `user-install-script.sh`: `.gitconfig` from example with `HOST` | Git identity | `dotfiles` (`dotfiles_git_name`, `dotfiles_git_email` from the backend) |
| `user-install-script.sh`: `.smbcredentials` from example | NAS credentials | `mounts` (`/etc/home-server/smb-credentials`, 0600, from the backend) |
| `user-install-script.sh`: `docker compose up` | Start the services | `compose_stacks` |
| `user-install-script.sh`: iptables rules between two bridge networks ("UNSURE IF NEEDED") | Cross-network traffic | Dropped: services that must talk share an external network |
| `user-install-script.sh`: `passwd`, `poweroff --reboot` | Set a password, reboot | `users` (`users_admin_password_hash` from the backend); reboots only when the maintainer chooses |
| `.zshrc`, `.zlogout`, `.aliases`, `.vimrc`, `.config/starship.toml` | The admin user's shell environment | `roles/dotfiles/files/` or `templates/` (aliases with personal hosts become variables; `dclean`, which prunes volumes, is dropped: D9) |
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
(in `config/traefik`, [appdata layout](compose-stacks.md#appdata-layout)).

## Defects of the old setup that the migration fixes

Found while reading the old repository. Each is fixed by the role or stack named, not copied over.

1. Scripts are not idempotent: a second run appends the NAS lines to `/etc/fstab` again. (Every role.)
2. Installation is piped from the network into a root shell (`wget ... | bash`, `curl ... | sh`).
   (`bootstrap.sh` is downloaded by commit, checked against the maintainer's own clone and read first; starship
   from a package or a pinned checksum.)
3. The admin user has passwordless `sudo` until the very last step sets a password. (`users`; the fix holds
   only if the admin user is not in the `docker` group, D15.)
4. The Docker start delay does not work, by its own comment. (`docker`, `RequiresMountsFor=`.)
5. The iptables rules between Docker networks are not persistent and pick the networks by grepping routes.
   (Dropped; shared external networks.)
6. The backup passes `--rsh` to a local copy, has a stray `file.txt` argument, `exit -1`, and copies the live
   InfluxDB and SQLite databases while they are written. (`backup`: it stops the services that write a
   database for the copy and starts them after, per D16(a).)
7. The fstab comment says the SMB credentials file does not work and a username and password go in the line
   itself. (`mounts`: a root-only credentials file with systemd mount units.)
8. Several variables the Compose file reads are missing from `.env-example` (the ACME e-mail, the WireGuard
   host, allowed IPs and DNS, the notifiarr key and password), and some in it are no longer used (the Pi-hole
   password and the Telegraf database password). (Each stack's PRD lists its variables.)
9. The gluetun WireGuard private key is read from a variable named for a token. (The media stack names it
   for what it is.)
10. Telegraf runs with a hard-coded Docker group ID. (Read from the host's facts.)
11. The Traefik dashboard is served without authentication on plain HTTP. (The proxy stack turns it off; turned
    on, it is a name reached only at home or over the VPN: [exposure](security-model.md#exposure).)
12. The vim plugins and their manager are cloned at whatever their default branch holds. (`dotfiles`, pinned.)
