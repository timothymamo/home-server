#!/usr/bin/env python3
"""Runs every case of the bootstrap scenario inside its instance, in one process.

converge.yml copies this file and a JSON file of the cases' data (its vars) into the instance and runs it once.
Each case does what its Ansible tasks did one by one before (#64): clean the home-server paths, seed the case's
files, clear the stubs' logs, run bootstrap/bootstrap.sh, and save its exit code, output, the stubs' logs,
checksums and stats under /opt/bootstrap-test/results/<case>/, in the files and formats verify.yml reads. The
cases run in the order converge.yml ran them, since some leave state the next one starts from (the stubs' logs
a case does not clear, /var/lib/home-server, /usr/local/bin/sops).

Each value is saved as the Ansible task saved it: an exit code as its number, a run's output as stdout and stderr
each without trailing line ends, joined and stripped (the command module's output and Jinja's trim), a checksum
as stat's SHA-1, a boolean as True or False, and a stat line as its fields joined by spaces, with stat's defaults
for a path that does not exist (False, -1, ''). A step whose Ansible task had no failed_when: false (a run that
must succeed, a file a snapshot must find) stops the whole run with an error that names the case.

It prints one line per case on standard error, and on standard output a JSON object whose "seeds" map holds, per
seeded case, the pull.env bytes read back after seeding (base64), which converge.yml asserts on.
"""

import base64
import hashlib
import json
import os
import re
import shutil
import stat
import subprocess
import sys
import tempfile

TEST_DIR = "/opt/bootstrap-test"
BIN_DIR = TEST_DIR + "/bin"
LOG_DIR = TEST_DIR + "/log"
FIXTURES_DIR = TEST_DIR + "/fixtures"
RESULTS_DIR = TEST_DIR + "/results"
SCRIPT = TEST_DIR + "/bootstrap.sh"
SYSTEM_PATH = "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
CONFIG_DIR = "/etc/home-server"
PULL_ENV = CONFIG_DIR + "/pull.env"
AGE_KEY = CONFIG_DIR + "/age.key"
SOPS = "/usr/local/bin/sops"
# The home-server paths a case starts without: the first cases' list, then the full one most cases clean.
FIRST_DIRS = ["/etc/home-server", "/opt/home-server", "/run/home-server"]
HOME_DIRS = ["/etc/home-server", "/var/lib/home-server", "/opt/home-server", "/run/home-server"]
ALL_LOGS = ["cmd.log", "systemd-run.log", "systemd-run.marker", "ansible-pull.log", "git-verify.log"]
UTF8_LOCALE = {"LANG": "en_US.UTF-8", "LC_ALL": "en_US.UTF-8"}
KEY_WITH_COMMENT = (
    "# created: 2000-01-01T00:00:00Z\n# public key: age1examplepublickeyexample\nAGE-SECRET-KEY-PLACEHOLDER\n"
)
SOPS_REGISTERED = (
    "creation_rules:\n"
    "  - path_regex: ^inventories/home/.*\\.sops\\.yaml$\n"
    "    age: age1examplepublickeyexample\n"
)
SOPS_NOT_REGISTERED = (
    "creation_rules:\n"
    "  - path_regex: ^inventories/home/.*\\.sops\\.yaml$\n"
    "    age: age1otherrecipientexample\n"
)
SOPS_TRAILING_COMMENT = (
    "creation_rules:\n"
    "  - path_regex: ^inventories/home/.*\\.sops\\.yaml$\n"
    "    age: age1otherrecipientexample # was age1examplepublickeyexample\n"
)
# A public key glued to another token is one scalar, never that recipient (issue #158): grep -w treats # and -
# as word boundaries, so each of these must still take the not-registered next step.
SOPS_KEY_JOINED_HASH = (
    "creation_rules:\n"
    "  - path_regex: ^inventories/home/.*\\.sops\\.yaml$\n"
    "    age: age1otherrecipientexample#age1examplepublickeyexample\n"
)
SOPS_KEY_HYPHEN_PREFIXED = (
    "creation_rules:\n"
    "  - path_regex: ^inventories/home/.*\\.sops\\.yaml$\n"
    "    age: foo-age1examplepublickeyexample\n"
)
# The public key as a comma-separated recipient (with and without a space) and as a YAML list item is listed.
SOPS_COMMA = (
    "creation_rules:\n"
    "  - path_regex: ^inventories/home/.*\\.sops\\.yaml$\n"
    "    age: age1otherrecipientexample,age1examplepublickeyexample\n"
)
SOPS_COMMA_SPACE = (
    "creation_rules:\n"
    "  - path_regex: ^inventories/home/.*\\.sops\\.yaml$\n"
    "    age: age1otherrecipientexample, age1examplepublickeyexample\n"
)
SOPS_LIST_ITEM = (
    "creation_rules:\n"
    "  - path_regex: ^inventories/home/.*\\.sops\\.yaml$\n"
    "    age:\n"
    "      - age1examplepublickeyexample\n"
)
# The non-root run, as the scenario has always run it: a Python child that drops to nobody (65534) and runs the
# script, passing its output on.
NONROOT_CODE = """import os
import subprocess
import sys
os.setgroups([])
os.setgid(65534)
os.setuid(65534)
child = subprocess.run(["bash", "/opt/bootstrap-test/bootstrap.sh"],
                       capture_output=True, text=True, check=False)
sys.stdout.write(child.stdout)
sys.stderr.write(child.stderr)
sys.exit(child.returncode)
"""


class CaseFailed(Exception):
    """A step that must succeed did not."""


