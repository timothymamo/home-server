#!/usr/bin/env bash
# Tests bootstrap/preseed.cfg, the Debian 13 installer answers for the host, for the two bugs of issue #135:
#
#   1. debconf stores a preseed value's continued lines joined on one line and breaks any backslash escape such
#      as \n (a real newline in the shell command starts with an unterminated quoted string). A *_command value
#      must therefore hold no backslash followed by a letter, and the shell must parse it (sh -n).
#   2. partman-auto-lvm only matches a real block device, so partman/early_command must resolve the configured
#      partman-auto/disk symlink (e.g. /dev/disk/by-id/...), refuse it unless it is a whole disk other than the
#      installer's own medium, and set partman-auto/disk and grub-installer/bootdev to the resolved device.
#      It must also fail closed when the installer's medium cannot be found in /proc/mounts or comes from a
#      loop device (hd-media), and report a failed debconf-set.
#
# The test parses bootstrap/preseed.cfg itself: a `d-i <question> string <value>` whose value ends in a
# trailing backslash continues on the next line, joined by dropping the backslash and the newline. Every
# *_command value is checked as joined from the file.
#
# Nothing in bootstrap/preseed.cfg is a test hook. Instead the test rewrites the joined command in memory:
#   - preseed/late_command: `/target` becomes a scratch target folder; the single-quoted `sha='...'` and
#     `key='...'` assignments are substituted with a 40-hex fake SHA and a fake ssh-ed25519 key (never a real
#     key). debconf-get, in-target and curl are stub scripts in a scratch folder put first on PATH.
#   - partman/early_command: `/proc/mounts` becomes a scratch mounts file, `/dev/disk/by-id` a scratch folder of
#     symlinks, `/sys/block` a scratch folder of whole-disk names, and `[ -b ` becomes a call to the test's
#     `is_block ` shell function, which returns true for the paths listed in a scratch block-device file
#     (mknod needs root, unavailable to the test). The partman-medium-loop-by-symlink case also rewrites
#     `/dev/loop` in the joined command to `<scratch>/loop`, so a scratch symlink can resolve to a path matching
#     the command's /dev/loop* check; the literal /dev/loop0 case is left unrewritten. The coder must write the
#     block-device check as `[ -b "$dev" ]` (an enclosing `!` is fine); `test -b` is not rewritten. The
#     whole-disk check must be exactly `[ -d "/sys/block/${dev##*/}" ]`: the test creates
#     `<scratch>/sys-block/<whole-disk-name>` folders
#     for the whole disks of each case, never for partitions. The scratch folder path can contain digits, so
#     derive the parent disk of a /cdrom source by stripping only its trailing partition digits (e.g.
#     `${source%[0-9]*}` or `sed 's/[0-9]*$//'`). The command must refuse when /proc/mounts has no /cdrom entry
#     or its source is a loop device, before setting either question.
#   - preseed/late_command: the in-target stub logs each call as `in-target: ...` and marks the curl call with
#     PRESEED_IN_TARGET=1; curl refuses to run unless it sees that mark, logs its arguments as `curl: ...`,
#     and fails unless a short flag cluster holds -f. The success case asserts the download went through
#     in-target and the logged curl flags hold -f and -L.
#
# Stable message substrings the coder must use (asserted below):
#   partman/early_command writes its error to stderr or logger, starting with `home-server preseed:` and holding:
#     - `does not resolve to a block device`  when the path is missing or resolves to a non-block-device file
#     - `is not a whole disk`                  when the resolved device has no /sys/block/<name> entry
#     - `cannot find the installer's medium`   when /proc/mounts has no /cdrom entry or its source is /dev/loop*
#     - `is the installer's own medium`       when it resolves to the /cdrom source device or its parent disk
#   preseed/late_command keeps its fail messages exactly:
#     - `could not write the sshd drop-in`
#     - `passwd/username is empty`
#     - `sha is not filled in`
#     - `sha must be the full 40-character commit SHA`
#     - `key is not filled in`
#     - `the password hash is not filled in`
#     - `could not download bootstrap.sh for that commit`
#
# Usage: .github/scripts/tests/preseed-test.sh
# Prints one line per case (PASS <name> or FAIL <name>: <why>) and exits non-zero when any case fails. No
# network.
set -euo pipefail
export LC_ALL=C

test_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "${test_dir}/../../.." && pwd)"
preseed="${repo_root}/bootstrap/preseed.cfg"
work="$(mktemp -d)"
# Remove the scratch folder however the script ends; a signal exits through the EXIT trap too.
trap 'rm -rf -- "${work}"' EXIT
trap 'exit 129' HUP; trap 'exit 130' INT; trap 'exit 143' TERM

passed=0
failed=0

