# User guide

How the maintainer uses `home-server` to run the home server: bringing a host under management, how the host
keeps itself in sync, and how to change what runs on it. These guides describe the planned design
([design](../design/README.md)); each says what is not built yet. Applying anything to a real host is the
maintainer's alone: the agents never run Ansible against one.

1. [Install Debian on the host](install-debian.md): from a blank machine to Debian 13 with SSH and the
   bootstrap script downloaded, from a preseed, with as few manual steps as possible.
2. [Bootstrap a host](bootstrap-a-host.md): from a fresh install to a host that applies the repository to
   itself.
3. [How ansible-pull runs](ansible-pull.md): the services and timers, the logs, failures, pinning and rolling back.
4. [Add a service to a stack](add-a-service.md): the change, its test and its rollout.
5. [Add a secret](add-a-secret.md): with SOPS and age.
6. [Cut over from the old setup](cut-over.md): the old host's last backup, the reinstall, the restore of the
   services' data and the checks that each service came back, once ([#16](../../prds/16-cut-over-and-decommission.md)).