class Case:
    """One case: its name names its results folder and every error it raises."""

    current = "(none yet)"

    def __init__(self, name):
        self.name = name
        Case.current = name
        print(f"case {name}", file=sys.stderr, flush=True)

    def fail(self, message):
        raise CaseFailed(f"case {self.name}: {message}")

    # --- Setting up the starting state (the file, copy and lineinfile tasks). ---

    @staticmethod
    def remove(*paths):
        """file state=absent: a folder with its content, anything else (a symlink too) as itself."""
        for path in paths:
            if os.path.isdir(path) and not os.path.islink(path):
                shutil.rmtree(path)
            elif os.path.lexists(path):
                os.unlink(path)

    @staticmethod
    def mkdir(path, mode=0o700, owner="root", group="root"):
        """file state=directory: created with its parents if missing, then given the owner, group and mode."""
        os.makedirs(path, exist_ok=True)
        os.chown(path, uid(owner), uid(group))
        os.chmod(path, mode)

    @staticmethod
    def write(path, data, mode, owner="root", group="root"):
        """copy: the bytes written to a new file put in place, then the owner, group and mode."""
        if isinstance(data, str):
            data = data.encode("utf-8")
        temporary = path + ".run-cases-tmp"
        with open(temporary, "wb") as handle:
            handle.write(data)
        os.replace(temporary, path)
        os.chown(path, uid(owner), uid(group))
        os.chmod(path, mode)

    @staticmethod
    def link(target, path):
        """file state=link force=true."""
        Case.remove(path)
        os.symlink(target, path)

    @staticmethod
    def clear_logs(*names):
        for name in names:
            Case.write(f"{LOG_DIR}/{name}", b"", 0o644)

    def delete_lines(self, path, pattern):
        """lineinfile state=absent regexp=pattern: every line the pattern matches removed."""
        if not os.path.exists(path):
            self.fail(f"lineinfile: {path} does not exist")
        with open(path, "rb") as handle:
            lines = handle.readlines()
        regex = re.compile(pattern.encode("utf-8"))
        kept = [line for line in lines if not regex.search(line)]
        if kept != lines:
            with open(path, "wb") as handle:
                handle.writelines(kept)

    # --- Running the script (the command tasks). ---

    def run(self, *args, env=None, stdin=None, check=False):
        """bash bootstrap.sh <args> with the stubs first on PATH: (rc, output) as the scenario saved them."""
        return self.run_argv(["bash", SCRIPT, *args], env=env, stdin=stdin, check=check)

    def run_argv(self, argv, env=None, stdin=None, check=False):
        environment = dict(os.environ)
        environment["PATH"] = f"{BIN_DIR}:{SYSTEM_PATH}"
        environment.update(env or {})
        # The command module adds a line feed to the stdin it is given.
        data = None if stdin is None else (stdin + "\n").encode("utf-8")
        # Without stdin the child inherits this process's standard input, as the command module's child did.
        process = subprocess.run(
            argv,
            input=data,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            env=environment,
            check=False,
        )
        stdout = text(process.stdout).rstrip("\r\n")
        stderr = text(process.stderr).rstrip("\r\n")
        output = (stdout + stderr).strip()
        if check and process.returncode != 0:
            self.fail(f"{' '.join(argv)} exited {process.returncode}: {output}")
        return process.returncode, output

    # --- Saving what the case left (the stat, slurp and copy-to-results tasks). ---

    def save(self, name, value):
        """Save a value as results/<case>/<name> (a name may have a folder: modes/<folder>)."""
        path = f"{RESULTS_DIR}/{self.name}/{name}"
        folder = os.path.dirname(path)
        os.makedirs(folder, exist_ok=True)
        os.chmod(folder, 0o755)
        if isinstance(value, (bool, int)):
            value = str(value)
        Case.write(path, value, 0o644)

    def snapshot(self, path, name=None):
        """slurp a file and save its bytes; a missing file fails the case, as slurp did."""
        try:
            with open(path, "rb") as handle:
                data = handle.read()
        except OSError as error:
            self.fail(f"slurp {path}: {error}")
        self.save(name or os.path.basename(path), data)

    def snapshot_logs(self, *names, prefix=""):
        for name in names:
            self.snapshot(f"{LOG_DIR}/{name}", prefix + name)

    def checksum(self, path):
        """stat's checksum, which an existing regular file must have."""
        value = checksum(path)
        if value is None:
            self.fail(f"stat {path}: no checksum (missing or not a regular file)")
        return value

    def entries(self, folder):
        """The entries directly under a folder, one per line, then end (find, recurse false, hidden too)."""
        paths = sorted(f"{folder}/{entry}" for entry in os.listdir(folder)) if os.path.isdir(folder) else []
        return "".join(path + "\n" for path in paths) + "end\n"

    def modes_line(self, path):
        """exists isdir uid gid mode of a path that must exist (the no-key run's folders)."""
        info = stat_of(path)
        if not info["exists"]:
            self.fail(f"stat {path}: missing")
        return line(info["exists"], info["isdir"], info["uid"], info["gid"], info["mode"])


def uid(owner):
    """An owner or group as the scenario gives it: root or a number."""
    return 0 if owner == "root" else int(owner)


def text(data):
    return data.decode("utf-8", errors="surrogateescape")


def line(*fields):
    return " ".join(str(field) for field in fields)


def checksum(path):
    """stat's SHA-1 checksum of a regular file (never through a symlink at the path), or None."""
    try:
        info = os.lstat(path)
    except OSError:
        return None
    if not stat.S_ISREG(info.st_mode) or not os.access(path, os.R_OK):
        return None
    with open(path, "rb") as handle:
        return hashlib.sha1(handle.read()).hexdigest()


def stat_of(path):
    """ansible.builtin.stat's fields (follow: false), with the defaults the scenario used for a missing path."""
    try:
        info = os.lstat(path)
    except OSError:
        return {"exists": False, "isreg": False, "isdir": False, "islnk": False, "uid": -1, "gid": -1, "mode": "",
                "mtime": None, "checksum": ""}
    return {
        "exists": True,
        "isreg": stat.S_ISREG(info.st_mode),
        "isdir": stat.S_ISDIR(info.st_mode),
        "islnk": stat.S_ISLNK(info.st_mode),
        "uid": info.st_uid,
        "gid": info.st_gid,
        "mode": "%04o" % stat.S_IMODE(info.st_mode),
        "mtime": info.st_mtime,
        "checksum": checksum(path) or "",
    }


def read_b64(path):
    with open(path, "rb") as handle:
        return base64.b64encode(handle.read()).decode("ascii")


