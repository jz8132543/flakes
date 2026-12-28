import contextlib
import json
import os
import runpy
import shlex
import socket
import subprocess
import threading
import time
from collections import Counter
from pathlib import Path

root = Path(os.environ["TMPDIR"])
_, script, fixture = shlex.split(os.environ["collector"])
collect = runpy.run_path(script)["collect"]
mappings = json.loads(Path(fixture).read_text())
mapping_by_port = {mapping["listenPort"]: mapping for mapping in mappings}
for mode in ("configured", "best", "ipv4", "ipv6"):
    directory = root / mode
    config = (directory / "haproxy.cfg").read_text()
    udp_path = directory / "udp.nft"
    udp = udp_path.read_text() if udp_path.exists() else ""
    for port, host in {50561: 1, 50562: 2, 50563: 4, 50564: 3, 50566: 5}.items():
        remote = mapping_by_port[port]["remotePort"]
        v4 = f"192.0.2.{host}"
        v6 = f"2001:db8::{host}"
        assert f"udp dport {port} dnat" not in udp
        endpoint = f"{v4}:{remote}"
        if mode == "configured":
            block = config.split(f"bind [::]:{port} v4v6\n", 1)[1].split("\nlisten ", 1)[0]
            assert "balance roundrobin\n" in block
            paths = [("unicom-v4", v4, "10.105.0.56")]
            if port != 50564:
                paths.extend(
                    [
                        ("unicom-v6", v6, "[2408:8207:25b1:2701:6666:16:3efc:9adf]"),
                        ("mobile-v6", v6, "[2409:8a00:272a:2361:6666:16:3efc:9adf]"),
                    ]
                )
            for name, address, source in paths:
                endpoint = f"[{address}]:{remote}" if ":" in address else f"{address}:{remote}"
                assert f"server {name} {endpoint} source {source}" in block
            assert (directory / f"cache/tcp-{port}.addr").read_text().split() == [v4, v6]
            continue
        if mode == "best" and port != 50564:
            endpoint = f"/run/kernel-relay-race-{port}.sock"
            assert (directory / f"cache/tcp-{port}.addr").read_text().split() == [v4, v6]
        elif mode == "ipv6" and port != 50564:
            endpoint = f"[{v6}]:{remote}"
        assert f"bind [::]:{port} v4v6\n  server s1 {endpoint}\n" in config

for mapping in mappings:
    cache = root / f"best/cache/tcp-{mapping['listenPort']}.addr"
    mapping["addresses"] = cache.read_text().split() if cache.exists() else []
lines = [
    "0 0 [::ffff:127.0.0.1]:50561 192.0.2.99:4567 sk:a cgroup:/system.slice/kernel-relay.service rtt:24/5 bytes_acked:1200",
    "0 0 [::1]:4567 [2001:db8::1]:443 sk:b cgroup:/system.slice/kernel-relay-race-50561.service rtt:136/8 bytes_retrans:90",
    "0 0 127.0.0.1:40000 192.0.2.4:443 sk:c cgroup:/system.slice/kernel-relay.service bytes_received:20",
    "0 0 127.0.0.1:40001 192.0.2.4:443 sk:d cgroup:/system.slice/other.service",
    "0 0 [::ffff:10.105.0.56]:41001 192.0.2.1:443 sk:e cgroup:/system.slice/kernel-relay.service rtt:35/3 bytes_acked:500",
    "0 0 [2408:8207:25b1:2701:6666:16:3efc:9adf]:41002 [2001:db8::1]:443 sk:f cgroup:/system.slice/kernel-relay.service rtt:140/5 bytes_acked:900",
]
state, metrics = collect(
    mappings,
    lines,
    {"a": [200, 0, 0], "b": [0, 0, 50], "e": [200, 0, 0], "f": [300, 0, 0]},
    10,
)
assert set(state) == {"a", "b", "c", "e", "f"}
assert "192.0.2.99" not in str((state, metrics))
assert 'kernel_relay_acked_bytes_per_second{port="50561",segment="domestic"} 100.0' in metrics
assert 'kernel_relay_rtt_seconds{port="50561",segment="international"} 0.10366666666666667' in metrics
assert 'kernel_relay_retransmitted_bytes_per_second{port="50561",segment="international"} 4.0' in metrics
assert 'kernel_relay_path_connections{port="50561",path="unicom-v4"} 1' in metrics
assert 'kernel_relay_path_connections{port="50561",path="unicom-v6"} 1' in metrics
assert 'kernel_relay_path_acked_bytes_per_second{port="50561",path="unicom-v4"} 30.0' in metrics
assert 'kernel_relay_path_acked_bytes_per_second{port="50561",path="unicom-v6"} 60.0' in metrics
assert 'kernel_relay_connections{port="50563",segment="international"} 1' in metrics
assert 'kernel_relay_received_bytes_per_second{port="50563",segment="international"} 0.0' in metrics


