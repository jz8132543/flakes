import copy
import http.server
import ipaddress
import json
import os
import pathlib
import socket
import ssl
import struct
import subprocess
import sys
import tempfile
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager

FIXTURES = json.loads(pathlib.Path(sys.argv[1]).read_text())
SOURCES = [
    "172.20.232.0/26",
    "fd53:90fd:4bb6::/48",
    # Tailscale CGNAT + ULA, allowed by interface scope.
    "100.64.0.0/10",
    "fd7a:115c:a1e0::/48",
    "127.0.0.0/8",
    "::1/128",
]
SING_BOX_SOURCES = SOURCES + ["::ffff:172.20.232.0/122", "::ffff:127.0.0.0/104"]
UUID_PLACEHOLDER = "@xray/uuid@"
UUID = "00000000-0000-4000-8000-000000000001"
XMUX = {
    "maxConnections": "8-8",
    "hMaxRequestTimes": "1800-3000",
    "hMaxReusableSecs": "1800-3000",
    "hKeepAlivePeriod": 30,
}
PACING = {
    "uplinkChunkSize": "524288-1048576",
    "scMaxEachPostBytes": "524288-1048576",
    "scMinPostsIntervalMs": "10-30",
}
EXTENDED = os.environ["extended"]


def route(config, source, domain, inbound="socks-in"):
    address = ipaddress.ip_address(source)
    if isinstance(address, ipaddress.IPv6Address) and address.ipv4_mapped:
        address = address.ipv4_mapped
    for rule in config["routing"]["rules"]:
        if inbound not in rule.get("inboundTag", [inbound]):
            continue
        if "source" in rule and not any(
            address in ipaddress.ip_network(net) for net in rule["source"]
        ):
            continue
        if "domain" in rule and not any(
            domain == suffix[7:] or domain.endswith("." + suffix[7:])
            for suffix in rule["domain"]
        ):
            continue
        return rule.get("outboundTag", rule.get("balancerTag"))
    return "direct"


