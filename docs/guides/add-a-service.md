# Add a service to a stack

How a new service gets onto the host: a change to one stack's Compose file and its variables, tested, reviewed
and pulled by the host. Planned: the stacks arrive with #11 to #14, the deployer with
[#10](../../prds/10-docker-and-compose-deployer.md); the decision is
[ADR 0011](../adr/0011-deploy-one-compose-project-per-stack-with-ansible.md).

## 1. Choose the stack

| Stack | For |
|---|---|
| `proxy` | Reverse proxy, authentication, access control, remote access |
| `monitoring` | Metrics, dashboards, uptime and speed checks |
| `media` | Media servers and their automation, downloaders |
| `home_automation` | Home Assistant and what talks to devices |

A service that fits none of them is a new stack: a new folder under `stacks/` and an entry in
`compose_stacks_enabled`, which deserves its own PRD.

## 2. Add it to the stack's Compose file

In `stacks/<stack>/compose.yaml`:

- Pin the image by tag and digest (`<name>:<tag>@sha256:<digest>`, never `latest`); Renovate moves both from
  then on.
- Data under `${APPDATA}/<path>`, with `<path>` a row of the design's
  [appdata layout](../design/compose-stacks.md#appdata-layout) (a new service adds its row there, and to #16's restore
  mapping, in the same PR); media under `${MEDIA_ROOT}`. Any other host path or device must be a variable of
  the design's [host-path allowlist](../design/compose-stacks.md#host-path-allowlist), mounted read-only unless its row says
  otherwise (the one writable exception today is Plex's `PLEX_TRANSCODE_DIR`); a new one adds its row there
  in the same PR. No literal host path.
- A secret as a file (Compose `secrets:` or a `*_FILE` variable) where the image supports it, rather than an
  environment variable, which the Docker API shows to anything that can inspect the container.
- `TZ=${TZ}`, and every other per-host value or secret as `${VARIABLE}`; no domain, address or secret in the
  file.
- Join the shared networks it needs (`proxy-net` to be routed by Traefik), declared `external: true`.
- Traefik labels for its router on a name reached only at home or over the VPN: the HTTP entrypoint `web`,
  the host `<name>.${HOME_DOMAIN}` and the proxy stack's `home-only` IP allowlist middleware, no Authelia
  ([exposure](../design/security-model.md#exposure)). A service that must be reached from the internet
  without the VPN is a decision of its own: an HTTPS public name, Authelia, and a row in the exposure table,
  in its PRD. Publish no port except on `127.0.0.1` (this holds only on Docker Engine 28.0 or later, which
  the `docker` role pins).
- No `privileged`, host network, added capability or Docker socket unless its PRD says why (decisions D13 and
  D14 of the [design](../design/decisions.md#decisions-for-the-maintainer)).
- `depends_on` only on services of the same stack.

```yaml
# stacks/monitoring/compose.yaml (example)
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

## 3. Add its variables

- A value that is neither secret nor real data: in `inventories/home/` and `inventories/example/`, under
  `compose_stacks_env.<stack>`.
- A secret or a real value: the PR names it and adds a made-up value in `inventories/example/` for the tests;
  the maintainer adds the real value in the backend ([Add a secret](add-a-secret.md)). A PR never touches an
  encrypted file.

## 4. Test, review, merge

`make check` runs `docker compose config` on the stack with the example values in the `compose_stacks`
scenario. Open the PR; once you merge it, the host's next run (or `systemctl start home-server-pull`) creates
the container. Check it with `sudo docker compose -p <stack> ps` on the host.

## Removing a service

Delete it from the Compose file: the deployer runs Compose with `remove_orphans`, so the container goes on the
next run. Its data in `${APPDATA}` stays until you delete it.
