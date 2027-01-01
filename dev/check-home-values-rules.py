"""The compose_stacks role's own value checks, run on the inventory's values without a host.

dev/check-home-values.sh runs this with the Python of an ansible-core 2.19 or later install (the one
ansible-playbook runs with), so the Mac's check refuses whatever the role would refuse at the next ansible-pull run
(issue #157, docs/design/compose-stacks.md, "The value checks, on the host and on the Mac"). There is one source of
rules: this file holds none of its own. It reads every ansible.builtin.assert task of
roles/compose_stacks/tasks/main.yml, with its when: and vars:, and evaluates it with ansible-core's templating
library (no playbook runs, no module, no host) against the variables the services play gives the role: the role's
defaults, playbooks/group_vars/all.yml, the inventory, the play's vars of playbooks/services.yml and the role's
vars, in Ansible's order of precedence. A new check in the role is run here with no change to this file.

What needs the host is left to the role:
- a getent task's result stands for a host where only Docker's group exists (the gid 65534, above every id the
  role accepts for a service), so the checks against the host's own accounts and groups find nothing to refuse;
- an assert that reads another task's result (a stat, the daemon's networks) cannot be evaluated and is skipped.
The inventory's own compose_stacks_enabled is checked first, by the conditions of the role's stacks-list assert
that read it (an unknown or repeated stack fails, named as compose_stacks_enabled, never by the stack). Then every
stack folder of stacks/ counts as enabled, as the script's own checks do, whatever compose_stacks_enabled says:
at the cut-over every stack's values must hold.

Input, on stdin only (never a file): the main file's text and the decrypted secrets' text, each as its length in
bytes on a line of its own followed by the text. Output: one "rule: <keys> (compose_stacks: <task>)" line per
problem a failed check names (shown_lines says how), never a value. An exception's text can quote a value: it is
never printed either. Exit 0 with the lines (none when every check passes), 2 on a usage error.
"""

import os
import re
import sys

try:
    from ansible.parsing.dataloader import DataLoader
    from ansible.plugins.loader import init_plugin_loader
    from ansible.template import Templar, trust_as_template
except ImportError:
    sys.stderr.write("check-home-values: this Python has no ansible-core 2.19 or later\n")
    sys.exit(2)

ROLE = "compose_stacks"
# A fail_msg expression rendered as such: one of the role's *_problems variables, optionally "or ''".
PROBLEMS_EXPR = re.compile(r"^\s*\(?\s*([a-z_]+_problems)\s*(?:or\s*''\s*)?\)?\s*$")
TEMPLATE_EXPR = re.compile(r"\{\{(.*?)\}\}", re.S)
# A key name in a message: a name holding an underscore, and the dotted path after it.
KEY_NAME = re.compile(r"[A-Za-z0-9]*_[A-Za-z0-9_]*(?:\.[A-Za-z0-9_-]*[A-Za-z0-9_])*")
DOCKER_GID_STAND_IN = "65534"
# The role's check of the stacks to deploy, run first on the inventory's own compose_stacks_enabled.
STACKS_CHECK = "Check the stacks to deploy and to take down"


def fail(message):
    sys.stderr.write("check-home-values: " + message + "\n")
    sys.exit(2)


def read_documents():
    """Reads the two length-prefixed documents from stdin, as bytes, so no value reaches a file or argv."""
    data = sys.stdin.buffer.read()
    texts = []
    for _ in range(2):
        line_end = data.find(b"\n")
        if line_end < 0 or not data[:line_end].isdigit():
            fail("the rules' input is malformed")
        size = int(data[:line_end])
        texts.append(data[line_end + 1:line_end + 1 + size].decode("utf-8"))
        data = data[line_end + 1 + size:]
    return texts


def load_text(loader, text):
    # Trusted as templates, as Ansible trusts the inventory's files: their templates render as on the host.
    value = loader.load(trust_as_template(text), show_content=False)
    return value if isinstance(value, dict) else {}


def load_file(loader, path):
    if not os.path.isfile(path):
        return {}
    value = loader.load_from_file(path, trusted_as_template=True)
    return value if isinstance(value, dict) else {}


def as_list(value):
    if value is None:
        return []
    return value if isinstance(value, list) else [value]


def services_play_vars(loader, root):
    """The vars of every play of playbooks/services.yml that runs the role."""
    found = {}
    for play in as_list(load_list(loader, os.path.join(root, "playbooks", "services.yml"))):
        if not isinstance(play, dict):
            continue
        roles = [r.get("role") if isinstance(r, dict) else r for r in as_list(play.get("roles"))]
        if ROLE in roles and isinstance(play.get("vars"), dict):
            found.update(play["vars"])
    return found


def load_list(loader, path):
    if not os.path.isfile(path):
        return []
    return loader.load_from_file(path, trusted_as_template=True)


def module_of(task):
    for key in task:
        if key.startswith("ansible.builtin.") or key in ("assert", "getent"):
            return key.rsplit(".", 1)[-1], task[key]
    return None, None


