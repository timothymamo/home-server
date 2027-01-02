# Target layout

The repository once the migration is complete. Folders marked "exists" are already there; the rest are
planned.

```
ansible.cfg                   Settings for ansible-pull on the host: roles path, inventory, the vars plugins
requirements.yml              The collections the playbooks use, pinned by version (community.docker and
                              community.sops)
.sops.yaml                    The age recipients (D1); changed only by the maintainer
.github/CODEOWNERS            The maintainer owns bootstrap/, roles/pull/, ansible.cfg, requirements.yml,
                              inventories/home/, .sops.yaml and *.sops.yaml (#5)
bootstrap/
  preseed.cfg                 The Debian 13 installer's answers, with placeholders the maintainer fills in
                              before installing; downloads bootstrap.sh, never runs it
  bootstrap.sh                Run by the maintainer on a fresh host, in two steps: installs git, age, sops
                              and a pinned ansible-core, checks the copied age identity or creates one, and
                              writes /etc/home-server/pull.env; then, with --pull, the first ansible-pull run
  requirements-host.txt       ansible-core and its dependencies for the host, pinned by version and SHA-256
playbooks/
  site.yml                    The playbook ansible-pull runs: imports host.yml, then services.yml
  host.yml                    The base host: pull, users, ssh, packages, dotfiles, mounts, backup
  services.yml                docker, then compose_stacks
inventories/
  example/                    Documentation values only (192.0.2.0/24, example.com): the docs and tests use it
  home/                       The inventory ansible-pull uses: one logical host, homeserver, reached with
                              ansible_connection: local; no address, no real name (see Decisions, D2)
roles/                        (exists: pull, #5)
  pull/                       The systemd services and timers that run ansible-pull, and their failure hook
  users/                      The admin user, groups, sudo
  ssh/                        sshd hardening and authorized keys
  packages/                   Base packages, unattended upgrades, rsyslog, time zone, crash traces
  dotfiles/                   zsh, starship, vim, aliases and git config for the admin user
  mounts/                     The NAS's CIFS shares as systemd mounts, with a credentials file
  backup/                     The nightly copy of the services' config data to the NAS
  docker/                     Docker Engine and the Compose plugin, daemon settings, start after the mounts
  compose_stacks/             The deployer: shared networks, each stack's files and .env, compose up
stacks/
  proxy/                      compose.yaml, plus fail2ban/ (seed script, jails, filter) and
                              authelia/access-control.yml (Authelia's access policy, mounted read-only on
                              /policy, never copied into appdata); Traefik's own config and acme.json are
                              appdata, not here
  monitoring/                 compose.yaml, plus telegraf/telegraf.conf,
                              grafana/provisioning/datasources/influxdb.yaml and
                              grafana/provisioning/alerting/last-full-success.yaml
  media/                      compose.yaml
  home_automation/            compose.yaml
molecule/                     (exists) One scenario per role, plus one for the whole site playbook
```

On the host:

```
/etc/home-server/                   Root only, mode 0700
/etc/home-server/pull.env           Repository URL, ref, playbook, inventory and limit for ansible-pull (no
                                    secret), mode 0644
/etc/home-server/age.key            The host's age identity: root only, mode 0400
/etc/home-server/gnupg/             Commit verification (D5): root's keyring holding exactly the pinned keys
                                    (GitHub's web-flow key), mode 0700
/etc/home-server/restore-pending    Only during a reinstall: written by bootstrap.sh --host-only, removed by
                                    the maintainer after the restore; the backup refuses to run while it exists
/var/lib/home-server/checkout/      ansible-pull's working copy of this repository: root, mode 0700
/var/lib/home-server/last-success   Timestamp of the last successful run of either pull service: root, mode 0644
/var/lib/home-server/last-full-success
                                    Timestamp of the last successful full run: root, mode 0644, so Telegraf's
                                    own uid can read it (read by monitoring)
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
is not in the `docker` group ([Security model](security-model.md#security-model), D15).
