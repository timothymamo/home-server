# Documentation

The index of `home-server`'s documentation: every page, in reading order, grouped into the contributor
guide, the architecture and the architecture decision records. The first PRD that adds a user guide adds
its group above them. The
[README](../README.md) introduces the project; start there if you are new to it.

## Contributor guide

1. [Development](contributing/development.md): requirements, make targets and how a change reaches
   `main`.
2. [Repository layout](contributing/repository-layout.md): where everything lives.
3. [Working with agents](contributing/agents.md): the agents' roles and how to start them.
4. [Development environment](dev-environment.md): the Lima VM the agents run in, which the host commands
   in `~/agents-host` build and run.

## Architecture

[Architecture](architecture.md): the layers, and the rules that hold them apart.

## Architecture decision records

Each lasting decision, in the order it was taken. An accepted record is never rewritten; a later one
supersedes it.

- [0001. Run the agent team in a Lima VM rather than devbox](adr/0001-lima-vm-for-agent-isolation.md)
- [0002. Run the tester role with pi on DeepSeek V4.1 Flash](adr/0002-pi-with-deepseek-for-the-tester-role.md)
- [0003. Build every pull request in its own git worktree under .worktrees/](adr/0003-one-worktree-per-pull-request.md)
- [0004. Refuse printing the environment in pi with a project extension, and in Claude Code with deny rules](adr/0004-refuse-printing-the-environment-in-pi-with-a-project-extension.md)
- [0005. Run the co-author check from the base branch's workflow under pull_request_target](adr/0005-run-the-co-author-check-from-the-base-branch-under-pull-request-target.md)
- [0006. Read the host's secrets for one command from 1Password and keep its token out of what that command starts](adr/0006-keep-the-host-secrets-for-one-command-and-the-1password-token-out-of-what-it-starts.md)
- [0007. Run the reviewer on DeepSeek, the releaser on Haiku and the AI reviewer on Sonnet](adr/0007-run-the-reviewer-on-deepseek-the-releaser-on-haiku-and-the-ai-reviewer-on-sonnet.md)
- [0008. Choose the language at generation, through a language pack](adr/0008-language-pack.md)

## Writing a page

The pages are written so that a static site generator can publish them later without rework:

- **One topic per file.** Each file starts with a single `#` heading, its title, then a one-paragraph
  summary that can serve as its description. No YAML front matter for now: GitHub renders it as a
  table. Architecture decision records keep their own structure (the title, then the status and date),
  set by the `adr` skill.
- **Relative links between files** (`../contributing/development.md#shell-scripts-and-workflows`), never
  `https://github.com/timothymamo/home-server/blob/...` or `.../tree/...` URLs, so that links survive a
  move to a site. Links to issues and pull requests are fine.
- **CommonMark, plus GitHub's tables and fenced code only.** No raw HTML, and no GitHub-only syntax
  (such as `> [!NOTE]` alerts) that a generator may not render. Use `#` headings, not underlined
  ones.
- **Images and other assets under `docs/assets/`.**
- **Stable headings.** Other pages link to their anchors; when a heading must change, update every
  link to it.
- **Every page is listed here,** in its group and in reading order, or by a **sub-index**: a
  `README.md` in a directory directly below `docs/` that this index links (one level, no chains). Only a
  link to the `README.md` file itself makes a sub-index; a link to its directory does not. A link to a
  directory lists every page directly inside it.
