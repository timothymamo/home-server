# 0008. Choose the language at generation, through a language pack

- Status: Accepted
- Date: 2026-12-06

## Context

This repository was generated from agents-host's project template. The template carries what every project
of the agent team shares, whatever its language: the roles, the skills of the process, the hooks, the gate, the
core lint (shellcheck, actionlint, gitleaks) and the CI around them. What a language changes is narrower: how to
format, lint, test, scan for vulnerabilities and build; how the tester writes a failing test and the coder makes
it pass; what CI installs; what Renovate updates; what a release publishes; and which tools the VM needs.

`ansible` is this project's language pack. `none` is the pack of a project with no language yet: its targets do
nothing and say so.

## Decision

**The language is chosen once, when the project is generated, and every language-specific part comes from the
pack of that name. The core never names a language; it names the pack's parts instead.**

- **Make.** The `Makefile` includes `mk/lang.mk`, the pack's, which defines `fmt`, `lint`, `test`, `vuln` and
  `build`, and may add prerequisites to `check-extra`. `make check` runs `lint-core`, `lint`, `test`, `vuln` and
  `check-extra` and is the one gate: CI, the agents and the maintainer run the same thing.
- **Skills.** The tester's skill is `ansible-tdd` and the coder's `ansible-implement`, named in
  `.dot-agent-deck.toml` and `CLAUDE.md`. The process skills (`start-work`, `review-change`, `security-audit`
  and the rest) call `make` targets, never a language's tools.
- **Markers.** Files of the core hold a marker line where the pack has something to say, `<!-- pack:<name> -->`
  in Markdown, `# pack:<name>` or `// pack:<name>` in configuration, with the names commands, testing,
  requirements, layout, release-verify, tester-remit, gitignore, ci-setup, codeql and renovate. At generation
  each marker line is replaced by the pack's fragment of that name, or deleted when the pack has none.
- **Release.** `release-please-config.json`'s `release-type` is the pack's (`simple`; `simple` for
  `none`), and what a release publishes, with its verification in `release-tag`, is the pack's.
- **The VM.** The pack's tools are installed by agents-host's VM template for that pack (`lima/packs/`), never
  by the project (CLAUDE.md, rule 11).

## Alternatives considered

- **One template per language.** Each would carry its own copy of the core, and every fix to the process would
  have to land in every copy.
- **Detecting the language at run time** (from `go.mod`, `Cargo.toml`, ...). The make targets and CI would
  branch on what they find, a project with two would be ambiguous, and the agents' skills could not be chosen
  ahead of time.
- **Generic skills only.** A tester's skill that knows no test framework says little more than "write a
  failing test"; the language-specific skills are where most of the tester's and coder's guidance lives.

## Consequences

- Changing language later is a manual change: replace `mk/lang.mk`, the two skills and the filled-in markers'
  text with another pack's, and the VM's pack in agents-host. It gets an ADR of its own.
- The core's files can be compared with the template's to carry a later template fix over; the pack's parts
  are the only lines that differ by language.
- A pack must provide every target `mk/lang.mk` defines, even as a no-op, so `make check` runs the same steps
  in every project.
