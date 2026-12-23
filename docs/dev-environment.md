# Development environment

Where the agents run and where the commands that set them up live. Neither is in this repository:
`~/agents-host`, the maintainer's checkout of agents-host on the Mac, builds the Lima VM and holds every
command that runs on the Mac with the maintainer's credentials. This page says only where to find them.

## The VM

The agents run in a [Lima](https://lima-vm.io) VM of their own, one per project
([ADR 0001](adr/0001-lima-vm-for-agent-isolation.md)). It mounts only the project's workspace,
the directory that holds the repository's checkout and the worktrees dot-agent-deck's dispatcher creates
beside it; the project's host folder, `~/agents/home-server/host`, stays outside it. `~/agents-host` composes the VM's template from its base, the language pack's tools
and the add-ons the project's sheet turns on, and provisions every tool `make check` needs.

The maintainer runs the VM's commands from the project's host folder:

```bash
cd ~/agents/home-server/host
make vm-create    # create the VM and do the once-only setup
make vm-up        # start the VM, e.g. after a reboot
make deck         # open the deck; detach and the agents keep running in the VM
make vm-shell     # a shell in the VM
```

`make help` there lists the rest. Agents never run them: they run inside the VM and report a missing tool
(CLAUDE.md, rule 11).

## The runbooks

`~/agents-host`'s runbooks are the steps for everything that changes the environment: setting up a new
project, adding a tool to the VM, toggling Telegram or Honeycomb, rotating secrets, and moving or retiring
a project. Its README lists them.

## Credentials

The host's secrets come from 1Password for one command at a time
([ADR 0006](adr/0006-keep-the-host-secrets-for-one-command-and-the-1password-token-out-of-what-it-starts.md)).
In the VM the agents' keys are in the environment and in `~/.config/dot-agent-deck/daemon.env`, and the
agents' GitHub credential is the agents App's installation token, which a job on the Mac mints; no agent
reads or prints any of them (CLAUDE.md, rule 3, and [ADR 0004](adr/0004-refuse-printing-the-environment-in-pi-with-a-project-extension.md)).

The tester and the reviewer, which run pi, hold none of them: `~/agents-host` starts pi in a sandbox without
the keys file, with a placeholder where the model's key was (a relay outside the sandbox holds the key), with
no GitHub token for the tester and one that only reads for the reviewer, and with the workspace read-only but
for the unit's folder (CLAUDE.md, "Multi-agent workflow", and
[ADR 0007](adr/0007-run-the-reviewer-on-deepseek-the-releaser-on-haiku-and-the-ai-reviewer-on-sonnet.md)).
