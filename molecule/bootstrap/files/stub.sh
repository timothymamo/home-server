#!/bin/sh
# Test stub for bootstrap/bootstrap.sh, used by the bootstrap molecule scenario. Every external command the
# script runs by name on PATH is a symlink to this file; it logs its argv and fakes only what the script needs,
# so the scenario reaches no network and touches no real systemd. See molecule/bootstrap/converge.yml.
set -u

log_dir="${BOOTSTRAP_TEST_LOG_DIR:-/opt/bootstrap-test/log}"
fixtures="${BOOTSTRAP_TEST_FIXTURES:-/opt/bootstrap-test/fixtures}"
stub_dir="${BOOTSTRAP_TEST_BIN:-/opt/bootstrap-test/bin}"
name="${0##*/}"

mkdir -p "${log_dir}"
printf '%s LC_ALL=%s umask=%s %s\n' "${name}" "${LC_ALL-unset}" "$(umask)" "$*" >> "${log_dir}/cmd.log"

# ansible-core's CLI refuses to start unless the locale's encoding is UTF-8, so the stub refuses too: an Ansible
# CLI called on the C locale fails here as it would on the host.
case "${name}" in
  ansible | ansible-pull | ansible-galaxy | ansible-playbook)
    locale_name="${LC_ALL-}"
    if [ -z "${locale_name}" ]; then
      locale_name="${LC_CTYPE-}"
    fi
    if [ -z "${locale_name}" ]; then
      locale_name="${LANG-}"
    fi
    case "${locale_name}" in
      *.UTF-8 | *.utf8) ;;
      *)
        printf '%s\n' "${name}: Ansible requires the locale encoding to be UTF-8; detected None" >&2
        exit 1
        ;;
    esac
    ;;
esac

# ln: logged above, then the real ln, so the scenario can pin the link that puts a new age key in place.
if [ "${name}" = "ln" ]; then
  exec /usr/bin/ln "$@"
fi

# systemd-run: record the argv, and whether the restore-pending marker and pull.env exist at this moment.
if [ "${name}" = "systemd-run" ]; then
  {
    printf 'BEGIN\n'
    for arg in "$@"; do
      printf '%s\n' "${arg}"
    done
    printf 'END\n'
  } >> "${log_dir}/systemd-run.log"
  if [ -e /etc/home-server/restore-pending ]; then
    printf 'present\n' >> "${log_dir}/systemd-run.marker"
  else
    printf 'absent\n' >> "${log_dir}/systemd-run.marker"
  fi
  if [ -r /etc/home-server/pull.env ]; then
    cp /etc/home-server/pull.env "${log_dir}/pull.env.at-run"
  fi
  exit 0
fi

# The pull services' ansible-pull must never run itself in these tests.
if [ "${name}" = "ansible-pull" ]; then
  printf '%s\n' "$*" >> "${log_dir}/ansible-pull.log"
  exit 0
fi

# python3 -m venv: leave a venv whose commands are stubs too, so the script's absolute venv paths work.
if [ "${name}" = "python3" ] || [ "${name}" = "python" ]; then
  if [ "${1:-}" = "--version" ]; then
    printf '%s\n' "Python 3.11.2"
    exit 0
  fi
  if [ "${1:-}" = "-m" ] && [ "${2:-}" = "venv" ]; then
    target=""
    for arg in "$@"; do
      target="${arg}"
    done
    mkdir -p "${target}/bin"
    for tool in pip pip3 ansible ansible-pull ansible-galaxy python python3; do
      /usr/bin/ln -sf "${stub_dir}/stub" "${target}/bin/${tool}"
    done
  fi
  exit 0
fi

# git clone: create the files bootstrap.sh reads from the checkout (the requirements files).
if [ "${name}" = "git" ]; then
  if [ "${1:-}" = "--version" ]; then
    printf '%s\n' "git version 2.39.5"
    exit 0
  fi
  if [ "${1:-}" = "clone" ]; then
    dest=""
    for arg in "$@"; do
      dest="${arg}"
    done
    case "${dest}" in
      http://*|https://*|git@*|ssh://*)
        dest="$(basename "${dest}" .git)"
        ;;
    esac
    mkdir -p "${dest}/bootstrap" "${dest}/roles/pull/files"
    cp "${fixtures}/requirements-host.txt" "${dest}/bootstrap/requirements-host.txt"
    cp "${fixtures}/requirements.yml" "${dest}/requirements.yml"
    # The checked-out repository's .sops.yaml, made up for the scenario and written inside the instance only
    # (the registered case): bootstrap.sh reads it to choose the next step.
    cp "${fixtures}/sops-checkout.yaml" "${dest}/.sops.yaml"
    # Every commit-signing key file of the pull role, so a rotation's second file is cloned too.
    for key_file in "${fixtures}/pull-files/"*.asc; do
      [ -e "${key_file}" ] || continue
      cp "${key_file}" "${dest}/roles/pull/files/"
    done
    exit 0
  fi
  # git verify-commit: log it with its GNUPGHOME and accept it, unless this case simulates a HEAD that does
  # not verify (BOOTSTRAP_TEST_GIT_VERIFY_COMMIT_FAIL=1).
  case " $* " in
    *" verify-commit "*)
      printf 'GNUPGHOME=%s %s %s\n' "${GNUPGHOME-unset}" "${name}" "$*" >> "${log_dir}/git-verify.log"
      if [ "${BOOTSTRAP_TEST_GIT_VERIFY_COMMIT_FAIL:-0}" = "1" ]; then
        printf '%s\n' 'error: commit does not have a valid signature' >&2
        exit 1
      fi
      ;;
  esac
  exit 0
