# User guide

How the maintainer uses `home-server` to run the home server: bringing a host under management, how the host
keeps itself in sync, and how to change what runs on it. These guides describe the planned design
([design](../design/README.md)); each says what is not built yet. Applying anything to a real host is the
maintainer's alone: the agents never run Ansible against one.

1. [Bootstrap a host](bootstrap-a-host.md): from a fresh install to a host that applies the repository to
   itself.
2. [How ansible-pull runs](ansible-pull.md): the services and timers, the logs, failures, pinning and rolling back.
3. [Add a service to a stack](add-a-service.md): the change, its test and its rollout.
4. [Add a secret](add-a-secret.md): with SOPS and age, or with 1Password, whichever ADR 0012 settles on.
