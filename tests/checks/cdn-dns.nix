{
  config,
  fra0Pkgs,
  ...
}:
let
  pkgs = fra0Pkgs;
  control = config.flake.nixosConfigurations.fra0.config;
  cdn = import ../../nixos/modules/services/cdn/settings.nix { inherit (pkgs) lib; };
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
        CDN_ZONE = builtins.elemAt control.systemd.services.pdns.restartTriggers 1;
        CDN_ORIGIN = cdn.origin.ipv4;
      }
      ''
        python3 -B ${../cdn-powerdns-integration.py}
        touch "$out"
      '';
}
