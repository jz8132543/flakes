#!/usr/bin/env python3
"""Optional RFC 8489 UDP Binding probe for the migration's two STUN endpoints.

Offline parser regression: python3 -B tests/cortendesk-stun-probe.py --self-test
Explicit external traffic: python3 -B tests/cortendesk-stun-probe.py --network
Remote, without installation or root:
  ssh -oBatchMode=yes -oConnectTimeout=5 fra0.ts \
    python3 -B - --network < tests/cortendesk-stun-probe.py

Uses direct AF_INET/AF_INET6 SOCK_DGRAM sockets, never HTTP/SOCKS libraries or
proxy environment settings. This does NOT bypass OS routing, TUN/VPN, NAT or
transparent interception. DNS facts are the host resolver's A/AAAA results,
not authoritative DNS evidence. Binding success proves neither ICE selection,
peer connectivity, TURN availability nor public-service reliability/permission.
No network access occurs without --network; --self-test works in a sandbox.
"""

import argparse
import ipaddress
import json
import math
import secrets
import socket
import struct
import sys
import time
import unittest

COOKIE = 0x2112A442
ENDPOINTS = ("stun.chat.bilibili.com", "stun.miwifi.com")
PORT = 3478


def binding_request(transaction_id):
    if len(transaction_id) != 12:
        raise ValueError("transaction ID must be 96 bits")
    return struct.pack("!HHI12s", 0x0001, 0, COOKIE, transaction_id)


def parse_binding_response(packet, transaction_id):
    """Require a complete success response and a valid XOR-MAPPED-ADDRESS."""
    if len(transaction_id) != 12 or len(packet) < 20:
        raise ValueError("invalid transaction ID or truncated STUN header")
    message_type, length, cookie, received_id = struct.unpack("!HHI12s", packet[:20])
    if cookie != COOKIE:
        raise ValueError("wrong STUN magic cookie")
    if received_id != transaction_id:
        raise ValueError("wrong STUN transaction ID")
    if message_type != 0x0101:
        raise ValueError(f"not Binding success: 0x{message_type:04x}")
    if length % 4 or len(packet) != 20 + length:
        raise ValueError("invalid STUN message length")
    mapped = None
    offset = 20
    while offset < len(packet):
        if offset + 4 > len(packet):
            raise ValueError("truncated attribute header")
        kind, size = struct.unpack("!HH", packet[offset : offset + 4])
        offset += 4
        end = offset + size
        padded_end = offset + ((size + 3) & ~3)
        if end > len(packet) or padded_end > len(packet):
            raise ValueError("truncated attribute or padding")
        value = packet[offset:end]
        if kind == 0x0020:
            if len(value) < 4 or value[0] != 0:
                raise ValueError("invalid XOR-MAPPED-ADDRESS header")
            family = value[1]
            expected = {1: 8, 2: 20}.get(family)
            if expected is None or size != expected:
                raise ValueError("invalid XOR-MAPPED-ADDRESS family/size")
            mask = struct.pack("!I", COOKIE) + transaction_id
            address = bytes(a ^ b for a, b in zip(value[4:], mask))
            result = {
                "family": "IPv4" if family == 1 else "IPv6",
                "address": str(ipaddress.ip_address(address)),
                "port": struct.unpack("!H", value[2:4])[0] ^ (COOKIE >> 16),
            }
            # RFC 8489 says process the first occurrence of an attribute.
            if mapped is None:
                mapped = result
        offset = padded_end
    if mapped is None:
        raise ValueError("Binding success missing XOR-MAPPED-ADDRESS")
    return mapped


def probe_address(family, address, timeout, attempts):
    started = time.monotonic()
    transaction_id = secrets.token_bytes(12)
    request = binding_request(transaction_id)
    result = {"server": address[0], "port": address[1], "attempts": 0}
    rejected = []
    try:
        with socket.socket(family, socket.SOCK_DGRAM) as udp:
            # Connected UDP restricts replies to the resolved server IP/port.
            udp.connect(address)
            result["local_socket"] = udp.getsockname()
            for attempt in range(1, attempts + 1):
                result["attempts"] = attempt
                udp.send(request)
                deadline = time.monotonic() + timeout
                while True:
                    remaining = deadline - time.monotonic()
                    if remaining <= 0:
                        break
                    udp.settimeout(remaining)
                    try:
                        packet = udp.recv(65535)
                    except socket.timeout:
                        break
                    try:
                        mapped = parse_binding_response(packet, transaction_id)
                    except ValueError as error:
                        rejected.append(str(error))
                        # Bounded deadline and output even if the peer floods.
                        if len(rejected) >= 8:
                            return {
                                **result,
                                "status": "invalid-response",
                                "rejected": rejected,
                            }
                        continue
                    return {
                        **result,
                        "status": "success",
                        "xor_mapped": mapped,
                        "elapsed_ms": round((time.monotonic() - started) * 1000, 2),
                        "rejected": rejected,
                    }
            result["status"] = "invalid-response" if rejected else "udp-timeout"
            result["rejected"] = rejected
    except OSError as error:
        result.update(status="socket-error", error=str(error))
    result["elapsed_ms"] = round((time.monotonic() - started) * 1000, 2)
    return result


