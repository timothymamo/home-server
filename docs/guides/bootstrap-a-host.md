# Bootstrap a host

Goal: a freshly installed host that applies this repository to itself with ansible-pull, from where
[Install Debian on the host](install-debian.md) ends. Why:
[the ansible-pull flow](../design/ansible-pull-flow.md#bootstrap-once-per-install-by-the-maintainer).

## Before you start

- [ ] **GitHub**: `main`'s ruleset and settings hold the
  [trust boundary](../design/security-model.md#trust-boundary-and-its-preconditions): a pull request with an
  approving review; `require_last_push_approval` on; force-pushes and deletions blocked; no App, bot or agent
  account can bypass it or push to `main` (your own bypass, if any, "for pull requests only", D17);
  `.github/CODEOWNERS` names you for `bootstrap/`, `roles/pull/`, `ansible.cfg`, `requirements.yml`,
  `inventories/home/`, `.sops.yaml` and `*.sops.yaml`, with a code owner's review required; Renovate does not
  automerge.
- [ ] The host is installed ([Install Debian on the host](install-debian.md), steps 1 to 9): host key checked,
  `/root/bootstrap.sh` downloaded by `<sha>`, on a reinstall `/etc/home-server/age.key` in place.
- [ ] The host reaches GitHub over HTTPS.
- [ ] On the Mac: `op` signed in, `age`, the pinned `sops` ([Add a secret](add-a-secret.md#1-set-up-your-mac)).
- [ ] In the Mac's terminal, run `setopt interactivecomments` (or put it in `~/.zshrc`).
- [ ] A reinstall: a recent last backup on the NAS, and a snapshot or copy of the backup share taken on the NAS.

| Placeholder | What to type |
|---|---|
| `<clone>` | Your clone of this repository on the Mac |
| `<sha>` | The full commit SHA in the preseed's `sha=` |
| `<installed sha>` | The commit `bootstrap.sh` prints as `installed commit:` |
| `<sha to run>` | The full SHA of the reviewed commit on `main` the first run should check out |
| `<admin>`, `<host>` | The admin user and the host's name (`homeserver`) |
| `<age identity item>`, `<vault>` | The 1Password item and vault for the host's age identity |
| `<snapshot>` | The snapshot or copy of the backup share, as the host sees it (a reinstall) |

## 1. Log in and become root

- [ ] Log in, then `sudo -i` with the password whose hash is in the preseed.
  ```
  # Mac
  ssh <admin>@<host>
  ```
  ```
  # new host (ssh <admin>@<host>)
  sudo -i
  ```

## 2. Check the bootstrap script

- [ ] Check `<sha>` is on `main` and hash its script.
  ```
  # Mac
  cd <clone>
  git fetch origin
  git merge-base --is-ancestor <sha> origin/main && echo on-main   # prints on-main
  git show <sha>:bootstrap/bootstrap.sh | shasum -a 256
  ```

- [ ] Compare the host's copy and read it; never pipe it into a shell. Only if the preseed did not download it,
  run the `curl` first.
  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  curl -fsSLo /root/bootstrap.sh \
    https://raw.githubusercontent.com/timothymamo/home-server/<sha>/bootstrap/bootstrap.sh   # only if missing
  sha256sum /root/bootstrap.sh     # the Mac's hash
  less /root/bootstrap.sh
  ```

## 3. Run the bootstrap script

- [ ] Optional: pin `<sha>` ([ansible-pull](ansible-pull.md#5-pin-a-commit-and-roll-back)); the line exactly as
  below, no spaces or quotes. A new identity is registered only in step 4's merge commit: step 4 moves this pin
  to that commit before its second run.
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

- [ ] If it stops naming a path, fix it and run it again:
  - `/etc/home-server`: a folder, `chown root:root`, `chmod 0700`.
  - `/etc/home-server/age.key`: a regular file, `chown root:root`, `chmod 0400`.
  - `/usr/local/bin/sops` a folder or symlink: move it away.
  - `pull.env`: the line exactly as above.
- [ ] If it stops naming a commit-signing key (`not pinned`, `in no key file`, `holds a secret key` or `holds no
  public key`), the checkout does not match the script: compare `installed commit:` with your clone (next check)
  and the script's hash again (step 2). Never edit the script's pinned fingerprints to get past it.
- [ ] If it stops with `does not verify`, nothing was installed from the checkout: follow
  [ansible-pull, step 8](ansible-pull.md#8-when-a-commit-does-not-verify) on the commit it names.
- [ ] If `installed commit: <installed sha>` differs from `<sha>`, check it and read the change.
  ```
  # Mac
  cd <clone>
  git fetch origin
  git merge-base --is-ancestor <installed sha> origin/main && echo on-main   # prints on-main
  git show <installed sha>:bootstrap/bootstrap.sh | shasum -a 256
  git diff <sha> <installed sha>
  ```

- [ ] Note the public key it prints (`age1...`). Its last line names your one next step: the script looks for
  that key among the recipients of the checked-out `.sops.yaml`.
  - **Registered** (a reinstall with the host's copied identity), `next: this public key is a recipient in
    the checkout's .sops.yaml already`: it names `bash /root/bootstrap.sh --pull`, or `--pull --host-only` at
    a cut-over or a reinstall that restores the services' data. Skip step 4; go to step 5.
  - **Not registered** (a new host, or an identity it generated), `next: this public key is not a recipient in
    the checkout's .sops.yaml`: it says to back up the identity and register it first, then to run this first
    step again, which then names the registered step. Step 4, then step 5.

## 4. Back up and register a new age identity

Only when step 3's last line says the public key is not registered yet.

- [ ] Stream it through the host's memory into 1Password, never to the terminal, a clipboard or a file; on any
  failure, `rm -f /dev/shm/age.key` (or reboot) and redo this checkbox.
  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  rm -f /dev/shm/age.key
  install -o <admin> -g <admin> -m 0400 /etc/home-server/age.key /dev/shm/age.key
  ```
  ```
  # Mac
  ssh <admin>@<host> 'cat /dev/shm/age.key' \
    | op document create - --file-name age.key --title '<age identity item>' --vault '<vault>'
  ```
  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  rm -f /dev/shm/age.key
  ```

- [ ] Check the copy; on any other output, delete the item and store it again.
  ```
  # Mac
  op document get '<age identity item>' --vault '<vault>' | age-keygen -y   # the public key bootstrap.sh printed
  ```

- [ ] Register it: the public key in `.sops.yaml`, `sops updatekeys` every `inventories/home/*.sops.yaml`, a signed commit of
  your own, merged once its checks pass ([Add a secret](add-a-secret.md#7-add-or-replace-a-recipient)).

- [ ] Pinned in step 3 only: pin the registration's merge commit, or delete `pull.env` to track `main`; the
  first step checks out the pinned commit, whose `.sops.yaml` would lack the key.
  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  sed -i 's|^HOME_SERVER_REF=.*|HOME_SERVER_REF=<registration merge sha>|' /etc/home-server/pull.env
  grep '^HOME_SERVER_REF=' /etc/home-server/pull.env
  ```

- [ ] Run the first step again: it keeps the identity, checks out the merged `.sops.yaml` and names the next step.
  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  bash /root/bootstrap.sh
  # last line: bootstrap.sh: next: this public key is a recipient in the checkout's .sops.yaml already, ...
  # Run: bash /root/bootstrap.sh --pull, or ...
  ```

## 5. Run the first ansible-pull

- [ ] Optional: pin the commit to run, checked as in step 3 (a new identity: step 4's merge commit or later).
  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  sed -i 's|^HOME_SERVER_REF=.*|HOME_SERVER_REF=<sha to run>|' /etc/home-server/pull.env
  grep '^HOME_SERVER_REF=' /etc/home-server/pull.env
  ```

- [ ] Run the command step 3's last line named, only after step 3's run has ended (else it stops with `run the
  first step first`); check its first line, `this run checks out HOME_SERVER_REF=...`, then its output.
  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  bash /root/bootstrap.sh --pull               # a new host
  bash /root/bootstrap.sh --pull --host-only   # a reinstall or the cut-over: the host play only
  # last line: bootstrap.sh: the first run is done: the pull timers keep the host in step from now on
  ```

- [ ] If it fails with `Failed to verify GPG signature of commit/tag`, the commit it checked out was not signed
  by a key in the host's keyring (or was altered): follow [ansible-pull, step 8](ansible-pull.md#8-when-a-commit-does-not-verify) before anything else.

## 6. Restore the appdata

A reinstall only; the cut-over follows [Cut over from the old setup](cut-over.md), steps 9 to 17, instead.

- [ ] Restore from `<snapshot>` ([appdata layout](../design/compose-stacks.md#appdata-layout)), never with `cp`,
  `rsync` or `chown -R`; then set the whole playbook (never delete the line), remove the marker, start a full run.
  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  /usr/local/sbin/home-server-restore <snapshot>
  sed -i 's|^HOME_SERVER_PLAYBOOK=.*|HOME_SERVER_PLAYBOOK=playbooks/site.yml|' /etc/home-server/pull.env
  grep '^HOME_SERVER_PLAYBOOK=' /etc/home-server/pull.env   # HOME_SERVER_PLAYBOOK=playbooks/site.yml
  rm /etc/home-server/restore-pending
  systemctl start home-server-pull-full
  ```

## 7. Check the result

- [ ] Check the timers, the runs and the folders.
  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  systemctl list-timers 'home-server-*'                       # both timers
  journalctl -u home-server-pull -u home-server-pull-full -n 50   # succeeded
  stat -c '%U %a %n' /etc/home-server /etc/home-server/gnupg /var/lib/home-server/checkout /opt/home-server /run/home-server
  # root 700, root 700, root 700, root 755, root 700
  ```

- [ ] From now on, change the host only through a PR ([How ansible-pull runs](ansible-pull.md)).
