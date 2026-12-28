# Development

What you need to build and test `home-server`, the make targets you use every day, and how a change
reaches `main`.

Requirements: GNU Make, git, curl, [shellcheck](https://www.shellcheck.net), and the language pack's
tools below. All of them come preinstalled in the project's Lima VM, which the VM's template in
`~/agents-host` provisions ([Development environment](../dev-environment.md)). actionlint and gitleaks
need no install: `dev/actionlint.sh` and `dev/gitleaks.sh` pin a release of each by version and SHA-256,
download it on first use and cache it under `.cache/` (git-ignored).

The ansible pack's tools: [ansible-core](https://docs.ansible.com), [ansible-lint](https://docs.ansible.com/projects/lint/),
[yamllint](https://yamllint.readthedocs.io) and [molecule](https://docs.ansible.com/projects/molecule/), at the
versions `tools/requirements.txt` pins with every dependency, each file by SHA-256, on a Python 3.13 or newer
(`tools/.python-version` is CI's). The VM's template installs them from the same list
(`~/agents-host/lima/packs/ansible.yaml`), and CI before `make check` (`.github/workflows/ci.yml`), both with
pip's `--require-hashes`. Molecule's instances need a container CLI: the VM's rootless nerdctl, or docker.
Renovate moves the project's pins; agents-host moves the VM's copy.

```bash
make help     # list targets
make check    # lint-core + lint + tests + vulnerability scan, everything CI gates on
make build    # build the project
```

## Contributing

1. Start from a PRD (`prds/`) or an issue.
2. Work in its own worktree, never on `main`: `make worktree BRANCH=feat/<issue>-<slug>` prints the
   path. The hooks in `.githooks/` refuse commits and pushes to `main` (`make git-hooks` enables them).
3. Test first, then implement; keep `make check` green.
4. Conventional Commits, one PR per milestone.

## Shell scripts and workflows

`make lint-core` lints what every project has, whatever its language, and CI runs it through
`make check`:

- **shellcheck** checks every shell script git tracks: every `*.sh` file and every file whose first line
  runs `sh` or `bash`, such as the hooks under `.githooks/`. `dev/shellcheck.sh` builds the list from
  `git ls-files`, so a new script is checked without any edit. It runs with `--norc`, so no
  `.shellcheckrc` in a parent directory or your home changes what it reports, and with
  `--severity=style`, so it reports every finding, including SC2086 (word splitting).
- **actionlint** checks `.github/workflows/*.yml`: syntax, `${{ }}` expressions and contexts. It passes
  each `run:` script to shellcheck, also with `--norc`: `dev/actionlint.sh` hands it the path of the
  shellcheck on the `PATH`, as actionlint would otherwise skip that check silently without one.
- **gitleaks** checks the git history for secrets (`dev/gitleaks.sh`, `gitleaks git --redact`). A finding
  that is not a secret goes in `.gitleaksignore` by its fingerprint, with the reason in the commit message.
  The one gitleaks configuration it runs with
  is `dev/gitleaks.toml`, passed with `--config`: it adds a rule to gitleaks' defaults for age private
  keys, post-quantum keys in any case and lower-case legacy keys (upper-case legacy keys stay with gitleaks'
  default rule), and allows nothing.
- **secret-vars** (`dev/secret-vars.sh`) refuses a secret-named variable (password, passphrase, token,
  credential, api_key and the like) set in `roles/*/vars/`, `playbooks/` or an inventory other than
  `inventories/example/`, outside the encrypted files, where it would override a decrypted value: as a YAML
  key, a flow mapping's key or a `name=value` pair (`set_fact: x=...`, an INI inventory). Such a name belongs
  in role defaults, `inventories/example/` (a made-up value) and the encrypted files
  (`docs/guides/add-a-secret.md`).
- **Without shellcheck** both shellcheck steps fail: report it to the maintainer (CLAUDE.md, rule 11),
  who adds it to the VM.
- **Disable directives:** fix a finding rather than silence it. When a check cannot be satisfied,
  silence it on its own line with a code and a reason:
  `# shellcheck disable=SC2086 # FLAGS is a list and must split`. `make lint-core` refuses a
  `.github/actionlint.y*ml`, tracked or not, and ignores `SHELLCHECK_OPTS`.
