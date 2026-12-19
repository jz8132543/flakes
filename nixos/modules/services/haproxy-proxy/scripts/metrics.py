"""Sample only established relay TCP sockets. Never store peer addresses."""

import ipaddress
import json
import subprocess
import sys
import time
from pathlib import Path


def endpoint(text):
    host, port = text.rsplit(":", 1)
    ip = ipaddress.ip_address(host.strip("[]").split("%")[0])
    return str(getattr(ip, "ipv4_mapped", None) or ip), int(port)


def collect(mappings, lines, previous, elapsed):
    upstream = {}
    balance_paths = {}
    groups = {}
    for mapping in mappings:
        port = mapping["listenPort"]
        for segment in ("domestic", "international"):
            groups[port, segment] = []
        if not mapping["race"]:
            for ip in mapping["addresses"]:
                upstream[str(ipaddress.ip_address(ip)), mapping["remotePort"]] = port
        for path in mapping.get("balancePaths", []):
            source = str(ipaddress.ip_address(path["sourceAddress"]))
            balance_paths[port, source] = path["name"]
            groups[port, f"path:{path['name']}"] = []

    current = {}
    for line in lines:
        if "cgroup:/system.slice/kernel-relay" not in line:
            continue
        _, _, local, peer, info = line.split(None, 4)
        fields = dict(x.split(":", 1) for x in info.split() if ":" in x)
        service = fields["cgroup"].split("/")[-1]
        port = endpoint(local)[1]
        if service == "kernel-relay.service":
            if (port, "domestic") in groups:
                keys = [(port, "domestic")]
            else:
                mapping_port = upstream.get(endpoint(peer))
                keys = [(mapping_port, "international")]
                path = balance_paths.get((mapping_port, endpoint(local)[0]))
                if path is not None:
                    keys.append((mapping_port, f"path:{path}"))
        elif service.startswith("kernel-relay-race-") and service.endswith(".service"):
            port = service.removeprefix("kernel-relay-race-").removesuffix(".service")
            keys = [(int(port), "international")]
        else:
            continue
        # The socket cookie survives sampling, unlike a reused local port.
        cookie = fields["sk"]
        totals = [int(fields.get(field, 0)) for field in ("bytes_acked", "bytes_received", "bytes_retrans")]
        current[cookie] = totals
        old = previous.get(cookie, totals)
        rates = [max(0, new - last) / elapsed for new, last in zip(totals, old)]
        rtt = float(fields["rtt"].split("/")[0]) if "rtt" in fields else None
        for key in keys:
            if key in groups:
                groups[key].append((rtt, rates))

    output = []
    for (port, segment), samples in groups.items():
        labels = f'{{port="{port}",segment="{segment}"}}'
        path_labels = f'{{port="{port}",path="{segment[5:]}"}}' if segment.startswith("path:") else None
        connection_metric = "kernel_relay_path_connections" if path_labels else "kernel_relay_connections"
        rtt_metric = "kernel_relay_path_rtt_seconds" if path_labels else "kernel_relay_rtt_seconds"
        if path_labels:
            output.append(f"{connection_metric}{path_labels} {len(samples)}")
        else:
            output.append(f"{connection_metric}{labels} {len(samples)}")
        rtts = [rtt for rtt, _ in samples if rtt is not None]
        if rtts:
            output.append(f"{rtt_metric}{path_labels or labels} {sum(rtts) / len(rtts) / 1000}")
        for i, name in enumerate(("acked", "received", "retransmitted")):
            rate = sum(rates[i] for _, rates in samples)
            metric = f"kernel_relay_path_{name}_bytes_per_second" if path_labels else f"kernel_relay_{name}_bytes_per_second"
            output.append(f"{metric}{path_labels or labels} {rate}")
    return current, output


def main():
    state = Path("/run/kernel-relay-metrics/sockets.json")
    target = Path("/run/prometheus-node-exporter/kernel-relay.prom")
    mappings = json.loads(Path(sys.argv[1]).read_text())
    for mapping in mappings:
        path = Path(f"/run/kernel-relay/cache/tcp-{mapping['listenPort']}.addr")
        mapping["addresses"] = path.read_text().split() if path.exists() else []
    lines = subprocess.check_output(
        ["ss", "-HntieO", "--cgroup", "state", "established"], text=True
    ).splitlines()
    now = time.monotonic()
    last, previous = json.loads(state.read_text()) if state.exists() else (now - 1, {})
    current, output = collect(mappings, lines, previous, now - last)
    output.append(f"kernel_relay_sample_timestamp_seconds {time.time()}")
    for path, text in ((state, json.dumps([now, current])), (target, "\n".join(output) + "\n")):
        tmp = path.with_suffix(".tmp")
        tmp.write_text(text)
        tmp.replace(path)


if __name__ == "__main__":
    main()
