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
- The [Add a secret](../guides/add-a-secret.md) guide is the maintainer's procedure; the next section says
  why its steps are as they are.

## The maintainer's procedure

What the [Add a secret](../guides/add-a-secret.md) guide does, and why. The backend is wired in by
[#8](../../prds/8-secrets-backend.md).

- **How a run reads them.** On every `ansible-pull` run, `community.sops`'s vars plugin (enabled in
  `ansible.cfg`) decrypts `inventories/home/host_vars/homeserver/secrets.sops.yaml` in memory with the host's
  age identity, `/etc/home-server/age.key`, which the pull services name by path (`SOPS_AGE_KEY_FILE`); the
  roles get its values as ordinary variables. The host decrypts a new value on its next run with its own
  identity.
- **Why the task stage (#138).** Ansible's own `host_group_vars` plugin also reads `secrets.sops.yaml`, as
  plain YAML, so it loads every value still encrypted (`ENC[AES256_GCM,...]`); no setting excludes the file
  (`yaml_valid_extensions` cannot drop `.sops.yaml` without dropping `.yaml`). It runs at the task stage, whose
  variables override the inventory stage's, so with `[community.sops] vars_stage = inventory` the ciphertext
  won and the first run on the host got every secret encrypted. `ansible.cfg` sets `vars_stage = task`: both
  plugins then run at the task stage in the order of `vars_plugins_enabled`, `community.sops.sops` last, so the
  decrypted values win. The plugin caches what it decrypted (`vars_cache`, on by default), so a run decrypts
  each file once; at the task stage the plugin still runs for every task, and re-parses its cached YAML each
  time, which only `vars_stage = inventory` avoids. `task` is kept for correctness. The alternative,
  `[vars_host_group_vars] stage = inventory` with both plugins at the inventory stage, works too but changes
  Ansible's own plugin for every vars file, so it was not chosen. Two checks hold this: the `sops_decrypt`
  molecule scenario runs the repository's `ansible.cfg` against a fixture inventory with a really encrypted
  file and fails if the value arrives encrypted, and the `pull` role, first in the play, stops a run in which
  any host variable still holds `ENC[AES256_GCM,` ciphertext, naming the variables and never their values,
  before any role writes one to the host. That check reads every variable of the host, each value as JSON, so
  ciphertext nested in a list or map (`mounts_shares`, `compose_stacks_env`) is found too: inventory
  variables, `ansible_*` connection variables among them (`ansible_ssh_pass`), facts set by `set_fact` and
  magic variables. It reads them through `hostvars`, as Ansible renders them, so an inventory value whose
  template references a variable not defined in the host play (another role's default, a variable only the
  services play sets) stops the check with an undefined-variable error, hidden by `no_log`, rather than a
  ciphertext refusal: inventory templates must resolve in the host play. It skips only the gathered facts
  (`ansible_facts` and each `ansible_<fact>` it injects) and the `sops` metadata key that `host_group_vars`
  loads from every `*.sops.yaml`, whose `mac` is ciphertext by design, and `ansible_failed_task` and
  `ansible_failed_result`, which a `rescue` sets and no vars file holds (they keep a failed task's own vars as
  templates that cannot be rendered outside it). A `no_log` task finds the names, and a visible check
  (`Check that no host variable holds undecrypted sops ciphertext`) refuses them.
- **Why the maintainer alone.** Anyone can encrypt to the recipients, and a reviewer cannot read what an
  encrypted file holds, so an encrypted change from anyone else could not be checked. An agent's PR names the
  new variable, in `inventories/example/` with a made-up value and in its PRD; it never touches an encrypted
  file (it could not add even a placeholder without decrypting), and never decrypts, reads or writes a real
  value (CLAUDE.md, rule 3). The maintainer's encrypted commit may merge before the agents' PR, once that PR
  names the variable: the host accepts a value no role or stack reads yet (a `compose_stacks_env` or
  `compose_stacks_secret_files` key for a stack no `stacks/<stack>/` folder has yet included), so the first
  run after the agents' PR merges applies it (`docs/guides/add-a-secret.md`).
- **Names.** Variables follow the role that uses them (`mounts_smb_password`), or, for a stack, go under
  `compose_stacks_env.<stack>` with the name the Compose file reads (`DUCKDNS_TOKEN`). The PR that introduces
  one adds a made-up value under the same name in `inventories/example/` so the tests pass, such as `changeme`
  or `admin@example.com`; the comments there say which variables are encrypted on the host. A variable whose
  name holds password, passwd, passphrase, secret, token, credential, private_key, api_key or apikey, or has
  pass as a whole part (`db_pass`), is set nowhere else but role defaults (without a real value),
  `inventories/example/`, `molecule/` and the encrypted files: `make lint-core` (`dev/secret-vars.sh`) refuses
  one in a role's `vars/`, a playbook or the other inventories (YAML or INI, a flow mapping or a `name=value`
  pair included), where it would override the decrypted value. SSH public keys go in plain text, their
  comments removed, so review sees which key is added; real, non-secret values are encrypted like secrets
  (ADR 0015, above).
