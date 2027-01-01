#!/bin/sh
# The mv stub for the backup scenario's two-pass case: when STUB_RECORD is set, it appends each mv call to that
# record, so the case can assert that the executables manifest rename happens after the quiesced services are
# restarted, then runs the real /usr/bin/mv. The backup script must find mv by name on PATH for the case.
set -eu

if [ -n "${STUB_RECORD:-}" ]; then
  {
    printf 'mv'
    for argument in "$@"; do
      printf ' %s' "${argument}"
    done
    printf '\n'
  } >> "${STUB_RECORD}"
fi

exec /usr/bin/mv "$@"
