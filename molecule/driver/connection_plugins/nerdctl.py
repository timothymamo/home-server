"""An Ansible connection plugin that reaches a container through `nerdctl exec` (or `docker exec`).

Molecule's instances are containers the project's driver playbooks start (molecule/driver/create.yml). Ansible
ships no connection for nerdctl, the VM's rootless runtime, so this one runs every command as
`<cli> exec -i <container> /bin/sh -c <command>` and copies files through the same exec, with cat. It uses
nothing the docker CLI does not also have, so CI runs it with docker.
"""

from __future__ import annotations

DOCUMENTATION = """
name: nerdctl
short_description: Run tasks in a container through nerdctl exec
description:
  - Runs commands in a running container with C(nerdctl exec -i), and copies files through the same exec.
  - The docker CLI works too, as only C(exec -i) is used.
author: The project's maintainers
options:
  remote_addr:
    description: The container's name.
    default: inventory_hostname
    type: str
    vars:
      - name: inventory_hostname
      - name: ansible_host
  executable:
    description: The container CLI to run.
    default: nerdctl
    type: str
    env:
      - name: MOLECULE_CONTAINER_CLI
    vars:
      - name: ansible_nerdctl_executable
"""

import os
import shlex
import subprocess

from ansible.errors import AnsibleError, AnsibleFileNotFound
from ansible.plugins.connection import ConnectionBase


class Connection(ConnectionBase):
    """Commands and files go through `<cli> exec -i <container>`."""

    transport = "nerdctl"
    has_pipelining = True

    def _connect(self):
        super()._connect()
        self._connected = True
        return self

    def _exec_argv(self, command):
        """The argument list that runs the shell command `command` in the container."""
        return [
            self.get_option("executable"),
            "exec",
            "-i",
            self.get_option("remote_addr"),
            "/bin/sh",
            "-c",
            command,
        ]

    def exec_command(self, cmd, in_data=None, sudoable=False):
        super().exec_command(cmd, in_data=in_data, sudoable=sudoable)
        process = subprocess.Popen(
            self._exec_argv(cmd),
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )
        stdout, stderr = process.communicate(in_data)
        return process.returncode, stdout, stderr

    def put_file(self, in_path, out_path):
        super().put_file(in_path, out_path)
        if not os.path.isfile(in_path):
            raise AnsibleFileNotFound(f"file or module does not exist: {in_path}")
        # An empty file is created without reading standard input: `nerdctl exec -i` passes the end of its
        # input on only after some data, so a cat given none waits for ever (copy with content: "").
        command = "cat > " + shlex.quote(out_path)
        if os.path.getsize(in_path) == 0:
            command = ": > " + shlex.quote(out_path)
        with open(in_path, "rb") as source:
            process = subprocess.run(
                self._exec_argv(command),
                stdin=source,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                check=False,
            )
        if process.returncode != 0:
            raise AnsibleError(f"failed to copy {in_path} to {out_path}: {process.stderr.decode(errors='replace')}")

    def fetch_file(self, in_path, out_path):
        super().fetch_file(in_path, out_path)
        with open(out_path, "wb") as target:
            process = subprocess.run(
                self._exec_argv("cat " + shlex.quote(in_path)),
                stdin=subprocess.DEVNULL,
                stdout=target,
                stderr=subprocess.PIPE,
                check=False,
            )
        if process.returncode != 0:
            raise AnsibleError(f"failed to fetch {in_path} to {out_path}: {process.stderr.decode(errors='replace')}")

    def close(self):
        super().close()
        self._connected = False