- **The maintainer's machine.** `sops` is the release `bootstrap/bootstrap.sh` pins (`sops_version`); the
  script pins the SHA-256 of the Linux and the Darwin binaries, each architecture's own (the Darwin ones only
  for the Mac, never used by the script), so on the Mac the per-architecture binary is checked against its pin
  (`sops_sha256_darwin_<arch>`) and against the release's `sops-<version>.checksums.txt`, and installed only
  if both match. The maintainer's own age identity is a recipient of every encrypted file
  next to the host's, so they can edit them, and is backed up in their 1Password like the host's. `sops`
  reads it from `~/Library/Application Support/sops/age/keys.txt` on macOS, `~/.config/sops/age/keys.txt` on
  Linux, or the path in `SOPS_AGE_KEY_FILE`. It is generated with `age-keygen -pq=false` because age 1.4 and
  later make a post-quantum key by default (`age1pq1...`, about 1,960 characters), which the values check
  (`.github/scripts/sops-encrypted-values.sh`) refuses: it accepts only X25519 recipients, `age1` and 58 more
  Bech32 characters, 62 in all ([D1](decisions.md#decisions-for-the-maintainer), #8). age 1.2 and 1.3 make
  X25519 keys, and age 1.2 has no `-pq` option.
- **The hooks.** `make git-hooks` sets `core.hooksPath` to `.githooks`, so git runs the repository's own
  `.githooks/pre-commit` and ignores `.git/hooks/`. The hook refuses a commit on `main`, and when the commit
  stages a `*.sops.yaml`, it runs the same encrypted-values check CI runs
  (`.github/scripts/sops-encrypted-values.sh --staged`) on what is staged, and stops a commit that holds a
  plain value. The check reads the files' text only: no key, no decryption. It prints the file and the line
  numbers of a plain value, never the value. It checks the shape of the file, not who wrote it: that is the
  author check's, in CI.
- **A branch of the maintainer's own, from `main`.** The pre-commit hook that checks a commit is the
  checked-out branch's own copy, so on an agent's branch its code would run on the maintainer's machine.
- **`sops edit`.** It shows the decrypted file in an editor and encrypts every value again on the way out: the
  decrypted text exists only in the editor's temporary file. The first time, it creates the file under the
  rule of `.sops.yaml`, with an example content to replace. The PR's diff shows the key added and an encrypted
  value.
- **`.sops.yaml`** tells `sops` whom to encrypt to: exactly the host's public key (the one `bootstrap.sh`
  printed) and the maintainer's, nothing else. `sops updatekeys` re-encrypts each file's data key to that
  list, and needs the maintainer's own identity to read the data key.
- **How the PR reaches `main`** is [D17](decisions.md#decisions-for-the-maintainer): a ruleset bypass for the
  maintainer's account alone, in the mode "for pull requests only", used with `gh pr merge --admin` once the
  checks pass (`make check` with gitleaks, "Encrypted values", "Encrypted files author (base)"), without a
  second review. The commit list is compared with what the maintainer pushed because the author check accepts
  any verified commit of theirs that changes an encrypted file, wherever it came from, so an old one merged in
  from another branch or a fork passes too; its log names each commit it accepted by its SHA. A direct push
  to `main` would skip CI and would not carry GitHub's web-flow signature that commit verification
  ([D5](decisions.md#decisions-for-the-maintainer)) expects. The bypass covers the account everywhere in the
  repository and every token of it, hence 2FA and no classic personal access token with `repo` scope on a
  shared machine.
- **Merges of `main`.** "Update branch" is safe when the merge is clean: a merge that takes each encrypted file
  unchanged from one of its parents adds no encrypted content, so the author check does not count it, in the
  maintainer's PR or an agent's; it stays clean when `main` later changes an encrypted file the branch did not
  change. A merge of a file both sides changed (a conflict resolved, or an automatic merge such as disjoint
  edits to `.sops.yaml` or a comment in a `*.sops.yaml`) must be the maintainer's own signed commit, made
  locally with `git commit -S`: GitHub makes a conflict resolution or a web edit as web-flow, which says
  nothing about who wrote it, and the author check fails any web-flow commit that adds encrypted content of
  its own; once pushed, such a merge fails the check for good, since it stays in the branch's commits. Either
  way the branch's head changes, so the commit comparison and the author check's log are read again for the
  new head, and `--match-head-commit` names it.
- **A conflict takes `main`'s side.** A `*.sops.yaml` conflict is resolved by taking `main`'s file whole and
  adding the branch's keys back with `sops edit`, never by keeping the branch's file: if `main` removed a
  recipient and rotated the data key meanwhile, the branch's file still carries the old data key, which the
  removed recipient can read. `.sops.yaml` is plain configuration, not encrypted, so `sops edit` cannot open
  it: `main`'s side is taken and the branch's `age:` change made again in an editor. Afterwards each file's
  `recipient:` lines (public keys, no secret) must list exactly the keys of `.sops.yaml`; `sops updatekeys`
  brings a file that differs into line.
- **Only the inventory's files.** Rotation and `updatekeys` run on `inventories/home/*.sops.yaml`, the files
  `.sops.yaml`'s creation rule covers: other `*.sops.yaml` in the repository, such as the encrypted-values
  check's test fixture under `.github/scripts/tests/fixtures/`, are encrypted to keys of their own and are not
  the host's.
- **Rotation.** An old value stays in git history, encrypted to the old recipients, so a value that may have
  leaked is rotated at its source too. After a recipient is removed or may have leaked, the data key is
  rotated (`sops rotate -i`), and the values at their sources too, since the old recipient could read every
  value of the history.
- **The host's key** is the one secret the repository cannot rebuild: it is backed up and the backup checked
  **before** it is registered in `.sops.yaml` (the rule above, and
  [Bootstrap a host](../guides/bootstrap-a-host.md#4-back-up-and-register-a-new-age-identity), step 4), and a
  new host's identity is merged before `bootstrap.sh --pull`.
- **After it is applied**, the file that uses a value on the host (a stack's `.env`,
  `/etc/home-server/smb-credentials`) has mode `0600`, and the run's journal never shows it (`no_log`).
