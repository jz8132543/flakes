# CU Proxy Transport And Ingress

## Architecture

CU exposes four client ingress addresses:

| Entry          | Destination                             | Address family/network    |
| -------------- | --------------------------------------- | ------------------------- |
| `cu.dora.im`   | `123.121.187.100`                       | IPv4, Unicom/provider NAT |
| `cm.dora.im`   | `183.241.159.135`                       | IPv4, Mobile/provider NAT |
| `cuv6.dora.im` | `2408:8207:25b1:2701:6666:16:3efc:9adf` | IPv6, Unicom              |
| `cmv6.dora.im` | `2409:8a00:272a:2361:6666:16:3efc:9adf` | IPv6, Mobile              |

Each logical proxy node is expanded by `nixos/modules/services/sub/common.nix` into
transport variants (TCP/XHTTP and Hysteria2/QUIC) and address-family leaves.
Nodes that use CU ingress set the generic `entryBalance` flag; the host-owned
`entryBalancePaths` defines the four client addresses. They are independent
connections: one TCP or QUIC connection does not split itself across all four
paths.

CU relays TCP with HAProxy and UDP with Nginx stream. Regional ports `50561`-
`50564` select the corresponding service; TCP and UDP may share the same numeric
port. The kernel-relay mappings for these ports are TCP-only, so UDP does not
use nftables DNAT. Nginx is a userspace QUIC datagram relay, not a TCP-like
transport optimizer; it does not acknowledge or retransmit Hysteria packets.
HAProxy's locked version cannot transparently proxy arbitrary QUIC datagrams,
so UDP cannot reuse its TCP SNI routing.

## Generic Summary Groups

`subscriptionPublisher.nodes[].summaryGroup` optionally names a generic parent
group. `services/sub/common.nix` gathers nodes with the same value, creates that group using
the configured smart scheduler, places it in `ALL`, and omits those children
from `ALL` to avoid duplication. The shared generator does not special-case CU or embed a
provider/host name. For CU, each logical relay node in `fra0/default.nix`
declares `summaryGroup = "cu"`; other nodes can use a different group name or
leave the option unset. Region groups continue to contain their configured
logical nodes and are unaffected by summary-group collapsing.

## Scheduling

The mihomo-smart feed uses its `smart` scheduler for logical groups and
`policy-priority` to express modest preferences. The CU Unicom IPv4 ingress
gets a higher factor; TCP receives a slightly higher factor than UDP. These are
candidate-ranking preferences, not reserved bandwidth or guaranteed exact
connection percentages.

Generated `-FAIR` groups use round-robin for callers that prefer equal
new-connection distribution. Mihomo-smart races TCP candidates in batches and
caches a winner per destination; its UDP dial path tries candidates
sequentially, and winner caching does not automatically transition into
round-robin. The combined behavior “race first TCP and UDP connections, then
become fair” is not implemented by the locked Mihomo-smart version. Clients
need multiple concurrent flows to use both transports; one application flow
always selects one proxy leaf.

## V2RayNG Subscription

The dedicated `v2ray.txt` feed is separate from Mihomo and Meow. For each
logical VLESS server, it emits exactly two standard share URIs: one VLESS
REALITY/XHTTP TCP URI and one Hysteria2 TLS/QUIC UDP URI. It does not include
IPv4/IPv6 leaves, CU ingress variants, smart groups, or intermediate selector
groups. `fra0-cu` therefore uses its logical CU hostname and relay port rather
than the four Mihomo client ingress addresses.

V2RayNG's subscription parser accepts newline-delimited share links (it tries
base64 decoding first, then falls back to raw URI lines), and current V2RayNG
supports both `vless://` and `hysteria2://`. The old feed iterated
Mihomo-expanded leaves and rendered all of them as VLESS, including entries
intended to use UDP; it emitted no Hysteria2 links. The new generator iterates
logical server definitions instead. Hysteria2 URI userinfo carries the SOPS
`proxy/passwd`; because template substitution must remain literal until
sops-nix renders the file, that secret must be URL-safe.

### Runtime Fix And Acceptance (2026-12-20)

The first post-rotation V2Ray failures were caused by stale Shoes credentials,
not URI syntax: the rendered SOPS template and V2Ray feed contained the new
UUID/short ID/password, while the long-running Shoes credential copy still
contained the previous values. A fresh SOPS render now uses the uniquely named
`shoes-config-current.yaml` template and the systemd credential wiring restarts
Shoes with the new copy. Hash-only comparisons matched the rendered template,
loaded credential, and V2Ray feed for every identity and secret; no plaintext
credential was printed or stored.

