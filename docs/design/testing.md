# Testing

[ADR 0013](../adr/0013-test-the-roles-with-molecule-in-containers.md) records the approach; the `ansible-tdd`
skill is the procedure. In short:

- Every role gets a molecule scenario, `molecule/<role>/`, written first (red) by the tester and made to pass
  (green) by the coder. A `site` scenario applies `playbooks/site.yml` with the example inventory, so the
  roles are tested together and in order.
- The instances are containers from the pinned image of `molecule/driver/Containerfile` (Debian trixie with
  Python), started by nerdctl in the VM and docker in CI. Never a real host, a VM of its own or a cloud
  instance.
- Every scenario converges twice; the second run must change nothing.
- `verify.yml` asserts with Ansible's own modules (`ansible.builtin.stat`, `slurp`, `command` with
  `changed_when: false`) on files, packages, users and the output of checkers (`sshd -t`, `visudo -c`,
  `docker compose config`).

What a container cannot show, and how each part is covered instead:

| Not possible in a container | Covered by |
|---|---|
| systemd running units and timers | The unit files' content; `systemd-analyze verify` where the image has systemd's tools |
| Mounting CIFS shares | The unit files and the credentials file; the mount itself on the maintainer's first apply |
| Running the Docker daemon and the containers | Packages, `daemon.json` and the drop-in; `docker compose config` on each stack, which needs no daemon. The `compose_stacks` scenarios set `compose_stacks_deploy: false`, so the role's `deploy.yml` (the shared networks, `docker_compose_v2` up and down, and the `namespace.yml` it imports, which recreates the network-namespace dependants), the only tasks that use `community.docker`, is never included: the collection is not installed for molecule, and those tasks are proved by the maintainer's apply |
| `ansible-pull` against GitHub | The unit's command line; ansible-pull itself only on the host |
| Decrypting with the real key | Roles take plain variables; one scenario may test the vars plugin with a throwaway key made in the test, never committed |
| Two pull runs at once | The lock in both units' `ExecStart=`; `flock` itself is util-linux's |

What is left is the maintainer's first apply of each milestone on the host, which each PRD's last acceptance
criterion names.
