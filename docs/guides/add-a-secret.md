# Add a secret

How the maintainer gives the host a new secret, or a real value that must not be in git in plain text.
Planned: the backend is [ADR 0012](../adr/0012-choose-the-secrets-backend-sops-and-age-or-1password.md)'s,
which is Proposed (the maintainer decides; SOPS and age recommended), and its wiring arrives with
[plan-04](../../prds/plan-04-secrets-backend.md). Both procedures are here until the choice is made; the other
one is removed then.

Only the maintainer handles secret values. An agent's PR may name a new variable and add a placeholder for it;
it never decrypts, reads or writes a real value (CLAUDE.md, rule 3).

## Name it

Variables follow the role that uses them (`mounts_smb_password`), or, for a stack, go under
`compose_stacks_env.<stack>` with the name the Compose file reads (`DUCKDNS_TOKEN`). Add a made-up value under
the same name in `inventories/example/` so the tests pass, such as `changeme` or `admin@example.com`.

## With SOPS and age (Option A)

On your own machine, with `sops` installed and your age identity:

```bash
sops inventories/home/host_vars/homeserver/secrets.sops.yaml
```

Add the key and its value in the editor that opens, save, and commit the file through a PR. The diff shows the
key you added and an encrypted value. The host decrypts it on its next run with its own identity.

- **Rotate a value:** edit it the same way; the old value stays in git history, encrypted, so rotate it at its
  source too if it may have leaked.
- **Add or replace a recipient** (a new host identity, a new key of yours): change `.sops.yaml`, then
  `sops updatekeys` on every `*.sops.yaml` file, in one PR.
- **Back up** the host's age identity in your 1Password; it is the one secret the repository cannot rebuild.

## With 1Password (Option B)

1. Add the item, or a field to an existing item, in the host's vault, which only the host's service account
   can read.
2. In a PR, add the variable to `inventories/home/` as a lookup of its reference, such as
   `op://<vault>/<item>/<field>`; the reference is not secret.
3. The host reads it on its next run with its service account token.

- **Rotate a value:** change it in 1Password; the host picks it up on its next full run
  (`systemctl start home-server-pull-full` to apply it now).
- **Rotate the token:** create a new one for the service account, write it to `/etc/home-server/op.env` on the
  host, and revoke the old one.

## After it is applied

Check the file that uses it on the host has mode `0600` (a stack's `.env`, `/etc/home-server/smb-credentials`)
and that `journalctl -u home-server-pull` does not show the value.