The live `/v2ray.txt` endpoint returned HTTP 200 and contained 22 valid lines:
11 `vless://` REALITY/XHTTP links and 11 `hysteria2://` TLS/h3 links. A parser
check found 11 complete logical TCP/UDP pairs and no invalid URI fields.
Mihomo-equivalent small HTTPS checks after refresh returned HTTP 204 for direct
fra0 TCP, direct fra0 Hysteria2, fra0-cu TCP, and fra0-cu Hysteria2. The isolated
test process and profiles were removed afterward.

## Congestion Control

The generated Hysteria2 profiles omit fixed `up` and `down` targets and use
Hysteria's default BBR congestion controller. This avoids a configured rate
ceiling but does not guarantee
immediate discovery of provider capacity or bypass external policers. CU's
existing FQ queue configuration remains unchanged.

## Acceptance History

An earlier raw four-independent-TCP-flow test recorded `355.52 Mbps` aggregate
under its documented network and test conditions. It was not a Mihomo
TCP+UDP end-to-end measurement. A later mixed test confirmed that Mihomo could
open TCP and Hysteria flows concurrently, but ran on a substantially slower
client network and is not comparable to the earlier baseline.

Deployment iterations confirmed that CU's four IPv4 TCP relay ports accepted
connections, and a small HTTPS request through the `fra0-cu` Hysteria2 UDP
relay returned HTTP 200 after removing an incompatible Nginx source-address
bind. Several overseas proxy hosts could not be reached over SSH and were
skipped, so their server-side Hysteria listeners were not activated or
runtime-validated in that iteration.

## Functional Connection Acceptance (2026-12-19)

No throughput test was run. An isolated Mihomo instance sent small HTTPS
requests and sampled controller connection chains:

- Eight concurrent requests through `fra0-FAIR` all returned HTTP 200. Live
  chains sampled both `fra0-tcp-ipv4` and `fra0-udp-ipv4` in similar numbers.
  This confirms concurrent TCP and Hysteria use on fra0 over IPv4.
- Eight concurrent requests through `fra0-cu-FAIR` all returned HTTP 200. The
  live chains sampled all four named CU ingress leaves for both TCP and
  Hysteria2. However, standalone v6-leaf requests failed because the client had
  no IPv6 route, so the chain names for those candidates do not prove the
  client established successful v6 ingress connections. The cu-v4 and cm-v4
  TCP/UDP leaves individually returned HTTP 200. CU TCP path metrics
  before/after the TCP burst changed from `8/10/7` to `14/14/14` established
  connections on `unicom-v4/unicom-v6/mobile-v6`, so all three configured
  HAProxy TCP egress paths were active during the check.
- CU Nginx UDP upstream sockets used CU's provider IPv4 and Unicom IPv6 source
  address. No Mobile IPv6 UDP upstream was observed. Nginx UDP routes are
  static per destination and follow the host routing table; unlike HAProxy's
  TCP backend they are not balanced across CU's three named egress paths.
  This acceptance does **not** establish that UDP uses all three exits.
- Eight requests through `tyo0-FAIR` returned HTTP 200 but all observed chains
  were `tyo0-tcp-ipv4`. The deployed tyo0 system has no UDP listener on `8555`,
  so its published Hysteria node cannot connect. Direct tests for
  `tyo0-udp-ipv4` failed. Fra1 and sjc2 also lacked deployed UDP `8555`
  listeners; their TCP leaves worked but relayed UDP leaves failed.
- The test workstation has no IPv6 default route (`ip -6 route get` reports
  network unreachable). TCP IPv6 checks therefore failed before reaching the
  remote servers and do not establish remote IPv6 health. Active Hysteria
  variants also omitted `ip-version`, so the named IPv4/IPv6 variants were not
  pinned. `services/sub/hysteria2.nix` now emits Mihomo's Hysteria `ip-version` per family and its
  regression passes, but this source correction has not yet been deployed.

The direct fra0 IPv4 TCP and UDP leaves both returned HTTP 200. CU's `cu-v4`
and `cm-v4` TCP and UDP ingress leaves also returned HTTP 200. These small
requests are functional checks, not speed benchmarks. All isolated Mihomo
processes and test profiles were stopped and removed after testing.

