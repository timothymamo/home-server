#!/bin/bash
# Runs on every start of the fail2ban container, before fail2ban itself (linuxserver's /custom-cont-init.d
# hook). Copies the repository's jails, filters and actions (mounted read-only on /seed) into the live
# configuration rather than mounting them there, so fail2ban-ui can still edit them: an edit in the UI lasts
# until the next start, and a lasting change is made in stacks/proxy/fail2ban.
set -euo pipefail

for dir in jail.d filter.d action.d; do
  mkdir -p "/config/fail2ban/${dir}"
  cp /seed/"${dir}"/* "/config/fail2ban/${dir}/"
done
chown -R abc:abc /config/fail2ban/jail.d /config/fail2ban/filter.d /config/fail2ban/action.d
