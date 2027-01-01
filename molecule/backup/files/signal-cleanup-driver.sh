#!/bin/sh
# Starts the backup script named by STUB_SIGNAL_BACKUP_SCRIPT as a background child of this script, waits for
# STUB_SIGNAL_FIRST_MARKER and sends TERM to that child alone, writes STUB_SIGNAL_FIRST_TERM_MARKER, waits for
# STUB_SIGNAL_SECOND_MARKER and sends TERM to it again, writes STUB_SIGNAL_SECOND_TERM_MARKER, then waits for the
# child's exit, polling kill -0 on its own child pid (600 x 0.05 s) and failing after killing only that pid with
# KILL if it has not exited. It writes the child's exit status to STUB_SIGNAL_STATUS_FILE and the pid to
# STUB_SIGNAL_PID_FILE when that is set. It signals only the pid it started.
set -eu

backup="${STUB_SIGNAL_BACKUP_SCRIPT:?}"
first_marker="${STUB_SIGNAL_FIRST_MARKER:?}"
second_marker="${STUB_SIGNAL_SECOND_MARKER:?}"
first_term_marker="${STUB_SIGNAL_FIRST_TERM_MARKER:?}"
second_term_marker="${STUB_SIGNAL_SECOND_TERM_MARKER:?}"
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
: > "${first_term_marker}"
wait_for_marker "${second_marker}"
kill -TERM "${pid}"
: > "${second_term_marker}"
waited=0
while kill -0 "${pid}" 2>/dev/null; do
  if [ "${waited}" -ge 600 ]; then
    echo "signal-cleanup-driver: the backup script ${pid} did not exit within 30 s" >&2
    kill -KILL "${pid}" 2>/dev/null || true
    wait "${pid}" 2>/dev/null || true
    exit 1
  fi
  sleep 0.05
  waited=$((waited + 1))
done
status=0
wait "${pid}" || status=$?
printf '%s\n' "${status}" > "${status_file}"
