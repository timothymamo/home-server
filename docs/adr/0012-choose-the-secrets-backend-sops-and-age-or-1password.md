# 0012. Keep the host's secrets in the repository encrypted with SOPS and age, rather than in 1Password

- Status: Accepted (the maintainer chose Option A, SOPS and age, on 2026-12-23, decision D1 of the
  [design](../design/decisions.md#decisions-for-the-maintainer); Option B, 1Password, is kept below as the
  option considered and rejected)
- Date: 2026-12-23

## Context

The host needs secrets: the NAS's SMB credentials, the admin user's password hash, the DNS provider's token
for ACME, Authelia's secrets, the VPN client's WireGuard private key, InfluxDB's tokens and password, the mail
account speedtest-tracker sends with, the notifiarr key, and the like. Today they are in a plain `.env` on the
host, made by hand. The design also needs the host's real, non-secret values (the domain, the NAS's address,
the user name), which the project rule "Never commit real data" keeps out of git in plain text (decision D2 of
the [design](../design/decisions.md#decisions-for-the-maintainer)).

Constraints:

- `ansible-pull` runs on the host, unattended, every 30 minutes and at boot ([ADR 0010](0010-sync-the-host-with-ansible-pull-and-no-control-machine.md)).
- The repository is public.
- The agents never hold a decryption key or a token (CLAUDE.md, rule 3); the agents' deny rules already
  refuse `op` ([ADR 0006](0006-keep-the-host-secrets-for-one-command-and-the-1password-token-out-of-what-it-starts.md)).
- The molecule tests use no credentials.

The maintainer named two options in issue #2.

### Option A: SOPS and age, in the repository

Secrets live in `*.sops.yaml` files in the inventory (`inventories/home/host_vars/homeserver/secrets.sops.yaml`),
their keys in clear and their values encrypted to two age recipients: the host's and the maintainer's. The
`community.sops.sops` vars plugin decrypts them on the host during each run with the age identity at
`/etc/home-server/age.key` (mode `0400`, root). The maintainer edits them with `sops` on their own machine and
commits them through a PR.

- For: decryption is local, so a run needs no network beyond GitHub and works at boot and during an outage of
  any third party; secrets are versioned with the code that uses them, so a PR that adds a service and its
  secret is one reviewable change (the diff shows which key changed, not the value); no rate limit; no
  account or subscription; the gitleaks configuration already detects age private keys
  (`dev/gitleaks.toml`), so a leaked identity is caught before commit.
- Against: the encrypted values are public forever, so a later break of the cipher or a leak of the
  identity exposes every past version (mitigated by a post-quantum age identity, which age supports and
  `sops` must be confirmed to accept, and by rotating a secret's value, not only the key, after a leak);
  rotating the age key means re-encrypting every file (`sops updatekeys`); `sops` is one more tool on the host
  and the maintainer's machine; the host's identity is a single file that must be backed up (in the
  maintainer's 1Password, read by hand only); anyone can encrypt to the public recipients, so a PR could
  replace an encrypted value with one of its author's choosing that the reviewer cannot read, which is why
  only the maintainer changes the encrypted files (Decision); a new host's identity must be registered in
  `.sops.yaml` before its first run can decrypt, so the bootstrap has two steps.

### Option B: a 1Password service account

Secrets live in a 1Password vault that one service account can read. The host holds the token in
`/etc/home-server/op-token` (mode `0400`, root, in `/etc/home-server`, mode `0700`), which the pull services
load with systemd's `LoadCredential=`, so the token is a file in the unit's credentials directory and not in
the environment every module and child process of the run would inherit (as it would with
`EnvironmentFile=`); only a lookup (`community.general.onepassword` given the token, or `op read` through a
wrapper that sets it for `op` alone) reads it, for each item during the run. That keeps the token out of
environments, process listings and accidental dumps; it does not keep it from a malicious task, which runs as
root and can read the credentials directory, so review of what reaches `main` remains the control. The first
run, `bootstrap.sh --pull`, runs before the units exist, so it starts `ansible-pull` as a transient unit,
`systemd-run --wait --pipe --collect -p LoadCredential=op-token:/etc/home-server/op-token ...`, with the
services' other properties and lock: the token is never exported into a shell or put on a command line. (With
Option A the same `systemd-run` sets `-p Environment=SOPS_AGE_KEY_FILE=/etc/home-server/age.key`.) The
repository holds only the references (`op://<vault>/<item>/<field>`).

- For: no secret, even encrypted, is ever in git; rotation and history are 1Password's; the maintainer already
  uses 1Password and service accounts for the agents' host ([ADR 0006](0006-keep-the-host-secrets-for-one-command-and-the-1password-token-out-of-what-it-starts.md));
  revoking the token cuts the host off at once.
- Against: every run needs 1Password's API, so a run at boot without network, or during an outage, fails
  before it changes anything; service accounts have hourly and daily request limits, and each secret is a
  read (a full run with some thirty secrets, 48 runs a day, needs caching or `--only-if-changed` to stay
  under them); the token reads every item in its vault from any machine until revoked, so it needs a vault of
  its own; a value's change is invisible to git, so a PR cannot show that a service's secret was added with
  it; a PR could add a reference to any item in the vault and render it somewhere readable, so review checks
  every new reference against its PRD; the `op` CLI is a proprietary binary to install and keep current on
  the host.

## Decision

**Option A, SOPS and age.** The deciding forces are the unattended pull at boot (local decryption has no
network dependency and no rate limit) and reviewability (the secret's key travels in the same PR as the
service that uses it). The detail:

- One age identity for the host, post-quantum if the pinned `sops` release accepts age's post-quantum
  recipients (to be confirmed before #8 relies on it; otherwise an X25519 identity first, rotated to a
  post-quantum one once `sops` supports it). It is generated on the host by `bootstrap.sh`'s first step,
  which prints its public key and stops before any run that decrypts; the maintainer adds that key to
  `.sops.yaml` and re-encrypts (`sops updatekeys`) in a commit of their own, merges it, and only then runs
  `bootstrap.sh --pull`. On a reinstall the maintainer copies the backed-up identity, already a recipient,
  to `/etc/home-server/age.key` once after the install and before `bootstrap.sh`, streamed from 1Password
  over `ssh` into the host's memory (tmpfs, `/dev/shm`) and never into a file on a disk on the way, never on
  the installer's USB stick, and only after comparing the host's SSH key fingerprint with the one on its
  console ([Install Debian on the host](../guides/install-debian.md)); the script then uses it and creates
  none. tmpfs can be swapped out: the key's protection at rest is the host's disk itself, which holds its
  plaintext copy in `/etc/home-server/age.key`. A new host's private key is backed up the same way, streamed
  into 1Password, never printed to a terminal: the maintainer keeps that copy as the identity's backup
  (answer A6 of the [design](../design/decisions.md#answers-to-the-plans-open-points), 2026-12-24). The host's private key never leaves the host except as a
  backup in the maintainer's 1Password. Recipients in `.sops.yaml` at the repository root: the host's and
  the maintainer's.
- Only the maintainer changes `.sops.yaml` and the `*.sops.yaml` files, in commits of their own (CLAUDE.md,
  Project rules; CODEOWNERS). An agent's PR names a new variable in `inventories/example/` and in its PRD,
  and the maintainer adds the encrypted value; an agent cannot add even a placeholder to an encrypted file
  without the data key. How those commits reach `main` is decision D17 of the
  [design](../design/decisions.md#decisions-for-the-maintainer).
- The real non-secret values are encrypted in the same files ([ADR 0015](0015-keep-the-real-host-values-with-the-secrets.md),
  Accepted); SSH public keys stay in plain text, without comments, so review sees them.
- Roles never call `sops` themselves: they take variables, and only the inventory's vars plugin decrypts.

[#8](../../prds/8-secrets-backend.md) builds it.

## Alternatives considered

- **Option B, a 1Password service account** (above). Rejected: every run would depend on 1Password's API
  and its rate limits, including the run at boot; a value's change would be invisible to git, so a PR could
  not show a service's secret arriving with the service; and every new `op://` reference would need its own
  review rule. Its advantage, no ciphertext in the public repository, does not outweigh those for one host.
- **Ansible Vault.** Built in, but one symmetric password for every secret, which must sit on the host in a
  file, and whole-file encryption that hides which key changed in a PR.
- **A plain `.env` on the host, as today.** Not reproducible from the repository, no history, no review.
- **HashiCorp Vault or another secrets server.** A service to run, secure and back up, for one host.
- **SOPS with a cloud KMS.** Ties the host's boot to a cloud account.

## Consequences

- `sops` (pinned by version and checksum) on the host, installed by `bootstrap.sh`, and on the maintainer's
  machine; the `community.sops` collection in `requirements.yml`; `.sops.yaml` with the recipients; the
  [Add a secret](../guides/add-a-secret.md) guide's SOPS procedure; a bootstrap in two steps for a new host
  identity. Agents never touch the encrypted files and never decrypt.
- Nothing of Option B is built: no `op` CLI on the host, no token file, no `LoadCredential=` in the pull
  units. The agents' existing `op` deny rules ([ADR 0006](0006-keep-the-host-secrets-for-one-command-and-the-1password-token-out-of-what-it-starts.md))
  stay as they are; they protect the agents' own host, not this one.
- The molecule scenarios pass made-up values as plain variables and never touch the backend.
