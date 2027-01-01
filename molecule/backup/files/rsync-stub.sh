#!/bin/sh
# The rsync stub for the backup scenario's quiesce and two-pass cases: it records its argv as one line to
# STUB_RECORD and then runs the real rsync. STUB_RSYNC_FAIL=1 makes every call fail with status
# STUB_RSYNC_FAIL_STATUS (default 1); STUB_RSYNC_FAIL_CALL=<n> (with STUB_RSYNC_CALLS_FILE counting the calls in
# that file) makes only that call fail, so a case can fail the first or the second pass. The backup script must
# find rsync by name on PATH.
set -eu

if [ -z "${STUB_RECORD:-}" ]; then
  echo "rsync stub: STUB_RECORD is not set" >&2
  exit 1
fi

{
  printf 'rsync'
  for argument in "$@"; do
    printf ' %s' "$argument"
  done
  printf '\n'
} >> "$STUB_RECORD"

call=""
if [ -n "${STUB_RSYNC_CALLS_FILE:-}" ]; then
  count=0
  if [ -f "${STUB_RSYNC_CALLS_FILE}" ]; then
    count="$(cat -- "${STUB_RSYNC_CALLS_FILE}")"
  fi
  count=$((count + 1))
  printf '%s\n' "${count}" > "${STUB_RSYNC_CALLS_FILE}"
  call="${count}"
fi

fail_status=""
if [ "${STUB_RSYNC_FAIL:-0}" = "1" ]; then
  fail_status="${STUB_RSYNC_FAIL_STATUS:-1}"
fi
if [ -n "${STUB_RSYNC_FAIL_CALL:-}" ]; then
  if [ -z "${call}" ]; then
    echo "rsync stub: STUB_RSYNC_FAIL_CALL needs STUB_RSYNC_CALLS_FILE" >&2
    exit 1
  fi
  if [ "${call}" = "${STUB_RSYNC_FAIL_CALL}" ]; then
    fail_status="${STUB_RSYNC_FAIL_STATUS:-1}"
  fi
fi
if [ -n "${fail_status}" ]; then
  exit "${fail_status}"
fi

exec /usr/bin/rsync "$@"
