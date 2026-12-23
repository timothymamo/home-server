# 0015. Keep the host's real, non-secret values with the secrets, in the secrets backend

- Status: **Proposed. This is a decision for the maintainer** (decision D2 of the
  [design](../design.md#decisions-for-the-maintainer)); the recommendation is to keep them in the secrets
  backend. Until it is accepted, roles take these values as plain variables and the inventories hold only
  made-up ones, so any option fits them.
- Date: 2026-12-23

## Context

The host needs values that grant no access but are real data from the maintainer's systems: the public
domain, the NAS's address and share names, the admin user's name, the e-mail addresses (ACME, git identity,
notifications), the WireGuard endpoint. The project rule "Never commit real data" keeps them out of git in
plain text, and the repository is public. Yet the design's goal is that the host is rebuilt from the
repository, one key and the NAS ([design: goals](../design.md#goals-and-non-goals)), and
[ADR 0010](0010-sync-the-host-with-ansible-pull-and-no-control-machine.md)'s ansible-pull run needs every
value, unattended.

Two questions the rule does not answer by itself:

- Is a value that is in git **encrypted** (SOPS) "real data committed"? Its ciphertext is public forever;
  its plain text is not.
- Is an SSH **public** key real data? It grants nothing, but its comment usually names a user and a machine,
  and the key identifies the maintainer across services. Keeping it encrypted hides from review which key a
  PR adds, which is the attack the [security model](../design.md#security-model) worries about.

The secrets backend itself is [ADR 0012](0012-choose-the-secrets-backend-sops-and-age-or-1password.md)'s
(Proposed).

## Decision

**Recommended: the real, non-secret values live where the secrets live. With SOPS (ADR 0012's
recommendation), they are encrypted in the same `*.sops.yaml` files, and the project rule is read as "never
commit real data in plain text", which an encrypted value satisfies. With 1Password, they are items in the
host's vault. SSH public keys, with their comments removed, are not real data: they stay in plain text in
`inventories/home/`, where review sees them.**

- Only the maintainer writes these values, in the backend, as for the secrets (CLAUDE.md, Project rules).
- If accepted, the "Never commit real data" rule in CLAUDE.md is reworded in the same PR to say that an
  encrypted value in a SOPS file is allowed and a plain one never is; the rule's original wording stays until
  then.
- The inventories' shape follows: `inventories/home/` holds only choices that are not real data (stacks,
  schedule, versions) and the public keys; `inventories/example/` holds made-up values for every variable.

## Alternatives considered

- **(c) A host-local file, `/etc/home-server/host.yml`, written at bootstrap.** Keeps git free of even
  ciphertext, but the host is no longer rebuilt from the repository and one key: the file must be backed up
  and restored by hand, a change to it is not reviewed or versioned, and the daily full run cannot put it
  back.
- **Encrypt the SSH public keys too.** Treats them as real data, at the cost of review: a PR could swap the
  authorized key unseen, which the "only the maintainer changes encrypted files" rule then has to catch alone.
- **Plain text for every non-secret value.** Contradicts the project rule as written; rejected.

## Consequences

- With SOPS, the public repository holds the real values' ciphertext forever; a later leak of the host's
  identity exposes them with the secrets (ADR 0012's same risk).
- The maintainer edits the encrypted files for every real value a PRD needs; agents name the variable only.
- [plan-01](../../prds/plan-01-bootstrap-and-ansible-pull.md) (inventory shape),
  [plan-02](../../prds/plan-02-base-host-users-ssh-packages.md) (public keys, user name) and
  [plan-04](../../prds/plan-04-secrets-backend.md) (where the values are moved) depend on this decision.
