#!/bin/bash
# Brings a freshly installed host under management (docs/guides/bootstrap-a-host.md), in two steps. Only the
# maintainer runs it, as root, on the host, after checking it against their own clone; never piped from the
# network into a shell.
#
#   bash /root/bootstrap.sh                      first step: install git, python3-venv, the pinned ansible-core
#                                                and the collections, write /etc/home-server/pull.env, and stop
#   bash /root/bootstrap.sh --pull               second step: the first ansible-pull run, in the foreground
#   bash /root/bootstrap.sh --pull --host-only   second step of a reinstall: the host play only (no Docker, no
#                                                stack) and the restore-pending marker, until the restore is done
#
# The first step runs no ansible-pull and decrypts nothing. --pull starts the run as a transient systemd unit
# with the pull services' properties, under their lock (/run/home-server/pull.lock), so it finds the age
# identity the same way they do: by its path, SOPS_AGE_KEY_FILE, never the key in an environment or on a
# command line.
#
# The host's age identity, /etc/home-server/age.key, is never read, written or overwritten here: the secrets
# backend (#8) adds that step. A new host identity is backed up as a copy in the maintainer's 1Password (the
# bootstrap guide says how, without the key passing through a terminal or a file).
set -euo pipefail
# Every grep, regex, od and bracket range below runs in the C locale, whatever the caller's (sudo keeps LANG, and
# the installer sets en_US.UTF-8): there a range like A-Z is the ASCII bytes it names, and nothing else. The
# Ansible CLIs are the exception: ansible-core refuses to start unless the locale's encoding is UTF-8, so
# ansible-galaxy runs with LC_ALL=C.UTF-8 (always there on Debian), and so does the first ansible-pull run, which
# systemd-run starts with the pull services' Environment=LC_ALL=C.UTF-8.
export LC_ALL=C

# Everything this script writes is root's alone unless it says otherwise, and no key file can ever exist with
# wider permissions.
umask 077

readonly repo_url="https://github.com/timothymamo/home-server.git"
readonly default_ref="main"
readonly default_playbook="playbooks/site.yml"
readonly host_playbook="playbooks/host.yml"
readonly config_dir="/etc/home-server"
readonly pull_env="${config_dir}/pull.env"
readonly age_key="${config_dir}/age.key"
readonly restore_marker="${config_dir}/restore-pending"
readonly state_dir="/var/lib/home-server"
readonly checkout="${state_dir}/checkout"
readonly opt_dir="/opt/home-server"
readonly venv="${opt_dir}/venv"
readonly collections="${opt_dir}/collections"

die() {
  echo "bootstrap.sh: $*" >&2
  exit 1
}

say() {
  echo "bootstrap.sh: $*"
}

usage() {
  cat <<'EOF'
Usage, as root on the host:
  bash /root/bootstrap.sh                      first step: install git, python3-venv, the pinned ansible-core
                                               and the collections, write /etc/home-server/pull.env, and stop
  bash /root/bootstrap.sh --pull               second step: the first ansible-pull run, in the foreground
  bash /root/bootstrap.sh --pull --host-only   second step of a reinstall: the host play only (no Docker, no
                                               stack) and the restore-pending marker, until the restore is done
EOF
}

# --help first: it needs no root and writes nothing.
for arg in "$@"; do
  case "${arg}" in
    -h | --help)
      usage
      exit 0
      ;;
  esac
done

if [ "${EUID}" -ne 0 ]; then
  die "run this as root (sudo -i, then bash /root/bootstrap.sh)"
fi

pull=0
host_only=0
for arg in "$@"; do
  case "${arg}" in
    --pull) pull=1 ;;
    --host-only) host_only=1 ;;
    *) die "unknown argument: ${arg} (see --help)" ;;
  esac
done
if [ "${host_only}" -eq 1 ] && [ "${pull}" -eq 0 ]; then
  die "--host-only goes with --pull: bash /root/bootstrap.sh --pull --host-only"
fi

# The value of NAME in pull.env, or nothing when it has no NAME= line: the last NAME=value line, the value as it
# stands. Read only after check_pull_env, which refuses a file outside the grammar and an empty ref or playbook.
# grep runs in the C locale and with -a, so it never takes the file for binary and prints nothing.
env_value() {
  local name="$1"
  [ -f "${pull_env}" ] || return 0
  LC_ALL=C grep -a -E "^${name}=" "${pull_env}" | tail -n 1 | cut -d= -f2- || true
}

