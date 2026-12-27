{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.cortendesk;
  signal = config.ports.rustdesk-signal;
  python = pkgs.python3.withPackages (ps: [ ps.cryptography ]);
  loopbackProxies = [
    "127.0.0.1/32"
    "::1/128"
  ];
in
{
  imports = [ ./settings.nix ];
  assertions = [
    {
      assertion = !(config.services.rustdesk-server.cluster.enable or false);
      message = "CortenDesk signal must not run alongside the legacy RustDesk cluster module.";
    }
    {
      assertion = config.ports.rustdesk-signal-ws == signal + 2;
      message = "CortenDesk hbbs derives its WebSocket listener from signal port + 2.";
    }
  ];
  services.rustdesk-server = {
    enable = true;
    inherit (cfg) package;
    openFirewall = false;
    signal = {
      enable = true;
      relayHosts = [ "${cfg.relayHost}:${toString cfg.relayHttpsPort}" ];
    };
    relay.enable = false;
  };
  sops.secrets = {
    "cortendesk/server_private_key" = {
      sopsFile = config.sops-file.namespace "cortendesk";
      restartUnits = [ "rustdesk-signal.service" ];
    };
    "cortendesk/server_public_key" = {
      sopsFile = config.sops-file.namespace "cortendesk";
      restartUnits = [ "rustdesk-signal.service" ];
    };
    "cortendesk/server_secret" = {
      sopsFile = config.sops-file.namespace "cortendesk";
      restartUnits = [ "rustdesk-signal.service" ];
    };
  };
  systemd.services.rustdesk-signal = {
    after = [
      "sops-install-secrets.service"
      "cortendesk-bootstrap.service"
    ];
    requires = [
      "sops-install-secrets.service"
      "cortendesk-bootstrap.service"
    ];
    environment = {
      CORTENDESK_IDENTITY_HELPER = "${../rustdesk-server/runtime.py}";
      CORTENDESK_CONSOLE_URL = "http://127.0.0.1:${toString config.ports.rustdesk-api}";
      TRUSTED_PROXIES = lib.concatStringsSep "," loopbackProxies;
      UDP_PUNCH = "N";
      IPV6_PUNCH = "N";
      ALWAYS_USE_RELAY = "Y";
    };
    serviceConfig = {
      ExecStart = lib.mkForce (
        lib.escapeShellArgs [
          "${python}/bin/python3"
          "${./scripts/identity.py}"
          "signal"
          "${cfg.package}/bin/hbbs"
          "--port"
          (toString signal)
          "--key"
          "_"
          "--relay-servers"
          "${cfg.relayHost}:${toString cfg.relayHttpsPort}"
        ]
      );
      LoadCredential = [
        "public-key:${config.sops.secrets."cortendesk/server_public_key".path}"
        "private-key:${config.sops.secrets."cortendesk/server_private_key".path}"
        "server-secret:${config.sops.secrets."cortendesk/server_secret".path}"
      ];
      Restart = "on-failure";
      RestartSec = 5;
      UMask = "0077";
      NoNewPrivileges = true;
      LimitNOFILE = 65536;
    };
  };
  boot.kernel.sysctl."net.ipv4.ip_local_reserved_ports" = "21115,21116,21118";
  networking.nftables.tables.cortendesk-signal = {
    family = "inet";
    content = ''
      chain signal_guard {
        type filter hook input priority -10; policy accept;
        iifname != "lo" tcp dport { ${toString (signal - 1)}, ${toString signal}, ${toString config.ports.rustdesk-signal-ws} } drop
        iifname != "lo" udp dport ${toString signal} drop
      }
    '';
  };
  services.traefik = {
    proxies.cortendesk-id = {
      rule = "Host(`${cfg.domain}`) && Path(`/ws/id`)";
      target = "http://127.0.0.1:${toString config.ports.rustdesk-signal-ws}";
      entryPoints = [ "https" ];
      priority = 100;
    };
    staticConfigOptions.entryPoints.https = {
      forwardedHeaders = {
        insecure = lib.mkForce false;
        trustedIPs = loopbackProxies;
      };
      proxyProtocol = {
        insecure = lib.mkForce false;
        trustedIPs = lib.mkForce loopbackProxies;
      };
    };
  };
  environment.systemPackages = [
    (pkgs.writeShellScriptBin "rustdesk-server-key" ''
      export CORTENDESK_IDENTITY_HELPER=${../rustdesk-server/runtime.py}
      exec ${python}/bin/python3 ${./scripts/identity.py} public ${
        lib.escapeShellArg config.sops.secrets."cortendesk/server_public_key".path
      }
    '')
  ];
}
