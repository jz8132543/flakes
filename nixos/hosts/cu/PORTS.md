# cu 5056x Port Allocation

The provider maps cu's public IPv4 one-to-one only for ports in the `50560`-
`50569` range. The current configuration allocates ports as follows.

| Port    | TCP                                                               | UDP                                                  |
| ------- | ----------------------------------------------------------------- | ---------------------------------------------------- |
| `50560` | HAProxy SSH ingress to the preserved local SSH port `1022`        | Firewall allowed; no service assigned                |
| `50561` | HAProxy TCP relay to `fra0.dora.im:443`                           | Tsubasa UDP relay to `fra0.dora.im:8555`             |
| `50562` | HAProxy TCP relay to `fra1.dora.im:443`                           | Tsubasa UDP relay to `fra1.dora.im:8555`             |
| `50563` | HAProxy TCP relay to `tyo1.dora.im:443`                           | Tsubasa UDP relay to `tyo1.dora.im:8555`             |
| `50564` | HAProxy TCP relay to `sjc2.dora.im:443`                           | Tsubasa UDP relay to `sjc2.dora.im:8555`             |
| `50565` | Unassigned                                                        | Tailscale Peer Relay                                 |
| `50566` | HAProxy TCP relay to `hkg5.dora.im:443`                           | Tsubasa UDP relay to `hkg5.dora.im:8555`             |
| `50567` | Reserved EasyTier WebSocket bootstrap; currently disabled         | Reserved EasyTier QUIC bootstrap; currently disabled |
| `50568` | Firewall allowed; no service assigned                             | DN42 NAT-T                                           |
| `50569` | HAProxy alternate HTTPS: existing apps and CortenDesk `/ws/relay` | HAProxy HTTP/3                                       |

The NixOS firewall opens the assigned protocol endpoints. TCP and UDP with the
same port number are separate transport endpoints; for example, TCP `50560` is
HAProxy's SSH ingress while UDP `50560` has no service assigned.

The regional service port selects the backend. HAProxy balances TCP connections
over configured CU egress paths and connects to each proxy host's shared TLS
port `443`; Tsubasa's UDP relays continue to use the original `8555` listener.
The CU kernel-relay mappings are TCP-only, so UDP `50561`-`50564` does not use
nftables DNAT. `50564` can only reach sjc2 via IPv4 because sjc2 is IPv4-only.

Tailscale's normal peer-to-peer transport is also UDP and is separate from the
Peer Relay listener. It uses the configured `services.tailscale.port` (normally
UDP `41641`); direct IPv4 connectivity through cu therefore depends on NAT and
firewall reachability for that transport. The Peer Relay listener does not
replace the direct-connection UDP endpoint.

## CortenDesk Relay

Generation 117 removed the `50566` redirect and both firewall allowances.
The relay guard drops non-loopback access to native TCP `21117` and its
derived WebSocket listener on TCP `21119`. No dedicated public relay port
is needed.

`wss://cu.dora.im:50569/ws/relay` uses only HAProxy's `https-alt` entry point,
preserves the path, and forwards to `127.0.0.1:21119`. Non-loopback access to
`21119` is dropped. Only loopback proxies are trusted for forwarded client IPs;
public clients cannot supply trusted XFF or PROXY protocol headers. Other
paths and existing HTTPS applications keep their existing routes. The previous
Traefik deployment passed TLS 1.3 and bidirectional WSS relay tests from the
deployment workstation. The HAProxy replacement has been syntax-checked but not
deployed; runtime WSS acceptance remains unverified. A connection from fra0 to
cu's public IPv4 previously timed out.

The upstream `rustdesk-relay` unit and `/var/lib/rustdesk` state directory are
preserved. It loads only the existing public-key credential, not the center's
private signing key. CortenDesk Server `1.5.1` bandwidth values are in
`1024 * 1024` bit/s units: per-session and downgraded limits stay at `128`,
while aggregate `572.20458984375` equals the `600,000,000` bit/s link budget.
This application budget does not reserve bandwidth against other services.

## TURN Inventory And Deferral

The LiveKit suite has since been removed from NixOS and Terraform declarations.
The 2026-12-13 observations below are historical; runtime listeners and DNS
records remain until the hosts are switched and the user applies Terraform.

Read-only SSH inventory on 2026-12-13 confirmed the following, without reading
credentials or restarting services:

- `eth0` has private IPv4 `10.105.0.56/20` and public IPv6, not a local public IPv4.
- Global `services.coturn` and Nextcloud Talk's coturn are disabled on cu. The shared coturn integration elsewhere uses `3479`/`5349` with auth-secret authentication; it is not a static-credential CortenDesk instance.
- The previous `livekit-suite-turn` and `livekit-suite-turn-proxy` were observed active, bound to cu's configured public IPv6 on UDP/TCP `3480` and TCP `5351`; the proxy also listened on `127.0.0.1:5351`. These services are now removed from configuration and will stop when the host is switched.
- The previous LiveKit relay pools used UDP `64000`-`64499` and `64500`-`64999`, and advertised `livekit-turn-cu.dora.im`. Those ports are no longer assigned by NixOS and do not establish a CortenDesk TURN allocation.
- UDP `50560`-`50564` and TCP `50565` had no listeners in that snapshot. They remain unassigned candidates, not an approved or validated TURN allocation. UDP `50569` is already HTTP/3, not free.
- EasyTier is disabled in the evaluated configuration and was inactive in the runtime snapshot. Its `50567` assignments remain reserved; they are not newly reassigned.

No dedicated CortenDesk TURN instance is enabled. Empty local listener slots
and a firewall allowance do not establish provider NAT mapping, usable public
allocation addresses, or bidirectional relay capacity. No vendor per-port
confirmation or authenticated Allocate/Permission/ChannelBind/payload/Refresh/
release, wrong-credential, or exhaustion tests were obtained for the proposed
four-port UDP `50561`-`50564` pool. The former IPv6-only LiveKit deployment
could not validate that IPv4 pool; it is now retired and its endpoints are not
added to CortenDesk ICE.

Sources: `default.nix`, `../../modules/base/tailscale.nix`,
`../../modules/services/cortendesk/relay.nix`,
`../../modules/nextcloud/{talk-edge,data}.nix`,
`../../modules/services/stun.nix`, and
`../../modules/services/networking/dn42/mesh.nix`. Bandwidth and listener
semantics were checked against CortenDesk Server `v1.5.1`'s `src/hbbr.rs`,
`src/relay_server.rs`, and `docs/environment-variables.md`.
