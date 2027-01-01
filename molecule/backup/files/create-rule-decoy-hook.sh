#!/bin/sh
# The rsync before-match hook for the recopy-rule-decoy case: after the backup script listed the changed files and
# wrote its merge rules, and right before the re-copy rsync runs, it creates decoy regular files in
# STUB_RECOPY_DECOY_DIR whose names a wrongly escaped wildcard rule would match (star*name, a\b* and x\[y] next
# to starXname, ab*, x\y, and the unescaped [br]acket next to backet). It touches STUB_RECOPY_DECOY_MARKER when
# set. The backup script must find rsync by name on PATH.
set -eu

dir="${STUB_RECOPY_DECOY_DIR:?}"

: > "${dir}/starXname"
: > "${dir}/ab*"
: > "${dir}/x\\y"
: > "${dir}/backet"
if [ -n "${STUB_RECOPY_DECOY_MARKER:-}" ]; then
  : > "${STUB_RECOPY_DECOY_MARKER}"
fi
