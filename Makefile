# The project's core targets. The language pack's mk/lang.mk supplies fmt, lint, test, vuln and build, and may add
# prerequisites to check-extra; mk/gate-check.mk is the variant for the repository's visibility. The VM and every
# other target that runs on the Mac with the maintainer's credentials live in ~/agents-host
# (docs/dev-environment.md).

# No `#` comment, whole-line or mid-line, anywhere in a backslash-continued recipe command: GNU Make 3.81 (macOS
# /usr/bin/make) then comments out the rest of the command and the recipe ends silently with exit 0. Put comments
# above the target.

.DEFAULT_GOAL := help

include mk/lang.mk
include mk/gate-check.mk

##@ Development

.PHONY: help
help: ## Show this help
	@awk 'BEGIN {FS = ":.*## "} /^##@/ {printf "\n%s\n", substr($$0, 5)} /^[a-zA-Z0-9_-]+:.*## / {printf "  \033[36m%-18s\033[0m %s\n", $$1, $$2}' $(MAKEFILE_LIST)

# shellcheck --norc on every shell script git tracks (dev/shellcheck.sh), actionlint on .github/workflows with the
# path of that shellcheck for their run: scripts (dev/actionlint.sh), and gitleaks on the git history
# (dev/gitleaks.sh). actionlint and gitleaks are pinned releases the scripts fetch and check by SHA-256 on first
# use. dev/secret-vars.sh refuses a secret-named variable set outside role defaults, inventories/example/ and the
# encrypted files, where it could override a decrypted value. It attempts every one and fails at the end if any
# of them failed.
.PHONY: lint-core
lint-core: ## shellcheck, actionlint, gitleaks and the secret-named variables lint
	@failed=""; \
	dev/shellcheck.sh || failed="$$failed shellcheck"; \
	dev/actionlint.sh || failed="$$failed actionlint"; \
	dev/gitleaks.sh || failed="$$failed gitleaks"; \
	dev/secret-vars.sh || failed="$$failed secret-vars"; \
	if [ -n "$$failed" ]; then echo "lint-core: failed for:$$failed" >&2; exit 1; fi

# Empty unless the pack adds prerequisites to it (check-extra: <target> ..., no recipe): the checks a language
# needs beyond lint, test and vuln, such as end-to-end tests.
.PHONY: check-extra
check-extra:
	@:

# Every step runs, even after one fails, as its own make; their output streams whole, and the failed steps are
# repeated at the end, since in a long run they scroll away. make check exits 1 when any step failed.
# check-lint is make check without the molecule scenarios (make test), which CI runs in jobs of their own, one
# per scenario (make test SCENARIO=<name>); make check itself still runs every step, the scenarios one after
# another. Each step's make gets SCENARIO= on its command line, which beats a SCENARIO from the environment or
# from make check's own command line (passed down in MAKEFLAGS): make check always runs every scenario.
CHECK_STEPS := lint-core lint test vuln check-extra
CHECK_LINT_STEPS := lint-core lint vuln check-extra
.PHONY: check
check: ## Everything CI gates on: lint-core, lint, test, vuln and check-extra; run before every commit
	@failed=""; \
	for step in $(CHECK_STEPS); do \
		echo "check: make $$step"; \
		$(MAKE) --no-print-directory $$step SCENARIO= || failed="$$failed $$step"; \
	done; \
	if [ -n "$$failed" ]; then echo "make check: failed steps:$$failed" >&2; exit 1; fi

.PHONY: check-lint
check-lint: ## make check without the molecule scenarios: lint-core, lint, vuln and check-extra (CI's lint job)
	@failed=""; \
	for step in $(CHECK_LINT_STEPS); do \
		echo "check-lint: make $$step"; \
		$(MAKE) --no-print-directory $$step || failed="$$failed $$step"; \
	done; \
	if [ -n "$$failed" ]; then echo "make check-lint: failed steps:$$failed" >&2; exit 1; fi

##@ Project

# The host's pinned ansible-core (bootstrap/requirements-host.txt) is tools/requirements.txt's ansible-core with
# its dependencies, the versions and hashes CI tests with (dev/host-requirements.sh). make check fails when the
# two differ.
.PHONY: host-requirements
host-requirements: ## Write bootstrap/requirements-host.txt from tools/requirements.txt
	@dev/host-requirements.sh

.PHONY: host-requirements-check
host-requirements-check:
	@dev/host-requirements.sh --check

# The host's Python (Debian 13's CPython 3.13) is not the one CI and the VM run: this resolves
# bootstrap/requirements-host.txt for it, wheels only and hash-pinned, without installing anything
# (dev/host-wheels.sh). It downloads those wheels from PyPI into a temporary directory.
.PHONY: host-wheels-check
host-wheels-check:
	@dev/host-wheels.sh

# The tests of the secrets backend's CI scripts (.github/scripts/tests/*-test.sh): plain bash on scratch git
# repositories in a mktemp -d directory, with a fake gh that applies the scripts' own --jq with jq. No network,
# no key and no sops. lint-sops-test.sh runs yamllint and ansible-lint on scratch trees, to check that make lint
# leaves the encrypted files (*.sops.yaml) to the encrypted-values check. Each test runs, even after one fails;
# the target fails at the end if any failed.
.PHONY: scripts-test
scripts-test: ## The tests of the CI scripts under .github/scripts/tests
	@command -v jq >/dev/null || { echo "scripts-test: jq is not installed: report it to the maintainer (CLAUDE.md, rule 11)" >&2; exit 1; }; \
	failed=""; \
	for t in .github/scripts/tests/*-test.sh; do \
		echo "scripts-test: $$t"; \
		bash "$$t" || failed="$$failed $$t"; \
	done; \
	if [ -n "$$failed" ]; then echo "scripts-test: failed:$$failed" >&2; exit 1; fi

check-extra: host-requirements-check host-wheels-check scripts-test

# The maintainer's check, on the Mac, that the home inventory holds every value the host needs before the
# cut-over (docs/guides/cut-over.md, step 1): it decrypts secrets.sops.yaml with sops into memory only and prints
# key names, never values (dev/check-home-values.sh). Agents never run it: they never decrypt.
.PHONY: check-home-values
check-home-values: ## Check that the home inventory holds every required value (the maintainer's, on the Mac)
	@dev/check-home-values.sh

##@ Workflow

.PHONY: worktree
worktree: ## Create or resume the worktree for a PR: make worktree BRANCH=feat/12-short-name
	@dev/worktree.sh "$(BRANCH)"

.PHONY: git-hooks
git-hooks: ## Enable .githooks, which refuse commits and pushes to main
	git config core.hooksPath .githooks
