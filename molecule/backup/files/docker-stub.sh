#!/bin/sh
# The docker stub for the backup scenario's quiesce cases: it records its argv, one line per call, to the file
# named by STUB_RECORD and succeeds. The backup script must find docker by name on PATH, so putting this stub
# first on PATH records the compose stop and start commands without Docker running in the container.
set -eu

if [ -z "${STUB_RECORD:-}" ]; then
  echo "docker stub: STUB_RECORD is not set" >&2
  exit 1
fi

{
  printf 'docker'
  for argument in "$@"; do
    printf ' %s' "$argument"
  done
  printf '\n'
} >> "$STUB_RECORD"
