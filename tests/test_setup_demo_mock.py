"""Execute the real master with offline substitutes for SSH and provisioning commands."""

import os
from pathlib import Path
import shlex
import shutil
import stat
import subprocess
import sys
import tempfile
import termios
import unittest


ROOT = Path(__file__).resolve().parents[1]
DOMAIN = "example.sandbox.test"
OTHER = "second.sandbox.test"
PASSWORD = r"""  quote'" spaces $HOME `literal` \ &  """
REGISTRY_PASSWORD = r"""one'" two $HOME \ &"""
SSH_PASSWORD = r"""ssh '" $HOME \ &"""
AAP_TOKEN = "oauth_Test.42~+/=="
SLACK_URL = "https://example.invalid/hooks/fixture?a=red&b=blue"
AAP_SCRIPTS = [
    "setup-vulnerability-report.py",
    "setup-eda-patch-workflow.py",
    "setup-content-view-promote.py",
    "setup-patch-demo-reset.py",
]
INTERNAL_HOSTS = ("satellite", "node1", "node2", "node3")


def require(condition, message):
    if not condition:
        sys.exit(f"Mock contract violation: {message}")


def mock_event(event):
    with open(os.environ["MOCK_TRACE"], "a") as trace:
        print(event, file=trace)
    if os.environ.get("MOCK_FAIL") == event:
        sys.exit(42)


def config_from(path):
    result = subprocess.check_output(
        ["/bin/bash", "-c", 'set -a; source "$1"; env -0', "bash", path],
        text=True,
    )
    return dict(item.split("=", 1) for item in result.split("\0") if item)


def check_config(path):
    values = config_from(path)
    expected = {
        "BASTION_USER": "student",
        "BASTION_HOST": f"ansible-1.{os.environ['MOCK_DOMAIN']}",
        "BASTION_PORT": "22",
        "SATELLITE_HOST": "satellite",
        "SATELLITE_USER": "ec2-user",
        "NODE1_USER": "ec2-user",
        "NODE1_HOST": "node1",
        "NODE1_HOSTNAME": "node1.example.com",
        "INSIGHTS_INSTALL_HOSTS": "node1 node2 node3",
        "INSIGHTS_REGISTER_HOSTS": "node1 node2",
        "INSIGHTS_SSH_USER": "ec2-user",
        "INSIGHTS_HOST_DOMAIN": "example.com",
    }
    require(all(values.get(name) == value for name, value in expected.items()), "SSH and Insights config")


def check_satellite():
    env = os.environ
    require(env.get("SATELLITE_USERNAME") == "admin", "Satellite API user")
    require(env.get("SATELLITE_PASSWORD") == PASSWORD, "Satellite password round trip")
    require(env.get("SATELLITE_URL") == f"https://satellite.{env['MOCK_DOMAIN']}", "Satellite URL")


def check_aap():
    require(os.environ.get("AAP_URL") == f"https://ansible-1.{os.environ['MOCK_DOMAIN']}", "AAP URL")
    require(os.environ.get("AAP_TOKEN") == AAP_TOKEN, "AAP OAuth token round trip")


def mock_internal_ssh(outer_args, command, home):
    args = shlex.split(command)
    require(args[:2] == ["LC_ALL=C", "ssh"], "consistent OpenSSH diagnostics locale")
    for option in ("CheckHostIP=no", "UpdateHostKeys=no", "ControlPath=none", "VerifyHostKeyDNS=no"):
        require(option in args, f"non-mutating SSH option {option}")
    user, host = args[-2].split("@")
    require(user == "ec2-user" and host in INTERNAL_HOSTS, "Bastion hops target internal SSH users and hosts")
    known_hosts = home / ".ssh/known_hosts"
    existing = known_hosts.read_text()
    registered = any(line.split()[0] == host for line in existing.splitlines())
    if "StrictHostKeyChecking=yes" in args:
        mock_event(f"internal:check:{host}")
        require("BatchMode=yes" in args and "-T" in outer_args, "strict SSH is non-interactive")
        require(args[-1] == "sudo -n bash -s", "the same sudo command used during setup")
        require(sys.stdin.read().strip() == 'test "$(id -u)" = 0', "verify sudo executes as root")
        if os.environ.get("MOCK_CHANGED_HOST") == host:
            sys.exit("WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED!\nHost key verification failed.")
        if not registered:
            if os.environ.get("MOCK_PADDED_SSH_DIAGNOSTIC") == host:
                sys.stderr.write(
                    "\r\nWARNING: connection is not using a post-quantum key exchange algorithm.\r\n"
                    f"\r\n\x1b[0mNo ED25519 host key is known for {host} and you have requested strict checking."
                    "\x1b[0m \t\r\n\r\nHost key verification failed.\r\n"
                )
                sys.exit(255)
            sys.exit(f"No ED25519 host key is known for {host} and you have requested strict checking.\n"
                     "Host key verification failed.")
        if os.environ.get("MOCK_SUDO_DENIED") == host:
            sys.exit("sudo: a password is required")
    else:
        mock_event(f"internal:confirm:{host}")
        require("StrictHostKeyChecking=ask" in args and "BatchMode=no" in args and "-tt" in outer_args,
                "use an interactive OpenSSH host key prompt")
        require(not registered, "only unregistered keys can be confirmed")
        require("PreferredAuthentications=publickey" in args and "NumberOfPasswordPrompts=0" in args,
                "no password prompt for the nested SSH session")
        require(args[-1] == "true", "the confirmation connection runs no privileged command")
        if sys.stdin.readline().strip() != "yes":
            sys.exit("Host key verification failed.")
        with known_hosts.open("a") as output:
            output.write(f"{host} ssh-ed25519 fixture-confirmed-key\n")


