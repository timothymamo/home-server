#!/bin/sh
# The rsync after-first-call hook for the stopped-window vanished-folder cases: after pass 1 copied the source
# tree, it checks the destination holds the pass 1 copies named by STUB_VANISH_COPY and STUB_VANISH_OLD_COPY
# (proving pass 1 ran and copied the folder), then writes a new file into the changed folder STUB_VANISH_FOLDER
# (which already exists) so the folder is changed after pass 1 and the first stopped-window listing marks it
# changed. With STUB_VANISH_OTHER_FILE it also writes STUB_VANISH_OTHER_LINE to that file so a second folder is
# changed and the second listing runs. The find stub then removes or renames that folder when the second listing
# starts. It touches STUB_VANISH_MARKER when set. The backup script must find rsync by name on PATH.
set -eu

copy="${STUB_VANISH_COPY:?}"
folder="${STUB_VANISH_FOLDER:?}"
old_copy="${STUB_VANISH_OLD_COPY:-}"

if [ ! -f "${copy}" ]; then
  echo "vanish-folder hook: ${copy} does not hold the pass 1 copy yet" >&2
  exit 1
fi
if [ -n "${old_copy}" ] && [ ! -f "${old_copy}" ]; then
  echo "vanish-folder hook: ${old_copy} does not hold the pass 1 copy of the changed folder yet" >&2
  exit 1
fi
mkdir -p -- "${folder}"
printf '%s\n' "${STUB_VANISH_FILE_LINE:-build}" > "${folder}/build.tmp"
if [ -n "${STUB_VANISH_OTHER_FILE:-}" ]; then
  printf '%s\n' "${STUB_VANISH_OTHER_LINE:-other}" > "${STUB_VANISH_OTHER_FILE}"
fi
if [ -n "${STUB_VANISH_MARKER:-}" ]; then
  : > "${STUB_VANISH_MARKER}"
fi
