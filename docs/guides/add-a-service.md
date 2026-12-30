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

- [ ] A value that is neither secret nor real data: under `compose_stacks_env.<stack>` in `inventories/home/`
  and `inventories/example/`.
- [ ] A secret or a real value: a made-up value in `inventories/example/` only (`changeme`, `example.com`); name
  it in the PR. Never touch an encrypted file; after the merge, add the real value as
  [Add a secret](add-a-secret.md) says.

## 5. Check, open the PR and merge

- [ ] Run the checks, commit, push and open the PR.
  ```
  # Mac
  make check                                # passes, docker compose config on the stack included
  git add stacks/<stack>/compose.yaml molecule/compose_stacks/tasks/<stack>_raw_compose.yml molecule/compose_stacks/tasks/<stack>_config.yml molecule/compose_stacks/tasks/<stack>_env.yml inventories/example/host_vars/homeserver.yml docs/design/compose-stacks.md prds/16-cut-over-and-decommission.md
  git add inventories/home/<the file you changed>   # only if step 4 changed one
  git status --short                        # only the files you changed, all staged (M in the first column)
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

- [ ] Delete it from `stacks/<stack>/compose.yaml`, with its test assertions, in a PR as steps 2 to 5. In the
  same PR, remove its `<path>` row from the [appdata layout](../design/compose-stacks.md#appdata-layout) and
  from [#16](../../prds/16-cut-over-and-decommission.md)'s restore mapping, and any host-path allowlist row only
  it used. The host's next run removes the container.
- [ ] Once the container is gone, check `<path>` is the service's own folder. `<path>` is never empty.
  ```
  # new host (ssh <admin>@<host>)
  sudo docker compose -p <stack> ps                       # no <service>
  sudo ls -ld /srv/appdata/<path>                         # the service's own folder, never /srv/appdata itself
  ```
- [ ] Only if you may want the data again: check the last NAS backup holds it, and copy it elsewhere on the
  NAS; the next backup removes it from the backup folder.
  ```
  # new host (ssh <admin>@<host>)
  sudo grep '^BACKUP_DESTINATION=' /etc/home-server/backup.env   # BACKUP_DESTINATION=<backup destination>
  sudo ls -la <backup destination>/<path>                 # the service's files, as of the last backup
  ```
- [ ] Delete it.
  ```
  # new host (ssh <admin>@<host>)
  sudo rm -r -- /srv/appdata/<path>
  sudo ls -ld /srv/appdata/<path>                         # No such file or directory
  ```
