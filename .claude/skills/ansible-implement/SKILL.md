---
name: ansible-implement
description: Implementation conventions for home-server Ansible code - roles, variables, idempotence, secrets, dependencies. Use when writing or changing roles, playbooks or inventories, especially when making a failing test pass.
---

# Implementing Ansible code

## Before you write code

1. Work in the worktree named in the task (`cd <path> && ...` for every non-git command), never in the
   repository root and never on `main`. Run git as `git -C <path> ...`, never `cd <path> && git ...`.
   Write the worktree path out in full; do not store it in a shell variable.
2. Read the task's PRD or issue and the failing test you were given.
3. Locate the role or playbook (CLAUDE.md, "Architecture") and read its defaults and its tasks' header comment.
4. Make the smallest change that makes the test pass, then refactor with the tests green.
5. Change files with your file-editing tool, never with a shell command or script that rewrites them.
   Never `rm` a path held in a variable or built at run time; leave scratch directories for the system
   to clean (CLAUDE.md, rule 9).

If the task needs a tool the VM does not have, report that and stop: never install one (CLAUDE.md, rule 11).

**Never run a playbook against a real host** (CLAUDE.md, Project rules). Ansible runs only through molecule,
against its own containers: never `ansible-playbook`, `ansible` or `ansible-pull` yourself, with any inventory.

## Structure

Follow the layout in CLAUDE.md's Architecture section. The usual shape:

- `roles/<role>/`: one role per thing that is configured. `tasks/main.yml` holds the tasks or includes the
  files that do; `defaults/main.yml` every variable a user may set, with a comment; `handlers/`, `templates/`
  and `files/` as needed. A role's name is lower-case with underscores.
- `playbooks/`: thin. A playbook names hosts and roles and sets variables; it holds no task logic of its own.
- `inventories/`: only examples and documentation values. An inventory of real machines is the maintainer's
  and is never committed.
- `molecule/`: the tests, which are the tester's.

## Conventions

- Idempotent: a second run changes nothing, and molecule fails the scenario when it does. `command` and
  `shell` tasks state `changed_when` (and `creates` or `removes` where that is the test); prefer a module to
  either.
- Fully qualified names for every module and plugin (`ansible.builtin.copy`), and a `name` that starts with a
  capital on every task, play and block.
- Variables of a role start with the role's name and an underscore (`example_greeting`), have a default or
  are checked with `ansible.builtin.assert` at the start of the role, and are never set with `set_fact` when
  a default would do.
- Files a role writes state `owner`, `group` and `mode` (quoted, four digits: `"0644"`).
- Secrets never appear in the repository, in a default or in a task's output: a role takes them as variables
  the maintainer supplies, and a task that handles one sets `no_log: true`. No vault file or vault password is
  read by an agent (CLAUDE.md, rule 3).
- No `ignore_errors`; handle the case with `failed_when` or a `block` with `rescue`. No bare `latest` for a
  package or an image: pin the version.
- `make lint` is clean: yamllint (`.yamllint`) and ansible-lint (`.ansible-lint`). A finding is fixed, or
  skipped on its line with `# noqa: <rule>` and the reason in a comment above.
- A new collection, role from Galaxy or Python package is a new dependency: only with a reason in the commit
  message, pinned by version, and the maintainer adds what the VM needs (CLAUDE.md, rules 6 and 11). Prefer
  `ansible.builtin`.

## Done means

`make check` passes, the change is committed with a Conventional Commit message
(`feat(<scope>): ...`, `fix(<scope>): ...`), and `git -C <path> status` is clean.
Signal only what you started (CLAUDE.md rule 10): stop a run of your own only through your agent's tool or by the pid and start time you noted; never a process found by name, never a group yourself.

If `.claude/skills/ansible-implement/PROJECT.md` exists, read it too before you start: it holds this project's own rules for this skill, and they apply with the ones above.
