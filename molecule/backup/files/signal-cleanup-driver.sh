#!/bin/sh
# Starts the backup script named by STUB_SIGNAL_BACKUP_SCRIPT as a background child of a wrapper subshell, waits
# for STUB_SIGNAL_FIRST_MARKER and sends TERM to the backup script's own pid alone, writes
# STUB_SIGNAL_FIRST_TERM_MARKER, waits for STUB_SIGNAL_SECOND_MARKER and sends TERM to it again, writes
# STUB_SIGNAL_SECOND_TERM_MARKER, then waits for the wrapper to write STUB_SIGNAL_STATUS_FILE (600 x 0.05 s)
# instead of polling kill -0 on a pid the shell may have reaped. On any timeout (markers, pid or the status file)
# it sends TERM to its own wrapper child pid, waits for that child and exits 1. It writes the backup script's pid
# to STUB_SIGNAL_PID_FILE when that is set and its exit status to STUB_SIGNAL_STATUS_FILE. It signals only pids
# of processes it started.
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
wrapper_pid=""

fail_timeout() {
  echo "signal-cleanup-driver: $*" >&2
  if [ -n "${wrapper_pid}" ]; then
    kill -TERM "${wrapper_pid}" 2>/dev/null || true
    wait "${wrapper_pid}" 2>/dev/null || true
  fi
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

(
  "${backup}" &
  child=$!
  printf '%s\n' "${child}" > "${backup_pid_tmp}" && mv -f -- "${backup_pid_tmp}" "${backup_pid_file}"
  status=0
  wait "${child}" || status=$?
  printf '%s\n' "${status}" > "${status_tmp}" && mv -f -- "${status_tmp}" "${status_file}"
) &
wrapper_pid=$!
wait_for_backup_pid
backup_pid="$(cat -- "${backup_pid_file}")"
wait_for_marker "${first_marker}"
kill -TERM "${backup_pid}"
: > "${first_term_marker}"
wait_for_marker "${second_marker}"
kill -TERM "${backup_pid}"
: > "${second_term_marker}"
waited=0
while [ ! -f "${status_file}" ]; do
  if [ "${waited}" -ge 600 ]; then
    fail_timeout "the backup script ${backup_pid} did not exit within 30 s"
  fi
  sleep 0.05
  waited=$((waited + 1))
done
wait "${wrapper_pid}" || true
