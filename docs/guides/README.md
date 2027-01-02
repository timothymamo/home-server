# User guide

How the maintainer uses `home-server` to run the home server: bringing a host under management, how the host
keeps itself in sync, and how to change what runs on it. These guides describe the planned design
([design](../design/README.md)); each says what is not built yet. Applying anything to a real host is the
maintainer's alone: the agents never run Ansible against one.

1. [Install Debian on the host](install-debian.md): a checklist, from a blank machine to Debian 13 with SSH
   and the bootstrap script downloaded, from a preseed built on the Mac.
2. [Bootstrap a host](bootstrap-a-host.md): a checklist, from a fresh install to a host that applies the
   repository to itself.
3. [How ansible-pull runs](ansible-pull.md): a checklist: start a run, read the logs, recover from a failure,
   pin a commit and roll back, cut the host off ([why it runs so](../design/ansible-pull-flow.md#every-run)).
4. [Add a service to a stack](add-a-service.md): ask the dispatcher, review and merge the agents' PR, add the
   host values, check it on the host; remove a service ([the rules](../design/compose-stacks.md#adding-or-removing-a-service)).
5. [Add a secret](add-a-secret.md): a checklist: your Mac set up once, the value encrypted with SOPS and age,
   the PR merged, rotation and recipients ([why](../design/secrets.md#the-maintainers-procedure)).
6. [Cut over from the old setup](cut-over.md): a checklist, once: the old host's last backup, the reinstall,
   the restore of the services' data and the checks that each service came back
   ([#16](../../prds/16-cut-over-and-decommission.md); why it runs so: [the cut-over](../design/cut-over.md)).
7. [Set up the maintainer's workstation](set-up-the-maintainer-workstation.md): a checklist, once per Mac:
   commits signed through 1Password's SSH agent and Verified on GitHub, and ssh's per-host keys.
8. [Open fail2ban-ui](open-fail2ban-ui.md): a checklist: an SSH tunnel to its loopback port, the UI in the
   browser, the tunnel closed ([why](../design/security-model.md#exposure)).
9. [Measure the backup](measure-the-backup.md): a checklist: the nightly backup's numbers before and after
   #155, the excluded caches removed from the NAS copy once ([why](../design/ownership.md#backup)).
10. [Read the trace of a crash](read-a-crash-trace.md): a checklist after an unexpected reboot: the journal of
    the boot that crashed, the panic message pstore kept, rasdaemon's hardware errors
    ([why](../design/roles-and-playbooks.md#the-packages-roles-crash-traces)).