for name, fixture in FIXTURES.items():
    core, config, args = fixture["core"], fixture["config"], fixture["args"]
    assert fixture["xrayEnabled"] == (core == "xray")
    service_name = fixture["serviceName"]
    assert fixture["singBoxEnabled"] == (core not in ["xray", "shoes"])
    assert fixture["templateMode"] == "0400"
    assert set(fixture["secretModes"].values()) == {"0400"}
    template_name = "shoes-config-current.yaml" if core == "shoes" else f"{service_name}-config.json"
    assert fixture["templateNames"] == [template_name]
    assert fixture["restartUnits"] == [f"{service_name}.service"]
    assert "sing-box-extended" not in fixture["serviceNames"]
    if core == "sing-box-extended":
        expected_tags = args.get(
            "singBoxBuildTags", ["with_utls", "badlinkname", "tfogo_checklinkname0"]
        )
        if args.get("hysteria2") and "with_quic" not in expected_tags:
            expected_tags = expected_tags + ["with_quic"]
        assert fixture["buildTags"] == expected_tags
        assert fixture["goAMD64"] == args.get("singBoxGoAMD64", "v2")
        if name == "packageOverride":
            assert fixture["package"] != EXTENDED
        elif args.get("hysteria2"):
            assert fixture["package"] != EXTENDED
        else:
            assert fixture["package"] == EXTENDED
    else:
        assert "sing-box-extended" not in fixture["package"]
    if core == "sing-box-extended" and args.get("singBoxLockExecutable", True):
        lock_service = fixture["binaryLockService"]
        assert lock_service["ExecStart"].endswith("/bin/sing-box-binary-lock")
        assert lock_service["Type"] == "forking"
        assert lock_service["PIDFile"] == "/run/sing-box-binary-lock/vmtouch.pid"
        assert lock_service["LimitMEMLOCK"] == "64M"
        assert lock_service["MemoryMax"] == "72M"
        assert "CAP_IPC_LOCK" in lock_service["CapabilityBoundingSet"]
        assert "CAP_IPC_LOCK" in lock_service["AmbientCapabilities"]
        assert "sing-box-binary-lock.service" in fixture["requiredUnits"]
    else:
        assert fixture["binaryLockService"] is None
        assert "sing-box-binary-lock.service" not in fixture["requiredUnits"]
    if core == "shoes" and args.get("shoesLockExecutable", True):
        lock_service = fixture["shoesBinaryLockService"]
        assert lock_service["ExecStart"].endswith("/bin/shoes-binary-lock")
        assert lock_service["Type"] == "forking"
        assert lock_service["PIDFile"] == "/run/shoes-binary-lock/vmtouch.pid"
        assert lock_service["LimitMEMLOCK"] == "33M"
        assert lock_service["MemoryMax"] == "40M"
        assert "CAP_IPC_LOCK" in lock_service["CapabilityBoundingSet"]
        assert "CAP_IPC_LOCK" in lock_service["AmbientCapabilities"]
        assert "shoes-binary-lock.service" in fixture["requiredUnits"]
        assert "shoes-binary-lock.service" in fixture["afterUnits"]
        executable_size = os.stat(fixture["package"]).st_size
        assert executable_size == 32697824, executable_size
        min_lock_mib = (executable_size + 1048576 - 1) // 1048576 + 1
        assert int(lock_service["LimitMEMLOCK"].removesuffix("M")) == min_lock_mib
    else:
        assert fixture["shoesBinaryLockService"] is None
        assert "shoes-binary-lock.service" not in fixture["requiredUnits"]
    assert fixture["templatePath"].startswith("/run/secrets/rendered/")
    credential_name = "config.yaml" if core == "shoes" else "config.json"
    config_credential = f"{credential_name}:{fixture['templatePath']}"
    load_credentials = fixture["service"]["LoadCredential"]
    if not isinstance(load_credentials, list):
        load_credentials = [load_credentials]
    if core == "shoes":
        expected_credentials = [config_credential]
        if args.get("hysteria2"):
            expected_credentials.extend(
                [
                    "hysteria2.crt:/var/lib/acme/main/fullchain.pem",
                    "hysteria2.key:/var/lib/acme/main/key.pem",
                ]
            )
        assert load_credentials == expected_credentials
    elif args.get("hysteria2") and core == "sing-box-extended":
        assert load_credentials == [
            config_credential,
            "hysteria2.crt:/var/lib/acme/main/fullchain.pem",
            "hysteria2.key:/var/lib/acme/main/key.pem",
        ]
    else:
        assert load_credentials == [config_credential], (name, core, args, load_credentials)
    assert "CREDENTIALS_DIRECTORY" in str(fixture["service"]["ExecStart"])
    assert fixture["restartCommand"].endswith(f"restart {service_name}.service")
    if name == "resourceOverride":
        assert fixture["service"]["MemoryMax"] == "128M"
        assert fixture["service"]["MemoryHigh"] == "96M"
        assert fixture["environment"]["GOMEMLIMIT"] == "64MiB"
        assert fixture["environment"]["GOGC"] == "80"
    elif core == "shoes":
        assert fixture["service"]["MemoryMax"] == "192M"
        assert fixture["service"]["MemoryHigh"] == "150M"
        assert fixture["service"]["DynamicUser"] is True
        assert "GOMEMLIMIT" not in fixture["environment"]
        assert "GOGC" not in fixture["environment"]
    else:
        assert fixture["service"]["MemoryMax"] == "192M"
        assert fixture["service"]["MemoryHigh"] == "150M"
        assert fixture["environment"]["GOMEMLIMIT"] == "128MiB"
        assert fixture["environment"]["GOGC"] == "100"
    if core == "xray":
        assert config["log"] == {
            "access": "none", "error": "none", "loglevel": "none"
        }
    elif core != "shoes":
        assert config["log"] == {"disabled": True}
    credentials = fixture["service"].get("LoadCredential", [])
    if not isinstance(credentials, list):
        credentials = [credentials]
    assert all(not credential.endswith("/nix/store") for credential in credentials)
    port = args.get("xrayPort", 8555)
    assert {8443, 8444, port} <= set(fixture["firewall"]["tcp"])
    assert {8443, 8444} <= set(fixture["firewall"]["udp"])
    assert (port in fixture["firewall"]["udp"]) == fixture["tsubasaEnabled"]
    assert 1080 not in fixture["firewall"]["tcp"]
    assert "xray" not in fixture["haproxy"]
    reality_names = args.get("realityServerNames", [args.get("serverName", "speedtest.dora.im")])
    if core != "shoes":
        assert "shoes" not in fixture["haproxy"]
        assert fixture["haproxy"]["proxy-public"]["target"] == f"127.0.0.1:{port}"
        assert fixture["haproxy"]["proxy-public"]["entryPoints"] == ["https"]
        assert fixture["haproxy"]["proxy-public"]["passthrough"] is True
        assert fixture["haproxy"]["proxy-public"]["splice"] is True
        assert fixture["haproxy"]["proxy-public"]["serverNames"] == reality_names
    if core == "shoes":
        assert fixture["haproxy"]["shoes"]["target"] == f"127.0.0.1:{port}"
        assert fixture["haproxy"]["shoes"]["entryPoints"] == ["https"]
        assert fixture["haproxy"]["shoes"]["passthrough"] is True
        assert fixture["haproxy"]["shoes"]["splice"] is True
        assert fixture["haproxy"]["shoes"]["serverNames"] == reality_names
        config_text = json.dumps(config).lower()
        assert "geoip" not in config_text
        assert "geosite" not in config_text
        assert "rule_set" not in config_text
        assert config[0] == {"global_settings": {"max_connections": 1024}}
        assert len(config) == 2 + int(args.get("hysteria2", False)) + int(args.get("socks", True))
        listener = config[1]
        assert listener["address"] == f"[::]:{port}"
        assert set(listener["protocol"]["reality_targets"]) == set(reality_names)
        target = listener["protocol"]["reality_targets"][args.get("serverName", "speedtest.dora.im")]
        assert target["dest"] == f"{args.get('serverName', 'speedtest.dora.im')}:443"
        xhttp = target["protocol"]
        assert xhttp["type"] == "xhttp"
        assert xhttp["path"] == args.get("xhttpPath", "/speedtest")
        assert xhttp["mode"] == args.get("xhttpMode", "stream-one")
        assert xhttp["x_padding_bytes"] == "100-1000"
        assert xhttp["protocol"]["type"] == "vless"
        assert xhttp["protocol"]["user_id"] == UUID_PLACEHOLDER
        assert listener["rules"][0]["action"] == "block"
        assert "127.0.0.0/8" in listener["rules"][0]["conditions"]["ip_cidr"]
        socks_index = 2 + int(args.get("hysteria2", False))
        if args.get("hysteria2"):
            hysteria = config[2]
            assert hysteria["address"] == f"[::]:{port}"
            assert hysteria["transport"] == "quic"
            assert hysteria["quic_settings"] == {
                "cert": "/run/credentials/shoes.service/hysteria2.crt",
                "key": "/run/credentials/shoes.service/hysteria2.key",
                "alpn_protocols": ["h3"],
            }
            assert hysteria["protocol"] == {
                "type": "hysteria2",
                "password": "@proxy/passwd@",
                "udp_enabled": True,
            }
        if args.get("socks", True):
            assert config[socks_index]["address"] == "[::]:1080"
            assert config[socks_index]["protocol"] == {
                "type": "socks",
                "username": "proxy",
                "password": UUID_PLACEHOLDER,
                "udp_enabled": True,
            }

        generated = subprocess.check_output(
            [fixture["package"], "generate-reality-keypair"], text=True
        )
        private_key = next(
            line.split(": ", 1)[1]
            for line in generated.splitlines()
            if line.startswith("REALITY private key: ")
        )
        config = copy.deepcopy(config)
        targets = config[1]["protocol"]["reality_targets"]
        for target in targets.values():
            target["private_key"] = private_key
            target["short_ids"] = ["0123456789abcdef"]
            target["protocol"]["protocol"]["user_id"] = UUID
        target = targets[args.get("serverName", "speedtest.dora.im")]
        cert_dir = None
        if args.get("hysteria2"):
            cert_dir = tempfile.TemporaryDirectory()
            cert_path = pathlib.Path(cert_dir.name) / "server.crt"
            key_path = pathlib.Path(cert_dir.name) / "server.key"
            subprocess.run(
                [
                    "openssl",
                    "req",
                    "-x509",
                    "-nodes",
                    "-newkey",
                    "rsa:2048",
                    "-keyout",
                    str(key_path),
                    "-out",
                    str(cert_path),
                    "-subj",
                    "/CN=speedtest.dora.im",
                    "-addext",
                    "subjectAltName=DNS:speedtest.dora.im",
                    "-days",
                    "1",
                ],
                check=True,
                capture_output=True,
            )
            config[2]["quic_settings"]["cert"] = str(cert_path)
            config[2]["quic_settings"]["key"] = str(key_path)
        if args.get("socks", True):
            config[socks_index]["protocol"]["password"] = UUID
        try:
            with tempfile.NamedTemporaryFile(mode="w", suffix=".yaml") as cfg_file:
                json.dump(config, cfg_file)
                cfg_file.flush()
                result = subprocess.run(
                    [fixture["package"], "check", cfg_file.name],
                    text=True,
                    capture_output=True,
                )
        finally:
            if cert_dir:
                cert_dir.cleanup()
        assert result.returncode == 0, result.stderr
        continue
    if core != "xray":
        assert config["route"]["final"] == "direct"
        assert config["dns"] == {
            "servers": [{"type": "local", "tag": "local"}],
            "final": "local",
        }
        assert config["route"]["default_domain_resolver"] == "local"
        primary = config["inbounds"][0]
        if args.get("socks", True):
            assert (
                config["route"]["rules"][0]["rules"][1]["source_ip_cidr"]
                == SING_BOX_SOURCES
            )
        guard_index = 1 if args.get("socks", True) else 0
        assert config["route"]["rules"][guard_index : guard_index + 2] == [
            {"inbound": [primary["tag"]], "action": "resolve", "server": "local"},
            {"inbound": [primary["tag"]], "ip_is_private": True, "action": "reject"},
        ]
        if core == "sing-box":
            assert primary["users"][0]["flow"] == "xtls-rprx-vision"
            assert "transport" not in primary and "decryption" not in primary
            assert "max_time_difference" not in primary["tls"]["reality"]
        else:
            assert "flow" not in primary["users"][0]
            assert primary["decryption"] == "none"
            assert primary["transport"] == {
                "type": "xhttp",
                "host": args.get("serverName", "speedtest.dora.im"),
                "path": args.get("xhttpPath", "/speedtest"),
                "mode": args.get("xhttpMode", "stream-one"),
                "x_padding_bytes": "100-1000",
                "x_padding_obfs_mode": True,
                "x_padding_placement": "header",
                "x_padding_header": "X-Padding",
                "x_padding_method": "repeat-x",
            }
            assert primary["tls"]["reality"]["max_time_difference"] == args.get(
                "realityMaxTimeDifference", "1m"
            )
        assert primary["tls"]["server_name"] == args.get(
            "serverName", "speedtest.dora.im"
        )
        assert primary["tls"]["reality"]["handshake"] == {
            "server": args.get("serverName", "speedtest.dora.im"),
            "server_port": 443,
        }
        hysteria_inbounds = [inbound for inbound in config["inbounds"] if inbound["type"] == "hysteria2"]
        if args.get("hysteria2"):
            assert core == "sing-box-extended"
            assert hysteria_inbounds == [
                {
                    "type": "hysteria2",
                    "tag": "hysteria2-in",
                    "listen": "::",
                    "listen_port": port,
                    "users": [
                        {"name": "default", "password": "@proxy/passwd@"}
                    ],
                    "tls": {
                        "enabled": True,
                        "server_name": "speedtest.dora.im",
                        "certificate_path": "/run/credentials/sing-box.service/hysteria2.crt",
                        "key_path": "/run/credentials/sing-box.service/hysteria2.key",
                        "alpn": ["h3"],
                    },
                }
            ]
        else:
            assert hysteria_inbounds == []
        if args.get("socks", True):
            socks_inbounds = [
                inb for inb in config["inbounds"] if inb["type"] == "socks"
            ]
            # A single wildcard listener; the firewall is what restricts it.
            assert len(socks_inbounds) == 1
            assert socks_inbounds[0]["listen"] == "::"
            assert socks_inbounds[0]["listen_port"] == 1080
            # SOCKS reuses the VLESS UUID as its password instead of adding a secret.
            assert socks_inbounds[0]["users"] == [
                {"username": "proxy", "password": UUID_PLACEHOLDER}
            ]
        else:
            assert not any(inb["type"] == "socks" for inb in config["inbounds"])
        if args.get("needProxy"):
            proxies = [out for out in config["outbounds"] if out["type"] == "vless"]
            assert len(proxies) == len(args.get("proxyHosts", ["fra0", "tyo0", "sjc0"]))
            for outbound in proxies:
                if core == "sing-box-extended":
                    assert "flow" not in outbound and outbound["encryption"] == "none"
                    assert outbound["transport"]["xmux"] == {
                        "max_connections": args.get("xhttpXmux", XMUX)[
                            "maxConnections"
                        ],
                        "h_max_request_times": args.get("xhttpXmux", XMUX)[
                            "hMaxRequestTimes"
                        ],
                        "h_max_reusable_secs": args.get("xhttpXmux", XMUX)[
                            "hMaxReusableSecs"
                        ],
                        "h_keep_alive_period": args.get("xhttpXmux", XMUX)[
                            "hKeepAlivePeriod"
                        ],
                    }
                    server_transport = FIXTURES["default"]["config"]["inbounds"][0][
                        "transport"
                    ]
                    # Uplink pacing is client-only and must not reach the server.
                    for key in [
                        "uplink_chunk_size",
                        "sc_max_each_post_bytes",
                        "sc_min_posts_interval_ms",
                    ]:
                        assert key not in server_transport, (
                            f"{key} leaked into the server transport"
                        )
                    pacing = {
                        "uplink_chunk_size": args.get(
                            "xhttpUplinkChunkSize", PACING["uplinkChunkSize"]
                        ),
                        "sc_max_each_post_bytes": args.get(
                            "xhttpScMaxEachPostBytes", PACING["scMaxEachPostBytes"]
                        ),
                        "sc_min_posts_interval_ms": args.get(
                            "xhttpScMinPostsIntervalMs", PACING["scMinPostsIntervalMs"]
                        ),
                    }
                    assert {
                        k: v
                        for k, v in outbound["transport"].items()
                        if k in pacing
                    } == pacing
                    # congestion_controller/cwnd only apply to HTTP/3; REALITY is H2.
                    assert "congestion_controller" not in outbound["transport"]
                    assert "cwnd" not in outbound["transport"]
                    shared = dict(outbound["transport"])
                    shared.pop("xmux")
                    for key in pacing:
                        shared.pop(key)
                    assert shared == server_transport
                else:
                    assert outbound["flow"] == "xtls-rprx-vision"
            if len(proxies) > 1:
                balancer = config["outbounds"][-1]
                assert balancer["type"] == "urltest"
                assert balancer["url"] == "https://www.gstatic.com/generate_204"
            assert config["route"]["rules"][-1]["domain_suffix"] == [
                "skk.moe",
                "openai.com",
                "chatgpt.com",
                "oaistatic.com",
                "oaiusercontent.com",
                "claude.ai",
                "anthropic.com",
            ]
        continue
    assert config["outbounds"][0] == {"protocol": "freedom", "tag": "direct"}
    primary = config["inbounds"][0]
    assert primary["settings"]["decryption"] == "none"
    assert primary["settings"]["clients"] == [{"id": "@xray/uuid@"}]
    stream = primary["streamSettings"]
    assert stream["network"] == "xhttp" and stream["security"] == "reality"
    assert stream["xhttpSettings"]["mode"] == args.get("xhttpMode", "stream-one")
    assert stream["xhttpSettings"]["path"] == args.get("xhttpPath", "/speedtest")
    assert stream["xhttpSettings"]["host"] == args.get(
        "serverName", "speedtest.dora.im"
    )
    assert stream["xhttpSettings"]["extra"] == {
        "xPaddingBytes": "100-1000",
        "xPaddingObfsMode": True,
        "xPaddingPlacement": "header",
        "xPaddingHeader": "X-Padding",
        "xPaddingMethod": "repeat-x",
    }
    assert (
        stream["realitySettings"]["target"]
        == f"{args.get('serverName', 'speedtest.dora.im')}:443"
    )
    assert stream["realitySettings"]["serverNames"] == reality_names
    if args.get("socks", True):
        socks_inbounds = [
            inb for inb in config["inbounds"] if inb["protocol"] == "socks"
        ]
        # A single wildcard listener; the firewall is what restricts it.
        assert len(socks_inbounds) == 1
        assert socks_inbounds[0]["listen"] == "::"
        assert socks_inbounds[0]["port"] == 1080
        # SOCKS reuses the VLESS UUID as its password instead of adding a secret.
        assert socks_inbounds[0]["settings"]["accounts"] == [
            {"user": "proxy", "pass": "@xray/uuid@"}
        ]
    else:
        assert not any(inb["protocol"] == "socks" for inb in config["inbounds"])
    if args.get("needProxy"):
        proxies = [
            out for out in config["outbounds"] if out["tag"].startswith("proxy-")
        ]
        assert len(proxies) == len(args.get("proxyHosts", ["fra0", "tyo0", "sjc0"]))
        for outbound in proxies:
            assert outbound["settings"]["encryption"] == "none"
            assert "flow" not in outbound["settings"]
            shared = copy.deepcopy(outbound["streamSettings"]["xhttpSettings"])
            extra = shared["extra"]
            # Uplink pacing is client-only and must not reach the server.
            assert "xmux" not in FIXTURES["xray"]["config"]["inbounds"][0][
                "streamSettings"
            ]["xhttpSettings"]["extra"]
            for key in [
                "uplinkChunkSize",
                "scMaxEachPostBytes",
                "scMinPostsIntervalMs",
            ]:
                assert key not in FIXTURES["xray"]["config"]["inbounds"][0][
                    "streamSettings"
                ]["xhttpSettings"]["extra"]
            assert extra.pop("xmux") == args.get("xhttpXmux", XMUX)
            assert {
                key: extra.pop(key)
                for key in [
                    "uplinkChunkSize",
                    "scMaxEachPostBytes",
                    "scMinPostsIntervalMs",
                ]
            } == {
                "uplinkChunkSize": args.get(
                    "xhttpUplinkChunkSize", PACING["uplinkChunkSize"]
                ),
                "scMaxEachPostBytes": args.get(
                    "xhttpScMaxEachPostBytes", PACING["scMaxEachPostBytes"]
                ),
                "scMinPostsIntervalMs": args.get(
                    "xhttpScMinPostsIntervalMs", PACING["scMinPostsIntervalMs"]
                ),
            }
            assert (
                shared
                == FIXTURES["xray"]["config"]["inbounds"][0]["streamSettings"][
                    "xhttpSettings"
                ]
            )
        if len(proxies) > 1:
            assert config["observatory"]["subjectSelector"] == ["proxy-"]
            assert (
                config["observatory"]["probeUrl"]
                == "https://www.gstatic.com/generate_204"
            )
            assert config["routing"]["balancers"][0]["fallbackTag"] == "block"
            assert config["routing"]["balancers"][0]["strategy"]["type"] == "leastPing"
        else:
            assert "observatory" not in config and "balancers" not in config["routing"]
    if args.get("socks", True):
        assert config["routing"]["rules"][-2]["source"] == SOURCES
        assert config["routing"]["rules"][-1]["outboundTag"] == "block"
        expected = (
            "proxy-0"
            if len(args.get("proxyHosts", ["fra0", "tyo0", "sjc0"])) == 1
            else "proxy-balancer"
        )
        for source in [
            "127.0.0.2",
            "::1",
            "172.20.232.1",
            "fd53:90fd:4bb6::1",
            "::ffff:172.20.232.1",
            "::ffff:127.0.0.1",
        ]:
            assert route(config, source, "example.com") == "direct"
            assert route(config, source, "api.openai.com") == (
                expected if args.get("needProxy") else "direct"
            )
        for source in [
            "172.20.232.64",
            "172.20.233.1",
            "fd53:90fd:4bb7::1",
            "198.51.100.1",
            "::ffff:172.20.233.1",
        ]:
            assert route(config, source, "example.com") == "block"
            assert route(config, source, "api.openai.com") == "block"
        assert route(config, "127.0.0.1", "notopenai.com") == "direct"
        assert route(config, "198.51.100.1", "api.openai.com", primary["tag"]) == (
            expected if args.get("needProxy") else "direct"
        )
    else:
        assert len(config["inbounds"]) == 1
        assert not any(
            "socks-in" in rule.get("inboundTag", [])
            for rule in config["routing"]["rules"]
        )
