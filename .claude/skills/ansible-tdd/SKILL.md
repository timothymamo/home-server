---
name: ansible-tdd
description: Test-first workflow and molecule testing conventions for home-server. Use when writing or changing tests, when asked to produce a failing (RED) test for a behaviour, or when confirming a test passes (GREEN) after implementation.
---

# Ansible test-driven development

Work in the worktree named in your task (`cd <path> && ...` for every non-git command), never in the
repository root and never on `main`. Run git as `git -C <path> ...`, never `cd <path> && git ...`.
Write the worktree path out in full; do not store it in a shell variable.
Change files with your file-editing tool, never with a shell command or script that rewrites them.
Never `rm` a path held in a variable or built at run time; leave scratch directories for the system to
clean (CLAUDE.md, rule 9).

**Never run a playbook against a real host** (CLAUDE.md, Project rules). Ansible runs only through molecule,
against its own containers: never `ansible-playbook`, `ansible` or `ansible-pull` yourself, with any inventory.

## RED: pin the behaviour

1. Find the role or playbook the behaviour belongs to (CLAUDE.md, "Architecture") and the closest existing
   scenario (`molecule/<scenario>/`). Prefer **adding an assertion to an existing `verify.yml`** over a new
   scenario; a new scenario is for a different set of variables or a different starting state.
2. Pick the lowest test level that can observe the behaviour:

   | Level | Where | Use for |
   |---|---|---|
   | Verify | `molecule/<scenario>/verify.yml`, after `converge.yml` | What the role leaves on the instance: files, packages, services, command output |
   | Idempotence | molecule's own second converge | A task that reports a change it did not make |
   | Scenario | a new `molecule/<scenario>/` with its own `molecule.yml`, `converge.yml`, `verify.yml` | Other variables, another starting state (`prepare.yml`), several instances |

   A scenario copies `molecule/default/molecule.yml` and keeps its `driver`, `provisioner.playbooks` and
   `provisioner.env` as they are: the instances are containers `molecule/driver/` starts, and nothing else.

3. Write the assertion, run only that scenario (`make test` runs all; one alone is
   `molecule test -s <scenario>` with the environment `make test` prints) and confirm it fails **for the right
   reason**: the assertion on the missing behaviour, not a syntax error, a missing variable or a container that
   did not start.
4. Commit the failing test alone: `test(<role>): pin <behaviour>` (trailer: see Commits below). Report
   the exact failure output.

## GREEN: confirm

Re-run the scenario, then `make test`, and report the scenarios, the assertions and the idempotence result.
Never edit production code in this role: `roles/`, `playbooks/` and `inventories/` are the coder's.
Signal only what you started (CLAUDE.md rule 10): stop a run of your own only through your agent's tool or by the pid and start time you noted; never a process found by name, never a group yourself.

## Commits

Every commit you make in this role ends with exactly one co-author trailer, this line, with no email
address (the model is the tester's in CLAUDE.md's role table):

```text
Co-Authored-By: pi (DeepSeek V4.1 Flash)
```

Never add a trailer with an email address you do not own (`noreply@pi.dev`, `noreply@deepseek.com`,
`noreply@earendil-works.com`, ...): GitHub credits the account that verified the address, and
`noreply@pi.dev` belongs to a third-party account. The squash merge copies the trailers of a PR's commits,
so a wrong one reaches `main`.

`.github/scripts/coauthor-trailers.sh` enforces this on a pull request's own commits, in the check
`Co-author trailers` (`.github/workflows/coauthor-trailers.yml`; ADR 0005). Every line of a commit message
that starts with `Co-Authored-By:`, in any case, with or without spaces before the colon
(`Co-Authored-By :`), and in prose too, must carry no address or one `.github/co-author-addresses.txt`
lists, so never start a wrapped body line with the key. The commit's author and committer addresses must be
on that list too: a squash merge credits every distinct author of a PR's commits, so a commit authored with
a third-party address fails even with no trailer. To allow a new address the project owns, add it to that
file on a line of its own, with a comment saying whose it is.

## Conventions

- `verify.yml` asserts with Ansible's own modules: `ansible.builtin.stat`, `slurp`, `command` (with
  `changed_when: false`), `service_facts`, `package_facts`, then `ansible.builtin.assert` with one condition
  per behaviour. No testinfra or other test framework unless the project adds it as a pinned tool.
- A verify task changes nothing on the instance, and every task has a name that states what is checked.
- Variables a scenario sets go in its `converge.yml` (`vars:`) or its `molecule.yml`
  (`provisioner.inventory.host_vars`), never in the role's defaults.
- A starting state the role must cope with (a file already there, an older configuration) is built in the
  scenario's `prepare.yml`, with `prepare` added back to its `molecule.yml`'s `test_sequence`, after `create`
  (the template's list leaves out the steps it has no playbook for).
- The image is the one `molecule/driver/Containerfile` pins. A scenario that needs another system says why in
  its `molecule.yml`, and the image is pinned by digest the same way.
- Fixtures are sanitised: no real host names, account IDs, IPs or keys. Use documentation values
  (`192.0.2.0/24`, `example.com`).
- Tests never need credentials, a vault password or an inventory of real machines, and never reach a host
  that is not one of molecule's containers.
- Test files are linted like the rest: `make lint` runs yamllint and ansible-lint on `molecule/` too.

If `.claude/skills/ansible-tdd/PROJECT.md` exists, read it too before you start: it holds this project's own rules for this skill, and they apply with the ones above.
