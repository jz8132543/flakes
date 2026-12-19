"""Real CortenDesk 1.5.1 wire tests; all identities are ephemeral test keys.

The legacy test module supplies protobuf/framing/identity helpers, not its
forapi/JWT startup path. TCP relay needs a non-loopback interface because
upstream reserves loopback TCP for its admin console. A sandbox without one
reports that gap; --require-tcp-relay makes it fatal for runtime acceptance.
"""

import argparse
import asyncio
import base64
import hashlib
import hmac
import http.client
import importlib.util
import ipaddress
import json
import os
import socket
import subprocess
import tempfile
import threading
import time
import uuid
from contextlib import AsyncExitStack, ExitStack
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from nacl.public import Box, PrivateKey, PublicKey
from nacl.secret import SecretBox
from websockets.asyncio.client import connect
from websockets.exceptions import ConnectionClosed


def load_helpers(path):
    spec = importlib.util.spec_from_file_location("rustdesk_protocol_helpers", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def scalar(number, value):
    return helpers.varint(number << 3) + helpers.varint(value)


def fields(data):
    return {number: value for number, _, value in helpers.protobuf_fields(data)}


def nested(data, number):
    return fields(fields(data)[number])


def frame(data):
    size = len(data)
    width = next(n for n in range(1, 5) if size < (1 << (8 * n - 2)))
    return ((size << 2) | (width - 1)).to_bytes(width, "little") + data


class SecureSignal:
    """Independent client half of hbb_common tcp.rs secure_tcp version 1."""

    def __init__(self, host, port, public):
        self.stream = socket.create_connection((host, port), timeout=3)
        self.stream.settimeout(3)
        try:
            offer = nested(helpers.read_rendezvous_frame(self.stream), 25)
            assert offer[2] == 1
            signed = offer[1]
            public.verify(signed[:64], signed[64:])
            responder = signed[64:]
            assert len(responder) == 32 and responder[-1] & 0x80
            params = offer[3]
            public.verify(params[:64], params[64:])
            assert params[64:].startswith(b"rdkx-params")
            assert fields(params[75:]) == {1: responder, 2: 1}
            other = Ed25519PrivateKey.generate().public_key()
            try:
                other.verify(signed[:64], responder)
            except InvalidSignature:
                pass
            else:
                raise AssertionError("wrong signing key accepted")
            ephemeral = PrivateKey.generate()
            initiator = bytes(ephemeral.public_key)
            shared = os.urandom(32)
            sealed = Box(ephemeral, PublicKey(responder)).encrypt(shared, bytes(24)).ciphertext
            reply = helpers.field(25, helpers.field(1, initiator) + helpers.field(1, sealed) + scalar(2, 1))
            self.stream.sendall(frame(reply))
            transcript = (1).to_bytes(4, "little") * 2 + initiator + responder
            keys = [hashlib.blake2b(b"rdkx-spl" + bytes([direction]) + transcript,
                                  key=shared, digest_size=32).digest() for direction in (1, 2)]
            assert keys[0] != keys[1]
            self.tx, self.rx = map(SecretBox, keys)
            self.sent = self.received = 0
        except BaseException:
            self.stream.close()
            raise

    def close(self):
        self.stream.close()

    def send(self, data):
        self.sent += 1
        nonce = self.sent.to_bytes(8, "little") + bytes(16)
        self.stream.sendall(frame(self.tx.encrypt(data, nonce).ciphertext))

    def recv(self):
        data = helpers.read_rendezvous_frame(self.stream)
        if len(data) <= 1:
            return data
        self.received += 1
        nonce = self.received.to_bytes(8, "little") + bytes(16)
        return self.rx.decrypt(data, nonce)


def register(device):
    return helpers.field(15, helpers.field(1, device.encode()) +
                         helpers.field(2, uuid.uuid4().bytes) + helpers.field(3, os.urandom(32)))


def check_registration(packet):
    response = nested(packet, 16)
    assert response.get(1, 0) == 0, response
    assert response[2] == 20, response


def secure_signal(port, public, key):
    client = SecureSignal("127.0.0.1", port, public)
    try:
        client.send(register("secure-v1-test"))
        check_registration(client.recv())
        # Two requests prove independent send/receive nonce counters advance.
        for _ in range(2):
            client.send(helpers.field(20, b""))
            assert nested(client.recv(), 21)[1] == client.stream.getsockname()[1]
        client.send(helpers.field(8, helpers.field(1, b"nonexistent") + helpers.field(3, b"wrong-key")))
        assert nested(client.recv(), 11)[3] == 3, "hbbs failed to reject wrong KEY"
    finally:
        client.close()
    print("PASS secure_tcp v1 signed parameters, wrong signer, encrypted registration/NAT, wrong KEY")


def non_loopback_ip():
    try:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as probe:
            # UDP connect selects a route locally; it sends no packet.
            probe.connect(("192.0.2.1", 9))
            address = probe.getsockname()[0]
            if not ipaddress.ip_address(address).is_loopback and address != "0.0.0.0":
                return address
    except OSError:
        pass
    return None


def udp_checks(port):
    for host, family in (("127.0.0.1", socket.AF_INET), ("::1", socket.AF_INET6)):
        if family == socket.AF_INET6:
            try:
                with socket.socket(family, socket.SOCK_DGRAM) as probe:
                    probe.bind((host, 0))
            except OSError:
                print("SKIP IPv6 socket transport: IPv6 loopback unavailable")
                continue
        with socket.socket(family, socket.SOCK_DGRAM) as udp:
            udp.bind((host, 0))
            udp.settimeout(3)
            udp.sendto(helpers.field(6, helpers.field(1, b"udp-registration-test")), (host, port))
            assert 7 in fields(udp.recv(4096))
            udp.sendto(helpers.field(20, b""), (host, port))
            assert nested(udp.recv(4096), 21)[1] == udp.getsockname()[1]
        print(f"PASS UDP registration and NAT response over {host}")


def decode_address(data):
    value = int.from_bytes(data, "little")
    stamp = (value >> 17) & 0xFFFFFFFF
    address = ((value >> 49) - stamp) & 0xFFFFFFFF
    port = ((value & 0xFFFFFF) - (stamp & 0xFFFF)) & 0xFFFF
    return socket.inet_ntoa(address.to_bytes(4, "little")), port


def udp_punch(port, public, key, host):
    v6 = lambda address, port: socket.inet_pton(socket.AF_INET6, address) + port.to_bytes(2, "little")
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as device:
        device.bind(("127.0.0.1", 0))
        device.settimeout(3)
        device.sendto(register("udp-punch-device"), ("127.0.0.1", port))
        assert nested(device.recv(4096), 16).get(1, 0) == 0
        client = SecureSignal(host, port, public)
        try:
            request = (helpers.field(1, b"udp-punch-device") + helpers.field(3, key.encode()) +
                       helpers.field(6, b"1.5.0") + scalar(7, 40000) +
                       helpers.field(10, v6("2001:db8::5", 5000)))
            client.send(helpers.field(8, request))
            punch = nested(device.recv(4096), 9)
            assert punch[4] == 40000
            assert punch[7] == v6("2001:db8::5", 5000)
            assert fields(punch[9])[1] == b"cd1/punch"
            with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as reply:
                reply.bind(("127.0.0.1", 0))
                answer = (helpers.field(1, punch[1]) + helpers.field(2, b"udp-punch-device") +
                          helpers.field(5, b"1.5.0") + helpers.field(7, v6("2001:db8::6", 6000)))
                reply.sendto(helpers.field(10, answer), ("127.0.0.1", port))
                response = nested(client.recv(), 11)
                assert response[9] == 1
                assert response[11] == v6("2001:db8::6", 6000)
                assert decode_address(response[1]) == reply.getsockname()
                assert response[2], "missing signed device identity"
        finally:
            client.close()
    print("PASS UDP punch roundtrip and both IPv6 candidate fields (synthetic addresses, not IPv6 P2P)")


async def read_frame(reader):
    first = await reader.readexactly(1)
    width = (first[0] & 3) + 1
    prefix = first + await reader.readexactly(width - 1)
    return await reader.readexactly(int.from_bytes(prefix, "little") >> 2)


async def relay_pair(port, key, host=None, tcp_first=False):
    pair = uuid.uuid4().hex
    async with AsyncExitStack() as stack:
        async def websocket():
            ws = await stack.enter_async_context(connect(f"ws://127.0.0.1:{port + 2}/ws/relay",
                                                        open_timeout=3, proxy=None))
            await ws.send(helpers.request(pair, key))
            return ws

        if host:
            async def tcp():
                reader, writer = await asyncio.open_connection(host, port)
                stack.callback(writer.close)
                writer.write(frame(helpers.request(pair, key)))
                await writer.drain()
                return reader, writer

            if tcp_first:
                reader, writer = await tcp()
                ws = await websocket()
            else:
                ws = await websocket()
                reader, writer = await tcp()
            for size in (1, 63, 64, 16383, 16384, 262144):
                payload = pair.encode() + os.urandom(size)
                writer.write(frame(payload))
                await writer.drain()
                assert await asyncio.wait_for(ws.recv(), 5) == payload
                await ws.send(payload[::-1])
                assert await asyncio.wait_for(read_frame(reader), 5) == payload[::-1]
        else:
            first, second = await asyncio.gather(websocket(), websocket())
            payload = pair.encode() + os.urandom(32768)
            await first.send(payload)
            assert await asyncio.wait_for(second.recv(), 5) == payload
            await second.send(payload[::-1])
            assert await asyncio.wait_for(first.recv(), 5) == payload[::-1]


async def websocket_checks(signal, relay, key, host):
    async with connect(f"ws://127.0.0.1:{relay + 2}/ws/relay", proxy=None) as wrong:
        await wrong.send(helpers.request(uuid.uuid4().hex, "wrong-key"))
        try:
            await asyncio.wait_for(wrong.recv(), 3)
        except ConnectionClosed:
            pass
        else:
            raise AssertionError("hbbr accepted wrong WS KEY")
    if host:
        reader, writer = await asyncio.open_connection(host, relay)
        try:
            writer.write(frame(helpers.request(uuid.uuid4().hex, "wrong-key")))
            await writer.drain()
            try:
                assert await asyncio.wait_for(reader.read(1), 3) == b""
            except ConnectionResetError:
                pass
        finally:
            writer.close()
            await writer.wait_closed()
    await asyncio.gather(*(relay_pair(relay, key) for _ in range(16)))
    print("PASS hbbr wrong WS KEY and 16 concurrent isolated WS-WS bidirectional pairs at /ws/relay")
    if host:
        await asyncio.gather(*(relay_pair(relay, key, host, bool(i % 2)) for i in range(8)))
        print("PASS hbbr wrong TCP KEY and 8 concurrent TCP-WS pairs, both arrival orders, 1..262144-byte payloads")
    async with connect(f"ws://127.0.0.1:{signal + 2}/ws/id", proxy=None) as ws:
        await ws.send(register("websocket-registration-test"))
        check_registration(await asyncio.wait_for(ws.recv(), 3))
        await ws.send(b"")
        assert await asyncio.wait_for(ws.recv(), 12) == b"", "hbbs heartbeat missing"
        await ws.send(b"")
        await ws.send(helpers.field(20, b""))
        assert nested(await asyncio.wait_for(ws.recv(), 3), 21)[1] > 0
    print("PASS hbbs /ws/id registration, server heartbeat, client heartbeat and subsequent request")


def policy_checks(binary, root, key):
    """Exercise upstream policy enforcement and disk cache, not the identity wrapper."""
    state = root / "policy-signal"
    state.mkdir()
    raw = key.public_key().public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)
    seed = key.private_bytes(serialization.Encoding.Raw, serialization.PrivateFormat.Raw,
                             serialization.NoEncryption())
    private = base64.b64encode(seed + raw)
    (state / "id_ed25519").write_bytes(private)
    (state / "id_ed25519").chmod(0o600)
    public = base64.b64encode(raw).decode()
    (state / "id_ed25519.pub").write_text(public)
    credential = root / "policy-test-secret"
    credential.write_text(uuid.uuid4().hex)
    credential.chmod(0o600)
    secret = credential.read_text()
    tokens = {name: uuid.uuid4().hex for name in ("approved-source", "unapproved-device", "incoming-device")}
    snapshot = {
        "mode": "approved",
        "allow": ["approved-source", "approved-target"],
        "incoming_only": ["incoming-device"],
        "tokens": {hashlib.sha256(token.encode()).hexdigest(): name for name, token in tokens.items()},
        "ip_match": False,
    }
    body = json.dumps(snapshot).encode()
    pulls = []

    class PolicyHandler(BaseHTTPRequestHandler):
        def do_GET(self):
            if self.path != "/api/server/policy":
                status, response = 404, b""
            elif not hmac.compare_digest(self.headers.get("Authorization", ""), f"Bearer {secret}"):
                status, response = 401, b""
            else:
                pulls.append(time.monotonic())
                status, response = 200, body
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(response)))
            self.end_headers()
            self.wfile.write(response)

        def log_message(self, *args):
            pass

    server = HTTPServer(("127.0.0.1", 0), PolicyHandler)
    thread = threading.Thread(target=lambda: server.serve_forever(poll_interval=0.05), daemon=True)
    thread.start()
    online = True
    port = helpers.port_group([-1, 0, 2])
    while server.server_port in (port - 1, port, port + 2):
        port = helpers.port_group([-1, 0, 2])
    env = {name: os.environ[name] for name in ("PATH", "HOME", "TMPDIR") if name in os.environ}
    env.update(KEY="_", RUST_LOG="warn", TEST_HBBS="no", CORTENDESK_POLICY_INTERVAL="1",
               CORTENDESK_CONSOLE_URL=f"http://127.0.0.1:{server.server_port}",
               CORTENDESK_SERVER_SECRET=secret)
    registrations = {name: register(name) for name in
                     ("approved-source", "approved-target", "unapproved-device", "incoming-device")}

    def policy_status():
        with socket.create_connection(("127.0.0.1", port - 1), timeout=0.3) as admin:
            admin.settimeout(0.5)
            admin.sendall(b"policy")
            chunks = []
            while data := admin.recv(4096):
                chunks.append(data)
            return b"".join(chunks).decode()

    def requests():
        with ExitStack() as connections:
            peers = {}
            for name, registration in registrations.items():
                peer = SecureSignal("127.0.0.1", port, key.public_key())
                connections.callback(peer.close)
                peer.send(registration)
                check_registration(peer.recv())
                peers[name] = peer
            denied = (
                ("", "approved-target", "This device is not approved"),
                ("unknown-token", "approved-target", "This device is not approved"),
                (tokens["unapproved-device"], "approved-target", "This device is not approved"),
                (tokens["incoming-device"], "approved-target", "This device is set to incoming only"),
                (tokens["approved-source"], "unapproved-device", "The remote device is not approved"),
            )
            for kind in (8, 18):
                def message(target, token):
                    content = helpers.field(1, target.encode())
                    if kind == 8:
                        content += helpers.field(3, public.encode()) + helpers.field(5, token.encode())
                    else:
                        content += (helpers.field(2, uuid.uuid4().hex.encode()) +
                                    helpers.field(6, public.encode()) + helpers.field(8, token.encode()))
                    return helpers.field(kind, content)

                for token, target, reason in denied:
                    controller = SecureSignal("127.0.0.1", port, key.public_key())
                    try:
                        controller.send(message(target, token))
                        response = nested(controller.recv(), 11 if kind == 8 else 19)
                        assert response[7 if kind == 8 else 6].decode().startswith(reason), response
                        if kind == 8:
                            assert response.get(3, 0) == (0 if target == "unapproved-device" else 3)
                        # A policy refusal must not also deliver a request to its target.
                        peer = peers[target]
                        peer.stream.settimeout(0.1)
                        try:
                            peer.recv()
                        except socket.timeout:
                            pass
                        else:
                            raise AssertionError("denied policy request reached target")
                        finally:
                            peer.stream.settimeout(3)
                    finally:
                        controller.close()
                for target in ("approved-target", "incoming-device"):
                    controller = SecureSignal("127.0.0.1", port, key.public_key())
                    try:
                        controller.send(message(target, tokens["approved-source"]))
                        forwarded = peers[target].recv()
                        if kind == 8:
                            # Same-IP native peers receive FetchLocalAddr, not PunchHole.
                            assert 12 in fields(forwarded), fields(forwarded)
                            assert fields(nested(forwarded, 12)[5])[1] == b"cd1/lan"
                        else:
                            assert nested(forwarded, 18)[1] == target.encode()
                    finally:
                        controller.close()

    try:
        # The HTTP fixture itself must not release the snapshot without the credential.
        connection = http.client.HTTPConnection("127.0.0.1", server.server_port, timeout=2)
        try:
            connection.request("GET", "/api/server/policy")
            response = connection.getresponse()
            assert response.status == 401
            response.read()
        finally:
            connection.close()
        cached_bytes = None
        for cached in (False, True):
            with tempfile.TemporaryFile() as log:
                process = subprocess.Popen([binary, "--port", str(port)], cwd=state, env=env,
                                           stdout=log, stderr=log)
                try:
                    deadline = time.monotonic() + 10
                    while time.monotonic() < deadline:
                        assert process.poll() is None, "policy hbbs exited during startup"
                        try:
                            status = policy_status()
                            ready = ("mode=approved allow=2 incoming_only=1 tokens=3 ip_match=false" in status)
                            if cached:
                                ready = ready and "never (cached)" in status
                            else:
                                ready = ready and "never (cached)" not in status
                            cache = state / "policy_snapshot.json"
                            if ready and cache.exists() and json.loads(cache.read_bytes()) == snapshot:
                                break
                        except (OSError, ValueError):
                            pass
                        time.sleep(0.05)
                    else:
                        raise AssertionError("strict cached policy did not become ready")
                    assert (state / "policy_snapshot.json").stat().st_mode & 0o777 == 0o600
                    requests()
                    assert process.poll() is None
                    if cached:
                        assert (state / "policy_snapshot.json").read_bytes() == cached_bytes
                        assert "never (cached)" in policy_status()
                    else:
                        assert pulls, "hbbs never authenticated to policy fixture"
                        cached_bytes = (state / "policy_snapshot.json").read_bytes()
                    assert (state / "id_ed25519").read_bytes() == private
                    stage = "offline cached restart" if cached else "authenticated HTTP policy"
                    print(f"PASS {stage}: approved/ip_match=false, 10 punch/relay denials without forwarding, "
                          "4 approved token requests forwarded (including incoming-only target)")
                except BaseException:
                    log.seek(0)
                    text = log.read().decode(errors="replace")
                    for value in (secret, *tokens.values()):
                        text = text.replace(value, "[redacted]")
                    print(text)
                    raise
                finally:
                    process.terminate()
                    try:
                        process.wait(timeout=5)
                    except subprocess.TimeoutExpired:
                        process.kill()
                        process.wait(timeout=5)
            if not cached:
                server.shutdown()
                thread.join(timeout=3)
                assert not thread.is_alive(), "policy fixture did not stop"
                server.server_close()
                online = False
                with socket.socket() as probe:
                    probe.settimeout(1)
                    assert probe.connect_ex(("127.0.0.1", server.server_port)) != 0
    finally:
        if online:
            server.shutdown()
            thread.join(timeout=3)
            server.server_close()


