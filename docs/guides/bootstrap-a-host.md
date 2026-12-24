# Bootstrap a host

How the maintainer brings a freshly installed machine under management, so that it applies this repository to
itself from then on. It starts where [Install Debian on the host](install-debian.md) ends. `bootstrap/bootstrap.sh`
came with [#5](../../prds/5-bootstrap-and-ansible-pull.md); the key step (steps 4 and 6) is planned, and arrives
with [#8](../../prds/8-secrets-backend.md). Only the maintainer does this, on the host; no agent runs it.

## Before you start

- **`main` is protected, because the host will run it as root.** Check on GitHub, as the design's
  [trust boundary](../design/security-model.md#trust-boundary-and-its-preconditions) lists: a pull request with an approving
  review is required, `require_last_push_approval` is on, force-pushes and deletions are blocked, no App, bot
  or agent account can bypass the rule or push to `main` (your own bypass, if any, is "for pull requests
  only", D17), `.github/CODEOWNERS` names you for `bootstrap/`,
  `roles/pull/`, `ansible.cfg`, `requirements.yml`, `inventories/home/`, `.sops.yaml` and `*.sops.yaml` with
  a code owner's review required, and Renovate does not automerge.
- The machine is installed with Debian 13 from the preseed, as [Install Debian on the host](install-debian.md)
  says: minimal, with an SSH server, your SSH public key in the admin user's `authorized_keys`, and
  `/root/bootstrap.sh` downloaded by the full commit SHA you wrote into the preseed
  ([ADR 0014](../adr/0014-run-the-host-on-debian-rather-than-dietpi.md)).
- It reaches GitHub over HTTPS.
- The host's age identity ([ADR 0012](../adr/0012-choose-the-secrets-backend-sops-and-age-or-1password.md)):
  on a reinstall, you have copied it from its backup to `/etc/home-server/age.key` with one copy, streamed
  over `ssh` into the host's memory ([install guide](install-debian.md#copy-the-age-identity)); on a new
  host, there is none, and this version of the script creates none: the key step, which creates it and has
  you keep a backup copy in your 1Password, arrives with [#8](../../prds/8-secrets-backend.md).
- You have checked the host's SSH key fingerprint on its console before your first `ssh`
  ([install guide](install-debian.md#check-the-host-key-before-the-first-connection)).
- For a reinstall of the existing host, the last backup on the NAS is recent, and you have taken a snapshot or
  copy of the backup share on the NAS: you restore from that before any stack starts (step 8), not from the
  share the backup writes to.

## Steps

1. Log in over SSH as the admin user and become root (`sudo -i`, with the password whose hash you put in the
   preseed).
2. The preseed has downloaded the bootstrap script, by the **full commit SHA** of a commit you have reviewed
   on `main` (a tag can be moved), to `/root/bootstrap.sh`; it did not run it. Check it against your own
   clone of the repository, and read it before running it. Never pipe it into a shell. GitHub serves a fork's
   commit from the same `raw.githubusercontent.com` URL, so check that the SHA is on `main`, not only that it
   exists:

   ```bash
   # on your own machine, in your clone:
   git fetch origin
   git merge-base --is-ancestor <full-commit-sha> origin/main && echo on-main   # must print on-main
   git show <full-commit-sha>:bootstrap/bootstrap.sh | sha256sum
   ```

   On the host, as root, check it (without the preseed, download it the same way first):

   ```bash
   # only if the preseed did not download it:
   curl -fsSLo /root/bootstrap.sh \
     https://raw.githubusercontent.com/timothymamo/home-server/<full-commit-sha>/bootstrap/bootstrap.sh
   sha256sum /root/bootstrap.sh     # must equal the value from your clone
   less /root/bootstrap.sh
   ```

   Optionally, to install exactly the commit you checked rather than whatever `main` holds by then, pin it in
   `pull.env` before running the script, which honours it. Write the line exactly so: `HOME_SERVER_REF=`, then
   `main` or a full 40-character commit SHA, with no space around `=`, no quotes and no trailing space. The
   script checks the whole file against the grammar in the
   [ansible-pull guide](ansible-pull.md#pin-a-commit-and-roll-back) and refuses a tag, a short SHA, an empty ref
   or any line outside that grammar before it installs anything.

   ```bash
   install -d -o root -g root -m 0700 /etc/home-server
   echo 'HOME_SERVER_REF=<full-commit-sha>' > /etc/home-server/pull.env
   ```

   The timers then stay on that commit until you change the line back to `main`
   ([ansible-pull](ansible-pull.md)). Then run it:

   ```bash
   bash /root/bootstrap.sh
   ```

   The script refuses to run as anyone but root. `bash /root/bootstrap.sh --help` lists its three forms (and
   needs no root).
3. The script installs `git` and `python3-venv`, clones the repository into ansible-pull's checkout
   (`/var/lib/home-server/checkout`, mode `0700`) at the ref `pull.env` pins, or `main`, creates
   `/opt/home-server/venv` with the ansible-core of `bootstrap/requirements-host.txt` (every package pinned by
   version and SHA-256, installed with `--require-hashes`: the same versions CI tests with), and installs the
   collections of `requirements.yml` into `/opt/home-server/collections`. `age` and a pinned `sops` come with
   the key step (#8). After the checkout it prints `installed commit: <sha>` (`git rev-parse HEAD` of the
   checkout): compare it with the commit you checked in your own clone in step 2. With `main` it can be a
   later commit; check that one the same way before you go on, in your clone:

   ```bash
   git fetch origin
   git merge-base --is-ancestor <sha> origin/main && echo on-main   # must print on-main
   git show <sha>:bootstrap/bootstrap.sh | sha256sum                # and read what changed since yours
   ```

   That printed commit covers only this first step. Step 7 (`--pull`) checks the ref out again: unpinned,
   it runs whatever `main` holds at that moment, not this commit.
4. It sets `umask 077` before it writes anything, so no key file can ever exist with wider permissions. It
   never reads, writes or overwrites `/etc/home-server/age.key`, never reads a key from the terminal or its
   arguments, and never asks you to paste one. Planned with #8: if the file is there (your copy of a
   reinstall), the script checks it is owned by root with mode `0400` and uses it; if not, it creates the
   host's age identity and prints its **public** key. A new host identity is backed up as a copy in your
   1Password (step 6).
5. It writes `/etc/home-server/pull.env` (`HOME_SERVER_REPO`, and `HOME_SERVER_REF=main` and
   `HOME_SERVER_PLAYBOOK=playbooks/site.yml` where the file has none: a pin you wrote there is kept) and
   **stops**, before any `ansible-pull` run. Nothing has decrypted yet.
6. With a newly created age identity only (from #8): on your own machine, add its public key to `.sops.yaml` and run
   `sops updatekeys` on every `*.sops.yaml`, in a commit of your own, and merge it
   ([Add a secret](add-a-secret.md)); save a copy of the private key in your 1Password as its backup, without it ever reaching
   your terminal, scrollback, clipboard or a file on your own machine: copy it into the host's memory, stream
   it from there into 1Password, and remove the copy.

   ```bash
   # on the host:
   sudo rm -f /dev/shm/age.key
   sudo install -o admin -g admin -m 0400 /etc/home-server/age.key /dev/shm/age.key   # your admin user
   # on your own machine:
   ssh admin@homeserver 'cat /dev/shm/age.key' \
     | op document create - --file-name age.key --title '<age identity item>' --vault '<vault>'
   # on the host:
   rm -f /dev/shm/age.key
   ```

   If any step fails, run `rm -f /dev/shm/age.key` on the host (or reboot it) before you try again.
   `/dev/shm` is memory (tmpfs) and can be swapped out; the key's protection at rest is the host's disk,
   which holds it in `/etc/home-server/age.key` anyway.

   A copied identity that is already a recipient needs nothing here.
7. Run the first `ansible-pull` in the foreground. It checks out `HOME_SERVER_REF` from `pull.env` again and
   prints it (`this run checks out HOME_SERVER_REF=...`) before it starts: with `main`, that is whatever `main`
   holds at that moment. To run a commit you have checked, set `HOME_SERVER_REF` in `pull.env` to its full SHA
   first, after checking it in your own clone as in step 3: with a new age identity (from #8), the merged
   commit that adds the host's recipient to `.sops.yaml` (step 6), or a later one.

   ```bash
   bash /root/bootstrap.sh --pull               # a new host
   bash /root/bootstrap.sh --pull --host-only   # a reinstall: the host play only, no stack yet
   ```

   `--pull` does not run `ansible-pull` as a child of your shell: it starts it as a transient unit with
   `systemd-run --wait --pipe --collect`, with the pull services' properties (`EnvironmentFile=` pull.env,
   the default `HOME_SERVER_PLAYBOOK`, the root-only runtime folder `/run/home-server`, the UTF-8 locale
   `LC_ALL=C.UTF-8` ansible-core needs), under the same lock
   (`flock /run/home-server/pull.lock`), so it waits for a timer run and a timer run waits for it, and with the
   same way of finding the age identity as the pull services (`SOPS_AGE_KEY_FILE=/etc/home-server/age.key`, a
   path, never the key) and the same `ansible-pull --full` (the whole history, so the checkout's `main` can
   fast-forward on later runs), and shows its output here. Its `'${HOME_SERVER_...}'` values are single-quoted, so
   systemd fills them in from `pull.env`, not your shell.

   Read its output; a failure here is usually the key, the network, or a value missing from the secrets.
   `--host-only` writes `HOME_SERVER_PLAYBOOK=playbooks/host.yml` into `pull.env` and creates
   `/etc/home-server/restore-pending`, so this run and every timer run after it configure the host (users,
   SSH, packages, mounts, backup) but install no Docker and start no stack, and the backup refuses to run at
   all while the marker exists: a backup during a part-done restore would delete from the NAS every file not
   yet restored.
8. A reinstall only: restore `/srv/appdata` from your snapshot or copy of the backup share, path for path, as
   the design's [appdata layout](../design/compose-stacks.md#appdata-layout) and the cut-over guide of
   [#16](../../prds/16-cut-over-and-decommission.md) say, with `home-server-restore <snapshot>`, which also sets
   the owners without following symlinks ([ownership plan](../design/ownership.md#restore)). Then switch to the whole playbook, remove
   the marker, and start a full run, which deploys the stacks on the restored data. Set the line, never delete
   it: the `pull` role keeps whatever `HOME_SERVER_PLAYBOOK` the file holds.

   ```bash
   sed -i 's|^HOME_SERVER_PLAYBOOK=.*|HOME_SERVER_PLAYBOOK=playbooks/site.yml|' /etc/home-server/pull.env
   grep '^HOME_SERVER_PLAYBOOK=' /etc/home-server/pull.env   # must print HOME_SERVER_PLAYBOOK=playbooks/site.yml
   rm /etc/home-server/restore-pending
   systemctl start home-server-pull-full
   ```

9. Check the result:

   ```bash
   systemctl list-timers 'home-server-*'
   journalctl -u home-server-pull -u home-server-pull-full -n 50
   stat -c '%U %a %n' /etc/home-server /var/lib/home-server/checkout /opt/home-server /run/home-server
   ```

   The last line shows `root 700`, `root 700`, `root 755` and `root 700`.

## After the bootstrap

The host is now managed by the repository: change it through a PR, never by editing files on the host (the
daily full run puts them back). [How ansible-pull runs](ansible-pull.md) covers what happens next, including
how to cut the host off from `main` at once.
