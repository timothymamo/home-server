# Open fail2ban-ui

Goal: fail2ban-ui's web UI open in the Mac's browser, through an SSH tunnel to the host, and closed again
afterwards. Why: fail2ban-ui has no login, so it has no Traefik route and answers only on the host's loopback,
reached through SSH ([security model](../design/security-model.md#exposure)). Nothing here opens it wider.

## Before you start

- [ ] ssh to the host works from the Mac with one key
  ([Set up the maintainer's workstation](set-up-the-maintainer-workstation.md#3-set-up-ssh)).
- [ ] In the host's shell over ssh (zsh), run `setopt interactivecomments` before you paste a block.

| Placeholder | What to type |
|---|---|
| `<admin>`, `<host>` | The host's admin user and name (`homeserver`) |
| `<host key>` | The file of the host login key's public key in `~/.ssh`, as the workstation guide names it |

## 1. Open the tunnel

- [ ] Open it, and keep this terminal open while you use the UI. With the host's block in `~/.ssh/config`:
  ```
  # Mac
  ssh -L 8095:127.0.0.1:8095 <admin>@<host>
  ```
  Without that block, and 1Password's agent holding many keys:
  ```
  # Mac
  ssh -o IdentitiesOnly=yes -i ~/.ssh/<host key>.pub -L 8095:127.0.0.1:8095 <admin>@<host>
  ```

- [ ] Only if the Mac's port 8095 is taken (`bind ... Address already in use`): use another local port, and
  that port in step 2.
  ```
  # Mac
  ssh -L 18095:127.0.0.1:8095 <admin>@<host>
  ```

## 2. Open the UI

- [ ] In the Mac's browser: `http://127.0.0.1:8095` (or `http://127.0.0.1:18095`). It shows the jails.

## 3. Optional: a tunnel without a shell

- [ ] A tunnel alone, no shell on the host (it prints nothing; it is open until Ctrl-C).
  ```
  # Mac
  ssh -N -L 8095:127.0.0.1:8095 <admin>@<host>
  ```

- [ ] Or one short command: add this block to `~/.ssh/config`, above `Host *`, then run `ssh -N <host>-f2b`.
  ```
  # Mac: ~/.ssh/config
  Host <host>-f2b
    HostName <host>
    User <admin>
    IdentitiesOnly yes
    IdentityFile ~/.ssh/<host key>.pub
    LocalForward 8095 127.0.0.1:8095
  ```

## 4. Close it

- [ ] End the ssh session (`exit`, or Ctrl-C for `-N`). `http://127.0.0.1:8095` no longer loads.

## If it does not load

- [ ] Check on the host that the container runs and its port is bound to loopback alone.
  ```
  # new host (ssh <admin>@<host>)
  sudo docker ps --filter name=fail2ban-ui --format '{{.Names}} {{.Status}}'   # fail2ban-ui Up ...
  sudo ss -ltnp | grep 8095                          # 127.0.0.1:8095 only, never 0.0.0.0 or *
  sudo docker logs fail2ban-ui --since 10m           # no error
  ```

- [ ] `channel ... open failed: connect failed: Connection refused` in the ssh terminal: the UI is not
  listening on the host; the checks above say why.
