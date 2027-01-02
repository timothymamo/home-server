#!/bin/bash
# Brings a freshly installed host under management (docs/guides/bootstrap-a-host.md), in two steps. Only the
# maintainer runs it, as root, on the host, after checking it against their own clone; never piped from the
# network into a shell.
#
#   bash /root/bootstrap.sh                      first step: install git, python3-venv, age, gpg, the pinned sops
#                                                and ansible-core and the collections, check or generate the
#                                                host's age identity, install the pinned commit-signing key,
#                                                write /etc/home-server/pull.env, and stop
#   bash /root/bootstrap.sh --pull               second step: the first ansible-pull run, in the foreground
#   bash /root/bootstrap.sh --pull --host-only   second step of a reinstall: the host play only (no Docker, no
#                                                stack) and the restore-pending marker, until the restore is done
#
# The first step runs no ansible-pull and decrypts nothing. --pull starts the run as a transient systemd unit
# with the pull services' properties, under their lock (/run/home-server/pull.lock), so it finds the age
# identity the same way they do: by its path, SOPS_AGE_KEY_FILE, never the key in an environment or on a
# command line.
#
# The host's age identity, /etc/home-server/age.key (the secrets backend, #8): when it is there (the
# maintainer's copy of a reinstall), it must be a regular file of root's, mode 0400, in /etc/home-server
# (root's, mode 0700); the script refuses anything else, naming what to fix, and never changes or overwrites
# it. When it is not (a new host), the first step generates it with age-keygen under umask 077 into a temporary
# file beside it (removed when anything fails), makes that mode 0400, moves it into place without ever
# overwriting a key, and prints its public key. A rerun prints the kept key's public
# key derived with age-keygen -y, and stops when it cannot be derived. The script never reads a key from the terminal, its standard input or its
# arguments, and never sends the key anywhere: the backup copy in the maintainer's 1Password is the
# maintainer's step (the bootstrap guide says how, without the key passing through a terminal or a file).
#
# Commit verification (D5, #26): every ansible-pull run, the first included, runs with --verify-commit against
# the keyring /etc/home-server/gnupg (root's, mode 0700). The first step fills it from the checkout's
# roles/pull/files/*.asc, only once the keys there are exactly the fingerprints pinned below, the list the pull
# role's pull_verify_key_fingerprint pins too; after that the pull role keeps it.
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
readonly requirements_stamp="${state_dir}/requirements.sha256"
readonly opt_dir="/opt/home-server"
readonly venv="${opt_dir}/venv"
readonly collections="${opt_dir}/collections"
readonly sops_bin="/usr/local/bin/sops"
readonly gnupg_home="${config_dir}/gnupg"

# The keys a commit must be signed with, by full fingerprint: the same list as the pull role's
# pull_verify_key_fingerprint (roles/pull/defaults/main.yml), which the bootstrap scenario checks. Today
# GitHub's web-flow key, which signs the commits GitHub creates; two during a rotation.
readonly verify_key_fingerprints=(
  968479A1AFF927E37D1A566BB5690EEEBB952194
)

# sops, from its GitHub release (the secrets backend, #8): the version, and the SHA-256 of the binary for each
# architecture the host may have, from the release's sops-<version>.checksums.txt. Renovate moves them all
# together (.github/renovate.json5). The PRD records why this release, and why the host's identity is X25519.
# The two darwin digests are not used here: the Mac's sops, installed by hand in docs/guides/add-a-secret.md, is
# checked against them, so the Mac runs the release the host runs (issue #123).
# renovate: datasource=github-releases depName=getsops/sops
sops_version="v3.13.3"
# renovate: datasource=github-release-attachments depName=getsops/sops digestVersion=v3.13.3
sops_sha256_linux_amd64="e5bec3346a873ae91d871550f3e698c1aad962aff462a080e40f25fde17fef6b"
# renovate: datasource=github-release-attachments depName=getsops/sops digestVersion=v3.13.3
sops_sha256_linux_arm64="53b0abacd38ef1b12a66d6c100956691b9cefce018d91f81e73ddf7438b94d77"
# renovate: datasource=github-release-attachments depName=getsops/sops digestVersion=v3.13.3
sops_sha256_darwin_amd64="42162d5cef10b74fcf80a045a70e658d7ce6e63d6ea1be6f347e44015714468d"
# renovate: datasource=github-release-attachments depName=getsops/sops digestVersion=v3.13.3
sops_sha256_darwin_arm64="b97c0d434aab577dc40310e8d22ff9e45eef4c80638ab978daae9b4681c59286"
# shellcheck disable=SC2034 # the darwin digests are read from this file by the Mac's install, not used here
readonly sops_version sops_sha256_linux_amd64 sops_sha256_linux_arm64 sops_sha256_darwin_amd64 \
  sops_sha256_darwin_arm64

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
  bash /root/bootstrap.sh                      first step: install git, python3-venv, age, gpg, the pinned sops
                                               and ansible-core and the collections, check or generate the
                                               host's age identity, install the pinned commit-signing key,
                                               write /etc/home-server/pull.env, and stop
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

