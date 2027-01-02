#!/bin/sh
# The rsync after-first-call hook for the stopped-window vanished-folder case: after pass 1 copied the source
# tree, it checks the destination holds the pass 1 copy named by STUB_VANISH_COPY (proving pass 1 ran), then
# creates the changed folder STUB_VANISH_FOLDER with a file inside it, as a service's build folder created during
# pass 1 would be. The find stub removes that folder when the second stopped-window listing starts. It touches
# STUB_VANISH_MARKER when set. The backup script must find rsync by name on PATH.
set -eu

copy="${STUB_VANISH_COPY:?}"
folder="${STUB_VANISH_FOLDER:?}"

if [ ! -f "${copy}" ]; then
  echo "vanish-folder hook: ${copy} does not hold the pass 1 copy yet" >&2
  exit 1
fi
mkdir -p -- "${folder}"
printf '%s\n' "${STUB_VANISH_FILE_LINE:-build}" > "${folder}/build.tmp"
if [ -n "${STUB_VANISH_MARKER:-}" ]; then
  : > "${STUB_VANISH_MARKER}"
fi
