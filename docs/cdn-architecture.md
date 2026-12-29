# CDN Architecture: Static HAProxy and PowerDNS

## Configuration Source

`nixos/modules/services/cdn/settings.nix` is the pure Nix data source for the origin, control host, accelerated service names, edge addresses, shared-ingress flags, and integer weights. `flake/hosts.nix` derives the CDN host set from the control name and `edges` attribute names. HAProxy route maps and the PowerDNS BIND zone are generated in their owning service modules; generated text is not stored as a second topology source.

Cloudflare keeps the `cdn_ns["fra0"]` resource address for the child-zone delegation and declares one static `*.dora.im` CNAME to `pool.cdn.dora.im`. `chat.dora.im` is an explicit CNAME to `fra0.dora.im`, so it bypasses CDN service routing. CDN service labels such as `m`, `code`, `monitor`, `jellyfin`, `alist`, `office`, and `cloud` must not have exact parent-zone CNAME records: those would override the wildcard. Unrelated precise records remain managed by `cloudflare.tf`.

The former `cdn-generated.json`, `cdnTerraformData`, and `cdn_data` Terraform output have been removed. Nextcloud Talk and DN42 read edge addresses directly from the canonical Nix settings module instead of `lib/data/data.json.cdn`. Terraform still owns Cloudflare DNS state; its plan must be reviewed before any apply because this migration removes per-service CNAME instances and introduces a wildcard record. The `cdn_ns["fra0"]` address is preserved, and the old chat CNAME is declared as a Terraform `moved` address to the ordinary exact-record map.

## Traffic Path

```text
client -> Cloudflare wildcard CNAME -> pool.cdn.dora.im
       -> PowerDNS A/AAAA Lua health pool -> weighted healthy edge
       -> edge HAProxy SNI map -> fra0 HAProxy -> existing application ingress
```

- HAProxy uses the flake-locked 3.5.2 package. Shared defaults live in `nixos/modules/services/haproxy.nix`: `maxconn = min 32768 (max 1024 (ramMB * 4))`, with fallback 4096 when RAM is not configured; connect 4s, client/server/tunnel 15m, HTTP request 10s, and 30s half-close defaults. It does not set `nbthread`, buffer sizes, or a hard systemd memory cap. The shared TCP defaults use `option splice-auto`; the shared stats socket exposes listener FDs and systemd `reloadIfChanged` uses seamless reload.
- CDN edge-to-origin servers use PROXY protocol v2 with `check-send-proxy`; fra0 trusts the configured edge IPv4/IPv6 CIDRs. PROXY v2 is deliberately not a global backend default because Shoes and ordinary application backends may not parse the header.
- CDN origin backends use a 10s health-check interval, two failures to mark down, and three successes to recover. `check-send-proxy` sends the same PROXY v2 preamble as data connections during health checks, matching fra0's `expect-proxy` listener.
- PowerDNS Authoritative 5.1.7 serves a read-only BIND zone generated from the edge weights. It binds only fra0's public IPv4 and IPv6 addresses on port 53; it does not bind wildcard or loopback addresses. Local dnsmasq remains on `127.0.0.1:53`; AdGuardHome/MosDNS and SmartDNS are unchanged.
- PowerDNS checks the edge candidates every 10 seconds with a 3 second timeout and two consecutive failures. Health requests use `https://m.dora.im/_cdn_healthz`, whose hostname is statically resolved to fra0 by `/etc/hosts`; the probe therefore cannot recurse through the CDN wildcard. The candidate address groups make PowerDNS connect to each candidate IP while preserving the URL hostname for TLS SNI/HTTP Host. The endpoint returns plain text `ok`.
- The first PowerDNS Lua address group contains weighted edges; the second contains fra0 as fallback. AAAA candidates omit edges without IPv6. `chat` and the child-zone apex are static origin addresses. DNS TTL is 30 seconds; recursive/client caches and established connections may delay visible changes.
- `cdn-pdns-metrics` is loopback-only. PowerDNS uses `network-online.target` ordering. No `ip_nonlocal_bind` relaxation is configured.

## Shared HAProxy Settings

The global HAProxy module is shared with Shoes and other TCP proxy traffic. It uses host RAM for `maxconn`, leaves thread selection and buffer tuning to HAProxy defaults, and sets common connection, tunnel, HTTP-header, health-check, and half-close timeouts. `option splice-auto`, the admin socket, and seamless reload are shared.

`send-proxy-v2` remains limited to CDN origin server lines. Applying it to all backends would prepend a binary header to Shoes/HTTP upstreams that do not expect PROXY protocol. The CDN source health check uses `check-send-proxy` to avoid sending a bare TCP probe to a receiver that requires PROXY protocol.

## UDP Relay Edges

`fra1` relays TCP and IPv4 UDP port 8554 to fra0 through the kernel relay. `sjc1` relays TCP and IPv4 UDP port 8556 to sjc2. These same-family UDP mappings use nftables NAT and a flowtable limited to established relay flows, with `nf_conntrack_udp_timeout_stream=120`; the NixOS `cdn/service.nix` disables Nginx on direct edges that no longer have a stream listener. `cu` retains its user-space UDP relay because that path performs IPv4-to-IPv6 NAT46, which nftables cannot provide as a same-family flowtable mapping.

The Nix check `kernel-relay-edge-udp-flowtable-test` executes the generated relay update scripts with mocked DNS, interface, and nft commands and checks the resulting flowtable, original destination port, and DNAT mapping. It does not test a live provider network or Tsubasa application session.

## Validation

Focused checks are available without production secrets:

```bash
nix build --no-update-lock-file --builders '' --no-link -L \
  'path:.#checks.x86_64-linux.cdn-haproxy-config' \
  'path:.#checks.x86_64-linux.cdn-haproxy-roles' \
  'path:.#checks.x86_64-linux.cdn-powerdns-zone-check' \
  'path:.#checks.x86_64-linux.cdn-powerdns-integration' \
  'path:.#checks.x86_64-linux.cdn-haproxy-integration' \
  'path:.#checks.x86_64-linux.kernel-relay-edge-udp-flowtable-test'
```

`cdn-powerdns-zone-check` runs `pdnsutil zone check` with the locked PowerDNS package. The PowerDNS integration starts the generated zone and a synthetic `ifurlup` zone on loopback; the HAProxy integration checks SNI dispatch, unknown-SNI rejection, and PROXY v2 forwarding. Host role checks cover all configured edges and control. These are build/sandbox checks, not production DNS/Cloudflare state acceptance.

Before applying Terraform, inspect `terraform plan` for the expected wildcard CNAME, exact chat origin CNAME migration, deletion of old per-service CDN CNAME instances, and no unexpected changes to the NS delegation or unrelated records (`mail`, `cu`, `fra0`, etc.). Terraform is not applied by this module change. After any separately authorized system deployment, verify fra0's public-only PowerDNS listeners, authoritative A/AAAA answers, origin fallback, edge HTTPS SNI, source PROXY v2 handling, and fra1/sjc1 UDP flows on the actual hosts.
