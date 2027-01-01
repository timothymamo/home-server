#!/bin/sh
# Starts the backup script named by STUB_SIGNAL_BACKUP_SCRIPT as a background child of this script, waits for
# STUB_SIGNAL_FIRST_MARKER and sends TERM to that child alone, waits for STUB_SIGNAL_SECOND_MARKER and sends TERM
# to it again, then waits for it and writes its exit status to STUB_SIGNAL_STATUS_FILE. It signals only the pid it
# started; it writes the pid to STUB_SIGNAL_PID_FILE when that is set.
set -eu

backup="${STUB_SIGNAL_BACKUP_SCRIPT:?}"
first_marker="${STUB_SIGNAL_FIRST_MARKER:?}"
second_marker="${STUB_SIGNAL_SECOND_MARKER:?}"
status_file="${STUB_SIGNAL_STATUS_FILE:?}"
pid_file="${STUB_SIGNAL_PID_FILE:-}"

wait_for_marker() {
  marker=$1
  waited=0
  while [ ! -e "${marker}" ]; do
    if [ "${waited}" -ge 600 ]; then
      echo "signal-cleanup-driver: timed out waiting for ${marker}" >&2
      exit 1
    fi
    sleep 0.05
    waited=$((waited + 1))
  done
}

"${backup}" &
pid=$!
if [ -n "${pid_file}" ]; then
  printf '%s\n' "${pid}" > "${pid_file}"
fi
wait_for_marker "${first_marker}"
kill -TERM "${pid}"
wait_for_marker "${second_marker}"
kill -TERM "${pid}"
status=0
wait "${pid}" || status=$?
printf '%s\n' "${status}" > "${status_file}"
