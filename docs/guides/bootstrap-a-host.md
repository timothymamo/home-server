# Bootstrap a host

How the maintainer brings a freshly installed machine under management, so that it applies this repository to
itself from then on. Planned: `bootstrap/bootstrap.sh` arrives with
[plan-01](../../prds/plan-01-bootstrap-and-ansible-pull.md), and the key step with
[plan-04](../../prds/plan-04-secrets-backend.md). Only the maintainer does this, on the host; no agent runs it.

## Before you start

- **`main` is protected, because the host will run it as root.** Check on GitHub, as the design's
  [trust boundary](../design.md#trust-boundary-and-its-preconditions) lists: a pull request with an approving
  review is required, `require_last_push_approval` is on, force-pushes and deletions are blocked, no App, bot
  or agent account can bypass the rule or push to `main` (your own bypass, if any, is "for pull requests
  only", D17), `.github/CODEOWNERS` names you for `bootstrap/`,
  `roles/pull/`, `ansible.cfg`, `requirements.yml`, `inventories/home/`, `.sops.yaml` and `*.sops.yaml` with
  a code owner's review required, and Renovate does not automerge.
- The machine is installed with Debian 13, minimal, with an SSH server, and your SSH public key in the admin
  account you created during the install (or DietPi, if [ADR 0014](../adr/0014-run-the-host-on-debian-rather-than-dietpi.md)
  is decided the other way).
- It reaches GitHub over HTTPS.
- You have the secrets backend's key at hand: the host's age identity from its backup (a reinstall), or none
  and you let the script create one (a new host), or the 1Password service account token
  ([ADR 0012](../adr/0012-choose-the-secrets-backend-sops-and-age-or-1password.md)).
- For a reinstall of the existing host, the last backup on the NAS is recent, and you have taken a snapshot or
  copy of the backup share on the NAS: you restore from that before any stack starts (step 8), not from the
  share the backup writes to.

## Steps

1. Log in over SSH and become root.
2. Download the bootstrap script by the **full commit SHA** of a commit you have reviewed on `main` (a tag can
   be moved), check its checksum against the SHA-256 published in the PR or release notes that introduced it,
   and read it before running it. Never pipe it into a shell.

   ```bash
   curl -fsSLo /root/bootstrap.sh \
     https://raw.githubusercontent.com/timothymamo/home-server/<full-commit-sha>/bootstrap/bootstrap.sh
   sha256sum /root/bootstrap.sh     # must equal the published value
   less /root/bootstrap.sh
   bash /root/bootstrap.sh
   ```

3. The script installs `git`, `python3-venv`, the backend's tool and a pinned ansible-core in
   `/opt/home-server/venv`.
4. It sets `umask 077` before it writes anything secret, so no key file ever exists with wider permissions.
   When it asks, paste the backend's key (read with `read -rs`, so it is not echoed). With SOPS on a new host
   you may instead let it create the host's age identity: it prints the **public** key.
5. It writes `/etc/home-server/pull.env` and **stops**. Nothing has decrypted yet.
6. With a newly created age identity only: on your own machine, add its public key to `.sops.yaml` and run
   `sops updatekeys` on every `*.sops.yaml`, in a commit of your own, and merge it
   ([Add a secret](add-a-secret.md)). A pasted identity that is already a recipient, or a 1Password token,
   needs nothing here.
7. Run the first `ansible-pull` in the foreground:

   ```bash
   bash /root/bootstrap.sh --pull               # a new host
   bash /root/bootstrap.sh --pull --host-only   # a reinstall: the host play only, no stack yet
   ```

   `--pull` does not run `ansible-pull` as a child of your shell: it starts it as a transient unit with
   `systemd-run --wait --pipe --collect`, with the same lock (`/run/home-server/pull.lock`) and the same way
   of reaching the backend's key as the pull services (`SOPS_AGE_KEY_FILE` with SOPS,
   `LoadCredential=op-token:/etc/home-server/op-token` with 1Password), and shows its output here. Never
   export the token or pass it on a command line to get a run going.

   Read its output; a failure here is usually the key, the network, or a value missing from the secrets.
   `--host-only` writes `HOME_SERVER_PLAYBOOK=playbooks/host.yml` into `pull.env` and creates
   `/etc/home-server/restore-pending`, so this run and every timer run after it configure the host (users,
   SSH, packages, mounts, backup) but install no Docker and start no stack, and the backup refuses to run at
   all while the marker exists: a backup during a part-done restore would delete from the NAS every file not
   yet restored.
8. A reinstall only: restore `/srv/appdata` from your snapshot or copy of the backup share, path for path, as
   the design's [appdata layout](../design.md#appdata-layout) and the cut-over guide of
   [plan-12](../../prds/plan-12-cut-over-and-decommission.md) say. Then switch to the whole playbook, remove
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
