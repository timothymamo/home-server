# PRD #7: Dotfiles for the admin user

**Status:** Draft
**Issue:** [#7](https://github.com/timothymamo/home-server/issues/7)

## Problem

The old setup symlinks the whole repository into the user's home, installs starship with `curl | sh` and
clones vim plugins at whatever their default branch holds. The shell environment depends on DietPi's paths and
breaks when the clone moves.

## Outcome

The `dotfiles` role gives the admin user zsh with its history settings, the syntax-highlighting and
autosuggestion plugins, starship and its config, the aliases, vim with pinned plugins, docker completion and a
`.gitconfig`, all as files owned by the user, with nothing symlinked into a checkout.

## Scope

| | In scope | Out of scope |
|---|---|---|
| Files | `.zshrc`, `.zlogout`, `.aliases`, `.config/starship.toml`, `.vimrc`, `.gitconfig` | Dotfiles for other users |
| Tools | starship (Debian package, or a release pinned by version and checksum with a Renovate comment), vim-plug and five plugins at pinned commits | Any plugin not in the old `.vimrc` |
| Content | The old files' settings, minus DietPi's paths and banner; aliases naming personal hosts become variables | The `dclean` alias, dropped (D9) |

## Acceptance criteria

- [x] Given the `dotfiles` scenario with `dotfiles_user: admin`, then each file exists in the user's home,
  owned by the user, mode `0644`, and none is a symlink.
- [x] Then `.gitconfig` holds `dotfiles_git_name` and `dotfiles_git_email` and the old colour settings.
- [x] Then each plugin in `dotfiles_vim_plugins` is checked out at its pinned commit under `~/.vim/plugged/`.
- [x] Then `starship --version` runs as the user, and `.zshrc` sources the two zsh plugins from their Debian
  paths.
- [x] Then `.aliases` defines no alias that runs `docker volume prune` or `docker system prune --volumes`.
- [x] Converged twice, the second run reports no change.
- [ ] The maintainer's apply: a new login shell starts zsh with the starship prompt and no error.

## Milestones

1. [x] The `dotfiles` role and `molecule/dotfiles/`.

## Progress

- Milestone 1: `roles/dotfiles/` and `molecule/dotfiles/`, wired into `playbooks/host.yml` after `packages`.
  starship is Debian 13's package; vim-plug and the five plugins are git checkouts at pinned commits, made as
  the user, with `plug.vim` copied (not linked) into `~/.vim/autoload/`; the `.vimrc`'s `Plug` lines carry the
  same commits, so `:PlugUpdate` keeps them. Renovate moves the commits (a `git-refs` custom manager for
  `roles/*/defaults/main.yml`). Docker's zsh completion is written by docker itself at shell start once docker
  is installed. The old aliases that named personal hosts are `dotfiles_ssh_aliases`; `dcup`, `dcrs`, `cdg`,
  `glha`, the DietPi aliases and `dclean` are gone.
- **Values the maintainer supplies** from the secrets backend (real data, D2): `dotfiles_user`,
  `dotfiles_git_name`, `dotfiles_git_email` and `dotfiles_ssh_aliases` (name, `user@host`, key file);
  `inventories/example/` holds made-up values.

## Decisions and open questions

- D9 of the [design](../docs/design/decisions.md#decisions-for-the-maintainer), decided: the `dclean` alias is
  dropped.
- The git identity is real data: its values come from the secrets backend (D2); the scenario uses
  `admin@example.com`.
