#!/usr/bin/env bash
# Writes bootstrap/requirements-host.txt, the host's ansible-core with every dependency, each pinned by
# version and by the SHA-256 of every file PyPI has for it, from tools/requirements.txt: the same versions and
# hashes as the ansible-core CI and make test run with (docs/design/ansible-pull-flow.md, Bootstrap step 3).
# tools/requirements.txt is resolved for Python 3.13, Debian 13's (its header gives the command).
#
# Usage, from the repository root:
#   dev/host-requirements.sh           write bootstrap/requirements-host.txt (make host-requirements)
#   dev/host-requirements.sh --check   fail when it differs from what this would write (make check)
#
# Every package of tools/requirements.txt must be in one of the two lists below, the host's or the tools'
# only: a package in neither (a new dependency a release brought in) fails both forms, so none is dropped from
# the host unseen. Renovate moves the two files together, in its "Ansible tools" PR (.github/renovate.json5);
# when this fails there, add the package to the list it belongs in (the host's, when ansible-core or one of
# the host's packages requires it) and run make host-requirements.
set -euo pipefail

readonly source_file="tools/requirements.txt"
readonly target_file="bootstrap/requirements-host.txt"

# ansible-core and its dependencies on Linux with CPython (the Requires-Dist of each, extras left out).
readonly packages="ansible-core cffi cryptography jinja2 markupsafe packaging pycparser pyyaml resolvelib"

# The packages of tools/requirements.txt the host does not get: ansible-lint, yamllint, molecule and theirs.
readonly tools_only="ansible-compat ansible-lint attrs black bracex click distro enrich filelock jsonschema
jsonschema-specifications markdown-it-py mdurl molecule mypy-extensions pathspec pip platformdirs pluggy pygments
pytokens referencing rich rpds-py ruamel-yaml subprocess-tee wcmatch yamllint"

render() {
  cat <<'HEADER'
# The host's ansible-core, installed by bootstrap/bootstrap.sh into /opt/home-server/venv with pip's
# --require-hashes and --only-binary :all:. Every package pinned by version and by the SHA-256 of every file
# PyPI has for it. Generated from tools/requirements.txt by dev/host-requirements.sh (make host-requirements):
# the same versions and hashes CI tests with. Do not edit by hand; make check fails when the two differ.
HEADER
  awk -v packages="${packages}" -v tools_only="${tools_only//$'\n'/ }" '
    BEGIN {
      n = split(packages, list, " ")
      for (i = 1; i <= n; i++) wanted[list[i]] = 1
      n = split(tools_only, list, " ")
      for (i = 1; i <= n; i++) skipped[list[i]] = 1
    }
    /^[A-Za-z0-9]/ {
      split($1, parts, "==")
      # The normalised name (PEP 503): lower case, every run of -, _ and . one -.
      name = tolower(parts[1])
      gsub(/[-_.]+/, "-", name)
      keep = (name in wanted)
      if (keep) found[name] = 1
      if (!keep && !(name in skipped)) {
        print "host-requirements: " name " in tools/requirements.txt is in neither list of" \
          " dev/host-requirements.sh: add it to packages (the host needs it) or tools_only, then run" \
          " make host-requirements" > "/dev/stderr"
        failed = 1
      }
    }
    keep { print }
    END {
      for (name in wanted) {
        if (!(name in found)) {
          print "host-requirements: " name " is not in tools/requirements.txt" > "/dev/stderr"
          failed = 1
        }
      }
      exit failed
    }
  ' "${source_file}"
}

rendered="$(mktemp)"
trap 'rm -f "${rendered}"' EXIT
render >"${rendered}"

if [ "${1:-}" = "--check" ]; then
  if ! cmp -s "${rendered}" "${target_file}"; then
    echo >&2 "host-requirements: ${target_file} differs from what ${source_file} gives: run make host-requirements"
    diff -u "${target_file}" "${rendered}" >&2 || true
    exit 1
  fi
  echo "host-requirements: ${target_file} matches ${source_file}"
  exit 0
fi

install -m 0644 "${rendered}" "${target_file}"
echo "host-requirements: wrote ${target_file}"