# The SOCKS port must never appear in the global allow lists: the firewall is
# the only thing keeping the wildcard listener off the public interfaces.
for rules_key in ("tcp", "udp"):
    assert 1080 not in FIXTURES["default"]["firewall"][rules_key]
    assert 1080 not in FIXTURES["proxy"]["firewall"][rules_key]
# Instead the overlay interfaces are trusted wholesale, with no per-port rules.
# Other modules legitimately contribute their own interfaces, so assert the
# overlay entries are present rather than requiring an exact list.
for iface in ["tailscale0", "dn42", "dn42x-*", "dn42m-*"]:
    assert iface in FIXTURES["proxy"]["firewall"]["trustedInterfaces"]
# This module contributes no per-port rules of its own. The DN42 module's own
# iptables fallback may still appear; only this module's port rules must be gone.
for rules_key in ("extraCommands", "extraInputRules"):
    rules = FIXTURES["proxy"]["firewall"][rules_key]
    assert "1080" not in rules
    assert "iptables -A nixos-fw -i" not in rules


def free_port():
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


def wait_for(predicate, message, timeout=15):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if predicate():
            return
        time.sleep(0.05)
    raise AssertionError(message)


@contextmanager
def process(command, directory, port):
    with (directory / "process.log").open("wb") as log:
        child = subprocess.Popen(command, stdout=log, stderr=log)
        try:

            def ready():
                assert child.poll() is None, f"Process failed: {directory.name}"
                try:
                    with socket.create_connection(("127.0.0.1", port), timeout=0.1):
                        return True
                except OSError:
                    return False

            wait_for(ready, f"Process did not listen: {directory.name}")
            yield child
        except Exception:
            log.flush()
            diagnostic = (directory / "process.log").read_text(errors="replace")
            for value in [private_key, public_key, UUID]:
                diagnostic = diagnostic.replace(value, "<test credential>")
            print(
                f"{directory.name}:\n" + "\n".join(diagnostic.splitlines()[-30:]),
                file=sys.stderr,
            )
            raise
        finally:
            child.terminate()
            try:
                child.wait(timeout=5)
            except subprocess.TimeoutExpired:
                child.kill()
                child.wait()


