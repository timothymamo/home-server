# The ansible pack's targets (docs/adr/0008-language-pack.md): fmt, lint, test, vuln and build, which make check
# runs. The tools are the VM's (agents-host's lima/packs/ansible.yaml): ansible-core, ansible-lint, yamllint and
# molecule, installed from tools/requirements.txt, and nerdctl for molecule's containers. CI installs from the
# same file (.github/workflows/ci.yml, the steps before make check) and uses docker.
#
# Nothing here runs a playbook against a real host, and nothing may (CLAUDE.md, Project rules): molecule's
# instances are containers on this machine.
#
# No `#` comment, whole-line or mid-line, anywhere in a backslash-continued recipe command (the Makefile says why).

# Where the project's Ansible code lives. The core's YAML (.github/, the deck's files) is the template's and is
# not linted here.
ANSIBLE_DIRS := roles playbooks collections inventories molecule
ANSIBLE_PRESENT = $(wildcard $(ANSIBLE_DIRS))

# The container CLI molecule's driver playbooks and connection plugin run (molecule/driver/): nerdctl where it
# is installed, the VM's rootless runtime, otherwise docker (CI).
CONTAINER_CLI ?= $(if $(shell command -v nerdctl 2>/dev/null),nerdctl,docker)

# The name of molecule's instance, a container: one per checkout, from a checksum of its path, so the runs of
# two worktrees never share or remove each other's container.
MOLECULE_INSTANCE ?= molecule-$(shell printf '%s' '$(CURDIR)' | cksum | cut -d' ' -f1)

##@ Language (ansible pack)

.PHONY: build
build: ## Build the project (ansible pack: nothing to build)
	@echo "build: ansible pack: nothing to build"

.PHONY: fmt
fmt: ## Format the code (ansible pack: no formatter; make lint's yamllint reports the layout)
	@echo "fmt: ansible pack: nothing to do"

# yamllint first (.yamllint), then ansible-lint (.ansible-lint), both on the project's Ansible folders alone.
# Both run even when the first fails. ansible-lint's cache and the collections it may install stay in the
# repository's git-ignored .ansible/.
#
# ansible-lint wants the folder its own Python environment keeps its commands in on the PATH, and warns "PATH
# altered" when it has to add it itself. In the VM the PATH has links to the tools, not that folder, so the
# target finds it from where the ansible-lint on the PATH really is, and puts it first for that one command.
.PHONY: lint
lint: ## yamllint and ansible-lint on roles/, playbooks/, collections/, inventories/ and molecule/
	@if [ -z "$(ANSIBLE_PRESENT)" ]; then echo "lint: none of $(ANSIBLE_DIRS) exists"; exit 0; fi; \
	failed=""; \
	echo "yamllint --strict $(ANSIBLE_PRESENT)"; \
	yamllint --strict $(ANSIBLE_PRESENT) || failed="$$failed yamllint"; \
	echo "ansible-lint $(ANSIBLE_PRESENT)"; \
	if found="$$(command -v ansible-lint)" && real="$$(realpath "$$found")"; then \
		PATH="$$(dirname "$$real"):$$PATH" ansible-lint $(ANSIBLE_PRESENT) || failed="$$failed ansible-lint"; \
	else \
		echo "lint: ansible-lint is not installed" >&2; failed="$$failed ansible-lint"; \
	fi; \
	if [ -n "$$failed" ]; then echo "lint: failed for:$$failed" >&2; exit 1; fi

# Every molecule scenario, each in containers of its own: created, converged twice (the second run must change
# nothing), verified and destroyed, one scenario after another. Without a scenario the target says so and passes.
# With SCENARIO=<name> it runs that scenario alone (CI runs each in a job of its own), and refuses a name that is
# not a scenario: a folder molecule/<name>/ that holds a molecule.yml. The name reaches the recipe through the
# environment, never spliced into its shell text, and is checked before it is used.
SCENARIO ?=
export SCENARIO

.PHONY: test
test: ## molecule test on every scenario (or SCENARIO=<name> alone), in containers (nerdctl in the VM, docker in CI); never a real host
	@scenario="$${SCENARIO-}"; \
	if [ -n "$$scenario" ]; then \
		case "$$scenario" in \
			*[!A-Za-z0-9_-]*) echo "test: SCENARIO=$$scenario is not a scenario name (letters, digits, _ and - only)" >&2; exit 2 ;; \
		esac; \
		[ -f "molecule/$$scenario/molecule.yml" ] || { echo "test: SCENARIO=$$scenario is not a scenario: no molecule/$$scenario/molecule.yml" >&2; exit 2; }; \
		target="-s $$scenario"; \
	else \
		if [ -z "$$(find molecule -mindepth 2 -maxdepth 2 -name molecule.yml 2>/dev/null | head -n 1)" ]; then \
			echo "test: no molecule scenarios yet (molecule/<scenario>/molecule.yml)"; exit 0; \
		fi; \
		target="--all"; \
	fi; \
	command -v "$(CONTAINER_CLI)" >/dev/null || { echo "test: $(CONTAINER_CLI) is not installed: molecule's instances are its containers" >&2; exit 1; }; \
	echo "MOLECULE_CONTAINER_CLI=$(CONTAINER_CLI) MOLECULE_INSTANCE=$(MOLECULE_INSTANCE) molecule test $$target"; \
	MOLECULE_CONTAINER_CLI="$(CONTAINER_CLI)" MOLECULE_INSTANCE="$(MOLECULE_INSTANCE)" molecule test $$target

# The scenarios make test runs, one name per line: the folders under molecule/ that hold a molecule.yml (so not
# molecule/driver/). CI builds its matrix from this list, so a new scenario joins it by itself.
.PHONY: test-scenarios
test-scenarios: ## List the molecule scenarios, one per line
	@find molecule -mindepth 2 -maxdepth 2 -name molecule.yml 2>/dev/null | cut -d/ -f2 | LC_ALL=C sort

.PHONY: vuln
vuln: ## The vulnerability scan of the dependencies (ansible pack: nothing to scan; Renovate moves the tools)
	@echo "vuln: ansible pack: nothing to do"
