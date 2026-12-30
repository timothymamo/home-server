# Add a secret

How the maintainer gives the host a new secret, or a real value that must not be in git in plain text. The
backend is SOPS and age ([ADR 0012](../adr/0012-choose-the-secrets-backend-sops-and-age-or-1password.md)),
wired in by [#8](../../prds/8-secrets-backend.md): on every `ansible-pull` run, `community.sops`'s vars plugin
(enabled in `ansible.cfg`) decrypts `inventories/home/host_vars/homeserver/secrets.sops.yaml` in memory with
the host's age identity, `/etc/home-server/age.key`, which the pull services name by path
(`SOPS_AGE_KEY_FILE`), and the roles get its values as ordinary variables.

Only the maintainer handles secret values and real values, and only the maintainer changes `.sops.yaml` and
the `*.sops.yaml` files (CLAUDE.md, Project rules): anyone can encrypt to the recipients, and a reviewer cannot
read what an encrypted file holds, so an encrypted change from anyone else could not be checked. An agent's PR
names the new variable, in `inventories/example/` with a made-up value and in its PRD; it never touches an
encrypted file (it could not add even a placeholder without decrypting), and never decrypts, reads or writes a
real value (CLAUDE.md, rule 3). CI enforces it: the check "Encrypted files author (base)" fails a pull
request that changes `.sops.yaml` or a `*.sops.yaml` unless you opened it and signed every commit of it that
introduces encrypted content of its own, and every other commit of it that changes an encrypted file must be
yours and signed too, but for a clean merge (one that brings a version of `main`'s, or your branch's own, in
unchanged over a side that had not changed the file): so neither a rollback nor the replay of a value you
have since replaced gets through. A merge of `main` into your branch stays clean when `main` later changes an
encrypted file your branch did not change. A merge of a file both sides changed (a conflict resolved, or an
automatic merge such as disjoint edits to `.sops.yaml` or a comment in a `*.sops.yaml`) must be your own
signed commit, made locally with `git commit -S`, never with GitHub's "Update branch": once pushed, such a
merge fails the check for good, since it stays in the branch's commits.

## Name it

Variables follow the role that uses them (`mounts_smb_password`), or, for a stack, go under
`compose_stacks_env.<stack>` with the name the Compose file reads (`DUCKDNS_TOKEN`). The PR that introduces
one adds a made-up value under the same name in `inventories/example/` so the tests pass, such as `changeme`
or `admin@example.com`; the comments there say which variables are encrypted on the host. A variable whose
name holds password, passwd, passphrase, secret, token, credential, private_key, api_key or apikey, or has pass as a
whole part (`db_pass`), is set nowhere else but role defaults (without a real value),
`inventories/example/`, `molecule/` and the encrypted files: `make lint-core` (`dev/secret-vars.sh`) refuses
one in a role's `vars/`, a playbook or the other inventories (YAML or INI, a flow mapping or a `name=value`
pair included), where it would override the decrypted value.

SSH public keys (`ssh_authorized_keys`) are not secrets: they go in plain text in `inventories/home/`, with
their comments removed, so review sees which key is added
([ADR 0015](../adr/0015-keep-the-real-host-values-with-the-secrets.md)). Real, non-secret values (the domain,
the NAS's address, e-mail addresses, the admin user's name) are encrypted like secrets.

## Your own machine

Once, on the machine you encrypt on:

- `sops`, the release `bootstrap/bootstrap.sh` pins (`sops_version`), checked against the SHA-256 the script
  pins for your platform or the release's `sops-<version>.checksums.txt`; and `age` (`age-keygen`).