def mock_lightspeed_ssh(remote):
    if "iop-cvemap-download.service" in remote:
        # Execute exactly the Satellite command, including any shell fallback.
        script = remote.split("<<'REMOTE_END'\n", 1)[1].rsplit("\nREMOTE_END", 1)[0]
        sys.exit(subprocess.run(["/bin/bash", "-c", script]).returncode)
    if "satellite-installer" in remote:
        require(False, "Lightspeed installer ran despite the installed containers")
    if "FQDN=$(hostname -f)" in remote:
        print("DNS_OK")
    elif "podman pull" in remote:
        print("AUTH_OK")
    elif "echo 'INSTALLED'" in remote:
        mock_event("lightspeed:iop-present")
        print("INSTALLED")
    elif "podman logs" in remote:
        print("IDLE")
    elif "systemctl start iop-service-vuln-vmaas-sync.service" in remote:
        mock_event("lightspeed:vmaas-start")
    elif "systemctl show -p ActiveState iop-service-vuln-vmaas-sync.service" in remote:
        print("inactive")
    elif "systemctl show -p Result iop-service-vuln-vmaas-sync.service" in remote:
        print("RESULT:success:EXIT:0")
    elif "journalctl -u iop-service-vuln-vmaas-sync.service" in remote:
        print("CVE:60000:REPO:0:META:1:FIN:1")
    elif "echo 'SSH OK'" in remote:
        print("SSH OK")
    elif "id -u" in remote:
        print("0")
    elif "rpm -q insights-client" in remote:
        print("insights-client-fixture")
    elif "insights-client --status" in remote:
        print("System is registered")
    elif "hammer host set-parameter" in remote or "\ninsights-client\n" in remote:
        return
    elif "podman ps" in remote:
        print("7")
    else:
        require(False, "unexpected Lightspeed remote command")


def mock_cvemap_systemctl(args):
    require("iop-cvemap-download.service" in args, "mock only the CVE map unit")
    mock_event(f"lightspeed:cvemap:{args[0]}")
    scenario = os.environ.get("MOCK_CVEMAP", "success")
    if args[0] == "start":
        if scenario == "start-error":
            sys.exit("Could not contact the service manager")
    elif args[0] == "is-active":
        print("inactive")
        sys.exit(3)
    elif args[0] == "show":
        if scenario == "query-error" and "ActiveState" in args:
            print("inactive")
            sys.exit("Could not read service properties")
        if "ActiveState" in args:
            require("--value" in args, "read ActiveState as a value")
            print("failed" if scenario == "failed" else "inactive")
        elif "Result" in args and "ExecMainStatus" in args:
            print("ExecMainStatus=1" if scenario in ("failed", "bad-status") else "ExecMainStatus=0")
            print("Result=exit-code" if scenario in ("failed", "bad-result") else "Result=success")
            if scenario == "details-error":
                sys.exit("Could not read service result")
        else:
            require(False, "unexpected systemctl property request")
    else:
        require(False, "unexpected systemctl command")