def copy_fixture_keys(case, checkout):
    """Copy every commit-signing key file fixture into the checkout's roles/pull/files."""
    source = FIXTURES_DIR + "/pull-files"
    for name in sorted(os.listdir(source)):
        if not name.endswith(".asc"):
            continue
        with open(source + "/" + name, "rb") as handle:
            case.write(checkout + "/roles/pull/files/" + name, handle.read(), 0o644)


def crc24(data):
    """OpenPGP's ASCII-armor CRC-24 of a packet stream."""
    crc = 0xB704CE
    for byte in data:
        crc ^= byte << 16
        for _ in range(8):
            crc <<= 1
            if crc & 0x1000000:
                crc ^= 0x1864CFB
    return crc & 0xFFFFFF


def no_key_armored_file():
    """A valid armored OpenPGP block holding only a user ID packet: gpg --show-keys exits 0 with no pub."""
    body = b"Not a key <nokey@example.invalid>"
    packet = bytes([0xCD, len(body)]) + body
    encoded = base64.b64encode(packet).decode("ascii")
    lines = [encoded[i:i + 64] for i in range(0, len(encoded), 64)]
    checksum = base64.b64encode(crc24(packet).to_bytes(3, "big")).decode("ascii")
    return ("\n".join(
        ["-----BEGIN PGP PUBLIC KEY BLOCK-----", ""] + lines +
        ["=" + checksum, "-----END PGP PUBLIC KEY BLOCK-----", ""]
    )).encode("utf-8")


def generate_unpinned_key(export_secret=False):
    """An armored made-up signing key and its primary fingerprint, from a throwaway GNUPGHOME."""
    home = tempfile.mkdtemp(prefix="gnupg-unpinned-", dir=TEST_DIR)
    os.chmod(home, 0o700)
    environment = dict(os.environ, LC_ALL="C")
    try:
        generated = subprocess.run(
            ["/usr/bin/gpg", "--batch", "--no-options", "--homedir", home,
             "--pinentry-mode", "loopback", "--passphrase", "",
             "--quick-generate-key", "Unpinned Test Key <unpinned@example.invalid>",
             "ed25519", "sign", "never"],
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=environment, check=False,
        )
        if generated.returncode != 0:
            raise CaseFailed(
                f"generating the unpinned test key exited {generated.returncode}: "
                f"{text(generated.stderr).strip()}"
            )
        export_args = ["/usr/bin/gpg", "--batch", "--no-options", "--homedir", home,
                       "--armor", "--export-secret-keys" if export_secret else "--export"]
        exported = subprocess.run(
            export_args, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=environment, check=False,
        )
        listing = subprocess.run(
            ["/usr/bin/gpg", "--batch", "--no-options", "--homedir", home,
             "--with-colons", "--list-keys"],
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=environment, check=False,
        )
    finally:
        shutil.rmtree(home, ignore_errors=True)
    if exported.returncode != 0 or not exported.stdout.strip():
        raise CaseFailed(f"exporting the unpinned test key failed: {text(exported.stderr).strip()}")
    if listing.returncode != 0:
        raise CaseFailed(f"listing the unpinned test key failed: {text(listing.stderr).strip()}")
    primary = False
    fingerprints = []
    for row in text(listing.stdout).splitlines():
        if row.startswith("pub:"):
            primary = True
        elif row.startswith("sub:"):
            primary = False
        elif row.startswith("fpr:") and primary:
            fingerprints.append(row.split(":")[9])
            primary = False
    if len(fingerprints) != 1:
        raise CaseFailed(f"the unpinned test key listed fingerprints {fingerprints}")
    return exported.stdout, fingerprints[0]


def keyring_fingerprints(case):
    """The primary key fingerprints gpg lists in /etc/home-server/gnupg, or a case failure."""
    process = subprocess.run(
        ["/usr/bin/gpg", "--homedir", CONFIG_DIR + "/gnupg", "--with-colons", "--list-keys"],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        check=False,
    )
    if process.returncode != 0:
        case.fail(f"gpg --list-keys exited {process.returncode}: {text(process.stderr).strip()}")
    fingerprints = []
    primary = False
    for row in text(process.stdout).splitlines():
        if row.startswith("pub:"):
            primary = True
        elif row.startswith("sub:"):
            primary = False
        elif row.startswith("fpr:") and primary:
            fingerprints.append(row.split(":")[9])
            primary = False
    return fingerprints


def keyring_secret_fingerprints(case):
    """The primary secret-key fingerprints gpg lists in /etc/home-server/gnupg, or a case failure."""
    process = subprocess.run(
        ["/usr/bin/gpg", "--batch", "--homedir", CONFIG_DIR + "/gnupg", "--with-colons",
         "--list-secret-keys"],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        check=False,
    )
    if process.returncode != 0:
        case.fail(f"gpg --list-secret-keys exited {process.returncode}: {text(process.stderr).strip()}")
    fingerprints = []
    primary = False
    for row in text(process.stdout).splitlines():
        if row.startswith("sec:"):
            primary = True
        elif row.startswith("ssb:"):
            primary = False
        elif row.startswith("fpr:") and primary:
            fingerprints.append(row.split(":")[9])
            primary = False
    return fingerprints


# --- The cases, in converge.yml's order before #64. ---


def nonroot():
    case = Case("nonroot")
    case.remove(*FIRST_DIRS)
    rc, output = case.run_argv(["/usr/local/bin/python3", "-c", NONROOT_CODE])
    case.save("rc", rc)
    case.save("out", output)
    case.save("pull-env.exists", os.path.lexists(PULL_ENV))


def no_pull():
    case = Case("no-pull")
    case.remove(*FIRST_DIRS)
    case.mkdir(CONFIG_DIR)
    case.write(AGE_KEY, "changeme\n", 0o400)
    before = stat_of(AGE_KEY)
    before_checksum = case.checksum(AGE_KEY)
    case.clear_logs(*ALL_LOGS, "pull.env.at-run")
    case.run(env=UTF8_LOCALE, check=True)
    after = stat_of(AGE_KEY)
    after_checksum = case.checksum(AGE_KEY)
    for path in [PULL_ENV, AGE_KEY]:
        case.snapshot(path)
    case.snapshot_logs("cmd.log", "systemd-run.log", "ansible-pull.log")
    case.save("age-key.sha256.before", before_checksum)
    case.save("age-key.sha256.after", after_checksum)
    case.save("age-key.mtime.unchanged", before["mtime"] == after["mtime"])
    case.save("restore-pending.exists", os.path.lexists(CONFIG_DIR + "/restore-pending"))


