# The ansible-pull flow

[ADR 0010](../adr/0010-sync-the-host-with-ansible-pull-and-no-control-machine.md) records the decision; this is
how it runs. The user guide [How ansible-pull runs](../guides/ansible-pull.md) is the maintainer's version.

## Bootstrap (once per install, by the maintainer)

0. Check the [preconditions](security-model.md#trust-boundary-and-its-preconditions) on GitHub: `main`'s protection and
   CODEOWNERS. The host will run whatever `main` holds, as root.
1. Install Debian (decision [D3](decisions.md#decisions-for-the-maintainer)) with an SSH server and the maintainer's
   key, by hand or from a preseed.
2. Download `bootstrap/bootstrap.sh` by the **full commit SHA** of a reviewed commit on `main` (a tag can be
   moved), compare its `sha256sum` with the value published in the PR or release notes that introduced that
   commit, read it, and run it as root. Never pipe it from the network into a shell (the old setup's
   `wget -O - ... | bash`).
3. **First step, `bootstrap.sh`:** it installs `git`, `python3-venv` and the backend's tool (`sops` at a
   pinned version and checksum, or the 1Password CLI), creates `/opt/home-server/venv` from
   `bootstrap/requirements-host.txt` (ansible-core pinned by hash, the version CI tests with), and installs the
   collections of `requirements.yml` into it.
4. It sets `umask 077` before it writes anything secret, then places the backend's key in
   `/etc/home-server/` (mode `0700`) with mode `0400`, owner root. Either the maintainer pastes an existing key
   (read with `read -rs`, never echoed; on a reinstall, the host's age identity from its backup), or, with
   SOPS on a new host, the script creates the host's age identity and prints its **public** key. The key never
   passes through a file in the repository or a command line.
5. It writes `/etc/home-server/pull.env` (repository URL, ref, playbook, inventory, limit) and **stops**,
   before any run that decrypts. With a new age identity the maintainer now adds its public key to
   `.sops.yaml` and re-encrypts (`sops updatekeys`) in a commit of their own, and merges it; with a pasted
   key that is already a recipient, or with 1Password, there is nothing to merge.
6. **Second step, `bootstrap.sh --pull`:** it runs the first `ansible-pull` in the foreground, so the
   maintainer sees its output, but as a transient systemd unit with the same properties as the pull
   services, not as a child of the maintainer's shell:

   ```bash
   systemd-run --unit=home-server-pull-bootstrap --wait --pipe --collect \
     -p Environment=HOME_SERVER_PLAYBOOK=playbooks/site.yml \
     -p EnvironmentFile=/etc/home-server/pull.env \
     -p RuntimeDirectory=home-server -p RuntimeDirectoryMode=0700 -p RuntimeDirectoryPreserve=yes \
     -p Environment=SOPS_AGE_KEY_FILE=/etc/home-server/age.key \
     /usr/bin/flock /run/home-server/pull.lock /opt/home-server/venv/bin/ansible-pull \
     --url '${HOME_SERVER_REPO}' --checkout '${HOME_SERVER_REF}' ... '${HOME_SERVER_PLAYBOOK}'
   ```

   The `SOPS_AGE_KEY_FILE` property is Option A's; with Option B the script passes
   `-p LoadCredential=op-token:/etc/home-server/op-token` in its place, never both, since `LoadCredential=`
   of a missing file fails the unit. The values are single-quoted so that systemd expands them from
   `EnvironmentFile=`, not the root shell; the command is the services' command below. So the first run takes the same lock, and gets the backend's key
   the same way, as every later run: the token is never exported into a shell or put on a command line. That
   run installs the `pull` role's units, and from then on the host keeps itself in sync.

**On a reinstall** of a host whose data is on the NAS, the stacks must not start on empty folders, and no
backup may run until the restore is complete: the nightly `rsync --delete` to the NAS's backup share, run
while `/srv/appdata` is only part restored, would delete from the NAS every file not yet restored, and that
copy may be the only one of the old host's data. So step 6 is `bootstrap.sh --pull --host-only`, which
writes `HOME_SERVER_PLAYBOOK=playbooks/host.yml` into `pull.env` and creates
`/etc/home-server/restore-pending`: the first run, and every timer run after it, applies only the host play
(no Docker, no stack), and the backup script refuses to run, and says so in its log, while the marker
exists. The maintainer then restores `/srv/appdata` ([appdata layout](compose-stacks.md#appdata-layout), #16),
preferably from a snapshot or copy of the backup share taken on the NAS before the reinstall rather than from
the share the backup writes to; sets `HOME_SERVER_PLAYBOOK=playbooks/site.yml` in `pull.env`, removes the
marker, and runs `systemctl start home-server-pull-full`, which deploys the stacks on the restored data. The
`pull` role never overwrites a `HOME_SERVER_PLAYBOOK` set there, as with the ref; both services also set
`Environment=HOME_SERVER_PLAYBOOK=playbooks/site.yml` before their `EnvironmentFile=`, so a `pull.env`
without the line still runs the whole site playbook.

## Every run

Two `Type=oneshot` services, each started by its own timer, run the same command as root, through one lock.
Both set `Environment=HOME_SERVER_PLAYBOOK=playbooks/site.yml`, then `EnvironmentFile=/etc/home-server/pull.env`
(which overrides it), and `RuntimeDirectory=home-server` with `RuntimeDirectoryMode=0700` and
`RuntimeDirectoryPreserve=yes`, so the lock is in a folder only root can write:

| Unit | Timer | Command |
|---|---|---|
| `home-server-pull.service` | `home-server-pull.timer`: 5 minutes after boot, then every 30 minutes, up to 5 minutes' random delay | The command below, with `--only-if-changed` |
| `home-server-pull-full.service` | `home-server-pull-full.timer`: once a day at `pull_full_run_time` | The same command without `--only-if-changed` |

```bash
/usr/bin/flock /run/home-server/pull.lock \
  /opt/home-server/venv/bin/ansible-pull \
  --url "$HOME_SERVER_REPO" --checkout "$HOME_SERVER_REF" \
  --directory /var/lib/home-server/checkout \
  --inventory inventories/home/hosts.yml --limit homeserver \
  --only-if-changed \
  "$HOME_SERVER_PLAYBOOK"
```

- **Schedule.** `--only-if-changed` makes a 30-minute run with no new commit a no-op. The daily full run
  applies whether or not a commit arrived, so drift on the host (a file edited by hand, a container stopped)
  is put back within a day.
- **No overlap.** systemd never starts one `oneshot` unit twice at once, but it does start two different units
  together: a full run can fire while a 30-minute run is still going. Both services therefore wrap
  `ansible-pull` in `flock` on `/run/home-server/pull.lock`, and so does `bootstrap.sh --pull`: the second
  run waits for the first to finish (each unit's `TimeoutStartSec=` bounds the wait), so two runs never
  share the checkout, a stack's `.env` or `docker compose up` at once. The lock is not in the world-writable
  `/run/lock`, where any local user could create it first and hold it, stopping every run. The `pull`
  scenario checks the lock and the runtime directory in both units.
- **Ref.** The host tracks `main` (decision [D4](decisions.md#decisions-for-the-maintainer)), which is the reviewed state
  only while the [preconditions](security-model.md#trust-boundary-and-its-preconditions) hold. To hold the host at a known
  commit, for a rollback or during a risky change, the maintainer sets `HOME_SERVER_REF` in
  `/etc/home-server/pull.env` to a **full commit SHA**, never a tag: the preconditions protect `main` only,
  and any writer with `contents: write` (the agents' App and the release App included) can create or move a
  tag without review. The `pull` role never overwrites a ref (or a `HOME_SERVER_PLAYBOOK`) set there by
  hand.
- **Commit verification (planned hardening).** `ansible-pull --verify-commit` refuses a checked-out commit
  whose signature does not verify against the keys in root's keyring. With GitHub's web-flow key there, it
  proves that the commit was **created on github.com**, not that it came through an approved merge: GitHub
  signs with that key every commit it creates, including web edits and commits any token holder or App (the
  agents' bot included) makes through the API. It stops a commit made elsewhere and pushed, such as one from
  a stolen token's local clone; it does not replace branch protection, and it checks the tip commit only.
  Decision [D5](decisions.md#decisions-for-the-maintainer).
- **Secrets.** The run decrypts secrets on the host, in memory, at the time the variables are read: with SOPS,
  the `community.sops.sops` vars plugin reads `*.sops.yaml` files in the inventory with the age key at
  `/etc/home-server/age.key` (the unit sets `SOPS_AGE_KEY_FILE`); with 1Password, the unit loads the service
  account token with `LoadCredential=op-token:/etc/home-server/op-token`, so it is a file in the unit's
  `$CREDENTIALS_DIRECTORY` and not in the environment that every module and child process of the run
  inherits; only the lookup reads it (as the lookup's token option, or through a small wrapper that sets it
  for `op` alone). That keeps the token out of environments, process listings and accidental dumps (a
  module's debug output, a crash report); it does not keep it from a malicious task, which runs as root and
  can read the credentials directory like the key file. Against that, review of what reaches `main` remains
  the control. The first run, `bootstrap.sh --pull`, gets the key the same way (Bootstrap, step 6).
  Decrypted values reach only the files that need them (a stack's `.env`, the SMB
  credentials file), each mode `0600`; every task that handles one sets `no_log: true`.
- **Logs.** Output goes to the journal (`journalctl -u home-server-pull`). Ansible's `no_log` keeps secrets out
  of it.
- **Failure.** A failed run exits non-zero; systemd marks the unit failed and starts
  `home-server-pull-failure.service` (`OnFailure=` on both services), which runs `pull_notify_command` (by
  default a mail through the host's `mailutils`, as the old backup did; a push notification is a later
  option) with the failed unit's name and the last lines of its journal. A failed run leaves
  the host as far as it got: every role is idempotent, so the next run, or a fix merged to `main`, carries on
  from there. Monitoring reads `/var/lib/home-server/last-success` and alerts when it is older than a day.
- **A run that breaks ansible-pull itself** (a bad `pull` role or `ansible.cfg`) cannot fix itself: the
  maintainer reverts the change on `main` and runs `systemctl start home-server-pull` over SSH, or pins
  `HOME_SERVER_REF` to the last good commit. The `pull` role is first in the play for this reason, and its
  molecule scenario checks the unit files before anything else changes.

Agents never run `ansible-pull`, here or anywhere (CLAUDE.md, Project rules): the timer on the host is the
only thing that runs it, apart from the maintainer.