def mock_ssh(args):
    require(len(args) > 1, "SSH arguments")
    host, command = (args[-3], "bash -s") if args[-2:] == ["bash", "-s"] else args[-2:]
    domain = os.environ["MOCK_DOMAIN"]
    require(host == f"student@ansible-1.{domain}", "Bastion target")
    home = Path(os.environ["MOCK_REMOTE"]) / domain
    if command == "bash -s" and os.environ.get("MOCK_COMPONENT") == "lightspeed-setup":
        mock_lightspeed_ssh(sys.stdin.read())
        return
    if os.environ.get("MOCK_COMPONENT") == "patch-verify":
        remote = sys.stdin.read()
        for option in ("StrictHostKeyChecking=yes", "UpdateHostKeys=no", "CheckHostIP=no"):
            require(option in remote and option in args, f"read-only SSH option {option}")
        if "organization list" in remote:
            print('[{"Name":"Default Organization","Id":12}]')
        elif "content-view list" in remote:
            name = "RHEL7-Patch-Demo" if "RHEL7-Patch-Demo" in remote else "RHEL7"
            print(f'[{{"Name":"{name}","Content View ID":34}}]')
        elif "host list" in remote:
            name = "node1.example.com" if "node1.example.com" in remote else "node2.example.com"
            print(f'[{{"Name":"{name}","Id":56}}]')
        elif "rpm -q" in remote:
            print("curl-7.29.0-59.el7_9.1.x86_64")
        elif "erratum list" in remote:
            print('[]' if "--errata-restrict-installable true" in remote else '[{"Errata ID":"RHSA-2023:7743"}]')
        else:
            require(False, "patch verify attempted an unexpected remote command")
        mock_event("patch-read")
        return
    if command == "true":
        mock_event("ssh:connect")
        if os.environ.get("MOCK_SSH_PASSWORD") == "1" and not (home / "key-installed").exists():
            sys.exit(255)
        return
    for option in ("StrictHostKeyChecking=yes", "UpdateHostKeys=no", "CheckHostIP=no"):
        require(option in args, f"read-only Bastion SSH option {option}")
    if command.startswith("LC_ALL=C ssh "):
        mock_internal_ssh(args, command, home)
    elif command.startswith("getent ahostsv4 satellite"):
        mock_event("ssh:satellite-address")
        print("192.0.2.17")
    elif "cmp -s" in command or "mv -fT" in command:
        mock_event("eda:credentials:read" if "cmp -s" in command else "eda:credentials:write")
        result = subprocess.run(["/bin/bash", "-c", command], env={**os.environ, "HOME": str(home)})
        sys.exit(result.returncode)
    elif command.startswith('"$HOME/eda-demo/manage-rulebook.sh" '):
        action = command.rsplit(" ", 1)[-1]
        mock_event(f"eda:{action}")
        saved = config_from(home / "eda-demo/credentials.env")
        require(saved.get("AAP_TOKEN") == AAP_TOKEN, "EDA file holds the AAP token")
        require(len(saved.get("WEBHOOK_TOKEN", "")) == 64, "EDA file holds the generated Webhook token")
        if action == "start":
            (home / "eda-demo/running").touch()
        else:
            sys.exit(0 if (home / "eda-demo/running").is_file() else 1)
    else:
        require(False, "unrecognized SSH command")