def host_only():
    case = Case("host-only")
    case.remove(*FIRST_DIRS)
    case.mkdir(CONFIG_DIR)
    case.write(AGE_KEY, "changeme\n", 0o400)
    case.run(check=True)
    case.clear_logs("systemd-run.log", "systemd-run.marker", "ansible-pull.log", "pull.env.at-run")
    case.run("--pull", "--host-only", check=True)
    case.snapshot(PULL_ENV)
    case.snapshot(CONFIG_DIR + "/restore-pending")
    case.snapshot_logs("systemd-run.log", "systemd-run.marker", "pull.env.at-run", "ansible-pull.log")


def pull():
    case = Case("pull")
    case.remove(*FIRST_DIRS)
    case.mkdir(CONFIG_DIR)
    case.write(AGE_KEY, "changeme\n", 0o400)
    case.run(env=UTF8_LOCALE, check=True)
    case.clear_logs(*ALL_LOGS, "pull.env.at-run")
    case.run("--pull", env=UTF8_LOCALE, check=True)
    case.snapshot(PULL_ENV)
    case.snapshot_logs("cmd.log", "systemd-run.log", "systemd-run.marker", "pull.env.at-run", "ansible-pull.log")


def no_key():
    case = Case("no-key")
    case.remove(*HOME_DIRS)
    case.clear_logs(*ALL_LOGS)
    rc, output = case.run(stdin="AGE-SECRET-KEY-FROM-STDIN\n")
    key = stat_of(AGE_KEY)
    case.save("age-key.exists", key["exists"])
    case.save("rc", rc)
    case.save("out", output)
    case.save("age-key.stat", line(key["exists"], key["isreg"], key["isdir"], key["uid"], key["gid"], key["mode"]))
    content = b""
    if key["exists"]:
        try:
            with open(AGE_KEY, "rb") as handle:
                content = handle.read()
        except OSError:
            content = b""
    case.save("age.key", content)
    case.save("etc-home-server.entries", case.entries(CONFIG_DIR))
    leaked = False
    for folder, _, files in os.walk(CONFIG_DIR):
        for name in files:
            path = os.path.join(folder, name)
            if stat.S_ISREG(os.lstat(path).st_mode):
                with open(path, "rb") as handle:
                    leaked = leaked or b"AGE-SECRET-KEY-FROM-STDIN" in handle.read()
    case.save("stdin-leaked", leaked)
    case.snapshot_logs("cmd.log", "systemd-run.log", "ansible-pull.log", "git-verify.log")
    for path, name in [
        ("/etc/home-server", "etc-home-server"),
        ("/var/lib/home-server", "var-lib-home-server"),
        ("/var/lib/home-server/checkout", "checkout"),
        ("/opt/home-server", "opt-home-server"),
    ]:
        case.save("modes/" + name, case.modes_line(path))
    keyring = stat_of(CONFIG_DIR + "/gnupg")
    case.save("gnupg.stat",
              line(keyring["exists"], keyring["isdir"], keyring["uid"], keyring["gid"], keyring["mode"]))
    case.save("gnupg.fingerprints", " ".join(keyring_fingerprints(case)))
    stamp = "/var/lib/home-server/requirements.sha256"
    stamp_info = stat_of(stamp)
    case.save("requirements.sha256.stat",
              line(stamp_info["exists"], stamp_info["isreg"], stamp_info["uid"],
                   stamp_info["gid"], stamp_info["mode"]))
    case.snapshot(stamp, "requirements.sha256")


def sops_yaml_case(name, sops_text):
    """A first step whose checkout's .sops.yaml lists the instance's public key, or does not (issue #158)."""
    case = Case(name)
    case.remove(*HOME_DIRS, SOPS)
    case.mkdir(CONFIG_DIR)
    case.write(AGE_KEY, KEY_WITH_COMMENT, 0o400)
    case.mkdir("/var/lib/home-server", 0o755)
    checkout = "/var/lib/home-server/checkout"
    case.mkdir(checkout, 0o700)
    case.mkdir(checkout + "/.git", 0o700)
    case.mkdir(checkout + "/bootstrap", 0o755)
    case.mkdir(checkout + "/roles/pull/files", 0o755)
    for fixture, target in [("requirements.yml", checkout + "/requirements.yml"),
                            ("requirements-host.txt", checkout + "/bootstrap/requirements-host.txt")]:
        with open(FIXTURES_DIR + "/" + fixture, "rb") as handle:
            case.write(target, handle.read(), 0o644)
    copy_fixture_keys(case, checkout)
    case.write(checkout + "/.sops.yaml", sops_text, 0o644)
    case.clear_logs(*ALL_LOGS)
    rc, output = case.run()
    case.save("rc", rc)
    case.save("out", output)
    case.snapshot_logs("cmd.log", "systemd-run.log", "ansible-pull.log")


def key_rerun():
    case = Case("key-rerun")
    case.remove(*HOME_DIRS, SOPS)
    case.mkdir(CONFIG_DIR)
    case.write(AGE_KEY, KEY_WITH_COMMENT, 0o400)
    case.write(AGE_KEY + ".tmp", "leftover temporary key\n", 0o400)
    case.clear_logs("cmd.log", "systemd-run.log", "ansible-pull.log")
    rc, output = case.run()
    case.save("rc", rc)
    case.save("out", output)
    case.snapshot(AGE_KEY)
    case.snapshot_logs("systemd-run.log", "ansible-pull.log")
    case.save("age-key-tmp.exists", os.path.lexists(AGE_KEY + ".tmp"))
    case.save("etc-home-server.entries", case.entries(CONFIG_DIR))


