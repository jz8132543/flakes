{
  config,
  lib,
  self,
  inputs,
  fra0Pkgs,
  ...
}:
{
  dn42-module-test =
    let
      bundle =
        (import ../../lib/rake.nix { inherit inputs lib; })
          ../../nixos/modules/services/networking/dn42;
      hosts = config.flake.nixosConfigurations;
      noDn42 =
        host:
        !(host.services.bird.enable || host.services.strongswan-swanctl.enable)
        # The shared hardware collector retains its historical dn42-prefixed name.
        && !lib.any (
          name: (lib.hasPrefix "dn42-" name && name != "dn42-prom-collector") || lib.hasPrefix "mimic@" name
        ) (lib.attrNames host.systemd.services)
        && !(host.networking.interfaces ? dn42)
        && !(host.networking.nftables.tables ? dn42-raw-notrack)
        && !lib.any (lib.hasInfix "dn42") host.services.smartdns.settings.server
        && !lib.any (lib.hasInfix "/dn42/") host.services.dnsmasq.settings.server;
      minimalHosts = map (name: hosts.${name}.config) [
        "tyo0"
        "sjc2"
      ];
      enabledHosts = map (name: hosts.${name}.config) [
        "fra0"
        "sjc1"
        "cu"
        "arx8"
        "surface"
      ];
      minimalWithDn42 = (hosts.tyo0.extendModules { modules = bundle.all; }).config;
    in
    assert builtins.length bundle.all == 3;
    assert lib.all (module: lib.elem module bundle.all) [
      bundle.base
      bundle.mesh
      bundle.edge
    ];
    assert lib.all (host: !(host.services ? dn42) && noDn42 host) minimalHosts;
    assert !minimalWithDn42.services.dn42.enable && noDn42 minimalWithDn42;
    assert !hosts.fra1.config.services.dn42.enable && noDn42 hosts.fra1.config;
    assert
      builtins.attrNames self.lib.data.dn42.mesh == [
        "cu"
        "fra0"
        "sjc1"
      ];
    assert self.lib.data.dn42.peerAliases.peer2 == "sjc1";
    assert lib.all
      (
        name:
        let
          host = hosts.${name}.config;
        in
        host.services.dn42.role == "border"
        && host.services.dn42.sdwan.isController
        && host.systemd.timers.dn42-sdwan-agent.enable
        && host.services.dn42.mesh.ibgp.enable
      )
      [
        "fra0"
        "sjc1"
        "cu"
      ];
    assert hosts.cu.config.services.dn42.natTPort == 50568;
    assert lib.all (
      host:
      host.services.dn42.enable
      && host.services.bird.enable
      && host.services.strongswan-swanctl.enable
      && host.services.dn42.edge.enable == (host.services.dn42.role == "border")
      && (host.systemd.services ? stayrtr-dn42) == (host.services.dn42.role == "border")
      && lib.elem "/dn42/dn42" host.services.smartdns.settings.nameserver
    ) enabledHosts;
    fra0Pkgs.runCommand "dn42-module-test" { } ''
      touch "$out"
    '';

  dn42-sdwan-state-test =
    let
      services = config.flake.nixosConfigurations.fra0.config.systemd.services;
    in
    fra0Pkgs.runCommand "dn42-sdwan-state-test"
      {
        nativeBuildInputs = with fra0Pkgs; [
          python3
          bash
          jq
          util-linux
          coreutils
          gnugrep
          iproute2
        ];
        DN42_SDWAN_CONTROLLER_SCRIPT = builtins.head services.dn42-sdwan-controller.restartTriggers;
        DN42_SDWAN_AGENT_SCRIPT = builtins.head services.dn42-sdwan-agent.restartTriggers;
        DN42_SDWAN_CHARON_PRESTART = services.strongswan-swanctl.preStart;
        DN42_POLICY_ROUTING_SCRIPT = services.dn42-policy-routing.script;
      }
      ''
        mkdir -p tests nixos/modules/services/networking/dn42
        cp ${../dn42-sdwan-state-test.py} tests/dn42-sdwan-state-test.py
        cp ${../../nixos/modules/services/networking/dn42/sdwan-state.sh} nixos/modules/services/networking/dn42/sdwan-state.sh
        cp ${../../nixos/modules/services/networking/dn42/sdwan-state.jq} nixos/modules/services/networking/dn42/sdwan-state.jq
        python3 -B tests/dn42-sdwan-state-test.py -v
        touch "$out"
      '';

  tailscale-recovery-test =
    let
      cu = config.flake.nixosConfigurations.cu.config;
      arx8 = config.flake.nixosConfigurations.arx8.config;
      service = cu.systemd.services.tailscale-setup;
      inherit (service) script;
    in
    assert lib.elem false cu.services.smartdns.settings.dualstack-ip-selection;
    assert lib.elem false arx8.services.smartdns.settings.dualstack-ip-selection;
    assert cu.services.tailscalePeerRelay.enable && cu.services.tailscalePeerRelay.port == 50565;
    assert lib.hasInfix "udp dport { 3478, 41641, 41642, 50565 }"
      arx8.networking.nftables.tables.overlay-underlay-isolation.content;
    assert lib.hasInfix "tailscale set --relay-server-port=50565" script;
    assert service.serviceConfig.Restart == "always";
    assert lib.hasInfix "while true" script;
    assert lib.hasInfix "NeedsLogin|NoState" script;
    assert lib.hasInfix "--auth-key \"file:$preauth_key\"" script;
    assert !(lib.hasInfix "AUTH_KEY=$(cat" script);
    fra0Pkgs.runCommand "tailscale-recovery-test" { } "touch $out";

  tcp-brutal-routing-test =
    let
      render =
        target:
        let
          module = import ../../nixos/modules/optimize/brutal.nix {
            inherit inputs;
            inherit (fra0Pkgs) lib;
            pkgs = fra0Pkgs // {
              writeShellScriptBin = _: text: { outPath = text; };
            };
            config = {
              boot.kernelPackages = fra0Pkgs.linuxPackages;
              optimize.brutal = {
                inherit target;
                enable = true;
                globalBandwidth = 500;
                chinaBandwidth = 320;
                enableIpv4 = true;
                enableIpv6 = true;
                extraCidrs = [
                  "198.51.100.0/24"
                  "2001:db8:ffff::/48"
                ];
              };
            };
          };
          script = lib.removeSuffix "/bin/tcp-brutal-apply-rules" module.config.content.systemd.services.tcp-brutal-china-rules.serviceConfig.ExecStart;
        in
        # The test replaces kernel/proc and binary paths; do not build a kernel.
        fra0Pkgs.writeText "tcp-brutal-${if target == "cn" then "cn" else "non-cn"}-test.sh" (
          builtins.unsafeDiscardStringContext script
        );
    in
    fra0Pkgs.runCommand "tcp-brutal-routing-test"
      {
        nativeBuildInputs = with fra0Pkgs; [
          python3
          bash
          gawk
          coreutils
          gnugrep
        ];
        TCP_BRUTAL_CN_SCRIPT = render "cn";
        TCP_BRUTAL_NON_CN_SCRIPT = render "!cn";
        TCP_BRUTAL_ALL_SCRIPT = render "all";
      }
      ''
        mkdir -p tests
        cp ${../tcp-brutal-routing-test.py} tests/tcp-brutal-routing-test.py
        python3 -B tests/tcp-brutal-routing-test.py -v
        touch "$out"
      '';
}
