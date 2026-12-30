# Secrets

The backend is **SOPS with age** ([ADR 0012](../adr/0012-choose-the-secrets-backend-sops-and-age-or-1password.md),
Accepted, decision D1); a 1Password service account was considered and rejected there. Roles take secrets as
ordinary variables, and only the inventory layer (the `community.sops.sops` vars plugin) depends on the
backend. The real, non-secret host values are encrypted in the same files
([ADR 0015](../adr/0015-keep-the-real-host-values-with-the-secrets.md), decision D2).

| | SOPS and age |
|---|---|
| Where the secrets live | In this repository, as `*.sops.yaml` files whose values are encrypted to the host's age public key and the maintainer's |
| What the host holds | One age private key, `/etc/home-server/age.key` (root, mode `0400`, in `/etc/home-server`, mode `0700`), backed up in the maintainer's 1Password |
| What a run needs | Nothing outside the host: decryption is local |
| Adding a secret | An agent's PR names the variable; the maintainer runs `sops` on their machine and commits the encrypted value in a commit of their own |
| Review | The PR shows which key changed, never its value, so only the maintainer may change these files |
| History | Every version of every secret is in git, encrypted, forever (the repository is public) |
| Tooling | `sops` (and `age-keygen`) on the host and the maintainer's machine; the `community.sops` collection |

Rules:

- The agents never decrypt. They hold no age private key (CLAUDE.md, rule 3). A change that needs a new
  secret names the variable in `inventories/example/` (with a made-up value) and in its PRD; the maintainer
  adds the value.
- **The host's identity never travels on the installer's USB stick.** It is created on the host by
  `bootstrap.sh`, or, for a reinstall, copied to `/etc/home-server/age.key` once after the install and before
  `bootstrap.sh`, streamed from 1Password over `ssh` into the host's memory (tmpfs, `/dev/shm`), never into a
  file on a disk on the way, and only after the maintainer has compared the host's SSH key fingerprint with
  the one on its console ([Install Debian on the host](../guides/install-debian.md#9-copy-the-age-identity)). A new host's
  identity is generated on the host, and the maintainer also stores a copy of its private key in 1Password
  as its backup ([A6](decisions.md#answers-to-the-plans-open-points)), streamed the same way, never shown in
  a terminal, before registering its public key in `.sops.yaml`; the maintainer checks the copy against the
  public key `bootstrap.sh` printed. The step reaches the
  [Bootstrap a host](../guides/bootstrap-a-host.md#4-back-up-and-register-a-new-age-identity) guide with
  [#8](../../prds/8-secrets-backend.md#acceptance-criteria). Without that copy, a reinstall would need a new
  identity and every encrypted file re-encrypted to it. tmpfs can be swapped out (the host keeps its swap
  volume): the key's protection at rest is the host's disk itself, which holds its plaintext copy in
  `/etc/home-server/age.key` anyway.
- **Only the maintainer changes encrypted files** (CLAUDE.md, Project rules). Anyone can encrypt
  to the public recipients, so a PR could replace `secrets.sops.yaml` with values of its author's choosing
  (an SSH key, a password hash) that the reviewer sees only as ciphertext and the host applies as root. So
  `.sops.yaml` and every `*.sops.yaml` are changed only in the maintainer's own commits; CODEOWNERS names
  the maintainer for them, and an agent's PR that touches one is refused. An agent cannot add a placeholder
  to an existing SOPS file anyway: that needs the data key, which means decrypting. How the maintainer's own
  commits reach `main` is decision [D17](decisions.md#decisions-for-the-maintainer).
- **Checks, not only review.** Two required CI checks back that rule (a later `.github` change, #8):
  every value in every `*.sops.yaml` is encrypted (`sops` metadata present, no plain value), and a PR that
  changes `.sops.yaml` or a `*.sops.yaml` fails unless the maintainer opened it and every commit that
  introduces encrypted content (a blob that differs from that file's blob in every parent) is signed by the
  maintainer's account (verified by GitHub), never judged by a commit's author name or email, which the pusher
  sets. GitHub signs with web-flow every commit it creates for any user ("Update branch", "Resolve conflicts",
  the web editor, the API), so a web-flow commit that introduces content always fails, whoever its author; a
  clean merge, which brings each encrypted file in unchanged, introduces nothing. On a PR that touches an
  encrypted file, every other commit that changes an encrypted path must also be the maintainer's (author
  and committer) and verified, but for a clean merge: one whose encrypted files match the base tip's, or come
  unchanged from one parent while the other left them as every merge base had them (a forward merge of
  `main`, even one `main` has since moved past, or the PR's own side); so neither a rollback nor the replay
  of a value a later commit superseded gets through, whoever opened the PR ([PRD #8](../../prds/8-secrets-backend.md)
  has the full rule). Since a `pull_request` run uses the PR's own copy of
  a workflow, that check runs from the base branch's copy (`pull_request_target`, no checkout of the PR's
  code, read-only permissions, no secrets; #8 has the details), and the workflow is in CODEOWNERS as the
  human layer. On the maintainer's machine, a
  pre-commit hook that runs the same encrypted-values check stops a plain file before it is ever committed.
- **Public keys are not secrets.** `ssh_authorized_keys` (public keys, without their comments) stays in plain
  text where review can see it, so a PR cannot slip in a key unseen
  ([ADR 0015](../adr/0015-keep-the-real-host-values-with-the-secrets.md), D2). The admin password hash is a
  secret and lives in the backend.
- The molecule scenarios use made-up values passed as plain variables in `converge.yml` (`changeme`,
  `example.com`), never the backend.
- The [Add a secret](../guides/add-a-secret.md) guide is the maintainer's procedure.
