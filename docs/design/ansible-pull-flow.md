# The ansible-pull flow

[ADR 0010](../adr/0010-sync-the-host-with-ansible-pull-and-no-control-machine.md) records the decision; this is
how it runs. The user guide [How ansible-pull runs](../guides/ansible-pull.md) is the maintainer's version.

## Bootstrap (once per install, by the maintainer)

0. Check the [preconditions](security-model.md#trust-boundary-and-its-preconditions) on GitHub: `main`'s protection and
   CODEOWNERS. The host will run whatever `main` holds, as root.
1. Install Debian 13 (decision [D3](decisions.md#decisions-for-the-maintainer)) from the preseed
   `bootstrap/preseed.cfg`, which installs an SSH server, `curl` and `ca-certificates`, puts the maintainer's
   key in the admin user's `authorized_keys` and downloads `bootstrap/bootstrap.sh` by the **full commit SHA**
   of a reviewed commit on `main` (a tag can be moved) to `/root/bootstrap.sh`, without running it
   ([Install Debian on the host](../guides/install-debian.md)). The maintainer compares the host's SSH key
   fingerprint with the one on its console before the first `ssh`. On a reinstall, the maintainer then copies
   the host's age identity from its backup to `/etc/home-server/age.key` once, streamed over `ssh` into the
   host's memory (tmpfs, `/dev/shm`), never into a file on a disk on the way (tmpfs can be swapped out: the
   key's protection at rest is the host's disk, which holds its plaintext copy in
   `/etc/home-server/age.key`).
2. The maintainer checks, in their own clone, that the commit is on `main` (`git merge-base --is-ancestor`)
   and that the script's `sha256sum` equals that of `git show <sha>:bootstrap/bootstrap.sh`, reads it, and
   runs it as root. Never pipe it from the network into a shell (the old setup's `wget -O - ... | bash`).
3. **First step, `bootstrap.sh`:** it sets `umask 077` before it writes anything and checks
   `/etc/home-server/pull.env`, if the maintainer wrote one, against its grammar. Before any command runs, it
   checks `/etc/home-server` when it is there, with or without a key: a folder (not a symlink) owned by root
   with mode `0700`; `/etc/home-server/age.key` when it is there (the copy of a reinstall): a regular file
   (not a symlink or a folder) owned by root with mode `0400`; and `/usr/local/bin/sops` when it is there: a
   regular file, never a folder or a symlink (not followed). It refuses with a message naming what to fix
   otherwise, and never changes or overwrites the folder or the key; a regular file at `/usr/local/bin/sops`
   that does not match the pinned SHA-256, or is not owned by root with mode `0755`, is reinstalled from the
   pinned release. It then installs `git`, `python3-venv`, `curl` and Debian's `age` with apt, and `sops` from its GitHub
   release, pinned by version and by the SHA-256 of the binary for the host's architecture, checked with
   `sha256sum -c` before it is installed as `/usr/local/bin/sops` (root, mode `0755`). It clones the
   repository into ansible-pull's checkout at the ref `pull.env` pins, or `main`, creates
   `/opt/home-server/venv` from `bootstrap/requirements-host.txt` (ansible-core pinned by hash, the version CI
   tests with), and installs the collections of `requirements.yml` (`community.sops` among them) into
   `/opt/home-server/collections`, then writes the SHA-256 of that `requirements.yml` to
   `/var/lib/home-server/requirements.sha256` (root, `0644`). The `pull` role reinstalls the collections on a
   later run whose `requirements.yml` differs from that stamp, and writes the new one; the change is usable
   from the run after (#62 item 2, [the guide](../guides/ansible-pull.md#when-requirementsyml-changes)).
4. On a new host, with no `/etc/home-server/age.key`, it generates the host's age identity with `age-keygen`
   under `umask 077` into a temporary file beside it, `/etc/home-server/age.key.tmp` (a leftover of a run cut
   short is removed first), makes that root's with mode `0400`, and only then moves it into place with `ln`,
   which fails rather than overwrite a key at `age.key`, and removes the temporary name. When any of that
   fails, it removes the temporary file and stops, so `age.key` is never a partial key. It then prints the
   key's **public** key. The key never passes through the terminal, a command line or a file in the repository;
   the script never reads a key from the terminal or its arguments, and never sends the key anywhere: the
   backup copy in 1Password is the maintainer's step (A6, [secrets](secrets.md)). The identity is X25519:
   Debian 13's `age` (1.2.1) cannot generate a post-quantum one ([PRD #8](../../prds/8-secrets-backend.md)).
   On a rerun with a valid key there, it keeps the key and prints its public key again, derived with
   `age-keygen -y` (never the key; a copy restored on a reinstall may lack the `# public key:` comment), with
   the reminder of step 5's backup and registration.
5. It writes `/etc/home-server/pull.env`, root's, mode `0644`, with three keys: `HOME_SERVER_REPO` (always),
   and `HOME_SERVER_REF=main` and `HOME_SERVER_PLAYBOOK=playbooks/site.yml` where the file has none, so a pin
   or a reinstall's host playbook is kept; and **stops**, before any run that decrypts. With a new age
   identity the maintainer now stores its backup copy in 1Password and checks it, then adds its public key to
   `.sops.yaml` and re-encrypts (`sops updatekeys`) in a signed commit of their own, and merges it; with a
   copied identity that is already a recipient there is nothing to merge.
6. **Second step, `bootstrap.sh --pull`:** it runs the first `ansible-pull` in the foreground, so the
   maintainer sees its output, but as a transient systemd unit with the same properties as the pull
   services, not as a child of the maintainer's shell:

   ```bash
   systemd-run --unit=home-server-pull-bootstrap --wait --pipe --collect \
     -p Environment=HOME_SERVER_PLAYBOOK=playbooks/site.yml \
     -p EnvironmentFile=/etc/home-server/pull.env \
     -p RuntimeDirectory=home-server -p RuntimeDirectoryMode=0700 -p RuntimeDirectoryPreserve=yes \
     -p Environment=SOPS_AGE_KEY_FILE=/etc/home-server/age.key \
     -p Environment=LC_ALL=C.UTF-8 \
     /usr/bin/flock /run/home-server/pull.lock /opt/home-server/venv/bin/ansible-pull \
     --url '${HOME_SERVER_REPO}' --checkout '${HOME_SERVER_REF}' --full ... '${HOME_SERVER_PLAYBOOK}'
   ```

   The values are single-quoted so that systemd expands them from `EnvironmentFile=`, not the root shell;
   the command is the services' command below. So the first run takes the same lock, and finds the age
   identity the same way, as every later run. That run installs the `pull` role's units, and from then on the
   host keeps itself in sync.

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
`RuntimeDirectoryPreserve=yes`, so the lock is in a folder only root can write, and `Environment=LC_ALL=C.UTF-8`,
since ansible-core refuses to start unless the locale's encoding is UTF-8 (`bootstrap.sh` itself runs in the C
locale, but runs `ansible-galaxy` with `LC_ALL=C.UTF-8` for the same reason):

| Unit | Timer | Command |
|---|---|---|
| `home-server-pull.service` | `home-server-pull.timer`: 5 minutes after boot, then every 30 minutes, up to 5 minutes' random delay | The command below, with `--only-if-changed` |
| `home-server-pull-full.service` | `home-server-pull-full.timer`: once a day at `pull_full_run_time` | The same command without `--only-if-changed` |

```bash
/usr/bin/flock /run/home-server/pull.lock \
  /opt/home-server/venv/bin/ansible-pull \
  --url "$HOME_SERVER_REPO" --checkout "$HOME_SERVER_REF" --full \
  --directory /var/lib/home-server/checkout \
  --inventory inventories/home/hosts.yml --limit homeserver \
  --only-if-changed \
  "$HOME_SERVER_PLAYBOOK"
```

- **Full history.** `--full` keeps the checkout a full clone. Without it ansible-pull has the git module fetch
  with `depth=1`, and the module moves the checkout's local `main` with `git merge --ff-only origin/main`
  (no `--force`, on purpose): once `main` gains a commit, the shallow fetch cuts the history the fast-forward
  needs and every run fails. With `--full`, a ref pinned to a full commit SHA is checked out detached after a
  full fetch of every branch, and moving the pin back to `main` checks out the local `main` and fast-forwards
  it to `origin/main`.
- **Schedule.** `--only-if-changed` makes a 30-minute run with no new commit a no-op. The daily full run
  applies whether or not a commit arrived, so drift on the host (a file edited by hand, a container stopped)
  is put back within a day.
- **No overlap.** systemd never starts one `oneshot` unit twice at once, but it does start two different units
  together: a full run can fire while a 30-minute run is still going. Both services therefore wrap
  `ansible-pull` in `flock` on `/run/home-server/pull.lock`, and so does `bootstrap.sh --pull`: the second
  run waits for the first to finish (each unit's `TimeoutStartSec=` bounds the wait), so two runs never
  share the checkout, a stack's `.env` or `docker compose up` at once. The lock is not in the world-writable
  `/run/lock`, where any local user could create it first and hold it, stopping every run. The `pull`
  scenario checks the lock and the runtime directory in both units. The nightly backup
  (`home-server-backup`, [#15](../../prds/15-backup.md)) takes the same lock, waiting up to two hours for a
  pull run to finish, before it stops the services of `backup_quiesce`, and holds it until it has started them
  again: otherwise a pull run in the middle of the copy would `docker compose up` a stack and start a stopped
  database writer while `rsync` copies its files. A pull run that fires during the backup waits for it,
  bounded by its own `TimeoutStartSec=` (`pull_run_timeout`, 2 hours): a backup that holds the lock longer
  fails the waiting pull run, which notifies, and a later run carries on. The backup itself is bounded by
  `backup_run_timeout` (6 hours). The backup creates `/run/home-server`
  (`0700`) when no pull run has yet.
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
- **Secrets.** The run decrypts secrets on the host, in memory, at the time the variables are read: the
  `community.sops.sops` vars plugin reads `*.sops.yaml` files in the inventory with the age key at
  `/etc/home-server/age.key` (the unit sets `SOPS_AGE_KEY_FILE`, a path, not the key). A malicious task runs as
  root and could read the key file, so review of what reaches `main` remains the control. The first run,
  `bootstrap.sh --pull`, finds the key the same way (Bootstrap, step 6).
  Decrypted values reach only the files that need them (a stack's `.env`, the SMB
  credentials file), each mode `0600`; every task that handles one sets `no_log: true`.
- **Logs.** Output goes to the journal (`journalctl -u home-server-pull`). Ansible's `no_log` keeps secrets out
  of it.
- **Failure.** A failed run exits non-zero; systemd marks the unit failed and starts
  `home-server-pull-failure.service` (`OnFailure=` on both services), which runs `pull_notify_command` (by
  default a mail through the host's `mailutils`, as the old backup did; a push notification is a later
  option) with the failed unit's name and the last lines of its journal. A failed run leaves
  the host as far as it got: every role is idempotent, so the next run, or a fix merged to `main`, carries on
  from there. Every successful run, of either service, writes the time to `/var/lib/home-server/last-success`;
  the full run also writes `/var/lib/home-server/last-full-success`, on its own success only (both root, mode
  `0644`, written to a `.new` file and moved into place). Monitoring reads `last-full-success` and alerts when
  it is older than about 26 hours (the daily run plus slack for the run's length and the timers' delays), so a
  failed full run stays visible even after a later incremental run succeeds, which updates only `last-success`.
- **A run that breaks ansible-pull itself** (a bad `pull` role or `ansible.cfg`) cannot fix itself: the
  maintainer reverts the change on `main` and runs `systemctl start home-server-pull` over SSH, or pins
  `HOME_SERVER_REF` to the last good commit. The `pull` role is first in the play for this reason, and its
  molecule scenario checks the unit files before anything else changes.

Agents never run `ansible-pull`, here or anywhere (CLAUDE.md, Project rules): the timer on the host is the
only thing that runs it, apart from the maintainer.