def refused_ref(name, pull_env, cleared, snapshots):
    """A pre-seeded pull.env the first step refuses (tag-ref, short-ref, noncanonical-ref)."""
    case = Case(name)
    case.remove(*HOME_DIRS)
    case.mkdir(CONFIG_DIR)
    case.write(PULL_ENV, pull_env, 0o644)
    case.clear_logs(*cleared)
    rc, output = case.run()
    case.save("rc", rc)
    case.save("out", output)
    case.snapshot_logs(*snapshots)


def grammar_case(spec, seeds):
    """A whole-file pull.env grammar or byte allowlist case (tasks/grammar_case.yml before #64)."""
    case = Case(spec["name"])
    case.remove(*HOME_DIRS)
    case.mkdir(CONFIG_DIR)
    if "content" in spec:
        case.write(PULL_ENV, spec["content"], 0o644)
    else:
        case.write(PULL_ENV, base64.b64decode(spec["content_b64"]), 0o644)
    seeds[spec["name"]] = read_b64(PULL_ENV)
    before = case.checksum(PULL_ENV)
    case.clear_logs(*ALL_LOGS)
    rc, output = case.run()
    case.save("rc", rc)
    case.save("out", output)
    after = case.checksum(PULL_ENV)
    case.save("pull-env.sha256.before", before)
    case.save("pull-env.sha256.after", after)
    case.snapshot_logs("cmd.log", "systemd-run.log")


def size_case(spec, seeds):
    """A valid pull.env padded with one comment line to exactly spec["size"] bytes (tasks/size_case.yml)."""
    case = Case(spec["name"])
    case.remove(*HOME_DIRS)
    case.mkdir(CONFIG_DIR)
    size = int(spec["size"])
    base = (
        b"HOME_SERVER_REPO=https://example.com/example/home-server.git\n"
        b"HOME_SERVER_REF=main\n"
        b"HOME_SERVER_PLAYBOOK=playbooks/site.yml\n"
    )
    body = base + b"#" + b"a" * (size - len(base) - 2) + b"\n"
    if len(body) != size:
        case.fail(f"the padded pull.env is {len(body)} bytes, not {size}")
    # Written as the scenario's Python seed wrote it: a plain new file, with the umask's mode.
    with open(PULL_ENV, "wb") as handle:
        handle.write(body)
    seeds[spec["name"]] = read_b64(PULL_ENV)
    before = case.checksum(PULL_ENV)
    case.clear_logs(*ALL_LOGS)
    rc, output = case.run()
    case.save("rc", rc)
    case.save("out", output)
    after = case.checksum(PULL_ENV)
    case.save("pull-env.sha256.before", before)
    case.save("pull-env.sha256.after", after)
    case.snapshot_logs("cmd.log", "systemd-run.log")


def seeded_first_step(name, pull_env, seeds, logs, snapshots):
    """A seeded pull.env run through the first step (empty-ref-first-step, comment-blank, no-final-lf)."""
    case = Case(name)
    case.remove(*HOME_DIRS)
    case.mkdir(CONFIG_DIR)
    case.write(PULL_ENV, pull_env, 0o644)
    seeds[name] = read_b64(PULL_ENV)
    case.clear_logs(*logs)
    rc, output = case.run()
    case.save("rc", rc)
    case.save("out", output)
    for path in snapshots:
        case.snapshot(path)


def missing_env_case(spec):
    """--pull after a good first step with one required line deleted (tasks/pull_missing_env_case.yml)."""
    case = Case(spec["name"])
    case.remove(*HOME_DIRS)
    case.mkdir(CONFIG_DIR)
    case.run(check=True)
    case.delete_lines(PULL_ENV, "^" + spec["env_name"] + "=")
    before = case.checksum(PULL_ENV)
    case.clear_logs("cmd.log", "systemd-run.log", "ansible-pull.log")
    rc, output = case.run("--pull")
    after = case.checksum(PULL_ENV)
    case.save("rc", rc)
    case.save("out", output)
    case.save("pull-env.sha256.before", before)
    case.save("pull-env.sha256.after", after)
    case.snapshot_logs("cmd.log", "systemd-run.log")


def pull_key_case(spec):
    """--pull after a good first step with the age key removed or widened (tasks/pull_key_case.yml)."""
    case = Case(spec["name"])
    case.remove(*HOME_DIRS, SOPS)
    case.mkdir(CONFIG_DIR)
    case.write(AGE_KEY, KEY_WITH_COMMENT, 0o400)
    case.run(check=True)
    if spec["kind"] == "missing":
        case.remove(AGE_KEY)
    if spec["kind"] == "mode":
        os.chown(AGE_KEY, 0, 0)
        os.chmod(AGE_KEY, 0o644)
    case.clear_logs(*ALL_LOGS)
    rc, output = case.run("--pull")
    case.save("rc", rc)
    case.save("out", output)
    case.snapshot_logs("systemd-run.log", "ansible-pull.log")


def empty_ref(pull_env, seeds):
    """An empty HOME_SERVER_REF seeded after a good first step: --pull refuses it."""
    case = Case("empty-ref")
    case.remove(*HOME_DIRS)
    case.mkdir(CONFIG_DIR)
    case.run(check=True)
    case.write(PULL_ENV, pull_env, 0o644)
    seeds["empty-ref"] = read_b64(PULL_ENV)
    case.clear_logs(*ALL_LOGS)
    rc, output = case.run("--pull")
    case.save("rc", rc)
    case.save("out", output)
    case.snapshot_logs("cmd.log", "systemd-run.log")


def pinned():
    case = Case("pinned")
    case.remove(*HOME_DIRS)
    case.mkdir(CONFIG_DIR)
    case.write(AGE_KEY, "changeme\n", 0o400)
    case.write(
        PULL_ENV,
        "HOME_SERVER_REPO=https://example.com/old/home-server.git\n"
        "HOME_SERVER_REF=0123456789abcdef0123456789abcdef01234567\n"
        "HOME_SERVER_PLAYBOOK=playbooks/host.yml\n",
        0o644,
    )
    case.clear_logs("cmd.log", "systemd-run.log")
    case.run(check=True)
    case.snapshot(PULL_ENV)
    case.snapshot_logs("cmd.log")


