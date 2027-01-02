# Cut over from the old setup

Goal: the host moved once from the old setup (`timothymamo/nuc-dietpi-install`) to this repository, every
service back on its restored data ([PRD #16](../../prds/16-cut-over-and-decommission.md)). Why:
[the cut-over](../design/cut-over.md).

## Before you start

- [ ] Plan a maintenance window: the services are down from step 4 to step 17's full run.
- [ ] Have the mini-PC inventory (never committed), your clone with `sops` and your age identity
  ([Add a secret](add-a-secret.md#1-set-up-your-mac)), the router's and NAS's admin pages, the USB stick, the
  host's console.
- [ ] Install yq and Ansible on the Mac, for step 1's check.
  ```
  # Mac
  brew install yq ansible
  ansible-playbook --version | head -1   # ansible-playbook [core 2.19 or later]
  ```
- [ ] Run `setopt interactivecomments` in every zsh you paste a block into, before the first block: the
  Mac's terminal (or put it in `~/.zshrc`), the old host's shell over ssh (its login shell is zsh) before the
  reinstall, and the new host's shell over ssh from step 8's host play on.
- [ ] Type real values for `<...>`, never a shell variable.
- [ ] Know the [rollback](#rollback) of each step.
- [ ] Only if your ssh agent offers many keys (1Password's): ssh to the NAS with its password, as every NAS
  command below does (`-o PubkeyAuthentication=no`), or give the NAS a block of its own above `Host *` in
  `~/.ssh/config` ([Set up the maintainer's workstation](set-up-the-maintainer-workstation.md#3-set-up-ssh)).
- [ ] Look up the values the steps use, once your step 1 values are merged: each command prints one value, never
  the whole file. They are real values: type them into the commands, never into the repository or an issue.
  ```
  # Mac
  cd <clone>
  sops decrypt --extract '["backup_destination"]' inventories/home/host_vars/homeserver/secrets.sops.yaml; echo
  sops decrypt --extract '["compose_stacks_env"]["proxy"]["HOME_DOMAIN"]' inventories/home/host_vars/homeserver/secrets.sops.yaml; echo
  sops decrypt --extract '["compose_stacks_env"]["proxy"]["WG_UI_HOST"]' inventories/home/host_vars/homeserver/secrets.sops.yaml; echo
  sops decrypt --extract '["compose_stacks_env"]["proxy"]["TRAEFIK_PROXY_NET_ADDRESS"]' inventories/home/host_vars/homeserver/secrets.sops.yaml; echo
  sops decrypt --extract '["compose_stacks_env"]["proxy"]["WG_ADDRESS_V4"]' inventories/home/host_vars/homeserver/secrets.sops.yaml; echo
  sops decrypt --extract '["compose_stacks_env"]["proxy"]["WG_ADDRESS_V6"]' inventories/home/host_vars/homeserver/secrets.sops.yaml; echo
  sops decrypt --extract '["compose_stacks_env"]["proxy"]["TRAEFIK_WG_ADDRESS_V4"]' inventories/home/host_vars/homeserver/secrets.sops.yaml; echo
  sops decrypt --extract '["compose_stacks_env"]["proxy"]["TRAEFIK_WG_ADDRESS_V6"]' inventories/home/host_vars/homeserver/secrets.sops.yaml; echo
  sops decrypt --extract '["compose_stacks_env"]["proxy"]["HOST_LAN_ADDRESSES"]' inventories/home/host_vars/homeserver/secrets.sops.yaml; echo
  sops decrypt --extract '["compose_stacks_env"]["proxy"]["HOME_SUBNETS"]' inventories/home/host_vars/homeserver/secrets.sops.yaml; echo
  sops decrypt --extract '["compose_stacks_media_net_subnet"]' inventories/home/host_vars/homeserver/secrets.sops.yaml; echo
  sops decrypt --extract '["compose_stacks_env"]["media"]["MEDIA_ROOT"]' inventories/home/host_vars/homeserver/secrets.sops.yaml; echo
  ```

| Placeholder | What to type |
|---|---|
| `<clone>` | Your clone of this repository on the Mac |
| `<old user>`, `<old host>` | The old host's user (whose home holds `config/` and `docker-compose/`) and its name |
| `<admin>`, `<host>` | The new host's admin user and name (`homeserver`) |
| `<sha>` | The full commit SHA in the preseed's `sha=` (step 7) |
| `<old backup folder>` | The folder the old `/etc/cron.daily/rsync-nas` copies `config/` into (its `DEST`), as the old host mounts it |
| `<old host folder>` | This host's folder in the backup share, as the old host mounts it (the old backup folder's parent) |
| `<host folder>` | The same folder as the new host sees it: `/mnt/nas/backup/<host folder>` |
| `<snapshot>` | The NAS snapshot's (or copy's) folder holding the old backup folder's content (`traefik`, `authelia`, ...), as the new host sees it |
| `<nas>`, `<nas user>` | The NAS's name and a user of its own that reads the backup share, for ssh to the NAS |
| `<nas snapshot>`, `<nas host folder>` | `<snapshot>` and `/mnt/nas/backup/<host folder>` as the NAS itself names them (its own path of the backup share) |
| `<backup_destination>` | The value of `backup_destination` (step 1; printed above) |
| `<uplink>` | The value of `packages_uplink_interface` (`ip -br link` names it) |
| `<home domain>` | `HOME_DOMAIN`, the home-only names' suffix (printed above) |
| `<WG_UI_HOST>`, `<TRAEFIK_PROXY_NET_ADDRESS>`, `<WG_ADDRESS_V4>`, `<WG_ADDRESS_V6>`, `<TRAEFIK_WG_ADDRESS_V4>`, `<TRAEFIK_WG_ADDRESS_V6>` | Those values of `compose_stacks_env.proxy` (printed above) |
| `<host address>` | The host's address at home (the first of `HOST_LAN_ADDRESSES`, printed above) |
| `<media-net subnet>` | `compose_stacks_media_net_subnet` (printed above) |
| `<jail>` | One of the jails `fail2ban-client status` lists |
| `<address>` | An address fail2ban banned: yours, or the VPN's shared one |
| `<folder>` | The media folder's name in the data share (the old host's `nas/data`) |
| `<path>` | A path relative to `/srv/appdata`, as step 10 maps it |
| `<config name>` | The `influx-configs` section the rotate block's first line prints, without its brackets (`default`) |

`<name>`, `<influxdb volume>`, `<volume path>`, `<the log it named>`, `<old token id>`: what the command before prints.

## 1. Turn the mini-PC inventory into values

Each value in a commit of your own, through a PR you merge once its checks pass ([Add a secret](add-a-secret.md)):
plain ones in `inventories/home/host_vars/homeserver/main.yml`, encrypted ones in its `secrets.sops.yaml`.

- [ ] `main.yml`: `users_service_uid: 2000`, `users_service_gid: 2000`, `users_appdata_gid: 2001` (A17).
- [ ] `main.yml`: `backup_restore_ownership_exceptions`, in `inventories/example/`'s shape
  ([the list](../design/ownership.md#ownership-exceptions)): `traefik`, `fail2ban-ui` (`0`, `0`, `u=rwX,go=`);
  `traefik-logs` (`0`, `2001`, `u=rwX,g=rX,o=`, #157); `fail2ban-lsio` (`911`, `2001`, `u=rwX,g=rX,o=`); `homeassistant`, `esphome/config` (`0`, `2001`,
  `u=rwX,g=rX,o=`); `grafana` (`472`, `2001`, `u=rwX,g=rX,o=`).
- [ ] `main.yml`: `backup_restore_executables`, from step 3, merged before step 8.
- [ ] Encrypted: `HA_SERIAL_DEVICE` (`compose_stacks_env.home_automation`), the Zigbee stick's
  `/dev/serial/by-id/` link.
- [ ] Encrypted: `MEDIA_ROOT` (`compose_stacks_env.media`), `/mnt/nas/data/<folder>`, the old host's `nas/data`.
- [ ] Encrypted: `backup_destination`, a **new** folder inside `/mnt/nas/backup/<host folder>`, never the old
  backup folder.
- [ ] Encrypted, beside the subnet: `compose_stacks_proxy_net_ip_range`, the proxy subnet less `TRAEFIK_PROXY_NET_ADDRESS` (as
  `inventories/example/`: `198.18.0.0/25` of `198.18.0.0/24`, Traefik `198.18.0.254`).
- [ ] `TRAEFIK_DASHBOARD: "true"` in `compose_stacks_env.proxy` (A3; step 21 turns it off).
- [ ] Every key of `inventories/example/`'s `compose_stacks_env` and `compose_stacks_secret_files` is in your
  encrypted file.
- [ ] `compose_stacks_media_net_subnet`, `compose_stacks_proxy_net_subnet`, `WG_SUBNET_V4`: outside
  `172.16.0.0/12` (else move them, with `TRAEFIK_PROXY_NET_ADDRESS`, `compose_stacks_proxy_net_ip_range`,
  `WG_ADDRESS_V4`, `TRAEFIK_WG_ADDRESS_V4` and the WireGuard `HOME_SUBNETS` entry); no two overlap; neither
  shared network's overlaps `HOME_SUBNETS`.
- [ ] `TRAEFIK_PROXY_NET_ADDRESS` in the proxy subnet, outside its IP range; `WG_ADDRESS_V4` in `WG_SUBNET_V4`;
  neither the network, first host (`.1` of a `/24`) or broadcast address. `WG_ADDRESS_V6` in `WG_SUBNET_V6`,
  neither its network nor its first host (`::1` of a `/64`) address.
- [ ] Encrypted, in `compose_stacks_env.proxy` (#148): `TRAEFIK_WG_ADDRESS_V4` and `TRAEFIK_WG_ADDRESS_V6`,
  Traefik's addresses in `WG_SUBNET_V4` and `WG_SUBNET_V6`, neither the network, first host or (IPv4)
  broadcast address nor `WG_ADDRESS_V4` or `WG_ADDRESS_V6` (as `inventories/example/`: `203.0.113.43`,
  `2001:db8::2b`); `HOST_LAN_ADDRESSES`, the host's LAN addresses, comma-separated with no space and no CIDR
  (`<host address>`, and its LAN IPv6 address if it has one).
- [ ] `HOME_SUBNETS`: the LAN, `<WG_ADDRESS_V4>/32` and `<WG_ADDRESS_V6>/128` only (both of them), never a
  whole `WG_SUBNET_V4` or `WG_SUBNET_V6`.
- [ ] `compose_stacks_enabled` **not** set (step 17 sets it); `backup_max_delete` at its default, `1000`.
- [ ] Compare the inventory with the old host; turn each difference into a value, a PRD change or a recorded
  "not needed".
  ```
  # old host (ssh <old user>@<old host>)
  docker ps -a --format '{{.Names}}' | sort                  # the old Compose file's 27 services, no other
  ls -l /dev/serial/by-id/ ; lsusb                            # the Zigbee stick, no other device a service uses
  grep -oE '^[A-Z0-9_]+=' ~/docker-compose/.env | sort        # the keys only, never the values
  systemctl list-timers --all ; ls /etc/cron.d /etc/cron.daily ; crontab -l ; sudo crontab -l
  ```
- [ ] Check the inventory in your clone, on `main` with your values merged: fix what it lists, then run it again
  until it prints `OK` ([why](../design/cut-over.md#checking-the-values-before-step-4)).
  ```
  # Mac
  make check-home-values   # prints OK
  ```

## 2. Write down the router's port forwards

- [ ] **router admin page**: write down every forward (port, protocol, target) and UPnP/NAT-PMP, outside the
  repository. Expected: the WireGuard port (UDP) and 443 (TCP) to the host, no 80
  ([security model](../design/security-model.md#the-routers-port-forwards)).

## 3. Record the old host's volumes and files

- [ ] List the anonymous volumes and their containers; copy out what you want kept before step 5 (InfluxDB's:
  step 4).
  ```
  # old host (ssh <old user>@<old host>)
  docker volume ls -q
  docker ps -a --filter volume=<name> --format '{{.Names}}'   # each <name> listed
  ```

- [ ] Record wg-easy's files (for step 12) and the executables: put the first list into
  `backup_restore_executables` (step 1), one entry per line; keep the second list for step 11.
  ```
  # old host (ssh <old user>@<old host>)
  ls -la ~/config/wireguard
  paths=(traefik traefik-logs authelia fail2ban-lsio fail2ban-ui wireguard influxdb2 grafana speedtest gluetun
    transmission sabnzbd sonarr sonarr-4k radarr radarr-4k lidarr chaptarr prowlarr plex tautulli
    audiobookshelf notifiarr homeassistant esphome/config)                  # the list of step 10
  have=(); if cd ~/config; then for p in "${paths[@]}"; do
    if sudo test -e "$p"; then have+=("$p"); else echo "missing: $p"; fi
  done; fi                                          # prints nothing, or missing: traefik-logs
  exe=; if [ ${#have[@]} -eq 0 ]; then echo 'no layout paths found'; else
  exe=$(sudo find "${have[@]}" \( -name .git -o -name .esphome \) -prune -o -type f -perm /111 -exec sh -c '
    for f; do
      case $f in *[![:print:]]*)
        printf "skipped, unprintable name: %s\n" "$(printf %s "$f" | od -An -c | tr -d "\n")" >&2; continue ;; esac
      case $(head -c 4 "$f" | od -An -tx1 | tr -d " \n") in 2321*|7f454c46) printf "%s\n" "$f" ;; esac
    done' sh {} + | sort); fi                       # prints nothing on stderr
  ex='^(traefik|traefik-logs|fail2ban-ui|fail2ban-lsio|homeassistant|esphome/config|grafana)/'
  [ -z "$exe" ] || printf '%s\n' "$exe" | grep -Ev "$ex"   # first list: scripts and programs, relative to /srv/appdata
  [ -z "$exe" ] || printf '%s\n' "$exe" | grep -E "$ex"    # second list: below an exception (grafana/..., homeassistant/...)
  ```

## 4. Stop the old stacks and copy InfluxDB's volume to the NAS

- [ ] Stop the old containers: `stop`, never `down`.
  ```
  # old host (ssh <old user>@<old host>)
  cd ~/docker-compose && docker compose stop
  ```

- [ ] Copy InfluxDB's volume to a new folder **outside** the old backup folder; an empty volume: write it down.
  ```
  # old host (ssh <old user>@<old host>)
  docker inspect influxdb --format '{{range .Mounts}}{{if eq .Destination "/etc/influxdb2"}}{{.Name}}{{end}}{{end}}'
  sudo docker volume inspect --format '{{.Mountpoint}}' <influxdb volume>   # the name printed above
  sudo ls -la <volume path>                                                 # the path printed above
  sudo mkdir <old host folder>/influxdb2-config-volume
  sudo cp -a <volume path>/. <old host folder>/influxdb2-config-volume/
  sudo diff -r <volume path> <old host folder>/influxdb2-config-volume && echo same   # prints same
  ```

## 5. The final backup

- [ ] Run the old backup and check nothing is left to copy.
  ```
  # old host (ssh <old user>@<old host>)
  sudo /etc/cron.daily/rsync-nas
  ls -t <old backup folder>/*.log | head -1     # the newest log
  tail -n 20 <the log it named>                 # no error
  sudo rsync -rn --no-links --size-only --itemize-changes --exclude '*.log' ~/config/ <old backup folder>/ | head   # prints nothing
  ```

## 6. A snapshot or copy of the backup share, on the NAS

- [ ] **NAS admin page**: snapshot the backup share (or copy `<old host folder>` elsewhere on the NAS); keep it
  until every [unmapped folder](../design/ownership.md#unmapped-folders) is kept or dropped (A13).
- [ ] **NAS admin page**: check it holds the old backup folder's content and `influxdb2-config-volume`; note its
  folder as `<snapshot>`.

## 7. Reinstall from the preseed

- [ ] **This wipes the old disk.** Follow [Install Debian on the host](install-debian.md), steps 1 to 9 (host
  key: [7](install-debian.md#7-check-the-host-key), age identity: [9](install-debian.md#9-copy-the-age-identity));
  stop before step 10.

## 8. Bootstrap, then the host play only

- [ ] Check [Bootstrap a host](bootstrap-a-host.md#before-you-start)'s GitHub checkbox, and that the host will
  track `main` or a full commit SHA, never a tag.
- [ ] Check the script: `<sha>` is on `main`, and the host's copy has its hash
  ([Bootstrap a host](bootstrap-a-host.md#2-check-the-bootstrap-script), where `<sha>` is the preseed's).
  ```
  # Mac
  cd <clone>
  git fetch origin
  git merge-base --is-ancestor <sha> origin/main && echo on-main   # prints on-main
  git show <sha>:bootstrap/bootstrap.sh | shasum -a 256          # the hash
  ```
  ```
  # new host (ssh <admin>@<host>)
  sudo sha256sum /root/bootstrap.sh                             # the Mac's hash
  ```

- [ ] Run these commands in this order, each only after the one before ended with the line shown; any other
  last line: stop, and read [Bootstrap a host](bootstrap-a-host.md#3-run-the-bootstrap-script), step 3.
  ```
  # new host (ssh <admin>@<host>)
  sudo bash /root/bootstrap.sh
  # bootstrap.sh: next: this public key is a recipient in the checkout's .sops.yaml already, ... Run:
  # bash /root/bootstrap.sh --pull, or at a cut-over or a reinstall that restores the services' data:
  # bash /root/bootstrap.sh --pull --host-only
  # If it says "this public key is not a recipient in the checkout's .sops.yaml" instead: stop; the identity
  # Install Debian's step 9 copied is not a recipient of .sops.yaml, so check you copied the host's own item.
  sudo bash /root/bootstrap.sh --pull --host-only
  # bootstrap.sh: the first run is done: the pull timers keep the host in step from now on
  grep '^HOME_SERVER_PLAYBOOK=' /etc/home-server/pull.env    # HOME_SERVER_PLAYBOOK=playbooks/host.yml
  ```
  Never run `--pull --host-only` before the plain run has ended: it stops with `run the first step first`.

- [ ] Check the host play's result.
  ```
  # new host (ssh <admin>@<host>)
  sudo test -e /etc/home-server/restore-pending && echo marker present   # prints marker present
  command -v docker || echo 'no docker'                      # no docker
  getent passwd 2000 ; getent group 2000 2001                # the service account and the appdata group
  ```

## 9. Check the backup refuses

- [ ] Start a backup: it refuses at once, copying and stopping nothing. Leave the marker until step 17; rerun a restore cut short to its end
  ([ownership plan](../design/ownership.md#restore), step 5).
  ```
  # new host (ssh <admin>@<host>)
  sudo systemctl start home-server-backup
  sudo journalctl -u home-server-backup -n 20    # "a restore is pending (/etc/home-server/restore-pending exists)"
  ```

## 10. Copy the mapped paths into `restore-source`

- [ ] Copy the [appdata layout](../design/compose-stacks.md#appdata-layout)'s paths but `fail2ban-run` and
  `influxdb2-config` from the snapshot, one line per old `config/<path>`, and check them. This copy runs NAS to
  host to NAS over SMB; to keep it on the NAS, run the same block on the NAS instead (next checkbox).
  ```
  # new host (ssh <admin>@<host>)
  sudo ls /mnt/nas/backup                        # the host folders of the backup share
  sudo mkdir -p /mnt/nas/backup/<host folder>/restore-source
  paths=(
    traefik
    traefik-logs
    authelia
    fail2ban-lsio
    fail2ban-ui
    wireguard
    influxdb2
    grafana
    speedtest
    gluetun
    transmission
    sabnzbd
    sonarr
    sonarr-4k
    radarr
    radarr-4k
    lidarr
    chaptarr
    prowlarr
    plex
    tautulli
    audiobookshelf
    notifiarr
    homeassistant
    esphome/config
  )
  for p in "${paths[@]}"; do
    sudo rsync -a --no-devices --no-specials --relative <snapshot>/./"$p" /mnt/nas/backup/<host folder>/restore-source/
  done
  for p in "${paths[@]}"; do
    sudo test -d /mnt/nas/backup/<host folder>/restore-source/"$p" || echo "missing: $p"
  done                                           # prints nothing (traefik-logs may be missing)
  sudo mkdir -p /mnt/nas/backup/<host folder>/restore-source/traefik-logs   # its exception needs the folder
  sudo ls -A /mnt/nas/backup/<host folder>/restore-source \
    /mnt/nas/backup/<host folder>/restore-source/esphome   # the top folders; config alone in esphome
  ```

- [ ] Or, faster, the same copy on the NAS itself, if its shell has bash, `rsync` and `sudo`: the same `paths=(...)`
  and the `rsync` loop, with the NAS's own paths. Then run the block above from its `test` loop on, on the host.
  ```
  # Mac
  ssh -o PubkeyAuthentication=no <nas user>@<nas>
  ```
  ```
  # NAS (ssh -o PubkeyAuthentication=no <nas user>@<nas>)
  sudo mkdir -p <nas host folder>/restore-source
  paths=( ... )                                  # the list above, one path per line
  for p in "${paths[@]}"; do
    sudo rsync -a --no-devices --no-specials --relative <nas snapshot>/./"$p" <nas host folder>/restore-source/
  done
  ```

## 11. Restore with home-server-restore

- [ ] Optional, much faster with Plex's many small files: stream `restore-source` from the NAS to the host's own
  disk in one `tar` over ssh, then restore from that copy (the restore takes any source outside
  `/srv/appdata`). `<nas user>` must read the whole folder on the NAS without `sudo` (a `sudo` password prompt
  cannot share the stream). Check the disk has room first; the ssh asks for `<nas user>`'s password.
  ```
  # new host (ssh <admin>@<host>)
  sudo du -sh /mnt/nas/backup/<host folder>/restore-source ; df -h /var/tmp   # room for it
  sudo install -d -o root -g root -m 0700 /var/tmp/restore-source
  ssh -o PubkeyAuthentication=no <nas user>@<nas> "tar -C '<nas host folder>/restore-source' -cf - ." \
    | sudo tar -C /var/tmp/restore-source -xf -      # no error from either tar
  sudo find /mnt/nas/backup/<host folder>/restore-source | wc -l
  sudo find /var/tmp/restore-source | wc -l          # the same number
  ```

- [ ] Restore (never `cp`, `rsync` or `chown -R`) from the NAS's `restore-source`, or from
  `/var/tmp/restore-source` if you made it, and check the owners; anything else: fix the exceptions or the
  source and restore again. Its last line says the restore is complete and the next step is the full run: keep
  `/etc/home-server/restore-pending` in place and start no stack; you remove the marker at step 17, just before
  the full run, which starts the stacks.
  ```
  # new host (ssh <admin>@<host>)
  sudo /usr/local/sbin/home-server-restore /mnt/nas/backup/<host folder>/restore-source   # or /var/tmp/restore-source
  # last line: ... complete: check it; the next step is the full ansible-pull run (home-server-pull-full),
  # which starts the stacks; keep /etc/home-server/restore-pending until then (cut-over guide, step 17)
  # no line "warning: no exclude file" above; the excluded caches are left out:
  sudo grep '^/' /etc/home-server/backup-exclude | while IFS= read -r p; do sudo test -e "/srv/appdata${p%/}" && echo "restored: $p"; done   # prints nothing
  sudo find /srv/appdata -user 1000 -o -group 1000      # prints nothing
  sudo find /srv/appdata -mindepth 1 -type d -perm -g+w # prints nothing
  sudo stat -c '%U:%G %a' /srv/appdata                  # root:appdata 750
  sudo stat -c '%u:%g %A %n' /srv/appdata/traefik /srv/appdata/fail2ban-ui        # 0:0 drwx--S---
  sudo stat -c '%u:%g %A %n' /srv/appdata/traefik-logs                            # 0:2001 drwxr-s---
  sudo stat -c '%u:%g %A %n' /srv/appdata/fail2ban-lsio                           # 911:2001 drwxr-s---
  sudo stat -c '%u:%g %A %n' /srv/appdata/homeassistant /srv/appdata/esphome/config   # 0:2001 drwxr-s---
  sudo stat -c '%u:%g %A %n' /srv/appdata/grafana                                 # 472:2001 drwxr-s---
  sudo stat -c '%u:%g %A %n' /srv/appdata/sonarr                                  # 2000:2001 drwxr-s---
  ```

- [ ] Check the modes (add to `-prune` any other exception with `go=`).
  ```
  # new host (ssh <admin>@<host>)
  sudo find /srv/appdata -type f -perm /111 | sort   # step 3's first list, under /srv/appdata
  sudo find /srv/appdata \( -path /srv/appdata/traefik -o -path /srv/appdata/fail2ban-ui \) -prune \
    -o -type f ! -perm -g+r -print                   # prints nothing
  ```

- [ ] Restore the execute bits of step 3's second list, now and after every later restore (an exception with a
  `mode` strips them at every restore).
  ```
  # new host (ssh <admin>@<host>)
  sudo find -P "/srv/appdata/<path>" -maxdepth 0 \( -type f -exec chmod u+x,g+x {} + \) \
    -o -printf 'not a regular file: %p\n'   # each <path>; prints nothing, else check that path
  ```

- [ ] Only for an executable step 3's lists missed: restore its bit; outside an exception's path add it to
  `backup_restore_executables`, below one add it to step 3's second list (redo the `chmod` after every restore).
  ```
  # new host (ssh <admin>@<host>)
  sudo find -P "/srv/appdata/<path>" -maxdepth 0 \( -type f -exec chmod u+x,g+x {} + \) \
    -o -printf 'not a regular file: %p\n'   # prints nothing, else check that path
  ```

- [ ] Copy InfluxDB's configuration: modes first, the owner last (`-depth`); an empty step 4 volume stays empty
  (write it down).
  ```
  # new host (ssh <admin>@<host>)
  sudo ls -A /mnt/nas/backup/<host folder>/influxdb2-config-volume
  sudo mkdir -p /srv/appdata/influxdb2-config
  sudo rsync -a --no-devices --no-specials /mnt/nas/backup/<host folder>/influxdb2-config-volume/ /srv/appdata/influxdb2-config/
  sudo find -P /srv/appdata/influxdb2-config -type d -exec chmod 2750 {} +
  sudo find -P /srv/appdata/influxdb2-config -type f -exec chmod u=rw,g=r,o= {} +
  sudo find -P /srv/appdata/influxdb2-config -depth -exec chown -h 2000:2001 {} +
  sudo find /srv/appdata/influxdb2-config -mindepth 1 | head -n 3    # prints a path
  sudo stat -c '%u:%g %A' /srv/appdata/influxdb2-config               # 2000:2001 drwxr-s---
  sudo find /srv/appdata/influxdb2-config -type f -exec stat -c '%u:%g %A %n' {} +   # 2000:2001 -rw-r----- each
  sudo find /srv/appdata/influxdb2-config -type f ! -perm 0640        # prints nothing
  ```

## 12. Check wg-easy's database

- [ ] Check it; empty, or not step 3's files: **stop**, restore `<snapshot>/wireguard` (steps 10 and 11) first
  (#78).
  ```
  # new host (ssh <admin>@<host>)
  sudo ls -la /srv/appdata/wireguard    # step 3's files, wg-easy.db among them
  ```

## 13. Remove Authelia's access policy from its restored configuration

- [ ] Delete `access_control:` and `regulation:` and everything under them.
  ```
  # new host (ssh <admin>@<host>)
  sudoedit /srv/appdata/authelia/configuration.yml
  sudo grep -nE '^[[:space:]]*(access_control|regulation):' /srv/appdata/authelia/configuration.yml ; echo "status $?"   # only status 1
  ```

## 14. Remove Home Assistant's old proxy block

Home Assistant now ignores the `http:` block of `configuration.yaml`: it keeps the setting in its own storage,
set in its UI at step 19 ([why](../design/cut-over.md#before-any-stack-starts)).

- [ ] Remove the `http:` block and everything under it (if `http:` is included from another file, remove it
  there).
  ```
  # new host (ssh <admin>@<host>)
  sudoedit /srv/appdata/homeassistant/configuration.yaml
  sudo grep -n '^http:' /srv/appdata/homeassistant/configuration.yaml ; echo "status $?"   # only status 1
  ```

## 15. Create the new backup destination

- [ ] Create `<backup_destination>` and the log folder (`backup_log_dir`, default `<host folder>/logs`).
  ```
  # new host (ssh <admin>@<host>)
  sudo ls /mnt/nas/backup/<host folder>
  sudo mkdir <backup_destination>
  sudo test -d <backup_destination> && echo exists                          # prints exists
  sudo mkdir -p /mnt/nas/backup/<host folder>/logs
  sudo findmnt -n -f -d backward -o TARGET,FSTYPE -T <backup_destination>   # /mnt/nas/backup cifs, never autofs
  ```

- [ ] Only if you kept the old folder as `backup_destination`: confirm step 6's snapshot holds the unmapped
  folders, raise `backup_max_delete` for one run (your own commit), check the next backup's log, set it back to
  `1000`.

## 16. Check the shared networks

Before step 17's first full run Docker is not installed, so no shared network exists and there is nothing to
check: go on to step 17. Come back here only if a full run stops naming `proxy-net` or `media-net`, or if
Docker ran on this install before (a full run started earlier, then rolled back)
([why](../design/cut-over.md#before-any-stack-starts)).

- [ ] Only if `proxy-net` (stacks `proxy`, `monitoring`; values
  `compose_stacks_proxy_net_subnet`, `compose_stacks_proxy_net_ip_range`) or `media-net` (stacks `proxy`,
  `media`; value `compose_stacks_media_net_subnet`) exists without its values: take its stacks down and remove it.
  ```
  # new host (ssh <admin>@<host>), for proxy-net (media-net: its name and stacks)
  sudo docker network inspect proxy-net --format '{{range .IPAM.Config}}{{.Subnet}} {{.IPRange}} {{end}}'
  # only if it exists without its values:
  cd /opt/home-server/stacks/proxy && sudo docker compose down
  cd /opt/home-server/stacks/monitoring && sudo docker compose down
  sudo docker network inspect proxy-net --format '{{range .Containers}}{{.Name}} {{end}}'   # prints nothing
  sudo docker network rm proxy-net
  ```

## 17. The full run

- [ ] In a PR of your own, set the stacks in this order and merge it; if `pull.env` pins `HOME_SERVER_REF`, pin
  that merge commit (or a later one you checked).
  ```
  # Mac: inventories/home/host_vars/homeserver/main.yml in <clone>
  compose_stacks_enabled: [proxy, monitoring, media, home_automation]
  ```

- [ ] Be at home or on the LAN, or at the host's console, never on the VPN: this run starts the proxy stack
  and fail2ban's `sshd` jail, which can ban the VPN's shared address. ssh offers the host's key alone
  (`IdentitiesOnly yes` and the host's `IdentityFile` in `~/.ssh/config`: each refused key counts as a
  failure). Keep the console at hand; a banned address, from it:
  ```
  # host console
  sudo docker exec fail2ban fail2ban-client set sshd unbanip <address>
  ```

- [ ] Switch to the whole playbook (never delete the line), remove the marker, run twice.
  ```
  # new host (ssh <admin>@<host>)
  sudo sed -i 's|^HOME_SERVER_PLAYBOOK=.*|HOME_SERVER_PLAYBOOK=playbooks/site.yml|' /etc/home-server/pull.env
  grep '^HOME_SERVER_PLAYBOOK=' /etc/home-server/pull.env   # HOME_SERVER_PLAYBOOK=playbooks/site.yml
  sudo rm /etc/home-server/restore-pending
  sudo touch /root/cut-over-full-run                         # step 20's timestamp
  sudo systemctl start home-server-pull-full
  sudo journalctl -u home-server-pull-full -n 100            # no failed task (the first run is long)
  sudo systemctl start home-server-pull-full
  sudo journalctl -u home-server-pull-full -n 100            # no change
  ```
  A run that stops naming `proxy-net` or `media-net`: [step 16](#16-check-the-shared-networks), then start it
  again.

- [ ] Once steps 18 to 20 pass, remove the restore source (the snapshot stays), and its local copy if you made
  one at step 11.
  ```
  # new host (ssh <admin>@<host>)
  sudo rm -r /mnt/nas/backup/<host folder>/restore-source
  sudo rm -r /var/tmp/restore-source                         # only if you made it
  ```

## 18. Check the host

- [ ] fail2ban's folder; anything else: fix the service's `PUID`/`PGID` or the
  [exception](../design/ownership.md#ownership-exceptions).
  ```
  # new host (ssh <admin>@<host>)
  sudo stat -c '%u:%g %A' /srv/appdata/fail2ban-lsio   # 911:2001 drwxr-s---
  ```

- [ ] **router admin page**: exactly the WireGuard port (UDP) and 443 (TCP) to the host; remove any other, 80
  included; UPnP and NAT-PMP off; compare with step 2's list ([security model](../design/security-model.md#the-routers-port-forwards)).
- [ ] IPv6 on the uplink, each line alone; a non-zero status fails. **A global address is a stop**: remove it,
  or confirm the router drops unsolicited inbound IPv6 to the host.
  ```
  # new host (ssh <admin>@<host>)
  ip -6 addr show dev <uplink> scope global ; echo "status $?"   # only status 0
  sudo sysctl net.ipv6.conf.<uplink>.accept_ra ; echo "status $?"   # net.ipv6.conf.<uplink>.accept_ra = 0, status 0
  ```

- [ ] Docker's networks: `media-net` and `proxy-net` on their pinned subnets, `proxy-net` its range; no two
  overlap; none but `wg` overlaps `HOME_SUBNETS` or the WireGuard subnet. A clash: find what created it.
  ```
  # new host (ssh <admin>@<host>)
  sudo cat /etc/docker/daemon.json
  sudo docker network ls -q | xargs sudo docker network inspect --format '{{.Name}} {{range .IPAM.Config}}{{.Subnet}} {{.IPRange}} {{end}}'
  # "invalid Prefix" in place of a range: that network has no IP range set, which is harmless
  ```

- [ ] A backup writes into `<backup_destination>`, beside the old backup folder. The first one copies
  everything, so it is long, and it stops every service that writes a database (`backup_quiesce`: InfluxDB,
  Grafana, the \*arr apps, Plex, Home Assistant, ...) for its whole length: meanwhile Traefik answers 404 for
  their names and Telegraf cannot reach InfluxDB ([why](../design/cut-over.md#after-the-first-full-run)).
  Wait for `backup finished` before step 19. Stopping it part way is safe: `sudo systemctl stop
  home-server-backup` restarts the services it stopped, and the 04:00 timer copies the rest.
  ```
  # new host (ssh <admin>@<host>)
  sudo systemctl start home-server-backup
  sudo journalctl -u home-server-backup -f              # until "backup finished"; Ctrl-C
  sudo ls /mnt/nas/backup/<host folder>                 # both folders
  sudo ls /mnt/nas/backup/<host folder>/logs | tail -n 1
  ```
- [ ] Measure the backup, before and after #155, and remove the excluded caches from the NAS copy once
  ([Measure the backup](measure-the-backup.md)).

## 19. Point the apps at each other

The restored apps still point at each other by their old `*.home`-style names, which Traefik now refuses from
a container with 403 ([why](../design/cut-over.md#after-the-first-full-run)). Inside the stack, an app reaches
another at `http://<service>:<port>` on `media-net`, and Plex at the host's LAN address. Do this after step 18's
backup has finished.

| App | Internal address |
|---|---|
| Sonarr, Sonarr 4K | `http://sonarr:8989`, `http://sonarr-4k:8989` |
| Radarr, Radarr 4K | `http://radarr:7878`, `http://radarr-4k:7878` |
| Lidarr | `http://lidarr:8686` |
| Chaptarr | `http://chaptarr:8789` |
| Prowlarr | `http://prowlarr:9696` |
| FlareSolverr | `http://flaresolverr:8191` |
| Tautulli | `http://tautulli:8181` |
| SABnzbd | `http://sabnzbd:8080` |
| Transmission | `gluetun`, port `9091` (it runs in gluetun's network) |
| Notifiarr | `http://notifiarr:5454` |
| Plex | `http://<host address>:32400` (on the host network) |

- [ ] **Prowlarr's UI** (`http://prowlarr.<home domain>`): Settings, Apps: each app's Prowlarr Server
  `http://prowlarr:9696` and its own server from the table, then Test; Settings, Indexers: the FlareSolverr
  proxy's host `http://flaresolverr:8191`, then Test.
- [ ] **Each \*arr app's UI** (Sonarr, Sonarr 4K, Radarr, Radarr 4K, Lidarr, Chaptarr): Settings, Download
  Clients: Transmission at host `gluetun`, port `9091`, with the new login (next checkbox), and SABnzbd at host
  `sabnzbd`, port `8080`; Settings, Connect: every connection to another app (Plex, Notifiarr, ...) at its
  address from the table; Test each.
- [ ] **Tautulli's UI**: Settings, Plex Media Server: `<host address>`, port `32400`; Settings, Notification
  Agents: any address of another app from the table.
- [ ] **Notifiarr's UI**: each integration (Starr apps, Plex, SABnzbd, Transmission) at its address from the
  table.
- [ ] Update the logins that now come from the secrets: Transmission's (user `TRANSMISSION_USERNAME`, password
  `transmission_password`) in each \*arr app's Transmission download client and in Notifiarr's Transmission
  integration; Notifiarr's API key (`notifiarr_api_key`) in each \*arr app's Notifiarr connection; Notifiarr's
  UI password (`notifiarr_ui_password`) wherever you stored the old one. Read each value where the stack reads
  it, one at a time.
  ```
  # new host (ssh <admin>@<host>)
  sudo grep '^TRANSMISSION_USERNAME=' /opt/home-server/stacks/media/.env
  sudo cat /opt/home-server/stacks/media/secrets/transmission_password ; echo
  sudo cat /opt/home-server/stacks/media/secrets/notifiarr_api_key ; echo
  sudo cat /opt/home-server/stacks/media/secrets/notifiarr_ui_password ; echo
  clear                                                      # the values off the screen
  ```

- [ ] SABnzbd's trusted hosts, in its `sabnzbd.ini` (section `[misc]`): stop it, edit, start it, then check it
  opens at `http://sabnzbd.<home domain>` with no "hostname verification" or proxy warning, and the \*arr apps'
  SABnzbd client Test is green.
  - `host_whitelist`: keep what is there and add `sabnzbd.<home domain>` and `sabnzbd` (the name the \*arr apps
    use), comma-separated.
  - `xff_trusted_hosts`: `<media-net subnet>`, where Traefik reaches SABnzbd (its address there is not fixed).
  - `local_ranges`: `<media-net subnet>` and each entry of `HOME_SUBNETS` (the LAN and the WireGuard addresses),
    comma-separated.
  ```
  # new host (ssh <admin>@<host>)
  cd /opt/home-server/stacks/media && sudo docker compose stop sabnzbd
  sudoedit /srv/appdata/sabnzbd/sabnzbd.ini
  sudo grep -nE '^(host_whitelist|xff_trusted_hosts|local_ranges) =' /srv/appdata/sabnzbd/sabnzbd.ini   # the three values
  cd /opt/home-server/stacks/media && sudo docker compose start sabnzbd
  ```
- [ ] **Home Assistant's UI**, at `http://<host address>:8123` (directly, not through Traefik): Settings,
  System, Network: turn on Use X-Forwarded-For and set the trusted proxies to exactly
  `<TRAEFIK_PROXY_NET_ADDRESS>`, one address, never a subnet; save. Then open `http://ha.<home domain>` and
  read the log.
  ```
  # new host (ssh <admin>@<host>)
  sudo docker logs homeassistant 2>&1 | grep -i forwarded   # no proxy address but <TRAEFIK_PROXY_NET_ADDRESS>
  ```

## 20. Check every service

Only once step 18's first backup has finished: until then the services it stopped are down. Check each
`<home domain>` name from home and over the VPN, on plain HTTP.

- [ ] Run the host-side checks (#11, #13, #157).
  ```
  # new host (ssh <admin>@<host>)
  sudo docker inspect web --format '{{.HostConfig.CapDrop}} {{.HostConfig.CapAdd}}'   # [ALL] [NET_BIND_SERVICE]
  sudo ls -l /srv/appdata/traefik-logs/access.log        # today, after a request
  sudo docker logs web 2>&1 | grep -i 'access log\|permission denied'   # prints nothing
  sudo stat -c '%U %a' /srv/appdata/traefik/acme.json    # root 600
  sudo docker logs web 2>&1 | grep -i acme               # no write error, no "network is unreachable"
  sudo docker exec authelia authelia config validate     # passes
  sudo grep -nE '^[[:space:]]*(access_control|regulation):' /srv/appdata/authelia/configuration.yml   # prints nothing
  sudo docker exec fail2ban fail2ban-client status       # three jails
  sudo docker exec fail2ban fail2ban-client get traefik-auth ignoreip        # 127.0.0.1/8, ::1, <WG_ADDRESS_V4>, <WG_ADDRESS_V6>
  sudo docker exec fail2ban fail2ban-client get traefik-botsearch ignoreip   # the same
  sudo docker exec fail2ban fail2ban-client get sshd ignoreip                # neither <WG_ADDRESS_V4> nor <WG_ADDRESS_V6>
  sudo stat -c '%U %a' /opt/home-server/stacks/proxy/fail2ban/seed-config.sh   # root 755
  sudo docker logs fail2ban 2>&1 | grep seed-config.sh   # "[custom-init] seed-config.sh: executing..." then "[custom-init] seed-config.sh: exited 0"
  # a refusal from the seed ("seed-config.sh: ... (issue #153)"): no ignoreip file at all; any other "exited" but 0: no new ignoreip on that start (an earlier start's may remain); "is not an executable file": the seed never ran
  sudo docker network inspect proxy_wg --format '{{range .Containers}}{{.Name}} {{end}}'   # only web and wg-easy
  sudo ls -A /srv/appdata/influxdb2-config               # as step 11
  sudo docker logs telegraf --since 10m                  # no write error
  sudo stat -c '%U:%G %a' /opt/home-server/stacks/monitoring/secrets/grafana_influxdb_token   # root:root 440
  sudo docker exec grafana sh -c 'test -r /run/secrets/grafana_influxdb_token && echo readable'   # readable
  sudo docker logs gluetun --since 10m                   # the VPN connected, and its public IP
  sudo docker inspect transmission --format '{{.State.Status}}'   # running
  sudo docker exec gluetun wget -S -O /dev/null http://127.0.0.1:9091/transmission/web/ 2>&1 | grep 'HTTP/'   # HTTP/1.1 200 or 401: Transmission answers
  sudo docker logs homeassistant 2>&1 | grep -i forwarded   # no proxy address but <TRAEFIK_PROXY_NET_ADDRESS>
  ```

- [ ] Ban a test address you control (here `192.0.2.1`), check it, unban it.
  ```
  # new host (ssh <admin>@<host>)
  sudo docker exec fail2ban fail2ban-client set <jail> banip 192.0.2.1
  # from 192.0.2.1: no answer on 443
  sudo docker exec fail2ban fail2ban-client set <jail> unbanip 192.0.2.1
  ```

- [ ] Check wg-easy's client range and its rules to Traefik (#148). The `-s` range of its `MASQUERADE` line is
  the range its clients get: the one you expect, outside every Docker network the last command lists and
  outside the LAN; else change it in wg-easy's UI. For each IPv4 address of `HOST_LAN_ADDRESSES`: a MARK line
  (`--set-xmark 0x148/0x148`) and a DNAT line to `<TRAEFIK_WG_ADDRESS_V4>`, each for port 80 and for 443, and
  POSTROUTING has two SNAT lines to `<WG_ADDRESS_V4>` (ports 80 and 443, `-m mark --mark 0x148/0x148`). For an
  IPv6 address the same with `ip6tables`, to `<TRAEFIK_WG_ADDRESS_V6>` and `<WG_ADDRESS_V6>`. The mangle table's
  FORWARD has two DROP lines to `<TRAEFIK_WG_ADDRESS_V4>` (tcp `! --dports 80,443`, and `! -p tcp`), and
  `ip6tables` the same to `<TRAEFIK_WG_ADDRESS_V6>`, whether or not wg-easy's per-client firewall is on
  ([why](../design/security-model.md#how-a-wireguard-client-reaches-a-home-only-name)). The mangle table's
  INPUT has one DROP line for wg-easy's UI from the clients (`-i wg0 -p tcp --dport 51821`), in `iptables`
  and in `ip6tables` (#153). A line missing, or
  wg-easy restarting: `sudo docker logs wg-easy 2>&1 | grep home-dnat` says which value is wrong.
  ```
  # new host (ssh <admin>@<host>)
  sudo docker exec wg-easy iptables -t mangle -S PREROUTING   # MARK ... --set-xmark 0x148/0x148, per address and port
  sudo docker exec wg-easy iptables -t nat -S PREROUTING      # DNAT ... --to-destination <TRAEFIK_WG_ADDRESS_V4>
  sudo docker exec wg-easy iptables -t nat -S POSTROUTING     # SNAT ... -m mark --mark 0x148/0x148 ... --to-source <WG_ADDRESS_V4>; MASQUERADE -s <client range>
  sudo docker exec wg-easy iptables -t mangle -S FORWARD      # the two DROP lines to <TRAEFIK_WG_ADDRESS_V4>
  sudo docker exec wg-easy iptables -t mangle -S INPUT        # -A INPUT -i wg0 -p tcp -m tcp --dport 51821 -j DROP
  sudo docker exec wg-easy ip6tables -t mangle -S PREROUTING  # the same for an IPv6 host address, if you set one
  sudo docker exec wg-easy ip6tables -t nat -S                # DNAT to <TRAEFIK_WG_ADDRESS_V6>, SNAT to <WG_ADDRESS_V6>
  sudo docker exec wg-easy ip6tables -t mangle -S FORWARD     # the two DROP lines to <TRAEFIK_WG_ADDRESS_V6>
  sudo docker exec wg-easy ip6tables -t mangle -S INPUT       # the same DROP line for 51821
  sudo docker network inspect $(sudo docker network ls -q) --format '{{.Name}} {{range .IPAM.Config}}{{.Subnet}} {{end}}'
  ```
- [ ] From a WireGuard client on mobile data (VPN on): open one home-only name (`http://grafana.<home domain>`);
  it loads, never Traefik's `Forbidden`. Its line in Traefik's access log has `<WG_ADDRESS_V4>` as the client
  address, never a Docker gateway.
  ```
  # new host (ssh <admin>@<host>)
  sudo tail -n 5 /srv/appdata/traefik-logs/access.log    # the first field: <WG_ADDRESS_V4>
  ```
- [ ] `web`: `https://<WG_UI_HOST>` has a valid certificate, and Traefik still reaches Let's Encrypt, which it
  renews the certificate through, with its IPv6 default route on `wg` (#148,
  [why](../design/security-model.md#how-a-wireguard-client-reaches-a-home-only-name)): the host-side checks'
  `acme` line shows no error, and
  ```
  # new host (ssh <admin>@<host>)
  sudo docker exec web wget -q -O /dev/null https://acme-v02.api.letsencrypt.org/directory && echo reached   # reached
  ```
- [ ] `authelia`: `https://<WG_UI_HOST>` asks for login and second factor.
- [ ] `fail2ban-ui`: through an SSH tunnel ([Open fail2ban-ui](open-fail2ban-ui.md)), `http://127.0.0.1:8095`
  shows the jails; `fail2ban.<home domain>` finds no router.
- [ ] `wg-easy`: a client connects with its existing peer (no wizard); `https://<WG_UI_HOST>` is behind Authelia.
- [ ] `influxdb`: `http://influxdb.<home domain>` logs in, the old buckets are there.
- [ ] `grafana`: `http://grafana.<home domain>` logs in; the InfluxDB datasource's "Save & test" is green; the
  full run's success-stamp panel and alert show a recent run; new host metrics arrive (telegraf).
- [ ] `speedtest-tracker`: `http://speedtest.<home domain>` logs in; a manual test completes and is stored.
- [ ] `gluetun`: from home none of 8888, 8388, 9091, 51413, 8090 answers on `<host address>`.
- [ ] `transmission`: `http://transmission.<home domain>` logs in; torrent traffic leaves through gluetun.
- [ ] `sabnzbd`: `http://sabnzbd.<home domain>` opens with no "hostname verification" or proxy warning; a test
  download completes.
- [ ] `sonarr`, `sonarr-4k`, `radarr`, `radarr-4k` (names `sonarr`, `sonarr4k`, `radarr`, `radarr4k`): each sees
  its library; Download Clients → Transmission (host `gluetun`, port 9091) → Test is green (else
  `FIREWALL_INPUT_PORTS=9091` on gluetun in a PR, [#13](../../prds/13-media-stack.md#decisions-and-open-questions),
  never a published port).
- [ ] `lidarr`, `chaptarr`: each opens on its name, sees its library; download clients' Test is green.
- [ ] `prowlarr`: `http://prowlarr.<home domain>` opens; indexers' Test is green; apps sync to the \*arr services.
- [ ] `flaresolverr`: Prowlarr's FlareSolverr proxy Test is green.
- [ ] `plex`: an app plays at home and over the VPN, and outside without it through Plex Relay, no port forwarded.
- [ ] `tautulli`: `http://tautulli.<home domain>` shows Plex's activity.
- [ ] `audiobookshelf`: `http://audiobookshelf.<home domain>` logs in and plays a book.
- [ ] `notifiarr`: `http://notifiarr.<home domain>` takes the real UI password, refuses the literal
  `filepath:/run/secrets/notifiarr_ui_password`; notifiarr.com shows connected.
- [ ] `homeassistant`: `http://ha.<home domain>` loads, no "A request from a reverse proxy was received from ...,
  but your HTTP integration is not set-up for reverse proxies" log line; Zigbee devices answer; Nabu Casa reaches it.
- [ ] `esphome`: `http://esphome.<home domain>` and `http://<host address>:6052` ask for the login
  (`ESPHOME_USERNAME`, #81).
- [ ] After a day, check every service wrote its appdata; a missing row but `influxdb2-config` and `traefik`:
  check its service (`docker logs`).
  ```
  # new host (ssh <admin>@<host>)
  sudo find /srv/appdata -mindepth 2 -type f -newer /root/cut-over-full-run | cut -d/ -f4 | sort -u
  # every appdata layout row but fail2ban-run, once its service has worked
  ```

- [ ] From outside (phone on mobile data, VPN off): only wg-easy answers (its port, and its UI at
  `https://<WG_UI_HOST>` behind Authelia); a home-only name on 443 finds no router; Home Assistant answers
  through Nabu Casa, Plex through Plex Relay.

## 21. A week later: turn the Traefik dashboard off

- [ ] Once step 20 still passes, set `TRAEFIK_DASHBOARD: "false"` in `compose_stacks_env.proxy` in a PR of your
  own; after the next run, check at home and over the VPN.
  ```
  # new host (ssh <admin>@<host>)
  sudo grep '^TRAEFIK_DASHBOARD=' /opt/home-server/stacks/proxy/.env                  # TRAEFIK_DASHBOARD=false
  curl -s -o /dev/null -w '%{http_code}\n' http://traefik.<home domain>/dashboard/    # 404
  ```

## 22. Rotate the old credentials and archive the old repository

- [ ] In your password manager (never the repository), rotate each; new values reach the host as
  [Add a secret](add-a-secret.md) says:
  - [ ] `DUCKDNS_TOKEN`.
  - [ ] `WG_PASSWORD` from the live `.env` (A16), and wg-easy's own login.
  - [ ] The VPN provider's WireGuard key and token (`NORDVPN_TOKEN`, now `wireguard_private_key`).
  - [ ] `INFLUXDB_USER_PASSWORD`, `TELEGRAF_INFLUXDB_TOKEN`, `HA_INFLUXDB_TOKEN`, Grafana's datasource token,
    the unused `TELEGRAF_DB_PASSWORD`.
  - [ ] InfluxDB's operator token: the next checkboxes.
  - [ ] `TRANSMISSION_PASSWORD`, `SPEEDTEST_MAIL_PASSWORD`, `SPEEDTEST_APP_KEY`, Notifiarr's API key and UI
    password.
  - [ ] The old `.smbcredentials` NAS account, and the old backup's NAS SSH key.
  - [ ] Authelia's restored secrets, and the old host's user passwords and SSH keys.
- [ ] Check for `influx-configs`; `present`: skip to the rotation.
  ```
  # new host (ssh <admin>@<host>)
  sudo test -s /srv/appdata/influxdb2-config/influx-configs && echo present
  ```

- [ ] Not present, old operator token recorded: create the `default` config with it (paste it after `read -rs`,
  then Enter) and use `default` as `<config name>`. Recorded nowhere: create a new operator token in InfluxDB's
  UI as its admin user, paste that instead, delete the old token (UI, or the rotate block's `auth list` and
  `auth delete`, in the next checkbox), and of the rotate block run only those lines and its last two checks.
  ```
  # new host (ssh <admin>@<host>)
  read -rs old
  printf '%s\n' "$old" | sudo docker exec -i influxdb sh -c 'read -r t && influx config create --active --config-name default --host-url http://localhost:8086 --token "$t" > /dev/null' && echo created
  unset old
  ```

- [ ] Rotate the operator token, in this order. `<old token id>`: the other `operator` row, never the new id,
  Telegraf's, Home Assistant's or Grafana's. If `auth create` asks for an organisation, add `--org home` (or the
  restored one). If the last `find` prints `influx-configs`, rerun step 11's `chmod`/`chown` `find`s, then it.
  ```
  # new host (ssh <admin>@<host>)
  sudo grep '^\[' /srv/appdata/influxdb2-config/influx-configs    # <config name>, [default] or another; no token
  new=$(sudo docker exec influxdb influx auth create --operator --description 'operator, rotated at the cut-over' --json)
  printf '%s' "$new" | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])'    # the new id: note it
  printf '%s' "$new" | python3 -c 'import json,sys; print(json.load(sys.stdin)["token"])' \
    | sudo docker exec -i influxdb sh -c 'read -r t && influx config set --active --config-name <config name> --token "$t" > /dev/null' \
    && echo set
  unset new
  sudo docker exec influxdb influx auth list --json | python3 -c 'import json,sys
  for a in json.load(sys.stdin):
      print(a["id"], a.get("status"), a.get("description"),
            "operator" if all(not p["resource"].get("orgID") for p in a.get("permissions", [])) else "")'
  sudo docker exec influxdb influx auth delete --id <old token id> > /dev/null && echo deleted
  sudo docker exec influxdb influx auth list --json | python3 -c 'import json,sys; print([a["id"] for a in json.load(sys.stdin)])'   # no old id
  sudo find /srv/appdata/influxdb2-config -type f ! -perm 0640        # prints nothing
  ```

- [ ] Once you no longer mean to roll back, remove step 4's copy.
  ```
  # new host (ssh <admin>@<host>)
  sudo rm -r /mnt/nas/backup/<host folder>/influxdb2-config-volume
  ```

- [ ] **GitHub**: give `timothymamo/nuc-dietpi-install` a README pointing here, then archive it (Settings →
  Archive this repository).

## Rollback

| Failed at | Roll back |
|---|---|
| Steps 1 to 3 | Revert your step 1 commits; nothing else changed |
| Steps 4 to 6 | `cd ~/docker-compose && docker compose start` on the old host |
| Step 7 on | The checkboxes below |
| Step 18, the router | Put back step 2's forwards |

- [ ] **router admin page**: put back step 2's forwards, if changed.
- [ ] Reinstall DietPi and run the old README's `root-install-script.sh`, then `user-install-script.sh`, from the old backup folder as step 5 left it, or step 6's snapshot if
  anything wrote to it since.
- [ ] Copy step 4's `influxdb2-config-volume` into InfluxDB's new anonymous volume.
  ```
  # old host (ssh <old user>@<old host>)
  cd ~/docker-compose && docker compose stop influxdb
  docker inspect influxdb --format '{{range .Mounts}}{{if eq .Destination "/etc/influxdb2"}}{{.Name}}{{end}}{{end}}'
  sudo docker volume inspect --format '{{.Mountpoint}}' <influxdb volume>
  sudo cp -a <old host folder>/influxdb2-config-volume/. <volume path>/
  cd ~/docker-compose && docker compose start influxdb
  ```
