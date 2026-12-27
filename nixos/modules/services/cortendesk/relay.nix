{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.cortendesk;
  relay = config.ports.rustdesk-relay;
  websocket = config.ports.rustdesk-relay-ws;
  python = pkgs.python3.withPackages (ps: [ ps.cryptography ]);
  trustedProxies = [
    "127.0.0.1/32"
    "::1/128"
  ];
in
{
  imports = [ ./settings.nix ];

  assertions = [
    {
      assertion = config.networking.nftables.enable;
      message = "CortenDesk relay requires the existing nftables backend.";
    }
    {
      assertion = websocket == relay + 2;
      message = "CortenDesk hbbr derives its WS listener from native port + 2.";
    }
    {
      assertion = !(config.services.rustdesk-server.cluster.enable or false);
      message = "CortenDesk relay must not run alongside the legacy RustDesk cluster module.";
    }
    {
      assertion = config.environment.altHTTPS == cfg.relayHttpsPort;
      message = "CortenDesk's advertised relay WSS port must match cu's actual alternate HTTPS listener.";
    }
  ];

  services.rustdesk-server = {
    enable = true;
    inherit (cfg) package;
    openFirewall = false;
    signal.enable = false;
    relay.enable = true;
  };

  sops.secrets."cortendesk/server_public_key" = {
    sopsFile = config.sops-file.namespace "cortendesk";
    restartUnits = [ "rustdesk-relay.service" ];
  };

  systemd.services.rustdesk-relay = {
    after = [
      "sops-install-secrets.service"
      "network-online.target"
    ];
    wants = [ "network-online.target" ];
    requires = [ "sops-install-secrets.service" ];
    environment = {
      CORTENDESK_IDENTITY_HELPER = "${../rustdesk-server/runtime.py}";
      TRUSTED_PROXIES = lib.concatStringsSep "," trustedProxies;
      # v1.5.1 parses floats and multiplies by 1024^2 bit/s, not decimal Mbps.
      SINGLE_BANDWIDTH = "128";
      TOTAL_BANDWIDTH = "572.20458984375"; # Exactly 600,000,000 bit/s.
      LIMIT_SPEED = "128";
      DOWNGRADE_THRESHOLD = "1";
    };
    serviceConfig = {
      # Keep Nixpkgs' rustdesk user, /var/lib/rustdesk and StateDirectory intact.
      ExecStart = lib.mkForce (
        lib.escapeShellArgs [
          "${python}/bin/python3"
          "${./scripts/identity.py}"
          "relay"
          "${cfg.package}/bin/hbbr"
          "--port"
          (toString relay)
        ]
      );
      LoadCredential = [ "public-key:${config.sops.secrets."cortendesk/server_public_key".path}" ];
      Restart = "on-failure";
      RestartSec = 5;
      UMask = "0077";
      NoNewPrivileges = true;
      LimitNOFILE = 65536;
    };
  };

  # Only the local HTTPS reverse proxy needs to reach the WS listener.
  networking.nftables.tables.rustdesk-ports = {
    family = "inet";
    content = ''
      chain relay_guard {
        type filter hook input priority -10; policy accept;
        iifname != "lo" tcp dport { ${toString relay}, ${toString websocket} } drop
      }
    '';
  };

  services.traefik = {
    proxies.cortendesk-relay = {
      rule = "Host(`${cfg.relayHost}`) && Path(`/ws/relay`)";
      target = "http://127.0.0.1:${toString websocket}";
      entryPoints = [ "https-alt" ];
      priority = 200;
      homepage.enable = false;
    };
    # Only the actual local proxy is trusted. Public XFF/PROXY must not be
    # accepted before Traefik supplies hbbr's trusted forwarded client address.
    staticConfigOptions.entryPoints.https-alt = {
      forwardedHeaders = {
        insecure = lib.mkForce false;
        trustedIPs = trustedProxies;
      };
      proxyProtocol = {
        insecure = lib.mkForce false;
        trustedIPs = trustedProxies;
      };
    };
  };
}
