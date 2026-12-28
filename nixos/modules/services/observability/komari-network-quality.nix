{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.komariNetworkProbe;
  secretFile = config.sops-file.get "komari-network-quality.yaml";
  probeSecretPrefix = "komari/network-quality/probes/${cfg.credentialId}";
  probeCredentialID = probe: probe.credential_id or probe.id;
  secretPath = name: (builtins.getAttr name config.sops.secrets).path;
  probeControlCertificateFile =
    if cfg.controlCertificateFile != null then
      cfg.controlCertificateFile
    else
      secretPath "${probeSecretPrefix}/control-cert";
  probeControlKeyFile =
    if cfg.controlKeyFile != null then
      cfg.controlKeyFile
    else
      secretPath "${probeSecretPrefix}/control-key";
  probeJobSigningKeyFile =
    if cfg.jobSigningKeyFile != null then
      cfg.jobSigningKeyFile
    else
      secretPath "${probeSecretPrefix}/job-signing-key";
  gatewayAuthFile =
    if cfg.gateway.authKeyFile != null then
      cfg.gateway.authKeyFile
    else
      secretPath "komari/network-quality/gateway-auth";
  gatewayControlCAFile =
    if cfg.gateway.controlCAFile != null then
      cfg.gateway.controlCAFile
    else
      secretPath "komari/network-quality/control-ca";
  gatewayTaskCAFile =
    if cfg.gateway.taskCAFile != null then
      cfg.gateway.taskCAFile
    else
      secretPath "komari/network-quality/task-ca";
  gatewayTaskCAKeyFile =
    if cfg.gateway.taskCAKeyFile != null then
      cfg.gateway.taskCAKeyFile
    else
      secretPath "komari/network-quality/task-ca-key";
  gatewayJobSigningKeyFile =
    if cfg.gateway.jobSigningKeyFile != null then
      cfg.gateway.jobSigningKeyFile
    else
      secretPath "komari/network-quality/gateway-job-signing-key";
  gatewayPublicKeyFile =
    if cfg.gatewayPublicKeyFile != null then
      cfg.gatewayPublicKeyFile
    else
      secretPath "komari/network-quality/gateway-public-key";
  registryCredentialEntries = lib.concatMap (probe: [
    "registry-${probe.id}-control-cert:${secretPath "komari/network-quality/probes/${probeCredentialID probe}/control-cert"}"
    "registry-${probe.id}-job-key:${secretPath "komari/network-quality/probes/${probeCredentialID probe}/job-signing-key"}"
  ]) cfg.registryProbes;
  defaultRegistryTargets =
    (builtins.fromJSON (builtins.readFile ../../../../pkgs/komari-network-quality/assets/registry.json))
    .targets;
  registryTemplate = builtins.toJSON {
    version = 1;
    probes = map (
      probe:
      probe
      // {
        cert_sha256 = "";
        job_key_sha256 = "";
      }
    ) cfg.registryProbes;
    targets = defaultRegistryTargets ++ cfg.registryTargets;
  };
  registryBootstrap = pkgs.writeShellScript "komari-network-quality-registry-bootstrap" ''
    set -euo pipefail
    registry_data_dir=/var/lib/komari/data/plugin-data/komari-network-quality
    registry_file="$registry_data_dir/registry.json"
    if [ ! -s "$registry_file" ]; then
      registry_tmp="$registry_file.tmp"
      registry='${registryTemplate}'
      ${lib.concatMapStringsSep "\n" (probe: ''
        cert_hash="$(${pkgs.openssl}/bin/openssl x509 -in "$CREDENTIALS_DIRECTORY/registry-${probe.id}-control-cert" -outform DER | ${pkgs.coreutils}/bin/sha256sum | ${pkgs.coreutils}/bin/cut -d' ' -f1)"
        job_hash="$(${pkgs.openssl}/bin/openssl pkey -in "$CREDENTIALS_DIRECTORY/registry-${probe.id}-job-key" -pubout 2>/dev/null | ${pkgs.coreutils}/bin/sha256sum | ${pkgs.coreutils}/bin/cut -d' ' -f1)"
        registry="$(${pkgs.jq}/bin/jq --arg id '${probe.id}' --arg cert "$cert_hash" --arg job "$job_hash" '(.probes[] | select(.id == $id) | .cert_sha256) = $cert | (.probes[] | select(.id == $id) | .job_key_sha256) = $job' <<<"$registry")"
      '') cfg.registryProbes}
      ${pkgs.coreutils}/bin/install -d -m0700 "$registry_data_dir"
      printf '%s\n' "$registry" > "$registry_tmp"
      ${pkgs.coreutils}/bin/chmod 0600 "$registry_tmp"
      ${pkgs.coreutils}/bin/mv -f "$registry_tmp" "$registry_file"
    fi
  '';
  probePackage =
    pkgs."komari-network-probe" or (pkgs.callPackage ../../../../pkgs/komari-network-probe { });
  pluginPackage =
    pkgs."komari-network-quality" or (pkgs.callPackage ../../../../pkgs/komari-network-quality { });
  pluginBootstrap = pkgs.writeShellScript "komari-network-quality-plugin-bootstrap" ''
    set -euo pipefail
    plugin_data_dir=/var/lib/komari/data/plugin-data/komari-network-quality
    plugin_dir=/var/lib/komari/data/plugin/komari-network-quality
    marker=/var/lib/komari/data/.komari-network-quality-plugin
    if [ -s "$CREDENTIALS_DIRECTORY/komari-network-gateway-auth" ]; then
      ${pkgs.coreutils}/bin/install -d -m0700 "$plugin_data_dir"
      auth_key="$(${pkgs.coreutils}/bin/tr -d '\r\n' < "$CREDENTIALS_DIRECTORY/komari-network-gateway-auth")"
      if [ ''${#auth_key} -ne 64 ]; then
        echo "Komari network-quality gateway auth key must contain 32 bytes as hex" >&2
        exit 1
      fi
      case "$auth_key" in
        *[!0-9A-Fa-f]*)
          echo "Komari network-quality gateway auth key is not hexadecimal" >&2
          exit 1
          ;;
      esac
      printf '%s\n' "$auth_key" > "$plugin_data_dir/control.key.tmp"
      ${pkgs.coreutils}/bin/chmod 0600 "$plugin_data_dir/control.key.tmp"
      ${pkgs.coreutils}/bin/mv -f "$plugin_data_dir/control.key.tmp" "$plugin_data_dir/control.key"
      unset auth_key
    fi
    if [ ! -s "$marker" ] || [ "$(<"$marker")" != '${pluginPackage}' ] || [ ! -s "$plugin_dir/komari-plugin.json" ]; then
      tmp=/var/lib/komari/data/plugin/.komari-network-quality.tmp
      ${pkgs.coreutils}/bin/rm -rf "$tmp"
      ${pkgs.coreutils}/bin/mkdir -p "$tmp"
      ${pkgs.unzip}/bin/unzip -q -o ${pluginPackage} -d "$tmp"
      if [ ! -s "$tmp/komari-plugin.json" ] || [ ! -s "$tmp/script.js" ]; then
        echo "Komari network-quality plugin archive is incomplete" >&2
        exit 1
      fi
      ${pkgs.coreutils}/bin/rm -rf "$plugin_dir"
      ${pkgs.coreutils}/bin/mv "$tmp" "$plugin_dir"
      printf '%s\n' '${pluginPackage}' > "$marker"
    fi
  '';
  probeConfig = pkgs.writeText "komari-network-probe.json" (
    builtins.toJSON {
      inherit (cfg) id;
      inherit (cfg) node;
      control_url = cfg.controlUrl;
      local_control_address = if cfg.localControlAddress != null then cfg.localControlAddress else "";
      source = cfg.sourceAddress;
      interface = cfg.sourceInterface;
      control_port = cfg.controlPort;
      server_key = if cfg.gatewayPublicKey != null then cfg.gatewayPublicKey else "";
      public_key = if cfg.jobPublicKey != null then cfg.jobPublicKey else "";
      inherit (cfg) benchmark;
    }
  );
  gatewayConfig = pkgs.writeText "komari-network-gateway.json" (
    builtins.toJSON {
      listen = "[::]:${toString cfg.gateway.publicPort}";
      local_listen = "127.0.0.1:${toString config.ports.komari-network-gateway}";
      komari_port = config.ports.komari;
    }
  );
in
{
  options.services.komariNetworkProbe = {
    enable = lib.mkEnableOption "the independent public-path Komari network probe";

    package = lib.mkOption {
      type = lib.types.package;
      default = probePackage;
      description = "komari-network-probe package to run.";
    };

    id = lib.mkOption {
      type = lib.types.strMatching "^[a-z0-9][a-z0-9-]{0,39}$";
      default = "${config.networking.hostName}-probe";
      description = "Stable probe identifier registered in the Komari plugin.";
    };

    credentialId = lib.mkOption {
      type = lib.types.strMatching "^[a-z0-9][a-z0-9-]{0,39}$";
      default = cfg.id;
      description = "Probe credential subtree identifier; defaults to the stable probe ID.";
    };

    node = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Komari node UUID represented by this probe, if it is a node-side probe.";
    };

    controlUrl = lib.mkOption {
      type = lib.types.str;
      description = "Public WSS gateway URL ending in /v1/session.";
    };

    controlPort = lib.mkOption {
      type = lib.types.ints.u16;
      default = 443;
      description = "TCP port used by the public control gateway.";
    };

    localControlAddress = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Optional explicit loopback gateway address for a probe colocated with the Komari server.";
    };

    sourceAddress = lib.mkOption {
      type = lib.types.str;
      description = "Explicit public IPv4 or IPv6 source address used for every measurement.";
    };

    sourceInterface = lib.mkOption {
      type = lib.types.strMatching "^[a-zA-Z0-9_.-]{1,15}$";
      description = "Direct provider interface carrying the public source address.";
    };

    gatewayPublicKey = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Optional inline Ed25519 public key; otherwise the dedicated SOPS credential is loaded.";
    };

    gatewayPublicKeyFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Optional path to the gateway Ed25519 public key credential.";
    };

    jobPublicKey = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Optional inline Ed25519 public key; the probe normally derives it from its signing credential.";
    };

    controlCertificateFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "SOPS-backed probe mTLS certificate file.";
    };

    controlKeyFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "SOPS-backed probe mTLS private key file.";
    };

    jobSigningKeyFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "SOPS-backed Ed25519 private key used to sign control messages.";
    };

    benchmark = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Declare bounded manual benchmark capability to the scheduler.";
    };

    registryProbes = lib.mkOption {
      type = lib.types.listOf lib.types.attrs;
      default = [ ];
      description = "Public probe records used by the gateway registry bootstrap; private keys remain SOPS credentials.";
    };

    registryTargets = lib.mkOption {
      type = lib.types.listOf lib.types.attrs;
      default = [ ];
      description = "Public carrier target records used by the gateway registry bootstrap.";
    };

    gateway = {
      enable = lib.mkEnableOption "the public mTLS Komari network-quality gateway";

      publicPort = lib.mkOption {
        type = lib.types.ints.u16;
        default = 8444;
        description = "Dedicated public mTLS gateway port, separate from HAProxy HTTP listeners.";
      };

      publicHost = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "SNI hostname routed by HAProxy to the loopback mTLS gateway.";
      };

      ingressCertificateFile = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Certificate chain used by the public gateway listener.";
      };

      ingressKeyFile = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Private key used by the public gateway listener.";
      };

      controlCAFile = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "CA certificate used to verify probe control certificates.";
      };

      taskCAFile = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Short-lived task certificate CA certificate.";
      };

      taskCAKeyFile = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Private key for the short-lived task certificate CA.";
      };

      jobSigningKeyFile = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Ed25519 private key used by the gateway to sign replies.";
      };

      authKeyFile = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "32-byte hex HMAC key shared only with the Komari plugin.";
      };
    };
  };

  config = lib.mkIf (cfg.enable || cfg.gateway.enable) {
    ports.komari-network-gateway = lib.mkDefault 25776;
    sops.secrets = lib.mkMerge [
      (lib.mkIf cfg.enable {
        "${probeSecretPrefix}/control-cert" = {
          mode = "0400";
          sopsFile = secretFile;
        };
        "${probeSecretPrefix}/control-key" = {
          mode = "0400";
          sopsFile = secretFile;
        };
        "${probeSecretPrefix}/job-signing-key" = {
          mode = "0400";
          sopsFile = secretFile;
        };
        "komari/network-quality/gateway-public-key" = {
          mode = "0444";
          sopsFile = secretFile;
        };
      })
      (lib.mkIf cfg.gateway.enable {
        "komari/network-quality/gateway-auth" = {
          mode = "0400";
          sopsFile = secretFile;
        };
        "komari/network-quality/control-ca" = {
          mode = "0444";
          sopsFile = secretFile;
        };
        "komari/network-quality/task-ca" = {
          mode = "0444";
          sopsFile = secretFile;
        };
        "komari/network-quality/task-ca-key" = {
          mode = "0400";
          sopsFile = secretFile;
        };
        "komari/network-quality/gateway-job-signing-key" = {
          mode = "0400";
          sopsFile = secretFile;
        };
      })
      (lib.mkIf (cfg.gateway.enable && cfg.registryProbes != [ ]) (
        lib.listToAttrs (
          lib.concatMap (probe: [
            {
              name = "komari/network-quality/probes/${probeCredentialID probe}/control-cert";
              value = {
                mode = "0400";
                sopsFile = secretFile;
              };
            }
            {
              name = "komari/network-quality/probes/${probeCredentialID probe}/job-signing-key";
              value = {
                mode = "0400";
                sopsFile = secretFile;
              };
            }
          ]) cfg.registryProbes
        )
      ))
    ];
    assertions = [
      {
        assertion = !cfg.enable || probeControlCertificateFile != null;
        message = "services.komariNetworkProbe.controlCertificateFile must be set when enabled.";
      }
      {
        assertion = !cfg.enable || probeControlKeyFile != null;
        message = "services.komariNetworkProbe.controlKeyFile must be set when enabled.";
      }
      {
        assertion = !cfg.enable || probeJobSigningKeyFile != null;
        message = "services.komariNetworkProbe.jobSigningKeyFile must be set when enabled.";
      }
      {
        assertion = !cfg.gateway.enable || cfg.gateway.publicHost != null;
        message = "services.komariNetworkProbe.gateway.publicHost must be set when the gateway is enabled.";
      }
      {
        assertion =
          !cfg.gateway.enable
          || lib.all (value: value != null) [
            cfg.gateway.ingressCertificateFile
            cfg.gateway.ingressKeyFile
            gatewayControlCAFile
            gatewayTaskCAFile
            gatewayTaskCAKeyFile
            gatewayJobSigningKeyFile
            gatewayAuthFile
          ];
        message = "All gateway certificate, key, CA, and HMAC credential paths must be set when enabled.";
      }
    ];

    networking.firewall.allowedTCPPortRanges = lib.mkIf cfg.enable [
      {
        from = 49152;
        to = 49215;
      }
    ];

    systemd.services.komari-network-probe = lib.mkIf cfg.enable {
      description = "Independent public-path Komari network probe";
      wantedBy = [ "multi-user.target" ];
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      path = [
        pkgs.iproute2
        pkgs.traceroute
      ];
      serviceConfig = {
        Type = "simple";
        DynamicUser = true;
        RuntimeDirectory = "komari-network-probe";
        RuntimeDirectoryMode = "0700";
        LoadCredential = [
          "control-cert:${probeControlCertificateFile}"
          "control-key:${probeControlKeyFile}"
          "job-sign-key:${probeJobSigningKeyFile}"
          "gateway-public-key:${gatewayPublicKeyFile}"
        ];
        ExecStart = "${cfg.package}/bin/komari-network-probe run --config ${probeConfig}";
        Restart = "on-failure";
        RestartSec = "10s";
        UMask = "0077";
        NoNewPrivileges = true;
        PrivateTmp = true;
        PrivateDevices = true;
        ProtectHome = true;
        ProtectSystem = "strict";
        RestrictAddressFamilies = [
          "AF_INET"
          "AF_INET6"
          "AF_NETLINK"
        ];
        CapabilityBoundingSet = [ "CAP_NET_RAW" ];
        AmbientCapabilities = [ "CAP_NET_RAW" ];
        RestrictSUIDSGID = true;
        LockPersonality = true;
        MemoryDenyWriteExecute = true;
        ProtectKernelLogs = true;
        ProtectKernelTunables = true;
        ProtectControlGroups = true;
      };
    };

    systemd.services.komari.serviceConfig = lib.mkIf cfg.gateway.enable {
      ExecStartPre = lib.mkAfter (
        [ pluginBootstrap ]
        ++ lib.optional (cfg.gateway.enable && cfg.registryProbes != [ ]) registryBootstrap
      );
      LoadCredential = lib.mkAfter (
        lib.optional cfg.gateway.enable "komari-network-gateway-auth:${gatewayAuthFile}"
        ++ lib.optionals (cfg.gateway.enable && cfg.registryProbes != [ ]) registryCredentialEntries
      );
    };

    systemd.services.komari-network-gateway = lib.mkIf cfg.gateway.enable {
      description = "Komari network-quality public mTLS gateway";
      wantedBy = [ "multi-user.target" ];
      after = [
        "network-online.target"
        "komari.service"
      ];
      wants = [ "network-online.target" ];
      serviceConfig = {
        Type = "simple";
        DynamicUser = true;
        LoadCredential = [
          "ingress-cert:${cfg.gateway.ingressCertificateFile}"
          "ingress-key:${cfg.gateway.ingressKeyFile}"
          "control-ca:${gatewayControlCAFile}"
          "task-ca:${gatewayTaskCAFile}"
          "task-ca-key:${gatewayTaskCAKeyFile}"
          "job-sign-key:${gatewayJobSigningKeyFile}"
          "gateway-auth:${gatewayAuthFile}"
        ];
        ExecStart = "${cfg.package}/bin/komari-network-probe gateway --config ${gatewayConfig}";
        Restart = "on-failure";
        RestartSec = "5s";
        UMask = "0077";
        NoNewPrivileges = true;
        PrivateTmp = true;
        PrivateDevices = true;
        ProtectHome = true;
        ProtectSystem = "strict";
        RestrictAddressFamilies = [
          "AF_INET"
          "AF_INET6"
          "AF_UNIX"
        ];
        CapabilityBoundingSet = [ ];
        AmbientCapabilities = [ ];
        RestrictSUIDSGID = true;
        LockPersonality = true;
        MemoryDenyWriteExecute = true;
        ProtectKernelLogs = true;
        ProtectKernelTunables = true;
        ProtectControlGroups = true;
      };
    };
    networking.firewall.allowedTCPPorts = lib.mkIf cfg.gateway.enable [ cfg.gateway.publicPort ];
  };
}