def network_probe(timeout, attempts):
    report = {
        "host": socket.gethostname(),
        "timestamp_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "transport": "direct UDP socket; no application proxy; OS routing unchanged",
        "endpoints": [],
    }
    for host in ENDPOINTS:
        endpoint = {"host": host, "port": PORT, "dns": {}, "probes": []}
        for family, record in ((socket.AF_INET, "A"), (socket.AF_INET6, "AAAA")):
            try:
                records = socket.getaddrinfo(
                    host, PORT, family, socket.SOCK_DGRAM, socket.IPPROTO_UDP
                )
                addresses = sorted({entry[4] for entry in records})
            except socket.gaierror as error:
                endpoint["dns"][record] = {"addresses": [], "error": str(error)}
                continue
            endpoint["dns"][record] = {
                "addresses": [address[0] for address in addresses]
            }
            for address in addresses:
                endpoint["probes"].append(
                    {
                        "family": record,
                        **probe_address(family, address, timeout, attempts),
                    }
                )
        report["endpoints"].append(endpoint)
    print(json.dumps(report, indent=2), flush=True)
    # Success requires at least one validated response per endpoint. Missing
    # AAAA is reported, not mistaken for an IPv6 UDP timeout or a global failure.
    return (
        0
        if all(
            any(probe["status"] == "success" for probe in endpoint["probes"])
            for endpoint in report["endpoints"]
        )
        else 1
    )


class BindingParserTests(unittest.TestCase):
    transaction_id = bytes.fromhex("b7e7a701bc34d686fa87dfae")

    def packet(self, value, kind=0x0020, prefix=b""):
        body = prefix + struct.pack("!HH", kind, len(value)) + value
        body += bytes((-len(value)) % 4)
        return (
            struct.pack("!HHI12s", 0x0101, len(body), COOKIE, self.transaction_id)
            + body
        )

    def test_request(self):
        self.assertEqual(
            binding_request(self.transaction_id).hex(),
            "000100002112a442b7e7a701bc34d686fa87dfae",
        )
        with self.assertRaises(ValueError):
            binding_request(b"short")

    def test_rfc5769_xor_mapped_ipv4(self):
        # RFC 5769 section 2.2, the real sample's attribute and expected address.
        value = bytes.fromhex("0001a147e112a643")
        self.assertEqual(
            parse_binding_response(self.packet(value), self.transaction_id),
            {"family": "IPv4", "address": "192.0.2.1", "port": 32853},
        )

    def test_rfc5769_xor_mapped_ipv6_and_unknown_padded_attribute(self):
        # RFC 5769 section 2.3 includes transaction-ID XOR on the last 96 bits.
        value = bytes.fromhex("0002a1470113a9faa5d3f179bc25f4b5bed2b9d9")
        prefix = bytes.fromhex("8022000361626300")
        self.assertEqual(
            parse_binding_response(
                self.packet(value, prefix=prefix), self.transaction_id
            ),
            {
                "family": "IPv6",
                "address": "2001:db8:1234:5678:11:2233:4455:6677",
                "port": 32853,
            },
        )

    def test_reject_wrong_header_cookie_transaction_and_lengths(self):
        packet = self.packet(bytes.fromhex("0001a147e112a643"))
        wrong_cookie = packet[:4] + bytes(4) + packet[8:]
        wrong_id = packet[:8] + bytes(12) + packet[20:]
        wrong_type = b"\x01\x11" + packet[2:]
        for bad in (
            b"",
            packet[:19],
            packet[:-1],
            packet + b"\x00",
            wrong_cookie,
            wrong_id,
            wrong_type,
        ):
            with self.subTest(packet=bad.hex()), self.assertRaises(ValueError):
                parse_binding_response(bad, self.transaction_id)

    def test_reject_missing_or_malformed_xor_mapped_attribute(self):
        for value, kind in (
            (b"abcd", 0x8022),
            (b"\x00\x03\x00\x00abcd", 0x0020),
            (b"\x01\x01\x00\x00abcd", 0x0020),
            (b"\x00\x02\x00\x00abcd", 0x0020),
            (b"\x00", 0x0020),
        ):
            with self.subTest(value=value, kind=kind), self.assertRaises(ValueError):
                parse_binding_response(self.packet(value, kind), self.transaction_id)
        # Attribute claims more bytes than the complete STUN message contains.
        truncated = struct.pack(
            "!HHI12sHH", 0x0101, 4, COOKIE, self.transaction_id, 0x0020, 8
        )
        with self.assertRaises(ValueError):
            parse_binding_response(truncated, self.transaction_id)


def main():
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument(
        "--network",
        action="store_true",
        help="explicitly send external UDP Binding requests",
    )
    mode.add_argument(
        "--self-test",
        action="store_true",
        help="offline deterministic parser regression",
    )
    parser.add_argument(
        "--timeout",
        type=float,
        default=2.0,
        help="seconds per UDP attempt, 0 < timeout <= 30",
    )
    parser.add_argument(
        "--attempts",
        type=int,
        default=2,
        help="bounded retransmissions, 1 <= attempts <= 5",
    )
    args = parser.parse_args()
    if (
        not math.isfinite(args.timeout)
        or not 0 < args.timeout <= 30
        or not 1 <= args.attempts <= 5
    ):
        parser.error("require 0 < finite timeout <= 30 and 1 <= attempts <= 5")
    if args.self_test:
        result = unittest.TextTestRunner(verbosity=2).run(
            unittest.defaultTestLoader.loadTestsFromTestCase(BindingParserTests)
        )
        return 0 if result.wasSuccessful() else 1
    return network_probe(args.timeout, args.attempts)


if __name__ == "__main__":
    sys.exit(main())