def fetch_socks(proxy_port, host, target_port, proxy_host="127.0.0.1", auth=False):
    with socket.create_connection((proxy_host, proxy_port), timeout=10) as sock:

        def read_exact(length):
            data = b""
            while len(data) < length:
                chunk = sock.recv(length - len(data))
                if not chunk:
                    raise ConnectionResetError("SOCKS reply ended early")
                data += chunk
            return data

        if auth:
            # username/password authentication (RFC 1929) reusing the VLESS UUID.
            user, secret = b"proxy", UUID.encode()
            sock.sendall(b"\x05\x01\x02")
            assert read_exact(2) == b"\x05\x02"
            sock.sendall(
                b"\x01"
                + bytes([len(user)])
                + user
                + bytes([len(secret)])
                + secret
            )
            assert read_exact(2) == b"\x01\x00"
        else:
            sock.sendall(b"\x05\x01\x00")
            assert read_exact(2) == b"\x05\x00"
        name = host.encode()
        sock.sendall(
            b"\x05\x01\x00\x03"
            + bytes([len(name)])
            + name
            + struct.pack("!H", target_port)
        )
        reply = read_exact(4)
        if reply[1] != 0:
            return b""
        remaining = {1: 6, 4: 18}.get(reply[3])
        if remaining is None:
            assert reply[3] == 3
            remaining = read_exact(1)[0] + 2
        read_exact(remaining)
        sock.sendall(b"GET / HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n")
        data = b""
        try:
            while chunk := sock.recv(4096):
                data += chunk
        except ConnectionResetError:
            pass
        return data