## IPv6 And First-Byte Follow-Up (2026-12-19)

After the client network gained an IPv6 default route, isolated Hysteria profiles
were explicitly pinned to IPv6 for this check. Small HTTPS HEAD requests to
Google's `generate_204` endpoint returned HTTP 204 on fra0 TCP/UDP IPv6 and on
the CU `cuv6`/`cmv6` TCP/UDP ingress leaves. Median first-byte times over two
requests were approximately `1.12s`/`0.47s` direct fra0 TCP/UDP, `0.34s`/`0.76s`
through CU Unicom IPv6, and `0.36s`/`0.58s` through CU Mobile IPv6. A fresh
`fra0` logical smart group completed five successive HEAD requests with HTTP
204 and median TTFB `0.735s` (median TLS handshake `0.495s`). These figures are
small-sample connection-latency observations, not throughput measurements or
a controlled comparison against the same request over direct physical access;
the direct client route to the selected external endpoint reset/failed during
the baseline attempt, so no numeric proxy-overhead claim is made.

The same IPv6 test failed for tyo0 TCP/UDP. Its DNS name currently resolves to
an IPv4-mapped address, and the deployed tyo0 generation has no UDP/QUIC
listener on 8555. A source-only correction now emits `ip-version` on Hysteria2
leaves as well as VLESS leaves, but it is not yet deployed; before that
correction, the active `*-udp-ipv4` and `*-udp-ipv6` variants were not truly
family-pinned.

Latency implications: a relay necessarily adds a forwarding hop and its RTT;
CU's Nginx stream UDP relay also adds a userspace datagram copy. HTTP requests
over Hysteria establish/ reuse a QUIC session; TCP/XHTTP establishes/reuses
TCP/TLS state. A hidden `-FAIR` round-robin parent can select a slower path for
the first new flow. The default logical `smart` group can rank/probe paths and
cache a winner, which avoids repeatedly choosing a known-slow path, but the
locked Mihomo-smart version only parallel-races TCP candidates after its
deterministic prefix and tries UDP candidates sequentially. For a two-member
TCP/UDP group it does not guarantee simultaneous first-packet racing. Keep
`-FAIR` for intentional balancing and use the logical smart group for normal
latency-sensitive browsing. A robust claim about cold-start page-load impact
requires repeated same-network, same-origin browser/request traces; the HEAD
samples above cannot establish a severe regression or its absence.

### Fair-Group Follow-Up

An additional 8-flow check through `fra0-FAIR` returned HTTP 200 for all flows;
the live chain samples were nearly even between `fra0-tcp-ipv4` and
`fra0-udp-ipv4` (60 vs 56 samples of the active flows). Through
`fra0-cu-FAIR`, eight delayed small HTTPS requests also returned HTTP 200, with
four active TCP and four active Hysteria chains sampled, spanning all four
named CU ingress leaves. A TCP-only 8-flow `fra0-cu-tcp` check used all four
TCP ingress leaves; one request got HTTP 429 from httpbin, the rest HTTP 200.

`tyo0-FAIR` returned HTTP 200 for all eight requests, but every observed chain
was `tyo0-tcp-ipv4`. Inspection confirmed the deployed tyo0 Shoes service has
no UDP listener on 8555, so this is not evidence of TCP/UDP concurrency there.
The currently reachable fra1 and sjc2 Shoes services likewise lacked UDP 8555
listeners; their TCP leaves worked while UDP leaves did not. IPv6 direct leaves
could not be established from arx8 because its current network reports no IPv6
route. The active Hysteria variants also lacked `ip-version`, so their named
family variants were not pinned; the source generator now emits this Mihomo
option and the regression test passes, but that small correction has not been
deployed yet.

CU's TCP path gauges before/after an 8-flow TCP burst on port 50561 showed all
three HAProxy egress paths active (`unicom-v4`, `unicom-v6`, `mobile-v6`; counts
changed from 8/10/7 to 14/14/14). The Nginx UDP upstream socket snapshot showed
CU provider IPv4 and Unicom IPv6 source addresses, but no Mobile IPv6 source.
Nginx UDP is a static per-port stream relay following the host route, not the
three-path HAProxy balancer. Thus only TCP demonstrated use of all three CU
egress paths in this check; UDP did not.
