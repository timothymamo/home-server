#!/bin/sh
# The flock stub for the backup scenario's destination re-check and two-pass cases: when STUB_RECORD is set, it
# appends the call to that record so a case can assert the order of the lock against rsync and docker calls; when
# STUB_FLOCK_TOUCH names a path, it creates that file when the pull lock is taken; then it runs the real
# /usr/bin/flock. The findmnt stub fails once that flag file exists, simulating the destination leaving the mount
# while the backup waits for the lock.
set -eu

if [ -n "${STUB_RECORD:-}" ]; then
  {
    printf 'flock'
    for argument in "$@"; do
      printf ' %s' "$argument"
    done
    printf '\n'
  } >> "${STUB_RECORD}"
fi

if [ -n "${STUB_FLOCK_TOUCH:-}" ]; then
  : > "${STUB_FLOCK_TOUCH}"
fi

exec /usr/bin/flock "$@"