def mock_command(command, args):
    env = os.environ
    if command == "ssh":
        mock_ssh(args)
    elif command == "systemctl":
        mock_cvemap_systemctl(args)
    elif command == "sleep":
        mock_event("lightspeed:sleep")
    elif command == "stat":
        print(f"{stat.S_IMODE(os.stat(args[-1]).st_mode):o}")
    elif command == "mv":
        src, dest = map(Path, args[-2:])
        if dest.name == "phase":
            mock_event(f"record:{src.read_text().strip()}")
        os.replace(src, dest)
    elif command == "openssl":
        mock_event("openssl")
        # A different value for each newly initialized test environment.
        print(("a" if env["MOCK_DOMAIN"] == DOMAIN else "b") * 64)
    elif command == "nohup":
        require(env.get("EDA_CONTROLLER_TOKEN") == AAP_TOKEN, "actual manager uses its saved AAP token")
        require(env.get("webhook_token") == "a" * 64, "actual manager uses its saved event token")
        require(all(AAP_TOKEN not in arg and "a" * 64 not in arg for arg in args), "EDA tokens stay out of argv")
        (Path(env["HOME"]) / "listener").write_text(str(os.getpid()))
    elif command in ("ps", "ss"):
        listener = Path(env["HOME"]) / "listener"
        if listener.is_file():
            pid = listener.read_text()
            if command == "ps":
                if args[1] != pid:
                    sys.exit(1)
                print(f"ansible-rulebook {Path(env['HOME']) / 'eda-demo/satellite-promote.yml'}")
            else:
                print(f'LISTEN users:(("ansible-rulebook",pid={pid},fd=4))')
        elif command == "ps":
            sys.exit(1)
    elif command == "python3":
        if args[:2] == ["-B", "-c"]:
            return
        require(args[:2] == ["-m", "venv"], "local Python installs the configured venv")
        mock_event("venv")
        venv_bin = Path(args[2]) / "bin"
        venv_bin.mkdir(parents=True)
        (venv_bin / "python").symlink_to(Path(env["MOCK_BIN"]) / "python")
    elif command == "python":
        if args[:2] == ["-m", "pip"]:
            mock_event("pip")
            return
        require(args[0] == "-B", "setup and verify avoid generating bytecode")
        script = Path(args[1]).name
        if script == "setup-satellite-webhook.py":
            check_satellite()
            check_config(args[2])
            require(env.get("SATELLITE_SSH_HOST") == "satellite", "Webhook resolves the internal Satellite route")
            require(len(env.get("WEBHOOK_TOKEN", "")) == 64, "Satellite receives the generated event token")
            operation = args[3] if len(args) > 3 else "setup"
            mock_event(f"satellite:{operation}")
            if operation == "--lookup":
                print("12 34")
        else:
            require(script in AAP_SCRIPTS and len(args) == 2, "AAP Python scripts accept only environment credentials")
            check_aap()
            if script == AAP_SCRIPTS[0]:
                check_satellite()
                require(env.get("SLACK_WEBHOOK_URL") == SLACK_URL, "the single Slack Webhook")
                require(env.get("SATELLITE_SSH_USER") == "ec2-user", "Satellite SSH credential")
                require(env.get("SATELLITE_SSH_HOST") == "192.0.2.17", "dynamic Satellite SSH address")
                require(env.get("SATELLITE_ORGANIZATION_ID") == "12", "dynamic Satellite organization")
                require(env.get("SATELLITE_LOCATION_ID") == "34", "dynamic Satellite location")
            mock_event(script)
    elif command == "restore-demo.sh":
        check_aap()
        require(args in (["--non-interactive"], ["--verify-demo"]), "restore invocation")
        mock_event(f"restore:{args[0]}")
    elif command == "bootstrap-ssh.sh":
        require(args[-1] == f"student@ansible-1.{env['MOCK_DOMAIN']}", "bootstrap destination")
        require(Path(args[1]).name == "test key.pub", "SSH key path with spaces")
        mock_event("bootstrap")
        if env.get("MOCK_SSH_PASSWORD") == "1":
            require(env.get("DEMO_SSH_PASSWORD") == SSH_PASSWORD, "SSH password round trip")
            (Path(env["MOCK_REMOTE"]) / env["MOCK_DOMAIN"] / "key-installed").touch()
    elif command in ("setup-lightspeed-simple.sh", "setup-patch-demo.sh", "setup-eda-rulebook.sh"):
        check_config(args[0])
        mode = args[1]
        if command == "setup-lightspeed-simple.sh":
            mock_event(f"lightspeed:{mode}")
            if mode == "setup":
                require(env.get("REGISTRY_USERNAME") == "registry-fixture", "registry user")
                require(env.get("REGISTRY_PASSWORD") == REGISTRY_PASSWORD, "registry password round trip")
                if env.get("MOCK_REAL_LIGHTSPEED") == "1":
                    result = subprocess.run([str(ROOT / command), *args],
                                            env={**env, "MOCK_COMPONENT": "lightspeed-setup"})
                    sys.exit(result.returncode)
        elif command == "setup-patch-demo.sh":
            mock_event(f"patch:{mode}")
            if mode == "probe":
                print(env.get("MOCK_CV", "absent"))
        else:
            mock_event(f"rulebook:{mode}")
            if mode == "deploy":
                check_satellite()
                require(env.get("EDA_SETUP_MANAGED") == "1", "integrated deploy is non-interactive")
                (Path(env["MOCK_REMOTE"]) / env["MOCK_DOMAIN"] / "eda-demo").mkdir(exist_ok=True)
    else:
        require(False, f"unrecognized mock binary {command}")


class MasterScriptTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="setup-demo-mock-")
        self.addCleanup(temp.cleanup)
        self.base = Path(temp.name)
        self.repo = self.base / "project"
        self.repo.mkdir()
        self.remote = self.base / "bastion"
        for domain in (DOMAIN, OTHER):
            directory = self.remote / domain / ".ssh"
            directory.mkdir(parents=True)
            (directory / "known_hosts").write_text(
                "".join(f"{host} ecdsa-sha2-nistp256 fixture-key-{host}\n" for host in INTERNAL_HOSTS)
            )
        self.bin = self.base / "bin"
        self.bin.mkdir()
        self.trace = self.base / "trace"
        self.key = self.base / "test key.pub"
        self.key.write_text("synthetic SSH public key\n")
        shutil.copy2(ROOT / "setup-demo.sh", self.repo)
        dispatch = self.base / "mock"
        dispatch.write_text(
            f"#!{sys.executable}\nimport os, sys\nsys.dont_write_bytecode = True\n"
            f"sys.path.insert(0, {str(Path(__file__).resolve().parent)!r})\n"
            "from test_setup_demo_mock import mock_command\n"
            "mock_command(os.path.basename(sys.argv[0]), sys.argv[1:])\n"
        )
        dispatch.chmod(0o700)
        for name in ["ssh", "python3", "python", "openssl", "stat", "mv", "nohup", "ps", "ss"]:
            (self.bin / name).symlink_to(dispatch)
        for name in [
            "bootstrap-ssh.sh", "setup-lightspeed-simple.sh", "setup-patch-demo.sh",
            "restore-demo.sh", "setup-eda-rulebook.sh",
        ]:
            (self.repo / name).symlink_to(dispatch)

    def env(self, domain=DOMAIN, **extra):
        return {
            **os.environ, **extra, "PATH": f"{self.bin}:{os.environ['PATH']}",
            "LC_ALL": "C", "MOCK_BIN": str(self.bin), "MOCK_REMOTE": str(self.remote),
            "MOCK_TRACE": str(self.trace), "MOCK_DOMAIN": domain,
        }

    def run_master(self, *args, domain=DOMAIN, fresh=False, ssh_password=False, confirmation=None, **extra):
        lines = ["", "", str(self.key), PASSWORD, AAP_TOKEN, SLACK_URL, "registry-fixture", REGISTRY_PASSWORD]
        if ssh_password:
            lines.append(SSH_PASSWORD)
            extra["MOCK_SSH_PASSWORD"] = "1"
        command = [str(self.repo / "setup-demo.sh"), "--domain", domain, *args]
        inputs = "\n".join(lines) + "\n" if fresh else "\n"
        options = dict(text=True, cwd=self.base, env=self.env(domain, **extra))
        if confirmation is None:
            result = subprocess.run(command, input=inputs, capture_output=True, timeout=45, **options)
        else:
            master, slave = os.openpty()
            with os.fdopen(master, "wb", buffering=0) as writer, os.fdopen(slave, "rb") as terminal:
                terminal_settings = termios.tcgetattr(terminal)
                terminal_settings[3] &= ~termios.ECHO
                termios.tcsetattr(terminal, termios.TCSANOW, terminal_settings)
                with subprocess.Popen(command, stdin=terminal, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                      **options) as process:
                    writer.write((inputs + confirmation + "\n").encode())
                    try:
                        stdout, stderr = process.communicate(timeout=45)
                    except subprocess.TimeoutExpired:
                        process.kill()
                        raise
                    result = subprocess.CompletedProcess(command, process.returncode, stdout, stderr)
        for secret in (PASSWORD, REGISTRY_PASSWORD, SSH_PASSWORD, AAP_TOKEN, SLACK_URL, "a" * 64, "b" * 64):
            self.assertNotIn(secret, result.stdout + result.stderr)
        return result

    def events(self):
        return self.trace.read_text().splitlines() if self.trace.exists() else []

    def state(self, domain=DOMAIN):
        return self.repo / ".demo-local/rhdp" / domain

    def known_hosts(self):
        return self.remote / DOMAIN / ".ssh/known_hosts"

    def forget_satellite_key(self):
        known = self.known_hosts()
        remaining = "".join(line for line in known.read_text().splitlines(keepends=True)
                            if not line.startswith("satellite "))
        known.write_text(remaining)
        return remaining

    def prepare_lightspeed_resume(self):
        self.assertNotEqual(self.run_master(fresh=True, MOCK_FAIL="lightspeed:setup").returncode, 0)
        self.assert_progress(1)
        self.trace.unlink()
        for name in ("systemctl", "sleep"):
            (self.bin / name).symlink_to((self.bin / "ssh").resolve())

    def test_resume_with_lightspeed_installed_and_cvemap_inactive_after_success(self):
        self.prepare_lightspeed_resume()
        result = self.run_master("--from", "2", MOCK_REAL_LIGHTSPEED="1")
        self.assert_ok(result)
        self.assertIn("Lightspeed is already installed and running", result.stderr)
        self.assertIn("CVE map download completed", result.stderr)
        events = self.events()
        self.assertIn("lightspeed:iop-present", events)
        self.assertIn("lightspeed:cvemap:show", events)
        self.assertNotIn("lightspeed:cvemap:is-active", events)
        self.assertNotIn("lightspeed:sleep", events)
        self.assertLess(events.index("lightspeed:vmaas-start"), events.index("record:2"))
        self.assert_progress(7)

    def test_cvemap_failures_stop_phase2_before_vmaas(self):
        self.prepare_lightspeed_resume()
        for scenario, diagnostic in (
            ("failed", "ActiveState=failed, Result=exit-code, ExecMainStatus=1"),
            ("bad-result", "ActiveState=inactive, Result=exit-code, ExecMainStatus=0"),
            ("bad-status", "ActiveState=inactive, Result=success, ExecMainStatus=1"),
            ("query-error", "Could not read ActiveState"),
            ("details-error", "Could not read Result and ExecMainStatus"),
            ("start-error", "CVE map download service failed to start"),
        ):
            with self.subTest(scenario=scenario):
                result = self.run_master("--from", "2", MOCK_REAL_LIGHTSPEED="1", MOCK_CVEMAP=scenario)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(diagnostic, result.stderr)
                self.assertNotIn("timeout", result.stderr)
                self.assertNotIn("lightspeed:sleep", self.events())
                self.assertNotIn("lightspeed:vmaas-start", self.events())
                self.assertNotIn("record:2", self.events())
                self.assert_progress(1)
                self.trace.unlink()

    def assert_progress(self, phase, domain=DOMAIN):
        self.assertEqual((self.state(domain) / "phase").read_text().strip(), str(phase))
        self.assertFalse((self.state(domain) / "lock").exists())

    def assert_ok(self, result):
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def snapshot(self):
        snapshot = {}
        for root in (self.repo, self.remote):
            for path in root.rglob("*"):
                if not path.is_symlink():
                    info = path.stat()
                    snapshot[path] = (info.st_mode, info.st_mtime_ns, path.read_bytes() if path.is_file() else None)
        return snapshot

    def test_full_setup_runs_phases_in_order_and_records_each_once(self):
        known = self.known_hosts().read_bytes()
        result = self.run_master(fresh=True)
        self.assert_ok(result)
        self.assertEqual(self.events(), [
            "openssl", "ssh:connect", "venv", "pip", "record:0", "bootstrap", "ssh:connect",
            *(f"internal:check:{host}" for host in INTERNAL_HOSTS), "record:1",
            "patch:probe", "lightspeed:precheck", "lightspeed:setup", "lightspeed:verify", "record:2",
            "patch:probe", "patch:setup", "satellite:--verify-baseline", "record:3",
            "restore:--non-interactive", "satellite:--lookup", "ssh:satellite-address", *AAP_SCRIPTS, "record:4",
            "eda:credentials:read", "rulebook:precheck", "rulebook:setup", "rulebook:deploy",
            "eda:credentials:write", "eda:credentials:read", "record:5",
            "eda:credentials:read", "satellite:setup", "eda:start", "eda:check", "record:6",
            "ssh:connect", "lightspeed:verify", "patch:verify", "satellite:--verify-baseline",
            "restore:--verify-demo", "satellite:--verify", "eda:credentials:read", "eda:check", "record:7",
        ])
        self.assertEqual(self.known_hosts().read_bytes(), known)
        self.assert_progress(7)
        for path in [self.state() / "credentials.env", self.state() / "lightspeed.env",
                     self.remote / DOMAIN / "eda-demo/credentials.env"]:
            self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o600)
        saved = config_from(self.state() / "credentials.env")
        self.assertEqual(saved["SATELLITE_PASSWORD"], PASSWORD)
        self.assertEqual(saved["REGISTRY_PASSWORD"], REGISTRY_PASSWORD)
        self.assertNotIn("BASTION_PASSWORD", saved)

    def test_failure_stops_in_aap_phase_and_explicit_resume(self):
        result = self.run_master(fresh=True, MOCK_FAIL=AAP_SCRIPTS[1])
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Phase 4", result.stderr)
        self.assertEqual(self.events()[-1], AAP_SCRIPTS[1])
        self.assert_progress(3)
        self.trace.unlink()
        self.assert_ok(self.run_master("--from", "4"))
        self.assertEqual(self.events()[0], "restore:--non-interactive")
        self.assertNotIn("patch:setup", self.events())
        self.assertNotIn("openssl", self.events())
        self.assert_progress(7)

    def test_cannot_skip_unfinished_phases(self):
        self.assertNotEqual(self.run_master("--from", "4").returncode, 0)
        self.assertEqual(self.events(), [])

    def test_dry_run_ignores_missing_credentials_and_writes_nothing(self):
        before = self.snapshot()
        result = self.run_master("--dry-run")
        self.assert_ok(result)
        self.assertEqual(sum(line.startswith("Phase ") for line in result.stdout.splitlines()), 8)
        self.assertEqual(self.events(), [])
        self.assertEqual(self.snapshot(), before)

    def test_verify_and_completed_rerun_use_only_read_checks(self):
        self.assert_ok(self.run_master(fresh=True))
        expected = [
            "ssh:connect", "lightspeed:verify", "patch:verify", "satellite:--verify-baseline",
            "restore:--verify-demo", "satellite:--verify", "eda:credentials:read", "eda:check",
        ]
        self.trace.unlink()
        before = self.snapshot()
        self.assert_ok(self.run_master("--verify"))
        self.assertEqual(self.events(), expected)
        self.assertEqual(self.snapshot(), before)
        self.trace.unlink()
        self.assert_ok(self.run_master())
        self.assertEqual(self.events(), expected)
        self.assert_progress(7)

    def test_verify_without_saved_environment_writes_nothing(self):
        before = self.snapshot()
        self.assertNotEqual(self.run_master("--verify").returncode, 0)
        self.assertEqual(self.events(), [])
        self.assertEqual(self.snapshot(), before)

    def test_final_verification_failure_never_records_phase7(self):
        result = self.run_master(fresh=True, MOCK_FAIL="restore:--verify-demo")
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("environment ready", result.stdout)
        self.assertEqual(self.events()[-1], "restore:--verify-demo")
        self.assert_progress(6)
        self.trace.unlink()
        self.assert_ok(self.run_master())
        self.assertEqual(self.events().count("record:7"), 1)
        self.assertNotIn("eda:start", self.events())

    def test_verify_failure_is_read_only(self):
        self.assert_ok(self.run_master(fresh=True))
        self.trace.unlink()
        before = self.snapshot()
        self.assertNotEqual(self.run_master("--verify", MOCK_FAIL="eda:check").returncode, 0)
        self.assertNotIn("eda:start", self.events())
        self.assertEqual(self.snapshot(), before)

    def test_environment_separation_and_token_reuse(self):
        self.assert_ok(self.run_master(fresh=True))
        before = (self.state() / "credentials.env").read_bytes()
        self.trace.unlink()
        self.assert_ok(self.run_master(domain=OTHER, fresh=True))
        self.assert_progress(7, OTHER)
        first = config_from(self.state() / "credentials.env")["WEBHOOK_TOKEN"]
        second = config_from(self.state(OTHER) / "credentials.env")["WEBHOOK_TOKEN"]
        self.assertNotEqual(first, second)
        self.assertEqual((self.state() / "credentials.env").read_bytes(), before)
        self.assertEqual(self.events().count("openssl"), 1)

    def test_existing_content_view_is_verified_without_setup(self):
        self.assert_ok(self.run_master(fresh=True, MOCK_CV="present"))
        self.assertNotIn("lightspeed:setup", self.events())
        self.assertNotIn("patch:setup", self.events())
        self.assert_progress(7)

    def test_partial_content_view_stops_without_recreating_it(self):
        result = self.run_master(fresh=True, MOCK_CV="present", MOCK_FAIL="patch:verify")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.events()[-1], "patch:verify")
        self.assertNotIn("patch:setup", self.events())
        self.assert_progress(2)

    def test_first_use_bastion_password_is_passed_only_to_bootstrap(self):
        self.assert_ok(self.run_master(fresh=True, ssh_password=True))
        self.assertNotIn("BASTION_PASSWORD", (self.state() / "credentials.env").read_text())

    def test_resume_phase1_confirms_missing_satellite_key_and_preserves_other_keys(self):
        self.assertNotEqual(self.run_master(fresh=True, MOCK_FAIL="patch:probe").returncode, 0)
        self.assert_progress(1)
        remaining = self.forget_satellite_key()
        self.trace.unlink()

        self.assert_ok(self.run_master("--from", "1", confirmation="yes"))
        self.assertEqual(self.events()[:11], [
            "ssh:connect", "record:0", "bootstrap", "ssh:connect",
            "internal:check:satellite", "internal:confirm:satellite", "internal:check:satellite",
            "internal:check:node1", "internal:check:node2", "internal:check:node3", "record:1",
        ])
        self.assertEqual(self.events()[11], "patch:probe")
        self.assertEqual(self.known_hosts().read_text(), remaining + "satellite ssh-ed25519 fixture-confirmed-key\n")
        self.assert_progress(7)

    def test_unknown_key_without_a_terminal_never_runs_the_confirmation(self):
        remaining = self.forget_satellite_key()
        result = self.run_master(fresh=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("interactive terminal", result.stderr)
        self.assertNotIn("Setup failed in Phase 1", result.stderr)
        self.assertEqual(self.events()[-1], "internal:check:satellite")
        self.assertEqual(self.known_hosts().read_text(), remaining)
        self.assert_progress(0)

    def test_padded_ssh_diagnostic_with_pq_warning_reaches_confirmation_without_err_trap(self):
        remaining = self.forget_satellite_key()
        result = self.run_master(fresh=True, confirmation="yes", MOCK_PADDED_SSH_DIAGNOSTIC="satellite")
        self.assert_ok(result)
        self.assertIn("WARNING: connection is not using a post-quantum key exchange algorithm.", result.stderr)
        self.assertIn("No ED25519 host key is known for satellite", result.stderr)
        self.assertNotIn("Setup failed in Phase 1", result.stderr)
        self.assertIn("internal:confirm:satellite", self.events())
        self.assertEqual(self.known_hosts().read_text(), remaining + "satellite ssh-ed25519 fixture-confirmed-key\n")
        self.assert_progress(7)

    def test_rejecting_an_unknown_key_stops_phase1_without_recording_it(self):
        remaining = self.forget_satellite_key()
        result = self.run_master(fresh=True, confirmation="no")
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("Setup failed in Phase 1", result.stderr)
        self.assertEqual(self.events()[-1], "internal:confirm:satellite")
        self.assertEqual(self.known_hosts().read_text(), remaining)
        self.assert_progress(0)

    def test_changed_key_stops_phase1_with_no_confirmation_or_replacement(self):
        known = self.known_hosts().read_bytes()
        result = self.run_master(fresh=True, MOCK_CHANGED_HOST="node1")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("REMOTE HOST IDENTIFICATION HAS CHANGED", result.stderr)
        self.assertIn("SSH host key mismatch", result.stderr)
        self.assertNotIn("Setup failed in Phase 1", result.stderr)
        self.assertEqual(self.events()[-1], "internal:check:node1")
        self.assertEqual(self.known_hosts().read_bytes(), known)
        self.assert_progress(0)

    def test_passwordless_sudo_is_required_on_every_internal_host(self):
        known = self.known_hosts().read_bytes()
        result = self.run_master(fresh=True, MOCK_SUDO_DENIED="node3")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("sudo: a password is required", result.stderr)
        self.assertNotIn("Setup failed in Phase 1", result.stderr)
        self.assertEqual(self.events()[-1], "internal:check:node3")
        self.assertEqual(self.known_hosts().read_bytes(), known)
        self.assert_progress(0)

    def test_retry_start_after_phase6_failure_keeps_credentials(self):
        self.assertNotEqual(self.run_master(fresh=True, MOCK_FAIL="eda:start").returncode, 0)
        self.assert_progress(5)
        path = self.remote / DOMAIN / "eda-demo/credentials.env"
        before = path.read_bytes()
        self.trace.unlink()
        self.assert_ok(self.run_master("--from", "6"))
        self.assertNotIn("eda:credentials:write", self.events())
        self.assertEqual(path.read_bytes(), before)
        self.assert_progress(7)

    def test_real_patch_verify_uses_only_read_commands(self):
        self.assert_ok(self.run_master(fresh=True))
        self.trace.unlink()
        result = subprocess.run(
            [str(ROOT / "setup-patch-demo.sh"), str(self.state() / "lightspeed.env"), "verify"],
            env=self.env(MOCK_COMPONENT="patch-verify"), capture_output=True, text=True, timeout=10,
        )
        self.assert_ok(result)
        self.assertGreater(len(self.events()), 6)

    def test_real_manager_starts_in_a_fresh_session_with_saved_credentials(self):
        self.assert_ok(self.run_master(fresh=True))
        home = self.remote / DOMAIN
        directory = home / "eda-demo"
        (directory / "venv").mkdir()
        (directory / "satellite-promote.yml").touch()
        env = self.env(HOME=str(home))
        for secret in ("AAP_URL", "AAP_TOKEN", "WEBHOOK_TOKEN", "EDA_CONTROLLER_TOKEN"):
            env.pop(secret, None)
        manager = str(ROOT / "scripts/eda/manage-rulebook.sh")

        def invoke(action):
            return subprocess.run([manager, action], env=env, capture_output=True, text=True, timeout=10)

        credentials = directory / "credentials.env"
        credentials.chmod(0o644)
        self.assertNotEqual(invoke("start").returncode, 0)
        self.assertFalse((home / "listener").exists())
        credentials.chmod(0o600)
        self.assert_ok(invoke("start"))
        self.assert_ok(invoke("check"))
        log = directory / "ansible-rulebook.log"
        self.assertEqual(stat.S_IMODE(log.stat().st_mode), 0o600)

        # A stale PID must fail verification and leave the file for explicit cleanup.
        pidfile = directory / "ansible-rulebook.pid"
        pidfile.write_text("99999999\n")
        self.assertNotEqual(invoke("check").returncode, 0)
        self.assertEqual(pidfile.read_text(), "99999999\n")


if __name__ == "__main__":
    unittest.main(verbosity=2)