fi

# curl and wget: serve the requirements fixtures or the sops fixture, or a harmless placeholder for any other
# download.
if [ "${name}" = "curl" ] || [ "${name}" = "wget" ]; then
  out=""
  url=""
  want_out=0
  for arg in "$@"; do
    if [ "${want_out}" -eq 1 ]; then
      out="${arg}"
      want_out=0
      continue
    fi
    case "${arg}" in
      -o|--output|-O)
        want_out=1
        ;;
      -?*o)
        want_out=1
        ;;
      http://*|https://*)
        url="${arg}"
        ;;
    esac
  done
  if [ -n "${out}" ]; then
    case "${url}" in
      *requirements-host.txt)
        cp "${fixtures}/requirements-host.txt" "${out}"
        ;;
      *requirements.yml)
        cp "${fixtures}/requirements.yml" "${out}"
        ;;
      *sops*|*SOPS*)
        cp "${fixtures}/sops" "${out}"
        ;;
      *)
        printf '%s\n' '#!/bin/sh' 'exit 0' > "${out}"
        ;;
    esac
  else
    case "${url}" in
      *requirements-host.txt)
        cat "${fixtures}/requirements-host.txt"
        ;;
      *requirements.yml)
        cat "${fixtures}/requirements.yml"
        ;;
      *sops*|*SOPS*)
        cat "${fixtures}/sops"
        ;;
      *)
        printf '%s\n' '#!/bin/sh' 'exit 0'
        ;;
    esac
  fi
  exit 0
fi

# sha256sum -c: accept the script's pinned checksum, unless BOOTSTRAP_TEST_BAD_CHECKSUM=1, which simulates a
# download whose checksum does not match; a plain hash runs the real sha256sum so the requirements stamp
# holds the fixture's actual hash.
if [ "${name}" = "sha256sum" ]; then
  bad_checksum="${BOOTSTRAP_TEST_BAD_CHECKSUM:-0}"
  check=0
  for arg in "$@"; do
    case "${arg}" in
      -c|--check) check=1 ;;
    esac
  done
  if [ "${check}" -eq 1 ]; then
    cat >/dev/null 2>&1 || true
    if [ "${bad_checksum}" = "1" ]; then
      printf '%s\n' "stub: FAILED"
      exit 1
    fi
    printf '%s\n' "stub: OK"
    exit 0
  fi
  exec /usr/bin/sha256sum "$@"
fi

# age-keygen: writes a made-up identity to -o's path (with the caller's umask, as the real tool does) and prints
# a made-up public key, so a script that generates the host identity still runs.
if [ "${name}" = "age-keygen" ]; then
  out=""
  want_out=0
  derive=0
  for arg in "$@"; do
    if [ "${want_out}" -eq 1 ]; then
      out="${arg}"
      want_out=0
      continue
    fi
    case "${arg}" in
      -o|--output) want_out=1 ;;
      -y) derive=1 ;;
    esac
  done
  if [ "${derive}" -eq 1 ]; then
    if [ "${BOOTSTRAP_TEST_FAIL_AGE_KEYGEN_Y:-0}" = "1" ]; then
      printf '%s\n' 'age-keygen: simulated failure to read the identity' >&2
      exit 1
    fi
    printf '%s\n' 'age1examplepublickeyexample'
    exit 0
  fi
  if [ "${BOOTSTRAP_TEST_FAIL_AGE_KEYGEN:-0}" = "1" ]; then
    if [ -n "${out}" ]; then
      {
        printf '%s\n' '# created: 2000-01-01T00:00:00Z'
        printf '%s\n' 'AGE-SECRET-KEY-PARTIAL'
      } > "${out}"
    fi
    printf '%s\n' 'age-keygen: simulated failure after writing part of the key' >&2
    exit 1
  fi
  if [ -n "${out}" ]; then
    {
      printf '%s\n' '# created: 2000-01-01T00:00:00Z'
      printf '%s\n' '# public key: age1examplepublickeyexample'
      printf '%s\n' 'AGE-SECRET-KEY-PLACEHOLDER'
    } > "${out}"
  fi
  printf '%s\n' 'Public key: age1examplepublickeyexample' >&2
  exit 0
fi

case "${name}" in
  age)
    if [ "${1:-}" = "--version" ]; then
      printf '%s\n' "1.2.0"
    fi
    ;;
  sops)
    if [ "${1:-}" = "--version" ]; then
      printf '%s\n' "sops 3.9.0"
    fi
    ;;
  *) ;;
esac

exit 0
