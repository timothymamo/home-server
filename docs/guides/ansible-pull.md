# How ansible-pull runs

Goal: the host in step with `main`: a run started, its logs read, a failure recovered, a commit pinned and
unpinned, the host cut off. Why: [the ansible-pull flow](../design/ansible-pull-flow.md#every-run).

## Before you start

- [ ] The host is bootstrapped ([Bootstrap a host](bootstrap-a-host.md)).
- [ ] You can `ssh <admin>@<host>` and `sudo -i` there.
- [ ] In the Mac's terminal, run `setopt interactivecomments` (or put it in `~/.zshrc`).

| Placeholder | What to type |
|---|---|
| `<clone>` | Your clone of this repository on the Mac |
| `<admin>`, `<host>` | The admin user and the host's name (`homeserver`) |
| `<full sha>` | The full 40-character SHA of a commit on `main` you have checked: never a tag or a short SHA |
| `<pr>` | The number of the PR to fix or revert |
| `<command>` | What `systemctl cat` prints after `ExecStart=`, on one line |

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
  systemctl list-timers 'home-server-*'                          # both pull timers, and their next runs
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
  git show origin/main:requirements.yml | shasum -a 256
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
  systemctl --failed
  journalctl -u home-server-pull -n 200
  journalctl -u home-server-pull-full -n 200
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
  git merge-base --is-ancestor <full sha> origin/main && echo on-main   # on-main
  git rev-parse --verify '<full sha>^{commit}'                         # <full sha>, 40 characters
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
- [ ] If its run fails too, run the service's command by hand to see the error.
  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  systemctl cat home-server-pull | grep -E '^(Environment|EnvironmentFile|ExecStart)='
  set -a; . /etc/home-server/pull.env; set +a
  export LC_ALL=C.UTF-8
  <command>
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
