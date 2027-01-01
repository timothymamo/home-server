#!/bin/sh
# The flock hook for the backup scenario's exclude-after-lock case: while the backup script waits for the
# ansible-pull lock, it replaces STUB_REWRITE_EXCLUDE_TARGET with the list in STUB_REWRITE_EXCLUDE_SOURCE, as a
# maintainer's edit of the exclude file would land between two runs and the wait for the lock.
set -eu

cp -- "${STUB_REWRITE_EXCLUDE_SOURCE:?}" "${STUB_REWRITE_EXCLUDE_TARGET:?}"
