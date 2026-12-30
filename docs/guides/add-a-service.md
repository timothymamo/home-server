# Add a service to a stack

Goal: a new service running on the host from one stack's Compose file, tested first, reviewed and pulled by
the host. Why: [Compose stacks](../design/compose-stacks.md#adding-or-removing-a-service).

## Before you start

- [ ] The service needs no PRD of its own: it fits one of the four stacks (step 1), is reached only at home or
  over the VPN, and needs no `privileged`, host network, added capability or Docker socket. Otherwise write its
  PRD first (decisions D13 and D14 of the [design](../design/decisions.md#decisions-for-the-maintainer)).
- [ ] On the Mac: your clone of this repository, where `make check` runs, and Docker (`docker buildx`).
- [ ] In the Mac's terminal, run `setopt interactivecomments` (or put it in `~/.zshrc`).

| Placeholder | What to type |
|---|---|
| `<clone>` | Your clone of this repository on the Mac |
| `<stack>` | The stack from step 1 |
| `<service>` | The service's name in the Compose file |
| `<image>`, `<tag>`, `<digest>` | The image, its release tag, and the digest step 3 prints |
| `<path>` | The service's appdata folder under `${APPDATA}`, never empty |
| `<backup destination>` | The NAS folder the nightly backup copies `/srv/appdata` to (step 7 prints it) |
| `<kept folder>` | A new folder on the backup share, outside `<backup destination>`: `/mnt/nas/backup/<host folder>/kept-<service>`, where `<host folder>` is the folder that holds `<backup destination>` |
| `<count>` | The next multiple of 1000 strictly above the number step 7's `find` prints (2000 for 1001 to 1999, 3000 for 2000) |
| `<branch>` | Your branch: `feat/<issue>-<service>` |
| `<VARIABLE>` | A value the service reads from the stack's `.env` |
| `<admin>`, `<host>` | The admin user and the host's name (`homeserver`) |

## 1. Choose the stack

- [ ] Pick the stack it belongs to; one that fits none is a new stack, with a PRD of its own.

  | Stack | For |
  |---|---|
  | `proxy` | Reverse proxy, authentication, access control, remote access |
  | `monitoring` | Metrics, dashboards, uptime and speed checks |
  | `media` | Media servers and their automation, downloaders |
  | `home_automation` | Home Assistant and what talks to devices |

## 2. Write the test first

- [ ] Branch from `main`.
  ```
  # Mac
  cd <clone>
  git fetch origin
  git switch -c <branch> origin/main
  ```

- [ ] Add the service's assertions to the `compose_stacks` scenario: its raw Compose entry
  (`molecule/compose_stacks/tasks/<stack>_raw_compose.yml`), its `docker compose config` output
  (`<stack>_config.yml`) and its `.env` values (`<stack>_env.yml`); its made-up values in
  `inventories/example/`.
- [ ] Check it fails.
  ```
  # Mac
  make test SCENARIO=compose_stacks   # fails at the new assertions, and only there
  ```

## 3. Add it to the stack's Compose file

- [ ] Find the image's digest.
  ```
  # Mac
  docker buildx imagetools inspect <image>:<tag>   # Digest: sha256:<digest>
  ```

- [ ] Add it to `stacks/<stack>/compose.yaml`:
  - [ ] the image pinned by tag and digest, `<image>:<tag>@sha256:<digest>`, never `latest`;
  - [ ] data under `${APPDATA}/<path>`, media under `${MEDIA_ROOT}`; no literal host path;
  - [ ] any other host path or device as a variable of the
    [host-path allowlist](../design/compose-stacks.md#host-path-allowlist), read-only unless its row says
    otherwise;
  - [ ] a secret as a file (Compose `secrets:` or a `*_FILE` variable) where the image supports it;
  - [ ] `TZ=${TZ}`, and every other per-host value or secret as `${VARIABLE}`; no domain, address or secret;
  - [ ] the shared networks it needs (`proxy-net` to be routed by Traefik), `external: true`;
  - [ ] Traefik labels: entrypoint `web`, host `<service>.${HOME_DOMAIN}`, middleware `home-only@docker`, no
    Authelia ([exposure](../design/security-model.md#exposure));
  - [ ] no published port except on `127.0.0.1`;
  - [ ] `depends_on` only on services of the same stack.
  ```
  # Mac: stacks/monitoring/compose.yaml in <clone> (example)
  services:
    uptime:
      image: example/uptime:1.2.3@sha256:<digest>
      environment:
        - TZ=${TZ}
      volumes:
        - ${APPDATA}/uptime:/data
      networks:
        - proxy-net
      labels:
        - traefik.enable=true
        - traefik.http.routers.uptime.rule=Host(`uptime.${HOME_DOMAIN}`)
        - traefik.http.routers.uptime.entrypoints=web
        - traefik.http.routers.uptime.middlewares=home-only@docker
      restart: unless-stopped

  networks:
    proxy-net:
      external: true
  ```

- [ ] In the same PR: a row for `<path>` in the [appdata layout](../design/compose-stacks.md#appdata-layout) and
  in [#16](../../prds/16-cut-over-and-decommission.md)'s restore mapping; a row for each new host path or device
  in the [host-path allowlist](../design/compose-stacks.md#host-path-allowlist).

## 4. Add its variables

- [ ] Each variable, under `compose_stacks_env.<stack>` (a secret as a file: `compose_stacks_secret_files.<stack>`)
  in `inventories/example/host_vars/homeserver.yml`: a value that is neither secret nor real data as it is, a
  secret or a real value made up (`changeme`, `example.com`). Name each in the PR.
- [ ] Never touch an encrypted file in this PR. The host's `compose_stacks_env` and `compose_stacks_secret_files`
  are in `inventories/home/host_vars/homeserver/secrets.sops.yaml`, so after the merge add every host value,
  plain or secret, in your own commit, as [Add a secret](add-a-secret.md) says. Until it is merged, each run
  stops at `compose_stacks` with a message naming the stack and the missing key.

## 5. Check, open the PR and merge

- [ ] Run the checks, commit, push and open the PR.
  ```
  # Mac
  make check                                # passes, docker compose config on the stack included
  git add stacks/<stack>/ molecule/compose_stacks/tasks/<stack>_raw_compose.yml molecule/compose_stacks/tasks/<stack>_config.yml molecule/compose_stacks/tasks/<stack>_env.yml inventories/example/host_vars/homeserver.yml docs/design/compose-stacks.md prds/16-cut-over-and-decommission.md
  git status --short                        # only the files you changed, all staged: M or A in the first column, nothing in the second
  git commit -m 'feat(<stack>): add <service>'
  git push -u origin <branch>
  gh pr create --fill
  ```

- [ ] **GitHub**: once its checks pass, review and merge the PR.

## 6. Check it on the host

- [ ] Start a run (or wait for the next one), then check the container.
  ```
  # new host (ssh <admin>@<host>)
  sudo systemctl start home-server-pull
  sudo docker compose -p <stack> ps        # <service> running
  ```

## 7. Remove a service

- [ ] Branch from `main` (the first checkbox of step 2).
- [ ] In one PR, remove:
  - [ ] the service from `stacks/<stack>/compose.yaml`, and its assertions from the `compose_stacks` scenario's
    three files (step 2);
  - [ ] the keys only this service read from `compose_stacks_env.<stack>` (shared stack keys such as `TZ`
    stay), and its entry from `compose_stacks_secret_files.<stack>`, in
    `inventories/example/host_vars/homeserver.yml`;
  - [ ] its `<path>` row from the [appdata layout](../design/compose-stacks.md#appdata-layout) and from
    [#16](../../prds/16-cut-over-and-decommission.md)'s restore mapping, only if no other service uses that
    `<path>`;
  - [ ] each [host-path allowlist](../design/compose-stacks.md#host-path-allowlist) row only this service used.
- [ ] Check, open the PR and merge it as step 5 says (`git status --short`: also `D` in the first column). The
  host's next run removes the container.
- [ ] After the merge, remove the same keys and secret file entry from the host's encrypted file, in your own
  commit, with `sops edit` as [Add a secret](add-a-secret.md) says (steps 3 and 4).
- [ ] On the Mac, check no service on `main` still mounts `<path>`. If the check prints any line, stop here:
  copy and delete nothing, and keep `<path>`'s row in the appdata layout.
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