# Sets NAME=VALUE in pull.env, replacing a line of that name or adding one, and leaves the other lines as
# they are. The file is root's, mode 0644 (it holds no secret), replaced in one move.
set_env_value() {
  local name="$1" value="$2" tmp
  tmp="$(mktemp "${config_dir}/pull.env.XXXXXX")"
  if [ -f "${pull_env}" ]; then
    LC_ALL=C grep -a -v -E "^${name}=" "${pull_env}" >"${tmp}" || true
  fi
  printf '%s=%s\n' "${name}" "${value}" >>"${tmp}"
  chown root:root "${tmp}"
  chmod 0644 "${tmp}"
  mv -f "${tmp}" "${pull_env}"
}

# Refuses pull.env when it holds a byte other than printable ASCII (0x20-0x7e), tab or line feed: a carriage
# return, a NUL, another control byte or a non-ASCII byte. Why: bash's read drops a NUL and grep can take such a
# file for binary and print no line of it, so a pinned ref could be read as missing and replaced with main. The
# bytes are read through od, never into a shell variable, and the offending line is shown printable, each byte
# outside the allowlist as an escape (\r, \x00, \xe9). A file over 64 KiB is refused before the bytes are read:
# a pull.env is a few lines, and the loop below goes byte by byte.
check_pull_env_bytes() {
  local hex c size dump shown='' n=1 bad=0
  size="$(wc -c <"${pull_env}")" || die "cannot read ${pull_env}"
  if [ "${size}" -gt 65536 ]; then
    die "${pull_env} is ${size} bytes, more than a pull.env's 64 KiB: correct it, then run this again"
  fi
  dump="$(od -An -v -tx1 "${pull_env}")" || die "cannot read ${pull_env}"
  for hex in ${dump}; do
    case "${hex}" in
      0a)
        [ "${bad}" -eq 0 ] || break
        n=$((n + 1))
        shown=''
        ;;
      09) shown+=$'\t' ;;
      0d)
        shown+='\r'
        bad=1
        ;;
      2[0-9a-f] | [3-6][0-9a-f] | 7[0-9a-e])
        printf -v c '%b' "\\x${hex}"
        shown+="${c}"
        ;;
      *)
        shown+="\\x${hex}"
        bad=1
        ;;
    esac
  done
  if [ "${bad}" -eq 1 ]; then
    die "line ${n} of ${pull_env}, '${shown}', holds a byte other than printable ASCII, tab or line feed" \
      "(a carriage return, NUL, control or non-ASCII byte): correct or remove it, then run this again"
  fi
}