# Checks /etc/home-server when it is there, with or without a key in it: a folder, not a symbolic link or
# anything else, owned by root with mode 0700. Then the host's age identity when there is one (the maintainer's
# copy of a reinstall, or one a first step generated): a regular file, not a symlink or anything else, owned by
# root:root with mode 0400. Refuses anything else with a message naming the path and what to fix, and changes
# nothing: neither the key nor the folder, so the maintainer sees what was wrong. Runs before any command does.
# Reads metadata only, never the key.
check_age_key() {
  local meta owner group mode
  if [ ! -e "${config_dir}" ] && [ ! -L "${config_dir}" ]; then
    return 0
  fi
  if [ -L "${config_dir}" ] || [ ! -d "${config_dir}" ]; then
    die "${config_dir} must be a folder owned by root with mode 0700, not a symbolic link or a file:" \
      "correct it, then run this again (nothing was changed)"
  fi
  meta="$(stat -c '%u %a' -- "${config_dir}")" || die "cannot read ${config_dir}"
  read -r owner mode <<<"${meta}"
  if [ "${owner}" != 0 ] || [ "${mode}" != 700 ]; then
    die "${config_dir} is owned by uid ${owner} with mode ${mode}: it must be owned by root with mode 0700" \
      "(chown root:root ${config_dir}; chmod 0700 ${config_dir}), then run this again" \
      "(nothing was changed)"
  fi
  if [ ! -e "${age_key}" ] && [ ! -L "${age_key}" ]; then
    return 0
  fi
  if [ -L "${age_key}" ]; then
    die "${age_key} is a symbolic link: it must be a regular file holding the host's age identity, owned by" \
      "root with mode 0400; replace the link with the file itself, then run this again"
  fi
  if [ ! -f "${age_key}" ]; then
    die "${age_key} is not a regular file: it must be a regular file holding the host's age identity, owned" \
      "by root with mode 0400; replace it with the file, then run this again"
  fi
  meta="$(stat -c '%u %g %a' -- "${age_key}")" || die "cannot read ${age_key}'s owner and mode"
  read -r owner group mode <<<"${meta}"
  if [ "${owner}" != 0 ] || [ "${group}" != 0 ]; then
    die "${age_key} is owned by uid:gid ${owner}:${group}: it must be owned by root" \
      "(chown root:root ${age_key}), then run this again"
  fi
  if [ "${mode}" != 400 ]; then
    die "${age_key} has mode ${mode}: it must have mode 0400 (chmod 0400 ${age_key}), then run this again"
  fi
}

# Refuses /usr/local/bin/sops when it is there and is not a regular file: a directory, a symbolic link (never
# followed, whatever it points at) or anything else. Why: install_sops would keep or replace what is there, and
# mv onto a directory moves the download into it and reports success. Runs before any command does, and
# changes nothing.
check_sops_bin() {
  if [ -L "${sops_bin}" ]; then
    die "${sops_bin} is a symbolic link: it must be the sops binary itself, a regular file; remove the link" \
      "(rm ${sops_bin}), then run this again, which installs the pinned sops there"
  fi
  if [ -e "${sops_bin}" ] && [ ! -f "${sops_bin}" ]; then
    die "${sops_bin} is not a regular file (a directory or another kind of file): it must be the sops binary;" \
      "move it out of the way, then run this again, which installs the pinned sops there"
  fi
}