@contextlib.contextmanager
def running(*args):
    with subprocess.Popen(args) as process:
        try:
            yield process
        finally:
            process.terminate()
            process.wait(timeout=5)


def wait_ready(process, path):
    for _ in range(300):
        if path.is_socket():
            return
        assert process.poll() is None
        time.sleep(0.01)
    raise TimeoutError(path)


with contextlib.ExitStack() as stack:
    # One loopback port with independent IPv4 and IPv6 receivers.
    listeners = []
    port = 0
    for family, host in ((socket.AF_INET, "127.0.0.1"), (socket.AF_INET6, "::1")):
        listener = stack.enter_context(socket.socket(family))
        listener.bind((host, port))
        port = listener.getsockname()[1]
        listener.listen()
        listener.settimeout(3)
        listeners.append(listener)
    worker = shlex.split(os.environ["worker"])[0]
    addresses = root / "addresses"
    unix = root / "worker.sock"
    process = stack.enter_context(running("systemd-socket-activate", "-l", unix, worker, addresses, str(port), "::1"))
    wait_ready(process, unix)
    frontend = root / "frontend.sock"
    cfg = root / "test.cfg"
    cfg.write_text(
        "defaults\n  mode tcp\n  timeout connect 1s\n  timeout client 4s\n  timeout server 4s\n"
        f"listen test\n  bind {frontend}\n  server worker {unix}\n"
    )
    proxy = stack.enter_context(running("haproxy", "-db", "-f", cfg))
    wait_ready(proxy, frontend)
    for candidates, expected in [("127.0.0.2\n::1", 1), ("127.0.0.1", 0), ("127.0.0.1\n::1", None)]:
        addresses.write_text(candidates)
        with socket.socket(socket.AF_UNIX) as client:
            client.settimeout(4)
            client.connect(str(frontend))
            client.sendall(b"request")
            client.shutdown(socket.SHUT_WR)
            import select

            winners = []
            ready = select.select(listeners, [], [], 3)[0]
            while ready:
                for receiver in ready:
                    with receiver.accept()[0] as connection:
                        connection.settimeout(2)
                        data = connection.makefile("rb").read()
                        if data:
                            assert data == b"request"
                            connection.sendall(b"response")
                            winners.append(listeners.index(receiver))
                ready = select.select(listeners, [], [], 0.1)[0]
            assert len(winners) == 1 and (expected is None or winners == [expected]), (
                f"address candidates {candidates!r} selected receivers {winners!r}"
            )
            assert client.makefile("rb").read() == b"response"


with contextlib.ExitStack() as stack:
    backend = stack.enter_context(socket.socket(socket.AF_INET))
    backend.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    backend.bind(("127.0.0.1", 0))
    backend.listen(6)
    backend.settimeout(5)
    backend_port = backend.getsockname()[1]
    received_sources = []

    def serve_roundrobin():
        for _ in range(6):
            connection, peer = backend.accept()
            with connection:
                received_sources.append(peer[0])
                assert connection.recv(8) == b"request"
                connection.sendall(b"response")

    server_thread = threading.Thread(target=serve_roundrobin)
    server_thread.start()
    frontend = root / "roundrobin.sock"
    config = root / "roundrobin.cfg"
    config.write_text(
        "global\n  maxconn 64\ndefaults\n  mode tcp\n  timeout connect 1s\n"
        "  timeout client 3s\n  timeout server 3s\nlisten balanced\n"
        f"  bind {frontend}\n  balance roundrobin\n"
        f"  server unicom-v4 127.0.0.1:{backend_port} source 127.0.0.2\n"
        f"  server unicom-v6 127.0.0.1:{backend_port} source 127.0.0.3\n"
        f"  server mobile-v6 127.0.0.1:{backend_port} source 127.0.0.4\n"
    )
    proxy = stack.enter_context(running("haproxy", "-db", "-f", config))
    wait_ready(proxy, frontend)
    for _ in range(6):
        with socket.socket(socket.AF_UNIX) as client:
            client.settimeout(3)
            client.connect(str(frontend))
            client.sendall(b"request")
            client.shutdown(socket.SHUT_WR)
            assert client.makefile("rb").read() == b"response"
    server_thread.join(timeout=5)
    assert not server_thread.is_alive()
    assert Counter(received_sources) == Counter({"127.0.0.2": 2, "127.0.0.3": 2, "127.0.0.4": 2})
