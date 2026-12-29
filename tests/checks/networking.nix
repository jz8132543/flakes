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

  ssh-haproxy-routing-test =
    let
      hosts = config.flake.nixosConfigurations;
      cu = hosts.cu.config;
      fra0 = hosts.fra0.config;
      maxConnectionsFor = ram: if ram == null then 4096 else lib.min 32768 (lib.max 1024 (ram * 4));
      proxyIngress =
        fra0.services.haproxy.tcpProxies.shoes or fra0.services.haproxy.tcpProxies.proxy-public;
      tcpRelays = lib.filter (route: route.protocol == "tcp") cu.services.kernel-relay.mappings;
      udpRelays = cu.services.kernel-relay.udpStreamRelay.routes;
      acmeDomains = hosts.arx8.config.security.acme.certs.main.extraDomainNames;
      fra0AcmeDomains = hosts.fra0.config.security.acme.certs.main.extraDomainNames;
    in
    assert lib.all (host: host.config.services.haproxy.enable) (lib.attrValues hosts);
    assert lib.all (
      host:
      let
        ram = host.config.environment.networkTune.ram or null;
      in
      host.config.services.haproxy.maxConnections == maxConnectionsFor ram
    ) (lib.attrValues hosts);
    assert hosts.tyo1.config.services.haproxy.maxConnections == 1024;
    assert fra0.services.haproxy.maxConnections == 16384;
    assert lib.hasInfix "option splice-auto" fra0.services.haproxy.config;
    assert lib.hasInfix "default-server inter 15s fall 2 rise 3" fra0.services.haproxy.config;
    assert lib.hasInfix "timeout connect 4s" fra0.services.haproxy.config;
    assert lib.hasInfix "timeout client 15m" fra0.services.haproxy.config;
    assert lib.hasInfix "timeout server 15m" fra0.services.haproxy.config;
    assert lib.hasInfix "timeout tunnel 15m" fra0.services.haproxy.config;
    assert lib.hasInfix "timeout http-request 10s" fra0.services.haproxy.config;
    assert lib.hasInfix "timeout client-fin 15s" fra0.services.haproxy.config;
    assert lib.hasInfix "timeout server-fin 15s" fra0.services.haproxy.config;
    assert fra0.systemd.services.haproxy.reloadIfChanged;
    assert !(lib.hasInfix "nbthread " fra0.services.haproxy.config);
    assert !(lib.hasInfix "tune.bufsize" fra0.services.haproxy.config);
    assert !(lib.hasInfix "tune.rcvbuf" fra0.services.haproxy.config);
    assert lib.hasInfix "maxconn 2000" fra0.services.haproxy.frontends.socks5_front;
    assert lib.all (host: lib.elem host.config.ports.ssh host.config.services.openssh.ports) (
      lib.attrValues hosts
    );
    assert cu.services.haproxy.frontends ? ssh-cu-50560;
    assert lib.hasInfix "bind [::]:${toString cu.ports.cu-ssh-forward} v4v6" cu.services.haproxy.config;
    assert lib.hasInfix "server local 127.0.0.1:${toString cu.ports.ssh}" cu.services.haproxy.config;
    assert proxyIngress.target == "127.0.0.1:8555";
    assert proxyIngress.passthrough && proxyIngress.splice;
    assert !(lib.elem "ziwei-doushu.ts" acmeDomains);
    assert acmeDomains == [ ];
    assert lib.elem "dora.im" fra0AcmeDomains;
    assert lib.elem "autobrr.fra0.dora.im" fra0AcmeDomains;
    assert !(lib.elem "fra0.dora.im" fra0AcmeDomains);
    assert lib.all (route: route.remotePort == cu.ports.https) tcpRelays;
    assert lib.all (route: route.remotePort == cu.ports.proxy-public) udpRelays;
    fra0Pkgs.runCommand "ssh-haproxy-routing-test" { } "touch $out";

  haproxy-auth-test =
    let
      host = config.flake.nixosConfigurations.arx8.config;
      auth = host.systemd.services.haproxy-auth-config;
      renewal = host.systemd.services.acme-order-renew-main;
      legacyCertificateDirectory = "/var/lib/acme/.lego/main/d5e387f32ea6db3c27df";
      certificateBundle = host.security.acme.certs.main.postRun;
    in
    assert auth.serviceConfig.User == host.services.haproxy.user;
    assert auth.serviceConfig.RuntimeDirectory == "haproxy-auth";
    assert lib.elem "acme-main.service" auth.after;
    assert host.security.acme.certs.main.accountKeyType == "EC384";
    assert lib.elem "/var/lib/acme/.lego/accounts/0bdfb1b32277d81030c3:/tmp/accounts"
      renewal.serviceConfig.BindPaths;
    assert lib.hasInfix legacyCertificateDirectory renewal.preStart;
    assert lib.hasInfix "_.dora.im.crt" renewal.preStart;
    assert renewal.environment.LEGO_HTTP_TIMEOUT == "30";
    assert renewal.serviceConfig.TimeoutStartSec == "3min";
    assert lib.hasInfix "-f /run/haproxy-auth/auth.cfg"
      host.systemd.services.haproxy.serviceConfig.ExecStart;
    fra0Pkgs.runCommand "haproxy-auth-test"
      {
        nativeBuildInputs = [
          fra0Pkgs.python3
          fra0Pkgs.apacheHttpd
          fra0Pkgs.openssl
          host.services.haproxy.package
        ];
        fixture = fra0Pkgs.writeText "haproxy-auth-test.json" (
          builtins.toJSON {
            generatorCommand = auth.serviceConfig.ExecStart;
            inherit legacyCertificateDirectory;
            inherit certificateBundle;
            config = host.environment.etc."haproxy.cfg".source;
            renewalPreStart = renewal.preStart;
          }
        );
      }
      ''
        python3 -B ${../haproxy-auth.py} "$fixture"
        touch "$out"
      '';

}
