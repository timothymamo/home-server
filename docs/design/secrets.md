# Secrets

Two backends were asked for; [ADR 0012](../adr/0012-choose-the-secrets-backend-sops-and-age-or-1password.md)
weighs them, recommends **SOPS with age**, and is **Proposed: the maintainer decides**. Until it is accepted,
the PRDs that need a secret are written so either backend fits: roles take secrets as ordinary variables, and
only the inventory layer (vars plugin or lookup) depends on the backend.

| | SOPS and age | 1Password service account |
|---|---|---|
| Where the secrets live | In this repository, as `*.sops.yaml` files whose values are encrypted to the host's age public key and the maintainer's | In a 1Password vault the service account can read |
| What the host holds | One age private key, `/etc/home-server/age.key` | One service account token, `/etc/home-server/op-token`, delivered to the run by `LoadCredential=` |
| What a run needs | Nothing outside the host: decryption is local | 1Password's API, reached over the network, within the account's rate limits |
| Adding a secret | An agent's PR names the variable; the maintainer runs `sops` on their machine and commits the encrypted value in a commit of their own | The maintainer adds an item in 1Password, and a PR adds the reference to it |
| Review | The PR shows which key changed, never its value, so only the maintainer may change these files | The PR shows the reference; the value's change is invisible to git, so every new reference is checked against the PRD |
| History | Every version of every secret is in git, encrypted, forever (the repository is public) | 1Password keeps the item's history, outside git |
| Tooling | `sops` on the host and the maintainer's machine; the `community.sops` collection | The `op` CLI on the host; the `community.general.onepassword` lookup |

Either way:

- The agents never decrypt. They hold no age private key and no 1Password token (CLAUDE.md, rule 3, and the
  deny rules of [ADR 0006](../adr/0006-keep-the-host-secrets-for-one-command-and-the-1password-token-out-of-what-it-starts.md)
  already refuse `op`). A change that needs a new secret names the variable in `inventories/example/` (with a
  made-up value) and in its PRD; the maintainer adds the value.
- **Only the maintainer changes encrypted files** (CLAUDE.md, Project rules). With SOPS, anyone can encrypt
  to the public recipients, so a PR could replace `secrets.sops.yaml` with values of its author's choosing
  (an SSH key, a password hash) that the reviewer sees only as ciphertext and the host applies as root. So
  `.sops.yaml` and every `*.sops.yaml` are changed only in the maintainer's own commits; CODEOWNERS names
  the maintainer for them, and an agent's PR that touches one is refused. An agent cannot add a placeholder
  to an existing SOPS file anyway: that needs the data key, which means decrypting. How the maintainer's own
  commits reach `main` is decision [D17](decisions.md#decisions-for-the-maintainer).
- **Checks, not only review.** Two required CI checks back that rule (a later `.github` change, #8):
  every value in every `*.sops.yaml` is encrypted (`sops` metadata present, no plain value), and a PR that
  changes `.sops.yaml` or a `*.sops.yaml` fails unless the maintainer opened it and every commit touching one
  is signed by the maintainer's account (verified by GitHub), never judged by a commit's author name or email,
  which the pusher sets. GitHub signs with web-flow every commit it creates for any user ("Update branch",
  "Resolve conflicts", the web editor, the API), so a web-flow commit passes only if its author resolves to
  the maintainer's account and it is a merge commit that brings each encrypted file in unchanged from one of
  its parents (or, the alternative, the maintainer rebases locally and signs, and web-flow commits never pass). Since a `pull_request` run uses the PR's own copy of
  a workflow, that check runs from the base branch's copy (`pull_request_target`, no checkout of the PR's
  code, read-only permissions, no secrets; #8 has the details), and the workflow is in CODEOWNERS as the
  human layer. On the maintainer's machine, a
  pre-commit hook that runs the same encrypted-values check stops a plain file before it is ever committed.
- **Option B's counterpart:** a PR could add an `op://` reference to any item the service account can read
  and render it somewhere readable. The vault is the host's alone, and review checks that every new
  reference names an item the PRD lists, rendered only into a `0600` file with `no_log`.
- **Public keys are not secrets.** `ssh_authorized_keys` (public keys, without their comments) stays in plain
  text where review can see it, so a PR cannot slip in a key unseen; it goes in an encrypted file only if the
  maintainer decides a public key is real data ([ADR 0015](../adr/0015-keep-the-real-host-values-with-the-secrets.md),
  D2). The admin password hash is a secret and lives in the backend.
- The molecule scenarios use made-up values passed as plain variables in `converge.yml` (`changeme`,
  `example.com`), never the backend.
- The [Add a secret](../guides/add-a-secret.md) guide is the maintainer's procedure for both.