# Installs sops from its GitHub release, the version and SHA-256 pinned above for the host's architecture: the
# download is checked with sha256sum -c before it is installed, and one that does not match is removed and
# installs nothing. A sops already installed is kept only when it matches the pin and is root's (root:root, mode
# 0755); any other is reinstalled, since a binary another account owns or can write could have been replaced by
# it at any moment, whatever its checksum when read.
install_sops() {
  local machine arch sha tmp url
  machine="$(uname -m)"
  case "${machine}" in
    x86_64 | amd64)
      arch=amd64
      sha="${sops_sha256_linux_amd64}"
      ;;
    aarch64 | arm64)
      arch=arm64
      sha="${sops_sha256_linux_arm64}"
      ;;
    *) die "no sops binary is pinned for this machine's architecture (${machine}): only amd64 and arm64" ;;
  esac
  check_sops_bin
  if [ -f "${sops_bin}" ] && [ ! -L "${sops_bin}" ] &&
    [ "$(stat -c '%u %g %a' -- "${sops_bin}")" = "0 0 755" ] &&
    printf '%s  %s\n' "${sha}" "${sops_bin}" | sha256sum -c --strict --status - 2>/dev/null; then
    say "sops ${sops_version} is installed at ${sops_bin}"
    return 0
  fi
  url="https://github.com/getsops/sops/releases/download/${sops_version}/sops-${sops_version}.linux.${arch}"
  say "installing sops ${sops_version} into ${sops_bin} from ${url}, checked against its pinned SHA-256"
  # A fixed name beside the target, in a folder only root writes to: removed first, so the download never
  # writes through a file or link left there, and moved into place only once checked.
  tmp="${sops_bin}.download"
  rm -f "${tmp}"
  if ! curl -fsSL --proto '=https' --tlsv1.2 --retry 3 --connect-timeout 20 --max-time 300 -o "${tmp}" "${url}"; then
    rm -f "${tmp}"
    die "cannot download sops ${sops_version}: nothing installed"
  fi
  if ! printf '%s  %s\n' "${sha}" "${tmp}" | sha256sum -c --strict -; then
    rm -f "${tmp}"
    die "the downloaded sops ${sops_version} does not match its pinned SHA-256: nothing installed"
  fi
  chown root:root "${tmp}"
  chmod 0755 "${tmp}"
  mv -f "${tmp}" "${sops_bin}"
}

# Generates the host's age identity when there is none (a new host): age-keygen writes it under the script's
# umask 077, so it is never readable by anyone but root, to a temporary file in /etc/home-server, which is made
# root's and read-only and only then put in place as age.key, so age.key is never a key half written. X25519:
# Debian 13's age (1.2.1) has no post-quantum identities (prds/8-secrets-backend.md), and no -pq option either,
# so while the host's age is 1.2.x the call passes no flag (age-keygen 1.2 would refuse -pq=false). At age 1.4
# or later it must pass -pq=false: that age's default is a post-quantum key, which the values check refuses.
# Nothing is read from standard input.
#
# The temporary file has a fixed name, age.key.tmp, and age-keygen creates it itself (it refuses an output file
# that exists, so mktemp could not create it first). Only root can create a file there: /etc/home-server is
# root's with mode 0700 (check_age_key, install -d), so the name needs no randomness, and a leftover of a run cut
# short (the host lost power) is this script's own and is removed before age-keygen runs, or, when the power went
# between ln and its removal (age.key is there), by the next run's first step. It is in the same
# folder as age.key, so putting it in place is a link on the same file system: ln, which fails when age.key
# exists, so a key is never overwritten (mv -n would skip without failing on some coreutils), and then the
# temporary name is removed. Whatever stops the script before that (age-keygen failed after writing part of a
# key, chown, chmod, ln) removes the temporary file (the EXIT trap), so a failed run leaves nothing in the folder.
readonly age_key_new="${config_dir}/age.key.tmp"
new_identity=0
age_key_tmp=""
remove_age_key_tmp() {
  if [ -n "${age_key_tmp}" ]; then
    rm -f -- "${age_key_tmp}"
  fi
}
generate_age_key() {
  if [ -e "${age_key}" ] || [ -L "${age_key}" ]; then
    # A power loss between ln and rm leaves age.key.tmp as a second name for the key: removed here, in the
    # root-only folder, so no extra copy of the identity stays behind.
    rm -f -- "${age_key_new}"
    say "${age_key} is there: checked (root, mode 0400) and left as it is"
    return 0
  fi
  say "no age identity at ${age_key}: generating the host's identity there"
  age_key_tmp="${age_key_new}"
  trap remove_age_key_tmp EXIT
  remove_age_key_tmp
  # age 1.4 or later would make a post-quantum key here, which the values check refuses: then add -pq=false.
  if ! age-keygen -o "${age_key_tmp}" </dev/null; then
    die "age-keygen failed: what it wrote was removed and ${age_key} was not created; run this again"
  fi
  chown root:root "${age_key_tmp}"
  chmod 0400 "${age_key_tmp}"
  ln -- "${age_key_tmp}" "${age_key}" ||
    die "cannot put the new identity in place as ${age_key} (it was removed); run this again"
  remove_age_key_tmp
  age_key_tmp=""
  trap - EXIT
  new_identity=1
}

