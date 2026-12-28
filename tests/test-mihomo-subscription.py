import hashlib
import json
import os
from pathlib import Path
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest
from urllib.parse import parse_qs, urlsplit

import yaml

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "nixos/modules/desktop/mihomo/scripts/mihomo-subscription.sh"

# These executables never invoke curl, Mihomo, or systemctl outside the fixture.
FAKE_COMMAND = r"""
import hashlib
import json
import os
from pathlib import Path
import stat
import sys

root = Path(os.environ["TEST_ROOT"])
command = Path(sys.argv[0]).name
args = sys.argv[1:]
record = {"command": command, "argv": args}
code = 0


def mode(path):
    return stat.S_IMODE(path.stat().st_mode)


if command == "curl":
    request = sys.stdin.read()
    (root / "curl-stdin").write_text(request)
    with (root / "curl-requests").open("a") as stream:
        url = request.split('url = "', 1)[1].split('"', 1)[0]
        stream.write(url + "\n")
    output = Path(args[args.index("--output") + 1])
    # A non-zero CURL_EXIT models both 4xx/5xx responses and transport errors.
    default_code = os.environ.get("CURL_EXIT", "0")
    if url.endswith("/aster.yaml"):
        code = int(os.environ.get("ASTER_CURL_EXIT", default_code))
    elif url.endswith("/mihomo.yaml"):
        code = int(os.environ.get("MIHOMO_CURL_EXIT", default_code))
    else:
        code = int(default_code)
    if code:
        record["curl_failed"] = True
    else:
        source = root / ("fallback.yaml" if url.endswith("/mihomo.yaml") else "download.yaml")
        output.write_bytes(source.read_bytes())
        record.update(downloaded=True, download_mode=mode(output))
elif command in ("mihomo", "mihomo-smart"):
    record["invoked"] = True
    record["validation"] = args
    config = Path(args[args.index("-f") + 1])
    record["config_sha256"] = hashlib.sha256(config.read_bytes()).hexdigest()
    code = int(os.environ.get("MIHOMO_EXIT", "0"))
elif command == "systemctl":
    calls = root / "restart-count"
    count = int(calls.read_text()) + 1 if calls.exists() else 1
    calls.write_text(str(count))
    target = Path(os.environ["TEST_TARGET"])
    record["exists"] = target.exists()
    if target.exists():
        (root / f"restart-{count}.yaml").write_bytes(target.read_bytes())
        record.update(target_mode=mode(target), target_inode=target.stat().st_ino)
    record["temporary_modes"] = {
        path.name: mode(path)
        for path in target.parent.iterdir()
        if path.name.startswith((".subscription.", ".previous."))
    }
    code = int(count <= int(os.environ.get("SYSTEMCTL_FAIL_COUNT", "0")))
else:
    raise AssertionError(f"unexpected fake command: {command}")

with (root / "commands.jsonl").open("a") as stream:
    stream.write(json.dumps(record) + "\n")
if code:
    # Deliberately hostile tool diagnostics test the updater's redaction boundary.
    error = os.environ.get("COMMAND_ERROR", f"simulated {command} failure")
    print(error)
    print(error, file=sys.stderr)
sys.exit(code)
"""