def sops_case(spec):
    """The first step's sops install against the case's /usr/local/bin/sops (tasks/sops_case.yml)."""
    case = Case(spec["name"])
    case.remove(*HOME_DIRS, SOPS)
    case.mkdir(CONFIG_DIR)
    kind = spec.get("kind", "")
    if kind == "directory":
        case.mkdir(SOPS, 0o755)
    if kind == "symlink":
        case.link(FIXTURES_DIR + "/sops", SOPS)
    if kind == "file":
        with open(FIXTURES_DIR + "/sops", "rb") as handle:
            case.write(SOPS, handle.read(), int(spec.get("mode", "0755"), 8),
                       spec.get("owner", "root"), spec.get("group", "root"))
    case.write(AGE_KEY, "changeme\n", 0o400)
    before = stat_of(SOPS)
    case.clear_logs(*ALL_LOGS)
    rc, output = case.run(env={"BOOTSTRAP_TEST_BAD_CHECKSUM": "1" if spec.get("bad_checksum") else "0"})
    after = stat_of(SOPS)
    case.save("sops.islnk", after["islnk"])
    case.save("rc", rc)
    case.save("out", output)
    case.save("sops.exists", after["exists"])
    case.save("sops.stat", line(after["exists"], after["isreg"], after["uid"], after["gid"], after["mode"]))
    case.save("sops.sha256.before", before["checksum"])
    case.save("sops.sha256.after", after["checksum"])
    case.snapshot_logs("cmd.log", "systemd-run.log", "ansible-pull.log")


def invalid_key_case(spec):
    """An invalid age key or configuration folder the first step refuses (tasks/invalid_key_case.yml)."""
    case = Case(spec["name"])
    case.remove(*HOME_DIRS, SOPS)
    dir_kind = spec.get("dir_kind", "directory")
    target = FIXTURES_DIR + "/config-dir-target"
    if dir_kind == "symlink":
        case.remove(target)
        case.mkdir(target)
    if dir_kind == "directory":
        case.mkdir(CONFIG_DIR, int(spec.get("dir_mode", "0700"), 8))
    if dir_kind == "symlink":
        case.link(target, CONFIG_DIR)
    kind = spec.get("kind", "file")
    if kind == "directory":
        case.mkdir(AGE_KEY)
    if kind == "symlink":
        case.write(FIXTURES_DIR + "/age-key-target", "changeme\n", 0o400)
        case.link(FIXTURES_DIR + "/age-key-target", AGE_KEY)
    if kind == "file":
        case.write(AGE_KEY, "changeme\n", int(spec.get("mode", "0400"), 8),
                   spec.get("owner", "root"), spec.get("group", "root"))

    def key_line():
        key = stat_of(AGE_KEY)
        return line(key["exists"], key["isreg"], key["isdir"], key["islnk"], key["uid"], key["gid"], key["mode"],
                    key["checksum"])

    def dir_line():
        folder = stat_of(CONFIG_DIR)
        return line(folder["exists"], folder["isdir"], folder["islnk"], folder["uid"], folder["gid"],
                    folder["mode"])

    case.save("age-key.before", key_line())
    case.save("etc-home-server.before", dir_line())
    case.clear_logs(*ALL_LOGS)
    rc, output = case.run()
    case.save("age-key.after", key_line())
    case.save("etc-home-server.after", dir_line())
    case.save("rc", rc)
    case.save("out", output)
    case.snapshot_logs("cmd.log", "systemd-run.log", "ansible-pull.log")


def config_dir_pull_env_case(spec):
    """A wrong /etc/home-server with a refusable pull.env in it (tasks/config_dir_pull_env_case.yml)."""
    case = Case(spec["name"])
    case.remove(*HOME_DIRS, SOPS)
    case.mkdir(CONFIG_DIR)
    if spec["run"] == "pull":
        case.write(AGE_KEY, KEY_WITH_COMMENT, 0o400)
        case.run(check=True)
    case.mkdir(CONFIG_DIR, int(spec["dir_mode"], 8), spec["dir_owner"], spec["dir_owner"])
    case.write(PULL_ENV, "HOME_SERVER_REF=v1.2.3\n", 0o644)
    before = case.checksum(PULL_ENV)
    case.clear_logs(*ALL_LOGS)
    rc, output = case.run(*(["--pull"] if spec["run"] == "pull" else []))
    case.save("rc", rc)
    case.save("out", output)
    after = case.checksum(PULL_ENV)
    case.save("pull-env.sha256.before", before)
    case.save("pull-env.sha256.after", after)
    case.snapshot_logs("cmd.log", "systemd-run.log", "ansible-pull.log")


def verify_key_checkout_case(name):
    """A pre-seeded checkout and age key for a first step that reaches the commit-signing key check."""
    case = Case(name)
    case.remove(*HOME_DIRS, SOPS)
    case.mkdir(CONFIG_DIR)
    case.write(AGE_KEY, "changeme\n", 0o400)
    case.mkdir("/var/lib/home-server", 0o755)
    checkout = "/var/lib/home-server/checkout"
    case.mkdir(checkout, 0o700)
    case.mkdir(checkout + "/.git", 0o700)
    case.mkdir(checkout + "/bootstrap", 0o755)
    case.mkdir(checkout + "/roles/pull/files", 0o755)
    for fixture, target in [("requirements.yml", checkout + "/requirements.yml"),
                            ("requirements-host.txt", checkout + "/bootstrap/requirements-host.txt")]:
        with open(FIXTURES_DIR + "/" + fixture, "rb") as handle:
            case.write(target, handle.read(), 0o644)
    return case, checkout


def finish_verify_key_case(case):
    case.save("gnupg.exists", stat_of(CONFIG_DIR + "/gnupg")["exists"])
    case.save("etc-home-server.entries", case.entries(CONFIG_DIR))
    case.snapshot_logs("cmd.log", "systemd-run.log", "ansible-pull.log")


