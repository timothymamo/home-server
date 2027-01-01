#!/bin/sh
# The rsync stub's before-match hook for the signal-cleanup case: it touches STUB_SLEEP_MARKER so the case knows
# the matching rsync call has started, then waits (at most 30 s, polling every 0.05 s) until the driver has
# written STUB_SLEEP_WAIT_FILE after sending the first TERM, so the case can signal the backup script while the
# services are stopped without a fixed sleep. The backup script must find rsync by name on PATH.
set -eu

marker="${STUB_SLEEP_MARKER:?}"
wait_file="${STUB_SLEEP_WAIT_FILE:?}"

: > "${marker}"
waited=0
while [ ! -e "${wait_file}" ]; do
  if [ "${waited}" -ge 600 ]; then
    echo "sleep hook: timed out waiting for ${wait_file}" >&2
    exit 1
  fi
  sleep 0.05
  waited=$((waited + 1))
done