def main(args):
    for binary in (args.hbbs, args.hbbr):
        version = subprocess.check_output([binary, "--version"], text=True).strip()
        assert version.endswith("1.5.1"), version
        print(f"VERSION {version}")
    host = non_loopback_ip()
    if not host:
        if args.require_tcp_relay:
            raise AssertionError("non-loopback interface required for real TCP relay")
        print("SKIP TCP-WS relay and full UDP/IPv6 punch: no non-loopback interface (hbbr loopback is admin)")
    with tempfile.TemporaryDirectory(prefix="cortendesk-test-") as directory, ExitStack() as stack:
        root = Path(directory)
        key = Ed25519PrivateKey.generate()
        public = key.public_key()
        raw = public.public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)
        encoded = base64.b64encode(raw).decode()
        signal, relay = (helpers.port_group([-1, 0, 2]), helpers.port_group([0, 2]))
        while abs(signal - relay) < 5:
            relay = helpers.port_group([0, 2])
        processes = []
        for role, binary, port in (("signal", args.hbbs, signal), ("relay", args.hbbr, relay)):
            state = root / role
            state.mkdir()
            if role == "signal":
                seed = key.private_bytes(serialization.Encoding.Raw, serialization.PrivateFormat.Raw,
                                         serialization.NoEncryption())
                (state / "id_ed25519").write_bytes(base64.b64encode(seed + raw))
                (state / "id_ed25519").chmod(0o600)
                (state / "id_ed25519.pub").write_text(encoded)
            log = stack.enter_context(tempfile.TemporaryFile())
            # Do not inherit credentials, policy/JWT settings or local .env files.
            env = {name: os.environ[name] for name in ("PATH", "HOME", "TMPDIR") if name in os.environ}
            env.update(KEY="_" if role == "signal" else encoded, RUST_LOG="warn", TEST_HBBS="no",
                       UDP_PUNCH="Y", IPV6_PUNCH="Y", ALWAYS_USE_RELAY="N", TOTAL_BANDWIDTH="1024")
            process = subprocess.Popen([binary, "--port", str(port)], cwd=state, env=env, stdout=log, stderr=log)
            processes.append((process, log))
        try:
            for port in (signal, relay + 2):
                deadline = time.monotonic() + 10
                while time.monotonic() < deadline:
                    assert all(p.poll() is None for p, _ in processes), "server exited during startup"
                    try:
                        with socket.create_connection(("127.0.0.1", port), timeout=0.2):
                            break
                    except OSError:
                        time.sleep(0.05)
                else:
                    raise AssertionError("server listener did not start")
            secure_signal(signal, public, encoded)
            udp_checks(signal)
            if host:
                udp_punch(signal, public, encoded, host)
            asyncio.run(websocket_checks(signal, relay, encoded, host))
            assert not (root / "relay" / "id_ed25519").exists()
            assert all(p.poll() is None for p, _ in processes)
            print("PASS relay public-only identity; both servers remain running")
            policy_checks(args.hbbs, root, key)
        except BaseException:
            for _, log in processes:
                log.seek(0)
                print(log.read().decode(errors="replace"))
            raise
        finally:
            for process, _ in processes:
                process.terminate()
            for process, _ in processes:
                try:
                    process.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait(timeout=5)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--hbbs", required=True)
    parser.add_argument("--hbbr", required=True)
    parser.add_argument("--helpers", type=Path, required=True)
    parser.add_argument("--require-tcp-relay", action="store_true")
    args = parser.parse_args()
    helpers = load_helpers(args.helpers)
    main(args)