def denied_socks(*args, **kwargs):
    try:
        return not fetch_socks(*args, **kwargs)
    except ConnectionError:
        return True


class Handler(http.server.BaseHTTPRequestHandler):
    hits = 0

    def do_GET(self):
        Handler.hits += 1
        body = b"" if self.path == "/generate_204" else b"xhttp-ok"
        self.send_response(204 if not body else 200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


class IPv6HTTPServer(http.server.ThreadingHTTPServer):
    address_family = socket.AF_INET6


with tempfile.TemporaryDirectory() as temporary:
    root = pathlib.Path(temporary)
    key_lines = subprocess.check_output(["xray", "x25519"], text=True)
    keys = dict(line.split(": ", 1) for line in key_lines.splitlines() if ": " in line)
    private_key = keys["PrivateKey"]
    public_key = keys["Password (PublicKey)"]

    def materialize(fixture, fixture_name="test"):
        uuid = "AAAAAAAAAAAAAAAAAAAAAA==" if fixture["args"].get("ss") else UUID
        text = json.dumps(fixture["config"])
        replacements = {
            "uuid": uuid,
            "private_key": private_key,
            "public_key": public_key,
            "short_id": "0123456789abcdef",
        }
        for name, value in replacements.items():
            text = text.replace(f"@xray/{name}@", value)
        if fixture["args"].get("hysteria2"):
            cert = root / f"{fixture_name}-hysteria.crt"
            key = root / f"{fixture_name}-hysteria.key"
            subprocess.run(
                [
                    "openssl", "req", "-x509", "-nodes", "-newkey", "rsa:2048",
                    "-keyout", str(key), "-out", str(cert), "-subj", "/CN=speedtest.dora.im",
                    "-addext", "subjectAltName=DNS:speedtest.dora.im", "-days", "1",
                ],
                check=True,
                capture_output=True,
            )
            text = text.replace("/run/credentials/sing-box.service/hysteria2.crt", str(cert))
            text = text.replace("/run/credentials/sing-box.service/hysteria2.key", str(key))
            text = text.replace("@proxy/passwd@", "test-only-hysteria-credential")
        return json.loads(text)

    # These are disposable test keys, never the repository's SOPS credentials.
    for name, fixture in FIXTURES.items():
        if fixture["core"] == "shoes":
            continue
        path = root / f"{name}.json"
        path.write_text(json.dumps(materialize(fixture, name)))
        command = (
            ["xray", "run", "-test", "-config", str(path)]
            if fixture["core"] == "xray"
            else [fixture["package"], "check", "-c", str(path)]
        )
        result = subprocess.run(
            command,
            capture_output=True,
            text=True,
        )
        assert (
            result.returncode == 0
        ), f"{fixture['core']} parser rejected {name}: {result.stdout} {result.stderr}"

    subprocess.run(
        [
            "openssl",
            "req",
            "-x509",
            "-newkey",
            "rsa:2048",
            "-nodes",
            "-days",
            "1",
            "-subj",
            "/CN=localhost",
            "-addext",
            "subjectAltName=DNS:localhost",
            "-keyout",
            str(root / "target.key"),
            "-out",
            str(root / "target.crt"),
        ],
        check=True,
        capture_output=True,
    )
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.minimum_version = ssl.TLSVersion.TLSv1_3
    context.set_alpn_protocols(["h2", "http/1.1"])
    context.load_cert_chain(root / "target.crt", root / "target.key")
    tls_target = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    # Let worker threads handle handshakes so idle TLS connections cannot block accept.
    tls_target.socket = context.wrap_socket(
        tls_target.socket, server_side=True, do_handshake_on_connect=False
    )
    http_target = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    for target in [tls_target, http_target]:
        threading.Thread(target=target.serve_forever, daemon=True).start()
    try:
        shoes_port = free_port()
        shoes_config = copy.deepcopy(FIXTURES["shoes"]["config"])
        shoes_listener = shoes_config[1]
        shoes_listener.update(address=f"127.0.0.1:{shoes_port}")
        shoes_target = shoes_listener["protocol"]["reality_targets"]["speedtest.dora.im"]
        shoes_target["private_key"] = private_key
        shoes_target["short_ids"] = ["0123456789abcdef"]
        shoes_target["dest"] = f"127.0.0.1:{tls_target.server_port}"
        shoes_target["protocol"]["host"] = "localhost"
        shoes_target["protocol"]["protocol"]["user_id"] = UUID
        shoes_listener["rules"] = [
            {"conditions": {"any_destination": True}, "action": "allow"}
        ]
        shoes_config = shoes_config[:2]
        shoes_dir = root / "shoes-interop"
        shoes_dir.mkdir()
        shoes_path = shoes_dir / "config.yaml"
        shoes_path.write_text(json.dumps(shoes_config))
        with process(
            [FIXTURES["shoes"]["package"], str(shoes_path)], shoes_dir, shoes_port
        ):
            proxy_port = free_port()
            client = materialize(FIXTURES["xrayProxy"])
            client["inbounds"] = [dict(client["inbounds"][1], listen="127.0.0.1", port=proxy_port)]
            client["observatory"].update(
                probeUrl=f"http://127.0.0.1:{http_target.server_port}/generate_204",
                probeInterval="1s",
            )
            for outbound in client["outbounds"][2:]:
                outbound["settings"].update(
                    address="127.0.0.1",
                    port=shoes_port if outbound["tag"] == "proxy-1" else 9,
                )
                outbound["streamSettings"]["realitySettings"]["serverName"] = "localhost"
                xhttp = outbound["streamSettings"]["xhttpSettings"]
                xhttp["host"] = "localhost"
                xhttp["extra"]["xPaddingObfsMode"] = False
            client_dir = root / "shoes-xray-client"
            client_dir.mkdir()
            client_path = client_dir / "config.json"
            client_path.write_text(json.dumps(client))
            with process(["xray", "run", "-config", str(client_path)], client_dir, proxy_port):
                wait_for(
                    lambda: fetch_socks(
                        proxy_port,
                        "127.0.0.1",
                        http_target.server_port,
                        auth=True,
                    ).endswith(b"xhttp-ok"),
                    "Xray XHTTP+REALITY client did not connect to Shoes",
                    timeout=30,
                )

        inbound_port = free_port()
        server = materialize(FIXTURES["xray"])
        server["inbounds"] = server["inbounds"][:1]
        server["inbounds"][0].update(listen="127.0.0.1", port=inbound_port)
        reality = server["inbounds"][0]["streamSettings"]["realitySettings"]
        reality.update(
            target=f"127.0.0.1:{tls_target.server_port}", serverNames=["localhost"]
        )
        server["inbounds"][0]["streamSettings"]["xhttpSettings"]["host"] = "localhost"
        server["dns"] = {"hosts": {"api.openai.com": "127.0.0.1"}}
        # VLESS's upstream private-target protection stays enabled in production.
        server["outbounds"][0]["settings"] = {
            "domainStrategy": "UseIP",
            "finalRules": [
                {
                    "action": "allow",
                    "ip": ["127.0.0.0/8", "::1"],
                    "port": str(http_target.server_port),
                }
            ],
        }
        server_dir = root / "server"
        server_dir.mkdir()
        server_path = server_dir / "config.json"
        server_path.write_text(json.dumps(server))
        with process(
            ["xray", "run", "-config", str(server_path)], server_dir, inbound_port
        ):
            proxy_port = free_port()
            client = materialize(FIXTURES["xrayProxy"])
            client["inbounds"] = [
                dict(client["inbounds"][1], listen="::", port=proxy_port)
            ]
            client["observatory"].update(
                probeUrl=f"http://127.0.0.1:{http_target.server_port}/generate_204",
                probeInterval="1s",
            )
            for outbound in client["outbounds"][2:]:
                outbound["settings"].update(
                    address="127.0.0.1",
                    port=inbound_port if outbound["tag"] == "proxy-1" else 9,
                )
                outbound["streamSettings"]["realitySettings"][
                    "serverName"
                ] = "localhost"
                outbound["streamSettings"]["xhttpSettings"]["host"] = "localhost"
            client_dir = root / "client"
            client_dir.mkdir()
            client_path = client_dir / "config.json"
            client_path.write_text(json.dumps(client))
            with process(
                ["xray", "run", "-config", str(client_path)], client_dir, proxy_port
            ):
                wait_for(
                    lambda: fetch_socks(
                        proxy_port,
                        "api.openai.com",
                        http_target.server_port,
                        auth=True,
                    ).endswith(b"xhttp-ok"),
                    "Health-checked relay never reached the target",
                    timeout=30,
                )
                assert fetch_socks(
                    proxy_port,
                    "api.openai.com",
                    http_target.server_port,
                    "::ffff:127.0.0.1",
                    auth=True,
                ).endswith(b"xhttp-ok")

            denied = copy.deepcopy(client)
            denied_port = free_port()
            denied["inbounds"][0]["port"] = denied_port
            # Map an unowned source to loopback without changing host interfaces.
            for rule in denied["routing"]["rules"]:
                if "source" in rule:
                    rule["source"] = [
                        source
                        for source in SOURCES
                        if "127.0.0.0" not in source and source != "::1/128"
                    ]
            denied_dir = root / "denied"
            denied_dir.mkdir()
            denied_path = denied_dir / "config.json"
            denied_path.write_text(json.dumps(denied))
            with process(
                ["xray", "run", "-config", str(denied_path)], denied_dir, denied_port
            ):
                assert not fetch_socks(
                    denied_port,
                    "api.openai.com",
                    http_target.server_port,
                    auth=True,
                )
                assert not fetch_socks(
                    denied_port, "127.0.0.1", http_target.server_port, auth=True
                )
                assert not fetch_socks(
                    denied_port,
                    "api.openai.com",
                    http_target.server_port,
                    "::ffff:127.0.0.1",
                    auth=True,
                )

            mihomo_port = free_port()
            shared = server["inbounds"][0]["streamSettings"]["xhttpSettings"]
            mihomo = {
                "mixed-port": mihomo_port,
                "bind-address": "127.0.0.1",
                "mode": "rule",
                "log-level": "silent",
                "proxies": [
                    {
                        "name": "relay",
                        "type": "vless",
                        "server": "127.0.0.1",
                        "port": inbound_port,
                        "uuid": UUID,
                        "tls": True,
                        "servername": "localhost",
                        "client-fingerprint": "chrome",
                        "reality-opts": {
                            "public-key": public_key,
                            "short-id": "0123456789abcdef",
                            "support-x25519mlkem768": True,
                        },
                        "network": "xhttp",
                        "xhttp-opts": {
                            "path": shared["path"],
                            "mode": shared["mode"],
                            "host": shared["host"],
                            "x-padding-bytes": shared["extra"]["xPaddingBytes"],
                            "x-padding-obfs-mode": shared["extra"]["xPaddingObfsMode"],
                            "x-padding-placement": shared["extra"]["xPaddingPlacement"],
                            "x-padding-header": shared["extra"]["xPaddingHeader"],
                            "x-padding-method": shared["extra"]["xPaddingMethod"],
                            "reuse-settings": {
                                "max-connections": XMUX["maxConnections"],
                                "h-max-request-times": XMUX["hMaxRequestTimes"],
                                "h-max-reusable-secs": XMUX["hMaxReusableSecs"],
                                "h-keep-alive-period": XMUX["hKeepAlivePeriod"],
                            },
                        },
                    }
                ],
                "rules": ["MATCH,relay"],
            }
            mihomo_dir = root / "mihomo"
            mihomo_dir.mkdir()
            mihomo_path = mihomo_dir / "config.json"
            mihomo_path.write_text(json.dumps(mihomo))
            with process(
                ["mihomo", "-d", str(mihomo_dir), "-f", str(mihomo_path)],
                mihomo_dir,
                mihomo_port,
            ):
                assert fetch_socks(
                    mihomo_port, "127.0.0.1", http_target.server_port
                ).endswith(b"xhttp-ok")

        @contextmanager
        def run_config(name, config, binary, port):
            directory = root / name
            directory.mkdir()
            path = directory / "config.json"
            path.write_text(json.dumps(config))
            command = (
                [binary, "-d", str(directory), "-f", str(path)]
                if binary == "mihomo"
                else [binary, "run", "-c", str(path)]
            )
            with process(command, directory, port):
                yield

        # A second reachable target verifies rejection without depending on timeouts.
        private_target = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        private_v6_target = IPv6HTTPServer(("::1", 0), Handler)
        for target in [private_target, private_v6_target]:
            threading.Thread(target=target.serve_forever, daemon=True).start()
        try:
            # noSocks is asserted statically above; runtime cases need SOCKS.
            for fixture_name in ["default"]:
                server = materialize(FIXTURES[fixture_name])
                server["log"] = {"level": "debug", "timestamp": True}
                inbound_port, trusted_port = free_port(), free_port()
                primary = server["inbounds"][0]
                primary.update(listen="127.0.0.1", listen_port=inbound_port)
                server["inbounds"][1]["listen"] = "127.0.0.1"
                server["inbounds"][1]["listen_port"] = trusted_port
                server["dns"]["servers"] = [
                    {
                        "type": "hosts",
                        "tag": "local",
                        "predefined": {
                            "api.openai.com": ["127.0.0.1"],
                            "private.test": ["127.0.0.1"],
                            "private-v6.test": ["::1"],
                            "mixed.test": ["8.8.8.8", "127.0.0.1"],
                            "unrelated.test": ["127.0.0.1"],
                        },
                    }
                ]
                guard_index = next(
                    i
                    for i, rule in enumerate(server["route"]["rules"])
                    if rule.get("ip_is_private")
                )
                # Only this disposable target port is allowed. The production
                # resolve/private guards remain intact and protect every other port.
                server["route"]["rules"].insert(
                    guard_index,
                    {
                        "inbound": [primary["tag"]],
                        "ip_cidr": ["127.0.0.0/8"],
                        "port": [http_target.server_port],
                        "outbound": "direct",
                    },
                )
                if fixture_name == "default":
                    primary["transport"]["host"] = "localhost"
                    primary["tls"]["server_name"] = "localhost"
                    primary["tls"]["reality"]["handshake"].update(
                        server="127.0.0.1", server_port=tls_target.server_port
                    )
                    shared = primary["transport"]
                    relay = {
                        "name": "relay",
                        "type": "vless",
                        "uuid": UUID,
                        "tls": True,
                        "servername": "localhost",
                        "client-fingerprint": "chrome",
                        "network": "xhttp",
                        "reality-opts": {
                            "public-key": public_key,
                            "short-id": "0123456789abcdef",
                            "support-x25519mlkem768": True,
                        },
                        "xhttp-opts": {
                            "host": "localhost",
                            "path": shared["path"],
                            "mode": shared["mode"],
                            "x-padding-bytes": shared["x_padding_bytes"],
                            "x-padding-obfs-mode": shared["x_padding_obfs_mode"],
                            "x-padding-placement": shared["x_padding_placement"],
                            "x-padding-header": shared["x_padding_header"],
                            "x-padding-method": shared["x_padding_method"],
                            "reuse-settings": {
                                "max-connections": XMUX["maxConnections"],
                                "h-max-request-times": XMUX["hMaxRequestTimes"],
                                "h-max-reusable-secs": XMUX["hMaxReusableSecs"],
                                "h-keep-alive-period": XMUX["hKeepAlivePeriod"],
                            },
                        },
                    }
                else:
                    relay = {
                        "name": "relay",
                        "type": "ss",
                        "cipher": primary["method"],
                        "password": primary["password"],
                    }
                relay.update(server="127.0.0.1", port=inbound_port)
                mihomo_port = free_port()
                mihomo = {
                    "mixed-port": mihomo_port,
                    "bind-address": "127.0.0.1",
                    "mode": "rule",
                    "log-level": "silent",
                    "proxies": [relay],
                    "rules": ["MATCH,relay"],
                }
                with run_config(
                    f"extended-{fixture_name}", server, EXTENDED, inbound_port
                ):
                    with run_config(
                        f"mihomo-{fixture_name}", mihomo, "mihomo", mihomo_port
                    ):
                        # More sessions than pool entries exercise concurrent H2
                        # reuse with the actual Mihomo and Extended binaries.
                        with ThreadPoolExecutor(max_workers=16) as executor:
                            requests = [
                                executor.submit(
                                    fetch_socks,
                                    mihomo_port,
                                    "api.openai.com",
                                    http_target.server_port,
                                )
                                for _ in range(16)
                            ]
                            for request in requests:
                                assert request.result().endswith(b"xhttp-ok")
                        hits_before = Handler.hits
                        for host in [
                            "127.0.0.1",
                            "::1",
                            "::ffff:127.0.0.1",
                            "private.test",
                            "private-v6.test",
                            "mixed.test",
                            "api.openai.com",
                        ]:
                            target_port = (
                                private_v6_target.server_port
                                if host in ["::1", "private-v6.test"]
                                else private_target.server_port
                            )
                            assert denied_socks(mihomo_port, host, target_port), host
                        assert (
                            Handler.hits == hits_before
                        ), "Private guard reached a target"
                        log = (
                            root / f"extended-{fixture_name}" / "process.log"
                        ).read_text()
                        assert (
                            "ip_is_private=true => reject" in log
                        ), "Denied requests did not reach the server guard"
                    # Authorized SOCKS retains real private-domain and mapped-v4 access.
                    for proxy_host in ["127.0.0.1", "::ffff:127.0.0.1"]:
                        assert fetch_socks(
                            trusted_port,
                            "private.test",
                            private_target.server_port,
                            proxy_host,
                            auth=True,
                        ).endswith(b"xhttp-ok")
                    assert fetch_socks(
                        trusted_port,
                        "private-v6.test",
                        private_v6_target.server_port,
                        auth=True,
                    ).endswith(b"xhttp-ok")

                    if fixture_name == "default":
                        peer = materialize(FIXTURES["proxy"])
                        # This fixture verifies relay selection through its log.
                        peer["log"] = {"level": "info", "timestamp": True}
                        peer_port = free_port()
                        peer["inbounds"] = [
                            dict(peer["inbounds"][1], listen_port=peer_port)
                        ]
                        peer["inbounds"][0]["listen"] = "127.0.0.1"
                        peer["dns"] = copy.deepcopy(server["dns"])
                        for outbound in peer["outbounds"]:
                            if outbound["type"] == "vless":
                                outbound.update(
                                    server="127.0.0.1",
                                    server_port=(
                                        inbound_port
                                        if outbound["tag"] == "proxy-1"
                                        else 9
                                    ),
                                )
                                outbound["tls"]["server_name"] = "localhost"
                                outbound["transport"]["host"] = "localhost"
                            elif outbound["type"] == "urltest":
                                outbound.update(
                                    url=f"http://127.0.0.1:{http_target.server_port}/generate_204",
                                    interval="1s",
                                )
                        with run_config("extended-peer", peer, EXTENDED, peer_port):

                            def peer_ready():
                                try:
                                    return fetch_socks(
                                        peer_port,
                                        "api.openai.com",
                                        http_target.server_port,
                                        auth=True,
                                    ).endswith(b"xhttp-ok")
                                except OSError:
                                    return False

                            wait_for(
                                peer_ready,
                                "Extended URLtest did not select the live peer",
                                timeout=30,
                            )
                            assert fetch_socks(
                                peer_port,
                                "unrelated.test",
                                private_target.server_port,
                                auth=True,
                            ).endswith(b"xhttp-ok")
                            assert denied_socks(
                                peer_port,
                                "api.openai.com",
                                private_target.server_port,
                                auth=True,
                            )
                            assert fetch_socks(
                                peer_port,
                                "api.openai.com",
                                http_target.server_port,
                                "::ffff:127.0.0.1",
                                auth=True,
                            ).endswith(b"xhttp-ok")
                            log = (root / "extended-peer" / "process.log").read_text()
                            assert (
                                "outbound/vless[proxy-1]" in log
                            ), "Live relay was not used"

                        for scenario in ["untrusted", "all-down"]:
                            rejected = copy.deepcopy(peer)
                            rejected_port = free_port()
                            rejected["inbounds"][0]["listen_port"] = rejected_port
                            if scenario == "untrusted":
                                rejected["route"]["rules"][0]["rules"][1][
                                    "source_ip_cidr"
                                ] = SING_BOX_SOURCES[:2]
                            else:
                                for outbound in rejected["outbounds"]:
                                    if outbound["type"] == "vless":
                                        outbound["server_port"] = 9
                            with run_config(
                                f"extended-{scenario}",
                                rejected,
                                EXTENDED,
                                rejected_port,
                            ):
                                assert denied_socks(
                                    rejected_port,
                                    "api.openai.com",
                                    http_target.server_port,
                                    auth=True,
                                )
                                if scenario == "untrusted":
                                    assert denied_socks(
                                        rejected_port,
                                        "127.0.0.1",
                                        http_target.server_port,
                                        auth=True,
                                    )
                                    assert denied_socks(
                                        rejected_port,
                                        "api.openai.com",
                                        http_target.server_port,
                                        "::ffff:127.0.0.1",
                                        auth=True,
                                    )
        finally:
            for target in [private_target, private_v6_target]:
                target.shutdown()
                target.server_close()
    finally:
        for target in [http_target, tls_target]:
            target.shutdown()
            target.server_close()

print(
    "Extended/Xray/legacy parsers, credentials/service mapping/firewall, Mihomo XHTTP and SS interop, resolved-private rejection, trusted/mapped SOCKS and relay health/fail-closed selection passed"
)
