# Add a secret

Goal: a new secret, or a real value kept out of git in plain text, encrypted with SOPS and age and applied by
the host's next ansible-pull run. Why: [secrets](../design/secrets.md#the-maintainers-procedure).

## Before you start

- [ ] The variable is named by an agents' PR, open or merged, with a made-up value in `inventories/example/`.
  Your encrypted commit may merge before that PR: the host accepts a value no stack or role reads yet.
- [ ] Do every step yourself; never hand an agent `.sops.yaml`, a `*.sops.yaml`, a decryption or a real value.
- [ ] **GitHub**: your account has 2FA on, and no classic personal access token with `repo` scope sits on a
  shared machine.
- [ ] **GitHub**: a key (SSH or GPG) is registered on your account as a signing key, and git on the Mac signs
  with it ([Set up the maintainer's workstation](set-up-the-maintainer-workstation.md)).
- [ ] On the Mac: Homebrew, `op` signed in, your clone of this repository.
- [ ] In the Mac's terminal, run `setopt interactivecomments` (or put it in `~/.zshrc`); in the host's shell
  over ssh (zsh), run it too before you paste a block.

| Placeholder | What to type |
|---|---|
| `<clone>` | Your clone of this repository on the Mac |
| `<sops version>` | The value of `sops_version` in `bootstrap/bootstrap.sh` (`v3.13.3`) |
| `<arch>` | The Mac's architecture: `arm64` when `uname -m` prints `arm64` (Apple silicon), `amd64` when it prints `x86_64` (Intel) |
| `<service pr>` | The number of the agents' PR that names the variable |
| `<variable>` | The variable's name, as `inventories/example/` holds it |
| `<stack>` | For a stack's variable, the stack whose `compose_stacks_env` holds it |
| `<short-name>` | A name for your branch (`add-duckdns-token`), a new one for each branch |
| `<pr>` | The number of the PR you open |
| `<head sha>` | The last SHA the latest comparison in step 4 printed: the head of your branch |
| `<file>` | One file at a time: each file a merge left in conflict, or, in the recipients check, each `inventories/home/*.sops.yaml` |
| `<merged at>` | When the PR merged, as `gh pr view <pr> --json mergedAt --jq .mergedAt` prints it |
| `<my age identity item>`, `<age identity item>`, `<vault>` | The 1Password items for your age identity and the host's, and their vault |
| `<admin>`, `<host>` | The admin user and the host's name (`homeserver`) |

## 1. Set up your Mac

Once per Mac.

- [ ] Install age, and download the pinned `sops` for your Mac's architecture from its release.
  ```
  # Mac
  brew install age
  uname -m                                               # arm64 or x86_64: <arch> is arm64 or amd64
  grep '^sops_version=' <clone>/bootstrap/bootstrap.sh   # sops_version="<sops version>"
  mkdir -p ~/sops-<sops version> && cd ~/sops-<sops version>
  curl -fLO https://github.com/getsops/sops/releases/download/<sops version>/sops-<sops version>.darwin.<arch>
  curl -fLO https://github.com/getsops/sops/releases/download/<sops version>/sops-<sops version>.checksums.txt
  ```

- [ ] Check the download against the SHA-256 the repository pins for it (`sops_sha256_darwin_<arch>` in
  `bootstrap/bootstrap.sh`) and against the release's `checksums.txt`, and install it only if both match; on any
  other result, stop and delete the download.
  ```
  # Mac
  cd ~/sops-<sops version>
  pin="$(sed -n 's/^sops_sha256_darwin_<arch>="\([0-9a-f]\{64\}\)"$/\1/p' <clone>/bootstrap/bootstrap.sh)"
  echo "${pin}"                                          # 64 hex characters, nothing else
  grep -qx "${pin}  sops-<sops version>.darwin.<arch>" sops-<sops version>.checksums.txt && echo listed   # listed
  sudo install -d -m 0755 /usr/local/bin
  echo "${pin}  sops-<sops version>.darwin.<arch>" | shasum -a 256 -c && sudo install -m 0755 sops-<sops version>.darwin.<arch> /usr/local/bin/sops   # sops-<sops version>.darwin.<arch>: OK
  sops --version --disable-version-check                 # sops <sops version>, without the v
  ```

- [ ] A `sops` you installed before: check it against the pin, and on any other result install it again with
  the two checkboxes above. One from the release's universal `sops-<sops version>.darwin` never matches the
  per-architecture pin: install it again with the two checkboxes above, without checking it first.
  ```
  # Mac
  pin="$(sed -n 's/^sops_sha256_darwin_<arch>="\([0-9a-f]\{64\}\)"$/\1/p' <clone>/bootstrap/bootstrap.sh)"
  echo "${pin}  /usr/local/bin/sops" | shasum -a 256 -c  # /usr/local/bin/sops: OK
  ```

- [ ] Only if you have no age identity yet: generate an X25519 one where `sops` reads it on macOS. If
  `age-keygen` refuses `-pq=false` (age 1.2), run it without the flag. On `not an X25519 key`, delete the file
  and run the block again.
  ```
  # Mac
  mkdir -p ~/Library/Application\ Support/sops/age
  (umask 077 && age-keygen -pq=false -o ~/Library/Application\ Support/sops/age/keys.txt)   # Public key: age1...
  age-keygen -y ~/Library/Application\ Support/sops/age/keys.txt | grep -Eqx 'age1[qpzry9x8gf2tvdw0s3jn54khce6mua7l]{58}' && echo ok || echo 'not an X25519 key'   # ok
  ```

- [ ] Back it up in 1Password and check the copy; on any other output, delete the item and store it again.
  ```
  # Mac
  op document create ~/Library/Application\ Support/sops/age/keys.txt --file-name keys.txt --title '<my age identity item>' --vault '<vault>'
  op document get '<my age identity item>' --vault '<vault>' | age-keygen -y   # your public key, age1...
  ```

- [ ] A new identity: register its public key as a recipient ([step 7](#7-add-or-replace-a-recipient)).

- [ ] Sign every commit in your clone and turn on the repository's hooks; put no hook in `.git/hooks/`.
  ```
  # Mac
  cd <clone>
  git config commit.gpgsign true
  make git-hooks
  git config core.hooksPath                              # .githooks
  ```

## 2. Check the variable's name

- [ ] Check the agents' PR holds it in `inventories/example/` with a made-up value, whether it is open or
  merged.
  ```
  # Mac
  cd <clone>
  git fetch origin pull/<service pr>/head
  git grep -n '<variable>' FETCH_HEAD -- inventories/example/   # a made-up value: changeme, example.com, ...
  ```

- [ ] Check the name: a role's variable starts with the role's name (`mounts_smb_password`); a stack's sits
  under `compose_stacks_env.<stack>` (a secret file under `compose_stacks_secret_files.<stack>`), named as the
  Compose file reads it (`DUCKDNS_TOKEN`). `<stack>` is a stack's name, a lower-case letter or digit, then
  lower-case letters, digits, `_` and `-`, as the PR's `stacks/<stack>/` folder is named: the host refuses any
  other stack key, and stops every run at `compose_stacks` until it is fixed.
- [ ] An SSH public key (`ssh_authorized_keys`): stop here; it goes in plain text in `inventories/home/`, its
  comment removed, through a PR.
- [ ] A real value that is not a secret (the domain, the NAS's address, an e-mail address, the admin user's
  name): encrypt it like a secret, from step 3.

## 3. Encrypt the value

- [ ] Branch from `main`, never from an agent's branch, and open the encrypted file.
  ```
  # Mac
  cd <clone>
  git fetch origin
  git switch -c secrets/<short-name> origin/main
  sops edit inventories/home/host_vars/homeserver/secrets.sops.yaml
  ```

- [ ] In the editor (the decrypted file; the first time, an example content to replace), add the line and
  save: `<variable>: '<the value>'`, or under `compose_stacks_env.<stack>` for a stack. Never write the value
  with anything else, and never commit a decrypted copy.

## 4. Commit, open and merge the PR

- [ ] Stage the file, check it, and commit signed.
  ```
  # Mac
  git add inventories/home/host_vars/homeserver/secrets.sops.yaml
  git status --short                                     # only M (or A) secrets.sops.yaml
  git diff --cached                                      # your key, its value ENC[...]
  git commit -S -m 'chore(secrets): add <variable>'      # the hook runs the encrypted-values check
  ```

- [ ] Push and open the PR.
  ```
  # Mac
  git push -u origin secrets/<short-name>
  gh pr create --fill                                    # the PR's URL, ending in <pr>
  ```

- [ ] Wait for the checks.
  ```
  # Mac
  gh pr checks <pr> --watch   # all pass, among them make check, Encrypted values, Encrypted files author (base)
  ```

- [ ] Compare the PR's commits with the ones you pushed; the last SHA is `<head sha>`.
  ```
  # Mac
  gh pr view <pr> --json commits --jq '.commits[].oid'   # the same SHAs as the next line, in the same order
  git log --reverse --format=%H origin/main..secrets/<short-name>   # the same SHAs
  ```

- [ ] **GitHub**: the "Encrypted files author (base)" check's log names only those SHAs.

- [ ] If the branch falls behind `main`: "Update branch" on GitHub only when `main` changed no encrypted file
  this branch changes (`.sops.yaml` or a `*.sops.yaml`); otherwise merge locally, signed, as the local-merge
  checkboxes below say. Never resolve a conflict or edit a file on GitHub.
  ```
  # Mac
  git fetch origin
  git diff --name-only origin/main...secrets/<short-name>   # the files this branch changes
  git diff --name-only secrets/<short-name>...origin/main   # the files main changed since: no encrypted file the line above lists
  ```

- [ ] **GitHub**: "Update branch" on the PR, only when the check above allows it. Then bring your local branch
  up to the new head.
  ```
  # Mac
  git fetch origin
  git switch secrets/<short-name>
  git merge --ff-only origin/secrets/<short-name>        # Fast-forward
  ```

- [ ] A local merge without a conflict: merge signed, then do the recipients check below before you push.
  ```
  # Mac
  git fetch origin
  git merge -S origin/main                               # Merge made by the 'ort' strategy.
  ```

- [ ] A local merge with a conflict: never edit an encrypted file by hand; `sops edit` cannot open a file with
  conflict markers. List the conflicted files, and resolve each of them as the next three checkboxes say.
  ```
  # Mac
  git fetch origin
  git merge origin/main                                  # CONFLICT (content): Merge conflict in <file>, one line per file
  git diff --name-only --diff-filter=U                   # every conflicted file
  ```

  - [ ] Each conflicted `*.sops.yaml`: take `main`'s side whole, never yours, and add your branch's keys back.
    ```
    # Mac
    git checkout --theirs <file>                         # main's side whole
    sops edit <file>                                     # add back your branch's keys, save
    ```

  - [ ] `.sops.yaml`, if conflicted: take `main`'s side whole, then open `.sops.yaml` in your editor, make your
    branch's change to the `age:` line again, and save.
    ```
    # Mac
    git checkout --theirs .sops.yaml                     # main's side whole
    ```

  - [ ] After the conflicts: a branch that rotated the data key runs `sops rotate -i <file>` again on each file
    it rotated. Then stage each resolved file and commit the merge signed.
    ```
    # Mac
    git add <file>                                       # each resolved file, .sops.yaml included
    git status --short                                   # no file left as UU
    git commit -S                                        # the merge commit, signed
    ```

- [ ] The recipients check, after either local merge, with or without a conflict: check each file of
  `git ls-files 'inventories/home/*.sops.yaml'`, as `<file>`, is encrypted to exactly the keys of
  `.sops.yaml`. If the two lists differ, run `sops updatekeys -y <file>` and check again; then commit the
  changed files signed. Push once every file matches.
  ```
  # Mac
  grep -o 'age1[0-9a-z]*' .sops.yaml | sort                                   # the keys .sops.yaml names
  grep -o 'recipient: age1[0-9a-z]*' <file> | cut -d' ' -f2 | sort            # the same keys, nothing more
  sops updatekeys -y <file>                              # only on a mismatch: the two lines above then match
  git add <file>                                         # only after an updatekeys
  git commit -S -m 'chore(secrets): re-encrypt to the recipients of main'   # only after an updatekeys
  git push                                               # only after every file matches
  ```

- [ ] After "Update branch", or after either local merge and its push: go back to "Wait for the checks", and
  redo the comparison and the author check's log. `<head sha>` is now the new head the comparison prints.

- [ ] Merge it yourself, only once every check passes on `<head sha>`; never push to `main`.
  ```
  # Mac
  gh pr checks <pr> && gh pr merge <pr> --squash --admin --match-head-commit <head sha>   # all pass, then merges only if the head is still <head sha>
  ```

## 5. Check it on the host

- [ ] After the host's next run (or start one), check the whole journal since the merge, and the file that
  uses the value. Read the journal through; never put the value on a command line to search for it.
  ```
  # new host (ssh <admin>@<host>)
  sudo systemctl start home-server-pull
  sudo journalctl -u home-server-pull -u home-server-pull-full --since '<merged at>' --no-pager   # each run succeeded; your value nowhere
  sudo stat -c '%a %U %n' /opt/home-server/stacks/<stack>/.env   # 600 root (a stack's value)
  sudo stat -c '%a %U %n' /etc/home-server/smb-credentials       # 600 root (the NAS's)
  ```

## 6. Rotate

- [ ] A value: steps 3 to 5 with the new value, on a new `<short-name>`. If the old value may have leaked,
  rotate it at its source too (a new password, a new token), and use that new value in steps 3 to 5.

- [ ] The data key, after a recipient was removed or may have leaked: rotate every file's data key in a signed
  commit on a new `<short-name>`, then step 4 from "Push and open the PR" onward.
  ```
  # Mac
  cd <clone>
  git fetch origin
  git switch -c secrets/<short-name> origin/main
  git ls-files 'inventories/home/*.sops.yaml' | xargs -n 1 sops rotate -i
  git add $(git ls-files 'inventories/home/*.sops.yaml')
  git commit -S -m 'chore(secrets): rotate the data key'
  ```

- [ ] Then rotate every value at its source, and put the new values in as steps 3 to 5.

## 7. Add or replace a recipient

- [ ] A new host identity: backed up in 1Password and checked first
  ([Bootstrap a host](bootstrap-a-host.md#4-back-up-and-register-a-new-age-identity), step 4). Its public key:
  ```
  # Mac
  op document get '<age identity item>' --vault '<vault>' | age-keygen -y   # age1..., the one bootstrap.sh printed
  ```

- [ ] Branch from `main`, on a new `<short-name>`.
  ```
  # Mac
  cd <clone>
  git fetch origin
  git switch -c secrets/<short-name> origin/main
  ```

- [ ] Set the `age:` line of `.sops.yaml` to exactly the host's public key and yours.
  ```
  # Mac: .sops.yaml in <clone>
  creation_rules:
    - path_regex: ^inventories/home/.*\.sops\.yaml$
      age: >-
        age1<the host's public key>,
        age1<your public key>
  ```

- [ ] Re-encrypt every file's data key to the new list, and commit signed.
  ```
  # Mac
  git ls-files 'inventories/home/*.sops.yaml' | xargs -n 1 sops updatekeys -y
  git add .sops.yaml $(git ls-files 'inventories/home/*.sops.yaml')
  git commit -S -m 'chore(secrets): <add|replace> the <host|maintainer> age recipient'
  ```

- [ ] Step 4 from "Push and open the PR" onward; a new host's identity merged before `bootstrap.sh --pull`.
- [ ] A recipient removed: rotate the data key and the values (step 6).
