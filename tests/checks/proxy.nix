{
  config,
  lib,
  fra0Pkgs,
  ...
}:
{
  kernel-relay-test =
    let
      host = config.flake.nixosConfigurations.cu;
      services = host.config.systemd.services;
      relay = host.config.services.kernel-relay;
      firewall = host.config.networking.firewall;
      overrideHost =
        family:
        (host.extendModules {
          modules = [
            {
              services.kernel-relay.tcpFamily = lib.mkForce family;
              services.kernel-relay.tcpBalancePaths = lib.mkForce [ ];
              services.kernel-relay.mappings = lib.mkForce (
                map (m: m // { tcpLoadBalance = "none"; }) host.config.services.kernel-relay.mappings
              );
            }
          ];
        });
      ipv4Services = (overrideHost "ipv4").config.systemd.services;
      ipv6Services = (overrideHost "ipv6").config.systemd.services;
      bestServices = (overrideHost "best").config.systemd.services;
    in
    assert !(services.kernel-relay-ddns.serviceConfig ? RuntimeDirectory);
    assert relay.udpStreamRelay.enable;
    assert lib.all (
      m:
      let
        udpRoutes = lib.filter (route: route.listenPort == m.listenPort) relay.udpStreamRelay.routes;
      in
      m.protocol == "tcp"
      && m.listenPort != host.config.services.tailscalePeerRelay.port
      && lib.elem m.listenPort firewall.allowedTCPPorts
      && lib.elem m.listenPort firewall.allowedUDPPorts
      && lib.length udpRoutes == 1
      && (builtins.head udpRoutes).remoteAddr == m.remoteAddr
      && (builtins.head udpRoutes).remotePort == host.config.ports.proxy-public
    ) relay.mappings;
    assert lib.length relay.udpStreamRelay.routes == lib.length relay.mappings;
    assert lib.all (
      route: route.remotePort == host.config.ports.proxy-public
    ) relay.udpStreamRelay.routes;
    assert services.kernel-relay.requires == [ ];
    assert
      bestServices.kernel-relay.requires == [
        "kernel-relay-race-50561.socket"
        "kernel-relay-race-50562.socket"
        "kernel-relay-race-50563.socket"
        "kernel-relay-race-50566.socket"
      ];
    host.pkgs.runCommand "kernel-relay-test"
      {
        nativeBuildInputs = with host.pkgs; [
          python3
          haproxy
          systemd
          gawk
        ];
        configuredUpdate = lib.head services.kernel-relay.serviceConfig.ExecStartPre;
        ipv4 = lib.head ipv4Services.kernel-relay.serviceConfig.ExecStartPre;
        ipv6 = lib.head ipv6Services.kernel-relay.serviceConfig.ExecStartPre;
        best = lib.head bestServices.kernel-relay.serviceConfig.ExecStartPre;
        worker = bestServices.kernel-relay-race-50561.serviceConfig.ExecStart;
        collector = services.kernel-relay-metrics.serviceConfig.ExecStart;
      }
      ''
        getent() {
          if [ "''${offline:-0}" = 1 ]; then return 2; fi
          case "$2" in
            fra0.*) id=1 ;;
            fra1.*) id=2 ;;
            sjc2.*) id=3 ;;
            tyo1.*) id=4 ;;
            hkg5.*) id=5 ;;
            *) return 2 ;;
          esac
          if [ "$1" = ahostsv4 ]; then
            printf '192.0.2.%s STREAM\n' "$id"
          else
            printf '::ffff:192.0.2.%s STREAM\n2001:db8::%s STREAM\n' "$id" "$id"
          fi
        }
        ip() { return 0; }
        nft() { return 0; }
        export -f getent ip nft
        for mode in configured best ipv4 ipv6; do
          export RUNTIME_DIRECTORY="$TMPDIR/$mode"
          case "$mode" in
            configured)
              ''${configuredUpdate}
              offline=1 ''${configuredUpdate}
              ;;
            *)
              ''${!mode}
              offline=1 ''${!mode}
              ;;
          esac
        done
        python3 -B ${../kernel-relay-test.py}
        touch "$out"
      '';

  kernel-relay-edge-udp-flowtable-test =
    let
      fra1 = config.flake.nixosConfigurations.fra1.config;
      sjc1 = config.flake.nixosConfigurations.sjc1.config;
    in
    assert !fra1.services.kernel-relay.udpStreamRelay.enable;
    assert !sjc1.services.kernel-relay.udpStreamRelay.enable;
    assert !fra1.services.nginx.enable;
    assert !sjc1.services.nginx.enable;
    assert lib.elem 8554 fra1.networking.firewall.allowedUDPPorts;
    assert lib.elem 8556 sjc1.networking.firewall.allowedUDPPorts;
    assert fra1.boot.kernel.sysctl."net.netfilter.nf_conntrack_udp_timeout_stream" == 120;
    assert sjc1.boot.kernel.sysctl."net.netfilter.nf_conntrack_udp_timeout_stream" == 120;
    fra0Pkgs.runCommand "kernel-relay-edge-udp-flowtable-test"
      {
        nativeBuildInputs = [
          fra0Pkgs.bash
          fra0Pkgs.coreutils
          fra0Pkgs.gawk
          fra0Pkgs.gnugrep
          fra0Pkgs.nftables
          fra0Pkgs.iproute2
        ];
        fra1Script = lib.head fra1.systemd.services.kernel-relay.serviceConfig.ExecStartPre;
        sjc1Script = lib.head sjc1.systemd.services.kernel-relay.serviceConfig.ExecStartPre;
      }
      ''
        getent() {
          if [ "$1" = ahostsv4 ]; then printf '192.0.2.20 STREAM\n'; else return 2; fi
        }
        ip() {
          case "$*" in
            "-4 route show default") printf 'default via 192.0.2.1 dev eth0\n' ;;
            "-4 addr show dev eth0") printf ' inet 192.0.2.10/24 scope global eth0\n' ;;
            "-6 addr show dev eth0") return 0 ;;
            *) return 0 ;;
          esac
        }
        nft() {
          if [ "$1" = -f ]; then cp "$2" "$NFT_CAPTURE"; fi
          return 0
        }
        export -f getent ip nft
        for item in "8554:$fra1Script" "8556:$sjc1Script"; do
          port=''${item%%:*}
          script=''${item#*:}
          export RUNTIME_DIRECTORY="$TMPDIR/$port" NFT_CAPTURE="$TMPDIR/$port.nft"
          mkdir -p "$RUNTIME_DIRECTORY"
          bash -c "$script"
          grep -Fq 'flowtable ft {' "$NFT_CAPTURE"
          grep -Fq "ct original proto-dst $port flow add @ft" "$NFT_CAPTURE"
          grep -Fq "udp dport $port dnat to 192.0.2.20:${toString fra1.ports.proxy-public}" "$NFT_CAPTURE"
        done
        touch "$out"
      '';

  mihomo-runtime-policy-test =
    let
      source = lib.fileset.toSource {
        root = ../../.;
        fileset = lib.fileset.unions [
          ../test-mihomo-runtime-policy.py
          ../../nixos/modules/desktop/mihomo/scripts/mihomo-runtime-policy.py
        ];
      };
    in
    fra0Pkgs.runCommand "mihomo-runtime-policy-test"
      {
        nativeBuildInputs = [ (fra0Pkgs.python3.withPackages (ps: [ ps.pyyaml ])) ];
        routing = builtins.toJSON (
          import ../ssh-public-tcp-routing-test.nix {
            inherit lib;
            pkgs = fra0Pkgs;
          }
        );
      }
      ''
        python3 -B ${source}/tests/test-mihomo-runtime-policy.py -v
        printf '%s\n' "$routing" > "$out"
      '';

  mihomo-subscription-test =
    let
      host = config.flake.nixosConfigurations.arx8;
      source = lib.fileset.toSource {
        root = ../../.;
        fileset = lib.fileset.unions [
          ../test-mihomo-subscription.py
          ../../nixos/modules/desktop/mihomo/scripts/mihomo-subscription.sh
        ];
      };
    in
    assert lib.all
      (
        name:
        let
          edge = config.flake.nixosConfigurations.${name}.config;
          listeners = builtins.fromJSON edge.sops.templates."shoes-config-current.yaml".content;
        in
        edge.systemd.services.shoes.enable
        && !edge.services.sing-box.enable
        && !edge.services.xray.enable
        && lib.elem 8555 edge.networking.firewall.allowedTCPPorts
        && lib.elem 8555 edge.networking.firewall.allowedUDPPorts
        && lib.any (l: l.address or null == "[::]:8555" && l.protocol.type == "tls") listeners
        && edge.systemd.services.tsubasa.enable
      )
      [
        "tyo1"
        "hkg5"
        "hkg0"
        "sjc0"
      ];
    host.pkgs.runCommand "mihomo-subscription-test"
      {
        nativeBuildInputs = [
          (host.pkgs.python3.withPackages (ps: [ ps.pyyaml ]))
          host.pkgs.bash
          host.pkgs.coreutils
          host.pkgs.meow-rs
          host.pkgs.yq-go
        ];
        updater = host.config.system.build.mihomoSubscriptionUpdater;
        PUBLISHED_MIHOMO_CONFIG =
          config.flake.nixosConfigurations.fra0.config.sops.templates."subscription/mihomo.yaml".file;
        PUBLISHED_MIHOMO_SMART_CONFIG =
          config.flake.nixosConfigurations.fra0.config.sops.templates."subscription/mihomo-smart.yaml".file;
        PUBLISHED_ASTER_CONFIG =
          config.flake.nixosConfigurations.fra0.config.sops.templates."subscription/aster.yaml".file;
        PUBLISHED_MEOW_CONFIG =
          config.flake.nixosConfigurations.fra0.config.sops.templates."subscription/meow.yaml".file;
        PUBLISHED_VLESS_URIS =
          config.flake.nixosConfigurations.fra0.config.sops.templates."subscription/v2ray.txt".file;
        PUBLISHED_HONK_URIS =
          config.flake.nixosConfigurations.fra0.config.sops.templates."subscription/honk.txt".file;
        PUBLISHED_HEALTH_CHECK_URL =
          config.flake.nixosConfigurations.fra0.config.services.subscriptionPublisher.healthCheckUrl;
        MIHOMO_REAL_BIN = lib.getExe host.config.services.mihomo.package;
        MIHOMO_SMART_BIN = lib.getExe host.pkgs.nur.repos.zerozawa.mihomo-smart;
        ASTER_BIN = lib.getExe host.pkgs.aster-core;
        MIHOMO_BIN = lib.getExe fra0Pkgs.mihomo;
        # The updater invokes Aster by absolute path because the fork's program
        # name differs from upstream Mihomo.
        MIHOMO_UPDATER_SCRIPT = lib.getExe host.config.system.build.mihomoSubscriptionUpdater;
        # Geo databases are needed to validate the published document with the
        # real kernel binary; the updater service itself no longer touches them.
        MIHOMO_GEOIP = "${fra0Pkgs.v2ray-geoip}/share/v2ray/geoip.dat";
        MIHOMO_GEOSITE = "${fra0Pkgs.v2ray-domain-list-community}/share/v2ray/geosite.dat";
        MIHOMO_MMDB = fra0Pkgs.dbip-country-lite.mmdb;
        # Check the merged upstream sandbox, including the no-updater case.
        MIHOMO_DIRECTORY_CASES = builtins.unsafeDiscardStringContext (
          builtins.toJSON (
            map
              (
                subscription:
                let
                  cfg =
                    (host.extendModules {
                      modules = [ { services.mihomo.subscription.enable = lib.mkForce subscription; } ];
                    }).config;
                in
                {
                  inherit subscription;
                  service = cfg.systemd.services.mihomo.serviceConfig;
                  requires = cfg.systemd.services.mihomo.requires or [ ];
                  after = cfg.systemd.services.mihomo.after or [ ];
                  bootstrap =
                    if cfg.systemd.services ? mihomo-subscription-bootstrap then
                      { serviceConfig = cfg.systemd.services.mihomo-subscription-bootstrap.serviceConfig; }
                    else
                      null;
                  update =
                    if cfg.systemd.services ? mihomo-subscription-update then
                      cfg.systemd.services.mihomo-subscription-update.serviceConfig
                    else
                      null;
                  tmpfiles = cfg.systemd.tmpfiles.rules;
                  persistence = cfg.environment.global-persistence.directories;
                }
              )
              [
                true
                false
              ]
          )
        );
      }
      ''
        test -x "$updater/bin/mihomo-subscription-update"
        python3 -B ${source}/tests/test-mihomo-subscription.py -v
        touch "$out"
      '';

  proxy-xhttp-test = import ../xray-config-test.nix {
    pkgs = fra0Pkgs;
  };

  mihomo-smart-group-test =
    let
      assertions = import ../mihomo-smart-group-test.nix {
        inherit lib;
        pkgs = fra0Pkgs;
      };
      failures = lib.attrNames (lib.filterAttrs (_: v: v.expected != v.result) assertions);
    in
    fra0Pkgs.runCommand "mihomo-smart-group-test"
      {
        # runCommand 的 env 需要字符串；列表会让求值失败。
        failures = lib.concatStringsSep " " failures;
      }
      ''
        if [ -n "$failures" ]; then
          echo "mihomo-smart group assertions failed:" >&2
          for name in $failures; do echo "  - $name" >&2; done
          exit 1
        fi
        touch "$out"
      '';

  speedtest-worker-test =
    let
      source = lib.fileset.toSource {
        root = ../../.;
        fileset = lib.fileset.unions [
          ../speedtest-worker-test.mjs
          ../../terraform/cloudflare.tf
          ../../terraform/.terraform.lock.hcl
          ../../terraform/modules/speedtest-worker
        ];
      };
    in
    fra0Pkgs.runCommand "speedtest-worker-test" { nativeBuildInputs = [ fra0Pkgs.nodejs ]; } ''
      node --test ${source}/tests/speedtest-worker-test.mjs
      touch "$out"
    '';
}
