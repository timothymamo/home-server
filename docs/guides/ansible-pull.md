# How ansible-pull runs

Goal: the host in step with `main`: a run started, its logs read, a failure recovered, a commit pinned and
unpinned, the host cut off, a commit that does not verify handled, GitHub's signing key rotated. Why:
[the ansible-pull flow](../design/ansible-pull-flow.md#every-run) and its
[commit verification](../design/ansible-pull-flow.md#commit-verification).

What a verified commit proves: it was created on github.com (a merge, a web edit, or a commit any token holder or
App made through the API). It checks the ref's tip only, so an unsigned commit below a signed merge is applied
with it, and it does not replace `main`'s branch protection
([what it proves](../design/ansible-pull-flow.md#commit-verification)).

## Before you start

- [ ] The host is bootstrapped ([Bootstrap a host](bootstrap-a-host.md)).
- [ ] You can `ssh <admin>@<host>` and `sudo -i` there.
- [ ] In the Mac's terminal, run `setopt interactivecomments` (or put it in `~/.zshrc`).
- [ ] For step 9: `gpg` on the Mac (`brew install gnupg`).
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
| `<new fingerprint>`, `<old fingerprint>` | The full fingerprints (40 upper-case hex digits) of GitHub's new and former web-flow keys, as GitHub's announcement gives them |
| `<new key id>`, `<old key id>` | The last 16 digits of each fingerprint |
| `<new key file>` | The new key's file name under `roles/pull/files/`, such as `github-web-flow-2027.asc` |
| `<old key file>` | The former key's file there, such as `github-web-flow.asc` |
| `<branch>` | A branch of the rotation's issue, `chore/<issue>-<slug>` |
| `<merge sha>` | The full 40-character SHA of the rotation PR's merge commit, from the merged PR's page |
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

- [ ] If the mail or the journal says `Failed to verify GPG signature of commit/tag`, go to step 8.
- [ ] Otherwise fix it through a PR. Once it is merged, start a run.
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
- [ ] If its run fails too, run the full service's command by hand to see the error, from `/`, never from
  inside the checkout: Ansible would read the checkout's `ansible.cfg` before the commit is verified
  ([working directory](../design/ansible-pull-flow.md#commit-verification)). Never source `pull.env`; type its
  values in.
  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  systemctl cat home-server-pull-full                       # the unit: its Environment= lines, EnvironmentFile=, ExecStart=
  export HOME_SERVER_PLAYBOOK='<unit playbook>'             # playbooks/site.yml unless reinstalling
  export SOPS_AGE_KEY_FILE=/etc/home-server/age.key         # the key's path, never the key
  export GNUPGHOME=/etc/home-server/gnupg                   # the keyring --verify-commit uses
  export LC_ALL=C.UTF-8
  grep '^HOME_SERVER_' /etc/home-server/pull.env            # HOME_SERVER_REPO=<repo>, HOME_SERVER_REF=<ref>, maybe HOME_SERVER_PLAYBOOK=<playbook>
  export HOME_SERVER_REPO='<repo>'
  export HOME_SERVER_REF='<ref>'
  export HOME_SERVER_PLAYBOOK='<playbook>'                  # only if pull.env holds it
  cd /                                                      # never inside the checkout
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

## 8. When a commit does not verify

No playbook ran: the host stays at the last commit it applied, and every run fails until the ref's tip verifies.

- [ ] Read the refused commit and its signature.
  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  git -C /var/lib/home-server/checkout log -1 --format='%H %an %s'   # the commit the mail names
  GNUPGHOME=/etc/home-server/gnupg git -C /var/lib/home-server/checkout verify-commit --raw HEAD
  # GOODSIG and VALIDSIG: it verifies now (a key installed since); start a run
  # NO_PUBKEY <key id>: signed by a key the keyring lacks
  # BADSIG, or no [GNUPG:] line at all: altered, or not signed: not created on github.com
  gpg --homedir /etc/home-server/gnupg --with-colons --list-keys |
    awk -F: '$1 == "pub" { p = 1; next } $1 == "sub" { p = 0 } $1 == "fpr" && p { print $10; p = 0 }'   # the keyring's primary fingerprints alone, one per line
  ```

- [ ] `NO_PUBKEY` with GitHub's new key id, after GitHub announced a new web-flow key: step 9, "If the switch
  was missed".
- [ ] Any other case: treat it as a compromise of `main` or of a writer. Cut the host off (step 7), then read the
  commit on the Mac.
  ```
  # Mac
  cd <clone>
  git fetch origin
  git log -5 --format='%H %GK %an %s' origin/main   # %GK: the signing key id, empty when unsigned
  ```

## 9. Rotate GitHub's signing key

When GitHub announces a new web-flow key, before it switches.

- [ ] Fetch the key file and export the new key alone, on the Mac.
  ```
  # Mac
  cd <clone>
  git switch -c <branch> origin/main
  mkdir -m 0700 /tmp/web-flow-gnupg
  curl -fsSL https://github.com/web-flow.gpg | gpg --homedir /tmp/web-flow-gnupg --import
  gpg --homedir /tmp/web-flow-gnupg --list-keys   # <new fingerprint> among them, as GitHub's announcement gives it
  gpg --homedir /tmp/web-flow-gnupg --armor --export-options export-minimal \
    --export <new fingerprint> > roles/pull/files/<new key file>
  rm -r /tmp/web-flow-gnupg
  ```

- [ ] Pin both fingerprints, in the same order, in `pull_verify_key_fingerprint` of
  `roles/pull/defaults/main.yml` and in `verify_key_fingerprints` of `bootstrap/bootstrap.sh`; open the PR, review
  and merge it while GitHub still signs with the old key.
- [ ] After its run, check the keyring holds both.
  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  gpg --homedir /etc/home-server/gnupg --with-colons --list-keys | grep '^fpr'   # <old fingerprint> and <new fingerprint>
  ```

- [ ] Once a merge signed by the new key has applied, remove `<old key file>` and `<old fingerprint>` from both
  lists in a second PR; after its run, check the keyring holds `<new fingerprint>` alone.

If the switch was missed (step 8 found `NO_PUBKEY <new key id>`):

- [ ] Find the last commit on `main` signed by the old key.
  ```
  # Mac
  cd <clone>
  git fetch origin
  git log --first-parent --format='%H %GK %s' origin/main | grep -m 1 ' <old key id> '   # <full sha> <old key id> ...
  ```

- [ ] Pin it on the host (step 5) and check its full run succeeds.
- [ ] Add the new key by the PR above (both fingerprints pinned) and merge it. Its merge commit's full SHA, from
  the merged PR's page, is `<merge sha>`.
- [ ] Install the new key by hand from that merge commit, and check the printed fingerprint against
  `<new fingerprint>` as GitHub's announcement gives it, read in your browser, never against one printed from the
  file. Then unpin.
  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  git -C /var/lib/home-server/checkout fetch --quiet origin
  git -C /var/lib/home-server/checkout show <merge sha>:roles/pull/files/<new key file> > /root/new-key.asc
  gpg --homedir /etc/home-server/gnupg --with-colons --show-keys /root/new-key.asc |
    awk -F: '$1 == "pub" { p = 1; next } $1 == "sub" { p = 0 } $1 == "fpr" && p { print $10; p = 0 }'   # <new fingerprint> alone, one line
  gpg --homedir /etc/home-server/gnupg --import /root/new-key.asc
  rm /root/new-key.asc
  sed -i 's|^HOME_SERVER_REF=.*|HOME_SERVER_REF=main|' /etc/home-server/pull.env
  systemctl start home-server-pull-full
  journalctl -u home-server-pull-full -n 50   # succeeded
  ```

## 10. Apply one commit without verification

Only when no key you can install verifies a commit you must apply, and only a commit you have checked on the Mac
(step 5's checks). One run, under the runs' lock, without `--verify-commit`; every later run verifies again, and
fails while the pin holds that commit.

- [ ] Pin the commit with step 5's `sed` line and the `grep` below only, not its full run (which would fail
  verification), then run the full service's command once without `--verify-commit`.
  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  sed -i 's|^HOME_SERVER_REF=.*|HOME_SERVER_REF=<full sha>|' /etc/home-server/pull.env
  grep '^HOME_SERVER_REF=' /etc/home-server/pull.env   # HOME_SERVER_REF=<full sha>
  systemd-run --unit=home-server-pull-unverified --wait --pipe --collect \
    -p Environment=HOME_SERVER_PLAYBOOK=playbooks/site.yml \
    -p EnvironmentFile=/etc/home-server/pull.env \
    -p RuntimeDirectory=home-server -p RuntimeDirectoryMode=0700 -p RuntimeDirectoryPreserve=yes \
    -p Environment=SOPS_AGE_KEY_FILE=/etc/home-server/age.key \
    -p Environment=GNUPGHOME=/etc/home-server/gnupg \
    -p Environment=LC_ALL=C.UTF-8 \
    -p WorkingDirectory=/ \
    /usr/bin/flock /run/home-server/pull.lock /opt/home-server/venv/bin/ansible-pull \
    --url '${HOME_SERVER_REPO}' --checkout '${HOME_SERVER_REF}' --full \
    --directory /var/lib/home-server/checkout \
    --inventory inventories/home/hosts.yml --limit homeserver \
    '${HOME_SERVER_PLAYBOOK}'
  ```

- [ ] Unpin (step 5's last step) once a commit that verifies is on `main`. Until then the timers' runs fail and
  notify: stop the timers (step 7) if that will take long, and turn them back on when you unpin.
