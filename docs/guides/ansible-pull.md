# How ansible-pull runs

Goal: the host in step with `main`: a run started, its logs read, a failure recovered, a commit pinned and
unpinned, the host cut off. Why: [the ansible-pull flow](../design/ansible-pull-flow.md#every-run).

## Before you start

- [ ] The host is bootstrapped ([Bootstrap a host](bootstrap-a-host.md)).
- [ ] You can `ssh <admin>@<host>` and `sudo -i` there.
- [ ] In the Mac's terminal, run `setopt interactivecomments` (or put it in `~/.zshrc`).
- [ ] ssh to the host offers the host's key alone, so refused keys never count toward fail2ban's `sshd` jail
  ([why](../design/security-model.md)):
  ```
  # Mac: ~/.ssh/config
  Host <host>
    IdentitiesOnly yes
    IdentityFile <key file>
  ```
- [ ] The first run after #153's fix, on a host already deployed: start it from home or the LAN, or at the
  host's console, never over the VPN (it recreates the proxy stack, and the `sshd` jail can ban the VPN's
  shared address). Keep the console at hand. If your address is banned, from the console:
  ```
  # host console
  sudo docker exec fail2ban fail2ban-client set sshd unbanip <address>
  ```
  If fail2ban stopped at its first start:
  ```
  # new host (ssh <admin>@<host>)
  sudo docker logs fail2ban                        # the jail whose log file is missing
  sudo docker exec fail2ban fail2ban-client status
  sudo docker restart fail2ban                     # once that log file exists
  ```

| Placeholder | What to type |
|---|---|
| `<clone>` | Your clone of this repository on the Mac |
| `<admin>`, `<host>` | The admin user and the host's name (`homeserver`) |
| `<full sha>` | The full 40-character SHA of a commit on `main` you have checked: never a tag or a short SHA |
| `<command>` | The `ExecStart=` that `systemctl cat` prints, without `ExecStart=`: every line of it, each but the last ending in `\` |
| `<unit playbook>` | The value of the `Environment=HOME_SERVER_PLAYBOOK=` line `systemctl cat` prints |
| `<repo>`, `<ref>`, `<playbook>` | The values `pull.env` holds, the last line of each key |
| `<key file>` | The private key file, or 1Password's public key file, of the key the host accepts |
| `<address>` | The address fail2ban banned: yours, or the VPN's shared one |

## 1. Start a run

- [ ] Start one; a merged PR otherwise reaches the host within about half an hour.
  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  systemctl start home-server-pull        # applies only if main has a new commit
  systemctl start home-server-pull-full   # applies whatever changed
  ```

## 2. Check the runs

- [ ] Check the timers, the last runs and their stamps.
  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  systemctl list-timers 'home-server-pull*'                      # both pull timers, and their next runs
  journalctl -u home-server-pull -u home-server-pull-full -n 100 # the last runs' output
  cat /var/lib/home-server/last-success                          # the last successful run
  cat /var/lib/home-server/last-full-success                     # within the last day
  systemctl --failed                                             # no home-server-* unit
  ```

## 3. Change requirements.yml

- [ ] Add or bump the collection in a PR of its own, and merge it before the PR that uses it.
- [ ] Once a run after its merge succeeded, check the stamp and start a full run.
  ```
  # Mac
  cd <clone>
  git fetch origin
  git show origin/main:requirements.yml | shasum -a 256   # <64 hex characters>  -
  ```
  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  cat /var/lib/home-server/requirements.sha256   # the Mac's hash
  systemctl start home-server-pull-full
  journalctl -u home-server-pull-full -n 50      # succeeded
  ```

- [ ] Merge the PR that uses it.

## 4. When a run fails

