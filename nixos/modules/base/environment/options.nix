{ lib, ... }:
let
  inherit (lib) mkOption types;
in
{
  options.environment = {
    minimal = lib.mkEnableOption "low-resource server optimizations";
    isCN = lib.mkEnableOption "China-specific network defaults";
    domains = mkOption {
      type = types.listOf types.str;
      default = [ "ts" ];
      description = "Tailscale search domains.";
    };

    smtp_host = mkOption {
      type = types.str;
      default = "glacier.mxrouting.net";
      description = "Outgoing SMTP server.";
    };
    smtp_port = mkOption {
      type = types.port;
      default = 465;
      description = "Outgoing SMTP port.";
    };
  };
}
