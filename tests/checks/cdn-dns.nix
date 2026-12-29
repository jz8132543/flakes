{
  config,
  fra0Pkgs,
  lib,
  ...
}:
let
  pkgs = fra0Pkgs;
  control = config.flake.nixosConfigurations.fra0.config;
  cdn = import ../../nixos/modules/services/cdn/settings.nix { inherit lib; };
  zoneFile =
    lib.findFirst (file: lib.hasSuffix ".zone" (toString file))
      (throw "missing PowerDNS zone file in pdns.restartTriggers")
      control.systemd.services.pdns.restartTriggers;
in
{
  cdn-powerdns-integration =
    pkgs.runCommand "cdn-powerdns-integration"
      {
        nativeBuildInputs = [
          pkgs.python3
          pkgs.pdns
          pkgs.bind.dnsutils
        ];
        PDNS_SERVER = "${pkgs.pdns}/bin/pdns_server";
        DIG = "${pkgs.bind.dnsutils}/bin/dig";
        CDN_ZONE = zoneFile;
        CDN_ORIGIN = cdn.origin.ipv4;
        CDN_EXPECTED_IPS = lib.concatStringsSep " " (
          (map (node: node.ipv4) cdn.controlNodes) ++ map (edge: edge.ipv4) (lib.attrValues cdn.edges)
        );
        CDN_EXPECTED_CONTROL_ALIAS = (builtins.head cdn.controlAliases).label;
      }
      ''
        python3 -B ${../cdn-powerdns-integration.py}
        touch "$out"
      '';
}
