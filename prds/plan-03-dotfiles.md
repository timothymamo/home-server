# PRD plan-03: Dotfiles for the admin user

**Status:** Draft
**Issue:** none yet. Opened when the maintainer accepts the plan (issue #2); the file is then renamed
`<n>-dotfiles.md` ([prds/README.md](README.md#migration-plan)).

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
| Content | The old files' settings, minus DietPi's paths and banner; aliases naming personal hosts become variables | The `dclean` alias, per D9 |

## Acceptance criteria

- [ ] Given the `dotfiles` scenario with `dotfiles_user: admin`, then each file exists in the user's home,
  owned by the user, mode `0644`, and none is a symlink.
- [ ] Then `.gitconfig` holds `dotfiles_git_name` and `dotfiles_git_email` and the old colour settings.
- [ ] Then each plugin in `dotfiles_vim_plugins` is checked out at its pinned commit under `~/.vim/plugged/`.
- [ ] Then `starship --version` runs as the user, and `.zshrc` sources the two zsh plugins from their Debian
  paths.
- [ ] Then `.aliases` defines no alias that runs `docker volume prune` or `docker system prune --volumes`.
- [ ] Converged twice, the second run reports no change.
- [ ] The maintainer's apply: a new login shell starts zsh with the starship prompt and no error.

## Milestones

1. [ ] The `dotfiles` role and `molecule/dotfiles/`.

## Decisions and open questions

- D9 (the `dclean` alias) of the [design](../docs/design.md#decisions-for-the-maintainer).
- The git identity is real data: its values come from the secrets backend (D2); the scenario uses
  `admin@example.com`.
