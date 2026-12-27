{ pkgs, ... }:
let
  helperPackage = pkgs.komari-transit-route-probe-helper;
  helperDir = "/usr/local/libexec/transit-route-probe";
  configFile = "/etc/transit-route-probe.conf";
in
{
  users.groups.transit-route-probe = { };
  users.users.transit-route-probe = {
    description = "Transit fixed-purpose route probe helper";
    group = "transit-route-probe";
    home = "/var/empty";
    isSystemUser = true;
  };

  systemd.tmpfiles.rules = [
    "d ${helperDir} 0755 root root - -"
    "L+ ${helperDir}/helper.sh - - - - ${helperPackage}/libexec/transit-route-probe/helper.sh"
    "L+ ${helperDir}/collect-return-route.sh - - - - ${helperPackage}/libexec/transit-route-probe/collect-return-route.sh"
  ];

  systemd.paths.transit-route-probe = {
    description = "Start Transit route probing after its credential file is installed";
    wantedBy = [ "multi-user.target" ];
    pathConfig.PathExists = configFile;
  };

  systemd.services.transit-route-probe = {
    description = "Transit fixed-purpose return-route probe";
    wantedBy = [ "multi-user.target" ];
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    unitConfig.ConditionPathExists = configFile;
    path = [
      pkgs.traceroute
      pkgs.coreutils
      pkgs.curl
      pkgs.gnused
    ];
    serviceConfig = {
      Type = "simple";
      User = "transit-route-probe";
      Group = "transit-route-probe";
      ExecStart = "${pkgs.bash}/bin/bash ${helperDir}/helper.sh run --config ${configFile}";
      Restart = "always";
      RestartSec = "15s";
      RuntimeDirectory = "transit-route-probe";
      RuntimeDirectoryMode = "0700";
      UMask = "0077";
      CapabilityBoundingSet = [ "CAP_NET_RAW" ];
      AmbientCapabilities = [ "CAP_NET_RAW" ];
      RestrictAddressFamilies = [
        "AF_INET"
        "AF_INET6"
      ];
      NoNewPrivileges = true;
      PrivateTmp = true;
      PrivateDevices = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      ProtectControlGroups = true;
      ProtectKernelModules = true;
      ProtectKernelTunables = true;
      RestrictSUIDSGID = true;
      LockPersonality = true;
      MemoryDenyWriteExecute = true;
    };
  };
}