# Prints the primary key fingerprints of gpg's --with-colons listing on standard input, one a line: the fpr
# record right after each pub or sec record (a subkey's, after sub or ssb, is skipped).
primary_fingerprints() {
  awk -F: '$1 == "pub" || $1 == "sec" { primary = 1; next }
    $1 == "sub" || $1 == "ssb" { primary = 0 }
    $1 == "fpr" && primary { print $10; primary = 0 }'
}

# Fills the commit-verification keyring, /etc/home-server/gnupg (root's, mode 0700), from the checkout's
# roles/pull/files/*.asc, the pull role's key files. First, with nothing changed, the keys in those files must be
# exactly the fingerprints pinned at the top of this script: a file holding a secret key (key files hold public
# keys only) or no key at all, a key not pinned, or a pinned fingerprint no file holds, stops the script (fail
# closed) before the keyring is created or changed, and so does a secret key already in the keyring. gpg lists
# each file with --show-keys, which imports nothing, and, with --no-keyring and --trust-model always, opens no
# keyring or trust database: the folder named as its home (gpgconf's data folder, installed with gpg) is only read. Then every
# file is imported and any key not pinned is deleted, so the keyring holds the pinned keys alone, as the pull
# role keeps it. The key files are as trustworthy as the checkout they came from: TLS to GitHub, and the
# commit the maintainer compares with their own clone (installed commit, above).
install_verify_keys() {
  local files=() listing fingerprint pinned file added keyring secret
  local -A pinned_set=() found_set=()
  shopt -s nullglob
  files=("${checkout}"/roles/pull/files/*.asc)
  shopt -u nullglob
  [ "${#files[@]}" -gt 0 ] ||
    die "no commit-signing key file in ${checkout}/roles/pull/files (*.asc): the keyring was not changed"
  for file in "${files[@]}"; do
    listing="$(gpg --batch --no-options --homedir /usr/share/gnupg --no-keyring --trust-model always \
      --with-colons --show-keys <"${file}")" ||
      die "gpg cannot read the key file ${file}: the keyring was not changed"
    # A secret key has no place in the repository, and importing one would put it in the keyring.
    if grep -q -E '^(sec|ssb):' <<<"${listing}"; then
      die "the key file ${file} holds a secret key: key files must hold public keys only; remove it from" \
        "the repository (and revoke the key), then run this again: the keyring was not changed"
    fi
    added=0
    while IFS= read -r fingerprint; do
      found_set["${fingerprint}"]=1
      added=1
    done < <(primary_fingerprints <<<"${listing}")
    [ "${added}" -eq 1 ] ||
      die "the key file ${file} holds no public key (gpg reads it but finds no primary key):" \
        "the keyring ${gnupg_home} was not changed; check the installed commit against your own clone"
  done
  for pinned in "${verify_key_fingerprints[@]}"; do
    pinned_set["${pinned}"]=1
    [ -n "${found_set[${pinned}]:-}" ] ||
      die "the pinned key ${pinned} is in no key file of ${checkout}/roles/pull/files: the keyring" \
        "${gnupg_home} was not changed; check the installed commit against your own clone"
  done
  for fingerprint in "${!found_set[@]}"; do
    [ -n "${pinned_set[${fingerprint}]:-}" ] ||
      die "the key ${fingerprint} in ${checkout}/roles/pull/files is not pinned in this script" \
        "(${verify_key_fingerprints[*]}): the keyring ${gnupg_home} was not changed; check this script and" \
        "the installed commit against your own clone"
  done
  # A secret key has no place in the keyring either (only public keys verify a commit): one already there, from
  # an earlier run or by hand, is refused by its fingerprint before the keyring is changed, as the pull role does.
  # Listing secret keys starts gpg's agent for the keyring, which is stopped again right after.
  if [ -d "${gnupg_home}" ]; then
    listing="$(gpg --batch --homedir "${gnupg_home}" --with-colons --list-secret-keys)" ||
      die "gpg cannot list the secret keys of the keyring ${gnupg_home}: the keyring was not changed"
    gpgconf --homedir "${gnupg_home}" --kill gpg-agent
    secret="$(primary_fingerprints <<<"${listing}" | tr '\n' ' ')"
    [ -z "${secret}" ] ||
      die "the keyring ${gnupg_home} holds a secret key: ${secret% }; it must hold public keys only: delete it" \
        "(gpg --homedir ${gnupg_home} --delete-secret-and-public-key <fingerprint>) and revoke the key, then" \
        "run this again: the keyring was not changed"
  fi
  say "installing the pinned commit-signing keys (${verify_key_fingerprints[*]}) into ${gnupg_home}"
  install -d -o root -g root -m 0700 "${gnupg_home}"
  gpg --batch --quiet --homedir "${gnupg_home}" --import "${files[@]}"
  # Listed first, so a gpg that cannot list the keyring stops the script instead of deleting nothing.
  keyring="$(gpg --batch --homedir "${gnupg_home}" --with-colons --list-keys)" ||
    die "gpg cannot list the keyring ${gnupg_home}"
  while IFS= read -r fingerprint; do
    if [ -z "${pinned_set[${fingerprint}]:-}" ]; then
      say "deleting the key ${fingerprint}, no longer pinned, from ${gnupg_home}"
      gpg --batch --yes --quiet --homedir "${gnupg_home}" --delete-keys "${fingerprint}"
    fi
  done < <(primary_fingerprints <<<"${keyring}")
}

# The first step: the tools, the pinned ansible-core and collections, the age identity, and pull.env.
prepare() {
  # The folder first: pull.env is in it, and a wrong folder is what to fix before anything read from there.
  check_age_key
  check_pull_env
  check_sops_bin

  say "installing git, python3-venv, curl, age and gpg"
  # apt and dpkg keep the caller's umask: under 077 the packages' maintainer scripts (the CA bundle, ldconfig's
  # cache, Python bytecode) would write root-only files, so apt-get alone runs under 022. gpg: git verify-commit
  # calls it, and it fills the keyring below.
  (
    umask 022
    DEBIAN_FRONTEND=noninteractive apt-get update
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
      git python3-venv ca-certificates curl age gpg
  )
  install_sops

  install -d -o root -g root -m 0700 "${config_dir}"
  generate_age_key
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

  install_verify_keys

  # The installed commit must verify against the pinned keys before anything from the checkout is installed or
  # run (requirements-host.txt, requirements.yml), as every ansible-pull run verifies it after this.
  if ! GNUPGHOME="${gnupg_home}" git -C "${checkout}" verify-commit HEAD; then
    die "the installed commit $(git -C "${checkout}" rev-parse HEAD) does not verify against the pinned keys" \
      "(${verify_key_fingerprints[*]}) in ${gnupg_home}: nothing was installed from it; see" \
      "https://github.com/timothymamo/home-server/blob/main/docs/guides/ansible-pull.md#8-when-a-commit-does-not-verify"
  fi
  say "the installed commit verifies against the pinned keys"

  say "installing ansible-core into ${venv} from bootstrap/requirements-host.txt (hash-pinned)"
  if [ ! -x "${venv}/bin/python" ]; then
    python3 -m venv "${venv}"
  fi
  "${venv}/bin/pip" install --quiet --disable-pip-version-check --no-input \
    --require-hashes --only-binary :all: -r "${checkout}/bootstrap/requirements-host.txt"

  say "installing the collections of requirements.yml into ${collections}"
  install -d -o root -g root -m 0755 "${collections}"
  LC_ALL=C.UTF-8 "${venv}/bin/ansible-galaxy" collection install -r "${checkout}/requirements.yml" -p "${collections}"
  # The stamp the pull role compares requirements.yml with on every run (#62 item 2): the SHA-256 of the file
  # just installed from, so the first ansible-pull run does not install the same collections again.
  local requirements_sum
  requirements_sum="$(sha256sum "${checkout}/requirements.yml")"
  printf '%s\n' "${requirements_sum%% *}" > "${requirements_stamp}.tmp"
  chown root:root "${requirements_stamp}.tmp"
  chmod 0644 "${requirements_stamp}.tmp"
  mv -f "${requirements_stamp}.tmp" "${requirements_stamp}"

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
  local public
  if [ "${new_identity}" -eq 1 ]; then
    say "the host's new age identity is in ${age_key}; its public key:"
    public="$(print_new_public_key)" ||
      die "cannot find the public key in ${age_key}'s comment; it is printed above (Public key: ...)"
  else
    # A rerun (a first step that stopped part way, or a reinstall with the maintainer's copy): the key is kept,
    # and its public key and the next step are repeated, since the first run's output may be gone.
    say "the host's age identity in ${age_key} is kept; its public key:"
    public="$(print_public_key)" ||
      die "cannot derive the public key from ${age_key} (age-keygen -y): check it holds the host's age" \
        "identity (a copy restored on a reinstall may be damaged); the key is left as it is"
  fi
  printf '%s\n' "${public}"
  # One next step, by whether the checkout's .sops.yaml already lists this public key (issue #158).
  if public_key_registered "${public}"; then
    say "next: this public key is a recipient in the checkout's .sops.yaml already, so the host can decrypt" \
      "its values (keep the copy of the identity in your 1Password; docs/guides/bootstrap-a-host.md). Run:" \
      "bash $0 --pull, or at a cut-over or a reinstall that restores the services' data: bash $0 --pull --host-only"
  else
    say "next: this public key is not a recipient in the checkout's .sops.yaml (docs/guides/bootstrap-a-host.md," \
      "\"Back up and register a new age identity\"): store a copy of the identity in your 1Password," \
      "streamed over ssh, and check the copy; then register the public key in .sops.yaml, re-encrypt and" \
      "merge; then run this first step again (bash $0), which names the next step"
  fi
}

# Succeeds when the checked-out repository's .sops.yaml lists the public key $1 (an age1 recipient, checked by
# the caller's print function and again here): a read-only, whole-key search of the file's lines with every
# comment cut off, whole-line or trailing (a # at a line's start or after whitespace, to the line's end; an age
# recipient holds no #), so a key named only in a comment is not registered. The key counts only as a token of
# its own: at a line's start or after whitespace or a comma, and at the line's end or before whitespace or a
# comma, so a key glued to another token (by #, -, : or anything else) is not registered. Nothing is evaluated
# or sourced, and nothing is written. A missing or unreadable file counts as not registered.
public_key_registered() {
  local sops_file="${checkout}/.sops.yaml"
  # The key goes into the pattern below, so only an age recipient (letters and digits) gets that far.
  [[ "$1" =~ ^age1[0-9a-z]+$ ]] || return 1
  [ -f "${sops_file}" ] && [ -r "${sops_file}" ] || return 1
  # A process substitution, not a pipe: only the search's status counts (with pipefail, grep -q stopping early
  # would fail the pipe on the reader's SIGPIPE).
  LC_ALL=C grep -q -E -e "(^|[[:space:],])${1}([[:space:],]|\$)" \
    < <(LC_ALL=C sed -E 's/(^|[[:space:]])#.*$//' "${sops_file}" 2>/dev/null)
}

# Prints the public key of the identity this run generated, from the comment line age-keygen just wrote above
# the key: the key line is never printed or read into the shell. Fails when there is no such line.
print_new_public_key() {
  LC_ALL=C grep -a -m 1 -E '^# public key: age1[0-9a-z]+$' "${age_key}" | cut -d' ' -f4
}

# Prints the public key of an identity that was there before this run, derived by age-keygen -y: a copy
# restored on a reinstall may lack the comment line, and a key cut short is caught here. The key is never
# printed or read into the shell, only age-keygen reads it. Fails when age-keygen does, or prints anything but
# one age recipient.
print_public_key() {
  local public
  public="$(age-keygen -y "${age_key}" </dev/null)" || return 1
  [[ "${public}" =~ ^age1[0-9a-z]+$ ]] || return 1
  printf '%s\n' "${public}"
}

# The second step: the first ansible-pull run, as a transient unit with the pull services' properties.
first_pull() {
  # The folder first, as in the first step: pull.env is in it.
  check_age_key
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
  # The run decrypts with the host's identity: it must be there, as the first step checks it.
  if [ ! -e "${age_key}" ] && [ ! -L "${age_key}" ]; then
    die "no age identity at ${age_key}: run the first step (bash $0), which generates it, and register its" \
      "public key in .sops.yaml first (docs/guides/bootstrap-a-host.md," \
      "\"Back up and register a new age identity\")"
  fi
  check_age_key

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
  # not the commit the first step installed (the bootstrap guide, "Run the first ansible-pull").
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
    -p "Environment=GNUPGHOME=${gnupg_home}" \
    -p Environment=LC_ALL=C.UTF-8 \
    -p WorkingDirectory=/ \
    /usr/bin/flock /run/home-server/pull.lock /opt/home-server/venv/bin/ansible-pull \
    --url '${HOME_SERVER_REPO}' --checkout '${HOME_SERVER_REF}' --full --verify-commit \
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
