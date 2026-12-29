{
  config,
  lib,
  pkgs,
  ...
}:
with lib;
let
  cfg = config.services.kernel-relay;

  tcpMappings = filter (m: m.protocol == "tcp" || m.protocol == "both") cfg.mappings;
  udpMappings = filter (m: m.protocol == "udp" || m.protocol == "both") cfg.mappings;
  tcpLoadBalance = m: m.tcpLoadBalance;
  tcpFamily =
    m:
    if m.tcpFamily != null then
      m.tcpFamily
    else if cfg.tcpFamily != null then
      cfg.tcpFamily
    else
      m.ipFamily;
  tcpFamilyType = types.nullOr (
    types.enum [
      "ipv4"
      "ipv6"
      "best"
    ]
  );
  races = filter (m: tcpLoadBalance m != "roundrobin" && tcpFamily m == "best") tcpMappings;
  raceUnit = m: "kernel-relay-race-${toString m.listenPort}";
  raceSockets = map (m: "${raceUnit m}.socket") races;
  balancePath =
    name:
    findFirst (
      path: path.name == name
    ) (throw "Unknown kernel-relay TCP path: ${name}") cfg.tcpBalancePaths;
  balancePathsFor = names: map balancePath names;
  mappingBalancePaths =
    m:
    balancePathsFor (
      if m.tcpBalancePathNames == null then
        map (path: path.name) cfg.tcpBalancePaths
      else
        m.tcpBalancePathNames
    );
  renderBalanceServers =
    {
      cacheKey,
      remoteAddr,
      remotePort,
      paths,
      namePrefix,
    }:
    concatMapStringsSep "\n" (path: ''
      path_addr=$(awk '${
        if path.ipFamily == "ipv4" then "!/:/" else "/:/"
      } {print; exit}' "$CACHE_DIR/${cacheKey}.addr")
      if [ -z "$path_addr" ]; then
        echo "No ${path.ipFamily} address for roundrobin path ${path.name} to ${remoteAddr}" >&2
        exit 1
      fi
      if [ "${path.ipFamily}" = ipv6 ]; then
        path_endpoint="[$path_addr]:${toString remotePort}"
        path_source=${escapeShellArg "[${path.sourceAddress}]"}
      else
        path_endpoint="$path_addr:${toString remotePort}"
        path_source=${escapeShellArg path.sourceAddress}
      fi
      printf '  server %s %s source %s\n' ${escapeShellArg "${namePrefix}${strings.sanitizeDerivationName path.name}"} "$path_endpoint" "$path_source" >> "$HAPROXY_TMP"
    '') paths;

  raceBin = pkgs.runCommand "kernel-relay-race" { nativeBuildInputs = [ pkgs.go ]; } ''
    export GOCACHE=$TMPDIR/go-cache CGO_ENABLED=0
    go build -trimpath -o "$out" ${./scripts/race.go}
  '';

  mkMapName =
    m:
    strings.sanitizeDerivationName (
      if m.name != "" then m.name else "${m.remoteAddr}-${toString m.listenPort}"
    );

  renderTcpBlock =
    m:
    let
      safeName = mkMapName m;
      port = toString m.listenPort;
      family = tcpFamily m;
      balance = tcpLoadBalance m;
      paths = mappingBalancePaths m;
    in
    ''
      resolve_target ${escapeShellArg m.remoteAddr} ${
        if balance == "roundrobin" then "best" else family
      } tcp-${port}
      bind="0.0.0.0:${port}"
      if [ ${
        if cfg.dualStackListen || balance == "roundrobin" then "1" else "0"
      } = 1 ] || [ "$resolved_family" = ipv6 ]; then
        bind="[::]:${port} v4v6"
      fi
      ${
        if balance == "roundrobin" then
          ''
                  cat >> "$HAPROXY_TMP" <<EOF
            listen kr_${safeName}
              bind $bind
              balance roundrobin
            EOF
                  ${renderBalanceServers {
                    cacheKey = "tcp-${port}";
                    inherit (m) remoteAddr remotePort;
                    inherit paths;
                    namePrefix = "";
                  }}
          ''
        else if family == "best" then
          ''
                  endpoint="/run/${raceUnit m}.sock"
                  cat >> "$HAPROXY_TMP" <<EOF
            listen kr_${safeName}
              bind $bind
              server s1 $endpoint
            EOF
          ''
        else
          ''
                  endpoint="$resolved_ip:${toString m.remotePort}"
                  if [ "$resolved_family" = ipv6 ]; then endpoint="[$resolved_ip]:${toString m.remotePort}"; fi
                  cat >> "$HAPROXY_TMP" <<EOF
            listen kr_${safeName}
              bind $bind
              server s1 $endpoint
            EOF
          ''
      }
    '';

  renderUdpBlock = m: ''
    listen_port=${toString m.listenPort}
    remote_port=${toString m.remotePort}
    resolve_target ${escapeShellArg m.remoteAddr} ${m.ipFamily} udp-${toString m.listenPort}
    if [ "$resolved_family" = "ipv4" ]; then
      V4_UDP_ADDRS+="$resolved_ip "
      V4_UDP_PREROUTE+="    udp dport $listen_port dnat to $resolved_ip:$remote_port\n"
      V4_UDP_FLOW+="        iifname \"$DEFAULT_DEV\" udp ct state established,related ct original proto-dst $listen_port flow add @ft\n"
    else
      V6_UDP_ADDRS+="$resolved_ip "
      V6_UDP_PREROUTE+="    udp dport $listen_port dnat to [$resolved_ip]:$remote_port\n"
      V6_UDP_FLOW+="        iifname \"$DEFAULT_DEV\" udp ct state established,related ct original proto-dst $listen_port flow add @ft6\n"
    fi
  '';

  relayScript = pkgs.writeShellScript "kernel-relay-update" ''
        set -euo pipefail

        runtime="''${RUNTIME_DIRECTORY:-/run/kernel-relay}"
        CACHE_DIR="$runtime/cache"
        HAPROXY_FILE="$runtime/haproxy.cfg"
        HAPROXY_TMP="$runtime/haproxy.cfg.new"
        HAPROXY_HASH_FILE="$CACHE_DIR/hash"
        NFT_FILE="$runtime/udp.nft"
        NFT_TMP="$runtime/udp.nft.new"
        mkdir -p "$CACHE_DIR"
        rm -f "$HAPROXY_TMP" "$NFT_TMP"

        force=0
        reload=0
        for arg in "''${@:-}"; do
          case "$arg" in
            --force) force=1 ;;
            --reload) reload=1 ;;
          esac
        done

        resolve_target() {
          local host=$1 family=$2 file="$CACHE_DIR/$3.addr" v4="" v6=""
          if [ "$family" != ipv6 ]; then
            v4=$(getent ahostsv4 "$host" | awk 'NR==1 {print $1}') || v4=""
          fi
          if [ "$family" = ipv6 ] || [ "$family" = best ] || { [ "$family" = both ] && [ -z "$v4" ]; }; then
            # glibc ahostsv6 also returns IPv4-mapped addresses for A-only hosts.
            v6=$(getent ahostsv6 "$host" | awk '!/^::ffff:/ && !seen++ {print $1}') || v6=""
          fi
          if [ -n "$v4$v6" ]; then
            printf '%s\n' "$v4" "$v6" | awk 'NF' > "$file.new"
            mv "$file.new" "$file"
          elif [ ! -s "$file" ]; then
            echo "Cannot resolve $host ($family), refusing partial relay configuration" >&2
            exit 1
          fi
          if [ "$family" = ipv6 ]; then
            resolved_ip=$(awk '/:/{print; exit}' "$file")
          elif [ "$family" = ipv4 ]; then
            resolved_ip=$(awk '!/:/{print; exit}' "$file")
          else
            read -r resolved_ip < "$file"
          fi
          if [ -z "$resolved_ip" ]; then
            echo "Cached addresses for $host do not match $family" >&2
            exit 1
          fi
          resolved_family=ipv4
          if [[ "$resolved_ip" == *:* ]]; then resolved_family=ipv6; fi
        }
        V4_UDP_PREROUTE=""
        V4_UDP_ADDRS=""
        V4_UDP_FLOW=""
        V6_UDP_PREROUTE=""
        V6_UDP_ADDRS=""
        V6_UDP_FLOW=""

        DEFAULT_DEV=$(ip -4 route show default 2>/dev/null | head -n1 | awk '{for(i=1;i<NF;i++) if($i=="dev") print $(i+1)}')
        if [ -z "$DEFAULT_DEV" ]; then DEFAULT_DEV="eth0"; fi

      cat > "$HAPROXY_TMP" <<EOF
    global
      log stdout format raw local0
      maxconn ${toString cfg.haproxy.maxConn}
      nbthread ${toString cfg.haproxy.nbThreads}
      stats socket $runtime/haproxy.sock mode 660 level admin expose-fd listeners
      tune.bufsize ${toString cfg.haproxy.bufsize}

    defaults
      mode tcp
      log global
      option tcplog
      option dontlognull
      option redispatch
      option tcpka
      option clitcpka
      option srvtcpka
    ${optionalString cfg.haproxy.useSplice "  option splice-auto"}
      timeout connect ${cfg.haproxy.timeoutConnect}
      timeout client ${cfg.haproxy.timeoutClient}
      timeout server ${cfg.haproxy.timeoutServer}
      timeout tunnel ${cfg.haproxy.timeoutTunnel}
      timeout client-fin ${cfg.haproxy.timeoutFin}
      timeout server-fin ${cfg.haproxy.timeoutFin}
      retries ${toString cfg.haproxy.retries}
    EOF

        ${concatMapStringsSep "\n" renderTcpBlock tcpMappings}

        ${optionalString (cfg.udpFallback == "nftables" && builtins.length udpMappings > 0) ''
          ${concatMapStringsSep "\n" renderUdpBlock udpMappings}
        ''}

        ${optionalString cfg.haproxy.stats.enable ''
                    cat >> "$HAPROXY_TMP" <<EOF

          listen stats
            mode http
            bind :::${toString cfg.haproxy.stats.port} v4v6
            ${optionalString cfg.haproxy.stats.allowTailscaleOnly ''
              acl is_tailscale src 100.64.0.0/10 fd7a:115c:a1e0::/48 127.0.0.0/8 ::1
              http-request deny if !is_tailscale
            ''}
            stats enable
            stats uri ${cfg.haproxy.stats.uri}
            stats refresh ${cfg.haproxy.stats.refresh}
            http-request use-service prometheus-exporter if { path /metrics }
          EOF
        ''}

        # Validate haproxy config before touching the live files.
        if ! ${pkgs.haproxy}/bin/haproxy -c -f "$HAPROXY_TMP" >/dev/null 2>&1; then
          echo "ERROR: haproxy config validation failed." >&2
          cat "$HAPROXY_TMP" >&2
          exit 1
        fi

        LOCAL_IP4=$(ip -4 addr show dev "$DEFAULT_DEV" | awk '/inet / {print $2}' | cut -d/ -f1 | head -n1)
        LOCAL_IP6=$(ip -6 addr show dev "$DEFAULT_DEV" | awk '/inet6 / && !/fe80/ {print $2}' | cut -d/ -f1 | head -n1)

        V4_NAT_RULE=""
        if [ -n "$V4_UDP_ADDRS" ]; then
          V4_CLEAN_SET=$(echo "$V4_UDP_ADDRS" | xargs echo | tr ' ' ',')
          if [ -n "$LOCAL_IP4" ]; then
            V4_NAT_RULE="    ip daddr { $V4_CLEAN_SET } snat to $LOCAL_IP4"
          else
            V4_NAT_RULE="    ip daddr { $V4_CLEAN_SET } masquerade"
          fi
        fi

        V6_NAT_RULE=""
        if [ -n "$V6_UDP_ADDRS" ]; then
          V6_CLEAN_SET=$(echo "$V6_UDP_ADDRS" | xargs echo | tr ' ' ',')
          if [ -n "$LOCAL_IP6" ]; then
            V6_NAT_RULE="    ip6 daddr { $V6_CLEAN_SET } snat to $LOCAL_IP6"
          else
            V6_NAT_RULE="    ip6 daddr { $V6_CLEAN_SET } masquerade"
          fi
        fi

        # Generate UDP fallback rules only when needed.
        if [ -n "$V4_UDP_PREROUTE" ] || [ -n "$V6_UDP_PREROUTE" ]; then
          cat > "$NFT_TMP" <<NFTEOF
    table ip kernel_relay_udp
    delete table ip kernel_relay_udp
    table ip kernel_relay_udp {
      ${optionalString cfg.enableFlowtable ''
        flowtable ft {
          hook ingress priority -20;
          devices = { $DEFAULT_DEV };
        }
      ''}

      chain prerouting {
        type nat hook prerouting priority dstnat; policy accept;
        ct state invalid drop
    $(printf '%b' "$V4_UDP_PREROUTE")
      }

      chain postrouting {
        type nat hook postrouting priority srcnat; policy accept;
    $(printf '%b' "$V4_NAT_RULE")
      }

      ${optionalString cfg.enableFlowtable ''
          chain forward {
            type filter hook forward priority filter; policy accept;
        $(printf '%b' "$V4_UDP_FLOW")
          }
      ''}
    }
    NFTEOF

          if [ -n "$V6_UDP_PREROUTE" ]; then
            cat >> "$NFT_TMP" <<NFT6EOF

    table ip6 kernel_relay_udp6
    delete table ip6 kernel_relay_udp6
    table ip6 kernel_relay_udp6 {
      ${optionalString cfg.enableFlowtable ''
        flowtable ft6 {
          hook ingress priority -20;
          devices = { $DEFAULT_DEV };
        }
      ''}

      chain prerouting {
        type nat hook prerouting priority dstnat; policy accept;
        ct state invalid drop
    $(printf '%b' "$V6_UDP_PREROUTE")
      }

      chain postrouting {
        type nat hook postrouting priority srcnat; policy accept;
    $(printf '%b' "$V6_NAT_RULE")
      }

      ${optionalString cfg.enableFlowtable ''
          chain forward {
            type filter hook forward priority filter; policy accept;
        $(printf '%b' "$V6_UDP_FLOW")
          }
      ''}
    }
    NFT6EOF
          fi

          if ! nft -c -f "$NFT_TMP" >/dev/null 2>&1; then
            echo "ERROR: nftables UDP fallback validation failed." >&2
            cat "$NFT_TMP" >&2
            exit 1
          fi
        fi

        NEW_HASH="$(
          {
            sha256sum "$HAPROXY_TMP"
            if [ -f "$NFT_TMP" ]; then sha256sum "$NFT_TMP"; fi
          } | sha256sum | awk '{print $1}'
        )"
        OLD_HASH=""
        if [ -f "$HAPROXY_HASH_FILE" ]; then
          OLD_HASH=$(cat "$HAPROXY_HASH_FILE")
        fi

        if [ "$NEW_HASH" = "$OLD_HASH" ] && [ "$force" -eq 0 ]; then
          echo "No relay config changes detected, skipping reload."
          rm -f "$HAPROXY_TMP" "$NFT_TMP"
          exit 0
        fi

        mv "$HAPROXY_TMP" "$HAPROXY_FILE"
        if [ -f "$NFT_TMP" ]; then
          nft -f "$NFT_TMP"
          mv "$NFT_TMP" "$NFT_FILE"
        else
          nft delete table ip kernel_relay_udp 2>/dev/null || true
          nft delete table ip6 kernel_relay_udp6 2>/dev/null || true
          rm -f "$NFT_FILE"
        fi

        if [ "$reload" -eq 1 ]; then
          ${pkgs.systemd}/bin/systemctl reload kernel-relay.service
        fi
        printf '%s\n' "$NEW_HASH" > "$HAPROXY_HASH_FILE"
  '';

  cleanupScript = pkgs.writeShellScript "kernel-relay-cleanup" ''
    nft delete table ip kernel_relay_udp 2>/dev/null || true
    nft delete table ip6 kernel_relay_udp6 2>/dev/null || true
    rm -f /run/kernel-relay/udp.nft /run/kernel-relay/haproxy.cfg /run/kernel-relay/haproxy.cfg.new
    echo "Done."
  '';
