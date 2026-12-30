# shellcheck shell=bash
# The one rule for a secret-named variable, sourced by dev/secret-vars.sh (the lint that refuses one outside the
# encrypted files) and dev/check-home-values.sh (which reports one in the home inventory's plain main.yml), so the
# two never drift apart. Not run on its own.
#
# A name is secret-named when, in lower case, it contains password, passwd, passphrase, secret, token, credential,
# private_key, api_key or apikey, or has pass as a whole component (db_pass, not compass or bypass).

# shellcheck disable=SC2034 # read by the scripts that source this file
readonly secret_name_re='password|passwd|passphrase|secret|token|credential|private_key|api_key|apikey|(^|[_.-])pass([_.-]|$)'

# Succeeds when the name $1 is secret-named.
is_secret_name() {
  local lower
  lower="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"
  [[ "${lower}" =~ ${secret_name_re} ]]
}