# Checks the whole of pull.env against the one strict grammar the pull role checks too
# (docs/guides/ansible-pull.md): only printable ASCII, tab and line feed (check_pull_env_bytes); every line
# empty, a # comment (not ending in a backslash), or KEY=value with KEY one of HOME_SERVER_REPO,
# HOME_SERVER_REF and HOME_SERVER_PLAYBOOK and no space around = and no whitespace, quote
# or backslash in the value; every HOME_SERVER_REF line main or a full 40-character commit SHA, never a tag, a
# short SHA or empty (D4); every HOME_SERVER_PLAYBOOK line a playbook under playbooks/. Why the whole file:
# systemd's EnvironmentFile= parser joins a line ending in a backslash, or an open double quote, with the next
# line and takes a bare carriage return as a line end, so a line that looks harmless here can hide an
# assignment there. Runs before anything is installed, cloned or started, and again before the first run. The
# grammar runs in the C locale (LC_ALL=C, exported at the top), so its bracket ranges are the ASCII bytes they name.
check_pull_env() {
  local line value n=0
  # Only the three keys the services read: EnvironmentFile= overrides Environment=, so any other key (LC_ALL,
  # PATH, PYTHONPATH) would silently change the run's own settings. A value: printable ASCII but for space,
  # " ' and \ (] first, so it is a member, not the end).
  local -r line_re='^HOME_SERVER_(REPO|REF|PLAYBOOK)=[]!#-&(-[^-~]*$'
  local -r playbook_re='^playbooks/[A-Za-z0-9_.-]+\.yml$'
  [ -f "${pull_env}" ] || return 0
  check_pull_env_bytes
  while IFS= read -r line || [ -n "${line}" ]; do
    n=$((n + 1))
    case "${line}" in
      '') continue ;;
      *\\) ;; # a comment ending in a backslash continues onto the next line for systemd: refused below
      '#'*) continue ;;
    esac
    if ! [[ "${line}" =~ ${line_re} ]]; then
      die "line ${n} of ${pull_env}, '${line}', is not of the form KEY=value with KEY one of HOME_SERVER_REPO," \
        "HOME_SERVER_REF and HOME_SERVER_PLAYBOOK (no other key, no space around =, no export, no whitespace," \
        "quote or backslash in the value): correct or remove it, then run this again"
    fi
    value="${line#*=}"
    case "${line%%=*}" in
      HOME_SERVER_REF)
        if [ "${value}" != "main" ] && ! [[ "${value}" =~ ^[0-9a-f]{40}$ ]]; then
          die "HOME_SERVER_REF=${value} on line ${n} of ${pull_env} is neither main nor a full 40-character" \
            "commit SHA (never a tag, a short SHA or empty): correct or remove the line, then run this again"
        fi
        ;;
      HOME_SERVER_PLAYBOOK)
        if ! [[ "${value}" =~ ${playbook_re} ]]; then
          die "HOME_SERVER_PLAYBOOK=${value} on line ${n} of ${pull_env} is not a playbook under playbooks/:" \
            "correct or remove the line, then run this again"
        fi
        ;;
    esac
  done <"${pull_env}"
}

# The first step: the tools, the pinned ansible-core and collections, and pull.env.
prepare() {
  check_pull_env

  say "installing git and python3-venv"
  # apt and dpkg keep the caller's umask: under 077 the packages' maintainer scripts (the CA bundle, ldconfig's
  # cache, Python bytecode) would write root-only files, so apt-get alone runs under 022.
  (
    umask 022
    DEBIAN_FRONTEND=noninteractive apt-get update
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends git python3-venv ca-certificates
  )

  install -d -o root -g root -m 0700 "${config_dir}"
  install -d -o root -g root -m 0755 "${state_dir}"
  install -d -o root -g root -m 0700 "${checkout}"
  install -d -o root -g root -m 0755 "${opt_dir}"

  # The ref to read the requirements from: the one pull.env pins, if the maintainer already wrote one, else
  # main. check_pull_env has made sure it is main or a full commit SHA: main from the remote, a SHA as it is.
  local ref target
  ref="$(env_value HOME_SERVER_REF)"
  ref="${ref:-${default_ref}}"
  if [ "${ref}" = "main" ]; then
    target="origin/main"
  else
    target="${ref}"
  fi
  if [ ! -d "${checkout}/.git" ]; then
    say "cloning ${repo_url} into ${checkout}"
    git clone --quiet "${repo_url}" "${checkout}"
  fi
  git -C "${checkout}" fetch --quiet origin
  git -C "${checkout}" checkout --quiet --detach "${target}"
  # The maintainer compares this with the commit they checked in their own clone (the bootstrap guide).
  say "installed commit: $(git -C "${checkout}" rev-parse HEAD)" \
    "(compare it with the commit you checked in your own clone)"

  say "installing ansible-core into ${venv} from bootstrap/requirements-host.txt (hash-pinned)"
  if [ ! -x "${venv}/bin/python" ]; then
    python3 -m venv "${venv}"
  fi
  "${venv}/bin/pip" install --quiet --disable-pip-version-check --no-input \
    --require-hashes --only-binary :all: -r "${checkout}/bootstrap/requirements-host.txt"

  say "installing the collections of requirements.yml into ${collections}"
  install -d -o root -g root -m 0755 "${collections}"
  LC_ALL=C.UTF-8 "${venv}/bin/ansible-galaxy" collection install -r "${checkout}/requirements.yml" -p "${collections}"

  # The age identity: never read, written or overwritten here (#8 adds the key step).
  if [ -e "${age_key}" ]; then
    say "${age_key} is there: left as it is"
  else
    say "no age identity at ${age_key}: this version does not create one (#8 adds the key step);" \
      "a new host identity must be backed up as a copy in your 1Password (docs/guides/bootstrap-a-host.md)"
  fi

  # pull.env: the repository always; the ref and the playbook only where the file has none, so a pin or a
  # reinstall's host playbook set there is kept.
  set_env_value HOME_SERVER_REPO "${repo_url}"
  if [ -z "$(env_value HOME_SERVER_REF)" ]; then
    set_env_value HOME_SERVER_REF "${default_ref}"
  fi
  if [ -z "$(env_value HOME_SERVER_PLAYBOOK)" ]; then
    set_env_value HOME_SERVER_PLAYBOOK "${default_playbook}"
  fi
  say "wrote ${pull_env}; stopping before any ansible-pull run."
  say "next: with a new age identity, register it (docs/guides/bootstrap-a-host.md, step 6);" \
    "then run: bash $0 --pull   (a reinstall: bash $0 --pull --host-only)"
}