in
{
  options.services.kernel-relay = {
    enable = mkEnableOption "TCP relay via haproxy with optional nftables UDP fallback";
    tcpFamily = mkOption {
      type = tcpFamilyType;
      default = null;
      description = "TCP-only override of ipFamily. best races real TCP connections across available address families.";
    };
    tcpBalancePaths = mkOption {
      type = types.listOf (
        types.submodule {
          options = {
            name = mkOption {
              type = types.str;
              description = "Unique HAProxy server name for this egress path.";
            };
            ipFamily = mkOption {
              type = types.enum [
                "ipv4"
                "ipv6"
              ];
              description = "Address family for both the backend and local source address.";
            };
            sourceAddress = mkOption {
              type = types.str;
              description = "Local address HAProxy binds for connections on this path.";
            };
          };
        }
      );
      default = [ ];
      description = "Egress paths used by mapping-level TCP roundrobin balancing.";
    };
    raceIPv6Sources = mkOption {
      type = types.listOf types.str;
      default = [ ];
      description = "Local IPv6 addresses to race in best mode. Empty uses kernel source selection.";
    };
    dualStackListen = mkEnableOption "IPv4 and IPv6 TCP ingress regardless of the backend family";
    segmentMetrics = mkEnableOption "passive TCP segment metrics for the node exporter textfile collector";
    udpStreamRelay = mkOption {
      type = types.submodule {
        options = {
          enable = mkEnableOption "Nginx stream UDP forwarding for proxy relays";
          routes = mkOption {
            default = [ ];
            type = types.listOf (
              types.submodule {
                options = {
                  name = mkOption { type = types.str; };
                  listenPort = mkOption { type = types.port; };
                  remoteAddr = mkOption { type = types.str; };
                  remotePort = mkOption { type = types.port; };
                };
              }
            );
            description = "Static QUIC/UDP routes; a route can share its numeric port with HAProxy TCP.";
          };
          proxyTimeout = mkOption {
            type = types.str;
            default = "5m";
            description = "Idle time between datagrams before releasing the Nginx UDP session.";
          };
        };
      };
      default = { };
      description = "Optional Nginx userspace UDP forwarding, separate from HAProxy's TCP path.";
    };

    mappings = mkOption {
      type = types.listOf (
        types.submodule {
          options = {
            name = mkOption {
              type = types.str;
              default = "";
              description = "Human-readable label for this mapping (used in logs).";
            };
            listenPort = mkOption {
              type = types.port;
              description = "Local port to listen on.";
            };
            remoteAddr = mkOption {
              type = types.str;
              description = "Remote address (IP or hostname) to forward to. DNS is re-resolved periodically.";
            };
            remotePort = mkOption {
              type = types.port;
              description = "Remote port to forward to.";
            };
            protocol = mkOption {
              type = types.enum [
                "tcp"
                "udp"
                "both"
              ];
              default = "both";
              description = "Protocol(s) to forward.";
            };
            tcpFamily = mkOption {
              type = tcpFamilyType;
              default = null;
              description = "Override the relay-wide TCP family for this destination.";
            };
            tcpLoadBalance = mkOption {
              type = types.enum [
                "none"
                "roundrobin"
              ];
              default = "none";
              description = "Distribute new TCP connections across the configured egress paths.";
            };
            tcpBalancePathNames = mkOption {
              type = types.nullOr (types.listOf types.str);
              default = null;
              description = "Optional subset of tcpBalancePaths for this mapping.";
            };
            ipFamily = mkOption {
              type = types.enum [
                "ipv4"
                "ipv6"
                "both"
              ];
              default = cfg.ipFamily;
              description = "Which IP family to use for this specific mapping.";
            };
          };
        }
      );
      default = [ ];
      description = "List of port forwarding mappings.";
    };

    dnsInterval = mkOption {
      type = types.str;
      default = "3min";
      description = "How often to re-resolve DNS and check for changes.";
    };

    enableFlowtable = mkOption {
      type = types.bool;
      default = true;
      description = ''
        Enable nftables flowtable acceleration for established UDP fallback flows.
        This only affects the optional nftables UDP path, not the haproxy TCP path.
      '';
    };

    ipFamily = mkOption {
      type = types.enum [
        "ipv4"
        "ipv6"
        "both"
      ];
      default = "both";
      description = "Default IP family for all mappings.";
    };

    udpFallback = mkOption {
      type = types.enum [
        "nftables"
        "none"
      ];
      default = "nftables";
      description = "How to handle UDP mappings when using the haproxy relay backend.";
    };

    haproxy = mkOption {
      type = types.submodule {
        options = {
          enable = mkOption {
            type = types.bool;
            default = true;
            description = "Enable the haproxy TCP relay backend.";
          };

          nbThreads = mkOption {
            type = types.ints.positive;
            default = 1;
            description = "Number of haproxy worker threads.";
          };

          maxConn = mkOption {
            type = types.ints.positive;
            default = 32768;
            description = "haproxy maxconn.";
          };

          bufsize = mkOption {
            type = types.ints.positive;
            default = 32768;
            description = "haproxy tune.bufsize.";
          };

          timeoutConnect = mkOption {
            type = types.str;
            default = "10s";
          };

          timeoutClient = mkOption {
            type = types.str;
            default = "1h";
          };

          timeoutServer = mkOption {
            type = types.str;
            default = "1h";
          };

          timeoutTunnel = mkOption {
            type = types.str;
            default = "1h";
          };

          timeoutFin = mkOption {
            type = types.str;
            default = "30s";
          };

          retries = mkOption {
            type = types.ints.positive;
            default = 3;
          };

          useSplice = mkOption {
            type = types.bool;
            default = true;
            description = "Enable haproxy splice acceleration when available.";
          };

          stats = mkOption {
            type = types.submodule {
              options = {
                enable = mkOption {
                  type = types.bool;
                  default = false;
                  description = "Enable HAProxy stats web UI and Prometheus metrics.";
                };

                port = mkOption {
                  type = types.port;
                  default = 8404;
                  description = "Port for HAProxy stats web UI.";
                };

                uri = mkOption {
                  type = types.str;
                  default = "/";
                  description = "URI path for HAProxy stats web UI.";
                };

                refresh = mkOption {
                  type = types.str;
                  default = "3s";
                  description = "Auto-refresh interval for HAProxy stats web UI.";
                };

                allowTailscaleOnly = mkOption {
                  type = types.bool;
                  default = true;
                  description = "Restrict access strictly to Tailscale CGNAT IP ranges (100.64.0.0/10 and fd7a:115c:a1e0::/48) and localhost.";
                };
              };
            };
            default = { };
            description = "HAProxy stats web UI options.";
          };
        };
      };
      default = { };
      description = "haproxy relay tuning options.";
    };
  };

  config = mkIf (cfg.enable && cfg.haproxy.enable) {
    assertions = [
      {
        assertion = all (m: tcpLoadBalance m != "roundrobin" || mappingBalancePaths m != [ ]) tcpMappings;
        message = "HAProxy TCP roundrobin requires at least one selected services.kernel-relay.tcpBalancePaths entry.";
      }
      {
        assertion =
          length (unique (map (path: strings.sanitizeDerivationName path.name) cfg.tcpBalancePaths))
          == length cfg.tcpBalancePaths;
        message = "HAProxy TCP balance path names must be unique.";
      }
    ];
    boot.kernel.sysctl = {
      "net.ipv4.ip_forward" = mkDefault 1;
      "net.ipv6.conf.all.forwarding" = mkDefault 1;
      "net.netfilter.nf_conntrack_udp_timeout_stream" = mkDefault 120;
      "net.ipv4.tcp_keepalive_time" = mkDefault 60;
      "net.ipv4.tcp_keepalive_intvl" = mkDefault 10;
      "net.ipv4.tcp_keepalive_probes" = mkDefault 5;
      "net.ipv4.tcp_mtu_probing" = mkDefault 1;
    };

    networking.firewall.allowedTCPPorts = map (m: m.listenPort) tcpMappings;
    networking.firewall.allowedUDPPorts =
      map (m: m.listenPort) udpMappings ++ map (route: route.listenPort) cfg.udpStreamRelay.routes;
    services.nginx = mkIf cfg.udpStreamRelay.enable {
      enable = true;
      streamConfig = ''
        resolver 127.0.0.1 valid=30s ipv6=on;

        ${concatMapStringsSep "\n" (route: ''
          upstream ${route.name} {
            zone ${route.name} 64k;
            server ${route.remoteAddr}:${toString route.remotePort} resolve;
          }
        '') cfg.udpStreamRelay.routes}

        ${concatMapStringsSep "\n" (route: ''
          server {
            listen 0.0.0.0:${toString route.listenPort} udp reuseport;
            listen [::]:${toString route.listenPort} udp reuseport;
            proxy_pass ${route.name};
            proxy_timeout ${cfg.udpStreamRelay.proxyTimeout};
          }
        '') cfg.udpStreamRelay.routes}
      '';
    };
    networking.firewall.interfaces."tailscale0".allowedTCPPorts = mkIf cfg.haproxy.stats.enable [
      cfg.haproxy.stats.port
    ];

    systemd.sockets = listToAttrs (
      map (
        m:
        nameValuePair (raceUnit m) {
          listenStreams = [ "/run/${raceUnit m}.sock" ];
          socketConfig = {
            SocketMode = "0600";
            RemoveOnStop = true;
          };
          partOf = [ "kernel-relay.service" ];
        }
      ) races
    );

    systemd.services =
      listToAttrs (
        map (
          m:
          nameValuePair (raceUnit m) {
            description = "Race TCP connections for relay port ${toString m.listenPort}";
            partOf = [ "kernel-relay.service" ];
            after = [ "kernel-relay.service" ];
            serviceConfig = {
              DynamicUser = true;
              NoNewPrivileges = true;
              ProtectHome = true;
              LimitNOFILE = cfg.haproxy.maxConn * (3 + length cfg.raceIPv6Sources);
              ExecStart = "${raceBin} /run/kernel-relay/cache/tcp-${toString m.listenPort}.addr ${toString m.remotePort} ${escapeShellArgs cfg.raceIPv6Sources}";
            };
          }
        ) races
      )
      // {
        kernel-relay = {
          description = "TCP relay via haproxy with UDP nftables fallback";
          after = [
            "network-online.target"
          ]
          ++ raceSockets
          ++ optionals (cfg.udpFallback == "nftables") [ "nftables.service" ]
          ++ optionals cfg.haproxy.stats.enable [ "tailscaled.service" ];
          wants = [ "network-online.target" ] ++ optionals cfg.haproxy.stats.enable [ "tailscaled.service" ];
          wantedBy = [ "multi-user.target" ];
          requires = raceSockets;

          path = with pkgs; [
            haproxy
            nftables
            glibc.getent
            coreutils
            findutils
            gawk
            iproute2
            systemd
            nettools
          ];

          serviceConfig = {
            Type = "simple";
            Restart = "on-failure";
            RestartSec = "2s";
            RuntimeDirectory = "kernel-relay";
            LimitNOFILE = toString (cfg.haproxy.maxConn * 4);
            ExecStartPre = [ "${relayScript} --force" ];
            ExecStart = "${pkgs.haproxy}/bin/haproxy -W -db -f /run/kernel-relay/haproxy.cfg -p /run/kernel-relay/haproxy.pid";
            ExecReload = "${pkgs.coreutils}/bin/kill -USR2 $MAINPID";
            ExecStopPost = "${cleanupScript}";
          };
        };

        kernel-relay-ddns = {
          description = "Re-resolve DNS for kernel-relay and reload if changed";
          after = [ "kernel-relay.service" ];
          requires = [ "kernel-relay.service" ];

          path = with pkgs; [
            haproxy
            nftables
            glibc.getent
            coreutils
            findutils
            gawk
            iproute2
            systemd
            nettools
          ];

          serviceConfig = {
            Type = "oneshot";
            ExecStart = "${relayScript} --reload";
          };
        };
        kernel-relay-metrics = mkIf cfg.segmentMetrics {
          description = "Collect relay TCP segment metrics";
          after = [ "kernel-relay.service" ];
          path = [ pkgs.iproute2 ];
          serviceConfig = {
            Type = "oneshot";
            RuntimeDirectory = "kernel-relay-metrics";
            RuntimeDirectoryPreserve = "yes";
            TimeoutStartSec = "12s";
            ExecStart = "${pkgs.python3}/bin/python3 ${./scripts/metrics.py} ${
              pkgs.writeText "relay-mappings.json" (
                builtins.toJSON (
                  map (m: {
                    inherit (m) listenPort remotePort;
                    race = tcpLoadBalance m != "roundrobin" && tcpFamily m == "best";
                    balancePaths =
                      if tcpLoadBalance m == "roundrobin" then
                        map (path: {
                          inherit (path) name sourceAddress;
                        }) (mappingBalancePaths m)
                      else
                        [ ];
                  }) tcpMappings
                )
              )
            }";
          };
        };
      };

    systemd.timers.kernel-relay-metrics = mkIf cfg.segmentMetrics {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "30s";
        OnUnitActiveSec = "15s";
        AccuracySec = "1s";
      };
    };

    systemd.timers.kernel-relay-ddns = {
      description = "Timer for kernel-relay DNS re-resolution";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = cfg.dnsInterval;
        OnUnitActiveSec = cfg.dnsInterval;
        AccuracySec = "10s";
      };
    };
  };
}
