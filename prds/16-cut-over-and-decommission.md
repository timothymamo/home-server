# PRD #16: Cut-over to the new setup and decommissioning of the old one

**Status:** Draft
**Issue:** [#16](https://github.com/timothymamo/home-server/issues/16)

## Problem

Every role and stack exists and is tested, but the host still runs the old setup. Moving it is a reinstall
([ADR 0014](../docs/adr/0014-run-the-host-on-debian-rather-than-dietpi.md)), a restore of the
services' data, and checks that each service came back; then the old repository must stop being a way to
configure the host.

## Outcome

The host runs Debian 13 (D3) configured only by this repository through `ansible-pull`, every service of the
old Compose file runs in its stack with its data and owned as the
[ownership plan](../docs/design/ownership.md#service-account-and-file-ownership) says, the router forwards
only wg-easy's two ports ([exposure model](../docs/design/security-model.md#exposure)), the old repository is
archived with a pointer here, and every real credential that was ever in it or on the old host is rotated (the
`PIHOLE_PASSWORD` in the old repository's history was a dummy value: it is not on the checklist).

## Scope

| | In scope | Out of scope |
|---|---|---|
| Runbook | `docs/guides/cut-over.md`, in this order: the maintainer's inventory of the mini-PC turned into values (below); the router's current port forwards written down; the old stacks stopped (`docker compose stop`, never `down`); final backup; a snapshot or copy of the NAS's backup share, taken on the NAS; reinstall from the preseed ([Install Debian on the host](../docs/guides/install-debian.md)), with the host's SSH key fingerprint checked on its console before the first `ssh`, and the age identity, if it already exists, streamed once over `ssh` into the host's memory; `bootstrap.sh`, then `bootstrap.sh --pull --host-only` (the host play only: no Docker, no stack; creates `/etc/home-server/restore-pending`, so no backup runs); restore of `/srv/appdata` from that snapshot or copy with `home-server-restore` (#15), which sets the owners; `access_control` and `regulation` removed from the restored `${APPDATA}/authelia/configuration.yml`, so the proxy stack's policy file is their only source (#11); the new `backup_destination` folder created on the backup share, mounted by the host play (`sudo mkdir <backup_destination>`, with `<backup_destination>` typed as the variable's value; #15's role does not create it and its script refuses a missing destination), before the marker is removed and so before the first backup; set `HOME_SERVER_PLAYBOOK=playbooks/site.yml` in `pull.env`, remove the marker and `systemctl start home-server-pull-full` (the services play, on the restored data); the router's forwards checked against the list below; the host's IPv6 exposure checked ([below](#decisions-and-open-questions)); service checks; rollback | Automating the BIOS, the USB stick, the router or the reinstall's manual steps ([what stays manual](../docs/design/ansible-pull-flow.md#installing-from-a-preseed)) |
| Data | Restore of the old `config/` copy into `/srv/appdata`, path for path, per the table below, with owners set per the [ownership plan](../docs/design/ownership.md#restore) | Media on the NAS (untouched) |
| Ownership and host values | The maintainer fills in, from the mini-PC inventory, in commits of their own (encrypted where they are real data): `users_service_uid`, `users_service_gid` and `users_appdata_gid`, decided as `2000`, `2000` and `2001` (A17, by the [ownership plan's rules](../docs/design/ownership.md#accounts-and-groups); not real data); `backup_restore_ownership_exceptions` with the [plan's paths](../docs/design/ownership.md#ownership-exceptions) and the appdata gid `2001`; `HA_SERIAL_DEVICE` (the Zigbee stick's `by-id` link); `MEDIA_ROOT` (the media folder inside the data share); `backup_destination` (a new folder for the new host inside this host's folder in the backup share, not the old backup's folder, which still holds the [unmapped folders](../docs/design/ownership.md#unmapped-folders): see the [first backup](#decisions-and-open-questions)) | Committing the inventory itself (read-only input, never committed) |
| Router | The port forwards end as the [security model's list](../docs/design/security-model.md#the-routers-port-forwards): the WireGuard port (UDP) and 443 to the host, for wg-easy only; checked to be exactly those two, any other removed (port 80 included), which today means no change; UPnP and NAT-PMP off; no unsolicited inbound IPv6 reaches the host | The router's other settings |
| Old repository | A README pointing here; archiving it on GitHub (the maintainer) | Rewriting its history |
| Credentials | A rotation checklist (the maintainer) | |
| Project | CLAUDE.md's status from planning to live; the PRDs moved to `prds/done/` | |

### Restore mapping

Every volume source under the old `config/` folder, and where it is restored. Each relative path is kept, so
the restore is a copy with no renames; each stack PRD mounts `${APPDATA}/<path>` with the same `<path>`. The
design's [appdata layout](../docs/design/compose-stacks.md#appdata-layout) is the same table with the services that mount
each path; the two must stay equal.

| Old volume source (`config/...`) | Restored to | Note |
|---|---|---|
| `traefik` | `/srv/appdata/traefik` | Traefik's config, dynamic config and `acme.json` |
| `traefik-logs` | `/srv/appdata/traefik-logs` | Optional: logs only |
| `authelia` | `/srv/appdata/authelia` | |
| `fail2ban-lsio` | `/srv/appdata/fail2ban-lsio` | Its `fail2ban/` subfolder is also fail2ban-ui's `/etc/fail2ban` |
| `fail2ban-ui` | `/srv/appdata/fail2ban-ui` | |
| `fail2ban-run` | not restored | Runtime socket folder; a named volume now |
| `wireguard` | `/srv/appdata/wireguard` | wg-easy's peers |
| `influxdb2` | `/srv/appdata/influxdb2` | The `influxdb` service's data |
| none: the old host's anonymous volume for `/etc/influxdb2` | `/srv/appdata/influxdb2-config` | The `influxdb` service's configuration (#12). Not in the NAS copy: the guide copies the volume's content out before the final backup and into this folder after the restore, before the full run |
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
| `bazarr/config` | `/srv/appdata/bazarr/config` | Nested, as today; Bazarr was removed after the cut-over (2027-01-01, #160, below) |
| `plex` | `/srv/appdata/plex` | |
| `tautulli` | `/srv/appdata/tautulli` | |
| `audiobookshelf` | `/srv/appdata/audiobookshelf` | |
| `notifiarr` | `/srv/appdata/notifiarr` | |
| `homeassistant` | `/srv/appdata/homeassistant` | |
| `esphome/config` | `/srv/appdata/esphome/config` | Nested, as today |

## Acceptance criteria

- [ ] Given `docs/guides/cut-over.md`, then it lists every service of the old Compose file with the check
  that shows it works, and a rollback (re-run the old scripts from the last NAS copy) for each step before
  the old disk is wiped.
- [ ] Then the guide's restore step has one row for every `config/<path>` volume source of the old Compose
  file, as in the restore mapping above, and every `${APPDATA}/<path>` mount of #11 to #14 is one of
  its rows.
- [ ] Then the guide starts no stack before the restore: the first run is host-only (`--host-only`), and the
  stacks start only with the full run after the restore, which the guide starts by setting
  `HOME_SERVER_PLAYBOOK=playbooks/site.yml` in `pull.env` (never by deleting the line).
- [ ] Then no backup runs between `--host-only` and the full run: the guide keeps
  `/etc/home-server/restore-pending` in place until the restore is complete, and the maintainer's apply shows
  the backup's log refusing while it exists. The guide restores from a snapshot or copy of the backup share,
  not from the share the backup writes to.
- [ ] Then the guide's first step has the maintainer fill in, before the reinstall, the values of the
  "Ownership and host values" row above, as the
  [ownership plan](../docs/design/ownership.md#resolved-against-the-mini-pc-inventory) resolves them from
  the mini-PC inventory, and check that the inventory still holds (no new service, device, `.env` key or
  scheduled job since it was taken), each change either a value, a PRD change, or a recorded "not needed".
- [ ] Then, before the final backup, the guide lists the old host's anonymous Docker volumes and the
  container that uses each (`docker ps -a --filter volume=<name>`), and copies out anything in them the
  maintainer wants kept: they are not in the appdata backup and the reinstall removes them.
- [ ] Then the guide copies the content of InfluxDB's anonymous volume (the one mounted on `/etc/influxdb2`
  in the `influxdb` container) to the NAS before the final backup, outside the backup's destination, and,
  after the restore and before the full run, into `/srv/appdata/influxdb2-config` (#12), then sets its owner
  as the restore does (`PUID`, the appdata group, folders `2750`), and checks the folder is not empty; if the
  volume is empty, the guide records it and creates the folder empty.
- [ ] Then, after the restore and before the full run (the proxy stack's first `up`), the guide checks that
  wg-easy's database is restored under `/srv/appdata/wireguard` (`${APPDATA}/wireguard`; the folder holds the
  restored files and is not empty): wg-easy with an empty folder opens its setup wizard to whoever reaches its
  UI first, so the guide stops there and restores it before any stack starts (#78).
- [ ] Then the guide restores from a copy of the snapshot that holds only the
  [restore mapping](#restore-mapping)'s paths; the [unmapped folders](../docs/design/ownership.md#unmapped-folders)
  stay in the snapshot on the NAS.
- [ ] Then the guide restores with `home-server-restore`, never with a `chown` that follows symlinks, and
  checks after it that no file under `/srv/appdata` is owned by uid 1000 (the admin user on the new host)
  unless the exception list says so, and that no folder under it has group write
  (`sudo find /srv/appdata -mindepth 1 -type d -perm -g+w` lists only listed exceptions).
- [ ] Then the guide has a step that lists the router's port forwards before the cut-over and one after the
  full run that checks they are exactly the two of the security model's list and removes any other (port 80
  included), which today means no change, and checks UPnP and NAT-PMP are off; its rollback restores the old
  list.
- [ ] Then the guide checks the IPv6 assumption after the full run: the uplink has no global IPv6 address
  (`ip -6 addr show dev <uplink> scope global`, with `<uplink>` typed as the value of
  `packages_uplink_interface`, not a shell variable, which would be empty on the host, exits with status 0
  and prints nothing; Docker's `wg` bridge has one from `WG_SUBNET_V6` by design, so the check names the
  uplink), and `sysctl net.ipv6.conf.<uplink>.accept_ra` exits with status 0 and prints `0` as the value. A
  non-zero status from either command is a failure to resolve before going on, never a pass. A global
  address on the uplink is a stop condition: the cut-over goes on only after the maintainer removes it, or confirms in the router's settings
  that the router drops unsolicited inbound IPv6 to the host.
- [ ] Then the guide checks, after the first full run (not only after the restore), the owner, group and mode
  of `fail2ban-lsio`, which the image resets when it starts
  (`sudo stat -c '%u:%g %A' /srv/appdata/fail2ban-lsio`): the exception's `owner`, the appdata gid and
  `u=rwX,g=rX,o=` ([ownership exceptions](../docs/design/ownership.md#ownership-exceptions)).
- [ ] Then the guide sets `backup_destination` to a new folder for the new host, so the first backup after
  the cut-over deletes nothing in the old backup's folder and does not stop at `backup_max_delete`; if the
  maintainer keeps the old folder instead, the guide says the first backup will stop at the cap, has the
  maintainer confirm that the NAS snapshot holds the unmapped folders, and then raise `backup_max_delete`
  for one run ([#15](15-backup.md#decisions-and-open-questions)).
- [ ] Then the guide, with the backup share mounted and before the restore marker is removed (so before the
  first backup), creates the new `backup_destination` folder (`sudo mkdir <backup_destination>`, with
  `<backup_destination>` typed as the variable's value) and checks it exists; #15's role does not create it,
  and its script refuses a missing destination.
- [ ] Then the guide, after the restore and before the full run, removes `access_control` and `regulation`
  from `${APPDATA}/authelia/configuration.yml` and checks neither key is left in it.
- [ ] Then the guide keeps the Traefik dashboard on during the migration (`TRAEFIK_DASHBOARD=true`, a
  home-only name, #11) and has a step **a week after the cut-over**, once every service check still passes:
  the maintainer turns the dashboard off (`TRAEFIK_DASHBOARD=false` in the home inventory, and
  `api.dashboard` in Traefik's static configuration if #11 records it there), and checks that its name no
  longer answers at home or over the VPN (A3).
- [ ] Then the guide's rotation checklist (outside the repository) includes the WireGuard password the live
  `.env` holds as `WG_PASSWORD`, though nothing reads it (A16).
- [ ] The maintainer's apply: every check in the guide passes on the host, a run of `ansible-pull` after the
  cut-over reports no change, the night's backup completes (into the new `backup_destination` the guide created, deleting
  nothing outside it), every service writes to its appdata (each one's
  check), and from outside the home network only wg-easy answers: its WireGuard port, and its UI on HTTPS
  behind Authelia; Home Assistant answers through Nabu Casa and Plex through Plex Relay.
- [ ] The maintainer's step: the old repository is archived, and every credential on the rotation checklist
  is rotated.

## Milestones

1. [ ] The cut-over guide (docs).
2. [ ] The cut-over itself (the maintainer, on the host).
3. [ ] Status updates: CLAUDE.md, the README, `prds/done/`.

## Decisions and open questions

- A maintenance window: the services are down from stopping the old stacks (the guide's step 4) until the full run after the restore.
- The order (host play, restore, services play) keeps the stacks from initialising empty folders. The restore
  marker keeps the backup from running at all meanwhile (#15): the empty-source refusal alone would not
  stop a backup during a part-done restore, whose `rsync --delete` would remove from the NAS every file not
  yet restored.
- Before the first `bootstrap.sh --pull`, the maintainer checks the trust-boundary preconditions of
  [ADR 0010](../docs/adr/0010-sync-the-host-with-ansible-pull-and-no-control-machine.md) (#5).
- The credential rotation checklist is given to the maintainer outside the repository; it is not committed.
  The `PIHOLE_PASSWORD` in the old repository's history was a dummy value: nothing to rotate.
- **The mini-PC inventory**: the maintainer's inventory of the mini-PC (read-only input, never committed) has
  resolved the plan's open points ([ownership plan](../docs/design/ownership.md#resolved-against-the-mini-pc-inventory),
  [the old host beyond the repository](../docs/design/old-setup.md#on-the-old-host-but-not-in-the-old-repository)).
  What stays for the guide's first step is turning it into the real values above, in the maintainer's own
  commits, and checking it is still current.
- **The router's forwards today** are exactly the two of the security model's list (the WireGuard port, UDP,
  and 443, TCP, both to the host), so the cut-over removes none and changes none; port 80 is not forwarded.
  The guide still writes them down first and checks them after the full run, so the rollback can put them
  back and a forward added meanwhile is caught. The host's address stays its DHCP reservation, so the
  forwards' target does not change.
- **Ports reached at home only.** The old host has no firewall on the `input` hook beyond fail2ban's, so at
  home every listening port answers: sshd, an SMB server, an `iperf3` server, `rpcbind`, gluetun's published
  ports, and the host-network services. The new host drops the SMB server (A10), disables the `iperf3`
  server and `rpcbind` (A11, #6) and publishes none of gluetun's ports (A9, #13); the
  [security model](../docs/design/security-model.md#the-old-hosts-risks-and-their-answers) answers each of
  the old host's risks the maintainer asked about. A host firewall is not part of the migration: the router keeps
  the internet out, as today. That holds for IPv4 through NAT; for IPv6 it holds only because the uplink has
  no global IPv6 address: #6 sets `accept_ra=0` for `all`, `default` and the uplink itself, leaves the uplink no `inet6`
  stanza and keeps the DHCP client from doing IPv6 (no SLAAC, no DHCPv6), so the uplink takes no global
  address, while IPv6 itself stays on for loopback and Docker's `wg` network (whose bridge carries a global
  address from `WG_SUBNET_V6` by design). If the maintainer later wants IPv6 on the uplink, the
  router must drop unsolicited inbound IPv6 first ([security model](../docs/design/security-model.md#the-routers-port-forwards)).
- **Unmapped folders.** The NAS's copy holds folders of services not in the old Compose file; they are not
  restored ([unmapped folders](../docs/design/ownership.md#unmapped-folders)). Confirmed by the maintainer
  ([A13](../docs/design/decisions.md#answers-to-the-plans-open-points)): only the mapped paths are restored,
  and the snapshot stays on the NAS until each unmapped folder has been kept or dropped.
- **The first backup.** The old backup's folder on the NAS still holds the unmapped folders, so a first
  `rsync --delete` into it would stop at `--max-delete` and fail. Recommended, and what the guide does:
  `backup_destination` is a new folder for the new host, which the maintainer creates on the mounted share
  before the first backup (#15's role does not create it), and the old folder stays until the maintainer drops
  it. The alternative (keep the old folder, let the first backup stop at the cap, confirm the snapshot holds
  the unmapped folders, raise `backup_max_delete` for one run) is in the guide as a fallback
  ([#15](15-backup.md#decisions-and-open-questions)).
- **Note (2027-01-01, #160): Bazarr removed.** After the cut-over the maintainer removed Bazarr, as unused: its
  service, its `bazarr/config` appdata row and its place in the guide's lists are gone. The cut-over above
  restored it as this PRD says; the rows here record what the cut-over did, not what runs now.