- [ ] Read its output, from the failure mail or the journal. No mail before #6 is applied: `systemctl --failed`
  lists the run.
  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  systemctl --failed                          # the failed run: home-server-pull or home-server-pull-full
  journalctl -u home-server-pull -n 200       # the run's output, its failed task near the end
  journalctl -u home-server-pull-full -n 200  # the same, for the full run
  ```

- [ ] Fix it through a PR. Once it is merged, start a run.
  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  systemctl start home-server-pull
  journalctl -u home-server-pull -n 50   # succeeded
  ```

- [ ] If you cannot wait for the fix, pin the last good commit (step 5).

## 5. Pin a commit, and roll back

- [ ] Check the commit is on `main` and its SHA is full.
  ```
  # Mac
  cd <clone>
  git fetch origin
  printf '%s\n' '<full sha>' | grep -Eqx '[0-9a-f]{40}' && echo full-sha   # full-sha
  git merge-base --is-ancestor <full sha> origin/main && echo on-main     # on-main
  ```

- [ ] Pin it, exactly as below (no space around `=`, no quotes, Unix line ends), and start a full run. If the
  run refuses `pull.env`, fix the line it names
  ([the grammar](../design/ansible-pull-flow.md#the-pullenv-grammar)).
  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  sed -i 's|^HOME_SERVER_REF=.*|HOME_SERVER_REF=<full sha>|' /etc/home-server/pull.env
  cat /etc/home-server/pull.env       # HOME_SERVER_REPO=..., HOME_SERVER_REF=<full sha>, HOME_SERVER_PLAYBOOK=playbooks/site.yml
  systemctl start home-server-pull-full
  journalctl -u home-server-pull-full -n 50   # succeeded
  ```

- [ ] **GitHub**: roll back by reverting the PR on `main` (the merged PR's **Revert** button), or merge a fix;
  review and merge that PR.

- [ ] Once it is merged, set the ref back to `main` and start a full run.
  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  sed -i 's|^HOME_SERVER_REF=.*|HOME_SERVER_REF=main|' /etc/home-server/pull.env
  grep '^HOME_SERVER_REF=' /etc/home-server/pull.env   # HOME_SERVER_REF=main
  systemctl start home-server-pull-full
  journalctl -u home-server-pull-full -n 50            # succeeded
  ```

## 6. When ansible-pull itself is broken

- [ ] Pin the last good commit (step 5), over SSH.
- [ ] If its run fails too, run the full service's command by hand to see the error. Never source `pull.env`;
  type its values in.
  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  systemctl cat home-server-pull-full                       # the unit: its Environment= lines, EnvironmentFile=, ExecStart=
  export HOME_SERVER_PLAYBOOK='<unit playbook>'             # playbooks/site.yml unless reinstalling
  export SOPS_AGE_KEY_FILE=/etc/home-server/age.key         # the key's path, never the key
  export LC_ALL=C.UTF-8
  grep '^HOME_SERVER_' /etc/home-server/pull.env            # HOME_SERVER_REPO=<repo>, HOME_SERVER_REF=<ref>, maybe HOME_SERVER_PLAYBOOK=<playbook>
  export HOME_SERVER_REPO='<repo>'
  export HOME_SERVER_REF='<ref>'
  export HOME_SERVER_PLAYBOOK='<playbook>'                  # only if pull.env holds it
  <command>                                                 # the run's output, its error at the end
  ```

## 7. Cut the host off

- [ ] If you suspect `main` or one of its writers is compromised, stop the runs at once, or pin the last commit
  you trust (step 5); then investigate.
  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  systemctl disable --now home-server-pull.timer home-server-pull-full.timer
  systemctl list-timers 'home-server-pull*'   # 0 timers listed
  ```

- [ ] **GitHub**: check `main`'s protection again, as [Bootstrap a host](bootstrap-a-host.md#before-you-start)
  lists it ([preconditions](../design/security-model.md#trust-boundary-and-its-preconditions)).

- [ ] Only then turn the timers back on.
  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  systemctl enable --now home-server-pull.timer home-server-pull-full.timer
  systemctl list-timers 'home-server-pull*'   # both pull timers
  ```
