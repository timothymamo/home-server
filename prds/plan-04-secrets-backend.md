# PRD plan-04: The secrets backend

**Status:** Draft. Blocked on the maintainer's choice in
[ADR 0012](../docs/adr/0012-choose-the-secrets-backend-sops-and-age-or-1password.md) (Proposed).
**Issue:** none yet. Opened when the maintainer accepts the plan (issue #2); the file is then renamed
`<n>-secrets-backend.md` ([prds/README.md](README.md#migration-plan)).

## Problem

From the mounts on, roles need real secrets and real host values on the host, and the repository may hold
neither in plain text. The roles so far take them as variables; nothing yet supplies those variables on the
host.

## Outcome

On the host, each `ansible-pull` run reads the secrets and the real host values from the chosen backend, in
memory, and passes them to the roles as ordinary variables; the maintainer has a documented way to add,
change and rotate one; the agents and the tests never need the backend.

## Scope

| | In scope | Out of scope |
|---|---|---|
| Option A (SOPS and age) | `.sops.yaml` with the recipients, `community.sops` in `requirements.yml`, the vars plugin enabled in `ansible.cfg`, `inventories/home/host_vars/homeserver/secrets.sops.yaml` with the values plan-02 and plan-03 need, `bootstrap.sh` generating the host's age identity and installing a pinned `sops` | Encrypting the stacks' secrets (each stack's PRD adds its own) |
| Option B (1Password) | The `op` CLI on the host via `bootstrap.sh`, the token file and its `EnvironmentFile=` in the pull service, lookups in `inventories/home/`, caching within a run | A 1Password Connect server |
| Both | The [Add a secret](../docs/guides/add-a-secret.md) guide made exact; the bootstrap guide's key step | Rotating the agents' own secrets ([ADR 0006](../docs/adr/0006-keep-the-host-secrets-for-one-command-and-the-1password-token-out-of-what-it-starts.md)) |

## Acceptance criteria

- [ ] Given the repository, then `make lint-core`'s gitleaks finds no secret, and no file outside the
  backend's (`*.sops.yaml`, or none with Option B) holds a value from the host.
- [ ] Given Option A, then every value in `secrets.sops.yaml` is encrypted (`sops` metadata present, no
  plain value), and `.sops.yaml` lists exactly the host's and the maintainer's age public keys.
- [ ] Given Option B, then the pull service's unit has `EnvironmentFile=/etc/home-server/op.env`, and the
  inventory references items only by `op://` reference.
- [ ] Given the `site` scenario, then it still converges with plain made-up values and no backend.
- [ ] Given `bootstrap.sh`, then the key file it writes is mode `0400`, owner root, and the script never
  echoes the key.
- [ ] The maintainer's apply: an `ansible-pull` run on the host sets the admin user's password hash and
  authorized keys from the backend, and `journalctl -u home-server-pull` shows no secret value.

## Milestones

1. [ ] The maintainer accepts ADR 0012 with one option (status Accepted).
2. [ ] The backend's wiring: configuration, inventory, bootstrap step, guide.
3. [ ] The plan-02 and plan-03 values moved into the backend.

## Decisions and open questions

- D1 and D2 of the [design](../docs/design.md#decisions-for-the-maintainer).
- The maintainer alone creates the key, encrypts the values or fills the vault; an agent's PR may add a key
  with a placeholder value that the maintainer replaces before merging.
- Option A adds `sops` to the host and the maintainer's machine; testing the vars plugin in molecule would add
  `sops` and `age` to the VM (CLAUDE.md, rule 11: the maintainer adds them) and is optional.