class SubscriptionTest(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="mihomo-subscription-test-")
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.bin = self.root / "bin"
        self.credentials = self.root / "credentials"
        self.runtime = self.root / "runtime"
        self.target_directory = self.root / "target"
        for directory in (
            self.bin,
            self.credentials,
            self.runtime,
            self.target_directory,
        ):
            directory.mkdir(mode=0o700)
        self.target = self.target_directory / "config.yaml"
        self.staged = self.runtime / "subscription.yaml"
        self.token = "FAKE-subscription-token-do-not-log"
        self.url = (
            f"https://subscription.example.test/full?token={self.token}&format=clash"
        )
        self.write_private(self.credentials / "url", (self.url + "\n").encode(), 0o400)
        self.download = (
            b"# full private subscription\n"
            b"mixed-port: 7890\n"
            b"proxies: [{name: fixture, type: ss, server: example.test, port: 443}]\n"
            b"proxy-groups: [{name: PROXY, type: select, proxies: [fixture, DIRECT]}]\n"
            b"rules: ['MATCH,PROXY']\n"
        )
        self.write_private(self.root / "download.yaml", self.download)
        self.write_private(
            self.root / "fallback.yaml",
            b"""allow-lan: true
bind-address: 0.0.0.0
proxies:
  - name: relay-udp
    type: hysteria2
    server: relay.example.test
    port: 443
    password: test-only-password
    sni: relay.example.test
  - name: direct-udp
    type: hysteria2
    server: direct.example.test
    port: 8443
    password: test-only-password
    sni: direct.example.test
proxy-groups:
  - name: PROXY
    type: select
    proxies: [AUTO, DIRECT]
  - name: AUTO
    type: smart
    proxies: [relay-udp, direct-udp]
    policy-priority: true
    prefer-asn: true
    uselightgbm: true
    collectdata: true
    _mihomoSmartPolicyPriority: true
    url: https://www.gstatic.com/generate_204
rules: [MATCH,PROXY]
""",
        )
        for name in ("curl", "mihomo", "mihomo-smart", "systemctl"):
            self.write_private(
                self.bin / name,
                (f"#!{sys.executable}\n" + FAKE_COMMAND).encode(),
                0o700,
            )
        self.bash = shutil.which("bash")
        self.assertIsNotNone(self.bash, "bash must be available to run the updater")
        self.env = {
            "PATH": str(self.bin) + os.pathsep + os.environ["PATH"],
            "HOME": str(self.root),
            "LC_ALL": "C",
            "TEST_ROOT": str(self.root),
            "TEST_TARGET": str(self.target),
            "CREDENTIALS_DIRECTORY": str(self.credentials),
            "RUNTIME_DIRECTORY": str(self.runtime),
            "MIHOMO_DATA_DIR": str(self.root),
            # The updater calls the kernel by absolute path; the fork ships
            # mihomo-smart so a bare `mihomo` PATH lookup would fail.
            "MIHOMO_BIN": str(self.bin / "mihomo"),
        }
        self.real_yq = shutil.which("yq")

    def set_subscription_url(self, url):
        self.url = url
        self.write_private(self.credentials / "url", (url + "\n").encode(), 0o400)

    def write_private(self, path, data, mode=0o600):
        if path.exists():
            path.chmod(0o600)
        path.write_bytes(data)
        path.chmod(mode)

    def run_updater(self, action, **environment):
        command = [self.bash, str(SCRIPT), action]
        if action in ("install", "bootstrap"):
            command.append(str(self.target))
        result = subprocess.run(
            command,
            env=self.env | environment,
            capture_output=True,
            text=True,
            timeout=15,
        )
        # The token must never reach process arguments or command records.
        self.assertNotIn(self.token, str(command))
        self.assertNotIn(self.token, self.records_text())
        return result

    def records_text(self):
        log = self.root / "commands.jsonl"
        return log.read_text() if log.exists() else ""

    def records(self, command=None):
        import json

        lines = self.records_text().splitlines()
        entries = [json.loads(line) for line in lines]
        if command is None:
            return entries
        return [entry for entry in entries if entry["command"] == command]

    def test_successful_full_fetch_and_atomic_private_install(self):
        self.assertEqual(self.run_updater("fetch").returncode, 0)
        self.assertEqual(self.staged.read_bytes(), self.download)
        self.assertEqual(stat.S_IMODE(self.staged.stat().st_mode), 0o600)
        validation = self.records("mihomo")
        self.assertEqual(validation[0]["argv"][0:3], ["-t", "-d", str(self.root)])
        self.assertEqual(validation[0]["argv"][3], "-f")
        self.assertEqual(
            validation[0]["config_sha256"], hashlib.sha256(self.download).hexdigest()
        )
        # No leftover download temporaries.
        self.assertEqual(
            [
                p.name
                for p in self.runtime.iterdir()
                if p.name.startswith(".subscription.")
            ],
            [],
        )
        self.assertFalse(any(r["command"] == "systemctl" for r in self.records()))

        result = self.run_updater("install")
        self.assertEqual(result.returncode, 0)
        self.assertIn("Mihomo subscription updated", result.stdout)
        self.assertEqual(self.target.read_bytes(), self.download)
        self.assertEqual(stat.S_IMODE(self.target.stat().st_mode), 0o600)
        # The staged file is consumed once installed.
        self.assertFalse(self.staged.exists())
        restarts = self.records("systemctl")
        self.assertEqual(len(restarts), 1)
        self.assertEqual(restarts[0]["argv"], ["restart", "mihomo.service"])

    def test_download_failure_keeps_target_and_staged_file(self):
        self.write_private(self.target, b"previous subscription\n")
        self.assertEqual(self.run_updater("fetch", CURL_EXIT="22").returncode, 1)
        # Nothing is staged, so install has nothing to replace the target with.
        self.assertFalse(self.staged.exists())
        self.assertEqual(self.target.read_bytes(), b"previous subscription\n")
        self.assertFalse(any(r["command"] == "systemctl" for r in self.records()))
        self.assertIn(
            "download failed", self.run_updater("fetch", CURL_EXIT="22").stderr
        )

    def test_dedicated_aster_feed_is_used_without_legacy_fallback(self):
        self.set_subscription_url(
            f"https://subscription.example.test/{self.token}/aster.yaml"
        )
        self.write_private(self.root / "download.yaml", self.download)

        result = self.run_updater("fetch")

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.staged.read_bytes(), self.download)
        requests = (self.root / "curl-requests").read_text().splitlines()
        self.assertEqual(len(requests), 1)
        self.assertIn("/aster.yaml", requests[0])
        self.assertNotIn("/mihomo.yaml", requests[0])

    def test_aster_download_failure_converts_legacy_feed_to_loopback_tsubasa(self):
        if not self.real_yq:
            self.skipTest("yq-go must be available for migration conversion tests")
        self.set_subscription_url(
            f"https://subscription.example.test/{self.token}/aster.yaml"
        )
        self.env["PATH"] += os.pathsep + str(Path(self.real_yq).parent)

        result = self.run_updater("fetch", ASTER_CURL_EXIT="22")

        self.assertEqual(result.returncode, 0, result.stderr)
        document = yaml.safe_load(self.staged.read_text())
        self.assertFalse(document["allow-lan"])
        self.assertEqual(document["bind-address"], "127.0.0.1")
        self.assertEqual(
            [proxy["type"] for proxy in document["proxies"]],
            ["tsubasa", "tsubasa"],
        )
        for proxy in document["proxies"]:
            self.assertEqual(proxy["transport"], "udp")
            self.assertTrue(proxy["udp"])
            self.assertNotIn("sni", proxy)
        auto = next(group for group in document["proxy-groups"] if group["name"] == "AUTO")
        self.assertEqual(auto["type"], "url-test")
        for key in (
            "policy-priority",
            "prefer-asn",
            "uselightgbm",
            "collectdata",
            "_mihomoSmartPolicyPriority",
        ):
            self.assertNotIn(key, auto)
        requests = (self.root / "curl-requests").read_text().splitlines()
        self.assertEqual(len(requests), 2)
        self.assertIn("/aster.yaml", requests[0])
        self.assertIn("/mihomo.yaml", requests[1])
        self.assertIn("Dedicated Aster feed unavailable", result.stderr)

    def test_failed_aster_conversion_does_not_stage_or_replace_config(self):
        if not self.real_yq:
            self.skipTest("yq-go must be available for migration conversion tests")
        self.set_subscription_url(
            f"https://subscription.example.test/{self.token}/aster.yaml"
        )
        self.env["PATH"] += os.pathsep + str(Path(self.real_yq).parent)
        self.write_private(self.target, b"previous subscription\n")
        self.write_private(
            self.root / "fallback.yaml",
            b"allow-lan: true\nproxies: []\nproxy-groups: invalid\nrules: []\n",
        )

        result = self.run_updater("fetch", ASTER_CURL_EXIT="22")

        self.assertEqual(result.returncode, 1)
        self.assertIn("compatibility conversion failed", result.stderr)
        self.assertEqual(self.target.read_bytes(), b"previous subscription\n")
        self.assertFalse(self.staged.exists())
        self.assertFalse(self.records("systemctl"))

    def test_invalid_subscription_is_not_staged(self):
        result = self.run_updater("fetch", MIHOMO_EXIT="1")
        self.assertEqual(result.returncode, 1)
        self.assertIn("validation failed", result.stderr)
        self.assertFalse(self.staged.exists())
        self.assertFalse(self.target.exists())

    def test_bootstrap_installs_without_restarting_mihomo(self):
        result = self.run_updater("bootstrap")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.target.read_bytes(), self.download)
        self.assertEqual(stat.S_IMODE(self.target.stat().st_mode), 0o600)
        self.assertFalse(self.staged.exists())
        self.assertFalse(self.records("systemctl"))

    def test_bootstrap_uses_existing_valid_config_when_download_fails(self):
        previous = b"existing validated config\n"
        self.write_private(self.target, previous)
        result = self.run_updater("bootstrap", CURL_EXIT="22")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.target.read_bytes(), previous)
        self.assertFalse(self.records("systemctl"))

    def test_bootstrap_fails_when_no_config_and_download_fails(self):
        result = self.run_updater("bootstrap", CURL_EXIT="22")
        self.assertEqual(result.returncode, 1)
        self.assertFalse(self.target.exists())
        self.assertIn("No valid Mihomo configuration", result.stderr)

    def test_http_error_codes_are_treated_as_failures(self):
        # curl --fail turns every 4xx/5xx into exit 22.
        for code in ("22", "404", "500", "503"):
            with self.subTest(curl_exit=code):
                self.run_updater("fetch", CURL_EXIT=code)
                self.assertFalse(self.staged.exists())
                self.assertFalse(
                    any(r["command"] == "systemctl" for r in self.records())
                )

    def test_identical_download_does_not_restart(self):
        self.assertEqual(self.run_updater("fetch").returncode, 0)
        self.assertEqual(self.run_updater("install").returncode, 0)
        self.assertEqual(len(self.records("systemctl")), 1)

        # A byte-identical subscription must not restart the daemon.
        self.assertEqual(self.run_updater("fetch").returncode, 0)
        result = self.run_updater("install")
        self.assertEqual(result.returncode, 0)
        self.assertIn("unchanged", result.stdout)
        self.assertEqual(len(self.records("systemctl")), 1)

    def test_restart_failure_restores_previous_bytes_and_permissions(self):
        self.write_private(self.target, b"previous subscription\n", 0o600)
        self.assertEqual(self.run_updater("fetch").returncode, 0)
        self.assertEqual(
            self.run_updater("install", SYSTEMCTL_FAIL_COUNT="1").returncode, 1
        )
        # The previous bytes and permissions are restored; the inode may change
        # because restore is an atomic rename from the backup copy.
        self.assertEqual(self.target.read_bytes(), b"previous subscription\n")
        self.assertEqual(stat.S_IMODE(self.target.stat().st_mode), 0o600)
        # A recovery restart is attempted after restoring.
        self.assertEqual(len(self.records("systemctl")), 2)
        # The staged file survives a failed install so the next run can retry
        # without re-downloading.
        self.assertTrue(self.staged.exists())
        self.assertEqual(self.staged.read_bytes(), self.download)

    def test_restart_and_recovery_failure_without_previous_config_removes_target(self):
        self.assertFalse(self.target.exists())
        self.assertEqual(self.run_updater("fetch").returncode, 0)
        self.assertEqual(
            self.run_updater("install", SYSTEMCTL_FAIL_COUNT="2").returncode, 1
        )
        self.assertFalse(self.target.exists())
        self.assertTrue(self.staged.exists())

    def test_install_without_staged_subscription_is_rejected(self):
        result = self.run_updater("install")
        self.assertEqual(result.returncode, 1)
        self.assertIn("No staged", result.stderr)
        self.assertFalse(self.target.exists())

    def test_invalid_action_is_rejected(self):
        result = self.run_updater("reload")
        self.assertEqual(result.returncode, 1)
        self.assertIn("Invalid", result.stderr)

    def test_https_only_and_curl_config_injection_rejected(self):
        # Only https URLs are accepted. Note that `$(id)` passes this filter by
        # design: the URL is written to a curl config file read from stdin and
        # never expanded by a shell, so it cannot inject commands. It is still
        # rejected downstream as an invalid host by curl itself.
        for url in (
            "http://subscription.example.test/full",
            'https://subscription.example.test/"x',
            "ftp://subscription.example.test/full",
            "not a url",
            "",
        ):
            with self.subTest(url=url):
                self.write_private(
                    self.credentials / "url", (url + "\n").encode(), 0o400
                )
                result = self.run_updater("fetch")
                self.assertEqual(result.returncode, 1)
                self.assertIn("Invalid", result.stderr)
                self.assertFalse(any(r["command"] == "curl" for r in self.records()))

    def test_url_only_sent_on_curl_stdin_and_https_redirects_enforced(self):
        self.assertEqual(self.run_updater("fetch").returncode, 0)
        argv = self.records("curl")[0]["argv"]
        self.assertNotIn(self.url, argv)
        self.assertNotIn(self.token, argv)
        self.assertIn("--config", argv)
        self.assertIn("-", argv)
        # The token reaches curl only through the stdin config file.
        self.assertIn(self.url, (self.root / "curl-stdin").read_text())
        self.assertIn("--proto", argv)
        self.assertIn("=https", argv)
        self.assertIn("--proto-redir", argv)

    def test_error_diagnostics_are_redacted(self):
        result = self.run_updater(
            "fetch", CURL_EXIT="22", COMMAND_ERROR=f"failed for {self.url}"
        )
        self.assertEqual(result.returncode, 1)
        self.assertNotIn(self.token, result.stderr)
        self.assertNotIn(self.url, result.stderr)
        self.assertIn("download failed", result.stderr)

    def test_restart_error_diagnostics_are_redacted(self):
        self.write_private(self.target, b"previous subscription\n")
        self.assertEqual(self.run_updater("fetch").returncode, 0)
        result = self.run_updater(
            "install",
            SYSTEMCTL_FAIL_COUNT="1",
            COMMAND_ERROR=f"restart failed for {self.url}",
        )
        self.assertEqual(result.returncode, 1)
        self.assertNotIn(self.token, result.stderr)
        self.assertNotIn(self.url, result.stderr)


