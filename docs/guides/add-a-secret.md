# Add a secret

How the maintainer gives the host a new secret, or a real value that must not be in git in plain text.
Planned: the backend is [ADR 0012](../adr/0012-choose-the-secrets-backend-sops-and-age-or-1password.md)'s,
which is Proposed (the maintainer decides; SOPS and age recommended), and its wiring arrives with
[plan-04](../../prds/plan-04-secrets-backend.md). Both procedures are here until the choice is made; the other
one is removed then.

Only the maintainer handles secret values and real values, and only the maintainer changes `.sops.yaml` and
the `*.sops.yaml` files (CLAUDE.md, Project rules): anyone can encrypt to the recipients, and a reviewer cannot
read what an encrypted file holds, so an encrypted change from anyone else could not be checked. An agent's PR
names the new variable, in `inventories/example/` with a made-up value and in its PRD; it never touches an
encrypted file (it could not add even a placeholder without decrypting), and never decrypts, reads or writes a
real value (CLAUDE.md, rule 3).

## Name it

Variables follow the role that uses them (`mounts_smb_password`), or, for a stack, go under
`compose_stacks_env.<stack>` with the name the Compose file reads (`DUCKDNS_TOKEN`). The PR that introduces
one adds a made-up value under the same name in `inventories/example/` so the tests pass, such as `changeme`
or `admin@example.com`.

SSH public keys (`ssh_authorized_keys`) are not secrets: they go in plain text in `inventories/home/`, with
their comments removed, so review sees which key is added, unless
[ADR 0015](../adr/0015-keep-the-real-host-values-with-the-secrets.md) is decided otherwise.

## With SOPS and age (Option A)

Once the PR that names the variable is merged (or before it, if the variable is harmless unset), on your own
machine, with `sops` installed and your age identity:

```bash
sops inventories/home/host_vars/homeserver/secrets.sops.yaml
```

Add the key and its value in the editor that opens, save, and commit the file in a signed commit of your own
on a branch (`git commit -S`, with a signing key registered on your GitHub account: the author check fails an
unsigned commit that touches an encrypted file); a pre-commit hook that checks every value is encrypted stops a plain file here. How it reaches `main`
is decision D17 of the [design](../design.md#decisions-for-the-maintainer); the recommendation is a ruleset
bypass for your account alone in the mode "for pull requests only": push the branch, open a PR, let CI run
(gitleaks, the encrypted-values check and the author check), and merge it on GitHub yourself once the checks
pass, without a second review. Never push to `main` directly: CI would not run first, and the commit would
not carry GitHub's web-flow signature that commit verification (D5) expects. The bypass covers your account
everywhere in the repository and every token of it, so keep 2FA on and no classic personal access token with
`repo` scope on a shared machine. The diff shows the key you added and an encrypted value. The host decrypts
it on its next run with its own identity.

- **Rotate a value:** edit it the same way; the old value stays in git history, encrypted, so rotate it at its
  source too if it may have leaked.
- **Add or replace a recipient** (a new host identity, a new key of yours): change `.sops.yaml`, then
  `sops updatekeys` on every `*.sops.yaml` file, in one signed commit of your own. A new host's identity must be
  merged before `bootstrap.sh --pull` ([Bootstrap a host](bootstrap-a-host.md)).
- **Back up** the host's age identity in your 1Password; it is the one secret the repository cannot rebuild.

## With 1Password (Option B)

1. Add the item, or a field to an existing item, in the host's vault, which only the host's service account
   can read.
2. In a PR, add the variable to `inventories/home/` as a lookup of its reference, such as
   `op://<vault>/<item>/<field>`; the reference is not secret. Review checks that every new reference names an
   item the PRD lists and is rendered only into a `0600` file by a task with `no_log`: the token can read
   every item in the vault, so a stray reference could expose another secret.
3. The host reads it on its next run with its service account token.

- **Rotate a value:** change it in 1Password; the host picks it up on its next full run
  (`systemctl start home-server-pull-full` to apply it now).
- **Rotate the token:** create a new one for the service account, write it to `/etc/home-server/op-token` on
  the host (root, mode `0400`, with `umask 077`), and revoke the old one. The pull services, and
  `bootstrap.sh --pull` through `systemd-run`, read it with `LoadCredential=`, never from their environment;
  never export it in a shell to start a run by hand: use `systemctl start home-server-pull-full`.

## After it is applied

Check the file that uses it on the host has mode `0600` (a stack's `.env`, `/etc/home-server/smb-credentials`)
and that `journalctl -u home-server-pull` does not show the value.