record() {
  local name="$1" ok="$2" detail="${3-}"
  detail="${detail//$'\n'/ | }"
  if [ "${ok}" = 1 ]; then
    printf 'PASS %s\n' "${name}"
    passed=$((passed + 1))
  else
    printf 'FAIL %s%s\n' "${name}" "${detail:+: ${detail}}"
    failed=$((failed + 1))
  fi
}

if [ ! -f "${preseed}" ]; then
  record preseed-file-exists 0 "missing ${preseed}"
  printf 'preseed-test: %d passed, %d failed\n' "${passed}" "${failed}"
  exit 1
fi

if busybox_path="$(command -v busybox 2>/dev/null)"; then
  shell_cmd=("${busybox_path}" sh)
  shell_label="busybox sh"
else
  shell_cmd=(sh)
  shell_label="fallback sh"
  printf 'NOTE preseed-test: busybox is not on PATH; the *_command checks run under the fallback sh\n'
fi

cmd_names=()
cmd_values=()
late_cmd=""
early_cmd=""
late_found=0
early_found=0

parse_preseed() {
  local file="$1"
  local line accum="" have_accum=0 q v
  while IFS= read -r line || [ -n "${line}" ]; do
    line="${line%$'\r'}"
    if [ "${have_accum}" = 1 ]; then
      accum="${accum}${line}"
    else
      accum="${line}"
      have_accum=1
    fi
    if [[ "${accum}" == *\\ ]]; then
      accum="${accum%\\}"
      continue
    fi
    if [[ "${accum}" =~ ^d-i[[:space:]]+([^[:space:]]+)[[:space:]]+string(.*)$ ]]; then
      q="${BASH_REMATCH[1]}"
      v="${BASH_REMATCH[2]}"
      v="${v# }"
      if [[ "${q}" == *_command ]]; then
        cmd_names+=("${q}")
        cmd_values+=("${v}")
        if [ "${q}" = "preseed/late_command" ]; then
          late_cmd="${v}"
          late_found=1
        fi
        if [ "${q}" = "partman/early_command" ]; then
          early_cmd="${v}"
          early_found=1
        fi
      fi
    fi
    accum=""
    have_accum=0
  done < "${file}"
}

parse_preseed "${preseed}"

# --- A. Every *_command value, as debconf stores it ---
if [ "${#cmd_names[@]}" -eq 0 ]; then
  record preseed-has-command 0 "no d-i <question> string *_command found in ${preseed}"
fi

sh_out=""
for i in "${!cmd_names[@]}"; do
  q="${cmd_names[$i]}"
  v="${cmd_values[$i]}"
  safe_name="${q//\//-}"
  if [[ "${v}" =~ \\[[:alpha:]] ]]; then
    record "${safe_name}-no-backslash-letter" 0 "value holds the backslash escape ${BASH_REMATCH[0]}"
  else
    record "${safe_name}-no-backslash-letter" 1
  fi
  syntax_name="${safe_name}-sh-syntax (${shell_label})"
  if sh_out="$(printf '%s\n' "${v}" | "${shell_cmd[@]}" -n 2>&1)"; then
    record "${syntax_name}" 1
  else
    record "${syntax_name}" 0 "${sh_out}"
  fi
done

if [ "${early_found}" = 1 ]; then
  record partman-early-command-present 1
else
  record partman-early-command-present 0 "no d-i partman/early_command string in bootstrap/preseed.cfg"
fi

# --- Stubs and helpers ---
write_debconf_get() {
  local dir="$1"
  mkdir -p "${dir}"
  cat > "${dir}/debconf-get" <<'STUB'
#!/bin/sh
q=""
for a in "$@"; do q="$a"; done
case "${q}" in
  passwd/username) printf '%s\n' "${DEBCONF_USERNAME-}" ;;
  partman-auto/disk) printf '%s\n' "${DEBCONF_PARTMAN_DISK-}" ;;
  grub-installer/bootdev) printf '%s\n' "${DEBCONF_BOOTDEV-}" ;;
esac
exit 0
STUB
  chmod 0755 "${dir}/debconf-get"
}

write_late_stubs() {
  local dir="$1"
  write_debconf_get "${dir}"
  cat > "${dir}/curl" <<'STUB'
#!/bin/sh
if [ "${PRESEED_IN_TARGET-}" != 1 ]; then
  printf '%s\n' 'curl: refused: not called through in-target' >&2
  exit 97
fi
printf 'curl: %s\n' "$*" >> "${IN_TARGET_LOG}"
has_f=0
out=""
want_out=0
for a in "$@"; do
  if [ "${want_out}" = 1 ]; then
    out="${a}"
    want_out=0
    continue
  fi
  case "${a}" in
    --) break ;;
    --*) ;;
    -*)
      case "${a}" in *f*) has_f=1 ;; esac
      case "${a}" in -o | *o) want_out=1 ;; esac
      ;;
  esac
