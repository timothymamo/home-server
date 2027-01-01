# Add a service to a stack

Goal: a new service running on the host from one stack's Compose file, written and tested by the agents,
reviewed and merged by you, and pulled by the host. Why: [Compose stacks](../design/compose-stacks.md#adding-or-removing-a-service).

## Before you start

- [ ] The service needs no PRD of its own: it fits one of the four stacks (`proxy`, `monitoring`, `media`,
  `home_automation`), is reached only at home or over the VPN, and needs no `privileged`, host network, added
  capability or Docker socket. Otherwise ask the dispatcher for its PRD first (decisions D13 and D14 of the
  [design](../design/decisions.md#decisions-for-the-maintainer)).
- [ ] On the Mac: your clone of this repository, set up for [Add a secret](add-a-secret.md).
- [ ] In the Mac's terminal, run `setopt interactivecomments` (or put it in `~/.zshrc`); in the host's shell
  over ssh (zsh), run it too before you paste a block.

| Placeholder | What to type |
|---|---|
| `<clone>` | Your clone of this repository on the Mac |
| `<stack>` | The stack the service goes in |
| `<service>` | The service's name in the Compose file |
| `<pr>` | The number of the agents' PR |
| `<path>` | The service's appdata folder under `${APPDATA}`, never empty |
| `<backup destination>` | The NAS folder the nightly backup copies `/srv/appdata` to (step 5 prints it) |
| `<kept folder>` | A new folder on the backup share, outside `<backup destination>`: `/mnt/nas/backup/<host folder>/kept-<service>`, where `<host folder>` is the folder that holds `<backup destination>` |
| `<count>` | The next multiple of 1000 strictly above the number step 5's `find` prints (2000 for 1001 to 1999, 3000 for 2000) |
| `<admin>`, `<host>` | The admin user and the host's name (`homeserver`) |

## 1. Ask for the service

- [ ] Ask the dispatcher for it, as an issue: the service, its image and release, the stack, the name it is
  reached at, and what it needs from the host (appdata, media, a device).
- [ ] Wait for the agents' PR, `<pr>`. It names every host value the service needs, each with a made-up value
  in `inventories/example/`.

## 2. Review and merge the PR

- [ ] Add the host values first (step 3) if you can: merged before the PR, so the first run after the service
  PR merges deploys it. Merged after it, every run stops at `compose_stacks`, for every stack, until they are in.
- [ ] **GitHub**: review `<pr>`; once its checks pass, merge it.

## 3. Add the host values

- [ ] Each value the PR names, plain or secret, in the host's encrypted file, in a commit of your own:
  [Add a secret](add-a-secret.md), with `<service pr>` = `<pr>`. Never in the agents' PR.

## 4. Check it on the host

- [ ] Start a run (or wait for the next one), then check the container.
  ```
  # new host (ssh <admin>@<host>)
  sudo systemctl start home-server-pull
  sudo docker compose -p <stack> ps        # <service> running
  ```

## 5. Remove a service

- [ ] Ask the dispatcher to remove it, as an issue. Review and merge the agents' PR as step 2 says; the host's
  next run removes the container.
- [ ] After the merge, never before (the Compose file reads them until then): remove the keys the PR names from
  the host's encrypted file, in your own commit, with `sops edit` as [Add a secret](add-a-secret.md) says
  (steps 3 and 4).
- [ ] On the Mac, check no service on `main` still mounts `<path>`. If the check prints any line, stop here:
  copy and delete nothing.
  ```
  # Mac
  cd <clone>
  git fetch origin
  git grep -n 'APPDATA}/<path>' origin/main -- stacks/   # nothing: no service still mounts it
  ```
- [ ] Only if the check printed nothing, do the rest of this step. Once the container is gone, check `<path>` is the service's own folder, and count its entries.
  `<path>` is never empty.
  ```
  # new host (ssh <admin>@<host>)
  sudo docker compose -p <stack> ps                       # no <service>
  sudo ls -ld /srv/appdata/<path>                         # the service's own folder, never /srv/appdata itself
  sudo find /srv/appdata/<path> | wc -l                   # 1000 or fewer
  ```
- [ ] Only if the check printed nothing and you may want the data again: check the last NAS backup holds it, and copy it to `<kept folder>`
  before you delete it; the next backup removes it from the backup folder.
  ```
  # new host (ssh <admin>@<host>)
  sudo grep '^BACKUP_DESTINATION=' /etc/home-server/backup.env   # BACKUP_DESTINATION=<backup destination>
  sudo ls -la <backup destination>/<path>                 # the service's files, as of the last backup
  sudo test -e <kept folder> && echo exists || echo new   # new
  sudo cp -a -- <backup destination>/<path> <kept folder>
  sudo diff -r <backup destination>/<path> <kept folder> && echo same   # same
  ```
- [ ] Only if the count was over 1000: raise `backup_max_delete` for one run. In a PR of your own, set
  `backup_max_delete: <count>` in
  `inventories/home/host_vars/homeserver/main.yml`, merge it, and start a run before you delete.
  ```
  # new host (ssh <admin>@<host>)
  sudo systemctl start home-server-pull
  sudo grep '^BACKUP_MAX_DELETE=' /etc/home-server/backup.env   # BACKUP_MAX_DELETE=<count>
  ```
- [ ] Only if the check printed nothing: delete it.
  ```
  # new host (ssh <admin>@<host>)
  sudo rm -r -- /srv/appdata/<path>
  sudo ls -ld /srv/appdata/<path>                         # No such file or directory
  ```
- [ ] After the next backup (04:00, or start it), check it succeeded and removed the folder from the NAS copy.
  ```
  # new host (ssh <admin>@<host>)
  sudo systemctl start home-server-backup
  sudo journalctl -u home-server-backup -n 50 --no-pager  # the run succeeded, no stop at --max-delete
  sudo ls -ld <backup destination>/<path>                 # No such file or directory
  ```
- [ ] Only if you raised `backup_max_delete`: remove the line from `main.yml` in a PR of your own, merge it, and
  check it is back to `1000` after the next run.
  ```
  # new host (ssh <admin>@<host>)
  sudo systemctl start home-server-pull
  sudo grep '^BACKUP_MAX_DELETE=' /etc/home-server/backup.env   # BACKUP_MAX_DELETE=1000
  ```
