# CU TCP/UDP Relay

## Port Map

| CU port | TCP                                    | UDP                                                   |
| ------- | -------------------------------------- | ----------------------------------------------------- |
| `50561` | HAProxy to fra0 `8555`                 | Nginx stream to fra0 Hysteria2 `8555`                 |
| `50562` | HAProxy to fra1 `8555`                 | Nginx stream to fra1 Hysteria2 `8555`                 |
| `50563` | HAProxy via fra1 `8554` to fra0 `8555` | Nginx stream via fra1 `8554` to fra0 Hysteria2 `8555` |
| `50564` | HAProxy to sjc2 `8555`                 | Nginx stream to sjc2 Hysteria2 `8555`                 |
| `50566` | Reserved/unused                        | Reserved/unused                                       |

TCP and UDP can share a numeric port because they are separate transport
protocols. HAProxy handles the TCP relay and its selected CU egress paths.
Nginx stream handles UDP datagram sessions; its upstream route uses the
configured destination and kernel routing to choose the source address/family.
The relay does not inspect QUIC Initial SNI or preserve the original client IP.

The kernel-relay mappings for `50561`-`50564` are TCP-only. Their UDP listener
is owned by the optional `services.kernel-relay.udpStreamRelay` submodule,
implemented with the existing Nginx stream module. This avoids nftables UDP
DNAT as requested, at the cost of a userspace datagram relay. It is a transport
compatibility layer, not an ACK/retransmission or loss-recovery optimization.

## TCP Path Selection

HAProxy's per-region TCP backends can balance new connections across configured
CU egress paths. The regional ingress ports select the backend directly, so no
SNI multiplexer is required. The common REALITY SNI remains
`speedtest.dora.im`.

UDP routing is static per service port. Locked HAProxy 3.4.9 supports HTTP/3
termination but not transparent Hysteria2 QUIC forwarding or QUIC SNI-based
backend selection. Nginx is therefore used for UDP, not because it is assumed
to be faster than HAProxy or kernel forwarding.

## Runtime Notes

CU and fra0 were deployed with the TCP/UDP relay generation. The Nginx UDP
relay initially bound its upstream socket to `$server_addr`; this failed with
`EINVAL` when an IPv4 ingress flow resolved an IPv6 backend. Removing that bind
let the kernel select a valid route. A short HTTPS request through Hysteria2
over CU UDP `50561` then succeeded with HTTP 200. No bandwidth benchmark is
claimed by that request.

Logical CU proxies and their `summaryGroup = "cu"` membership are declared in
the subscription host configuration. The common generator expands those
logical nodes into transports and ingress families without CU-specific
conditionals.
