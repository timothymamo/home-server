# home-server

The configuration of a single home server as code, for its maintainer: Ansible roles for the host, one Compose
project per stack for the services, and `ansible-pull` on the host to keep it in step with `main`.

> **Status:** planning. The [design](docs/design/README.md), the ADRs and the
> [migration PRDs](prds/README.md#migration-plan) are written; no role, playbook or stack exists yet.

## Quick start

```bash
make worktree BRANCH=feat/12-short-name   # create or resume the worktree for a PR (prints its path)
make check             # lint-core + lint + test + vuln + check-extra: must pass before every commit
make lint-core         # shellcheck, actionlint, gitleaks and the secret-named variables lint
make lint              # yamllint, then ansible-lint, on roles/, playbooks/, collections/, inventories/, molecule/
make test              # molecule test on every scenario, in containers of this checkout's own
make vuln              # nothing to do: Renovate moves the pinned tools
make fmt               # nothing to do: no formatter, make lint reports the layout
make build             # nothing to build
make help              # every target
```

`make test` is the only way Ansible runs here, and only against molecule's containers (Project rules below):
nerdctl starts them in the VM, docker in CI. The tools are the ones `tools/requirements.txt` pins, with every
dependency, by version and SHA-256; the VM and CI install from that file, and nothing is fetched when a target
runs except the container image `molecule/driver/Containerfile` pins by digest.

## Documentation

Running the home server with it: the [user guide](docs/guides/README.md) and the [design](docs/design/README.md).

Working on `home-server`:

- [Development](docs/contributing/development.md): requirements, make targets and how to contribute.
- [Repository layout](docs/contributing/repository-layout.md): where everything lives.
- [Working with agents](docs/contributing/agents.md): the agents' roles and their Lima VM.
- [Architecture](docs/architecture.md), the [development environment](docs/dev-environment.md) and the
  [architecture decision records](docs/README.md#architecture-decision-records).

## Contributing

Start from a PRD (`prds/`) or an issue, work in its own worktree, test first and keep `make check`
green: [Development](docs/contributing/development.md#contributing) has the steps.

## License

`home-server` is licensed under the [Apache License 2.0](LICENSE). The root `NOTICE` file holds the project's
attribution, which every redistribution of `home-server` or of a work based on it must carry (Apache-2.0,
section 4(d)).