def unpinned_verify_key_case():
    """The first step against a checkout holding the pinned key plus a generated unpinned one."""
    case, checkout = verify_key_checkout_case("verify-unpinned-key")
    copy_fixture_keys(case, checkout)
    extra_key, fingerprint = generate_unpinned_key()
    case.write(checkout + "/roles/pull/files/unpinned.asc", extra_key, 0o644)
    case.save("unpinned.fingerprint", fingerprint)
    case.clear_logs(*ALL_LOGS)
    rc, output = case.run()
    case.save("rc", rc)
    case.save("out", output)
    finish_verify_key_case(case)


def no_verify_key_file_case():
    """The first step against a checkout with no *.asc key file in roles/pull/files."""
    case, _ = verify_key_checkout_case("verify-no-key-file")
    case.clear_logs(*ALL_LOGS)
    rc, output = case.run()
    case.save("rc", rc)
    case.save("out", output)
    finish_verify_key_case(case)


def secret_verify_key_case():
    """The first step against a checkout holding the pinned key plus a generated secret-key file."""
    case, checkout = verify_key_checkout_case("verify-secret-key")
    copy_fixture_keys(case, checkout)
    secret_key, fingerprint = generate_unpinned_key(export_secret=True)
    case.write(checkout + "/roles/pull/files/secret.asc", secret_key, 0o644)
    case.save("secret.fingerprint", fingerprint)
    case.clear_logs(*ALL_LOGS)
    rc, output = case.run()
    case.save("rc", rc)
    case.save("out", output)
    finish_verify_key_case(case)


def no_key_in_key_file_case():
    """The first step against a checkout adding a valid .asc file that holds no key."""
    case, checkout = verify_key_checkout_case("verify-key-file-no-key")
    copy_fixture_keys(case, checkout)
    case.write(checkout + "/roles/pull/files/empty.asc", no_key_armored_file(), 0o644)
    case.clear_logs(*ALL_LOGS)
    rc, output = case.run()
    case.save("rc", rc)
    case.save("out", output)
    finish_verify_key_case(case)


def unverified_commit_case():
    """The first step against a checkout whose HEAD does not verify: nothing is installed from it."""
    case, checkout = verify_key_checkout_case("verify-unverified-commit")
    copy_fixture_keys(case, checkout)
    case.clear_logs(*ALL_LOGS)
    rc, output = case.run(env={"BOOTSTRAP_TEST_GIT_VERIFY_COMMIT_FAIL": "1"})
    case.save("rc", rc)
    case.save("out", output)
    case.snapshot_logs("cmd.log", "git-verify.log")
    finish_verify_key_case(case)


def key_deletion_case():
    """The first step over a keyring that already holds an unpinned key: only the pinned keys remain."""
    case, checkout = verify_key_checkout_case("verify-key-deletion")
    copy_fixture_keys(case, checkout)
    extra_key, fingerprint = generate_unpinned_key()
    case.mkdir(CONFIG_DIR + "/gnupg", 0o700)
    imported = subprocess.run(
        ["/usr/bin/gpg", "--batch", "--no-options", "--homedir", CONFIG_DIR + "/gnupg", "--import"],
        input=extra_key, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        env=dict(os.environ, LC_ALL="C"), check=False,
    )
    if imported.returncode != 0:
        raise CaseFailed(f"importing the throwaway key failed: {text(imported.stderr).strip()}")
    case.save("seeded.fingerprint", fingerprint)
    case.save("seeded.before", " ".join(keyring_fingerprints(case)))
    case.clear_logs(*ALL_LOGS)
    rc, output = case.run()
    case.save("rc", rc)
    case.save("out", output)
    case.save("gnupg.fingerprints", " ".join(keyring_fingerprints(case)))
    finish_verify_key_case(case)


def secret_key_in_keyring_case():
    """The first step over an existing keyring holding a throwaway secret key: refused, keyring unchanged."""
    case, checkout = verify_key_checkout_case("verify-keyring-secret-key")
    copy_fixture_keys(case, checkout)
    secret_key, fingerprint = generate_unpinned_key(export_secret=True)
    case.mkdir(CONFIG_DIR + "/gnupg", 0o700)
    imported = subprocess.run(
        ["/usr/bin/gpg", "--batch", "--no-options", "--homedir", CONFIG_DIR + "/gnupg", "--import"],
        input=secret_key, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        env=dict(os.environ, LC_ALL="C"), check=False,
    )
    if imported.returncode != 0:
        raise CaseFailed(f"importing the throwaway secret key failed: {text(imported.stderr).strip()}")
    case.save("seeded.fingerprint", fingerprint)
    case.save("gnupg.fingerprints.before", " ".join(keyring_fingerprints(case)))
    case.save("gnupg.secret-fingerprints.before", " ".join(keyring_secret_fingerprints(case)))
    case.clear_logs(*ALL_LOGS)
    rc, output = case.run()
    case.save("rc", rc)
    case.save("out", output)
    case.save("gnupg.fingerprints.after", " ".join(keyring_fingerprints(case)))
    case.save("gnupg.secret-fingerprints.after", " ".join(keyring_secret_fingerprints(case)))
    finish_verify_key_case(case)


def key_rerun_no_comment():
    """A repeated first step with a key lacking its public key comment (tasks/key_rerun_no_comment_case.yml)."""
    case = Case("key-rerun-no-comment")
    case.remove(*HOME_DIRS, SOPS)
    case.mkdir(CONFIG_DIR)
    case.write(AGE_KEY, "# created: 2000-01-01T00:00:00Z\nAGE-SECRET-KEY-PLACEHOLDER\n", 0o400)
    before = case.checksum(AGE_KEY)
    case.clear_logs(*ALL_LOGS)
    rc, output = case.run()
    after = case.checksum(AGE_KEY)
    case.save("rc", rc)
    case.save("out", output)
    case.save("age-key.sha256.before", before)
    case.save("age-key.sha256.after", after)
    case.snapshot_logs("cmd.log", "systemd-run.log", "ansible-pull.log")
    case.snapshot(AGE_KEY)


