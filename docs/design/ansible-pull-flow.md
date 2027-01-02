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
   pinned release. It then installs `git`, `python3-venv`, `curl`, Debian's `age` and `gpg` with apt, and `sops` from its GitHub
   release, pinned by version and by the SHA-256 of the binary for the host's architecture, checked with
   `sha256sum -c` before it is installed as `/usr/local/bin/sops` (root, mode `0755`). It clones the
   repository into ansible-pull's checkout at the ref `pull.env` pins, or `main`, fills the
   [commit-verification keyring](#commit-verification) `/etc/home-server/gnupg` (root, `0700`) from the
   checkout's `roles/pull/files/*.asc` once their keys are exactly the fingerprints the script pins (the
   `pull` role's list; a mismatch stops the script before the keyring is created or changed), checks the
   checkout's commit against that keyring (`git verify-commit HEAD`, with `GNUPGHOME` the keyring; a commit that
   does not verify stops the script before anything is installed from the checkout), creates
   `/opt/home-server/venv` from `bootstrap/requirements-host.txt` (ansible-core pinned by hash, the version CI
   tests with), and installs the collections of `requirements.yml` (`community.sops` among them) into
   `/opt/home-server/collections`, then writes the SHA-256 of that `requirements.yml` to
   `/var/lib/home-server/requirements.sha256` (root, `0644`). The `pull` role reinstalls the collections on a
   later run whose `requirements.yml` differs from that stamp, and writes the new one; the change is usable
   from the run after (#62 item 2, [when requirements.yml changes](#when-requirementsyml-changes)).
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
   `.sops.yaml` and re-encrypts the inventory's files (`inventories/home/*.sops.yaml`, `sops updatekeys`) in
   a signed commit of their own, and merges it; with a copied identity that is already a recipient there is
   nothing to merge.
6. **Second step, `bootstrap.sh --pull`:** it runs the first `ansible-pull` in the foreground, so the
   maintainer sees its output, but as a transient systemd unit with the same properties as the pull
   services, not as a child of the maintainer's shell:

   ```bash
   systemd-run --unit=home-server-pull-bootstrap --wait --pipe --collect \
     -p Environment=HOME_SERVER_PLAYBOOK=playbooks/site.yml \
     -p EnvironmentFile=/etc/home-server/pull.env \
     -p RuntimeDirectory=home-server -p RuntimeDirectoryMode=0700 -p RuntimeDirectoryPreserve=yes \
     -p Environment=SOPS_AGE_KEY_FILE=/etc/home-server/age.key \
     -p Environment=GNUPGHOME=/etc/home-server/gnupg \
     -p Environment=LC_ALL=C.UTF-8 \
     -p WorkingDirectory=/ \
     /usr/bin/flock /run/home-server/pull.lock /opt/home-server/venv/bin/ansible-pull \
     --url '${HOME_SERVER_REPO}' --checkout '${HOME_SERVER_REF}' --full --verify-commit ... '${HOME_SERVER_PLAYBOOK}'
   ```

   The values are single-quoted so that systemd expands them from `EnvironmentFile=`, not the root shell;
   the command is the services' command below. So the first run takes the same lock, finds the age
   identity the same way, and verifies its commit against the keyring step 3 filled, as every later run. That run installs the `pull` role's units, and from then on the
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

### Installing from a preseed

The maintainer's procedure is [Install Debian on the host](../guides/install-debian.md); this is why it runs
as it does.

**Why a preseed.** Debian's installer reads its answers from a preseed file, the one automated-install method
its netinst image supports without extra tooling: no other image to build or trust. Cloud images with
cloud-init skip the installer but need a disk image written by hand to the mini-PC's disk; FAI or a PXE server
is more than one host needs. The preseed answers every question, so after the boot menu the install needs no
keyboard. It deliberately stops short of the bootstrap: it **downloads** `bootstrap.sh` by commit and never
runs it, so the maintainer checks it against their own clone and reads it before it runs as root, as the old
setup's `wget ... | bash` never allowed.

**Why `curl` fetches the CD signing key.** `keyring.debian.org` serves Debian's CD signing key without a user
ID, which GnuPG refuses, and GnuPG's `dirmngr` may not reach a keyserver from the Mac; `curl` fetches it over
HTTPS like the image, and the fingerprint compared against Debian's web page stays the deciding check.

**Only built into the image.** The preseed goes into the netinst image's initrds (the text and the graphical
installer's), because the installer reads `/preseed.cfg` from its initrd before it asks anything, so the whole
install, language and network included, is automatic. The maintainer decided against serving it over HTTP on
the LAN: plain HTTP would show its password hash to the LAN, and the network would come up before the preseed
is read (the host name and domain on the boot line, the language and keyboard the installer's defaults). The
image is built on the maintainer's Mac, with `xorriso` and macOS's own `cpio` and `gzip`: the preseed becomes a
small gzipped `newc` cpio archive appended to each `initrd.gz`. The kernel unpacks concatenated compressed cpio
archives in turn, so the result is the same as appending `preseed.cfg` into the uncompressed initrd (Debian's
own recipe, `cpio -A`, which macOS's `cpio` does not implement). `-boot_image any replay` keeps the image's
BIOS and UEFI boot records, so the result boots like the original.

**Why the SHA must be on `main`.** GitHub serves a fork's commit from the same `raw.githubusercontent.com`
URL, so a SHA alone does not prove the commit was reviewed: the maintainer checks it is an ancestor of
`origin/main` in their own clone. Never a tag (it can be moved) or a short SHA.

**The admin user's password.** The preseed gives the admin user a password **hash**, not a password and not
an empty one: root is locked (`passwd/root-login false`, no root password), so the admin user is the only way
to `sudo`, and `sudo` asks for that password from the first boot (the old setup's passwordless `sudo`,
defect 3, never exists). The hash is yescrypt, made with `mkpasswd` from Debian's `whois` package (on the
Mac, in a throwaway Debian container, since macOS has no yescrypt `mkpasswd`), and equals
`users_admin_password_hash`, so the `users` role changes nothing. SSH accepts only the key from the first boot:
the late command writes `/etc/ssh/sshd_config.d/10-home-server.conf` (no root login, no password login,
`AllowUsers` the admin user), the file the `ssh` role takes over. The alternative, no password at all with
key-only SSH, would need a passwordless `sudo` rule until the `users` role set a password, which is the defect
the migration fixes.

**When the install stops.** The late command first writes the sshd drop-in, then stops the install with an
error while `sha`, `key` or the password hash is still a placeholder; an unfilled disk stops partitioning
before anything is written. Continuing from the installer's menu after such an error would leave a host
without its key or its bootstrap script, so the maintainer reinstalls with a corrected preseed. The disk is
named by its `/dev/disk/by-id/` path, and the same path goes in `grub-installer/bootdev`, so the boot loader
goes on that disk and never on the USB stick. partman-auto-lvm matches `partman-auto/disk` against real device
names, never a symlink, so a `partman/early_command` resolves the by-id path before partman runs, refuses it
when it is not a block device, not a whole disk (no `/sys/block` entry) or the disk `/cdrom` is mounted from,
refuses as well when `/proc/mounts` has no `/cdrom` or `/cdrom` is mounted from a loop device (an hd-media
boot), and otherwise sets both questions to the real device. No preseed value holds a backslash escape
(`printf '%s\n'`): debconf expands it into a real newline and the command breaks, so the commands use `echo`.

**After the first boot.** A freshly installed host has new SSH host keys that nothing yet vouches for, so the
maintainer compares the fingerprint `ssh` shows with the one on the host's console before the first
connection. The installer keeps its logs in `/var/log/installer`, where the preseed's answers can end up with
the password hash: the maintainer removes those files (or makes them root's alone). The age identity of a
reinstall goes through `/dev/shm` because root cannot log in over SSH; the remote command first removes
whatever is at `/dev/shm/age.key`, so it never writes through a file or symlink left there. The stick holds
the built image, whose initrds carry the preseed (the password hash, the host name, the SSH key), so the
maintainer zeroes it before erasing it: an erase alone rewrites only its partition table.

**What is automated and what stays manual.**

| Step | Who | Why |
|---|---|---|
| Fill in the preseed (commit SHA, SSH key, host name, disk, admin user and password hash, time zone, locale) | **Manual**, once per install | The values are the maintainer's choice and real data; the filled-in copy is never committed |
| Download and verify the Debian netinst image | **Manual** | A signature check by the maintainer, on their own machine |
| Put the preseed in the image | **Manual**, a few commands | It holds a password hash and real data, so it is built where the maintainer keeps them |
| Write the USB stick | **Manual** | Physical |
| Firmware: boot order, boot from USB, Secure Boot | **Manual** | Firmware settings are outside any installer; Debian boots with Secure Boot on |
| A fixed address for the host (a DHCP reservation) | **Manual**, on the router | The router is outside the repository |
| Language, network, mirror, accounts, partitioning, packages, boot loader | **Automated** by the preseed | |
| The SSH key in `authorized_keys`, root locked, SSH password logins refused | **Automated** by the preseed's late command | |
| Downloading `bootstrap.sh` by commit to `/root/bootstrap.sh` | **Automated** by the preseed | |
| Checking the host's SSH key fingerprint on the console before the first `ssh` | **Manual** | Nothing else proves the first connection reaches the host |
| Copying the age identity to the host (a reinstall) | **Manual**: one copy, streamed over `ssh` into memory (tmpfs, `/dev/shm`) | It must never be on the USB stick or in a file on a disk on the way |
| Checking `bootstrap.sh` against the maintainer's clone and reading it | **Manual** | The point of not piping it into a shell |
| Running `bootstrap.sh`, registering a new age identity, `bootstrap.sh --pull` | **Manual** ([Bootstrap a host](../guides/bootstrap-a-host.md)) | The trust step: the host will run `main` as root from here on |
| The router's port forwards | **Manual**, at the cut-over ([#16](../../prds/16-cut-over-and-decommission.md)) | The [security model's list](security-model.md#the-routers-port-forwards) |
| Users, SSH, packages, dotfiles, mounts, backup, Docker, the stacks | **Automated** by ansible-pull | Everything after the bootstrap |

Once the first run has applied, the admin user, its key, the sshd drop-in and the packages are the roles'
(#6): a later run changes nothing when the values match the preseed's, and puts them back if they drift.

### Notes on the bootstrap steps

- `bootstrap.sh` refuses to run as anyone but root; `bash /root/bootstrap.sh --help` lists its three forms
  and needs no root.
- A pin in `pull.env` (`HOME_SERVER_REF=` and a full SHA, no space around `=`, no quotes, no trailing space)
  makes the first step install exactly that commit rather than whatever `main` holds by then; the script
  checks the whole file against [the `pull.env` grammar](#the-pullenv-grammar)
  and refuses a tag, a short SHA, an empty ref or any other line before it installs anything. The timers stay
  on the pin until the line says `main` again.
- The first `bash /root/bootstrap.sh` stops after it prints the age public key, before any ansible-pull run, so
  a new identity can be backed up and registered first.
- `installed commit:` covers only the first step: `--pull` checks the ref out again, so, unpinned, it runs
  whatever `main` holds at that moment, which is why the guide checks or pins the commit before it.
- A new identity is backed up and checked **before** it is registered, so the identity the encrypted files are
  re-encrypted to is never one the maintainer could lose. `op document create` prints the new item's summary,
  never the document, and `age-keygen -y` prints only the public key it derives.
- A failure of the first `--pull` is usually the key, the network, or a value missing from the secrets.
- On a reinstall the `pull` role keeps whatever `HOME_SERVER_PLAYBOOK` `pull.env` holds, so the guide sets
  the line back to `playbooks/site.yml`, never deletes it.

## Every run

Two `Type=oneshot` services, each started by its own timer, run the same command as root, through one lock.
Both set `Environment=HOME_SERVER_PLAYBOOK=playbooks/site.yml`, then `EnvironmentFile=/etc/home-server/pull.env`
(which overrides it), and `RuntimeDirectory=home-server` with `RuntimeDirectoryMode=0700` and
`RuntimeDirectoryPreserve=yes`, so the lock is in a folder only root can write,
`Environment=GNUPGHOME=/etc/home-server/gnupg`, the keyring of [commit verification](#commit-verification), and
`Environment=LC_ALL=C.UTF-8`, since ansible-core refuses to start unless the locale's encoding is UTF-8 (`bootstrap.sh` itself runs in the C
locale, but runs `ansible-galaxy` with `LC_ALL=C.UTF-8` for the same reason):

| Unit | Started by | Command |
|---|---|---|
| `home-server-pull.service` | `home-server-pull.timer`: 5 minutes after boot, then every 30 minutes, up to 5 minutes' random delay; or by hand | The command below, with `--only-if-changed`: the playbook `pull.env` names (`playbooks/site.yml` by default), from the ref there, only if a new commit arrived |
| `home-server-pull-full.service` | `home-server-pull-full.timer`: once a day at `pull_full_run_time` (03:00 by default; a run missed while the host was off starts at boot); or by hand | The same command without `--only-if-changed`, which puts back anything that drifted |
| `home-server-pull-failure.service` | `OnFailure=` of either service | `pull_notify_command` (mail to root by default, through `mailutils`, which the `packages` role installs, #6), with the failed unit's name, the commit the checkout holds, the pinned key fingerprints and the last 50 lines of its journal on its standard input |

```bash
/usr/bin/flock /run/home-server/pull.lock \
  /opt/home-server/venv/bin/ansible-pull \
  --url "$HOME_SERVER_REPO" --checkout "$HOME_SERVER_REF" --full --verify-commit \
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
  is put back within a day. A merged PR reaches the host within about half an hour. A run may take up to
  `pull_run_timeout` (2 hours by default), waiting for the lock included.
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
  hand, so the maintainer sets it back to `main` once the fix is merged.
- **Rolling back** a change means reverting its PR on `main`; pinning a commit is for the time in between. The
  role's check of a kept ref makes a run with a bad ref (a tag, a short SHA, a line not in
  [the grammar](#the-pullenv-grammar)) fail and notify, but it cannot stop the code at that ref from running:
  ansible-pull checks the ref out and runs that checkout's own playbook, role and check included, first. Only
  `bootstrap.sh`'s check, before it clones anything, and the maintainer, by writing only full commit SHAs they
  have checked, prevent it.
- **Cutting the host off.** The host runs whatever `main` holds, as root
  ([trust boundary](security-model.md#trust-boundary-and-its-preconditions)). If `main` or one of its writers
  may be compromised, the maintainer disables both timers (or pins the last trusted commit) at once, and turns
  them back on only once `main`'s protection is checked again.
- **Commit verification.** Every run verifies the commit it is about to apply
  ([below](#commit-verification)).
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
  option) with the failed unit's name and the last 50 lines of its journal. Those lines go as they are,
  unfiltered, to wherever `pull_notify_command` sends them: one more reason every task that handles a secret
  sets `no_log: true`. Until #6 is applied, `mailutils` is missing, the notification fails too, and a failed
  run shows only in the journal (`systemctl --failed` lists it). A failed run leaves
  the host as far as it got: every role is idempotent, so the next run, or a fix merged to `main`, carries on
  from there. Every successful run, of either service, writes the time to `/var/lib/home-server/last-success`;
  the full run also writes `/var/lib/home-server/last-full-success`, on its own success only (both root, mode
  `0644`, written to a `.new` file and moved into place). Monitoring reads `last-full-success` and alerts when
  it is older than about 26 hours (the daily run plus slack for the run's length and the timers' delays), so a
  failed full run stays visible even after a later incremental run succeeds, which updates only `last-success`.
- **A run that breaks ansible-pull itself** (a bad `pull` role or `ansible.cfg`) cannot fix itself: the
  maintainer reverts the change on `main` and runs `systemctl start home-server-pull` over SSH, or pins
  `HOME_SERVER_REF` to the last good commit. The `pull` role is first in the play for this reason, and its
  molecule scenario checks the unit files before anything else changes. When even a pinned run fails, the
  full service's `ExecStart=` command, run by hand as root, shows the error outside systemd. It needs the
  unit's environment: its four `Environment=` values (`HOME_SERVER_PLAYBOOK=playbooks/site.yml`,
  `SOPS_AGE_KEY_FILE=/etc/home-server/age.key`, a path and never the key, `GNUPGHOME=/etc/home-server/gnupg`
  and `LC_ALL=C.UTF-8`), then the
  `HOME_SERVER_*` values of `pull.env` over them, as `EnvironmentFile=` does. The maintainer types those values
  in rather than sourcing the file, which would run it as shell code as root; the full service, because the
  other one's `--only-if-changed` may skip the run.

Agents never run `ansible-pull`, here or anywhere (CLAUDE.md, Project rules): the timer on the host is the
only thing that runs it, apart from the maintainer. Nothing connects into the host to apply changes; the host
only pulls from GitHub. The [How ansible-pull runs](../guides/ansible-pull.md) guide is the maintainer's
procedure for these units; this section is what it relies on.

### Commit verification

Decision [D5](decisions.md#decisions-for-the-maintainer), #26. Every run, `bootstrap.sh --pull`'s first one
included, passes `--verify-commit`, and the git module runs `git verify-commit` on the tracked ref (`main`, or
the pinned SHA) with `GNUPGHOME=/etc/home-server/gnupg`, a keyring of root's (mode `0700`) that holds exactly
the keys `pull_verify_key_fingerprint` pins, never root's own `~/.gnupg`. Today that is one key, GitHub's
web-flow key (`968479A1AFF927E37D1A566BB5690EEEBB952194`, from `https://github.com/web-flow.gpg`, in
`roles/pull/files/github-web-flow.asc`), which signs every commit GitHub creates, so every merge of a PR into
`main`. The file GitHub serves also holds its former key, expired since 2024-01-16; it is left out, since only
the tip commit is verified and no tip of `main` is signed by it.

**What it proves.** That the commit at the tip of the ref was **created on github.com**: a merge, a web edit,
or a commit any token holder or App (the agents' bot and the release App included) makes through the API. It
stops a commit made elsewhere and pushed, such as one from a stolen token's local clone. It does **not** prove
that the commit came through a reviewed, approved merge, so it does not replace
[branch protection](security-model.md#trust-boundary-and-its-preconditions); and it checks the **tip only**: an
unsigned commit below a signed merge is applied with it. It relies on every commit reaching `main` through a
merge on github.com, the maintainer's own included ([D17](decisions.md#decisions-for-the-maintainer)).

**The keyring.** The `pull` role first checks every key file it ships (`roles/pull/files/*.asc`, or the folder
`pull_verify_key_dir` names) against the pinned list, right after its refusal of sops ciphertext and its check of
its variables, and before anything is applied, the folders included: a file that holds a
secret key (key files hold public keys only) or no public key at all, a key whose fingerprint is not pinned,
or a pinned fingerprint that no file holds, fails the run and leaves the keyring as it was. gpg reads each file
with `--show-keys --no-keyring`, which opens no keyring and writes nothing. A secret key found in the keyring
itself (`--list-secret-keys`, the gpg agent it starts stopped again) fails the run too, naming its fingerprint,
before anything changes, `/etc/home-server` and the keyring's folder included. Then
the role imports a pinned key the keyring lacks and deletes a key no longer pinned, so a rotation's second PR
drops the old key. gpg is there from `bootstrap.sh` and the `packages` role; the `pull` role does not install it,
since nothing may change before its check, and its refusal says when gpg cannot read the files. The keyring
holds public keys only; no trust is set on them, which `git verify-commit` does not need.

**Bootstrap order.** The first step fills the keyring before the first run: from the checkout it cloned, once
its keys match the fingerprints `bootstrap.sh` pins, the same list as the role's default (the `bootstrap`
scenario checks that the two agree). It refuses a key file that holds a secret key or no key at all, and a secret key already in the keyring (from an
earlier run or put there by hand), naming its fingerprint and leaving the keyring unchanged. Then it
runs `git verify-commit` on the commit it checked out, with that keyring, and stops before it installs anything
from the checkout (ansible-core, the collections) when the commit does not verify. So no run, the first
included, applies an unverified commit. The trust in that first step is the trust in the whole bootstrap: TLS to GitHub for the clone, and the maintainer's own
check of `bootstrap.sh` (and so of the fingerprints it pins) and of the installed commit against their clone.

**When it fails.** The git module moves the checkout to the fetched commit (`git merge --ff-only`) and only then
verifies it. A commit that does not verify fails the module, and ansible-pull exits non-zero before it runs any
playbook, so the host stays at the last commit it applied, though the checkout now holds the refused one. The
next incremental run does not skip it as unchanged: the module verifies the ref on every run, whether or not
the fetch moved it, so every run fails again, and notifies, until the ref's tip verifies (a new signed merge,
or a pin to a commit that verifies). The notification names the commit the checkout holds and the pinned
fingerprints.

**Working directory.** ansible-pull's fetch runs outside the checkout: Ansible reads an `ansible.cfg` from its
working directory, and the checkout's files are not verified until the fetch has checked them, so the services
and `bootstrap.sh --pull` set `WorkingDirectory=/`; never set the units' working directory to the checkout, and
never start a run by hand from inside it.

**Rotation.** GitHub announces a new web-flow key before it switches. A PR adds the new key file beside the old
one and pins both fingerprints, in the role's default and in `bootstrap.sh`, before the switch; a later PR, once
the new key signs `main`, removes the old one. A missed switch stops every run, since the host cannot verify
the merge that would bring it the new key: the maintainer pins the last verified commit, installs the new key
by hand from the merged PR and unpins ([the guide](../guides/ansible-pull.md#9-rotate-githubs-signing-key)).

### The `pull.env` grammar

The `pull` role and `bootstrap.sh` check the **whole** of `/etc/home-server/pull.env` against one strict
grammar, and refuse the file, naming the offending line, unless:

- it holds printable ASCII only, with tabs and line feeds: no carriage return (Unix line ends), NUL, other
  control byte or non-ASCII character anywhere, comments included;
- every line is empty, a `#` comment at the start of the line (not ending in `\`), or `KEY=value` with `KEY`
  one of `HOME_SERVER_REPO`, `HOME_SERVER_REF` and `HOME_SERVER_PLAYBOOK` at the start of the line, no space
  around `=`, no `export`, and no whitespace, quote or backslash in the value. No other key: systemd's
  `EnvironmentFile=` overrides the services' `Environment=`, so a stray `LC_ALL`, `PATH` or `PYTHONPATH` line
  would silently change how the run starts;
- every `HOME_SERVER_REF` line, not only the last, is `main` or a full 40-character commit SHA (never empty,
  never a tag: tags are outside `main`'s protection, and any writer can create or move one without review);
- every `HOME_SERVER_PLAYBOOK` line is a playbook under `playbooks/`, such as `playbooks/site.yml`.

Why the whole file: systemd's `EnvironmentFile=` reads more than these lines. It takes
`HOME_SERVER_REF = v1.2.3` as an assignment, joins a line ending in `\` or an open `"` with the next line, and
ends a line at a bare carriage return, so a line that looks harmless can hide a `HOME_SERVER_REF` that
systemd uses and a line-by-line check never saw.

### When requirements.yml changes

`bootstrap.sh` installs the collections of `requirements.yml` into `/opt/home-server/collections` once, and
records the SHA-256 of the file it installed from in `/var/lib/home-server/requirements.sha256` (root, mode
`0644`). From then on the `pull` role, first in the play, compares the checkout's `requirements.yml` with that
stamp on every run: when they differ it runs `ansible-galaxy collection install --force -r requirements.yml -p
/opt/home-server/collections` (`--force`, so a collection already installed at another version is replaced by
the one the file now pins; with `LC_ALL=C.UTF-8`, the venv's `ansible-galaxy`) and, once that succeeds,
writes the new stamp. A run where the file did not change installs nothing and reports no change. A host
bootstrapped before the stamp existed has none, so its next run installs the collections once and writes it.

A change takes effect from the run **after** the one that installs it. ansible-pull loads the playbook, its
roles and its plugins (the `community.sops` vars plugin among them) when the run starts, with the collections
as they were before, and the install happens during that same run: the run that pulls a new or bumped
collection still uses the old one, or fails on a module it cannot find if the same change also starts using
a new collection. The next run, the incremental one after a later commit or the daily full run, uses what was
installed. So a collection is added or bumped in a PR of its own, merged before the PR that needs it, and a
full run started by hand once it reached the host lets the next PR skip the wait for 03:00.
