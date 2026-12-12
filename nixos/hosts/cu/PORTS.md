# cu 5056x Port Allocation

The provider maps cu's public IPv4 one-to-one only for ports in the `50560`-
`50569` range. The current configuration allocates ports as follows.

| Port    | TCP                                                                       | UDP                                                                |
| ------- | ------------------------------------------------------------------------- | ------------------------------------------------------------------ |
| `50560` | SSH management entry point                                                | Firewall allowed; no service assigned                              |
| `50561` | Kernel relay to `fra0.dora.im:8555`                                       | Firewall allowed; no service assigned                              |
| `50562` | Kernel relay to `fra1.dora.im:8555`                                       | Firewall allowed; no service assigned                              |
| `50563` | Kernel relay to `fra1.dora.im:8554`                                       | Firewall allowed; no service assigned                              |
| `50564` | Kernel relay to `sjc2.dora.im:8555`                                       | Firewall allowed; no service assigned                              |
| `50565` | Unassigned                                                                | Tailscale Peer Relay                                               |
| `50566` | RustDesk relay entry; nftables redirects to local TCP `21117`             | Firewall allowed; no service assigned                              |
| `50567` | EasyTier WebSocket port configured, but EasyTier is disabled by default   | EasyTier QUIC port configured, but EasyTier is disabled by default |
| `50568` | Firewall allowed; no service assigned                                     | DN42 NAT-T                                                         |
| `50569` | Traefik alternate HTTPS entry point, also used by the cu LiveKit endpoint | Firewall allowed; no service assigned                              |

The NixOS firewall currently allows both TCP and UDP for the entire range. A
firewall allowance does not mean a service is listening on that protocol and
port. TCP and UDP with the same port number are separate transport endpoints;
for example, a TCP service can use `50565` while the UDP Tailscale Peer Relay
continues to use UDP `50565`.

Tailscale's normal peer-to-peer transport is also UDP and is separate from the
Peer Relay listener. It uses the configured `services.tailscale.port` (normally
UDP `41641`); direct IPv4 connectivity through cu therefore depends on NAT and
firewall reachability for that transport. The Peer Relay listener does not
replace the direct-connection UDP endpoint.

Sources: `default.nix`, `../../modules/base/tailscale.nix`,
`../../modules/services/rustdesk-server/cluster.nix`, and
`../../modules/services/networking/dn42/mesh.nix`.