- Your own age identity, which is a recipient of every encrypted file next to the host's, so you can edit
  them. Generate it once and keep its backup in your 1Password, like the host's:

  ```bash
  mkdir -p ~/.config/sops/age
  (umask 077 && age-keygen -pq=false -o ~/.config/sops/age/keys.txt)   # prints your public key, age1...
  # The check: an X25519 public key, age1 and 58 Bech32 characters (62 in all, so never age1pq1...)
  age-keygen -y ~/.config/sops/age/keys.txt | grep -Eqx 'age1[qpzry9x8gf2tvdw0s3jn54khce6mua7l]{58}' && echo ok || echo 'not an X25519 key'
  ```

  `-pq=false` because age 1.4 and later make a post-quantum key by default (`age1pq1...`, about 1,960
  characters), which the values check (`.github/scripts/sops-encrypted-values.sh`) refuses: it accepts only
  X25519 recipients, `age1` and 58 more characters ([decision D1](../design/decisions.md#decisions-for-the-maintainer),
  [#8](../../prds/8-secrets-backend.md)). age 1.2 and 1.3 make X25519 keys, and age 1.2 has no `-pq` option:
  there, drop the flag. Check the public key, as the second command does: 62 characters, starting `age1`, never
  `age1pq1`.

  `sops` reads it from there on Linux, from `~/Library/Application Support/sops/age/keys.txt` on macOS, or
  from the path in `SOPS_AGE_KEY_FILE`.
- Commit signing with a key registered on your GitHub account as a signing key (SSH or GPG), so that GitHub
  marks your commits verified:

  ```bash
  git config commit.gpgsign true    # in your clone; or pass -S to every git commit
  ```

- The repository's hooks, once in your clone:

  ```bash
  make git-hooks    # git config core.hooksPath .githooks
  ```

  Git then runs `.githooks/pre-commit`, the repository's own copy: it refuses a commit on `main`, and when
  the commit stages a `*.sops.yaml`, it runs the same encrypted-values check CI runs
  (`.github/scripts/sops-encrypted-values.sh --staged`) on what you staged, and stops a commit that holds a
  plain value. With `core.hooksPath` set, git ignores `.git/hooks/`: do not put a hook there. The check
  reads the files' text only: no key, no decryption. It prints the file and the line numbers of a plain
  value, never the value. It checks the shape of the file, not who wrote it: that is the author check's, in
  CI.

## The recipients: `.sops.yaml`

`.sops.yaml` at the repository's root tells `sops` whom to encrypt to: exactly the host's public key and
yours, nothing else.

```yaml
creation_rules:
  - path_regex: ^inventories/home/.*\.sops\.yaml$
    age: >-
      age1<the host's public key>,
      age1<your public key>
```

The host's public key is the one `bootstrap.sh` printed ([Bootstrap a host](bootstrap-a-host.md#3-run-the-bootstrap-script),
steps 3 and 4). Check it any time from the backup, without the private key reaching the terminal:
`op document get '<age identity item>' --vault '<vault>' | age-keygen -y`.

## Encrypt it with SOPS and age

Once the PR that names the variable is merged (or before it, if the variable is harmless unset), in your clone,
on a branch of your own made from `main`, never on an agent's branch: the pre-commit hook that checks your
commit is the checked-out branch's own copy, so on another branch its code would run on your machine.

```bash
git switch -c secrets/<short-name> origin/main
sops edit inventories/home/host_vars/homeserver/secrets.sops.yaml
```

The editor shows the decrypted file; add the key and its value (YAML, `users_admin_password_hash: '...'`), and
save. `sops` encrypts every value again on the way out: the decrypted text exists only in its editor's
temporary file. The first time, the file does not exist yet: `sops edit` creates it under the rule of
`.sops.yaml`, with an example content to replace. Never write the value into the file with anything else, and
never commit a decrypted copy.

Then commit, push and open the PR:

```bash
git add inventories/home/host_vars/homeserver/secrets.sops.yaml
git commit -S -m 'chore(secrets): add <variable>'   # the hook runs the encrypted-values check
git push -u origin secrets/<short-name>
gh pr create --fill
```

The diff shows the key you added and an encrypted value. How it reaches `main` is decision D17 of the
[design](../design/decisions.md#decisions-for-the-maintainer): a ruleset bypass for your account alone, in the
mode "for pull requests only". Let CI run, and merge the PR on GitHub yourself **only once its checks pass**:
`make check` (gitleaks), "Encrypted values" (every value in every `*.sops.yaml` is encrypted) and "Encrypted
files author (base)" (you opened the PR and signed each commit of it that adds encrypted content), without
a second review. Before you merge, compare the PR's commit list with the commits you pushed: the check
accepts any verified commit of yours that changes an encrypted file, wherever it came from, so an old one
merged in from another branch or a fork passes too. Its log names each commit it accepted by its SHA. Never
push to `main` directly: CI would not run first, and the commit would not carry GitHub's web-flow signature
that commit verification (D5) expects. The bypass covers your account everywhere in the repository and every
token of it, so keep 2FA on and no classic personal access token with `repo` scope on a shared machine.

"Update branch" is safe when the merge is clean: a merge that takes each encrypted file unchanged from one
of its parents adds no encrypted content, so the author check does not count it, in your PR or an agent's.
Never resolve a conflict in an encrypted file on GitHub, or edit one there: GitHub makes that commit as
web-flow, which says nothing about who wrote it, and the author check fails any web-flow commit that adds
encrypted content of its own. Resolve such a conflict locally (`git merge origin/main`), sign the merge
(`git commit -S`) and push it.

The host decrypts the value on its next run with its own identity.

## Rotate

- **A value:** edit it the same way. The old value stays in git history, encrypted to the old recipients, so
  rotate it at its source too (a new password, a new token) if it may have leaked.
- **The data key**, after a recipient was removed or may have leaked: `sops rotate -i <file>` for every
  `*.sops.yaml`, in a signed commit of your own; then rotate the values at their sources too, since the old
  recipient could read every value of the history.
- **A recipient** (see below): a new host identity, a new key of yours, or one removed.

## Add or replace a recipient

Change the `age:` line of `.sops.yaml`, then re-encrypt every file's data key to the new list, in one signed
commit of your own, merged as above:

```bash
git ls-files '*.sops.yaml' | grep -v '^\.sops\.yaml$' | xargs -n 1 sops updatekeys -y
git add .sops.yaml $(git ls-files '*.sops.yaml')
git commit -S -m 'chore(secrets): <add|replace> the <host|maintainer> age recipient'
```

`sops updatekeys` needs your own identity to read each file's data key. When you remove a recipient, also
rotate the data key and the values (Rotate, above). A new host's identity must be merged before
`bootstrap.sh --pull` ([Bootstrap a host](bootstrap-a-host.md#4-back-up-and-register-a-new-age-identity), step 4).

## The host's key

The host's age identity is the one secret the repository cannot rebuild: back it up in your 1Password, and
check the backup, **before** you register it in `.sops.yaml`. `bootstrap.sh` generates it and prints its
public key and stops; it never sends the key anywhere, so the copy is your step. Stream it from the host over
`ssh` straight into `op`, never shown in a terminal, copied to a clipboard or written to a file on the way:

```bash
# on the host, as root: a copy your admin user can read, in memory (tmpfs) for this one stream
rm -f /dev/shm/age.key
install -o admin -g admin -m 0400 /etc/home-server/age.key /dev/shm/age.key   # admin: your admin user
# on your own machine: from the host's memory straight into 1Password
ssh admin@homeserver 'cat /dev/shm/age.key' \
  | op document create - --file-name age.key --title '<age identity item>' --vault '<vault>'
# on the host, as root:
rm -f /dev/shm/age.key
# on your own machine: read the copy back the same way; must print the public key bootstrap.sh printed
op document get '<age identity item>' --vault '<vault>' | age-keygen -y
```

If any step fails, run `rm -f /dev/shm/age.key` on the host (or reboot it) before you try again. If the last
command prints anything but the host's public key, do not register the key: delete the item and store it
again. On a reinstall the copy goes back to the host the same way, into the host's memory, never on the
installer's USB stick ([Install Debian on the host](install-debian.md#9-copy-the-age-identity)).

## After it is applied

Check the file that uses it on the host has mode `0600` (a stack's `.env`, `/etc/home-server/smb-credentials`)
and that `journalctl -u home-server-pull` does not show the value.