# The second step: the first ansible-pull run, as a transient unit with the pull services' properties.
first_pull() {
  [ -f "${pull_env}" ] && [ -x "${venv}/bin/ansible-pull" ] ||
    die "run the first step first: bash $0 (without --pull)"
  check_pull_env
  # The first step writes both; without one, systemd would pass ansible-pull an empty --url or --checkout.
  local key
  for key in HOME_SERVER_REPO HOME_SERVER_REF; do
    if [ -z "$(env_value "${key}")" ]; then
      die "${pull_env} has no ${key} line (or an empty one): run the first step again (bash $0)," \
        "or add the line by hand, then run this again"
    fi
  done

  if [ "${host_only}" -eq 1 ]; then
    # Both before the run starts: the run, and every timer run after it, applies the host play alone, and the
    # backup timer it installs never finds the marker missing.
    set_env_value HOME_SERVER_PLAYBOOK "${host_playbook}"
    if [ ! -e "${restore_marker}" ]; then
      install -o root -g root -m 0600 /dev/null "${restore_marker}"
    fi
    say "reinstall: ${pull_env} runs ${host_playbook} and ${restore_marker} is there until the restore is done"
  fi

  # The ref this run checks out, read from pull.env now: an unpinned main is whatever main holds at this moment,
  # not the commit the first step installed (the bootstrap guide, step 7).
  say "this run checks out HOME_SERVER_REF=$(env_value HOME_SERVER_REF) from ${pull_env}" \
    "(main is whatever main holds now; pin a full commit SHA there to run a checked commit)"
  say "starting the first ansible-pull run under /run/home-server/pull.lock"
  # The ${...} values are single-quoted on purpose: systemd expands them from EnvironmentFile=, as in the pull
  # services, not this shell. HOME_SERVER_PLAYBOOK is the services' default; a value in pull.env overrides it,
  # since EnvironmentFile= overrides Environment=, whatever the order. --full, as in the services: a depth-1
  # fetch would leave the checkout's main unable to fast-forward once main moves on.
  # shellcheck disable=SC2016 # literal ${...}: systemd expands them, not the shell
  systemd-run --unit=home-server-pull-bootstrap --wait --pipe --collect \
    -p "Environment=HOME_SERVER_PLAYBOOK=${default_playbook}" \
    -p "EnvironmentFile=${pull_env}" \
    -p RuntimeDirectory=home-server \
    -p RuntimeDirectoryMode=0700 \
    -p RuntimeDirectoryPreserve=yes \
    -p "Environment=SOPS_AGE_KEY_FILE=${age_key}" \
    -p Environment=LC_ALL=C.UTF-8 \
    /usr/bin/flock /run/home-server/pull.lock /opt/home-server/venv/bin/ansible-pull \
    --url '${HOME_SERVER_REPO}' --checkout '${HOME_SERVER_REF}' --full \
    --directory "${checkout}" \
    --inventory inventories/home/hosts.yml --limit homeserver \
    '${HOME_SERVER_PLAYBOOK}'
  say "the first run is done: the pull timers keep the host in step from now on"
}

if [ "${pull}" -eq 1 ]; then
  first_pull
else
  prepare
fi
