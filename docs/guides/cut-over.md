# Cut over from the old setup

How the maintainer moves the host from the old setup (`timothymamo/nuc-dietpi-install`) to this repository,
once: the old host's last backup, a reinstall from the preseed, a restore of the services' data, and the checks
that every service came back. It is [PRD #16](../../prds/16-cut-over-and-decommission.md)'s runbook, and builds
on [Install Debian on the host](install-debian.md) and [Bootstrap a host](bootstrap-a-host.md). Only the
maintainer does this, on the host, the NAS and the router; no agent runs any of it.

Every value below is a placeholder: type the real value where `<...>` stands, never a shell variable, which
would be empty on the host. Values that are not real data are written out (`2000`, `2001`, `911`).

## Before you start

- **A maintenance window.** The services are down from the final backup (step 5) until the full run after
  the restore (step 17). Plan for the reinstall, the restore of the whole appdata from the NAS, and the
  first pull of every image.
- **The order is the safety.** The host play runs first, the restore second, the services play last, so no
  stack starts on an empty folder (wg-easy would open its setup wizard, InfluxDB would initialise a new
  database). The restore marker, `/etc/home-server/restore-pending`, keeps the backup from running at all in
  between: a backup during a part-done restore would `rsync --delete` from the NAS every file not yet
  restored. It stays until step 17.
- **Rollback.** Until step 7 wipes the old disk, every step has its own rollback (below each step): the old
  setup still runs or can start again. From step 7 on, the rollback is the old setup reinstalled from the last
  NAS copy ([Rollback after the wipe](#rollback-after-the-wipe)).
- **What you need:** the mini-PC inventory (read-only, never committed), your clone of this repository with
  `sops` and your age identity ([Add a secret](add-a-secret.md#your-own-machine)), the router's admin page, the
  NAS's admin page (snapshots), the USB stick and the host's console.

The paths used below:

| Placeholder | What it is |
|---|---|
| `<old user>` | The old host's user, whose home holds `config/` and `docker-compose/` |
| `<old backup folder>` | The folder the old host's `/etc/cron.daily/rsync-nas` copies `config/` into (its `DEST`), as the old host mounts it |
| `<old host folder>` | This host's folder in the backup share, as the old host mounts it (the old backup folder's parent) |
| `<host folder>` | The same folder as the new host sees it: `/mnt/nas/backup/<host folder>` |
| `<snapshot>` | The NAS snapshot's (or copy's) folder holding the old backup folder's content (`traefik`, `authelia`, ...), as the new host sees it |
| `<restore source>` | A new folder, `/mnt/nas/backup/<host folder>/restore-source`: the copy of `<snapshot>` holding only the mapped paths (step 10) |
| `<backup_destination>` | The value of `backup_destination`: a new folder for the new host inside `/mnt/nas/backup/<host folder>` (step 1) |
| `<uplink>` | The value of `packages_uplink_interface`: the host's network interface (`ip -br link` names it) |
| `<home domain>` | `HOME_DOMAIN`, the home-only names' suffix |

## 1. Turn the mini-PC inventory into values

Before anything else, while the old setup still runs. Every value goes into the repository in a commit of your
own, through a PR you merge once its checks pass ([Add a secret](add-a-secret.md)): real data encrypted in
`inventories/home/host_vars/homeserver/secrets.sops.yaml`, the rest in plain text in
`inventories/home/host_vars/homeserver/main.yml`. Resolved by the
[ownership plan](../design/ownership.md#resolved-against-the-mini-pc-inventory):

| Variable | Value | Where |
|---|---|---|
| `users_service_uid`, `users_service_gid` | `2000`, `2000` (A17) | `main.yml`, written out even though they equal the `users` role's defaults, so a later change of a default never moves the host's ids |
| `users_appdata_gid` | `2001` (A17) | `main.yml`, as above |
| `backup_restore_ownership_exceptions` | The [plan's list](../design/ownership.md#ownership-exceptions): `traefik` and `fail2ban-ui` (`0`, `0`, `u=rwX,go=`), `fail2ban-lsio` (`911`, `2001`, `u=rwX,g=rX,o=`), `homeassistant` and `esphome/config` (`0`, `2001`, `u=rwX,g=rX,o=`), `grafana` (`472`, `2001`, `u=rwX,g=rX,o=`); the shape is `inventories/example/`'s | `main.yml` (not real data) |
| `backup_restore_executables` | The old host's executable files, which step 3 lists: each path relative to `/srv/appdata`, as step 10 maps it (the [restore](../design/ownership.md#restore) gives each `u+x,g+x`); the shape is `inventories/example/`'s | `main.yml` (not real data), merged before step 8 |
| `HA_SERIAL_DEVICE` (`compose_stacks_env.home_automation`) | The Zigbee stick's `/dev/serial/by-id/` link (`ls -l /dev/serial/by-id/` on the old host) | Encrypted |
| `MEDIA_ROOT` (`compose_stacks_env.media`) | The media folder inside the data share: `/mnt/nas/data/<folder>`, the folder the old host mounts as its `nas/data` | Encrypted |
| `backup_destination` | A **new** folder for the new host inside `/mnt/nas/backup/<host folder>`, never the old backup folder, which keeps the [unmapped folders](../design/ownership.md#unmapped-folders) | Encrypted |
| `compose_stacks_proxy_net_ip_range` | The part of `compose_stacks_proxy_net_subnet` Docker hands out to the containers without a fixed address, leaving `TRAEFIK_PROXY_NET_ADDRESS` out: for a `/24` with Traefik near its top, the lower `/25` (`inventories/example/` has `198.18.0.0/25` in `198.18.0.0/24`, Traefik at `198.18.0.254`) | Encrypted, beside the subnet |

Check too, in your clone:

- `TRAEFIK_DASHBOARD` is `"true"` in `compose_stacks_env.proxy` (on during the migration, A3; step 20 turns it
  off).
- Every stack's values are in the encrypted file: compare your inventory's keys with `inventories/example/`'s,
  key by key, for each stack under `compose_stacks_env` and `compose_stacks_secret_files`. The `compose_stacks`
  role refuses, before it writes anything, every variable an enabled stack's Compose file reads that neither
  the stack's `compose_stacks_env` nor the role itself sets (`PUID`, `PGID`, `APPDATA`, `DOCKER_GID`), naming
  the stack and the key, so a missing `compose_stacks_env` key stops the run instead of reaching Compose as
  empty: compare all the same, so the run does not stop on a key at the cut-over.
- The pinned subnets and fixed addresses lie where the `compose_stacks` role requires (it refuses anything
  else before it changes anything, naming the variable, never the value):
  - `compose_stacks_media_net_subnet`, `compose_stacks_proxy_net_subnet` and the proxy stack's
    `WG_SUBNET_V4` lie **outside `172.16.0.0/12`**, Docker's address pool (the docker role's
    `default-address-pools`). If yours are in it, move them out now, to a private range your home network
    does not use (for example a `/24` of `10.0.0.0/8` or `192.168.0.0/16` the router hands out nowhere), and
    change every value that names them: `TRAEFIK_PROXY_NET_ADDRESS`, `compose_stacks_proxy_net_ip_range`,
    `WG_ADDRESS_V4` and the `HOME_SUBNETS` entry for the WireGuard subnet.
  - None of the three overlaps another, and neither shared network's subnet overlaps an entry of
    `HOME_SUBNETS` (the WireGuard subnet is one by design).
  - `TRAEFIK_PROXY_NET_ADDRESS` lies inside `compose_stacks_proxy_net_subnet` and outside
    `compose_stacks_proxy_net_ip_range`, and `WG_ADDRESS_V4` inside `WG_SUBNET_V4`; neither is its subnet's
    network address, first host address (Docker's gateway, `.1` of a `/24`) or broadcast address.
- `compose_stacks_enabled` is **not** set yet in the home inventory (the role's default, `[]`): step 17 sets it.
- `backup_max_delete` keeps the role's default, `1000`.

**Check that the inventory still holds.** The inventory was taken once; on the old host, compare what runs now
with it. Each difference becomes a value, a PRD change, or a "not needed" you record:

```
docker ps -a --format '{{.Names}}' | sort                  # the 27 services of the old Compose file, no other
ls -l /dev/serial/by-id/ ; lsusb                            # the Zigbee stick, no other device a service uses
grep -oE '^[A-Z0-9_]+=' ~/docker-compose/.env | sort        # the keys only, never the values
systemctl list-timers --all ; ls /etc/cron.d /etc/cron.daily ; crontab -l ; sudo crontab -l
```

Rollback: nothing on the host has changed; revert your commits if you change your mind.

## 2. Write down the router's port forwards

On the router's admin page, write down every port forward (external port, protocol, target address and port),
and whether UPnP and NAT-PMP are on. Today the list is exactly the
[security model's two](../design/security-model.md#the-routers-port-forwards): the WireGuard port (UDP) and 443
(TCP), both to the host; port 80 is not forwarded. Keep the list outside the repository (it holds real data);
step 18 checks the forwards against it.

Rollback: nothing changed.

## 3. The old host's anonymous volumes

Paths an image declares as a volume that the old Compose file does not bind-mount live in anonymous Docker
volumes: they are not in the appdata backup, and the reinstall removes them. List each with the container that
uses it, on the old host:

```
docker volume ls -q
docker ps -a --filter volume=<name> --format '{{.Names}}'   # for each <name> the first command printed
```

Copy out anything you want kept from each before step 5. One is known: InfluxDB's configuration folder,
`/etc/influxdb2` in the `influxdb` container ([#12](../../prds/12-monitoring-stack.md#decisions-and-open-questions)),
which the new host mounts from `/srv/appdata/influxdb2-config`; step 4 copies it.

Also record, for later checks, what the old host's appdata holds where a check below needs it:

```
ls -la ~/config/wireguard                       # wg-easy's database: step 12 compares
find ~/config -type f -perm /111 | sort         # executable files: backup_restore_executables, step 11 compares
```

The old backup keeps no execute bit (the share's `file_mode`) and holds no `.home-server-executables`, the
list the new backup writes for later restores, so the first restore takes its executables from
`backup_restore_executables` alone: put every path the `find` printed in it (step 1's table), relative to
`/srv/appdata` as step 10 maps it, in a commit merged before step 8, whose host play writes it to
`/etc/home-server/restore-executables`.

Rollback: nothing changed.

## 4. Stop the old stacks and copy InfluxDB's volume to the NAS

The maintenance window starts. Stop, never remove, the old containers, so their anonymous volumes stay and
`start` brings them back:

```
cd ~/docker-compose && docker compose stop
```

Find InfluxDB's anonymous volume (the one mounted on `/etc/influxdb2`) and where Docker keeps it:

```
docker inspect influxdb --format '{{range .Mounts}}{{if eq .Destination "/etc/influxdb2"}}{{.Name}}{{end}}{{end}}'
sudo docker volume inspect --format '{{.Mountpoint}}' <influxdb volume>   # the name the first command printed
sudo ls -la <volume path>                                                 # the path the second printed
```

Copy its content to the NAS, into a new folder **outside** the old backup folder (the old backup's
`rsync --delete` would remove it from inside), and compare:

```
sudo mkdir <old host folder>/influxdb2-config-volume
sudo cp -a <volume path>/. <old host folder>/influxdb2-config-volume/
sudo diff -r <volume path> <old host folder>/influxdb2-config-volume && echo same
```

If the volume is empty, write that down: step 11 then creates `influxdb2-config` empty.

Rollback: `cd ~/docker-compose && docker compose start`.

## 5. The final backup

Run the old host's backup by hand, with the services stopped, and read its log:

```
sudo /etc/cron.daily/rsync-nas
ls -t <old backup folder>/*.log | head -1                     # the newest log
tail -n 20 <the log it named>                                 # no error
sudo rsync -rn --no-links --size-only --itemize-changes --exclude '*.log' ~/config/ <old backup folder>/ | head
```

The last command lists what would still be copied: it prints nothing once the backup is complete.

Rollback: `cd ~/docker-compose && docker compose start`.

## 6. A snapshot or copy of the backup share, on the NAS

On the NAS, take a snapshot of the backup share (or, without snapshots, a copy of `<old host folder>` to
another folder of the NAS). The restore reads from it, never from the folder the backup writes to, and the
[unmapped folders](../design/ownership.md#unmapped-folders) stay in it until each is kept or dropped (A13): keep
it until then. Check that it holds the old backup folder's content and the `influxdb2-config-volume` folder of
step 4, and note how the share shows it (`<snapshot>`): many NAS show snapshots read-only in a folder of the
share (`#snapshot`, `.snapshot`, `@snapshot`).

Rollback: `cd ~/docker-compose && docker compose start`.

## 7. Reinstall from the preseed

**This wipes the old disk.** From here, the rollback is [Rollback after the wipe](#rollback-after-the-wipe).

Follow [Install Debian on the host](install-debian.md): the preseed's values, the USB stick, the install, the
host's SSH key fingerprint checked on its console before the first `ssh`
([install guide](install-debian.md#check-the-host-key-before-the-first-connection)), the installer's logs, and
the age identity, which already exists, streamed once over `ssh` into the host's memory and installed as
`/etc/home-server/age.key` ([install guide](install-debian.md#copy-the-age-identity)).

## 8. Bootstrap, then the host play only

**First, the trust boundary.** Before the first `bootstrap.sh --pull`, check on GitHub the preconditions of
[ADR 0010](../adr/0010-sync-the-host-with-ansible-pull-and-no-control-machine.md), as the design's
[trust boundary](../design/security-model.md#trust-boundary-and-its-preconditions) lists them: `main`'s
ruleset requires a pull request with an approving review, `require_last_push_approval` and a code owner's
review, blocks force-pushes and deletions, and lets no App, bot or agent account bypass it (your own bypass, if
any, is "for pull requests only", D17); `.github/CODEOWNERS` names you; Renovate does not automerge; the host
tracks `main` or a full commit SHA, never a tag.

Then follow [Bootstrap a host](bootstrap-a-host.md#steps), steps 1 to 5 (the copied age identity is already a
recipient: step 6 needs nothing), and run the host play only:

```
sudo bash /root/bootstrap.sh --pull --host-only
```

It writes `HOME_SERVER_PLAYBOOK=playbooks/host.yml` into `/etc/home-server/pull.env` and creates
`/etc/home-server/restore-pending`: this run and every timer run until step 17 configure the host (users, SSH,
packages, mounts, backup) and install no Docker and start no stack. Check:

```
grep '^HOME_SERVER_PLAYBOOK=' /etc/home-server/pull.env    # HOME_SERVER_PLAYBOOK=playbooks/host.yml
sudo test -e /etc/home-server/restore-pending && echo marker present
command -v docker || echo 'no docker'                      # no docker
getent passwd 2000 ; getent group 2000 2001                # the service account and the appdata group
```

## 9. The backup refuses while the marker exists

Start the backup by hand: it must refuse at once, copying nothing and stopping nothing.

```
sudo systemctl start home-server-backup
sudo journalctl -u home-server-backup -n 20    # "a restore is pending (/etc/home-server/restore-pending exists)"
```

The marker stays in place until step 17, whatever else happens. If a restore is cut short, run it again, to its
end, before you go on ([ownership plan](../design/ownership.md#restore), step 5).

## 10. A copy of the snapshot that holds only the mapped paths

`home-server-restore` copies its whole source, so give it a source that holds the
[restore mapping](../../prds/16-cut-over-and-decommission.md#restore-mapping)'s paths and nothing else. The
unmapped folders stay in the snapshot. On the new host, as root (the backup share is root's alone; the first
access mounts it):

```
sudo ls /mnt/nas/backup/<host folder>
sudo mkdir /mnt/nas/backup/<host folder>/restore-source
for p in traefik traefik-logs authelia fail2ban-lsio fail2ban-ui wireguard influxdb2 grafana speedtest \
  gluetun transmission sabnzbd sonarr sonarr-4k radarr radarr-4k lidarr chaptarr prowlarr bazarr/config \
  plex tautulli audiobookshelf notifiarr homeassistant esphome/config; do
  sudo rsync -a --no-devices --no-specials --relative <snapshot>/./"$p" /mnt/nas/backup/<host folder>/restore-source/
done
```

The loop is the restore table below, one row each (`fail2ban-run` is not restored, and `influxdb2-config` comes
from step 4's folder in step 11). Check that the copy holds each path and nothing else:

```
for p in traefik traefik-logs authelia fail2ban-lsio fail2ban-ui wireguard influxdb2 grafana speedtest \
  gluetun transmission sabnzbd sonarr sonarr-4k radarr radarr-4k lidarr chaptarr prowlarr bazarr/config \
  plex tautulli audiobookshelf notifiarr homeassistant esphome/config; do
  sudo test -d /mnt/nas/backup/<host folder>/restore-source/"$p" || echo "missing: $p"
done
sudo ls -A /mnt/nas/backup/<host folder>/restore-source /mnt/nas/backup/<host folder>/restore-source/bazarr \
  /mnt/nas/backup/<host folder>/restore-source/esphome
```

The first prints nothing (`traefik-logs` may be missing: logs only); the second lists the table's top folders,
`config` alone in `bazarr` and in `esphome`.

### The restore table

One row per volume source of the old Compose file; every `${APPDATA}/<path>` the stacks mount is one of them
(the [appdata layout](../design/compose-stacks.md#appdata-layout) is the same table with the services).

| Old volume source (`config/...`) | Restored to | Note |
|---|---|---|
| `traefik` | `/srv/appdata/traefik` | Traefik's config, dynamic config and `acme.json` |
| `traefik-logs` | `/srv/appdata/traefik-logs` | Optional: logs only |
| `authelia` | `/srv/appdata/authelia` | Step 13 removes two keys from its `configuration.yml` |
| `fail2ban-lsio` | `/srv/appdata/fail2ban-lsio` | Its `fail2ban/` subfolder is also fail2ban-ui's `/etc/fail2ban` |
| `fail2ban-ui` | `/srv/appdata/fail2ban-ui` | |
| `fail2ban-run` | not restored | Runtime socket folder; a named volume now |
| `wireguard` | `/srv/appdata/wireguard` | wg-easy's peers and database: step 12 checks it |
| `influxdb2` | `/srv/appdata/influxdb2` | The `influxdb` service's data |
| none: the old host's anonymous volume for `/etc/influxdb2` | `/srv/appdata/influxdb2-config` | Not in the NAS copy: step 4 copied it out, step 11 copies it in |
| `grafana` | `/srv/appdata/grafana` | |
| `speedtest` | `/srv/appdata/speedtest` | The `speedtest-tracker` service |
| `gluetun` | `/srv/appdata/gluetun` | |
| `transmission` | `/srv/appdata/transmission` | |
| `sabnzbd` | `/srv/appdata/sabnzbd` | |
| `sonarr`, `sonarr-4k` | `/srv/appdata/sonarr`, `/srv/appdata/sonarr-4k` | |
| `radarr`, `radarr-4k` | `/srv/appdata/radarr`, `/srv/appdata/radarr-4k` | |
| `lidarr` | `/srv/appdata/lidarr` | |
| `chaptarr` | `/srv/appdata/chaptarr` | |
| `prowlarr` | `/srv/appdata/prowlarr` | |
| `bazarr/config` | `/srv/appdata/bazarr/config` | Nested, as today |
| `plex` | `/srv/appdata/plex` | |
| `tautulli` | `/srv/appdata/tautulli` | |
| `audiobookshelf` | `/srv/appdata/audiobookshelf` | |
| `notifiarr` | `/srv/appdata/notifiarr` | |
| `homeassistant` | `/srv/appdata/homeassistant` | Step 14 sets its trusted proxy |
| `esphome/config` | `/srv/appdata/esphome/config` | Nested, as today |

## 11. Restore with home-server-restore

The restore copies the source into `/srv/appdata` and sets every owner without following a symlink
([ownership plan](../design/ownership.md#restore)): never restore with `cp` or `rsync` alone, and never with a
`chown` that follows symlinks (`chown -R`).

```
sudo /usr/local/sbin/home-server-restore /mnt/nas/backup/<host folder>/restore-source
```

It refuses without the marker, and stops on a bad exception before it copies anything. Then check the owners:

```
sudo find /srv/appdata -user 1000 -o -group 1000      # prints nothing: nothing is the admin user's (uid 1000)
sudo find /srv/appdata -mindepth 1 -type d -perm -g+w # prints nothing: no folder has group write
sudo stat -c '%U:%G %a' /srv/appdata                  # root:appdata 750
sudo stat -c '%u:%g %A %n' /srv/appdata/traefik /srv/appdata/fail2ban-ui /srv/appdata/fail2ban-lsio \
  /srv/appdata/homeassistant /srv/appdata/esphome/config /srv/appdata/grafana /srv/appdata/sonarr
```

The exception list grants no group write and no uid 1000, so both `find`s print nothing; a path either one
prints is a stop: fix the list or the source and restore again. The last command shows `0:0 drwx--S---` for
`traefik` and `fail2ban-ui`, `911:2001 drwxr-s---` for `fail2ban-lsio`, `0:2001 drwxr-s---` for
`homeassistant` and `esphome/config`, `472:2001 drwxr-s---` for `grafana`, and `2000:2001 drwxr-s---` for
every other folder (`sonarr` here).

The backup share shows every file with its mount's `file_mode` (`0600`), so the restore gives every file
`0640` (the appdata group reads it) and `u+x,g+x` (`0750`) to each file of `backup_restore_executables`
(step 3); its log names each entry it skipped (missing, a folder, a symlink). A restored file's execute bits
come only from that list (and, on a later restore, the backup's `.home-server-executables`): the restore strips
every execute bit a source file has, so a file neither lists ends `0640`, whatever the share showed. The exceptions then set their own
modes over that: every exception of step 1's list sets one, so no file below an exception keeps an execute
bit (the exception's mode is the whole mode), and below `traefik` and `fail2ban-ui` (`u=rwX,go=`) every file
is `0600`, which the group does not read. Compare with the list of executable files step 3 recorded:

```
sudo find /srv/appdata -type f -perm /111 | sort      # step 3's list, as step 10 maps it, less the exceptions' paths
sudo find /srv/appdata \( -path /srv/appdata/traefik -o -path /srv/appdata/fail2ban-ui \) -prune \
  -o -type f ! -perm -g+r -print                      # prints nothing: the group reads every file but those
```

The second `find` leaves out the exceptions whose mode grants the group nothing (`go=`), whose files are
`0600` by design; add any such path you put in step 1's list. Only as a fallback, for a file the list
missed (the restore made it `0640`, as it does every file no list names), give it back by hand with
`sudo chmod u+x,g+x /srv/appdata/<path>`, and add it to `backup_restore_executables`: without that, the next
restore strips its execute bit again. A file below an exception stays without an execute bit
after every restore; if its service needs one, chmod it by hand the same way, after each restore.

**InfluxDB's configuration** (#12): copy step 4's folder into `influxdb2-config`, set its modes and owner in
the [restore's](../design/ownership.md#restore) order, and check it is not empty. First the modes, while the
copy is still root's: folders `2750`, files `u=rw,g=r,o=` (`0640`, the mode the restore's exceptions give a
non-executable file). Then, last, the owner: the service account and the appdata group, handed over by
`find -P -depth`, a folder after everything it holds. Once a folder belongs to the service account, no command
changes anything through it again (the checks below only read):

```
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

`influx-configs` among those files holds InfluxDB's operator (all-access) token: step 21 rotates it.

If step 4 recorded the volume as empty, the folder stays empty (`mkdir -p`, the owner and mode only): write
that down.

## 12. wg-easy's database is restored

wg-easy with an empty `/srv/appdata/wireguard` opens its setup wizard to whoever reaches its UI first. Before
any stack starts, check its folder holds the restored files:

```
sudo ls -la /srv/appdata/wireguard      # not empty; the same files as step 3 listed on the old host
```

Release 15, the one the proxy stack pins, keeps its database in `wg-easy.db` there. If the folder is empty or
the database is missing, **stop**: restore it from `<snapshot>/wireguard` (step 10, then step 11) before you go
on (#78).

## 13. Authelia's access policy

The proxy stack's policy file (`stacks/proxy/authelia/access-control.yml`) is the only source of
`access_control` and `regulation` (#11), and Authelia merges its configuration files: remove both keys, and
everything under them, from the restored configuration:

```
sudoedit /srv/appdata/authelia/configuration.yml
sudo grep -nE '^[[:space:]]*(access_control|regulation):' /srv/appdata/authelia/configuration.yml ; echo "status $?"
```

The `grep` prints only `status 1`: neither key is left.

## 14. Home Assistant's trusted proxy

Home Assistant sees Traefik at its fixed address on `proxy-net`, `TRAEFIK_PROXY_NET_ADDRESS`
([#14](../../prds/14-home-automation-stack.md#decisions-and-open-questions), #81). In its restored
configuration, `http.trusted_proxies` lists that one address and nothing else (never a subnet, never the home
subnets), with `use_x_forwarded_for: true`:

```
sudoedit /srv/appdata/homeassistant/configuration.yaml
sudo grep -n -A4 '^http:' /srv/appdata/homeassistant/configuration.yaml
```

```
http:
  use_x_forwarded_for: true
  trusted_proxies:
    - <TRAEFIK_PROXY_NET_ADDRESS>
```

(If the file includes the `http:` section from another file, edit that one.)

## 15. The new backup destination

#15's role does not create `backup_destination`, and its script refuses a missing one. With the backup share
mounted (the host play mounts it), before the marker is removed and so before the first backup, create it, and
the log folder beside it (`backup_log_dir`'s default, `<host folder>/logs`, unless you set another):

```
sudo ls /mnt/nas/backup/<host folder>
sudo mkdir <backup_destination>
sudo test -d <backup_destination> && echo exists
sudo mkdir -p /mnt/nas/backup/<host folder>/logs
sudo findmnt -n -f -d backward -o TARGET,FSTYPE -T <backup_destination>   # /mnt/nas/backup cifs
```

The last line is the form the backup script uses to check the destination is on the share
([#15](../../prds/15-backup.md#decisions-and-open-questions)): it must name the cifs mount, never `autofs`.

`backup_destination` is a new folder, so the first backup copies into an empty folder and deletes nothing in
the old backup folder, which keeps the unmapped folders until you drop it. **The fallback**, if you keep the
old folder as `backup_destination` instead: the first backup meets the unmapped folders as files its source
lacks, so its `rsync --delete` stops at `backup_max_delete` (`1000`) and fails. Then confirm that the NAS
snapshot of step 6 holds the unmapped folders, raise `backup_max_delete` for one run (a commit of your own),
check the next backup's log, and set it back to `1000`.

## 16. Shared networks

Docker is not installed yet, so no shared network exists and the full run creates `proxy-net` and `media-net`
on their pinned subnets (`compose_stacks_proxy_net_subnet`, `compose_stacks_media_net_subnet`), `proxy-net`
with its IP range (`compose_stacks_proxy_net_ip_range`). Only where Docker ran before (a full run started
earlier, then rolled back, or a later version of this guide) can a `proxy-net` or `media-net` exist without
its pinned subnet, or a `proxy-net` without its IP range (one created before #91 has no range); the
`compose_stacks` role then stops the run, naming the network. Docker cannot change a network in place: take
down the stacks that use the network the role names and remove it, so the next run creates it as the role pins
it. The stacks on each network (their compose files' `networks:`):

| Network | Its values | Stacks on it |
|---|---|---|
| `proxy-net` | `compose_stacks_proxy_net_subnet`, `compose_stacks_proxy_net_ip_range` | `proxy`, `monitoring` |
| `media-net` | `compose_stacks_media_net_subnet` | `proxy` (Traefik), `media` |

For `proxy-net` (for `media-net`, the same with its name and its stacks, `proxy` and `media`):

```
sudo docker network inspect proxy-net --format '{{range .IPAM.Config}}{{.Subnet}} {{.IPRange}} {{end}}'
# only if it exists and does not show its values from the table:
cd /opt/home-server/stacks/proxy && sudo docker compose down
cd /opt/home-server/stacks/monitoring && sudo docker compose down
sudo docker network inspect proxy-net --format '{{range .Containers}}{{.Name}} {{end}}'   # nothing left
sudo docker network rm proxy-net
```

## 17. The full run

Enable the stacks, then switch to the whole playbook, remove the marker and start a full run, which installs
Docker and deploys the stacks on the restored data.

1. In a PR of your own, set the four stacks in `inventories/home/host_vars/homeserver/main.yml`, in this order,
   and merge it once its checks pass:

   ```
   compose_stacks_enabled: [proxy, monitoring, media, home_automation]
   ```

   If `pull.env` pins `HOME_SERVER_REF` to a commit, pin it to that merge commit (or a later one you checked).
2. On the host. Set the line, never delete it: the `pull` role keeps whatever `HOME_SERVER_PLAYBOOK` the file
   holds.

   ```
   sudo sed -i 's|^HOME_SERVER_PLAYBOOK=.*|HOME_SERVER_PLAYBOOK=playbooks/site.yml|' /etc/home-server/pull.env
   grep '^HOME_SERVER_PLAYBOOK=' /etc/home-server/pull.env   # HOME_SERVER_PLAYBOOK=playbooks/site.yml
   sudo rm /etc/home-server/restore-pending
   sudo touch /root/cut-over-full-run                         # a timestamp for step 19's write check
   sudo systemctl start home-server-pull-full
   sudo journalctl -u home-server-pull-full -n 100
   ```

The run takes long the first time (every image is pulled). It ends without a failed task; the next full run
(or `sudo systemctl start home-server-pull-full` again) reports no change.

Remove the restore source once every check below passes: `sudo rm -r /mnt/nas/backup/<host folder>/restore-source`.
The snapshot stays.

## 18. After the first full run: the host

**fail2ban's folder.** The fail2ban image resets its `/config` at every start, so check it after the first
full run, not only after the restore:

```
sudo stat -c '%u:%g %A' /srv/appdata/fail2ban-lsio    # 911:2001 drwxr-s---: owner 911, the appdata gid, u=rwX,g=rX,o=
```

Anything else means the service's `PUID`/`PGID` or the exception differs: fix the one that is wrong
([ownership exceptions](../design/ownership.md#ownership-exceptions)).

**The router's forwards.** On the router, compare the forwards with step 2's list and the
[security model's](../design/security-model.md#the-routers-port-forwards): exactly two, the WireGuard port (UDP)
and 443 (TCP), both to the host. Remove any other (port 80 included); today that means no change. Check UPnP
and NAT-PMP are off. Rollback: put back step 2's list.

**IPv6.** The uplink has no global IPv6 address and accepts no router advertisement (#6). Run each command
alone, with `<uplink>` typed as the value of `packages_uplink_interface`:

```
ip -6 addr show dev <uplink> scope global ; echo "status $?"
sysctl net.ipv6.conf.<uplink>.accept_ra ; echo "status $?"
```

The first prints nothing but `status 0`. The second prints `net.ipv6.conf.<uplink>.accept_ra = 0` and
`status 0`. A non-zero status from either is a failure to resolve before you go on (a misspelt interface, for
one), never a pass. Docker's `wg` bridge has a global address from `WG_SUBNET_V6` by design, which is why the
check names the uplink. **A global address on the uplink is a stop**: go on only after you remove it, or confirm
in the router's settings that the router drops unsolicited inbound IPv6 to the host.

**Docker's networks.** `/etc/docker/daemon.json` hands out every network Docker creates as a `/24` of
`172.16.0.0/12` (#86). Check that the pinned subnets overlap no other network, and that no network took an
address range of the home network:

```
sudo cat /etc/docker/daemon.json
sudo docker network ls -q | xargs sudo docker network inspect --format '{{.Name}} {{range .IPAM.Config}}{{.Subnet}} {{.IPRange}} {{end}}'
```

`media-net` and `proxy-net` show their pinned subnets, `proxy-net` also its range,
`compose_stacks_proxy_net_ip_range` (#91), no two networks share or overlap a range, and no network
other than the proxy stack's `wg` network overlaps `HOME_SUBNETS` (whose entry the WireGuard subnet is) or the
WireGuard subnet. The role refuses a pinned subnet inside `172.16.0.0/12`
(step 1), so a clash here means a network the role did not create: find what created it.

**The backup.** Start one by hand, and check it wrote into the new folder and deleted nothing outside it:

```
sudo systemctl start home-server-backup
sudo journalctl -u home-server-backup -n 30
sudo ls /mnt/nas/backup/<host folder>             # the old backup folder still there, beside <backup_destination>
sudo ls /mnt/nas/backup/<host folder>/logs | tail -n 1
```

## 19. After the first full run: the services

Every service of the old Compose file, with the check that shows it works. Names under `<home domain>` answer
at home and over the VPN only, on plain HTTP; run each check from both.

| Old service | Stack | The check |
|---|---|---|
| `web` (Traefik) | proxy | `https://<WG_UI_HOST>` shows a valid certificate; `sudo docker inspect web --format '{{.HostConfig.CapDrop}} {{.HostConfig.CapAdd}}'` shows `[ALL] [NET_BIND_SERVICE]`; after a request to it, `sudo ls -l /srv/appdata/traefik-logs/access.log` shows the log written today (the folder's own time does not move); `sudo stat -c '%U %a' /srv/appdata/traefik/acme.json` shows `root 600` (Traefik rewrites it only on an issuance or a renewal, so its time may be old) and `sudo docker logs web 2>&1 \| grep -i acme` shows no write error; a home-only name answers at home and over the VPN, and its access log shows a VPN client's own WireGuard address, not a Docker bridge address (#11) |
| `authelia` | proxy | `https://<WG_UI_HOST>` asks for Authelia's login and the second factor; `sudo docker exec authelia authelia config validate` passes (it reads both files, `X_AUTHELIA_CONFIG`, with the `template` filter, `X_AUTHELIA_CONFIG_FILTERS`, as the service loads them; #11), and `/srv/appdata/authelia/configuration.yml` still holds no `access_control` or `regulation` (step 13) |
| `fail2ban` | proxy | `sudo docker exec fail2ban fail2ban-client status` lists the three jails; `sudo docker exec fail2ban fail2ban-client set <jail> banip 192.0.2.1`, then `unbanip`, as #11's apply says, with a test address you control: banned, it gets no answer on 443 |
| `fail2ban-ui` | proxy | Through an SSH tunnel (`ssh -L 8095:127.0.0.1:8095 <admin>@<host>`, then `http://127.0.0.1:8095`) it shows the jails; `fail2ban.<home domain>` finds no router |
| `wg-easy` | proxy | A WireGuard client connects on the WireGuard port with its existing peer (no new setup wizard), and its UI answers at `https://<WG_UI_HOST>` behind Authelia; `sudo docker network inspect wg-net --format '{{range .Containers}}{{.Name}} {{end}}'` lists only `web` and `wg-easy` |
| `influxdb` | monitoring | `http://influxdb.<home domain>` logs in with your user; its data shows the old buckets; `sudo ls -A /srv/appdata/influxdb2-config` matches step 11 |
| `telegraf` | monitoring | `sudo docker logs telegraf --since 10m` shows no write error; Grafana shows new host metrics |
| `grafana` | monitoring | `http://grafana.<home domain>` logs in, the InfluxDB datasource's "Save & test" is green (Grafana, uid 472, reads its token file: `sudo stat -c '%U:%G %a' /opt/home-server/stacks/monitoring/secrets/grafana_influxdb_token` shows `root:root 440`, and `sudo docker exec grafana sh -c 'test -r /run/secrets/grafana_influxdb_token && echo readable'` prints `readable`), and the full run's success-stamp panel and its alert show a recent run |
| `speedtest-tracker` | monitoring | `http://speedtest.<home domain>` logs in; a test started by hand completes and is stored |
| `gluetun` | media | `sudo docker logs gluetun --since 10m` shows the VPN connected and its public IP the VPN's; from a device at home none of the old ports (8888, 8388, 9091, 51413, 8090) answers on the host's address |
| `transmission` | media | `http://transmission.<home domain>` logs in; a torrent's traffic leaves through gluetun |
| `sabnzbd` | media | `http://sabnzbd.<home domain>` opens without a "hostname verification" or proxy warning; a test download completes |
| `sonarr`, `sonarr-4k`, `radarr`, `radarr-4k` | media | Each opens on its name (`sonarr`, `sonarr4k`, `radarr`, `radarr4k`) and sees its library; Settings → Download Clients → Transmission (host `gluetun`, port 9091) → Test is green in each. If it is not, the fix is `FIREWALL_INPUT_PORTS=9091` on gluetun, in a PR ([#13](../../prds/13-media-stack.md#decisions-and-open-questions)), never a published port |
| `lidarr`, `chaptarr` | media | Each opens on its name and sees its library; its download clients' Test is green |
| `prowlarr` | media | `http://prowlarr.<home domain>` opens; its indexers' Test is green and its apps' sync reaches the \*arr services |
| `flaresolverr` | media | Prowlarr's FlareSolverr proxy Test is green |
| `bazarr` | media | `http://bazarr.<home domain>` opens and sees the series and films |
| `plex` | media | At home and over the VPN, a Plex app plays from its libraries; from outside without the VPN it plays through Plex Relay, with no port forwarded for Plex |
| `tautulli` | media | `http://tautulli.<home domain>` shows Plex's activity |
| `audiobookshelf` | media | `http://audiobookshelf.<home domain>` logs in and plays a book |
| `notifiarr` | media | `http://notifiarr.<home domain>`: the real UI password logs in, and the literal string `filepath:/run/secrets/notifiarr_ui_password` typed as the password is refused (the image read the file, #13); its connection to notifiarr.com shows as connected |
| `homeassistant` | home_automation | `http://ha.<home domain>` loads, without the log line "A request from a reverse proxy was received from ..., but your HTTP integration is not set-up for reverse proxies"; `sudo docker logs homeassistant 2>&1 \| grep -i forwarded` names no other proxy address than `<TRAEFIK_PROXY_NET_ADDRESS>`; the Zigbee stick's devices answer; from outside without the VPN it is reached through Nabu Casa |
| `esphome` | home_automation | `http://esphome.<home domain>` and `http://<host address>:6052` both ask for the login (`ESPHOME_USERNAME` and its password, #81) |

**Every service writes to its appdata.** After a day, `sudo find /srv/appdata -mindepth 2 -type f -newer
/root/cut-over-full-run | cut -d/ -f4 | sort -u` names each folder a service has written to since step 17
(which touched that file); every row of the restore table but `fail2ban-run` (not restored) is among them once
its service has done some work (`traefik-logs` through Traefik's `access.log`, even when the restore had no such folder), but for two that
may be missing on a healthy host: `influxdb2-config` (InfluxDB's configuration, which it reads) and `traefik`
(Traefik writes `acme.json` only when it issues or renews a certificate). Any other missing row is a question to check (has its service done anything yet? its
`docker logs`?), not by itself a fault.

**From outside the home network** (a phone on mobile data, the VPN off): only wg-easy answers: its WireGuard
port, and its UI on `https://<WG_UI_HOST>` behind Authelia. Any home-only name sent to 443 finds no router;
Home Assistant answers through Nabu Casa and Plex through Plex Relay.

## 20. A week later: turn the Traefik dashboard off

The dashboard (`traefik.<home domain>`) stays on during the migration (`TRAEFIK_DASHBOARD=true`, A3). A week
after the cut-over, once every check of step 19 still passes, set `TRAEFIK_DASHBOARD` to `"false"` in
`compose_stacks_env.proxy` (a commit of your own, through a PR). The proxy stack sets the API from that value
alone (`--api=${TRAEFIK_DASHBOARD}` in the `web` service's command, Traefik's whole static configuration,
#11), so nothing in `${APPDATA}/traefik` changes. After the next run:

```
sudo grep '^TRAEFIK_DASHBOARD=' /opt/home-server/stacks/proxy/.env    # TRAEFIK_DASHBOARD=false
curl -s -o /dev/null -w '%{http_code}\n' http://traefik.<home domain>/dashboard/   # 404, at home and over the VPN
```

## 21. Rotate the old credentials and archive the old repository

**The rotation checklist** is yours, kept outside the repository (in your password manager, beside the
values), never committed. Rotate every credential that was in the old repository or on the old host, and tick
each there:

- The DuckDNS token (`DUCKDNS_TOKEN`).
- The WireGuard password the live `.env` holds as `WG_PASSWORD`, though nothing reads it (A16), and wg-easy's
  own login.
- The VPN provider's WireGuard key and token (`NORDVPN_TOKEN`, now `wireguard_private_key`).
- InfluxDB's password and tokens (`INFLUXDB_USER_PASSWORD`, `TELEGRAF_INFLUXDB_TOKEN`, `HA_INFLUXDB_TOKEN`,
  Grafana's datasource token) and the unused `TELEGRAF_DB_PASSWORD`.
- InfluxDB's operator (all-access) token, which `influx-configs` in `/srv/appdata/influxdb2-config` holds
  (copied from the old volume in steps 4 and 11): the sequence below the list.
- Transmission's (`TRANSMISSION_PASSWORD`), speedtest-tracker's (`SPEEDTEST_MAIL_PASSWORD`,
  `SPEEDTEST_APP_KEY`), Notifiarr's API key and UI password.
- The NAS account the old `.smbcredentials` held, and the SSH key the old backup used to reach the NAS.
- Authelia's secrets in its restored configuration, and the old host's user passwords and SSH keys.

`PIHOLE_PASSWORD` in the old repository's history was a dummy value: it is not on the list. Each new value
reaches the host as [Add a secret](add-a-secret.md) says.

**InfluxDB's operator token.** The `influx` CLI in the `influxdb` container reads `influx-configs` (the image's
`INFLUX_CONFIGS_PATH`, `/etc/influxdb2/influx-configs`) and runs as the service account (the service's
`user:`), so it keeps the file's owner. No command below prints a token or puts one on the host's command line,
where `sudo` would log it; the CLI in the container takes the new token as a flag for the moment `config set`
runs. The new token goes from `influx auth create` to `influx config set` through a shell variable and a pipe.
The host's `python3` (ansible-pull's) reads the JSON, since the packages role installs no
`jq`.

Check before you rely on the block: if step 11 left `influxdb2-config` empty (step 4 recorded the volume as
empty), there is no `influx-configs`, so the CLI has no saved connection and no token, and the block's first
command fails. Then give the CLI a config first: if the old operator token is recorded elsewhere, create one as
the service account with it, the same way the block passes a token. `read -rs` takes the token from the
terminal without showing it and without putting it in the shell's history; `printf` is a builtin, so no
process's command line holds it; `unset` clears it:

```
sudo test -s /srv/appdata/influxdb2-config/influx-configs && echo present    # nothing printed: no config
read -rs old    # paste the old operator token, then Enter; nothing is shown
printf '%s\n' "$old" | sudo docker exec -i influxdb sh -c 'read -r t && influx config create --active --config-name default --host-url http://localhost:8086 --token "$t" > /dev/null' && echo created
unset old
```

If `sudo` asks for your password, it reads it from the terminal, not from the pipe; the `sudo test` just
before has cached it. Then run the block with `default` as `<config name>`. If the old operator token is
recorded nowhere, create the new operator token in InfluxDB's UI as its admin user, put it into a config with
the same `read -rs`, `printf` and `unset` lines (paste the new token at `read -rs`), and delete the old token
there (or with the block's `auth list` and `auth delete`).

```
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

`<config name>` is the name the first command printed, without its brackets. If `influx auth create` asks for
an organisation, add `--org home` (or the organisation the restored data holds). The `auth list` after
`config set` already runs on the new token, so its answer shows the new token works; it marks each token
`operator` whose permissions name no organisation. The old token is the other `operator` row, never the id you
noted, and never Telegraf's, Home Assistant's or Grafana's (rotated on their own above). In case
`auth delete` prints the deleted authorization, its output goes to `/dev/null`. `--active` in `config set`
makes `<config name>` the config the following `auth list` and `auth delete` run on. The last `auth list` must not show the old id. If the `find`
prints `influx-configs` (the CLI rewrote it with a mode of its own), re-run step 11's `chown` and `chmod`
`find`s, then this `find` again.

**Step 4's InfluxDB copy.** `influxdb2-config-volume` on the backup share holds the old operator token in
plain text. The [rollback after the wipe](#rollback-after-the-wipe) needs it, so keep it until you no longer
mean to go back; once that window closes, remove it, as step 17 removes the restore source:

```
sudo rm -r /mnt/nas/backup/<host folder>/influxdb2-config-volume
```

Step 6's snapshot holds a copy too: once the operator token is rotated, the old one in it grants nothing.

**The old repository.** Give `timothymamo/nuc-dietpi-install` a README that points here, then archive it on
GitHub (Settings → Archive this repository).

## Rollback after the wipe

From step 7 on, the old disk is gone. To go back to the old setup:

1. Put back step 2's router forwards, if you changed them.
2. Reinstall DietPi and run the old scripts as the old README says (`root-install-script.sh`, which copies the
   config data back from the NAS, then `user-install-script.sh`), with the old backup folder as it was after
   step 5, or the snapshot of step 6 if anything has written to it since.
3. Copy step 4's `influxdb2-config-volume` back into InfluxDB's new anonymous volume (`docker compose stop
   influxdb`, copy into the path `docker volume inspect` prints, `docker compose start influxdb`).

Nothing of the new host's is needed for that: the snapshot, the old backup folder and step 4's copy stay on the
NAS untouched until you drop them.
