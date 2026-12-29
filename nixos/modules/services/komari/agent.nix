{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.komariAgent;
  keyFile = config.sops.secrets."komari/agent-auto-discovery-key".path;
  startAgent = pkgs.writeShellScript "komari-agent-start" ''
    set -euo pipefail

    # Upstream stores auto-discovery state beside its executable.
    runtimeAgent="$RUNTIME_DIRECTORY/agent"
    persistentConfig="$STATE_DIRECTORY/auto-discovery.json"
    ${pkgs.coreutils}/bin/install -m700 ${lib.getExe pkgs.komari-agent} "$runtimeAgent"
    ${pkgs.coreutils}/bin/ln -sfn "$persistentConfig" "$RUNTIME_DIRECTORY/auto-discovery.json"

    key="$(<"$CREDENTIALS_DIRECTORY/agent-auto-discovery-key")"
    if [[ -z "$key" ]]; then
      echo "Komari auto-discovery key is empty" >&2
      exit 1
    fi
    export AGENT_AUTO_DISCOVERY_KEY="$key"
    unset key
    exec "$runtimeAgent" \
      --endpoint ${lib.escapeShellArg cfg.endpoint} \
      --interval ${toString cfg.reportInterval} \
      --info-report-interval 15 \
      --disable-web-ssh \
      --disable-auto-update
  '';
in
{
  options.services.komariAgent = {
    endpoint = lib.mkOption {
      type = lib.types.str;
      default = "https://monitor.${config.networking.domain}";
      description = "Komari server URL used by all managed agents.";
    };

    reportInterval = lib.mkOption {
      type = lib.types.ints.positive;
      default = 15;
      description = "Agent metric report interval in seconds.";
    };

    credentialsFile = lib.mkOption {
      type = lib.types.path;
      default = config.sops-file.get "common.yaml";
      description = "SOPS file containing the shared Komari auto-discovery credential.";
    };
  };

  config = {
    sops.secrets."komari/agent-auto-discovery-key" = {
      mode = "0400";
      sopsFile = cfg.credentialsFile;
    };

    systemd.services.komari-agent = {
      description = "Komari monitoring agent";
      wantedBy = [ "multi-user.target" ];
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      serviceConfig = {
        Type = "simple";
        DynamicUser = true;
        StateDirectory = "komari-agent";
        StateDirectoryMode = "0700";
        RuntimeDirectory = "komari-agent";
        RuntimeDirectoryMode = "0700";
        WorkingDirectory = "/var/lib/komari-agent";
        LoadCredential = "agent-auto-discovery-key:${keyFile}";
        ExecStart = startAgent;
        Restart = "on-failure";
        RestartSec = "10s";
        UMask = "0077";
        # Komari Agent uses privileged ICMP sockets even with ping_group_range enabled.
        CapabilityBoundingSet = [ "CAP_NET_RAW" ];
        AmbientCapabilities = [ "CAP_NET_RAW" ];
        RestrictAddressFamilies = [
          "AF_UNIX"
          "AF_INET"
          "AF_INET6"
          "AF_NETLINK"
        ];
        NoNewPrivileges = true;
        PrivateTmp = true;
        PrivateDevices = true;
        ProtectHome = true;
        ProtectSystem = "strict";
        ProtectClock = true;
        ProtectControlGroups = true;
        ProtectHostname = true;
        ProtectKernelLogs = true;
        ProtectKernelModules = true;
        ProtectKernelTunables = true;
        ProtectProc = "invisible";
        RestrictNamespaces = true;
        RestrictRealtime = true;
        RestrictSUIDSGID = true;
        LockPersonality = true;
        MemoryDenyWriteExecute = true;
      };
    };
  };
}
