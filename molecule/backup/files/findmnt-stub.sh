#!/bin/sh
# The findmnt stub for the backup scenario's destination re-check and two-pass cases: when STUB_RECORD is set, it
# appends the call to that record so a case can assert that a destination check runs between the lock and the
# first pass and again before the second; STUB_FINDMNT_CALLS_FILE counts its calls there and
# STUB_FINDMNT_FAIL_FROM_CALL=<n> makes it fail from that call on (as if findmnt found no file system at the
# destination); when STUB_FINDMNT_FAIL_FLAG names an existing file, it fails too; otherwise it runs the real
# /usr/bin/findmnt. The backup script must find findmnt by name on PATH for the cases to simulate the destination
# leaving the mount after a check.
set -eu

if [ -n "${STUB_RECORD:-}" ]; then
  {
    printf 'findmnt'
    for argument in "$@"; do
      printf ' %s' "${argument}"
    done
    printf '\n'
  } >> "${STUB_RECORD}"
fi

call=""
if [ -n "${STUB_FINDMNT_CALLS_FILE:-}" ]; then
  count=0
  if [ -f "${STUB_FINDMNT_CALLS_FILE}" ]; then
    count="$(cat -- "${STUB_FINDMNT_CALLS_FILE}")"
  fi
  count=$((count + 1))
  printf '%s\n' "${count}" > "${STUB_FINDMNT_CALLS_FILE}"
  call="${count}"
fi

if [ -n "${STUB_FINDMNT_FAIL_FROM_CALL:-}" ]; then
  if [ -z "${call}" ]; then
    echo "findmnt stub: STUB_FINDMNT_FAIL_FROM_CALL needs STUB_FINDMNT_CALLS_FILE" >&2
    exit 1
  fi
  if [ "${call}" -ge "${STUB_FINDMNT_FAIL_FROM_CALL}" ]; then
    echo "findmnt stub: simulated failure from call ${STUB_FINDMNT_FAIL_FROM_CALL}" >&2
    exit 1
  fi
fi

if [ -n "${STUB_FINDMNT_FAIL_FLAG:-}" ] && [ -e "${STUB_FINDMNT_FAIL_FLAG}" ]; then
  echo "findmnt stub: simulated failure for ${STUB_FINDMNT_FAIL_FLAG}" >&2
  exit 1
fi

exec /usr/bin/findmnt "$@"
