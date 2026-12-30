# Bootstrap a host

Goal: a freshly installed host that applies this repository to itself with ansible-pull. It starts where
[Install Debian on the host](install-debian.md) ends. What each step does and why:
[the ansible-pull flow](../design/ansible-pull-flow.md#bootstrap-once-per-install-by-the-maintainer).

## Before you start

- [ ] **GitHub**, `main`'s ruleset and settings, as the
  [trust boundary](../design/security-model.md#trust-boundary-and-its-preconditions) lists: a pull request
  with an approving review required; `require_last_push_approval` on; force-pushes and deletions blocked; no
  App, bot or agent account can bypass the rule or push to `main` (your own bypass, if any, "for pull requests
  only", D17); `.github/CODEOWNERS` names you for `bootstrap/`, `roles/pull/`, `ansible.cfg`,
  `requirements.yml`, `inventories/home/`, `.sops.yaml` and `*.sops.yaml`, with a code owner's review
  required; Renovate does not automerge.
- [ ] The host is installed from the preseed ([Install Debian on the host](install-debian.md), steps 1 to 9):
  its host key checked on the console, `/root/bootstrap.sh` downloaded by `<sha>`, and, on a reinstall, its
  age identity in `/etc/home-server/age.key`.
- [ ] The host reaches GitHub over HTTPS.
- [ ] On the Mac: `op` signed in, `age`, and the pinned `sops` ([Add a secret](add-a-secret.md#your-own-machine)).
- [ ] A reinstall: the last backup on the NAS is recent, and you have a snapshot or copy of the backup share,
  taken on the NAS (step 6 restores from it).

| Placeholder | What to type |
|---|---|
| `<clone>` | Your clone of this repository on the Mac |
| `<sha>` | The full commit SHA in the preseed's `sha=` |
| `<installed sha>` | The commit `bootstrap.sh` prints as `installed commit:` |
| `<admin>`, `<host>` | The admin user and the host's name (`homeserver`) |
| `<age identity item>`, `<vault>` | The 1Password item and vault for the host's age identity |
| `<snapshot>` | The snapshot or copy of the backup share, as the host sees it (a reinstall) |

## 1. Log in and become root

- [ ] Log in and `sudo -i` (the password whose hash is in the preseed).

  ```
  # Mac
  ssh <admin>@<host>
  ```

  ```
  # new host (ssh <admin>@<host>)
  sudo -i
  ```

## 2. Check the bootstrap script

- [ ] Check `<sha>` is on `main` and hash its script. It must print `on-main`.

  ```
  # Mac
  cd <clone>
  git fetch origin
  git merge-base --is-ancestor <sha> origin/main && echo on-main
  git show <sha>:bootstrap/bootstrap.sh | shasum -a 256
  ```

- [ ] Only if the preseed did not download it: download it by `<sha>`.

  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  curl -fsSLo /root/bootstrap.sh \
    https://raw.githubusercontent.com/timothymamo/home-server/<sha>/bootstrap/bootstrap.sh
  ```

- [ ] Check the host's copy has the same hash as the Mac's, and read it. Never pipe it into a shell.

  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  sha256sum /root/bootstrap.sh     # the same hash as the Mac's
  less /root/bootstrap.sh
  ```

## 3. Run the bootstrap script

- [ ] Optional: pin `<sha>`, so the script installs it and the timers stay on it until you set `main` again
  ([ansible-pull](ansible-pull.md#pin-a-commit-and-roll-back)). Exactly `HOME_SERVER_REF=` and the full SHA:
  no space around `=`, no quotes, no trailing space.

  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  install -d -o root -g root -m 0700 /etc/home-server
  echo 'HOME_SERVER_REF=<sha>' > /etc/home-server/pull.env
  ```

- [ ] Run it.

  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  bash /root/bootstrap.sh
  ```

- [ ] If it stops naming a path, fix that and run it again:
  - `/etc/home-server`: `chown root:root` and `chmod 0700` it (a folder, not a symlink or a file).
  - `/etc/home-server/age.key`: `chown root:root` and `chmod 0400` it (a regular file, not a symlink or a
    folder).
  - `/usr/local/bin/sops` a folder or a symlink: move it out of the way.
  - `pull.env`: write the line exactly as above.
- [ ] Compare `installed commit: <installed sha>` with `<sha>`. If it differs (unpinned `main` moved on),
  check `<installed sha>` the same way, and read what changed since `<sha>`. It must print `on-main`.

  ```
  # Mac
  cd <clone>
  git fetch origin
  git merge-base --is-ancestor <installed sha> origin/main && echo on-main
  git show <installed sha>:bootstrap/bootstrap.sh | shasum -a 256
  git diff <sha> <installed sha>
  ```

- [ ] Note the public key it prints (`age1...`). It stops before any ansible-pull run.

## 4. Back up and register a new age identity

Only with an identity `bootstrap.sh` generated (on a rerun, the one it kept). A copied identity that is
already a recipient: skip to step 5. In this order.

- [ ] Put a copy your admin user can read in the host's memory.

  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  rm -f /dev/shm/age.key
  install -o <admin> -g <admin> -m 0400 /etc/home-server/age.key /dev/shm/age.key
  ```

- [ ] Stream it into 1Password (never to the terminal, a clipboard or a file).

  ```
  # Mac
  ssh <admin>@<host> 'cat /dev/shm/age.key' \
    | op document create - --file-name age.key --title '<age identity item>' --vault '<vault>'
  ```

- [ ] Remove the memory copy.

  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  rm -f /dev/shm/age.key
  ```

  If any of it failed: run `rm -f /dev/shm/age.key` on the host (or reboot it), then start this step again.
- [ ] Check the copy: it must print the public key `bootstrap.sh` printed. Anything else, or a failure:
  delete the item and store it again.

  ```
  # Mac
  op document get '<age identity item>' --vault '<vault>' | age-keygen -y
  ```

- [ ] Register it: add the public key to `.sops.yaml`, `sops updatekeys` every `*.sops.yaml`, in a signed
  commit of your own, and merge it once its checks pass
  ([Add a secret](add-a-secret.md#add-or-replace-a-recipient)).

## 5. Run the first ansible-pull

- [ ] Optional: pin the commit to run, after checking it as in step 3: with a new identity, the merge commit
  of step 4 (or a later one).

  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  sed -i 's|^HOME_SERVER_REF=.*|HOME_SERVER_REF=<sha to run>|' /etc/home-server/pull.env
  grep '^HOME_SERVER_REF=' /etc/home-server/pull.env
  ```

- [ ] Run it. Check the `this run checks out HOME_SERVER_REF=...` line it prints first, then read its
  output: a failure is usually the key, the network, or a value missing from the secrets.

  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  bash /root/bootstrap.sh --pull               # a new host
  bash /root/bootstrap.sh --pull --host-only   # a reinstall: the host play only, no stack yet
  ```

## 6. Restore the appdata

A reinstall only. For the cut-over, follow [Cut over from the old setup](cut-over.md), steps 9 to 17,
instead.

- [ ] Restore `/srv/appdata` from `<snapshot>`, path for path
  ([appdata layout](../design/compose-stacks.md#appdata-layout)). Never with `cp`, `rsync` or `chown -R`.

  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  /usr/local/sbin/home-server-restore <snapshot>
  ```

- [ ] Switch to the whole playbook (set the line, never delete it), remove the marker, and start a full run.

  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  sed -i 's|^HOME_SERVER_PLAYBOOK=.*|HOME_SERVER_PLAYBOOK=playbooks/site.yml|' /etc/home-server/pull.env
  grep '^HOME_SERVER_PLAYBOOK=' /etc/home-server/pull.env   # HOME_SERVER_PLAYBOOK=playbooks/site.yml
  rm /etc/home-server/restore-pending
  systemctl start home-server-pull-full
  ```

## 7. Check the result

- [ ] The timers are listed, the runs succeeded, and the folders are `root 700`, `root 700`, `root 755`,
  `root 700`.

  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  systemctl list-timers 'home-server-*'
  journalctl -u home-server-pull -u home-server-pull-full -n 50
  stat -c '%U %a %n' /etc/home-server /var/lib/home-server/checkout /opt/home-server /run/home-server
  ```

- [ ] From now on, change the host only through a PR ([How ansible-pull runs](ansible-pull.md)).
