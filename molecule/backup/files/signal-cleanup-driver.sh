#!/bin/sh
# Starts the backup script named by STUB_SIGNAL_BACKUP_SCRIPT as a background child of its own, keeping its pid
# from $!, waits for STUB_SIGNAL_FIRST_MARKER and sends TERM to that pid alone, writes
# STUB_SIGNAL_FIRST_TERM_MARKER, waits for STUB_SIGNAL_SECOND_MARKER and sends TERM to it again, writes
# STUB_SIGNAL_SECOND_TERM_MARKER, then waits (600 x 0.05 s) for the child to exit. On any timeout (markers, the
# pid or the child's exit) it stops the child by that pid alone: TERM, a short wait (20 x 0.05 s), KILL if it is
# still alive, then wait for it, and exits 1. It writes the backup script's pid to STUB_SIGNAL_PID_FILE when that
# is set and its exit status to STUB_SIGNAL_STATUS_FILE. It signals only pids of processes it started, never by
# name and never a process group.
set -eu

backup="${STUB_SIGNAL_BACKUP_SCRIPT:?}"
first_marker="${STUB_SIGNAL_FIRST_MARKER:?}"
second_marker="${STUB_SIGNAL_SECOND_MARKER:?}"
first_term_marker="${STUB_SIGNAL_FIRST_TERM_MARKER:?}"
second_term_marker="${STUB_SIGNAL_SECOND_TERM_MARKER:?}"
status_file="${STUB_SIGNAL_STATUS_FILE:?}"
pid_file="${STUB_SIGNAL_PID_FILE:-}"
status_tmp="${status_file}.tmp"
backup_pid_file="${pid_file:-${status_file}.pid}"
backup_pid_tmp="${backup_pid_file}.tmp"
backup_pid=""

# True while the process with this pid exists and is not a zombie: the child stays a zombie until waited.
is_running() {
  [ -r "/proc/$1/stat" ] || return 1
  state="$(sed 's/^.*) //' "/proc/$1/stat" 2>/dev/null | cut -d' ' -f1)" || return 1
  case "${state}" in
    '' | Z | X) return 1 ;;
  esac
}

stop_backup() {
  if [ -z "${backup_pid}" ]; then
    return 0
  fi
  if is_running "${backup_pid}"; then
    kill -TERM "${backup_pid}" 2>/dev/null || true
    waited=0
    while is_running "${backup_pid}" && [ "${waited}" -lt 20 ]; do
      sleep 0.05
      waited=$((waited + 1))
    done
    if is_running "${backup_pid}"; then
      kill -KILL "${backup_pid}" 2>/dev/null || true
    fi
  fi
  wait "${backup_pid}" 2>/dev/null || true
  backup_pid=""
}

fail_timeout() {
  echo "signal-cleanup-driver: $*" >&2
  stop_backup
  exit 1
}

wait_for_marker() {
  marker=$1
  waited=0
  while [ ! -e "${marker}" ]; do
    if [ "${waited}" -ge 600 ]; then
      fail_timeout "timed out waiting for ${marker}"
    fi
    sleep 0.05
    waited=$((waited + 1))
  done
}

wait_for_backup_pid() {
  waited=0
  while [ ! -s "${backup_pid_file}" ]; do
    if [ "${waited}" -ge 600 ]; then
      fail_timeout "timed out waiting for the backup script pid in ${backup_pid_file}"
    fi
    sleep 0.05
    waited=$((waited + 1))
  done
}

"${backup}" &
backup_pid=$!
if ! { printf '%s\n' "${backup_pid}" > "${backup_pid_tmp}" &&
  mv -f -- "${backup_pid_tmp}" "${backup_pid_file}"; }; then
  fail_timeout "could not write the backup script pid to ${backup_pid_file}"
fi
wait_for_backup_pid
backup_pid="$(cat -- "${backup_pid_file}")"
wait_for_marker "${first_marker}"
kill -TERM "${backup_pid}" 2>/dev/null || true
: > "${first_term_marker}"
wait_for_marker "${second_marker}"
kill -TERM "${backup_pid}" 2>/dev/null || true
: > "${second_term_marker}"
waited=0
while is_running "${backup_pid}"; do
  if [ "${waited}" -ge 600 ]; then
    fail_timeout "the backup script ${backup_pid} did not exit within 30 s"
  fi
  sleep 0.05
  waited=$((waited + 1))
done
status=0
wait "${backup_pid}" || status=$?
backup_pid=""
printf '%s\n' "${status}" > "${status_tmp}" && mv -f -- "${status_tmp}" "${status_file}"