def stand_in(module, args):
    """What a getent task registers on a host where only Docker's group exists."""
    database = (args or {}).get("database", "")
    entries = {"docker": ["x", DOCKER_GID_STAND_IN, ""]} if database == "group" else {}
    return {"ansible_facts": {"getent_" + database: entries}}


def shown_lines(templar, task_name, fail_msg):
    """One line per problem the check names: the keys its message names, and the role's task.

    The message is the fail_msg with each {{ }} of a *_problems variable rendered (each problem ends in ";") and
    every other {{ }} left as written. Only its key names are kept (a name with an underscore, with the dotted
    path after it: HOME_SUBNETS, compose_stacks_secret_files.monitoring.influxdb_password.mode): never the
    message's prose, which may quote a default or a fixed value, and never a value of the inventory, which no
    message of the role holds."""

    def replace(match):
        expr = match.group(1)
        if PROBLEMS_EXPR.match(expr):
            try:
                return str(templar.template(trust_as_template("{{" + expr + "}}")) or "")
            except Exception:  # pylint: disable=broad-except
                return ""
        return " " + expr + " ;"

    message = TEMPLATE_EXPR.sub(replace, str(fail_msg))
    lines = []
    for problem in message.split(";"):
        keys = []
        for key in KEY_NAME.findall(problem):
            if key not in keys:
                keys.append(key)
        if keys:
            lines.append("rule: " + ", ".join(keys) + " (compose_stacks: " + task_name + ")")
    return lines or ["rule: (compose_stacks: " + task_name + ")"]


def enabled_problems(loader, variables, tasks):
    """The role's own check of compose_stacks_enabled, on the inventory's list (the role's default [] when the
    inventory sets none), before every stack folder stands in for it: the conditions of the stacks-list assert
    that read the list, so an unknown or repeated stack name fails here. The line names the key, never a stack."""
    for task in tasks:
        module, args = module_of(task)
        if module != "assert" or str(task.get("name", "")) != STACKS_CHECK:
            continue
        context = dict(variables)
        context.update(task.get("vars") or {})
        templar = Templar(loader=loader, variables=context)
        conditions = [c for c in as_list(args.get("that"))
                      if "compose_stacks_enabled" in str(c) or "compose_stacks_missing" in str(c)]
        try:
            passed = all(templar.evaluate_conditional(c) for c in conditions)
        except Exception:  # pylint: disable=broad-except
            # The text can quote a value: it is never shown.
            passed = False
        if not passed:
            return ["rule: compose_stacks_enabled (compose_stacks: " + STACKS_CHECK + ")"]
        return []
    # A renamed task would leave the list unchecked: refuse rather than pass.
    return ["rule: compose_stacks_enabled (compose_stacks: no task named '" + STACKS_CHECK + "' to check it)"]


def main():
    if len(sys.argv) != 2:
        fail("usage: check-home-values-rules.py <repository folder>")
    root = sys.argv[1]
    role_path = os.path.join(root, "roles", ROLE)
    main_text, secrets_text = read_documents()

    # The filters, tests and lookups the role's templates use (outside ansible-playbook, nothing loads them).
    init_plugin_loader()
    loader = DataLoader()
    variables = {}
    variables.update(load_file(loader, os.path.join(role_path, "defaults", "main.yml")))
    variables.update(load_file(loader, os.path.join(root, "playbooks", "group_vars", "all.yml")))
    variables.update(load_text(loader, main_text))
    variables.update(load_text(loader, secrets_text))
    variables.update(services_play_vars(loader, root))
    variables.update(load_file(loader, os.path.join(role_path, "vars", "main.yml")))
    variables["role_path"] = role_path
    tasks = [task for task in as_list(load_list(loader, os.path.join(role_path, "tasks", "main.yml")))
             if isinstance(task, dict)]

    problems = enabled_problems(loader, variables, tasks)
    stacks_dir = os.path.join(root, "stacks")
    variables["compose_stacks_enabled"] = sorted(
        name for name in os.listdir(stacks_dir) if os.path.isfile(os.path.join(stacks_dir, name, "compose.yaml")))

    registered = set()
    for task in tasks:
        module, args = module_of(task)
        if task.get("register") and module == "getent":
            variables[task["register"]] = stand_in(module, args)
            continue
        if task.get("register"):
            registered.add(task["register"])
        if module != "assert":
            continue
        context = dict(variables)
        context.update(task.get("vars") or {})
        templar = Templar(loader=loader, variables=context)
        try:
            if not all(templar.evaluate_conditional(c) for c in as_list(task.get("when"))):
                continue
            passed = all(templar.evaluate_conditional(c) for c in as_list(args.get("that")))
        except Exception as error:  # pylint: disable=broad-except
            # The text is only searched, never shown: it can quote a value.
            if any(name in str(error) for name in registered):
                continue
            problems.append("rule: (compose_stacks: " + str(task.get("name", "a check"))
                            + ": a value it reads is missing or malformed)")
            continue
        if not passed:
            problems.extend(shown_lines(templar, str(task.get("name", "a check")), args.get("fail_msg", "")))
    for line in problems:
        print(line)


if __name__ == "__main__":
    main()