done
if [ "${has_f}" != 1 ]; then
  printf '%s\n' 'curl: missing -f' >&2
  exit 98
fi
if [ "${FAIL_DOWNLOAD-}" = 1 ]; then
  printf '%s\n' 'curl: simulated download failure' >&2
  exit 22
fi
if [ -z "${out}" ]; then
  printf '%s\n' 'curl: no -o output path' >&2
  exit 2
fi
mkdir -p "$(dirname "${TARGET_ROOT}${out}")"
printf '%s\n' '#!/bin/sh' '# fake bootstrap for preseed test' > "${TARGET_ROOT}${out}"
exit 0
STUB
  chmod 0755 "${dir}/curl"
  cat > "${dir}/in-target" <<'STUB'
#!/bin/sh
printf 'in-target: %s\n' "$*" >> "${IN_TARGET_LOG}"
cmd="${1-}"
if [ "$#" -gt 0 ]; then
  shift
fi
case "${cmd}" in
  install)
    for a in "$@"; do
      case "${a}" in
        /*) mkdir -p "${TARGET_ROOT}${a}" ;;
      esac
    done
    ;;
  curl)
    PRESEED_IN_TARGET=1 "${0%/*}/curl" "$@"
    exit $?
    ;;
  chown | chmod)
    ;;
  *)
    printf 'in-target: unexpected command: %s %s\n' "${cmd}" "$*" >&2
    exit 1
    ;;
esac
exit 0
STUB
  chmod 0755 "${dir}/in-target"
}

write_early_stubs() {
  local dir="$1"
  write_debconf_get "${dir}"
  cat > "${dir}/debconf-set" <<'STUB'
#!/bin/sh
q="${1-}"
if [ "$#" -gt 0 ]; then
  shift
fi
v=""
for a in "$@"; do v="${a}"; done
if [ -n "${DEBCONF_SET_FAIL_ON-}" ] && [ "${q}" = "${DEBCONF_SET_FAIL_ON}" ]; then
  printf 'debconf-set: simulated failure for %s\n' "${q}" >&2
  exit 1
fi
printf '%s %s\n' "${q}" "${v}" >> "${DEBCONF_SET_LOG}"
exit 0
STUB
  chmod 0755 "${dir}/debconf-set"
  cat > "${dir}/logger" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "${LOGGER_LOG}"
exit 0
STUB
  chmod 0755 "${dir}/logger"
}

cat > "${work}/preseed-is-block.sh" <<'SH'
is_block() {
  while IFS= read -r dev; do
    [ -n "${dev}" ] || continue
    if [ "${dev}" = "${1-}" ]; then
      return 0
    fi
  done < "${BLOCK_LIST}"
  return 1
}
SH

set_assignment() {
  local value="$1" var="$2" newval="$3"
  local pattern="${var}='[^']*'"
  local old
  if [[ "${value}" =~ ${pattern} ]]; then
    old="${BASH_REMATCH[0]}"
    value="${value%%"${old}"*}${var}='${newval}'${value#*"${old}"}"
  fi
  printf '%s' "${value}"
}

dropin_problem() {
  local file="$1" with_admin="$2"
  local expected="${file}.expected" mode content
  if [ ! -f "${file}" ]; then
    printf '%s' "the sshd drop-in was not written at ${file}"
    return 0
  fi
  if [ "${with_admin}" = 1 ]; then
    printf '%s\n' \
      'PermitRootLogin no' \
      'PasswordAuthentication no' \
      'KbdInteractiveAuthentication no' \
      'AllowUsers admin' > "${expected}"
  else
    printf '%s\n' \
      'PermitRootLogin no' \
      'PasswordAuthentication no' \
      'KbdInteractiveAuthentication no' > "${expected}"
  fi
  if ! cmp -s "${expected}" "${file}"; then
    content="$(tr '\n' '|' < "${file}")"
    printf '%s' "the sshd drop-in holds '${content}', expected the refused-login lines"
    if [ "${with_admin}" = 1 ]; then
      printf '%s' ' and AllowUsers admin'
    fi
    return 0
  fi
  mode="$(stat -c '%a' "${file}")"
  if [ "${mode}" != 644 ]; then
    printf '%s' "the sshd drop-in mode is ${mode}, expected 644"
  fi
  return 0
}

# --- B. The late command against a scratch target ---
late_case=""
new_late_case() {
  local name="$1"
  late_case="${work}/${name}"
  mkdir -p "${late_case}/stubs" \
    "${late_case}/target/etc/ssh/sshd_config.d" \
    "${late_case}/target/home" \
    "${late_case}/target/root"
  printf '%s\n' \
    'root:!*:20000:0:99999:7:::' \
    "admin:\$y\$j9T\$fixture\$notarealhash:20000:0:99999:7:::" \
    > "${late_case}/target/etc/shadow"
  : > "${late_case}/in-target.log"
  write_late_stubs "${late_case}/stubs"
}

late_rc=0
run_late() {
  local case_dir="$1" value="$2" username="$3" fail_download="$4"
  local modified="${value//\/target/${case_dir}/target}"
  late_rc=0
  if PATH="${case_dir}/stubs:${PATH}" \
    TARGET_ROOT="${case_dir}/target" \
    IN_TARGET_LOG="${case_dir}/in-target.log" \
    DEBCONF_USERNAME="${username}" \
    FAIL_DOWNLOAD="${fail_download}" \
    "${shell_cmd[@]}" -c "${modified}" \
    > "${case_dir}/stdout" 2> "${case_dir}/stderr"; then
    late_rc=0
  else
    late_rc=$?
  fi
}

record_late_failure() {
  local name="$1" rc="$2" case_dir="$3" expected_msg="$4" dropin_want="$5"
  local problems="" stderr_text="" dp=""
  stderr_text="$(cat "${case_dir}/stderr" 2>/dev/null || true)"
  if [ "${rc}" -eq 0 ]; then
    problems="${problems} expected a non-zero exit, got 0"
  fi
  case "${stderr_text}" in
    *"${expected_msg}"*) ;;
    *) problems="${problems} stderr does not hold '${expected_msg}': ${stderr_text}" ;;
  esac
  case "${dropin_want}" in
    four) dp="$(dropin_problem "${case_dir}/target/etc/ssh/sshd_config.d/10-home-server.conf" 1)" ;;
    three) dp="$(dropin_problem "${case_dir}/target/etc/ssh/sshd_config.d/10-home-server.conf" 0)" ;;
    none) ;;
  esac
  if [ -n "${dp}" ]; then
    problems="${problems} ${dp}"
  fi
  if [ -z "${problems}" ]; then
    record "${name}" 1
  else
    record "${name}" 0 "${problems# }"
  fi
}

LATE_SHA='0123456789abcdef0123456789abcdef01234567'
LATE_SHA_SHORT='0123456789abcdef0123456789abcdef0123456'
LATE_KEY='ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFakeKeyForTestsOnly'
LATE_URL_PREFIX='https://raw.githubusercontent.com/timothymamo/home-server'

late_case_names=(
  late-command-success
  late-command-dropin-not-writable
  late-command-empty-username
  late-command-sha-placeholder
  late-command-sha-too-short
  late-command-key-placeholder
  late-command-password-placeholder
  late-command-download-fails
)

if [ "${late_found}" != 1 ]; then
  for late_case_name in "${late_case_names[@]}"; do
    record "${late_case_name}" 0 "no preseed/late_command in bootstrap/preseed.cfg"
  done
else
  # Success: full drop-in, key with one line, curl URL, bootstrap.sh in the scratch target.
  new_late_case late-command-success
  value="$(set_assignment "${late_cmd}" sha "${LATE_SHA}")"
  value="$(set_assignment "${value}" key "${LATE_KEY}")"
  run_late "${late_case}" "${value}" admin 0
  problems=""
  if [ "${late_rc}" -ne 0 ]; then
    problems="${problems} expected exit 0, got ${late_rc} (stderr: $(cat "${late_case}/stderr" 2>/dev/null || true))"
  fi
  dp="$(dropin_problem "${late_case}/target/etc/ssh/sshd_config.d/10-home-server.conf" 1)"
  if [ -n "${dp}" ]; then
    problems="${problems} ${dp}"
  fi
  keys="${late_case}/target/home/admin/.ssh/authorized_keys"
  if [ ! -f "${keys}" ]; then
    problems="${problems} authorized_keys was not written"
  else
    content="$(cat "${keys}")"
    if [ "${content}" != "${LATE_KEY}" ]; then
      problems="${problems} authorized_keys holds '${content}', expected the key"
    fi
    lines="$(wc -l < "${keys}")"
    lines="${lines// /}"
    if [ "${lines}" != 1 ]; then
      problems="${problems} authorized_keys has ${lines} lines, expected 1"
    fi
  fi
  expected_url="${LATE_URL_PREFIX}/${LATE_SHA}/bootstrap/bootstrap.sh"
  log_text="$(cat "${late_case}/in-target.log" 2>/dev/null || true)"
  went_through_in_target=0
  curl_logged=0
  curl_flags_ok=0
  while IFS= read -r log_line; do
    case "${log_line}" in
      "in-target: curl "*"${expected_url}"*)
        went_through_in_target=1
        ;;
      "curl: "*)
        curl_logged=1
        read -r -a curl_args <<< "${log_line#curl: }"
        has_f=0
        has_L=0
        for curl_arg in "${curl_args[@]}"; do
          case "${curl_arg}" in
            --*) ;;
            -*)
              case "${curl_arg}" in *f*) has_f=1 ;; esac
              case "${curl_arg}" in *L*) has_L=1 ;; esac
              ;;
          esac
        done
        if [ "${has_f}" = 1 ] && [ "${has_L}" = 1 ]; then
          curl_flags_ok=1
        fi
        ;;
    esac
  done <<< "${log_text}"
  if [ "${went_through_in_target}" != 1 ]; then
    problems="${problems} the download did not go through in-target (log: ${log_text})"
  fi
  if [ "${curl_logged}" != 1 ]; then
    problems="${problems} curl was not called (log: ${log_text})"
  elif [ "${curl_flags_ok}" != 1 ]; then
    problems="${problems} curl arguments do not hold both -f and -L (log: ${log_text})"
  fi
  if [ ! -f "${late_case}/target/root/bootstrap.sh" ]; then
    problems="${problems} /root/bootstrap.sh was not written in the scratch target"
  fi
  if [ -z "${problems}" ]; then
    record late-command-success 1
  else
    record late-command-success 0 "${problems# }"
  fi

  # Drop-in not writable: a directory stands where the drop-in file goes.
  new_late_case late-command-dropin-not-writable
  mkdir -p "${late_case}/target/etc/ssh/sshd_config.d/10-home-server.conf"
  value="$(set_assignment "${late_cmd}" sha "${LATE_SHA}")"
  value="$(set_assignment "${value}" key "${LATE_KEY}")"
  run_late "${late_case}" "${value}" admin 0
  record_late_failure late-command-dropin-not-writable "${late_rc}" "${late_case}" \
    'could not write the sshd drop-in' none

  # Empty passwd/username: the drop-in has its first three lines only.
  new_late_case late-command-empty-username
  value="$(set_assignment "${late_cmd}" sha "${LATE_SHA}")"
  value="$(set_assignment "${value}" key "${LATE_KEY}")"
  run_late "${late_case}" "${value}" '' 0
  record_late_failure late-command-empty-username "${late_rc}" "${late_case}" \
    'passwd/username is empty' three

  # SHA left as the committed placeholder.
  new_late_case late-command-sha-placeholder
  value="$(set_assignment "${late_cmd}" key "${LATE_KEY}")"
  run_late "${late_case}" "${value}" admin 0
  record_late_failure late-command-sha-placeholder "${late_rc}" "${late_case}" \
    'sha is not filled in' four

  # SHA with 39 hex characters.
  new_late_case late-command-sha-too-short
  value="$(set_assignment "${late_cmd}" sha "${LATE_SHA_SHORT}")"
  value="$(set_assignment "${value}" key "${LATE_KEY}")"
  run_late "${late_case}" "${value}" admin 0
  record_late_failure late-command-sha-too-short "${late_rc}" "${late_case}" \
    'sha must be the full 40-character commit SHA' four

  # Key left as the committed placeholder.
  new_late_case late-command-key-placeholder
  value="$(set_assignment "${late_cmd}" sha "${LATE_SHA}")"
  run_late "${late_case}" "${value}" admin 0
  record_late_failure late-command-key-placeholder "${late_rc}" "${late_case}" \
    'key is not filled in' four

  # Password hash left as CHANGEME.
  new_late_case late-command-password-placeholder
  printf '%s\n' \
    'root:!*:20000:0:99999:7:::' \
    'admin:CHANGEME-PASSWORD-HASH:20000:0:99999:7:::' \
    > "${late_case}/target/etc/shadow"
  value="$(set_assignment "${late_cmd}" sha "${LATE_SHA}")"
  value="$(set_assignment "${value}" key "${LATE_KEY}")"
  run_late "${late_case}" "${value}" admin 0
  record_late_failure late-command-password-placeholder "${late_rc}" "${late_case}" \
    'the password hash is not filled in' four

  # Download fails inside the target.
  new_late_case late-command-download-fails
  value="$(set_assignment "${late_cmd}" sha "${LATE_SHA}")"
  value="$(set_assignment "${value}" key "${LATE_KEY}")"
  run_late "${late_case}" "${value}" admin 1
  record_late_failure late-command-download-fails "${late_rc}" "${late_case}" \
    'could not download bootstrap.sh for that commit' four
fi

# --- C. The partman early command against a scratch folder of symlinks ---
early_case=""
new_early_case() {
  local name="$1"
  early_case="${work}/${name}"
  mkdir -p "${early_case}/stubs" "${early_case}/by-id" "${early_case}/sys-block"
  : > "${early_case}/proc-mounts"
  : > "${early_case}/debconf-set.log"
  : > "${early_case}/logger.log"
  : > "${early_case}/block-devices"
  write_early_stubs "${early_case}/stubs"
}

setup_early_good() {
  local case_dir="$1"
  : > "${case_dir}/nvme0n1"
  : > "${case_dir}/sr0"
  mkdir -p "${case_dir}/sys-block/nvme0n1" "${case_dir}/sys-block/sr0"
  ln -s "${case_dir}/nvme0n1" "${case_dir}/by-id/install-disk"
  printf '%s\n' "${case_dir}/nvme0n1" "${case_dir}/sr0" > "${case_dir}/block-devices"
  printf '%s\n' "${case_dir}/sr0 /cdrom iso9660 ro 0 0" > "${case_dir}/proc-mounts"
}

early_rc=0
run_early() {
  local case_dir="$1" disk_value="$2" fail_on="${3-}" rewrite_loop="${4-}"
  local modified="${early_cmd}"
  modified="${modified//\/sys\/block/${case_dir}/sys-block}"
  modified="${modified//\/proc\/mounts/${case_dir}/proc-mounts}"
  modified="${modified//\/dev\/disk\/by-id/${case_dir}/by-id}"
  if [ "${rewrite_loop}" = 1 ]; then
    modified="${modified//\/dev\/loop/${case_dir}/loop}"
  fi
  modified="${modified//\[ -b /is_block }"
  early_rc=0
  if PATH="${case_dir}/stubs:${PATH}" \
    DEBCONF_PARTMAN_DISK="${disk_value}" \
    DEBCONF_BOOTDEV="${disk_value}" \
    DEBCONF_SET_FAIL_ON="${fail_on}" \
    DEBCONF_SET_LOG="${case_dir}/debconf-set.log" \
    LOGGER_LOG="${case_dir}/logger.log" \
    BLOCK_LIST="${case_dir}/block-devices" \
    "${shell_cmd[@]}" -c ". '${work}/preseed-is-block.sh'; ${modified}" \
    > "${case_dir}/stdout" 2> "${case_dir}/stderr"; then
    early_rc=0
  else
    early_rc=$?
  fi
}

record_early_failure() {
  local name="$1" rc="$2" case_dir="$3" expected_msg="$4"
  local allowed_partman_set="${5-}"
  local problems="" err_text="" log_text="" combined="" set_log=""
  err_text="$(cat "${case_dir}/stderr" 2>/dev/null || true)"
  log_text="$(cat "${case_dir}/logger.log" 2>/dev/null || true)"
  set_log="$(cat "${case_dir}/debconf-set.log" 2>/dev/null || true)"
  combined="${err_text}
${log_text}"
  if [ "${rc}" -eq 0 ]; then
    problems="${problems} expected a non-zero exit, got 0"
  fi
  case "${combined}" in
    *'home-server preseed:'*) ;;
    *) problems="${problems} error has no 'home-server preseed:' prefix: ${combined}" ;;
  esac
  if [ -n "${expected_msg}" ]; then
    case "${combined}" in
      *"${expected_msg}"*) ;;
      *) problems="${problems} error does not hold '${expected_msg}': ${combined}" ;;
    esac
  fi
  if [ -n "${allowed_partman_set}" ]; then
    if grep -Fq -- 'partman-auto/disk' "${case_dir}/debconf-set.log" 2>/dev/null &&
      ! grep -Fqx -- "partman-auto/disk ${allowed_partman_set}" "${case_dir}/debconf-set.log" 2>/dev/null; then
      problems="${problems} partman-auto/disk was set unexpectedly: ${set_log}"
    fi
  elif grep -Fq -- 'partman-auto/disk' "${case_dir}/debconf-set.log" 2>/dev/null; then
    problems="${problems} partman-auto/disk was set: ${set_log}"
  fi
  if grep -Fq -- 'grub-installer/bootdev' "${case_dir}/debconf-set.log" 2>/dev/null; then
    problems="${problems} grub-installer/bootdev was set: ${set_log}"
  fi
  if [ -z "${problems}" ]; then
    record "${name}" 1
  else
    record "${name}" 0 "${problems# }"
  fi
}

early_case_names=(
  partman-by-id-resolved
  partman-partition-not-whole-disk
  partman-missing-path
  partman-regular-file
  partman-installer-medium
  partman-medium-partition-of-whole-disk
  partman-medium-by-id-partition
  partman-medium-whole-disk
  partman-medium-nvme-partition
  partman-medium-mmcblk-partition
  partman-medium-missing
  partman-medium-loop
  partman-medium-loop-by-symlink
  partman-debconf-set-disk-fails
  partman-debconf-set-bootdev-fails
)

if [ "${early_found}" != 1 ]; then
  for early_case_name in "${early_case_names[@]}"; do
    record "${early_case_name}" 0 "no partman/early_command in bootstrap/preseed.cfg"
  done
else
  # Success: by-id symlink resolves to a whole-disk scratch block device that is not the medium.
  new_early_case partman-by-id-resolved
  setup_early_good "${early_case}"
  run_early "${early_case}" "${early_case}/by-id/install-disk"
  problems=""
  if [ "${early_rc}" -ne 0 ]; then
    problems="${problems} expected exit 0, got ${early_rc} (stderr: $(cat "${early_case}/stderr" 2>/dev/null || true))"
  fi
  expected_disk="${early_case}/nvme0n1"
  if ! grep -Fqx -- "partman-auto/disk ${expected_disk}" "${early_case}/debconf-set.log"; then
    problems="${problems} did not set partman-auto/disk ${expected_disk} (log: $(tr '\n' '|' < "${early_case}/debconf-set.log"))"
  fi
  if ! grep -Fqx -- "grub-installer/bootdev ${expected_disk}" "${early_case}/debconf-set.log"; then
    problems="${problems} did not set grub-installer/bootdev ${expected_disk} (log: $(tr '\n' '|' < "${early_case}/debconf-set.log"))"
  fi
  if [ -z "${problems}" ]; then
    record partman-by-id-resolved 1
  else
    record partman-by-id-resolved 0 "${problems# }"
  fi

  # By-id link resolves to a partition: a block device, but no /sys/block folder, so not a whole disk.
  new_early_case partman-partition-not-whole-disk
  setup_early_good "${early_case}"
  : > "${early_case}/nvme0n1p2"
  printf '%s\n' "${early_case}/nvme0n1p2" >> "${early_case}/block-devices"
  ln -s "${early_case}/nvme0n1p2" "${early_case}/by-id/partition-disk"
  run_early "${early_case}" "${early_case}/by-id/partition-disk"
  record_early_failure partman-partition-not-whole-disk "${early_rc}" "${early_case}" \
    'is not a whole disk'

  # Missing path.
  new_early_case partman-missing-path
  run_early "${early_case}" "${early_case}/by-id/missing"
  record_early_failure partman-missing-path "${early_rc}" "${early_case}" \
    'does not resolve to a block device'

  # Path resolving to a regular file, not a block device.
  new_early_case partman-regular-file
  : > "${early_case}/plain"
  ln -s "${early_case}/plain" "${early_case}/by-id/regular-disk"
  run_early "${early_case}" "${early_case}/by-id/regular-disk"
  record_early_failure partman-regular-file "${early_rc}" "${early_case}" \
    'does not resolve to a block device'

  # Path resolving to the disk holding the installer's own medium.
  new_early_case partman-installer-medium
  : > "${early_case}/sdb"
  : > "${early_case}/sdb1"
  mkdir -p "${early_case}/sys-block/sdb"
  printf '%s\n' "${early_case}/sdb" "${early_case}/sdb1" > "${early_case}/block-devices"
  ln -s "${early_case}/sdb" "${early_case}/by-id/medium-disk"
  printf '%s\n' "${early_case}/sdb1 /cdrom iso9660 ro 0 0" > "${early_case}/proc-mounts"
  run_early "${early_case}" "${early_case}/by-id/medium-disk"
  record_early_failure partman-installer-medium "${early_rc}" "${early_case}" \
    "is the installer's own medium"

  # /cdrom on the whole disk, by-id pointing at a partition of that same disk: refused either way.
  new_early_case partman-medium-partition-of-whole-disk
  : > "${early_case}/sdb"
  : > "${early_case}/sdb1"
  mkdir -p "${early_case}/sys-block/sdb"
  printf '%s\n' "${early_case}/sdb" "${early_case}/sdb1" > "${early_case}/block-devices"
  ln -s "${early_case}/sdb1" "${early_case}/by-id/sdb1"
  printf '%s\n' "${early_case}/sdb /cdrom iso9660 ro 0 0" > "${early_case}/proc-mounts"
  run_early "${early_case}" "${early_case}/by-id/sdb1"
  record_early_failure partman-medium-partition-of-whole-disk "${early_rc}" "${early_case}" \
    'is not a whole disk'

  # /cdrom source is a by-id symlink to a partition of the whole disk chosen as the install disk.
  new_early_case partman-medium-by-id-partition
  : > "${early_case}/sdb"
  : > "${early_case}/sdb1"
  mkdir -p "${early_case}/sys-block/sdb"
  printf '%s\n' "${early_case}/sdb" "${early_case}/sdb1" > "${early_case}/block-devices"
  ln -s "${early_case}/sdb" "${early_case}/by-id/medium-disk"
  ln -s "${early_case}/sdb1" "${early_case}/by-id/medium-part1"
  printf '%s\n' "${early_case}/by-id/medium-part1 /cdrom iso9660 ro 0 0" > "${early_case}/proc-mounts"
  run_early "${early_case}" "${early_case}/by-id/medium-disk"
  record_early_failure partman-medium-by-id-partition "${early_rc}" "${early_case}" \
    "is the installer's own medium"

  # /cdrom source is the whole disk chosen as the install disk.
  new_early_case partman-medium-whole-disk
  : > "${early_case}/sdb"
  mkdir -p "${early_case}/sys-block/sdb"
  printf '%s\n' "${early_case}/sdb" > "${early_case}/block-devices"
  ln -s "${early_case}/sdb" "${early_case}/by-id/medium-whole-disk"
  printf '%s\n' "${early_case}/sdb /cdrom iso9660 ro 0 0" > "${early_case}/proc-mounts"
  run_early "${early_case}" "${early_case}/by-id/medium-whole-disk"
  record_early_failure partman-medium-whole-disk "${early_rc}" "${early_case}" \
    "is the installer's own medium"

  # /cdrom source is a partition of an NVMe disk whose whole disk is chosen.
  new_early_case partman-medium-nvme-partition
  : > "${early_case}/nvme1n1"
  : > "${early_case}/nvme1n1p1"
  mkdir -p "${early_case}/sys-block/nvme1n1"
  printf '%s\n' "${early_case}/nvme1n1" "${early_case}/nvme1n1p1" > "${early_case}/block-devices"
  ln -s "${early_case}/nvme1n1" "${early_case}/by-id/nvme1n1"
  printf '%s\n' "${early_case}/nvme1n1p1 /cdrom iso9660 ro 0 0" > "${early_case}/proc-mounts"
  run_early "${early_case}" "${early_case}/by-id/nvme1n1"
  record_early_failure partman-medium-nvme-partition "${early_rc}" "${early_case}" \
    "is the installer's own medium"

  # /cdrom source is a partition of an mmcblk disk whose whole disk is chosen.
  new_early_case partman-medium-mmcblk-partition
  : > "${early_case}/mmcblk0"
  : > "${early_case}/mmcblk0p1"
  mkdir -p "${early_case}/sys-block/mmcblk0"
  printf '%s\n' "${early_case}/mmcblk0" "${early_case}/mmcblk0p1" > "${early_case}/block-devices"
  ln -s "${early_case}/mmcblk0" "${early_case}/by-id/mmcblk0"
  printf '%s\n' "${early_case}/mmcblk0p1 /cdrom iso9660 ro 0 0" > "${early_case}/proc-mounts"
  run_early "${early_case}" "${early_case}/by-id/mmcblk0"
  record_early_failure partman-medium-mmcblk-partition "${early_rc}" "${early_case}" \
    "is the installer's own medium"

  # No /cdrom entry in /proc/mounts: fail closed.
  new_early_case partman-medium-missing
  setup_early_good "${early_case}"
  printf '%s\n' "${early_case}/nvme0n1 / ext4 rw 0 0" > "${early_case}/proc-mounts"
  run_early "${early_case}" "${early_case}/by-id/install-disk"
  record_early_failure partman-medium-missing "${early_rc}" "${early_case}" \
    "cannot find the installer's medium"

  # /cdrom from a loop device (hd-media): fail closed.
  new_early_case partman-medium-loop
  setup_early_good "${early_case}"
  printf '%s\n' '/dev/loop0 /cdrom iso9660 ro 0 0' > "${early_case}/proc-mounts"
  run_early "${early_case}" "${early_case}/by-id/install-disk"
  record_early_failure partman-medium-loop "${early_rc}" "${early_case}" \
    "cannot find the installer's medium"

  # /cdrom from a scratch symlink resolving to a loop device (hd-media): fail closed.
  new_early_case partman-medium-loop-by-symlink
  setup_early_good "${early_case}"
  : > "${early_case}/loop0"
  ln -s "${early_case}/loop0" "${early_case}/by-id/medium-loop"
  printf '%s\n' "${early_case}/by-id/medium-loop /cdrom iso9660 ro 0 0" > "${early_case}/proc-mounts"
  run_early "${early_case}" "${early_case}/by-id/install-disk" '' 1
  record_early_failure partman-medium-loop-by-symlink "${early_rc}" "${early_case}" \
    "cannot find the installer's medium"

  # debconf-set fails for partman-auto/disk: neither question ends up set.
  new_early_case partman-debconf-set-disk-fails
  setup_early_good "${early_case}"
  run_early "${early_case}" "${early_case}/by-id/install-disk" 'partman-auto/disk'
  record_early_failure partman-debconf-set-disk-fails "${early_rc}" "${early_case}" ''

  # debconf-set fails for grub-installer/bootdev: the first set may have succeeded, bootdev never does.
  new_early_case partman-debconf-set-bootdev-fails
  setup_early_good "${early_case}"
  run_early "${early_case}" "${early_case}/by-id/install-disk" 'grub-installer/bootdev'
  record_early_failure partman-debconf-set-bootdev-fails "${early_rc}" "${early_case}" '' \
    "${early_case}/nvme0n1"
fi

printf 'preseed-test: %d passed, %d failed\n' "${passed}" "${failed}"
[ "${failed}" -eq 0 ]
