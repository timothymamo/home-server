#!/bin/sh
# The rsync stub for the backup scenario's quiesce and two-pass cases: it records its argv as one line to
# STUB_RECORD and then runs the real rsync. STUB_RSYNC_FAIL=1 makes every call fail with status
# STUB_RSYNC_FAIL_STATUS (default 1); STUB_RSYNC_FAIL_CALL=<n> (with STUB_RSYNC_CALLS_FILE counting the calls in
# that file) makes only that call fail, so a case can fail the first or the second pass; STUB_RSYNC_FAIL_MATCH
# makes a call fail when any argument contains that string (e.g. --delete for pass 2 or --ignore-times for the
# re-copy). When STUB_RSYNC_AFTER_CALL_HOOK names a script (with STUB_RSYNC_CALLS_FILE counting the calls) and
# STUB_RSYNC_AFTER_CALL (default 1) is that call's number, the stub runs the real rsync, then the hook, after
# that call's copy returned, so a case can change the source between pass 1 and pass 2. When
# STUB_RSYNC_BEFORE_MATCH_HOOK names a script and STUB_RSYNC_BEFORE_MATCH a string, the stub runs the hook before
# the real rsync when any argument contains that string, so a case can change the source between the run's own
# listing and the copy (e.g. swap a folder for a symlink right before the re-copy). When
# STUB_RSYNC_IGNORE_TERM_MATCH names a string, a call with any argument containing that string ignores TERM in
# this process, touches STUB_SLOW_MARKER, closes its own standard output and error and sleeps for
# STUB_SLOW_SECONDS (default 60) as the sleep itself, so it is timeout's direct child and timeout has to KILL it
# after its kill-after delay. The backup script must find rsync by name on PATH.
set -eu

if [ -z "${STUB_RECORD:-}" ]; then
  echo "rsync stub: STUB_RECORD is not set" >&2
  exit 1
fi

if [ -n "${STUB_RSYNC_IGNORE_TERM_MATCH:-}" ]; then
  for argument in "$@"; do
    case "${argument}" in
      *"${STUB_RSYNC_IGNORE_TERM_MATCH}"*)
        trap '' TERM
        : > "${STUB_SLOW_MARKER:?}"
        exec >/dev/null 2>&1
        exec sleep "${STUB_SLOW_SECONDS:-60}"
        ;;
    esac
  done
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
if [ -n "${STUB_RSYNC_FAIL_MATCH:-}" ]; then
  for argument in "$@"; do
    case "${argument}" in
      *"${STUB_RSYNC_FAIL_MATCH}"*)
        fail_status="${STUB_RSYNC_FAIL_STATUS:-1}"
        ;;
    esac
  done
fi
if [ -n "${fail_status}" ]; then
  exit "${fail_status}"
fi

if [ -n "${STUB_RSYNC_BEFORE_MATCH_HOOK:-}" ]; then
  if [ -z "${STUB_RSYNC_BEFORE_MATCH:-}" ]; then
    echo "rsync stub: STUB_RSYNC_BEFORE_MATCH_HOOK needs STUB_RSYNC_BEFORE_MATCH" >&2
    exit 1
  fi
  for argument in "$@"; do
    case "${argument}" in
      *"${STUB_RSYNC_BEFORE_MATCH}"*)
        "${STUB_RSYNC_BEFORE_MATCH_HOOK}"
        break
        ;;
    esac
  done
fi

if [ -n "${STUB_RSYNC_AFTER_CALL_HOOK:-}" ]; then
  if [ -z "${call}" ]; then
    echo "rsync stub: STUB_RSYNC_AFTER_CALL_HOOK needs STUB_RSYNC_CALLS_FILE" >&2
    exit 1
  fi
  if [ "${call}" = "${STUB_RSYNC_AFTER_CALL:-1}" ]; then
    status=0
    /usr/bin/rsync "$@" || status=$?
    if [ "${status}" -eq 0 ]; then
      "${STUB_RSYNC_AFTER_CALL_HOOK}"
    fi
    exit "${status}"
  fi
fi

exec /usr/bin/rsync "$@"
