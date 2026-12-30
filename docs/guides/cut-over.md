# Cut over from the old setup

Goal: the host moved from the old setup (`timothymamo/nuc-dietpi-install`) to this repository, once, with every
service back on its restored data ([PRD #16](../../prds/16-cut-over-and-decommission.md)). Why the steps run
in this order, and what each check guards against: [the cut-over](../design/cut-over.md).

## Before you start

- [ ] Plan a maintenance window: the services are down from step 4 until step 17's full run (the reinstall, the
  whole appdata restore, the first pull of every image).
- [ ] Have: the mini-PC inventory (never committed), your clone with `sops` and your age identity
  ([Add a secret](add-a-secret.md#your-own-machine)), the router's and the NAS's admin pages, the USB stick
  and the host's console.
- [ ] Type real values where `<...>` stands, never a shell variable (it would be empty on the host).
- [ ] Rollback: until step 7, each step's own line; from step 7, [Rollback after the wipe](#rollback-after-the-wipe).

| Placeholder | What to type |
|---|---|
| `<old user>`, `<old host>` | The old host's user (whose home holds `config/` and `docker-compose/`) and its name |
| `<admin>`, `<host>` | The new host's admin user and name (`homeserver`) |
| `<old backup folder>` | The folder the old `/etc/cron.daily/rsync-nas` copies `config/` into (its `DEST`), as the old host mounts it |
| `<old host folder>` | This host's folder in the backup share, as the old host mounts it (the old backup folder's parent) |
| `<host folder>` | The same folder as the new host sees it: `/mnt/nas/backup/<host folder>` |
| `<snapshot>` | The NAS snapshot's (or copy's) folder holding the old backup folder's content (`traefik`, `authelia`, ...), as the new host sees it |
| `<backup_destination>` | The value of `backup_destination`: a new folder inside `/mnt/nas/backup/<host folder>` (step 1) |
| `<uplink>` | The value of `packages_uplink_interface` (`ip -br link` names it) |
| `<home domain>` | `HOME_DOMAIN`, the home-only names' suffix |
| `<WG_UI_HOST>`, `<TRAEFIK_PROXY_NET_ADDRESS>` | Those values of `compose_stacks_env.proxy` |
| `<host address>` | The host's address at home |

## 1. Turn the mini-PC inventory into values

While the old setup still runs. Each value in a commit of your own, through a PR you merge once its checks pass
([Add a secret](add-a-secret.md)). Plain values go in `inventories/home/host_vars/homeserver/main.yml`,
encrypted ones in `inventories/home/host_vars/homeserver/secrets.sops.yaml`.
Rollback: revert your commits.

- [ ] `main.yml`: `users_service_uid: 2000`, `users_service_gid: 2000`, `users_appdata_gid: 2001` (A17), written
  out even though they equal the defaults.
- [ ] `main.yml`: `backup_restore_ownership_exceptions`, the
  [plan's list](../design/ownership.md#ownership-exceptions) in `inventories/example/`'s shape: `traefik` and
  `fail2ban-ui` (`0`, `0`, `u=rwX,go=`), `fail2ban-lsio` (`911`, `2001`, `u=rwX,g=rX,o=`), `homeassistant` and
  `esphome/config` (`0`, `2001`, `u=rwX,g=rX,o=`), `grafana` (`472`, `2001`, `u=rwX,g=rX,o=`).
- [ ] `main.yml`: `backup_restore_executables`, from step 3's list (merged before step 8).
- [ ] Encrypted: `HA_SERIAL_DEVICE` in `compose_stacks_env.home_automation`: the Zigbee stick's link
  (`ls -l /dev/serial/by-id/` on the old host).
- [ ] Encrypted: `MEDIA_ROOT` in `compose_stacks_env.media`: `/mnt/nas/data/<folder>`, the folder the old host
  mounts as `nas/data`.
- [ ] Encrypted: `backup_destination`: a **new** folder inside `/mnt/nas/backup/<host folder>`, never the old
  backup folder.
- [ ] Encrypted, beside the subnet: `compose_stacks_proxy_net_ip_range`, the part of
  `compose_stacks_proxy_net_subnet` without `TRAEFIK_PROXY_NET_ADDRESS` (for a `/24` with Traefik near its
  top, the lower `/25`; `inventories/example/` has `198.18.0.0/25` in `198.18.0.0/24`, Traefik `198.18.0.254`).
- [ ] `TRAEFIK_DASHBOARD` is `"true"` in `compose_stacks_env.proxy` (A3; step 20 turns it off).
- [ ] Every key of `inventories/example/`'s `compose_stacks_env` and `compose_stacks_secret_files`, stack by
  stack, is in your encrypted file.
- [ ] `compose_stacks_media_net_subnet`, `compose_stacks_proxy_net_subnet` and `WG_SUBNET_V4` lie outside
  `172.16.0.0/12`. If not, move them to a private range your home network does not use, and change
  `TRAEFIK_PROXY_NET_ADDRESS`, `compose_stacks_proxy_net_ip_range`, `WG_ADDRESS_V4` and the `HOME_SUBNETS`
  entry for the WireGuard subnet with them.
- [ ] None of the three overlaps another; neither shared network's subnet overlaps a `HOME_SUBNETS` entry.
- [ ] `TRAEFIK_PROXY_NET_ADDRESS` is inside `compose_stacks_proxy_net_subnet` and outside
  `compose_stacks_proxy_net_ip_range`; `WG_ADDRESS_V4` is inside `WG_SUBNET_V4`; neither is its subnet's
  network, first host (`.1` of a `/24`) or broadcast address.
- [ ] `compose_stacks_enabled` is **not** set in the home inventory (step 17 sets it).
- [ ] `backup_max_delete` keeps its default, `1000`.
- [ ] Check the inventory still holds. Each difference becomes a value, a PRD change, or a "not needed" you
  record.

  ```
  # old host (ssh <old user>@<old host>)
  docker ps -a --format '{{.Names}}' | sort                  # the 27 services of the old Compose file, no other
  ls -l /dev/serial/by-id/ ; lsusb                            # the Zigbee stick, no other device a service uses
  grep -oE '^[A-Z0-9_]+=' ~/docker-compose/.env | sort        # the keys only, never the values
  systemctl list-timers --all ; ls /etc/cron.d /etc/cron.daily ; crontab -l ; sudo crontab -l
  ```

## 2. Write down the router's port forwards

Rollback: nothing changed.

- [ ] **router admin page**: write down every port forward (external port, protocol, target address and port),
  and whether UPnP and NAT-PMP are on. Keep the list outside the repository. Expected: the WireGuard port (UDP)
  and 443 (TCP), both to the host; no port 80
  ([security model](../design/security-model.md#the-routers-port-forwards)).

## 3. Record the old host's volumes and files

Rollback: nothing changed.

- [ ] List the anonymous volumes and the container of each.

  ```
  # old host (ssh <old user>@<old host>)
  docker volume ls -q
  docker ps -a --filter volume=<name> --format '{{.Names}}'   # for each <name> the first command printed
  ```

- [ ] Copy out anything you want kept from each, before step 5. InfluxDB's (`/etc/influxdb2` in `influxdb`) is
  step 4's.
- [ ] Record wg-easy's files (step 12 compares) and the executable files (step 11 compares).

  ```
  # old host (ssh <old user>@<old host>)
  ls -la ~/config/wireguard
  find ~/config -type f -perm /111 | sort
  ```

- [ ] Put every path the `find` printed into `backup_restore_executables` (step 1), relative to `/srv/appdata`
  as step 10 maps it, in a commit merged before step 8.

## 4. Stop the old stacks and copy InfluxDB's volume to the NAS

Rollback: `cd ~/docker-compose && docker compose start`.

- [ ] Stop the old containers. `stop`, never `down`.

  ```
  # old host (ssh <old user>@<old host>)
  cd ~/docker-compose && docker compose stop
  ```

- [ ] Find InfluxDB's anonymous volume and its path.

  ```
  # old host (ssh <old user>@<old host>)
  docker inspect influxdb --format '{{range .Mounts}}{{if eq .Destination "/etc/influxdb2"}}{{.Name}}{{end}}{{end}}'
  sudo docker volume inspect --format '{{.Mountpoint}}' <influxdb volume>   # the name the first command printed
  sudo ls -la <volume path>                                                 # the path the second printed
  ```

- [ ] Copy it to a new folder **outside** the old backup folder, and compare: it prints `same`.

  ```
  # old host (ssh <old user>@<old host>)
  sudo mkdir <old host folder>/influxdb2-config-volume
  sudo cp -a <volume path>/. <old host folder>/influxdb2-config-volume/
  sudo diff -r <volume path> <old host folder>/influxdb2-config-volume && echo same
  ```

- [ ] If the volume is empty, write that down (step 11 then creates `influxdb2-config` empty).

## 5. The final backup

Rollback: `cd ~/docker-compose && docker compose start`.

- [ ] Run the old backup by hand and read its newest log: no error.

  ```
  # old host (ssh <old user>@<old host>)
  sudo /etc/cron.daily/rsync-nas
  ls -t <old backup folder>/*.log | head -1                     # the newest log
  tail -n 20 <the log it named>                                 # no error
  ```

- [ ] Check nothing is left to copy: it prints nothing.

  ```
  # old host (ssh <old user>@<old host>)
  sudo rsync -rn --no-links --size-only --itemize-changes --exclude '*.log' ~/config/ <old backup folder>/ | head
  ```

## 6. A snapshot or copy of the backup share, on the NAS

Rollback: `cd ~/docker-compose && docker compose start`.

- [ ] **NAS admin page**: snapshot the backup share (or, without snapshots, copy `<old host folder>` to another
  folder of the NAS). Keep it until every [unmapped folder](../design/ownership.md#unmapped-folders) is kept or
  dropped (A13).
- [ ] **NAS admin page**: check it holds the old backup folder's content and step 4's
  `influxdb2-config-volume`, and note its folder as `<snapshot>` (often `#snapshot`, `.snapshot` or
  `@snapshot` in the share, read-only).

## 7. Reinstall from the preseed

**This wipes the old disk.** Rollback from here: [Rollback after the wipe](#rollback-after-the-wipe).

- [ ] Follow [Install Debian on the host](install-debian.md), steps 1 to 9, including
  [step 7, the host key](install-debian.md#7-check-the-host-key) and
  [step 9, the age identity](install-debian.md#9-copy-the-age-identity). Stop before its step 10.

## 8. Bootstrap, then the host play only

- [ ] **GitHub**: the [trust boundary](../design/security-model.md#trust-boundary-and-its-preconditions)
  ([ADR 0010](../adr/0010-sync-the-host-with-ansible-pull-and-no-control-machine.md)): `main`'s ruleset
  requires a pull request with an approving review, `require_last_push_approval` and a code owner's review,
  blocks force-pushes and deletions, and lets no App, bot or agent account bypass it (your own bypass, if any,
  "for pull requests only", D17); `.github/CODEOWNERS` names you; Renovate does not automerge; the host tracks
  `main` or a full commit SHA, never a tag.
- [ ] Follow [Bootstrap a host](bootstrap-a-host.md), steps 1 to 3. Skip its step 4 (the copied identity is
  already a recipient). Instead of its step 5, run:

  ```
  # new host (ssh <admin>@<host>)
  sudo bash /root/bootstrap.sh --pull --host-only
  ```

- [ ] Check the host play only ran, and the marker exists.

  ```
  # new host (ssh <admin>@<host>)
  grep '^HOME_SERVER_PLAYBOOK=' /etc/home-server/pull.env    # HOME_SERVER_PLAYBOOK=playbooks/host.yml
  sudo test -e /etc/home-server/restore-pending && echo marker present
  command -v docker || echo 'no docker'                      # no docker
  getent passwd 2000 ; getent group 2000 2001                # the service account and the appdata group
  ```

## 9. Check the backup refuses

- [ ] Start a backup: it refuses at once, copying and stopping nothing.

  ```
  # new host (ssh <admin>@<host>)
  sudo systemctl start home-server-backup
  sudo journalctl -u home-server-backup -n 20    # "a restore is pending (/etc/home-server/restore-pending exists)"
  ```

- [ ] Leave the marker until step 17. A restore cut short: run it again to its end before going on
  ([ownership plan](../design/ownership.md#restore), step 5).

## 10. Copy the mapped paths into `restore-source`

The paths are the [appdata layout](../design/compose-stacks.md#appdata-layout)'s, less `fail2ban-run` and
`influxdb2-config` (step 11).

- [ ] Copy them from the snapshot (the first access mounts the share).

  ```
  # new host (ssh <admin>@<host>)
  sudo ls /mnt/nas/backup/<host folder>
  sudo mkdir /mnt/nas/backup/<host folder>/restore-source
  for p in traefik traefik-logs authelia fail2ban-lsio fail2ban-ui wireguard influxdb2 grafana speedtest \
    gluetun transmission sabnzbd sonarr sonarr-4k radarr radarr-4k lidarr chaptarr prowlarr bazarr/config \
    plex tautulli audiobookshelf notifiarr homeassistant esphome/config; do
    sudo rsync -a --no-devices --no-specials --relative <snapshot>/./"$p" /mnt/nas/backup/<host folder>/restore-source/
  done
  ```

- [ ] Check: the loop prints nothing (`traefik-logs` may be missing); the `ls` shows the top folders, and
  `config` alone in `bazarr` and in `esphome`.

  ```
  # new host (ssh <admin>@<host>)
  for p in traefik traefik-logs authelia fail2ban-lsio fail2ban-ui wireguard influxdb2 grafana speedtest \
    gluetun transmission sabnzbd sonarr sonarr-4k radarr radarr-4k lidarr chaptarr prowlarr bazarr/config \
    plex tautulli audiobookshelf notifiarr homeassistant esphome/config; do
    sudo test -d /mnt/nas/backup/<host folder>/restore-source/"$p" || echo "missing: $p"
  done
  sudo ls -A /mnt/nas/backup/<host folder>/restore-source /mnt/nas/backup/<host folder>/restore-source/bazarr \
    /mnt/nas/backup/<host folder>/restore-source/esphome
  ```

## 11. Restore with home-server-restore

- [ ] Restore. Never with `cp`, `rsync` or `chown -R` instead.

  ```
  # new host (ssh <admin>@<host>)
  sudo /usr/local/sbin/home-server-restore /mnt/nas/backup/<host folder>/restore-source
  ```

- [ ] Check the owners. Both `find`s print nothing (anything printed is a stop: fix the exception list or the
  source and restore again).

  ```
  # new host (ssh <admin>@<host>)
  sudo find /srv/appdata -user 1000 -o -group 1000      # prints nothing
  sudo find /srv/appdata -mindepth 1 -type d -perm -g+w # prints nothing
  sudo stat -c '%U:%G %a' /srv/appdata                  # root:appdata 750
  sudo stat -c '%u:%g %A %n' /srv/appdata/traefik /srv/appdata/fail2ban-ui /srv/appdata/fail2ban-lsio \
    /srv/appdata/homeassistant /srv/appdata/esphome/config /srv/appdata/grafana /srv/appdata/sonarr
  ```

  Expected: `0:0 drwx--S---` for `traefik` and `fail2ban-ui`; `911:2001 drwxr-s---` for `fail2ban-lsio`;
  `0:2001 drwxr-s---` for `homeassistant` and `esphome/config`; `472:2001 drwxr-s---` for `grafana`;
  `2000:2001 drwxr-s---` for `sonarr`.
- [ ] Check the modes. The first lists step 3's executables (as step 10 maps them) less the exceptions' paths;
  the second prints nothing (add to its `-prune` any other exception with `go=`).

  ```
  # new host (ssh <admin>@<host>)
  sudo find /srv/appdata -type f -perm /111 | sort
  sudo find /srv/appdata \( -path /srv/appdata/traefik -o -path /srv/appdata/fail2ban-ui \) -prune \
    -o -type f ! -perm -g+r -print
  ```

- [ ] Only for an executable the list missed: give it back, and add it to `backup_restore_executables`. Below an
  exception, chmod it by hand after every restore.

  ```
  # new host (ssh <admin>@<host>)
  sudo chmod u+x,g+x /srv/appdata/<path>
  ```

- [ ] Copy InfluxDB's configuration: modes first, the owner last (`-depth`), then check. The first `find`
  prints a path; the files show `2000:2001 -rw-r-----`; the last prints nothing. If step 4 recorded an empty
  volume, the folder stays empty: write that down.

  ```
  # new host (ssh <admin>@<host>)
  sudo ls -A /mnt/nas/backup/<host folder>/influxdb2-config-volume
  sudo mkdir -p /srv/appdata/influxdb2-config
  sudo rsync -a --no-devices --no-specials /mnt/nas/backup/<host folder>/influxdb2-config-volume/ /srv/appdata/influxdb2-config/
  sudo find -P /srv/appdata/influxdb2-config -type d -exec chmod 2750 {} +
  sudo find -P /srv/appdata/influxdb2-config -type f -exec chmod u=rw,g=r,o= {} +
  sudo find -P /srv/appdata/influxdb2-config -depth -exec chown -h 2000:2001 {} +
  sudo find /srv/appdata/influxdb2-config -mindepth 1 | head -n 3    # not empty: prints a path
  sudo stat -c '%u:%g %A' /srv/appdata/influxdb2-config               # 2000:2001 drwxr-s---
  sudo find /srv/appdata/influxdb2-config -type f -exec stat -c '%u:%g %A %n' {} +   # 2000:2001 -rw-r----- each
  sudo find /srv/appdata/influxdb2-config -type f ! -perm 0640        # prints nothing
  ```

## 12. Check wg-easy's database

- [ ] Not empty, the same files as step 3 listed, `wg-easy.db` among them. If not: **stop**, restore it from
  `<snapshot>/wireguard` (steps 10 and 11) first (#78).

  ```
  # new host (ssh <admin>@<host>)
  sudo ls -la /srv/appdata/wireguard
  ```

## 13. Remove Authelia's access policy from its restored configuration

- [ ] Delete `access_control:` and `regulation:` and everything under them; the `grep` prints only `status 1`.

  ```
  # new host (ssh <admin>@<host>)
  sudoedit /srv/appdata/authelia/configuration.yml
  sudo grep -nE '^[[:space:]]*(access_control|regulation):' /srv/appdata/authelia/configuration.yml ; echo "status $?"
  ```

## 14. Set Home Assistant's trusted proxy

- [ ] Make `http:` exactly this (that one address, never a subnet); if the file includes `http:` from another
  file, edit that one.

  ```
  # new host (ssh <admin>@<host>)
  sudoedit /srv/appdata/homeassistant/configuration.yaml
  sudo grep -n -A4 '^http:' /srv/appdata/homeassistant/configuration.yaml
  ```

  ```
  # new host: what the grep shows
  http:
    use_x_forwarded_for: true
    trusted_proxies:
      - <TRAEFIK_PROXY_NET_ADDRESS>
  ```

## 15. Create the new backup destination

- [ ] Create `<backup_destination>` and the log folder (`backup_log_dir`, default `<host folder>/logs`). The last
  line prints `/mnt/nas/backup cifs`, never `autofs`.

  ```
  # new host (ssh <admin>@<host>)
  sudo ls /mnt/nas/backup/<host folder>
  sudo mkdir <backup_destination>
  sudo test -d <backup_destination> && echo exists
  sudo mkdir -p /mnt/nas/backup/<host folder>/logs
  sudo findmnt -n -f -d backward -o TARGET,FSTYPE -T <backup_destination>   # /mnt/nas/backup cifs
  ```

- [ ] Only if you kept the old folder as `backup_destination` instead: confirm step 6's snapshot holds the
  unmapped folders, raise `backup_max_delete` for one run (a commit of your own), check the next backup's log,
  and set it back to `1000`.

## 16. Check the shared networks

- [ ] Normally there is nothing to do: Docker is not installed yet. Only if a `proxy-net` or `media-net`
  exists without its values (a full run started earlier, then rolled back): take down its stacks and remove
  it.

  | Network | Its values | Stacks on it |
  |---|---|---|
  | `proxy-net` | `compose_stacks_proxy_net_subnet`, `compose_stacks_proxy_net_ip_range` | `proxy`, `monitoring` |
  | `media-net` | `compose_stacks_media_net_subnet` | `proxy` (Traefik), `media` |

  For `proxy-net` (for `media-net`, its name and the `proxy` and `media` stacks):

  ```
  # new host (ssh <admin>@<host>)
  sudo docker network inspect proxy-net --format '{{range .IPAM.Config}}{{.Subnet}} {{.IPRange}} {{end}}'
  # only if it exists and does not show its values from the table:
  cd /opt/home-server/stacks/proxy && sudo docker compose down
  cd /opt/home-server/stacks/monitoring && sudo docker compose down
  sudo docker network inspect proxy-net --format '{{range .Containers}}{{.Name}} {{end}}'   # nothing left
  sudo docker network rm proxy-net
  ```

## 17. The full run

- [ ] In a PR of your own, set the stacks in `inventories/home/host_vars/homeserver/main.yml`, in this order,
  and merge it once its checks pass. If `pull.env` pins `HOME_SERVER_REF`, pin that merge commit (or a later
  one you checked).

  ```
  # Mac: inventories/home/host_vars/homeserver/main.yml in <clone>
  compose_stacks_enabled: [proxy, monitoring, media, home_automation]
  ```

- [ ] Switch to the whole playbook (set the line, never delete it), remove the marker, start the full run. It
  ends without a failed task (the first is long: every image is pulled).

  ```
  # new host (ssh <admin>@<host>)
  sudo sed -i 's|^HOME_SERVER_PLAYBOOK=.*|HOME_SERVER_PLAYBOOK=playbooks/site.yml|' /etc/home-server/pull.env
  grep '^HOME_SERVER_PLAYBOOK=' /etc/home-server/pull.env   # HOME_SERVER_PLAYBOOK=playbooks/site.yml
  sudo rm /etc/home-server/restore-pending
  sudo touch /root/cut-over-full-run                         # a timestamp for step 19's write check
  sudo systemctl start home-server-pull-full
  sudo journalctl -u home-server-pull-full -n 100
  ```

- [ ] The next full run reports no change.

  ```
  # new host (ssh <admin>@<host>)
  sudo systemctl start home-server-pull-full
  sudo journalctl -u home-server-pull-full -n 100
  ```

- [ ] Once every check of steps 18 and 19 passes, remove the restore source (the snapshot stays).

  ```
  # new host (ssh <admin>@<host>)
  sudo rm -r /mnt/nas/backup/<host folder>/restore-source
  ```

## 18. Check the host

- [ ] fail2ban's folder, after the first full run: `911:2001 drwxr-s---`. Anything else: fix the service's
  `PUID`/`PGID` or the [exception](../design/ownership.md#ownership-exceptions).

  ```
  # new host (ssh <admin>@<host>)
  sudo stat -c '%u:%g %A' /srv/appdata/fail2ban-lsio
  ```

- [ ] **router admin page**: exactly two forwards, the WireGuard port (UDP) and 443 (TCP), both to the host
  (step 2's list, the [security model's](../design/security-model.md#the-routers-port-forwards)); remove any
  other, port 80 included; UPnP and NAT-PMP off. Rollback: put back step 2's list.
- [ ] IPv6 on the uplink, each command alone: the first prints only `status 0`; the second
  `net.ipv6.conf.<uplink>.accept_ra = 0` and `status 0`. A non-zero status is a failure, never a pass.
  **A global address is a stop**: remove it, or confirm in the router that it drops unsolicited inbound IPv6
  to the host.

  ```
  # new host (ssh <admin>@<host>)
  ip -6 addr show dev <uplink> scope global ; echo "status $?"
  ```

  ```
  # new host (ssh <admin>@<host>)
  sysctl net.ipv6.conf.<uplink>.accept_ra ; echo "status $?"
  ```

- [ ] Docker's networks: `media-net` and `proxy-net` show their pinned subnets, `proxy-net` its range; no two
  overlap; none but the proxy stack's `wg` overlaps `HOME_SUBNETS` or the WireGuard subnet. A clash: find what
  created that network.

  ```
  # new host (ssh <admin>@<host>)
  sudo cat /etc/docker/daemon.json
  sudo docker network ls -q | xargs sudo docker network inspect --format '{{.Name}} {{range .IPAM.Config}}{{.Subnet}} {{.IPRange}} {{end}}'
  ```

- [ ] A backup: it writes into `<backup_destination>`; the old backup folder is still there beside it.

  ```
  # new host (ssh <admin>@<host>)
  sudo systemctl start home-server-backup
  sudo journalctl -u home-server-backup -n 30
  sudo ls /mnt/nas/backup/<host folder>
  sudo ls /mnt/nas/backup/<host folder>/logs | tail -n 1
  ```

## 19. Check every service

Names under `<home domain>` answer at home and over the VPN only, on plain HTTP: check each from both. The
commands run on the new host (`ssh <admin>@<host>`).

Proxy stack:

- [ ] `web` (Traefik): `https://<WG_UI_HOST>` shows a valid certificate.
  `sudo docker inspect web --format '{{.HostConfig.CapDrop}} {{.HostConfig.CapAdd}}'` shows
  `[ALL] [NET_BIND_SERVICE]`. After a request, `sudo ls -l /srv/appdata/traefik-logs/access.log` shows today.
  `sudo stat -c '%U %a' /srv/appdata/traefik/acme.json` shows `root 600` (its time may be old), and
  `sudo docker logs web 2>&1 | grep -i acme` shows no write error. A home-only name answers at home and over
  the VPN, and its access log shows a VPN client's WireGuard address, not a Docker bridge address (#11).
- [ ] `authelia`: `https://<WG_UI_HOST>` asks for the login and the second factor;
  `sudo docker exec authelia authelia config validate` passes (#11); `configuration.yml` still holds no
  `access_control` or `regulation` (step 13).
- [ ] `fail2ban`: `sudo docker exec fail2ban fail2ban-client status` lists the three jails;
  `sudo docker exec fail2ban fail2ban-client set <jail> banip 192.0.2.1` with a test address you control (here
  `192.0.2.1`): banned, it gets no answer on 443; then `unbanip` (#11).
- [ ] `fail2ban-ui`: through `ssh -L 8095:127.0.0.1:8095 <admin>@<host>` (Mac), `http://127.0.0.1:8095` shows
  the jails; `fail2ban.<home domain>` finds no router.
- [ ] `wg-easy`: a client connects with its existing peer (no setup wizard); the UI answers at
  `https://<WG_UI_HOST>` behind Authelia;
  `sudo docker network inspect wg-net --format '{{range .Containers}}{{.Name}} {{end}}'` lists only `web` and
  `wg-easy`.

Monitoring stack:

- [ ] `influxdb`: `http://influxdb.<home domain>` logs in, the old buckets are there;
  `sudo ls -A /srv/appdata/influxdb2-config` matches step 11.
- [ ] `telegraf`: `sudo docker logs telegraf --since 10m` shows no write error; Grafana shows new host metrics.
- [ ] `grafana`: `http://grafana.<home domain>` logs in; the InfluxDB datasource's "Save & test" is green;
  `sudo stat -c '%U:%G %a' /opt/home-server/stacks/monitoring/secrets/grafana_influxdb_token` shows
  `root:root 440`; `sudo docker exec grafana sh -c 'test -r /run/secrets/grafana_influxdb_token && echo readable'`
  prints `readable`; the full run's success-stamp panel and its alert show a recent run.
- [ ] `speedtest-tracker`: `http://speedtest.<home domain>` logs in; a test started by hand completes and is
  stored.

Media stack:

- [ ] `gluetun`: `sudo docker logs gluetun --since 10m` shows the VPN connected and the VPN's public IP; from a
  device at home none of 8888, 8388, 9091, 51413, 8090 answers on `<host address>`.
- [ ] `transmission`: `http://transmission.<home domain>` logs in; a torrent's traffic leaves through gluetun.
- [ ] `sabnzbd`: `http://sabnzbd.<home domain>` opens without a "hostname verification" or proxy warning; a
  test download completes.
- [ ] `sonarr`, `sonarr-4k`, `radarr`, `radarr-4k`: each opens on its name (`sonarr`, `sonarr4k`, `radarr`,
  `radarr4k`) and sees its library; Settings → Download Clients → Transmission (host `gluetun`, port 9091) →
  Test is green. If not: `FIREWALL_INPUT_PORTS=9091` on gluetun in a PR
  ([#13](../../prds/13-media-stack.md#decisions-and-open-questions)), never a published port.
- [ ] `lidarr`, `chaptarr`: each opens on its name, sees its library; its download clients' Test is green.
- [ ] `prowlarr`: `http://prowlarr.<home domain>` opens; its indexers' Test is green; its apps' sync reaches the
  \*arr services.
- [ ] `flaresolverr`: Prowlarr's FlareSolverr proxy Test is green.
- [ ] `bazarr`: `http://bazarr.<home domain>` opens and sees the series and films.
- [ ] `plex`: at home and over the VPN a Plex app plays from its libraries; from outside without the VPN it
  plays through Plex Relay, no port forwarded.
- [ ] `tautulli`: `http://tautulli.<home domain>` shows Plex's activity.
- [ ] `audiobookshelf`: `http://audiobookshelf.<home domain>` logs in and plays a book.
- [ ] `notifiarr`: at `http://notifiarr.<home domain>` the real UI password logs in, and the literal
  `filepath:/run/secrets/notifiarr_ui_password` as password is refused (#13); notifiarr.com shows connected.

Home automation stack:

- [ ] `homeassistant`: `http://ha.<home domain>` loads, with no log line "A request from a reverse proxy was
  received from ..., but your HTTP integration is not set-up for reverse proxies";
  `sudo docker logs homeassistant 2>&1 | grep -i forwarded` names no proxy address but
  `<TRAEFIK_PROXY_NET_ADDRESS>`; the Zigbee devices answer; from outside without the VPN, Nabu Casa reaches it.
- [ ] `esphome`: `http://esphome.<home domain>` and `http://<host address>:6052` both ask for the login
  (`ESPHOME_USERNAME` and its password, #81).

Then:

- [ ] After a day, every service wrote to its appdata. The command names each folder written since step 17:
  every [appdata layout](../design/compose-stacks.md#appdata-layout) row but `fail2ban-run`, once its service
  has worked (`traefik-logs` through `access.log`). `influxdb2-config` and `traefik` may be missing on a
  healthy host. Any other missing row: check its service (`docker logs`).

  ```
  # new host (ssh <admin>@<host>)
  sudo find /srv/appdata -mindepth 2 -type f -newer /root/cut-over-full-run | cut -d/ -f4 | sort -u
  ```

- [ ] From outside (a phone on mobile data, VPN off): only wg-easy answers (its WireGuard port, and its UI at
  `https://<WG_UI_HOST>` behind Authelia); a home-only name on 443 finds no router; Home Assistant answers
  through Nabu Casa, Plex through Plex Relay.

## 20. A week later: turn the Traefik dashboard off

- [ ] Once step 19 still passes, set `TRAEFIK_DASHBOARD` to `"false"` in `compose_stacks_env.proxy`, in a PR of
  your own.
- [ ] After the next run: the first prints `TRAEFIK_DASHBOARD=false`; the second `404`, at home and over the
  VPN.

  ```
  # new host (ssh <admin>@<host>)
  sudo grep '^TRAEFIK_DASHBOARD=' /opt/home-server/stacks/proxy/.env
  curl -s -o /dev/null -w '%{http_code}\n' http://traefik.<home domain>/dashboard/
  ```

## 21. Rotate the old credentials and archive the old repository

- [ ] In your password manager (never in the repository), rotate and tick each; each new value reaches the
  host as [Add a secret](add-a-secret.md) says:
  - [ ] The DuckDNS token (`DUCKDNS_TOKEN`).
  - [ ] `WG_PASSWORD` from the live `.env` (A16), and wg-easy's own login.
  - [ ] The VPN provider's WireGuard key and token (`NORDVPN_TOKEN`, now `wireguard_private_key`).
  - [ ] InfluxDB's password and tokens (`INFLUXDB_USER_PASSWORD`, `TELEGRAF_INFLUXDB_TOKEN`,
    `HA_INFLUXDB_TOKEN`, Grafana's datasource token) and the unused `TELEGRAF_DB_PASSWORD`.
  - [ ] InfluxDB's operator (all-access) token in `influx-configs`: the next checkboxes.
  - [ ] `TRANSMISSION_PASSWORD`, `SPEEDTEST_MAIL_PASSWORD`, `SPEEDTEST_APP_KEY`, Notifiarr's API key and UI
    password.
  - [ ] The NAS account of the old `.smbcredentials`, and the SSH key the old backup used for the NAS.
  - [ ] Authelia's secrets in its restored configuration, and the old host's user passwords and SSH keys.

  (`PIHOLE_PASSWORD` was a dummy value: not on the list.)
- [ ] InfluxDB operator token: does `influx-configs` exist? If it prints `present`, go to the next checkbox.

  ```
  # new host (ssh <admin>@<host>)
  sudo test -s /srv/appdata/influxdb2-config/influx-configs && echo present
  ```

  Nothing printed, and the old operator token is recorded: create a config with it (`read -rs` shows
  nothing; paste the token, then Enter), then use `default` as `<config name>` below.

  ```
  # new host (ssh <admin>@<host>)
  read -rs old
  printf '%s\n' "$old" | sudo docker exec -i influxdb sh -c 'read -r t && influx config create --active --config-name default --host-url http://localhost:8086 --token "$t" > /dev/null' && echo created
  unset old
  ```

  Nothing printed, and the old token is recorded nowhere: in InfluxDB's UI, as its admin user, create the new
  operator token; put it in a config with the same three lines (paste the new token); delete the old token in
  the UI (or with the next block's `auth list` and `auth delete` lines). Of the next block, run only those
  lines and its last two checks.
- [ ] Rotate the operator token, in this order. The first line prints the config name (`<config name>`, without
  brackets). Note the new token's id from the second `python3`. In the `auth list` output, `<old token id>` is
  the other `operator` row: never the id you noted, never Telegraf's, Home Assistant's or Grafana's. If
  `auth create` asks for an organisation, add `--org home` (or the restored data's). The last `auth list` does
  not show the old id; the last `find` prints nothing (if it prints `influx-configs`, run step 11's `chown` and
  `chmod` `find`s on `influxdb2-config` again, then this `find`).

  ```
  # new host (ssh <admin>@<host>)
  sudo grep '^\[' /srv/appdata/influxdb2-config/influx-configs    # the config names, [default] or another; no token
  new=$(sudo docker exec influxdb influx auth create --operator --description 'operator, rotated at the cut-over' --json)
  printf '%s' "$new" | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])'    # the new token's id: note it
  printf '%s' "$new" | python3 -c 'import json,sys; print(json.load(sys.stdin)["token"])' \
    | sudo docker exec -i influxdb sh -c 'read -r t && influx config set --active --config-name <config name> --token "$t" > /dev/null' \
    && echo set
  unset new
  sudo docker exec influxdb influx auth list --json | python3 -c 'import json,sys
  for a in json.load(sys.stdin):
      print(a["id"], a.get("status"), a.get("description"),
            "operator" if all(not p["resource"].get("orgID") for p in a.get("permissions", [])) else "")'
  sudo docker exec influxdb influx auth delete --id <old token id> > /dev/null && echo deleted
  sudo docker exec influxdb influx auth list --json | python3 -c 'import json,sys; print([a["id"] for a in json.load(sys.stdin)])'
  sudo find /srv/appdata/influxdb2-config -type f ! -perm 0640        # prints nothing
  ```

- [ ] Once you no longer mean to roll back, remove step 4's copy (it holds the old operator token).

  ```
  # new host (ssh <admin>@<host>)
  sudo rm -r /mnt/nas/backup/<host folder>/influxdb2-config-volume
  ```

- [ ] **GitHub**: give `timothymamo/nuc-dietpi-install` a README that points here, then archive it (Settings →
  Archive this repository).

## Rollback after the wipe

From step 7 on. Nothing of the new host's is needed: the snapshot, the old backup folder and step 4's copy stay
on the NAS.

- [ ] **router admin page**: put back step 2's forwards, if you changed them.
- [ ] Reinstall DietPi and run the old scripts as the old README says (`root-install-script.sh`, which copies
  the config data back from the NAS, then `user-install-script.sh`), from the old backup folder as it was after
  step 5, or step 6's snapshot if anything has written to it since.
- [ ] Copy step 4's `influxdb2-config-volume` into InfluxDB's new anonymous volume.

  ```
  # old host (ssh <old user>@<old host>)
  cd ~/docker-compose && docker compose stop influxdb
  docker inspect influxdb --format '{{range .Mounts}}{{if eq .Destination "/etc/influxdb2"}}{{.Name}}{{end}}{{end}}'
  sudo docker volume inspect --format '{{.Mountpoint}}' <influxdb volume>
  sudo cp -a <old host folder>/influxdb2-config-volume/. <volume path>/
  cd ~/docker-compose && docker compose start influxdb
  ```
