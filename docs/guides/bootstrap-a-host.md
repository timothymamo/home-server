# Bootstrap a host

How the maintainer brings a freshly installed machine under management, so that it applies this repository to
itself from then on. It starts where [Install Debian on the host](install-debian.md) ends. Planned: `bootstrap/bootstrap.sh` arrives with
[#5](../../prds/5-bootstrap-and-ansible-pull.md), and the key step with
[#8](../../prds/8-secrets-backend.md). Only the maintainer does this, on the host; no agent runs it.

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
  host, there is none, and the script creates one.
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

   On the host, as root (without the preseed, download it the same way first):

   ```bash
   # only if the preseed did not download it:
   curl -fsSLo /root/bootstrap.sh \
     https://raw.githubusercontent.com/timothymamo/home-server/<full-commit-sha>/bootstrap/bootstrap.sh
   sha256sum /root/bootstrap.sh     # must equal the value from your clone
   less /root/bootstrap.sh
   bash /root/bootstrap.sh
   ```

3. The script installs `git`, `python3-venv`, `age`, a pinned `sops` and a pinned ansible-core in
   `/opt/home-server/venv`.
4. It sets `umask 077` before it writes anything secret, so no key file ever exists with wider permissions.
   If `/etc/home-server/age.key` is there (your copy of a reinstall), it checks the file is owned by root
   with mode `0400` and uses it; it never overwrites it. If not, it creates the host's age identity and
   prints its **public** key. It never asks you to paste a key.
5. It writes `/etc/home-server/pull.env` and **stops**. Nothing has decrypted yet.
6. With a newly created age identity only: on your own machine, add its public key to `.sops.yaml` and run
   `sops updatekeys` on every `*.sops.yaml`, in a commit of your own, and merge it
   ([Add a secret](add-a-secret.md)); back the private key up in your 1Password without it ever reaching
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
7. Run the first `ansible-pull` in the foreground:

   ```bash
   bash /root/bootstrap.sh --pull               # a new host
   bash /root/bootstrap.sh --pull --host-only   # a reinstall: the host play only, no stack yet
   ```

   `--pull` does not run `ansible-pull` as a child of your shell: it starts it as a transient unit with
   `systemd-run --wait --pipe --collect`, with the same lock (`/run/home-server/pull.lock`) and the same way
   of finding the age identity as the pull services (`SOPS_AGE_KEY_FILE=/etc/home-server/age.key`), and shows
   its output here.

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
   the marker, and start a full run, which deploys the stacks on the restored data:

   ```bash
   # in /etc/home-server/pull.env, change the line to:
   #   HOME_SERVER_PLAYBOOK=playbooks/site.yml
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
