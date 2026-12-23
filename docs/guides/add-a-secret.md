# Add a secret

How the maintainer gives the host a new secret, or a real value that must not be in git in plain text.
Planned: the backend is SOPS and age
([ADR 0012](../adr/0012-choose-the-secrets-backend-sops-and-age-or-1password.md)), and its wiring arrives
with [#8](../../prds/8-secrets-backend.md).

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
their comments removed, so review sees which key is added
([ADR 0015](../adr/0015-keep-the-real-host-values-with-the-secrets.md)). Real, non-secret values (the domain,
the NAS's address, e-mail addresses) are encrypted like secrets.

## Encrypt it with SOPS and age

Once the PR that names the variable is merged (or before it, if the variable is harmless unset), on your own
machine, with `sops` installed and your age identity:

```bash
sops inventories/home/host_vars/homeserver/secrets.sops.yaml
```

Add the key and its value in the editor that opens, save, and commit the file in a signed commit of your own
on a branch (`git commit -S`, with a signing key registered on your GitHub account: the author check fails an
unsigned commit that touches an encrypted file); a pre-commit hook that checks every value is encrypted stops a plain file here. How it reaches `main`
is decision D17 of the [design](../design/decisions.md#decisions-for-the-maintainer): a ruleset bypass for your
account alone in the mode "for pull requests only". Push the branch, open a PR, let CI run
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
  Back it up and put it back by streaming it over `ssh` ([Bootstrap a host](bootstrap-a-host.md#steps), step
  6), never through your terminal or a file. On a reinstall it goes back to the host with one copy into the
  host's memory, never on the installer's USB stick
  ([Install Debian on the host](install-debian.md#copy-the-age-identity)).

## After it is applied

Check the file that uses it on the host has mode `0600` (a stack's `.env`, `/etc/home-server/smb-credentials`)
and that `journalctl -u home-server-pull` does not show the value.