class PublishedSubscriptionTest(unittest.TestCase):
    """Checks against the real published subscription documents."""

    def setUp(self):
        self.required = (
            "PUBLISHED_MIHOMO_CONFIG",
            "PUBLISHED_MIHOMO_SMART_CONFIG",
            "PUBLISHED_ASTER_CONFIG",
            "PUBLISHED_MEOW_CONFIG",
            "PUBLISHED_VLESS_URIS",
            "PUBLISHED_HONK_URIS",
            "PUBLISHED_HEALTH_CHECK_URL",
            "MIHOMO_BIN",
            "MIHOMO_SMART_BIN",
            "ASTER_BIN",
            "MIHOMO_UPDATER_SCRIPT",
            "MIHOMO_DIRECTORY_CASES",
        )
        missing = [name for name in self.required if not os.environ.get(name)]
        if missing:
            self.skipTest(f"missing fixtures: {', '.join(missing)}")
        self.document = yaml.safe_load(
            Path(os.environ["PUBLISHED_MIHOMO_CONFIG"]).read_text()
        )

    def test_published_configs_include_awa_ads_and_tailnet_routing(self):
        paths = (
            "PUBLISHED_MIHOMO_CONFIG",
            "PUBLISHED_MIHOMO_SMART_CONFIG",
            "PUBLISHED_ASTER_CONFIG",
        )
        for key in paths:
            document = yaml.safe_load(Path(os.environ[key]).read_text())
            tailscale = next(proxy for proxy in document["proxies"] if proxy["name"] == "Tailscale")
            self.assertEqual(tailscale["type"], "tailscale")
            self.assertEqual(tailscale["control-url"], "https://ts.dora.im")
            self.assertEqual(tailscale["state-dir"], "./tailscale")
            self.assertFalse(tailscale["ephemeral"])
            self.assertTrue(tailscale["udp"])
            self.assertTrue(tailscale["accept-routes"])
            self.assertNotIn("hostname", tailscale)
            provider = document["rule-providers"]["awavenue-ads"]
            self.assertEqual(provider["behavior"], "domain")
            self.assertEqual(provider["format"], "mrs")
            self.assertIn("AWAvenue-Ads-Rule-Clash.mrs", provider["url"])
            self.assertEqual(provider["interval"], 86400)
            self.assertIn("RULE-SET,awavenue-ads,REJECT", document["rules"])
            self.assertLess(
                document["rules"].index("IP-CIDR,fd7a:115c:a1e0::/48,Tailscale,no-resolve"),
                document["rules"].index("IP-CIDR,fd00::/8,DIRECT,no-resolve"),
            )
            self.assertEqual(document["dns"]["nameserver-policy"]["+.ts"], ["ts://Tailscale"])
            self.assertNotIn("100.64.0.0/10", document["tun"]["route-exclude-address"])
            self.assertNotIn("fd00::/8", document["tun"]["route-exclude-address"])
            self.assertIn("tailscale0", document["tun"]["exclude-interface"])

        meow = yaml.safe_load(Path(os.environ["PUBLISHED_MEOW_CONFIG"]).read_text())
        self.assertFalse(any(proxy["type"] == "tailscale" for proxy in meow["proxies"]))
        self.assertIn("DOMAIN-SUFFIX,ts,DIRECT", meow["rules"])
        self.assertIn("RULE-SET,awavenue-ads,REJECT", meow["rules"])
        self.assertEqual(meow["dns"]["nameserver-policy"]["+.ts"], ["100.100.100.100:53"])

    def test_published_vless_nodes_use_matching_xhttp_and_reality_settings(self):
        document = yaml.safe_load(
            Path(os.environ["PUBLISHED_MIHOMO_CONFIG"]).read_text()
        )
        self.assertEqual(document["log-level"], "silent")
        self.assertNotIn("sniffing", document["sniffer"])
        self.assertEqual(
            document["sniffer"]["sniff"],
            {"TLS": {"ports": [443]}, "HTTP": {"ports": [80]}},
        )
        proxies = [proxy for proxy in document["proxies"] if proxy["type"] == "vless"]
        self.assertTrue(proxies)
        for proxy in proxies:
            with self.subTest(proxy=proxy["name"]):
                self.assertEqual(proxy["network"], "xhttp")
                self.assertEqual(proxy["servername"], "speedtest.dora.im")
                self.assertNotIn("flow", proxy)
                self.assertTrue(proxy["reality-opts"]["support-x25519mlkem768"])
                self.assertEqual(proxy["xhttp-opts"]["path"], "/speedtest")
                self.assertEqual(proxy["xhttp-opts"]["mode"], "stream-one")
                self.assertEqual(proxy["xhttp-opts"]["x-padding-bytes"], "100-1000")
                self.assertFalse(proxy["xhttp-opts"]["x-padding-obfs-mode"])
                self.assertEqual(proxy["xhttp-opts"]["x-padding-placement"], "header")
                self.assertEqual(proxy["xhttp-opts"]["x-padding-header"], "X-Padding")
                self.assertEqual(proxy["xhttp-opts"]["x-padding-method"], "repeat-x")
                self.assertEqual(
                    proxy["xhttp-opts"]["reuse-settings"],
                    {
                        "max-connections": "8-8",
                        "h-max-request-times": "1800-3000",
                        "h-max-reusable-secs": "1800-3000",
                        "h-keep-alive-period": 30,
                    },
                )
                self.assertEqual(
                    proxy["xhttp-opts"]["uplink-chunk-size"], "524288-1048576"
                )
                self.assertEqual(
                    proxy["xhttp-opts"]["sc-max-each-post-bytes"], "524288-1048576"
                )
                self.assertEqual(
                    proxy["xhttp-opts"]["sc-min-posts-interval-ms"], "10-30"
                )
        for group in document["proxy-groups"]:
            if "url" in group:
                self.assertEqual(group["url"], os.environ["PUBLISHED_HEALTH_CHECK_URL"])
        self.assertEqual(
            os.environ["PUBLISHED_HEALTH_CHECK_URL"],
            "https://www.gstatic.com/generate_204",
        )

    def test_weather_location_precedes_general_proxy_rules(self):
        for key in ("PUBLISHED_MIHOMO_CONFIG", "PUBLISHED_MIHOMO_SMART_CONFIG", "PUBLISHED_MEOW_CONFIG"):
            rules = yaml.safe_load(Path(os.environ[key]).read_text())["rules"]
            for domain in ("api.beacondb.net", "ipwho.is", "api.open-meteo.com", "tilecache.rainviewer.com"):
                with self.subTest(subscription=key, domain=domain):
                    self.assertLess(rules.index(f"DOMAIN,{domain},DIRECT"), rules.index("GEOSITE,geolocation-!cn,PROXY"))

    def test_shoes_ingress_paths(self):
        groups = {g["name"]: g["proxies"] for g in self.document["proxy-groups"]}
        self.assertNotIn("fra0-fra1-cu", groups)
        ingress = {("cu", "ipv4"), ("cm", "ipv4"), ("cuv6", "ipv6"), ("cmv6", "ipv6")}
        for name, region, port, paths, transports in (
            ("tyo1", "JP", 8555, {("tyo1", "ipv4"), ("tyo1", "ipv6")}, ("vless", "hysteria2")),
            ("tyo1-cu", "JP", 50563, ingress, ("vless", "hysteria2")),
            ("hkg5", "HK", 8555, {("hkg5", "ipv4"), ("hkg5", "ipv6")}, ("vless", "hysteria2")),
            ("hkg0", "HK", 8555, {("hkg0", "ipv4")}, ("vless",)),
            ("hkg5-cu", "HK", 50566, ingress, ("vless", "hysteria2")),
            ("sjc0", "US", 8555, {("sjc0", "ipv4"), ("sjc0", "ipv6")}, ("vless", "hysteria2")),
            ("lax0", "US", 8555, {("lax0", "ipv4"), ("lax0", "ipv6")}, ("vless", "hysteria2")),
        ):
            with self.subTest(node=name):
                self.assertIn(name, groups[region])
                self.assertIn(name, groups["cu" if name.endswith("-cu") else "ALL"])
                self.assertCountEqual(
                    [(p["server"], p["ip-version"], p["port"], p["type"])
                     for p in self.document["proxies"] if p["name"] in groups[f"{name}-AUTO"]],
                    [(f"{host}.dora.im", family, port, protocol)
                     for host, family in paths for protocol in transports],
                )

    def test_proxy_defaults_and_visible_group_order(self):
        groups = self.document["proxy-groups"]
        by_name = {group["name"]: group for group in groups}
        self.assertEqual(by_name["PROXY"]["proxies"][:2], ["ALL", "cu"])
        visible = [group["name"] for group in groups if not group.get("hidden", False)]
        self.assertLess(visible.index("PROXY"), visible.index("cu"))
        self.assertLess(visible.index("cu"), visible.index("ALL"))

    def test_vless_uris_match_published_mihomo_nodes(self):
        # The V2Ray feed contains one VLESS/XHTTP TCP URI per logical VLESS node.
        proxies = {p["name"]: p for p in self.document["proxies"]}
        nodes = {
            g["name"].removesuffix("-AUTO"): [proxies[n] for n in g["proxies"]]
            for g in self.document["proxy-groups"] if g["name"].endswith("-AUTO")
        }
        uris = [urlsplit(line) for line in Path(os.environ["PUBLISHED_VLESS_URIS"]).read_text().splitlines()]
        expected = [
            f"{name}-TCP"
            for name, node_proxies in nodes.items()
            if any(proxy["type"] == "vless" for proxy in node_proxies)
        ]
        self.assertCountEqual([uri.fragment for uri in uris], expected)
        for parsed in uris:
            name, transport = parsed.fragment.rsplit("-", 1)
            self.assertEqual(transport, "TCP")
            self.assertEqual(parsed.scheme, "vless")
            proxy = next(p for p in nodes[name] if p["type"] == "vless" and p["server"] == parsed.hostname)
            with self.subTest(proxy=proxy["name"]):
                query = parse_qs(parsed.query)
                self.assertEqual(parsed.port, proxy["port"])
                self.assertEqual(query["security"], ["reality"])
                self.assertEqual(query["sni"], [proxy["servername"]])
                self.assertEqual(query["type"], [proxy["network"]])
                self.assertNotIn("flow", query)
                self.assertEqual(query["path"], [proxy["xhttp-opts"]["path"]])
                self.assertEqual(query["host"], [proxy["xhttp-opts"]["host"]])
                self.assertEqual(query["mode"], [proxy["xhttp-opts"]["mode"]])
                self.assertEqual(
                    json.loads(query["extra"][0]),
                    {
                        "xPaddingBytes": proxy["xhttp-opts"]["x-padding-bytes"],
                        "xPaddingObfsMode": proxy["xhttp-opts"]["x-padding-obfs-mode"],
                        "xPaddingPlacement": proxy["xhttp-opts"]["x-padding-placement"],
                        "xPaddingHeader": proxy["xhttp-opts"]["x-padding-header"],
                        "xPaddingMethod": proxy["xhttp-opts"]["x-padding-method"],
                    },
                )
                self.assertFalse(json.loads(query["extra"][0])["xPaddingObfsMode"])

    def test_native_mihomo_parses_its_published_configuration(self):
        import subprocess
        import tempfile

        document = yaml.safe_load(
            Path(os.environ["PUBLISHED_MIHOMO_CONFIG"]).read_text()
        )
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source = root / "mihomo.yaml"
            text = Path(os.environ["PUBLISHED_MIHOMO_CONFIG"]).read_text()
            text = text.replace(document["secret"], "test-only-password")
            for proxy in document["proxies"]:
                if proxy["type"] == "vless":
                    text = text.replace(
                        proxy["uuid"], "12345678-1234-1234-1234-123456789abc"
                    )
                    text = text.replace(
                        proxy["reality-opts"]["public-key"],
                        "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA",
                    )
                    text = text.replace(
                        proxy["reality-opts"]["short-id"], "0123456789abcdef"
                    )
                elif proxy["type"] == "ss":
                    text = text.replace(proxy["password"], "test-only-password")
            source.write_text(text)
            (root / "GeoIP.dat").symlink_to(os.environ["MIHOMO_GEOIP"])
            (root / "GeoSite.dat").symlink_to(os.environ["MIHOMO_GEOSITE"])
            (root / "Country.mmdb").symlink_to(os.environ["MIHOMO_MMDB"])
            (root / "geosite.dat").symlink_to(os.environ["MIHOMO_GEOSITE"])
            result = subprocess.run(
                [os.environ["MIHOMO_BIN"], "-t", "-d", str(root), "-f", str(source)],
                capture_output=True,
                text=True,
                timeout=60,
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_subscription_updater_validates_with_the_running_kernel(self):
        # The updater derives its PATH from services.mihomo.package.
        self.assertEqual(
            os.environ["MIHOMO_REAL_BIN"],
            os.environ["ASTER_BIN"],
            "services.mihomo.package must be overridden to the running kernel",
        )
        # Kernel commands use the selected package's absolute executable.
        script = Path(os.environ["MIHOMO_UPDATER_SCRIPT"])
        self.assertTrue(script.is_file(), f"missing updater script: {script}")
        body = script.read_text()
        self.assertIn(
            f"MIHOMO_BIN={os.environ['ASTER_BIN']}",
            body,
            "updater must invoke the kernel by absolute path",
        )
        self.assertNotRegex(body, r"(?<![-\w])mihomo -t ")

    def test_published_v2ray_subscription_is_valid_xray_share_link_text(self):
        # Xray share links are URI input, not a server YAML/JSON config. Check
        # their syntax and correspondence to generated node parameters here;
        # the Xray CLI does not provide a parser for vless:// share-link files.
        uris = Path(os.environ["PUBLISHED_VLESS_URIS"]).read_text().splitlines()
        self.assertTrue(uris)
        for uri in uris:
            parsed = urlsplit(uri)
            with self.subTest(host=parsed.hostname):
                self.assertEqual(parsed.scheme, "vless")
                self.assertIsNotNone(parsed.hostname)
                self.assertIsNotNone(parsed.port)
                self.assertEqual(parse_qs(parsed.query)["security"], ["reality"])

    def test_aster_subscription_uses_tsubasa_and_parses_with_aster_core(self):
        import subprocess
        import tempfile

        document = yaml.safe_load(Path(os.environ["PUBLISHED_ASTER_CONFIG"]).read_text())
        proxies = document["proxies"]
        tsubasa = [proxy for proxy in proxies if proxy["type"] == "tsubasa"]
        self.assertFalse(document["allow-lan"])
        self.assertEqual(document["bind-address"], "127.0.0.1")
        self.assertTrue(tsubasa)
        self.assertFalse(any(proxy["type"] == "hysteria2" for proxy in proxies))
        for proxy in tsubasa:
            self.assertTrue(proxy["udp"])
            self.assertEqual(proxy["paths"], 1)
            self.assertEqual(proxy["mtu"], 1452)
            self.assertTrue(proxy["fec"])
            self.assertFalse(proxy["obfs"])
            self.assertEqual(proxy["transport"], "udp")
            self.assertIn(proxy["port"], {8554, 8555, 8556, 50561, 50562, 50563, 50564, 50566})

        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source = root / "aster.yaml"
            text = Path(os.environ["PUBLISHED_ASTER_CONFIG"]).read_text()
            text = text.replace(document["secret"], "test-only-secret")
            text = text.replace("@proxy/passwd@", "test-only-secret")
            for proxy in proxies:
                if proxy["type"] == "vless":
                    text = text.replace(proxy["uuid"], "12345678-1234-1234-1234-123456789abc")
                    text = text.replace(proxy["reality-opts"]["public-key"], "A" * 43)
                    text = text.replace(proxy["reality-opts"]["short-id"], "0123456789abcdef")
            source.write_text(text)
            (root / "GeoIP.dat").symlink_to(os.environ["MIHOMO_GEOIP"])
            (root / "GeoSite.dat").symlink_to(os.environ["MIHOMO_GEOSITE"])
            (root / "Country.mmdb").symlink_to(os.environ["MIHOMO_MMDB"])
            result = subprocess.run(
                [os.environ["ASTER_BIN"], "-t", "-d", str(root), "-f", str(source)],
                capture_output=True,
                text=True,
                timeout=60,
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_published_honk_subscription_uses_supported_xhttp_fields(self):
        document = yaml.safe_load(Path(os.environ["PUBLISHED_MIHOMO_CONFIG"]).read_text())
        proxies = [proxy for proxy in document["proxies"] if proxy["type"] == "vless"]
        uris = Path(os.environ["PUBLISHED_HONK_URIS"]).read_text().splitlines()
        self.assertEqual(len(uris), len(proxies))
        for uri, proxy in zip(uris, proxies):
            parsed = urlsplit(uri)
            query = parse_qs(parsed.query)
            with self.subTest(proxy=proxy["name"]):
                self.assertEqual(parsed.fragment, proxy["name"])
                self.assertEqual(parsed.scheme, "vless")
                self.assertEqual(parsed.hostname, proxy["server"])
                self.assertEqual(parsed.port, proxy["port"])
                self.assertEqual(query["security"], ["reality"])
                self.assertEqual(query["type"], ["xhttp"])
                self.assertEqual(query["path"], [proxy["xhttp-opts"]["path"]])
                self.assertEqual(query["mode"], [proxy["xhttp-opts"]["mode"]])
                self.assertEqual(
                    json.loads(query["extra"][0]),
                    {
                        "xPaddingBytes": proxy["xhttp-opts"]["x-padding-bytes"],
                        "scMaxEachPostBytes": proxy["xhttp-opts"]["sc-max-each-post-bytes"],
                        "scMinPostsIntervalMs": proxy["xhttp-opts"]["sc-min-posts-interval-ms"],
                    },
                )

    def test_bootstrap_update_is_required_before_mihomo_start(self):
        cases = json.loads(os.environ["MIHOMO_DIRECTORY_CASES"])
        enabled = next(case for case in cases if case["subscription"])
        disabled = next(case for case in cases if not case["subscription"])
        unit = enabled["bootstrap"]
        self.assertIsNotNone(unit)
        self.assertIn("mihomo-subscription-bootstrap.service", enabled["requires"])
        self.assertIn("mihomo-subscription-bootstrap.service", enabled["after"])
        self.assertEqual(unit["serviceConfig"]["Type"], "oneshot")
        self.assertTrue(unit["serviceConfig"]["RemainAfterExit"])
        self.assertIn(" bootstrap ", unit["serviceConfig"]["ExecStart"])
        self.assertNotIn("systemctl", unit["serviceConfig"]["ExecStart"])
        updater = enabled["update"]
        self.assertIn(" fetch", updater["ExecStart"])
        self.assertIn(" install ", updater["ExecStartPost"])
        self.assertIn("mihomo-subscription-update", updater["ExecStartPost"])
        self.assertIsNone(disabled["bootstrap"])
        self.assertNotIn("mihomo-subscription-bootstrap.service", disabled["requires"])

    def test_mihomo_smart_fork_parses_its_own_published_configuration(self):
        import subprocess
        import tempfile

        smart = yaml.safe_load(
            Path(os.environ["PUBLISHED_MIHOMO_SMART_CONFIG"]).read_text()
        )
        self.assertEqual(smart["log-level"], "silent")
        # Same members and ordering; only scheduling fields may differ.
        main = yaml.safe_load(Path(os.environ["PUBLISHED_MIHOMO_CONFIG"]).read_text())
        self.assertEqual(smart["proxies"], main["proxies"])

        def members(group):
            return (group["name"], tuple(group.get("proxies", [])))

        self.assertEqual(
            [members(g) for g in smart["proxy-groups"]],
            [members(g) for g in main["proxy-groups"]],
        )
        for smart_group, main_group in zip(smart["proxy-groups"], main["proxy-groups"]):
            if main_group.get("type") == "url-test":
                self.assertEqual(smart_group["type"], "smart")
                self.assertTrue(smart_group["prefer-asn"])
                self.assertTrue(smart_group["uselightgbm"])
            else:
                self.assertEqual(smart_group["type"], main_group["type"])
        # Proxy ports stay LAN-disabled; the controller is password-protected.
        self.assertFalse(smart["allow-lan"])
        self.assertEqual(smart["bind-address"], "127.0.0.1")
        self.assertEqual(main["external-controller"], "0.0.0.0:9090")
        self.assertEqual(smart["external-controller"], "0.0.0.0:9090")
        self.assertTrue(smart["secret"])
        self.assertEqual(smart["secret"], main["secret"])
        self.assertEqual(smart["profile"]["smart-collector-size"], 100)
        self.assertTrue(smart["profile"]["store-selected"])
        self.assertTrue(smart["profile"]["store-fake-ip"])
        self.assertNotIn("sniffing", smart["sniffer"])
        self.assertEqual(smart["sniffer"]["sniff"], main["sniffer"]["sniff"])
        self.assertEqual(smart["sniffer"]["skip-domain"], ["*.ts", "*.et"])
        self.assertNotIn("*.dora.im", main["sniffer"]["skip-domain"])
        dora_direct = main["rules"].index("DOMAIN-SUFFIX,dora.im,DIRECT")
        proxy_fallback = main["rules"].index("GEOSITE,geolocation-!cn,PROXY")
        self.assertLess(dora_direct, proxy_fallback)
        self.assertTrue(smart["geo-auto-update"])
        self.assertTrue(smart["lgbm-auto-update"])
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source = root / "source.yaml"
            text = Path(os.environ["PUBLISHED_MIHOMO_SMART_CONFIG"]).read_text()
            # SOPS placeholders are not real credentials.
            text = text.replace(smart["secret"], "test-only-password")
            for proxy in smart["proxies"]:
                if proxy["type"] == "vless":
                    text = text.replace(
                        proxy["uuid"], "12345678-1234-1234-1234-123456789abc"
                    )
                    text = text.replace(
                        proxy["reality-opts"]["public-key"],
                        "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA",
                    )
                    text = text.replace(
                        proxy["reality-opts"]["short-id"], "0123456789abcdef"
                    )
            source.write_text(text)
            (root / "GeoIP.dat").symlink_to(os.environ["MIHOMO_GEOIP"])
            (root / "GeoSite.dat").symlink_to(os.environ["MIHOMO_GEOSITE"])
            (root / "Country.mmdb").symlink_to(os.environ["MIHOMO_MMDB"])
            result = subprocess.run(
                [
                    os.environ["MIHOMO_SMART_BIN"],
                    "-t",
                    "-d",
                    str(root),
                    "-f",
                    str(source),
                ],
                capture_output=True,
                text=True,
                timeout=30,
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_meow_parses_its_published_compatibility_configuration(self):
        import subprocess
        import tempfile

        meow = yaml.safe_load(Path(os.environ["PUBLISHED_MEOW_CONFIG"]).read_text())
        self.assertEqual(meow["log-level"], "silent")
        self.assertNotIn("udp", meow)
        self.assertNotIn("mode", meow.get("geodata", {}))
        self.assertNotIn("geoip", meow.get("geox-url", {}))
        self.assertEqual(
            meow["sniffer"]["sniff"],
            {"TLS": {"ports": [443]}, "HTTP": {"ports": [80]}},
        )
        main = yaml.safe_load(Path(os.environ["PUBLISHED_MIHOMO_CONFIG"]).read_text())
        self.assertEqual(meow["sniffer"]["sniff"], main["sniffer"]["sniff"])
        for field in (
            "auto-redirect",
            "auto-detect-interface",
            "route-exclude-address",
            "exclude-uid",
            "exclude-interface",
            "inet4_route_address",
            "inet6_route_address",
        ):
            self.assertNotIn(field, meow["tun"])
        self.assertNotIn("ipv6", meow["dns"])
        self.assertNotIn("prefer-ipv4", meow["dns"])
        self.assertEqual(
            meow["proxies"],
            [proxy for proxy in main["proxies"] if proxy["type"] != "tailscale"],
        )
        self.assertEqual(meow["proxy-groups"], main["proxy-groups"])
        self.assertEqual(
            meow["rules"],
            [rule.replace("Tailscale", "DIRECT") for rule in main["rules"]],
        )
        self.assertEqual(meow["rule-providers"], main["rule-providers"])
        self.assertEqual(meow["mixed-port"], main["mixed-port"])
        self.assertEqual(meow["mode"], main["mode"])
        self.assertEqual(meow["external-controller"], main["external-controller"])
        self.assertEqual(meow["tun"]["device"], main["tun"]["device"])
        self.assertEqual(meow["tun"]["auto-route"], main["tun"]["auto-route"])
        self.assertEqual(meow["tun"]["stack"], main["tun"]["stack"])
        self.assertEqual(meow["sniffer"]["skip-domain"], main["sniffer"]["skip-domain"])
        self.assertEqual(
            meow["dns"]["nameserver"],
            [
                server.replace("#PROXY", "?proxy=PROXY")
                for server in main["dns"]["nameserver"]
            ],
        )
        self.assertTrue(
            all("#PROXY" not in server for server in meow["dns"]["nameserver"])
        )
        self.assertTrue(
            all(
                "#PROXY" not in server
                for servers in meow["dns"]["nameserver-policy"].values()
                for server in servers
            )
        )

        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source = root / "meow.yaml"
            text = Path(os.environ["PUBLISHED_MEOW_CONFIG"]).read_text()
            text = text.replace(meow["secret"], "test-only-password")
            for proxy in meow["proxies"]:
                if proxy["type"] == "vless":
                    text = text.replace(
                        proxy["uuid"], "12345678-1234-1234-1234-123456789abc"
                    )
                    text = text.replace(
                        proxy["reality-opts"]["public-key"],
                        "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA",
                    )
                    text = text.replace(
                        proxy["reality-opts"]["short-id"], "0123456789abcdef"
                    )
                elif proxy["type"] == "ss":
                    text = text.replace(proxy["password"], "test-only-password")
            source.write_text(text)
            result = subprocess.run(
                [shutil.which("meow"), "-t", "-d", str(root), "-f", str(source)],
                capture_output=True,
                text=True,
                timeout=60,
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main()
