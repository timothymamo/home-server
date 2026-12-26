#!/bin/sh
# The rsync stub for the backup scenario's quiesce cases: it records its argv as one line to STUB_RECORD and
# then runs the real rsync, unless STUB_RSYNC_FAIL is 1, in which case it fails so the case can check that the
# quiesced services are still started after a failed copy. The backup script must find rsync by name on PATH.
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

if [ "${STUB_RSYNC_FAIL:-0}" = "1" ]; then
  exit 1
fi

exec /usr/bin/rsync "$@"
