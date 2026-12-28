{
  config,
  lib,
  pkgs,
  ...
}:
let
  port = config.ports.proxy-public;
  start = pkgs.writeShellScript "tsubasa-server-start" ''
    export TSUBASA_PASSWORD="$(<"$CREDENTIALS_DIRECTORY/password")"
    exec ${lib.getExe pkgs.tsubasa} -mode server -listen :${toString port} \
      -tun-addr 10.9.0.1/32 -streams -fec
  '';
in
{
  networking.firewall.allowedUDPPorts = [ port ];
  sops.secrets."proxy/passwd".mode = "0400";
  systemd.services.tsubasa = {
    description = "Tsubasa v2 stream and datagram proxy";
    wantedBy = [ "multi-user.target" ];
    wants = [ "network-online.target" ];
    after = [
      "network-online.target"
      "sops-install-secrets.service"
    ];
    path = [ pkgs.iproute2 ];
    serviceConfig = {
      Type = "exec";
      ExecStart = lib.mkForce "${start}";
      LoadCredential = [ "password:${config.sops.secrets."proxy/passwd".path}" ];
      Restart = "on-failure";
      RestartSec = "5s";
      DynamicUser = true;
      AmbientCapabilities = [ "CAP_NET_ADMIN" ];
      CapabilityBoundingSet = [ "CAP_NET_ADMIN" ];
      DeviceAllow = [ "/dev/net/tun rw" ];
      PrivateDevices = false;
      NoNewPrivileges = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      ProtectKernelTunables = true;
      ProtectControlGroups = true;
      RestrictNamespaces = true;
      PrivateTmp = true;
    };
  };
}