def age_keygen_failure():
    """A failing age-keygen, then the next run (tasks/age_keygen_fail_case.yml)."""
    case = Case("age-keygen-failure")
    case.remove(*HOME_DIRS, SOPS)
    case.clear_logs(*ALL_LOGS)
    rc, output = case.run(env={"BOOTSTRAP_TEST_FAIL_AGE_KEYGEN": "1"})
    exists = stat_of(AGE_KEY)["exists"]
    case.save("etc-home-server.entries", case.entries(CONFIG_DIR))
    case.save("rc", rc)
    case.save("out", output)
    case.save("age-key.exists", exists)
    case.snapshot_logs("cmd.log", "systemd-run.log", "ansible-pull.log")
    case.mkdir(CONFIG_DIR)
    case.clear_logs(*ALL_LOGS)
    rc, output = case.run()
    key = stat_of(AGE_KEY)
    case.save("next-rc", rc)
    case.save("next-out", output)
    case.save("next-age-key.stat", line(key["exists"], key["isreg"], key["uid"], key["gid"], key["mode"]))
    case.snapshot(AGE_KEY, "next-age.key")
    case.snapshot_logs("cmd.log", "systemd-run.log", "ansible-pull.log", prefix="next-")


def age_keygen_derive_failure():
    """An existing key age-keygen -y cannot read (tasks/age_keygen_derive_fail_case.yml)."""
    case = Case("age-keygen-derive-failure")
    case.remove(*HOME_DIRS, SOPS)
    case.mkdir(CONFIG_DIR)
    case.write(AGE_KEY, KEY_WITH_COMMENT, 0o400)
    before = case.checksum(AGE_KEY)
    case.clear_logs(*ALL_LOGS)
    rc, output = case.run(env={"BOOTSTRAP_TEST_FAIL_AGE_KEYGEN_Y": "1"})
    after = checksum(AGE_KEY) or ""
    case.save("rc", rc)
    case.save("out", output)
    case.save("age-key.sha256.before", before)
    case.save("age-key.sha256.after", after)
    case.save("etc-home-server.entries", case.entries(CONFIG_DIR))
    case.snapshot_logs("cmd.log", "systemd-run.log", "ansible-pull.log")


def main():
    with open(sys.argv[1], encoding="utf-8") as handle:
        spec = json.load(handle)
    seeds = {}
    try:
        nonroot()
        no_pull()
        host_only()
        pull()
        no_key()
        key_rerun()
        sops_yaml_case("sops-registered", SOPS_REGISTERED)
        sops_yaml_case("sops-registered-comma", SOPS_COMMA)
        sops_yaml_case("sops-registered-comma-space", SOPS_COMMA_SPACE)
        sops_yaml_case("sops-registered-list-item", SOPS_LIST_ITEM)
        sops_yaml_case("sops-not-registered", SOPS_NOT_REGISTERED)
        sops_yaml_case("sops-trailing-comment", SOPS_TRAILING_COMMENT)
        sops_yaml_case("sops-key-joined-hash", SOPS_KEY_JOINED_HASH)
        sops_yaml_case("sops-key-hyphen-prefixed", SOPS_KEY_HYPHEN_PREFIXED)
        refused_ref(
            "tag-ref",
            "HOME_SERVER_REPO=https://example.com/old/home-server.git\nHOME_SERVER_REF=v1.2.3\n",
            ["cmd.log", "systemd-run.log", "ansible-pull.log"],
            ["cmd.log", "systemd-run.log"],
        )
        refused_ref(
            "short-ref",
            "HOME_SERVER_REPO=https://example.com/old/home-server.git\nHOME_SERVER_REF=0123456\n",
            ["cmd.log"],
            ["cmd.log"],
        )
        refused_ref(
            "noncanonical-ref",
            "HOME_SERVER_REPO=https://example.com/old/home-server.git\nHOME_SERVER_REF=main\n"
            "HOME_SERVER_REF = v1.2.3\n",
            ["cmd.log", "systemd-run.log"],
            ["cmd.log", "systemd-run.log"],
        )
        for case in spec["grammar_cases"]:
            grammar_case(case, seeds)
        for case in spec["byte_cases"]:
            grammar_case(case, seeds)
        for case in spec["size_cases"]:
            size_case(case, seeds)
        seeded_first_step("empty-ref-first-step", spec["empty_ref_first_step_pull_env"], seeds,
                          ["cmd.log", "systemd-run.log"],
                          [f"{LOG_DIR}/cmd.log", f"{LOG_DIR}/systemd-run.log"])
        seeded_first_step("comment-blank", spec["comment_blank_pull_env"], seeds,
                          ["cmd.log", "systemd-run.log", "ansible-pull.log"],
                          [PULL_ENV, f"{LOG_DIR}/cmd.log", f"{LOG_DIR}/systemd-run.log"])
        seeded_first_step("no-final-lf", spec["no_final_lf_pull_env"], seeds,
                          ["cmd.log", "systemd-run.log", "ansible-pull.log"],
                          [f"{LOG_DIR}/cmd.log"])
        for case in spec["missing_env_cases"]:
            missing_env_case(case)
        for case in spec["pull_key_cases"]:
            pull_key_case(case)
        empty_ref(spec["empty_ref_pull_env"], seeds)
        pinned()
        for case in spec["sops_cases"]:
            sops_case(case)
        for case in spec["invalid_key_cases"]:
            invalid_key_case(case)
        for case in spec["config_dir_pull_env_cases"]:
            config_dir_pull_env_case(case)
        unpinned_verify_key_case()
        no_verify_key_file_case()
        secret_verify_key_case()
        no_key_in_key_file_case()
        unverified_commit_case()
        key_deletion_case()
        secret_key_in_keyring_case()
        key_rerun_no_comment()
        age_keygen_failure()
        age_keygen_derive_failure()
        # The next converge starts as a fresh container would: no sops installed.
        Case.remove(SOPS)
    except CaseFailed as error:
        print(str(error), file=sys.stderr)
        return 1
    except Exception as error:  # pylint: disable=broad-except
        # Anything else (a file the case expected, a mode it could not set) still names its case.
        print(f"case {Case.current}: {type(error).__name__}: {error}", file=sys.stderr)
        return 1
    json.dump({"seeds": seeds}, sys.stdout)
    return 0


if __name__ == "__main__":
    sys.exit(main())
