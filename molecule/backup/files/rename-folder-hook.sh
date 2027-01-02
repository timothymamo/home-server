#!/bin/sh
# The rsync after-first-call hook for the stopped-window folder-rename case: after pass 1 copied the source tree,
# it checks the destination holds the pass 1 copies of the old folder and of the deleted file, moves the source
# folder STUB_RENAME_SOURCE_FOLDER to STUB_RENAME_NEW_FOLDER (as a service renaming its data folder would) and
# deletes STUB_RENAME_DELETED_FILE (as a service shutdown removing a database's -wal file would). It touches
# STUB_RENAME_MARKER when set. The backup script must find rsync by name on PATH.
set -eu

old_folder="${STUB_RENAME_SOURCE_FOLDER:?}"
new_folder="${STUB_RENAME_NEW_FOLDER:?}"
deleted_file="${STUB_RENAME_DELETED_FILE:?}"
old_copy="${STUB_RENAME_SOURCE_COPY:?}"
deleted_copy="${STUB_RENAME_DELETED_COPY:?}"

if [ ! -d "${old_folder}" ]; then
  echo "rename-folder hook: ${old_folder} is not a folder" >&2
  exit 1
fi
if [ ! -f "${old_copy}" ]; then
  echo "rename-folder hook: ${old_copy} does not hold the pass 1 copy yet" >&2
  exit 1
fi
if [ ! -f "${deleted_file}" ] || [ ! -f "${deleted_copy}" ]; then
  echo "rename-folder hook: ${deleted_file} or ${deleted_copy} is missing" >&2
  exit 1
fi
mv -- "${old_folder}" "${new_folder}"
rm -f -- "${deleted_file}"
if [ -n "${STUB_RENAME_MARKER:-}" ]; then
  : > "${STUB_RENAME_MARKER}"
fi
