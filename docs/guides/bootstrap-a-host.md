# Bootstrap a host

How the maintainer brings a freshly installed machine under management, so that it applies this repository to
itself from then on. Planned: `bootstrap/bootstrap.sh` arrives with
[plan-01](../../prds/plan-01-bootstrap-and-ansible-pull.md), and the key step with
[plan-04](../../prds/plan-04-secrets-backend.md). Only the maintainer does this, on the host; no agent runs it.

## Before you start

- The machine is installed with Debian 13, minimal, with an SSH server, and your SSH public key in the admin
  account you created during the install (or DietPi, if [ADR 0014](../adr/0014-run-the-host-on-debian-rather-than-dietpi.md)
  is decided the other way).
- It reaches GitHub over HTTPS.
- You have the secrets backend's key at hand: the host's age identity (or you let the script create one), or
  the 1Password service account token ([ADR 0012](../adr/0012-choose-the-secrets-backend-sops-and-age-or-1password.md)).
- For a reinstall of the existing host, the last backup on the NAS is recent: the stacks come up with the data
  you restore, not with empty folders.

## Steps

1. Log in over SSH and become root.
2. Download the bootstrap script from a release tag or a commit you have reviewed on `main`, and read it
   before running it. Never pipe it into a shell.

   ```bash
   curl -fsSLo /root/bootstrap.sh \
     https://raw.githubusercontent.com/timothymamo/home-server/<tag-or-commit>/bootstrap/bootstrap.sh
   less /root/bootstrap.sh
   bash /root/bootstrap.sh
   ```

3. The script installs `git`, `python3-venv`, the backend's tool and a pinned ansible-core in
   `/opt/home-server/venv`.
4. When it asks, paste the backend's key (it is not echoed). With SOPS and age it can instead create the host's
   identity and print its **public** key: add that public key to `.sops.yaml` through a PR, re-encrypt the
   secrets for it (`sops updatekeys`), and merge before step 5's run can decrypt anything.
5. The script writes `/etc/home-server/pull.env` and runs the first `ansible-pull` in the foreground. Read its
   output; a failure here is usually the key, the network, or a value missing from the secrets.
6. Check the result:

   ```bash
   systemctl list-timers 'home-server-*'
   journalctl -u home-server-pull -n 50
   ```

7. Restore the services' data from the NAS if this is a reinstall (the cut-over guide of
   [plan-12](../../prds/plan-12-cut-over-and-decommission.md) has the mapping), then start a run so the stacks
   come up on it: `systemctl start home-server-pull-full`.

## After the bootstrap

The host is now managed by the repository: change it through a PR, never by editing files on the host (the
daily full run puts them back). [How ansible-pull runs](ansible-pull.md) covers what happens next.
