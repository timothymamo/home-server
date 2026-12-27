#!/bin/sh
# The flock stub for the backup scenario's destination re-check case: when STUB_FLOCK_TOUCH names a path, it
# creates that file when the pull lock is taken, then runs the real /usr/bin/flock. The findmnt stub fails once
# that file exists, simulating the destination leaving the mount while the backup waits for the lock.
set -eu

if [ -n "${STUB_FLOCK_TOUCH:-}" ]; then
  : > "${STUB_FLOCK_TOUCH}"
fi

exec /usr/bin/flock "$@"
